// The `xprs` command in a terminal: `xprs x1watt@xprs.chat` opens the
// terminal door of a station, as `ssh` does (docs/plan-ssh.md, F). The
// desktop bundle carries this program beside the window program, which hands
// a launch with a callsign or a station over to it (linux/runner/main.cc).
//
// Plain Dart, no Flutter: compiled to an executable by tool/build_cli.sh.
import 'dart:io';

import 'package:xprs_core/src/services/terminal/client/xprs_command_io.dart';

Future<void> main(List<String> args) async {
  final code = await XprsCommand(
          programVersion: const String.fromEnvironment('XPRS_VERSION'))
      .run(args);
  await stdout.flush();
  exit(code);
}
