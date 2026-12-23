/*
 * app_exit — the person asked XPRS to stop, completely.
 *
 * Closing the window is not that on Android: the background service is
 * START_STICKY, and the mesh, the archive and the hubs keep running behind
 * the notification by design. Exit is the one way out:
 *
 *   1. write what the archive holds in memory (it files its rows in batches,
 *      so the last few seconds of received packets would otherwise be lost);
 *   2. stop the background service, so Android does not bring it back;
 *   3. end the process.
 *
 * Not offered on the web: a browser tab is closed by the browser
 * (app_exit_web.dart).
 */
import 'dart:io' show Platform, Process, ProcessStartMode, exit, pid;

import 'package:xprs_core/src/services/log_service.dart';
import 'package:xprs_core/src/services/mesh/mesh_store.dart';
import 'package:xprs_core/src/services/people/xprs_people.dart';
import 'package:xprs_core/src/services/xprs/xprs_archive.dart';

import '../wapp/android_foreground_service.dart';

Future<void> exitApp() async {
  LogService.instance.add('app: exit requested by the person');
  await _writeWhatIsHeld();
  await AndroidForegroundService.instance.shutdown();
  await AndroidForegroundService.instance.radioOff();
  exit(0);
}

/// Whether [restartApp] works on this system.
bool get canRestartApp =>
    Platform.isAndroid || Platform.isLinux || Platform.isWindows;

/// End this process and start XPRS again, as the profile change needs
/// (lib/profile/profile_restart.dart). What is held in memory is written
/// first, as for an exit.
Future<void> restartApp() async {
  LogService.instance.add('app: restarting');
  await _writeWhatIsHeld();
  if (Platform.isAndroid) {
    await AndroidForegroundService.instance.radioOff();
    // RestartActivity ends this process from its own. Refused (it never was
    // in the foreground, where the person is), the app just closes: the next
    // start opens the chosen profile.
    if (await AndroidForegroundService.instance.restartApp()) return;
    await AndroidForegroundService.instance.shutdown();
    exit(0);
  }
  try {
    await _startAfterThisOne();
  } catch (e) {
    LogService.instance.add('app: the next start could not be set up: $e');
  }
  exit(0);
}

/// Desktop: a small shell waits for this process to go and starts the same
/// program. Not started directly: two at once would hold the same stores.
Future<void> _startAfterThisOne() async {
  final exe = Platform.resolvedExecutable;
  if (Platform.isWindows) {
    // The path goes by the environment, so no quoting can break it.
    await Process.start(
      'powershell',
      [
        '-NoProfile', '-WindowStyle', 'Hidden', '-Command', //
        'Wait-Process -Id $pid -ErrorAction SilentlyContinue; '
            r'Start-Process -FilePath $env:XPRS_RESTART',
      ],
      environment: {'XPRS_RESTART': exe},
      mode: ProcessStartMode.detached,
    );
    return;
  }
  await Process.start(
    'sh',
    [
      '-c',
      r'n=0; while kill -0 "$1" 2>/dev/null && [ $n -lt 100 ]; '
          r'do sleep 0.1; n=$((n+1)); done; exec "$2"',
      'sh', '$pid', exe, //
    ],
    mode: ProcessStartMode.detached,
  );
}

/// The rows the stores gather in memory, on disk before the process ends.
Future<void> _writeWhatIsHeld() async {
  try {
    await XprsArchive.instance
        .flushNow()
        .timeout(const Duration(seconds: 3), onTimeout: () {});
  } catch (_) {}
  try {
    MeshStore.instance.commitNow();
  } catch (_) {}
  try {
    XprsPeople.instance.flush();
  } catch (_) {}
}
