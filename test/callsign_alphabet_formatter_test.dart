import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/profile/callsign_picker.dart';

TextEditingValue _v(String t) =>
    TextEditingValue(text: t, selection: TextSelection.collapsed(offset: t.length));

void main() {
  test('a character no callsign holds is dropped and named', () {
    String? said;
    final f = CallsignAlphabetFormatter(onRefused: (c) => said = c);
    final out = f.formatEditUpdate(_v('X2'), _v('X2B'));
    expect(out.text, 'X2');
    expect(said, 'B');
  });

  test('each refused character is named once, upper-cased', () {
    String? said;
    final f = CallsignAlphabetFormatter(onRefused: (c) => said = c);
    final out = f.formatEditUpdate(_v(''), _v('o1bOk'));
    expect(out.text, 'k');
    expect(said, 'O, 1, B');
  });

  test('0 and 8 are callsign characters; a good key clears the message', () {
    String? said = 'B';
    final f = CallsignAlphabetFormatter(onRefused: (c) => said = c);
    final out = f.formatEditUpdate(_v('X'), _v('X08'));
    expect(out.text, 'X08');
    expect(said, '');
  });
}
