/*
 * ShareAppService on native: the web portal. An HTTP server on the local
 * network that serves the web chat, and the installers this device can hand
 * on (its own APK on Android, plus ShareLibrary's files for other systems);
 * the channel to ShareBridge.kt for the APK path and the hotspot screen.
 *
 * The portal is a switch its owner leaves on or off (`share.portal`): on, it
 * outlives the page and the app's window, and comes back at boot, so a phone
 * left on a table behaves as a station for whoever joins its network.
 *
 * Runs on the UI isolate, which is fine for what it does: the file is streamed
 * with openRead().pipe (async, chunked, never the whole APK on the heap) and
 * nothing is hashed or parsed. The platform channel is main-isolate only
 * anyway.
 */

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'background_service.dart';
import 'log_service.dart';
import 'share_app_types.dart';
import 'share_library.dart';
import 'update_models.dart';
import 'package:xprs_core/src/services/preferences_service.dart';
import 'package:xprs_core/src/services/station/station_host.dart';
import 'package:xprs_core/src/services/collections/collection_follow_io.dart';
import 'package:xprs_core/src/services/collections/collection_index_io.dart';
import 'package:xprs_core/src/services/collections/collection_shelf_io.dart';
import 'package:xprs_core/src/services/collections/torrent_downloads_io.dart';
import 'package:xprs_core/src/services/collections/torrent_twin_io.dart';
import 'package:xprs_core/src/services/terminal/client/torrent_window_link_io.dart';
import 'package:xprs_core/src/services/terminal/client/xprs_command_io.dart' show XprsCommand;
import 'web_chat_api.dart';
import 'package:xprs_core/src/services/station/rns_gateway_io.dart';
import 'package:xprs_core/src/services/station/station_web_server_io.dart';
import 'package:xprs_core/src/services/station/station_reach_io.dart';
import 'package:xprs_core/src/platform/core_host.dart';
import 'package:xprs_core/src/services/notifications/notification.dart';
import 'i18n/core_i18n.dart';
import 'package:xprs_core/src/profile/profile_service.dart';
import '../version.dart';
import '../wapp/android_foreground_service.dart';

export 'share_app_types.dart';
export 'share_library.dart' show ShareEntry, ShareLibrary;

class ShareAppService {
  ShareAppService._();
  static final ShareAppService instance = ShareAppService._();

  static const String _kPortal = 'share.portal';

  /// The portal switch as its owner left it; follows [setPortal].
  final ValueNotifier<bool> portal = ValueNotifier<bool>(false);

  /// Tried first so the URL is easy to type by hand; any free port otherwise.
  static const int preferredPort = 8642;

  static const _channel = MethodChannel('com.xprs.app/share');

  /// Completed installer downloads since the portal started.
  final ValueNotifier<int> downloads = ValueNotifier<int>(0);

  /// The web chat page, built in the `portal` repo and bundled as plain
  /// HTML: F-Droid's scanner refuses any archive in the source tree, a gzip
  /// included (it failed the v1.2.28 release build). It is gzipped once, when
  /// the server starts, for clients that take gzip.
  static const String chatAsset = 'assets/web_chat/chat_page.html';

  /// The map's libraries the page loads from this phone at `/lib/<name>`
  /// (portal page/lib/, pinned copies): the page asks no CDN, so the map
  /// works on a hotspot with no internet. Plain JS and CSS, read and gzipped
  /// the first time a visitor opens the map, then kept.
  static const String chatLibDir = 'assets/web_chat/lib/';
  static const List<String> chatLibs = [
    'leaflet.min.css',
    'leaflet.min.js',
    'pmtiles.js',
    'protomaps-leaflet.js',
  ];
  final Map<String, Future<Uint8List>> _libGz = {};

  /// The station's web side, the one a server runs too (core
  /// StationWebServer): the page, its libraries, the API, files with
  /// `Range:`, the Reticulum gateway. This phone adds its installers.
  StationWebServer? _server;
  WebChatApi? _api;
  StationReach? _reach;

  /// HTTPS when this phone has a certificate: Android lets an app bind no
  /// port under 1024, so the router maps 443 (and 80) to these.
  static const int securePort = 8443;
  String _apkPath = '';
  String _version = '';
  String _abi = '';
  int _apkSize = 0;
  List<ShareEntry> Function() _library = _liveLibrary;
  static List<ShareEntry> _liveLibrary() => ShareLibrary.instance.files.value;

  bool get running => _server != null;

  /// Whether this copy can be handed on as one file.
  bool get apkShareable => _apkPath.isNotEmpty;

