/*
 * XprsArchive tests — the heard-traffic spool: dup collapse on the derived
 * identifier, zero-hop wire preference, the never-archived types, signature
 * policy at flush, bounded eviction with protected classes, mailbox
 * declarations (13.12) and the query the history replay runs on.
 */
import 'dart:io';
import 'dart:typed_data';

import 'dart:convert';

import 'package:xprs/services/preferences_service.dart';
import 'package:xprs/services/xprs/xprs_archive.dart';
import 'package:xprs_core/src/storage/store_db.dart';
import 'package:xprs/services/xprs/xprs_groups.dart';
import 'package:xprs/services/xprs/xprs_id.dart';
import 'package:xprs/services/xprs/xprs_ingest.dart';
import 'package:xprs/services/xprs/xprs_monitor.dart';
import 'package:xprs/services/xprs/xprs_packet.dart';
import 'package:xprs/services/xprs/xprs_sig.dart';
import 'package:xprs/services/xprs/xprs_vocab.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pointycastle/ecc/curves/secp256k1.dart';
import 'package:xprs/services/xprs/xprs_presence.dart';
import 'package:xprs/services/social/retention_tier.dart';

import 'support/founded_group.dart';

final BigInt _d =
    BigInt.parse('1234567890abcdef1234567890abcdef', radix: 16);

Uint8List _pubOf(BigInt d) {
  final q = (ECCurve_secp256k1().G * d)!;
  final xHex = q.x!.toBigInteger()!.toRadixString(16).padLeft(64, '0');
  return Uint8List.fromList([
    for (var i = 0; i < 64; i += 2)
      int.parse(xHex.substring(i, i + 2), radix: 16)
  ]);
}

XprsPacket _p(String wire) => XprsPacket.parse(wire)!;

