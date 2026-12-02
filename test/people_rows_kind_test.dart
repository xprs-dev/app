// People rows that are things, not people: a file manager's list.
//
// The Collections wapp drew its folders and files as grey glyphs on a list
// that read like a contact book. A row may now name a `tint` (its icon sits
// in a rounded tile of that colour, as kinds of file do in a file manager)
// and `chevron` (it opens a level: a folder). Rows without them are drawn as
// before.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/widgets/people_view_field.dart';

void main() {
  Future<void> pump(WidgetTester tester, List<Map<String, dynamic>> items) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PeopleViewField(
          fieldName: 'c_items',
          sections: [
            {'title': 'Files', 'items': items},
          ],
          headers: true,
          onTap: (_) {},
          onAction: (_, _) {},
        ),
      ),
    ));
    await tester.pump();
  }

  BoxDecoration? tileOf(WidgetTester tester, IconData icon) {
    final box = find.ancestor(of: find.byIcon(icon), matching: find.byType(Container)).first;
    return tester.widget<Container>(box).decoration as BoxDecoration?;
  }

  testWidgets('a tinted row draws its icon in a coloured tile', (tester) async {
    await pump(tester, [
      {'id': 'f:0', 'icon': 'movie', 'tint': 'red', 'title': 'talk1.mp4', 'subtitle': 'Video · 20.0 kB'},
    ]);
    expect(find.text('talk1.mp4'), findsOneWidget);
    final deco = tileOf(tester, Icons.movie_outlined);
    expect(deco, isNotNull);
    expect(deco!.borderRadius, BorderRadius.circular(12));
    expect(tester.widget<Icon>(find.byIcon(Icons.movie_outlined)).color, const Color(0xFFE5534B));
  });

  testWidgets('a folder row shows a chevron; a file row does not', (tester) async {
    await pump(tester, [
      {'id': 'd:Slides', 'icon': 'folder', 'tint': 'amber', 'chevron': true, 'title': 'Slides'},
      {'id': 'f:0', 'icon': 'movie', 'tint': 'red', 'title': 'talk1.mp4'},
    ]);
    expect(find.byIcon(Icons.chevron_right), findsOneWidget);
  });

  testWidgets('an unknown tint keeps the plain icon', (tester) async {
    await pump(tester, [
      {'id': 'f:0', 'icon': 'movie', 'tint': 'octarine', 'title': 'x.mp4'},
    ]);
    expect(find.byIcon(Icons.movie_outlined), findsOneWidget);
    expect(tester.widget<Icon>(find.byIcon(Icons.movie_outlined)).size, 30);
  });

  testWidgets('row buttons show the icon they name, not "..."', (tester) async {
    await pump(tester, [
      {
        'id': 's:1',
        'icon': 'movie',
        'title': 'closing.mp4',
        'buttons': [
          {'icon': 'check', 'action': 's_accept'},
          {'icon': 'close', 'action': 's_refuse'},
        ],
      },
    ]);
    expect(find.byIcon(Icons.more_horiz), findsNothing);
    expect(find.byIcon(Icons.check), findsOneWidget);
    expect(find.byIcon(Icons.close), findsOneWidget);
  });

  testWidgets('a row with work in hand shows its progress as a bar', (tester) async {
    await pump(tester, [
      {'id': '0', 'icon': 'folder', 'tint': 'blue', 'title': 'Big films',
       'subtitle': 'Making it: 7 of 13 files read  ·  51%', 'progress': 0.51},
      {'id': '1', 'icon': 'folder', 'tint': 'blue', 'title': 'Club archive', 'subtitle': '7 files'},
    ]);
    final bars = tester.widgetList<LinearProgressIndicator>(find.byType(LinearProgressIndicator));
    expect(bars.length, 1, reason: 'only the row being worked on');
    expect(bars.single.value, 0.51);
  });
}
