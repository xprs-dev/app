/*
 * rns_autostart — make the Reticulum node always-on.
 *
 * The node must run automatically with no manual step: folder sharing,
 * folder discovery by key, and file transfer all depend on it. This wires the
 * serve source + persistent store paths exactly like POST /api/rns/start and
 * then connects to a public Reticulum testnet TCP bootstrap as a client.
 *
 * It is idempotent (a no-op when the node is already up/starting) and honours
 * the rnsAutoStart preference so the user can opt out. The bootstrap host/port
 * are configurable (PreferencesService.rnsBootstrapHost/Port); the default is a
 * live public testnet hub.
 */
import 'dart:async';

import '../../profile/profile_service.dart';
import '../../profile/storage_paths.dart';
import '../../wapp/background_wapp_manager.dart';
import 'wapp_mailbox.dart';
import '../blossom_server.dart';
import '../files/media_file_source.dart';
import '../hero/followed_media_cache.dart';
import '../hero/hero_inbox.dart';
import '../log_service.dart';
import '../power_state.dart';
import '../preferences_service.dart';
import '../social/email_resolve_service.dart';
import '../../util/media_archive.dart';
import 'rns_service.dart';
import 'package:xprs_core/src/platform/os.dart' as platform;
import 'package:xprs_core/src/platform/core_host.dart';
import 'package:xprs_core/src/services/reticulum/hub_redial.dart';
import 'rns_session.dart';

// "No hub and no Bluetooth" is said once per refusal, not on every tick.
bool _noRadioLogged = false;

/// Start the Reticulum node if it isn't already running, connecting to the
/// configured public testnet bootstrap as a TCP client. Safe to call repeatedly.
bool _webRefusalLogged = false;

