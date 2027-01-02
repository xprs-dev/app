/*
 * Native (dart:io) implementation of the XPRS remote-control HTTP API.
 * See remote_api_service.dart for the endpoint contract. Modelled on
 * xprs's LogApiService: binds InternetAddress.anyIPv4:<port>, dispatches
 * the /api/ paths, CORS-open, JSON in/out.
 */

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'remote_api_access.dart';
import 'xprs/xprs_archive.dart';
import 'xprs/xprs_monitor.dart';
import 'xprs/xprs_profiles.dart';
import 'xprs/xprs_bridge.dart';
import 'xprs/xprs_climate.dart';
import 'xprs/xprs_ingest.dart';
import 'xprs/xprs_inline_file.dart';
import 'xprs/xprs_inline_sender.dart';
import 'receive/wapp_delivery.dart';
import 'xprs/xprs_lan.dart';
import 'xprs/xprs_publisher.dart';
import 'mesh/xblob_service.dart';
import '../connections/bluetooth/ble5_bus.dart';
import 'xprs/xprs_gossip.dart';
import 'xprs/xprs_group_ops.dart';
import 'xprs/xprs_groups.dart';
import 'xprs/xprs_graph.dart';
import 'mesh/mesh_courier.dart';
import 'mesh/mesh_custody.dart';
import 'xprs/xprs_fetch.dart';
import 'package:hex/hex.dart';
import 'package:xprs_core/src/platform/usage_record.dart';
import 'package:xprs_core/src/services/files/capacity_governor.dart';
import 'package:xprs_core/src/services/files/giving.dart';
import 'package:xprs_core/src/services/xprs/xprs_knock.dart';
import 'package:xprs_core/src/services/xprs/xprs_file_catalog.dart';
import 'package:xprs_core/src/services/xprs/xprs_fw_folder.dart'
    show kXprsFirmwarePublisher, kXprsFirmwarePublisherKey;
import 'xprs/xprs_forwarder.dart';
import 'xprs/xprs_airtime.dart';
import 'xprs/xprs_body.dart';
import 'xprs/xprs_receipt.dart';
import 'xprs/xprs_packet.dart';
import 'xprs/xprs_vocab.dart';

import 'package:flutter/material.dart';

import '../connections/bluetooth/ble_service.dart';
import '../connections/wifi_direct/wifi_direct_service.dart';
import 'wifi_direct/wifi_direct_coordinator.dart';
import 'mesh/mesh_bulk_spool.dart';
import 'mesh/mesh_service.dart';
import 'mesh/mesh_store.dart';
import 'mesh/mesh_table.dart';
import 'mesh/mesh_transfer_scheduler.dart';
import 'package:xprs_core/src/services/xprs/xprs_group_index.dart' show xprsIsOpenGroupName;
import 'package:xprs_core/src/platform/os.dart' as platform;
import '../profile/profile_service.dart';
import '../profile/storage_paths.dart';
import '../util/media_archive.dart';
import '../util/media_ref.dart';
import '../util/nostr_crypto.dart';
import '../wapp/background_wapp_manager.dart';
import '../wapp/hal_collections_io.dart' show halCollectionsRequest;
import '../wapp/shared_media_fetch.dart' show resolveSharedMedia;
import '../wapp/wapp_page.dart';
import 'blossom_server.dart';
import 'files/media_file_source.dart';
import 'i2p/i2p_service.dart';
import 'log_service.dart';
import 'media/media_fetch.dart';
import 'package:xprs_core/src/services/xprs/xprs_bench_status.dart';
import 'reticulum/rns_service.dart';
import 'reticulum/rns_session.dart';
import 'power_state.dart';
import 'folders/folder_event.dart' show FolderShareType;
import 'folders/disk_folder.dart' show DiskFolderSource;
import 'xprs/xprs_folder.dart';
import 'xprs/xprs_sig.dart' show xprsProfilePubXonly, xprsProfileScalar;
import 'preferences_service.dart';
import 'hero/hero_feed_service.dart';
import 'wapp_unread_service.dart';
import 'hero/hero_inbox.dart';
import 'hero/launcher_visibility.dart';
import 'torrent_service.dart';
import '../version.dart';
import 'update_mirror_service.dart';
import 'xprs/archiver_settings.dart';
import 'firmware_mirror_service.dart';
import 'xprs/xprs_files.dart';
import 'media/media_preview.dart';
import 'xprs/xprs_file_lift.dart';
import 'xprs/xprs_id.dart';
import 'xprs/xprs_send.dart';
import 'update_service.dart';
import 'update_models.dart';
import 'update_native.dart';
import 'package:xprs_core/src/platform/core_host.dart';

/// Fixed RNS-over-WiFi-Direct port (the GO serves RNS here on 192.168.49.1).
const int kWfdRnsPort = 4965;

class RemoteApiService {
  RemoteApiService._();
  static final RemoteApiService instance = RemoteApiService._();

  /// Standard XPRS device-API port.
  static const int defaultPort = 3456;

  /// [XprsPacket.of], or null when a value cannot be a field (a space in
  /// it): the endpoint answers "malformed" rather than throw.
  static XprsPacket? _packetOrNull(Map<String, String?> json) {
    try {
      return XprsPacket.of(json);
    } on ArgumentError {
      return null;
    }
  }

  HttpServer? _server;
  int _port = defaultPort;
  GlobalKey<NavigatorState>? _navigatorKey;

  bool get running => _server != null;
  int get port => _port;

  /// Start the API server (idempotent). [navigatorKey] is the app's root
  /// navigator, used to open wapps on POST /api/launch.
  /// Open to the local network, and the key a caller there must carry.
  bool _lan = false;
  String _key = '';
  bool get lan => _lan && _server != null;

