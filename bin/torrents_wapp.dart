// Where `xprs torrents` finds the Torrents wapp and what runs its module.
import 'dart:io';

import 'package:wapp_host/wapp_host.dart';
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

/// The library that runs modules, beside this program.
void _library() {
  const name = 'libwasm_run_dart.so', env = 'WASM_RUN_DART_DYNAMIC_LIBRARY';
  final f = File('$_here/$name');
  if (!Platform.environment.containsKey(env) && f.existsSync()) {
    ModuleProcess.environment = {env: f.absolute.path};
  }
}

Future<TextWapp> openTorrents(TorrentDesk desk, String dataDir) async {
  _library();
  ModuleProcess.command = [...ThisProgram.now.command, 'torrents', '--module'];
  return openTorrentsWapp(desk, [
    for (final p in _places(dataDir))
      if (File(p).existsSync()) File(p).readAsBytesSync(),
  ]);
}
