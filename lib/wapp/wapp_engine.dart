import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'dart:io'
    show FileMode, Platform, Process, Socket, RawSynchronousSocket, HttpClient;

import 'package:file/file.dart' show Directory;

import 'package:wasm_run/wasm_run.dart';

import 'i18n_context.dart';
import '../profile/profile_storage.dart';
import '../connections/hal/connection_hal_imports.dart';
import '../connections/internet/http_transport.dart';
import '../connections/bluetooth/ble_service.dart';
import '../services/location_service.dart';
import '../profile/profile_service.dart';
import 'hal_permissions.dart';
import 'wapp_event_broker.dart';
import '../profile/storage_paths.dart';
import '../services/android_permissions_service.dart';
import '../services/blossom_server.dart';
import '../services/preferences_service.dart';
import '../services/folders/folder_meta.dart';
import '../services/power_state.dart';
import '../services/reticulum/rns_service.dart';
import '../services/log_service.dart';
import '../services/media/media_fetch.dart';
import '../services/media/media_preview.dart';
import '../services/social/email_resolve_service.dart';
import '../services/social/node_role_api.dart';
import '../services/share_app_service.dart';
import '../services/mesh/mesh_carry_broker.dart';
import '../services/mesh/mesh_service.dart';
import '../services/xprs/xprs_group_read.dart';
import '../services/xprs/xprs_group_ops.dart';
import 'package:xprs_core/src/profile/device_identity.dart';
import 'package:xprs_core/src/services/people/people_book.dart';
import 'package:xprs_core/src/services/xprs/xprs_copies.dart';
import 'package:xprs_core/src/services/people/xprs_people.dart';
import 'package:xprs_core/src/services/xprs/xprs_owned_stations.dart';
import 'package:xprs_core/src/services/xprs/xprs_activity.dart';
import 'wapp_cost.dart';
import 'package:xprs_core/src/services/linkcards/xprs_link_cards_io.dart';
import 'package:xprs_core/src/services/xprs/xprs_fw_update.dart';
import 'hal_collections_stub.dart'
    if (dart.library.io) 'hal_collections_io.dart';
import 'package:xprs_core/src/services/xprs/xprs_bot_archive.dart';
import 'package:xprs_core/src/services/xprs/xprs_bot_groups.dart';
import 'package:xprs_core/src/services/bridges/email/xprs_email_bridge.dart';
import 'package:xprs_core/src/services/bridges/email/xprs_email_reader.dart';
import 'package:xprs_core/src/services/bridges/email/xprs_email_sender.dart';
import 'package:xprs_core/src/services/xprs/xprs_bots.dart';
import 'package:xprs_core/src/services/receive/wapp_delivery.dart';
import 'bot_runner.dart';
import 'package:xprs_core/src/services/xprs/xprs_group_rank_rows.dart';
import 'package:xprs_core/src/services/xprs/xprs_group_index.dart'
    show xprsIsOpenGroupName;
import 'package:xprs_core/src/services/xprs/xprs_open_group_mods.dart';
import 'package:xprs_core/src/services/xprs/xprs_public_mod_ops.dart';
import 'package:xprs_core/src/services/xprs/xprs_public_moderators.dart';
import '../services/xprs/xprs_groups.dart';
import '../services/xprs/xprs_archive.dart';
import '../services/xprs/xprs_fetch.dart';
import '../services/flash/flash_service.dart';
import '../services/flash/station_console.dart' show ConsoleSetup;
import '../services/xprs/xprs_monitor.dart';
import '../services/xprs/xprs_profiles.dart';
import 'package:xprs_core/src/services/receive/core_state.dart';
import 'package:xprs_core/src/services/xprs/xprs_names.dart';
import 'package:xprs_core/src/services/station/station_browse.dart';
import 'package:xprs_core/src/services/station/station_host.dart';
import 'package:xprs_core/src/services/station/station_share.dart';
import 'package:xprs_core/src/services/station/station_visitors.dart';
import 'package:xprs_core/src/services/station/station_routes.dart';
import 'package:xprs_core/src/services/xprs/xprs_shared_position.dart';
import '../services/xprs/xprs_presence.dart';
import '../services/xprs/xprs_id.dart';
import '../services/xprs/xprs_packet.dart';
import '../services/xprs/xprs_receipt.dart';
import '../services/xprs/xprs_send.dart';
import '../services/xprs/xprs_history_server.dart';
import '../services/xprs/xprs_ingest.dart';
import '../services/xprs/xprs_station_policy.dart';
import '../services/xprs/xprs_publisher.dart';
import '../services/xprs/xprs_command_courier.dart';
import '../services/xprs/xprs_vocab.dart';
import '../services/xprs/xprs_redaction.dart';
import '../services/torrent_service.dart';
import '../util/media_archive.dart';
import '../util/media_ref.dart';
import '../util/nostr_nip19.dart';
import '../util/nostr_crypto.dart';
import '../util/xprs_crypto.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:hex/hex.dart';

import 'package:xprs_core/src/storage/store_db.dart' show openStoreDb, ZxSqlDb;
import '../profile/profile_storage_encrypted.dart';
import 'package:pointycastle/export.dart' as pc;
import '../platform/fs.dart';
import '../platform/platform.dart' as platform;
import 'wapp_groups_order.dart';

/// State for a single hal_process_exec subprocess. Lives in
/// [WappEngine._procs] keyed by handle. The wapp polls hal_process_poll
/// until [exitCode] is set, drains stdout/stderr at any time, then calls
/// hal_process_free to release the entry.
class _WappProcState {
  Process? proc;
  int? exitCode;
  final List<int> stdoutBuf = <int>[];
  final List<int> stderrBuf = <int>[];
  StreamSubscription<List<int>>? stdoutSub;
  StreamSubscription<List<int>>? stderrSub;
}

/// State for a single hal_file_* handle. Lives in [WappEngine._files]
/// keyed by handle. Reads slurp the whole file at open and serve from
/// the buffer; writes accumulate and flush at close. Fine for the
/// source-code-sized files wapps actually use.
class _WappFileState {
  _WappFileState({required this.path, required this.mode});
  final String path;
  final int mode; // 0 = read, 1 = write (truncate), 2 = append
  Uint8List? readBuf;
  int readOffset = 0;
  final List<int> writeBuf = <int>[];
}

/// One real TCP connection shared by every wapp engine that opens the same
/// (host, port) — there is exactly ONE connection to APRS-IS per server for the
/// whole app, instead of one per engine (foreground page + background service),
/// which used to produce duplicate/triplicate logins for the same callsign and
/// a kick-war on APRS-IS (the server drops duplicate logins). Inbound bytes are
/// fanned out to every [view]'s rxBuf; the duplicate APRS-IS login line is
/// suppressed (only the first is sent). Shared statically across engines.
class _SharedSocket {
  _SharedSocket(this.key);
  final String key; // "host:port"
  Socket? socket;
  int state = 0; // 0 connecting, 1 up, 2 closed/error
  bool loginSent = false; // first "user ..." login forwarded; later ones dropped
  StreamSubscription<List<int>>? sub;
  final List<_WappSocketState> views = <_WappSocketState>[];
  void fanOut(List<int> data) {
    for (final v in views) {
      v.rxBuf.addAll(data);
    }
  }
}

/// State for a single hal_socket_* handle. Lives in [WappEngine._sockets]
/// keyed by handle. Each handle is a VIEW onto a [_SharedSocket]: it has its own
/// [rxBuf] (so two engines each drain their own copy of the inbound stream),
/// while [shared] holds the one real TCP socket. [state] for a view mirrors
/// [shared.state].
class _WappSocketState {
  _SharedSocket? shared;
  final List<int> rxBuf = <int>[];
  int get state => shared?.state ?? 2;
}

/// State for a single hal_http_* request. Lives in [WappEngine._https]
/// keyed by handle. The request runs asynchronously via [HttpTransport];
/// [done] flips true on completion (success or failure). The wapp polls
/// hal_http_poll until done, checks hal_http_status, then drains the body
/// with hal_http_read_response (which advances [readOffset]) and frees.
class _WappHttpState {
  bool done = false;
  bool failed = false; // transport-level failure (no HTTP response at all)
  int status = -1; // HTTP status code once [done] && !failed
  Uint8List body = Uint8List(0);
  int readOffset = 0;
}

/// State for a single hal_http_stream_* handle (online radio). A streamed GET
/// keeps audio bytes flowing into [rxBuf] over time; the wapp drains them and
/// decodes incrementally. ICY (SHOUTcast) metadata is requested and stripped
/// out here so the wapp only sees pure audio; the latest StreamTitle is exposed
/// via [title]. [state]: 0 = connecting, 1 = open, 2 = closed/error.
class _WappStreamState {
  StreamSubscription<List<int>>? sub;
  final List<int> rxBuf = <int>[];
  int state = 0;
  // ICY metadata de-interleaving.
  int icyMetaInt = 0; // 0 = no metadata interleaved
  int sinceMeta = 0; // audio bytes since the last metadata block
  bool readingMetaLen = false; // next byte is a metadata length (×16)
  int metaLeft = 0; // metadata bytes still to read
  final List<int> metaAcc = <int>[];
  String title = '';
  static const int _maxBuf = 4 * 1024 * 1024; // bound memory if the wapp stalls

  void ingest(List<int> data) {
    for (final b in data) {
      if (icyMetaInt == 0) { rxBuf.add(b); continue; }
      if (readingMetaLen) { metaLeft = b * 16; readingMetaLen = false; continue; }
      if (metaLeft > 0) {
        metaAcc.add(b);
        if (--metaLeft == 0) { _parseTitle(); metaAcc.clear(); }
        continue;
      }
      rxBuf.add(b);
      if (++sinceMeta >= icyMetaInt) { sinceMeta = 0; readingMetaLen = true; }
    }
    if (rxBuf.length > _maxBuf) rxBuf.removeRange(0, rxBuf.length - _maxBuf);
  }

  void _parseTitle() {
    // metaAcc looks like: StreamTitle='Artist - Song';StreamUrl='...';
    final s = String.fromCharCodes(metaAcc);
    const key = "StreamTitle='";
    final i = s.indexOf(key);
    if (i < 0) return;
    final j = s.indexOf("'", i + key.length);
    if (j < 0) return;
    title = s.substring(i + key.length, j);
  }
}

/// State for a single hal_db_* handle. Lives in [WappEngine._dbs] keyed
/// by handle. Wraps one open zx store ([ZxSqlDb], a `.zx` file under the
/// wapp's private data dir) and the last error string for hal_db_error.
class _WappDbState {
  _WappDbState(this.db, {this.shared = false});
  final ZxSqlDb db;

  /// The host's store ([WappEngine.ownStore]): never closed by the module.
  final bool shared;
  String? lastError;
}

/// Log entry from a WASM module.
class WappLogEntry {
  final int level; // 0=debug, 1=info, 2=warn, 3=error
  final String message;
  final DateTime timestamp;

  WappLogEntry(this.level, this.message) : timestamp = DateTime.now();

  String get levelName => const ['DEBUG', 'INFO', 'WARN', 'ERROR'][level.clamp(0, 3)];
}

/// Lightweight WASM engine that loads a module and provides the full XPRS HAL.
/// Group callsign -> its announced name, latched. Process-wide rather than
/// per-engine: the answer comes from the archive, is the same for every wapp,
/// and re-deriving it per engine would pay the query once per open.
final Map<String, ({String nick, int retryAtMs})> _groupNickCache = {};


/// An identifier written back into a wapp's buffer, ALWAYS followed by a NUL.
///
/// hal_xprs_post returns a status
/// code, not a length, so the wapp reads its id up to the NUL. Written
/// without one, the six characters ran into whatever the buffer held before:
/// the Chat wapp stored its own long Global post as "e46175essage", the
/// archive's copy as "e46175", and drew it twice on the phone that sent it
/// (2026-12-02). [cap] counts the NUL; an id that does not fit is cut.
void writeWappId(Uint8List mem, int ptr, int cap, String id) {
  if (cap <= 0) return;
  final b = utf8.encode(id);
  final n = b.length < cap - 1 ? b.length : cap - 1;
  for (var i = 0; i < n; i++) {
    mem[ptr + i] = b[i];
  }
  mem[ptr + n] = 0;
}

class WappEngine {
  /// The hal_station_read requests about no other station, so taken without
  /// a `call` (every other one without it is a bad request). Mesh's
  /// {"get":"active"} was refused here for a release, and its map showed
  /// nobody; test/station_read_no_call_test.dart checks this against the
  /// forms apps/hal/xprs_wasm_hal.h documents.
  static const Set<String> stationReadNoCall = {'list', 'host', 'active', 'visitors'};

  /// hal_link_card's answer ids, one per request.
  int _linkCardSeq = 0;

  static int _nextEngineId = 0;

  /// Lookup table of every live engine, keyed by [engineId]. Used by
  /// [WidgetBroker] to find a caller engine and inject a
  /// widget.response message without needing a widget tree reference.
  static final Map<String, WappEngine> _byId = {};

  /// Find a live engine by id, or null if none is registered. Called
  /// by the widget broker on the response delivery path.
  static WappEngine? lookup(String engineId) => _byId[engineId];

  /// Stable identifier for this engine instance, used by
  /// [WappEventBroker] for routing cross-wapp pub/sub and by
  /// [WidgetBroker] for delivering widget.response messages.
  final String engineId = 'engine-${_nextEngineId++}';

  WasmInstance? _instance;
  WasmMemory? _memory;
  final List<WappLogEntry> logs = [];

  /// token → shareable magnet link, filled asynchronously by hal_media_magnet
  /// so a later synchronous call can return it.
  static final Map<String, String> _magnetCache = {};

  /// token → deterministic torrent infohash (40-hex), filled asynchronously by
  /// hal_media_infohash so a later synchronous call can return it.
  static final Map<String, String> _infohashCache = {};
  final List<String> _inbox = [];
  final List<String> _outbox = [];
  final _stopwatch = Stopwatch();
  final _random = Random.secure();
  final Map<String, Uint8List> _kv = {};

  /// Keys this engine deleted, so the merge in [_saveKv] does not read them
  /// back off disk and resurrect them.
  final Set<String> _kvDeleted = {};

  /// The keys this engine wrote since it last saved: the only ones it puts
  /// on disk (see [_saveKv]).
  final Set<String> _kvWritten = {};
  ProfileStorage? _storage;
  bool _loaded = false;

  // ── Codec-free A/V sink callbacks ──────────────────────────────────
  // A media wapp decodes video IN wasm and pushes raw frames/PCM out
  // through the hal_video_*/hal_audio_pcm imports below. The host holds
  // NO codec; it only forwards what the wapp hands it to whatever render
  // session is attached (wired by the owning WappPage). Null => drop.
  void Function(int width, int height, int pixfmt)? onVideoConfig;
  void Function(Uint8List rgba, int width, int height, int pixfmt, int ptsMs)?
      onVideoFrame;
  void Function(
          Uint8List pcm, int sampleRate, int channels, int sampfmt, int ptsMs)?
      onAudioPcm;
  void Function()? onVideoEnd;

  /// The wapp wrote to its outbox from OUTSIDE a host-driven pump.
  ///
  /// The event broker calls `module_handle_event` directly when a core event
  /// lands, so the wasm runs, draws its bubble into the outbox -- and stops.
  /// The headless manager drains on its own loop; a page with `tick 0` drained
  /// only after ITS OWN calls, i.e. after a tap. So a message that arrived
  /// while the room was open sat in the outbox until the user touched the
  /// screen, and every "it works when I poke it" report was this.
  ///
  /// The headless path needs it for the SAME reason and used to leave it null:
  /// the event broker calls `handleEvent()` directly, so a wapp woken by a
  /// core event writes outside any tick — and an event-driven wapp declares no
  /// tick at all. A notification raised that way waited for a clock that does
  /// not exist.
  void Function()? onOutbox;

  /// Called when the module writes a log line (hal_log), for a host that
  /// shows them as they come (a bot's Output) rather than at its next tick.
  void Function()? onLog;

  /// Instructions one call into the module may run (wasmtime fuel), or null
  /// for no limit. Set before [load]. A module that runs past it is stopped
  /// with a trap that names fuel, instead of holding the isolate forever (a
  /// person's own script with a loop that never ends: BotRunner).
  int? fuelPerCall;

  /// Whether the module may subscribe to [topic] (hal_event_subscribe), or
  /// null for any topic. A host that asked its owner first (a bot reading
  /// the groups' posts: BotRunner) says no to what was not approved.
  bool Function(String topic)? maySubscribe;

  /// The bot this engine runs a script for (set by the bot runner): what
  /// it says as a gateway goes out under this bot (9.11.5), and its group
  /// requests are signed with this bot's key.
  String? botCallsign;

  /// The one store this module lives in, owned and closed by its host (a
  /// bot is its archive: XprsBotArchive). Every hal_db_open gives this
  /// store; its files (kv.json too) are the storage its host gives it.
  ZxSqlDb? ownStore;

  /// A statement the module may not run on [ownStore] (it names what the
  /// host keeps there): refused with an error, never run.
  bool Function(String sql)? refuseSql;

  // hal_process_* state. Handles are positive ints; 0 is reserved so
  // callers can use 0 as an "absent" sentinel.
  final Map<int, _WappProcState> _procs = {};
  int _nextProcHandle = 1;

  // hal_file_* state. Same handle convention as _procs.
  final Map<int, _WappFileState> _files = {};
  int _nextFileHandle = 1;

  /// Flush a write/append hal_file handle. Paths inside an encrypted
  /// profile land in profile.ear (append = read + concat there — archive
  /// entries have no append); everything else is plain dart:io.
  void _flushWappFile(_WappFileState s) {
    if (s.mode != 1 && s.mode != 2) return;
    try {
      final enc = EncryptedProfileStorage.routeAbsolutePath(s.path);
      if (enc == null) {
        // arch-ignore: no-blocking-io-on-ui WASI fd_write is a synchronous contract — a wasm import cannot await
        fs.file(s.path).writeAsBytesSync(
          s.writeBuf,
          mode: s.mode == 2 ? FileMode.append : FileMode.write,
        );
        return;
      }
      var bytes = Uint8List.fromList(s.writeBuf);
      if (s.mode == 2) {
        final existing = enc.storage.readBytesSync(enc.rel);
        if (existing != null && existing.isNotEmpty) {
          bytes = Uint8List(existing.length + s.writeBuf.length)
            ..setRange(0, existing.length, existing)
            ..setRange(existing.length, existing.length + s.writeBuf.length,
                s.writeBuf);
        }
      }
      enc.storage.writeBytesSync(enc.rel, bytes);
    } catch (_) {
      // best-effort flush, same contract as before
    }
  }

  // hal_socket_* state. Same handle convention as _procs.
  final Map<int, _WappSocketState> _sockets = {};
  int _nextSocketHandle = 1;
  // One real TCP per (host, port) shared across ALL engines (foreground page +
  // background service), so APRS-IS sees a single connection/login per server.
  static final Map<String, _SharedSocket> _sharedSockets = {};

  // hal_http_* state. Same handle convention as _procs. Backed by the
  // host's one HttpTransport so the Wapp Store can fetch its catalog
  // index.json from a remote repo (raw.githubusercontent.com/...).
  final Map<int, _WappHttpState> _https = {};
  int _nextHttpHandle = 1;
  final Map<int, _WappStreamState> _streams = {};
  int _nextStreamHandle = 1;

  // hal_db_* state. Per-wapp databases live under the wapp's private data
  // dir; handles are disposed on teardown.
  final Map<int, _WappDbState> _dbs = {};
  int _nextDbHandle = 1;

  // This wapp's id (folder name), used as the tag for the per-wapp RNS datagram
  // channel so hal_rns_* traffic demultiplexes between wapps. Set via setAppId.
  String? _appId;
  // Local staging buffer for inbound RNS datagrams (JSON envelopes), drained from
  // RnsService one datagram at a time to give hal_rns_available/recv semantics.
  final List<String> _rnsRx = [];
  // Staging buffer for NOSTR-relay DMs fetched by hal_relay_dm_fetch (async),
  // drained one JSON entry at a time by hal_relay_dm_recv.
  final List<String> _relayDmRx = [];

  // Staging buffer for callsign→npub resolutions from hal_relay_resolve (async),
  // drained one JSON entry at a time by hal_relay_resolve_recv.
  final List<String> _relayResolveRx = [];


  // Every NOSTR subscription this engine opened, so dispose() can close them.
  // An engine is disposed and recreated whenever its page opens or closes; a
  // subscription it leaves behind stays live in the hub FOREVER, re-querying the
  // relays and paying a Schnorr verify on every event it pulls. One wapp page
  // open/close was enough to peg a core (see docs/performance.md 4.1.1).
  final Set<String> _nostrSubs = {};

  // hal_socket_*_sync state — blocking sockets for synchronous test code
  // (the wasm test runner can't await async I/O). Keyed by handle.
  final Map<int, RawSynchronousSocket> _syncSockets = {};
  int _nextSyncSocketHandle = 1;

  /// Translation tables handed over by [WappPage._reloadI18n]. Used
  /// by the `hal_i18n_get` import to resolve `@key` / bare-key lookups
  /// from the wapp's C code. An empty context (the default) means
  /// `hal_i18n_get` always returns 0 — the wapp's fallback literal
  /// takes over. See i18n_context.dart for the resolution rules.
  I18nContext _i18n = I18nContext.empty();

  /// Attach or replace the translation tables. Called once on wapp
  /// load and again on every [LocaleChangedEvent].
  void setI18n(I18nContext context) {
    _i18n = context;
  }

  /// True when NO UI page is attached to this engine — a background service, a
  /// functionality broker, a headless player.
  ///
  /// A headless engine's `ui.*` messages are read by nobody, so a wapp that
  /// renders lists on a timer is doing that work for an audience of zero — and
  /// paying for it on the main isolate, where it shows up as a stall
  /// (docs/performance.md). `hal_ui_attached` lets a wapp skip the render and
  /// keep only the work that has a reason to run with the screen off (receiving,
  /// notifying, seeding).
  bool headless = false;

  /// Permissions this wapp declared in its `manifest.json`, and the imports
  /// refused for want of them. Empty by default: a wapp that declares
  /// nothing gets the content APIs and the event bus, and no transport.
  Set<String> _granted = const {};
  final List<String> _refusedImports = [];

  /// Grant the declared permissions. Called by the loader BEFORE `load()`,
  /// because imports are bound during instantiation.
  set grantedPermissions(Iterable<String> p) => _granted = p.toSet();

  /// What was asked for and not granted — for the installer UI and the log.
  List<String> get refusedImports => List.unmodifiable(_refusedImports);

  WappEngine({this.headless = false}) {
    _byId[engineId] = this;
    WappEventBroker.instance.registerEngine(engineId, onEvent: handleEvent);
  }

  bool get isLoaded => _loaded;
  List<String> get outbox => List.unmodifiable(_outbox);

  /// Attach a [ProfileStorage] for persistent KV. Call before [load].
  /// The storage must support sync variants (FilesystemProfileStorage is
  /// fine); the WASM KV callbacks run synchronously and cannot await.
  void setStorage(ProfileStorage storage) {
    _storage = storage;
    _loadKv();
  }

  /// Identify this wapp (its folder id) before [load]. Used as the tag for the
  /// per-wapp RNS datagram channel (hal_rns_*) so two devices running the same
  /// wapp see each other's datagrams and other wapps don't.
  void setAppId(String id) {
    _appId = id;
    RnsService.instance.wappRegister(id);
  }

  void _loadKv() {
    final storage = _storage;
    if (storage == null) return;
    final bytes = storage.readBytesSync('kv.json');
    if (bytes == null) return;
    try {
      final data = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      for (final e in data.entries) {
        _kv[e.key] = Uint8List.fromList((e.value as String).codeUnits);
      }
    } catch (_) {}
  }

  void _saveKv() {
    final storage = _storage;
    if (storage == null) return;
    // MERGE ONTO DISK, never replace it.
    //
    // Two engines hold one wapp's KV over a session — the page's and the
    // headless one's — and each carries the snapshot it read at setStorage.
    // A whole-file rewrite from memory therefore ROLLED BACK every key the
    // other engine had written since. That is how a one-shot migration token
    // came unset and re-armed a migration that had already run: chat's
    // `grponly` guard, whose migration cleared the entire conversation field.
    // The keys this engine touched win; everything else on disk survives.
    final data = <String, String>{};
    final bytes = storage.readBytesSync('kv.json');
    if (bytes != null) {
      try {
        final onDisk = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
        for (final e in onDisk.entries) {
          data[e.key] = e.value.toString();
        }
      } catch (_) {
        // Unreadable: this engine's own view is better than nothing.
      }
    }
    for (final k in _kvDeleted) {
      data.remove(k);
    }
    // Only the keys written here since the last save: the rest of [_kv] is
    // this engine's copy from when it started, and writing that back undid
    // what the other engine had saved since (Mesh's kept map view went back
    // each time the headless engine saved its own keys, 2026-12-07).
    for (final k in _kvWritten) {
      final v = _kv[k];
      if (v != null) data[k] = String.fromCharCodes(v);
    }
    _kvWritten.clear();
    _kvDeleted.clear();
    storage.writeStringSync('kv.json', jsonEncode(data));
  }

  /// Check if a KV key exists (before module is loaded).
  bool hasKvKey(String key) => _kv.containsKey(key);

  /// Read a KV value as a string (before/after the module loads), or null when
  /// the key isn't set. Lets the host restore persisted settings into its field
  /// map so a wapp's saved settings (e.g. the map's my_lat/my_lon) survive a
  /// restart instead of reverting to the declared defaults.
  String? kvGet(String key) {
    final v = _kv[key];
    return v == null ? null : String.fromCharCodes(v);
  }

  /// List all KV keys (for debugging).
  List<String> get kvKeys => _kv.keys.toList();

  /// Set a KV key directly (before module is loaded).
  void kvSet(String key, String value) {
    _kv[key] = Uint8List.fromList(value.codeUnits);
    _kvDeleted.remove(key);
    _kvWritten.add(key);
    _saveKv();
  }

  /// Delete a KV key directly, the host-side twin of `hal_kv_delete`.
  bool kvDelete(String key) {
    if (_kv.remove(key) == null) return false;
    _kvDeleted.add(key);
    _saveKv();
    return true;
  }

  void sendMessage(String msg) => _inbox.add(msg);

  /// Host→wapp messages still queued. `module_handle_event` consumes one per
  /// call, so a caller that needs its message processed must pump [handleEvent]
  /// until this is zero.
  int get inboxLength => _inbox.length;

  /// Test seam: the host→wapp messages still queued, oldest first.
  List<String> get debugInbox => List.unmodifiable(_inbox);

  /// Test seam: put a message in the outbox the way `hal_msg_send` does,
  /// hook included. What is under test is the CONTRACT — whoever owns the
  /// engine is told when the wapp writes — not the wasm that wrote it.
  void debugEmit(String json) {
    _outbox.add(json);
    onOutbox?.call();
  }

  List<String> drainOutbox() {
    final out = List<String>.from(_outbox);
    _outbox.clear();
    return out;
  }

  // ── Helpers ──────────────────────────────────────────────────────────

  /// Start a wapp's HTTP request into [s]: method 0=GET 1=POST 2=PUT
  /// 3=DELETE (anything else is a GET), through the core's one general
  /// request so PUT and DELETE are what they say.
  void _httpStart(_WappHttpState s, int method, Uri uri,
      {Map<String, String>? headers,
      List<int>? body,
      required Duration timeout,
      int? wakeHandle}) {
    const names = ['GET', 'POST', 'PUT', 'DELETE'];
    final m = method >= 0 && method < names.length ? names[method] : 'GET';
    HttpTransport.shared
        .request(m, uri,
            headers: headers,
            body: m == 'GET' ? null : body,
            timeout: timeout,
            maxBytes: _rangeCap(headers))
        .then((r) {
      s.status = r.statusCode;
      s.body = r.bodyBytes;
      s.done = true;
    }).catchError((Object _) {
      s.failed = true;
      s.done = true;
    }).whenComplete(() {
      // hal_http_request2 is answered, not polled: the wapp is handed
      // {"type":"http.done","id":N} and woken, as the event broker wakes a
      // subscriber, so it declares no clock to ask whether its answer came.
      final h = wakeHandle;
      if (h == null || !_loaded) return;
      sendMessage('{"type":"http.done","id":$h}');
      handleEvent();
    });
  }

  /// A wapp that asks for `Range: bytes=0-N` wants at most N+1 bytes, and
  /// gets no more even from a server that ignores the header and sends the
  /// whole file: the host stops reading there. That is how a wapp bounds an
  /// answer it cannot vet in advance (a link card reading a page's head).
  static int? _rangeCap(Map<String, String>? headers) {
    if (headers == null) return null;
    for (final e in headers.entries) {
      if (e.key.toLowerCase() != 'range') continue;
      final m = RegExp(r'^bytes=0-(\d{1,10})$').firstMatch(e.value.trim());
      if (m != null) return int.parse(m[1]!) + 1;
    }
    return null;
  }

  /// A packet a wapp hands over (hal_xprs_send, hal_bot_say): its JSON form
  /// (XPRS.md 4.10), which the core's codec turns into a wire. A wapp never
  /// writes the wire text (2026-12-08: one codec, in the core). Null for
  /// anything that is not a JSON object naming a valid packet.
  static XprsPacket? _packetIn(String s) {
    try {
      final j = jsonDecode(s);
      if (j is! Map) return null;
      return XprsPacket.of({
        for (final e in j.entries)
          if (e.value is String) '${e.key}': e.value as String,
      });
    } catch (_) {
      return null;
    }
  }

  /// Archive rows as a wapp reads them: the stored wire replaced by the
  /// packet the core parsed from it, in its JSON form (4.10).
  // A row read back carries what the live event says of a packet carried
  // in from another network (WappDelivery.carriedFields), so a wapp that
  // refills a room from the archive draws it the same.
  // One copy of each message first (xprsOneCopyEach): a copy damaged on the
  // way, stored under the identifier its damage gave it, is never a second
  // message in a room.
  static List<Map<String, dynamic>> _packetRows(
      Iterable<Map<String, dynamic>> rows) => [
        for (final r in xprsOneCopyEach(rows.toList()))
          if (XprsPacket.parse('${r['wire'] ?? ''}') case final p)
            {
              for (final e in r.entries)
                if (e.key != 'wire') e.key: e.value,
              if (p != null) ...WappDelivery.carriedFields(p),
              'packet': p?.toJson() ?? const <String, String>{},
            }
      ];

  String _readStr(int ptr, int len) {
    final mem = _memory!.view;
    // Wapp strings are UTF-8 (post/DM text carry emoji + non-Latin scripts);
    // fromCharCodes would read the bytes as Latin-1 and mojibake them.
    return utf8.decode(mem.buffer.asUint8List(ptr, len), allowMalformed: true);
  }

