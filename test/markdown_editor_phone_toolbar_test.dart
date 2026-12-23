// On a phone the formatting bar of the writing surface is ONE row, whole on
// the screen: three rows took a fifth of the screen from the text
// (2026-12-23). What is seldom used is under More.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/widgets/markdown_editor_field.dart';

void main() {
  Future<void> pump(WidgetTester t, double width, {bool source = true}) async {
    t.view.physicalSize = Size(width, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MarkdownEditorField(
          value: 'Hello',
          onChanged: (_) {},
          pickImage: () async => null,
          fill: true,
          source: source,
        ),
      ),
    ));
    await t.pump();
  }

  for (final width in [360.0, 393.0]) {
    testWidgets('one row, all of it on a $width wide phone', (t) async {
      await pump(t, width);
      expect(t.takeException(), isNull);
      final bold = t.getRect(find.byIcon(Icons.format_bold));
      final more = t.getRect(find.byIcon(Icons.more_horiz));
      final undo = t.getRect(find.byIcon(Icons.undo));
      // One row: the last button is level with the first, and on the screen.
      expect(more.center.dy, moreOrLessEquals(bold.center.dy, epsilon: 1));
      expect(more.right, lessThanOrEqualTo(width));
      expect(undo.right, lessThanOrEqualTo(more.left + 1));
      // Not in the row: under More.
      expect(find.byIcon(Icons.format_strikethrough), findsNothing);
      expect(find.byIcon(Icons.format_list_numbered), findsNothing);
      expect(find.byIcon(Icons.redo), findsNothing);
      await t.tap(find.byIcon(Icons.more_horiz));
      await t.pumpAndSettle();
      expect(find.byIcon(Icons.format_strikethrough), findsOneWidget);
      expect(find.byIcon(Icons.format_list_numbered), findsOneWidget);
      expect(find.byIcon(Icons.redo), findsOneWidget);
    });
  }

  testWidgets('a wide screen keeps every button in its one row', (t) async {
    // Without the Markdown switch: its untranslated names are too long here.
    await pump(t, 1400, source: false);
    expect(find.byIcon(Icons.format_strikethrough), findsOneWidget);
    expect(find.byIcon(Icons.redo), findsOneWidget);
    expect(find.byIcon(Icons.more_horiz), findsNothing);
  });
}
