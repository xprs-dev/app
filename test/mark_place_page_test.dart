// People's "Supposed location": a normal map (one finger pans, two zoom) with
// a circle of a fixed 5 km. It opens already marked where the person most
// likely is, a tap puts the circle there, and going back keeps it (no Save).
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

  testWidgets('it opens marked where this phone is, 5 km, and back keeps it',
      (t) async {
    final got = await open(t, me: porto);
    expect(find.text('About 5 km around'), findsOneWidget);
    await back(t);
    expect(got.single!.lat, porto.lat);
    expect(got.single!.lon, porto.lon);
    expect(got.single!.radiusKm, 5);
  });

  testWidgets('the last position they sent comes before this phone',
      (t) async {
    final got = await open(t, me: porto, heardLat: 38.72, heardLon: -9.14);
    await back(t);
    expect(got.single!.lat, 38.72);
    expect(got.single!.lon, -9.14);
    expect(got.single!.radiusKm, 5);
  });

  testWidgets('with no position at all nothing is marked, and back gives '
      'nothing', (t) async {
    final got = await open(t);
    expect(find.textContaining('around'), findsNothing);
    await back(t);
    expect(got.single, isNull);
  });

  testWidgets('a place saved with a huge radius comes back at 5 km, same spot',
      (t) async {
    final got = await open(t, place: const PersonPlace(41.15, -8.61, 1000));
    expect(find.text('About 5 km around'), findsOneWidget);
    await back(t);
    expect(got.single!.lat, 41.15);
    expect(got.single!.lon, -8.61);
    expect(got.single!.radiusKm, 5);
  });

  testWidgets('one finger moves the map, even from inside the circle; the '
      'circle stays where it was', (t) async {
    final got = await open(t, me: porto);
    await drag(t, centre + const Offset(10, 0), const Offset(0, 150));
    await drag(t, centre + const Offset(0, 200), const Offset(120, -60));
    await back(t);
    final p = got.single!;
    expect(p.lat, porto.lat);
    expect(p.lon, porto.lon);
    expect(p.radiusKm, 5);
  });

  testWidgets('two fingers zoom the map and leave the circle alone',
      (t) async {
    final got = await open(t, me: porto);
    final a = await t.startGesture(centre - const Offset(0, 40), pointer: 1);
    final b = await t.startGesture(centre + const Offset(0, 40), pointer: 2);
    for (var i = 1; i <= 10; i++) {
      await a.moveTo(centre - Offset(0, 40.0 + i * 10));
      await b.moveTo(centre + Offset(0, 40.0 + i * 10));
      await t.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await b.up();
    await settle(t);
    await back(t);
    expect(got.single!.lat, porto.lat);
    expect(got.single!.lon, porto.lon);
    expect(got.single!.radiusKm, 5);
  });

  testWidgets('a tap puts the 5 km circle there', (t) async {
    final got = await open(t, me: porto);
    await t.tapAt(centre + const Offset(0, 150));
    await t.pump(const Duration(milliseconds: 400)); // past the double tap
    await settle(t);
    await back(t);
    expect(got.single!.lat, closeTo(porto.lat - 150 * 28.8 / 111320, 0.005));
    expect(got.single!.lon, closeTo(porto.lon, 0.002));
    expect(got.single!.radiusKm, 5);
  });

  testWidgets('with nothing known, a tap marks the first place', (t) async {
    final got = await open(t);
    await t.tapAt(centre);
    await t.pump(const Duration(milliseconds: 400));
    await settle(t);
    expect(find.text('About 5 km around'), findsOneWidget);
    await back(t);
    expect(got.single, isNotNull);
    expect(got.single!.radiusKm, 5);
  });
}
