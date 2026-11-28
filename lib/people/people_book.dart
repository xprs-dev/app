/*
 * People I know: what the person holding this phone writes down about others.
 *
 * A nickname, a note, tags and a place they think somebody is, kept for this
 * phone's owner alone. Nothing here is aired, stated, deposited with an
 * archiver or served by the station API: it is the owner's memory, the way a
 * phone's contact list is. The names people give themselves stay theirs
 * (XprsProfiles); a nickname here is what WE call them.
 *
 * Every person gets an X1 of their own, from a key generated here, the way a
 * profile's is (NostrKeyGenerator). Most people we write about will never run
 * XPRS: a Meshtastic node, a neighbour heard on a repeater, somebody met at
 * the club. The X1 is the handle we talk about them by; the IDs we actually
 * meet them under (an XPRS callsign, MT1A2B3C4D, MC...) are attached to it,
 * and when somebody we noted down later turns up with a real callsign it is
 * attached too, or the two records are merged.
 *
 * Kept in `people_book.zx` in the profile's wapps data folder, encrypted with
 * the profile. Small and rarely written: the whole book is read once and kept
 * in memory, and each edit is one row.
 */

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:reticulum/reticulum.dart' show NostrKeyGenerator;
import 'package:xprs_core/src/storage/store_db.dart';

import '../platform/fs.dart';

/// A place somebody probably is: a point the owner marked and how sure they
/// are of it, as a radius.
class PersonPlace {
  const PersonPlace(this.lat, this.lon, this.radiusKm);
  final double lat, lon;

  /// How far from the point they could be. Whole kilometres, at least one:
  /// the map's circle is resized in those steps.
  final double radiusKm;

  Map<String, dynamic> toJson() => {'lat': lat, 'lon': lon, 'r': radiusKm};

  static PersonPlace? fromJson(Object? j) {
    if (j is! Map) return null;
    final lat = (j['lat'] as num?)?.toDouble();
    final lon = (j['lon'] as num?)?.toDouble();
    if (lat == null || lon == null) return null;
    return PersonPlace(lat, lon, ((j['r'] as num?) ?? 1).toDouble());
  }
}

/// One person in the book.
class Person {
  Person({
    required this.id,
    this.npub = '',
    this.nsec = '',
    List<String>? ids,
    this.nick = '',
    this.note = '',
    List<String>? tags,
    this.place,
    required this.createdMs,
    int? updatedMs,
  })  : ids = ids ?? [],
        tags = tags ?? [],
        updatedMs = updatedMs ?? createdMs;

  /// The X1 generated for this person: our handle for them.
  final String id;

  /// The key behind [id]. Kept so the record can one day be signed or
  /// handed to somebody the owner chooses to share it with; never aired.
  final String npub, nsec;

  /// The IDs we meet them under: XPRS callsigns, Meshtastic and MeshCore
  /// nodes. Upper case.
  final List<String> ids;

  String nick;
  String note;
  final List<String> tags;
  PersonPlace? place;
  final int createdMs;
  int updatedMs;

  /// Every name this record answers to: its own X1 and the IDs attached.
  Iterable<String> get allIds sync* {
    yield id;
    yield* ids;
  }

  /// The ID worth showing beside the nickname: the first one we met them
  /// under, else our own X1 for them.
  String get mainId => ids.isNotEmpty ? ids.first : id;

  Map<String, dynamic> toJson() => {
        'id': id,
        if (npub.isNotEmpty) 'npub': npub,
        if (nsec.isNotEmpty) 'nsec': nsec,
        if (ids.isNotEmpty) 'ids': ids,
        if (nick.isNotEmpty) 'nick': nick,
        if (note.isNotEmpty) 'note': note,
        if (tags.isNotEmpty) 'tags': tags,
        if (place != null) 'place': place!.toJson(),
        'created': createdMs,
        'updated': updatedMs,
      };

  static Person? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = (j['id'] ?? '').toString();
    if (id.isEmpty) return null;
    List<String> strs(Object? v) =>
        v is List ? [for (final e in v) e.toString()] : <String>[];
    final created = (j['created'] as num?)?.toInt() ?? 0;
    return Person(
      id: id,
      npub: (j['npub'] ?? '').toString(),
      nsec: (j['nsec'] ?? '').toString(),
      ids: strs(j['ids']),
      nick: (j['nick'] ?? '').toString(),
      note: (j['note'] ?? '').toString(),
      tags: strs(j['tags']),
      place: PersonPlace.fromJson(j['place']),
      createdMs: created,
      updatedMs: (j['updated'] as num?)?.toInt() ?? created,
    );
  }
}