  /// This device's addresses on the local network.
  Future<List<String>> lanAddresses() async {
    try {
      return [
        for (final i in await NetworkInterface.list(
            type: InternetAddressType.IPv4, includeLoopback: false))
          for (final a in i.addresses)
            if (isPrivateLanAddress(a.address)) a.address,
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<void> start(
      {int? port,
      GlobalKey<NavigatorState>? navigatorKey,
      bool lan = false,
      String key = ''}) async {
    if (navigatorKey != null) _navigatorKey = navigatorKey;
    if (port != null) _port = port;
    if (_server != null) return;
    _lan = lan && key.length >= 16;
    _key = key;
    try {
      // This device only, unless its owner opened it to the local network:
      // the API can install updates and send as the user. `adb forward`
      // lands on loopback. On the network a caller needs the key
      // (remote_api_access.dart).
      _server = await HttpServer.bind(
          _lan ? InternetAddress.anyIPv4 : InternetAddress.loopbackIPv4, _port,
          shared: true);
      LogService.instance.add(_lan
          ? 'RemoteApi: listening on port $_port, local network included'
          : 'RemoteApi: listening on 127.0.0.1:$_port');
      _server!.listen(_handle, onError: (e) {
        LogService.instance.add('RemoteApi: request error: $e');
      });
    } catch (e) {
      _server = null;
      LogService.instance.add('RemoteApi: bind failed on $_port: $e');
    }
  }

  /// True for a request from a bench tool (curl, a script, `adb forward`),
  /// false for one a browser makes. A web page can aim a request at
  /// 127.0.0.1 or rebind its own name to it; browsers mark those with an
  /// Origin or Sec-Fetch-* header and the page's own name in Host.
  bool _fromBench(HttpRequest req) {
    final h = req.headers;
    return remoteApiAdmits(
      peer: req.connectionInfo?.remoteAddress.address ?? '',
      host: h.host,
      browser: h.value('origin') != null || h.value('sec-fetch-site') != null,
      lanOpen: _lan,
      key: _key,
      given: h.value('x-xprs-key') ?? req.uri.queryParameters['key'] ?? '',
    );
  }

  Future<void> stop() async {
    final s = _server;
    _server = null;
    if (s != null) {
      try {
        await s.close(force: true);
      } catch (_) {}
      LogService.instance.add('RemoteApi: stopped');
    }
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    final path = req.uri.path;
    try {
      if (!_fromBench(req)) {
        res.statusCode = HttpStatus.forbidden;
        await res.close();
        return;
      }
      if (req.method == 'GET' && (path == '/' || path == '/api/status')) {
        return _json(res, await _status());
      }
      if (req.method == 'GET' && (path == '/api/log' || path == '/api/logs')) {
        final n = int.tryParse(req.uri.queryParameters['n'] ?? '') ?? 200;
        return _json(res, {'lines': LogService.instance.tail(n)});
      }
      // What the program cost, minute by minute (performance.md 8.48).
      if (req.method == 'GET' && path == '/api/usage') {
        final n = int.tryParse(req.uri.queryParameters['n'] ?? '') ?? 120;
        return _json(res, UsageRecord.instance.json(n: n));
      }
      // --- dev/bench: drive the 1:1 GATT lane from the desk ---------------
      // These exist so the phone can be exercised as a station-facing GATT
      // endpoint without UI: dial a station, push a firmware image over
      // XBLOB, send one wire over the link. Plain HTTP on the device API,
      // like everything else here.
      if (req.method == 'POST' && path == '/api/dev/gattdial') {
        final mac = req.uri.queryParameters['mac'] ?? '';
        final call = req.uri.queryParameters['call'] ?? '';
        if (mac.isEmpty) return _json(res, {'ok': false, 'err': 'mac='});
        GattPeer.callsign = call;
        await Ble5Bus.instance.gattConnect(mac);
        return _json(res, {'ok': true, 'mac': mac, 'call': call});
      }
      if (req.method == 'POST' && path == '/api/dev/gattsend') {
        final wire = await utf8.decoder.bind(req).join();
        final send = MeshSessionManager.instance.hooks.clientSend;
        if (wire.isEmpty || send == null) {
          return _json(res, {'ok': false, 'err': 'no wire or no link'});
        }
        await send(Uint8List.fromList(utf8.encode(wire)));
        return _json(res, {'ok': true, 'bytes': wire.length});
      }
      if (req.method == 'POST' && path == '/api/dev/serveimage') {
        final sig = req.uri.queryParameters['sig'] ?? '';
        final shaHex = req.uri.queryParameters['sha'] ?? '';
        final chunks = <int>[];
        await for (final c in req) {
          chunks.addAll(c);
        }
        if (shaHex.length != 64 || chunks.isEmpty) {
          return _json(res, {'ok': false, 'err': 'sha= and body required'});
        }
        final sha = Uint8List(32);
        for (var i = 0; i < 32; i++) {
          sha[i] = int.parse(shaHex.substring(2 * i, 2 * i + 2), radix: 16);
        }
        XblobService.instance
            .serveImage(Uint8List.fromList(chunks), sha, sig85: sig);
        return _json(res, {'ok': true, 'size': chunks.length});
      }
      if (req.method == 'GET' && path == '/api/dev/gatt') {
        return _json(res, {
          'clientMtu': Ble5Bus.instance.clientMtu,
          'linkUp': Ble5Bus.instance.clientLinkUp,
          'serverMtu': Ble5Bus.instance.serverMtu,
          'blobActive': XblobService.instance.active,
          'peer': GattPeer.callsign,
        });
      }
      if (req.method == 'GET' && path == '/api/wapps') {
        return _json(res, {'wapps': await _listWapps()});
      }
      if (req.method == 'POST' && path == '/api/launch') {
        final body = await utf8.decoder.bind(req).join();
        Map<String, dynamic> data = {};
        if (body.trim().isNotEmpty) {
          final decoded = jsonDecode(body);
          if (decoded is Map<String, dynamic>) data = decoded;
        }
        final id = (data['wapp'] ?? data['id'] ?? data['name'] ?? '').toString();
        final ok = await _launch(id);
        return _json(res, {'ok': ok, 'wapp': id},
            status: ok ? HttpStatus.ok : HttpStatus.notFound);
      }
      // --- launcher hero (inspect the feed; publish a card as a wapp would) ---
      if (req.method == 'GET' && path == '/api/hero') {
        final items = HeroFeedService.instance.items.value;
        return _json(res, {
          // Whether the hero is refreshing at all: it is gated on the launcher
          // actually being on screen, so `visible:false` is the first thing to
          // check when the carousel looks stale.
          'visible': LauncherVisibility.instance.visible.value,
          'lastRefresh':
              HeroFeedService.instance.lastRefresh?.toIso8601String(),
          'items': [
            for (final i in items)
              {
                'id': i.id,
                'source': i.sourceId,
                'title': i.title,
                'author': i.authorName,
                'ageMinutes':
                    DateTime.now().difference(i.createdAt).inMinutes,
                'likes': i.likes,
                'replies': i.replies,
                'image': i.imageUrl,
              },
          ],
        });
      }
      // Exactly what a wapp's hal_msg_send({"type":"hero.publish", …}) does —
      // same HeroInbox entry point, same validation. Lets a hero card be tested
      // without shipping a wapp that publishes one.
      if (req.method == 'POST' && path == '/api/hero/publish') {
        final body = await utf8.decoder.bind(req).join();
        final decoded = jsonDecode(body);
        if (decoded is! Map<String, dynamic>) {
          return _json(res, {'error': 'expected a JSON object'},
              status: HttpStatus.badRequest);
        }
        final wapp = (decoded['wapp'] ?? 'debug').toString();
        final handled = HeroInbox.instance.handleMessage(wapp, {
          'type': decoded['type'] ?? 'hero.publish',
          if (decoded['replace'] != null) 'replace': decoded['replace'],
          if (decoded['items'] != null) 'items': decoded['items'],
          if (decoded['id'] != null) 'id': decoded['id'],
        });
        unawaited(HeroFeedService.instance.refresh());
        return _json(res, {'ok': handled, 'wapp': wapp});
      }
      // Same entry point a wapp's {"type":"unread"} message lands on. The dock
      // floats wapps with unread to the front, and that is otherwise only
      // testable by convincing a real wapp to receive a real message.
      if (req.method == 'POST' && path == '/api/unread') {
        final body = await utf8.decoder.bind(req).join();
        final decoded = jsonDecode(body);
        if (decoded is! Map<String, dynamic>) {
          return _json(res, {'error': 'expected a JSON object'},
              status: HttpStatus.badRequest);
        }
        final wapp = (decoded['wapp'] ?? '').toString();
        final count = (decoded['count'] as num?)?.toInt() ?? 0;
        if (wapp.isEmpty) {
          return _json(res, {'error': 'wapp is required'},
              status: HttpStatus.badRequest);
        }
        WappUnreadService.instance.setCount(wapp, count);
        return _json(res, {'ok': true, 'wapp': wapp, 'count': count});
      }
      // --- headless media / BitTorrent control (drive a node with no UI) ---
      if (req.method == 'GET' && path == '/api/media/torrents') {
        return _json(res, {'torrents': TorrentService.instance.status()});
      }
      if (req.method == 'GET' && path == '/api/media/has') {
        final archive = _mediaArchive();
        final raw = req.uri.queryParameters['sha256'] ?? '';
        // archive.has() accepts a token, hex, or b64u and normalises internally.
        final has = archive != null && raw.isNotEmpty && archive.has(raw);
        return _json(res, {'sha256': raw, 'has': has});
      }
      if (req.method == 'POST' && path == '/api/media/fetch') {
        final data = await _body(req);
        final ihRaw = (data['ih'] ?? data['infohash'] ?? '').toString().toLowerCase();
        final sha256 = (data['sha256'] ?? '').toString();
        final ext = (data['ext'] ?? 'bin').toString();
        if (_mediaArchive() == null) {
          return _json(res, {'ok': false, 'error': 'storage not ready'},
              status: HttpStatus.serviceUnavailable);
        }
        if (sha256.isEmpty) {
          return _json(res, {'ok': false, 'error': 'sha256 required'},
              status: HttpStatus.badRequest);
        }
        final ih = RegExp(r'^[0-9a-f]{40}$').hasMatch(ihRaw) ? ihRaw : null;
        // Full tiered resolution: cache → LAN Blossom → public Blossom →
        // BitTorrent. Fire-and-forget (the swarm tier can run for minutes);
        // poll /api/media/has and /api/media/torrents to observe completion.
        final ref = MediaRef.parse(
            'file:${sha256.length == 64 ? MediaRef.hexToB64u(sha256) : sha256}.$ext');
        if (ref == null) {
          return _json(res, {'ok': false, 'error': 'bad sha256'},
              status: HttpStatus.badRequest);
        }
        if (ih != null) _mediaArchive()?.addSource(ref.sha256, 'infohash', ih);
        // Explicit ask: the core takes any lane, including the ones a size
        // ceiling would otherwise hold back.
        unawaited(MediaFetch.instance
            .want(ref, userTapped: true)
            .then((ok) => LogService.instance
                .add('RemoteApi: media $sha256 -> ${ok ? 'ok' : 'failed'}'))
            .catchError((_) => false));
        return _json(res, {'ok': true, 'started': true, 'sha256': sha256, 'ih': ih});
      }
      if (req.method == 'POST' && path == '/api/media/put') {
        // Insert bytes into the local media archive (test/tooling aid):
        // {"data":"<base64>","ext":"jpg","name":"photo"} → {"token": ...}
        final data = await _body(req);
        final archive = _mediaArchive();
        if (archive == null) {
          return _json(res, {'ok': false, 'error': 'storage not ready'},
              status: HttpStatus.serviceUnavailable);
        }
        try {
          final bytes = base64Decode((data['data'] ?? '').toString());
          final token = await archive.putBytesAsync(
              bytes, (data['ext'] ?? 'bin').toString(),
              name: data['name']?.toString());
          // The same preview the attach doors make: a picture the packet lane
          // cannot carry gets a small one, off the UI isolate, ready for
          // whenever it is shared (XPRS.md 7.7.7). Without it this endpoint
          // was a door into the archive that behaved differently from every
          // other door into the archive.
          unawaited(
              MediaPreviews.instance.ensureFor(token).catchError((_) => null));
          return _json(res, {'ok': true, 'token': token, 'size': bytes.length});
        } catch (e) {
          return _json(res, {'ok': false, 'error': '$e'},
              status: HttpStatus.badRequest);
        }
      }
      if (req.method == 'POST' && path == '/api/media/publish') {
        final data = await _body(req);
        final token = (data['token'] ?? '').toString();
        final archive = _mediaArchive();
        if (archive == null) {
          return _json(res, {'ok': false, 'error': 'storage not ready'},
              status: HttpStatus.serviceUnavailable);
        }
        final ref = MediaRef.parse(token);
        if (ref == null) {
          return _json(res, {'ok': false, 'error': 'bad token'},
              status: HttpStatus.badRequest);
        }
        final bytes = archive.get(ref.sha256);
        if (bytes == null) {
          return _json(res, {'ok': false, 'error': 'not in archive'},
              status: HttpStatus.notFound);
        }
        final profile = ProfileService.instance.activeProfile;
        if (profile == null) {
          return _json(res, {'ok': false, 'error': 'no profile'},
              status: HttpStatus.serviceUnavailable);
        }
        String privHex;
        try {
          privHex = NostrCrypto.decodeNsec(profile.nsec);
        } catch (_) {
          return _json(res, {'ok': false, 'error': 'bad key'},
              status: HttpStatus.internalServerError);
        }
        final n =
            await BlossomServer.publishToPublic(bytes, privHex, ext: ref.ext);
        return _json(res, {'ok': n > 0, 'token': token, 'servers': n});
      }
      if (req.method == 'POST' && path == '/api/media/seed') {
        final data = await _body(req);
        final token = (data['token'] ?? '').toString();
        if (_mediaArchive() == null) {
          return _json(res, {'ok': false, 'error': 'storage not ready'},
              status: HttpStatus.serviceUnavailable);
        }
        final ih = await TorrentService.instance.seed(token);
        return _json(res, {'ok': ih != null, 'token': token, 'ih': ih},
            status: ih != null ? HttpStatus.ok : HttpStatus.badRequest);
      }
      // --- headless I2P control (pure-Dart node; drive desktop<->phone) ---
      if (req.method == 'GET' && path == '/api/i2p/status') {
        final s = I2pService.instance;
        return _json(res, {'up': s.isUp, 'starting': s.isStarting, 'b32': s.b32});
      }
      if (req.method == 'POST' && path == '/api/i2p/start') {
        // Reseed + tunnel build can take a while; start in the background and
        // poll GET /api/i2p/status for {up:true, b32}.
        I2pService.instance.ensureStarted();
        return _json(res, {'started': true});
      }
      if (req.method == 'POST' && path == '/api/i2p/put') {
        final data = await _body(req);
        final archive = _mediaArchive();
        if (archive == null) {
          return _json(res, {'ok': false, 'error': 'storage not ready'},
              status: HttpStatus.serviceUnavailable);
        }
        final bytes = base64.decode((data['data'] ?? '').toString());
        final ext = (data['ext'] ?? 'bin').toString();
        final token = await archive.putBytesAsync(bytes, ext);
        final ref = MediaRef.parse(token);
        return _json(res, {
          'ok': true,
          'token': token,
          'sha256': ref?.sha256,
          'sha256hex': ref?.sha256Hex,
          'len': bytes.length,
        });
      }
      if (req.method == 'POST' && path == '/api/i2p/fetch') {
        final data = await _body(req);
        final b32 = (data['b32'] ?? '').toString();
        final ext = (data['ext'] ?? 'bin').toString();
        final sha = _shaBytes((data['sha256'] ?? '').toString());
        if (!I2pService.instance.isUp) {
          return _json(res, {'ok': false, 'error': 'i2p not up'},
              status: HttpStatus.serviceUnavailable);
        }
        if (b32.isEmpty || sha == null) {
          return _json(res, {'ok': false, 'error': 'b32 and sha256 required'},
              status: HttpStatus.badRequest);
        }
        final ok = await I2pService.instance.fetchByB32(b32, sha, ext);
        return _json(res, {'ok': ok});
      }
      if (req.method == 'POST' && path == '/api/i2p/peer') {
        // Register a peer's callsign -> b32 (roster for content discovery).
        final data = await _body(req);
        final cs = (data['callsign'] ?? '').toString();
        final b32 = (data['b32'] ?? '').toString();
        if (cs.isEmpty || b32.isEmpty) {
          return _json(res, {'ok': false, 'error': 'callsign and b32 required'},
              status: HttpStatus.badRequest);
        }
        I2pService.instance.registerB32(cs, b32);
        return _json(res, {'ok': true});
      }
      if (req.method == 'POST' && path == '/api/i2p/announce') {
        final sha = _shaBytes((await _body(req))['sha256']?.toString() ?? '');
        if (!I2pService.instance.isUp || sha == null) {
          return _json(res, {'ok': false, 'error': 'i2p not up / bad sha256'},
              status: HttpStatus.serviceUnavailable);
        }
        await I2pService.instance.announce(sha);
        return _json(res, {'ok': true});
      }
      if (req.method == 'POST' && path == '/api/i2p/discover') {
        // Find any provider of this sha256 across the network and archive it.
        final data = await _body(req);
        final sha = _shaBytes((data['sha256'] ?? '').toString());
        final ext = (data['ext'] ?? 'bin').toString();
        if (!I2pService.instance.isUp || sha == null) {
          return _json(res, {'ok': false, 'error': 'i2p not up / bad sha256'},
              status: HttpStatus.serviceUnavailable);
        }
        final ok = await I2pService.instance.discover(sha, ext);
        return _json(res, {'ok': ok});
      }

      // ── WiFi Direct bulk data plane (validation control) ──
      if (req.method == 'GET' && path == '/api/wfd/status') {
        final wfd = WifiDirectService.instance;
        return _json(res, {
          'supported': await wfd.supported(),
          'group': await wfd.groupInfo(),
          'coordinator': {
            'groupUp': WifiDirectCoordinator.instance.groupUp,
            'powered': WifiDirectCoordinator.instance.powered,
            'enabled': WifiDirectCoordinator.instance.enabled,
          },
          'wfdIfaces': RnsService.instance.wfdIfaceLabels(),
        });
      }
      if (req.method == 'POST' && path == '/api/wfd/group') {
        // Ensure/reuse THE group on this device; returns live credentials and
        // serves RNS on the group interface (rank-4 wfd data plane).
        final creds = await WifiDirectService.instance.ensureGroup();
        if (creds == null) return _json(res, {'ok': false});
        final rns = await RnsService.instance.enableWfdServer(kWfdRnsPort);
        return _json(res, {'ok': true, 'rns': rns, ...creds.toJson()});
      }
      if (req.method == 'POST' && path == '/api/wfd/join') {
        // {"ssid": "...", "psk": "..."} → silent credential join; waits for
        // link-up and dials the GO's RNS server over the P2P pipe.
        final data = await _body(req);
        final ssid = (data['ssid'] ?? '').toString();
        final psk = (data['psk'] ?? '').toString();
        final wfd = WifiDirectService.instance;
        final started = await wfd.connectToGroup(ssid, psk);
        if (!started) return _json(res, {'ok': false, 'error': 'connect refused'});
        final goIp = await wfd.awaitConnected();
        if (goIp == null) return _json(res, {'ok': false, 'error': 'link timeout'});
        final rns = await RnsService.instance.attachWfdClient(goIp, kWfdRnsPort);
        return _json(res, {'ok': true, 'goIp': goIp, 'rns': rns});
      }
      if (req.method == 'POST' && path == '/api/wfd/teardown') {
        await RnsService.instance.detachWfd();
        return _json(res, {'ok': await WifiDirectService.instance.removeGroup()});
      }
      if (req.method == 'POST' && path == '/api/wfd/connect') {
        // {"dest": destHex} → drive the FULL zero-touch coordinator path
        // (BLE negotiation → group → RNS attach) to that peer.
        final data = await _body(req);
        final dest = (data['dest'] ?? '').toString();
        if (dest.isEmpty) {
          return _json(res, {'ok': false, 'error': 'dest required'},
              status: HttpStatus.badRequest);
        }
        final ok = await WifiDirectCoordinator.instance
            .ensureFastPath(dest, force: data['force'] == true);
        return _json(res, {
          'ok': ok,
          'via': RnsService.instance.pathViaFor(dest),
          'groupUp': WifiDirectCoordinator.instance.groupUp,
        });
      }
      if (req.method == 'POST' && path == '/api/wfd/fetch') {
        // {"sha256": hex, "dest": destHex} → fetch the file from that peer and
        // report WHICH interface the path used (must be wfd…, not lan) + speed.
        final data = await _body(req);
        final sha = (data['sha256'] ?? '').toString();
        final dest = (data['dest'] ?? '').toString();
        final shaBytes = _hexBytes(sha);
        if (shaBytes == null || dest.isEmpty) {
          return _json(res, {'ok': false, 'error': 'sha256+dest required'},
              status: HttpStatus.badRequest);
        }
        final viaBefore = RnsService.instance.pathViaFor(dest);
        final t0 = DateTime.now();
        final bytes = await RnsService.instance
            .fetchFileFrom(shaBytes, dest, timeout: const Duration(seconds: 60));
        final ms = DateTime.now().difference(t0).inMilliseconds;
        // Store the received bytes so a subsequent /api/media/has confirms it.
        if (bytes != null) {
          await _mediaArchive()?.putBytesAsync(bytes, 'bin');
        }
        return _json(res, {
          'ok': bytes != null,
          'bytes': bytes?.length ?? 0,
          'ms': ms,
          'kBps': bytes != null && ms > 0
              ? ((bytes.length / 1024) / (ms / 1000)).round()
              : 0,
          'viaBefore': viaBefore,
          'via': RnsService.instance.pathViaFor(dest),
          'wfdIfaces': RnsService.instance.wfdIfaceLabels(),
        });
      }

      // ── Reticulum (RNS) device-to-device validation ──
      if (req.method == 'GET' && path == '/api/rns/status') {
        return _json(res, RnsService.instance.status());
      }
      if (req.method == 'POST' && path == '/api/rns/start') {
        // {"mode":"tcpserver"|"tcpclient"|"ble","host":"127.0.0.1","port":4242}
        final data = await _body(req);
        final mode = (data['mode'] ?? 'tcpclient').toString();
        final host = (data['host'] ?? '127.0.0.1').toString();
        final port = int.tryParse('${data['port'] ?? 4242}') ?? 4242;
        // Announce our callsign so peers/repeaters can show a human name (the
        // announce app_data is plaintext; this is a public presence beacon).
        final cs = (ProfileService.instance.activeProfile?.wireCallsign ?? '').trim();
        final name = cs.isNotEmpty ? cs : 'xprs';
        // Serve content we already hold (received media, imports) over RNS.
        final arch = _mediaArchive();
        if (arch != null) {
          RnsService.instance.fileServeSource = MediaFileSource(arch);
        }
        // Persist the social relay/index DB + folder key-store under the shared
        // wapp-data root.
        final prefs = PreferencesService.instanceSync;
        if (prefs != null) {
          RnsService.instance.relayStorePath =
              wappsDataStorage(prefs).getAbsolutePath('social.zx');
          RnsService.instance.callPeersPath =
              wappsDataStorage(prefs).getAbsolutePath('call_peers.json');
          RnsService.instance.relayCursorsPath =
              wappsDataStorage(prefs).getAbsolutePath('relay_cursors.json');
          RnsService.instance.partialStoreDir =
              wappsDataStorage(prefs).getAbsolutePath('partials');
          RnsService.instance.folderStorePath =
              wappsDataStorage(prefs).getAbsolutePath('folders.json');
          RnsService.instance.diskFoldersPath =
              wappsDataStorage(prefs).getAbsolutePath('disk_folders.json');
          RnsService.instance.subscriptionsPath =
              wappsDataStorage(prefs).getAbsolutePath('folder_subscriptions.json');
          RnsService.instance.serveStatsPath =
              wappsDataStorage(prefs).getAbsolutePath('serve_stats.zx');
          RnsService.instance.popularityPath = wappsDataStorage(prefs)
              .getAbsolutePath('folder_popularity.zx');
          RnsService.instance.identityPath =
              wappsDataStorage(prefs).getAbsolutePath('rns_identity.key');
        }
        final ok = await RnsService.instance
            .start(mode: mode, host: host, port: port, announceName: name);
        return _json(res, {'started': ok, ...RnsService.instance.status()});
      }
      // Attach one more hub uplink to a running node -- what lets a
      // tcpserver node (the door for local boards) also stand on the
      // public mesh. Persists into the bootstrap list.
      // Which of our services announce with a stamp, for Python RNS 1.6
      // (Sideband, NomadNet): {"services":["lxmf"]}. Off by default; XPRS
      // before 1.17 reads a stamp as part of the name.
      if (path == '/api/rns/stamps') {
        if (req.method == 'POST') {
          final data = await _body(req);
          final raw = data['services'];
          final list = raw is List ? raw.map((e) => '$e').toList() : <String>[];
          final kept = RnsService.instance.setStampedServices(list);
          return await _json(res, {'ok': true, 'services': kept});
        }
        return await _json(res, {'services': RnsService.instance.stampedServices});
      }
      if (req.method == 'POST' && path == '/api/rns/uplink') {
        final data = await _body(req);
        final ep = (data['endpoint'] ?? '').toString().trim();
        if (ep.isEmpty) {
          return _json(res, {'ok': false, 'error': 'need endpoint host[:port]'},
              status: HttpStatus.badRequest);
        }
        final ok = await RnsService.instance.addBootstrap(ep);
        return _json(res, {'ok': ok, 'endpoint': ep});
      }
      // ...and forget one again: drop the uplink and the bootstrap entry.
      if (req.method == 'DELETE' && path == '/api/rns/uplink') {
        final ep = (req.uri.queryParameters['endpoint'] ?? '').trim();
        if (ep.isEmpty) {
          return _json(res, {'ok': false, 'error': 'need ?endpoint=host[:port]'},
              status: HttpStatus.badRequest);
        }
        RnsService.instance.removeBootstrap(ep);
        return _json(res, {'ok': true, 'endpoint': ep});
      }
      // A hub session on request (docs/performance.md 8.22): GET shows the
      // hold, POST {hold: minutes, reason} asks for one. A station answers
      // the same shape with nothing held, because it needs none.
      // Does this device give what it shares now, who was let have what, and who
      // waits for a yes. POST answers one ({"key":..,"yes":true}), sets a rule
      // ({"when":"batteryCellular","rule":"ask"}), or tells the bench what the
      // device is connected by ({"net":"cellular"}, "" for what it is) and
      // whether it is on power ({"powered":false}).
      if (path == '/api/giving') {
        if (req.method == 'POST') {
          final b = await _body(req);
          if (b['key'] is String) {
            XprsGiving.instance.answer(b['key'] as String, yes: b['yes'] == true);
          }
          for (final w in GiveWhen.values) {
            for (final r in GiveRule.values) {
              if (w.name == b['when'] && r.name == b['rule']) {
                XprsGiving.instance.setRule(w, r);
              }
            }
          }
          if (b['powered'] case final bool on) {
            XprsGiving.instance.powered = () => on;
            XprsGiving.instance.changed();
          }
          // The profile a phone has on battery, on a desktop too
          // ({"profile":"normal"}, "auto" for what it is).
          if (b['profile'] is String) {
            PowerState.instance.setProfileMode(b['profile'] as String);
          }
          if (b['net'] is String) {
            CapacityGovernor.instance.setNetworkOverride(NetKind.values
                .where((k) => k.name == b['net'])
                .firstOrNull);
          }
        }
        return _json(res, {
          ...XprsGiving.instance.json,
          'net': CapacityGovernor.instance.netKind.value.name,
          'knock': XprsKnock.instance.json,
        });
      }
      if (path == '/api/rns/session') {
        if (req.method == 'POST') {
          final data = await _body(req);
          final mins = int.tryParse('${data['hold'] ?? ''}') ?? 5;
          await RnsSession.instance.request(
              '${data['reason'] ?? 'api'}',
              hold: Duration(minutes: mins.clamp(1, 120)));
        }
        return _json(res, {
          'ok': true,
          'profile': PowerState.instance.profile.value.name,
          ...RnsSession.instance.status,
        });
      }
      if (req.method == 'POST' && path == '/api/rns/announce') {
        // {"text":"hello"} — one-to-many announce of our chat destination.
        final data = await _body(req);
        final text = (data['text'] ?? '').toString();
        if (!RnsService.instance.isUp) {
          return _json(res, {'ok': false, 'error': 'rns not up'},
              status: HttpStatus.serviceUnavailable);
        }
        await RnsService.instance.announce(text);
        return _json(res, {'ok': true});
      }
      if (req.method == 'GET' && path == '/api/rns/inbox') {
        return _json(res, {'inbox': RnsService.instance.inbox});
      }
      if (req.method == 'POST' && path == '/api/rns/requestpath') {
        // {"dest":"<32hex>"} — pull a path to a destination whose announce
        // never passively flooded to us. Poll /api/rns/haspath to see it land.
        final dest = '${(await _body(req))['dest'] ?? ''}'.trim();
        final ok = RnsService.instance.requestPath(dest);
        return _json(res, {'ok': ok, 'dest': dest,
            'has': RnsService.instance.hasPathTo(dest)});
      }
      if (req.method == 'GET' && path == '/api/rns/haspath') {
        final dest = (req.uri.queryParameters['dest'] ?? '').trim();
        return _json(res,
            {'dest': dest, 'has': RnsService.instance.hasPathTo(dest)});
      }
      if (req.method == 'GET' && path == '/api/rns/route') {
        // ?dest=<32hex> — routing diagnostics (next hop, via iface, hops, age).
        final dest = (req.uri.queryParameters['dest'] ?? '').trim();
        return _json(res, RnsService.instance.routeInfo(dest));
      }
      if (req.method == 'POST' && path == '/api/rns/lxmf/send') {
        // {"dest":"<lxmf delivery dest 32hex>","title":"..","content":".."}
        // Reliable addressed delivery (auto path-request). Returns delivery ok.
        final data = await _body(req);
        final ok = await RnsService.instance.sendLxmf(
          destHex: '${data['dest'] ?? ''}'.trim(),
          title: '${data['title'] ?? ''}',
          content: '${data['content'] ?? ''}',
        );
        return _json(res, {'ok': ok});
      }
      if (req.method == 'POST' && path == '/api/rns/lxmf/pull') {
        // {"dest":"<peer propagation dest 32hex>"} — pull store-and-forwarded
        // messages a peer holds for us (we initiate the link). Returns count.
        final dest = '${(await _body(req))['dest'] ?? ''}'.trim();
        final n = await RnsService.instance.pullLxmf(dest);
        return _json(res, {'ok': true, 'delivered': n});
      }
      if (req.method == 'POST' && path == '/api/rns/get') {
        // {"sha256":"<hex|b64u>","ext":"png"} — DISCOVER providers via the DHT,
        // fetch the bytes from the best one, cache them, and auto-seed (publish
        // our own provider record). No peer needed; the DHT is the index.
        final data = await _body(req);
        final shaB = _shaBytes('${data['sha256'] ?? ''}');
        final ext = '${data['ext'] ?? 'bin'}';
        if (shaB == null) {
          return _json(res, {'ok': false, 'error': 'sha256 required'},
              status: HttpStatus.badRequest);
        }
        // Optional "from" callsign → fetch DIRECTLY from that known sender first
        // (reliable cross-network), falling back to DHT discovery.
        final from = '${data['from'] ?? ''}'.trim();
        Uint8List? bytes;
        if (from.isNotEmpty) {
          bytes = await RnsService.instance.fetchFileFromCallsign(shaB, from);
        }
        bytes ??= await RnsService.instance.dhtResolveFetch(shaB);
        if (bytes == null) {
          return _json(res, {'ok': false, 'error': 'not found'});
        }
        String? token;
        final arch = _mediaArchive();
        if (arch != null) token = await arch.putBytesAsync(bytes, ext);
        final holders = await RnsService.instance.dhtPublish(shaB); // auto-seed
        return _json(res,
            {'ok': true, 'len': bytes.length, 'token': token, 'seeded': holders});
      }
      if (req.method == 'POST' && path == '/api/rns/seed') {
        // {"sha256":"<hex|b64u>"} — publish a provider record for content we hold,
        // so peers can discover us as a source.
        final data = await _body(req);
        final shaB = _shaBytes('${data['sha256'] ?? ''}');
        if (shaB == null) {
          return _json(res, {'ok': false, 'error': 'sha256 required'},
              status: HttpStatus.badRequest);
        }
        final holders = await RnsService.instance.dhtPublish(shaB);
        return _json(res, {'ok': true, 'seeded': holders});
      }
      if (req.method == 'POST' && path == '/api/rns/fetchfile') {
        // {"sha256":"<hex|b64u>","peer":"<peer dest hex>","ext":"png"} — fetch a
        // file by content hash from a known peer over a Reticulum link; on success
        // cache it in MediaArchive (so we can then serve it too).
        final data = await _body(req);
        final shaB = _shaBytes('${data['sha256'] ?? ''}');
        final peer = '${data['peer'] ?? ''}'.trim();
        final ext = '${data['ext'] ?? 'bin'}';
        if (shaB == null || peer.isEmpty) {
          return _json(res, {'ok': false, 'error': 'sha256 + peer required'},
              status: HttpStatus.badRequest);
        }
        final bytes = await RnsService.instance.fetchFileFrom(shaB, peer);
        if (bytes == null) {
          return _json(res, {'ok': false, 'error': 'fetch failed'});
        }
        String? token;
        final arch = _mediaArchive();
        if (arch != null) token = await arch.putBytesAsync(bytes, ext);
        return _json(res, {'ok': true, 'len': bytes.length, 'token': token});
      }
      if (req.method == 'POST' && path == '/api/rns/relay/publish') {
        // {"event": {NIP-01 signed event json}} — store locally + fan out to an
        // archiver. The event must already be Schnorr-signed by the caller.
        final data = await _body(req);
        final ev = data['event'];
        if (ev is! Map) {
          return _json(res, {'ok': false, 'error': 'event object required'},
              status: HttpStatus.badRequest);
        }
        final ok = await RnsService.instance
            .relayPublish(Map<String, dynamic>.from(ev));
        return _json(res, {'ok': ok});
      }
      if (req.method == 'POST' && path == '/api/rns/relay/search') {
        // {"q":"text","kinds":[1],"limit":50,"topic":"reticulum"}
        final data = await _body(req);
        final q = '${data['q'] ?? ''}';
        final kinds = (data['kinds'] as List?)?.map((e) => e as int).toList();
        final limit = int.tryParse('${data['limit'] ?? 50}') ?? 50;
        final topic = data['topic']?.toString();
        final events = await RnsService.instance
            .relaySearch(q, kinds: kinds, limit: limit, topic: topic);
        return _json(res, {'ok': true, 'count': events.length, 'events': events});
      }
      if (req.method == 'POST' && path == '/api/rns/relay/query') {
        // {"filter":{NIP-01 filter}, "topic":"reticulum"}
        final data = await _body(req);
        final filter = data['filter'];
        if (filter is! Map) {
          return _json(res, {'ok': false, 'error': 'filter object required'},
              status: HttpStatus.badRequest);
        }
        final events = await RnsService.instance.relayQuery(
            Map<String, dynamic>.from(filter),
            topic: data['topic']?.toString());
        return _json(res, {'ok': true, 'count': events.length, 'events': events});
      }
      if (req.method == 'POST' && path == '/api/rns/relay/topic') {
        // {"topic":"reticulum"} — add a topic to our archiver interest set.
        final data = await _body(req);
        final topic = '${data['topic'] ?? ''}'.trim();
        if (topic.isEmpty) {
          return _json(res, {'ok': false, 'error': 'topic required'},
              status: HttpStatus.badRequest);
        }
        RnsService.instance.addRelayTopic(topic);
        return _json(res, {'ok': true, 'archivers': RnsService.instance.relayArchiverCount});
      }
      if (req.method == 'POST' && path == '/api/rns/folder/create') {
        // {"name":"My folder","desc":"...","type":"private|readonly|collab"}
        // type=collab makes a synced, multi-writer folder (every member and
        // every device of this account can add files).
        final data = await _body(req);
        final name = '${data['name'] ?? ''}'.trim();
        if (name.isEmpty) {
          return _json(res, {'ok': false, 'error': 'name required'},
              status: HttpStatus.badRequest);
        }
        var type = '${data['type'] ?? 'private'}'.trim();
        if (!FolderShareType.all.contains(type)) type = FolderShareType.private;
        final id = RnsService.instance.folderCreate(name,
            desc: '${data['desc'] ?? ''}', shareType: type);
        return _json(res, {'ok': id != null, 'folderId': id, 'type': type});
      }
      if (req.method == 'POST' && path == '/api/rns/folder/edit') {
        // {"folderId":"<hex>","op":{"op":"addFile","x":"<sha256hex>",...}}
        final data = await _body(req);
        final folderId = '${data['folderId'] ?? ''}'.trim();
        final op = data['op'];
        if (folderId.isEmpty || op is! Map) {
          return _json(res, {'ok': false, 'error': 'folderId + op required'},
              status: HttpStatus.badRequest);
        }
        RnsService.instance
            .folderEdit(folderId, Map<String, dynamic>.from(op));
        return _json(res, {'ok': true});
      }
      if (req.method == 'POST' && path == '/api/rns/folder/browse') {
        // {"folderId":"<hex>"} -> the cached folder state (refreshes async).
        final data = await _body(req);
        final folderId = '${data['folderId'] ?? ''}'.trim();
        if (folderId.isEmpty) {
          return _json(res, {'ok': false, 'error': 'folderId required'},
              status: HttpStatus.badRequest);
        }
        return _json(res,
            {'ok': true, 'state': RnsService.instance.folderBrowse(folderId)});
      }
      if (req.method == 'GET' && path == '/api/rns/folder/list') {
        return _json(res, {'folders': RnsService.instance.folderList()});
      }
      if (req.method == 'POST' && path == '/api/rns/folder/adddisk') {
        // {"path":"/abs/dir"} — register an on-disk directory as an owned folder
        // (served from disk, not copied to the archive).
        final data = await _body(req);
        final p = '${data['path'] ?? ''}'.trim();
        if (p.isEmpty) {
          return _json(res, {'ok': false, 'error': 'path required'},
              status: HttpStatus.badRequest);
        }
        final id = await RnsService.instance.folderAddFromDisk(p);
        return _json(res, {'ok': id != null, 'folderId': id});
      }
      if (req.method == 'POST' && path == '/api/rns/folder/rescan') {
        final data = await _body(req);
        final fid = data['folderId']?.toString();
        await RnsService.instance.folderRescan(fid);
        return _json(res, {'ok': true, 'owned': RnsService.instance.ownedDiskFolders()});
      }
      if (req.method == 'POST' && path == '/api/rns/folder/download') {
        // {"folderId":..,"sha":..,"name":..} or {"folderId":..,"all":true}
        final data = await _body(req);
        final fid = '${data['folderId'] ?? ''}'.trim();
        if (fid.isEmpty) {
          return _json(res, {'ok': false, 'error': 'folderId required'},
              status: HttpStatus.badRequest);
        }
        if (data['all'] == true) {
          final n = await RnsService.instance.folderDownloadAll(fid);
          return _json(res, {'ok': true, 'downloaded': n});
        }
        final sha = '${data['sha'] ?? ''}'.trim();
        final name = '${data['name'] ?? sha}';
        if (sha.isEmpty) {
          return _json(res, {'ok': false, 'error': 'sha or all required'},
              status: HttpStatus.badRequest);
        }
        final ok = await RnsService.instance.folderDownloadFile(fid, sha, name);
        return _json(res, {'ok': ok});
      }
      if (req.method == 'POST' && path == '/api/rns/folder/autosync') {
        // {"folderId":..,"on":true}
        final data = await _body(req);
        final fid = '${data['folderId'] ?? ''}'.trim();
        if (fid.isEmpty) {
          return _json(res, {'ok': false, 'error': 'folderId required'},
              status: HttpStatus.badRequest);
        }
        RnsService.instance.setFolderAutoSync(fid, data['on'] == true);
        return _json(res, {'ok': true});
      }
      if (req.method == 'GET' && path == '/api/rns/folder/subscriptions') {
        return _json(res, {'subscriptions': RnsService.instance.folderSubscriptions()});
      }
      if (req.method == 'GET' && path == '/api/rns/folder/owned') {
        return _json(res, {'owned': RnsService.instance.ownedDiskFolders()});
      }
      // ── Torrents (docs/torrents.md) ────────────────────────────────────────
      // The folder's shareable pointer: ntorrent1… (key + provider hints + author).
      if (req.method == 'GET' && path == '/api/rns/folder/link') {
        final fid = '${req.uri.queryParameters['folderId'] ?? ''}'.trim();
        if (fid.isEmpty) {
          return _json(res, {'ok': false, 'error': 'folderId required'},
              status: HttpStatus.badRequest);
        }
        return _json(res, {'ok': true, 'link': RnsService.instance.folderLink(fid)});
      }
      // Who has this folder: the holders + their physical profile, best first.
      // Answers from the cached snapshot and refreshes in the background, so a
      // cold call legitimately returns [] — ask again in a moment.
      if (req.method == 'GET' && path == '/api/rns/folder/swarm') {
        final fid = '${req.uri.queryParameters['folderId'] ?? ''}'.trim();
        if (fid.isEmpty) {
          return _json(res, {'ok': false, 'error': 'folderId required'},
              status: HttpStatus.badRequest);
        }
        return _json(
            res, {'ok': true, 'holders': RnsService.instance.folderSwarm(fid)});
      }
      // The listing's artwork as media tokens (same as the wapp's hal_folder_media)
      // — drives the disk→archive copy and returns what the gallery would render.
      if (req.method == 'GET' && path == '/api/rns/folder/media') {
        final fid = '${req.uri.queryParameters['folderId'] ?? ''}'.trim();
        if (fid.isEmpty) {
          return _json(res, {'ok': false, 'error': 'folderId required'},
              status: HttpStatus.badRequest);
        }
        return _json(res, RnsService.instance.folderMediaTokens(fid));
      }
      // Open one file with the system viewer (gallery / reader / installer).
      // {"folderId":..,"sha":..,"name":..}. A downloaded file is exported out of
      // the content-addressed archive on a worker isolate first; a disk-backed
      // one is opened in place. false = we don't hold it, or nothing here opens
      // that type.
      if (req.method == 'POST' && path == '/api/rns/folder/open') {
        final data = await _body(req);
        final fid = '${data['folderId'] ?? ''}'.trim();
        final sha = '${data['sha'] ?? ''}'.trim();
        if (fid.isEmpty || sha.isEmpty) {
          return _json(res, {'ok': false, 'error': 'folderId and sha required'},
              status: HttpStatus.badRequest);
        }
        final ok = await RnsService.instance
            .folderOpenFile(fid, sha, name: '${data['name'] ?? ''}');
        return _json(res, {'ok': ok});
      }
      // Pin/unpin: keep a full copy and advertise ourselves to the Archivers.
      if (req.method == 'POST' && path == '/api/rns/folder/pin') {
        // {"folderId":..,"on":true}
        final data = await _body(req);
        final fid = '${data['folderId'] ?? ''}'.trim();
        if (fid.isEmpty) {
          return _json(res, {'ok': false, 'error': 'folderId required'},
              status: HttpStatus.badRequest);
        }
        RnsService.instance.folderPin(fid, data['on'] == true);
        return _json(res,
            {'ok': true, 'pinned': RnsService.instance.folderPinned(fid)});
      }
      // ── Updates panel (drives the real UpdateService) ──────────────────────
      if (req.method == 'POST' && path == '/api/update/config') {
        // {"betaFolder":"<npub|hex>","beta":true} — point the beta channel at a
        // folder and enable it (self-hoster / test config).
        final data = await _body(req);
        final u = UpdateService.instance;
        await u.load();
        if (data['betaFolder'] != null) {
          await u.setBetaFolder('${data['betaFolder']}'.trim());
        }
        if (data['stableFolder'] != null) {
          await u.setStableFolder('${data['stableFolder']}'.trim());
        }
        if (data['beta'] != null) await u.setBetaEnabled(data['beta'] == true);
        if (data['betaEnabled'] != null) {
          await u.setBetaEnabled(data['betaEnabled'] == true);
        }
        // Point this device at another feed (a staging one, or a self-hoster's).
        // Until now setFeedBase had no caller at all, so the feed could only be
        // changed by rebuilding.
        if (data['feedBase'] != null) {
          await u.setFeedBase('${data['feedBase']}'.trim());
        }
        if (data['fdroidOnly'] != null) {
          await u.setFdroidOnly(data['fdroidOnly'] == true);
        }
        if (data['reticulumOnly'] != null) {
          await u.setReticulumOnly(data['reticulumOnly'] == true);
        }
        if (data['autoUpdate'] != null) {
          await u.setAutoUpdate(data['autoUpdate'] == true);
        }
        if (data['overMetered'] != null) {
          await u.setOverMetered(data['overMetered'] == true);
        }
        return _json(res, {
          'ok': true,
          'fdroidOnly': u.fdroidOnly,
          'reticulumOnly': u.reticulumOnly,
          'autoUpdate': u.autoUpdate,
          'overMetered': u.overMetered,
          'betaFolder': u.betaFolder,
          'stableFolder': u.stableFolder,
          'betaEnabled': u.betaEnabled,
          'feedBase': u.feedBase,
          'currentVersion': u.currentVersion,
        });
      }
      if (req.method == 'POST' && path == '/api/update/check') {
        // Read the feed and (Android) ask the archives which releases the
        // servers hold, and report the newest + whether it is newer than
        // what's running (the step the Updates panel runs on open / at start).
        final u = UpdateService.instance;
        await u.load();
        await u.checkForUpdates();
        final sel = u.selectedRelease;
        return _json(res, {
          'ok': true,
          'currentVersion': u.currentVersion,
          'status': u.status.value.name,
          'betaEnabled': u.betaEnabled,
          'fdroidOnly': u.fdroidOnly,
          'beta': _releaseJson(u.beta.value),
          'stable': _releaseJson(u.stable.value),
          'fdroid': _releaseJson(u.fdroid.value),
          'selected': _releaseJson(sel),
          'updateAvailable': u.isNewer(sel),
          'error': u.error,
        });
      }
      if (req.method == 'POST' && path == '/api/update/download') {
        // Fetch the selected release's artifact (Bluetooth station, the
        // servers over Reticulum, then the web), verify sha, write to disk.
        // Returns once downloaded (or on error).
        final u = UpdateService.instance;
        final sel = u.selectedRelease;
        if (sel == null || !u.isNewer(sel)) {
          return _json(res, {'ok': false, 'error': 'no newer release selected'});
        }
        final ok = await u.download(sel);
        return _json(res, {
          'ok': ok,
          'version': sel.version,
          'status': u.status.value.name,
          'downloadedPath': u.downloadedPath,
          'source': u.lastSource,
          'phase': u.phase.value,
          'canInstall': await UpdateNative.canInstall(),
          'error': u.error,
        });
      }
      if (req.method == 'GET' && path == '/api/update/status') {
        // The whole read-only picture, so "does this phone see an update?" is
        // one GET with no side effect. It used to report six fields and omit
        // every one that answers that question -- only POST /api/update/check
        // had them, and that runs a network check to tell you.
        final u = UpdateService.instance;
        final sel = u.selectedRelease;
        return _json(res, {
          'currentVersion': u.currentVersion,
          'buildNumber': kBuildNumber,
          'betaEnabled': u.betaEnabled,
          'autoCheck': u.autoCheck,
          'autoUpdate': u.autoUpdate,
          'overMetered': u.overMetered,
          'lastCheck': u.lastCheck?.toUtc().toIso8601String(),
          'nextCheck': u.nextCheck?.toUtc().toIso8601String(),
          'readyVersion': u.readyVersion,
          'notice': u.notice.value.name,
          'fdroidOnly': u.fdroidOnly,
          'reticulumOnly': u.reticulumOnly,
          'feedBase': u.feedBase,
          'stableFolder': u.stableFolder,
          'betaFolder': u.betaFolder,
          'supported': u.supported,
          'status': u.status.value.name,
          'progress': u.progress.value,
          'stable': _releaseJson(u.stable.value),
          'beta': _releaseJson(u.beta.value),
          'fdroid': _releaseJson(u.fdroid.value),
          'selected': _releaseJson(sel),
          'updateAvailable': u.isNewer(sel),
          'downloadedPath': u.downloadedPath,
          'source': u.lastSource,
          'phase': u.phase.value,
          'canInstall': await UpdateNative.canInstall(),
          'error': u.error,
        });
      }
      if (req.method == 'POST' && path == '/api/update/auto') {
        // One automatic round now (check, then download in the background if
        // newer), as the six-hourly timer would run it. Returns at once.
        final u = UpdateService.instance;
        if (!u.autoUpdate) {
          return _json(res, {'ok': false, 'error': 'automatic updates are off'},
              status: HttpStatus.conflict);
        }
        unawaited(u.runAutomatic());
        return _json(res, {'ok': true});
      }
      if (req.method == 'POST' && path == '/api/update/install') {
        // The verb that was missing: without it the chain check -> download ->
        // install could not be driven end to end without a human tapping.
        final u = UpdateService.instance;
        final sel = u.selectedRelease;
        if (u.downloadedPath == null) {
          return _json(res, {'ok': false, 'error': 'nothing downloaded'},
              status: HttpStatus.conflict);
        }
        final ok = await u.install(sel);
        return _json(res, {
          'ok': ok,
          'version': u.readyVersion ?? sel?.version,
          'status': u.status.value.name,
          'error': u.error,
        });
      }
      // ── XPRS files (section 25.2): cmd:file, both ends ──────────────
      if (req.method == 'GET' && path == '/api/xprs/files') {
        return _json(res, xprsFilesStatusMap());
      }
      if (req.method == 'POST' && path == '/api/xprs/folder/publish') {
        // {"name":"XPRS firmware stable","tag":"stable","dir":"/abs/dir"}
        // Publish a directory as a folder the format can find (XPRS.md 7.7.3):
        // the files are served by digest over Reticulum and Bluetooth, the
        // XFL1 listing is stored and held, and the signed folder and member
        // descriptions go on the air and to this station's archivers. A
        // station with the publisher's key pinned finds a newer firmware image
        // for its board this way (firmware/docs/plan-firmware-folders.md).
        final data = await _body(req);
        final dir = '${data['dir'] ?? ''}'.trim();
        final name = '${data['name'] ?? ''}'.trim();
        final tag = '${data['tag'] ?? ''}'.trim();
        if (dir.isEmpty || name.isEmpty || !Directory(dir).existsSync()) {
          return _json(res, {'ok': false, 'error': 'name and an existing dir required'},
              status: HttpStatus.badRequest);
        }
        final key = xprsProfileScalar();
        if (key == null) {
          return _json(res, {'ok': false, 'error': 'no profile key to sign with'},
              status: HttpStatus.conflict);
        }
        final arch = _mediaArchive();
        if (arch == null) {
          return _json(res, {'ok': false, 'error': 'no media archive'},
              status: HttpStatus.conflict);
        }
        // Hashed off the UI isolate; the same source the Reticulum file node
        // serves owner folders from, so every member is fetchable by sha.
        final src = DiskFolderSource(dir);
        final files = await src.scanAsync();
        RnsService.instance.addFileSource(src);
        final entries = <XprsFolderEntry>[];
        for (final f in files) {
          if (f.name.contains('/') || f.name.startsWith('.')) continue;
          entries.add(XprsFolderEntry(shaHex: f.sha, size: f.size, name: f.name));
          XprsFileServer.instance.hold(XprsHeldFile(
              path: f.path, shaHex: f.sha, size: f.size, name: f.name, ext: f.ext));
        }
        // Signed as the callsign the key DERIVES (X1 and four npub characters),
        // not an issued one: a station finds the publisher by that name from
        // the key it pins and nothing else (firmware xfw_publisher_call).
        final profile = ProfileService.instance.activeProfile;
        final pubr = XprsFolderPublisher(
          self: profile?.callsign ?? MeshService.instance.tableCallsign, // derived-callsign: stations find the publisher by it
          key: key,
          store: (bytes, ext, fname) {
            final token = arch.putBytes(bytes, ext, name: fname);
            final sha = xprsFileShaOf(token.substring(5)) ?? '';
            XprsFileServer.instance.hold(XprsHeldFile(
                path: '', archiveToken: token, shaHex: sha, size: bytes.length,
                name: fname, ext: ext));
            return sha;
          },
          air: (w) => XprsPublisher.instance.publishWire(w, verbatim: true),
          deposit: (ws) => XprsPublisher.instance.depositArchivers(ws, what: 'folder'),
        );
        final sha = await pubr.publish(name, entries, tag: tag.isEmpty ? null : tag);
        return _json(res, {
          'ok': sha != null,
          'listing': sha,
          'count': entries.length,
          'members': [for (final e in entries) {'name': e.name, 'sha256': e.shaHex, 'size': e.size}],
          'self': pubr.self,
          'key': profile == null ? null : NostrCrypto.decodeNpub(profile.npub),
          'wires': pubr.wires,
        });
      }
      if (req.method == 'POST' && path == '/api/xprs/hold') {
        // {"path":"/abs/file","sha256":"<hex>","name":"x.bin"} — offer one file
        // to anyone who asks for that digest. The digest is supplied, never
        // computed: hashing to answer "do you hold this" is the cost the whole
        // design avoids.
        final data = await _body(req);
        final fpath = '${data['path'] ?? ''}'.trim();
        final sha = '${data['sha256'] ?? ''}'.trim().toLowerCase();
        if (fpath.isEmpty || sha.length != 64) {
          return _json(res, {'ok': false, 'error': 'path and sha256 required'},
              status: HttpStatus.badRequest);
        }
        final f = File(fpath);
        if (!f.existsSync()) {
          return _json(res, {'ok': false, 'error': 'no such file'},
              status: HttpStatus.notFound);
        }
        final name = '${data['name'] ?? fpath.split('/').last}';
        final dot = name.lastIndexOf('.');
        XprsFileServer.instance.hold(XprsHeldFile(
          path: fpath,
          shaHex: sha,
          size: f.lengthSync(),
          name: name,
          ext: dot > 0 ? name.substring(dot + 1) : '',
        ));
        return _json(res, {
          'ok': true,
          'sha256': sha,
          'size': f.lengthSync(),
          'name': name,
        });
      }
      if (req.method == 'POST' && path == '/api/xprs/catalog') {
        // {"publisher":"X1WATT","key":"<64 hex>","tag":"beta","prefix":
        // "sensecap-p1-pro-","fetch":true} -- the newest file a publisher
        // described (XprsFileCatalog: held, else asked of the archivers), and
        // with fetch, its bytes from whoever holds them. Key and publisher
        // default to the firmware publisher's.
        final data = await _body(req);
        final pub = '${data['publisher'] ?? kXprsFirmwarePublisher}'.trim().toUpperCase();
        final keyHex = '${data['key'] ?? kXprsFirmwarePublisherKey}'.trim();
        final tag = (data['tag'] as String?)?.trim();
        final prefix = '${data['prefix'] ?? ''}';
        final cat = XprsFileCatalog.instance;
        final began = DateTime.now().millisecondsSinceEpoch;
        final f = await cat.newest(pub, Uint8List.fromList(HEX.decode(keyHex)),
            tag: (tag == null || tag.isEmpty) ? null : tag,
            name: prefix.isEmpty ? null : (n) => n.startsWith(prefix),
            fresh: data['fresh'] == true);
        final found = f == null
            ? null
            : {'name': f.name, 'tag': f.tag, 'sha256': f.shaHex, 'size': f.size};
        String? path;
        if (f != null && data['fetch'] == true) {
          path = await cat.fetch(f,
              destDir: '${data['destDir'] ?? await UpdateNative.supportDir() ?? ''}');
        }
        return _json(res, {
          'ok': f != null && (data['fetch'] != true || path != null),
          'found': found,
          if (data['fetch'] == true) 'path': path,
          'holders': f == null ? const <String>[] : cat.holders(f),
          'fetchState': XprsFetch.instance.json,
          'elapsedMs': DateTime.now().millisecondsSinceEpoch - began,
        });
      }
      if (req.method == 'POST' && path == '/api/xprs/file') {
        // {"from":"X3ARK","sha256":"<hex>","ext":"bin"} — cmd:file, then wait
        // for the bytes on the bulk lane. Returns when they land and verify.
        final data = await _body(req);
        final from = '${data['from'] ?? ''}'.trim().toUpperCase();
        final sha = '${data['sha256'] ?? ''}'.trim().toLowerCase();
        if (from.isEmpty || sha.length != 64) {
          return _json(res, {'ok': false, 'error': 'from and sha256 required'},
              status: HttpStatus.badRequest);
        }
        final self = MeshService.instance.tableCallsign;
        if (self.isEmpty) {
          return _json(res, {'ok': false, 'error': 'mesh not up'},
              status: HttpStatus.serviceUnavailable);
        }
        final mins = int.tryParse('${data['timeoutMinutes'] ?? ''}');
        final began = DateTime.now().millisecondsSinceEpoch;
        final got = await XprsFileFetch.instance.fetch(
          archiver: from,
          shaHex: sha,
          selfCallsign: NostrCrypto.bareCallsign(self),
          ext: '${data['ext'] ?? ''}',
          destDir: '${data['destDir'] ?? await UpdateNative.supportDir() ?? ''}',
          timeout: mins == null
              ? XprsFileFetch.defaultTimeout
              : Duration(minutes: mins),
        );
        return _json(res, {
          'ok': got != null,
          'path': got,
          'sha256': sha,
          'from': from,
          'elapsedMs': DateTime.now().millisecondsSinceEpoch - began,
        });
      }
      if (req.method == 'GET' && path == '/api/xprs/climate') {
        // The temperature the home screen shows, and how the readings that
        // fed it were judged.
        final w = XprsClimate.instance;
        Map<String, dynamic>? one(ClimateReading? r) => r == null
            ? null
            : {
                'celsius': r.celsius,
                'label': r.label,
                'station': r.station,
                'at': r.at.toIso8601String(),
              };
        return _json(res, {
          'ok': true,
          'inside': one(w.current.value.inside),
          'outside': one(w.current.value.outside),
          'accepted': w.accepted,
          'malformed': w.malformed,
          'stale': w.stale,
          'freshMinutes': XprsClimate.fresh.inMinutes,
        });
      }
      if (req.method == 'GET' && path == '/api/xprs/inline') {
        // The packet lane's state on this station: what the sender queued and
        // aired, what the assembler heard and still waits for.
        final snd = XprsInlineSender.instance;
        final asm = XprsInlineAsm.instance;
        return _json(res, {
          'ok': true,
          'sent': snd.sent,
          'refused': snd.refused,
          'resent': snd.resent,
          'slow': snd.slowChunks,
          'queued': snd.queued,
          'chunksHeard': asm.chunksHeard,
          'filesReceived': asm.received,
          'reports': asm.reports,
          'inFlight': [
            for (final f in asm.inFlight)
              {'from': f.$1, 'ref': f.$2, 'held': f.$3, 'total': f.$4},
          ],
        });
      }
      if (req.method == 'POST' && path == '/api/xprs/inline') {
        // {"to":"X1ARKL","data":"<base64>","ext":"png"} — send a small binary
        // as t:file packets over the directed lane (§7.7.6), the vehicle a
        // text-only transport (public hubs that block the bulk lane) leaves.
        final data = await _body(req);
        final self = NostrCrypto.bareCallsign(MeshService.instance.tableCallsign);
        if (self.isEmpty) {
          return _json(res, {'ok': false, 'error': 'mesh not up'},
              status: HttpStatus.serviceUnavailable);
        }
        Uint8List bytes;
        try {
          bytes = base64Decode((data['data'] ?? '').toString());
        } catch (e) {
          return _json(res, {'ok': false, 'error': 'bad base64 data'},
              status: HttpStatus.badRequest);
        }
        final to = (data['to'] ?? '').toString().trim();
        // The core sender splits, stores (self-hosts) and paces the chunks as
        // datagrams on the one send path; the receiver reports what it lacks
        // and only that is re-sent. This returns when the chunks are queued;
        // completion is the receiver's to observe (/api/media/has).
        final ext = (data['ext'] ?? 'bin').toString();
        final ref = XprsInlineSender.instance
            .send(bytes, from: self, to: to, ext: ext);
        if (ref == null) {
          return _json(res,
              {'ok': false, 'error': 'empty or over $kInlineMaxBytes bytes'},
              status: HttpStatus.badRequest);
        }
        final lanes = XprsPublisher.instance.reachableLanes(to);
        return _json(res, {
          'ok': true,
          'ref': ref,
          'packets': xprsInlineSplit(bytes, from: self, to: to, ext: ext).length,
          'lanes': lanes.isEmpty ? 'fanout' : lanes.join(','),
          'bytes': bytes.length,
        });
      }
      // What this station holds and seeds for the phones around it.
      // Who holds this content? The question the whole update design turns
      // on -- a phone fetches by sha256 from an always-on archiver -- and until now
      // the only way to ask it was to start a download and watch it hang.
      if (req.method == 'GET' && path == '/api/files/providers') {
        final sha = (req.uri.queryParameters['sha'] ?? '').trim().toLowerCase();
        if (sha.length != 64) {
          return _json(res, {'ok': false, 'error': 'need sha=<64 hex>'},
              status: HttpStatus.badRequest);
        }
        final n = await RnsService.instance
            .contentProviderCount(sha, timeout: const Duration(seconds: 20));
        return _json(res, {
          'ok': true,
          'sha': sha,
          'mirror': AppReleaseMirror.instance.pathForSha(sha),
          'providers': n,
        });
      }
      if (req.method == 'GET' && path == '/api/firmware/mirror') {
        return _json(res, FirmwareMirrorService.instance.statusJson());
      }
      if (req.method == 'POST' && path == '/api/firmware/mirror/tick') {
        await FirmwareMirrorService.instance.tick();
        return _json(res, FirmwareMirrorService.instance.statusJson());
      }
      if (req.method == 'GET' && path == '/api/update/mirror') {
        return _json(res, AppReleaseMirror.instance.statusJson());
      }
      if (req.method == 'POST' && path == '/api/update/mirror/config') {
        // {"enabled":true} — be a mirror, or stop being one.
        final data = await _body(req);
        final prefs = PreferencesService.instanceSync;
        final m = AppReleaseMirror.instance;
        if (data.containsKey('enabled')) {
          final on = data['enabled'] == true;
          prefs?.updateMirrorEnabled = on;
          if (on && !m.isRunning) {
            await m.start();
          } else if (!on && m.isRunning) {
            await m.stop();
          }
        }
        return _json(res, m.statusJson());
      }
      // Air one XPRS packet on BLE, for validating the radio path end to end
      // from a laptop. {"type":"info","m":"..."} → t:info f:<self> ts:<now>
      // m:<text>, signed, on subtype 0x58. Nothing in the app calls this; it
      // exists so a two-device test can be driven over adb.
      if (req.method == 'POST' && path == '/api/xprs/send') {
        final data = await _body(req);
        final type = (data['type'] ?? 'info').toString();
        final text = (data['m'] ?? '').toString();
        final dest = (data['d'] ?? '').toString().trim().toUpperCase();
        final self = MeshService.instance.tableCallsign.trim();
        if (self.isEmpty) {
          return _json(res, {'ok': false, 'error': 'no callsign yet'},
              status: HttpStatus.serviceUnavailable);
        }
        final now = DateTime.now().toUtc();
        String two(int n) => n.toString().padLeft(2, '0');
        final ts = '${now.year}-${two(now.month)}-${two(now.day)}_'
            '${two(now.hour)}:${two(now.minute)}:${two(now.second)}';

        // A DIRECT message is private by default (docs/XPRS.md section 9.4:
        // encryption is "permitted, and is the default for direct messages"),
        // and `private:false` sends it in the clear instead. The choice is per
        // message because the wire form is per packet (9.2) -- there is no mode
        // to set and nothing to negotiate, so the two forms may alternate
        // freely within one conversation.
        //
        // A broadcast has no recipient to seal to, so it is always plain.
        // A group (an open group's name, 7.3, or an X5 group, 10) is not a
        // person: a post to it is not sealed to anybody here.
        final toGroup = dest.startsWith('X5') || xprsIsOpenGroupName(dest);
        final wantPrivate = dest.isEmpty || toGroup
            ? false
            : (data['private'] == null
                ? type == 'message'
                : data['private'] == true);
        // 13.2.2: the relays the sender asks for, in order. Optional; absent
        // means the ordinary rules of 13.1/13.2 decide who repeats it.
        final relay = (data['relay'] ?? '')
            .toString()
            .split(',')
            .map((c) => c.trim().toUpperCase())
            .where((c) => c.isNotEmpty)
            .toList();
        if (relay.isNotEmpty) {
          // A relay: naming more stations than the budget allows names hops
          // that can never fire. Refused here rather than discovered on the
          // air, which is 13.2.2's own advice.
          if (relay.length > xprsRelayLimit(type)) {
            return _json(res, {
              'ok': false,
              'error': 'relay names ${relay.length} hops; '
                  '13.1 allows ${xprsRelayLimit(type)} for t:$type'
            }, status: HttpStatus.badRequest);
          }
          if (relay.contains(self.toUpperCase())) {
            return _json(res,
                {'ok': false, 'error': 'a sender is not one of its own relays'},
                status: HttpStatus.badRequest);
          }
          if (relay.toSet().length != relay.length) {
            return _json(res,
                {'ok': false, 'error': 'a repeated hop can never fire (13.2)'},
                status: HttpStatus.badRequest);
          }
        }
        final relayField = relay.isEmpty ? null : relay.join(',');
        // Every hop appends to `via:`, and the sender never sees the packet
        // that arrives. Leave room for it or the last hop silently refuses to
        // relay a packet that no longer fits (13.2.2's byte note).
        final viaRoom = relay.fold<int>(0, (a, c) => a + c.length + 1) +
            (relay.isEmpty ? 0 : 4);

        // A sealed message with no relays asked for is what the Chat sends:
        // it goes through the same door (XprsSend), so a recipient whose key
        // is not known yet gets what the Chat gives it. The words wait in
        // the outbox while the core asks the person and the archives for the
        // key (XprsKeyWait, XprsFetch.requestKey), and leave sealed when it
        // lands. `form:"h"` and `held:true` say it is waiting.
        if (wantPrivate && type == 'message' && relay.isEmpty) {
          final out = XprsSend.instance
              .message(dest, text, private: true, holdForKey: true);
          if (out.refusal != null || out.form.isEmpty) {
            return _json(res, {
              'ok': false,
              'private': true,
              'error': 'cannot seal: ${out.refusal?.name ?? 'malformed'}',
            }, status: HttpStatus.conflict);
          }
          return _json(res, {
            'ok': true,
            'private': true,
            'form': out.form,
            'held': out.form == 'h',
            'id': out.id,
            'parts': out.parts,
          });
        }
        if (wantPrivate) {
          var head = _packetOrNull({
            't': type, 'f': self, 'd': dest, 'ts': ts, 'relay': relayField,
          });
          if (head == null) {
            return _json(res, {'ok': false, 'error': 'malformed'},
                status: HttpStatus.badRequest);
          }
          // A shared file's reference belongs in the envelope, and it has to
          // be written BEFORE the body is sealed: `m:` disappears into `x:`,
          // and a lift attempted on the built packet would find no caption to
          // take the token out of. The plain branch below needs none of this,
          // because the publisher lifts a readable `m:` on its way out.
          final lift = xprsLiftFile(text);
          head = xprsLiftOntoHead(head, lift);
          final built = xprsBuildWithFile(
            head: head,
            lift: lift,
            text: lift.text,
            // Nothing is left to seal once the words are gone: a file with no
            // caption is a plain packet whose one statement is its reference.
            private: !lift.found || lift.text.isNotEmpty,
            // The key the recipient published in their `t:identity` (9.3),
            // learned from the air and re-announced every 30 minutes (18.1).
            recipientKeyHex: RnsService.instance.pubkeyForCallsign(dest) ?? '',
          );
          if (!built.ok) {
            if (built.refusal == XprsSealRefusal.noRecipientKey) {
              // Section 18.1: ask, rather than wait for the next announcement,
              // and ask the archives too (the person may be nowhere in reach).
              unawaited(XprsPublisher.instance.askIdentity(dest));
              XprsFetch.instance.requestKey(dest, reason: 'cannot seal to them');
            }
            // Never silently downgraded: the caller asked for a sealed body and
            // gets told why it could not have one (section 12.8 -- plaintext is
            // disclosure, and the two forms are released under different rules).
            return _json(res, {
              'ok': false,
              'private': true,
              'error': 'cannot seal: ${built.refusal!.name}',
            }, status: HttpStatus.conflict);
          }
          // A picture too large for the packet lane went out as its preview;
          // say what the original is, in the packet that exists to describe a
          // file (7.7.7). Aired once, after the message it names.
          if (lift.hasPreview) {
            XprsSend.airFileCompanion(self, dest,
                xprsIdentifier(built.rejoined ?? built.packets.first), lift);
          }
          // And do what sharing a file obliges: advertise that we hold it, and
          // push it to the recipient where a lane exists. The composer does
          // this through one hook so the core decides how; this endpoint used
          // to share a reference to bytes it never told anybody it had, which
          // left the far station asking a network that had never heard of the
          // file.
          if (lift.found) {
            XprsSend.onFileShared
                ?.call(lift.file!, dest, original: lift.original);
          }
          final reports = <Map<String, String>>[];
          for (final part in built.packets) {
            reports.add(await XprsPublisher.instance.publishWire(part.encode()));
            final signed = XprsPublisher.instance.lastWire ?? part.encode();
            MeshCustodyDelegate.onAirFrame(
                Uint8List.fromList(utf8.encode(signed)),
                outbound: true);
          }
          return _json(res, {
            'ok': reports.any((r) => r.values.any((v) => v == 'sent')),
            'private': true,
            'form': 'x',
            'parts': built.packets.length,
            'bytes': built.packets.fold<int>(0, (n, q) => n + q.byteLength),
            'bearers': reports.first,
            'wire': built.packets.first.encode(),
          });
        }

        var p = _packetOrNull({
          't': type, 'f': self, 'd': dest, 'ts': ts, 'relay': relayField,
          'm': text,
        });
        if (p == null || !p.fits) {
          return _json(res, {'ok': false, 'error': 'malformed or too long'},
              status: HttpStatus.badRequest);
        }
        if (p.byteLength + viaRoom > XprsPacket.maxBytes) {
          return _json(res, {
            'ok': false,
            'error': 'too long once every named hop has appended to via:: '
                '${p.byteLength} + $viaRoom > ${XprsPacket.maxBytes}'
          }, status: HttpStatus.badRequest);
        }
        // Through the publisher: every bearer this station has, not a radio
        // this endpoint happens to name (12.0). The publisher also signs and
        // files the wire in our own spool (12.5).
        final report = await XprsPublisher.instance.publishWire(p.encode());
        // Mail is not fire-and-forget: park our own copy for custody
        // (12.7) and let the forwarder move it toward where the recipient
        // actually is (12.8.1) -- the airing above was an attempt, the
        // receipt is what ends the obligation.
        if (dest.isNotEmpty) {
          final signed = XprsPublisher.instance.lastWire ?? p.encode();
          MeshCustodyDelegate.onAirFrame(
              Uint8List.fromList(utf8.encode(signed)),
              outbound: true);
          unawaited(XprsForwarder.instance.maybeForward(
              NostrCrypto.bareCallsign(dest), signed,
              selfBase: NostrCrypto.bareCallsign(self)));
        }
        return _json(res, {
          'ok': report.values.any((v) => v == 'sent'),
          'private': false,
          'form': 'm',
          'bytes': p.byteLength,
          'bearers': report,
          'wire': p.encode(),
        });
      }
      // What this station is carrying for OTHER people (12.7, 13.3).
      //
      // Exposed because custody is invisible when it does not happen: nothing
      // errors and nothing is refused, so "am I a carrier?" had no answer from
      // outside the app — which is exactly how the funnel came to carry mail
      // off the internet lane and nothing off any radio.
      // GET /api/xprs/graph   the local topology, as edges and as a path
      //
      // Every station already broadcasts its own one-hop neighbours in a
      // signed `t:observation` (`link:` + `hears:`, 10.6.1/10.6.3). Composed,
      // those are a graph -- and until this endpoint there was no way to look
      // at it, so "the mesh cannot see its own Bluetooth half" was a thing
      // that could be true for weeks without anybody noticing.
      //
      // ?to=<callsign> also runs the walk and returns a candidate path.
      // ADVISORY, and labelled so: 10.6.3 says `hears:` "informs a choice and
      // never compels one", and nothing here changes what any packet does.
      if (req.method == 'GET' && path == '/api/xprs/graph') {
        final now = DateTime.now().millisecondsSinceEpoch;
        final self = MeshService.instance.tableCallsign.toUpperCase();
        final limit =
            int.tryParse(req.uri.queryParameters['limit'] ?? '') ?? 256;
        final edges = XprsGossip.instance
            .edges(max: limit, selfCallsign: self, nowMs: now);
        final to = (req.uri.queryParameters['to'] ?? '').trim().toUpperCase();
        final maxAgeS =
            int.tryParse(req.uri.queryParameters['maxAgeS'] ?? '') ?? 3600;
        final graph = XprsGraph(edges, nowMs: now, maxAgeMs: maxAgeS * 1000);
        final path0 = to.isEmpty ? null : graph.pathTo(to, from: self);
        // Only the edges the walk is actually allowed to use are listed, or
        // the listing and the path disagree about the same graph and the
        // reader believes the wrong one.
        final fresh = [
          for (final e in edges)
            if (now - e.tsMs <= maxAgeS * 1000 && now - e.tsMs >= 0) e
        ];
        return _json(res, {
          'ok': true,
          'self': self,
          'edges': [for (final e in fresh) e.json(now)],
          'edgesHeld': edges.length,
          'stations': graph.stations.toList()..sort(),
          'bearers': graph.bearers.toList()..sort(),
          'maxAgeS': maxAgeS,
          if (to.isNotEmpty) 'path': path0?.json() ?? {'to': to, 'found': false},
          'advisory': true,
        });
      }

      if (req.method == 'GET' && path == '/api/xprs/held') {
        final limit =
            int.tryParse(req.uri.queryParameters['limit'] ?? '') ?? 50;
        final rows = MeshService.instance.held(limit: limit);
        final self = MeshService.instance.tableCallsign.toUpperCase();
        // CARRIED = somebody else wrote it. That is the number this endpoint
        // exists for: our own outbound has the LXMF ladder behind it, a
        // stranger's mail has this store and nothing else. Keyed on `sender`,
        // not `target` — mail we sent to X1RD89 is not us carrying for anyone.
        final carried = rows
            .where((r) => '${r['sender']}'.toUpperCase() != self)
            .toList();
        final own = rows.length - carried.length;
        int oldest(List<Map<String, dynamic>> l) => l.isEmpty
            ? 0
            : l.map((r) => r['ts'] as int? ?? 0).reduce((a, b) => a < b ? a : b);
        return _json(res, {
          'ok': true,
          'limit': limit,
          'returned': rows.length,
          'carriedRows': carried.length,
          'ownRows': own,
          // Whole-store totals, so a truncated page cannot read as an empty one.
          'pending': MeshStore.instance.ready
              ? MeshStore.instance.pendingCount()
              : null,
          'oldestCarriedTs': oldest(carried),
          'byTarget': {
            for (final t in carried.map((r) => '${r['target']}').toSet())
              t: carried.where((r) => '${r['target']}' == t).length
          },
          // Carried first — heldJson orders them that way deliberately.
          'rows': rows,
        });
      }
      // ── The bearer switchboard: an instrument, not a feature ────────────
      //
      // GET  /api/xprs/bearers            what this station has, and its state
      // POST /api/xprs/bearers {"disable":["lan"]} / {"enable":["lan"]}
      //                        {"only":["ble5"]}  everything else off
      //                        {"reset":true}     all back on
      //
      // Taking a lane away while the station keeps running is the only way to
      // see what it does about it: whether the fallback in the fan-out fires,
      // whether the message is parked for custody instead, whether the retry
      // ladder picks it up. Every one of those is invisible when all four
      // bearers are healthy, which on a bench they always are.
      //
      // In memory only — a forgotten switch cannot outlive the process.
      if (path == '/api/xprs/bearers') {
        final pub = XprsPublisher.instance;
        if (req.method == 'POST') {
          final data = await _body(req);
          final unknown = <String>[];
          void apply(Object? list, bool enabled) {
            for (final e in (list as List?) ?? const []) {
              if (!pub.setBearerEnabled('$e', enabled)) unknown.add('$e');
            }
          }

          if (data['reset'] == true) {
            for (final b in pub.bearers) {
              pub.setBearerEnabled(b.name, true);
            }
          }
          if (data['only'] != null) {
            final keep = ((data['only'] as List?) ?? const [])
                .map((e) => '$e'.toLowerCase())
                .toSet();
            for (final k in keep) {
              if (!pub.bearers.any((b) => b.name == k)) unknown.add(k);
            }
            for (final b in pub.bearers) {
              pub.setBearerEnabled(b.name, keep.contains(b.name));
            }
          }
          apply(data['enable'], true);
          apply(data['disable'], false);
          if (unknown.isNotEmpty) {
            return _json(res, {
              'ok': false,
              'error': 'no such bearer: ${unknown.join(", ")}',
              'bearers': [for (final b in pub.bearers) b.name],
            }, status: HttpStatus.badRequest);
          }
        }
        return _json(res, {
          'ok': true,
          'bearers': {
            for (final b in pub.bearers)
              b.name: {
                'enabled': pub.isBearerEnabled(b.name),
                'active': await b.active,
                'shortRange': b.shortRange,
                'archiveBearer': b.archiveBearer,
              }
          },
          'disabled': pub.disabledBearers.toList(),
        });
      }
      // Configure the always-on archivers this station leans on (12.9.4).
      // What this station keeps, and for whom (XPRS.md 12). Reads and writes
      // the three tiers; every field optional, so a caller may flip one.
      // `/api/xprs/archive` since 2026-12-19; `/api/xprs/archiver` answers
      // the same until installations calling it have updated (about
      // 2027-01-19, docs/renaming-archive.md).
      if (path == kXprsArchiveStatusPath ||
          path == kXprsArchiverStatusPath ||
          path == '/api/xprs/super') {
        final prefs = PreferencesService.instanceSync;
        // `/api/xprs/super` is the old name, kept one release. `be` meant
        // "become the always-on archiver", which now requires being a public
        // archiver first, so it sets both.
        final legacy = path == '/api/xprs/super';
        final data =
            req.method == 'POST' ? await _body(req) : const <String, dynamic>{};
        // One writer for the page and the API (archiver_settings.dart). The
        // legacy shape names the list `supers` and always-on `be`.
        await applyArchiverSettings({
          ...data,
          if (legacy && data.containsKey('supers')) 'archivers': data['supers'],
          if (legacy && data.containsKey('be')) 'alwaysOn': data['be'],
        }, legacy: legacy);
        // The reading itself is the core's, shared with the server edition
        // (xprs_bench_status.dart): one shape whatever a test is driving.
        return _json(res, {
          'ok': true,
          ...xprsArchiverStatusMap(),
          if (legacy) ...{
            'supers': prefs?.xprsNamedArchivers ?? const <String>[],
            'be': prefs?.xprsAlwaysOn ?? false,
            'deprecated': kXprsArchiveStatusPath,
          },
        });
      }
      // Where can a callsign be reached (12.9.4 gossip + 13.12): the
      // internet sender's question, answered in layers.
      // Found a group (XPRS.md 10.1): signed by this person, naming their
      // chosen archivers as its witnesses. A group has no key.
      if (req.method == 'POST' && path == '/api/xprs/group/create') {
        final data = await _body(req);
        final nick = (data['nick'] ?? '').toString();
        final g = XprsGroupOps.create(nick: nick);
        if (g == null) {
          return _json(res, {'ok': false, 'error': 'could not found a group'},
              status: HttpStatus.serviceUnavailable);
        }
        return _json(res, {
          'ok': true,
          'group': g.callsign,
          'nick': g.nick,
          'hold': XprsGroups.instance.holdOf(g.callsign),
          'announced': true,
        });
      }

      // Handing the group on (10.6): the admin names the next one, who
      // takes it over by accepting.
      if (req.method == 'POST' &&
          (path == '/api/xprs/group/handover' ||
              path == '/api/xprs/group/takeover')) {
        final data = await _body(req);
        final g = (data['d'] ?? '').toString().trim().toUpperCase();
        final r = path.endsWith('handover')
            ? XprsGroupOps.handOver(g, (data['to'] ?? '').toString())
            : XprsGroupOps.takeOver(g);
        if (!r.ok) {
          return _json(res, {'ok': false, 'error': r.error},
              status: HttpStatus.badRequest);
        }
        return _json(res, {'ok': true, 'wire': r.wire});
      }

      // An act of authority (26.3). One shape for grant and revoke, because
      // one packet type carries every one of them.
      if (req.method == 'POST' &&
          (path == '/api/xprs/group/grant' ||
              path == '/api/xprs/group/revoke')) {
        final data = await _body(req);
        final g = (data['d'] ?? '').toString().trim().toUpperCase();
        final calls = (data['calls'] ?? '')
            .toString()
            .split(',')
            .map((c) => c.trim())
            .where((c) => c.isNotEmpty)
            .toList();
        final r = path.endsWith('grant')
            ? XprsGroupOps.grant(g, calls,
                role: (data['role'] ?? '').toString(),
                until: (data['until'] ?? '').toString())
            : XprsGroupOps.revoke(g, calls,
                until: (data['until'] ?? '').toString(),
                since: (data['since'] ?? '').toString());
        if (!r.ok) {
          return _json(res, {'ok': false, 'error': r.error},
              status: HttpStatus.forbidden);
        }
        return _json(res, {'ok': true, 'wire': r.wire});
      }

      // The member's own half (26.3.1): accepting an offer, or leaving.
      // Signed with the PROFILE key -- this is the person speaking for
      // themselves, not the group speaking about them.
      if (req.method == 'POST' &&
          (path == '/api/xprs/group/accept' ||
              path == '/api/xprs/group/leave')) {
        final data = await _body(req);
        final g = (data['d'] ?? '').toString().trim().toUpperCase();
        final me = MeshService.instance.tableCallsign.trim().toUpperCase();
        final r = path.endsWith('accept')
            ? XprsGroupOps.accept(g, me, (data['r'] ?? '').toString(),
                role: (data['role'] ?? 'member').toString())
            : XprsGroupOps.leave(g, me);
        if (!r.ok) {
          return _json(res, {'ok': false, 'error': r.error},
              status: HttpStatus.badRequest);
        }
        return _json(res, {'ok': true, 'wire': r.wire});
      }

      // Follow (or stop following) a group by name, as Chat does when its
      // owner joins one (7.3): its talk is then kept and caught up.
      if (req.method == 'POST' && path == '/api/xprs/group/follow') {
        final data = await _body(req);
        final g = (data['d'] ?? '').toString();
        final ok = RnsService.instance.followGroup(g, data['on'] != false);
        return _json(res, {'ok': ok, 'followed': XprsArchive.instance.followedGroups.toList()},
            status: ok ? HttpStatus.ok : HttpStatus.badRequest);
      }

      // One closed group's roster, replayed per section 26.4. The answer to
      // "who belongs, and who may act" without any UI -- which is how stage 1
      // is verified on a phone.
      if (req.method == 'GET' && path == '/api/xprs/group') {
        final d = (req.uri.queryParameters['d'] ?? '').trim().toUpperCase();
        if (d.isEmpty) {
          return _json(res, {'ok': false, 'error': 'need d=<group>'},
              status: HttpStatus.badRequest);
        }
        // `haveKey` is the difference between "closed and empty" and "we could
        // not check": section 26.7 says a client that cannot verify fails open
        // and SAYS SO, so the caller is told which one this is.
        final haveKey =
            XprsGroups.instance.keyResolver?.call(d) != null;
        return _json(res, {
          'ok': true,
          ...XprsGroups.instance.groupJson(d, haveKey: haveKey),
        });
      }

      if (req.method == 'GET' && path == '/api/xprs/whois') {
        final call = (req.uri.queryParameters['call'] ?? '')
            .trim()
            .toUpperCase();
        if (call.isEmpty) {
          return _json(res, {'ok': false, 'error': 'need call='},
              status: HttpStatus.badRequest);
        }
        return _json(res, {
          'ok': true,
          'call': call,
          // The addressed lane, made visible. An empty string here is why a
          // directed packet silently becomes a broadcast announce -- and the
          // public hubs throttle those -- so "can I actually address this
          // station" is the first question when a peer is heard but never
          // answers (12.12.1).
          'lxmfDest': RnsService.instance.lxmfDestForCallsign(call),
          // What the station said about itself (6.3.2), as this one kept it,
          // and whether the picture's bytes are here.
          'decoration': () {
            final d = XprsProfiles.instance.decorationFor(call);
            if (d == null) return null;
            return {
              'nick': d.nick,
              'file': d.picture?.token,
              'about': d.about,
              'held': d.picture == null
                  ? false
                  : (MediaFetch.instance.archive?.call()?.has(d.picture!.sha256) ??
                      false),
            };
          }(),
          'declared': XprsArchive.instance.holdersFor(call),
          'sightings': [
            for (final s in XprsGossip.instance.whereIs(call))
              {'gateway': s.gateway, 'bearer': s.bearer, 'ts': s.tsMs},
          ],
          'gossip': XprsGossip.instance.statusJson(),
          // What the monitor made of it this hour, the same row a wapp reads
          // through hal_xprs_station: kind, and for a node of another network
          // (3.2) its network and the name that network gave it.
          'station': XprsMonitor.instance.stationJson(call),
        });
      }
      // The heard-traffic spool, for headless validation: what this station
      // archived, plus its counters. ?since=&until= are XPRS timestamps.
      if (req.method == 'GET' && path == '/api/xprs/history') {
        final q = req.uri.queryParameters;
        // ?to= is a comma list of destinations; an empty element means
        // undirected ("to=,X5KPGF" reads a scope room plus one group).
        final toQ = q['to'];
        final rows = XprsArchive.instance.query(
          sinceMs: xprsParseTs(q['since']),
          untilMs: xprsParseTs(q['until']),
          only: q['only'],
          to: toQ == null ? null : toQ.split(','),
          limit: int.tryParse(q['limit'] ?? '') ?? 50,
        );
        return _json(res, {
          'ok': true,
          'count': rows.length,
          'refusedRns': XprsIngest.refusedRns,
          // Closed-group posts from a proven non-member, stopped at the
          // wapp door (26.7, decided in the core once for every bearer).
          'refusedGroupAuthor': WappDelivery.refusedGroupAuthor,
          'archive': XprsArchive.instance.statusJson(),
          'rows': rows,
        });
      }
      // Compose and air a signed cmd:history (docs/XPRS.md §25.2) at another
      // station — /api/xprs/send cannot emit cmd:, and the two-phone replay
      // validation has to be drivable over adb.
      if (req.method == 'POST' && path == '/api/xprs/ask') {
        final data = await _body(req);
        final dest = (data['d'] ?? '').toString().trim().toUpperCase();
        final self = MeshService.instance.tableCallsign.trim();
        if (self.isEmpty || dest.isEmpty) {
          return _json(res, {'ok': false, 'error': 'need d: and a callsign'},
              status: HttpStatus.badRequest);
        }
        final now = DateTime.now().toUtc();
        String two(int n) => n.toString().padLeft(2, '0');
        final ts = '${now.year}-${two(now.month)}-${two(now.day)}_'
            '${two(now.hour)}:${two(now.minute)}:${two(now.second)}';
        var p = _packetOrNull({
          't': 'command', 'f': self, 'd': dest, 'ts': ts, 'cmd': 'history',
          for (final k in ['since', 'until', 'only'])
            k: (data[k] ?? '').toString().trim(),
        });
        if (p == null || !p.fits) {
          return _json(res, {'ok': false, 'error': 'malformed or too long'},
              status: HttpStatus.badRequest);
        }
        // The publisher signs (our own wire, no sig: yet) and airs on every
        // bearer -- BLE for the bench, LAN for an ESP32 on this network, and
        // the reticulum hub lane for an archiver across the internet (12.0).
        // `bearer` names one lane, to test it alone (a station heard on the
        // LAN is otherwise always asked on the LAN).
        final only = (data['bearer'] ?? '').toString().trim();
        final report = await XprsPublisher.instance.publishWire(p.encode(),
            onlyBearers: only.isEmpty ? null : {only});
        return _json(res, {
          'ok': report.values.any((v) => v == 'sent'),
          'bearers': report,
          'wire': p.encode(),
        });
      }
      // Fetch a station's archived messages from wherever they are (12.6,
      // XprsFetch): {"call":"X1BOA3"}. What the chat wapp triggers by
      // opening a conversation, drivable over adb for the bench.
      if (req.method == 'POST' && path == '/api/xprs/fetch') {
        final data = await _body(req);
        final call = (data['call'] ?? '').toString().trim().toUpperCase();
        if (call.isEmpty) {
          return _json(res, {'ok': false, 'error': 'need call'},
              status: HttpStatus.badRequest);
        }
        final opened = XprsFetch.instance.requestStation(call, reason: 'api');
        return _json(res, {'ok': true, 'opened': opened,
            ...XprsFetch.instance.json});
      }
      // Declare this station's favorite archivers (XPRS 13.12): persists the
      // hold list and airs the signed t:mailbox on every bearer now.
      if (req.method == 'POST' && path == '/api/xprs/mailbox') {
        final data = await _body(req);
        final hold = (data['hold'] ?? '').toString().trim();
        PreferencesService.instanceSync?.xprsMailboxHold = hold;
        final report = hold.isEmpty
            ? const <String, String>{}
            : await XprsPublisher.instance.publishMailboxDecl(hold);
        return _json(res, {'ok': report.isNotEmpty, 'hold': hold, ...report});
      }
      if (req.method == 'GET' && path == '/api/ble/status') {
        return _json(res, BleService.instance.gattStatus());
      }
      if (req.method == 'POST' && path == '/api/ble/gattsend') {
        // {"size":1024} — send a test blob point-to-point over GATT (auto-pairs).
        final data = await _body(req);
        final size = int.tryParse('${data['size'] ?? 1024}') ?? 1024;
        BleService.instance.gattSendTest(size);
        return _json(res, {'ok': true, 'size': size, ...BleService.instance.gattStatus()});
      }

      // --- headless wapp control (drive a wapp's wasm engine with no UI) ---
      // Runs the wapp as a background service, then injects flat
      // {"command":…} messages and pumps ticks — generic, works for any wapp.
      if (req.method == 'POST' && path == '/api/collections') {
        // One hal_collections request, as the Collections wapp sends it
        // ({"op":"create","req":"r1","name":"..","folder":"/.."}): a bench
        // drives the same host code without the wapp's screens.
        final r = halCollectionsRequest(await _body(req));
        return await _json(res, {'code': r.code, 'value': r.value});
      }
      if (req.method == 'POST' && path == '/api/wapp/start') {
        final name = (await _body(req))['wapp']?.toString() ?? '';
        final dir = await _wappDirFor(name);
        if (dir == null) {
          return _json(res, {'ok': false, 'error': 'unknown wapp'},
              status: HttpStatus.notFound);
        }
        await BackgroundWappManager.instance.start(dir);
        return _json(res,
            {'ok': BackgroundWappManager.instance.isRunning(name), 'wapp': name});
      }
      if (req.method == 'POST' && path == '/api/wapp/stop') {
        final name = (await _body(req))['wapp']?.toString() ?? '';
        await BackgroundWappManager.instance.stop(name);
        return _json(res, {'ok': true, 'wapp': name});
      }
      if (req.method == 'POST' && path == '/api/wapp/cmd') {
        // {"wapp":"circles","msg":{"command":"prompt","prompt_id":"newcircle",
        //  "prompt_input":"My Circle"}} — inject + pump, return the outbox.
        final data = await _body(req);
        final name = data['wapp']?.toString() ?? '';
        final msg = data['msg'];
        final flat = msg is String ? msg : jsonEncode(msg ?? {});
        final out = BackgroundWappManager.instance.injectCommand(name, flat);
        if (out == null) {
          return _json(res, {'ok': false, 'error': 'wapp not running'},
              status: HttpStatus.conflict);
        }
        return _json(res, {'ok': true, 'wapp': name, 'outbox': out});
      }
      if (req.method == 'POST' && path == '/api/wapp/tick') {
        // {"wapp":"circles","n":3} — force N engine ticks (drain RNS etc.).
        final data = await _body(req);
        final name = data['wapp']?.toString() ?? '';
        final n = int.tryParse('${data['n'] ?? 1}') ?? 1;
        final out = BackgroundWappManager.instance.pumpTicks(name, n);
        if (out == null) {
          return _json(res, {'ok': false, 'error': 'wapp not running'},
              status: HttpStatus.conflict);
        }
        return _json(res, {'ok': true, 'wapp': name, 'ticks': n, 'outbox': out});
      }

      return _json(res, {
        'error': 'Not found',
        'endpoints': [
          'GET /api/status',
          'GET /api/log?n=200',
          'GET /api/wapps',
          'POST /api/launch {"wapp":"<id>"}',
          'POST /api/wapp/start {"wapp":"<id>"}',
          'POST /api/wapp/stop {"wapp":"<id>"}',
          'POST /api/wapp/cmd {"wapp":"<id>","msg":{"command":"…",…}}',
          'POST /api/wapp/tick {"wapp":"<id>","n":1}',
          'GET  /api/hero',
          'POST /api/hero/publish {"wapp":"blog","items":[{"id":…,"title":…}]}',
          'GET /api/media/torrents',
          'GET /api/media/has?sha256=<hex|b64u>',
          'POST /api/media/fetch {"sha256":"<hex|b64u>","ext":"png","ih":"<40hex?>"}',
          'POST /api/media/seed {"token":"file:<sha256>.<ext>"}',
          'POST /api/media/publish {"token":"file:<sha256>.<ext>"}',
          'GET /api/i2p/status',
          'POST /api/i2p/start',
          'POST /api/i2p/put {"data":"<base64>","ext":"txt"}',
          'POST /api/i2p/fetch {"b32":"<addr>","sha256":"<hex|b64u>","ext":"txt"}',
          'POST /api/i2p/peer {"callsign":"X1...","b32":"<addr>"}',
          'POST /api/i2p/announce {"sha256":"<hex|b64u>"}',
          'POST /api/i2p/discover {"sha256":"<hex|b64u>","ext":"txt"}',
          'GET /api/rns/status',
          'POST /api/rns/start {"mode":"tcpserver|tcpclient|ble","host":"..","port":4242}',
          'POST /api/rns/announce {"text":"hello"}',
          'GET /api/rns/inbox',
          'GET /api/xprs/group?d=<X5group>',
          'POST /api/xprs/group/create {"nick":"lisboa-net"}',
          'POST /api/xprs/group/grant {"d":"X5..","calls":"X1A,X1B","role":"mod"}',
          'POST /api/xprs/group/revoke {"d":"X5..","calls":"X1A","until":"..."}',
          'POST /api/xprs/group/accept {"d":"X5..","r":"<grant id>"}',
          'POST /api/xprs/group/leave {"d":"X5.."}',
        ],
      }, status: HttpStatus.notFound);
    } catch (e) {
      LogService.instance.add('RemoteApi: handler error: $e');
      try {
        return _json(res, {'error': e.toString()},
            status: HttpStatus.internalServerError);
      } catch (_) {}
    }
  }

  /// Normalise a sha256 given as 64-hex or 43-char base64url to 32 raw bytes.
  Uint8List? _shaBytes(String s) {
    try {
      if (RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(s)) {
        final out = Uint8List(32);
        for (var i = 0; i < 32; i++) {
          out[i] = int.parse(s.substring(i * 2, i * 2 + 2), radix: 16);
        }
        return out;
      }
      if (s.length == 43) {
        final b = base64Url.decode('$s=');
        return b.length == 32 ? b : null;
      }
    } catch (_) {}
    return null;
  }

  /// Decode a hex string into bytes (null on odd length / bad chars).
  Uint8List? _hexBytes(String hex) {
    final s = hex.trim().toLowerCase();
    if (s.isEmpty || s.length.isOdd) return null;
    try {
      final out = Uint8List(s.length ~/ 2);
      for (var i = 0; i < out.length; i++) {
        out[i] = int.parse(s.substring(i * 2, i * 2 + 2), radix: 16);
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  /// Parse a JSON request body into a map (empty on no/invalid body).
  Future<Map<String, dynamic>> _body(HttpRequest req) async {
    final body = await utf8.decoder.bind(req).join();
    if (body.trim().isEmpty) return {};
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}
    return {};
  }

  /// The shared media archive, with TorrentService configured against it and the
  /// per-profile share dir (mirrors shared_media_fetch). Null when storage isn't
  /// ready (e.g. web / before a profile is active).
  MediaArchive? _mediaArchive() {
    final archive = CoreHost.mediaArchive();
    final prefs = PreferencesService.instanceSync;
    if (archive == null || prefs == null) return null;
    TorrentService.instance
        .configure(archive, wappsDataStorage(prefs).getAbsolutePath('share'));
    return archive;
  }

  Future<void> _json(HttpResponse res, Object data, {int status = 200}) async {
    res.statusCode = status;
    res.headers.contentType = ContentType.json;
    res.write(const JsonEncoder.withIndent('  ').convert(data));
    await res.close();
  }

  Map<String, dynamic>? _releaseJson(ReleaseInfo? r) => r == null
      ? null
      : {
          'version': r.version,
          'prerelease': r.isPrerelease,
          'assets': [
            for (final a in r.assets) {'name': a.name, 'url': a.url, 'sha256': a.sha256, 'size': a.size},
          ],
        };

  Future<Map<String, dynamic>> _status() async {
    final p = ProfileService.instance.activeProfile;
    final wapps = await _listWapps();
    // Street-mesh M2 diagnostics: node + custody store + bulk spool state.
    Map<String, dynamic> mesh;
    try {
      final counts = await MeshStore.instance.countsLater();
      // A turn for each part: together they held the thread that draws for
      // 137 ms at the start (TANK2, performance.md 8.69).
      final service = await _part(
          'mesh',
          () => jsonDecode(MeshService.instance.statusJson())
              as Map<String, dynamic>);
      final store = await _part('store', () => {
        'storeReady': MeshStore.instance.ready,
        'pendingMsgs': MeshStore.instance.ready
            ? MeshStore.instance.pendingCount()
            : null,
        'archived': counts.archived,
        'receivedAms': counts.receivedAms,
        'spoolReady': MeshBulkSpool.instance.ready,
        'spoolPending': MeshBulkSpool.instance.pendingCount(),
        'transfers': MeshBulkSpool.instance.transfersJson(),
      });
      final radio = await _part('radio', () => {
        'dialable': BleService.instance.meshDialable(),
        // Peers heard recently that CANNOT be dialled, and why. Empty while
        // beacons keep arriving from nobody dialable is the signature of a
        // phone whose legacy discovery scan is not hearing any connectable
        // advert — which is how two phones sat next to each other for hours
        // with `neighbors: 0`.
        'undialable': BleService.instance.meshUndialable(),
        // Who may be handed a 1:1 point to point instead of having it aired,
        // and why. `caps` is the peer's own MSP HELLO declaration; `direct` is
        // the decision that suppresses the broadcast. Exposed because the
        // previous version of this gate read a table that is always empty and
        // there was no way to SEE that from outside the app.
        'custody': BleService.instance.custodyStatus(),
      });
      final said = await _part('packets', () => {
        // Protocol wires refused at the one door into what a person reads.
        // Climbing means machinery is still being handed to the chat by some
        // caller — visible here instead of on somebody's screen.
        'inboxRefusedProtocol': RnsService.instance.inboxRefusedProtocol,
        // Closed groups (section 26): counts only. A status endpoint that
        // serialised every member of every group would be a page fetch to
        // count; /api/xprs/group answers for one group.
        'groups': XprsGroups.instance.statusJson(),
        // Private-message accounting (docs/XPRS.md section 9.2). `sealedAired`
        // and `sealedUnreadable` are the two halves of "did privacy work": one
        // counts what we sent sealed, the other what reached us sealed and
        // would not open. `refusedNoSeal` counts what we declined to send in
        // the clear after being asked for privacy — never silently downgraded.
        // §31.1's budget and the one retry ledger. `deferrals` is the
        // observable that says the budget is alive — a budget nobody can see is
        // indistinguishable from a station that has gone quiet.
        // The LAN bearer's own counters. It had them all along and nothing
        // read them: a phone off its WiFi looked exactly like a quiet LAN.
        'lan': XprsLan.instance.statusJson(),
        'airtime': XprsAirtime.instance.json,
        'retries': XprsRetryLedger.instance.json,
        'receipts': XprsReceiptCounters.json,
        // 13.2.2 and 13.2.1: what this station repeated, what it stood down
        // from, and what it refused. Without these a relay that never fires
        // and a relay that fires and is ignored look identical from outside.
        'digipeat': MeshService.instance.digipeater.json,
        // The other half of §13: what was carried to a medium it had NOT been
        // on, and what went to the operator's archivers. Without it a bridge
        // that never fires and one that fires look identical from outside.
        'bridge': XprsBridge.instance.json,
        // 12.8.1: held mail handed toward the gateways that report the
        // recipient, and the two reasons it stays put (we can deliver it
        // ourselves; nobody has reported them).
        'forwarder': XprsForwarder.instance.json,
        'fetch': XprsFetch.instance.json,
        // 12.1: how often this station told its archivers who it hears.
        'hearsReports': MeshService.instance.hearsReports,
      });
      final rest = await _part('delivery', () => {
        'courier': {
          'aired': MeshCourierCounters.aired,
          'ingested': MeshCourierCounters.ingested,
          'refusedNoSeal': MeshCourierCounters.refusedNoSeal,
          'sealedUnreadable': MeshCourierCounters.ingestSealedUnreadable,
          'ingestDropped': MeshCourierCounters.ingestDropped,
          // Answers, receipts and commands the courier refused to wrap into
          // a message (2026-09-15). Climbing is the fix working; `aired`
          // climbing with it would be the loop back.
          'notMail': MeshCourierCounters.notMail,
          // Opened, and reached nobody: no wapp was subscribed, or the door
          // refused it. Held and offered again when one subscribes
          // (`redelivered`). Before this they were counted as delivered and
          // acknowledged to the sender, which threw the words away.
          'undelivered': MeshCourierCounters.undelivered,
          'redelivered': MeshCourierCounters.redelivered,
        },
        // The wapp door itself: what it published and what never reached a
        // person, which is the difference between "delivered" and "shown".
        'delivery': {
          'published': WappDelivery.published,
          'noSubscriber': WappDelivery.noSubscriber,
          'refusedProtocol': WappDelivery.refusedProtocol,
          'refusedGroupAuthor': WappDelivery.refusedGroupAuthor,
          'partsHeld': WappDelivery.partsHeld,
          'partsJoined': WappDelivery.partsJoined,
        },
        'gatt': BleService.instance.gattStatus(),
        'scheduler': MeshTransferScheduler.instance.statusJson(),
        'neighborPending': {
          for (final n in MeshService.instance.table?.neighbors.values
                  .toList() ??
              <MeshNeighbor>[])
            n.callsign: [n.pendingMsgs, n.pendingBulk]
        },
      });
      mesh = {...service, ...store, ...radio, ...said, ...rest};
    } catch (e) {
      mesh = {'error': '$e'};
    }
    return _part('profile', () => {
      'app': 'xprs',
      'build': kXprsBuildTag,
      // Wedge forensics: the Dart VM service URI (with its auth token) is the
      // only way to pull live isolate stacks/heaps from a stuck app, and it is
      // useless if you can't find it — it scrolls out of the log ring within
      // minutes on a busy node, and out of logcat too. Pin it here so it is
      // always one request away.
      'vmService': LogService.instance.vmServiceUri,
      // Pictures (XPRS.md 6.3.2): ours as a token, and what the core did with
      // everybody else's. Counters only; nothing is logged per picture.
      'avatar': p?.avatar,
      'profiles': XprsProfiles.instance.status(),
      'mesh': mesh,
      'platform': platform.platformName(),
      'apiPort': _port,
      'profile': p?.nickname,
      // The name on the AIR (wireCallsign), which is what `mesh.callsign`
      // beside it reports and what a peer would see. The derived name is in
      // the profile and is not what this diagnostic is for.
      'callsign': p?.wireCallsign,
      'npub': p?.npub,
      // Diagnostic: does the active profile's stored npub actually correspond to
      // its nsec? A mismatch means anything peers encrypt to our advertised npub
      // is undecryptable by us (and our signatures won't verify).
      'keyOk': (() {
        try {
          if (p == null || p.nsec.isEmpty || p.npub.isEmpty) return false;
          // Worked out once per profile, not at every look.
          final pub = xprsProfilePubXonly();
          return pub != null &&
              NostrCrypto.encodeNpub(HEX.encode(pub)) == p.npub;
        } catch (_) {
          return false;
        }
      })(),
      'wappCount': wapps.length,
      'wapps': [for (final w in wapps) w['id']],
    });
  }

  /// One part of the status answer, in a turn of its own. One that is slow
  /// says so by name.
  Future<Map<String, dynamic>> _part(
      String name, Map<String, dynamic> Function() read) async {
    await Future<void>.delayed(Duration.zero);
    final at = Stopwatch()..start();
    final out = read();
    final ms = at.elapsedMilliseconds;
    if (ms >= 50) LogService.instance.add('perf: status $name took ${ms}ms');
    return out;
  }

  /// Resolve an installed wapp (by folder / id / name) to its package dir, or
  /// null if not installed. Used by the headless wapp-control endpoints.
  Future<String?> _wappDirFor(String key) async {
    if (key.isEmpty) return null;
    for (final w in await _listWapps()) {
      if (w['folder'] == key || w['id'] == key || w['name'] == key) {
        return w['dir'];
      }
    }
    return null;
  }

  Future<List<Map<String, String>>> _listWapps() async {
    final out = <Map<String, String>>[];
    final installed = installedAppsStorage();
    if (!await installed.directoryExists('')) return out;
    for (final e in await installed.listDirectory('')) {
      if (!e.isDirectory) continue;
      try {
        final pkg = wappPackageStorage(installed.getAbsolutePath(e.path));
        final m = await pkg.readJson('manifest.json');
        if (m == null) continue;
        out.add({
          'folder': e.name,
          'id': (m['id'] ?? '').toString(),
          'name': (m['name'] ?? e.name).toString(),
          'title': (m['title'] ?? m['name'] ?? e.name).toString(),
          'kind': (m['kind'] ?? 'app').toString(),
          // Which wapp is ACTUALLY installed, and whether the bundled-wapp
          // upgrade is allowed to replace it. Without these, "the app ships a
          // newer wapp but the device still runs the old one" is undiagnosable
          // from the outside — which is exactly where an hour went.
          'version': (m['version'] ?? '').toString(),
          'user_modified': (m['user_modified'] == true).toString(),
          'dir': pkg.basePath,
        });
      } catch (_) {}
    }
    return out;
  }

  /// Open a wapp by id / folder / name on the root navigator. Returns false
  /// when nothing matches or the navigator isn't available.
  Future<bool> _launch(String key) async {
    if (key.isEmpty) return false;
    final nav = _navigatorKey?.currentState;
    if (nav == null) {
      LogService.instance.add('RemoteApi: launch "$key" — no navigator');
      return false;
    }
    final wapps = await _listWapps();
    Map<String, String>? w;
    for (final x in wapps) {
      if (x['id'] == key || x['folder'] == key || x['name'] == key) {
        w = x;
        break;
      }
    }
    if (w == null) {
      LogService.instance.add('RemoteApi: launch "$key" — not found');
      return false;
    }
    final title = (w['title']?.isNotEmpty ?? false)
        ? w['title']!
        : (w['name']?.isNotEmpty ?? false)
            ? w['name']!
            : w['folder']!;
    LogService.instance.add('RemoteApi: launching ${w['id']}');
    await nav.push(MaterialPageRoute(
      builder: (_) => WappPage(wappDir: w!['dir']!, title: title),
    ));
    return true;
  }
}
