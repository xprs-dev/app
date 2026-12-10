/*
 * The map every screen draws: the hosted world map, never a tile server.
 *
 * XPRS works off the grid, so a map cannot depend on a website. It comes the
 * way the web chat page gets its map (chat_page.html mapBase): this phone's
 * own station is asked which world maps it shares (/api/services `maps`). A
 * station that holds none already borrows the list from an archiver it
 * hears over Reticulum (WebChatApi.borrowMaps), and reads the bytes through
 * a visit to it, a range at a time (borrowedPart). Nothing here names a
 * host or an archiver: the station finds one.
 *
 * The map is a Protomaps .pmtiles of vector tiles. A tile is read once,
 * decoded on a worker isolate (gzip and protobuf: pure CPU, performance.md
 * 8.1), drawn in the web map's black (assets/maps/black.json) on the UI
 * isolate, one per frame (dart:ui cannot draw elsewhere), and kept as a PNG
 * on disk: an area seen once is there off the grid. Deeper than the map's own
 * detail (a world map stops at zoom 10), a tile is drawn from its ancestor,
 * enlarged, as the page's map does.
 *
 * The map's own bytes are kept too, on this device, the first time they are
 * read (_KeptReadAt: the header, the directories and each tile's data, one
 * file per range under the map's folder). A PNG is one zoom and one place;
 * turning, zooming or panning over an area read once draws its other tiles
 * from what is kept, and asks the archiver nothing. With nobody in reach the
 * last map opens from what is kept (_openKept), so the map works off the
 * grid wherever it was looked at before, at any zoom.
 *
 * Just after start the archiver may not be reachable yet. While a map is on
 * screen ([HostedMap.opened] has a listener) a failed open is tried again
 * when Reticulum reaches somebody new, at the latest after a minute, and the
 * views are told when the map opens so they ask again for the tiles that
 * failed.
 */
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ChangeNotifier, ValueNotifier;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' show ByteStream;
import 'package:pmtiles/pmtiles.dart' as pm;
import 'package:vector_tile_renderer/vector_tile_renderer.dart' as vtr;
import 'package:xprs_core/src/profile/storage_paths.dart';
import 'package:xprs_core/src/services/log_service.dart';
import 'package:xprs_core/src/services/station/station_api.dart';
import 'package:xprs_core/src/services/station/station_host.dart';
import 'package:xprs_core/src/services/web_chat_api.dart';
import 'package:xprs_core/src/util/observable.dart';

import 'map_status.dart';
import 'reticulum/rns_service.dart';

/// The one tile template every map uses: tiles from [HostedMap].
const String kHostedTiles = 'xprs-map:{z}/{x}/{y}';

/// The newest, most detailed world map in a station's `/api/services`
/// `maps` ({ref,name,size}): `world-z<N>-<day>.pmtiles`, N at most 14, the
/// largest N, then the latest day (the page's mapServedPick).
({String ref, int z})? pickWorldMap(Object? maps) {
  final re = RegExp(r'^world-z(\d{1,2})-(\d+)\.pmtiles$');
  ({String ref, int z, int day})? best;
  if (maps is! List) return null;
  for (final m in maps) {
    if (m is! Map) continue;
    final k = re.firstMatch('${m['name'] ?? ''}');
    final ref = '${m['ref'] ?? ''}';
    if (k == null || ref.isEmpty) continue;
    final z = int.parse(k[1]!), day = int.parse(k[2]!);
    if (z > 14) continue;
    if (best == null || z > best.z || (z == best.z && day > best.day)) {
      best = (ref: ref, z: z, day: day);
    }
  }
  return best == null ? null : (ref: best.ref, z: best.z);
}

/// Where a map tile lives in the world: its own tile, or (deeper than the
/// map holds) the ancestor at [maxZoom] it is cut from, and which of that
/// ancestor's 2^dz by 2^dz parts it is.
({int z, int x, int y, int dz, int sx, int sy}) hostedSource(int z, int x, int y, int maxZoom) {
  final dz = z > maxZoom ? z - maxZoom : 0;
  final f = 1 << dz;
  return (z: z - dz, x: x >> dz, y: y >> dz, dz: dz, sx: x % f, sy: y % f);
}

/// Rings when a map opens. [watched]: a map is on screen.
class MapOpened extends ChangeNotifier {
  bool get watched => hasListeners;
  void _tell() => notifyListeners();
}

class HostedMap {
  HostedMap._();
  static final HostedMap instance = HostedMap._();

