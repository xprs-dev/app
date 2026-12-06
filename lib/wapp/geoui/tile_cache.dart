// Map tiles for every map: the hosted world map, drawn dark and kept on disk
// on native (tile_cache_io.dart); nothing on the web build.

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../services/map_status.dart';

import 'tile_cache_web.dart' if (dart.library.io) 'tile_cache_io.dart' as impl;

export 'tile_cache_web.dart' if (dart.library.io) 'tile_cache_io.dart' show kHostedTiles;

/// The tile a [kHostedTiles] URL names.
ImageProvider tileImageProvider(String url) => impl.tileImageProvider(url);

/// Rings when the map becomes readable: a map on screen redraws its tiles.
Listenable get tilesChanged => impl.tilesChanged;

/// What the hosted map is doing, for the pill over a map (map_status.dart).
ValueListenable<MapStatus> get mapStatus => impl.mapStatus;

/// Save tiles for off-grid use (native only; see tile_cache_io.dart).
Future<int> prefetchTiles(List<String> urls,
        {void Function(int done, int total)? onProgress,
        bool Function()? cancelled}) =>
    impl.prefetchTiles(urls, onProgress: onProgress, cancelled: cancelled);
