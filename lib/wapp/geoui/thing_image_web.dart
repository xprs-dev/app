// A thing's picture on the web build: the browser fetches and caches it.

import 'package:flutter/widgets.dart';

ImageProvider thingPictureProvider(String url) => NetworkImage(url);