  /// How large a tile is drawn: two pixels per point, sharp on a phone.
  static const double pixelRatio = 2;

  /// How long after finding no map the station is asked again.
  static const Duration retryAfter = Duration(seconds: 60);

  /// How many tiles may wait to be drawn; past it the oldest give up (they
  /// were asked for by a view that has moved on).
  static const int waitingCap = 48;

  /// Test seams: the station asked (this phone's own), where tiles are
  /// kept, and the pause between two drawn tiles (a frame).
  Future<StationVisit?> Function() station = () async => StationHost.instance.own();
  String Function() dir = () => '${xprsRootStorage().basePath}/cache/map';
  Future<void> Function() breathe = () => SchedulerBinding.instance.endOfFrame;

  /// The small world map the app carries (zoom 0-4, 6 MB): drawn until a
  /// station's own or borrowed map opens, so a new device sees where the
  /// nodes are without waiting for the mesh. Null: none (tests).
  String? builtinAsset = 'assets/maps/world-z4.pmtiles';

  /// The station's borrow (WebChatApi.borrowMaps): rises when a map was
  /// borrowed or a search ended, and whether one is running now. A map that
  /// found none is told by this, not by a clock.
  Observable<int>? Function() borrowNews = () => StationHost.instance.api?.borrowedRevision;
  bool Function() searching = () => StationHost.instance.api?.borrowing ?? false;

  /// Told when a map opens; its listeners are the maps on screen.
  final MapOpened opened = MapOpened();

  /// What the map is doing, for the pill over every map (map_status.dart):
  /// set as it happens, never on a clock.
  final ValueNotifier<MapStatus> status = ValueNotifier(MapStatus.idle);
  void _say(MapStatus s) => status.value = s;

  _Open? _map;
  Future<_Open?>? _opening;
  Timer? _retryAt;
  final List<StreamSubscription<void>> _retrySubs = [];
  DateTime _failedAt = DateTime.fromMillisecondsSinceEpoch(0);
  vtr.Theme? _theme;
  Map<String, dynamic>? _themeJson;
  _DecodeWorker? _worker;

  /// The ancestors recently drawn from: their shapes are built once for the
  /// many deeper tiles cut from them.
  final LinkedHashMap<String, vtr.Tile> _tiles = LinkedHashMap();
  static const int _tilesKept = 12;

  final Map<String, Future<String?>> _pending = {};
  final ListQueue<_Job> _waiting = ListQueue();
  bool _drawing = false;

  /// For the minute's perf line (CoreHost.perfSources 'map-tiles').
  int _disk = 0, _drawn = 0, _read = 0, _readBytes = 0, _failed = 0, _shed = 0, _drawMs = 0;
  Map<String, int> drainStats() {
    final s = {
      'disk': _disk, 'drawn': _drawn, 'draw_ms': _drawMs, 'read': _read,
      'read_kb': _readBytes >> 10, 'failed': _failed, 'shed': _shed,
    };
    _disk = _drawn = _read = _readBytes = _failed = _shed = _drawMs = 0;
    return s;
  }

  String get _dir => dir();

  /// Where the map's tile [z]/[x]/[y] is kept as a PNG, drawn first when it
  /// is not; null when there is no map and none was kept, or the tile could
  /// not be read. A path, not bytes: the engine reads it from disk.
  Future<String?> tileFile(int z, int x, int y) {
    final key = '$z/$x/$y';
    // A block, not an arrow: `remove` returns this very future, and
    // whenComplete would wait for it, forever (as StationVisits.to notes).
    return _pending[key] ??= _tileFile(z, x, y).whenComplete(() {
      _pending.remove(key);
    });
  }

  Future<String?> _tileFile(int z, int x, int y) async {
    // Kept on disk: the current map's, else the last station map's (off
    // the grid), else the carried map's.
    final m0 = _map;
    final refs = m0 != null && !m0.standIn ? [m0.ref] : [await _lastRef(), m0?.ref];
    for (final ref in refs) {
      if (ref == null) continue;
      final f = File(_file(ref, z, x, y));
      try {
        if (await f.exists() && await f.length() > 0) {
          _disk++;
          return f.path;
        }
      } catch (_) {}
    }
    final m = await _open();
    if (m == null) return null;
    final job = _Job(m, z, x, y);
    _waiting.addLast(job);
    final st = status.value;
    _say(st.copyWith(phase: MapPhase.drawing, from: m.from, asked: (st.phase == MapPhase.drawing ? st.asked : 0) + 1,
        ready: st.phase == MapPhase.drawing ? st.ready : 0));
    while (_waiting.length > waitingCap) {
      _shed++;
      _waiting.removeFirst().done.complete(null);
      _tileDone();
    }
    unawaited(_drain());
    return job.done.future;
  }