Future<void> ensureRnsAutostart() async {
  final rns = RnsService.instance;
  if (rns.isStarting) return;

  // Await the singleton: at boot time the sync accessor may still be null
  // (PreferencesService is fully initialized later in main()).
  final prefs = await PreferencesService.instance();
  if (!prefs.rnsAutoStart) return; // user opted out

  // On battery (PowerState.profile normal) the phone dials no public hub:
  // the node comes up on its local bearers and the archiver is reached on
  // request. The hub list is the station's (docs/performance.md 8.20).
  final station = PowerState.instance.profile.value == PowerProfile.station;
  final servers = station ? prefs.rnsBootstrapServers : const <String>[];

  final ws = wappsDataStorage(prefs);
  final arch = MediaArchive.forDirectory(ws.getAbsolutePath(''));
  // Serve our media archive over Reticulum ALWAYS, not only on first bring-up.
  // This assignment used to sit inside `if (!rns.isUp)`, so a node whose RNS
  // was already up when autostart ran left fileServeSource null (an empty
  // source) and answered every files-link with "provider does not have the
  // file" — even for blobs it held. The internet `cmd:file` lane then served
  // nothing (found on two phones on different networks: the fetch opened the
  // files link and the holder replied it had nothing). Idempotent, and a
  // composite source installed later by the DiskFolderManager is not clobbered.
  rns.fileServeSource ??= MediaFileSource(arch);

  // 1) Bring the node up via the FIRST reachable hub (this also builds the local
  //    services once). Skipped when already up — then we only top up the mesh.
  if (!rns.isUp) {
    // Serve the media we already hold (received files, imports; disk-folder
    // bytes are added later by the DiskFolderManager into the composite source).

    // Serve our hosted blobs over Blossom (GET /<sha256>). This used to start
    // only from inside hal_media_infohash — i.e. only on a device that had
    // *shared* something — so a device that merely followed people cached their
    // media and then served it to nobody. start() is idempotent.
    if (prefs.hostEnabled && !platform.isWeb) {
      unawaited(BlossomServer.instance.start(arch));
    }

    // The launcher hero: where wapps' published cards are kept across restarts,
    // and which followed-media URLs we have already fetched (or failed to).
    HeroInbox.instance.bind(ws.getAbsolutePath('hero_inbox.json'));
    FollowedMediaCache.instance.bind(ws.getAbsolutePath('hero_media.json'));

    // Persist the social relay/index DB + folder key-store / disk-folder
    // registry / subscriptions under the shared wapp-data root.
    rns.relayStorePath = ws.getAbsolutePath('social.zx');
    rns.callPeersPath = ws.getAbsolutePath('call_peers.json');
    rns.partialStoreDir = ws.getAbsolutePath('partials'); // resumable downloads
    rns.folderStorePath = ws.getAbsolutePath('folders.json');
    rns.diskFoldersPath = ws.getAbsolutePath('disk_folders.json');
    rns.subscriptionsPath = ws.getAbsolutePath('folder_subscriptions.json');
    // Where a downloaded file is materialised so the OS can open it (the bytes
    // themselves live content-addressed in the archive; a viewer needs a path).
    rns.folderExportDir = ws.getAbsolutePath('opened');
    rns.serveStatsPath = ws.getAbsolutePath('serve_stats.zx');
    // Datagrams that arrive for a wapp which isn't loaded. Opened before the
    // node starts, so the very first inbound datagram already has somewhere to
    // land, and wired to the wapp layer so mail can start the wapp it is for.
    WappMailbox.instance.open(ws.getAbsolutePath('mail'));
    rns.onWappWanted = _startWappForMail;
    rns.popularityPath = ws.getAbsolutePath('folder_popularity.zx');
    rns.identityPath = ws.getAbsolutePath('rns_identity.key');
    rns.blossomLoad(); // the user's media servers, not just the shipped ones
    rns.followsPath = ws.getAbsolutePath('host_follows.json');
    // Email→npub resolver (NIP-05 ladder) — injected here because the service
    // sits above RnsService (direct import would cycle). Serves both the WS
    // relay's mailto REQ trigger and hal_relay_resolve for '@' targets.
    rns.emailResolver = (email) => EmailResolveService.instance.resolve(email);
    rns.diskIndexPath = ws.getAbsolutePath('disk_index.zx');

    // Persistent observed-node cache: the core's own, beside its other
    // stores. It lived in the Mesh wapp's folder until 2026-11; the boot
    // migration (migrateReticulumToMesh) drops that copy. A cache, so it
    // refills from announces.
    rns.observedStorePath = ws.getAbsolutePath('observed.zx');

    // Announce our callsign so peers/repeaters can show a human name (plaintext
    // presence beacon, same as the manual start path).
    final cs = (ProfileService.instance.activeProfile?.wireCallsign ?? '').trim();
    final name = cs.isNotEmpty ? cs : 'xprs';

    // A page has no socket to reach a hub with and no radio to fall back to.
    // Say so once and leave the stores above wired; docs/web.md names the
    // WebSocket interface that would change this.
    if (platform.isWeb) {
      if (!_webRefusalLogged) {
        _webRefusalLogged = true;
        LogService.instance.add(
            'RNS autostart: Reticulum is not available on web (no TCP/UDP/BLE '
            'transport in a browser) -- see docs/web.md');
      }
      return;
    }

    for (final entry in servers) {
      final hp = _parseHostPort(entry);
      if (hp == null) continue;
      if (rns.isUp) break;
      LogService.instance.add('RNS autostart: trying ${hp.$1}:${hp.$2}');
      final ok = await rns.start(
        mode: 'tcpclient',
        host: hp.$1,
        port: hp.$2,
        announceName: name,
      );
      if (ok || rns.isUp) {
        // Keep the process alive while the node is up so it goes on sharing /
        // routing with the screen off or backgrounded (ref-counted holder, so
        // it coexists with the background-wapp service).
        await CoreHost.keepAlive.hold('mesh');
        break;
      }
    }
    if (!rns.isUp) {
      if (!station) {
        LogService.instance.add(
            'RNS autostart: normal profile (on battery) — Bluetooth and LAN only, no hubs');
      }
      // No hub reachable — that is not the same as no network. A phone with
      // nothing but Bluetooth is the case this whole stack exists for, and it
      // used to end here: no node meant no transport, so its BLE interface was
      // never built and it could not exchange a single packet with the device
      // sitting next to it. Come up as a local node over BLE instead, and let
      // the periodic tick attach hub uplinks if the internet ever returns.
      // Bluetooth refused: there is nothing local to come up on. Say it
      // once; the next tick tries the hubs again, and a grant brings the
      // node up over BLE on the tick after it.
      if (!CoreHost.radioAllowed()) {
        if (!_noRadioLogged) {
          _noRadioLogged = true;
          LogService.instance.add(
              'RNS autostart: no hub reachable and Bluetooth not granted — '
              'retrying the hubs on the next tick');
        }
        return;
      }
      _noRadioLogged = false;
      try {
        final ok = await rns.start(mode: 'ble5', announceName: name);
        if (ok || rns.isUp) {
          LogService.instance.add(
              'RNS autostart: no bootstrap reachable — up on Bluetooth only');
          await CoreHost.keepAlive.hold('mesh');
          return;
        }
      } catch (e) {
        // No BLE5 on this device (desktop, older phone): nothing to fall back
        // to, and the next tick retries the hubs anyway.
        LogService.instance.add('RNS autostart: Bluetooth-only start failed ($e)');
      }
      LogService.instance.add(
          'RNS autostart: no bootstrap reachable yet (local folders still work)');
      return;
    }
  }

  // 2) Mesh: connect to EVERY other configured hub we don't already hold an
  //    uplink to. Different community hubs don't reliably bridge announces to
  //    each other, so two devices that each reach a different subset would never
  //    meet on a single first-wins hub. Holding all reachable hubs at once means
  //    they share at least one. Idempotent — already-connected hubs are skipped,
  //    and dropped ones are re-added on the next tick. Best-effort per hub.
  for (final entry in servers) {
    final hp = _parseHostPort(entry);
    if (hp == null) continue;
    if (rns.connectedHubs.contains('${hp.$1}:${hp.$2}')) continue;
    await rns.connectUplink(hp.$1, hp.$2);
  }
  // The profile was read at the top and a hub start takes seconds; on a
  // phone whose charger was read meanwhile the hubs dialled above belong to
  // a station this is not. applyPowerProfile could not do it: the node was
  // not up when the profile flipped. A session's hub is left alone.
  if (PowerState.instance.profile.value == PowerProfile.normal &&
      !RnsSession.instance.active &&
      rns.connectedHubs.isNotEmpty) {
    rns.releaseHubs('normal profile (changed during start)');
  }
}

