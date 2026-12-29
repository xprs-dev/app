// The Torrents wapp for `xprs torrents`: the file the app installs, its module
// in a process of its own, its questions answered by the core for the person at
// this computer (docs/plan-torrents-terminal.md 6).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:wapp_host/wapp_host.dart';
import 'package:xprs_core/src/services/collections/hal_collections_io.dart';
import 'package:xprs_core/src/services/collections/torrent_desk_io.dart';
import 'package:xprs_core/src/services/wapps/text/text_wapp.dart';
import 'package:xprs_core/src/util/this_program_io.dart';

/// The folder of this program: the desktop bundle has it in `lib/`, Termux with
/// the runtime in `lib/xprs/`.
String get _here => ThisProgram.now.folder;

/// Where the wapp may lie: one the person put into the data folder of the
/// command, the one that came with the program.
List<String> _places(String dataDir) => [
      '$dataDir-command/wapps/collections.wapp',
      '$_here/collections.wapp',
      '$_here/../data/flutter_assets/assets/wapps/collections.wapp',
    ];

/// The newest of them: a program that was updated brings a newer one than was
/// put there once.
Uint8List _package(String dataDir) {
  Uint8List? best;
  for (final p in _places(dataDir)) {
    final f = File(p);
    if (!f.existsSync()) continue;
    final b = f.readAsBytesSync();
    if (best == null ||
        WappPackage.newer(WappPackage.versionOf(b), WappPackage.versionOf(best))) {
      best = b;
    }
  }
  if (best == null) throw StateError('the Torrents wapp did not come with this program');
  return best;
}

/// The library that runs modules, beside this program.
void _library() {
  const name = 'libwasm_run_dart.so', env = 'WASM_RUN_DART_DYNAMIC_LIBRARY';
  final f = File('$_here/$name');
  if (!Platform.environment.containsKey(env) && f.existsSync()) {
    ModuleProcess.environment = {env: f.absolute.path};
  }
}

const Map<String, Shape> _calls = {
  'collections': 'so>i',
  // Not in a terminal: nothing is posted or attached from here.
  'xprs_post': 'sz>i', 'media_put_file': 'sz>i', 'media_meta': 'so>i',
};
const Map<String, int> _fixed = {'xprs_post': -1, 'media_put_file': -1, 'media_meta': -1};

Future<TextWapp> openTorrents(TorrentDesk desk, String dataDir) async {
  _library();
  ModuleProcess.command = [...ThisProgram.now.command, 'torrents', '--module'];
  return HostedTextWapp.open(
    WappPackage.read(ZipDecoder().decodeBytes(_package(dataDir))),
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
