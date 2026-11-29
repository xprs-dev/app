// People's "Supposed location": the page opens already marked where the
// person most likely is, one finger draws, moves or resizes the circle, two
// fingers move the map, and going back keeps what is on the map (no Save).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/people/mark_place_page.dart';
import 'package:xprs/people/people_book.dart';

// The map pulses forever, so it never "settles": pump past its eases.
Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 5; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

const porto = (lat: 41.15, lon: -8.61);

void main() {
  late Offset centre; // the map's middle on screen

  /// Opens the page over a home screen; [got] holds what going back gave.
  Future<List<PersonPlace?>> open(WidgetTester t,
      {PersonPlace? place,
      ({double lat, double lon})? me,
      double? heardLat,
      double? heardLon}) async {
    t.view.physicalSize = const Size(400, 700);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final got = <PersonPlace?>[];
    await t.pumpWidget(MaterialApp(
      home: Builder(
        builder: (c) => TextButton(
          onPressed: () async {
            got.add(await Navigator.of(c).push<PersonPlace>(MaterialPageRoute(
              builder: (_) => MarkPlacePage(
                title: 'Supposed location',
                place: place,
                heardLat: heardLat,
                heardLon: heardLon,
                locate: () async => me,
                tileUrl: '',
              ),
            )));
          },
          child: const Text('open'),
        ),
      ),
    ));
    await t.tap(find.text('open'));
    await settle(t);
    final app = t.getRect(find.byType(AppBar));
    centre = Offset(200, app.bottom + (700 - app.bottom) / 2);
    return got;
  }

  Future<void> back(WidgetTester t) async {
    await t.pageBack();
    await settle(t);
  }

  Future<void> drag(WidgetTester t, Offset from, Offset by) async {
    final g = await t.startGesture(from);
    for (var i = 1; i <= 10; i++) {
      await g.moveTo(from + by * (i / 10));
      await t.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await settle(t);
  }

  testWidgets('it opens marked where this phone is, and back keeps it',
      (t) async {
    final got = await open(t, me: porto);
    expect(find.text('About 2.0 km around'), findsOneWidget);
    await back(t);
    expect(got.single!.lat, porto.lat);
    expect(got.single!.lon, porto.lon);
    expect(got.single!.radiusKm, 2);
  });

  testWidgets('the last position they sent comes before this phone',
      (t) async {
    final got = await open(t, me: porto, heardLat: 38.72, heardLon: -9.14);
    await back(t);
    expect(got.single!.lat, 38.72);
    expect(got.single!.lon, -9.14);
  });

  testWidgets('with no position at all nothing is marked, and back gives '
      'nothing', (t) async {
    final got = await open(t);
    expect(find.textContaining('around'), findsNothing);
    await back(t);
    expect(got.single, isNull);
  });

  testWidgets('one finger outside the circle draws a new one: centre where it '
      'went down, edge where it went', (t) async {
    final got = await open(t, me: porto);
    // About 14.4 m a pixel at zoom 13 and 41 N: the 2 km circle is ~139 px.
    final from = centre + const Offset(0, 220);
    await drag(t, from, const Offset(70, 0));
    await back(t);
    final p = got.single!;
    expect(p.radiusKm, closeTo(1.0, 0.15));
    expect(p.lat, lessThan(porto.lat - 0.02), reason: 'below the old centre');
    expect(p.lon, closeTo(porto.lon, 0.002));
  });

  testWidgets('one finger inside the circle moves it, keeping its size',
      (t) async {
    final got = await open(t, me: porto);
    await drag(t, centre + const Offset(30, 0), const Offset(0, 100));
    await back(t);
    final p = got.single!;
    expect(p.radiusKm, 2);
    expect(p.lat, closeTo(porto.lat - 100 * 14.4 / 111320, 0.004));
    expect(p.lon, closeTo(porto.lon, 0.002));
  });

  testWidgets('one finger on the edge resizes it', (t) async {
    final got = await open(t, me: porto);
    await drag(t, centre + const Offset(139, 0), const Offset(70, 0));
    await back(t);
    final p = got.single!;
    expect(p.radiusKm, closeTo(3.0, 0.2));
    expect(p.lat, porto.lat);
  });

  testWidgets('two fingers move the map and leave the circle alone',
      (t) async {
    final got = await open(t, me: porto);
    final a = await t.startGesture(centre - const Offset(40, 200), pointer: 1);
    final b = await t.startGesture(centre + const Offset(40, -200), pointer: 2);
    for (var i = 1; i <= 10; i++) {
      await a.moveTo(centre - Offset(40, 200.0 - i * 15));
      await b.moveTo(centre + Offset(40, -200.0 + i * 15));
      await t.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await b.up();
    await settle(t);
    await back(t);
    expect(got.single!.lat, porto.lat);
    expect(got.single!.lon, porto.lon);
    expect(got.single!.radiusKm, 2);
  });

  testWidgets('a tap puts the circle there', (t) async {
    final got = await open(t, me: porto);
    await t.tapAt(centre + const Offset(0, 220));
    await t.pump(const Duration(milliseconds: 400)); // past the double tap
    await settle(t);
    await back(t);
    expect(got.single!.lat, lessThan(porto.lat - 0.02));
    expect(got.single!.radiusKm, 2);
  });
}
