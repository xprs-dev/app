/*
 * Background wapp service manager.
 *
 * Runs a wapp's wasm engine headlessly — calling module_tick on the manifest
 * interval with no UI page attached — so a wapp the user marked "autostart"
 * keeps doing work (e.g. APRS staying on BLE/APRS-IS to receive + relay
 * messages) after its page is closed and from app boot.
 *
 * Each background wapp runs through the shared [BackgroundService] template, so
 * it shows up in the TaskMonitor (the "tasks" wapp) with a priority, is
 * CPU-measured per tick, and is auto-paused by the governor if it ever runs
 * away — it can't starve the UI or other wapps.
 *
 * Only ONE engine per wapp runs at a time. When a wapp's UI page opens it
 * calls [suspend] (the page takes over its own engine); when the page closes
 * it calls [resume] (we restart the background engine if autostart is on).
 *
 * On Android, true always-on (screen off / app backgrounded) additionally
 * needs the native foreground service — see AndroidForegroundService, started
 * from [_onRunningChanged] whenever at least one background wapp is live.
 */

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/monitored_task.dart';
import '../profile/storage_paths.dart';
import '../profile/profile_service.dart';
import '../services/background_service.dart';
import '../services/event_bus.dart';
import 'i18n_context.dart';
import 'geoui/geo_chat_archive.dart';
import 'geoui/activity_archive.dart';
import 'geoui/conversation_db.dart';
import 'geoui/conversation_store.dart';
import 'shared_media_fetch.dart';
import '../services/log_service.dart';
import '../services/mesh/mesh_service.dart';
import '../services/notification_service.dart';
import '../services/wapp_unread_service.dart';
import '../services/hero/hero_inbox.dart';
import '../services/preferences_service.dart';
import 'android_foreground_service.dart';
import 'functionality_broker.dart';
import 'hal_permissions.dart';
import 'wapp_engine.dart';
import 'wapp_notes.dart';

class BackgroundWappManager {
  BackgroundWappManager._();
  static final BackgroundWappManager instance = BackgroundWappManager._();

  // Keyed by wapp folder name (the same id WappPage uses for KV + task ids).
  final Map<String, _WappBackgroundService> _running = {};

  /// Reloads the running engines' translations when the language changes.
  EventSubscription<LocaleChangedEvent>? _localeSub;

  /// A wapp installed or updated: its manifest may declare background.
  EventSubscription<WappInstalledEvent>? _installedSub;

  /// Read every installed wapp's `"background"` declaration into
  /// [PreferencesService.declaredBackground] (wappRunsInBackground). One small
  /// file per installed wapp, at boot and when one is installed; the default
  /// of "Run in background" is the wapp's to declare, never a name here.
  Future<void> refreshDeclared([PreferencesService? prefs]) async {
    final p = prefs ?? await PreferencesService.instance();
    final installed = installedAppsStorage();
    if (!await installed.directoryExists('')) return;
    final found = <String>{};
    for (final entry in await installed.listDirectory('')) {
      if (!entry.isDirectory) continue;
      final pkg = wappPackageStorage(installed.getAbsolutePath(entry.path));
      if (wappRunsInBackground(await pkg.readString('manifest.json'))) {
        found.add(entry.name);
      }
    }
    p.declaredBackground
      ..clear()
      ..addAll(found);
  }

  static Future<void> _loadI18n(
      WappEngine engine, String wappDir, PreferencesService prefs) async {
    try {
      engine.setI18n(await I18nContext.loadFromPackage(
        wappPackageStorage(wappDir),
        locale: prefs.activeLocale(),
        languageOnly: prefs.activeLanguageCode(),
      ));
    } catch (_) {
      // No table: the wapp's English literals, as before.
    }
  }

  bool isRunning(String wappName) => _running.containsKey(wappName);
  List<String> get runningNames => _running.keys.toList(growable: false);

