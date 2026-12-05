// Map tiles on native (desktop/mobile): the hosted world map an archiver
// shares, found over Reticulum and drawn dark (services/hosted_map_io.dart),
// kept on disk. Never a tile server: XPRS works off the grid.

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../services/hosted_map_io.dart';

export '../../services/hosted_map_io.dart' show kHostedTiles;

/// The tile a [kHostedTiles] URL names ("xprs-map:z/x/y").
ImageProvider tileImageProvider(String url) => _HostedTile(url);

(int, int, int)? _zxy(String url) {
  if (!url.startsWith('xprs-map:')) return null;
  final p = url.substring(9).split('/');
  if (p.length != 3) return null;
  final z = int.tryParse(p[0]), x = int.tryParse(p[1]), y = int.tryParse(p[2]);
  return z == null || x == null || y == null ? null : (z, x, y);
}

/// Draw and keep [urls] for using the map off-grid. Tiles already kept are
/// read from disk and skipped. [onProgress] reports done/total; [cancelled]
/// stops it between tiles. Returns how many tiles are now held.
Future<int> prefetchTiles(List<String> urls,
    {void Function(int done, int total)? onProgress,
    bool Function()? cancelled}) async {
  var done = 0, held = 0;
  for (final url in urls) {
    if (cancelled?.call() ?? false) break;
    final t = _zxy(url);
    if (t != null && await HostedMap.instance.tileFile(t.$1, t.$2, t.$3) != null) held++;
    onProgress?.call(++done, urls.length);
  }
  return held;
}

class _HostedTile extends ImageProvider<_HostedTile> {
  final String url;
  _HostedTile(this.url);

  @override
  Future<_HostedTile> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_HostedTile>(this);

  @override
  ImageStreamCompleter loadImage(_HostedTile key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(codec: _load(decode), scale: 1.0, debugLabel: url);

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    final t = _zxy(url);
    final path = t == null ? null : await HostedMap.instance.tileFile(t.$1, t.$2, t.$3);
    if (path == null) throw StateError('map: no tile $url');
    return decode(await ui.ImmutableBuffer.fromFilePath(path));
  }

  @override
  bool operator ==(Object other) => other is _HostedTile && other.url == url;

  @override
  int get hashCode => url.hashCode;
}
