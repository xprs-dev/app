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
import 'package:xprs/profile/profile_storage.dart';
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

  test('what waits for a module comes in slices, and all of it comes',
      () async {
    final broker = WappEventBroker.instance;
    final was = WappEventBroker.ownTurns;
    WappEventBroker.ownTurns = true;
    addTearDown(() => WappEventBroker.ownTurns = was);
    final e = WappEngine(headless: true)
      ..setAppId('slow')
      ..grantedPermissions = HalPermission.all;
    await e.load(_module);
    e.init();
    for (var i = 0; i < 6; i++) {
      broker.publish('host', 'said', 'x');
    }
    final id = broker
        .registeredEngines()
        .firstWhere((id) => broker.queueDepth(id) == 6);
    // Each event costs 10 ms, more than a slice.
    final depths = <int>[];
    broker
      ..registerEngine('busy', onEvent: () {
        final sw = Stopwatch()..start();
        while (sw.elapsedMilliseconds < 10) {}
      })
      ..subscribe('busy', 'heard');
    WappEventBroker.ownTurns = false; // its cost falls inside the call
    while (broker.queueDepth(id) > 0) {
      await Future<void>.delayed(Duration.zero);
      depths.add(broker.queueDepth(id));
    }
    expect(depths.toSet(), containsAll([5, 4, 3, 2, 1, 0]),
        reason: 'one a turn: $depths');
    e.dispose();
    broker.unregisterEngine('busy');
  }, skip: ready ? false : 'needs WASM_RUN_DART_DYNAMIC_LIBRARY');

  test('settings set in an event are saved in the turn after it, and at the end',
      () async {
    final broker = WappEventBroker.instance;
    final was = WappEventBroker.ownTurns;
    addTearDown(() => WappEventBroker.ownTurns = was);
    final storage = MemoryProfileStorage();
    String onDisk() {
      final b = storage.readBytesSync('kv.json');
      return b == null ? '' : utf8.decode(b);
    }

    final e = WappEngine(headless: true)
      ..setAppId('saver')
      ..setStorage(storage)
      ..grantedPermissions = HalPermission.all;
    WappEventBroker.ownTurns = false;
    await e.load(_module);
    e.init();
    var n = 0;
    broker
      ..registerEngine('setter', onEvent: () {
        // Inside the event of the module, as its own host calls are.
        e.kvSet('n', '${++n}');
        WappEventBroker.ownTurns = true;
      })
      ..subscribe('setter', 'heard');
    addTearDown(() => broker.unregisterEngine('setter'));

    broker.publish('host', 'said', 'x');
    expect(n, 1);
    expect(e.kvGet('n'), '1', reason: 'readable at once');
    expect(onDisk(), '', reason: 'not in the turn of the event');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(onDisk(), '{"n":"1"}');

    WappEventBroker.ownTurns = false;
    broker.publish('host', 'said', 'x');
    expect(onDisk(), '{"n":"1"}');
    e.dispose();
    expect(onDisk(), '{"n":"2"}', reason: 'closed before its turn came');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(onDisk(), '{"n":"2"}');
  }, skip: ready ? false : 'needs WASM_RUN_DART_DYNAMIC_LIBRARY');
}
