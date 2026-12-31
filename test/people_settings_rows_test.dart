// A row that is a setting shows whether it is on; of a choice, one is marked.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/widgets/people_view_field.dart';

void main() {
  testWidgets('a switch is a switch, a choice has one mark, and both report the row', (tester) async {
    final tapped = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PeopleViewField(
          fieldName: 'f',
          inline: true,
          sections: const [
            {
              'title': 'Protocols',
              'items': [
                {'id': 'aprs', 'title': 'APRS', 'subtitle': 'Radio amateurs', 'switch': true},
                {'id': 'xprs', 'title': 'XPRS', 'subtitle': 'This network', 'switch': false},
              ],
            },
            {
              'title': 'Who may use it',
              'items': [
                {'id': 'me', 'title': 'Only me', 'chosen': true},
                {'id': 'all', 'title': 'Everybody', 'chosen': false},
              ],
            },
          ],
          onTap: tapped.add,
          onAction: (a, id) {},
        ),
      ),
    ));
    expect(tester.widgetList<Switch>(find.byType(Switch)).map((s) => s.value), [true, false]);
    expect(find.byIcon(Icons.radio_button_checked), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_unchecked), findsOneWidget);
    await tester.tap(find.byType(Switch).last);
    await tester.tap(find.text('APRS'));
    await tester.tap(find.text('Everybody'));
    expect(tapped, ['xprs', 'aprs', 'all']);
  });
}
