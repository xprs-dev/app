/*
 * A disposed engine gives its address space back.
 *
 * Every wapp instance reserves 8 GiB of address space for its memory, and
 * wasm_run kept each instance's store until the process died. A phone has
 * about 512 GB: after a day of opening and closing pages the owner's Hotwav
 * could start no engine at all, and the Mesh page came up empty (wasm_run
 * README.xprs.md 3). Forty engines made and disposed must leave the process
 * about where it was; leaking, they would add 320 GB or fail to load.
 *
 * Needs the WASM runtime's native library, so it is skipped without it:
 *
 *   WASM_RUN_DART_DYNAMIC_LIBRARY=build/linux/arm64/release/bundle/lib/libwasm_run_dart.so \
 *   flutter test test/wapp_engine_dispose_test.dart
 */
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/hal_permissions.dart';
import 'package:xprs/wapp/wapp_engine.dart';

int _vmSizeKb() {
  final line = File('/proc/self/status')
      .readAsLinesSync()
      .firstWhere((l) => l.startsWith('VmSize:'));
  return int.parse(RegExp(r'\d+').firstMatch(line)!.group(0)!);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final wasm = File('../apps/mesh/app.wasm');
  final ready =
      Platform.environment['WASM_RUN_DART_DYNAMIC_LIBRARY'] != null &&
          wasm.existsSync() &&
          File('/proc/self/status').existsSync();
  const skip = 'needs WASM_RUN_DART_DYNAMIC_LIBRARY, ../apps/mesh/app.wasm '
      'and /proc';

  test('forty engines made and disposed leave the address space as it was',
      () async {
    final bytes = wasm.readAsBytesSync();
    // Mesh imports gated verbs; ungranted, its instance would not build.
    WappEngine make() => WappEngine(headless: true)
      ..setAppId('mesh')
      ..grantedPermissions = HalPermission.all;
    // The first one pays for the runtime itself (its thread pool, the
    // compiled code); the leak is measured from after it.
    final first = make();
    await first.load(bytes);
    first.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final before = _vmSizeKb();

    for (var i = 0; i < 40; i++) {
      final e = make();
      await e.load(bytes);
      e.dispose();
    }
    // The store is dropped on the runtime's own thread.
    await Future<void>.delayed(const Duration(milliseconds: 500));

    const reservationKb = 8 * 1024 * 1024; // 8 GiB, one instance's memory
    final grewKb = _vmSizeKb() - before;
    expect(grewKb, lessThan(2 * reservationKb),
        reason: 'grew ${grewKb ~/ 1024} MB over 40 engines: their instances '
            'were not freed');
  }, skip: ready ? false : skip);
}