/// A fresh key and the X1 it derives, as a profile gets one.
typedef PeopleKeyMaker = ({String npub, String nsec, String callsign})
    Function();

class PeopleBook {
  PeopleBook({this.pathOf, PeopleKeyMaker? makeKey, int Function()? nowMs})
      : _makeKey = makeKey ?? _generatedKey,
        _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  static final PeopleBook instance = PeopleBook();

  /// Where the book of the profile in use lives; null while there is none
  /// (no profile, or no storage). Set once at boot.
  String? Function()? pathOf;

  final PeopleKeyMaker _makeKey;
  final int Function() _nowMs;

  /// Bumped on every change, so a screen or the chat's labels redraw when
  /// told rather than asking again.
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  /// At most this many people; the book is read whole into memory.
  static const int maxPeople = 5000;
  static const int maxTags = 8;
  static const int maxTagLength = 24;
  static const int maxNoteLength = 2000;
  static const int maxNickLength = 48;

  ZxSqlDb? _db;
  String? _failedPath;
  final Map<String, Person> _byId = {};
  final Map<String, String> _byAlias = {};

  static ({String npub, String nsec, String callsign}) _generatedKey() {
    final k = NostrKeyGenerator.generateKeyPair();
    return (npub: k.npub, nsec: k.nsec, callsign: k.callsign);
  }

  static String norm(String id) => id.trim().toUpperCase();

  /// The profile changed: the next read opens that profile's book.
  void reset() {
    try {
      _db?.dispose();
    } catch (_) {}
    _db = null;
    _failedPath = null;
    _byId.clear();
    _byAlias.clear();
    revision.value++;
  }

  /// Open the book on first use. Once open it stays open until [reset] (a
  /// profile switch), so a lookup costs no path arithmetic.
  bool _ensure() {
    if (_db != null) return true;
    final path = pathOf?.call();
    if (path == null || path.isEmpty) return false;
    if (path == _failedPath) return false;
    try {
      final slash = path.lastIndexOf('/');
      if (slash > 0) {
        final dir = fs.directory(path.substring(0, slash));
        if (!dir.existsSync()) dir.createSync(recursive: true);
      }
      final db = openStoreDb(path);
      db.execute('CREATE TABLE IF NOT EXISTS people ('
          'id TEXT PRIMARY KEY, body TEXT NOT NULL)');
      final rows =
          db.select('SELECT body FROM people LIMIT ?', [maxPeople]);
      for (final r in rows) {
        Person? p;
        try {
          p = Person.fromJson(jsonDecode(r['body'].toString()));
        } catch (_) {}
        if (p != null) _index(p);
      }
      _db = db;
      return true;
    } catch (_) {
      // A locked profile or an unreadable file: no book for now, and not
      // retried on every frame. A profile switch or an unlock resets it.
      _failedPath = path;
      return false;
    }
  }

  void _index(Person p) {
    _byId[p.id] = p;
    for (final a in p.allIds) {
      _byAlias[norm(a)] = p.id;
    }
  }

  void _unindex(Person p) {
    _byId.remove(p.id);
    for (final a in p.allIds) {
      if (_byAlias[norm(a)] == p.id) _byAlias.remove(norm(a));
    }
  }

  void _write(Person p) {
    _db?.execute('INSERT OR REPLACE INTO people(id, body) VALUES(?, ?)',
        [p.id, jsonEncode(p.toJson())]);
  }

  /// Whether the book can be read now (a profile is open and unlocked).
  bool get available => _ensure();

  /// The person any of whose IDs is [anyId], or null.
  Person? of(String anyId) {
    if (anyId.isEmpty || !_ensure()) return null;
    final key = _byAlias[norm(anyId)];
    return key == null ? null : _byId[key];
  }

  /// The nickname we gave whoever [anyId] is, or null. Cheap: two map
  /// lookups, so a chat may ask it per bubble.
  String? nickFor(String anyId) {
    final n = of(anyId)?.nick ?? '';
    return n.isEmpty ? null : n;
  }

  /// Everybody, newest change first, optionally only those carrying [tag]
  /// and matching [query] (in a nickname, an ID, a tag or the note).
  List<Person> people({String? tag, String query = ''}) {
    if (!_ensure()) return const [];
    final q = query.trim().toLowerCase();
    final t = tag?.trim().toLowerCase();
    final out = <Person>[
      for (final p in _byId.values)
        if ((t == null ||
                t.isEmpty ||
                p.tags.any((x) => x.toLowerCase() == t)) &&
            (q.isEmpty ||
                p.nick.toLowerCase().contains(q) ||
                p.note.toLowerCase().contains(q) ||
                p.allIds.any((x) => x.toLowerCase().contains(q)) ||
                p.tags.any((x) => x.toLowerCase().contains(q))))
          p,
    ]..sort((a, b) => b.updatedMs.compareTo(a.updatedMs));
    return out;
  }