/// One hub, the first that answers, for a session (RnsSession) on a node
/// that is up on its local bearers and holds no hub. A node that is not up
/// at all (no BLE5 on this phone) is started on the hub instead.
Future<bool> connectAnyHub() async {
  final rns = RnsService.instance;
  final prefs = await PreferencesService.instance();
  if (!prefs.rnsAutoStart) return false;
  final servers = prefs.rnsBootstrapServers;
  if (!rns.isUp) await ensureRnsAutostart();
  for (final entry in servers) {
    final hp = _parseHostPort(entry);
    if (hp == null) continue;
    if (rns.isUp) {
      if (await rns.connectUplink(hp.$1, hp.$2)) return true;
    } else {
      final cs =
          (ProfileService.instance.activeProfile?.wireCallsign ?? '').trim();
      final ok = await rns.start(
        mode: 'tcpclient',
        host: hp.$1,
        port: hp.$2,
        announceName: cs.isNotEmpty ? cs : 'xprs',
      );
      if (ok || rns.isUp) {
        await CoreHost.keepAlive.hold('mesh');
        return true;
      }
    }
  }
  return false;
}

/// Parse "host:port" (port optional → 4242). Returns null for blank entries.
(String, int)? _parseHostPort(String entry) {
  final s = entry.trim();
  if (s.isEmpty) return null;
  final i = s.lastIndexOf(':');
  if (i <= 0 || i == s.length - 1) return (s, 4242);
  final host = s.substring(0, i).trim();
  final port = int.tryParse(s.substring(i + 1).trim()) ?? 4242;
  if (host.isEmpty) return null;
  return (host, port);
}

