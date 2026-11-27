import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/launcher/auto_save_field.dart';

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  testWidgets('typing is kept once it pauses, once per burst', (t) async {
    final saved = <String>[];
    await t.pumpWidget(_host(AutoSaveField(initial: 'a', onSave: saved.add)));
    await t.enterText(find.byType(TextField), 'ab');
    await t.pump(const Duration(milliseconds: 500));
    await t.enterText(find.byType(TextField), 'abc');
    expect(saved, isEmpty);
    await t.pump(const Duration(milliseconds: 1100));
    expect(saved, ['abc']);
  });

  testWidgets('leaving the page keeps what was typed', (t) async {
    final saved = <String>[];
    await t.pumpWidget(_host(AutoSaveField(initial: '', onSave: saved.add)));
    await t.enterText(find.byType(TextField), 'host');
    await t.pumpWidget(_host(const SizedBox()));
    expect(saved, ['host']);
  });

  testWidgets('whileTyping false waits for Enter; a refusal is not kept',
      (t) async {
    final saved = <String>[];
    await t.pumpWidget(_host(AutoSaveField(
      initial: '',
      whileTyping: false,
      validate: (v) => v == 'bad' ? 'no' : null,
      onSave: saved.add,
    )));
    await t.enterText(find.byType(TextField), 'bad');
    await t.pump(const Duration(seconds: 3));
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    expect(saved, isEmpty);
    expect(find.text('no'), findsOneWidget);
    await t.enterText(find.byType(TextField), '/data');
    await t.pump(const Duration(seconds: 3));
    expect(saved, isEmpty);
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    expect(saved, ['/data']);
  });
}
