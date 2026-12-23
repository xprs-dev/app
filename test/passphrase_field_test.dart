// The backup of the private keys takes only a strong passphrase.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/profile/passphrase_field.dart';

void main() {
  test('what is taken', () {
    expect(passphraseTaken('a'), isFalse);
    expect(passphraseTaken('Twelve char,1'), isTrue);
    expect(passphraseTaken('Zw\u00f6lf Zeichen, 1'), isTrue);
    expect(passphraseTaken(''), isTrue, reason: 'none: no backup, or plain');
    expect(passphraseTaken('old', before: 'old'), isTrue);
  });

  testWidgets('a weak one is said while it is typed', (tester) async {
    final c = TextEditingController();
    addTearDown(c.dispose);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: PassphraseField(controller: c, hint: 'x'))));
    InputDecoration d() =>
        tester.widget<TextField>(find.byType(TextField)).decoration!;
    expect(d().errorText, isNull);
    await tester.enterText(find.byType(TextField), 'weak');
    await tester.pump();
    expect(d().errorText, contains('12 characters or more'));
    await tester.enterText(find.byType(TextField), 'Strong enough, 1');
    await tester.pump();
    expect(d().errorText, isNull);
  });
}
