/// The app's answer to `CoreHost.play`: on a phone its own page, elsewhere
/// the browser or player the person uses.
library;

import 'package:flutter/material.dart';

import '../launcher/launcher.dart' show rootNavigatorKey;
import '../platform/platform.dart' as platform;
import '../services/files/open_path.dart';
import '../wapp/native/media_play_page.dart';

Future<bool> playMedia(Uri url,
    {required String name, required String type}) async {
  final nav = rootNavigatorKey.currentState;
  if (!platform.isAndroid || nav == null) return openUrlWithSystem(url, type);
  nav.push(MaterialPageRoute<void>(
      builder: (_) => MediaPlayPage(url: url, name: name, type: type)));
  return true;
}
