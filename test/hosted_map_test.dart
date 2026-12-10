// The map's one source (lib/services/hosted_map_io.dart): which world map a
// station's /api/services is read for, how a deep tile is cut from its
// ancestor, and a whole tile drawn from a real .pmtiles read through a visit
// a part at a time (as a borrowed map is), then kept on disk.
//
// The drawing test needs a world map on disk: XPRS_TEST_PMTILES, or the
// z6 map a home server shares at /srv/maps. Without one it is skipped.
import 'dart:io';
import 'dart:typed_data';

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/services/hosted_map_io.dart';
import 'package:xprs/services/map_status.dart';
import 'package:xprs/wapp/geoui/tile_cache_io.dart';
import 'package:xprs_core/src/services/station/station_api.dart';
import 'package:xprs_core/src/util/observable.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the most detailed world map is picked, then the newest', () {
    final maps = [
      {'ref': 'a.pmtiles', 'name': 'world-z8-20261203.pmtiles'},
      {'ref': 'b.pmtiles', 'name': 'world-z10-20261125.pmtiles'},
      {'ref': 'c.pmtiles', 'name': 'world-z10-20261203.pmtiles'},
      {'ref': 'd.pmtiles', 'name': 'planet-20261203.pmtiles'},
      {'ref': 'e.pmtiles', 'name': 'world-z15-20261203.pmtiles'},
    ];
    expect(pickWorldMap(maps), (ref: 'c.pmtiles', z: 10));
    expect(pickWorldMap([]), isNull);
    expect(pickWorldMap(null), isNull);
    expect(pickWorldMap([{'ref': 'd.pmtiles', 'name': 'planet-20261203.pmtiles'}]), isNull);
  });

  test('a tile deeper than the map is cut from its ancestor', () {
    expect(hostedSource(8, 100, 50, 10), (z: 8, x: 100, y: 50, dz: 0, sx: 0, sy: 0));
    expect(hostedSource(12, 2103, 1402, 10), (z: 10, x: 525, y: 350, dz: 2, sx: 3, sy: 2));
  });

  final path = Platform.environment['XPRS_TEST_PMTILES'] ?? '/srv/maps/world-z6-20261203.pmtiles';
  final file = File(path);
  testWidgets('a tile is drawn from a map read a part at a time, then kept',
      timeout: const Timeout(Duration(minutes: 2)), skip: !file.existsSync(), (tester) async {
    await tester.runAsync(() async {
      final raf = await file.open();
      var parts = 0;
      // The station as a borrowed map's: /api/services names the map, the
      // file comes in parts of at most 256 KB (WebChatApi.borrowPart).
      Future<StationReply?> carry(String method, String p, Map<String, String> q, Uint8List? body,
          {Map<String, String> headers = const {}}) async {
        if (p == '/api/services') {
          return StationReply(200, json: {
            'maps': [
              {'ref': 'test.pmtiles', 'name': 'world-z6-20261203.pmtiles', 'size': await raf.length()},
            ],
          });
        }
        final m = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(headers['Range'] ?? '');
        if (!p.endsWith('/test.pmtiles') || m == null) return const StationReply(404);
        final first = int.parse(m[1]!);
        var last = int.parse(m[2]!);
        if (last - first + 1 > 256 * 1024) last = first + 256 * 1024 - 1;
        await raf.setPosition(first);
        parts++;
        return StationReply(206, bytes: await raf.read(last - first + 1));
      }

      final dir = await Directory.systemTemp.createTemp('hosted_map_test');
      final map = HostedMap.instance
        ..station = (() async => StationVisit('X3TEST', carry))
        ..dir = (() => dir.path)
        ..breathe = (() async {})
        ..reset();
      // A map on screen is told when the map opens (to ask again for the
      // tiles it could not have before).
      var told = 0;
      void tell() => told++;
      map.opened.addListener(tell);
      // And the pill over the map is told what it is doing, as it happens.
      final phases = <MapPhase>[];
      void seen() {
        if (phases.isEmpty || phases.last != map.status.value.phase) phases.add(map.status.value.phase);
      }
      map.status.addListener(seen);
      // Western Europe at its own zoom, and deeper than the map holds.
      final own = await map.tileFile(5, 15, 10);
      final deep = await map.tileFile(8, 125, 84);
      for (final path in [own, deep]) {
        expect(path, isNotNull);
        final png = await File(path!).readAsBytes();
        expect(png.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]); // PNG
        expect(png.length, greaterThan(2000)); // land, water and lines
      }
      expect(parts, greaterThan(0));
      expect(told, 1, reason: 'the views were told the map opened, once');
      map.opened.removeListener(tell);
      map.status.removeListener(seen);
      expect(phases.take(3), [MapPhase.finding, MapPhase.opening, MapPhase.ready]);
      expect(phases, contains(MapPhase.drawing));
      expect(phases.last, MapPhase.ready, reason: 'nothing to say once the tiles are drawn');
      expect(map.status.value.bytes, greaterThan(0));
      final shot = Platform.environment['XPRS_TEST_PNG'];
      if (shot != null) {
        await File(own!).copy(shot);
        await File(deep!).copy('$shot.deep.png');
      }
      // Kept: asked again, it is read from disk, not from the station.
      final before = parts;
      expect(await map.tileFile(5, 15, 10), own);
      expect(parts, before);
      expect(map.drainStats()['disk'], greaterThan(0));
      await raf.close();
      await dir.delete(recursive: true);
    });
  });

  testWidgets('a tile that could not be had is asked again under a new key', (tester) async {
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('hosted_map_none');
      HostedMap.instance
        ..station = (() async => null) // no station: no map yet
        ..dir = (() => dir.path)
        ..builtinAsset = null // and none carried
        ..reset();
      const url = 'xprs-map:3/4/2';
      final first = tileImageProvider(url);
      final failed = Completer<void>();
      first.resolve(ImageConfiguration.empty).addListener(ImageStreamListener((_, __) {}, onError: (_, __) {
        if (!failed.isCompleted) failed.complete();
      }));
      await failed.future.timeout(const Duration(seconds: 10));
      expect(HostedMap.instance.status.value.phase, isNot(MapPhase.ready),
          reason: 'the pill says there is no map yet');
      expect(tileImageProvider(url), isNot(first),
          reason: "Flutter keeps a failed image under its key: a redraw would show the failure again");
      HostedMap.instance.reset();
      await dir.delete(recursive: true);
    });
  });

  // 1.16.6 said "No map in reach yet" while the station was still asking
  // its archivers, then waited a minute after the borrow had landed.
  testWidgets('no map is said only once the search ended; its end is news', (tester) async {
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('hosted_map_search');
      var asks = 0;
      var running = true;
      final news = Observable<int>(0);
      Future<StationReply?> carry(String method, String p, Map<String, String> q, Uint8List? body,
          {Map<String, String> headers = const {}}) async {
        if (p == '/api/services') asks++;
        return const StationReply(200, json: {'maps': []});
      }

      final map = HostedMap.instance
        ..station = (() async => StationVisit('X3TEST', carry))
        ..dir = (() => dir.path)
        ..borrowNews = (() => news)
        ..searching = (() => running)
        ..builtinAsset = null
        ..reset();
      void onScreen() {}
      map.opened.addListener(onScreen); // a map is on screen
      expect(await map.tileFile(3, 4, 2), isNull);
      expect(map.status.value.phase, MapPhase.finding, reason: 'still asking the archivers');
      expect(asks, 1);
      running = false;
      news.value = news.value + 1; // the station: the search ended
      for (var i = 0; i < 20 && map.status.value.phase != MapPhase.none; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(asks, 2, reason: 'asked again at once, not after a minute');
      expect(map.status.value.phase, MapPhase.none);
      map.opened.removeListener(onScreen);
      map.reset();
      await dir.delete(recursive: true);
    });
  });

  // The Mesh map asked the archiver again for every turn and zoom: only the
  // drawn PNGs were kept, one per zoom and place, and the map's own bytes
  // were read from the station each time. They are kept on the device now,
  // and with no station in reach the last map opens from them.
  testWidgets('the map read from a station is kept on the device and opens off the grid',
      timeout: const Timeout(Duration(minutes: 2)), (tester) async {
    await tester.runAsync(() async {
      final raf = await File('assets/maps/world-z4.pmtiles').open();
      var parts = 0;
      Future<StationReply?> carry(String method, String p, Map<String, String> q, Uint8List? body,
          {Map<String, String> headers = const {}}) async {
        if (p == '/api/services') {
          return StationReply(200, json: {
            'maps': [
              {'ref': 'kept.pmtiles', 'name': 'world-z4-20261210.pmtiles', 'size': await raf.length()},
            ],
          });
        }
        final m = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(headers['Range'] ?? '');
        if (!p.endsWith('/kept.pmtiles') || m == null) return const StationReply(404);
        final first = int.parse(m[1]!);
        await raf.setPosition(first);
        parts++;
        return StationReply(206, bytes: await raf.read(int.parse(m[2]!) - first + 1));
      }

      final dir = await Directory.systemTemp.createTemp('hosted_map_kept');
      final map = HostedMap.instance
        ..station = (() async => StationVisit('X3TEST', carry))
        ..dir = (() => '${dir.path}/map')
        ..breathe = (() async {})
        ..builtinAsset = null
        ..reset();
      expect(await map.tileFile(4, 8, 5), isNotNull); // Europe, read from the station
      expect(parts, greaterThan(0));
      final read = parts;

      // Opened again (a restart): the header and the tile's bytes are kept,
      // so a deeper tile of the same area costs the station nothing.
      map.reset();
      expect(await map.tileFile(6, 33, 21), isNotNull);
      expect(parts, read, reason: 'nothing asked of the station again');

      // Nobody in reach: the last map opens from what this device kept.
      map
        ..station = (() async => null)
        ..reset();
      final deep = await map.tileFile(7, 67, 43);
      expect(deep, isNotNull, reason: 'drawn off the grid from the kept bytes');
      expect(await File(deep!).readAsBytes().then((b) => b.sublist(0, 4)), [0x89, 0x50, 0x4E, 0x47]);
      expect(map.status.value.phase, isNot(MapPhase.none));
      expect(parts, read);
      map.reset();
      await raf.close();
      await dir.delete(recursive: true);
    });
  });

  // A new device has nobody to borrow a map from yet: the world map the app
  // carries is drawn at once, and a station's map replaces it when it opens.
  testWidgets('the carried map is drawn until a station has one', (tester) async {
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('hosted_map_builtin');
      final map = HostedMap.instance
        ..station = (() async => null)
        ..dir = (() => '${dir.path}/map')
        ..breathe = (() async {})
        ..builtinAsset = 'assets/maps/world-z4.pmtiles'
        ..reset();
      final gen = map.generation;
      final own = await map.tileFile(2, 2, 1); // Europe
      final deep = await map.tileFile(7, 67, 43); // deeper than z4: cut
      for (final p in [own, deep]) {
        expect(p, isNotNull);
        final png = await File(p!).readAsBytes();
        expect(png.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
        expect(png.length, greaterThan(1000));
      }
      expect(map.status.value.phase, isNot(MapPhase.none), reason: 'a map is on screen');
      expect(map.generation, gen, reason: 'still the carried map');
      map.reset();
      await dir.delete(recursive: true);
    });
  });
}
