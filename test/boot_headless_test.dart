// The engine the boot receiver starts has no Activity, yet Android reports an
// implicit view on it, and its UI-only platform channels (SystemChrome and the
// rest of `flutter/platform`) never answer. An awaited call to one of them in
// main() before the first runApp parks boot forever: a rebooted phone said
// nothing on any radio until somebody opened the app (2026-12-07, TANK2).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('main() awaits no UI-only platform call before the first runApp', () {
    final src = File('lib/main.dart').readAsStringSync();
    final boot = src.indexOf('Future<void> _boot() async');
    final splash = src.indexOf('runApp(', boot);
    expect(boot, greaterThan(0));
    expect(splash, greaterThan(boot));
    final before = src.substring(boot, splash);
    expect(RegExp(r'await\s+SystemChrome\.').hasMatch(before), isFalse,
        reason: 'never answered on the boot engine: boot would stop here');
  });
}