  // Foreground pages that must keep ticking in the background WITHOUT handing
  // off to a fresh headless engine — e.g. the Player while music/radio plays,
  // where the live engine holds the decoder + playback position that a new
  // engine couldn't reproduce. The native heartbeat drives these too.
  final Map<String, void Function()> _pageTicks = {};

  /// Keep [wappName]'s own (page) engine alive in the background by ticking
  /// [tick] from the native heartbeat, and hold the foreground service.
  void keepPageAlive(String wappName, void Function() tick) {
    _pageTicks[wappName] = tick;
    AndroidForegroundService.instance.hold('player');
  }

  /// Stop keeping [wappName]'s page engine alive.
  void releasePage(String wappName) {
    if (_pageTicks.remove(wappName) != null && _pageTicks.isEmpty) {
      AndroidForegroundService.instance.release('player');
    }
  }

  /// Folder name from a package dir (mirrors WappPage._deriveWappName).
  static String folderName(String wappDir) {
    var last = wappDir.replaceAll('\\', '/').split('/').last;
    if (last.toLowerCase().endsWith('.wapp')) {
      last = last.substring(0, last.length - 5);
    }
    return last;
  }

  /// Start a wapp as a background service. No-op if already running.
  final Set<String> _startingNames = {};

  /// Wapps whose page is currently on screen — no headless engine for these.
  final Set<String> _claimed = {};

  /// Claim a wapp for a foreground page, stopping any headless engine first.
  Future<void> claim(String wappDir) async {
    final name = folderName(wappDir);
    _claimed.add(name);
    await stop(name);
  }

  /// Hand a wapp back to the headless side.
  void release(String wappDir) => _claimed.remove(folderName(wappDir));

  Future<void> start(String wappDir) async {
    final name = folderName(wappDir);
    // The load below awaits (wasm read + compile) — without the in-flight
    // guard two concurrent callers (boot autostart + a page-close resume)
    // both pass the containsKey check and TWO engines end up running: BLE
    // frames then queue into the orphan engine and never reach the one being
    // ticked, so background messages silently vanish.
    // A page owns its wapp while it is on screen: two engines writing the same
    // conversation store interleave fine at the store level (zx locks the file),
    // but they hold
    // independent in-memory stores whose unread counts and open-thread state
    // then disagree. The page claims on open and releases on close/pause.
    if (_claimed.contains(name)) return;
    if (_running.containsKey(name) || !_startingNames.add(name)) return;
    WappEngine? made;
    try {
      final pkg = wappPackageStorage(wappDir);
      final wasm = await pkg.readBytes('app.wasm');
      if (wasm == null) {
        debugPrint('BackgroundWapp: $name has no app.wasm');
        return;
      }
      final prefs = await PreferencesService.instance();
      final engine = made = WappEngine(headless: true);
      engine.setStorage(wappDataStorageFor(prefs, name));
      // Identify the wapp BEFORE load so hal_rns_* has a channel tag — without
      // this a headless engine can neither send nor receive Reticulum datagrams
      // (the page engine sets this in WappPage; the background path must too).
      engine.setAppId(name);
      // Grant BEFORE load: imports are bound during instantiation, so a
      // permission read afterwards would be a permission that did nothing.
      final manifestJson = await pkg.readString('manifest.json');
      engine.grantedPermissions = declaredPermissions(manifestJson);
      if (wappRunsInBackground(manifestJson)) {
        prefs.declaredBackground.add(name);
      } else {
        prefs.declaredBackground.remove(name);
      }
      await engine.load(wasm, background: true);
      // The words a headless wapp composes (a notification, a note in a
      // room) in the person's language, as its page does (WappPage.
      // _reloadI18n). Without a table every hal_i18n_get missed and the C
      // fell back to its English literal: a notification raised while the
      // app was closed was always English (seen with Chat's join requests,
      // 2026-11-23).
      await _loadI18n(engine, wappDir, prefs);
      _localeSub ??= EventBus().on<LocaleChangedEvent>((_) async {
        for (final r in _running.values.toList()) {
          await _loadI18n(r.engine, r.wappDir, r.prefs);
        }
      });
      final svc = _WappBackgroundService(name, wappDir, engine, prefs,
          wappOwnedConversations: wappOwnsConversations(manifestJson));
      _running[name] = svc;
      await svc
          .start(); // registers the monitor task, runs init, starts ticking
      debugPrint(
        'BackgroundWapp: started $name (tick ${svc.interval.inMilliseconds}ms)',
      );
      _onRunningChanged();
    } catch (e) {
      debugPrint('BackgroundWapp: failed to start $name: $e');
      _running.remove(name);
      // An engine that never ran still holds its registrations (and, if it
      // got that far, an instance): every failed start used to keep one.
      made?.dispose();
    } finally {
      _startingNames.remove(name);
    }
  }

