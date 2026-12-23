// The permanent Android status line says the same number in the same words
// as the main page: stations active in the last 24 hours, never "reachable"
// (which the main page uses for the smaller number of stations in reach now).
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/android_foreground_service.dart';

import 'i18n_english.dart';

void main() {
  installEnglishForTest();

  test('the count is labelled as the last 24 hours', () {
    final label = AndroidForegroundService.labelFor('X1ABCD', 157);
    expect(label, 'Active as X1ABCD · 157 in 24 h');
    expect(label.contains('reachable'), isFalse);
  });

  test('nobody active: the callsign alone, and no button text', () {
    expect(AndroidForegroundService.labelFor('X1ABCD', 0), 'Active as X1ABCD');
  });
}
