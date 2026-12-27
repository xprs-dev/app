/*
 * hashFilesOnPlatform — SHA-256 of files on disk, by Android itself
 * (FileHashBridge.kt: MessageDigest, which runs in the phone's crypto
 * instructions, on a background thread). What CoreHost.hashFiles answers on
 * a phone: a collection made from a folder of gigabytes is hashed at a
 * fraction of the energy Dart's own SHA-256 costs (Hotwav, 2026-12-08).
 * One call is a group of files, so a channel trip is paid per group.
 */
import 'package:flutter/services.dart';

const MethodChannel _ch = MethodChannel('com.xprs.app/files');

/// The SHA-256 (hex) of each file at [paths], null for one not read; a large
/// file's with its piece list behind it (core `TorrentLists.join`).
Future<List<String?>> hashFilesOnPlatform(List<String> paths) async {
  final r = await _ch.invokeListMethod<String?>('sha256', {'paths': paths});
  if (r == null || r.length != paths.length) {
    throw StateError('the platform did not hash them');
  }
  return r;
}