  /// Stop and dispose a background wapp (releases its BLE scan ref, sockets…).
  ///
  /// Awaitable because svc.stop() runs the service's onStop, which flushes
  /// its debounced conversation saves — a page opening the same wapp must
  /// wait for that flush before reading messages/*.json, or it reads a stale
  /// store and then overwrites the flushed one (losing messages that arrived
  /// headlessly). Callers that don't read those files may fire-and-forget.
  Future<void> stop(String wappName) async {
    final svc = _running.remove(wappName);
    if (svc == null) return;
    debugPrint('BackgroundWapp: stopping $wappName');
    _onRunningChanged();
    try {
      await svc.stop();
    } catch (e) {
      debugPrint('BackgroundWapp: stop $wappName failed: $e');
    }
  }

  /// Mark every conversation of [wappName] read — the user's way out of a
  /// badge whose conversation nothing on screen can show.
  ///
  /// Uses the live stores when the wapp is running (so the in-memory copy and
  /// the file agree); otherwise opens its conversation database directly,
  /// because a badge for a wapp that is not running is exactly the case that
  /// needs the escape hatch.
  Future<void> markAllRead(String wappName) async {
    final svc = _running[wappName];
    if (svc != null) {
      svc.markAllRead();
    } else {
      final prefs = PreferencesService.instanceSync;
      if (prefs != null) {
        try {
          final db = ConversationDb.open(wappDataStorageFor(prefs, wappName)
              .getAbsolutePath('conversations.zx'));
          try {
            for (final field in db.fields()) {
              final store = ConversationStore()
                ..db = null
                ..dbField = field
                ..loaded = false;
              db.loadInto(field, store);
              store
                ..db = db
                ..loaded = true;
              store.markAllRead();
            }
          } finally {
            db.close();
          }
        } catch (e) {
          LogService.instance
              .add('wapp $wappName: could not mark all read ($e)');
        }
      }
    }
    WappUnreadService.instance.clearAll(wappName);
  }

  /// Inject a flat `{"command":…}` JSON into a running background wapp engine,
  /// pump it once, and process the resulting outbox (notifications etc.).
  /// Returns the engine's outbox for observation, or null if not running.
  /// Used by the remote-control API to drive a headless wapp deterministically.
  List<String>? injectCommand(String wappName, String flatCommandJson) =>
      _running[wappName]?.inject(flatCommandJson);

  /// Force [n] ticks on a running background wapp (advance RNS draining +
  /// periodic logic on demand). Returns the merged outbox, or null if not
  /// running.
  List<String>? pumpTicks(String wappName, [int n = 1]) {
    final svc = _running[wappName];
    if (svc == null) return null;
    final out = <String>[];
    for (var k = 0; k < n; k++) {
      out.addAll(svc.pumpOnce());
    }
    return out;
  }

  /// A UI page for [wappName] is opening — drop the background engine so the
  /// page owns the only engine (avoids double BLE scan / double processing).
  /// Await it before reading the wapp's persisted conversations (see [stop]).
  Future<void> suspend(String wappName) => stop(wappName);