  /// Everything `/app` offers: this copy's APK first, when it can be handed
  /// on, then the library (its own APK only when this copy cannot be).
  List<ShareEntry> get files => [
        if (apkShareable)
          ShareEntry(
              platform: UpdatePlatform.android,
              name: apkName,
              path: _apkPath,
              size: _apkSize,
              self: true),
        for (final e in _library())
          if (!(apkShareable && e.platform == UpdatePlatform.android)) e,
      ];

  /// Visitors that have reached the web chat since it started.
  int get visitors => _api?.visitors.length ?? 0;
  final ValueNotifier<int> visitorCount = ValueNotifier<int>(0);
  int get port => _server?.port ?? 0;
  StationWebServer? get web => _server;
  String get apkName => 'xprs-$_version.apk';

  Future<ShareApkInfo?> apkInfo() async {
    if (!Platform.isAndroid) return null;
    final m = await _channel.invokeMapMethod<String, dynamic>('apkInfo');
    if (m == null) return null;
    return ShareApkInfo(
      path: m['path'] as String? ?? '',
      splits: m['splits'] as int? ?? 0,
      size: m['size'] as int? ?? 0,
      abi: m['abi'] as String? ?? '',
    );
  }

  /// Open the system's hotspot screen (Android). False where there is none.
  Future<bool> openHotspotSettings() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('openHotspotSettings') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Read the switch and, when it is on, start the portal. At boot
  /// ([hostBoot]) and when the page opens.
  Future<void> restore() async {
    final p = await SharedPreferences.getInstance();
    portal.value = p.getBool(_kPortal) ?? false;
    if (portal.value) await _startPortal();
  }

  /// The switch. On: serve now and at every boot until switched off.
  Future<void> setPortal(bool on) async {
    portal.value = on;
    final p = await SharedPreferences.getInstance();
    await p.setBool(_kPortal, on);
    if (on) {
      await _startPortal();
    } else {
      await stop();
    }
  }

  Future<void> _startPortal() async {
    if (running) return;
    await ShareLibrary.instance.load();
    // The chat does not need the APK: a copy installed from a store in
    // pieces cannot be handed on, and can still host the chat.
    ShareApkInfo? apk;
    try {
      apk = await apkInfo();
    } catch (_) {}
    await start(
        apkPath: apk != null && apk.shareable ? apk.path : '',
        version: kAppVersion,
        abi: apk?.abi ?? '',
        apkSize: apk?.size ?? 0);
  }

  /// Start serving: the web chat at `/`, its API under `/api/`, and, when
  /// [apkPath] names one, this app's APK under `/app`. Returns the port.
  /// [port], [api] and [chatPage] are for tests; the page leaves them null
  /// and gets [preferredPort] when it is free, the live API and the bundled
  /// page.
  Future<int> start({
    String apkPath = '',
    String version = '',
    String abi = '',
    int apkSize = 0,
    int? port,
    WebChatApi? api,
    Uint8List? chatPage,
    List<ShareEntry> Function()? library,
  }) async {
    _apkPath = apkPath;
    _library = library ?? _liveLibrary;
    _version = version;
    _abi = abi;
    _apkSize = apkSize;
    if (_server != null) return _server!.port;
    _api = api ?? _liveApi();
    // The owner administers this phone before the first visitor of its own
    // network (a hotspot guest) could claim it.
    if (api == null) await StationHost.instance.ensureOwner();
    visitorCount.value = 0;
    _api!.onVisitors = (n) => visitorCount.value = n;
    final html = _chatPage = chatPage ??
        (await rootBundle.load(chatAsset)).buffer.asUint8List();
    // 80 KB deflated once per start, off the UI isolate (performance.md:
    // compression is worker work).
    final server = _newWeb(_api!, html, _chatGz = await _gzipOffThread(html));
    try {
      await server.startAnywhere(port: port ?? preferredPort);
    } on SocketException {
      await server.startAnywhere(port: 0);
    }
    _server = server;
    downloads.value = 0;
    // Sharing outlives the page: a visitor chats with the screen off. The
    // foreground service holds the process until [stop] releases it.
    unawaited(AndroidForegroundService.instance.hold(_holder));
    LogService.instance.add('share-app: serving on port ${server.port}');
    return server.port;
  }

  Uint8List? _chatPage, _chatGz;
  RnsGateway? _gateway;

  /// The station's web side with this phone's page, libraries and
  /// installers; one Reticulum gateway for the plain and the secure one.
  StationWebServer _newWeb(WebChatApi api, Uint8List page, Uint8List gz) =>
      StationWebServer(api: api, page: page, pageGz: gz, lib: _lib, extra: _installers)
        ..gateway = (_gateway ??= RnsGateway(api: api, station: api.selfCallsign));

