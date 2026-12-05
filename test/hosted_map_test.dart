// The map's one source (lib/services/hosted_map_io.dart): which world map a
// station's /api/services is read for, how a deep tile is cut from its
// ancestor, and a whole tile drawn from a real .pmtiles read through a visit
// a part at a time (as a borrowed map is), then kept on disk.
//
// The drawing test needs a world map on disk: XPRS_TEST_PMTILES, or the
// z6 map a home server shares at /srv/maps. Without one it is skipped.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/services/hosted_map_io.dart';
import 'package:xprs_core/src/services/station/station_api.dart';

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
}
