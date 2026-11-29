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

  testWidgets('Insert puts an example at the cursor, indented, its callback '
      'at the top once', (tester) async {
    var latest = '';
    const source = '#include "../sdk/bot.h"\n'
        '\n'
        'void on_message(msg_t *m)\n'
        '{\n'
        '}\n';
    final snippets = {
      'button': 'Insert',
      'title': 'Insert into the script',
      'groups': [
        {
          'name': 'Answer',
          'items': [
            {'label': 'Answer a message', 'about': 'Says it back.',
             'code': 'reply(m, "Hello!");'},
          ],
        },
        {
          'name': 'Web',
          'items': [
            {'label': 'Fetch a page', 'about': 'Asks a web address.',
             'top': 'static void got_page(int s, const char *b, int l, void *c)\n{\n}',
             'code': 'http_get("https://example.com/", got_page, 0);'},
          ],
        },
      ],
    };
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: CodeEditorField(
            fieldName: 's_code',
            label: '',
            languageId: 'c',
            initialValue: source,
            onChanged: (v) => latest = v,
            snippets: snippets,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // The cursor after the opening brace of on_message (line 4).
    final field = tester.widget<TextField>(find.byType(TextField));
    final brace = source.indexOf('{\n') + 1;
    field.controller!.selection = TextSelection.collapsed(offset: brace);
    await tester.pump();
    expect(find.text('Line 4'), findsOneWidget);

    await tester.tap(find.text('Insert'));
    await tester.pumpAndSettle();
    expect(find.text('Insert into the script'), findsOneWidget);
    await tester.tap(find.text('Answer a message'));
    await tester.pumpAndSettle();
    expect(latest, contains('{\n    reply(m, "Hello!");\n}'),
        reason: 'on its own line inside the braces, one step in');

    // The web example: the call at the cursor, its callback after #include.
    await tester.tap(find.text('Insert'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Web'));
    await tester.pumpAndSettle();
    // The previews are the chosen group's (a row's state is reused).
    Finder preview(String s) => find.byWidgetPredicate(
        (w) => w is RichText && w.text.toPlainText().contains(s));
    expect(preview('http_get('), findsOneWidget);
    expect(preview('reply(m, "Hello!");'), findsNothing);
    await tester.tap(find.text('Fetch a page'));
    await tester.pumpAndSettle();
    expect(latest, startsWith('#include "../sdk/bot.h"\n\nstatic void got_page('));
    expect(latest, contains('    reply(m, "Hello!");\n    http_get('));
    // Again: the callback is not added twice.
    await tester.tap(find.text('Insert'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Web'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fetch a page'));
    await tester.pumpAndSettle();
    expect('static void got_page('.allMatches(latest).length, 1);
    expect('http_get('.allMatches(latest).length, 2);
  });

  testWidgets('Insert on a one-line empty function goes inside its braces',
      (tester) async {
    var latest = '';
    const source = 'void setup(void) { }\nvoid on_stop(void) { }\n';
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: CodeEditorField(
            fieldName: 's_code',
            label: '',
            languageId: 'c',
            initialValue: source,
            onChanged: (v) => latest = v,
            snippets: const {
              'groups': [
                {
                  'name': 'Database',
                  'items': [
                    {'label': 'Make a table', 'code': 'db_exec("CREATE", 0);'},
                  ],
                },
              ],
            },
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    tester.widget<TextField>(find.byType(TextField)).controller!.selection =
        const TextSelection.collapsed(offset: 3);
    await tester.pump();
    await tester.tap(find.text('Insert'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Make a table'));
    await tester.pumpAndSettle();
    expect(latest,
        'void setup(void) {\n    db_exec("CREATE", 0);\n}\nvoid on_stop(void) { }\n');
    // Again, with the first still selected: it follows the first, whole.
    await tester.tap(find.text('Insert'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Make a table'));
    await tester.pumpAndSettle();
    expect(latest,
        'void setup(void) {\n    db_exec("CREATE", 0);\n    db_exec("CREATE", 0);\n}\n'
        'void on_stop(void) { }\n');
  });

  testWidgets('an error is said over the code, its line marked; a tap goes '
      'there', (tester) async {
    const source = 'void setup(void)\n{\n    nope\n}\n';
    Widget editor(Map<String, dynamic>? error) => MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CodeEditorField(
                fieldName: 's_code',
                label: '',
                languageId: 'c',
                initialValue: source,
                onChanged: (_) {},
                error: error,
              ),
            ),
          ),
        );
    await tester.pumpWidget(editor(null));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.error_outline), findsNothing);

    await tester.pumpWidget(
        editor({'line': 3, 'text': 'Line 3: undeclared nope'}));
    await tester.pumpAndSettle();
    expect(find.text('Line 3: undeclared nope'), findsOneWidget);
    final three = tester.widget<Text>(find.text('3'));
    expect(three.style?.color, Colors.white, reason: 'its number is marked');
    final ctrl = tester.widget<TextField>(find.byType(TextField)).controller!;
    expect(ctrl.selection.baseOffset, source.indexOf('    nope'),
        reason: 'the cursor goes to the line, as Turbo Pascal put it there');

    ctrl.selection = const TextSelection.collapsed(offset: 0);
    await tester.tap(find.text('Line 3: undeclared nope'));
    await tester.pumpAndSettle();
    expect(ctrl.selection.baseOffset, source.indexOf('    nope'));

    await tester.pumpWidget(editor(null));
    await tester.pumpAndSettle();
    expect(find.text('Line 3: undeclared nope'), findsNothing);
  });
}
