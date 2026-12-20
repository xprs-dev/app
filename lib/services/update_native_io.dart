// Native (dart:io) implementation of the Updates panel operations: download an
// artifact to disk with progress, and apply it per platform —
//   Android: launch the system package installer (MethodChannel -> FileProvider)
//   Windows: run the Inno Setup installer silently, then quit
//   Linux:   extract the tar.gz, stage an apply-update.sh that swaps the binary
//            + data/lib after we exit, then restart
// Mirrors xprs's flow. Selected on every dart:io target via update_native.dart.

import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'background_service.dart';
import 'update_models.dart';

/// sha256 of the file at [path], read in 64 KiB chunks.
///
/// Top-level so it can be the body of an `Isolate.run`. Bounded memory whatever
/// the file size: an update artifact is 47-61 MB and must never be materialised
/// as one `Uint8List` (docs/performance.md 8.7 — a page fetched to be counted,
/// and its general form: if the answer is a digest, do not hold the input).
Future<String> sha256OfFile(String path) async {
  final catcher = _DigestSink();
  final input = crypto.sha256.startChunkedConversion(catcher);
  final raf = await File(path).open();
  try {
    const chunkSize = 1 << 16; // 64 KiB
    while (true) {
      final chunk = await raf.read(chunkSize);
      if (chunk.isEmpty) break;
      input.add(chunk);
    }
  } finally {
    await raf.close();
  }
  input.close();
  final b = catcher.value!.bytes;
  final sb = StringBuffer();
  for (final x in b) {
    sb.write(x.toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
}

class _DigestSink implements Sink<crypto.Digest> {
  crypto.Digest? value;
  @override
  void add(crypto.Digest data) => value = data;
  @override
  void close() {}
}

class UpdateNative {
  static const _channel = MethodChannel('com.xprs.app/updates');

  static bool get supported => true;

  static Future<String?> supportDir() async {
    try {
      final base = await getApplicationSupportDirectory();
      final dir = Directory('${base.path}/updates');
      if (!await dir.exists()) await dir.create(recursive: true);
      return dir.path;
    } catch (e) {
      debugPrint('UpdateNative.supportDir failed: $e');
      return null;
    }
  }

  /// The app's external files dir on Android (where DownloadManager is told to
  /// put artifacts). The mirror stages into a sibling of it so that moving a
  /// finished download into a folder is a rename on the same volume rather than
  /// a 61 MB copy. Null off Android, or when the bridge is unavailable.
  static Future<String?> externalFilesDir() async {
    if (!Platform.isAndroid) return null;
    try {
      final dirs = await getExternalStorageDirectories();
      if (dirs == null || dirs.isEmpty) return null;
      return dirs.first.path;
    } catch (e) {
      debugPrint('UpdateNative.externalFilesDir failed: $e');
      return null;
    }
  }

  /// Stream-download [url] to the support dir (or [dir]) as [filename],
  /// reporting bytes. Returns the saved path, or null on failure.
  static Future<String?> download(
    String url,
    String filename,
    void Function(int received, int total) onProgress, {
    String? dir,
  }) async {
    dir ??= await supportDir();
    if (dir == null) return null;
    final dest = '$dir/$filename';
    final client = http.Client();
    IOSink? sink;
    try {
      final req = http.Request('GET', Uri.parse(url))
        ..headers['User-Agent'] = 'xprs-updater';
      final resp = await client.send(req);
      if (resp.statusCode != 200) {
        debugPrint('UpdateNative.download HTTP ${resp.statusCode}');
        return null;
      }
      // Content-Length counts bytes on the wire; package:http hands over the
      // DECODED stream. A gzip-encoded answer (GitHub Pages does this) then
      // reads as "truncated" forever, and the mirror downloads it again and
      // again: 28,725,130 received against 28,213,684 advertised, twice a
      // minute, 39% of the main isolate. The length is a check only when
      // nothing was encoded.
      final encoded = (resp.headers['content-encoding'] ?? '').isNotEmpty;
      final total = encoded ? 0 : (resp.contentLength ?? 0);
      final file = File(dest);
      sink = file.openWrite();
      var received = 0;
      await for (final chunk in resp.stream) {
        sink.add(chunk);
        received += chunk.length;
        onProgress(received, total);
      }
      await sink.flush();
      await sink.close();
      sink = null;
      // Reject a truncated transfer: a partial APK/installer is what surfaces as
      // "package appears to be invalid". If the server advertised a length and we
      // got fewer bytes, treat it as a failed download rather than handing a
      // half-written file to the installer.
      if (total > 0 && received != total) {
        debugPrint('UpdateNative.download truncated: $received/$total');
        try {
          await file.delete();
        } catch (_) {}
        return null;
      }
      return dest;
    } catch (e) {
      debugPrint('UpdateNative.download failed: $e');
      try {
        await sink?.close();
      } catch (_) {}
      return null;
    } finally {
      client.close();
    }
  }

  /// Write already-fetched [bytes] (a binary pulled over Reticulum) to the
  /// support dir as [filename], reporting progress, and return the saved path.
  /// The Reticulum transfer streams the whole content into memory first (a
  /// Resource), so this is a single write; we still report 0%->100% for the UI.
  static Future<String?> writeBytes(
    String filename,
    Uint8List bytes,
    void Function(int received, int total) onProgress, {
    String? dir,
  }) async {
    dir ??= await supportDir();
    if (dir == null) return null;
    final dest = '$dir/$filename';
    try {
      onProgress(0, bytes.length);
      await File(dest).writeAsBytes(bytes, flush: true);
      onProgress(bytes.length, bytes.length);
      return dest;
    } catch (e) {
      debugPrint('UpdateNative.writeBytes failed: $e');
      return null;
    }
  }

  /// The device's supported ABIs in preference order (Android Build.SUPPORTED_ABIS),
  /// used to pick the matching per-ABI split APK. Empty on non-Android / on error.
  static Future<List<String>> supportedAbis() async {
    if (!Platform.isAndroid) return const [];
    try {
      final abis = await _channel.invokeMethod<List<dynamic>>('getSupportedAbis');
      return abis?.map((e) => e.toString()).toList() ?? const [];
    } catch (_) {
      return const [];
    }
  }

  /// The package that installed this app on Android (an app store, the system
  /// package installer, or null for adb and unknown). Null off Android.
  static Future<String?> installerPackage() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>('installerPackage');
    } catch (_) {
      return null;
    }
  }

  /// Show this app in an installed F-Droid client (or on f-droid.org when
  /// there is none). Returns what was opened: a client package, "web", or null.
  static Future<String?> openFdroid() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>('openFdroid');
    } catch (_) {
      return null;
    }
  }

  /// Whether the APK at [path] is this app signed with the running app's
  /// key (Android); true elsewhere, where nothing is installed this way.
  static Future<bool> apkSameSigner(String path) async {
    if (!Platform.isAndroid) return true;
    try {
      return (await _channel
              .invokeMethod<bool>('apkSameSigner', {'path': path})) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> canInstall() async {
    if (!Platform.isAndroid) return true;
    try {
      return (await _channel.invokeMethod<bool>('canInstallPackages')) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> openInstallSettings() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('openInstallPermissionSettings');
    } catch (_) {}
  }

  static Future<void> apply(UpdatePlatform platform, String path) async {
    switch (platform) {
      case UpdatePlatform.android:
        await _channel.invokeMethod('installApk', {'filePath': path});
        return;
      case UpdatePlatform.windows:
        await _applyWindows(path);
        return;
      case UpdatePlatform.linux:
        await _applyLinux(path);
        return;
      default:
        return;
    }
  }

  static Future<void> _applyWindows(String setupPath) async {
    if (setupPath.toLowerCase().endsWith('.exe')) {
      // Inno Setup installer: close the running app, replace, restart.
      await Process.start(
        setupPath,
        ['/SILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CLOSEAPPLICATIONS'],
        mode: ProcessStartMode.detached,
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      exit(0);
    }
  }

  static Future<void> _applyLinux(String tarGzPath) async {
    final appDir = File(Platform.resolvedExecutable).parent.path;
    final stage = Directory('$appDir/.xprs-update');
    if (await stage.exists()) await stage.delete(recursive: true);
    await stage.create(recursive: true);

    // Extract tar.gz (top-level: xprs, data/, lib/).
    final bytes = await File(tarGzPath).readAsBytes();
    final tar = TarDecoder().decodeBytes(GZipDecoder().decodeBytes(bytes));
    for (final f in tar) {
      final outPath = '${stage.path}/${f.name}';
      if (f.isFile) {
        final of = File(outPath);
        await of.create(recursive: true);
        await of.writeAsBytes(f.content as List<int>);
      } else {
        await Directory(outPath).create(recursive: true);
      }
    }

    // Stage the apply script: wait for us to exit, swap files, restart.
    final script = File('${stage.path}/apply-update.sh');
    await script.writeAsString('''#!/usr/bin/env bash
set -e
APPDIR="\$1"; STAGE="\$2"; PID="\$3"
for i in \$(seq 1 60); do kill -0 "\$PID" 2>/dev/null || break; sleep 0.5; done
cp -f "\$STAGE/xprs" "\$APPDIR/xprs" 2>/dev/null || true
[ -d "\$STAGE/data" ] && cp -rf "\$STAGE/data" "\$APPDIR/" || true
[ -d "\$STAGE/lib" ] && cp -rf "\$STAGE/lib" "\$APPDIR/" || true
chmod +x "\$APPDIR/xprs" 2>/dev/null || true
rm -rf "\$STAGE"
nohup "\$APPDIR/xprs" >/dev/null 2>&1 &
''');
    await Process.run('chmod', ['+x', script.path]);
    await Process.start(
      'bash',
      [script.path, appDir, stage.path, '$pid'],
      mode: ProcessStartMode.detached,
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
    exit(0);
  }

  // ── Android system DownloadManager ──────────────────────────────────
  // A process-independent background download: it survives the app being
  // closed, auto-resumes an interrupted transfer, and only reports success once
  // the whole file is on disk. Used for the xprs.dev HTTP(S) feed so
  // leaving the Update panel (or the app) doesn't stop or corrupt the download.

  /// True only where the DownloadManager path applies (Android).
  static bool get hasDownloadManager => Platform.isAndroid;

  /// Enqueue [url] as [filename]; returns the DownloadManager id, or null on
  /// failure. Poll it with [pollDownload].
  ///
  /// With [overMetered] false the DownloadManager holds the job until the
  /// device is on an unmetered network (Wi-Fi), and resumes it by itself.
  static Future<int?> enqueueDownload(
      String url, String filename, String title,
      {bool overMetered = true}) async {
    if (!Platform.isAndroid) return null;
    try {
      final id = await _channel.invokeMethod<int>('enqueueDownload', {
        'url': url,
        'filename': filename,
        'title': title,
        'overMetered': overMetered,
      });
      return (id == null || id < 0) ? null : id;
    } catch (e) {
      debugPrint('UpdateNative.enqueueDownload failed: $e');
      return null;
    }
  }

  /// Whether the active network is metered (mobile data, a metered hotspot).
  /// False off Android, and when it cannot be told.
  static Future<bool> isMetered() async {
    if (!Platform.isAndroid) return false;
    try {
      return (await _channel.invokeMethod<bool>('isMetered')) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Poll a DownloadManager job. Returns a map with keys:
  ///   status: 'pending'|'running'|'paused'|'success'|'failed'|'unknown'
  ///   downloaded/total: int bytes (total -1 until Content-Length known)
  ///   localPath: String? absolute path once successful
  ///   reason: int failure/paused reason code
  static Future<Map<String, dynamic>> pollDownload(int id) async {
    if (!Platform.isAndroid) return const {'status': 'unknown'};
    try {
      final r =
          await _channel.invokeMethod<Map<dynamic, dynamic>>('queryDownload', {
        'id': id,
      });
      if (r == null) return const {'status': 'unknown'};
      return r.map((k, v) => MapEntry(k.toString(), v));
    } catch (e) {
      debugPrint('UpdateNative.pollDownload failed: $e');
      return const {'status': 'unknown'};
    }
  }

  /// Integrity-check a downloaded artifact before we hand it to the installer.
  /// Rejects a missing/tiny file, a size mismatch (a truncated APK is what shows
  /// as "package appears to be invalid"), and a sha256 mismatch when the feed
  /// advertised one. Passing 0/'' skips that particular check.
  static Future<bool> verifyFile(String path,
      {int expectedSize = 0, String expectedSha = ''}) async {
    try {
      final f = File(path);
      if (!await f.exists()) return false;
      final len = await f.length();
      if (len < 1000) return false;
      if (expectedSize > 0 && len != expectedSize) {
        debugPrint('UpdateNative.verifyFile size $len != $expectedSize');
        return false;
      }
      if (expectedSha.isNotEmpty) {
        // On a worker isolate, chunked: this used to be
        // `sha256.convert(await f.readAsBytes())`, which put the whole 61 MB
        // APK on the calling isolate — the shape docs/performance.md 8.7 is
        // about, on the phone least able to absorb it.
        final got = await BackgroundService.runOffThread(
          () async => sha256OfFile(path),
        );
        if (got.toLowerCase() != expectedSha.toLowerCase()) {
          debugPrint('UpdateNative.verifyFile sha $got != $expectedSha');
          return false;
        }
      }
      return true;
    } catch (e) {
      debugPrint('UpdateNative.verifyFile failed: $e');
      return false;
    }
  }

  /// Cancel/forget a DownloadManager job (removes any partial file).
  static Future<void> removeDownload(int id) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('removeDownload', {'id': id});
    } catch (_) {}
  }

  // Android download foreground service (keeps the download alive when
  // backgrounded + shows a progress notification). No-ops on other platforms.
  static void serviceStart(String text) {
    if (!Platform.isAndroid) return;
    _channel.invokeMethod('startDownloadService', {'text': text}).catchError(
        (_) => null);
  }

  static void serviceProgress(int percent, String status) {
    if (!Platform.isAndroid) return;
    _channel.invokeMethod('updateDownloadProgress',
        {'progress': percent, 'status': status}).catchError((_) => null);
  }

  static void serviceStop() {
    if (!Platform.isAndroid) return;
    _channel.invokeMethod('stopDownloadService').catchError((_) => null);
  }
}