  /// A UI page for the wapp at [wappDir] closed — bring the background engine
  /// back if the user enabled autostart for it.
  Future<void> resume(String wappDir) async {
    final prefs = await PreferencesService.instance();
    if (prefs.getWappAutostart(folderName(wappDir))) await start(wappDir);
  }

  /// Start every installed wapp the user marked autostart. Called at boot.
  Future<void> startAutostart() async {
    // Another profile is another set of wapps, each with its own store: the
    // engines of the one before must not stay on. They did, and every message
    // that arrived after a switch was filed in the previous profile's Chat
    // (TANK2, 2026-12-15: a new profile's Telegram rooms went to the old one).
    if (!_followsProfile) {
      _followsProfile = true;
      ProfileService.instance.activeProfileNotifier
          .addListener(() => _switching = _switching.then((_) => _restart()));
    }
    await _startInstalled();
  }

  bool _followsProfile = false;
  Future<void> _switching = Future<void>.value();

  /// The active profile changed: stop what ran for the last one, start what
  /// the new one runs. In order, one switch after the other.
  Future<void> _restart() async {
    try {
      for (final name in _running.keys.toList()) {
        await stop(name);
      }
      await _startInstalled();
    } catch (e) {
      debugPrint('BackgroundWapp: restart after a profile switch failed: $e');
    }
  }

  Future<void> _startInstalled() async {
    final prefs = await PreferencesService.instance();
    await refreshDeclared(prefs);
    // A wapp installed later that declares background starts then, not at
    // the next boot.
    _installedSub ??= EventBus().on<WappInstalledEvent>(
        (e) => _switching = _switching.then((_) => _installed(e.wappId)));
    await syncBootAutostart(prefs);
    final installed = installedAppsStorage();
    if (!await installed.directoryExists('')) return;
    for (final entry in await installed.listDirectory('')) {
      if (!entry.isDirectory) continue;
      if (!prefs.getWappAutostart(entry.name)) continue;
      await start(installed.getAbsolutePath(entry.path));
    }
  }

  /// A wapp was installed, updated or removed. An engine already running it
  /// still runs the code it was started with (an updated Chat kept the old
  /// one until the app restarted), so it is stopped and, unless the wapp is
  /// gone, started again from the new files. What arrives in between waits
  /// at the courier for the next subscriber.
  Future<void> _installed(String wappId) async {
    try {
      final prefs = await PreferencesService.instance();
      if (_running.containsKey(wappId)) await stop(wappId);
      await refreshDeclared(prefs);
      await syncBootAutostart(prefs);
      final installed = installedAppsStorage();
      for (final name in prefs.declaredBackground) {
        if (_running.containsKey(name) || !prefs.getWappAutostart(name)) continue;
        await start(installed.getAbsolutePath(name));
      }
    } catch (e) {
      debugPrint('BackgroundWapp: restart after installing $wappId failed: $e');
    }
  }

  /// Keep the BootReceiver's autoStartOnBoot flag in sync with whether the user
  /// has any autostart wapp configured. Written via shared_preferences (same
  /// store the native receiver reads). Call after toggling autostart.
  Future<void> syncBootAutostart([PreferencesService? prefs]) async {
    final p = prefs ?? await PreferencesService.instance();
    await p.setAutoStartOnBoot(p.autostartWappIds().isNotEmpty);
  }

  void _onRunningChanged() {
    // Android: keep the process alive + ticking with the screen off via a
    // native foreground service while any background wapp is live.
    if (_running.isEmpty) {
      AndroidForegroundService.instance.stop();
    } else {
      AndroidForegroundService.instance.start(_running.keys.toList());
    }
  }

  /// Native foreground-service heartbeat (Android): ticks every live engine.
  /// Dart Timers are throttled with the screen off, so the native service
  /// drives this on its own cadence.
  void tickAllFromNative() {
    for (final MapEntry(key: name, value: svc) in _running.entries) {
      // Each in a turn of its own (performance.md 8.61): one heartbeat ticked
      // five wapps in one go, 115 ms.
      Timer.run(() {
        if (identical(_running[name], svc)) unawaited(svc.tickNow());
      });
    }
    // Also drive any foreground pages kept alive for background playback.
    for (final tick in _pageTicks.values) {
      try {
        tick();
      } catch (_) {}
    }
  }
}

