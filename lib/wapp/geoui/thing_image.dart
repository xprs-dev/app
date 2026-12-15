// A picture of a THING a wapp names by URL (a board's product photo from
// the firmware catalogue): kept on disk on native (thing_image_io.dart), a
// plain network image on the web build. Not the map's tiles: those are the
// hosted map's only (tile_cache.dart), and board photos went blank when the
// map stopped fetching URLs (app e27e34af).

import 'package:flutter/widgets.dart';

import 'thing_image_web.dart' if (dart.library.io) 'thing_image_io.dart' as impl;

ImageProvider thingPictureProvider(String url) => impl.thingPictureProvider(url);
