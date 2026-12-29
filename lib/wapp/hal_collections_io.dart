/*
 * hal_collections, the host side: one JSON request against the collections
 * on this device (XprsCollectionShelf, docs/plan-collections-impl.md §4.2).
 * Behind a conditional import (hal_collections_stub.dart on the web): the
 * collections read zx archives, which the web build does not compile.
 */
import 'dart:async';

import 'package:xprs_core/src/services/collections/collection_follow_io.dart';
import 'package:reticulum/reticulum.dart' show PieceOrder;
import 'package:xprs_core/src/services/collections/collection_ref.dart';
import 'package:xprs_core/src/services/collections/collection_shelf_io.dart';
import 'package:xprs_core/src/services/collections/xprs_keep_for.dart';
import 'package:xprs_core/src/services/preferences_service.dart';

/// What a request asks: [value] to write back (a list, a map, an answer), or
/// only [code] (0 queued, -1 malformed, -3 not ready).
({int code, Object? value}) halCollectionsRequest(Map<String, dynamic> req) {
  final shelf = XprsCollectionShelf.instance;
  final follows = XprsCollectionFollows.instance;
  String s(String k) => (req[k] ?? '').toString();
  final tag = s('req');
  String key() => '${s('id')}|${s('prefix')}';
  const queued = (code: 0, value: null);
  switch (s('op')) {
    case 'list':
      return (code: 0, value: [for (final r in shelf.list()) r.toJson()]);
    case 'caps':
      // Every host makes collections: the host's picker (fs.pick) reaches a
      // phone's folders too, asking for the access it needs.
      return (code: 0, value: const {'write': true});
    case 'result':
      final r = shelf.takeResult(tag);
      return r == null ? (code: -3, value: null) : (code: 0, value: r);
    case 'create':
      shelf.create(tag, s('name'), s('folder'), private: s('private') == 'true');
      return queued;
    case 'add':
      shelf.add(tag, s('id'), s('from'), at: s('at'));
      return queued;
    case 'browse':
      shelf.browse(tag, s('id'), s('prefix'));
      return queued;
    case 'describe':
      shelf.describe(tag, s('id'), s('path'), sha: s('sha'));
      return queued;
    // A torrent's reference to a path in it, and where one leads
    // (collection_ref.dart): written and read by the same best match.
    case 'reference':
      shelf.reference(tag, s('id'), s('path'), version: s('version') == '1');
      return queued;
    // What an address names (ref), at once: {x6, whole?, place, here}; -4
    // when it is none.
    case 'read':
      final r = shelf.readRef(s('ref'));
      return r == null ? (code: -4, value: null) : (code: 0, value: r);
    case 'resolve':
      shelf.resolve(tag, s('id'), s('ref'));
      return queued;
    // Torrents and files of others, by words ('q'), at the archives.
    case 'find':
      if (s('q').isEmpty) break;
      shelf.find(tag, s('q'));
      return queued;
    // What a picture in a torrent looks like, as a question for 'find'.
    case 'likeness':
      if (s('id').isEmpty || s('path').isEmpty) break;
      shelf.likeness(tag, s('id'), s('path'));
      return queued;
    case 'search':
      shelf.search(tag, s('id'), s('q'));
      return queued;
    // What a file of an own collection is: title, description, tags
    // (comma-separated), in a new signed version.
    case 'describe_as':
      if (s('id').isEmpty || s('path').isEmpty) break;
      shelf.describeAs(tag, s('id'), s('path'),
          title: s('title'),
          description: s('description'),
          tags: s('tags').split(','));
      return queued;
    // What this device shares and what it cost (CollectionStats).
    case 'stats':
      return (code: 0, value: shelf.stats());
    case 'open':
      shelf.open(tag, s('id'), s('path'), generation: int.tryParse(s('generation')) ?? 0);
      return queued;
    // A video or a song, played while the rest of it comes.
    case 'play':
      if (s('id').isEmpty || s('path').isEmpty) break;
      shelf.play(tag, s('id'), s('path'));
      return queued;
    // A file of a followed torrent, a folder of it ('path') or all of it
    // (no path), fetched from whoever has it; `order`: any | sequential,
    // `now`: before the others.
    case 'download':
      if (s('id').isEmpty) break;
      shelf.download(tag, s('id'), s('path'),
          order: s('order'), now: s('now') == 'true');
      return queued;
    // What is being fetched and what was, of one torrent ('id') or all.
    case 'downloads':
      return (
        code: 0,
        value: [
          for (final d in shelf.downloads.all)
            if (s('id').isEmpty || d.x6 == s('id')) d.view()
        ]
      );
    // One of them by its hash ('sha').
    case 'download_pause':
      shelf.downloads.pause(s('sha'));
      return queued;
    case 'download_resume':
      shelf.downloads.resume(s('sha'));
      return queued;
    case 'download_remove':
      unawaited(shelf.downloads
          .remove(s('sha'), deleteFile: s('file') == 'true')
          .then((_) => shelf.note(tag, null)));
      return queued;
    case 'download_order':
      shelf.downloads.setOrder(
          s('sha'),
          s('order') == 'sequential'
              ? PieceOrder.sequential
              : PieceOrder.any);
      return queued;
    case 'follow':
      // An X6 needs no holder: the core asks the archivers where it is.
      if (s('id').isEmpty || (s('holder').isEmpty && !s('id').toUpperCase().startsWith('X6'))) break;
      // The whole address (what `read` said), so no other key gets in.
      final whole = parseTorrentRef(s('whole'));
      unawaited(follows.follow(s('id'), s('holder').toUpperCase(),
          key: whole?.key ?? '',
          prefix: s('prefix'),
          name: s('name'),
          private: s('private') == 'true',
          // Followed privately: this device gives nothing of it to others.
          alone: s('alone').isEmpty ? null : s('alone') == 'true',
          unsure: s('private') == 'unsure',
          mode: CollectionFetchMode.values.firstWhere((m) => m.name == s('mode'),
              orElse: () => CollectionFetchMode.notify)));
      return queued;
    case 'keep':
      if (s('id').isEmpty || s('holder').isEmpty) break;
      unawaited(shelf.keep(s('id'), s('holder').toUpperCase()));
      return queued;
    case 'unfollow':
      unawaited(shelf.unfollow(key()));
      return queued;
    case 'ask':
      unawaited(follows.askNow(key()));
      return queued;
    case 'clear':
      unawaited(follows.clearNews(key()));
      return queued;
    case 'mode':
      final m = CollectionFetchMode.values.where((m) => m.name == s('mode')).firstOrNull;
      if (m == null) break;
      unawaited(follows.setMode(key(), m));
      return queued;
    // Follow privately, or like everything else ('on').
    case 'alone':
      unawaited(shelf.setAlone(key(), s('on') == 'true'));
      return queued;
    // Where the copies are, asked now: {of, here:{whole,files}, rows:[{call,
    // whole?,files?,away?,answer?}]}.
    case 'copies':
      if (s('id').isEmpty) break;
      shelf.copies(tag, s('id'));
      return queued;
    // Ask a device to keep a whole copy ('on'), or to give it up.
    case 'keep_on':
      if (s('id').isEmpty || s('device').isEmpty) break;
      shelf.askKeep(tag, s('id'), s('device'), on: s('on') != 'false');
      return queued;
    // What this device gives to others: read, or set with 'mb', 'on', or
    // 'call' and 'gb' (0 takes it back).
    case 'sharing':
      final p = PreferencesService.instanceSync;
      if (p == null) return (code: -3, value: null);
      final mb = int.tryParse(s('mb')), gb = double.tryParse(s('gb').replaceAll(',', '.'));
      if (mb != null) p.torrentHostMb = mb;
      if (s('on').isNotEmpty) p.xprsHosting = s('on') == 'true';
      if (s('call').isNotEmpty && gb != null) {
        XprsKeepFor.instance.allow(s('call'), (gb * 1000000000).round());
      }
      if (mb != null || s('on').isNotEmpty) shelf.hostAll();
      return (code: 0, value: {
        'on': p.xprsHosting,
        'mb': p.torrentHostMb,
        'used': [for (final d in shelf.downloads.all) if (d.hosted) d.have].fold<int>(0, (n, x) => n + x),
        'kept': [
          for (final r in shelf.list())
            if (r.keptFor.isNotEmpty) {'id': r.id, 'name': r.name, 'for': r.keptFor, 'bytes': r.hosted}
        ],
        'allowed': [
          for (final e in XprsKeepFor.instance.allowed.entries) {'call': e.key, 'bytes': e.value}
        ],
      });
    case 'forget':
      unawaited(shelf.forget(s('id')));
      return queued;
    case 'cancel':
      shelf.cancel(s('id'));
      return queued;
    // Submissions (plan-collections §2b.3).
    case 'submissions':
      return (code: 0, value: shelf.submissions(s('id')));
    case 'submit':
      if (s('id').isEmpty || s('ref').isEmpty) break;
      unawaited(shelf.submit(s('id'), s('ref'), int.tryParse(s('size')) ?? 0,
          s('name'), s('at'), s('note')));
      return queued;
    case 'accept':
      shelf.accept(tag, s('id'), s('sub'));
      return queued;
    case 'refuse':
      unawaited(shelf.refuse(s('id'), s('sub')));
      return queued;
    // Moderators of an own collection (plan-collections §2b.2).
    case 'moderators':
      return (code: 0, value: shelf.moderators(s('id')));
    case 'appoint':
      unawaited(shelf.appoint(s('id'), s('who')).then((e) => shelf.note(tag, e)));
      return queued;
    case 'dismiss':
      unawaited(shelf.dismiss(s('id'), s('who')));
      return queued;
    // Who an own private collection is shared with (plan-collections §2e).
    case 'members':
      return (code: 0, value: shelf.members(s('id')));
    case 'invite':
      if (s('id').isEmpty || s('who').isEmpty) break;
      unawaited(shelf.invite(s('id'), s('who'), under: s('under')).then((e) => shelf.note(tag, e)));
      return queued;
    case 'uninvite':
      unawaited(shelf.removeMember(s('id'), s('who')));
      return queued;
    case 'answer':
      unawaited(shelf.answerAsked(s('id'), s('yes') == 'true'));
      return queued;
    // Who sees an own collection, changed after it was made: `private`
    // true or false. Answers [req] with `{}` or `{error}`.
    case 'privacy':
      if (s('id').isEmpty) break;
      unawaited(shelf.setPrivate(s('id'), s('private') == 'true').then((e) => shelf.note(tag, e)));
      return queued;
    // Where an own collection's files come from on this device.
    case 'sources':
      return (code: 0, value: shelf.sources(s('id')));
    // Look at its sources again: new and changed files are listed.
    // `asked`: its owner tapped Refresh (whatever its size, however lately).
    case 'rescan':
      if (s('id').isEmpty) break;
      unawaited(shelf.rescan(s('id'), asked: s('asked') == 'true'));
      return queued;
  }
  return (code: -1, value: null);
}