/// One background wapp engine, run through the shared [BackgroundService]
/// template (TaskMonitor visibility + priority + per-tick CPU + governor).
/// Runs on the main isolate because the wapp HAL touches the shared BLE
/// service (a main-isolate plugin); the governor auto-pauses a runaway tick.
class _WappBackgroundService extends BackgroundService {
  _WappBackgroundService(String name, this.wappDir, this.engine, this.prefs,
      {this.wappOwnedConversations = false})
    : super(
        id: 'wapp.bg.$name',
        name: name,
        serviceName: 'wapps',
        priority: TaskPriority.normal,
        interval: Duration(milliseconds: engine.tickIntervalMs),
        description: 'Background wapp: $name',
      );

  final String wappDir;
  final WappEngine engine;
  final PreferencesService prefs;

  /// Manifest `"conversations": "wapp"`: the wapp persists its own history
  /// and the stores below are a render cache nobody reads while headless.
  final bool wappOwnedConversations;

  /// Geo-chat archive for this wapp (shared with the foreground page via the
  /// data dir), so Live messages are persisted even while running headless.
  late final GeoChatArchive _geoArchive = GeoChatArchive.forStorage(
    wappDataStorageFor(prefs, name),
  );

  /// The feed archive, the SAME one the page reads (ActivityArchive.feedOf),
  /// so posts and reactions received while running headless show up when the
  /// feed is opened. Opened in [onStart], before the first frame.
  ActivityArchive? _feedArchive;

  // Conversation history shared with the foreground page through the SAME
  // `conversations.zx`. Without this, a 1:1 received while running
  // headless fires its notification but never lands in the store the page
  // renders — the message "arrives" yet the conversation stays empty. The zx
  // store's own file lock makes the two engines safe to interleave; the ownership claim
  // in [BackgroundWappManager.start] keeps them from both running anyway.
  final Map<String, ConversationStore> _convStores = {};
  ConversationDb? _convDb;

  ConversationStore _convStore(String field) =>
      _convStores.putIfAbsent(field, () {
        final store = ConversationStore()
          ..dbField = field
          ..owner = name
          ..wappOwned = wappOwnedConversations;
        final db = _convDb;
        if (db != null) {
          store.db = db;
          store.loaded = true;
        }
        return store;
      });

  Future<void> _loadConversations() async {
    if (wappOwnedConversations) return;
    final data = wappDataStorageFor(prefs, name);
    try {
      _convDb = ConversationDb.open(
          data.getAbsolutePath('conversations.zx'));
    } catch (e) {
      // Locked/corrupt: run memory-only rather than overwrite real history.
      LogService.instance.add(
          'bg wapp $name: conversation history unavailable ($e)');
      return;
    }
    for (final field in _convDb!.fields()) {
      final store = _convStores.putIfAbsent(field, () => ConversationStore());
      store
        ..db = null
        ..dbField = field
        ..loaded = false;
      try {
        _convDb!.loadInto(field, store);
      } catch (e) {
        LogService.instance
            .add('bg wapp $name: could not read convo field "$field" ($e)');
        continue;
      }
      store
        ..db = _convDb
        ..loaded = true;
    }
    // Publish what the disk already holds. Nothing else re-states an unread
    // count after a restart, so the tile read zero until the wapp happened to
    // say something -- while conversations.zx held the real number.
    _syncBadge();
  }

  /// Zero the unread of every conversation this wapp holds.
  void markAllRead() {
    var changed = false;
    for (final s in _convStores.values) {
      if (s.markAllRead()) changed = true;
    }
    if (changed) _syncBadge();
  }