  String _file(String ref, int z, int x, int y) => '${_mapDir(ref)}/$z/$x/$y.png';

  /// The folder of one map: its drawn tiles, and its kept bytes in `raw/`.
  String _mapDir(String ref) => '$_dir/${ref.split('.').first}';

  Future<String?> _lastRef() async {
    try {
      final f = File('$_dir/current');
      if (await f.exists()) return (await f.readAsString()).trim();
    } catch (_) {}
    return null;
  }

  /// The map, found and opened once; asked again a minute after finding none.
  /// Forget the map and what was drawn from it (tests; a new station).
  void reset() {
    _map = null;
    _builtin = null;
    _kept = null;
    _failedAt = DateTime.fromMillisecondsSinceEpoch(0);
    status.value = MapStatus.idle;
    _stopRetry();
    _tiles.clear();
  }

  Future<_Open?> _open() {
    final m = _map;
    if (m != null && !m.standIn) return Future.value(m);
    if (DateTime.now().difference(_failedAt) < retryAfter) {
      _retryLater();
      return m != null ? Future.value(m) : _openStandIn();
    }
    final finding = _opening ??= _find().then((f) async {
      if (f == null) {
        _failedAt = DateTime.now();
        _retryLater();
        final c = (_map != null && !_map!.builtin ? _map : null) ?? await _openStandIn();
        // The carried map is on screen: "no map" would be wrong.
        if (c != null && status.value.phase == MapPhase.none) _say(const MapStatus(MapPhase.ready));
        return c;
      }
      _map = f;
      generation++;
      _stopRetry();
      opened._tell(); // the views redraw from the better map
      return f;
    }).whenComplete(() => _opening = null);
    // With the carried map open, a tile does not wait on the search.
    return m != null ? Future.value(m) : finding;
  }

  Future<_Open?>? _builtin;

  /// Rises when a station's map replaces the carried one: tiles drawn from
  /// the carried map are asked again under a new key.
  int generation = 0;

  /// What is shown while no station's map is open: the last station map
  /// from the bytes kept on this device, else the carried map.
  Future<_Open?> _openStandIn() async => await _openKept() ?? await _openBuiltin();

  Future<_Open?>? _kept;

  /// The last station map, opened from its kept bytes alone (no station in
  /// reach). Null when none was kept, or its header was not. A tile whose
  /// bytes were never read is not there (its PNG may still be).
  Future<_Open?> _openKept() => _kept ??= () async {
        final ref = await _lastRef();
        if (ref == null || ref.isEmpty) return null;
        try {
          final archive =
              // ignore: invalid_use_of_visible_for_testing_member
              await pm.PmTilesArchive.fromReadAt(_KeptReadAt(_mapDir(ref), null));
          await _loadTheme();
          final o = _Open(ref, archive, archive.header.maxZoom, archive.header.tileCompression, '',
              kept: true);
          if (_map == null || _map!.builtin) {
            _map = o;
            generation++;
            LogService.instance.add('map: ${ref.substring(0, 8)} (z${o.maxZoom}) from what this device kept');
            opened._tell();
          }
          return _map;
        } catch (_) {
          // Nothing kept of it (a map from before bytes were kept).
          _kept = null;
          return null;
        }
      }();

  /// The carried map, copied out of the app once and read from disk.
  Future<_Open?> _openBuiltin() => _builtin ??= () async {
        final asset = builtinAsset;
        if (asset == null) return null;
        try {
          final name = asset.split('/').last;
          final f = File('$_dir.builtin/$name');
          if (!await f.exists()) {
            final data = await rootBundle.load(asset);
            await f.parent.create(recursive: true);
            final tmp = File('${f.path}.part');
            await tmp.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
            await tmp.rename(f.path);
          }
          final archive =
              // ignore: invalid_use_of_visible_for_testing_member
              await pm.PmTilesArchive.fromReadAt(_FileReadAt(await f.open()));
          await _loadTheme();
          final o = _Open(name, archive, archive.header.maxZoom, archive.header.tileCompression, '',
              builtin: true);
          if (_map == null) {
            _map = o;
            LogService.instance.add('map: the carried world map (z${o.maxZoom}) until a station has one');
            opened._tell();
          }
          return _map;
        } catch (e) {
          LogService.instance.add('map: the carried map failed: $e');
          return null;
        }
      }();

