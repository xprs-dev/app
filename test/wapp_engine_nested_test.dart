/*
 * An engine never runs inside another engine's call.
 *
 * The broker wakes a listener the moment something is published, and a module
 * publishes from inside its own call. The WASM runtime holds a lock during a
 * call: a second module called then waits for it for good, on the thread that
 * draws. On a phone, a torrent opened by a link while a page of the same wapp
 * was open stopped the whole app (TANK2, 2026-12-28).
 *
 * Needs the WASM runtime's native library, as wapp_engine_dispose_test.dart.
 * The module listens to "said"; on `module_tick` it publishes "said", and on
 * each event it hears it publishes "heard".
 */
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/hal_permissions.dart';
import 'package:xprs/wapp/wapp_engine.dart';
import 'package:xprs_core/src/services/events/wapp_event_broker.dart';

final _module = base64Decode(
    'AGFzbQEAAAABFgRgAn9/AX9gBH9/f38Bf2AAAX9gAAACUgQDaGFsD2V2ZW50X3N1YnNjcmliZQAAA2hhbA1ldmVudF'
    '9wdWJsaXNoAAEDaGFsD2V2ZW50X2F2YWlsYWJsZQACA2hhbApldmVudF9yZWN2AAEDBQQDAgMDBAUBcAEBAQUDAQAC'
    'BggBfwFBkIgECwdWBQZtZW1vcnkCAAttb2R1bGVfaW5pdAAEF21vZHVsZV90aWNrX2ludGVydmFsX21zAAULbW9kdW'
    'xlX3RpY2sABhNtb2R1bGVfaGFuZGxlX2V2ZW50AAcKkwEEEQBBiIiAgABBBBCAgICAABoLBABBAAsZAEGIiICAAEEE'
    'QYCIgIAAQQEQgYCAgAAaC2ABAX8jgICAgABBIGsiACSAgICAAAJAEIKAgIAARQ0AA0AgAEEQakEQIABBEBCDgICAAB'
    'pBgoiAgABBBUGAiICAAEEBEIGAgIAAGhCCgICAAA0ACwsgAEEgaiSAgICAAAsLFAEAQYAICw14AGhlYXJkAHNhaWQA'
    'AF4EbmFtZQAKCW5lc3Qud2FzbQErCAADc3ViAQNwdWICBWF2YWlsAwNyY3YEBGluaXQFAm1zBgR0aWNrBwJldgcSAQ'
    'APX19zdGFja19wb2ludGVyCQoBAAcucm9kYXRhAH8JcHJvZHVjZXJzAQxwcm9jZXNzZWQtYnkBBWNsYW5nXzE5LjEu'
    'NS13YXNpLXNkayAoaHR0cHM6Ly9naXRodWIuY29tL2xsdm0vbGx2bS1wcm9qZWN0IGFiNGI1YTJkYjU4Mjk1OGFmMW'
    'VlMzA4YTc5MGNmZGI0MmJkMjQ3MjApAEkPdGFyZ2V0X2ZlYXR1cmVzBCsKbXVsdGl2YWx1ZSsPbXV0YWJsZS1nbG9i'
    'YWxzKw9yZWZlcmVuY2UtdHlwZXMrCHNpZ24tZXh0');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final ready = Platform.environment['WASM_RUN_DART_DYNAMIC_LIBRARY'] != null;

  test('what one module says from inside its call reaches the others after it',
      () async {
    var heard = 0;
    WappEventBroker.instance
      ..registerEngine('host', onEvent: () => heard++)
      ..subscribe('host', 'heard');
    final engines = [
      for (final id in ['one', 'two', 'three'])
        WappEngine(headless: true)
          ..setAppId(id)
          ..grantedPermissions = HalPermission.all
    ];
    for (final e in engines) {
      await e.load(_module);
      e.init();
    }
    // Without the guard over all engines this call never returns.
    engines.first.tick();
    expect(heard, 0, reason: 'nobody ran inside the call');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(heard, 3);
    for (final e in engines) {
      e.dispose();
    }
  }, skip: ready ? false : 'needs WASM_RUN_DART_DYNAMIC_LIBRARY');
}
