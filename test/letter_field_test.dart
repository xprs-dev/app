import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/widgets/letter_field.dart';

void main() {
  final said = <(String, String)>[];
  Future<void> pump(WidgetTester tester, Map<String, dynamic> v) =>
      tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: LetterField(
              value: v,
              iconFor: (_) => Icons.star,
              openCommand: 'm_att',
              onCommand: (c, id) => said.add((c, id)),
            ),
          ),
        ),
      ));

  setUp(said.clear);

  testWidgets('who wrote it, once; the address beside a name', (tester) async {
    await pump(tester, {
      'subject': 'Lunch?', 'name': 'Ann', 'address': 'ann@example.org',
      'time': '18:35', 'line': 'to x1me@xprs.chat', 'text': 'At nine?',
    });
    expect(find.text('Lunch?'), findsOneWidget);
    expect(find.text('Ann'), findsOneWidget);
    expect(find.text('ann@example.org'), findsOneWidget);
    expect(find.text('At nine?'), findsOneWidget);
    await pump(tester, {'address': 'ann@example.org', 'text': 'x'});
    expect(find.text('ann@example.org'), findsOneWidget);
  });

  testWidgets('the quoted letter is folded until asked for', (tester) async {
    await pump(tester, {
      'address': 'a@b.org',
      'text': 'Yes.\n\nOn 22 Dec, Ann wrote:\n> Shall we meet?',
    });
    expect(find.textContaining('Shall we meet?'), findsNothing);
    await tester.tap(find.text('Show quoted text'));
    await tester.pump();
    expect(find.textContaining('Shall we meet?'), findsOneWidget);
  });

  testWidgets('a file, the actions and a large mail say what was tapped',
      (tester) async {
    await pump(tester, {
      'address': 'a@b.org', 'text': '',
      'fetch': {'label': 'Download, 3 MB', 'command': 'm_download'},
      'files': [{'id': '1', 'name': 'plan.pdf', 'detail': '120 KB'}],
      'actions': [
        {'command': 'm_reply', 'label': 'Reply', 'icon': 'reply'},
        {'command': 'm_forward', 'label': 'Forward', 'icon': 'forward'},
      ],
    });
    await tester.tap(find.text('plan.pdf'));
    await tester.tap(find.text('Download, 3 MB'));
    await tester.tap(find.text('Forward'));
    expect(said, [('m_att', '1'), ('m_download', ''), ('m_forward', '')]);
  });

  testWidgets('a letter is not markdown, and one of ours is', (tester) async {
    await pump(tester, {'address': 'a@b.org', 'text': '2 * 3 * 4 and **so**'});
    expect(find.text('2 * 3 * 4 and **so**'), findsOneWidget);
    await pump(tester, {'address': 'a@b.org', 'text': '**so**', 'markdown': true});
    expect(find.textContaining('**', findRichText: true), findsNothing);
  });
}
