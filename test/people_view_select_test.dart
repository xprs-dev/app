// Picking several rows of a list (`$type:"selection"` on a people screen):
// a long press picks, and while anything is picked a tap picks too instead of
// opening the row.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/widgets/people_view_field.dart';

void main() {
  Widget list({
    required Set<String> picked,
    required void Function(String) onTap,
    void Function(String)? onSelect,
  }) => MaterialApp(
    home: Scaffold(
      body: PeopleViewField(
        fieldName: 'mails',
        headers: true,
        sections: const [
          {
            'title': 'Inbox',
            'items': [
              {'id': 'a1', 'title': 'alice@example.org', 'subtitle': 'Lunch', 'unread': true},
              {'id': 'b2', 'title': 'bob@example.net', 'subtitle': 'Hello', 'unread': false},
            ],
          },
        ],
        onTap: onTap,
        onAction: (_, _) {},
        selected: picked,
        onSelect: onSelect,
      ),
    ),
  );

  testWidgets('a long press picks; with nothing picked a tap opens', (t) async {
    final taps = <String>[], picks = <String>[];
    await t.pumpWidget(list(picked: const {}, onTap: taps.add, onSelect: picks.add));
    await t.tap(find.text('Lunch'));
    await t.longPress(find.text('Hello'));
    expect(taps, ['a1']);
    expect(picks, ['b2']);
  });

  testWidgets('while rows are picked a tap picks and a check is drawn', (t) async {
    final taps = <String>[], picks = <String>[];
    await t.pumpWidget(list(picked: const {'b2'}, onTap: taps.add, onSelect: picks.add));
    expect(find.byIcon(Icons.check), findsOneWidget);
    await t.tap(find.text('Lunch'));
    expect(taps, isEmpty);
    expect(picks, ['a1']);
  });

  testWidgets('without onSelect nothing is picked: a long press opens as before', (t) async {
    final taps = <String>[];
    await t.pumpWidget(list(picked: const {'b2'}, onTap: taps.add));
    expect(find.byIcon(Icons.check), findsNothing);
    await t.longPress(find.text('Hello'));
    expect(taps, ['b2']);
  });
}
