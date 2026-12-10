// A details field that declares `"empty": ""` shows nothing when it has
// nothing; one that declares no empty text gets the generic line.
//
// Devices' settings forms each end with a "Now" block that is empty until
// something happens; every one of them said "Nothing to show" (in the
// phone's language) under the Save button (2026-12-10).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/widgets/details_field.dart';

void main() {
  Future<void> pump(WidgetTester tester, String? empty) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: DetailsField(sections: const [], emptyText: empty)),
    ));
  }

  testWidgets('declared empty: no text at all', (tester) async {
    await pump(tester, '');
    expect(find.byType(Text), findsNothing);
  });

  testWidgets('its own empty text is shown', (tester) async {
    await pump(tester, 'Not asked yet');
    expect(find.text('Not asked yet'), findsOneWidget);
  });

  testWidgets('nothing declared: the generic line', (tester) async {
    await pump(tester, null);
    expect(find.byType(Text), findsOneWidget);
  });
}
