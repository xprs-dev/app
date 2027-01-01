// `$type:"terminal"` with `"scenes": true`: a wapp played on the main station
// with pictures and buttons. Nothing waits for the network, a tap is a line,
// one at a time, and the back of the system is the way back of the page.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/widgets/scene_field.dart';
import 'package:xprs/wapp/geoui/widgets/station_scene_field.dart';
import 'package:xprs/wapp/geoui/widgets/terminal_field.dart';
import 'package:xprs/wapp/station_screen.dart';
import 'package:xprs_core/src/services/station/station_api.dart';
import 'package:xprs_core/src/services/terminal/station_text_client.dart';

Map<String, dynamic> town(String key, {int n = 12}) => {
      'key': key, 'color': '#9A3412', 'back': '0', 'again': 'play dragon',
      'blocks': [
        {'k': 'text', 'text': 'GREENHILL', 'tone': 'title'},
        {'k': 'choices', 'items': [
          for (var i = 1; i <= n; i++) {'id': '$i', 'key': '$i', 'label': 'Place $i'},
        ]},
      ],
      'dock': [],
      'bar': [
        {'k': 'choices', 'items': [
          {'id': 'x', 'key': 'x', 'icon': 'person', 'label': 'Character'},
          {'id': '0', 'key': '0', 'icon': 'logout', 'label': 'Leave'},
        ]},
      ],
    };

void main() {
  late List<String> typed;
  late StationScreen link;

  Future<void> open(WidgetTester t, {Size size = const Size(412, 870)}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    typed = [];
    link = StationScreen('Games', scenes: true, client: (s) => _Fake(typed, s));
    await t.pumpWidget(MaterialApp(
        home: Scaffold(body: StationSceneField(link: link, iconFor: (_) => Icons.star))));
    await t.pump();
  }

  testWidgets('a station that never answers: the page is drawn and says so', (t) async {
    final never = Completer<StationVisit?>();
    final l = StationScreen('Games', scenes: true,
        client: (s) => StationTextClient('games',
            onOut: s.wrote,
            onState: s.stateIs,
            onScene: s.sceneIs,
            visit: (_) => never.future,
            leave: (_) {},
            station: () => 'X3TEST',
            lock: () => '',
            uplinkUps: () => const Stream.empty()));
    await t.pumpWidget(MaterialApp(
        home: Scaffold(body: StationSceneField(link: l, iconFor: (_) => Icons.star))));
    await t.pump();
    await t.pump();
    expect(l.state, 'connecting');
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    l.dispose();
  });

  testWidgets('a button is the line it stands for, one at a time', (t) async {
    await open(t);
    link.stateIs('open', '');
    link.sceneIs(town('a'));
    await t.pump();
    expect(find.byType(TextField), findsNothing);
    expect(find.text('2'), findsNothing); // a number is for a terminal
    expect(find.text('x'), findsNothing);
    await t.tap(find.text('Place 2'));
    await t.pump();
    await t.tap(find.text('Place 3')); // a second tap is for a page nobody saw
    await t.pump();
    expect(typed, ['2\r']);
    link.sceneIs(town('b'));
    await t.pump();
    await t.tap(find.text('Character'));
    expect(typed.last, 'x\r');
    link.dispose();
  });

  testWidgets('a keyboard: digits, a number of two digits, x, and escape', (t) async {
    await open(t, size: const Size(1280, 800));
    link.stateIs('open', '');
    Future<void> key(LogicalKeyboardKey k) async {
      await t.sendKeyEvent(k);
      await t.pump();
    }

    var page = 0;
    Future<void> next() async {
      link.sceneIs(town('k${page++}'));
      await t.pump();
      await t.pump();
    }

    await next();
    await key(LogicalKeyboardKey.digit7);
    expect(typed, ['7\r']);
    await next();
    await key(LogicalKeyboardKey.digit1); // 1, or the beginning of 12
    expect(typed, hasLength(1));
    await key(LogicalKeyboardKey.digit2);
    expect(typed.last, '12\r');
    await next();
    await key(LogicalKeyboardKey.digit1);
    await t.pump(const Duration(seconds: 1));
    expect(typed.last, '1\r');
    await next();
    await key(LogicalKeyboardKey.keyX);
    expect(typed.last, 'x\r');
    await next();
    await key(LogicalKeyboardKey.escape);
    expect(typed.last, '0\r');
    expect(typed, hasLength(5));
    link.dispose();
  });

  testWidgets('words are written in a box, and digits in it are words', (t) async {
    await open(t);
    link.stateIs('open', '');
    link.sceneIs({
      'key': 'w', 'back': '.', 'blocks': [],
      'dock': [{'k': 'input', 'id': 'words', 'hint': 'Your words', 'button': 'Send', 'max': 140}],
    });
    await t.pump();
    await t.enterText(find.byType(TextField), 'meet me at 8\nby the well');
    await t.tap(find.text('Send'));
    expect(typed, ['meet me at 8 by the well\r']);
    link.dispose();
  });

  testWidgets('the back of the system goes back in the game, and leaves when offline', (t) async {
    typed = [];
    link = StationScreen('Games', scenes: true, client: (s) => _Fake(typed, s));
    final nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(MaterialApp(navigatorKey: nav, home: const Text('launcher')));
    unawaited(nav.currentState!.push(MaterialPageRoute<void>(
        builder: (_) => Scaffold(body: StationSceneField(link: link, iconFor: (_) => Icons.star)))));
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    link.stateIs('open', '');
    link.sceneIs(town('a'));
    await t.pump();
    await nav.currentState!.maybePop();
    await t.pump();
    expect(typed, ['0\r']);
    expect(find.text('GREENHILL'), findsOneWidget);
    link.stateIs('offline', '');
    await t.pump();
    expect(find.text('GREENHILL'), findsOneWidget); // the page shown last stays
    expect(find.byType(LinearProgressIndicator), findsNothing); // and nothing looks busy
    await t.tap(find.text('Place 1')); // any button asks the station again
    expect(typed, hasLength(2));
    await nav.currentState!.maybePop();
    await t.pumpAndSettle();
    expect(find.text('launcher'), findsOneWidget);
    link.dispose();
  });

  testWidgets('a station from before there were pages is shown as text', (t) async {
    await open(t);
    // Its first words are folded to the width asked for, so that is what fits.
    final asked = link.screen.cols;
    expect(asked, lessThan(80));
    link.stateIs('open', '');
    link.wrote('  1. The forest\r\nYour choice: ');
    await t.pump();
    expect(find.byType(TerminalField), findsOneWidget);
    await t.pump();
    expect(link.screen.cols, asked);
    link.sceneIs(town('a'));
    await t.pump();
    expect(find.byType(SceneField), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    link.dispose();
  });

  testWidgets('a wide window has the words on the left and the buttons on the right', (t) async {
    await open(t, size: const Size(1280, 800));
    link.stateIs('open', '');
    link.sceneIs(town('a', n: 8));
    await t.pump();
    expect(t.getTopLeft(find.text('Place 1')).dx, greaterThan(640));
    expect(t.getTopLeft(find.text('GREENHILL')).dx, lessThan(400));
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
