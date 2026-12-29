// The `xprs` command in a terminal: `xprs x1watt@xprs.chat` opens the
// terminal door of a station, as `ssh` does (docs/plan-ssh.md, F). The
// desktop bundle carries this program beside the window program, which hands
// a launch with a callsign or a station over to it (linux/runner/main.cc).
//
// Plain Dart, no Flutter: compiled to an executable by tool/build_cli.sh.
import 'dart:io';

import 'package:wapp_host/wapp_host.dart' show moduleChildMain;
import 'package:xprs_core/src/services/terminal/client/xprs_command_io.dart';
import 'package:xprs_core/src/services/terminal/client/xprs_self_update_io.dart';

import 'torrents_wapp.dart';

Future<void> main(List<String> args) async {
  const version = String.fromEnvironment('XPRS_VERSION');
  final code = await XprsCommand(
          programVersion: version,
          torrentsWapp: (desk) => openTorrents(desk, XprsCommand.defaultDataDir()),
          module: moduleChildMain,
          // Named by the build of a package that nothing else updates.
          updates: XprsSelfUpdate.of(
              const String.fromEnvironment('XPRS_PACKAGE'),
              version,
              XprsCommand.defaultDataDir()))
      .run(args);
  await stdout.flush();
  exit(code);
}
