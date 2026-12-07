// A wapp asks to run with its page closed by declaring it in its manifest;
// the host reads the declaration and never a list of wapp names
// (architecture.md: a wapp declares, the host never compares its name).
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/hal_permissions.dart';

void main() {
  test('"background": true runs in the background by default', () {
    expect(wappRunsInBackground('{"id":"x","background":true}'), isTrue);
  });

  test('absent, false, a string or an unreadable manifest: only when asked', () {
    expect(wappRunsInBackground('{"id":"x"}'), isFalse);
    expect(wappRunsInBackground('{"background":false}'), isFalse);
    expect(wappRunsInBackground('{"background":"true"}'), isFalse);
    expect(wappRunsInBackground('not json'), isFalse);
    expect(wappRunsInBackground(null), isFalse);
  });
}