  /// Whether any of this wapp's conversation stores objects to notifying
  /// about [convo]. A wapp with no stores has nothing to object with.
  bool _mayNotifyFor(String? convo, {bool personal = false}) {
    if (convo == null || convo.isEmpty) return true;
    for (final s in _convStores.values) {
      if (!s.mayNotifyFor(convo, personal: personal)) return false;
    }
    return true;
  }

  /// The tile badge for this wapp: the unread its conversation stores hold.
  ///
  /// One authority. A fold over a handful of conversations, and setCount
  /// early-returns when the value is unchanged, so a backlog replay does not
  /// churn the notifier (docs/performance.md 4.2).
  void _syncBadge() {
    if (_convStores.isEmpty) return;
    var total = 0;
    for (final s in _convStores.values) {
      total += s.totalUnread;
    }
    WappUnreadService.instance.setCount(name, total);
  }

  @override
  Future<void> onStart() async {
    await _loadConversations(); // before the first frame can arrive
    _feedArchive = await ActivityArchive.feedOf(wappDataStorageFor(prefs, name));
    // Drain when the wapp WRITES, not only when we poke it.
    //
    // The event broker calls `engine.handleEvent()` directly, so a wapp woken
    // by `xprs.status` (or any other core event) produces its outbox outside
    // any tick. A page sets this same hook and drains within the frame; a
    // headless engine had nothing, so whatever it emitted waited for the next
    // tick — and an event-driven wapp declares no tick at all
    // (`module_tick_interval_ms() == 0`, which is the shape CoreState was
    // built for). Social's reply notification was written into an outbox
    // nobody would ever read.
    engine.onOutbox = () {
      if (_drainScheduled) return;
      _drainScheduled = true;
      scheduleMicrotask(() {
        _drainScheduled = false;
        _drain();
      });
    };
    // A turn of its own: a page that closes starts its wapp again here while
    // the next page opens, and the two together held the thread that draws for
    // 103 ms (TANK2, docs/performance.md 8.69).
    // What it asks for as it starts is read ahead on a thread of the archive.
    await MeshService.instance.readAhead;
    await Future<void>.delayed(Duration.zero);
    if (_ended) return;
    engine.init();
    _drain(); // handle the init outbox (e.g. APRS host.run_command:connect)
  }

  /// Stopped, its engine closed: possibly before it had its first turn.
  bool _ended = false;

  /// One drain per microtask: a burst of messages from one event is one pass,
  /// and a drain scheduled from inside a drain is not re-entrant.
  bool _drainScheduled = false;

  @override
  Future<void> onTick() async {
    engine.tick();
    _drain();
  }

  @override
  Future<void> onStop() async {
    _ended = true;
    // Nothing to flush: every conversation mutation was committed as it
    // happened, so the page engine about to open the same database already
    // sees the last message that arrived here.
    _convDb?.close();
    _convDb = null;
    try {
      engine.dispose();
    } catch (_) {}
  }

  /// Inject a flat command, pump the engine once, capture the outbox for the
  /// caller, then run the normal headless drain (so notifications still fire).
  List<String> inject(String flatCommandJson) {
    engine.sendMessage(flatCommandJson);
    engine.handleEvent();
    final out = engine.outbox.toList();
    _drain();
    return out;
  }

  /// Run one engine tick, capture the outbox, then drain normally.
  List<String> pumpOnce() {
    engine.tick();
    final out = engine.outbox.toList();
    _drain();
    return out;
  }

