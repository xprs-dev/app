// A details item with `"md": true` is drawn as formatted text (the chat's
// renderer), so a wapp can show words somebody wrote as readers will see
// them: the Homepage wapp's preview of the home text.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/widgets/details_field.dart';
import 'package:xprs/wapp/geoui/widgets/xprs_md_text.dart';

void main() {
  Future<void> pump(WidgetTester tester, Map<String, dynamic> item) =>
      tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: DetailsField(sections: [
          {'title': 'Home', 'items': [item]}
        ])),
      ));

  testWidgets('md: formatted, the markers gone', (tester) async {
    await pump(tester, {'label': 'Home text', 'value': 'Hello **there**', 'md': true});
    expect(find.byType(XprsMdText), findsOneWidget);
    expect(find.textContaining('**', findRichText: true), findsNothing);
    expect(find.textContaining('there', findRichText: true), findsOneWidget);
  });

  testWidgets('without md: the value as written', (tester) async {
    await pump(tester, {'label': 'Home text', 'value': 'Hello **there**'});
    expect(find.byType(XprsMdText), findsNothing);
    expect(find.text('Hello **there**'), findsOneWidget);
  });
}