void main() {
  late Directory tmp;
  late XprsArchive a;


  setUp(() async {
    // This station keeps other people's traffic, which since XPRS.md 12's
    // tiers is a choice rather than the default.
    SharedPreferences.setMockInitialValues({'flutter.xprs.public': true});
    await PreferencesService.instance();
    XprsIngest.reloadPolicy();

    tmp = Directory.systemTemp.createTempSync('xprsarchive');
    a = XprsArchive.instance;
    a
      ..selfCallsign = 'X1SELF'
      ..keyResolver = null
      ..maxBytes = 500 * 1024 * 1024
      ..maxAgeDays = 365
      ..admitted = 0
      ..dropped = 0
      ..forged = 0
      ..init('${tmp.path}/xprs_archive.zx');
  });

  tearDown(() {
    a.close();
    tmp.deleteSync(recursive: true);
  });

  test('xprsParseTs round-trips the spec format and refuses junk', () {
    expect(xprsParseTs('2026-08-13_12:00:00'),
        DateTime.utc(2026, 8, 13, 12).millisecondsSinceEpoch);
    expect(xprsParseTs('2026-08-13 12:00:00'), isNull);
    expect(xprsParseTs('yesterday'), isNull);
    expect(xprsParseTs(null), isNull);
  });

  test('dup collapse: same id from two sightings is one row, heard=2', () {
    final p = _p('t:info f:X1AAA ts:2026-08-13_10:00:00 m:hello');
    a.admit(p, bearer: 'ble', rssi: -60, nowMs: 1000);
    a.admit(p, bearer: 'ble', rssi: -70, nowMs: 2000);
    a.flush(nowMs: 2000);
    final rows = a.query();
    expect(rows, hasLength(1));
    expect(rows.single['heard'], 2);
    expect(rows.single['id'], xprsIdentifier(p));
  });

  test('room: a chat room is the scope written before m:, one room a time', () {
    final rows = {
      'local': 't:message f:X1AAA ts:2026-08-13_10:00:00 scope:local m:near',
      'regional': 't:message f:X1BBB ts:2026-08-13_10:00:01 scope:regional m:wide',
      'global': 't:message f:X1CCC ts:2026-08-13_10:00:02 m:say scope:local here',
      'global2': 't:message f:X1DDD ts:2026-08-13_10:00:03 scope:PT m:a country',
    };
    for (final w in rows.values) {
      a.admit(_p(w), bearer: 'lora', nowMs: 1000);
    }
    a.flush(nowMs: 1000);
    List<String> room(String r) =>
        [for (final x in a.query(room: r, to: const [''])) x['from'] as String];
    expect(room('local'), ['X1AAA']);
    expect(room('regional'), ['X1BBB']);
    expect(room('global')..sort(), ['X1CCC', 'X1DDD'],
        reason: 'scope:local inside the text is not a scope; a country is global');
    expect(a.query(room: 'nowhere'), isEmpty);
  });

  test('zero-hop copy replaces a relayed one, never the reverse', () {
    final clean = _p('t:info f:X1AAA ts:2026-08-13_10:00:00 m:hop test');
    final hopped = clean.with_('via', 'X3RLY7');
    // Relayed copy first, original second: wire upgrades.
    a.admit(hopped, bearer: 'ble', nowMs: 1000);
    a.flush(nowMs: 1000);
    a.admit(clean, bearer: 'ble', nowMs: 2000);
    a.flush(nowMs: 2000);
    expect(a.query().single['wire'], clean.encode());
    // Same id, so a later relayed sighting must not downgrade it back.
    a.admit(hopped, bearer: 'ble', nowMs: 3000);
    a.flush(nowMs: 3000);
    expect(a.query().single['wire'], clean.encode());
  });

  test('ping/pong/receipt/result never stored; command is', () {
    for (final t in ['ping', 'pong', 'receipt', 'result']) {
      a.admit(_p('t:$t f:X1AAA ts:2026-08-13_10:00:00'),
          bearer: 'ble', nowMs: 1000);
    }
    a.admit(_p('t:command f:X1AAA d:X1SELF ts:2026-08-13_10:00:00 cmd:who'),
        bearer: 'ble', nowMs: 1000);
    a.flush(nowMs: 1000);
    final rows = a.query();
    expect(rows, hasLength(1));
    expect(rows.single['type'], 'command');
    expect(rows.single['mine'], true);
  });

  test('forged dropped at flush; unsigned and verified stored with state', () {
    a.keyResolver = (c) => c == 'X1AAA' ? _pubOf(_d) : null;
    final good = xprsSign(
        _p('t:info f:X1AAA ts:2026-08-13_10:00:00 m:signed'), _d);
    final unsigned = _p('t:info f:X1BBB ts:2026-08-13_10:01:00 m:plain');
    // Signed by the wrong key but claiming X1AAA: forged.
    final bad = xprsSign(
        _p('t:info f:X1AAA ts:2026-08-13_10:02:00 m:stolen'),
        BigInt.from(99999));
    a.admit(good, bearer: 'ble', nowMs: 1000);
    a.admit(unsigned, bearer: 'ble', nowMs: 1000);
    a.admit(bad, bearer: 'ble', nowMs: 1000);
    a.flush(nowMs: 1000);
    final rows = a.query();
    expect(rows, hasLength(2));
    final byFrom = {for (final r in rows) r['from']: r};
    expect(byFrom['X1AAA']!['sig'], 'verified');
    expect(byFrom['X1BBB']!['sig'], 'unsigned');
    expect(a.forged, 1);
  });

  // Search's names (XprsArchive.names): who is known by a verified identity,
  // found by any part of the callsign or the name.
  group('names', () {
    final k2 = BigInt.parse('abcdef0123456789abcdef0123456789', radix: 16);
    final k3 = BigInt.parse('5555aaaa5555aaaa5555aaaa5555aaaa', radix: 16);
    setUp(() {
      a.keyResolver = (c) => switch (c) {
            'X5BOOK' => _pubOf(_d),
            'X1ANA' => _pubOf(k2),
            'X1EVE' => _pubOf(k3),
            _ => null,
          };
    });

    void id(String call, BigInt key, String rest, String ts, {bool sign = true}) {
      final p = _p('t:identity f:$call ts:$ts $rest');
      a.admit(sign ? xprsSign(p, key) : p, bearer: 'rns', nowMs: 1000);
    }

    test('a verified identity is found by its name, folded', () {
      id('X5BOOK', _d, 'nick:Book-club', '2026-08-13_10:00:00');
      id('X1ANA', k2, 'nick:Ana_Lima', '2026-08-13_11:00:00');
      a.flush(nowMs: 2000);
      expect(a.names(query: 'book club').map((r) => r.call), ['X5BOOK'],
          reason: '`-` reads as a space, and any case');
      expect(a.names(query: 'ana lima').single.nick, 'Ana_Lima');
      expect(a.names(query: 'x1an').single.call, 'X1ANA',
          reason: 'the callsign matches too');
      expect(a.names().map((r) => r.call), ['X1ANA', 'X5BOOK'],
          reason: 'most recently announced first');
      expect(a.names(prefix: 'X5').map((r) => r.call), ['X5BOOK']);
    });

    test('an unchecked name is not offered', () {
      id('X1EVE', k3, 'nick:Eve', '2026-08-13_10:00:00', sign: false);
      a.flush(nowMs: 2000);
      expect(a.names(query: 'eve'), isEmpty);
    });

    test('a newer announcement renames, and the names survive a restart', () {
      id('X5BOOK', _d, 'nick:Book-club', '2026-08-13_10:00:00');
      a.flush(nowMs: 2000);
      id('X5BOOK', _d, 'nick:Readers', '2026-08-14_10:00:00');
      a.flush(nowMs: 3000);
      expect(a.names(query: 'club'), isEmpty,
          reason: 'the old name is gone (the callsign still says BOOK)');
      expect(a.names(query: 'readers').single.call, 'X5BOOK');
      a.close();
      a.init('${tmp.path}/xprs_archive.zx');
      expect(a.names(query: 'readers').single.call, 'X5BOOK');
    });

    test('identities stored before the table existed are found', () {
      id('X1ANA', k2, 'nick:Ana', '2026-08-13_11:00:00');
      a.flush(nowMs: 2000);
      a.close();
      // An archive from before this table: drop it, as an older app had none.
      final db = openStoreDb('${tmp.path}/xprs_archive.zx');
      db.execute('DROP TABLE names');
      db.dispose();
      a.init('${tmp.path}/xprs_archive.zx');
      expect(a.names(query: 'ana').single.call, 'X1ANA');
    });
  });

  test('own and mine survive the byte cap; age cap takes everything', () {
    a.maxBytes = 40 * 1024; // a few pages
    // The byte-cap pass runs at most every 10 minutes of wall time on a
    // server; here at every flush that is due, as before.
    a.capEvery = Duration.zero;
    final now = DateTime.utc(2026, 8, 13).millisecondsSinceEpoch;
    // Fill with stranger chatter (unique ts => unique ids), plus one own and
    // one addressed to us, both OLD so eviction order would take them first
    // if they were not protected.
    a.admit(
        _p('t:status f:X1SELF ts:2026-08-01_00:00:00 m:my own words'),
        bearer: 'ble',
        own: true,
        nowMs: now);
    a.admit(
        _p('t:message f:X1AAA d:X1SELF ts:2026-08-01_00:00:01 m:for me'),
        bearer: 'ble',
        nowMs: now);
    for (var i = 0; i < 2000; i++) {
      final mm = (i ~/ 60) % 60, ss = i % 60, hh = 1 + i ~/ 3600;
      a.admit(
          _p('t:info f:X1AAA ts:2026-08-0${1 + (i % 7)}_'
              '${hh.toString().padLeft(2, '0')}:'
              '${mm.toString().padLeft(2, '0')}:'
              '${ss.toString().padLeft(2, '0')} '
              'm:stranger chatter number $i padding padding padding'),
          bearer: 'ble',
          nowMs: now + i);
    }
    // Enough flushes that the every-20th byte-cap pass runs several times.
    for (var i = 0; i < 60; i++) {
      a.flush(nowMs: now + 100000 + i);
    }
    final rows = a.query(limit: 1000);
    expect(rows.length, lessThan(2002));
    expect(rows.any((r) => r['own'] == true), true,
        reason: 'own publication must survive the byte cap');
    expect(rows.any((r) => r['mine'] == true), true,
        reason: 'mail to us must survive the byte cap');
  });

  test('mailbox declarations: verified-only, windows, cancel', () {
    final key = _pubOf(_d);
    a.keyResolver = (c) => c == 'X1BOA3' ? key : null;

    // Unsigned: must not act (13.12).
    expect(
        a.recordMailboxDecl(
            _p('t:mailbox f:X1BOA3 ts:2026-08-13_10:00:00 hold:X1SELF')),
        false);
    // Signed, names us: recorded.
    final decl = xprsSign(
        _p('t:mailbox f:X1BOA3 ts:2026-08-13_10:00:00 hold:X3RLY7,X1SELF'),
        _d);
    expect(a.recordMailboxDecl(decl), true);
    expect(a.hasActiveDecl('X1BOA3'), true);
    expect(a.hasActiveDecl('x1boa3-2'), true, reason: 'base-callsign match');
    // Signed, does not name us: ignored.
    expect(
        a.recordMailboxDecl(xprsSign(
            _p('t:mailbox f:X1BOA3 ts:2026-08-13_10:01:00 hold:X3RLY7'), _d)),
        false);
    // Windowed declaration outside its window is not active.
    final winter = xprsSign(
        _p('t:mailbox f:X1BOA3 ts:2026-08-13_10:02:00 hold:X1SELF '
            'since:2026-11-01_00:00:00 until:2027-03-31_23:59:59'),
        _d);
    expect(a.recordMailboxDecl(winter), true);
    final august = DateTime.utc(2026, 8, 14).millisecondsSinceEpoch;
    final january = DateTime.utc(2027, 1, 10).millisecondsSinceEpoch;
    // Cancel the open-ended one; only winter remains.
    final cancel = xprsSign(
        _p('t:mailbox f:X1BOA3 ts:2026-08-14_09:00:00 '
            'r:${xprsIdentifier(decl)} remove:mailbox'),
        _d);
    expect(a.recordMailboxDecl(cancel), true);
    expect(a.hasActiveDecl('X1BOA3', nowMs: august), false);
    expect(a.hasActiveDecl('X1BOA3', nowMs: january), true);
  });

  // A grant that arrives ONLY over Reticulum -- the one lane a phone on
  // cellular has -- used to reach the archive and never the live roster, so
  // the invitee saw no offer until a restart replayed the record. The radio
  // lane fed every act to XprsGroups; this lane forgot. Same funnel rule.
  test('reticulum lane: a group act moves the LIVE roster, no restart needed',
      () {
    final g = XprsGroups.instance;
    g.clear();
    final adm = TestPerson('X1ADMN');
    g.keyResolver = (c) => c == adm.call ? adm.pub : null;
    final group = TestGroup.found(adm);
    Uint8List wire(String s) => Uint8List.fromList(utf8.encode(s));
    // Dated now: this station is the group's witness, which records only
    // what is dated within minutes of its clock (10.6.1).
    XprsIngest.reticulum(
        'aa11', wire(group.act('grant:X1SELF', xprsNowTs()).encode()));
    expect(g.rosterOf(group.call).roles['X1SELF'], XprsRole.invited,
        reason: 'the offer is live the moment it is heard, on this lane too');
    g.clear();
  });

  test('reticulum lane: refused without a declaration, admitted with one, '
      'monitor untouched', () {
    XprsMonitor.instance.clear();
    final rev = XprsMonitor.instance.revision;
    final before = XprsIngest.refusedRns;
    Uint8List wire(String s) => Uint8List.fromList(utf8.encode(s));

    // Stamped now: a packet with an old `ts:` is a replay from an archive,
    // and since core 56d7097 a replay says what its author did, not that the
    // author is in reach (the assertions on `remote` below are about reach).
    String at(int sec) => xprsNowTs(
        DateTime.now().millisecondsSinceEpoch + sec * 1000);
    // A stranger's broadcast over the hub: refused, counted.
    XprsIngest.reticulum(
        'aa11', wire('t:info f:X1AAA ts:${at(-3)} m:hub chatter'));
    a.flush(nowMs: 1000);
    expect(a.query(), isEmpty);
    expect(XprsIngest.refusedRns, before + 1);

    // The author declares us; now its traffic is ours to hold.
    a.keyResolver = (c) => c == 'X1AAA' ? _pubOf(_d) : null;
    XprsIngest.reticulum(
        'aa11',
        wire(xprsSign(
                _p('t:mailbox f:X1AAA ts:${at(-2)} hold:X1SELF'),
                _d)
            .encode()));
    XprsIngest.reticulum(
        'aa11', wire('t:info f:X1AAA ts:${at(-1)} m:now archived'));
    // Mail TO a declared station is held too (we are its mailbox).
    XprsIngest.reticulum('bb22',
        wire('t:message f:X1ZZZ d:X1AAA ts:${at(0)} m:for them'));
    a.flush(nowMs: 2000);
    final types = a.query().map((r) => r['type']).toList();
    expect(types, containsAll(['mailbox', 'info', 'message']));

    // Nothing on this lane is a SIGHTING (the air's list). And none of the
    // three was said TO this station: a broadcast, a declaration and somebody
    // else's mail say what their authors did, not that they are in reach of
    // us (core "A person is here only when they speak to this station").
    expect(XprsMonitor.instance.remote.keys, isNot(contains('X1AAA')));
    expect(XprsMonitor.instance.remote.keys, isNot(contains('X1ZZZ')));
    expect(jsonEncode(XprsMonitor.instance.stationsJson()),
        isNot(contains('On Reticulum')));

    // Speaking to us is what lists a person, apart from the air, under
    // "On Reticulum" (0c57aee): remote, not local.
    XprsIngest.reticulum('aa11',
        wire('t:message f:X1AAA d:X1SELF ts:${at(0)} m:to this station'));
    expect(XprsMonitor.instance.revision, greaterThan(rev));
    expect(XprsMonitor.instance.remote.keys, contains('X1AAA'));
    expect(XprsMonitor.instance.remote.keys, isNot(contains('X1ZZZ')));
    final sections = jsonEncode(XprsMonitor.instance.stationsJson());
    expect(sections, contains('Heard over the air (0)'),
        reason: 'a hub arrival is never an in-earshot sighting');
    expect(sections, contains('On Reticulum (1)'));
  });

  test('reticulum lane records the bearer it actually travelled on', () {
    Uint8List wire(String s) => Uint8List.fromList(utf8.encode(s));
    // A broadcast message (no d:) is a publication, so the declaration gate
    // does not apply — the same rows the chat wapp shows in its rooms.
    XprsIngest.reticulum(
        'aa11', wire('t:message f:X1LAN ts:2026-08-13_10:00:00 m:over the lan'),
        bearer: 'lan');
    XprsIngest.reticulum('bb22',
        wire('t:message f:X1BEN ts:2026-08-13_10:01:00 m:off the bench board'),
        bearer: 'espnow');
    // Nothing said where this one came from: it crossed the internet.
    XprsIngest.reticulum(
        'cc33', wire('t:message f:X1HUB ts:2026-08-13_10:02:00 m:off a hub'));
    a.flush(nowMs: 3000);
    final byFrom = {
      for (final r in a.query()) r['from'] as String: r['bearer'] as String,
    };
    expect(byFrom['X1LAN'], 'lan');
    expect(byFrom['X1BEN'], 'espnow');
    expect(byFrom['X1HUB'], 'rns');
  });

  test('query: to: keeps only the named destinations, "" meaning undirected',
      () {
    // setUp already opened a fresh archive as `a`.
    // Three destinations: a person, a closed group, and nobody (scope:local).
    a.admit(_p('t:message f:X1QZ3N d:X1RD89 ts:2026-08-20_10:00:00 m:mail'),
        bearer: 'ble');
    a.admit(_p('t:message f:X1QZ3N d:X5A3F2 ts:2026-08-20_10:00:01 m:group'),
        bearer: 'ble');
    a.admit(
        _p('t:message f:X1QZ3N ts:2026-08-20_10:00:02 scope:local m:room'),
        bearer: 'ble');
    a.flush();

    // The room's question: undirected plus one group. The 1:1 mail — which on
    // a station mid store-and-forward outnumbers everything and used to eat
    // the whole window — must not appear.
    final rows = a.query(types: const ['message'], to: const ['', 'X5A3F2']);
    expect(rows, hasLength(2));
    expect(rows.map((r) => r['to']).toSet(), {'', 'X5A3F2'});

    // And a single destination still works alone.
    expect(a.query(to: const ['X1RD89']), hasLength(1));
  });

  test('query: window on packet ts, only: matches from or to, newest first',
      () {
    a.admit(_p('t:info f:X1AAA ts:2026-08-13_10:00:00 m:one'),
        bearer: 'ble', nowMs: 1);
    a.admit(_p('t:info f:X1BBB ts:2026-08-13_11:00:00 m:two'),
        bearer: 'ble', nowMs: 2);
    a.admit(_p('t:message f:X1CCC d:X1AAA ts:2026-08-13_12:00:00 m:three'),
        bearer: 'ble', nowMs: 3);
    a.flush(nowMs: 10);

    final all = a.query();
    expect([for (final r in all) r['from']], ['X1CCC', 'X1BBB', 'X1AAA']);

    final only = a.query(only: 'X1AAA');
    expect(only, hasLength(2), reason: 'sender OR addressee');

    final until = xprsParseTs('2026-08-13_12:00:00')!;
    final windowed = a.query(untilMs: until);
    expect(windowed, hasLength(2), reason: 'until is strict <');
    final since = a.query(sinceMs: xprsParseTs('2026-08-13_11:00:00'));
    expect(windowed.length + since.length, 4,
        reason: 'boundary belongs to since side exactly once');
  });

  // ── The station keeps its own log ──────────────────────────────────────
  //
  // An installation is its own archive and archiver, so what it SENT and what
  // was addressed to IT are kept unconditionally. Each of these pins a hole
  // that was silent: no error, no row, nothing to notice.

  test('own packet survives the age prune; a heard one of the same age does not',
      () {
    const dayMs = 86400000;
    final old = DateTime.utc(2020).millisecondsSinceEpoch;
    a.admit(_p('t:info f:X1AAA ts:2020-01-01_10:00:00 m:theirs'),
        bearer: 'ble', nowMs: old);
    a.admit(_p('t:status f:X1SELF ts:2020-01-01_10:00:00 m:mine'),
        bearer: 'ble', own: true, nowMs: old);
    a.admit(_p('t:message f:X1AAA d:X1SELF ts:2020-01-01_10:00:00 m:for me'),
        bearer: 'ble', nowMs: old);
    // The age pass runs once per session, on the first flush — so this is one
    // flush, dated long after the packets it is writing.
    a.flush(nowMs: old + 400 * dayMs);
    final kept = a.query().map((r) => r['wire'] as String).toList();
    expect(kept.any((w) => w.contains('m:mine')), isTrue,
        reason: 'what we said is ours to keep');
    expect(kept.any((w) => w.contains('m:for me')), isTrue,
        reason: 'what was addressed to us is ours to keep');
    expect(kept.any((w) => w.contains('m:theirs')), isFalse,
        reason: "someone else's traffic still ages out — that is the spool");
  });

  test('our own beacons are the exception and do age out', () {
    const dayMs = 86400000;
    final old = DateTime.utc(2020).millisecondsSinceEpoch;
    a.admit(_p('t:observation f:X1SELF ts:2020-01-01_10:00:00 link:ble peers:2'),
        bearer: 'ble', own: true, nowMs: old);
    a.admit(_p('t:status f:X1SELF ts:2020-01-01_10:00:00 m:words'),
        bearer: 'ble', own: true, nowMs: old);
    a.flush(nowMs: old + 400 * dayMs);
    final kept = a.query().map((r) => r['type'] as String).toList();
    expect(kept, contains('status'));
    expect(kept, isNot(contains('observation')),
        reason: 'a beacon is telemetry, not something anybody said');
  });

  test('own() records a wire that no bearer took', () {
    // The bug that started this: a status composed with no radio active was
    // never stored, never shown and reported nothing. It is recorded now, and
    // the bearer says plainly that it aired nowhere.
    //
    // NOT covered here: that own() ignores the xprsArchive preference. This
    // test cannot reach it — PreferencesService has no instance under
    // flutter_test, so the pref reads as its `?? true` default and the old
    // code would pass this too. That path is held by the absence of the early
    // return in own(), not by this test.
    XprsIngest.own('t:status f:X1SELF ts:2026-08-13_10:00:00 m:no bearer',
        bearer: 'none');
    a.flush(nowMs: 1000);
    final rows = a.query();
    expect(rows.length, 1);
    expect(rows.first['own'], isTrue);
    expect(rows.first['bearer'], 'none',
        reason: 'aired nowhere, and the row says so');
  });
  group('a key binding is not chatter (6.3.2, 18.1)', () {
    // It used to be grouped with `observation` and `service`, so a station that
    // was not an always-on archiver kept NO identities at all — measured on the
    // bench as a phone with zero key bindings and fifteen receipts it could not
    // verify. Without the binding this station can check no signature (9.1),
    // seal no private message (9.2) and trust no receipt (13.7.1).

    XprsPacket idOf(String call, String ts, {bool key = true}) =>
        XprsPacket.parse(key
            ? 't:identity f:$call ts:$ts '
                'k:npub1qz3n7fu9j9uenmyva7ha6x9eqwymytv2847ccv4vxdmn45y50q7h7k5f'
            : 't:identity f:$call ts:$ts nick:joao')!;

    int idRows(String call) => a
        .query(types: const ['identity'], limit: 100)
        .where((r) => '${r['from']}' == call)
        .length;

    test("a stranger's identity is kept even with chatter off", () {
      a.admit(idOf('X1QZ3N', '2026-08-08_10:00:00'), bearer: 'ble');
      a.flush();
      expect(idRows('X1QZ3N'), 1);
    });

    test('re-announcements collapse to the newest, not one row per half hour',
        () {
      // 18.1 re-announces every 30 minutes and each carries a fresh ts:, so
      // each is a different section 5 identifier and would be its own row.
      for (final t in [
        '2026-08-08_10:00:00',
        '2026-08-08_10:30:00',
        '2026-08-08_11:00:00',
      ]) {
        a.admit(idOf('X1QZ3N', t), bearer: 'ble');
        a.flush();
      }
      expect(idRows('X1QZ3N'), 1, reason: 'newest key-bearing row only');
      final w = '${a.query(types: const ['identity'], limit: 10).first['wire']}';
      expect(w, contains('11:00:00'), reason: 'the NEWEST survives');
    });

    test('a key-only announcement does not evict the decoration', () {
      // 6.3.2 splits the announcement in two because both do not fit, and they
      // are re-sent on different cadences: "the key binding is small and must
      // be repeated often ... the decoration is larger and changes once a year".
      a.admit(idOf('X1QZ3N', '2026-08-08_10:00:00', key: false), bearer: 'ble');
      a.flush();
      a.admit(idOf('X1QZ3N', '2026-08-08_10:30:00'), bearer: 'ble');
      a.flush();
      expect(idRows('X1QZ3N'), 2,
          reason: 'one key-bearing row and one decoration row');
    });

    test('a split decoration keeps each field at its newest (6.3.2)', () {
      // The picture and the description can arrive in separate packets, and
      // the rule is per FIELD: the newest picture, the newest description, the
      // newest key, whichever packets they came in.
      XprsPacket w(String ts, String rest) =>
          XprsPacket.parse('t:identity f:X1QZ3N ts:$ts $rest')!;
      a.admit(w('2026-08-08_10:00:00',
              'nick:joao file:nYxKzGm4vT2pQ8dW5jR7cL0aFbNs9hUe3oXiC6EkM1w.jpg'),
          bearer: 'ble');
      a.admit(w('2026-08-08_10:00:01', 'm:sailing'), bearer: 'ble');
      a.flush();
      a.admit(idOf('X1QZ3N', '2026-08-08_10:30:00'), bearer: 'ble');
      a.flush();
      expect(idRows('X1QZ3N'), 3,
          reason: 'key, picture and description each keep their newest');
      // A newer picture replaces the older picture packet, and only that one.
      a.admit(w('2026-08-09_09:00:00',
              'file:AAAAAGm4vT2pQ8dW5jR7cL0aFbNs9hUe3oXiC6EkM1w.jpg'),
          bearer: 'ble');
      a.flush();
      final wires = [
        for (final r in a.query(types: const ['identity'], limit: 10))
          '${r['wire']}'
      ];
      expect(wires.where((x) => x.contains('nYxKzGm4')), hasLength(1),
          reason: 'the old packet still carries the newest nick');
      expect(wires.where((x) => x.contains('m:sailing')), hasLength(1));
      // A newer nick+file packet covers both fields of the old one.
      a.admit(w('2026-08-10_09:00:00',
              'nick:jo file:BBBBBGm4vT2pQ8dW5jR7cL0aFbNs9hUe3oXiC6EkM1w.jpg'),
          bearer: 'ble');
      a.flush();
      final after = [
        for (final r in a.query(types: const ['identity'], limit: 10))
          '${r['wire']}'
      ];
      expect(after.where((x) => x.contains('nYxKzGm4')), isEmpty);
      expect(after.where((x) => x.contains('AAAAAGm4v')), isEmpty);
      expect(idRows('X1QZ3N'), 3);
    });

    test('two stations keep two bindings each at most', () {
      for (final c in ['X1QZ3N', 'X1RD89']) {
        for (final t in ['2026-08-08_10:00:00', '2026-08-08_10:30:00']) {
          a.admit(idOf(c, t), bearer: 'ble');
          a.flush();
        }
      }
      expect(idRows('X1QZ3N'), 1);
      expect(idRows('X1RD89'), 1);
    });

    test('an identity does not age out', () {
      // A station heard once a year ago is exactly the one whose signature
      // cannot be checked without its binding.
      a.maxAgeDays = 1;
      a.admit(idOf('X1QZ3N', '2020-01-01_00:00:00'), bearer: 'ble');
      a.flush();
      expect(idRows('X1QZ3N'), 1);
    });
  });


  group('a station followed by callsign', () {
    test('query from: is that author exactly, not every mention', () {
      a.admit(_p('t:observation f:X4PL3M state:off ts:2026-08-19_18:40:00'),
          bearer: 'lan');
      a.admit(_p('t:observation f:X3RLY7 link:lan hears:X4PL3M '
              'ts:2026-08-19_18:41:00'),
          bearer: 'lan');
      a.flush();
      expect(a.query(only: 'X4PL3M').length, 2,
          reason: 'only: is 12.6\'s wider question');
      final mine = a.query(from: 'X4PL3M');
      expect(mine.map((r) => r['from']), ['X4PL3M']);
    });

    test('fromKind selects every author of that kind, and a station none', () {
      a.admit(_p('t:identity f:X4PL3M nick:yard-pump ts:2026-08-19_18:40:00'),
          bearer: 'lan');
      a.admit(_p('t:identity f:X1RD89 nick:rui ts:2026-08-19_18:40:00'),
          bearer: 'lan');
      a.flush();
      expect(
          a
              .query(fromKind: XprsKind.device, types: const ['identity'])
              .map((r) => r['from']),
          ['X4PL3M']);
      expect(a.query(fromKind: XprsKind.station), isEmpty);
    });

    test('newestPts is the newest reading held, by the packet\'s own ts', () {
      a.admit(_p('t:observation f:X4PL3M state:on ts:2026-08-19_18:40:00'),
          bearer: 'lan');
      a.admit(_p('t:observation f:X4PL3M state:off ts:2026-08-19_17:00:00'),
          bearer: 'lan');
      a.flush();
      expect(a.newestPts('X4PL3M', types: const ['observation']),
          xprsParseTs('2026-08-19_18:40:00'));
      expect(a.newestPts('X4NONE'), isNull);
    });

    test('its presence is capped per station on the followed shelf', () {
      a.followedStations = {'X4PL3M'};
      final base = DateTime.utc(2026, 8, 19).millisecondsSinceEpoch;
      String ts(int i) {
        final d = DateTime.fromMillisecondsSinceEpoch(base + i * 60000,
            isUtc: true);
        String two(int n) => n.toString().padLeft(2, '0');
        return '${d.year}-${two(d.month)}-${two(d.day)}_'
            '${two(d.hour)}:${two(d.minute)}:${two(d.second)}';
      }
      const extra = 5;
      for (var i = 0; i < XprsArchive.followedPresenceMax + extra; i++) {
        a.admit(_p('t:observation f:X4PL3M volt:${i}V ts:${ts(i)}'),
            bearer: 'lan', tier: Tier.followed);
      }
      a.flush();
      a.followedStations = const {};
      expect(a.countOf(types: const ['observation']),
          XprsArchive.followedPresenceMax);
      // The oldest went, the newest stayed.
      expect(a.query(from: 'X4PL3M', limit: 1).single['wire'],
          contains('volt:${XprsArchive.followedPresenceMax + extra - 1}V'));
      expect(a.newestPts('X4PL3M'),
          xprsParseTs(ts(XprsArchive.followedPresenceMax + extra - 1)));
    });
  });

  test('mailFor offers publications, the asker\'s mail and groups, nothing else',
      () {
    a.admit(_p('t:message f:X1UDP4 d:X1WATT ts:2026-09-15_20:51:51 m:for B'),
        bearer: 'lan');
    a.admit(_p('t:message f:X1CCCC d:X1DDDD ts:2026-09-15_20:52:00 m:for D'),
        bearer: 'lan');
    a.admit(_p('t:message f:X1WATT d:X1UDP4 ts:2026-09-15_20:53:00 m:from B'),
        bearer: 'lan');
    a.admit(_p('t:message f:X1CCCC ts:2026-09-15_20:54:00 m:everybody'),
        bearer: 'lan');
    a.admit(_p('t:message f:X1CCCC d:X5A3F2 ts:2026-09-15_20:55:00 m:the group'),
        bearer: 'lan');
    a.flush();
    final got = a
        .query(types: const ['message'], mailFor: 'X1WATT-2')
        .map((r) => (r['wire'] as String).split(' m:').last)
        .toSet();
    expect(got, {'for B', 'from B', 'everybody', 'the group'},
        reason: 'C to D is held for D and never offered to B (XPRS.md 12.1)');
    expect(a.query(types: const ['message']).length, 5,
        reason: 'without an asker nothing is filtered');
  });

  group('withdrawal (XPRS.md 7.8.2)', () {
    final orig = _p('t:message f:X1AAA d:X1SELF ts:2026-10-15_09:00:00 m:secret');
    late String oid;
    late XprsPacket edit;
    XprsPacket withdrawal(String from, String target, {String kind = 'message'}) =>
        xprsSign(
            _p('t:message f:$from d:X1SELF ts:2026-10-15_09:40:00 r:$target '
                'remove:$kind'),
            _d);

    setUp(() {
      a.keyResolver = (c) => c == 'X1AAA' ? _pubOf(_d) : null;
      oid = xprsIdentifier(orig);
      edit = _p('t:message f:X1AAA d:X1SELF ts:2026-10-15_09:10:00 '
          'edit:$oid m:secret 2');
    });

    test('a verified withdrawal drops the original and its edits', () {
      a.admit(orig, bearer: 'ble', nowMs: 1000);
      a.admit(edit, bearer: 'ble', nowMs: 1000);
      a.flush(nowMs: 1000);
      expect(a.query(types: const ['message']), hasLength(2));
      a.admit(withdrawal('X1AAA', oid), bearer: 'ble', nowMs: 2000);
      a.flush(nowMs: 2000);
      final rows = a.query(types: const ['message']);
      expect(rows, hasLength(1), reason: 'only the withdrawal stays');
      expect(rows.single['wire'], contains('remove:message'));
      expect(rows.single['wire'], isNot(contains('secret')));
    });

    test('a replayed original or edit does not bring the text back', () {
      a.admit(withdrawal('X1AAA', oid), bearer: 'ble', nowMs: 1000);
      a.admit(orig, bearer: 'ble', nowMs: 1000);
      a.admit(edit, bearer: 'ble', nowMs: 1000);
      a.flush(nowMs: 1000);
      a.admit(orig, bearer: 'ble', nowMs: 2000);
      a.flush(nowMs: 2000);
      final rows = a.query(types: const ['message']);
      expect(rows, hasLength(1));
      expect(rows.single['wire'], contains('remove:message'));
    });

    test('an unsigned or foreign withdrawal destroys nothing', () {
      a.admit(orig, bearer: 'ble', nowMs: 1000);
      a.admit(_p('t:message f:X1AAA d:X1SELF ts:2026-10-15_09:40:00 r:$oid '
              'remove:message'),
          bearer: 'ble', nowMs: 1000);
      a.keyResolver = (c) => _pubOf(_d);
      a.admit(withdrawal('X1BBB', oid), bearer: 'ble', nowMs: 1000);
      a.flush(nowMs: 1000);
      expect(
          a.query(types: const ['message']).where(
              (r) => (r['wire'] as String).contains('m:secret')),
          hasLength(1));
    });
  });

  test('a moderator removal drops the group message and its edit', () {
    final g = XprsGroups.instance;
    final prior = g.keyResolver;
    final adm = TestPerson('X1ADMN');
    g.keyResolver = (c) => c == adm.call ? adm.pub : null;
    final group = TestGroup.found(adm,
        nowMs: DateTime.utc(2026, 10, 1).millisecondsSinceEpoch);
    final gc = group.call;
    try {
      final msg = _p('t:message f:X1AAA d:$gc ts:2026-10-15_09:00:00 m:abuse');
      final id = xprsIdentifier(msg);
      final edit = _p('t:message f:X1AAA d:$gc ts:2026-10-15_09:05:00 '
          'edit:$id m:abuse 2');
      a.admit(msg, bearer: 'ble', nowMs: 1000);
      a.admit(edit, bearer: 'ble', nowMs: 1000);
      a.flush(nowMs: 1000);
      expect(a.query(types: const ['message']), hasLength(2));
      final act = group.act('r:$id remove:message', '2026-10-15_10:00:00');
      expect(g.offer(act, nowMs: DateTime.utc(2026, 10, 16).millisecondsSinceEpoch),
          isTrue);
      expect(a.query(types: const ['message']), isEmpty);
      a.admit(msg, bearer: 'ble', nowMs: 2000);
      a.flush(nowMs: 2000);
      expect(a.query(types: const ['message']), isEmpty,
          reason: 'a replay does not bring it back');
    } finally {
      g.keyResolver = prior;
      g.forget('X5A3F2');
    }
  });
}
