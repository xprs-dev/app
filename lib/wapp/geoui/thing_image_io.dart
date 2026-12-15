// A thing's picture on native: fetched once, kept in the app's own folder
// (CoreHost.appSupportDir; HOME is "/" on Android), and read from there
// afterwards, so the Devices list shows a board at once and off the grid.
// A fetch that fails says why in the log, and gives up after 20 s.

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:xprs_core/src/platform/core_host.dart' show CoreHost;

import '../../services/log_service.dart';

ImageProvider thingPictureProvider(String url) => _ThingPicture(url);

const Map<String, String> _headers = {'User-Agent': 'XPRS/1 (+https://xprs.dev)'};

String? _dir;

const int _maxBytes = 4 * 1024 * 1024;

Future<File> _fileFor(String url) async {
  final dir = _dir ??= '${await CoreHost.appSupportDir() ?? Directory.systemTemp.path}/cache/things';
  return File('$dir/${sha256.convert(utf8.encode(url))}.img');
}

Future<Uint8List> _bytes(String url) async {
  final file = await _fileFor(url);
  try {
    // Streamed, and only up to _maxBytes: a product photo is a few hundred
    // KB, and anything larger in this folder is not one to decode.
    if (await file.exists() && await file.length() <= _maxBytes) {
      final out = BytesBuilder(copy: false);
      await for (final chunk in file.openRead()) {
        out.add(chunk);
      }
      if (out.length > 0) return out.takeBytes();
    }
  } catch (_) {/* read it from the network */}
  final http.Response resp;
  try {
    resp = await http
        .get(Uri.parse(url), headers: _headers)
        .timeout(const Duration(seconds: 20));
  } catch (e) {
    LogService.instance.add('picture: $url failed: $e');
    rethrow;
  }
  if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) {
    LogService.instance.add('picture: $url answered ${resp.statusCode}');
    throw NetworkImageLoadException(statusCode: resp.statusCode, uri: Uri.parse(url));
  }
  try {
    await file.parent.create(recursive: true);
    await file.writeAsBytes(resp.bodyBytes);
  } catch (e) {
    LogService.instance.add('picture: not kept: $e');
  }
  return resp.bodyBytes;
}

class _ThingPicture extends ImageProvider<_ThingPicture> {
  final String url;
  _ThingPicture(this.url);

  @override
  Future<_ThingPicture> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_ThingPicture>(this);

  @override
  ImageStreamCompleter loadImage(_ThingPicture key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(
        codec: _load(decode),
        scale: 1.0,
        debugLabel: url,
      );

  Future<ui.Codec> _load(ImageDecoderCallback decode) async =>
      decode(await ui.ImmutableBuffer.fromUint8List(await _bytes(url)));

  @override
  bool operator ==(Object other) => other is _ThingPicture && other.url == url;

  @override
  int get hashCode => url.hashCode;
}