  /// Deflate [bytes] on a worker isolate. Static on purpose: a closure made
  /// inside an instance method captures `this`, and this service reaches the
  /// archive and its Timer, which no isolate message may carry -- Share failed
  /// with "object is unsendable ... _Timer" for exactly that reason.
  static Future<Uint8List> _gzipOffThread(Uint8List bytes) =>
      BackgroundService.runOffThread(
          () async => Uint8List.fromList(gzip.encode(bytes)));

  /// The API a visitor's browser gets, wired to the core: what it posts goes
  /// through the one receive door (as heard on the hotspot's network, `lan`,
  /// through the API), which the bridge and digipeater carry on under the
  /// owner's policy; what it reads is the archive's undirected rows.
  WebChatApi _liveApi() => StationHost.instance.api ??= stationWebChatApi(
        appPath: () => files.isEmpty ? null : '/app',
        store: PreferencesService.instanceSync?.store,
      );

  void _collectionWork(CollectionJob j) {
    final running = XprsCollectionShelf.instance.jobs.where((x) => x.state == 'running');
    if (running.isEmpty) {
      unawaited(AndroidForegroundService.instance.setWork(null));
    } else if (running.first.phase == 'looking') {
      // How much there is is not known yet: what was found, a moving bar.
      final r = running.first;
      unawaited(AndroidForegroundService.instance.setWork(
          tr('wapp_host.collections.looking', {'name': r.name, 'files': '${r.files}'}),
          percent: AndroidForegroundService.moving));
    } else {
      final r = running.first;
      final pct = (r.fraction * 100).floor().clamp(0, 100);
      unawaited(AndroidForegroundService.instance.setWork(
          tr(r.kind == 'create' ? 'wapp_host.collections.making' : 'wapp_host.collections.adding',
              {'name': r.name, 'done': '${r.done}', 'files': '${r.files}', 'percent': '$pct'}),
          percent: pct));
    }
    if (j.state == 'running' || j.state == 'queued') return;
    CoreHost.notify(XprsNotification(
      level: j.state == 'done' ? NotificationLevel.success : NotificationLevel.warning,
      title: tr('wapp_host.collections.${j.state}', {'name': j.name}),
      body: j.state == 'done'
          ? tr('wapp_host.collections.done_body', {'files': '${j.done - j.failed}'})
          : j.error,
      source: 'host:collections',
      tag: 'collections:${j.id}:${j.kind}:${j.state}',
      scope: NotificationScope.system,
    ));
  }

  /// This phone as a station: the same API the hotspot page uses, answered
  /// over Reticulum links while its owner has said so (Settings). Its owner
  /// is made its administrator before anybody else can ask.
  Future<void> hostBoot() async {
    // The archiver its administrator runs, as a server runs it: the mesh
    // settings of Administration and the rooms shared with other stations.
    StationHost.instance.run(_liveApi());
    // The collections this person follows (asked when there is a reason),
    // then the ones made or kept here, served from this device.
    XprsCollectionFollows.instance.self = StationHost.instance.selfCall;
    // Where downloaded torrent files go: a folder the person finds with any
    // file manager, or the app's own while it may not write there.
    if (Platform.isAndroid) {
      if (await CoreHost.hasAllFilesAccess()) {
        TorrentDownloads.instance.root =
            () => '/storage/emulated/0/XPRS/Torrents';
      }
    } else {
      final home = Platform.environment['HOME'] ??
          Platform.environment['USERPROFILE'];
      if (home != null) {
        TorrentDownloads.instance.root = () => '$home/XPRS/Torrents';
      }
    }
    // The `xprs` command on this computer has torrents of its own: one list in
    // both while this window is open (core torrent_twin_io.dart).
    if (Platform.isLinux) {
      final cli = '${File(Platform.resolvedExecutable).parent.path}/lib/xprs-cli';
      TorrentWindowLink('${XprsCommand.defaultDataDir()}-command',
              version: kAppVersion, program: await File(cli).exists() ? [cli] : const [])
          .start();
    }
    unawaited(XprsCollectionFollows.instance
        .start()
        .then((_) => XprsCollectionShelf.instance.start())
        .then((_) => TorrentTwin.instance.opened())
        // The archiver's index of who holds which file (XPRS.md 12.9.2),
        // working while this device is a public archiver.
        .then((_) => XprsCollectionIndexer.instance.start()));
    // Work on a collection (made from a folder of gigabytes on a phone) goes
    // on with the screen off; its progress is the foreground notification's
    // text and bar, and its end is told (performance.md 8.2).
    XprsCollectionShelf.instance.jobChanges.listen(_collectionWork);
    await StationHost.instance
        .serve(PreferencesService.instanceSync?.xprsHostStation ?? true);
    // The web portal, when its owner left it on.
    await restore();
    await syncPublic();
  }