  /// Every tag in use, the most used first, as first written.
  List<String> tags() {
    if (!_ensure()) return const [];
    final count = <String, int>{};
    final shown = <String, String>{};
    for (final p in _byId.values) {
      for (final t in p.tags) {
        final k = t.toLowerCase();
        count[k] = (count[k] ?? 0) + 1;
        shown.putIfAbsent(k, () => t);
      }
    }
    final keys = count.keys.toList()
      ..sort((a, b) {
        final c = count[b]!.compareTo(count[a]!);
        return c != 0 ? c : a.compareTo(b);
      });
    return [for (final k in keys) shown[k]!];
  }

  /// A new person, with an X1 of their own. [knownAs] is the ID we met them
  /// under, if any (a callsign, an MT node); when somebody already holds it,
  /// that person is returned instead.
  Person? create({String knownAs = ''}) {
    if (!_ensure()) return null;
    final known = norm(knownAs);
    if (known.isNotEmpty) {
      final had = of(known);
      if (had != null) return had;
    }
    if (_byId.length >= maxPeople) return null;
    var k = _makeKey();
    // An X1 we generate never takes a name somebody in the book already has.
    for (var i = 0; i < 4 && _byAlias.containsKey(norm(k.callsign)); i++) {
      k = _makeKey();
    }
    final now = _nowMs();
    final p = Person(
      id: k.callsign,
      npub: k.npub,
      nsec: k.nsec,
      ids: [if (known.isNotEmpty) known],
      createdMs: now,
    );
    _index(p);
    _write(p);
    revision.value++;
    return p;
  }

  /// Store an edit of [p] (nickname, note, tags, place), cleaned to the
  /// book's limits.
  void save(Person p) {
    if (!_ensure() || !_byId.containsKey(p.id)) return;
    p.nick = _clip(p.nick.trim(), maxNickLength);
    p.note = _clip(p.note.trim(), maxNoteLength);
    final seen = <String>{};
    final clean = <String>[];
    for (final t in p.tags) {
      final v = _clip(t.trim(), maxTagLength);
      if (v.isEmpty || !seen.add(v.toLowerCase())) continue;
      clean.add(v);
      if (clean.length >= maxTags) break;
    }
    p.tags
      ..clear()
      ..addAll(clean);
    p.updatedMs = _nowMs();
    _write(p);
    revision.value++;
  }

  /// Attach [otherId] to [p]: they were met under it too (they turned up on
  /// XPRS, or with a second node). When another record already holds it,
  /// that record is merged into [p] and removed. False when [otherId] is
  /// empty or already [p]'s.
  bool attach(Person p, String otherId) {
    if (!_ensure() || !_byId.containsKey(p.id)) return false;
    final id = norm(otherId);
    if (id.isEmpty || p.allIds.any((x) => norm(x) == id)) return false;
    final other = of(id);
    if (other != null && other.id != p.id) {
      merge(into: p, from: other);
      return true;
    }
    p.ids.add(id);
    _byAlias[id] = p.id;
    save(p);
    return true;
  }

  /// Fold [from] into [into]: its IDs (its own X1 among them, so whatever
  /// named it still finds the person), tags, and whatever [into] has not
  /// written down itself. [from] is removed.
  void merge({required Person into, required Person from}) {
    if (!_ensure() || into.id == from.id) return;
    _unindex(from);
    for (final a in from.allIds) {
      final n = norm(a);
      if (!into.allIds.any((x) => norm(x) == n)) into.ids.add(n);
    }
    if (into.nick.isEmpty) into.nick = from.nick;
    if (from.note.isNotEmpty) {
      into.note = into.note.isEmpty ? from.note : '${into.note}\n${from.note}';
    }
    into.tags.addAll(from.tags);
    into.place ??= from.place;
    _db?.execute('DELETE FROM people WHERE id=?', [from.id]);
    _index(into);
    save(into);
  }

  /// Forget [p] altogether.
  void remove(Person p) {
    if (!_ensure() || !_byId.containsKey(p.id)) return;
    _unindex(p);
    _db?.execute('DELETE FROM people WHERE id=?', [p.id]);
    revision.value++;
  }

  static String _clip(String s, int max) =>
      s.length <= max ? s : s.substring(0, max);
}
