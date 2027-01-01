// A panel opened from the end of a long page begins at its top, and the page is where
// it was when the person comes back (the radio page on a phone, 2027-01-01).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/geoui_parser.dart';
import 'package:xprs/wapp/geoui/geoui_renderer.dart';

class _Bindings extends GeoUiBindings {
  @override
  dynamic getValue(String name) => '';
  @override
  void setValue(String name, dynamic v) {}
}

void main() {
  testWidgets('each screen scrolls by itself', (tester) async {
    tester.view
      ..physicalSize = const Size(360, 600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    String screen(String name) => '''
[{"\$":"screen","name":"$name","children":[${[
      for (var k = 0; k < 20; k++)
        '{"\$":"field","name":"$name$k","\$type":"string","label":"$name $k"${k == 0 ? ',"input":"number"' : ''}}'
    ].join(',')}]}]''';
    Future<void> show(String name) => tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: GeoUiScreenRenderer(
                screen: GeoUiParser(screen(name)).parse().firstScreen!, bindings: _Bindings()),
          ),
        ));
    double at() => tester.state<ScrollableState>(find.byType(Scrollable).first).position.pixels;

    await show('Radio');
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -700));
    await tester.pumpAndSettle();
    final was = at();
    expect(was, greaterThan(300));
    await show('Tune');
    await tester.pumpAndSettle();
    expect(at(), 0);
    expect(tester.widget<TextField>(find.byType(TextField).first).keyboardType,
        const TextInputType.numberWithOptions(decimal: true));
    await show('Radio');
    await tester.pumpAndSettle();
    expect(at(), was);
  });
}
