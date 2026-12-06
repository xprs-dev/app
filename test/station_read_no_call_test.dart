// Every hal_station_read request the HAL header documents without a `call`
// is one the host takes without one. Mesh 1.11.0 asked {"get":"active"},
// the host answered 0 bytes (no call, bad request), and the map showed
// nobody; the wapp's native tests ran against a mock and could not see it.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/wapp_engine.dart';

void main() {
  final header = File('../apps/hal/xprs_wasm_hal.h');

  test('the requests about no station are taken without a call', () {
    if (!header.existsSync()) {
      markTestSkipped('../apps is not checked out next to this repo');
      return;
    }
    final text = header.readAsStringSync();
    final forms = RegExp(r'\{"get":"(\w+)"[^}]*\}')
        .allMatches(text)
        .map((m) => m.group(1)!)
        .toSet();
    expect(forms, contains('active'));
    expect(WappEngine.stationReadNoCall, containsAll(forms));
  });
}
