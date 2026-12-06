// Map tiles on the web build: none. The hosted map is read through this
// device's own station, which a browser build does not run; the map shows its
// dark ground and the stations on it.

import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../services/map_status.dart';

/// The one tile template every map uses (services/hosted_map_io.dart).
const String kHostedTiles = 'xprs-map:{z}/{x}/{y}';

ImageProvider tileImageProvider(String url) => MemoryImage(_none);

/// Never rings: there is no map to open here.
final Listenable tilesChanged = ChangeNotifier();

/// Always ready: nothing is read here.
final ValueListenable<MapStatus> mapStatus = ValueNotifier(MapStatus.idle);

final _none = Uint8List(0);

Future<int> prefetchTiles(List<String> urls,
        {void Function(int done, int total)? onProgress,
        bool Function()? cancelled}) async =>
    0;
