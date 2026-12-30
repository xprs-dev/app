/*
 * The Torrents wapp for the person at this computer, in `xprs torrents` and in
 * `xprs-server torrents` (app/docs/plan-torrents-terminal.md 6): its module in a
 * process of its own, its questions answered by the core.
 */
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xprs_core/src/services/collections/hal_collections_io.dart';
import 'package:xprs_core/src/services/collections/torrent_desk_io.dart';
import 'package:xprs_core/src/services/wapps/text/text_wapp.dart';

import 'module_process.dart';
import 'module_wire.dart';
import 'text_wapp_host.dart';
import 'wapp_package.dart';

const Map<String, Shape> _calls = {
  'collections': 'so>i',
  // Not in a terminal: nothing is posted or attached from here.
  'xprs_post': 'sz>i', 'media_put_file': 'sz>i', 'media_meta': 'so>i',
};
const Map<String, int> _fixed = {'xprs_post': -1, 'media_put_file': -1, 'media_meta': -1};

/// Opens it for [desk]. [packages]: where it may come from, as `.wapp` files;
/// the newest is taken: a program that was updated brings a newer one than was
/// put there once.
Future<TextWapp> openTorrentsWapp(TorrentDesk desk, Iterable<Uint8List> packages) {
  Uint8List? best;
  for (final b in packages) {
    if (best == null || WappPackage.newer(WappPackage.versionOf(b), WappPackage.versionOf(best))) {
      best = b;
    }
  }
  if (best == null) throw StateError('the Torrents wapp did not come with this program');
  return HostedTextWapp.open(
    WappPackage.read(ZipDecoder().decodeBytes(best)),
    name: 'torrents',
    calls: _calls,
    fixed: _fixed,
    topics: const {'core.collections'},
    answer: (call, args, blob) {
      if (call != 'collections') return const Answer(-1);
      final Object? q;
      try {
        q = jsonDecode('${args[0]}');
      } catch (_) {
        return const Answer(-1);
      }
      if (q is! Map<String, dynamic>) return const Answer(-1);
      final r = halCollectionsRequest(q, desk: desk);
      return switch (r.value) {
        null => Answer(r.code),
        final String done => Answer.text(done), // an answer kept as it was written
        final v => Answer.text(jsonEncode(v)),
      };
    },
  );
}
