// An inline people list is part of the page around it.
//
// Devices put a station's settings (eight rows) in a people field under its
// figures. The renderer gave every people field its own scroll, capped at
// 460 pixels, inside the page's scroll: the last row (Check-in) was cut off
// and the section title was not drawn. A field that says `"inline": true`
// is drawn whole, title included, and scrolls with the page.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/widgets/people_view_field.dart';

void main() {
  final rows = [
    for (var i = 0; i < 12; i++) {'id': 'r$i', 'icon': 'settings', 'title': 'Row $i', 'subtitle': 'how it is set'},
  ];

  Future<void> pump(WidgetTester tester, {required bool inline}) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: Column(children: [
            if (inline)
              PeopleViewField(
                fieldName: 'st_settings',
                sections: [{'title': 'Settings', 'items': rows}],
                inline: true,
                onTap: (_) {},
                onAction: (_, _) {},
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 460),
                child: PeopleViewField(
                  fieldName: 'st_settings',
                  sections: [{'title': 'Settings', 'items': rows}],
                  onTap: (_) {},
                  onAction: (_, _) {},
                ),
              ),
          ]),
        ),
      ),
    ));
    await tester.pump();
  }

  testWidgets('inline: every row and the title are built, with no list of its own', (tester) async {
    await pump(tester, inline: true);
    expect(find.text('SETTINGS'), findsOneWidget);
    for (var i = 0; i < 12; i++) {
      expect(find.text('Row $i', skipOffstage: false), findsOneWidget);
    }
    expect(find.byType(ListView), findsNothing);
  });

  testWidgets('inline with nothing to show takes no room', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PeopleViewField(
          fieldName: 'st_settings',
          sections: const [],
          inline: true,
          emptyText: 'Nothing here',
          onTap: (_) {},
          onAction: (_, _) {},
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('Nothing here'), findsNothing);
  });

  testWidgets('not inline: still a bounded list of its own', (tester) async {
    await pump(tester, inline: false);
    expect(find.byType(ListView), findsOneWidget);
  });
}