  Uint8List _readBytes(int ptr, int len) {
    final mem = _memory!.view;
    return Uint8List.fromList(mem.buffer.asUint8List(ptr, len));
  }

  /// Write [s] into wasm memory as UTF-8, NUL-terminated when it fits.
  ///
  /// This used to copy `s.codeUnits` — UTF-16 — one unit per byte, so every
  /// unit was truncated to its low byte. Fine for ASCII, which is why it
  /// survived; for an emoji it is a silent NUL: 😀 is `D83D DE00`, whose low
  /// bytes are `=` and `\0`, and the wapp's JSON reader stopped there. A
  /// message typed with a smiley was cut at the smiley, or not sent at all
  /// with nothing said. Every HAL result that names a person or carries JSON
  /// crossed here the same way. The wapp side reads bytes and its JSON is
  /// byte-transparent above 0x20, so UTF-8 is what it always expected.
  int _writeStr(int ptr, int maxLen, String s) => _writeUtf8(ptr, maxLen, s);

  /// The active profile's public key as base64url (no padding) of the raw 32
  /// bytes, decoded from the stored npub. Empty if unavailable.
  String _pubkeyBase64() {
    final npub = ProfileService.instance.activeProfile?.npub ?? '';
    if (npub.isEmpty) return '';
    final hex = NostrNip19.decode(npub)?.hex;
    if (hex == null || hex.length != 64) return '';
    final bytes = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      bytes[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  /// Sign [msg] with the active profile's key (XPRS short-Schnorr). Returns the
  /// base85 signature string, or '' if no key. The private key never leaves here.
  String _signMessage(Uint8List msg) {
    final d = _profilePrivScalar();
    if (d == null) return '';
    try {
      final m = Uint8List.fromList(sha256.convert(msg).bytes);
      return XprsCrypto.b85encode(XprsCrypto.sign(m, d));
    } catch (_) {
      return '';
    }
  }

  /// Verify a base85 signature [sigStr] on [msg] for [pubB64] (base64url x-only
  /// pubkey, as hal_identity_pubkey emits). Returns true iff valid.
  bool _verifyMessage(String pubB64, Uint8List msg, String sigStr) {
    try {
      final pub = _b64urlDecode(pubB64);
      final sig = XprsCrypto.b85decode(sigStr);
      if (sig == null || sig.length != 48 || pub == null || pub.length != 32) {
        return false;
      }
      final m = Uint8List.fromList(sha256.convert(msg).bytes);
      return XprsCrypto.verify(m, sig, pub);
    } catch (_) {
      return false;
    }
  }

  /// The active profile's private key as a scalar, or null if none.
  BigInt? _profilePrivScalar() {
    final nsec = ProfileService.instance.activeProfile?.nsec ?? '';
    if (nsec.isEmpty) return null;
    try {
      var d = BigInt.zero;
      for (final b in HEX.decode(NostrCrypto.decodeNsec(nsec))) {
        d = (d << 8) | BigInt.from(b);
      }
      return d;
    } catch (_) {
      return null;
    }
  }

  /// A recipient's x-only public key, given as base64url (what
  /// hal_identity_pubkey writes) or as an npub (what `k:` carries on the
  /// wire, XPRS.md 6.3), so a wapp that read a key off a packet can seal to
  /// it without a bech32 decoder of its own. Null unless it is 32 bytes.
  Uint8List? _pubKeyDecode(String s) {
    final t = s.trim();
    if (t.startsWith('npub1')) {
      try {
        final hex = NostrCrypto.decodeNpub(t);
        if (hex.length != 64) return null;
        return Uint8List.fromList(HEX.decode(hex));
      } catch (_) {
        return null;
      }
    }
    return _b64urlDecode(t);
  }

  /// Decode a base64url string (with or without padding) to bytes, or null.
  Uint8List? _b64urlDecode(String s) {
    try {
      final pad = (4 - s.length % 4) % 4;
      return base64Url.decode(s + ('=' * pad));
    } catch (_) {
      return null;
    }
  }

  int _writeBytes(int ptr, int maxLen, Uint8List bytes) {
    final n = bytes.length < maxLen ? bytes.length : maxLen;
    final mem = _memory!.view;
    for (var i = 0; i < n; i++) mem[ptr + i] = bytes[i];
    return n;
  }

  /// Read a UTF-8 string from wasm memory (correct for non-ASCII text, unlike
  /// the byte-preserving [_readStr]). Used by the database HAL where SQL and bound
  /// values can carry user chat text.
  String _readUtf8(int ptr, int len) =>
      utf8.decode(_readBytes(ptr, len), allowMalformed: true);

  /// Write a UTF-8 string into wasm memory; returns bytes written. Pair with the
  /// wapp utf8-decoding the buffer.
  int _writeUtf8(int ptr, int maxLen, String s) {
    final n = _writeBytes(ptr, maxLen, Uint8List.fromList(utf8.encode(s)));
    if (n < maxLen) _memory!.view[ptr + n] = 0; // NUL-terminate (see _writeStr)
    return n;
  }

  /// Resolve a wapp-supplied database path to the absolute path of its zx
  /// store, confined to this wapp's private data dir: rejects absolute paths
  /// and any '..' segment so a wapp can't escape its sandbox; the file name
  /// ends in `.zx` (a `.db` ending is replaced).
  /// Returns null if unresolvable/unsafe.
  String? _wappDbPath(String rel) {
    final s = _storage;
    if (s == null || rel.isEmpty) return null;
    final parts =
        rel.split('/').where((p) => p.isNotEmpty && p != '.').toList();
    if (parts.isEmpty || parts.contains('..')) return null;
    var name = parts.removeLast()
        .replaceFirst(RegExp(r'\.db$'), '');
    if (name.isEmpty) return null;
    if (!name.endsWith('.zx')) name = '$name.zx';
    return s.getAbsolutePath([...parts, name].join('/'));
  }

  /// Decode the optional JSON-array bind parameters for a hal_db call.
  List<Object?> _dbParams(int ptr, int len) {
    if (len <= 0) return const [];
    try {
      final v = jsonDecode(_readUtf8(ptr, len));
      return v is List ? v : const [];
    } catch (_) {
      return const [];
    }
  }

  /// AES-256-CBC with PKCS7 padding (matches XprsCrypto's scheme). [iv] is 16 bytes.
  Uint8List _aesCbc(bool encrypt, Uint8List key, Uint8List iv, Uint8List data) {
    final c = pc.PaddedBlockCipherImpl(
        pc.PKCS7Padding(), pc.CBCBlockCipher(pc.AESEngine()));
    c.init(
        encrypt,
        pc.PaddedBlockCipherParameters(
            pc.ParametersWithIV(pc.KeyParameter(key), iv), null));
    return c.process(data);
  }

  // ── Load ─────────────────────────────────────────────────────────────

  Future<void> load(Uint8List wasmBytes, {WasmModule? precompiled}) async {
    _stopwatch.start();
    // Compiling a large module (the media player wapp is ~2.7 MB) takes
    // seconds on phones — callers that replay the same wapp repeatedly
    // (inline video, poster generation) pass a cached [precompiled] module.
    final module = precompiled ??
        await compileWasmModule(
          wasmBytes,
          config: ModuleConfig(
            consumeFuel: fuelPerCall != null ? true : null,
            wasmtime: const ModuleConfigWasmtime(
                wasmSimd: true, parallelCompilation: true),
          ),
        );
    final builder = module.builder();

    // ── System HAL ──

    final halPlatform = WasmFunction(
      // The platform this engine runs on: Devices names "this device" by
      // it, Terminal prints it. It said 'flutter-desktop' on a phone too.
      (int ptr, int len) => _writeStr(ptr, len, _halPlatformName()),
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // Device identity (the active profile's callsign) — so a wapp uses THIS
    // device's callsign instead of a hardcoded default. Empty if no profile.
    final halIdentity = WasmFunction(
      (int ptr, int len) => _writeStr(
          ptr, len, ProfileService.instance.activeProfile?.wireCallsign ?? ''),
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // The device's own station (its X3), for a wapp that administers it. Empty
    // on a headless station, whose profile IS the device.
    final halIdentityDevice = WasmFunction(
      (int ptr, int len) {
        final dev = DeviceIdentity.instance;
        return _writeStr(
            ptr, len, dev.ready && !dev.isProfileKey ? dev.callsign : '');
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // The stations the profile owns, by their own word (XprsOwnedStations).
    final halXprsOwned = WasmFunction(
      (int ptr, int cap) {
        final all = XprsOwnedStations.instance.all;
        if (all.isEmpty) return 0;
        final bytes = utf8.encode(jsonEncode(all));
        if (bytes.length > cap) return -2;
        return _writeBytes(ptr, cap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // People I know (PeopleBook): what the owner calls somebody, their note,
    // tags and probable place, for a wapp that shows names (Alerts, Check-in,
    // Mesh). Read only: the app's People screens edit them. 0 when the ID is
    // nobody in the book, -2 when out_cap is too small.
    final halPeopleGet = WasmFunction(
      (int idPtr, int idLen, int out, int cap) {
        final p = PeopleBook.instance.of(_readStr(idPtr, idLen));
        if (p == null) return 0;
        final bytes = utf8.encode(jsonEncode(PeopleBook.forWapp(p)));
        if (bytes.length > cap) return -2;
        return _writeBytes(out, cap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Everybody carrying a tag and/or matching a query, newest change first,
    // as many as fit out_cap (a JSON array). 0 for nobody.
    final halPeopleFind = WasmFunction(
      (int tagPtr, int tagLen, int qPtr, int qLen, int out, int cap) {
        final rows = PeopleBook.instance.people(
            tag: _readStr(tagPtr, tagLen), query: _readStr(qPtr, qLen));
        if (rows.isEmpty) return 0;
        final buf = BytesBuilder(copy: false)..addByte(0x5b);
        var first = true;
        for (final p in rows) {
          final one = utf8.encode(jsonEncode(PeopleBook.forWapp(p)));
          if (buf.length + one.length + 2 > cap) break;
          if (!first) buf.addByte(0x2c);
          buf.add(one);
          first = false;
        }
        if (first) return -2;
        buf.addByte(0x5d);
        return _writeBytes(out, cap, buf.takeBytes());
      },
      params: [
        ValueTy.i32, ValueTy.i32, ValueTy.i32,
        ValueTy.i32, ValueTy.i32, ValueTy.i32,
      ],
      results: [ValueTy.i32],
    );
    // The active profile's Nostr public key as base64url (no padding) of the
    // raw 32 bytes — 43 chars, compact enough for one APRS message / a BLE
    // advert (an npub bech32 string would be 63). A wapp publishes this so
    // peers can map callsign -> pubkey and later send encrypted messages;
    // base64url-decoding it yields the 32-byte key used for NIP-04/44.
    // Empty if no profile or the npub can't be decoded.
    final halIdentityPubkey = WasmFunction(
      (int ptr, int len) => _writeStr(ptr, len, _pubkeyBase64()),
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // Sign msg with the active profile's key; write the base85 signature string.
    final halIdentitySign = WasmFunction(
      (int msgPtr, int msgLen, int outPtr, int outCap) {
        if (msgLen <= 0 || outCap <= 0) return 0;
        final sig = _signMessage(_readBytes(msgPtr, msgLen));
        if (sig.isEmpty) return 0;
        return _writeStr(outPtr, outCap, sig);
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Encode a base64url x-only pubkey to its npub bech32 string.
    final halNpub = WasmFunction(
      (int inPtr, int inLen, int outPtr, int outCap) {
        if (inLen <= 0 || outCap <= 0) return 0;
        try {
          final b64 = _readStr(inPtr, inLen);
          final pad = (4 - b64.length % 4) % 4;
          final bytes = base64Url.decode(b64 + ('=' * pad));
          if (bytes.length != 32) return 0;
          final npub = NostrCrypto.encodeNpub(HEX.encode(bytes));
          return _writeStr(outPtr, outCap, npub);
        } catch (_) {
          return 0;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Encrypt msg for a base64url pubkey with the profile key → base64url blob.
    final halEncrypt = WasmFunction(
      (int pubPtr, int pubLen, int msgPtr, int msgLen, int outPtr, int outCap) {
        if (pubLen <= 0 || msgLen <= 0 || outCap <= 0) return 0;
        try {
          final d = _profilePrivScalar();
          final pub = _pubKeyDecode(_readStr(pubPtr, pubLen));
          if (d == null || pub == null || pub.length != 32) return 0;
          final blob = XprsCrypto.encryptFor(d, pub, _readBytes(msgPtr, msgLen));
          if (blob == null) return 0;
          return _writeStr(outPtr, outCap, base64Url.encode(blob).replaceAll('=', ''));
        } catch (_) {
          return 0;
        }
      },
      params: [
        ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32,
        ValueTy.i32
      ],
      results: [ValueTy.i32],
    );
    // Decrypt a base64url blob from a base64url pubkey → plaintext bytes.
    final halDecrypt = WasmFunction(
      (int pubPtr, int pubLen, int blobPtr, int blobLen, int outPtr, int outCap) {
        if (pubLen <= 0 || blobLen <= 0 || outCap <= 0) return 0;
        try {
          final d = _profilePrivScalar();
          final pub = _pubKeyDecode(_readStr(pubPtr, pubLen));
          final blob = _b64urlDecode(_readStr(blobPtr, blobLen));
          if (d == null || pub == null || pub.length != 32 || blob == null) return 0;
          final pt = XprsCrypto.decryptFrom(d, pub, blob);
          if (pt == null) return 0;
          return _writeBytes(outPtr, outCap, pt);
        } catch (_) {
          return 0;
        }
      },
      params: [
        ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32,
        ValueTy.i32
      ],
      results: [ValueTy.i32],
    );
    // ── Media archive + sharing HAL (Files wapp; DESIGN.md §4/§5/§6) ──────
    // The shared content-addressed archive (media.zx) + the Blossom
    // provider endpoint + the BitTorrent seeder live host-side; these calls
    // are the wapp-facing control surface.
    MediaArchive? mediaArchive() {
      final prefs = PreferencesService.instanceSync;
      if (prefs == null) return null;
      return MediaArchive.forDirectory(wappsDataStorage(prefs).getAbsolutePath(''));
    }

    Map<String, dynamic> metaJson(MediaMeta m) => {
          'sha256': m.sha256,
          'token': 'file:${m.sha256}.${m.ext}',
          'name': m.name ?? '',
          'ext': m.ext,
          'description': m.description ?? '',
          'tags': m.tags,
          'size': m.size,
          'first': m.firstSeenMs,
          'last': m.lastSeenMs,
          'shot': m.hasScreenshot,
          'folder': m.folder ?? '',
          'parent': m.parent ?? '',
          'downloads': m.downloads,
          'pinned': m.pinned,
        };

    // List archive metadata (newest first) → JSON array.
    final halMediaList = WasmFunction(
      (int offset, int limit, int outPtr, int outCap) {
        final archive = mediaArchive();
        if (archive == null || outCap <= 0) return 0;
        final metas = archive.list(
            offset: offset < 0 ? 0 : offset,
            limit: limit <= 0 ? 100 : limit);
        return _writeStr(
            outPtr, outCap, jsonEncode([for (final m in metas) metaJson(m)]));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // One entry's metadata (token / bare hash / hex accepted) → JSON.
    final halMediaMeta = WasmFunction(
      (int hashPtr, int hashLen, int outPtr, int outCap) {
        final archive = mediaArchive();
        if (archive == null || hashLen <= 0 || outCap <= 0) return 0;
        final m = archive.getMeta(_readStr(hashPtr, hashLen));
        if (m == null) return 0;
        return _writeStr(outPtr, outCap, jsonEncode(metaJson(m)));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // What the core is doing about one reference → JSON. A wapp shows this;
    // it never learns which lane carries the bytes, because that is the core's
    // decision to make and to change (docs/architecture.md §3).
    //
    //   {state, received, total, size, name, ext, original}
    //
    // `state` is absent | seeking | fetching | ready | failed. `received` and
    // `total` are bytes (0 when the size was never announced). `original` is
    // the full-resolution reference a carried preview stands for, empty when
    // the message carries the file itself (XPRS.md 7.7.7).
    final halMediaState = WasmFunction(
      (int tokenPtr, int tokenLen, int outPtr, int outCap) {
        if (tokenLen <= 0 || outCap <= 0) return 0;
        final raw = _readStr(tokenPtr, tokenLen);
        final ref = MediaRef.parse(raw);
        if (ref == null) return 0;
        final fetch = MediaFetch.instance;
        final p = fetch.progress(ref.sha256);
        final info = fetch.describe(ref.sha256);
        final meta = mediaArchive()?.getMeta(ref.sha256);
        final original = fetch.originalOf(ref.sha256);
        return _writeStr(
            outPtr,
            outCap,
            jsonEncode({
              'state': p.state.name,
              'received': p.received,
              'total': p.total,
              'size': meta?.size ?? info?.size ?? p.total,
              'name': meta?.name ?? info?.name ?? '',
              'ext': info?.ext ?? ref.ext,
              'original': original == null ? '' : '${original.sha}.${original.ext}',
              // Where the bytes are arriving and from how many: read from
              // what this device already holds, so asking costs no traffic.
              'lane': p.lane ?? '',
              'holders': p.holders,
              'holding': p.holding,
            }));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Hand a held file to whatever this device uses to view that type. The
    // export runs on a worker isolate straight out of the media store, so a 40 MB video
    // never passes through this call (docs/performance.md §8.9). 1 = the
    // export started; the viewer opening is up to the system.
    final halMediaOpen = WasmFunction(
      (int tokenPtr, int tokenLen) {
        if (tokenLen <= 0) return 0;
        final ref = MediaRef.parse(_readStr(tokenPtr, tokenLen));
        if (ref == null) return 0;
        final archive = mediaArchive();
        if (archive == null || !archive.has(ref.sha256)) return 0;
        final meta = archive.getMeta(ref.sha256);
        unawaited(RnsService.instance
            .openArchivedFile(ref.sha256,
                name: meta?.name ?? '${ref.sha256}.${ref.ext}')
            .catchError((_) => false));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Bytes the wapp already holds (a picture it downloaded) into the archive
    // → wire token: what hal_media_put_file does for a file on disk, without
    // making the wapp find somewhere to write one first. Bounded by the same
    // cap, and the same preview follows.
    final halMediaPutBytes = WasmFunction(
      (int bufPtr, int bufLen, int extPtr, int extLen, int outPtr,
          int outCap) {
        final archive = mediaArchive();
        if (archive == null || bufLen <= 0 || outCap <= 0) return 0;
        if (bufLen > kMediaPutMaxBytes) return 0;
        try {
          final ext = extLen > 0 ? _readStr(extPtr, extLen).toLowerCase() : '';
          final token = archive.putBytes(
              _readBytes(bufPtr, bufLen),
              RegExp(r'^[a-z0-9]{1,18}$').hasMatch(ext) ? ext : 'bin');
          unawaited(
              MediaPreviews.instance.ensureFor(token).catchError((_) => null));
          return _writeStr(outPtr, outCap, token);
        } catch (_) {
          return 0;
        }
      },
      params: [
        ValueTy.i32, ValueTy.i32, ValueTy.i32,
        ValueTy.i32, ValueTy.i32, ValueTy.i32,
      ],
      results: [ValueTy.i32],
    );
    // Import a host file into the archive → wire token.
    final halMediaPutFile = WasmFunction(
      (int pathPtr, int pathLen, int outPtr, int outCap) {
        final archive = mediaArchive();
        if (archive == null || pathLen <= 0 || outCap <= 0) return 0;
        try {
          final path = _readStr(pathPtr, pathLen);
          final f = fs.file(path);
          if (!f.existsSync()) return 0;
          final dot = path.lastIndexOf('.');
          final slash =
              path.lastIndexOf('/') > path.lastIndexOf('\\')
                  ? path.lastIndexOf('/')
                  : path.lastIndexOf('\\');
          final ext = (dot > slash && dot >= 0)
              ? path.substring(dot + 1).toLowerCase()
              : 'bin';
          final name = path.substring(slash + 1);
          // A conversation is not a file server. Above the cap the answer is
          // "share it from a folder", where the bulk lane streams from disk
          // instead of turning the file into a database blob.
          if (f.lengthSync() > kMediaPutMaxBytes) {
            LogService.instance.add(
                'media: $name is larger than ${kMediaPutMaxBytes >> 20} MB — share it from a folder');
            return 0;
          }
          final token = archive.putBytes(
              // arch-ignore: no-blocking-io-on-ui WASI path_open ingest, synchronous by contract
              f.readAsBytesSync(),
              RegExp(r'^[a-z0-9]{1,18}$').hasMatch(ext) ? ext : 'bin',
              name: name);
          // A picture the packet lane cannot carry gets a preview made off the
          // UI isolate, ready for whenever it is shared (§7.7.6).
          unawaited(
              MediaPreviews.instance.ensureFor(token).catchError((_) => null));
          return _writeStr(outPtr, outCap, token);
        } catch (_) {
          return 0;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Update name/description/tags/folder/parent from a JSON object. The host
    // clamps description to 250 chars. 1 = applied.
    final halMediaSetMeta = WasmFunction(
      (int hashPtr, int hashLen, int jsonPtr, int jsonLen) {
        final archive = mediaArchive();
        if (archive == null || hashLen <= 0 || jsonLen <= 0) return 0;
        try {
          final d =
              jsonDecode(_readStr(jsonPtr, jsonLen)) as Map<String, dynamic>;
          archive.updateMeta(
            _readStr(hashPtr, hashLen),
            name: d['name'] as String?,
            description: d['description'] as String?,
            tags: (d['tags'] as List?)?.map((t) => '$t').toList(),
            folder: d['folder'] as String?,
            parent: d['parent'] as String?,
          );
          return 1;
        } catch (_) {
          return 0;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Search the archive: an exact sha256 (token / 43-char b64u / 64-hex)
    // returns that one entry; anything else is a full-text query over
    // name/description/tags/folder/parent. → JSON array of metas.
    final halMediaSearch = WasmFunction(
      (int qPtr, int qLen, int outPtr, int outCap) {
        final archive = mediaArchive();
        if (archive == null || qLen <= 0 || outCap <= 0) return 0;
        final q = _readStr(qPtr, qLen).trim();
        final looksLikeSha =
            RegExp(r'^(file:)?[A-Za-z0-9_-]{43}(\.[a-z0-9]+)?$').hasMatch(q) ||
                RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(q);
        final List<MediaMeta> metas;
        if (looksLikeSha) {
          final one = archive.lookupBySha(q);
          metas = one == null ? const [] : [one];
        } else {
          metas = archive.search(q, limit: 100);
        }
        return _writeStr(
            outPtr, outCap, jsonEncode([for (final m in metas) metaJson(m)]));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Virtual-folder tree: JSON array of {parent, folder, count}.
    final halMediaFolders = WasmFunction(
      (int outPtr, int outCap) {
        final archive = mediaArchive();
        if (archive == null || outCap <= 0) return 0;
        return _writeStr(outPtr, outCap,
            jsonEncode([for (final f in archive.folders()) f.toJson()]));
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Files inside one virtual folder. Input JSON {"parent":..,"folder":..}
    // (empty strings = the uncategorized bucket). → JSON array of metas.
    final halMediaListFolder = WasmFunction(
      (int jsonPtr, int jsonLen, int outPtr, int outCap) {
        final archive = mediaArchive();
        if (archive == null || jsonLen <= 0 || outCap <= 0) return 0;
        try {
          final d =
              jsonDecode(_readStr(jsonPtr, jsonLen)) as Map<String, dynamic>;
          final metas = archive.listByFolder(
              (d['parent'] ?? '').toString(), (d['folder'] ?? '').toString());
          return _writeStr(outPtr, outCap,
              jsonEncode([for (final m in metas) metaJson(m)]));
        } catch (_) {
          return 0;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // ── Mutable folders (IPNS-like) ─────────────────────────────────────────
    // Create a folder: input {"name":..,"desc":..} → folderId hex (or empty).
    final halFolderCreate = WasmFunction(
      (int jsonPtr, int jsonLen, int outPtr, int outCap) {
        if (jsonLen <= 0 || outCap <= 0) return 0;
        try {
          final d =
              jsonDecode(_readStr(jsonPtr, jsonLen)) as Map<String, dynamic>;
          final id = RnsService.instance.folderCreate(
              (d['name'] ?? '').toString(),
              desc: (d['desc'] ?? '').toString());
          return id == null ? 0 : _writeStr(outPtr, outCap, id);
        } catch (_) {
          return 0;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Owned folders → JSON array of {folderId, npub, name}.
    final halFolderList = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        return _writeStr(
            outPtr, outCap, jsonEncode(RnsService.instance.folderList()));
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Apply an edit: folderId + op JSON ({"op":"addFile","x":..} etc). 1=started.
    final halFolderEdit = WasmFunction(
      (int idPtr, int idLen, int jsonPtr, int jsonLen) {
        if (idLen <= 0 || jsonLen <= 0) return 0;
        try {
          final op =
              jsonDecode(_readStr(jsonPtr, jsonLen)) as Map<String, dynamic>;
          RnsService.instance.folderEdit(_readStr(idPtr, idLen), op);
          return 1;
        } catch (_) {
          return 0;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Browse a folder → cached FolderState JSON (refreshes in the background).
    final halFolderBrowse = WasmFunction(
      (int idPtr, int idLen, int outPtr, int outCap) {
        if (idLen <= 0 || outCap <= 0) return 0;
        // Accept "folderId\tsubpath" to browse just one directory level (only
        // the immediate subfolders + files at that path) — keeps the payload
        // and the wapp's work flat regardless of how big the folder is. A bare
        // id (no tab) returns the full state (back-compat).
        final arg = _readStr(idPtr, idLen);
        final tab = arg.indexOf('\t');
        final Map<String, dynamic> out = tab >= 0
            ? RnsService.instance
                .folderBrowseLevel(arg.substring(0, tab), arg.substring(tab + 1))
            : RnsService.instance.folderBrowse(arg);
        return _writeStr(outPtr, outCap, jsonEncode(out));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Folder info + serve statistics (times served, over time) for the info
    // panel → JSON {npub, name, fileCount, totalBytes, serves, last24h, ...}.
    final halFolderStats = WasmFunction(
      (int idPtr, int idLen, int outPtr, int outCap) {
        if (idLen <= 0 || outCap <= 0) return 0;
        return _writeStr(outPtr, outCap,
            jsonEncode(RnsService.instance.folderStats(_readStr(idPtr, idLen))));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Stop sharing an owned disk folder (files on disk are left untouched).
    final halFolderRemove = WasmFunction(
      (int idPtr, int idLen) {
        if (idLen <= 0) return 0;
        RnsService.instance.folderRemove(_readStr(idPtr, idLen));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Open an owned disk folder's directory in the OS file manager (edit on disk).
    final halFolderOpenDir = WasmFunction(
      (int idPtr, int idLen) {
        if (idLen <= 0) return 0;
        return RnsService.instance.folderOpenDir(_readStr(idPtr, idLen)) ? 1 : 0;
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // ── Disk-backed owner folders + consumer downloads ──────────────────────
    // Register an on-disk directory as an owned folder (async). 1 = started;
    // poll hal_folder_owned for the resulting folderId.
    final halFolderAddDisk = WasmFunction(
      (int pPtr, int pLen) {
        if (pLen <= 0) return 0;
        if (!RnsService.instance.foldersReady) return 0; // node not running
        // ignore: discarded_futures
        RnsService.instance.folderAddFromDisk(_readStr(pPtr, pLen));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Re-scan owned disk folders (one if id given, else all). 1 = started.
    final halFolderRescan = WasmFunction(
      (int idPtr, int idLen) {
        // ignore: discarded_futures
        RnsService.instance.folderRescan(idLen > 0 ? _readStr(idPtr, idLen) : null);
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Download from a folder: json {"sha":..,"name":..} or {"all":true}. 1=started.
    final halFolderDownload = WasmFunction(
      (int idPtr, int idLen, int jsonPtr, int jsonLen) {
        if (idLen <= 0 || jsonLen <= 0) return 0;
        try {
          final fid = _readStr(idPtr, idLen);
          final d = jsonDecode(_readStr(jsonPtr, jsonLen)) as Map<String, dynamic>;
          if (d['all'] == true) {
            // ignore: discarded_futures
            RnsService.instance.folderDownloadAll(fid);
          } else {
            final sha = '${d['sha'] ?? ''}';
            if (sha.isEmpty) return 0;
            // ignore: discarded_futures
            RnsService.instance.folderDownloadFile(fid, sha, '${d['name'] ?? sha}');
          }
          return 1;
        } catch (_) {
          return 0;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Toggle auto-sync for a folder (on != 0).
    final halFolderAutosync = WasmFunction(
      (int idPtr, int idLen, int on) {
        if (idLen <= 0) return 0;
        RnsService.instance.setFolderAutoSync(_readStr(idPtr, idLen), on != 0);
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Owned disk folders → JSON [{folderId, dir, files}].
    final halFolderOwned = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        return _writeStr(
            outPtr, outCap, jsonEncode(RnsService.instance.ownedDiskFolders()));
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Folder subscriptions → JSON [{folderId, autoSync, downloaded}].
    final halFolderSubs = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        return _writeStr(outPtr, outCap,
            jsonEncode(RnsService.instance.folderSubscriptions()));
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // 1 when a UI page is attached to this engine, 0 when it is headless (a
    // background service). A wapp uses this to skip rendering into a void: a
    // background engine's ui.* messages are read by nobody, and building them
    // costs main-isolate time (docs/performance.md).
    final halUiAttached = WasmFunction(
      () => headless ? 0 : 1,
      params: [],
      results: [ValueTy.i32],
    );
    // The folder's shareable pointer: ntorrent1… (docs/torrents.md §11) — the
    // folder key plus a few provider hints and the publisher.
    final halFolderLink = WasmFunction(
      (int idPtr, int idLen, int outPtr, int outCap) {
        if (idLen <= 0 || outCap <= 0) return 0;
        return _writeStr(outPtr, outCap,
            RnsService.instance.folderLink(_readStr(idPtr, idLen)));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Who has this folder → JSON [{dest, pubkey, provenance, lastHeardMs, hops,
    // capacity, power, uplink, bwClass, region, radios}], best holder first.
    // Answers from the last snapshot and refreshes in the background (the DHT
    // resolve is async; this HAL is not).
    final halFolderSwarm = WasmFunction(
      (int idPtr, int idLen, int outPtr, int outCap) {
        if (idLen <= 0 || outCap <= 0) return 0;
        return _writeStr(outPtr, outCap,
            jsonEncode(RnsService.instance.folderSwarm(_readStr(idPtr, idLen))));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Open one file of a folder with the system viewer (gallery / PDF reader /
    // installer). arg = "sha\tname". Async: 1 = started. The bytes, when they
    // live in the archive rather than on disk, are exported on a WORKER isolate
    // — a 300MB video must never be pulled through the isolate drawing the UI.
    // ── The listing: data/meta.json (folder_meta.dart) ──────────────────────
    // Read the listing of a folder we own → the meta.json shape.
    final halFolderMetaGet = WasmFunction(
      (int idPtr, int idLen, int outPtr, int outCap) {
        if (idLen <= 0 || outCap <= 0) return 0;
        final m = RnsService.instance.folderMeta(_readStr(idPtr, idLen));
        return _writeStr(outPtr, outCap, jsonEncode(m.toJson()));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Write the listing: rewrites data/meta.json AND rescans, which publishes it
    // as an ordinary file and mirrors title/cat/tags into the signed op-log.
    final halFolderMetaSet = WasmFunction(
      (int idPtr, int idLen, int jsonPtr, int jsonLen) {
        if (idLen <= 0 || jsonLen <= 0) return 0;
        // Parse through FolderMeta: the wapp's JSON is input like any other, and
        // every limit (50/200/10 tags, the category set, no path in a media name)
        // is enforced in ONE place rather than trusted here.
        final meta = FolderMeta.parse(_readStr(jsonPtr, jsonLen));
        // ignore: discarded_futures
        RnsService.instance.folderSetMeta(_readStr(idPtr, idLen), meta);
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Copy a picked file into data/ under its fixed name.
    // arg = "slot\tpath", slot = cover | banner | trailer | gallery. 1 = started.
    final halFolderSetMedia = WasmFunction(
      (int idPtr, int idLen, int argPtr, int argLen) {
        if (idLen <= 0 || argLen <= 0) return 0;
        final arg = _readStr(argPtr, argLen);
        final tab = arg.indexOf('\t');
        if (tab <= 0) return 0;
        // ignore: discarded_futures
        RnsService.instance
            .folderSetMedia(_readStr(idPtr, idLen), arg.substring(0, tab),
                arg.substring(tab + 1))
            .then((name) {
          if (name == null) {
            LogService.instance.add(
                'torrents: that file could not be added to the listing '
                '(wrong type, or over ${kMetaMediaMaxBytes ~/ (1024 * 1024)}MB)');
          }
        });
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // The listing's artwork as media tokens the host can render:
    // {cover:{token,have}, banner:.., trailer:.., gallery:[..]}. Bytes we do not
    // hold are fetched in the background — data/ is small, so the cover of a
    // torrent you have NOT downloaded still fills in.
    final halFolderMedia = WasmFunction(
      (int idPtr, int idLen, int outPtr, int outCap) {
        if (idLen <= 0 || outCap <= 0) return 0;
        return _writeStr(outPtr, outCap,
            jsonEncode(RnsService.instance.folderMediaTokens(_readStr(idPtr, idLen))));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Search the listings this node knows: {q,cat,sort} in →
    // {cats:[{cat,count}], results:[{folderId,title,cat,seeders,size,updated}]}.
    final halFolderSearch = WasmFunction(
      (int qPtr, int qLen, int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final query = qLen > 0 ? _readStr(qPtr, qLen) : '{}';
        return _writeStr(outPtr, outCap,
            jsonEncode(RnsService.instance.folderSearch(query)));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Search folder listings across the MESH as well as the local index —
    // same contract as folder_search, plus `busy` (the mesh fan-out is still
    // in flight; poll again) and a per-row `where`: local | mesh | both.
    final halFolderSearchGlobal = WasmFunction(
      (int qPtr, int qLen, int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final query = qLen > 0 ? _readStr(qPtr, qLen) : '{}';
        return _writeStr(outPtr, outCap,
            jsonEncode(RnsService.instance.folderSearchGlobal(query)));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // The download library: where files live on disk and how they are organized.
    final halFolderDownloadRoot = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        return _writeStr(outPtr, outCap, RnsService.instance.folderDownloadRoot());
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halFolderSetDownloadRoot = WasmFunction(
      (int pPtr, int pLen) {
        if (pLen <= 0) return 0;
        // ignore: discarded_futures
        RnsService.instance.folderSetDownloadRoot(_readStr(pPtr, pLen));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halFolderLibrary = WasmFunction(
      (int relPtr, int relLen, int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final rel = relLen > 0 ? _readStr(relPtr, relLen) : '';
        return _writeStr(outPtr, outCap,
            jsonEncode(RnsService.instance.folderLibraryLevel(rel)));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halFolderMkdir = WasmFunction(
      (int pPtr, int pLen) {
        if (pLen <= 0) return 0;
        // ignore: discarded_futures
        RnsService.instance.folderCreateSubfolder(_readStr(pPtr, pLen));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // arg = "folderId\trelPath" — move a torrent into a subfolder.
    final halFolderMove = WasmFunction(
      (int argPtr, int argLen) {
        if (argLen <= 0) return 0;
        final arg = _readStr(argPtr, argLen);
        final tab = arg.indexOf('\t');
        final fid = tab >= 0 ? arg.substring(0, tab) : arg;
        final rel = tab >= 0 ? arg.substring(tab + 1) : '';
        // ignore: discarded_futures
        RnsService.instance.folderMove(fid, rel);
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halFolderOpenFile = WasmFunction(
      (int idPtr, int idLen, int argPtr, int argLen) {
        if (idLen <= 0 || argLen <= 0) return 0;
        final arg = _readStr(argPtr, argLen);
        final tab = arg.indexOf('\t');
        final sha = tab >= 0 ? arg.substring(0, tab) : arg;
        final name = tab >= 0 ? arg.substring(tab + 1) : '';
        if (sha.isEmpty) return 0;
        // ignore: discarded_futures
        RnsService.instance
            .folderOpenFile(_readStr(idPtr, idLen), sha, name: name)
            .then((ok) {
          if (!ok) {
            LogService.instance.add(
                'torrents: could not open $name — not downloaded, or no app '
                'on this device opens that type');
          }
        });
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Pin/unpin: keep a full copy of the folder and tell the directories.
    final halFolderPin = WasmFunction(
      (int idPtr, int idLen, int on) {
        if (idLen <= 0) return 0;
        RnsService.instance.folderPin(_readStr(idPtr, idLen), on != 0);
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Device-local popularity over months → JSON {folderId, months:[{ym,
    // seeders, leechers}]}. Kept on this device only, never in the folder.
    final halFolderPopularity = WasmFunction(
      (int idPtr, int idLen, int outPtr, int outCap) {
        if (idLen <= 0 || outCap <= 0) return 0;
        return _writeStr(outPtr, outCap,
            jsonEncode(RnsService.instance.folderPopularity(_readStr(idPtr, idLen))));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Enable/disable pulling owner updates for a folder (on == 0 freezes it at
    // the held version; on != 0 resumes following changes).
    final halFolderSetUpdates = WasmFunction(
      (int idPtr, int idLen, int on) {
        if (idLen <= 0) return 0;
        RnsService.instance.folderSetUpdates(_readStr(idPtr, idLen), on != 0);
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Whether a folder currently follows owner updates: 1 = updates on (default),
    // 0 = frozen.
    final halFolderUpdates = WasmFunction(
      (int idPtr, int idLen) {
        if (idLen <= 0) return 1;
        return RnsService.instance.folderGetUpdates(_readStr(idPtr, idLen))
            ? 1
            : 0;
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // List a real directory (for the in-app folder browser): JSON
    // [{"name","path","dir"}], directories first. Subject to OS file access.
    final halFsListdir = WasmFunction(
      (int pPtr, int pLen, int outPtr, int outCap) {
        if (pLen <= 0 || outCap <= 0) return 0;
        try {
          final dir = fs.directory(_readStr(pPtr, pLen));
          if (!dir.existsSync()) return 0;
          final items = <Map<String, dynamic>>[];
          for (final e in dir.listSync(followLinks: false)) {
            items.add({
              'name': e.path.split(pathSeparator).last,
              'path': e.path,
              'dir': e is Directory,
            });
          }
          items.sort((a, b) {
            final d = (b['dir'] == true ? 1 : 0) - (a['dir'] == true ? 1 : 0);
            return d != 0 ? d : (a['name'] as String).compareTo(b['name'] as String);
          });
          return _writeStr(outPtr, outCap, jsonEncode(items));
        } catch (_) {
          return 0;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Request broad file access (Android all-files). 1 = granted/not-needed.
    // Fire-and-forget (opens the system screen on Android); poll fs_listdir.
    final halStorageRequest = WasmFunction(
      (int _) {
        // ignore: discarded_futures
        AndroidPermissionsService.instance.requestAllFilesAccess();
        return 1;
      },
      params: [ValueTy.i32],
      results: [ValueTy.i32],
    );
    // A sensible starting directory for the in-app browser: the user's primary
    // storage on Android (/storage/emulated/0), else the home dir on desktop.
    final halFsHome = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        var root = '/';
        try {
          if (Platform.isAndroid) {
            for (final c in const ['/storage/emulated/0', '/sdcard']) {
              if (fs.directory(c).existsSync()) { root = c; break; }
            }
          } else {
            final h = platform.homeDir();
            root = (h != null && h.isNotEmpty && fs.directory(h).existsSync())
                ? h
                : fs.currentDirectory.path;
          }
        } catch (_) {}
        return _writeStr(outPtr, outCap, root);
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halMediaDelete = WasmFunction(
      (int hashPtr, int hashLen) {
        if (hashLen <= 0) return 0;
        mediaArchive()?.delete(_readStr(hashPtr, hashLen));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halMediaStats = WasmFunction(
      (int outPtr, int outCap) {
        final archive = mediaArchive();
        if (archive == null || outCap <= 0) return 0;
        final s = archive.stats();
        return _writeStr(
            outPtr,
            outCap,
            jsonEncode({
              'count': s.count,
              'bytes': s.totalBytes,
              'screenshots': s.screenshotCount
            }));
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Apply a sharing-control JSON: {"server":bool, "port":n, "uploads":bool,
    // "seed":bool}. Long-running work continues in the background; the wapp
    // polls hal_share_status. 1 = accepted.
    final halShareCtl = WasmFunction(
      (int jsonPtr, int jsonLen) {
        final archive = mediaArchive();
        if (archive == null || jsonLen <= 0) return 0;
        try {
          final d =
              jsonDecode(_readStr(jsonPtr, jsonLen)) as Map<String, dynamic>;
          final prefs = PreferencesService.instanceSync;
          if (d['uploads'] is bool) {
            BlossomServer.instance.uploadsEnabled = d['uploads'] as bool;
          }
          if (d['server'] is bool) {
            if (d['server'] as bool) {
              BlossomServer.instance
                  .start(archive, port: (d['port'] as num?)?.toInt());
            } else {
              BlossomServer.instance.stop();
            }
          }
          if (d['seed'] is bool && prefs != null) {
            TorrentService.instance.configure(
                archive, wappsDataStorage(prefs).getAbsolutePath('share'));
            if (d['seed'] as bool) {
              TorrentService.instance.seedAll();
            } else {
              TorrentService.instance.stop();
            }
          }
          return 1;
        } catch (_) {
          return 0;
        }
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Sharing status snapshot → JSON {server:{...}, torrents:[...]}.
    final halShareStatus = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final b = BlossomServer.instance;
        return _writeStr(
            outPtr,
            outCap,
            jsonEncode({
              'server': {
                'running': b.running,
                'port': b.port,
                'url': b.lanUrl ?? '',
                'uploads': b.uploadsEnabled,
                'requests': b.requests,
                'bytes': b.bytesServed,
              },
              'torrents': TorrentService.instance.status(),
            }));
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Routine LAN Blossom scan (driven by the Files wapp on a timer): probe the
    // local network for XPRS Blossom servers and refresh the cached directory.
    // Media resolution then queries those KNOWN servers for a hash without
    // re-scanning. Returns the current reachable-server count; writes their
    // base URLs as a JSON array to [out]. Fire-and-forget scan (re-entrant-safe).
    final halLanScan = WasmFunction(
      (int outPtr, int outCap) {
        BlossomServer.discoverLan(); // async; refreshes the directory
        final servers = BlossomServer.knownServers();
        if (outCap > 0) _writeStr(outPtr, outCap, jsonEncode(servers));
        return servers.length;
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Fetch a file by its token: scan the LAN for a Blossom peer that has it
    // (the Blossom path is for nearby devices), then fall back to the
    // BitTorrent swarm via any recorded infohash. Fire-and-forget; the wapp
    // re-lists once the bytes land.
    final halMediaFetch = WasmFunction(
      (int tokenPtr, int tokenLen) {
        final archive = mediaArchive();
        final prefs = PreferencesService.instanceSync;
        if (archive == null || tokenLen <= 0) return 0;
        final ref = MediaRef.parse(_readStr(tokenPtr, tokenLen));
        if (ref == null) return 0;
        if (archive.has(ref.sha256)) return 1;
        if (prefs != null) {
          TorrentService.instance.configure(
              archive, wappsDataStorage(prefs).getAbsolutePath('share'));
        }
        // The core's one door: it checks the store, picks the lane by size and
        // by what reaches a holder, and reports progress. A wapp asking for a
        // file used to get a strictly worse resolver than a Flutter widget
        // asking for the same file — a LAN scan and the swarm, with no
        // Reticulum, no packet lane and no bulk lane. Asking is a capability;
        // choosing the lane is not (docs/architecture.md §3).
        unawaited(
            MediaFetch.instance.want(ref, userTapped: true).catchError((_) => false));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Fetch from a magnet: link (the cross-internet path — a user shares a
    // magnet, we join the swarm). [expected] is the file:token to verify the
    // content against (may be empty). Fire-and-forget.
    final halMediaFetchMagnet = WasmFunction(
      (int magPtr, int magLen, int expPtr, int expLen) {
        final archive = mediaArchive();
        final prefs = PreferencesService.instanceSync;
        if (archive == null || magLen <= 0) return 0;
        final magnet = _readStr(magPtr, magLen);
        final ih = TorrentService.infohashFromMagnet(magnet);
        if (ih == null) return 0;
        final ref = expLen > 0 ? MediaRef.parse(_readStr(expPtr, expLen)) : null;
        if (prefs != null) {
          TorrentService.instance.configure(
              archive, wappsDataStorage(prefs).getAbsolutePath('share'));
        }
        TorrentService.instance.fetch(ih,
            expectedSha256: ref?.sha256, ext: ref?.ext ?? 'bin');
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Record a source for a hash: kind = blossom|infohash|callsign.
    final halMediaAddSource = WasmFunction(
      (int tokenPtr, int tokenLen, int kindPtr, int kindLen, int valPtr,
          int valLen) {
        final archive = mediaArchive();
        if (archive == null || tokenLen <= 0 || kindLen <= 0 || valLen <= 0) {
          return 0;
        }
        archive.addSource(_readStr(tokenPtr, tokenLen),
            _readStr(kindPtr, kindLen), _readStr(valPtr, valLen));
        return 1;
      },
      params: [
        ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32,
        ValueTy.i32
      ],
      results: [ValueTy.i32],
    );
    // A shareable magnet: link for an archived token (xt + name + trackers) —
    // the reference a user hands to someone on another network. Built async
    // and cached; returns 0 until ready, then the magnet on a later call.
    final halMediaMagnet = WasmFunction(
      (int tokenPtr, int tokenLen, int outPtr, int outCap) {
        final archive = mediaArchive();
        final prefs = PreferencesService.instanceSync;
        if (archive == null || prefs == null || tokenLen <= 0 || outCap <= 0) {
          return 0;
        }
        final token = _readStr(tokenPtr, tokenLen);
        TorrentService.instance.configure(
            archive, wappsDataStorage(prefs).getAbsolutePath('share'));
        final cached = _magnetCache[token];
        if (cached != null) return _writeStr(outPtr, outCap, cached);
        TorrentService.instance.magnetOf(token).then((m) {
          if (m != null) _magnetCache[token] = m;
        });
        return 0;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // The deterministic torrent infohash (40-hex) for an archived token — the
    // sender appends this to the share message so the receiver can join the
    // swarm. Built async + cached; 0 until ready, then the hex on a later call.
    final halMediaInfohash = WasmFunction(
      (int tokenPtr, int tokenLen, int outPtr, int outCap) {
        final archive = mediaArchive();
        final prefs = PreferencesService.instanceSync;
        if (archive == null || prefs == null || tokenLen <= 0 || outCap <= 0) {
          return 0;
        }
        final token = _readStr(tokenPtr, tokenLen);
        TorrentService.instance.configure(
            archive, wappsDataStorage(prefs).getAbsolutePath('share'));
        // Sharing a file means we should be reachable both ways: in the swarm
        // (so off-network peers can fetch via the infohash) AND on the LAN (so
        // same-network peers can fetch the hash over Blossom without any address
        // on the air). start() is idempotent.
        BlossomServer.instance.start(archive);
        final cached = _infohashCache[token];
        if (cached != null) return _writeStr(outPtr, outCap, cached);
        // Seed (not just compute): appending ih: to a share message only helps
        // the receiver if we're actually in the swarm. seed() is idempotent and
        // returns the same deterministic infohash.
        TorrentService.instance.seed(token).then((ih) {
          if (ih != null) _infohashCache[token] = ih;
        });
        return 0;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );

    // Verify a base85 signature against a base64url x-only pubkey. 1 = valid.
    final halVerify = WasmFunction(
      (int pubPtr, int pubLen, int msgPtr, int msgLen, int sigPtr, int sigLen) {
        if (pubLen <= 0 || msgLen <= 0 || sigLen <= 0) return 0;
        final ok = _verifyMessage(_readStr(pubPtr, pubLen),
            _readBytes(msgPtr, msgLen), _readStr(sigPtr, sigLen));
        return ok ? 1 : 0;
      },
      params: [
        ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32,
        ValueTy.i32
      ],
      results: [ValueTy.i32],
    );
    final halHeapFree = WasmFunction(() => 1024 * 1024,
        params: [], results: [ValueTy.i32]);
    final halTimeMs = WasmFunction(
      () => _stopwatch.elapsedMilliseconds,
      params: [], results: [ValueTy.i64],
    );
    final halTimeEpoch = WasmFunction(
      () => DateTime.now().millisecondsSinceEpoch ~/ 1000,
      params: [], results: [ValueTy.i64],
    );
    // Minutes EAST of UTC for this device, right now (so DST is included:
    // +120 in CEST, +60 in CET). A wapp stamps and ships UTC epochs — that is
    // the only sane thing to put on a wire between two phones in different
    // zones — but it has no way to render one as a wall clock without this.
    // Without it every message read two hours early on a CEST phone.
    final halTimeUtcOffset = WasmFunction(
      () => DateTime.now().timeZoneOffset.inMinutes,
      params: [], results: [ValueTy.i32],
    );
    final halLog = WasmFunction.voidReturn(
      (int level, int ptr, int len) {
        logs.add(WappLogEntry(level, _readStr(ptr, len)));
        onLog?.call();
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
    );
    final halYield = WasmFunction.voidReturn(
      () {}, params: [],
    );

    // ── KV HAL ──

    final halKvGet = WasmFunction(
      (int kPtr, int kLen, int vPtr, int vLen) {
        final key = _readStr(kPtr, kLen);
        final val = _kv[key];
        if (val == null) return 0;
        final n = val.length < vLen ? val.length : vLen;
        final mem = _memory!.view;
        for (var i = 0; i < n; i++) mem[vPtr + i] = val[i];
        return n;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halKvSet = WasmFunction(
      (int kPtr, int kLen, int vPtr, int vLen) {
        final key = _readStr(kPtr, kLen);
        final mem = _memory!.view;
        _kv[key] = Uint8List.fromList(mem.buffer.asUint8List(vPtr, vLen));
        _kvDeleted.remove(key);
        _kvWritten.add(key);
        _saveKv();
        return 0;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halKvDelete = WasmFunction(
      (int kPtr, int kLen) {
        final key = _readStr(kPtr, kLen);
        final removed = _kv.remove(key) != null;
        if (removed) {
          _kvDeleted.add(key);
          _saveKv();
        }
        return removed ? 0 : -1;
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halKvList = WasmFunction(
      (int pPtr, int pLen, int bPtr, int bLen) {
        final prefix = _readStr(pPtr, pLen);
        final keys = _kv.keys.where((k) => k.startsWith(prefix)).toList();
        var offset = 0, count = 0;
        final mem = _memory!.view;
        for (final key in keys) {
          final kb = key.codeUnits;
          if (offset + kb.length + 1 > bLen) break;
          for (var i = 0; i < kb.length; i++) mem[bPtr + offset + i] = kb[i];
          offset += kb.length;
          mem[bPtr + offset] = 0;
          offset++;
          count++;
        }
        return count;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halKvExists = WasmFunction(
      (int kPtr, int kLen) => _kv.containsKey(_readStr(kPtr, kLen)) ? 1 : 0,
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halKvSize = WasmFunction(
      (int kPtr, int kLen) {
        final val = _kv[_readStr(kPtr, kLen)];
        return val?.length ?? 0;
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );

    // ── i18n HAL ──
    //
    // Look up a translation key in the wapp's loaded [_i18n]
    // context. Returns the number of bytes written. Zero means
    // "not found" (empty buffer is OK for the caller) — the
    // wapp's C code is expected to fall back to its hard-coded
    // literal in that case. See docs/plan/wapp-i18n.md for the
    // resolution rules.
    final halI18nGet = WasmFunction(
      (int kPtr, int kLen, int oPtr, int oCap) {
        final key = _readStr(kPtr, kLen);
        // Use resolve() so the key's `@` sentinel is stripped if
        // the wapp happens to pass `@foo.bar` instead of `foo.bar`.
        final raw = key.startsWith('@') ? key : '@$key';
        final value = _i18n.resolve(raw);
        // If the lookup missed, resolve() returns the bare key —
        // detect that and report zero so the wapp falls back to
        // its literal instead of writing "foo.bar" into the UI.
        if (value == key || value == raw.substring(1)) return 0;
        final bytes = utf8.encode(value);
        final n = bytes.length < oCap ? bytes.length : oCap;
        final mem = _memory!.view;
        for (var i = 0; i < n; i++) mem[oPtr + i] = bytes[i];
        return n;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );

    // ── Message HAL ──

    final halMsgAvailable = WasmFunction(
      // Bytes, as the writer will produce them — not UTF-16 units.
      () => _inbox.isEmpty ? 0 : utf8.encode(_inbox.first).length,
      params: [], results: [ValueTy.i32],
    );
    final halMsgRecv = WasmFunction(
      (int ptr, int len) {
        if (_inbox.isEmpty) return 0;
        return _writeStr(ptr, len, _inbox.removeAt(0));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halMsgSend = WasmFunction.voidReturn(
      (int ptr, int len) {
        _outbox.add(_readStr(ptr, len));
        onOutbox?.call();
      },
      params: [ValueTy.i32, ValueTy.i32],
    );

    // ── Event HAL (cross-wapp pub/sub via WappEventBroker) ──

    final halEventSubscribe = WasmFunction(
      (int tPtr, int tLen) {
        final topic = _readStr(tPtr, tLen);
        if (maySubscribe != null && !maySubscribe!(topic)) return -1;
        return WappEventBroker.instance.subscribe(engineId, topic);
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halEventUnsubscribe = WasmFunction(
      (int tPtr, int tLen) => WappEventBroker.instance
          .unsubscribe(engineId, _readStr(tPtr, tLen)),
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halEventPublish = WasmFunction(
      (int tPtr, int tLen, int dPtr, int dLen) =>
          WappEventBroker.instance.publish(
        engineId,
        _readStr(tPtr, tLen),
        _readStr(dPtr, dLen),
      ),
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halEventAvailable = WasmFunction(
      () => WappEventBroker.instance.availableSize(engineId),
      params: [],
      results: [ValueTy.i32],
    );
    final halEventRecv = WasmFunction(
      (int tPtr, int tLen, int dPtr, int dLen) {
        final ev = WappEventBroker.instance.recv(engineId);
        if (ev == null) return 0;
        // Null-terminate both buffers so C wapps can read them with
        // strlen(). Reserve one byte of each buffer for the null.
        final tWritten = _writeStr(tPtr, tLen - 1, ev.topic);
        _memory!.view[tPtr + tWritten] = 0;
        final dWritten = _writeStr(dPtr, dLen - 1, ev.data);
        _memory!.view[dPtr + dWritten] = 0;
        // Return value is bytes written to the DATA buffer, not
        // counting the null terminator — matches hal_msg_recv.
        return dWritten;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );

    // ── Process HAL (host subprocess, no sandbox) ──
    //
    // Async polling, mirroring hal_http_*: exec spawns and returns a
    // handle immediately; the wapp polls hal_process_poll until done,
    // drains stdout/stderr at any time, then frees. Full host trust —
    // a wapp must declare the "process" permission to import these, and
    // the engine only binds imports the module actually declares.

    final halProcessExec = WasmFunction(
      (int argvPtr, int argvLen, int cwdPtr, int cwdLen) {
        final argvJson = _readStr(argvPtr, argvLen);
        final cwd = cwdLen > 0 ? _readStr(cwdPtr, cwdLen) : null;
        List<String> argv;
        try {
          final parsed = jsonDecode(argvJson);
          if (parsed is! List || parsed.isEmpty) return -1;
          argv = parsed.map((e) => e.toString()).toList();
        } catch (_) {
          return -1;
        }
        final h = _nextProcHandle++;
        final s = _WappProcState();
        _procs[h] = s;
        // Spawn asynchronously — return the handle immediately so the
        // wapp can poll on the next tick.
        Process.start(
          argv.first,
          argv.skip(1).toList(),
          workingDirectory: (cwd != null && cwd.isNotEmpty) ? cwd : null,
          runInShell: false,
        ).then((p) {
          s.proc = p;
          s.stdoutSub = p.stdout.listen(s.stdoutBuf.addAll);
          s.stderrSub = p.stderr.listen(s.stderrBuf.addAll);
          p.exitCode.then((c) => s.exitCode = c);
        }).catchError((Object e) {
          // Spawn failed (binary missing, permission, etc). Mark the
          // entry as exited 127 so the wapp's poll loop ends cleanly,
          // and stash the error in stderr so it can be surfaced.
          s.exitCode = 127;
          s.stderrBuf.addAll(utf8.encode('$e\n'));
        });
        return h;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halProcessPoll = WasmFunction(
      (int h) {
        final s = _procs[h];
        if (s == null) return -1;
        return s.exitCode == null ? 0 : 1;
      },
      params: [ValueTy.i32], results: [ValueTy.i32],
    );
    final halProcessExitCode = WasmFunction(
      (int h) {
        final s = _procs[h];
        if (s == null) return -1;
        return s.exitCode ?? -1;
      },
      params: [ValueTy.i32], results: [ValueTy.i32],
    );
    int drainBuf(List<int> buf, int bufPtr, int bufLen) {
      final n = buf.length < bufLen ? buf.length : bufLen;
      if (n == 0) return 0;
      final mem = _memory!.view;
      for (var i = 0; i < n; i++) mem[bufPtr + i] = buf[i];
      buf.removeRange(0, n);
      return n;
    }
    final halProcessReadStdout = WasmFunction(
      (int h, int bufPtr, int bufLen) {
        final s = _procs[h];
        if (s == null) return 0;
        return drainBuf(s.stdoutBuf, bufPtr, bufLen);
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halProcessReadStderr = WasmFunction(
      (int h, int bufPtr, int bufLen) {
        final s = _procs[h];
        if (s == null) return 0;
        return drainBuf(s.stderrBuf, bufPtr, bufLen);
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halProcessFree = WasmFunction.voidReturn(
      (int h) {
        final s = _procs.remove(h);
        if (s == null) return;
        s.stdoutSub?.cancel();
        s.stderrSub?.cancel();
        if (s.exitCode == null) {
          try { s.proc?.kill(); } catch (_) {}
        }
      },
      params: [ValueTy.i32],
    );

    // ── HTTP HAL (host internet, backed by HttpTransport) ──
    //
    // Async polling, same shape as the process HAL: request spawns and
    // returns a handle immediately; the wapp polls hal_http_poll until
    // done (0 = pending, 1 = done, <0 = unknown handle / transport
    // failure), reads the status with hal_http_status, drains the body
    // with hal_http_read_response (repeatable — advances an internal
    // offset), then frees. Used by the Wapp Store to GET its catalog
    // index.json from a remote repo. method: 0=GET 1=POST 2=PUT 3=DELETE.
    final halHttpRequest = WasmFunction(
      (int method, int urlPtr, int urlLen, int bodyPtr, int bodyLen) {
        final url = _readStr(urlPtr, urlLen);
        if (url.isEmpty) return -1;
        final body = bodyLen > 0 ? _readStr(bodyPtr, bodyLen) : null;
        final Uri uri;
        try {
          uri = Uri.parse(url);
        } catch (_) {
          return -1;
        }
        final h = _nextHttpHandle++;
        final s = _WappHttpState();
        _https[h] = s;
        _httpStart(s, method, uri,
            // What http.post set for a String body before: unchanged for
            // the wapps already using this call.
            headers: body == null
                ? null
                : const {'content-type': 'text/plain; charset=utf-8'},
            body: body == null ? null : utf8.encode(body),
            timeout: const Duration(seconds: 30));
        return h;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_http_request2: the same request with the wapp's headers
    // ("Name: value" lines), a byte body and its own timeout. An API that
    // takes its key in a header (every AI service does) and answers
    // slowly is reachable only this way. Polled and read like the above.
    // hal_link_card(url, url_len) -> id: a link card for [url], made by the
    // core (xprs_link_cards_io.dart: the page, its head read, its picture as
    // the small preview that travels), the same maker the server edition
    // answers the web chat page with. Answered, not polled: the wapp is
    // handed {"type":"link.card.done","id":N,"result":{...}} and woken, the
    // result being the `link.card` answer ({ok:true,url,title,...} or
    // {ok:false,error}). The Link cards wapp is its one caller.
    final halLinkCard = WasmFunction(
      (int urlPtr, int urlLen) {
        final url = _readStr(urlPtr, urlLen);
        final id = ++_linkCardSeq;
        xprsLinkCardJson(url).then((r) {
          if (!_loaded) return;
          sendMessage(jsonEncode({'type': 'link.card.done', 'id': id, 'result': r}));
          handleEvent();
        });
        return id;
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );

    final halHttpRequest2 = WasmFunction(
      (int method, int urlPtr, int urlLen, int hdrPtr, int hdrLen,
          int bodyPtr, int bodyLen, int timeoutMs) {
        final url = _readStr(urlPtr, urlLen);
        if (url.isEmpty) return -1;
        final Uri uri;
        try {
          uri = Uri.parse(url);
        } catch (_) {
          return -1;
        }
        final headers = <String, String>{};
        if (hdrLen > 0) {
          for (final line in _readStr(hdrPtr, hdrLen).split('\n')) {
            final i = line.indexOf(':');
            if (i <= 0) continue;
            headers[line.substring(0, i).trim()] =
                line.substring(i + 1).trim();
          }
        }
        final h = _nextHttpHandle++;
        final s = _WappHttpState();
        _https[h] = s;
        // 1 s to 10 min; 0 means the default of 30 s.
        final ms = timeoutMs <= 0 ? 30000 : timeoutMs.clamp(1000, 600000);
        _httpStart(s, method, uri,
            headers: headers,
            body: bodyLen > 0 ? _readBytes(bodyPtr, bodyLen) : null,
            timeout: Duration(milliseconds: ms),
            wakeHandle: h);
        return h;
      },
      params: [
        ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32,
        ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32,
      ],
      results: [ValueTy.i32],
    );
    final halHttpPoll = WasmFunction(
      (int h) {
        final s = _https[h];
        if (s == null) return -1;
        if (!s.done) return 0; // pending
        return s.failed ? -1 : 1; // transport failure vs. got a response
      },
      params: [ValueTy.i32], results: [ValueTy.i32],
    );
    final halHttpStatus = WasmFunction(
      (int h) {
        final s = _https[h];
        if (s == null) return -1;
        return s.status;
      },
      params: [ValueTy.i32], results: [ValueTy.i32],
    );
    final halHttpReadResponse = WasmFunction(
      (int h, int bufPtr, int bufLen) {
        final s = _https[h];
        if (s == null || !s.done || s.failed) return 0;
        final remaining = s.body.length - s.readOffset;
        if (remaining <= 0 || bufLen <= 0) return 0;
        final n = remaining < bufLen ? remaining : bufLen;
        final mem = _memory!.view;
        for (var i = 0; i < n; i++) mem[bufPtr + i] = s.body[s.readOffset + i];
        s.readOffset += n;
        return n;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halHttpFree = WasmFunction.voidReturn(
      (int h) { _https.remove(h); },
      params: [ValueTy.i32],
    );

    // ── Streaming HTTP HAL (online radio) ──
    // A long-lived GET whose bytes flow in over time (https + redirects + ICY
    // metadata handled here). The wapp reads chunks with hal_http_stream_read
    // and decodes incrementally; hal_http_stream_meta returns the StreamTitle.
    final halHttpStreamOpen = WasmFunction(
      (int urlPtr, int urlLen) {
        final url = _readStr(urlPtr, urlLen);
        if (url.isEmpty) return -1;
        final Uri uri;
        try { uri = Uri.parse(url); } catch (_) { return -1; }
        final h = _nextStreamHandle++;
        final s = _WappStreamState();
        _streams[h] = s;
        final client = HttpClient()
          ..connectionTimeout = const Duration(seconds: 20)
          ..autoUncompress = false;
        client.getUrl(uri).then((req) {
          req.headers.set('Icy-MetaData', '1');
          req.headers.set('User-Agent', 'XPRS/1.0');
          return req.close();
        }).then((resp) {
          final mi = resp.headers.value('icy-metaint');
          if (mi != null) s.icyMetaInt = int.tryParse(mi) ?? 0;
          s.state = 1;
          s.sub = resp.listen(
            s.ingest,
            onDone: () { s.state = 2; client.close(force: true); },
            onError: (Object _) { s.state = 2; client.close(force: true); },
            cancelOnError: true,
          );
        }).catchError((Object _) {
          s.state = 2;
          client.close(force: true);
        });
        return h;
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halHttpStreamRead = WasmFunction(
      (int h, int bufPtr, int bufLen) {
        final s = _streams[h];
        if (s == null) return -1;
        if (s.rxBuf.isEmpty) return s.state == 2 ? -1 : 0; // -1 closed, 0 wait
        if (bufLen <= 0) return 0;
        final n = s.rxBuf.length < bufLen ? s.rxBuf.length : bufLen;
        final mem = _memory!.view;
        for (var i = 0; i < n; i++) mem[bufPtr + i] = s.rxBuf[i];
        s.rxBuf.removeRange(0, n);
        return n;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halHttpStreamMeta = WasmFunction(
      (int h, int bufPtr, int bufLen) {
        final s = _streams[h];
        if (s == null || s.title.isEmpty || bufLen <= 0) return 0;
        return _writeStr(bufPtr, bufLen, s.title);
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halHttpStreamClose = WasmFunction.voidReturn(
      (int h) {
        final s = _streams.remove(h);
        s?.sub?.cancel();
      },
      params: [ValueTy.i32],
    );

    // ── File HAL (host filesystem, no sandbox) ──
    //
    // Absolute paths, full filesystem access — same trust model as
    // hal_process_exec. Reads slurp the whole file at open; writes
    // accumulate and flush at close. Parent dirs are created on
    // write/append open so wapps don't need a separate mkdir.

    final halFileOpen = WasmFunction(
      (int pathPtr, int pathLen, int mode) {
        final path = _readStr(pathPtr, pathLen);
        if (path.isEmpty || mode < 0 || mode > 2) return -1;
        final s = _WappFileState(path: path, mode: mode);
        // Paths inside an encrypted profile are served from profile.ear
        // instead of the raw filesystem (docs/plan-encrypted-storage.md).
        final enc = EncryptedProfileStorage.routeAbsolutePath(path);
        if (mode == 0) {
          try {
            s.readBuf = enc != null
                ? enc.storage.readBytesSync(enc.rel)
                // arch-ignore: no-blocking-io-on-ui WASI fd_read is a synchronous contract — a wasm import cannot await
                : fs.file(path).readAsBytesSync();
            if (s.readBuf == null) return -1;
          } catch (_) {
            return -1;
          }
        } else if (enc == null) {
          try {
            final parent = fs.file(path).parent;
            if (!parent.existsSync()) parent.createSync(recursive: true);
          } catch (_) {
            return -1;
          }
        }
        final h = _nextFileHandle++;
        _files[h] = s;
        return h;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halFileRead = WasmFunction(
      (int h, int bufPtr, int bufLen) {
        final s = _files[h];
        if (s == null || s.mode != 0) return -1;
        final buf = s.readBuf;
        if (buf == null) return -1;
        final remain = buf.length - s.readOffset;
        if (remain <= 0) return 0;
        final n = remain < bufLen ? remain : bufLen;
        final mem = _memory!.view;
        for (var i = 0; i < n; i++) {
          mem[bufPtr + i] = buf[s.readOffset + i];
        }
        s.readOffset += n;
        return n;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halFileWrite = WasmFunction(
      (int h, int bufPtr, int bufLen) {
        final s = _files[h];
        if (s == null || s.mode == 0) return -1;
        if (bufLen <= 0) return 0;
        final mem = _memory!.view;
        for (var i = 0; i < bufLen; i++) {
          s.writeBuf.add(mem[bufPtr + i]);
        }
        return bufLen;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halFileClose = WasmFunction.voidReturn(
      (int h) {
        final s = _files.remove(h);
        if (s == null) return;
        _flushWappFile(s);
      },
      params: [ValueTy.i32],
    );

    // ── Socket HAL (raw TCP, host network, no sandbox) ──
    //
    // Abstracts dart:io Socket behind the wasm ABI so any wapp can open a
    // TCP connection (e.g. APRS-IS). Async, mirroring hal_process_*:
    // `open` kicks off Socket.connect and returns a handle immediately;
    // the wapp polls `status` until it reports open, then send/recv.
    // Inbound bytes buffer in rxBuf and are drained by `recv`.

    final halSocketOpen = WasmFunction(
      (int hostPtr, int hostLen, int port) {
        final host = _readStr(hostPtr, hostLen);
        if (host.isEmpty || port <= 0 || port > 65535) return -1;
        final key = '$host:$port';
        // Reuse the live shared connection to this server if one exists; a dead
        // one (state 2) was unregistered on drop, so a fresh connect happens.
        var sh = _sharedSockets[key];
        if (sh == null) {
          sh = _SharedSocket(key);
          _sharedSockets[key] = sh;
          final created = sh;
          Socket.connect(host, port, timeout: const Duration(seconds: 15))
              .then((sock) {
            created.socket = sock;
            created.state = 1;
            created.sub = sock.listen(
              created.fanOut,
              onDone: () {
                created.state = 2;
                _sharedSockets.remove(created.key); // next open reconnects fresh
              },
              onError: (_) {
                created.state = 2;
                _sharedSockets.remove(created.key);
              },
              cancelOnError: true,
            );
          }).catchError((_) {
            created.state = 2;
            _sharedSockets.remove(created.key);
          });
        }
        final view = _WappSocketState()..shared = sh;
        sh.views.add(view);
        final h = _nextSocketHandle++;
        _sockets[h] = view;
        return h;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halSocketStatus = WasmFunction(
      (int h) => _sockets[h]?.state ?? 2,
      params: [ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halSocketSend = WasmFunction(
      (int h, int bufPtr, int bufLen) {
        final sh = _sockets[h]?.shared;
        if (sh == null || sh.state != 1 || sh.socket == null) return -1;
        if (bufLen <= 0) return 0;
        final mem = _memory!.view;
        final out = List<int>.generate(bufLen, (i) => mem[bufPtr + i]);
        // Suppress duplicate APRS-IS logins on the shared connection: the first
        // engine's "user <call> pass ..." authenticates the single connection;
        // any other engine's login for the same connection is dropped (pretend
        // sent) so the server never sees two logins for one callsign and kicks
        // us into a reconnect war. Beacons/messages/acks all pass through.
        if (out.length >= 5 &&
            out[0] == 0x75 && out[1] == 0x73 && out[2] == 0x65 &&
            out[3] == 0x72 && out[4] == 0x20) { // "user "
          if (sh.loginSent) return bufLen;
          sh.loginSent = true;
        }
        try {
          sh.socket!.add(out);
          return bufLen;
        } catch (_) {
          sh.state = 2;
          _sharedSockets.remove(sh.key);
          return -1;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halSocketRecv = WasmFunction(
      (int h, int bufPtr, int bufLen) {
        final s = _sockets[h];
        if (s == null) return 0;
        return drainBuf(s.rxBuf, bufPtr, bufLen);
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halSocketClose = WasmFunction.voidReturn(
      (int h) => _closeSocketHandle(h),
      params: [ValueTy.i32],
    );

    // ── Synchronous socket HAL (blocking; for the test runner) ──
    //
    // The wasm test runner (module_run_tests) is one synchronous call —
    // it can't await the async hal_socket_* above. These blocking
    // variants (backed by RawSynchronousSocket) let a test connect,
    // write, and drain bytes within that single call: connect blocks,
    // `avail` reports kernel-buffered bytes without blocking, and `read`
    // only pulls what's already there. A test loop bounded by
    // hal_time_ms() spins while the kernel fills the socket. Blocks the
    // calling isolate — fine for a one-shot, headless test engine.

    final halSocketOpenSync = WasmFunction(
      (int hostPtr, int hostLen, int port) {
        final host = _readStr(hostPtr, hostLen);
        if (host.isEmpty || port <= 0 || port > 65535) return -1;
        try {
          final sock = RawSynchronousSocket.connectSync(host, port);
          final h = _nextSyncSocketHandle++;
          _syncSockets[h] = sock;
          return h;
        } catch (_) {
          return -1;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halSocketAvailSync = WasmFunction(
      (int h) {
        final s = _syncSockets[h];
        if (s == null) return -1;
        try {
          return s.available();
        } catch (_) {
          return -1;
        }
      },
      params: [ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halSocketReadSync = WasmFunction(
      (int h, int bufPtr, int bufLen) {
        final s = _syncSockets[h];
        if (s == null) return -1;
        try {
          final avail = s.available();
          if (avail <= 0) return 0;
          final want = avail < bufLen ? avail : bufLen;
          final data = s.readSync(want);
          if (data == null) return -1; // EOF
          final mem = _memory!.view;
          for (var i = 0; i < data.length; i++) mem[bufPtr + i] = data[i];
          return data.length;
        } catch (_) {
          return -1;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halSocketWriteSync = WasmFunction(
      (int h, int bufPtr, int bufLen) {
        final s = _syncSockets[h];
        if (s == null || bufLen <= 0) return -1;
        try {
          final mem = _memory!.view;
          final out = List<int>.generate(bufLen, (i) => mem[bufPtr + i]);
          s.writeFromSync(out);
          return bufLen;
        } catch (_) {
          return -1;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halSocketCloseSync = WasmFunction.voidReturn(
      (int h) {
        final s = _syncSockets.remove(h);
        if (s == null) return;
        try { s.closeSync(); } catch (_) {}
      },
      params: [ValueTy.i32],
    );

    // ── Stubs (return sentinel values) ──

    // The stub closures MUST accept as many positional args as the import
    // declares: wasm_run invokes them via Function.apply(inner, args), so a
    // zero-arg closure throws NoSuchMethodError ("mismatched arguments") the
    // moment a module actually calls the stub WITH arguments — and a throw in
    // a host callback returns null to the runtime, which then derefs it and
    // crashes the whole app natively. Most wapps never hit this (they don't
    // call gpio/wasi/lib_call stubs), but a libc-heavy wapp like mp4player
    // does. The optional positional params cover every stub arity in use
    // (max 8, for lib_call); extra params just stay null.
    WasmFunction stubVoid(List<ValueTy> p) => WasmFunction.voidReturn(
        ([Object? a, Object? b, Object? c, Object? d, Object? e, Object? f,
                Object? g, Object? h]) {},
        params: p);
    WasmFunction stubI32(List<ValueTy> p, int v) => WasmFunction(
        ([Object? a, Object? b, Object? c, Object? d, Object? e, Object? f,
                Object? g, Object? h]) =>
            v,
        params: p,
        results: [ValueTy.i32]);

    // ── Generic codec-free A/V sink ───────────────────────────────────
    // The wapp's wasm decoder pushes decoded frames/PCM here; the host
    // copies the bytes out of linear memory (the view is invalidated on
    // memory growth, so the copy is mandatory) and forwards to the
    // attached session, if any. No codec lives in the host.
    // A thrown exception inside a host import callback crashes the wasm
    // runtime NATIVELY (SIGSEGV), taking the whole app down — so every sink
    // callback swallows and logs instead of letting anything escape.
    final halVideoConfig = WasmFunction.voidReturn(
      (int width, int height, int pixfmt) {
        try {
          onVideoConfig?.call(width, height, pixfmt);
        } catch (e) {
          debugPrint('hal_video_config error: $e');
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
    );
    final halVideoFrame = WasmFunction.voidReturn(
      (int ptr, int len, int width, int height, int pixfmt, int ptsMs) {
        try {
          final cb = onVideoFrame;
          if (cb == null) return; // no session attached — drop
          final mem = _memory!.view;
          if (ptr < 0 || len < 0 || ptr + len > mem.lengthInBytes) return;
          cb(Uint8List.fromList(mem.buffer.asUint8List(ptr, len)), width,
              height, pixfmt, ptsMs);
        } catch (e) {
          debugPrint('hal_video_frame error: $e');
        }
      },
      params: [
        ValueTy.i32, ValueTy.i32, ValueTy.i32, // ptr, len, width
        ValueTy.i32, ValueTy.i32, ValueTy.i32, // height, pixfmt, pts_ms
      ],
    );
    final halAudioPcm = WasmFunction.voidReturn(
      (int ptr, int len, int sampleRate, int channels, int sampfmt,
          int ptsMs) {
        try {
          final cb = onAudioPcm;
          if (cb == null) return;
          final mem = _memory!.view;
          if (ptr < 0 || len < 0 || ptr + len > mem.lengthInBytes) return;
          cb(Uint8List.fromList(mem.buffer.asUint8List(ptr, len)), sampleRate,
              channels, sampfmt, ptsMs);
        } catch (e) {
          debugPrint('hal_audio_pcm error: $e');
        }
      },
      params: [
        ValueTy.i32, ValueTy.i32, ValueTy.i32, // ptr, len, sample_rate
        ValueTy.i32, ValueTy.i32, ValueTy.i32, // channels, sampfmt, pts_ms
      ],
    );
    final halVideoEnd = WasmFunction.voidReturn(
      () {
        try {
          onVideoEnd?.call();
        } catch (e) {
          debugPrint('hal_video_end error: $e');
        }
      },
      params: const [],
    );

    final wasiRandomGet = WasmFunction(
      (int ptr, int len) {
        final mem = _memory!.view;
        for (var i = 0; i < len; i++) mem[ptr + i] = _random.nextInt(256);
        return 0;
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );

    // ── BLE (shared adapter via BleService) ──
    // Each wapp drains its own inbound queue (fed from the shared broadcast
    // stream) and advertises through the shared multiplexed queue, so BLE is
    // never owned exclusively by one wapp.
    final ble = BleService.instance;
    // ── BLE ─────────────────────────────────────────────────────────────────
    // THERE IS NO RAW BLE HAL, AND THERE MUST NEVER BE ONE AGAIN.
    //
    // `ble_scan_start` / `ble_scan_read` handed a wapp every 0x41 advert this
    // radio heard and every reassembled GATT parcel, each with the advertiser's
    // address and its RSSI — a transport address and a proximity signal, to a
    // wapp, for traffic addressed to other people. The core delivered the lot
    // and trusted the wapp to discard what was not its business.
    //
    // `ble_advertise` was worse. It took arbitrary bytes and made the core
    // SNIFF them to pick the subtype byte for the wire:
    //
    //     final isXprs = XprsPacket.parse(...) != null;
    //     enqueueAdvert(payload, subtype: isXprs ? xprs : aprs);
    //
    // which is precisely the guess `enqueueAdvert`'s required `subtype:`
    // parameter exists to prevent, reintroduced one call later. Through it a
    // wapp ran a digipeater of its own — re-airing other people's frames on a
    // staggered schedule, three times for a 1:1, appending no `via:` and paying
    // no hop budget, while the core's digipeater ran on the same radio — and
    // aired frames under callsigns that were not this station's.
    //
    // A wapp says what it wants said, with hal_xprs_post or hal_xprs_send,
    // and the core decides how it goes out. What comes back arrives on the
    // event bus.

    // Report whether the physical Bluetooth adapter is powered ON right now (the
    // user can toggle it at the OS level at any time). A wapp uses this to avoid
    // claiming BLE is available when Bluetooth is off. Returns 1 = on, 0 = off.
    final halBleAvailable = WasmFunction(
      () => ble.poweredOn ? 1 : 0,
      params: [], results: [ValueTy.i32],
    );

    // ── Database HAL (hal.db: per-wapp zx store, scoped to the wapp data dir)
    // SQL, run by zx (docs: zx zxdb-sql.md). The store is `<path>.zx` (a
    // trailing .db a wapp may still name is replaced), encrypted inside an
    // encrypted profile.
    final halDbOpen = WasmFunction(
      (int pathPtr, int pathLen) {
        if (pathLen <= 0) return -1;
        final own = ownStore;
        if (own != null) {
          final h = _nextDbHandle++;
          _dbs[h] = _WappDbState(own, shared: true);
          return h;
        }
        final p = _wappDbPath(_readUtf8(pathPtr, pathLen));
        if (p == null) return -1;
        try {
          final slash = p.lastIndexOf('/');
          if (slash > 0) {
            fs.directory(p.substring(0, slash)).createSync(recursive: true);
          }
          final sw = Stopwatch()..start();
          final db = openStoreDb(p);
          _noteSlowSql('open', p.substring(slash + 1), sw);
          final h = _nextDbHandle++;
          _dbs[h] = _WappDbState(db);
          return h;
        } catch (e, st) {
          // The wapp only sees -1; the reason is the host's to keep.
          LogService.instance.add('hal_db_open $p failed: $e\n$st');
          return -1;
        }
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halDbExec = WasmFunction(
      (int h, int sqlPtr, int sqlLen, int parPtr, int parLen) {
        final st = _dbs[h];
        if (st == null || sqlLen <= 0) return -1;
        try {
          final sw = Stopwatch()..start();
          final sql = _readUtf8(sqlPtr, sqlLen);
          if (st.shared && (refuseSql?.call(sql) ?? false)) {
            st.lastError = 'not allowed: that belongs to the host';
            return -1;
          }
          st.db.execute(sql, _dbParams(parPtr, parLen));
          _noteSlowSql('exec', sql, sw);
          st.lastError = null;
          return 0;
        } catch (e) {
          st.lastError = e.toString();
          return -1;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halDbQuery = WasmFunction(
      (int h, int sqlPtr, int sqlLen, int parPtr, int parLen, int outPtr,
          int outCap) {
        final st = _dbs[h];
        if (st == null || sqlLen <= 0 || outCap <= 0) return -1;
        try {
          final sw = Stopwatch()..start();
          final sql = _readUtf8(sqlPtr, sqlLen);
          if (st.shared && (refuseSql?.call(sql) ?? false)) {
            st.lastError = 'not allowed: that belongs to the host';
            return -1;
          }
          final rs = st.db.select(sql, _dbParams(parPtr, parLen));
          _noteSlowSql('query', sql, sw);
          final cols = rs.columnNames;
          final rows = [
            for (final row in rs) {for (final c in cols) c: row[c]}
          ];
          final bytes = utf8.encode(jsonEncode(rows));
          if (bytes.length > outCap) return -2;
          st.lastError = null;
          return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
        } catch (e) {
          st.lastError = e.toString();
          return -1;
        }
      },
      params: [
        ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32,
        ValueTy.i32, ValueTy.i32
      ],
      results: [ValueTy.i32],
    );
    final halDbError = WasmFunction(
      (int h, int outPtr, int outCap) {
        final st = _dbs[h];
        if (st == null || outCap <= 0) return 0;
        return _writeUtf8(outPtr, outCap, st.lastError ?? '');
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halDbClose = WasmFunction.voidReturn(
      (int h) {
        final st = _dbs.remove(h);
        if (st != null && !st.shared) {
          try {
            st.db.dispose();
          } catch (_) {}
        }
      },
      params: [ValueTy.i32],
    );

    // ── Generic crypto HAL (caller-supplied keys) ───────────────────────────
    final halCryptoKeygen = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        try {
          final kp = NostrCrypto.generateKeyPair();
          return _writeStr(outPtr, outCap,
              jsonEncode({'priv': kp.privateKeyHex, 'pub': kp.publicKeyHex}));
        } catch (_) {
          return 0;
        }
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halCryptoSign = WasmFunction(
      (int privPtr, int privLen, int msgPtr, int msgLen, int outPtr, int outCap) {
        if (privLen <= 0 || msgLen <= 0 || outCap <= 0) return 0;
        try {
          final priv = _readStr(privPtr, privLen);
          final digest =
              HEX.encode(sha256.convert(_readBytes(msgPtr, msgLen)).bytes);
          return _writeStr(
              outPtr, outCap, NostrCrypto.schnorrSign(digest, priv));
        } catch (_) {
          return 0;
        }
      },
      params: [
        ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32,
        ValueTy.i32
      ],
      results: [ValueTy.i32],
    );
    final halCryptoVerify = WasmFunction(
      (int pubPtr, int pubLen, int sigPtr, int sigLen, int msgPtr, int msgLen) {
        if (pubLen <= 0 || sigLen <= 0 || msgLen <= 0) return 0;
        try {
          final digest =
              HEX.encode(sha256.convert(_readBytes(msgPtr, msgLen)).bytes);
          return NostrCrypto.schnorrVerify(
                  digest, _readStr(sigPtr, sigLen), _readStr(pubPtr, pubLen))
              ? 1
              : 0;
        } catch (_) {
          return 0;
        }
      },
      params: [
        ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32,
        ValueTy.i32
      ],
      results: [ValueTy.i32],
    );
    final halCryptoRandom = WasmFunction(
      (int outPtr, int outLen) {
        if (outLen <= 0) return 0;
        final b = Uint8List(outLen);
        for (var i = 0; i < outLen; i++) b[i] = _random.nextInt(256);
        return _writeBytes(outPtr, outLen, b);
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halCryptoAesEncrypt = WasmFunction(
      (int keyPtr, int keyLen, int inPtr, int inLen, int outPtr, int outCap) {
        if (keyLen != 32 || inLen <= 0 || outCap <= 0) return 0;
        try {
          final iv = Uint8List(16);
          for (var i = 0; i < 16; i++) iv[i] = _random.nextInt(256);
          final ct = _aesCbc(
              true, _readBytes(keyPtr, keyLen), iv, _readBytes(inPtr, inLen));
          final out = Uint8List(iv.length + ct.length)
            ..setAll(0, iv)
            ..setAll(iv.length, ct);
          if (out.length > outCap) return 0;
          return _writeBytes(outPtr, outCap, out);
        } catch (_) {
          return 0;
        }
      },
      params: [
        ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32,
        ValueTy.i32
      ],
      results: [ValueTy.i32],
    );
    final halCryptoAesDecrypt = WasmFunction(
      (int keyPtr, int keyLen, int inPtr, int inLen, int outPtr, int outCap) {
        if (keyLen != 32 || inLen <= 16 || outCap <= 0) return 0;
        try {
          final blob = _readBytes(inPtr, inLen);
          final iv = Uint8List.sublistView(blob, 0, 16);
          final ct = Uint8List.sublistView(blob, 16);
          final pt = _aesCbc(false, _readBytes(keyPtr, keyLen), iv, ct);
          if (pt.length > outCap) return 0;
          return _writeBytes(outPtr, outCap, pt);
        } catch (_) {
          return 0;
        }
      },
      params: [
        ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32,
        ValueTy.i32
      ],
      results: [ValueTy.i32],
    );

    // ── Reticulum HAL (wapp-scoped datagrams) ───────────────────────────────
    final halRnsIdentity = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        return _writeStr(outPtr, outCap, RnsService.instance.destHex ?? '');
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halRnsBroadcast = WasmFunction(
      (int payPtr, int payLen) {
        final tag = _appId;
        if (tag == null || payLen <= 0) return -1;
        // Fire-and-forget broadcast, like hal-level announces.
        RnsService.instance.wappBroadcast(tag, _readBytes(payPtr, payLen));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // Reliable ADDRESSED datagram to one peer's RNS dest (LXMF: direct, else
    // stored for the peer to pull). Generic — any wapp gets reliable, NAT/inbound-
    // tolerant member-to-member delivery instead of best-effort broadcast.
    final halRnsSendTo = WasmFunction(
      (int destPtr, int destLen, int payPtr, int payLen) {
        final tag = _appId;
        if (tag == null || destLen <= 0 || payLen <= 0) return -1;
        RnsService.instance.wappSendTo(
            tag, _readStr(destPtr, destLen), _readBytes(payPtr, payLen));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Pull store-and-forwarded datagrams a peer holds for us, from its
    // propagation dest. Fire-and-forget; pulled datagrams land on the same
    // inbound queue as hal_rns_recv.
    final halRnsPull = WasmFunction(
      (int destPtr, int destLen) {
        final tag = _appId;
        if (tag == null || destLen <= 0) return -1;
        RnsService.instance.wappPull(_readStr(destPtr, destLen));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // This node's LXMF propagation (mailbox) dest hex — peers pull from it.
    final halRnsPropDest = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        return _writeStr(outPtr, outCap, RnsService.instance.lxmfPropagationHex ?? '');
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // This node's LXMF delivery dest hex — peers address messages to it.
    final halRnsDeliveryDest = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        return _writeStr(outPtr, outCap, RnsService.instance.lxmfDeliveryHex ?? '');
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // Short-code rendezvous (discovery without a directory). Owner announces a
    // rendezvous dest derived from a public seed (the short code) carrying its
    // address; a joiner resolves the same seed to that address. See RnsService.
    final halRnsRvAnnounce = WasmFunction(
      (int seedPtr, int seedLen, int appPtr, int appLen) {
        final tag = _appId;
        if (tag == null || seedLen <= 0) return -1;
        RnsService.instance.rvAnnounce(
            tag,
            _readBytes(seedPtr, seedLen),
            appLen > 0 ? _readBytes(appPtr, appLen) : Uint8List(0));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halRnsRvResolve = WasmFunction(
      (int seedPtr, int seedLen, int outPtr, int outCap) {
        if (seedLen <= 0 || outCap <= 0) return 0;
        final app = RnsService.instance.rvResolve(_readBytes(seedPtr, seedLen));
        if (app.isEmpty) return 0;
        return _writeBytes(outPtr, outCap, app);
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Send a payload (e.g. a join request) to the rendezvous dest derived from a
    // seed — ONE connectionless encrypted packet the owner receives without a
    // link handshake (first-contact channel that survives a flaky owner inbound).
    final halRnsRvSend = WasmFunction(
      (int seedPtr, int seedLen, int payPtr, int payLen) {
        if (seedLen <= 0 || payLen <= 0) return -1;
        RnsService.instance.rvSend(
            _readBytes(seedPtr, seedLen), _readBytes(payPtr, payLen));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halRnsAvailable = WasmFunction(
      () {
        final tag = _appId;
        if (tag == null) return 0;
        if (_rnsRx.isEmpty) {
          for (final d in RnsService.instance.wappDrain(tag)) {
            _rnsRx.add(jsonEncode(d));
          }
        }
        if (_rnsRx.isEmpty) return 0;
        return utf8.encode(_rnsRx.first).length;
      },
      params: [], results: [ValueTy.i32],
    );
    final halRnsRecv = WasmFunction(
      (int outPtr, int outCap) {
        if (_rnsRx.isEmpty || outCap <= 0) return 0;
        final bytes = utf8.encode(_rnsRx.first);
        if (bytes.length > outCap) return 0; // caller must size via rns_available
        _rnsRx.removeAt(0);
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // ── NOSTR-relay DM store-and-forward backup HAL ──────────────────────────
    // Lets a wapp back up 1:1 messages to up to 3 NOSTR relays reachable over
    // Reticulum: publish each as a kind-4 (NIP-04) DM signed by the profile key,
    // poll the pre-agreed relays for DMs addressed to us, and delete them once
    // received. The host owns the profile key (sign/encrypt/decrypt); the wapp
    // passes the recipient npub (base64url) + plaintext.
    List<String> jsonStrList(String s) {
      try {
        final v = jsonDecode(s);
        if (v is List) return [for (final e in v) e.toString()];
      } catch (_) {}
      return const [];
    }

    // Reachable relays (RNS identity hashes hex) as a JSON array, up to 3.
    final halRelayReachable = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes = utf8.encode(
            jsonEncode(RnsService.instance.relayReachable(max: 3)));
        if (bytes.length > outCap) return 0;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // Publish a kind-4 DM (npub=base64url recipient, text=plaintext, relays=JSON
    // array of relay hashes, mid=dedup id). Fire-and-forget; returns 1 if queued.
    final halRelayDmSend = WasmFunction(
      (int npubPtr, int npubLen, int textPtr, int textLen, int relaysPtr,
          int relaysLen, int midPtr, int midLen) {
        final npub = _readStr(npubPtr, npubLen);
        final text = _readStr(textPtr, textLen);
        if (npub.isEmpty || text.isEmpty) return -1;
        final relays = jsonStrList(_readStr(relaysPtr, relaysLen));
        final mid = midLen > 0 ? _readStr(midPtr, midLen) : '';
        // ignore: discarded_futures
        RnsService.instance
            .relayDmSend(npub, text, relayDestsHex: relays, msgId: mid);
        return 1;
      },
      params: [
        ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32,
        ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32
      ],
      results: [ValueTy.i32],
    );
    // Rendezvous relay set for a pubkey (hex or b64url) — sender and receiver
    // derive the same relays from their own directory views (doc: relay DM).
    final halRelayFor = WasmFunction(
      (int keyPtr, int keyLen, int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final key = _readStr(keyPtr, keyLen);
        final list = RnsService.instance.relayDestsFor(key);
        final bytes = utf8.encode(jsonEncode(list));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Trigger an async fetch of kind-4 DMs addressed to us (created_at >= since)
    // from the given relays; results land on _relayDmRx for hal_relay_dm_recv.
    final halRelayDmFetch = WasmFunction(
      (int sinceSec, int relaysPtr, int relaysLen) {
        // A relay is reached over a Reticulum link, which on a phone on
        // battery means a hub. Mail (autostarted) asks every minute; with
        // no hub each ask was a path request on the radio — a `prio` frame
        // that opens the BLE transmit window — and a 12 s timeout per
        // relay. Answered `0` ("not now") while there is no hub; the poll
        // asks again next minute and gets its DMs when a session or the
        // charger brings one (docs/performance.md 8.23).
        if (PowerState.instance.profile.value == PowerProfile.normal &&
            RnsService.instance.connectedHubs.isEmpty) {
          return 0;
        }
        final relays = jsonStrList(_readStr(relaysPtr, relaysLen));
        RnsService.instance
            .relayDmFetch(sinceSec, relayDestsHex: relays)
            .then((dms) {
          for (final m in dms) {
            _relayDmRx.add(jsonEncode(m));
          }
        }).ignore();
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // Pop the next fetched DM JSON {id, from(b64url), ts, text, mid}; 0 if none.
    // ── LXMF ────────────────────────────────────────────────────────────────
    // ── LXMF ────────────────────────────────────────────────────────────────
    // THERE IS NO LXMF HAL AT ALL. Not recv, and now not send either.
    //
    // `lxmf_recv` was a cursor over every private message on the device, with
    // no recipient test. `lxmf_send` and `lxmf_send2` named ONE Reticulum
    // destination — a wapp choosing a transport, and choosing the one transport
    // that cannot reach a station standing in the same room.
    //
    // Both directions are the core's. A message arrives on the event bus,
    // reassembled and unsealed, with its §5 identifier; a message leaves
    // through hal_xprs_post, which seals when it can, refuses out loud when
    // it cannot (§12.8 — plaintext is disclosure, never a silent fallback),
    // splits per §6.6, ranks the bearers per §12.0 and parks a custody copy.
    final halRelayDmRecv = WasmFunction(
      (int outPtr, int outCap) {
        if (_relayDmRx.isEmpty || outCap <= 0) return 0;
        final bytes = utf8.encode(_relayDmRx.first);
        _relayDmRx.removeAt(0); // pop regardless (drop oversized to avoid a stall)
        if (bytes.length > outCap) return 0;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // Recipient-authorized delete of received DMs [ids] from [relays]. Fire-and-
    // forget; returns 1 if queued.
    final halRelayDmDrop = WasmFunction(
      (int idsPtr, int idsLen, int relaysPtr, int relaysLen) {
        final ids = jsonStrList(_readStr(idsPtr, idsLen));
        if (ids.isEmpty) return 0;
        final relays = jsonStrList(_readStr(relaysPtr, relaysLen));
        // ignore: discarded_futures
        RnsService.instance.relayDmDrop(ids, relayDestsHex: relays);
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Publish OUR identity (callsign → npub + Reticulum dests) to [relays] as a
    // signed, replaceable kind-30078 event, so peers can resolve us by callsign.
    // Fire-and-forget; returns 1 if queued.
    final halRelayIdentityPublish = WasmFunction(
      (int callPtr, int callLen, int delivPtr, int delivLen, int propPtr,
          int propLen, int relaysPtr, int relaysLen) {
        final call = _readStr(callPtr, callLen);
        if (call.isEmpty) return -1;
        final deliv = delivLen > 0 ? _readStr(delivPtr, delivLen) : '';
        final prop = propLen > 0 ? _readStr(propPtr, propLen) : '';
        final relays = jsonStrList(_readStr(relaysPtr, relaysLen));
        // ignore: discarded_futures
        RnsService.instance
            .publishIdentityToRelays(call, deliv, prop, relayDestsHex: relays);
        return 1;
      },
      params: [
        ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32,
        ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32
      ],
      results: [ValueTy.i32],
    );
    // Trigger an async resolve of a callsign → npub by querying [relays] for the
    // identity event; the result (if any) lands on _relayResolveRx for
    // hal_relay_resolve_recv. Fire-and-forget; returns 1 if queued. A target
    // containing '@' is an email address and routes to the host NIP-05
    // resolver instead — same result shape, the email rides `callsign`.
    final halRelayResolve = WasmFunction(
      (int callPtr, int callLen, int relaysPtr, int relaysLen) {
        final call = _readStr(callPtr, callLen);
        if (call.isEmpty) return -1;
        final relays = jsonStrList(_readStr(relaysPtr, relaysLen));
        // "nip05:<email>" = the wapp's Verify button: skip caches and the
        // store/mesh rungs, check the domain live.
        var target = call.trim().toLowerCase();
        final fresh = target.startsWith('nip05:');
        if (fresh) target = target.substring('nip05:'.length);
        if (target.contains('@')) {
          EmailResolveService.instance
              .resolve(target, relayDestsHex: relays, freshNip05: fresh)
              .then((m) {
            if (m != null) _relayResolveRx.add(jsonEncode(m));
          }).ignore();
          return 1;
        }
        RnsService.instance
            .relayResolveCallsign(call, relayDestsHex: relays)
            .then((m) {
          if (m != null) _relayResolveRx.add(jsonEncode(m));
        }).ignore();
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Pop the next resolution JSON {callsign, npub(b64url), deliv, prop}; 0 if none.
    final halRelayResolveRecv = WasmFunction(
      (int outPtr, int outCap) {
        if (_relayResolveRx.isEmpty || outCap <= 0) return 0;
        final bytes = utf8.encode(_relayResolveRx.first);
        _relayResolveRx.removeAt(0); // pop regardless (drop oversized)
        if (bytes.length > outCap) return 0;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // ── hal.nostr — transport-abstract NOSTR client (wss:// + rns:// + local) ──
    // The wapp manages a relay LIST and subscribes/posts; the host routes each
    // relay by URI scheme and merges every inbound event into the ONE store.
    final halNostrRelays = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes =
            utf8.encode(jsonEncode(RnsService.instance.nostrRelays()));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halNostrRelayAdd = WasmFunction(
      (int uriPtr, int uriLen) =>
          RnsService.instance.nostrRelayAdd(_readStr(uriPtr, uriLen)) ? 1 : 0,
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halNostrRelayRemove = WasmFunction(
      (int uriPtr, int uriLen) =>
          RnsService.instance.nostrRelayRemove(_readStr(uriPtr, uriLen)) ? 1 : 0,
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // Open a subscription from a NIP-01 filter (JSON); writes the subId to out.
    final halNostrSubscribe = WasmFunction(
      (int filterPtr, int filterLen, int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final sub = RnsService.instance
            .nostrSubscribe(_readStr(filterPtr, filterLen));
        if (sub == null) return 0;
        _nostrSubs.add(sub);
        final bytes = utf8.encode(sub);
        if (bytes.length > outCap) return 0;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Pop the next buffered event JSON for a subscription; 0 when drained.
    final halNostrEventRecv = WasmFunction(
      (int subPtr, int subLen, int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final sub = _readStr(subPtr, subLen);
        final evs = RnsService.instance.nostrDrain(sub, max: 1);
        if (evs.isEmpty) return 0;
        final bytes = utf8.encode(jsonEncode(evs.first));
        if (bytes.length > outCap) {
          // The wapp's buffer is too small for this event, so it is DROPPED —
          // silently, forever, because the queue has already popped it. A long
          // post (they run to thousands of characters) would vanish here.
          LogService.instance.add(
              'wapp drain: event too big for wapp buffer (${bytes.length} > $outCap) — dropped');
          return 0;
        }
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halNostrUnsubscribe = WasmFunction(
      (int subPtr, int subLen) {
        final sub = _readStr(subPtr, subLen);
        RnsService.instance.nostrUnsubscribe(sub);
        _nostrSubs.remove(sub);
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // Sign (with the profile key, host-side) + publish an event; writes its id.
    final halNostrPost = WasmFunction(
      (int kind, int contentPtr, int contentLen, int tagsPtr, int tagsLen) {
        final content = _readStr(contentPtr, contentLen);
        final tags = <List<String>>[];
        try {
          final j = jsonDecode(_readStr(tagsPtr, tagsLen));
          if (j is List) {
            for (final t in j) {
              if (t is List) tags.add(t.map((e) => '$e').toList());
            }
          }
        } catch (_) {}
        // Fire-and-forget: the host signs + publishes async. The event also
        // lands in the local store and matching subscriptions' inboxes, so the
        // feed shows it on the next drain — no id is returned here.
        LogService.instance.add(
          'hal_nostr_post: kind=$kind len=${content.length}',
        );
        // ignore: discarded_futures
        RnsService.instance.nostrPost(kind, content, tags);
        return 1;
      },
      params: [
        ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32
      ],
      results: [ValueTy.i32],
    );
    final halNostrFollows = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes =
            utf8.encode(jsonEncode(RnsService.instance.nostrFollows()));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // Discovery feed (no follows yet): a subId that only yields posts with >2
    // reactions, so a new user sees quality instead of the raw spam firehose.
    final halNostrDiscovery = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        if (headless) return 0; // see the firehose below: nobody is looking
        final sub = RnsService.instance.nostrDiscovery();
        if (sub == null) return 0;
        final bytes = utf8.encode(sub);
        if (bytes.length > outCap) return 0;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // The live firehose: kind-1 as the relays push it, sub-second, passed
    // through the host's quality gate so obvious spam never reaches the wapp.
    // This is the feed of STRANGERS — how a user finds people worth following.
    // (Discovery, above, can only show posts that already gathered likes, so it
    // is a "popular" feed and can never be a fresh one.)
    final halNostrFirehose = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        // A FIREHOSE HAS NO REASON TO EXIST WHEN NOBODY IS LOOKING AT IT.
        //
        // The background (headless) social wapp was opening one of its own, so
        // TWO firehoses ran in parallel: the page's drain returned nothing while
        // the events went to the background instance's queue. With the screen off
        // we want the people you follow, your replies and your messages — not the
        // public firehose of strangers.
        //
        // Refused HERE, in the host, and not merely skipped in the wapp: a rule
        // that matters is enforced where it cannot be got around.
        if (headless) return 0;
        final sub = RnsService.instance.nostrFirehose();
        if (sub == null) return 0;
        _nostrSubs.add(sub);
        final bytes = utf8.encode(sub);
        if (bytes.length > outCap) return 0;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // Engagement counts for a post id: JSON {likes, replies, mine}.
    final halNostrStats = WasmFunction(
      (int idPtr, int idLen, int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final s = RnsService.instance.nostrStats(_readStr(idPtr, idLen));
        final bytes = utf8.encode(jsonEncode(
            {'likes': s.likes, 'replies': s.replies, 'mine': s.mine}));
        if (bytes.length > outCap) return 0;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Author profile (kind-0): JSON {name, pic, about, nip05, npub}.
    final halNostrProfile = WasmFunction(
      (int pubPtr, int pubLen, int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final m = RnsService.instance.nostrProfile(_readStr(pubPtr, pubLen));
        final bytes = utf8.encode(jsonEncode(m));
        if (bytes.length > outCap) return 0;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Track post ids (JSON array) so the host counts reactions/replies for them.
    final halNostrTrack = WasmFunction(
      (int idsPtr, int idsLen) {
        RnsService.instance.nostrTrackStats(jsonStrList(_readStr(idsPtr, idsLen)));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // Like a post: publish a kind-7 '+' reaction (host signs). Synchronous so
    // the optimistic count is recorded before the wapp's next stats push.
    final halNostrReact = WasmFunction(
      (int idPtr, int idLen) {
        RnsService.instance.nostrReact(_readStr(idPtr, idLen), '');
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // Repost a post (kind-6 "retweet"), host signs + publishes.
    final halNostrRepost = WasmFunction(
      (int idPtr, int idLen, int aPtr, int aLen) {
        RnsService.instance
            .nostrRepost(_readStr(idPtr, idLen), _readStr(aPtr, aLen));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Reply to a post: publish a kind-1 note tagged e=parent (host signs).
    final halNostrReply = WasmFunction(
      (int pPtr, int pLen, int tPtr, int tLen) {
        final parent = _readStr(pPtr, pLen);
        final text = _readStr(tPtr, tLen);
        if (parent.isEmpty || text.isEmpty) return -1;
        // ignore: discarded_futures
        RnsService.instance.nostrReply(parent, text);
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Stored replies to a post: JSON [{id,pubkey,content,ts}].
    final halNostrReplies = WasmFunction(
      (int idPtr, int idLen, int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes = utf8.encode(
            jsonEncode(RnsService.instance.nostrReplies(_readStr(idPtr, idLen))));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Web-of-trust author set (follows + followers + follows-of-follows) — the
    // feed subscribes kind-1 from THIS, not the global firehose.
    final halNostrWot = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes = utf8.encode(jsonEncode(RnsService.instance.nostrWot()));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halNostrFollow = WasmFunction(
      (int keyPtr, int keyLen) {
        RnsService.instance.nostrFollow(_readStr(keyPtr, keyLen));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halNostrUnfollow = WasmFunction(
      (int keyPtr, int keyLen) {
        RnsService.instance.nostrUnfollow(_readStr(keyPtr, keyLen));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // Our own x-only pubkey (hex) — for the Mail wapp's kind-4 #p filter.
    final halNostrSelf = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final hex = RnsService.instance.nostrSelfHex() ?? '';
        final bytes = utf8.encode(hex);
        if (bytes.length > outCap) return 0;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // Encrypt (NIP-04) + sign + publish a kind-4 DM to [recipient] (hex).
    final halNostrDmSend = WasmFunction(
      (int recPtr, int recLen, int textPtr, int textLen) {
        final rec = _readStr(recPtr, recLen);
        final text = _readStr(textPtr, textLen);
        if (rec.isEmpty || text.isEmpty) return -1;
        // ignore: discarded_futures
        RnsService.instance.nostrDmSend(rec, text);
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Decrypt a kind-4 [content] from [sender] (hex) with the profile key.
    final halNostrDmDecrypt = WasmFunction(
      (int sndPtr, int sndLen, int cPtr, int cLen, int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final pt = RnsService.instance
            .nostrDmDecrypt(_readStr(sndPtr, sndLen), _readStr(cPtr, cLen));
        if (pt == null) return 0;
        final bytes = utf8.encode(pt);
        if (bytes.length > outCap) return 0;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [
        ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32,
        ValueTy.i32
      ],
      results: [ValueTy.i32],
    );
    // ── Reticulum visualization/management HAL (read-only) ───────────────────
    // These expose the node's observed network + status + bootstrap hubs as JSON
    // so the "reticulum" wapp can render an interactive graph. Config (add/remove/
    // connect hubs, passive toggle) is done via host-action messages, not here.
    // Overflow protocol: when the JSON doesn't fit, return the NEGATED required
    // byte length (nothing written) so the wapp can re-call with a bigger buffer.
    final halRnsStatus = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes = utf8.encode(jsonEncode(RnsService.instance.status()));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halRnsHubs = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes = utf8.encode(jsonEncode(RnsService.instance.hubsInfo()));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halRnsNodes = WasmFunction(
      (int filterPtr, int filterLen, int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        String? service;
        var xprsOnly = false;
        String? search;
        // "Who is in the room" instead of "what is the network" — see
        // RnsService.graphSnapshot. Absent key means the full graph, so the
        // reticulum wapp is unaffected.
        var localOnly = false;
        var limit = 0;
        // What a node is FOR: 'alwayson' | 'archive' | 'normal', or null for
        // any. 'super' is the retired spelling of 'alwayson', accepted for one
        // release so an installed wapp built against it keeps filtering.
        String? role;
        if (filterLen > 0) {
          try {
            final f = jsonDecode(_readStr(filterPtr, filterLen))
                as Map<String, dynamic>;
            final s = f['service'];
            if (s is String && s.isNotEmpty) service = s;
            xprsOnly = f['xprsOnly'] == true;
            final q = f['search'];
            if (q is String && q.isNotEmpty) search = q;
            localOnly = f['localOnly'] == true;
            final l = f['limit'];
            // Whitelisted rather than passed through: a value nobody defined
            // has to mean "no filter", never "match nothing" -- a typo must
            // not blank somebody's graph.
            final r = f['role'];
            if (r == 'alwayson' || r == 'archive' || r == 'normal') {
              role = r as String;
            } else if (r == 'super') {
              role = 'alwayson';
            }
            if (l is int && l > 0) limit = l;
          } catch (_) {}
        }
        final snap = RnsService.instance.graphSnapshot(
            service: service,
            xprsOnly: xprsOnly,
            search: search,
            role: role,
            localOnly: localOnly,
            limit: limit,
            // The Mesh wapp's graph shows the whole street: RNS nodes AND the
            // XPRS stations heard over the air. localOnly consumers (the Chat
            // nearby list) never get them — the merge is skipped there.
            includeXprs: true);
        final bytes = utf8.encode(jsonEncode(snap));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );



    // ── Mesh HAL (BLE street mesh, docs/mesh.md) ─────────────────────────────
    // ── hal.node: the directory role, granted and revoked by a person ────────
    final halNodeStatus = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes = utf8.encode(NodeRoleApi.instance.statusJson());
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halNodePeers = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes = utf8.encode(NodeRoleApi.instance.peersJson());
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halNodeSetPref = WasmFunction(
      (int kvPtr, int kvLen) =>
          NodeRoleApi.instance.setPref(_readStr(kvPtr, kvLen)),
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halNodeMaint = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes = utf8.encode(NodeRoleApi.instance.maintJson());
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halNodeSweep = WasmFunction(
      (int idPtr, int idLen) =>
          NodeRoleApi.instance.nodeSweep(_readStr(idPtr, idLen)),
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );

    // ── hal.archive: what this device holds for other people, and on whose say ─
    final halArchiveStatus = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes = utf8.encode(NodeRoleApi.instance.archiveStatusJson());
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halArchiveItems = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes = utf8.encode(NodeRoleApi.instance.archiveItemsJson());
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // The wapp no longer drops single blobs (a list of a million files is not a
    // UI); it runs a previewed CLEANUP, or evicts one depositor.
    final halArchiveDrop = WasmFunction(
      (int shaPtr, int shaLen) =>
          NodeRoleApi.instance.archiveSweep(_readStr(shaPtr, shaLen)),
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halArchiveSetPref = WasmFunction(
      (int kvPtr, int kvLen) =>
          NodeRoleApi.instance.archiveSetPref(_readStr(kvPtr, kvLen)),
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halMeshStatus = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes = utf8.encode(MeshService.instance.statusJson());
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halXprsStations = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes = utf8.encode(XprsMonitor.instance.stationsJson(forOwner: true));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // hal_xprs_names(query, out, cap): Search's one question, who is there
    // by name -- people, stations and groups known by a verified t:identity,
    // heard here or replayed by the archivers (XprsNames). `{"q","kind",
    // "limit","ask"}`; `ask` lets the core poke its archivers for names now
    // (it bounds how often). `core.names` says when to read again. Reply:
    // [{call,nick,kind,ts}], newest first. Bytes written, negated size if
    // `out` is small.
    final halXprsNames = WasmFunction(
      (int qPtr, int qLen, int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        Map<String, dynamic> q = const {};
        if (qLen > 0) {
          try {
            q = (jsonDecode(_readStr(qPtr, qLen)) as Map).cast<String, dynamic>();
          } catch (_) {}
        }
        final rows = XprsNames.find(
          query: '${q['q'] ?? ''}',
          kind: '${q['kind'] ?? ''}',
          limit: q['limit'] is int ? q['limit'] as int : 60,
          self: MeshService.instance.tableCallsign,
          ask: q['ask'] == true,
        );
        final bytes = utf8.encode(jsonEncode(rows));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_station_read: what another station offers through its visitor API
    // (rooms, a room's folders, a folder's items), as the last visit learned
    // it. Answers at once; the visit runs in the core and `core.station`
    // says when to read again. How the station is reached is the core's.
    final halStationRead = WasmFunction(
      (int reqPtr, int reqLen, int outPtr, int outCap) {
        if (outCap <= 0 || reqLen <= 0) return 0;
        Map<String, dynamic> q;
        try {
          q = (jsonDecode(_readStr(reqPtr, reqLen)) as Map).cast<String, dynamic>();
        } catch (_) {
          return 0;
        }
        final call = '${q['call'] ?? ''}';
        final get = '${q['get'] ?? 'offers'}';
        if (call.isEmpty && !stationReadNoCall.contains(get)) return 0;
        final room = '${q['room'] ?? ''}';
        final b = StationBrowse.instance;
        final Map<String, dynamic> a;
        switch (get) {
          case 'list':
            a = b.list(
                scope: '${q['scope'] ?? 'all'}',
                search: '${q['search'] ?? ''}',
                offset: q['offset'] is int ? q['offset'] as int : 0);
          case 'offers':
            a = b.offers(call);
          case 'folders':
            a = b.folders(call, room);
          case 'items':
            a = b.items(call, room, '${q['folder'] ?? ''}',
                offset: q['offset'] is int ? q['offset'] as int : 0);
          case 'ways':
            a = StationRoutes.instance.read(call);
          case 'host':
            // This phone as a station: who it is, whether it answers
            // visitors, and the share in hand. `call` is what browses it
            // (our own callsign answers here); `station` is its X3, the name
            // visitors and other stations know it by.
            // `moderators`: who moderates its rooms (XPRS.md 10.10, the
            // station's own record): `mod` accepted, `invited` not yet.
            final st = XprsArchive.instance.archiverName.toUpperCase().split('-').first;
            final roster = XprsGroups.instance.rosterOf(st);
            a = {
              'call': MeshService.instance.tableCallsign.toUpperCase().split('-').first,
              'station': st,
              'serving': StationHost.instance.serving,
              'share': StationShare.instance.state,
              'moderators': [
                for (final e in roster.roles.entries)
                  if (e.value == XprsRole.mod && e.key != st) {'call': e.key, 'state': 'mod'},
                for (final e in roster.offerRoles.entries)
                  if (e.value == XprsRole.mod && roster.roles[e.key] != XprsRole.mod)
                    {'call': e.key, 'state': 'invited'},
              ],
            };
          case 'visitors':
            // Who visited this station's page and how often (the owner's
            // figures, StationVisitors), each named as the owner knows them.
            a = StationVisitors.instance.view(
                nameOf: (c) =>
                    PeopleBook.instance.nickFor(c) ?? XprsProfiles.instance.nickFor(c));
          case 'forget':
            b.forget(call);
            a = const {'state': 'forgotten'};
          case 'active':
            // Who is online now and who was active in the last 24 h: the
            // core's one answer (xprs_activity.dart), the same numbers the
            // launcher shows. A page of 200 rows from [offset], newest first.
            final now = XprsActivity.now();
            final from = q['offset'] is int ? (q['offset'] as int).clamp(0, now.dayCount) : 0;
            a = {
              'online': now.onlineCount,
              'day': now.dayCount,
              'offset': from,
              'rows': [
                for (final r in now.day.skip(from).take(200))
                  {
                    'call': r.call,
                    'ts': r.tsMs ~/ 1000,
                    if (now.online.contains(r.call)) 'online': true,
                  },
              ],
            };
          default:
            return 0;
        }
        final bytes = utf8.encode(jsonEncode(a));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_station: one station's facts, flat, for a wapp that is
    // looking at one station rather than at the room. Empty when the
    // monitor has not heard it this hour.
    final halXprsStation = WasmFunction(
      (int callPtr, int callLen, int outPtr, int outCap) {
        if (outCap <= 0 || callLen <= 0) return 0;
        final row = XprsMonitor.instance
            .stationJson(_readStr(callPtr, callLen), forOwner: true);
        if (row == null) return 0;
        final bytes = utf8.encode(jsonEncode(row));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_position: this station's position as everyone reads it, the
    // readable digits of the pos:/acc: its beacon carries, bars dropped
    // (xprs_shared_position.dart).
    final halXprsPosition = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final at = XprsSharedPosition.instance.current();
        if (at == null) return 0;
        final bytes = utf8.encode(jsonEncode({'pos': xprsPosStrip(at.pos), 'acc': at.acc}));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_kind: what an address names, decided by the core's one rule
    // (xprsAddressKind) and handed to the wapp, so no wapp keeps a prefix
    // test of its own. Pure: it reads nothing this station holds, so it is
    // not gated.
    final halXprsKind = WasmFunction(
      (int addrPtr, int addrLen, int outPtr, int outCap) {
        if (outCap <= 0 || addrLen <= 0) return 0;
        final k = xprsAddressKind(_readStr(addrPtr, addrLen));
        if (k.isEmpty) return 0;
        final bytes = utf8.encode(k);
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_follow / hal_xprs_followed: follow a station by its callsign
    // (XPRS.md 12's middle tier), for what has no person's key to follow, a
    // device. The wapp says which; keeping its packets and fetching them from
    // the chosen archivers while it is out of earshot is the core's.
    final halXprsFollow = WasmFunction(
      (int callPtr, int callLen, int on) {
        if (callLen <= 0) return -1;
        return RnsService.instance
                .followStation(_readStr(callPtr, callLen), on != 0)
            ? 0
            : -1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_follow_kind: follow a packet TYPE. The core keeps its
    // publications from anyone, heard here or replayed by an archiver, and
    // asks the chosen archivers for what is new of it; the wapp reads the
    // archive (hal_xprs_history) and is told none of how it got there.
    final halXprsFollowKind = WasmFunction(
      (int kindPtr, int kindLen, int on) {
        if (kindLen <= 0) return -1;
        return XprsIngest.followKind(_appId ?? "", _readStr(kindPtr, kindLen), on != 0)
            ? 0
            : -1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_bots: the bots THIS wapp made (XPRS.md 3.3). One verb, a JSON
    // request: {"op":"list"} writes [{call,nick,about,on,allow,talk,reach,
    // perHour}]; {"op":"create","nick":..}, {"op":"update","call":..,"nick",
    // "about","on","allow","talk","reach","perHour"} and {"op":"remove","call":..} return 0 and the
    // list changes on `core.bots`. {"op":"build","call","source"} compiles a
    // script (BotRunner; the answer comes on core.bots), {"op":"usage",
    // "call"} writes the runner's figures, {"op":"unscript","call"} drops
    // the script. The key never leaves the core, and a
    // wapp cannot name a bot another wapp made (-2).
    // hal_email: the person's e-mail, for a mail client (docs/plan-email.md).
    // Mail arrives as ordinary messages (xprs.message, network "email");
    // this opens what they name. {"op":"state"} writes the bridge state
    // (address, enabled, receive, send, may_send, domain, gateway).
    // {"op":"open","file","gateway","size","auto"} and {"op":"attachment",
    // "file","sha256","name","gateway","size","type","view"} return 0 and
    // work in the core (auto: nobody asked, so only a small one and never
    // over a shared radio; view false: only made readable, for a picture
    // shown in its mail);
    // core.email says something moved, and {"op":"mail","file"} /
    // {"op":"attachment_state","file"} write where it stands (a ready mail
    // carries subject, from, from_name, reply_to, message_id, to, cc, date,
    // text, has_html, attachments). An answer names the message_id it
    // answers in the "r" of hal_xprs_post.
    // Sending is hal_xprs_post to the address; {"op":"unsent"} writes, and
    // forgets, the mails that did not go: [{"id","why"}].
    final halEmail = WasmFunction(
      (int reqPtr, int reqLen, int outPtr, int outCap) {
        Map<String, dynamic> req;
        try {
          req = Map<String, dynamic>.from(
              jsonDecode(_readStr(reqPtr, reqLen)) as Map);
        } catch (_) {
          return -1;
        }
        final reader = XprsEmailReader.instance;
        String s(String k) => (req[k] ?? '').toString();
        int? n(String k) => req[k] is int ? req[k] as int : int.tryParse(s(k));
        Object? answer;
        switch (s('op')) {
          case 'state':
            answer = XprsEmailBridge.instance.state();
          case 'open':
            reader.open(s('file'),
                gateway: s('gateway'), size: n('size'), auto: req['auto'] == true);
            return 0;
          case 'mail':
            answer = reader.mail(s('file'));
          case 'attachment':
            reader.openAttachment(
                file: s('file'),
                sha256: s('sha256'),
                name: s('name'),
                gateway: s('gateway'),
                size: n('size'),
                type: s('type'),
                view: req['view'] != false);
            return 0;
          case 'attachment_state':
            answer = reader.attachment(s('file'));
          case 'unsent':
            // Forgotten once they were written, not before.
            final gone = utf8.encode(jsonEncode(XprsEmailSender.instance.unsent));
            if (gone.length > outCap) return -gone.length;
            final wrote = _writeBytes(outPtr, outCap, Uint8List.fromList(gone));
            if (wrote > 0) XprsEmailSender.instance.clearUnsent();
            return wrote;
          default:
            return -1;
        }
        final bytes = utf8.encode(jsonEncode(answer));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );

    final halBots = WasmFunction(
      (int reqPtr, int reqLen, int outPtr, int outCap) {
        final me = _appId ?? '';
        if (me.isEmpty) return -1;
        Map<String, dynamic> req;
        try {
          req = Map<String, dynamic>.from(
              jsonDecode(_readStr(reqPtr, reqLen)) as Map);
        } catch (_) {
          return -1;
        }
        final bots = XprsBots.instance;
        final op = (req['op'] ?? '').toString();
        if (op == 'list') {
          final bytes = utf8.encode(jsonEncode([
            for (final b in bots.all)
              if (b.runner == me)
                {
                  'call': b.callsign,
                  'nick': b.nick,
                  'about': b.about,
                  'on': b.on,
                  'allow': b.allow,
                  'talk': b.talk,
                  'reach': b.reach,
                  'perHour': b.perHour,
                  'script': BotRunner.instance.hasScript(b.callsign),
                },
          ]));
          if (bytes.length > outCap) return -bytes.length;
          return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
        }
        if (op == 'create') {
          unawaited(bots.create(
              nick: (req['nick'] ?? '').toString(), runner: me));
          return 0;
        }
        final call = (req['call'] ?? '').toString();
        if (bots.bot(call)?.runner != me) return -2;
        if (op == 'build') {
          // Compiled on the device by the bundled compiler; the answer
          // comes on core.bots ({"build":call,"ok",...}).
          unawaited(BotRunner.instance
              .build(call, (req['source'] ?? '').toString()));
          return 0;
        }
        if (op == 'usage') {
          final bytes =
              utf8.encode(jsonEncode(BotRunner.instance.usageOf(call)));
          if (bytes.length > outCap) return -bytes.length;
          return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
        }
        if (op == 'approve') {
          unawaited(BotRunner.instance.approve(call));
          return 0;
        }
        if (op == 'unscript') {
          unawaited(BotRunner.instance.dropScript(call));
          return 0;
        }
        if (op == 'remove') {
          // Its engine first, then the bot and its archive.
          unawaited(BotRunner.instance
              .removeBot(call)
              .then((_) => bots.remove(call)));
          return 0;
        }
        // The bot's own keys its owner keeps in it (XprsBotArchive): the editor's
        // draft, the source last built, who it answers.
        if (op == 'get') {
          final key = (req['key'] ?? '').toString();
          final s = BotRunner.instance.archiveOf(call);
          if (s == null || !XprsBotArchive.readableKeys.contains(key)) return -1;
          final bytes = utf8.encode(s.text(key) ?? '');
          if (bytes.length > outCap) return -bytes.length;
          return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
        }
        if (op == 'set') {
          return BotRunner.instance.setText(call, (req['key'] ?? '').toString(),
                  (req['value'] ?? '').toString())
              ? 0
              : -1;
        }
        if (op == 'update') {
          unawaited(bots.update(call,
              nick: req['nick'] as String?,
              about: req['about'] as String?,
              on: req['on'] as bool?,
              allow: req['allow'] as String?,
              talk: req['talk'] as String?,
              reach: req['reach'] as String?,
              perHour: (req['perHour'] as num?)?.toInt()));
          return 0;
        }
        return -1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_collections: the collections on this device
    // (XprsCollectionShelf, docs/plan-collections-impl.md §4.2). One verb,
    // a JSON request. Written at once: {"op":"list"} the rows
    // [{id,role,name,holder,prefix,version,files,news,mode,check}],
    // {"op":"caps"} {"write":bool} (whether this host makes collections
    // from its folders), {"op":"result","req":..} a result asked before
    // (-3 when not ready). Answered later, as {"ready":req} on
    // core.collections: create {req,name,folder}, add {req,id,from,at},
    // browse {req,id,prefix}, describe {req,id,path}, search {req,id,q},
    // open {req,id,path} (an own or kept collection's file, to the system).
    // Queued (0): follow {id,holder,prefix,mode,name}, keep {id,holder},
    // unfollow / ask / clear {id,prefix}, mode {id,prefix,mode},
    // forget {id}. The list changes on core.collections ({"list":n}).
    final halCollections = WasmFunction(
      (int reqPtr, int reqLen, int outPtr, int outCap) {
        Map<String, dynamic> req;
        try {
          req = Map<String, dynamic>.from(
              jsonDecode(_readStr(reqPtr, reqLen)) as Map);
        } catch (_) {
          return -1;
        }
        final r = halCollectionsRequest(req);
        final value = r.value;
        if (value == null) return r.code;
        final bytes = utf8.encode(value is String ? value : jsonEncode(value));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_bot_say: one wire a bot of this wapp says. `f:` names the bot;
    // the core signs it with the bot's key and chooses how it travels. 0
    // queued, -1 does not parse, -2 not a running bot of this wapp, -3 not
    // a bot's to say (a key binding, or a wire that brings a signature),
    // -4 the answer to a sealed message could not be sealed.
    final halBotSay = WasmFunction(
      (int ptr, int len) {
        final p = _packetIn(_readStr(ptr, len));
        if (p == null) return -1;
        // Another network's words this bot carries in as a gateway.
        final gw = botCallsign ?? '';
        if (gw.isNotEmpty && xprsNetworkOf(p['f'] ?? '') != null) {
          return XprsBots.instance.say(p.encode(), gateway: gw);
        }
        if (XprsBots.instance.bot(p['f'] ?? '')?.runner != (_appId ?? '')) {
          return -2;
        }
        final said = XprsBots.instance.say(p.encode());
        if (said == 0) {
          BotRunner.instance.noteSaid(p['f'] ?? '', p['d'] ?? '', p['m'] ?? '');
        }
        return said;
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_bot_group(request, out, cap): what the bot this engine runs does
    // about closed groups, with its own key (core xprsBotGroup: the request
    // kinds are values of "op"). The JSON answer's length, -1 for an engine
    // that runs no bot, minus the needed size when [cap] is short.
    final halBotGroup = WasmFunction(
      (int reqPtr, int reqLen, int outPtr, int outCap) {
        final bot = botCallsign;
        if (bot == null || bot.isEmpty) return -1;
        final bytes =
            utf8.encode(xprsBotGroup(bot, _readStr(reqPtr, reqLen)));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halXprsFollowed = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes =
            utf8.encode(jsonEncode(RnsService.instance.followedStations));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_discover: ask what is in local reach to say who it is, now.
    // The wapp asks for the answer; where to look (today a sweep of the
    // local network) is the core's, and the answers arrive as packets.
    final halXprsDiscover = WasmFunction(
      () => MeshService.instance.discoverNearby() ? 1 : 0,
      params: const [],
      results: [ValueTy.i32],
    );
    // hal_flash_*: a board on a USB cable. Every verb is fire-and-forget
    // and says so through `core.flash`; the state is one flat read.
    final halFlashScan = WasmFunction(
      () {
        if (!FlashService.supported) return 0;
        unawaited(FlashService.instance.scan().catchError((_) {}));
        return 1;
      },
      params: const [],
      results: [ValueTy.i32],
    );
    final halFlashProbe = WasmFunction(
      (int devPtr, int devLen) {
        if (devLen <= 0 || FlashService.instance.busy) return 0;
        final id = _readStr(devPtr, devLen);
        unawaited(FlashService.instance.probeDevice(id).catchError((_) => false));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halFlashFetch = WasmFunction(
      (int boardPtr, int boardLen) {
        if (boardLen <= 0 || FlashService.instance.busy) return 0;
        final id = _readStr(boardPtr, boardLen);
        unawaited(FlashService.instance.fetchBoard(id).catchError((_) => false));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halFlashWrite = WasmFunction(
      (int devPtr, int devLen, int boardPtr, int boardLen, int wipe) {
        if (devLen <= 0 || boardLen <= 0 || FlashService.instance.busy) return 0;
        final dev = _readStr(devPtr, devLen);
        final board = _readStr(boardPtr, boardLen);
        unawaited(FlashService.instance
            .writeBoard(dev, board, wipe: wipe != 0)
            .catchError((_) => false));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halFlashSetup = WasmFunction(
      (int devPtr, int devLen, int jsonPtr, int jsonLen) {
        if (devLen <= 0 || jsonLen <= 0 || FlashService.instance.busy) return 0;
        final dev = _readStr(devPtr, devLen);
        Map<String, dynamic> j;
        try {
          j = (jsonDecode(_readStr(jsonPtr, jsonLen)) as Map).cast<String, dynamic>();
        } catch (_) {
          return 0;
        }
        final set = <String, String>{
          for (final e in ((j['set'] as Map?) ?? const {}).entries) '${e.key}': '${e.value}',
        };
        if (set.isNotEmpty) {
          final bad = ConsoleSetup(set).problem();
          if (bad != null) {
            FlashService.instance.refuse(bad);
            return 0;
          }
        }
        final install = j['install'] as String? ?? '';
        final f = install.isNotEmpty
            ? FlashService.instance.writeBoard(dev, install, wipe: j['wipe'] == true, settings: set)
            : FlashService.instance.setUpDevice(dev, set, claim: j['claim'] == true);
        unawaited(f.catchError((_) => false));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halFlashCancel = WasmFunction(
      () {
        FlashService.instance.cancel();
        return 1;
      },
      params: const [],
      results: [ValueTy.i32],
    );
    final halFlashState = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes = utf8.encode(jsonEncode(FlashService.instance.stateJson()));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Firmware over the air (firmware/docs/update-carriers.md): the bytes,
    // the signing and the transfer are the core's (XprsFwUpdate); a wapp
    // names the station and the road, watches `core.fwup`, reads one state.
    final halFwupStart = WasmFunction(
      (int jsonPtr, int jsonLen) {
        if (jsonLen <= 0 || XprsFwUpdate.instance.busy) return 0;
        Map<String, dynamic> j;
        try {
          j = (jsonDecode(_readStr(jsonPtr, jsonLen)) as Map).cast<String, dynamic>();
        } catch (_) {
          return 0;
        }
        unawaited(XprsFwUpdate.instance.start(j).catchError((_) => false));
        return 1;
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halFwupCancel = WasmFunction(
      () {
        unawaited(XprsFwUpdate.instance.cancel());
        return 1;
      },
      params: const [],
      results: [ValueTy.i32],
    );
    final halFwupState = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes = utf8.encode(jsonEncode(XprsFwUpdate.instance.state()));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    final halXprsTraffic = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes = utf8.encode(XprsMonitor.instance.trafficJson());
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halMeshDevices = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes = utf8.encode(MeshService.instance.peopleSectionsJson());
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // M2/M3: custody store counters + live transfers + tunables.
    final halMeshScfStatus = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes =
            utf8.encode(jsonEncode(MeshService.instance.storeStatus()));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // What this device is holding for other people. Read-only and generic: the
    // rows as stored, so a viewer can show WHAT is being carried and not only
    // how much (hal_mesh_scf_status already gives the counts).
    final halMeshHeld = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes = utf8.encode(jsonEncode(MeshService.instance.held()));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    final halMeshTransfers = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final bytes =
            utf8.encode(jsonEncode(MeshService.instance.transfers()));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );
    // hal_mesh_set_pref("key=value"): msgQuotaMb / bulkQuotaMb (persisted via
    // the shared prefs by the caller side later; live-applied immediately).
    final halMeshSetPref = WasmFunction(
      (int ptr, int len) {
        final kv = _readUtf8(ptr, len);
        final eq = kv.indexOf('=');
        if (eq <= 0) return -1;
        final key = kv.substring(0, eq);
        final v = int.tryParse(kv.substring(eq + 1)) ?? -1;
        if (v < 0) return -1;
        return MeshService.instance.setQuotaPref(key, v) ? 0 : -1;
      },
      params: [ValueTy.i32, ValueTy.i32], results: [ValueTy.i32],
    );

    // hal_xprs_send: air one caller-composed XPRS wire (validated, signed
    // when it speaks as this station, scope rules applied). 0 = queued,
    // -1 = did not parse. Fire-and-forget.
    // hal_xprs_send(json, len, id_out, id_cap): air one packet a wapp names
    // in its JSON form (XPRS.md 4.10). The core builds the wire, signs it as
    // this station, splits it, airs it, and writes the packet's section 5
    // identifier into id_out (a C string, NUL included; pass at least 7
    // bytes, or 0/0 when not wanted) so the wapp can tie an answer's r: to
    // it without ever encoding a wire itself. 0 queued, -1 invalid, -2 not a
    // member of that closed group (26.7).
    final halXprsSend = WasmFunction(
      (int ptr, int len, int idPtr, int idCap) {
        final p = _packetIn(_readStr(ptr, len));
        if (p == null) return -1;
        final wire = p.encode();
        if (idCap > 0) {
          writeWappId(_memory!.view, idPtr, idCap, xprsIdentifier(p));
        }
        // A packet whose `m:` does not fit is the core's to split (6.6):
        // publishWire airs it as parts, signed once over the whole (9.1.1),
        // and every receiver rejoins it before a wapp sees it. Only an
        // envelope that does not fit on its own is refused.
        if (!p.fits) {
          if (!p.has('m') || !p.without(const {'m', 'sig'}).fits) return -1;
        }
        // The core's answer, given at once: -2 is "not a member of that
        // closed group" (26.7). publishWire applies the same rule for every
        // caller; this lets the wapp say why instead of "could not send".
        if (!XprsPublisher.instance.mayAir(p)) return -2;
        // A command to a station is the core's to deliver: aired again until
        // it is answered, and reported on xprs.status.tx when it never is.
        if (XprsCommandCourier.instance.send(wire)) return 0;
        unawaited(XprsPublisher.instance.publishWire(wire));
        return 0;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );

    // hal_xprs_unlock: open a redacted message (§9.2.1). The wapp shows bars and
    // taps; it never sees the `xr:` blob, a key, or the cipher — all of that is
    // here. Asynchronous: the derivation (PBKDF2 100k) is heavy and must not
    // block the UI isolate (architecture §2), so this returns 0 at once and the
    // answer arrives on the `xprs.unlock` event. `pass` empty = try the
    // remembered passphrases and the default; non-empty = try that one and
    // remember it if it opens the message.
    final halXprsUnlock = WasmFunction(
      (int idPtr, int idLen, int passPtr, int passLen) {
        final id = _readStr(idPtr, idLen).trim();
        final pass = _readStr(passPtr, passLen);
        if (id.isEmpty) return -1;
        unawaited(XprsRedaction.instance.open(id, pass));
        return 0;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );

    // hal_xprs_post: THE ONE DOOR a wapp says anything through.
    //
    // A JSON object names WHERE and WHAT, never the packet:
    //   to       a callsign, a closed group's X5 callsign or an open group's
    //            name; absent = everybody in reach under `scope`
    //   scope    local | regional | global | ISO 3166-1 codes (9.11)
    //   text     the words (a file token in them travels as `file:`, 7.7)
    //   r        the §5 identifier they answer (7.4)
    //   kind     "status": a status (XPRS.md 16) instead of a message: to
    //            everybody in range, `r` a reply, `edit`/`withdraw` as below
    //   react    like | unlike | repost | unrepost: a reaction (7.5, 7.5.1)
    //            on `r` instead of words; a repost re-airs the original
    //   edit     correct one's own message (7.8.1)
    //   withdraw take one's own message back (7.8.2)
    //   want     1 seal, 2 hold for the recipient's key rather than
    //            refuse, 4 ask to join a closed group (10.3)
    //   hide     words with ((...)) spans to hide behind `pass` (9.2.1);
    //            answered on `xprs.redacted`, this returns 2
    // The core composes, seals, signs, splits and airs it (XprsSend.post),
    // the same way for every room kind. Returns 1 sealed, 2 plain, 3 plain
    // to another network, 4 held for the key, -1 no key, -2 not a member,
    // -3 can never be sealed, 0 malformed (XprsSendOutcome.code), and writes
    // the §5 identifier to [idOut].
    final halXprsPost = WasmFunction(
      (int jPtr, int jLen, int idOut, int idCap) {
        Map<String, dynamic> j;
        try {
          j = (jsonDecode(_readStr(jPtr, jLen)) as Map).cast<String, dynamic>();
        } catch (_) {
          return 0;
        }
        String f(String k) => (j[k] ?? '').toString();
        final to = f('to').trim();
        final scope = f('scope').trim().toLowerCase();
        if (j['hide'] == true) {
          if (f('text').isEmpty) return 0;
          final convo = to.isNotEmpty
              ? (to.toUpperCase().startsWith('X5') || xprsIsOpenGroupName(to)
                  ? '#${to.toUpperCase()}'
                  : to.toUpperCase())
              : '#${(scope.isEmpty ? 'local' : scope).toUpperCase()}';
          unawaited(XprsRedaction.instance
              .hide(convo, f('text'), f('pass'), parent: f('r')));
          return 2;
        }
        final want = (j['want'] as num?)?.toInt() ?? 0;
        final r = XprsSend.instance.post(
          to: to,
          scope: scope,
          text: f('text'),
          replyTo: f('r'),
          react: f('react'),
          editOf: f('edit'),
          withdraw: f('withdraw'),
          private: (want & 1) != 0,
          holdForKey: (want & 2) != 0,
          joinRequest: (want & 4) != 0,
          kind: f('kind').trim().toLowerCase(),
        );
        if (r.ok && idCap > 0) {
          writeWappId(_memory!.view, idOut, idCap, r.id);
        }
        return r.code;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );

    // hal_xprs_read: a person opened a message. THE ONE RECEIPT A WAPP OWNS.
    //
    // §13.7 has two states and the core can only know one of them. That a
    // message arrived is a fact about bytes, so the core composes `s:ack`
    // itself, at delivery. That a person READ it is a fact about a screen, and
    // the wapp drawing that screen is the only thing in the process that knows.
    //
    // So the wapp reports the event and nothing else: an identifier, and the
    // core does the rest — §13.7.1's exclusions, the signature, the lane. It
    // does NOT compose a receipt, invent a correlation id, or choose a
    // transport, all of which chat used to do in a private dialect of its own
    // (`?ACK <am> r`) that no other station spoke.
    //
    // 0 = a read receipt was composed and aired. -1 = nothing was, which is
    // ordinary: the message may have aged out of the remembered set, or
    // §13.7.1 may refuse a receipt for it (a group, a broadcast, a stranger).
    final halXprsRead = WasmFunction(
      (int ptr, int len) {
        final id = _readStr(ptr, len).trim().toLowerCase();
        if (id.isEmpty) return -1;
        final r = XprsReceipt.composeRead(id,
            selfCallsign: MeshService.instance.tableCallsign);
        if (r == null) return -1;
        XprsReceiptCounters.readSent++;
        // Send the read receipt back the lane the message arrived on, not
        // whatever the sender last declared — see XprsReceipt._bearer. Null
        // (aged out) falls through to the publisher's own choice.
        unawaited(XprsPublisher.instance.publishWire(r.encode(),
            slot: 'read:$id',
            verbatim: true,
            prefer: XprsReceipt.bearerFor(id)));
        return 0;
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );

    // hal_xprs_history: the persistent spool, past the monitor's 200-ring.
    // Read-only; the query is a JSON filter and the reply is rows newest
    // first. Runs synchronously on an indexed table with the limit clamped —
    // the same cost class as the other hal reads.
    final halXprsHistory = WasmFunction(
      (int qPtr, int qLen, int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        int? sinceMs, untilMs;
        String? only, from;
        XprsKind? kind;
        var badKind = false;
        List<String>? types;
        List<String>? to;
        String? room;
        String? id;
        var limit = 200;
        try {
          final q = jsonDecode(_readStr(qPtr, qLen)) as Map<String, dynamic>;
          // One packet by its section 5 identifier: the primary key, so a
          // message's Info page reads its own row and nothing else.
          final i = q['id'];
          if (i is String && i.isNotEmpty) id = i;
          sinceMs = xprsParseTs(q['since'] as String?);
          untilMs = xprsParseTs(q['until'] as String?);
          only = q['only'] as String?;
          // Exactly one author, and every author of one kind: both on the
          // (fromc, pts) index, so "what did this device say" and "which
          // devices does the archive know" are not a scan of the spool.
          from = q['from'] as String?;
          final k = q['kind'];
          if (k is String && k.isNotEmpty) {
            kind = xprsKindFromWord(k);
            badKind = kind == null;
          }
          final t = q['types'];
          if (t is List) types = t.map((e) => e.toString()).toList();
          // Destination list, "" meaning undirected — so a room asks for the
          // rows it can render instead of sieving the newest N and losing the
          // window to custody re-airs (see XprsArchive.query).
          final d = q['to'];
          if (d is List) to = d.map((e) => e.toString()).toList();
          // One chat room (9.11.1), by the scope its author wrote: a room
          // asks for its own conversation, so a busy Regional cannot fill
          // the window and leave Local looking empty.
          final sc = q['scope'];
          if (sc is String && sc.isNotEmpty) room = sc;
          limit = (q['limit'] as num?)?.toInt() ?? 200;
        } catch (_) {}
        // A wapp reading one station's messages is the core's cue to fetch
        // what the archivers hold for it (12.6, XprsFetch): the wapp learns
        // nothing of where they were, and reads them from this same store
        // once they land. Throttled and skipped in earshot by the fetch.
        final about = (from ?? only ?? '').trim();
        // A lookup by identifier is a question about one row already held,
        // never a cue to fetch anything.
        if (about.isNotEmpty &&
            id == null &&
            !badKind &&
            (types == null || types.contains('message')) &&
            xprsAddressesStation(about)) {
          XprsFetch.instance.requestStation(about, reason: 'history');
        }
        final asked = Stopwatch()..start();
        final bytes = utf8.encode(jsonEncode(badKind
            ? const []
            : _packetRows(XprsArchive.instance.query(
                sinceMs: sinceMs,
                untilMs: untilMs,
                only: only,
                types: types,
                to: to,
                from: from,
                fromKind: kind,
                room: room,
                id: id,
                limit: limit.clamp(1, 200)))));
        WappCost.add(_appId ?? '?', 'history', asked.elapsedMicroseconds);
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_groups: the closed groups this station knows and what WE are in
    // each of them (section 26). A wapp cannot work this out for itself — the
    // answer is a replay of signed acts against a key map the host owns — and
    // it is not a transport decision, so it belongs here rather than in a wapp.
    // A group's readable name travels in its own `t:identity` (`nick:`), so a
    // MEMBER can know it.
    //
    // Latched, because the answer stops changing: an identity is re-announced
    // every half hour and collapses to one row per callsign, so this is a
    // question worth asking once. A miss is remembered too, with a retry
    // window — otherwise a group whose announcement has not arrived is
    // re-queried on every poll for the life of the process, which is the shape
    // docs/performance.md 3.2 calls "work redone forever".
    const nickRetryMs = 10 * 1000;
    String groupNick(String call) {
      // The chain's name is in memory and follows a rename; only the
      // archive fallback is latched.
      final named = wappGroupName(call,
          chainNick: XprsGroups.instance.nickOf(call), identityWires: const []);
      if (named.isNotEmpty) return named;
      final now = DateTime.now().millisecondsSinceEpoch;
      final hit = _groupNickCache[call];
      if (hit != null && (hit.nick.isNotEmpty || now < hit.retryAtMs)) {
        return hit.nick;
      }
      // Indexed on (type, fromc), newest first, at most four rows (the
      // archive keeps about that many per callsign).
      final nick = wappGroupName(call, chainNick: '', identityWires: [
        for (final r in XprsArchive.instance
            .query(types: const ['identity'], from: call, limit: 4))
          if (r['wire'] is String) r['wire'] as String,
      ]);
      _groupNickCache[call] =
          (nick: nick, retryAtMs: now + nickRetryMs);
      return nick;
    }
    final halXprsGroups = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final me = MeshService.instance.tableCallsign.trim().toUpperCase();
        final mine = {
          for (final g in XprsGroups.instance.administered()) g.call: g.nick
        };
        // And the closed groups this station only READS (followed by name,
        // 10.7.1): their rooms are named like any other.
        // Folders (26.2): the group each one is listed under, decided once
        // in the core so every wapp draws the same tree. A folder is listed
        // from the moment its group lists it: its own founding may still be
        // on its way (Embaixada drew 7 of 22, 2026-12-23).
        final tree = XprsGroups.instance.parents();
        final calls = <String>{
          ...mine.keys,
          ...XprsGroups.instance.known,
          ...tree.keys,
          for (final f in XprsArchive.instance.followedGroups)
            if (f.startsWith('X5')) f,
        };
        final out = <Map<String, dynamic>>[];
        final followed = XprsArchive.instance.followedGroups;
        final ordered = wappGroupsOursFirst(calls,
            admin: mine.containsKey,
            ours: (c) {
              final r = XprsGroups.instance.rosterOf(c);
              return (r.roles[me] ?? XprsRole.none) != XprsRole.none ||
                  r.offers.containsKey(me);
            },
            followed: followed.contains,
            parentOf: (c) => tree[c]);
        for (final c in ordered) {
          final r = XprsGroups.instance.rosterOf(c,
              haveKey: XprsGroups.instance.keyResolver?.call(c) != null);
          // The admin is the person the chain of handovers names now
          // (XPRS.md 10.6); `mine` is that answer for this person.
          final held = r.roles[me] ?? XprsRole.none;
          final holds = held == XprsRole.member || held == XprsRole.mod;
          // A member offered the moderator role stays a member while the
          // offer waits (10.3); `offer` says what they are being asked.
          final role = mine.containsKey(c)
              ? XprsRole.admin
              : r.offers.containsKey(me) && !holds
                  ? XprsRole.invited
                  : held;
          out.add({
            'call': c,
            'nick': (mine[c]?.isNotEmpty ?? false) ? mine[c]! : groupNick(c),
            'role': role.name,
            'admin': mine.containsKey(c),
            'members': r.roles.entries
                .where((e) =>
                    e.key != c &&
                    (e.value == XprsRole.member ||
                        e.value == XprsRole.mod ||
                        e.value == XprsRole.admin))
                .length,
            'candidates': r.offers.length,
            'verified': r.verified,
            // 10.7.1: anyone reads a public group; a private one is sealed.
            'public': XprsGroupRead.instance.isPublic(c),
            // 10.4.2: closed to new posts (its admin and moderators still post).
            if (r.closed) 'closed': true,
            if (holds && r.offerRoles[me] == XprsRole.mod) 'offer': 'mod',
            // Who runs it (10.6), and a handover waiting: to the admin, whom
            // it names; to the one named, an offer to take it over.
            if (r.admin.isNotEmpty) 'adminCall': r.admin,
            if (r.handover != null && mine.containsKey(c))
              'handover': r.handover!.to,
            if (r.handover?.to == NostrCrypto.bareCallsign(me)) 'offer': 'admin',
            if (tree[c] != null) 'parent': tree[c],
            // The Telegram group it is, as its admin stated (6.3.3, 10.1).
            'telegram': ?XprsPeople.instance
                .valuesOf(c, XprsIdType.telegram)
                .firstOrNull,
          });
        }
        // What does not fit is left off the end (strangers' groups), not the
        // whole answer: a negative length left the wapp with no groups at all.
        var bytes = utf8.encode(jsonEncode(out));
        while (bytes.length > outCap && out.length > 1) {
          out.removeRange((out.length * 3) ~/ 4, out.length);
          bytes = utf8.encode(jsonEncode(out));
        }
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_group_roster(group, out, cap): ONE group's roster as a flat JSON
    // array `[{"call","role","state"}]` — the callsigns the member panel shows,
    // which hal_xprs_groups only counts. `state` is "member" for a full member
    // (role member/mod/admin) or "invited" for an open offer (26.3.1: not a
    // member until they accept). The group itself (26.1's self-admin) is never
    // listed. A verified group whose own device holds the key shows us even if
    // an old group never self-granted us.
    final halXprsGroupRoster = WasmFunction(
      (int gPtr, int gLen, int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final g = _readStr(gPtr, gLen).trim().replaceFirst('#', '').toUpperCase();
        if (g.isEmpty) return 0;
        if (xprsIsOpenGroupName(g)) {
          // An open group (XPRS.md 10.10.4) has no members, only the
          // moderators its record names, each with who appointed them
          // (`*` for a moderator of the public rooms): what a dismissal
          // takes with it is read from `by`.
          final rows = [
            for (final e in XprsOpenGroupMods.instance.rosterOf(g).mods.entries)
              {'call': e.key, 'role': 'mod', 'state': 'member', 'by': e.value},
          ];
          final b = utf8.encode(jsonEncode(rows));
          if (b.length > outCap) return -b.length;
          return _writeBytes(outPtr, outCap, Uint8List.fromList(b));
        }
        final me = MeshService.instance.tableCallsign.trim().toUpperCase();
        final haveKey = XprsGroups.instance.keyResolver?.call(g) != null;
        final r = XprsGroups.instance.rosterOf(g, haveKey: haveKey);
        final out = <Map<String, String>>[];
        for (final e in r.roles.entries) {
          if (e.key == g) continue; // the group is its own admin (26.1)
          if (e.value == XprsRole.member ||
              e.value == XprsRole.mod ||
              e.value == XprsRole.admin) {
            out.add({
              'call': e.key,
              'role': e.value.name,
              'state': 'member',
              // Asked to moderate and not yet answered (10.3).
              if (r.offerRoles[e.key] == XprsRole.mod) 'offer': 'mod',
            });
          }
        }
        // The admin is whoever the chain of handovers names now (10.6).
        if (XprsGroups.instance.administers(g) && me.isNotEmpty) {
          out.removeWhere((m) => m['call'] == me);
          out.insert(0, {'call': me, 'role': 'admin', 'state': 'member'});
        }
        for (final k in r.offers.keys) {
          if (!out.any((m) => m['call'] == k)) {
            out.add({'call': k, 'role': 'invited', 'state': 'invited'});
          }
        }
        // The name each person gave themselves (their verified t:identity),
        // so the panel reads "Bea (X13SUZ)". One keyed read per callsign,
        // cached after; a very large roster stays callsign-only.
        if (out.length <= 300) {
          for (final m in out) {
            final n = XprsProfiles.instance.nickFor(m['call']!);
            if (n != null && n.isNotEmpty) m['nick'] = n;
          }
        }
        final bytes = utf8.encode(jsonEncode(out));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_group_create(nick, out, cap): mint a closed group (26.1) and
    // write its X5 callsign into `out`. The key is generated and kept HERE;
    // the wapp gets a name for the group, never the key. Same door the Groups
    // page and POST /api/xprs/group/create go through (XprsGroupOps.create),
    // so the self-grant, the self-acceptance and the announcement happen for
    // every caller alike. Composing is synchronous and airing is not, the
    // contract hal_xprs_post has: the callsign is written before anything
    // is aired, so the wapp can open the room at once (architecture.md 4).
    // Bytes written, -1 when no group could be minted (no profile open).
    final halXprsGroupCreate = WasmFunction(
      (int nPtr, int nLen, int outPtr, int outCap) {
        if (outCap <= 0) return -1;
        final nick = nLen > 0 ? _readStr(nPtr, nLen) : '';
        // A store that fails must come back as a refusal the wapp can say,
        // not an exception through the wasm boundary. And never with the
        // exception's text: a failed INSERT here carries the group's nsec in
        // its bound parameters.
        final ({String callsign, String nick})? g;
        try {
          g = XprsGroupOps.create(nick: nick);
        } catch (e) {
          LogService.instance.add('xprs: group create failed (${e.runtimeType})');
          return -1;
        }
        if (g == null) return -1;
        return _writeStr(outPtr, outCap, g.callsign);
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_group_candidates(count, out, cap): none. A group's callsign
    // derives from its founding (XPRS.md 10.1), so there is nothing to pick
    // before it is founded; 0 tells a wapp to found it with
    // hal_xprs_group_create.
    final halXprsGroupCandidates = WasmFunction(
      (int count, int outPtr, int outCap) => 0,
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_group_create_as(nick, call, out, cap): hal_xprs_group_create;
    // [call] is ignored, the founding decides the callsign (10.1).
    final halXprsGroupCreateAs = WasmFunction(
      (int nPtr, int nLen, int cPtr, int cLen, int outPtr, int outCap) {
        if (outCap <= 0) return -1;
        final nick = nLen > 0 ? _readStr(nPtr, nLen) : '';
        final ({String callsign, String nick})? g;
        try {
          g = XprsGroupOps.create(nick: nick);
        } catch (e) {
          LogService.instance.add('xprs: group create failed (${e.runtimeType})');
          return -1;
        }
        if (g == null) return -1;
        return _writeStr(outPtr, outCap, g.callsign);
      },
      params: [
        ValueTy.i32, ValueTy.i32, ValueTy.i32,
        ValueTy.i32, ValueTy.i32, ValueTy.i32,
      ],
      results: [ValueTy.i32],
    );
    // hal_xprs_group_invite(group, call): the group offers membership to one
    // station (26.3, a grant with role member). Signed with the group's key,
    // which only the admin holds, so the wapp asks and the core signs; the
    // invitee is not a member until they accept (26.3.1). Same door as the
    // Groups page and POST /api/xprs/group/grant (XprsGroupOps.grant): our own
    // roster moves now and core.groups fires, airing is fire-and-forget.
    // 0 = offered, -1 = refused (not the admin, or nothing to offer).
    final halXprsGroupInvite = WasmFunction(
      (int gPtr, int gLen, int cPtr, int cLen) {
        final g =
            _readStr(gPtr, gLen).trim().replaceFirst('#', '').toUpperCase();
        // One callsign, or several separated by commas: 26.3 makes
        // "admitting a dozen people one packet rather than a dozen", and a
        // folder offered to a whole group is exactly that dozen. Eight per
        // act keeps the grant inside one packet.
        final calls = [
          for (final c in _readStr(cPtr, cLen).split(','))
            if (c.trim().isNotEmpty) c.trim().toUpperCase(),
        ];
        if (g.isEmpty || calls.isEmpty) return -1;
        try {
          var ok = true;
          for (var i = 0; i < calls.length; i += 8) {
            final chunk = calls.sublist(i, (i + 8).clamp(0, calls.length));
            ok &= XprsGroupOps.grant(g, chunk, role: 'member').ok;
          }
          return ok ? 0 : -1;
        } catch (e) {
          LogService.instance.add('xprs: group invite failed (${e.runtimeType})');
          return -1;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_group_remove(group, call): the group takes a member's place
    // away (26.3, a revoke). Signed with the group key, so only the admin;
    // no acceptance needed (10.3.1). Same door as the Groups page.
    // 0 = removed, -1 = refused (not the admin).
    final halXprsGroupRemove = WasmFunction(
      (int gPtr, int gLen, int cPtr, int cLen) {
        final g =
            _readStr(gPtr, gLen).trim().replaceFirst('#', '').toUpperCase();
        final c = _readStr(cPtr, cLen).trim().toUpperCase();
        if (g.isEmpty || c.isEmpty) return -1;
        try {
          return XprsGroupOps.revoke(g, [c]).ok ? 0 : -1;
        } catch (e) {
          LogService.instance.add('xprs: group remove failed (${e.runtimeType})');
          return -1;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_group_appoint(group, call, on): the admin makes a member a
    // moderator (on=1: a `grant role:mod` offer they accept) or takes the
    // role back (on=0: a plain grant, which makes a member, at once), XPRS.md 10.3. Only the
    // admin appoints. 0 = done, -1 = refused.
    final halXprsGroupAppoint = WasmFunction(
      (int gPtr, int gLen, int cPtr, int cLen, int on) {
        final g =
            _readStr(gPtr, gLen).trim().replaceFirst('#', '').toUpperCase();
        final c = _readStr(cPtr, cLen).trim().toUpperCase();
        if (g.isNotEmpty && c.isNotEmpty && xprsIsOpenGroupName(g)) {
          // An open group: any of its moderators names another, and
          // dismisses one of their own line (10.10.4). The core signs with
          // the profile's key and refuses who may not; -2 says so.
          try {
            final why = on != 0
                ? XprsOpenGroupOps.appoint(g, c)
                : XprsOpenGroupOps.dismiss(g, c);
            if (why == null) return 0;
            return why.startsWith('not a moderator') ||
                    why.startsWith('only who appointed')
                ? -2
                : -1;
          } catch (e) {
            LogService.instance
                .add('xprs: open group appoint failed (${e.runtimeType})');
            return -1;
          }
        }
        if (g.isEmpty || c.isEmpty || !XprsGroups.instance.administers(g)) {
          return -1;
        }
        try {
          return XprsGroupOps.grant(g, [c], role: on != 0 ? 'mod' : '').ok
              ? 0
              : -1;
        } catch (e) {
          LogService.instance.add('xprs: group appoint failed (${e.runtimeType})');
          return -1;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_group_private(group, on): the admin makes a group private
    // (on=1: sealed with a reading key, members read) or public (on=0: anyone
    // reads, members post), XPRS.md 10.7.1. 0 = done, -1 = not the admin.
    final halXprsGroupPrivate = WasmFunction(
      (int gPtr, int gLen, int on) {
        final g =
            _readStr(gPtr, gLen).trim().replaceFirst('#', '').toUpperCase();
        if (g.isEmpty) return -1;
        return XprsGroupRead.instance.setPrivate(g, on != 0) ? 0 : -1;
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_group_leave(group): this station leaves a closed group
    // (10.3.1's `leave:group`), signed with the PROFILE key: the member's
    // own decision, recorded so the roster says they went. 0 = left, -1 =
    // refused (not a member).
    final halXprsGroupLeave = WasmFunction(
      (int gPtr, int gLen) {
        final g =
            _readStr(gPtr, gLen).trim().replaceFirst('#', '').toUpperCase();
        final me = MeshService.instance.tableCallsign.trim().toUpperCase();
        if (g.isEmpty || me.isEmpty) return -1;
        try {
          return XprsGroupOps.leave(g, me).ok ? 0 : -1;
        } catch (e) {
          LogService.instance.add('xprs: group leave failed (${e.runtimeType})');
          return -1;
        }
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_group_moderation(group, out, cap): the edits and removals of
    // other people's publications that are in force in ONE closed group
    // (XPRS.md 10.4.1), as a JSON array
    // `[{"id","kind":"edit"|"remove","target","signer","srole":"mod"|"admin",
    // "ts":<epoch s>,"text"}]`, oldest first. The core has verified each
    // signature and judged the signer's authority at the act's own `ts:`, and
    // left out what the admin voided. Whether an act BINDS the publication's
    // author is for the holder of the original to judge, with
    // hal_xprs_group_role_at. Bytes written, negated size if `out` is small.
    final halXprsGroupModeration = WasmFunction(
      (int gPtr, int gLen, int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final g =
            _readStr(gPtr, gLen).trim().replaceFirst('#', '').toUpperCase();
        if (g.isEmpty) return 0;
        if (xprsIsOpenGroupName(g)) {
          // An open group (10.10.4): what its moderators removed, as the
          // core's replay of its record has it. Removal only.
          final ids = XprsOpenGroupMods.instance.rosterOf(g).removed.toList();
          final from = ids.length > 150 ? ids.length - 150 : 0;
          final rows = [
            for (final t in ids.sublist(from))
              {'id': '*$t', 'kind': 'remove', 'target': t, 'signer': '',
               'srole': 'mod', 'ts': 0, 'text': ''},
          ];
          final b = utf8.encode(jsonEncode(rows));
          if (b.length > outCap) return -b.length;
          return _writeBytes(outPtr, outCap, Uint8List.fromList(b));
        }
        if (g == '*') {
          // The public rooms (XPRS.md 10.10.3): what the listed moderators
          // removed, newest last, as the core judged it. Removal only, so
          // every row is one; the newest 150 fit the wapp's buffer.
          final ids = XprsPublicModerators.instance.removed.toList();
          final from = ids.length > 150 ? ids.length - 150 : 0;
          final rows = [
            for (final t in ids.sublist(from))
              {'id': '*$t', 'kind': 'remove', 'target': t, 'signer': '',
               'srole': 'mod', 'ts': 0, 'text': ''},
          ];
          final b = utf8.encode(jsonEncode(rows));
          if (b.length > outCap) return -b.length;
          return _writeBytes(outPtr, outCap, Uint8List.fromList(b));
        }
        final acts = XprsGroups.instance.moderationOf(g);
        final out = <Map<String, Object>>[
          for (final a in acts)
            {
              'id': a.id,
              'kind': a.kind,
              'target': a.target,
              'signer': a.signer,
              'srole': a.signerRole == XprsRole.admin ? 'admin' : 'mod',
              'ts': a.tsMs ~/ 1000,
              'text': a.text,
            },
        ];
        final bytes = utf8.encode(jsonEncode(out));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_group_role_at(group, call, ts): what a callsign was in a closed
    // group at a moment (epoch seconds), by replaying the record as it stood
    // (XPRS.md 10.4). 0 none, 1 invited, 2 member, 3 moderator, 4 admin. The
    // wapp asks it to compare the author's role with the moderator's when it
    // judges a moderation act on a publication it holds.
    final halXprsGroupRoleAt = WasmFunction(
      (int gPtr, int gLen, int cPtr, int cLen, int ts) {
        final g =
            _readStr(gPtr, gLen).trim().replaceFirst('#', '').toUpperCase();
        final c = _readStr(cPtr, cLen).trim().toUpperCase();
        if (g.isEmpty || c.isEmpty) return 0;
        if (xprsIsOpenGroupName(g)) {
          // An open group (10.10.4): 4 for our own person when its key is
          // published as a moderator, 3 for a moderator the group's record
          // names, 0 otherwise.
          final me = XprsArchive.instance.selfCallsign.trim().toUpperCase();
          if (me.isNotEmpty &&
              NostrCrypto.bareCallsign(c) == NostrCrypto.bareCallsign(me)) {
            return XprsOpenGroupOps.roleOf(g);
          }
          return XprsOpenGroupMods.instance.isMod(g, c) ? 3 : 0;
        }
        if (g == '*') {
          // The public rooms' authority is a key on the published list, and
          // the only key this station can speak for is its own profile's.
          final me = XprsArchive.instance.selfCallsign.trim().toUpperCase();
          final own = me.isNotEmpty &&
              NostrCrypto.bareCallsign(c) == NostrCrypto.bareCallsign(me);
          return own && XprsPublicModOps.listed ? 3 : 0;
        }
        return switch (XprsGroups.instance.roleAt(g, c, ts * 1000)) {
          XprsRole.invited => 1,
          XprsRole.member => 2,
          XprsRole.mod => 3,
          XprsRole.admin => 4,
          _ => 0,
        };
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_group_moderate(group, target, text, kind): a moderator's or the
    // admin's act on somebody else's publication (XPRS.md 10.4.1). kind 1
    // replaces its text with `text`, kind 2 removes it (the text is ignored).
    // The core signs as the group when this station is its admin, as itself
    // when it is a moderator, and refuses anybody else. 0 = aired, -1 = not a
    // valid request or it did not fit one packet, -2 = not a moderator or the
    // admin of that group.
    final halXprsGroupModerate = WasmFunction(
      (int gPtr, int gLen, int tPtr, int tLen, int xPtr, int xLen, int kind) {
        final g =
            _readStr(gPtr, gLen).trim().replaceFirst('#', '').toUpperCase();
        final target = _readStr(tPtr, tLen).trim().toLowerCase();
        final text = xLen > 0 ? _readStr(xPtr, xLen) : '';
        if (g.isEmpty || target.isEmpty || (kind != 1 && kind != 2)) return -1;
        if (kind == 1 && text.trim().isEmpty) return -1;
        if (xprsIsOpenGroupName(g)) {
          // An open group: removal only, by one of its moderators (10.10.4).
          if (kind != 2) return -1;
          try {
            final why = XprsOpenGroupOps.remove(g, target);
            if (why == null) return 0;
            return why.startsWith('not a moderator') ? -2 : -1;
          } catch (e) {
            LogService.instance
                .add('xprs: open group removal failed (${e.runtimeType})');
            return -1;
          }
        }
        if (g == '*') {
          // The public rooms: removal only, by a listed key (10.10.3). The
          // core signs with the profile's key and refuses any other.
          if (kind != 2) return -1;
          try {
            final why = XprsPublicModOps.remove(target);
            if (why == null) return 0;
            return why.startsWith('not a moderator') ? -2 : -1;
          } catch (e) {
            LogService.instance
                .add('xprs: public removal failed (${e.runtimeType})');
            return -1;
          }
        }
        try {
          final r = XprsGroupOps.moderate(g, target,
              edit: kind == 1 ? text : null);
          if (r.ok) return 0;
          return (r.error ?? '').startsWith('only a moderator') ? -2 : -1;
        } catch (e) {
          LogService.instance
              .add('xprs: group moderate failed (${e.runtimeType})');
          return -1;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32,
        ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_group_folder(parent, nick, out, cap): a folder inside a
    // closed group, which XPRS.md 10.2 calls a subgroup: a group of its own,
    // minted and kept here like hal_xprs_group_create's, and listed by the
    // parent with `grant:<X5> role:sub`. Only the parent's admin can sign the
    // listing. Same contract as create: the folder's callsign is written
    // before anything is aired. Who is offered a place in it is the wapp's to
    // say, with hal_xprs_group_invite: membership does not travel down.
    // Bytes written, -1 when refused (not the admin, too deep, no profile).
    final halXprsGroupFolder = WasmFunction(
      (int pPtr, int pLen, int nPtr, int nLen, int outPtr, int outCap) {
        if (outCap <= 0) return -1;
        final parent =
            _readStr(pPtr, pLen).trim().replaceFirst('#', '').toUpperCase();
        final nick = nLen > 0 ? _readStr(nPtr, nLen) : '';
        if (parent.isEmpty) return -1;
        final ({String callsign, String nick})? g;
        try {
          g = XprsGroupOps.createFolder(parent, nick: nick);
        } catch (e) {
          LogService.instance.add('xprs: folder create failed (${e.runtimeType})');
          return -1;
        }
        if (g == null) return -1;
        return _writeStr(outPtr, outCap, g.callsign);
      },
      params: [
        ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32,
        ValueTy.i32
      ],
      results: [ValueTy.i32],
    );
    // hal_xprs_group_picture(group, token): the group's picture, announced
    // in its own `t:identity` (XPRS.md 6.3.2, a group being a station, 10.1)
    // and signed with the group key, so only its admin can set it. [token]
    // is the `file:` reference the host's picture picker made (a small
    // square thumbnail, performance.md 8.17); empty takes the picture back.
    // Members' screens fetch and draw it like any station's picture.
    // 0 = announced, -1 = refused.
    final halXprsGroupPicture = WasmFunction(
      (int gPtr, int gLen, int tPtr, int tLen) {
        final g =
            _readStr(gPtr, gLen).trim().replaceFirst('#', '').toUpperCase();
        if (g.isEmpty) return -1;
        final token = tLen > 0 ? _readStr(tPtr, tLen).trim() : '';
        try {
          return XprsGroupOps.setPicture(g, token).ok ? 0 : -1;
        } catch (e) {
          LogService.instance.add('xprs: group picture failed (${e.runtimeType})');
          return -1;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_group_rename(group, nick): the group's name, changed by its
    // admin: the nick: of its own `t:identity` (XPRS.md 6.3.2, 10.1), signed
    // with the group key. A folder is a group (10.2), so this renames a
    // folder too. 0 = announced, -1 = refused (not the admin, no name).
    final halXprsGroupRename = WasmFunction(
      (int gPtr, int gLen, int nPtr, int nLen) {
        final g =
            _readStr(gPtr, gLen).trim().replaceFirst('#', '').toUpperCase();
        final nick = nLen > 0 ? _readStr(nPtr, nLen).trim() : '';
        if (g.isEmpty || nick.isEmpty) return -1;
        try {
          return XprsGroupOps.rename(g, nick).ok ? 0 : -1;
        } catch (e) {
          LogService.instance.add('xprs: group rename failed (${e.runtimeType})');
          return -1;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_group_rank(by, out, cap): public groups ranked across the
    // groups indexes of this station's archivers (XPRS.md 12.9.7). `by` is
    // `active` (posts this week and the last, posters breaking a tie),
    // `members` or `growing` (joins in the last four weeks); an open group
    // ranks under `active` only. Asking also reads any index an archiver
    // named since (at most once a minute); the answer to that arrives later
    // as core.groups. JSON:
    // {"sources":N,"rows":[{"g","name","open","members","posts","posters",
    // "joins"}]}, fifty rows at most. Negative: the buffer is too small.
    final halXprsGroupRank = WasmFunction(
      (int bPtr, int bLen, int outPtr, int outCap) {
        final by = _readStr(bPtr, bLen).trim();
        final r = xprsGroupRankRows(by);
        final bytes =
            utf8.encode(jsonEncode({'sources': r.sources, 'rows': r.rows}));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_group_closed(group, on): close the group to new posts, or
    // open it again (XPRS.md 10.4.2): `state:closed` / `state:open` under
    // t:moderate, signed by the group (its admin) or by a moderator.
    // hal_xprs_groups reports it as `closed`. 0 = announced, -1 = refused.
    final halXprsGroupClosed = WasmFunction(
      (int gPtr, int gLen, int on) {
        final g =
            _readStr(gPtr, gLen).trim().replaceFirst('#', '').toUpperCase();
        if (g.isEmpty) return -1;
        try {
          return XprsGroupOps.setClosed(g, on != 0).ok ? 0 : -1;
        } catch (e) {
          LogService.instance.add('xprs: group state failed (${e.runtimeType})');
          return -1;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_group_accept(group): this station takes up the membership it
    // was offered (26.3.1, the member's own half), or the group itself when a
    // handover names it (10.6, `accept:admin`). Signed with the PROFILE
    // key, the person speaking for themselves. The core finds the offer that
    // names us, so the wapp never handles a grant id; an offer that is gone
    // (withdrawn, or never made) is a refusal. Same door as the Groups page
    // and POST /api/xprs/group/accept (XprsGroupOps.accept).
    // 0 = joined, -1 = refused (no offer for this station).
    final halXprsGroupAccept = WasmFunction(
      (int gPtr, int gLen) {
        final g =
            _readStr(gPtr, gLen).trim().replaceFirst('#', '').toUpperCase();
        final me = MeshService.instance.tableCallsign.trim().toUpperCase();
        if (g.isEmpty || me.isEmpty) return -1;
        try {
          final h = XprsGroups.instance.chainOf(g)?.pending;
          if (h != null && h.to == NostrCrypto.bareCallsign(me)) {
            return XprsGroupOps.takeOver(g).ok ? 0 : -1;
          }
          final r = XprsGroups.instance.rosterOf(g,
              haveKey: XprsGroups.instance.keyResolver?.call(g) != null);
          final offer = r.offers[me];
          if (offer == null) return -1;
          // The offered role is the word of the answer (26.3.1): `accept:mod`
          // takes up a moderator's place, `accept:member` a member's.
          final role = r.offerRoles[me] == XprsRole.mod ? 'mod' : 'member';
          return XprsGroupOps.accept(g, me, offer, role: role).ok ? 0 : -1;
        } catch (e) {
          LogService.instance.add('xprs: group accept failed (${e.runtimeType})');
          return -1;
        }
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_group_handover(group, call): the admin hands the group to
    // `call` (XPRS.md 10.6, `grant:<call> role:admin`, naming the newest
    // link). It is theirs when they accept with hal_xprs_group_accept; until
    // then this station stays its admin. Same door as POST
    // /api/xprs/group/handover. 0 = offered, -1 = refused (not the admin).
    final halXprsGroupHandover = WasmFunction(
      (int gPtr, int gLen, int cPtr, int cLen) {
        final g =
            _readStr(gPtr, gLen).trim().replaceFirst('#', '').toUpperCase();
        final c = _readStr(cPtr, cLen).trim().toUpperCase();
        if (g.isEmpty || c.isEmpty) return -1;
        try {
          return XprsGroupOps.handOver(g, c).ok ? 0 : -1;
        } catch (e) {
          LogService.instance.add('xprs: group handover failed (${e.runtimeType})');
          return -1;
        }
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // hal_xprs_set_pref("key=value"): archive / archiveMaxMb / archiveMaxDays
    // / serveHistory. Persisted and live-applied.
    // hal_xprs_archivers: read back the station's chosen archiver devices (the
    // WHAT THIS STATION KEEPS, AND FOR WHOM (XPRS.md 12's three tiers).
    //
    // One read for the whole Archiver screen: the switches, the per-shelf
    // record counts, what the beacon claims, and how much was asked of us.
    // The wapp renders it and decides nothing — the tiers are the core's
    // (docs/architecture.md 3), and there is one rule for them
    // (xprs_archive_policy.dart) rather than a copy behind the glass.
    final halXprsArchive = WasmFunction(
      (int outPtr, int outCap) {
        final prefs = PreferencesService.instanceSync;
        if (prefs == null || outCap <= 0) return 0;
        final archive = XprsArchive.instance;
        final claim = xprsServeClaim(
              public: prefs.xprsPublicArchiver,
              spoolReady: archive.ready,
              files: (prefs.archiveQuotaGb) > 0,
            ) ??
            '';
        return _writeStr(
            outPtr,
            outCap,
            jsonEncode(xprsArchiveStatusJson(
              public: prefs.xprsPublicArchiver,
              alwaysOn: prefs.xprsAlwaysOn,
              alwaysOnStored: prefs.xprsAlwaysOnStored,
              keepFollowed: prefs.xprsKeepFollowed,
              keepChatter: prefs.xprsKeepChatter,
              quotaMb: prefs.xprsArchiveMaxMb,
              maxDays: prefs.xprsArchiveMaxDays,
              records: archive.countsByTier(),
              bytes: archive.spoolBytes,
              followedCallsigns: archive.followed.length,
              asksLastHour: XprsHistoryServer.instance.asksLastHour,
              answered: XprsHistoryServer.instance.answered,
              refused: XprsHistoryServer.instance.refused429,
              announced: claim,
              named: prefs.xprsNamedArchivers,
            )));
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );

    // unified XPRS 36/13.12 list) as a JSON array of callsigns, so a wapp can
    // show and edit it. Negated-size protocol when the buffer is too small.
    final halXprsArchivers = WasmFunction(
      (int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        final prefs = PreferencesService.instanceSync;
        final bytes = utf8.encode(jsonEncode({
          'list': prefs?.xprsArchivers ?? const [],
          'auto': prefs?.xprsArchiverAuto ?? true,
        }));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );

    final halXprsSetPref = WasmFunction(
      (int ptr, int len) {
        final kv = _readUtf8(ptr, len);
        final eq = kv.indexOf('=');
        if (eq <= 0) return -1;
        final key = kv.substring(0, eq);
        final v = kv.substring(eq + 1).trim();
        final prefs = PreferencesService.instanceSync;
        if (prefs == null) return -1;
        final on = v == '1' || v == 'true';
        switch (key) {
          // The three tiers of XPRS.md 12. `archive` and `serveHistory` were
          // two switches that could disagree with each other and with the
          // screen; both now mean "public archiver", one release of grace.
          case 'public':
          case 'archive':
          case 'serveHistory':
            unawaited(prefs.setXprsPublicArchiver(on).then((_) {
              XprsIngest.reloadPolicy();
              unawaited(ShareAppService.instance.syncPublic());
            }));
            return 0;
          // This phone as a station: answer visitors over Reticulum.
          case 'hostStation':
            unawaited(prefs
                .setXprsHostStation(on)
                .then((_) => StationHost.instance.serve(on))
                .then((_) => CoreState.instance.changed(CoreState.station)));
            return 0;
          case 'alwaysOn':
            unawaited(prefs.setXprsAlwaysOn(on).then((_) {
              MeshService.instance.applyArchiveLimits();
            }));
            return 0;
          case 'keepFollowed':
            unawaited(prefs.setXprsKeepFollowed(on).then((_) {
              XprsIngest.reloadPolicy();
            }));
            return 0;
          case 'archiveMaxMb':
            final n = int.tryParse(v);
            if (n == null || n <= 0) return -1;
            prefs.xprsArchiveMaxMb = n;
            XprsArchive.instance.maxBytes = n * 1024 * 1024;
            return 0;
          case 'archiveMaxDays':
            final n = int.tryParse(v);
            if (n == null || n <= 0) return -1;
            prefs.xprsArchiveMaxDays = n;
            XprsArchive.instance.maxAgeDays = n;
            return 0;
          case 'archivers':
            // The station's chosen archiver devices (XPRS 36 push + 13.12
            // hold: — one unified list). CSV of callsigns in preference order;
            // empty clears it. The daily t:mailbox beacon airs from this.
            final before = prefs.xprsArchivers;
            prefs.xprsArchivers = v
                .split(',')
                .map((c) => c.trim().toUpperCase())
                .where((c) => c.isNotEmpty)
                .toList();
            MeshService.instance.archiversSet(before, prefs.xprsArchivers,
                chosenAt: DateTime.now().millisecondsSinceEpoch ~/ 1000);
            return 0;
          case 'archiverAuto':
            // Auto-select an archiver when none is chosen (user-side flag; the
            // selection mechanism is decided elsewhere).
            prefs.xprsArchiverAuto = v == '1' || v == 'true';
            return 0;
        }
        return -1;
      },
      params: [ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );

    // hal_mesh_carry: browse a nearby station's custody store and take chosen
    // messages (kick-off-and-poll; the dial takes seconds and a HAL call may
    // not stall the engine). {"op":"browse"|"status"|"pull"|"reset", ...} →
    // {"state","station","pulled","entries":[{id,target,len,age,urg}]}.
    final halMeshCarry = WasmFunction(
      (int cmdPtr, int cmdLen, int outPtr, int outCap) {
        if (outCap <= 0) return 0;
        Map<String, dynamic> rsp;
        try {
          final c = jsonDecode(_readStr(cmdPtr, cmdLen)) as Map<String, dynamic>;
          final b = MeshCarryBroker.instance;
          rsp = switch ((c['op'] ?? 'status').toString()) {
            'browse' => b.browse((c['station'] ?? '').toString()),
            'pull' => b.pull(
                (c['station'] ?? '').toString(),
                [
                  for (final v in (c['ids'] as List? ?? const []))
                    v.toString(),
                ]),
            'reset' => b.reset(),
            _ => b.status(),
          };
        } catch (_) {
          rsp = MeshCarryBroker.instance.status();
        }
        final bytes = utf8.encode(jsonEncode(rsp));
        if (bytes.length > outCap) return -bytes.length;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );

    // ── Contacts HAL (reusable people picker source) ────────────────────────
    final halContactsQuery = WasmFunction(
      (int qPtr, int qLen, int outPtr, int outCap) {
        if (outCap <= 0) return -1;
        final q = qLen > 0 ? _readUtf8(qPtr, qLen) : '';
        final bytes = utf8.encode(jsonEncode(RnsService.instance.contacts(q)));
        if (bytes.length > outCap) return -2;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // People search: contacts ∪ observed-announce registry, aggregated by
    // callsign — the same search the Mail "find a user" flow runs, exposed
    // so a wapp can offer "start a conversation with…" itself.
    final halPeopleSearch = WasmFunction(
      (int qPtr, int qLen, int outPtr, int outCap) {
        if (outCap <= 0) return -1;
        final q = qLen > 0 ? _readUtf8(qPtr, qLen) : '';
        final bytes =
            utf8.encode(jsonEncode(RnsService.instance.searchPeople(q)));
        if (bytes.length > outCap) return -2;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );
    // Everyone messageable, in one list: LXMF peers heard on the mesh plus
    // XPRS people, each row carrying where it came from and how fresh it
    // is. Not liveness-gated — see RnsService.messagingDirectory.
    final halPeopleDirectory = WasmFunction(
      (int qPtr, int qLen, int outPtr, int outCap) {
        if (outCap <= 0) return -1;
        final q = qLen > 0 ? _readUtf8(qPtr, qLen) : '';
        final bytes = utf8
            .encode(jsonEncode(RnsService.instance.messagingDirectory(q)));
        if (bytes.length > outCap) return -2;
        return _writeBytes(outPtr, outCap, Uint8List.fromList(bytes));
      },
      params: [ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32],
      results: [ValueTy.i32],
    );

    final allImports = [
      // System
      WasmImport('hal', 'platform', halPlatform),
      WasmImport('hal', 'identity', halIdentity),
      WasmImport('hal', 'identity_device', halIdentityDevice),
      WasmImport('hal', 'xprs_owned', halXprsOwned),
      WasmImport('hal', 'people_get', halPeopleGet),
      WasmImport('hal', 'people_find', halPeopleFind),
      WasmImport('hal', 'identity_pubkey', halIdentityPubkey),
      WasmImport('hal', 'identity_sign', halIdentitySign),
      WasmImport('hal', 'verify', halVerify),
      WasmImport('hal', 'media_list', halMediaList),
      WasmImport('hal', 'media_meta', halMediaMeta),
      WasmImport('hal', 'media_state', halMediaState),
      WasmImport('hal', 'media_open', halMediaOpen),
      WasmImport('hal', 'media_put_file', halMediaPutFile),
      WasmImport('hal', 'media_put_bytes', halMediaPutBytes),
      WasmImport('hal', 'media_set_meta', halMediaSetMeta),
      WasmImport('hal', 'media_delete', halMediaDelete),
      WasmImport('hal', 'media_stats', halMediaStats),
      WasmImport('hal', 'media_search', halMediaSearch),
      WasmImport('hal', 'media_folders', halMediaFolders),
      WasmImport('hal', 'media_list_folder', halMediaListFolder),
      WasmImport('hal', 'folder_create', halFolderCreate),
      WasmImport('hal', 'folder_list', halFolderList),
      WasmImport('hal', 'folder_edit', halFolderEdit),
      WasmImport('hal', 'folder_browse', halFolderBrowse),
      WasmImport('hal', 'folder_stats', halFolderStats),
      WasmImport('hal', 'folder_remove', halFolderRemove),
      WasmImport('hal', 'folder_opendir', halFolderOpenDir),
      WasmImport('hal', 'folder_add_disk', halFolderAddDisk),
      WasmImport('hal', 'folder_rescan', halFolderRescan),
      WasmImport('hal', 'folder_download', halFolderDownload),
      WasmImport('hal', 'folder_autosync', halFolderAutosync),
      WasmImport('hal', 'folder_owned', halFolderOwned),
      WasmImport('hal', 'folder_subs', halFolderSubs),
      WasmImport('hal', 'ui_attached', halUiAttached),
      WasmImport('hal', 'folder_link', halFolderLink),
      WasmImport('hal', 'folder_swarm', halFolderSwarm),
      WasmImport('hal', 'folder_pin', halFolderPin),
      WasmImport('hal', 'folder_popularity', halFolderPopularity),
      WasmImport('hal', 'folder_set_updates', halFolderSetUpdates),
      WasmImport('hal', 'folder_updates', halFolderUpdates),
      WasmImport('hal', 'folder_open_file', halFolderOpenFile),
      WasmImport('hal', 'folder_meta_get', halFolderMetaGet),
      WasmImport('hal', 'folder_meta_set', halFolderMetaSet),
      WasmImport('hal', 'folder_set_media', halFolderSetMedia),
      WasmImport('hal', 'folder_media', halFolderMedia),
      WasmImport('hal', 'folder_search', halFolderSearch),
      WasmImport('hal', 'folder_search_global', halFolderSearchGlobal),
      WasmImport('hal', 'folder_download_root', halFolderDownloadRoot),
      WasmImport('hal', 'folder_set_download_root', halFolderSetDownloadRoot),
      WasmImport('hal', 'folder_library', halFolderLibrary),
      WasmImport('hal', 'folder_mkdir', halFolderMkdir),
      WasmImport('hal', 'folder_move', halFolderMove),
      WasmImport('hal', 'fs_listdir', halFsListdir),
      WasmImport('hal', 'fs_home', halFsHome),
      WasmImport('hal', 'storage_request', halStorageRequest),
      WasmImport('hal', 'media_fetch', halMediaFetch),
      WasmImport('hal', 'media_fetch_magnet', halMediaFetchMagnet),
      WasmImport('hal', 'media_add_source', halMediaAddSource),
      WasmImport('hal', 'media_magnet', halMediaMagnet),
      WasmImport('hal', 'media_infohash', halMediaInfohash),
      WasmImport('hal', 'share_ctl', halShareCtl),
      WasmImport('hal', 'share_status', halShareStatus),
      WasmImport('hal', 'lan_scan', halLanScan),
      WasmImport('hal', 'npub', halNpub),
      WasmImport('hal', 'encrypt', halEncrypt),
      WasmImport('hal', 'decrypt', halDecrypt),
      WasmImport('hal', 'heap_free', halHeapFree),
      WasmImport('hal', 'time_ms', halTimeMs),
      WasmImport('hal', 'time_epoch', halTimeEpoch),
      WasmImport('hal', 'time_utc_offset', halTimeUtcOffset),
      WasmImport('hal', 'log', halLog),
      WasmImport('hal', 'yield', halYield),
      // KV
      WasmImport('hal', 'kv_get', halKvGet),
      WasmImport('hal', 'kv_set', halKvSet),
      WasmImport('hal', 'kv_delete', halKvDelete),
      WasmImport('hal', 'kv_list', halKvList),
      WasmImport('hal', 'kv_exists', halKvExists),
      WasmImport('hal', 'kv_size', halKvSize),
      // i18n
      WasmImport('hal', 'i18n_get', halI18nGet),
      // Messages
      WasmImport('hal', 'msg_available', halMsgAvailable),
      WasmImport('hal', 'msg_recv', halMsgRecv),
      WasmImport('hal', 'msg_send', halMsgSend),
      // File (host filesystem, no sandbox)
      WasmImport('hal', 'file_open', halFileOpen),
      WasmImport('hal', 'file_read', halFileRead),
      WasmImport('hal', 'file_write', halFileWrite),
      WasmImport('hal', 'file_close', halFileClose),
      // Socket (raw TCP, host network)
      WasmImport('hal', 'socket_open', halSocketOpen),
      WasmImport('hal', 'socket_status', halSocketStatus),
      WasmImport('hal', 'socket_send', halSocketSend),
      WasmImport('hal', 'socket_recv', halSocketRecv),
      WasmImport('hal', 'socket_close', halSocketClose),
      // Synchronous (blocking) socket — test runner only.
      WasmImport('hal', 'socket_open_sync', halSocketOpenSync),
      WasmImport('hal', 'socket_avail_sync', halSocketAvailSync),
      WasmImport('hal', 'socket_read_sync', halSocketReadSync),
      WasmImport('hal', 'socket_write_sync', halSocketWriteSync),
      WasmImport('hal', 'socket_close_sync', halSocketCloseSync),
      // BLE (shared adapter via BleService — receive on all wapps, multiplexed
      // transmit). Real implementation, not a stub.
      WasmImport('hal', 'ble_available', halBleAvailable),
      // HTTP HAL — real, backed by HttpTransport (so the Wapp Store can
      // fetch its remote catalog). Defined above; replaces the old stubs.
      WasmImport('hal', 'http_request', halHttpRequest),
      WasmImport('hal', 'http_request2', halHttpRequest2),
      WasmImport('hal', 'link_card', halLinkCard),
      WasmImport('hal', 'http_poll', halHttpPoll),
      WasmImport('hal', 'http_read_response', halHttpReadResponse),
      WasmImport('hal', 'http_status', halHttpStatus),
      WasmImport('hal', 'http_free', halHttpFree),
      WasmImport('hal', 'http_stream_open', halHttpStreamOpen),
      WasmImport('hal', 'http_stream_read', halHttpStreamRead),
      WasmImport('hal', 'http_stream_meta', halHttpStreamMeta),
      WasmImport('hal', 'http_stream_close', halHttpStreamClose),
      // Remaining transport HAL (hal.lora) — stubs defined in
      // lib/connections/hal/. (hal.ble is implemented above, not stubbed.)
      ...connectionHalImports(stubVoid: stubVoid, stubI32: stubI32),
      // Process (host subprocess, no sandbox)
      WasmImport('hal', 'process_exec', halProcessExec),
      WasmImport('hal', 'process_poll', halProcessPoll),
      WasmImport('hal', 'process_exit_code', halProcessExitCode),
      WasmImport('hal', 'process_read_stdout', halProcessReadStdout),
      WasmImport('hal', 'process_read_stderr', halProcessReadStderr),
      WasmImport('hal', 'process_free', halProcessFree),
      // Sensors (stubs — INT32_MIN)
      WasmImport('hal', 'sensor_temperature', stubI32([], -2147483648)),
      WasmImport('hal', 'sensor_humidity', stubI32([], -2147483648)),
      WasmImport('hal', 'sensor_battery', stubI32([], -2147483648)),
      // GPS — real device position via LocationService (cached; deg×1e7 int32,
      // INT32_MIN when no fix/permission so the wapp falls back to its config).
      WasmImport(
          'hal',
          'sensor_gps_lat',
          WasmFunction(() {
            LocationService.instance.ensureStarted();
            return LocationService.instance.latE7 ?? -2147483648;
          }, params: const [], results: const [ValueTy.i32])),
      WasmImport(
          'hal',
          'sensor_gps_lon',
          WasmFunction(() {
            LocationService.instance.ensureStarted();
            return LocationService.instance.lonE7 ?? -2147483648;
          }, params: const [], results: const [ValueTy.i32])),
      // Display (stubs)
      WasmImport('hal', 'display_width', stubI32([], 0)),
      WasmImport('hal', 'display_height', stubI32([], 0)),
      WasmImport('hal', 'display_clear', stubVoid([])),
      WasmImport('hal', 'display_text', stubVoid([ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32])),
      WasmImport('hal', 'display_pixel', stubVoid([ValueTy.i32, ValueTy.i32, ValueTy.i32])),
      WasmImport('hal', 'display_rect', stubVoid([ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32])),
      WasmImport('hal', 'display_flush', stubVoid([])),
      // Codec-free A/V sink (real — forwards wasm-decoded frames/PCM to the
      // attached render session; host carries no codec).
      WasmImport('hal', 'video_config', halVideoConfig),
      WasmImport('hal', 'video_frame', halVideoFrame),
      WasmImport('hal', 'audio_pcm', halAudioPcm),
      WasmImport('hal', 'video_end', halVideoEnd),
      // GPIO (stubs)
      WasmImport('hal', 'gpio_mode', stubVoid([ValueTy.i32, ValueTy.i32])),
      WasmImport('hal', 'gpio_read', stubI32([ValueTy.i32], 0)),
      WasmImport('hal', 'gpio_write', stubVoid([ValueTy.i32, ValueTy.i32])),
      // Library calls (stub)
      WasmImport('hal', 'lib_call', stubI32([ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32], -1)),
      // Events (real — backed by WappEventBroker)
      WasmImport('hal', 'event_subscribe', halEventSubscribe),
      WasmImport('hal', 'event_unsubscribe', halEventUnsubscribe),
      WasmImport('hal', 'event_publish', halEventPublish),
      WasmImport('hal', 'event_available', halEventAvailable),
      WasmImport('hal', 'event_recv', halEventRecv),
      // hal.db (per-wapp zx store, SQL, scoped to the wapp data dir)
      WasmImport('hal', 'db_open', halDbOpen),
      WasmImport('hal', 'db_exec', halDbExec),
      WasmImport('hal', 'db_query', halDbQuery),
      WasmImport('hal', 'db_error', halDbError),
      WasmImport('hal', 'db_close', halDbClose),
      // Generic crypto (caller-supplied keys; complements identity_*/encrypt)
      WasmImport('hal', 'crypto_keygen', halCryptoKeygen),
      WasmImport('hal', 'crypto_sign', halCryptoSign),
      WasmImport('hal', 'crypto_verify', halCryptoVerify),
      WasmImport('hal', 'crypto_random', halCryptoRandom),
      WasmImport('hal', 'crypto_aes_encrypt', halCryptoAesEncrypt),
      WasmImport('hal', 'crypto_aes_decrypt', halCryptoAesDecrypt),
      // Reticulum (wapp-scoped peer-to-peer datagrams via RnsService)
      WasmImport('hal', 'rns_identity', halRnsIdentity),
      WasmImport('hal', 'rns_broadcast', halRnsBroadcast),
      WasmImport('hal', 'rns_send_to', halRnsSendTo),
      WasmImport('hal', 'rns_pull', halRnsPull),
      WasmImport('hal', 'rns_prop_dest', halRnsPropDest),
      WasmImport('hal', 'rns_delivery_dest', halRnsDeliveryDest),
      WasmImport('hal', 'rns_rv_announce', halRnsRvAnnounce),
      WasmImport('hal', 'rns_rv_resolve', halRnsRvResolve),
      WasmImport('hal', 'rns_rv_send', halRnsRvSend),
      WasmImport('hal', 'rns_available', halRnsAvailable),
      WasmImport('hal', 'rns_recv', halRnsRecv),
      WasmImport('hal', 'relay_reachable', halRelayReachable),
      WasmImport('hal', 'relay_dm_send', halRelayDmSend),
      WasmImport('hal', 'relay_dm_fetch', halRelayDmFetch),
      WasmImport('hal', 'relay_for', halRelayFor),
      WasmImport('hal', 'relay_dm_recv', halRelayDmRecv),
      WasmImport('hal', 'relay_dm_drop', halRelayDmDrop),
      WasmImport('hal', 'relay_identity_publish', halRelayIdentityPublish),
      WasmImport('hal', 'relay_resolve', halRelayResolve),
      WasmImport('hal', 'relay_resolve_recv', halRelayResolveRecv),
      WasmImport('hal', 'nostr_relays', halNostrRelays),
      WasmImport('hal', 'nostr_relay_add', halNostrRelayAdd),
      WasmImport('hal', 'nostr_relay_remove', halNostrRelayRemove),
      WasmImport('hal', 'nostr_subscribe', halNostrSubscribe),
      WasmImport('hal', 'nostr_event_recv', halNostrEventRecv),
      WasmImport('hal', 'nostr_unsubscribe', halNostrUnsubscribe),
      WasmImport('hal', 'nostr_post', halNostrPost),
      WasmImport('hal', 'nostr_follows', halNostrFollows),
      WasmImport('hal', 'nostr_wot', halNostrWot),
      WasmImport('hal', 'nostr_discovery', halNostrDiscovery),
      WasmImport('hal', 'nostr_firehose', halNostrFirehose),
      WasmImport('hal', 'nostr_stats', halNostrStats),
      WasmImport('hal', 'nostr_profile', halNostrProfile),
      WasmImport('hal', 'nostr_track', halNostrTrack),
      WasmImport('hal', 'nostr_react', halNostrReact),
      WasmImport('hal', 'nostr_repost', halNostrRepost),
      WasmImport('hal', 'nostr_reply', halNostrReply),
      WasmImport('hal', 'nostr_replies', halNostrReplies),
      WasmImport('hal', 'nostr_follow', halNostrFollow),
      WasmImport('hal', 'nostr_unfollow', halNostrUnfollow),
      WasmImport('hal', 'nostr_self', halNostrSelf),
      WasmImport('hal', 'nostr_dm_send', halNostrDmSend),
      WasmImport('hal', 'nostr_dm_decrypt', halNostrDmDecrypt),
      WasmImport('hal', 'rns_status', halRnsStatus),
      WasmImport('hal', 'node_status', halNodeStatus),
      WasmImport('hal', 'node_peers', halNodePeers),
      WasmImport('hal', 'node_set_pref', halNodeSetPref),
      WasmImport('hal', 'node_maint', halNodeMaint),
      WasmImport('hal', 'node_sweep', halNodeSweep),
      WasmImport('hal', 'archive_status', halArchiveStatus),
      WasmImport('hal', 'archive_items', halArchiveItems),
      WasmImport('hal', 'archive_drop', halArchiveDrop),
      WasmImport('hal', 'archive_set_pref', halArchiveSetPref),
      WasmImport('hal', 'mesh_status', halMeshStatus),
      WasmImport('hal', 'mesh_devices', halMeshDevices),
      WasmImport('hal', 'xprs_stations', halXprsStations),
      WasmImport('hal', 'xprs_station', halXprsStation),
      WasmImport('hal', 'station_read', halStationRead),
      WasmImport('hal', 'xprs_position', halXprsPosition),
      WasmImport('hal', 'xprs_kind', halXprsKind),
      WasmImport('hal', 'xprs_names', halXprsNames),
      WasmImport('hal', 'xprs_follow', halXprsFollow),
      WasmImport('hal', 'xprs_follow_kind', halXprsFollowKind),
      WasmImport('hal', 'xprs_followed', halXprsFollowed),
      WasmImport('hal', 'bots', halBots),
      WasmImport('hal', 'email', halEmail),
      WasmImport('hal', 'bot_say', halBotSay),
      WasmImport('hal', 'bot_group', halBotGroup),
      WasmImport('hal', 'collections', halCollections),
      WasmImport('hal', 'xprs_discover', halXprsDiscover),
      WasmImport('hal', 'flash_scan', halFlashScan),
      WasmImport('hal', 'flash_probe', halFlashProbe),
      WasmImport('hal', 'flash_fetch', halFlashFetch),
      WasmImport('hal', 'flash_write', halFlashWrite),
      WasmImport('hal', 'flash_setup', halFlashSetup),
      WasmImport('hal', 'flash_cancel', halFlashCancel),
      WasmImport('hal', 'flash_state', halFlashState),
      WasmImport('hal', 'fwup_start', halFwupStart),
      WasmImport('hal', 'fwup_cancel', halFwupCancel),
      WasmImport('hal', 'fwup_state', halFwupState),
      WasmImport('hal', 'xprs_traffic', halXprsTraffic),
      WasmImport('hal', 'xprs_history', halXprsHistory),
      WasmImport('hal', 'xprs_groups', halXprsGroups),
      WasmImport('hal', 'xprs_group_roster', halXprsGroupRoster),
      WasmImport('hal', 'xprs_group_create', halXprsGroupCreate),
      WasmImport('hal', 'xprs_group_candidates', halXprsGroupCandidates),
      WasmImport('hal', 'xprs_group_create_as', halXprsGroupCreateAs),
      WasmImport('hal', 'xprs_group_invite', halXprsGroupInvite),
      WasmImport('hal', 'xprs_group_remove', halXprsGroupRemove),
      WasmImport('hal', 'xprs_group_leave', halXprsGroupLeave),
      WasmImport('hal', 'xprs_group_private', halXprsGroupPrivate),
      WasmImport('hal', 'xprs_group_appoint', halXprsGroupAppoint),
      WasmImport('hal', 'xprs_group_moderation', halXprsGroupModeration),
      WasmImport('hal', 'xprs_group_role_at', halXprsGroupRoleAt),
      WasmImport('hal', 'xprs_group_moderate', halXprsGroupModerate),
      WasmImport('hal', 'xprs_group_accept', halXprsGroupAccept),
      WasmImport('hal', 'xprs_group_handover', halXprsGroupHandover),
      WasmImport('hal', 'xprs_group_folder', halXprsGroupFolder),
      WasmImport('hal', 'xprs_group_picture', halXprsGroupPicture),
      WasmImport('hal', 'xprs_group_rename', halXprsGroupRename),
      WasmImport('hal', 'xprs_group_closed', halXprsGroupClosed),
      WasmImport('hal', 'xprs_group_rank', halXprsGroupRank),
      WasmImport('hal', 'xprs_send', halXprsSend),
      WasmImport('hal', 'xprs_unlock', halXprsUnlock),
      WasmImport('hal', 'xprs_read', halXprsRead),
      WasmImport('hal', 'xprs_post', halXprsPost),
      WasmImport('hal', 'xprs_set_pref', halXprsSetPref),
      WasmImport('hal', 'xprs_archive', halXprsArchive),
      // `xprs_archives` is the name since 2026-12-19; wapps move to it once
      // every installed app knows it, then `xprs_archivers` goes (about
      // 2027-01-19, docs/renaming-archive.md).
      WasmImport('hal', 'xprs_archives', halXprsArchivers),
      WasmImport('hal', 'xprs_archivers', halXprsArchivers),
      WasmImport('hal', 'mesh_scf_status', halMeshScfStatus),
      WasmImport('hal', 'mesh_transfers', halMeshTransfers),
      WasmImport('hal', 'mesh_held', halMeshHeld),
      WasmImport('hal', 'mesh_set_pref', halMeshSetPref),
      WasmImport('hal', 'mesh_carry', halMeshCarry),
      WasmImport('hal', 'rns_hubs', halRnsHubs),
      WasmImport('hal', 'rns_nodes', halRnsNodes),
      // Contacts (reusable people picker source)
      WasmImport('hal', 'contacts_query', halContactsQuery),
      WasmImport('hal', 'people_search', halPeopleSearch),
      WasmImport('hal', 'people_directory', halPeopleDirectory),
      // WASI
      WasmImport('wasi_snapshot_preview1', 'random_get', wasiRandomGet),
      WasmImport('wasi_snapshot_preview1', 'args_get', stubI32([ValueTy.i32, ValueTy.i32], 0)),
      WasmImport('wasi_snapshot_preview1', 'args_sizes_get', stubI32([ValueTy.i32, ValueTy.i32], 0)),
      WasmImport('wasi_snapshot_preview1', 'environ_get', stubI32([ValueTy.i32, ValueTy.i32], 0)),
      WasmImport('wasi_snapshot_preview1', 'environ_sizes_get', stubI32([ValueTy.i32, ValueTy.i32], 0)),
      WasmImport('wasi_snapshot_preview1', 'clock_time_get', stubI32([ValueTy.i32, ValueTy.i64, ValueTy.i32], 0)),
      WasmImport('wasi_snapshot_preview1', 'proc_exit', stubVoid([ValueTy.i32])),
      WasmImport('wasi_snapshot_preview1', 'fd_close', stubI32([ValueTy.i32], 0)),
      WasmImport('wasi_snapshot_preview1', 'fd_write', stubI32([ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32], 0)),
      WasmImport('wasi_snapshot_preview1', 'fd_read', stubI32([ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32], 0)),
      // fd_seek(fd, offset:i64, whence, newoffset_ptr) -> errno. Four args —
      // the trailing result pointer was missing, so the signature mismatched
      // and the import was silently dropped, breaking any wapp whose libc
      // pulls in fd_seek (e.g. the C++ mp4player). Return ESPIPE(29) since
      // these are non-seekable stubs.
      WasmImport('wasi_snapshot_preview1', 'fd_seek', stubI32([ValueTy.i32, ValueTy.i64, ValueTy.i32, ValueTy.i32], 29)),
      WasmImport('wasi_snapshot_preview1', 'fd_fdstat_get', stubI32([ValueTy.i32, ValueTy.i32], 0)),
      // Preopen enumeration + poll: a wapp linking more of wasi-libc (e.g.
      // the mp4player's C++ runtime) imports these. EBADF (8) from
      // fd_prestat_get tells libc there are no preopens; poll is a no-op.
      WasmImport('wasi_snapshot_preview1', 'fd_prestat_get', stubI32([ValueTy.i32, ValueTy.i32], 8)),
      WasmImport('wasi_snapshot_preview1', 'fd_prestat_dir_name', stubI32([ValueTy.i32, ValueTy.i32, ValueTy.i32], 8)),
      WasmImport('wasi_snapshot_preview1', 'poll_oneoff', stubI32([ValueTy.i32, ValueTy.i32, ValueTy.i32, ValueTy.i32], 0)),
    ];

    // Add imports one by one, skipping any the module doesn't declare.
    // wasm_run throws if we provide an import the module doesn't need.
    //
    // AND REFUSING ANY THE WAPP HAS NOT BEEN GRANTED. This loop used to offer
    // every HAL import to every module, so the wasm's own import table was
    // the access-control list -- written by whoever compiled the wasm. A wapp
    // claimed a transport by importing its symbol: `hal_lxmf_recv` returned
    // every private message on the device, `hal_ble_scan_read` every raw
    // radio frame. Fine while every wapp is ours, and not fine at all once
    // somebody else's can be installed.
    //
    // A refused import is left unbound, and what that costs depends on whether
    // the module asked for it.
    //
    // `allImports` is everything the HOST offers, so most refusals are for
    // functions this wasm never mentions and cost nothing. But wasm requires
    // every import a module DECLARES to be satisfied, so if the wapp does use
    // one, instantiation fails outright with
    //
    //     unknown import: `hal::<name>` has not been defined
    //
    // which names one symbol and explains nothing. Measured on the bench: the
    // bundled mail, social and xprs packages predated the permission gate —
    // their manifests still said `network`, or nothing — so all three were
    // dead on arrival with that message as the only clue. The log line below
    // is what turns it back into a sentence.
    for (final imp in allImports) {
      if (!halImportAllowed(imp.name, _granted)) {
        _refusedImports.add(imp.name);
        continue;
      }
      try {
        builder.addImports([imp]);
      } catch (_) {
        // Module doesn't use this import — skip it
      }
    }
    if (_refusedImports.isNotEmpty) {
      // What was withheld, and what the wapp holds. This list is every gated
      // HOST import this wapp did not earn — not every one it asked for — so
      // most of it is harmless. It matters only when the module actually
      // declares one of these: wasm requires every declared import to be
      // satisfied, so that case fails instantiation with "unknown import:
      // hal::<name> has not been defined", which names one symbol and explains
      // nothing. This line is what turns that back into a sentence.
      LogService.instance.add(
          'Wapp $_appId: withheld ${_refusedImports.length} ungranted HAL '
          'import(s). Granted: '
          '${_granted.isEmpty ? "(none declared)" : _granted.join(", ")}. '
          'If the wasm declares any of these the load FAILS: '
          '${_refusedImports.take(8).join(", ")}');
    }

    _instance = await builder.build();
    _memory = _instance!.exports['memory'] as WasmMemory?;
    _loaded = true;
  }

  /// Anything a wapp does on this isolate over this long is worth a line: the
  /// UI waits for it, and the line says which wapp and which call, which the
  /// "main isolate stalled" heartbeat cannot (performance.md section 2).
  static const _slowMs = 150;

  void _noteSlowSql(String what, String sql, Stopwatch sw) {
    WappCost.add(_appId ?? '?', 'db', sw.elapsedMicroseconds);
    if (sw.elapsedMilliseconds < _slowMs) return;
    LogService.instance.add(
        'perf: wapp $_appId db $what took ${sw.elapsedMilliseconds}ms: '
        '${sql.length > 70 ? sql.substring(0, 70) : sql}');
  }

  /// Calls into the module now on the stack. A host function the module
  /// called may publish an event this same module listens to (the broker
  /// delivers at once); calling the module again from inside its own call
  /// deadlocks the wasm runtime (its store lock is held), so that event is
  /// delivered once the outer call returned ([handleEvent]).
  int _inModule = 0;
  bool _wakeLater = false;

  void _timedCall(String export) {
    final f = _instance?.getFunction(export);
    if (f == null) return;
    _refuel();
    final sw = Stopwatch()..start();
    _inModule++;
    try {
      f.call([]);
    } finally {
      _inModule--;
    }
    WappCost.add(_appId ?? '?',
        export == 'module_handle_event' ? 'event' : export, sw.elapsedMicroseconds);
    if (sw.elapsedMilliseconds >= _slowMs) {
      LogService.instance
          .add('perf: wapp $_appId $export took ${sw.elapsedMilliseconds}ms');
    }
  }

  /// Tops the module's fuel up to [fuelPerCall] before a call into it: each
  /// call gets the whole budget, whatever the last one left.
  void _refuel() {
    final budget = fuelPerCall;
    if (budget == null) return;
    final fuel = _instance?.fuel();
    if (fuel == null) return;
    final left = fuel.fuelAdded() - fuel.fuelConsumed();
    if (left < budget) fuel.addFuel(budget - left);
  }

  void init() => _timedCall('module_init');
  void tick() {
    _refuel();
    final sw = Stopwatch()..start();
    _inModule++;
    try {
      _instance?.getFunction('module_tick')?.call([]);
    } finally {
      _inModule--;
    }
    WappCost.add(_appId ?? '?', 'tick', sw.elapsedMicroseconds);
  }

  /// Wakes the module for what is waiting for it (events, page messages).
  /// From inside one of its own calls, once that call returned: one wake
  /// reads everything queued meanwhile.
  void handleEvent() {
    if (_inModule > 0) {
      if (_wakeLater) return;
      _wakeLater = true;
      scheduleMicrotask(() {
        _wakeLater = false;
        handleEvent();
      });
      return;
    }
    _timedCall('module_handle_event');
  }
  void destroy() {
    _refuel();
    _instance?.getFunction('module_destroy')?.call([]);
  }

  /// Invoke the test runner export (present only in a `tests.wasm`
  /// built from a wapp's `tests/`). The runner emits `tests.case` /
  /// `tests.complete` JSON via `hal_msg_send`, drained from [drainOutbox].
  void runTests() { _instance?.getFunction('module_run_tests')?.call([]); }

  /// How often to call `module_tick`, or 0 for NEVER.
  ///
  /// Zero is a real answer and the right one for a wapp with no periodic work:
  /// it says "wake me on an event, never on a clock". Seven wapps in this tree
  /// have an empty tick body, and two of them already declared 0 — which the
  /// callers turned into `Timer.periodic(Duration.zero)`, a timer that fires as
  /// fast as the event loop will let it, forever, for a function that does
  /// nothing. So 0 means no timer at all, and the callers must check.
  ///
  /// Anything positive is clamped to [minTickMs]. A wapp is not trusted to
  /// declare a sane cadence: it is somebody else's code, and the cost of a
  /// wrong number is paid by the whole device.
  static const int minTickMs = 200;

  int get tickIntervalMs {
    final fn = _instance?.getFunction('module_tick_interval_ms');
    if (fn == null) return 5000;
    final v = (fn.call([]).first as int?) ?? 5000;
    if (v <= 0) return 0;
    return v < minTickMs ? minTickMs : v;
  }

  /// Release a socket handle (a view onto a shared connection). The underlying
  /// TCP socket is closed only when the last view on that shared connection is
  /// released, so one engine closing doesn't drop a connection another still
  /// uses.
  void _closeSocketHandle(int h) {
    final view = _sockets.remove(h);
    final sh = view?.shared;
    if (sh == null) return;
    sh.views.remove(view);
    if (sh.views.isEmpty) {
      sh.sub?.cancel();
      try { sh.socket?.destroy(); } catch (_) {}
      sh.state = 2;
      _sharedSockets.remove(sh.key);
    }
  }

  void dispose() {
    if (_loaded) { destroy(); _loaded = false; }
    // Free the instance itself. Its store held the 8 GiB of address space
    // the wapp's memory reserves; never freed, each page opened and closed
    // kept one, and after a day a phone could start no engine at all (the
    // Mesh page empty, Chat's background engine failing: wasm_run
    // README.xprs.md 3). Forgotten first, so nothing calls into it again.
    final inst = _instance;
    _instance = null;
    _memory = null;
    try {
      inst?.dispose();
    } catch (e) {
      LogService.instance.add('Wapp $_appId: freeing its instance: $e');
    }
    // Close every NOSTR subscription this engine opened. Without this a wapp's
    // subscriptions outlive its engine, and since the engine is recreated on
    // every page open/close they accumulate — each one re-querying relays and
    // paying a signature verify per event, forever.
    for (final sub in _nostrSubs) {
      try { RnsService.instance.nostrUnsubscribe(sub); } catch (_) {}
    }
    _nostrSubs.clear();
    // Tear down any subprocesses the wapp left running. Best-effort —
    // dispose is cleanup, so swallow failures.
    for (final s in _procs.values) {
      s.stdoutSub?.cancel();
      s.stderrSub?.cancel();
      if (s.exitCode == null) {
        try { s.proc?.kill(); } catch (_) {}
      }
    }
    _procs.clear();
    // Flush any open write/append files so a wapp that forgot to close
    // doesn't silently lose data. Reads can be dropped.
    for (final s in _files.values) {
      _flushWappFile(s);
    }
    _files.clear();
    // Release any socket handles this engine left open — each is a view onto a
    // shared connection, so the real TCP closes only when the LAST engine using
    // it goes away (the foreground page disposing must not drop the connection
    // the background service is still using, and vice-versa).
    for (final h in _sockets.keys.toList()) {
      _closeSocketHandle(h);
    }
    for (final s in _syncSockets.values) {
      try { s.closeSync(); } catch (_) {}
    }
    _syncSockets.clear();
    // Drop any in-flight HTTP request state. Pending futures still hold
    // their own state reference and resolve harmlessly into nothing.
    _https.clear();
    // Stop any radio streams.
    for (final s in _streams.values) {
      try { s.sub?.cancel(); } catch (_) {}
    }
    _streams.clear();
    // Close any databases the wapp left open.
    for (final s in _dbs.values) {
      if (s.shared) continue;
      try { s.db.dispose(); } catch (_) {}
    }
    _dbs.clear();
    // Release this wapp's slot on the RNS datagram channel.
    if (_appId != null) {
      RnsService.instance.wappUnregister(_appId!);
    }
    _rnsRx.clear();
    _byId.remove(engineId);
    WappEventBroker.instance.unregisterEngine(engineId);
    _stopwatch.stop();
  }

  /// Direct handle on the outbox for the widget broker's headless
  /// provider path. Ordinary callers should use [drainOutbox] instead,
  /// which also clears the list.
  List<String> peekOutbox() => List<String>.unmodifiable(_outbox);
}

/// hal_platform's answer, in the words wapps already read (Devices:
/// android, linux-desktop; the rest as the OS calls itself).
String _halPlatformName() {
  if (Platform.isAndroid) return 'android';
  if (Platform.isLinux) return 'linux-desktop';
  if (Platform.isIOS) return 'ios';
  if (Platform.isMacOS) return 'macos';
  if (Platform.isWindows) return 'windows';
  return 'flutter-desktop';
}
