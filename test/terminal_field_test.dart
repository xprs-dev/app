// `$type:"terminal"`: the text screen of a wapp played on the main station.
// The screen never waits for the network (performance.md 8.45): with a
// station that never answers the page is drawn at once and says it is
// connecting; what the station writes is drawn as it comes; keys go up.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs_core/src/services/station/station_api.dart';
import 'package:xprs_core/src/services/terminal/station_text_client.dart';
import 'package:xprs/wapp/geoui/geoui_parser.dart';
import 'package:xprs/wapp/geoui/geoui_renderer.dart';
import 'package:xprs/wapp/geoui/widgets/terminal_field.dart';
import 'package:xprs/wapp/station_screen.dart';

void main() {
  Widget page(StationScreen link) => MaterialApp(
        home: Scaffold(body: SizedBox(width: 800, height: 600, child: TerminalField(link: link))),
      );

  String shown(WidgetTester t) => t
      .widgetList<RichText>(find.byType(RichText))
      .map((r) => r.text.toPlainText())
      .join('\n');

  testWidgets('a station that never answers: the page is drawn and says so', (t) async {
    final never = Completer<StationVisit?>();
    final link = StationScreen('Games',
        client: (s) => StationTextClient('games',
            onOut: s.wrote,
            onState: s.stateIs,
            visit: (_) => never.future,
            leave: (_) {},
            station: () => 'X3TEST',
            lock: () => '',
            uplinkUps: () => const Stream.empty()));
    await t.pumpWidget(page(link));
    await t.pump();
    await t.pump();
    expect(link.state, 'connecting');
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    // The box that raises the keyboard is there whatever the network does.
    expect(find.byType(TextField), findsOneWidget);
    link.dispose();
  });

  testWidgets('what the station writes is drawn; keys go up as a terminal sends them',
      (t) async {
    final typed = <String>[];
    late StationScreen link;
    link = StationScreen('Games',
        client: (s) => _Fake(typed, s));
    await t.pumpWidget(page(link));
    await t.pump();
    await t.pump();
    link.stateIs('open', '');
    link.wrote('\x1b[1;33mGREENHILL\x1b[0m\r\n  1. The forest\r\nYour choice: ');
    await t.pump();
    final text = shown(t);
    expect(text, contains('GREENHILL'));
    expect(text, contains('  1. The forest'));
    expect(find.byType(CircularProgressIndicator), findsNothing);

    // Every key goes up as it is typed; the box keeps nothing to show.
    await t.enterText(find.byType(TextField), '\u200b1');
    await t.enterText(find.byType(TextField), '\u200bs');
    // The backspace of a phone keyboard empties the box: it is a key too.
    await t.enterText(find.byType(TextField), '');
    await t.testTextInput.receiveAction(TextInputAction.send);
    await t.pump();
    expect(typed, ['1', 's', '\x7f', '\r']);
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text, '\u200b');
    // A letter the device sent for the game is named on the screen.
    link.saidTo('X1OTHER', 'h');
    expect(link.lastSaidWaits, isTrue);
    await t.pump();
    expect(find.textContaining('X1OTHER'), findsOneWidget);
    // No row of keys: the keyboard has the digits.
    expect(find.byType(InkWell), findsNothing);
    // The size the widget found was told to the station.
    expect(link.screen.cols, greaterThanOrEqualTo(60));
    link.dispose();
  });

  // On a phone (2026-12-28) the page moved up for the keyboard, the field
  // made itself taller for it, and the text ended far above the screen.
  testWidgets('a phone with its keyboard open shows the last line and the box',
      (t) async {
    t.view.physicalSize = const Size(360, 820);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final typed = <String>[];
    final link = StationScreen('Games', client: (s) => _Fake(typed, s));
    final file = GeoUiParser('[{"\$":"screen","name":"Games","children":['
            '{"\$":"field","name":"screen","\$type":"terminal"}]}]')
        .parse();
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('Games')),
        body: GeoUiScreenRenderer(screen: file.firstScreen!, bindings: _One(link)),
      ),
    ));
    await t.pump();
    link.stateIs('open', '');
    link.wrote([for (var i = 1; i <= 60; i++) 'l$i\r\n'].join());
    link.wrote('last');
    await t.pump();
    await t.pump();

    void inSight(double bottom) {
      final last = t.getRect(find.textContaining('last', findRichText: true));
      final box = t.getRect(find.byType(TextField));
      expect(last.top, greaterThan(56), reason: 'the last line is under the title');
      expect(last.bottom, lessThanOrEqualTo(box.top));
      expect(box.bottom, lessThanOrEqualTo(bottom));
    }

    inSight(820);
    await t.tap(find.byType(TextField));
    for (final k in [120.0, 260.0, 340.0]) {
      t.view.viewInsets = FakeViewPadding(bottom: k);
      await t.pump(const Duration(milliseconds: 100));
    }
    await t.pump(const Duration(seconds: 1));
    await t.pump();
    inSight(820 - 340);
    link.wrote('\r\nmore\r\nand last');
    await t.pump();
    await t.pump();
    final now = t.getRect(find.textContaining('and last', findRichText: true));
    expect(now.top, greaterThan(56));
    expect(now.bottom, lessThanOrEqualTo(820 - 340));
    t.view.viewInsets = FakeViewPadding.zero;
    await t.pump(const Duration(seconds: 1));
    await t.pump();
    expect(t.getRect(find.byType(TextField)).bottom, greaterThan(700));
    expect(t.takeException(), isNull);
    link.dispose();
  });
}

class _One extends GeoUiBindings {
  _One(this.v);
  final Object v;
  @override
  dynamic getValue(String name) => name == 'screen' ? v : null;
  @override
  void setValue(String name, dynamic v) {}
}

class _Fake extends StationTextClient {
  _Fake(this.typed, StationScreen s)
      : super('games',
            onOut: s.wrote,
            onState: s.stateIs,
            visit: (_) async => null,
            leave: (_) {},
            station: () => 'X3TEST',
            lock: () => '',
            uplinkUps: () => const Stream.empty());
  final List<String> typed;
  @override
  void open(int cols, int rows) {}
  @override
  void size(int cols, int rows) {}
  @override
  void type(String keys) => typed.add(keys);
  @override
  void close() {}
}
