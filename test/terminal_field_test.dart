// `$type:"terminal"`: the text screen of a wapp played on the main station.
// The screen never waits for the network (performance.md 8.45): with a
// station that never answers the page is drawn at once and says it is
// connecting; what the station writes is drawn as it comes; keys go up.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs_core/src/services/station/station_api.dart';
import 'package:xprs_core/src/services/terminal/station_text_client.dart';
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
