import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/geoui_ast.dart';
import 'package:xprs/wapp/geoui/geoui_renderer.dart';
import 'package:xprs/wapp/geoui/widgets/scene_field.dart';

void main() {
  final said = <(String, int?)>[];
  setUp(said.clear);

  Future<void> pump(WidgetTester tester, Map<String, dynamic> v) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SceneField(
          value: v,
          iconFor: (_) => Icons.star,
          onTap: (id, n) => said.add((id, n)),
        ),
      ),
    ));
    await tester.pump();
  }

  testWidgets('a tile and a choice say what was tapped', (tester) async {
    await pump(tester, {
      'key': 'a', 'color': '#1D4ED8',
      'blocks': [
        {'k': 'tiles', 'items': [{'id': 'g0', 'title': 'Rat Race', 'sub': 'Bet'}]},
      ],
      'dock': [
        {'k': 'choices', 'cols': 2, 'items': [
          {'id': 'c1', 'label': 'Higher', 'icon': 'arrow_upward'},
          {'id': 'c2', 'label': 'Lower'},
        ]},
      ],
    });
    await tester.tap(find.text('Rat Race'));
    await tester.tap(find.text('Lower'));
    expect(said, [('g0', null), ('c2', null)]);
  });

  testWidgets('a number is picked without a keyboard, inside its range',
      (tester) async {
    await pump(tester, {
      'key': 'n', 'blocks': [],
      'dock': [
        {'k': 'number', 'id': 'n', 'min': 1, 'max': 12, 'value': 11, 'button': 'Bet',
          'quick': [{'label': '5', 'n': 5}, {'label': 'All', 'n': 12}]},
      ],
    });
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.byTooltip('+1'));
    await tester.pump();
    await tester.tap(find.byTooltip('+1')); // at the end: nothing more
    await tester.pump();
    await tester.tap(find.text('Bet'));
    await tester.tap(find.text('5'));
    await tester.pump();
    await tester.tap(find.byTooltip('−1'));
    await tester.pump();
    await tester.tap(find.text('Bet'));
    expect(said, [('n', 12), ('n', 4)]);
  });

  testWidgets('the end of a race cannot be tapped or read before it is run',
      (tester) async {
    await pump(tester, {
      'key': 'r', 'blocks': [
        {'k': 'race', 'ms': 1000, 'items': [
          {'title': 'Bolt', 'end': 70, 'place': '1.'},
          {'title': 'Pickle', 'end': 90, 'place': '2.', 'me': true},
        ]},
        {'k': 'text', 'tone': 'bad', 'text': 'Bolt wins.', 'after': 1100},
      ],
      'dock': [
        {'k': 'choices', 'after': 1100, 'items': [{'id': 'c1', 'label': 'Next race'}]},
      ],
    });
    double shown(String t) => tester
        .widget<AnimatedOpacity>(find
            .ancestor(of: find.text(t), matching: find.byType(AnimatedOpacity))
            .first)
        .opacity;
    expect(shown('Bolt wins.'), 0);
    await tester.tap(find.text('Next race'), warnIfMissed: false);
    expect(said, isEmpty);
    await tester.pump(const Duration(milliseconds: 1200));
    await tester.pump(const Duration(milliseconds: 400));
    expect(shown('Bolt wins.'), 1);
    await tester.tap(find.text('Next race'));
    expect(said, [('c1', null)]);
  });

  testWidgets('every part fits a small phone with large letters', (tester) async {
    tester.view.physicalSize = const Size(320, 560);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(
            size: Size(320, 560), textScaler: TextScaler.linear(1.4)),
        child: Scaffold(
          body: SceneField(
            iconFor: (_) => Icons.star,
            onTap: (_, _) {},
            value: {
              'key': 'all', 'color': '#7E22CE',
              'blocks': [
                {'k': 'chips', 'items': [for (final l in ['Level', 'Gold', 'Fights left', 'Potions']) {'label': l, 'value': '1234'}]},
                {'k': 'meters', 'items': [{'label': 'A very long name of a beast', 'value': 7, 'max': 20}]},
                {'k': 'draw', 'text': ' /\\ \n/__\\'},
                {'k': 'cards', 'items': [{'rank': '10', 'suit': 'spades'}, {'back': true}]},
                {'k': 'range', 'min': 1, 'max': 100, 'lo': 26, 'hi': 49},
                {'k': 'dots', 'n': 3, 'of': 5, 'label': 'Tries left'},
                {'k': 'rows', 'items': [{'title': 'X1ABCD', 'trail': '12', 'me': true, 'sub': 'Bolt'}]},
                {'k': 'head', 'title': 'Points'},
                {'k': 'text', 'text': 'Words'},
                {'k': 'choices', 'items': [{'id': 'c1', 'label': 'Cleaving blow, the skill of the Blade', 'sub': '1 left today', 'trail': '+8', 'plain': true, 'color': '#C2410C'}]},
                {'k': 'nothing we know'},
              ],
              'dock': [
                {'k': 'number', 'id': 'n', 'min': 0, 'max': 100000, 'value': 99999, 'button': 'Place the bet',
                  'quick': [for (final n in [5, 10, 25, 50000, 100000]) {'label': '$n', 'n': n}]},
              ],
            },
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a screen with one is the whole page, and its taps are commands',
      (tester) async {
    final b = _Bindings({
      'play': {'key': '1', 'blocks': [], 'dock': [
        {'k': 'choices', 'items': [{'id': 'c1', 'label': 'Strike'}]},
      ]},
    });
    final sent = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GeoUiScreenRenderer(
          screen: GeoUiBlock(keyword: 'screen', children: [
            GeoUiBlock(keyword: 'field', name: 'play', type: 'scene'),
          ]),
          bindings: b,
          onAction: sent.add,
        ),
      ),
    ));
    await tester.tap(find.text('Strike'));
    expect(sent, ['play_tap']);
    expect(b.values['play_id'], 'c1');
    expect(b.values['play_n'], '');
  });
}

class _Bindings implements GeoUiBindings {
  _Bindings(this.values);
  final Map<String, dynamic> values;
  @override
  dynamic getValue(String name) => values[name];
  @override
  void setValue(String name, dynamic value) => values[name] = value;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}
