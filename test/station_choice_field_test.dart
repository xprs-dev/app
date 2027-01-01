// `$type:"station"`: where a wapp played on a station is played. The choice is
// kept for that wapp alone, and the open screen moves there at once.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xprs/wapp/geoui/widgets/station_choice_field.dart';
import 'package:xprs/wapp/station_screen.dart';
import 'package:xprs_core/src/services/preferences_service.dart';
import 'package:xprs_core/src/services/terminal/station_text_client.dart';

void main() {
  late List<_Fake> made;
  late StationScreen link;

  Future<void> open(WidgetTester t, {Map<String, Object> kept = const {}}) async {
    t.view.physicalSize = const Size(412, 870);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    PreferencesService.resetForTest();
    SharedPreferences.setMockInitialValues(kept);
    await PreferencesService.instance();
    made = [];
    link = StationScreen('Games', scenes: true, client: (s) {
      made.add(_Fake(s));
      return made.last;
    });
    await t.pumpWidget(MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: StationChoiceField(link: link)))));
  }

  tearDown(PreferencesService.resetForTest);

  Future<void> add(WidgetTester t, String call) async {
    await t.tap(find.text('Add server'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), call);
    await t.tap(find.text('Add'));
    await t.pumpAndSettle();
  }

  testWidgets('the default is there, and a server of ones own is played on at once', (t) async {
    await open(t);
    expect(find.text('X3N5K5'), findsOneWidget);
    expect(link.station, 'X3N5K5');
    link.sceneIs({'key': 'town', 'blocks': [], 'dock': [], 'bar': []});

    await add(t, ' x3club ');
    expect(find.byType(AlertDialog), findsNothing);
    expect(link.station, 'X3CLUB');
    expect(link.scene, isNull); // the page of the other server is gone
    expect(made.first.closed, isTrue);
    expect(made.last.opened, isTrue);

    link.stateIs('open', '');
    await t.pump();
    expect(find.textContaining('Connected'), findsOneWidget);
    // For this wapp alone.
    expect(StationTextClient.stationOf('other'), 'X3N5K5');
    expect(StationTextClient.mainStation(), 'X3N5K5');

    // Back to the default; the other one stays in the list.
    await t.tap(find.text('X3N5K5'));
    await t.pumpAndSettle();
    expect(link.station, 'X3N5K5');
    expect(find.text('X3CLUB'), findsOneWidget);
    expect(made, hasLength(3));
    // Tapping the one in use does not begin anew.
    await t.tap(find.text('X3N5K5'));
    await t.pumpAndSettle();
    expect(made, hasLength(3));
  });

  testWidgets('what is no station is refused, and says what is wanted', (t) async {
    await open(t);
    await add(t, 'hub1');
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.textContaining('such as X3N5K5'), findsOneWidget);
    expect(link.station, 'X3N5K5');
    expect(made, hasLength(1));
  });

  testWidgets('the one in use is removed: the default takes its place', (t) async {
    await open(t, kept: {
      'xprs.wappStation.games': 'X3CLUB',
      'xprs.wappStations.games': 'X3CLUB,X3HOME',
    });
    expect(link.station, 'X3CLUB');
    await t.tap(find.byTooltip('Remove X3CLUB'));
    await t.pumpAndSettle();
    expect(link.station, 'X3N5K5');
    expect(find.text('X3CLUB'), findsNothing);
    expect(find.text('X3HOME'), findsOneWidget);
    expect(made, hasLength(2));
    await t.tap(find.byTooltip('Remove X3HOME'));
    await t.pumpAndSettle();
    expect(made, hasLength(2)); // it was not in use
    expect(StationTextClient.stationsAdded('games'), isEmpty);
  });
}

class _Fake extends StationTextClient {
  _Fake(StationScreen s)
      : super('games',
            onOut: s.wrote,
            onState: s.stateIs,
            onScene: s.sceneIs,
            uplinkUps: () => const Stream.empty());
  bool opened = false, closed = false;
  @override
  void open(int cols, int rows) => opened = true;
  @override
  void close() => closed = true;
  @override
  void size(int cols, int rows) {}
  @override
  void type(String keys) {}
}