Timer? _retryTimer;
bool _profileWatch = false;

/// Re-announce under the callsign that is active NOW.
///
/// `announceName` is read once, at `rns.start(...)`, so the name a node
/// announces is whichever profile happened to be active when the node came up.
/// Switch profile afterwards and the node goes on announcing the old callsign
/// -- and since a peer can only address what it heard announced (12.12.2), the
/// station becomes unreachable under the name every other layer now uses,
/// with nothing anywhere reporting a fault. A phone here carries two profiles,
/// so this is a switch away at any time.
void _watchProfileForAnnounce() {
  if (_profileWatch) return;
  _profileWatch = true;
  void reAnnounce(String why) {
    final cs = (ProfileService.instance.activeProfile?.wireCallsign ?? '').trim();
    if (cs.isEmpty || !RnsService.instance.isUp) return;
    LogService.instance.add('RNS autostart: $why is now $cs, re-announcing');
    unawaited(RnsService.instance.announce(cs));
  }

  ProfileService.instance.activeProfileNotifier
      .addListener(() => reAnnounce('profile'));
  // A profile SWITCH changes the id and fires the notifier above. Setting a
  // licensed callsign does NOT change the id (it is the folder on disk), so it
  // fires nothing there: the station went on announcing the name it came up
  // with while every other layer had moved on, which is 12.12.2's
  // unreachable-under-the-new-name failure with nothing reporting a fault.
  ProfileService.instance.wireCallsignNotifier
      .addListener(() => reAnnounce('callsign'));
}

/// Kick off the always-on node in the background and keep retrying until it is
/// up. Returns immediately so it never blocks boot on the bootstrap TCP connect
/// (which can take seconds or fail when offline). Idempotent.
void startRnsAutostart() {
  final prefs = PreferencesService.instanceSync;
  if (prefs != null && !prefs.rnsAutoStart) return;
  _watchProfileForAnnounce();
  // Reconnect immediately when the hub uplink drops (socket closed or the
  // device's network changed and the watchdog noticed the silence) instead of
  // waiting for the next periodic tick. RnsService has already torn the dead
  // uplink down and set isUp=false, so ensureRnsAutostart re-dials the hub list
  // from the current network. Idempotent via the _attempting guard.
  RnsService.instance.onLinkDown = () {
    final p = PreferencesService.instanceSync;
    if (p != null && !p.rnsAutoStart) return;
    LogService.instance.add('RNS autostart: uplink dropped — reconnecting now');
    unawaited(_attempt());
  };
  // And again in some seconds: a hub that restarts is not listening yet.
  _redial ??= HubRedial(
    attempt: _attempt,
    connected: () => RnsService.instance.connectedHubs,
    wanted: () =>
        (PreferencesService.instanceSync?.rnsAutoStart ?? true) &&
        PowerState.instance.profile.value == PowerProfile.station,
  );
  _redialSub ??= RnsService.instance.uplinkDowns.listen(_redial!.lost);
  // The charger decides the profile; the profile decides the hubs. Station:
  // connect them now (the attempt tops up the mesh on a node that is up).
  // Normal: release them, keep the local bearers.
  PowerState.instance.profile.addListener(() {
    final p = PowerState.instance.profile.value;
    if (p == PowerProfile.station) {
      RnsService.instance.applyPowerProfile(p);
      unawaited(_attempt());
    } else {
      RnsService.instance.applyPowerProfile(p);
    }
  });
  // Defer the first attempt so the UI paints first. Node startup does real
  // synchronous work on this isolate (identity, store open, indexing owned
  // disk folders); running it during boot froze the splash for a long time on
  // devices with shared folders. A few seconds' delay lets the launcher render
  // before any of that begins; the node still comes up on its own shortly after.
  Timer(const Duration(seconds: 4), () {
    final p = PreferencesService.instanceSync;
    if (p != null && !p.rnsAutoStart) return;
    unawaited(_attempt());
  });
  // Periodic tick: brings the node up if it's down, AND tops up the hub mesh
  // (re-adds any uplink that dropped, or hubs that were unreachable earlier).
  // ensureRnsAutostart is idempotent, so this is safe to run while up.
  //
  // The cadence is adaptive. This ran every 30 s for the life of the process —
  // 2,880 wakeups a day, almost all of them on a node that was already up and
  // had nothing to do. onLinkDown above is the real recovery path (instant,
  // event-driven); this is the net underneath it, so once the node is healthy
  // it settles to five minutes and only tightens again when something is
  // actually wrong.
  _armRetry(const Duration(seconds: 30));
}

