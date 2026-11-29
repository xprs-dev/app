// The code editor's line numbers stay with their lines: a long line scrolls
// sideways instead of wrapping, so every row of text is one line of the
// source and has its number (a wrapped line used to push every number
// after it out of step, and its second row had none).
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/editor/code_editor_field.dart';

void main() {
  testWidgets('a long line does not wrap; one number per line',
      (tester) async {
    final source = [
      'void setup(void)',
      '{ ${'reply(m, "a long line"); ' * 8}}',
      'void on_stop(void) {}',
    ].join('\n');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 300,
          child: SingleChildScrollView(
            child: CodeEditorField(
              fieldName: 's_code',
              label: '',
              languageId: 'c',
              initialValue: source,
              onChanged: (_) {},
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // The gutter: 1, 2, 3 -- and no fourth.
    for (final n in ['1', '2', '3']) {
      expect(find.text(n), findsOneWidget, reason: 'line $n has its number');
    }
    expect(find.text('4'), findsNothing);

    // The text: three rows, as many as lines, however narrow the box.
    final editable = tester.allRenderObjects.whereType<RenderEditable>().first;
    final rows = editable
        .getBoxesForSelection(TextSelection(
            baseOffset: 0, extentOffset: source.length))
        .map((b) => b.top.round())
        .toSet();
    expect(rows.length, 3, reason: 'the long line stays on one row');
  });
}