  /// A public archiver behaves as a server does: it serves its page, and the
  /// internet reaches it directly when the network lets it (its name, the
  /// router, a certificate: core StationReach). Called at boot and whenever
  /// the archiver switch changes. Off, the page stays as the portal switch
  /// says.
  Future<void> syncPublic() async {
    try {
      await _syncPublic();
    } catch (e) {
      LogService.instance.add('share-app: public archiver not served: $e');
    }
  }

  Future<void> _syncPublic() async {
    final public = PreferencesService.instanceSync?.xprsPublicArchiver ?? false;
    if (!public) {
      final r = _reach;
      _reach = null;
      await r?.stop();
      if (running && !portal.value) await stop();
      return;
    }
    if (!running) await _startPortal();
    final web = _server, api = _api;
    if (_reach != null || web == null || api == null) return;
    final support = await CoreHost.appSupportDir();
    if (support == null) return;
    final r = _reach = StationReach(
      api: api,
      web: web,
      newServer: () => _newWeb(api, _chatPage!, _chatGz!),
      dir: '$support/tls',
      callsign: api.selfCallsign,
      npub: () => ProfileService.instance.activeProfile?.npub ?? '',
      httpPort: web.port,
      httpsPort: securePort,
      address: web.address,
    );
    LogService.instance.add('share-app: public archiver; asking the router and the names keeper');
    unawaited(r.start().catchError((Object e) {
      LogService.instance.add('share-app: reach did not start: $e');
    }));
  }

  static const String _holder = 'share';

  Future<void> stop() async {
    final r = _reach;
    _reach = null;
    await r?.stop();
    final s = _server;
    _server = null;
    unawaited(AndroidForegroundService.instance.release(_holder));
    if (s != null) {
      await s.stop();
      LogService.instance.add('share-app: stopped');
    }
  }

  /// IPv4 addresses another device could reach us on, best first: a hotspot
  /// interface, then Wi-Fi, then wired, then anything else. Cellular,
  /// tunnels, VPNs and virtual bridges are left out: those are never on the
  /// same network as a device next to us.
  Future<List<String>> localAddresses() async {
    final ranked = <MapEntry<int, String>>[];
    try {
      final list = await NetworkInterface.list(type: InternetAddressType.IPv4);
      for (final ni in list) {
        final rank = shareInterfaceRank(ni.name);
        if (rank == null) continue;
        for (final a in ni.addresses) {
          if (a.isLoopback || a.isLinkLocal) continue;
          ranked.add(MapEntry(rank, a.address));
        }
      }
    } catch (_) {}
    ranked.sort((a, b) => a.key.compareTo(b.key));
    return [for (final e in ranked) e.value];
  }

  /// What only a phone serves: `/app`, the installers it can hand on, and
  /// the addresses its own APK was handed out under. True when answered.
  Future<bool> _installers(HttpRequest req) async {
    final read = req.method == 'GET' || req.method == 'HEAD';
    if (!read) return false;
    final path = req.uri.path;
    final all = files;
    if (all.isNotEmpty && (path == '/app' || path == '/app/')) {
      final res = req.response;
      res.headers.contentType = ContentType('text', 'html', charset: 'utf-8');
      res.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      res.write(_page(all));
      await res.close();
      return true;
    }
    final file = _fileFor(all, path);
    if (file == null) return false;
    await _serveFile(req, file);
    return true;
  }

  /// One of the page's libraries, gzipped off the UI isolate the first time
  /// a visitor asks, then kept; null for any other name.
  Future<Uint8List?> _lib(String name) {
    if (!chatLibs.contains(name)) return Future.value(null);
    return _libGz[name] ??= rootBundle
        .load('$chatLibDir$name')
        .then((b) => _gzipOffThread(b.buffer.asUint8List()));
  }

  /// The file [path] names: `/app/<name>`, and for this copy's APK the
  /// addresses already handed out (`/<name>`, `/xprs.apk`).
  ShareEntry? _fileFor(List<ShareEntry> all, String path) {
    for (final e in all) {
      if (path == '/app/${e.name}') return e;
      if (e.self && (path == '/${e.name}' || path == '/xprs.apk')) return e;
    }
    return null;
  }