  Future<void> _loadTheme() async {
    _themeJson ??= jsonDecode(await rootBundle.loadString('assets/maps/black.json'))
        as Map<String, dynamic>;
    _theme ??= vtr.ThemeReader().read(_themeJson!);
    _worker ??= await _DecodeWorker.spawn(_themeJson!);
  }

  /// No map yet and a map on screen: try again when Reticulum reaches
  /// somebody new (performance.md 8.31, shape 3), or at the latest after
  /// [retryAfter] (a one-shot deadline, re-armed only by another failure).
  void _retryLater() {
    if (_retryAt != null || !opened.watched) return;
    void again() {
      _stopRetry();
      if ((_map != null && !_map!.standIn) || !opened.watched) return;
      _failedAt = DateTime.fromMillisecondsSinceEpoch(0);
      unawaited(_open());
    }

    _retryAt = Timer(retryAfter, again);
    // The station found a map, or ended a search: ask it again at once.
    final news = borrowNews();
    if (news != null) {
      void heard() => again();
      news.addListener(heard);
      _newsOff = () => news.removeListener(heard);
    }
    final rns = RnsService.instance;
    for (final s in [rns.uplinkUps, rns.relayPeerFound]) {
      _retrySubs.add(s.listen((_) {
        // A busy mesh finds peers often: at most one try per few seconds.
        if (DateTime.now().difference(_failedAt) >= _retryGap) again();
      }));
    }
  }

  static const Duration _retryGap = Duration(seconds: 5);

  void Function()? _newsOff;

  void _stopRetry() {
    _retryAt?.cancel();
    _retryAt = null;
    _newsOff?.call();
    _newsOff = null;
    for (final s in _retrySubs) {
      unawaited(s.cancel());
    }
    _retrySubs.clear();
  }

  Future<_Open?> _find() async {
    final own = await station();
    if (own == null) {
      _say(const MapStatus(MapPhase.none));
      return null;
    }
    var from = '';
    try {
      // Asked each time (StationVisit.services keeps its first answer, which
      // may come before the station has borrowed a map). A station holding
      // none asks the archivers it hears first, which takes a while.
      _say(const MapStatus(MapPhase.finding));
      final r = await own.call('GET', '/api/services');
      final maps = r?.json['maps'];
      final pick = pickWorldMap(maps);
      if (pick == null) {
        // Still asking the archivers: the station tells us when it ends
        // (borrowNews), and only then is there nothing in reach.
        final still = searching();
        LogService.instance.add(still
            ? 'map: the station is still asking the archivers for a map'
            : 'map: no world map shared or borrowed yet');
        _say(MapStatus(still ? MapPhase.finding : MapPhase.none));
        return null;
      }
      for (final m in maps as List) {
        if (m is Map && m['ref'] == pick.ref) from = '${m['from'] ?? ''}';
      }
      _say(MapStatus(MapPhase.opening, from: from));
      final archive =
          // ignore: invalid_use_of_visible_for_testing_member
          await pm.PmTilesArchive.fromReadAt(_KeptReadAt(_mapDir(pick.ref), _VisitReadAt(own, pick.ref, (n) {
        _read++;
        _readBytes += n;
        final st = status.value;
        _say(st.copyWith(bytes: st.bytes + n));
      })));
      await _loadTheme();
      await _keepOnly(pick.ref);
      LogService.instance.add('map: ${pick.ref.substring(0, 8)} (z${archive.header.maxZoom})');
      _say(MapStatus(MapPhase.ready, from: from, bytes: status.value.bytes));
      return _Open(pick.ref, archive, archive.header.maxZoom, archive.header.tileCompression, from);
    } catch (e) {
      LogService.instance.add('map: opening it failed: $e');
      _say(MapStatus(MapPhase.unreachable, from: from));
      return null;
    }
  }

  /// Tiles of an older map go when a newer one opens; its name is kept for
  /// a start with nobody in reach.
  Future<void> _keepOnly(String ref) async {
    final keep = ref.split('.').first;
    try {
      final d = Directory(_dir);
      await d.create(recursive: true);
      await for (final e in d.list()) {
        if (e is Directory && e.uri.pathSegments.where((s) => s.isNotEmpty).last != keep) {
          await e.delete(recursive: true);
        }
      }
      await File('$_dir/current').writeAsString(ref);
    } catch (_) {}
  }