  /// Process the engine outbox the way the headless context cares about:
  /// re-run self-issued commands (with the user's saved settings), surface
  /// notifications, and ignore all UI-only messages.
  void _drain() {
    // Surface the wapp's own hal_log lines in the app log (/api/log): headless
    // wapps otherwise log into an engine buffer nobody reads, which made every
    // background delivery bug a blind hunt.
    if (engine.logs.isNotEmpty) {
      for (final l in engine.logs) {
        LogService.instance.add('[$name] ${l.message}');
      }
      engine.logs.clear();
    }
    for (final raw in engine.drainOutbox()) {
      Map<String, dynamic> data;
      try {
        data = jsonDecode(raw) as Map<String, dynamic>;
      } catch (_) {
        continue;
      }
      final type = data['type'] as String? ?? '';
      if (type == 'widget.request') {
        // A background wapp asks another wapp for something it provides,
        // as a page does (FunctionalityBroker); the answer comes back to
        // this engine's inbox.
        unawaited(
          FunctionalityBroker.instance.handleRequest(
            callerEngineId: engine.engineId,
            callerWapp: name,
            functionalityId: data['widget'] as String? ?? '',
            reqId: data['req_id'] as String? ?? '',
            args: (data['args'] as Map<String, dynamic>?) ?? const {},
          ),
        );
      } else if (type == 'host.run_command') {
        final cmd = data['command'] as String?;
        if (cmd != null && cmd.isNotEmpty) {
          engine.sendMessage(
            jsonEncode({'command': cmd, 'fields': _savedFields()}),
          );
          engine.handleEvent();
        }
      } else if (type == 'ui.chat.append') {
        // No UI in the background, but still archive geo-tagged Live messages
        // so an always-on station keeps its history as messages happen.
        final msg = data['message'];
        final field = data['field'] as String? ?? 'messages';
        if (field == 'geochat') {
          if (msg is Map) _geoArchive.add(msg);
        } else if (field == 'activity') {
          // One archive, whoever the post is from: the Following tab is a
          // filter over it, and a row filed anywhere else is a row the feed
          // and the thread view cannot see. (It also opened a fresh store
          // handle per message.)
          if (msg is Map) _feedArchive?.add(msg);
        }
        // Auto-fetch shared media even with no UI: an incoming message carrying
        // a file: token + ih:/pa: hints joins the swarm so the bytes land in the
        // archive regardless of which screen (if any) is foreground. Not for
        // posts: their pictures are fetched when somebody taps them, as on
        // the page.
        if (msg is Map && field != 'activity') {
          final mtext = msg['text']?.toString() ?? '';
          final mdir = msg['dir']?.toString() ?? 'in';
          maybeFetchSharedMedia(mtext, mdir, from: msg['from']?.toString());
          // Outgoing shares: publish the bytes to public Blossom so stations on
          // other (NAT'd) networks can fetch them over the internet.
          maybePublishSharedMedia(mtext, mdir);
        }
      } else if (type == 'ui.convo.upsert' ||
          type == 'ui.convo.msg' ||
          type == 'ui.convo.remove' ||
          type == 'ui.convo.react' ||
          type == 'ui.convo.clear' ||
          type == 'ui.convo.blocked' ||
          type == 'ui.convo.status') {
        // Keep the persisted conversation stores current while headless so the
        // Messages tab shows what arrived in the background.
        final field = data['field'] as String? ?? 'conversations';
        final store = _convStore(field);
        switch (type) {
          case 'ui.convo.upsert':
            store.upsert(data);
          case 'ui.convo.msg':
            store.addMessage(data);
          case 'ui.convo.remove':
            store.remove(data);
          case 'ui.convo.react':
            final liked = store.react(data);
            if (liked != null) {
              NotificationService.instance.show(likeNotification(
                wappName: name,
                convo: liked.convo,
                from: liked.from,
                message: liked.message,
              ));
            }
          case 'ui.convo.status':
            store.setStatus(data);
          case 'ui.convo.blocked':
            // The wapp states the blocked set whole; blocking hides rather
            // than deletes, so both engines only need to agree on the set.
            final from = data['from'];
            if (from is List) {
              store.setBlocked(from.map((e) => e.toString()));
            }
          case 'ui.convo.clear':
            // The page handles this; headless did not, so a wapp that cleared
            // its store on a migration was silently ignored and the stale
            // conversations stayed on disk. Same store, same protocol — the
            // headless engine must honour the same messages the page does.
            store.clear(data['id']?.toString());
        }
        _syncBadge();
      } else if (type == 'social.note') {
        // A wapp posting one of OUR messages as a signed NOSTR note (a Chat
        // group post). The page handled this and headless did not, so a group
        // message sent with the wapp's page CLOSED — which is most of them, the
        // wapp runs in the background — was never published as a note at all.
        // Same store, same protocol: headless must honour it too.
        final text = (data['text'] ?? '').toString();
        final topic = (data['topic'] ?? '').toString();
        final parent = (data['parent'] ?? '').toString();
        unawaited(publishWappNote(text, topic: topic, parent: parent));
      } else if (type == 'ui.activity.react') {
        // Tally like votes received while headless so they show on next open.
        final mid = (data['mid'] ?? '').toString();
        final from = (data['from'] ?? '').toString();
        if (mid.isNotEmpty && from.isNotEmpty) {
          _feedArchive?.setReaction(
            mid,
            from,
            data['like'] == true,
            data['mine'] == true,
          );
        }
      } else if (type == 'unread') {
        final count = (data['count'] as num?)?.toInt();
        if (count != null) {
          WappUnreadService.instance.setCount(
            name,
            count,
            intent: data['intent']?.toString(),
          );
        }
      } else if (type.startsWith('hero.')) {
        // The headless half of the hero API — and the one that matters most: a
        // background wapp publishes its card with nobody watching, and it has to
        // be waiting on the launcher when the user next looks. HeroInbox
        // persists it, so it survives a restart too.
        HeroInbox.instance.handleMessage(name, data);
      } else if (type == 'notify.resolve') {
        // As a page drains it: this wapp's own notification, by its tag, is
        // read everywhere because what it said is no longer true.
        NotificationService.instance.markSeenById(
            data['tag']?.toString() ?? '',
            source: 'wapp:$name');
      } else if (type == 'notify') {
        // A notification whose tap target the user cannot open is a dead
        // end: dropped before it reaches the bell, the Android shade or the
        // tile badge (see ConversationStore.mayNotifyFor).
        final convo = data['convo']?.toString();
        if (!_mayNotifyFor(convo, personal: data['personal'] == true)) continue;
        final levelStr = (data['level'] as String? ?? 'info').toLowerCase();
        final level = switch (levelStr) {
          'success' => NotificationLevel.success,
          'warning' || 'warn' => NotificationLevel.warning,
          'error' || 'err' => NotificationLevel.error,
          _ => NotificationLevel.info,
        };
        final announced = NotificationService.instance.show(
          XprsNotification(
            level: level,
            title: data['title'] as String? ?? name,
            body: data['body'] as String?,
            source: 'wapp:$name',
            tag: data['tag'] as String?,
            scope: NotificationScope.both,
            convo: data['convo'] as String?,
            view: data['view'] as String?,
            from: data['from'] as String?,
          ),
        );
        // A background wapp can't render UI, so surface activity as an unread
        // count on its launcher tile (e.g. the APRS app icon).
        //
        // Only when the user was actually TOLD: show() suppresses a tag it has
        // already announced, and a suppressed duplicate must not badge -- wapps
        // replay their backlog on every start, so this bumped the tile for old
        // news, once per restart, with nothing to read at the other end.
        //
        // And only for a wapp with no conversation stores: one that has them
        // already publishes an authoritative count through _syncBadge, and a
        // +1 on top of it would count the same message twice.
        if (announced && _convStores.isEmpty) {
          WappUnreadService.instance.add(
            name,
            1,
            intent: data['intent']?.toString(),
          );
        }
      }
      // ui.* and everything else: no UI in the background — ignore.
    }
  }

  /// The user's last-known settings for this wapp, so the headless engine runs
  /// with their server/radius/etc. instead of bare defaults.
  Map<String, dynamic> _savedFields() {
    final s = prefs.getWappFields(name);
    if (s == null || s.isEmpty) return const {};
    try {
      final m = jsonDecode(s);
      if (m is Map) return m.map((k, v) => MapEntry(k.toString(), v));
    } catch (_) {}
    return const {};
  }
}