  static ContentType _typeOf(String name) {
    final n = name.toLowerCase();
    if (n.endsWith('.apk')) {
      return ContentType('application', 'vnd.android.package-archive');
    }
    if (n.endsWith('.gz')) return ContentType('application', 'gzip');
    if (n.endsWith('.zip')) return ContentType('application', 'zip');
    return ContentType('application', 'octet-stream');
  }

  Future<void> _serveFile(HttpRequest req, ShareEntry entry) async {
    final res = req.response;
    final file = File(entry.path);

    final size = await file.length();
    var start = 0;
    var end = size; // exclusive
    // One range, the shape a browser sends to resume ("bytes=N-" or "N-M").
    final range = req.headers.value(HttpHeaders.rangeHeader);
    final m = range == null
        ? null
        : RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range.trim());
    if (m != null && (m[1]!.isNotEmpty || m[2]!.isNotEmpty)) {
      if (m[1]!.isEmpty) {
        start = size - int.parse(m[2]!).clamp(0, size);
      } else {
        start = int.parse(m[1]!);
        if (m[2]!.isNotEmpty) end = int.parse(m[2]!) + 1;
      }
      if (end > size) end = size;
      if (start >= end) {
        res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$size');
        await res.close();
        return;
      }
      res.statusCode = HttpStatus.partialContent;
      res.headers.set(
          HttpHeaders.contentRangeHeader, 'bytes $start-${end - 1}/$size');
    }
    res.headers
      ..contentType = _typeOf(entry.name)
      ..contentLength = end - start
      ..set(HttpHeaders.acceptRangesHeader, 'bytes')
      ..set('Content-Disposition', 'attachment; filename="${entry.name}"');
    if (req.method == 'HEAD') {
      await res.close();
      return;
    }
    final peer = req.connectionInfo?.remoteAddress.address ?? '?';
    await file.openRead(start, end).pipe(res);
    if (end == size) {
      downloads.value++;
      LogService.instance.add('share-app: served ${entry.name} to $peer');
    }
  }

  static const Map<UpdatePlatform, String> _labels = {
    UpdatePlatform.android: 'Android',
    UpdatePlatform.windows: 'Windows',
    UpdatePlatform.linux: 'Linux',
    UpdatePlatform.macos: 'macOS',
  };

  /// What to do with the file, per system, in a few words.
  static const Map<UpdatePlatform, String> _howTo = {
    UpdatePlatform.android:
        'Open the file. If asked, allow this browser to install apps.',
    UpdatePlatform.windows: 'Run the file and follow the installer.',
    UpdatePlatform.linux: 'Extract it and run ./xprs',
    UpdatePlatform.macos: 'Open the file and move XPRS to Applications.',
  };

  /// `/app`: one button per system. The visitor's own system goes first and
  /// stands out; the page's script decides that from the browser's own user
  /// agent, so the server stays a list of files.
  String _page(List<ShareEntry> all) {
    const esc = HtmlEscape();
    final v = esc.convert(_version);
    final rows = StringBuffer();
    for (final e in all) {
      final size =
          e.size > 0 ? ' · ${(e.size / 1e6).toStringAsFixed(0)} MB' : '';
      final abi = e.self && _abi.isNotEmpty ? ' · ${esc.convert(_abi)}' : '';
      rows.write('<div class="r" data-os="${e.platform.name}">'
          '<a class="b" href="/app/${esc.convert(e.name)}" download>'
          '${_labels[e.platform]}</a>'
          '<p class="s">${esc.convert(e.name)}$size$abi</p>'
          '<p class="s">${esc.convert(_howTo[e.platform]!)}</p></div>');
    }
    return '''<!doctype html>
<html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>XPRS $v</title>
<style>
body{font-family:sans-serif;margin:0;padding:24px 16px;background:#111;color:#eee;text-align:center}
.r{margin:0 auto 20px;max-width:420px}
a.b{display:block;margin:0 0 6px;padding:14px;border-radius:12px;background:#333;color:#fff;font-size:20px;text-decoration:none}
.r.me a.b{background:#2e7d32}
.s{color:#aaa;font-size:14px;margin:2px 0}
</style></head><body>
<h1>XPRS</h1>
<p>Version $v</p>
<div id="l">$rows</div>
<script>
(function(){var u=navigator.userAgent,o=/Android/i.test(u)?'android':/Windows/i.test(u)?'windows':/Mac OS X|Macintosh/i.test(u)&&!/iPhone|iPad/i.test(u)?'macos':/Linux|X11/i.test(u)?'linux':'';
var l=document.getElementById('l'),m=l.querySelector('[data-os="'+o+'"]');if(m){m.className+=' me';l.insertBefore(m,l.firstChild);}})();
</script>
</body></html>''';
  }
}