  /// One tile at a time, a frame between them: drawing is UI-isolate work.
  Future<void> _drain() async {
    if (_drawing) return;
    _drawing = true;
    try {
      while (_waiting.isNotEmpty) {
        // The newest first: the view that asked last is the one on screen.
        final job = _waiting.removeLast();
        String? png;
        try {
          png = await _make(job);
        } catch (e) {
          _failed++;
        }
        job.done.complete(png);
        _tileDone();
        await breathe();
      }
    } finally {
      _drawing = false;
    }
  }

  /// One asked tile drawn (or given up): the view's share moves; all of them
  /// ready, nothing left to tell.
  void _tileDone() {
    final st = status.value;
    if (st.phase != MapPhase.drawing) return;
    _say(_waiting.isEmpty && st.ready + 1 >= st.asked
        ? MapStatus.idle.copyWith(from: st.from, bytes: st.bytes)
        : st.copyWith(ready: st.ready + 1));
  }

  Future<String?> _make(_Job j) async {
    final m = j.map;
    final s = hostedSource(j.z, j.x, j.y, m.maxZoom);
    final key = '${s.z}/${s.x}/${s.y}';
    var tile = _tiles.remove(key);
    if (tile == null) {
      final t = await m.archive.tile(pm.ZXY(s.z, s.x, s.y).toTileId());
      final List<int> raw;
      try {
        raw = t.compressedBytes();
      } on pm.TileNotFoundException {
        return null;
      }
      final data = await _worker!.decode(Uint8List.fromList(raw), m.compression.index);
      if (data == null) return null;
      tile = data.toTile();
    }
    _tiles[key] = tile;
    while (_tiles.length > _tilesKept) {
      _tiles.remove(_tiles.keys.first);
    }
    final sw = Stopwatch()..start();
    final png = await _draw(tile, s.dz, s.sx, s.sy, j.z);
    _drawMs += sw.elapsedMilliseconds;
    _drawn++;
    if (png == null) return null;
    final f = File(_file(m.ref, j.z, j.x, j.y));
    await f.parent.create(recursive: true);
    await f.writeAsBytes(png);
    return f.path;
  }

  Future<Uint8List?> _draw(vtr.Tile tile, int dz, int sx, int sy, int z) async {
    const size = 256.0;
    final f = (1 << dz).toDouble();
    final px = (size * pixelRatio).round();
    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec, ui.Rect.fromLTWH(0, 0, px.toDouble(), px.toDouble()));
    canvas.scale(pixelRatio * f);
    canvas.translate(-sx * size / f, -sy * size / f);
    vtr.Renderer(theme: _theme!).render(
      canvas,
      vtr.TileSource(tileset: vtr.Tileset({'protomaps': tile})),
      clip: ui.Rect.fromLTWH(sx * size / f, sy * size / f, size / f, size / f),
      zoomScaleFactor: f,
      zoom: z.toDouble(),
      rotation: 0,
    );
    final img = await rec.endRecording().toImage(px, px);
    try {
      final b = await img.toByteData(format: ui.ImageByteFormat.png);
      return b?.buffer.asUint8List();
    } finally {
      img.dispose();
    }
  }
}

class _Open {
  _Open(this.ref, this.archive, this.maxZoom, this.compression, this.from,
      {this.builtin = false, this.kept = false});
  final String ref;

  /// The world map the app carries, not a station's.
  final bool builtin;

  /// The last station map, opened from the bytes kept on this device
  /// because no station was in reach: shown, and replaced when one is.
  final bool kept;

  /// Shown until a station's map opens: the carried map, or the kept one.
  bool get standIn => builtin || kept;

  /// The station it is read from ('' when this device's own).
  final String from;
  final pm.PmTilesArchive archive;
  final int maxZoom;
  final pm.Compression compression;
}

class _Job {
  _Job(this.map, this.z, this.x, this.y);
  final _Open map;
  final int z, x, y;
  final Completer<String?> done = Completer();
}

/// The map file read through a visit to this phone's own station: its own
/// map from disk, or a borrowed one from the archiver that holds it. A
/// range may come back shorter than asked (a link's part); the rest is
/// asked for until the range is whole.
class _VisitReadAt implements pm.ReadAt {
  _VisitReadAt(this.visit, this.ref, this.onRead);
  final StationVisit visit;
  final String ref;
  final void Function(int bytes) onRead;