Duration _retryEvery = const Duration(seconds: 30);

void _armRetry(Duration every) {
  if (_retryTimer != null && _retryEvery == every) return;
  _retryTimer?.cancel();
  _retryEvery = every;
  _retryTimer = Timer.periodic(every, (_) {
    final p = PreferencesService.instanceSync;
    if (p != null && !p.rnsAutoStart) return;
    if (RnsService.instance.isStarting) return;
    unawaited(_attempt());
    // Healthy: back off to the slow net. Not up: keep looking often — this is
    // the case the timer exists for.
    _armRetry(RnsService.instance.isUp
        ? const Duration(minutes: 5)
        : const Duration(seconds: 30));
  });
}

HubRedial? _redial;
StreamSubscription<String>? _redialSub;

bool _attempting = false;

Future<void> _attempt() async {
  // The attempt loops over several hubs (each up to ~18s); guard against a
  // retry-timer tick starting a second loop while one is already running.
  if (_attempting) return;
  _attempting = true;
  try {
    await ensureRnsAutostart();
    // Mail that outlived the last run: whoever it is for gets started now,
    // rather than waiting for the user to open that wapp by chance.
    await startWappsWithPendingMail();
  } catch (e) {
    LogService.instance.add('RNS autostart: $e');
  } finally {
    _attempting = false;
  }
}

/// Start the wapp a stored datagram belongs to.
///
/// Other wapps ride Reticulum too, and starting every one of them at launch to
/// be ready for a message that may never come is exactly the waste this avoids:
/// a wapp is loaded when something actually arrives for it. The tag IS the
/// wapp's folder name (see WappEngine.setAppId), so it resolves straight to an
/// installed directory — and one that is not installed is simply left in the
/// mailbox rather than pretended away.
void _startWappForMail(String tag) {
  unawaited(() async {
    try {
      if (BackgroundWappManager.instance.isRunning(tag)) return;
      final installed = installedAppsStorage();
      if (!await installed.directoryExists(tag)) {
        LogService.instance.add(
            'RNS/wapp: mail for "$tag", which is not installed — held');
        return;
      }
      LogService.instance.add('RNS/wapp: starting "$tag" for stored mail');
      await BackgroundWappManager.instance.start(installed.getAbsolutePath(tag));
    } catch (e) {
      LogService.instance.add('RNS/wapp: could not start "$tag": $e');
    }
  }());
}

/// Wapps holding mail from a previous run — started once the node is up, so a
/// message that arrived while the phone was off is not waiting for the user to
/// happen to open that wapp.
Future<void> startWappsWithPendingMail() async {
  for (final tag in WappMailbox.instance.pendingTags()) {
    _startWappForMail(tag);
  }
}