  @override
  Future<ByteStream> readAt(int offset, int length) async {
    final out = BytesBuilder(copy: false);
    var at = offset, left = length;
    while (left > 0) {
      final r = await visit.call('GET', '${WebChatApi.filePath}$ref', const {}, null,
          {'Range': 'bytes=$at-${at + left - 1}'});
      final b = r?.bytes;
      if (r == null || (r.status != 206 && r.status != 200) || b == null || b.isEmpty) break;
      onRead(b.length);
      out.add(b);
      at += b.length;
      left -= b.length;
      if (r.status == 200) break; // the whole file, short of the range
    }
    if (out.isEmpty) throw StateError('map: no bytes at $offset');
    return ByteStream.fromBytes(out.takeBytes());
  }

  @override
  Future<void> close() async {}
}

/// A map's bytes kept on this device as they are first read: each range
/// pmtiles asks for (the header with the root directory, a leaf directory,
/// one tile's data) is one file under `<map>/raw/`, named by where it starts
/// and how long it is. Those ranges are the same every time a map is read,
/// so a range read once is never asked of a station again. [from] null:
/// only what is kept (no station in reach).
class _KeptReadAt implements pm.ReadAt {
  _KeptReadAt(String mapDir, this.from) : _raw = '$mapDir/raw';
  final String _raw;
  final pm.ReadAt? from;
  int _tmp = 0;

  @override
  Future<ByteStream> readAt(int offset, int length) async {
    final f = File('$_raw/$offset-$length');
    try {
      if (await f.exists()) return ByteStream(f.openRead());
    } catch (_) {}
    final src = from;
    if (src == null) throw StateError('map: nothing kept at $offset');
    final b = await (await src.readAt(offset, length)).toBytes();
    try {
      // Written aside and renamed: a half-written range is never read.
      await f.parent.create(recursive: true);
      final t = File('${f.path}.${_tmp++}.part');
      await t.writeAsBytes(b, flush: true);
      await t.rename(f.path);
    } catch (_) {}
    return ByteStream.fromBytes(b);
  }

  @override
  Future<void> close() async => from?.close();
}

/// The carried map, read from its copy on disk.
class _FileReadAt implements pm.ReadAt {
  _FileReadAt(this.f);
  final RandomAccessFile f;
  Future<void> _last = Future.value();

  @override
  Future<ByteStream> readAt(int offset, int length) {
    // One read at a time: a RandomAccessFile allows no overlapping calls.
    final r = _last.then((_) async {
      await f.setPosition(offset);
      return ByteStream.fromBytes(await f.read(length));
    });
    _last = r.then((_) {}, onError: (_) {});
    return r;
  }

  @override
  Future<void> close() => f.close();
}

/// Tiles decoded off the UI isolate: one long-lived worker (performance.md
/// 8.1), asked by id. Gunzip, protobuf, and the layers the style draws.
class _DecodeWorker {
  _DecodeWorker._(this._to);
  final SendPort _to;
  final Map<int, Completer<vtr.TileData?>> _asked = {};
  int _id = 0;

  static Future<_DecodeWorker> spawn(Map<String, dynamic> theme) async {
    final from = ReceivePort('map-decode');
    final ready = Completer<SendPort>();
    _DecodeWorker? w;
    from.listen((msg) {
      if (msg is SendPort) {
        ready.complete(msg);
      } else if (msg is List && w != null) {
        w._asked.remove(msg[0] as int)?.complete(msg[1] as vtr.TileData?);
      }
    });
    await Isolate.spawn(_main, [from.sendPort, jsonEncode(theme)], debugName: 'map-decode');
    return w = _DecodeWorker._(await ready.future);
  }

  Future<vtr.TileData?> decode(Uint8List bytes, int compression) {
    final id = ++_id;
    final c = _asked[id] = Completer();
    _to.send([id, TransferableTypedData.fromList([bytes]), compression]);
    return c.future;
  }

  static void _main(List args) {
    final back = args[0] as SendPort;
    final factory = vtr.TileFactory(
        vtr.ThemeReader().read(jsonDecode(args[1] as String) as Map<String, dynamic>),
        const vtr.Logger.noop());
    final inbox = ReceivePort();
    back.send(inbox.sendPort);
    inbox.listen((msg) {
      final m = msg as List;
      vtr.TileData? data;
      try {
        final raw = (m[1] as TransferableTypedData).materialize().asUint8List();
        final bytes = pm.Tile(0, bytes: raw, compression: pm.Compression.values[m[2] as int]).bytes();
        data = factory.createTileData(vtr.VectorTileReader().read(Uint8List.fromList(bytes)));
      } catch (_) {}
      back.send([m[0], data]);
    });
  }
}
