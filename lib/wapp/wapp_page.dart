import 'dart:async';
import 'dart:convert';
import 'package:file/file.dart';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb, ValueListenable;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter/services.dart'
    show
        Clipboard,
        ClipboardData,
        HapticFeedback,
        HardwareKeyboard,
        KeyDownEvent,
        LogicalKeyboardKey;
import 'package:file_selector/file_selector.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:graph3d/graph3d.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:vector_math/vector_math_64.dart' show Quaternion, Vector3;

import '../connections/internet/http_transport.dart';
import '../platform/platform.dart' as platform;

import 'native/media_capability.dart';
import 'native/wasm_audio_output.dart';
import 'native/wasm_video_session.dart';

import 'file_folder_picker.dart';
import 'package:xprs_core/src/services/station/station_share.dart';
import 'station_rooms.dart';
import 'station_screen.dart';
import 'geoui/geoui_ast.dart';
import 'geoui/geoui_parser.dart';
import 'geoui/geoui_renderer.dart';
import 'geoui/avatar_image.dart';
import '../editor/code_editor_field.dart';
import '../editor/edit_provider.dart';
import 'geoui/widgets/generated_avatar.dart';
import 'geoui/widgets/route_field.dart';
import 'geoui/widgets/xprs_md_text.dart';
import 'geoui/widgets/compose_counter.dart';
import '../util/xprs_md.dart' show xprsMdHasMarkup;
import 'geoui/widgets/log_view_field.dart';
import 'geoui/widgets/stats_grid_field.dart';
import 'geoui/widgets/chat_palette.dart';
import 'geoui/widgets/chat_view_field.dart';
import 'geoui/widgets/slippy_map.dart';
import '../services/deep_link_service.dart';
import '../services/media/media_fetch.dart';
import '../services/media/media_preview.dart' show kPreviewSourceMax;
import 'geoui/widgets/activity_feed.dart';
import '../services/xprs/xprs_publisher.dart';
import 'geoui/widgets/compose_draft.dart' show ComposeRoom;
import 'geoui/widgets/edit_history_list.dart';
import 'geoui/widgets/chat_refs.dart';
import 'geoui/widgets/message_info_page.dart';
import 'geoui/widgets/micron_view.dart';
import 'geoui/widgets/profile_route.dart';
import 'geoui/widgets/media_view.dart' show sharedMediaArchive;
import '../profile/profile_edit_page.dart';
import '../profile/callsign_picker.dart';
import '../services/xprs/xprs_group_keys.dart';
import '../util/media_ref.dart';
import '../util/nostr_crypto.dart';
import '../util/nostr_imeta.dart';
import 'geoui/conversation_db.dart';
import 'geoui/conversation_store.dart';
import 'geoui/geo_chat_archive.dart';
import 'geoui/activity_archive.dart';
import 'package:xprs_core/src/services/social/feed_backfill.dart';
import 'package:xprs_core/src/services/xprs/xprs_distance.dart';
import 'package:xprs_core/src/services/xprs/xprs_monitor.dart';
import 'package:xprs_core/src/services/xprs/xprs_presence.dart' show xprsNetworkOf;
import 'geoui/widgets/conversations_field.dart';
import 'geoui/widgets/people_view_field.dart';
import 'geoui/widgets/members_panel_field.dart';
import 'geoui/widgets/rooms_field.dart';
import 'shared_media_fetch.dart';
import 'geoui/tile_cache.dart';
import 'geoui/tile_math.dart' as tiles;
import 'background_wapp_manager.dart';
import 'android_foreground_service.dart';
import '../profile/iwi_profile.dart';
import '../models/monitored_task.dart';
import '../services/media_disk_cache.dart';
import '../services/event_bus.dart';
import '../services/i18n/core_i18n.dart';
import '../services/log_service.dart';
import '../services/notification_service.dart';
import '../services/location_service.dart';
import '../services/preferences_service.dart';
import '../services/store/wapp_catalog_service.dart';
import '../services/reticulum/rns_service.dart';
import '../services/xprs/xprs_vocab.dart';
import '../services/xprs/xprs_passphrases.dart';
import '../util/time_ago.dart';
import '../services/wapp_unread_service.dart';
import '../services/hero/hero_inbox.dart';
import '../profile/profile_restart.dart';
import '../profile/profile_service.dart';
import '../profile/station_avatar.dart';
import '../services/xprs/xprs_profiles.dart';
import '../people/people_book.dart';
import '../people/person_page.dart';
import '../profile/profile_storage.dart';
import 'coin/coin_host_bridge.dart';
import 'coin/atm_host_bridge.dart';
import '../profile/storage_paths.dart';
import 'i18n_context.dart';
import '../services/task_monitor_service.dart';
import '../editor/wapp_compiler_service.dart';
import 'wapp_installer_service.dart';
import 'wapp_signing_service.dart';
import 'wapp_social_store.dart';
import '../launcher/launcher.dart' show WappManifest, isBundledWapp;
import 'functionality_broker.dart';
import 'functionality_registry.dart';
import 'wapp_open.dart';
import 'wapp_graph_scene.dart';
import 'wapp_icons.dart';
import 'hal_permissions.dart';
import 'wapp_cost.dart';
import 'wapp_engine.dart';
import 'wapp_secret_fields.dart';
import '../services/mesh/mesh_service.dart';
import '../platform/fs.dart';
import 'wapp_notes.dart';

part '../editor/wapp_editor.dart';
part 'wapp_maps.dart';
part 'wapp_drawer.dart';
part 'wapp_graph.dart';

/// Generic wapp page — loads .ui.json screens from a wapp directory,
/// instantiates the WASM module, and renders screens as tabs.
/// Handles terminal output, settings forms, and map viewports.
class WappPage extends StatefulWidget {
  final String wappDir;
  final String title;

  /// Absolute path of a file to hand the wapp on launch (the "Open
  /// with…" path). Null for a normal launch. Delivered to the module
  /// after init as a `file.open` message.
  final String? openFilePath;

  /// Mode for [openFilePath] — "view" (default) or "edit".
  final String openFileMode;

  /// When set (and this page is the App Creator), the App Creator opens
  /// straight into editing the wapp at this absolute package dir — the
  /// Projects list is skipped and Back returns to the launcher. Used by
  /// the per-wapp "Edit" menu.
  final String? editWappDir;

  /// Optional command JSON delivered to the module right after init (same shape
  /// as a GeoUI action: `{"command":"…", …}`). Used by deep links so e.g. the
  /// circles wapp can jump straight to the "apply to join" flow.
  final String? initialCommand;

  /// Open this conversation id (e.g. a callsign) as soon as the wapp is up —
  /// the host-side deep link other wapps use to jump into a 1:1 chat (e.g.
  /// the Bluetooth wapp's envelope button).
  final String? initialConvo;

  /// The human name for [initialConvo], when the CALLER knows it and the wapp
  /// does not. Opening "X16JK8" from the Reticulum graph used to land in a
  /// thread titled `LXMF 85cdc031` — the identity was thrown away one screen
  /// after it was shown. Delivered to the wapp as a `convo_name` command so it
  /// can file the alias and title the row properly.
  final String? initialConvoName;

  /// For a `post:<mid>` [initialView]: the post's row (activity-archive map
  /// shape), already held by the caller. Lets the thread page open instantly
  /// with this as its root instead of waiting for the wapp to re-download the
  /// post; replies stream in as the wapp's subscription fills the archive.
  final Map<String, dynamic>? initialPost;

  /// Optional generic view intent delivered as `view.open` after init. Wapps
  /// that do not implement the intent ignore it.
  final String? initialView;

  const WappPage({
    super.key,
    required this.wappDir,
    required this.title,
    this.openFilePath,
    this.openFileMode = 'view',
    this.editWappDir,
    this.initialCommand,
    this.initialConvo,
    this.initialConvoName,
    this.initialView,
    this.initialPost,
  });

  @override
  State<WappPage> createState() => _WappPageState();
}

class _WappPageState extends State<WappPage>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  final _engine = WappEngine();
  Timer? _tickTimer;
  bool _outboxDrainScheduled = false;
  String _status = 'Loading...';

  /// Wapp folder name — used as a stable id for storage, task monitor,
  /// and lifecycle events. The basePath is a filesystem directory on
  /// desktop (`…/wapps/app-creator`) and an HTTP URL on web
  /// (`/wapps/app-creator.wapp`). Both splits go through forward
  /// slashes because URLs use `/` regardless of the host platform's
  /// native separator; after the split we strip any trailing `.wapp`
  /// extension so `_isAppCreator` / matches by wapp name stay
  /// identical on desktop and in the browser.
  late final String _wappName = _deriveWappName(_pkg.basePath);

  static String _deriveWappName(String basePath) {
    final normalized = basePath.replaceAll('\\', '/');
    var last = normalized.split('/').last;
    if (last.toLowerCase().endsWith('.wapp')) {
      last = last.substring(0, last.length - 5);
    }
    return last;
  }

  /// Compound id for the per-wapp tick task in [TaskMonitorService].
  late final String _tickTaskId = 'wapp.$_wappName.${_engine.engineId}';

  /// Storage rooted at the wapp package dir (read-only source of manifest,
  /// app.wasm, screens, media).
  late final ProfileStorage _pkg = wappPackageStorage(widget.wappDir);

  // ── Video group state (movies wapp) ────────────────────────────────
  // A MediaSession from the active media.video backend (the mediapack
  // capability). Lazily created on first `video.load` so the engine
  // cost is only paid by wapps that actually use it. Null when the
  // capability isn't installed/supported. Disposed in [dispose].
  MediaSession? _mediaSession;
  // Speaker sink for PCM a wapp decodes in wasm (e.g. the Player wapp playing
  // music). Wired unconditionally so audio-only playback is audible even when
  // no video surface is mounted; video sessions read it as the A/V master clock.
  WasmAudioOutput? _audioOut;

  // Media-session state last reported by the wapp (Player music/radio). Drives
  // background keep-alive and the Android lock-screen / notification controls.
  bool _mediaActive = false; // playing or paused (something is loaded)
  /// The phone's screen is off or another app is in front: nobody sees this
  /// page, and its clock rests until they do (performance.md 8.67). What the
  /// wapp must do then it does headless; a desktop window goes on.
  bool _asleep = false;
  bool _bgKeepAlive = false; // this page's engine is ticking in the background

  /// Completion of the background engine's handover (suspend → onStop flush).
  /// _loadWapp awaits it before reading persisted conversations.
  Future<void> _suspendDone = Future<void>.value();
  String? _videoCurrentPath;

  /// Storage for installed wapps (extracted .wapp packages) — used by the
  /// install/uninstall flow.
  final ProfileStorage _installed = installedAppsStorage();

  /// Per-wapp work folder storage, set up by `_loadWapp`. Holds the
  /// wapp's KV, its draft projects, and any host-service scratch data
  /// (e.g. App Creator's compile-tmp/ and last_compiled.wasm).
  ProfileStorage? _wappData;

  // Screens parsed from .ui.json
  final _screens = <GeoUiBlock>[];
  final _screenNames = <String>[];
  // Screens are split into tab screens (shown in the tab bar) and menu screens
  // (`"menu": true` — reached from the top-right options menu as a panel). Both
  // are subsets of [_screens]; the full list keeps its indices for tab-switching.
  final _tabScreens = <GeoUiBlock>[];
  final _tabNames = <String>[];
  final _menuScreens = <GeoUiBlock>[];
  final _menuNames = <String>[];
  // The menu screen currently shown as a full panel (null = normal tab view).
  GeoUiBlock? _panelScreen;
  String _panelName = '';
  String?
  _panelTitle; // dynamic AppBar title for the open panel (e.g. folder name)
  TabController? _tabController;
  final _nostrSearchCtl = TextEditingController(); // Search panel query box

  // The reticulum wapp's native graph reports its open full-screen panel here so
  // the app bar shows that panel's title + a single back arrow (no second one).
  String? _graphPanelTitle;
  VoidCallback? _graphPanelBack;

  /// True when this wapp is the App Creator. Drives a navigation split
  /// where the initial view is just the Projects panel (no tabs) and
  /// the Code / UI / Settings tabs are only revealed after the user
  /// picks or creates a project.
  /// The wapp declares `"layout": "editor"` in its manifest (the App
  /// Creator): the host draws its editor scaffold around it.
  bool _isAppCreator = false;

  /// Editor-mode flag for App Creator. False = show Projects panel
  /// only; true = show Code/UI/Settings tabs with a back arrow.
  bool _editorMode = false;

  /// App Creator: one-shot, armed by each edit; when it runs the edits are
  /// installed (there is no Save button). See [_editorEdited].
  Timer? _editorSaveDue;

  /// True when this App Creator page was opened to edit one specific
  /// wapp (via [WappPage.editWappDir] / the per-wapp "Edit" menu). In
  /// that mode the Projects list is never shown and Back leaves the
  /// page entirely instead of returning to Projects.
  bool _singleTargetEdit = false;

  /// Which file the single-wapp editor is currently showing. One of the
  /// [_EditFile.field] keys below ('source' = main.c, 'source_ui' =
  /// home.ui.json) or 'settings' for the metadata form.
  String _activeEditFile = 'source';

  /// The compiler output panel under the code, folded away on a phone.
  bool _outputOpen = false;

  /// TabController for the App Creator editor (Code/UI/Settings).
  /// Created lazily the first time the user enters editor mode so we
  /// don't allocate a controller for the Projects-only view.
  TabController? _editorTabController;

  // Terminal output
  final _outputLines = <_OutputLine>[];
  // Structured catalog cards pushed by a wapp via `ui.data` (target "catalog")
  // — the Wapp Store's available-wapps list. Replace-semantics each push.
  final _catalogItems = <Map<String, dynamic>>[];
  // Real wapp icon SVGs carried in the catalog index.json, keyed by the .wapp
  // leaf filename (which is the card `id` the store echoes back). Lets the store
  // show each wapp's authored icon even before it is installed — the SVG bytes
  // never cross into the wasm sandbox, only this host-side map.
  final _catalogIcons = <String, Uint8List>{};
  // Catalog metadata keyed by the stable wapp slug (the install directory name,
  // e.g. "aprs"): the published version and the .wapp leaf filename. Lets the
  // host decide Install / Update / Installed against what's actually installed
  // on the device, and drive "Update all".
  final _catalogMeta = <String, Map<String, String>>{};
  // Installed wapp versions keyed by slug (install dir) — read from each
  // installed manifest. Refreshed when the catalog loads and after installs.
  final _installedVersions = <String, String>{};
  // The Reticulum folder address the current catalog was fetched from, so
  // "Update all" can re-install each outdated wapp directly.
  String _catalogSourceAddr = '';
  // The HTTP catalog source the current catalog came from (empty when it
  // came over Reticulum or from a local path).
  String _catalogHttpSource = '';
  bool _updatingAll = false;
  String _catalogLayout = 'list';
  final _cmdController = TextEditingController();
  final _tickIntervalController = TextEditingController(text: '5000');
  final _scrollController = ScrollController();

  // Wapp Store (install wapp) — search query for filtering cards.
  // Empty string means "show everything".
  String _storeSearch = '';

  // ── App Creator UI editor state ────────────────────────────────
  //
  // The UI tab can either render the raw JSON in a code field
  // ([_uiEditorMode = code]) or walk the parsed block tree and
  // let the user click-to-edit each node in a side panel
  // ([_uiEditorMode = visual]). The visual path operates on a
  // mutable `dynamic` copy of the JSON that is re-serialised back
  // into `_fieldValues['source_ui']` on every mutation so Install
  // always picks up the latest edit.
  _UiEditorMode _uiEditorMode = _UiEditorMode.visual;

  /// Which top-level screen the visual editor is currently showing.
  /// Matches index into the top-level JSON array when `source_ui` is
  /// a list of screens; clamped to a safe value every render.
  int _uiActiveScreenIndex = 0;

  /// Path to the currently-selected block, expressed as a list of
  /// child indices. `[]` means "the screen itself is selected";
  /// `[2]` means "children[2]"; `[2, 0]` means "children[2].children[0]".
  /// Null means nothing is selected.
  List<int>? _uiSelectedPath;

  /// Currently-editing locale on App Creator's Translations tab. The
  /// key-value map for this locale is what the form actually edits;
  /// the inspector pulls straight from
  /// `_fieldValues['translations'][locale]`. Null when no locale is
  /// selected (also when the wapp doesn't have any lang/*.json yet).
  String? _translationsLocale;

  // Structured mirror of the install wapp's sources list, pushed by
  // the wapp on init / after save via {"type":"store.sources"}.
  // Drives the sources manager UI on the Settings tab. Starts as an
  // empty list until the wapp has confirmed its state — _sourcesLoaded
  // flips true the first time a store.sources message arrives so the
  // UI can distinguish "no sources yet" from "still booting".
  List<String> _storeSources = const [];
  bool _sourcesLoaded = false;

  // New-source input state for the sources manager. _sourcesInput
  // is the live text in the URL field; _sourcesError holds the most
  // recent validation failure (cleared on successful Add or edit);
  // _sourcesBusy gates the UI during the async HTTP probe.
  final _sourcesInputController = TextEditingController();
  String _sourcesError = '';
  bool _sourcesBusy = false;

  // Settings bindings
  final _fieldValues = <String, dynamic>{};

  /// Fields declared `$type:"secret"` (a password, a private key). Their
  /// values reach the wapp with the action that uses them and are never
  /// written anywhere by the host: not the wapp's KV, not the saved field
  /// values a headless run reads, not restored on the next open.
  final _secretFields = <String>{};

  /// Post ids already shown in each chat/feed field. A note published to several
  /// relays arrives on several subscriptions, and the feed must show it ONCE —
  /// the event id is the post's identity, so this is the whole test. Seeded from
  /// the persisted archive on restore, or the restored posts would each be
  /// appended a second time when the wapp re-sent them live.
  final _feedIds = <String, Set<String>>{};
  final _lastFireBatch = <String, int>{};
  int _archived = 0;
  int _archivedLogAt = 0;

  /// Per-wapp translation context. Loaded from `lang/<locale>.json`
  /// inside the wapp package on mount and refreshed whenever the
  /// user switches language via [LocaleChangedEvent]. Passed to
  /// every [GeoUiScreenRenderer] so `@key` sentinels resolve to the
  /// user's preferred locale. Empty until `_loadWapp` populates it.
  I18nContext _i18n = I18nContext.empty();

  /// Subscription to [LocaleChangedEvent] so the open wapp rebuilds
  /// its translations live on locale change. Cancelled in [dispose].
  EventSubscription<LocaleChangedEvent>? _localeSub;

  // Map state
  double _mapLat = 0, _mapLon = 0;
  int _mapZoom = 2;
  // An area being saved for off-grid use (ui.map.prefetch): one at a time.
  bool _mapPrefetching = false;
  bool _hasMap = false;
  // Native graph state (generic `$type:"graph"` GeoUI group). The wapp pushes a
  // {nodes,edges} snapshot via `ui.graph.set`; the host renders it with the
  // graph3d 3D engine. See wapp_graph.dart.
  final ValueNotifier<Map<String, dynamic>?> _graphData =
      ValueNotifier<Map<String, dynamic>?>(null);
  // Configured bootstrap hubs [{endpoint,connected}] pushed via ui.graph.hubs,
  // rendered by the native bootstrap-manager panel inside _GraphView.
  final ValueNotifier<List<dynamic>?> _graphHubs =
      ValueNotifier<List<dynamic>?>(null);
  // Pins pushed by the wapp via `ui.map.marker`, keyed by id (e.g. a
  // callsign). Rendered as an overlay by [SlippyMap]; tapping a pin
  // dispatches a `marker_tap` command back to the wapp.
  final Map<String, Map<String, dynamic>> _mapMarkers = {};

  // Coverage/filter radius + its centre (my station), pushed by the wapp
  // via `ui.map.radius`. Defaults let the circle + slider show before the
  // first connect; the persisted location (or the wapp) overrides them.
  // Default centre = Coimbra; the user's chosen/last location is restored from
  // the wapp's persisted my_lat/my_lon on startup (see _applyPersistedFields).
  double? _mapRadiusKm = 100;
  double? _mapCenterLat = 40.2056;
  double? _mapCenterLon = -8.4196;

  // Geo-chat split into Live (manual) and Beacons (everything automated).
  // APRS has no flag for "human-typed", so we use a marker: a message whose
  // text starts with ">>" is treated as a manual message → Live; all other
  // traffic (position/status/telemetry beacons, auto-replies) → Beacons.
  final List<Map<String, dynamic>> _geoLive = [];
  final List<Map<String, dynamic>> _geoBeacons = [];

  /// Persistent, geo-queryable archive of Live geo-chat messages (generic —
  /// see geo_chat_archive.dart). Set once the wapp data dir is known.
  GeoChatArchive? _geoArchive;

  /// Persistent Activity feed (shared with the background engine), so posts
  /// received while the app was closed appear when the user opens Activity.
  ActivityArchive? _activityArchive;

  /// The feed's store says when a read answers differently: the page reads it
  /// again then, and not when something was handed to it.
  StreamSubscription<void>? _feedWritten;

  /// Social deliberately keeps public curation and direct follows apart: the
  /// former is disposable discovery history, while the latter is the durable
  /// background inbox used by notifications and the Following filter.
  // The Following tab is a FILTER over `_activityArchive`, not a second store.

  /// The selected Social timeline. Kept by the host as well as the widget so
  /// archive queries never build one mixed list and hope a display filter can
  /// reconstruct database provenance afterwards.
  String _feedFilter = 'all';

  /// Callsigns to hide from the Activity feed (blocked + muted), pushed by the
  /// wapp via ui.activity.filter. Uppercased.
  Set<String> _activityHidden = const {};
  CoinHostBridge? _coinBridge;
  AtmHostBridge? _atmBridge;

  /// Bumped whenever the Activity archive changes, so an open (pushed) thread
  /// page rebuilds with newly-arrived replies/likes.
  final ValueNotifier<int> _activityRev = ValueNotifier<int>(0);

  /// Newest engagement time (ms) per curated post id, from the poller. A post
  /// whose latest like/reply is well after it was posted is shown "(updated)".
  final Map<String, int> _postActivityMs = {};

  /// Absolute like/reply counts a wapp pushes for its posts via
  /// `ui.activity.stats` (keyed by post mid). Generic: any wapp can report
  /// engagement it tracks itself (e.g. NOSTR relay reactions).
  final Map<String, ({int likes, int replies, bool mine})> _wappPostStats = {};

  /// Author profiles a wapp pushes via `ui.profile.set` (keyed by the post's
  /// `from`). {name, pic, about, nip05, npub}. Generic — lets a wapp resolve
  /// its own identities (e.g. NOSTR kind-0) to a display name + avatar.
  ///
  /// PERSISTED to disk: once an author is resolved it stays resolved in every
  /// view (Saved, threads, profile page) and across restarts — it does not
  /// depend on that author still being in the live feed.
  final Map<String, Map<String, String>> _wappProfiles = {};
  File? _wappProfilesFile;
  Timer? _wappProfilesSaveTimer;

  /// Posts we've reposted (kind-6 "retweet"), by mid — for the optimistic
  /// green Retweet state in the feed / thread / profile.
  final Set<String> _wappReposted = {};

  /// The full hex pubkey of a post's author, from the 12-char prefix the feed
  /// carries as `from`. A reaction must p-tag the author (NIP-25) or the
  /// author never learns about it — and then their notification panel is
  /// silent while people are voting on them.
  String _activityAuthorHex(String mid) {
    // byMid: the archive's unique index. This used to fetch recent() (a
    // 300-row page) and scan it for the one mid — per reaction.
    final p = _activityArchive?.byMid(mid);
    if (p == null) return '';
    final short = (p['from'] ?? '').toString();
    final prof = RnsService.instance.nostrProfileByShort12(short);
    final npub = prof['npub'] ?? '';
    if (npub.isNotEmpty) {
      try {
        return NostrCrypto.decodeNpub(npub);
      } catch (_) {}
    }
    return '';
  }

  /// The ONE place a like is handled (feed, thread and profile all call this).
  /// The engine's sockets freeze, so the old wapp→engine path never published;
  /// this records the like locally (the curated feed reads [_activityArchive])
  /// and publishes the signed kind-7 through the main-isolate poller — the same
  /// open/send/close path that actually reaches relays.
  void _likePost(String mid, bool like) {
    if (mid.isEmpty) return;
    // A feed that declares `"reactions": "wapp"` reacts through its wapp (a
    // Status wapp airs a t:reaction, 6.5, naming the post's section-5 id);
    // the vote lands in the archive under our callsign at once, and the heard
    // copy returning through the spool is idempotent.
    if (_feedReactsInWapp) {
      final self = (ProfileService.instance.activeProfile?.wireCallsign ?? '')
          .toUpperCase();
      if (self.isNotEmpty) {
        _activityArchive?.setReaction(mid, self, like, true);
      }
      _fieldValues['activity_mid'] = mid;
      _fieldValues['activity_set'] = like ? '1' : '0';
      _sendCommand('activity_like');
      _activityRev.value++;
      setState(() {});
      return;
    }
    final self = RnsService.instance.nostrSelfHex()?.toLowerCase();
    if (self != null) {
      _activityArchive?.setReaction(mid, self, like, true);
    }
    _activityRev.value++;
    setState(() {});
    if (like) {
      final author =
          (_activityArchive?.byMid(mid)?['author'] ?? '').toString();
      // The core chooses the lanes (RnsService.react).
      unawaited(RnsService.instance.react(mid, author));
    }
  }

  /// Repost a publication (kind-6): tell the wapp + reflect it immediately.
  /// Repost, or take the repost back when it is ours already (7.5.1:
  /// `add:repost` / `remove:repost`), the way a like toggles.
  void _repostPost(Map<String, dynamic> post) {
    final mid = (post['mid'] ?? '').toString();
    if (mid.isEmpty) return;
    final on = !_wappReposted.contains(mid);
    if (on) {
      _wappReposted.add(mid);
    } else {
      _wappReposted.remove(mid);
    }
    _fieldValues['activity_mid'] = mid;
    _fieldValues['activity_set'] = on ? '1' : '0';
    _fieldValues['activity_author'] = (post['from'] ?? '').toString();
    _sendCommand('activity_repost');
    setState(() {});
  }

  /// Recovers Activity posts and group messages this device missed, from
  /// Reticulum peers (core FeedBackfill decides when; this page merges).
  FeedBackfill? _feedBackfill;

  /// Callsigns we follow / have blocked (bridged from the APRS wapp), so the
  /// profile UI shows the right Follow/Following + Block/Unblock controls.
  final Set<String> _followedCalls = {};
  final Set<String> _blockedCalls = {};

  // Transport/status indicators shown on the map, pushed by the wapp via
  // `ui.map.status` (e.g. APRS-IS connected, BLE active). Each {id,label,on}.
  final List<Map<String, dynamic>> _mapStatus = [];
  // The filter over the map (`ui.map.filter`): [{id,label,count,on}].
  final List<Map<String, dynamic>> _mapFilter = [];

  // Geo-chat panel open/closed (owned here so the unread badge survives tab
  // switches) and the count of Live messages received while it was closed.
  // The Geo Chat tab isn't the default tab, so it starts "closed" — arrivals
  // accumulate as an unread badge until the user opens that tab.
  bool _geoChatOpen = false;
  int _geoUnread = 0;

  /// Fraction of the Geochat tab's height given to the chat panel under the
  /// map (the rest is map). User-resizable via the drag handle between them.
  double _geoSplit = 0.45;

  // The map screen's drawer (wapp_drawer.dart): how far it is pulled up on a
  // phone (peek, half, full), its height while a finger drags it, and on a
  // wide screen whether its side panel is folded away.
  String _drawerState = 'peek';
  double? _drawerDragH;
  bool _drawerFolded = false;
  // A drawer screen that holds a graph too: the graph shown instead of the
  // map (the same stations, drawn as the network they make).
  bool _drawerGraph = false;

  /// Landscape only: fraction of the Geochat tab's WIDTH given to the chat
  /// column on the right (the rest is the map on the left). User-resizable via
  /// the vertical drag handle between them.
  double _geoSplitLand = 0.42;

  /// The conversation open in the conversations widget (host-owned so the
  /// AppBar can show the thread title + the single back arrow in portrait).
  String? _convOpenId;

  /// The room open in the Discord-like rooms widget ($type:"rooms").
  String? get _roomsOpenId => _roomsOpen;
  String? _roomsOpen;

  /// Closing the open room (back on a phone, the room removed) is told to the
  /// wapp as `rooms_left` with `rooms_convo`, as opening it is `rooms_open`.
  /// The wapp otherwise kept the room as the one on screen: a join request
  /// landing in it after the admin went back to the list got no badge and its
  /// prompt over the list (C61, 2026-12-14). Switching to another room is
  /// already the next `rooms_open`. Sent after the frame's setState, never
  /// inside it: the wapp answers by drawing.
  set _roomsOpenId(String? id) {
    final was = _roomsOpen;
    _roomsOpen = id;
    if (was == null || id != null) return;
    scheduleMicrotask(() {
      if (!mounted || _roomsOpen != null) return;
      _fieldValues['rooms_convo'] = was;
      _sendCommand('rooms_left');
    });
  }

  /// The group a phone is INSIDE in the rooms layout: its folder list is on
  /// screen (RoomsField.browseId). Null at the conversation list.
  String? _roomsBrowseId;

  /// The rooms field's rows and name, as last built, for the bar that
  /// navigates them ([_roomsCrumbs], [_roomsUp]).
  List<Map<String, dynamic>> _roomsRows = const [];
  String _roomsFieldName = 'rooms';
  // Per rooms field: how many conversations the wapp holds archived, and how
  // many of those have unread. Render state from ui.rooms.set, not a setting,
  // so it stays out of _fieldValues (which is persisted and sent back).
  final Map<String, (int, int)> _roomsArchived = {};
  // The wapp's `ui.pictures {drawn:false}`: no drawn pictures on this page
  // (GeneratedAvatar, DrawnPictures). Render state, like _roomsArchived.
  bool _drawnPictures = true;

  /// People-search open on the conversation list. Host-owned because the search
  /// icon sits in the AppBar (next to the ☰) while the search field renders in
  /// the list body.
  bool _convSearching = false;

  /// In-wapp navigation state, driven by the wapp via `ui.nav` messages. When
  /// [_wappNavBack] is true the AppBar shows [_wappNavTitle] (e.g. the current
  /// folder name) and the back arrow / system-back are forwarded to the wapp as
  /// a `nav_back` command (go up one level) instead of leaving the wapp. The
  /// wapp clears it (back:false) once it returns to its root, so the next back
  /// shows the wapp name and exits. Generic — no app knowledge here.
  String? _wappNavTitle;
  bool _wappNavBack = false;

  /// The same for an open `ui.screen.open` panel: a `ui.nav` sent while one
  /// is open belongs to it (a folder inside a collection), so its one arrow
  /// goes up a level instead of closing it. Cleared with the panel.
  String? _panelNavTitle;
  bool _panelNavBack = false;

  /// When true (the default) the map frames the coverage circle on mount.
  /// Cleared by locate-on-map so the located station stays centred instead;
  /// restored on any rail navigation.
  bool _mapAutoFit = true;

  void _setGeoChatOpen(bool open) {
    if (!mounted) return;
    setState(() {
      _geoChatOpen = open;
      if (open) _geoUnread = 0; // opening clears the Map-tab notification
    });
    _syncAppBadge();
  }

  void _geoChatAdd(Map raw, {bool archive = true}) {
    // Persist Live (geo-tagged ">>") messages so they survive restarts and can
    // be queried back by region. Replayed history passes archive:false so it
    // isn't re-archived (and doesn't bump unread / notifications).
    if (archive) _geoArchive?.add(raw);
    final msg = raw.map((k, v) => MapEntry(k.toString(), v));
    final text = (msg['text'] ?? '').toString().trimLeft();
    if (text.startsWith('>>')) {
      // Manual message — drop the ">>" marker for display.
      msg['text'] = text.substring(2).trimLeft();
      _geoLive.add(msg);
      if (_geoLive.length > 300) _geoLive.removeRange(0, _geoLive.length - 300);
      // Notify on the Map tab when a received message lands while the chat box
      // is closed (own outgoing echoes don't count). Not for replayed history.
      if (archive && msg['dir'] == 'in' && !_geoChatOpen) _geoUnread++;
    } else {
      // Stamp arrival so stale presence/position beacons can be aged out.
      msg['_rxMs'] = DateTime.now().millisecondsSinceEpoch;
      _geoBeacons.add(msg);
      // Drop beacons older than 24h — presence spam shouldn't pile up forever.
      final cutoff =
          DateTime.now().millisecondsSinceEpoch - 24 * 60 * 60 * 1000;
      _geoBeacons.removeWhere((m) {
        final t = m['_rxMs'];
        return t is int && t < cutoff;
      });
      if (_geoBeacons.length > 300) {
        _geoBeacons.removeRange(0, _geoBeacons.length - 300);
      }
    }
  }

  /// Load archived Live geo-chat for the region the wapp asked about and replay
  /// it into the Live feed (oldest→newest). Driven by `ui.chat.history`.
  void _loadGeoHistory(Map data) {
    final arch = _geoArchive;
    if (arch == null) return;
    final lat = (data['lat'] as num?)?.toDouble();
    final lon = (data['lon'] as num?)?.toDouble();
    if (lat == null || lon == null) return;
    final radius =
        (data['radius_km'] as num?)?.toDouble() ?? _mapRadiusKm ?? 100;
    final limit = (data['limit'] as num?)?.toInt() ?? 200;
    final since = (data['since_ms'] as num?)?.toInt();
    final recs = arch.query(
      lat: lat,
      lon: lon,
      radiusKm: radius,
      limit: limit,
      sinceMs: since,
    );
    if (recs.isEmpty || !mounted) return;
    for (final r in recs) {
      // The archive doesn't store the display time; derive it from the record
      // timestamp so replayed bubbles carry a sensible label.
      final t = (r['t'] as num?)?.toInt();
      if (t != null && (r['time'] == null || (r['time'] as String).isEmpty)) {
        r['time'] = _fmtArchiveTime(t);
      }
      _geoChatAdd(r, archive: false);
    }
    setState(() {});
  }

  /// Compact time label for a replayed archive message: `HH:mm` for today,
  /// otherwise `MM-dd HH:mm` so older history is distinguishable.
  static String _fmtArchiveTime(int epochMs) {
    final d = DateTime.fromMillisecondsSinceEpoch(epochMs);
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final hm = '${two(d.hour)}:${two(d.minute)}';
    if (d.year == now.year && d.month == now.month && d.day == now.day) {
      return hm;
    }
    return '${two(d.month)}-${two(d.day)} $hm';
  }

  // Generic conversation stores keyed by the GeoUI field name. A wapp drives
  // these via the ui.convo.* protocol; the host renders them with the generic
  // ConversationsField. No app-specific (e.g. APRS) knowledge lives here.
  /// Open prompts whose cycle has no end (`more`): where ui.prompt.cycle
  /// delivers the next values, by prompt id.
  final Map<String, void Function(List<String>)> _cycleFeeds = {};

  final Map<String, ConversationStore> _convStores = {};

  /// Durable conversation history (conversations.zx). Null until [_loadConversations]
  /// has opened it — and it STAYS null when the open failed, which is exactly
  /// the state in which nothing may be written.
  ConversationDb? _convDb;

  /// The wapp persists its own conversations (manifest
  /// `"conversations": "wapp"`); the stores here are its render cache.
  bool _convWappOwned = false;

  ConversationStore _convStore(String field) =>
      _convStores.putIfAbsent(field, () {
        final store = ConversationStore()
          ..dbField = field
          ..owner = _wappName
          ..wappOwned = _convWappOwned;
        final db = _convDb;
        if (db != null) {
          // A field first seen at runtime has no stored history to lose, so it
          // is safe to write from the start.
          store.db = db;
          store.loaded = true;
        }
        return store;
      });

  // Conversation persistence lives in `conversations.zx` under the wapp
  // data dir — a real file even inside an encrypted profile, encrypted by zx
  // with the store secret derived from the profile key. Writes are
  // per-row and immediate; there is no debounce and no whole-file rewrite to
  // lose, and a restore that FAILS can no longer erase what it could not read.
  static const String _convDir = 'messages'; // legacy JSON, imported once

  // App-bar icons sat at the 48dp Material tap pitch, which sprawled them across
  // the bar with big ugly gaps. These pull every app-bar icon (plain buttons and
  // popup menus alike) into a tight ~3px cluster, matching the dense conversation
  // actions. Global: every wapp's app bar uses these.
  static const EdgeInsets _kAppBarIconPad = EdgeInsets.symmetric(horizontal: 2);
  static const BoxConstraints _kAppBarIconConstraints = BoxConstraints(
    minWidth: 0,
    minHeight: 40,
  );

  /// Open the conversation database and rebuild every stored field (called from
  /// _loadWapp once _wappData is set, before the first build).
  Future<void> _loadConversations() async {
    final data = _wappData;
    if (data == null) return;
    // A wapp that owns its history repaints the view itself at every start;
    // the host keeps nothing, so there is nothing to open or restore.
    _convWappOwned =
        wappOwnsConversations(await _pkg.readString('manifest.json'));
    if (_convWappOwned) return;
    try {
      _convDb = ConversationDb.open(
        data.getAbsolutePath('conversations.zx'),
      );
    } catch (e) {
      // Locked profile, wrong key, corrupt file. Say so — and leave _convDb
      // null so every store stays memory-only. Silence here is what used to
      // cost a phone its entire history on the next incoming message.
      LogService.instance.add(
        'wapp $_wappName: conversation history unavailable ($e) — '
        'running memory-only, nothing will be overwritten',
      );
      return;
    }
    final ghosts = _convDb!.pruneGhosts();
    if (ghosts > 0) {
      LogService.instance.add(
        'wapp $_wappName: pruned $ghosts empty ghost conversation(s)',
      );
    }
    await _importLegacyConversations(data);
    for (final field in _convDb!.fields()) {
      final store = _convStores.putIfAbsent(field, () => ConversationStore());
      store
        ..db =
            null // no write-through while we fill it
        ..dbField = field
        ..loaded = false;
      try {
        _convDb!.loadInto(field, store);
      } catch (e) {
        LogService.instance.add(
          'wapp $_wappName: could not read convo field "$field" ($e)',
        );
        continue; // stays loaded:false → never written
      }
      store
        ..db = _convDb
        ..loaded = true;
      // Count in SQL: the messages are deliberately not in memory, and
      // materialising them to print a number is the exact shape this change
      // removed (docs/performance.md 8.7).
      final msgs = _convDb!.countMessages(field);
      LogService.instance.add(
        'wapp $_wappName: restored convo field "$field" '
        '(${store.items.length} threads, $msgs messages on disk, '
        'tails read on open)',
      );
    }
  }

  /// Re-open the database and refill every store — used when coming back to
  /// the foreground, where the headless engine may have written in the gap.
  Future<void> _reloadConversations() async {
    // The page engine stays on the event bus while paused, so a wapp-owned
    // cache already holds what the headless engine wrote; clearing it would
    // throw away the view for nothing.
    if (_convWappOwned) return;
    _convDb?.close();
    _convDb = null;
    for (final store in _convStores.values) {
      store
        ..db = null
        ..loaded = false
        ..items.clear()
        ..order.clear()
        ..reactions.clear();
    }
    await _loadConversations();
  }

  /// One-time carry-over of the old `messages/<field>.json` files. Imported
  /// only when the database has nothing for that field, then renamed so the
  /// import can never run twice or be mistaken for live data.
  Future<void> _importLegacyConversations(ProfileStorage data) async {
    final db = _convDb;
    if (db == null) return;
    try {
      if (!await data.directoryExists(_convDir)) return;
      for (final entry in await data.listDirectory(_convDir)) {
        if (entry.isDirectory || !entry.path.endsWith('.json')) continue;
        final field = entry.name.substring(
          0,
          entry.name.length - 5,
        ); // strip .json
        if (db.hasField(field)) continue;
        final json = await data.readJson(entry.path);
        if (json == null) continue;
        final legacy = ConversationStore()..loadJson(json);
        db.importStore(field, legacy);
        final msgs = legacy.items.values.fold<int>(
          0,
          (n, it) => n + it.messages.length,
        );
        await data.writeJson('${entry.path}.imported', json);
        await data.delete(entry.path);
        LogService.instance.add(
          'wapp $_wappName: imported legacy convo field "$field" '
          '($msgs messages) into conversations.zx',
        );
      }
    } catch (e) {
      LogService.instance.add(
        'wapp $_wappName: legacy convo import failed ($e)',
      );
    }
  }

  // Cached MonitoredTask snapshot (refreshed when the wapp polls
  // system.tasks.list — see _refreshTaskSnapshot).
  List<MonitoredTask> _taskSnapshot = const [];

  void _refreshTaskSnapshot() {
    _taskSnapshot = TaskMonitorService.instance.tasks;
  }

  /// Return the `List<String>` backing a `$type:"log"` field, creating
  /// it if it does not yet exist. Used by host-side handlers (compile
  /// stub, install stub, ui.log.append) that need to push lines into
  /// a log field without caring whether the renderer has seeded it.
  List<String> _resolveLogBuffer(String fieldName) {
    final existing = _fieldValues[fieldName];
    if (existing is List<String>) return existing;
    final fresh = <String>[];
    _fieldValues[fieldName] = fresh;
    return fresh;
  }

  /// Push a log line into the `output` log field and mark the UI
  /// dirty. Used by the compile/install handlers so their progress
  /// shows up in the App Creator log view without round-tripping
  /// through the wapp.
  void _logLine(String line) {
    _resolveLogBuffer('output').add(line);
    if (mounted) setState(() {});
  }

  /// Append every non-empty line of [blob] individually so multi-line
  /// compiler output renders as separate log entries (easier to read,
  /// works with auto-scroll).
  void _logMultiline(String blob) {
    if (blob.isEmpty) return;
    final buf = _resolveLogBuffer('output');
    for (final line in const LineSplitter().convert(blob)) {
      if (line.isEmpty) continue;
      buf.add(line);
    }
    if (mounted) setState(() {});
  }

  /// Project-picker state for the App Creator Projects tab. `null`
  /// means "haven't scanned yet" — the screen renderer kicks off a
  /// refresh on first build. Subsequent edits to installedAppsStorage
  /// (install, delete) call `_refreshProjects` to pick up changes.
  List<_ProjectEntry>? _projects;
  bool _projectsLoading = false;

  /// Bytes of the currently-loaded wapp's `app.wasm`. Populated by
  /// `_loadProject` so that installing an edited-in-place wapp can
  /// reuse the original compiled binary without round-tripping
  /// through the compiler. Cleared after a successful install (so
  /// subsequent installs fall back to reading from
  /// installedAppsStorage) and after a fresh compile (so the new
  /// bytes take precedence).
  Uint8List? _loadedWasmBytes;

  /// Recursively walk a GeoUI block tree and seed [_fieldValues] with
  /// the right initial value for every `field` descendant. This runs
  /// during `_loadWapp`, BEFORE the widget tree builds, so the
  /// renderers can stay pure reads — they never call `setValue` from
  /// inside a build method.
  ///
  /// - `log` fields get an empty `List<String>` (shared mutable
  ///   buffer between host-side appenders and the LogViewField).
  /// - `int` / `float` fields get their numeric default.
  /// - `bool` fields get their boolean default.
  /// - Every other field (including `code`, `string`, `enum`) gets
  ///   its string default if declared.
  void _seedFieldDefaults(GeoUiBlock block) {
    if (block.keyword == 'field') {
      final name = block.name;
      if (name != null && geoUiFieldIsSecret(block)) _secretFields.add(name);
      if (name != null && !_fieldValues.containsKey(name)) {
        final type = block.type ?? 'string';
        if (type == 'log') {
          _fieldValues[name] = <String>[];
        } else if (type == 'terminal') {
          // The text screen of this wapp on the main station; closed with
          // the page.
          _fieldValues[name] =
              StationScreen(widget.title, scenes: block.getBool('scenes') == true);
        } else if (type == 'chat') {
          _fieldValues[name] = <Map<String, dynamic>>[];
        } else {
          final def = block.decls['default'];
          if (def is GeoUiNumber) {
            _fieldValues[name] = def.value;
          } else if (def is GeoUiBool) {
            _fieldValues[name] = def.value;
          } else if (def is GeoUiString) {
            _fieldValues[name] = def.value;
          }
        }
      }
    }
    for (final child in block.children) {
      _seedFieldDefaults(child);
    }
  }

  /// Override the seeded field defaults with values the user previously saved
  /// (persisted to the wapp KV via the settings form / map interactions). Only
  /// declared fields that actually have a stored value are touched, coerced to
  /// the field's existing type. Run after the engine's KV is loaded
  /// (setStorage). For the map this restores the last my_lat/my_lon centre +
  /// radius so the geo-chat opens where the user left it, not the default.
  void _applyPersistedFields() {
    for (final name in _fieldValues.keys.toList()) {
      if (_secretFields.contains(name)) continue;
      final v = _engine.kvGet(name);
      if (v == null) continue;
      final cur = _fieldValues[name];
      if (cur is bool) {
        _fieldValues[name] = v == 'true';
      } else if (cur is int) {
        final n = int.tryParse(v);
        if (n != null) _fieldValues[name] = n;
      } else if (cur is num) {
        final n = num.tryParse(v);
        if (n != null) _fieldValues[name] = n;
      } else {
        _fieldValues[name] = v; // string (or untyped) — store verbatim
      }
    }
    // Mirror a restored map centre/radius into the live map state so the map
    // shows the saved location immediately (before the wapp pushes its own
    // ui.map.radius). my_lat/my_lon are the established centre field names.
    final la = double.tryParse('${_fieldValues['my_lat'] ?? ''}');
    final lo = double.tryParse('${_fieldValues['my_lon'] ?? ''}');
    if (la != null && lo != null && (la != 0 || lo != 0)) {
      _mapCenterLat = la;
      _mapCenterLon = lo;
      _mapLat = la;
      _mapLon = lo;
    }
    final km = double.tryParse(
      '${_fieldValues['radius_km'] ?? _fieldValues['map_radius'] ?? _engine.kvGet('radius_km') ?? ''}',
    );
    if (km != null && km > 0) _mapRadiusKm = km;
  }

  /// Persist the map centre + radius to the wapp KV (the same store the settings
  /// form writes to), so they survive a restart. Called whenever the user moves
  /// the coverage circle (GPS, drag, long-press) or changes the radius.
  void _persistMapLocation() {
    final la = _mapCenterLat, lo = _mapCenterLon, km = _mapRadiusKm;
    if (la != null && lo != null) {
      _engine.kvSet('my_lat', la.toStringAsFixed(5));
      _engine.kvSet('my_lon', lo.toStringAsFixed(5));
    }
    if (km != null) _engine.kvSet('radius_km', km.round().toString());
  }

  @override
  void initState() {
    super.initState();
    // A bubble names its sender by the nickname the owner gave them
    // (lib/people), else as they named themselves (t:identity).
    ChatViewField.nameOf ??= (c) =>
        PeopleBook.instance.nickFor(c) ??
        XprsProfiles.instance.nickSeen(c) ??
        XprsMonitor.instance.foreignNickOf(c);
    // And how far they are, from what they said of their own position.
    ChatViewField.distanceOf ??= XprsDistance.textTo;
    PeopleBook.instance.revision.addListener(_peopleChanged);
    // And a name or picture read meanwhile (XprsProfiles.nickSeen).
    XprsProfiles.instance.revision.addListener(_peopleChanged);
    WidgetsBinding.instance.addObserver(this);
    // Restore the selected feed tab SYNCHRONOUSLY, before the first build, so
    // ActivityFeed seeds its filter from the right value. If we waited for the
    // async _loadWapp to read it, build 1 would pass the default 'all', the
    // widget's mount-time onFilterChanged would write 'all' back to prefs, and
    // the saved tab would be clobbered on every open.
    _feedFilter =
        PreferencesService.instanceSync?.getWappUiPref(
          _wappName,
          'feedFilter',
        ) ??
        _feedFilter;
    // Deep-linked post (launcher hero tap): open its thread on the FIRST frame
    // with the row the caller already holds — before the engine even boots, so
    // the feed never flashes underneath. Replies fill in as the wapp's
    // subscription lands them in the archive (revision bumps repaint).
    final heldPost = widget.initialPost;
    if (heldPost != null &&
        (widget.initialView ?? '').startsWith('post:') &&
        (heldPost['mid'] ?? '').toString().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openActivityThread(heldPost);
      });
    }
    // Repaint the Activity stream when a followed peer's profile is fetched.
    RnsService.instance.addProfileListener(_onProfilesChanged);
    // Repaint (throttled) when the NOSTR engine pushes fresh stats/events, so
    // an open thread's like/reply counts update the moment they arrive.
    RnsService.instance.addNostrListener(_onNostrChanged);
    // If this wapp is running as a background service, hand it over to this
    // page so only one engine (and one BLE scan) is live while it's open.
    // Keep the future: _loadWapp awaits it before reading conversations so
    // the background engine's onStop flush lands first (else messages that
    // arrived headlessly are read stale and overwritten).
    // Claim ownership for as long as this page is on screen: it stops the
    // headless engine AND stops a later autostart from spawning a second one
    // behind our back (permission-gated autostart on Android fires late).
    _suspendDone = BackgroundWappManager.instance.claim(widget.wappDir);
    unawaited(_loadWappProfilesCache());
    _loadWapp();
  }

  /// Load the persisted author-profile cache so names/avatars resolve in every
  /// view (including Saved + old threads) from the first frame.
  Future<void> _loadWappProfilesCache() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final f = fs.file('${dir.path}/wapp_profiles.json');
      _wappProfilesFile = f;
      if (!f.existsSync()) return;
      final j = jsonDecode(await f.readAsString());
      if (j is! Map) return;
      j.forEach((k, v) {
        if (v is Map && !_wappProfiles.containsKey('$k')) {
          _wappProfiles['$k'] = {
            for (final e in v.entries) '${e.key}': '${e.value}',
          };
        }
      });
      if (mounted) {
        setState(() {});
        _activityRev.value++;
      }
    } catch (_) {}
  }

  /// Persist the profile cache a few seconds after the last update (debounced).
  void _saveWappProfilesCacheSoon() {
    _wappProfilesSaveTimer?.cancel();
    _wappProfilesSaveTimer = Timer(const Duration(seconds: 3), () async {
      final f = _wappProfilesFile;
      if (f == null) return;
      try {
        await f.writeAsString(jsonEncode(_wappProfiles));
      } catch (_) {}
    });
  }

  void _onProfilesChanged() {
    if (mounted) setState(() {});
  }

  // Engine pushes arrive up to every 400ms; throttle the repaint so an open
  // thread updates its counts promptly without rebuilding on every tick.
  int _lastNostrRepaintMs = 0;
  void _onNostrChanged() {
    if (!mounted) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastNostrRepaintMs < 500) return;
    _lastNostrRepaintMs = now;
    _activityRev.value++; // repaints an open ActivityThreadPage
    setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (platform.isAndroid) {
      _asleep = state == AppLifecycleState.paused || state == AppLifecycleState.hidden;
    }
    if (state == AppLifecycleState.resumed) {
      // Back in the foreground: this page owns the engine again — drop the
      // background one, and refresh so anything it received while we were away
      // (e.g. Activity posts) shows immediately.
      if (_bgKeepAlive) {
        BackgroundWappManager.instance.releasePage(_wappName);
        _bgKeepAlive = false;
      }
      // Re-claim BEFORE reading: while we were away a headless engine may have
      // written messages into the same database, and our in-memory stores are
      // from before the pause. Reload them, or the next message we handle would
      // push a stale view back over what arrived in the background.
      unawaited(() async {
        await BackgroundWappManager.instance.claim(widget.wappDir);
        await _reloadConversations();
        if (mounted) setState(() {});
      }());
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      // App backgrounded while this page is still open. If audio is playing
      // (Player music/radio), keep THIS page's engine ticking via the native
      // heartbeat so playback continues uninterrupted (a fresh headless engine
      // couldn't reproduce the live decoder/position). Otherwise hand off to the
      // background manager (if the wapp autostarts) for receive/notify.
      if (_mediaActive) {
        _bgKeepAlive = true;
        BackgroundWappManager.instance.keepPageAlive(_wappName, _bgTick);
      } else {
        // Android kills paused processes, so hand over only once our own
        // database handle is closed — then the headless engine owns it.
        BackgroundWappManager.instance.release(widget.wappDir);
        _convDb?.close();
        _convDb = null;
        for (final store in _convStores.values) {
          store
            ..db = null
            ..loaded = false;
        }
        unawaited(BackgroundWappManager.instance.resume(widget.wappDir));
      }
    }
  }

  /// Refresh [_i18n] from the wapp package using the currently-
  /// preferred locale. Called once on wapp load and again every
  /// time the user switches language so the change takes effect
  /// without reloading the whole wapp.
  Future<void> _reloadI18n() async {
    final prefs = await PreferencesService.instance();
    final locale = prefs.activeLocale();
    final lang = prefs.activeLanguageCode();
    _i18n = await I18nContext.loadFromPackage(
      _pkg,
      locale: locale,
      languageOnly: lang,
    );
    // Also hand the fresh table to the engine so hal_i18n_get()
    // calls from the wapp code see the same translations as the
    // GeoUI renderer.
    _engine.setI18n(_i18n);
  }

  Future<void> _loadWapp() async {
    // What the manifest asks of the host's layout, before anything is drawn.
    final manifestText = await _pkg.readString('manifest.json');
    _isAppCreator = wappUsesEditorLayout(manifestText);
    _font = wappFont(manifestText);
    // Load the wapp's translation tables first so the screens we're
    // about to parse can resolve their `@key` references right away.
    // On first run this reads `lang/<locale>.json` from the wapp
    // package (e.g. wapps/install/lang/pt_PT.json) and
    // merges the English fallback. Wapps without a `lang/` dir
    // produce an empty context and every string passes through as-
    // authored.
    await _reloadI18n();
    // Live reload on language switch: the Settings row fires
    // LocaleChangedEvent, we rebuild the context and setState so
    // every GeoUiScreenRenderer picks up the new i18n on its next
    // build pass.
    _localeSub = EventBus().on<LocaleChangedEvent>((_) async {
      await _reloadI18n();
      if (mounted) setState(() {});
    });

    // Parse .ui.json screens from the package's screens/ directory.
    if (await _pkg.directoryExists('screens')) {
      final entries = await _pkg.listDirectory('screens');
      for (final entry in entries) {
        if (entry.isDirectory || !entry.path.endsWith('.ui.json')) continue;
        final content = await _pkg.readString(entry.path);
        if (content == null) continue;
        try {
          final parsed = GeoUiParser(content).parse();
          for (final block in parsed.blocks) {
            if (block.keyword == 'screen') {
              _addScreen(block);
            } else if (block.keyword == 'app') {
              for (final child in block.children) {
                if (child.keyword == 'screen') _addScreen(child);
              }
            }
          }
        } catch (_) {}
      }
    }

    // Load field defaults from screens (recursive — fields can live
    // either inside a group card or directly under the screen).
    for (final screen in _screens) {
      // Map screens still carry their viewport knobs on the group block.
      for (final group in screen.childrenOf('group')) {
        if (group.type == 'map') {
          _hasMap = true;
          _mapLat = group.getNumber('default-lat') ?? 0;
          _mapLon = group.getNumber('default-lon') ?? 0;
          _mapZoom = group.getNumber('default-zoom')?.toInt() ?? 12;
          // How far its drawer is up when the page opens (peek|half|full):
          // a wapp whose list is the point says half (Mesh).
          final ds = group.getString('drawer-state');
          if (ds == 'peek' || ds == 'half' || ds == 'full') _drawerState = ds!;
        }
      }
      _seedFieldDefaults(screen);
    }

    // Partition screens into tab screens and menu (panel) screens. A screen
    // flagged `"hidden": true` is neither a tab nor a corner-menu entry — it is
    // an internal panel the wapp opens contextually via ui.screen.open (e.g. an
    // editor reached from a row's action). It still lives in [_screens] so
    // ui.screen.open can find it by name.
    _tabScreens.clear();
    _tabNames.clear();
    _menuScreens.clear();
    _menuNames.clear();
    for (var i = 0; i < _screens.length; i++) {
      if (_screens[i].getBool('hidden') == true) {
        continue; // openable panel, but kept out of the tab bar and options menu
      }
      if (_screens[i].getBool('menu') == true) {
        _menuScreens.add(_screens[i]);
        _menuNames.add(_screenNames[i]);
      } else {
        _tabScreens.add(_screens[i]);
        _tabNames.add(_screenNames[i]);
      }
    }
    // Defensive: never leave the tab bar empty (a wapp that flags every screen).
    if (_tabScreens.isEmpty) {
      _tabScreens.addAll(_screens);
      _tabNames.addAll(_screenNames);
      _menuScreens.clear();
      _menuNames.clear();
    }

    // Build tab controller (sized to the tab screens only). The top tab bar
    // mirrors its index; rebuild on change (incl. programmatic switches like
    // "locate on map") and toggle the Geo Chat unread badge when that tab is
    // entered/left.
    _tabController = TabController(length: _tabScreens.length, vsync: this);
    _tabController!.addListener(() {
      if (!mounted) return;
      if (!_tabController!.indexIsChanging) {
        _setGeoChatOpen(_isGeoChatScreen(_tabScreens[_tabController!.index]));
      }
      setState(() {});
    });

    // Set up persistent KV storage under the per-wapp data dir.
    final prefs = await PreferencesService.instance();
    final wappData = wappDataStorageFor(prefs, _wappName);
    await wappData.createDirectory('');
    _wappData = wappData;
    _geoArchive = GeoChatArchive.forStorage(wappData);
    // The feed's archive, the same one the headless engine writes
    // (ActivityArchive.feedOf).
    _activityArchive = await ActivityArchive.feedOf(wappData);
    await _feedWritten?.cancel();
    _feedWritten =
        _activityArchive!.written.listen((_) => _onActivityBackfilled());
    // The store and its rows, each in a turn of its own and before the first
    // frame, which then only draws.
    if (_fieldValues.containsKey('activity')) {
      await _activityArchive!.open();
      await Future<void>(_feedPosts);
      if (!mounted) return;
    }
    // Only a page that shows the feed recovers it. Every wapp did, the Player
    // too: a round of questions to twelve archives at each opening.
    if (_fieldValues.containsKey('activity')) _recoverPosts();
    // NOSTR web of trust: never firehose-evict posts from people the user
    // follows or who follow them. Harmless for other wapps (their callsign
    // authors never intersect the hex-pubkey trust set).
    _activityArchive!.protectedAuthors = () =>
        RnsService.instance.nostrProtectedAuthors().toSet();
    // Coin wallet bridge: backs the "wallet" wapp's coin.* messages. Lazy — the
    // holdings DB is only opened when a coin operation actually runs.
    _coinBridge = CoinHostBridge(wappData);
    await _coinBridge!.init();
    // ATM node bridge: backs the "atm" wapp (operate a coin's blockchain and
    // distribute its faucet). Lazy like the coin bridge.
    _atmBridge = AtmHostBridge(wappData);
    await _atmBridge!.init();
    _engine.setStorage(wappData);
    // Tag the per-wapp RNS datagram channel (hal_rns_*) with this wapp's id so
    // two devices running the same wapp exchange datagrams and others don't.
    _engine.setAppId(_wappName);
    // Restore persisted settings (saved to the wapp KV) over the declared field
    // defaults, so a wapp's saved settings — the map's my_lat/my_lon centre in
    // particular — survive a restart instead of reverting to the default.
    _applyPersistedFields();
    // Restore persisted Messenger conversations before the first build so the
    // history shows immediately when the tab opens. Wait for the background
    // engine's handover first: its onStop flushes the debounced conversation
    // save, and reading before that flush would both miss headless-arrived
    // messages and later overwrite them with this page's stale copy.
    await _suspendDone;
    await _loadConversations();

    // Settings a deployment seeds into this wapp's store on first run
    // (PreferencesService.wappKvDefaults): a store pointed at another catalog
    // without rebuilding its wasm. What the wapp already holds stays.
    final seeds =
        PreferencesService.instanceSync?.wappKvDefaults(_wappName) ?? const {};
    for (final e in seeds.entries) {
      if (!_engine.hasKvKey(e.key)) _engine.kvSet(e.key, e.value);
    }

    // Paint the tab bar + fields NOW — the archive/conversation caches are
    // already loaded, so cached posts show instantly. Otherwise the screen sits
    // on "Loading…" for up to a minute while the wasm engine compiles + connects
    // + subscribes, which reads as "something is broken".
    if (mounted) {
      _status = 'Running';
      setState(() {});
    }

    // Load the WASM binary from the package.
    final wasmBytes = await _pkg.readBytes('app.wasm');
    if (wasmBytes == null) {
      setState(() => _status = 'app.wasm not found');
      EventBus().fire(
        WappCrashedEvent(
          wappId: _wappName,
          phase: 'load',
          error: 'app.wasm not found at ${_pkg.basePath}/app.wasm',
        ),
      );
      return;
    }

    try {
      // Grant BEFORE load: imports are bound during instantiation, so a
      // permission read afterwards would be a permission that did nothing.
      _engine.grantedPermissions =
          declaredPermissions(await _pkg.readString('manifest.json'));
      unawaited(
        isBundledWapp(_wappName).then((b) {
          if (mounted && b != _bundled) setState(() => _bundled = b);
        }),
      );
      final loadWatch = Stopwatch()..start();
      await _engine.load(wasmBytes);
      final loadMs = loadWatch.elapsedMilliseconds;
      // Route PCM the wapp decodes straight to the speaker. Degrades to silence
      // (never crashes) on platforms without the PCM plugin.
      _audioOut = WasmAudioOutput();
      _engine.onAudioPcm = _audioOut!.pushPcm;
      // Drain when the wapp writes, not only when we poke it. Coalesced to
      // one drain per frame: a burst of ui.convo.msg from one event is one
      // repaint, and a drain scheduled from inside an ongoing drain is not a
      // re-entrant one.
      _engine.onOutbox = () {
        if (_outboxDrainScheduled || !mounted) return;
        _outboxDrainScheduled = true;
        scheduleMicrotask(() {
          _outboxDrainScheduled = false;
          if (mounted) _drainOutbox();
        });
      };
      // Loading and starting are a turn each (performance.md 8.61).
      await Future<void>.delayed(Duration.zero);
      if (!mounted) return;
      final initWatch = Stopwatch()..start();
      _engine.init();
      _drainOutbox();
      // module_init runs on this isolate before the first frame, so what it
      // costs is how long the page stays blank. Say so when it is not small.
      if (loadMs + initWatch.elapsedMilliseconds > 150) {
        LogService.instance.add(
          'perf: wapp $_wappName load ${loadMs}ms init '
          '${initWatch.elapsedMilliseconds}ms before first frame',
        );
      }
      // One event after the first frame, so a wapp can leave work that is not
      // needed to draw (an archive catch-up) until the screen is up. A wapp
      // with nothing pending returns from it at once.
      // In a turn of its own: inside the callback it was part of that frame.
      WidgetsBinding.instance.addPostFrameCallback((_) => Timer.run(() {
        if (!mounted) return;
        final w = Stopwatch()..start();
        _engine.handleEvent();
        _drainOutbox();
        if (w.elapsedMilliseconds > 50) {
          LogService.instance.add(
            'perf: wapp $_wappName deferred start ${w.elapsedMilliseconds}ms',
          );
        }
      }));

      final interval = _engine.tickIntervalMs;

      // 0 = no clock. A wapp whose work is entirely event-driven declares it,
      // and gets no timer and no periodic task rather than a Duration.zero
      // timer spinning on an empty function.
      if (interval > 0) {
      // Register this wapp's tick loop with the task monitor.
      TaskMonitorService.instance.register(
        MonitoredTask(
          id: _tickTaskId,
          name: _wappName,
          description: 'Tick loop for $_wappName',
          serviceName: 'wapps',
          priority: TaskPriority.normal,
          type: TaskType.periodic,
          interval: Duration(milliseconds: interval),
        ),
      );

      _tickTimer = Timer.periodic(Duration(milliseconds: interval), (_) {
        // Honour pause-from-task-monitor: skip the tick body but keep
        // the timer alive so resume just works.
        final task = TaskMonitorService.instance.getTask(_tickTaskId);
        if (task?.status == TaskStatus.paused) return;
        // While backgrounded as the media owner the native heartbeat drives the
        // engine; skip the (throttled) Dart timer so we don't double-tick.
        if (_bgKeepAlive || _asleep) return;
        TaskMonitorService.instance.reportStart(_tickTaskId);
        try {
          _engine.tick();
          _drainOutbox();
          TaskMonitorService.instance.reportSuccess(_tickTaskId);
        } catch (e) {
          TaskMonitorService.instance.reportFailure(_tickTaskId, e);
          EventBus().fire(
            WappCrashedEvent(wappId: _wappName, phase: 'tick', error: e),
          );
        }
      });
      } // interval > 0

      // "Open with…" delivery: hand the chosen file to the module via
      // a file.open message right after init so the wapp can react on
      // its next event pump. The wapp reads `path`/`mode` from its
      // inbox; wapps that don't handle it simply ignore the message.
      final openPath = widget.openFilePath;
      if (openPath != null && openPath.isNotEmpty) {
        _engine.sendMessage(
          jsonEncode({
            'type': 'file.open',
            'path': openPath,
            'mode': widget.openFileMode,
          }),
        );
        _engine.handleEvent();
        _drainOutbox();
      }

      final initialView = widget.initialView;
      if (initialView != null && initialView.isNotEmpty) {
        _engine.sendMessage(
          jsonEncode({'type': 'view.open', 'view': initialView}),
        );
        _engine.handleEvent();
        _drainOutbox();
        // 'post:<mid>' asks for a specific publication (e.g. the launcher hero
        // card). The wapp subscribes to it above. When the caller handed the
        // post along, its thread is ALREADY open (pushed on the first frame in
        // initState); otherwise wait for the post to land and open then.
        if (initialView.startsWith('post:') && widget.initialPost == null) {
          _openPostWhenAvailable(initialView.substring(5));
        }
      }

      // Deep-link / launch command: deliver one command to the module after
      // init (e.g. a circles "apply_url" from a xprs.dev/circle link).
      final initCmd = widget.initialCommand;
      if (initCmd != null && initCmd.isNotEmpty) {
        _engine.sendMessage(initCmd);
        _engine.handleEvent();
        _drainOutbox();
      }

      EventBus().fire(WappLoadedEvent(wappId: _wappName, wappName: _wappName));
      setState(() => _status = 'Running');

      // Deep link into a conversation (host-side UI state, after the screens
      // exist): jump straight to the 1:1 thread.
      final convo = widget.initialConvo;
      if (convo != null && convo.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          // Name first, so the row is titled before it is opened.
          final nm = widget.initialConvoName;
          if (nm != null && nm.isNotEmpty) {
            _fieldValues['convo_name_id'] = convo;
            _fieldValues['convo_name'] = nm;
            _sendCommand('convo_name');
          }
          _openConvoById(convo);
        });
      }

      // Per-wapp "Edit" entry: this App Creator page was opened to edit
      // one specific wapp — jump straight into its editor.
      if (_isAppCreator && widget.editWappDir != null) {
        await _autoEditTarget();
      } else if (widget.editWappDir != null) {
        // Any other wapp opened "on" a wapp (the AI add-on,
        // from the editor) is told which one, once, as an event:
        // {"type":"host.edit_target","dir":"<absolute package dir>"}.
        _engine.sendMessage(jsonEncode(
            {'type': 'host.edit_target', 'dir': widget.editWappDir}));
        _engine.handleEvent();
        _drainOutbox();
      }
    } catch (e) {
      EventBus().fire(
        WappCrashedEvent(wappId: _wappName, phase: 'load', error: e),
      );
      setState(() => _status = 'Error: $e');
    }
  }

  /// Every version of one message, oldest first, back to the original
  /// (XPRS.md 7.8.1). The wapp holds them and decides which count; a viewer who
  /// is not a moderator is told earlier versions were removed (10.4.1).
  /// Correct one of our own Status posts: the words in a box, then the wapp
  /// sends the correction (XPRS.md 7.8.1). Unchanged words send nothing.
  Future<void> _editActivityPost(Map<String, dynamic> post) async {
    final mid = (post['mid'] ?? '').toString();
    if (mid.isEmpty) return;
    final was = (post['text'] ?? '').toString();
    final box = TextEditingController(text: was);
    // A feed that keeps a post to one packet counts the correction down the
    // same way its composer counts a new post: the edit packet carries
    // `edit:<id>`, so that is measured with it.
    final room = _activityRoom == null
        ? null
        : (String t) => XprsPublisher.instance.statusRoom(t, editOf: mid);
    // One width whatever the words: the dialog sized itself to its text, so
    // it jumped narrower as the post got shorter and Save moved under the
    // pointer.
    final width = min(560.0, MediaQuery.sizeOf(context).width * 0.9);
    final words = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('wapp_host.post.edit')),
        content: SizedBox(
          width: width,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              TextField(
                controller: box,
                autofocus: true,
                minLines: 2,
                maxLines: 8,
                textCapitalization: TextCapitalization.sentences,
              ),
              if (room != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: ValueListenableBuilder<TextEditingValue>(
                    valueListenable: box,
                    builder: (_, v, _) => ComposeCounter(room(v.text)),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          // A picture rides in the text as its `file:` token: keeping the token
          // keeps the picture, deleting it removes it, attaching puts another.
          IconButton(
            tooltip: tr('wapp_host.post.attach'),
            icon: const Icon(Icons.attach_file),
            onPressed: () async {
              final token = await _attachImageOrVideoToChat();
              if (token == null || token.isEmpty) return;
              final t = box.text.trimRight();
              box.text = t.isEmpty ? token : '$t $token';
              box.selection = TextSelection.collapsed(offset: box.text.length);
            },
          ),
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: Text(tr('common.cancel'))),
          // Past the packet the correction would not fit: no Save, as the
          // composer has no Post then.
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: box,
            builder: (_, v, _) => FilledButton(
                onPressed: room != null && room(v.text) < 0
                    ? null
                    : () => Navigator.pop(ctx, box.text.trim()),
                child: Text(tr('common.save'))),
          ),
        ],
      ),
    );
    box.dispose();
    if (words == null || words.isEmpty || words == was.trim()) return;
    _fieldValues['activity_mid'] = mid;
    _fieldValues['activity_input'] = words;
    _sendCommand('activity_edit');
  }

  /// "Delete for everyone" is a request every holder is asked to honour, not a
  /// guarantee: say so before sending it (XPRS.md 7.8.2).
  Future<void> _unsendActivityPost(Map<String, dynamic> post) async {
    final mid = (post['mid'] ?? '').toString();
    if (mid.isEmpty) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('wapp_host.post.delete_all.title')),
        content: Text(tr('wapp_host.post.delete_all.body')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('common.cancel'))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('common.delete'))),
        ],
      ),
    );
    if (yes != true) return;
    _fieldValues['activity_mid'] = mid;
    _sendCommand('activity_unsend');
  }

  void _activityHistory(Map<String, dynamic> post) {
    final mid = (post['mid'] ?? '').toString();
    if (mid.isEmpty) return;
    _fieldValues['activity_mid'] = mid;
    _sendCommand('activity_history');
  }

  // The history dialog currently open: which message it shows, and the
  // versions it draws. A withdrawal arriving meanwhile replaces them, so the
  // words that were just destroyed do not stay on screen until it is closed.
  String? _historyOf;
  ValueNotifier<List<Map<String, dynamic>>>? _historyVersions;

  void _showEditHistory(Map data) {
    final shown = ValueNotifier<List<Map<String, dynamic>>>([
      for (final v in (data['versions'] as List? ?? const []))
        if (v is Map) v.map((k, x) => MapEntry(k.toString(), x)),
    ]);
    _historyOf = '${data['id'] ?? ''}|${data['mid'] ?? ''}';
    _historyVersions = shown;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('wapp_host.post.history')),
        content: EditHistoryList(versions: shown),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('common.close')),
          ),
        ],
      ),
    ).whenComplete(() {
      if (identical(_historyVersions, shown)) {
        _historyOf = null;
        _historyVersions = null;
      }
      shown.dispose();
    });
  }

  /// A message was withdrawn (XPRS.md 7.8.2) while its history is open.
  void _historyWithdrawn(Map d) {
    if (_historyOf != '${d['id'] ?? ''}|${d['mid'] ?? ''}') return;
    _historyVersions?.value = [
      {'note': tr('wapp_host.post.deleted')},
    ];
  }

  void _addScreen(GeoUiBlock screen) {
    final name = screen.name ?? 'Screen ${_screens.length}';
    // Deduplicate
    if (_screenNames.any((n) => n.toLowerCase() == name.toLowerCase())) return;
    _screens.add(screen);
    _screenNames.add(name);
  }

  void _drainOutbox() {
    // A wapp's own hal_log lines, into the app log (/api/log).
    //
    // The headless manager has done this since it was written, for a reason it
    // states plainly: a wapp logging into an engine buffer nobody reads makes
    // every delivery bug a blind hunt. The page had the same buffer and no
    // drain — and because a page CLAIMS its wapp (BackgroundWappManager._claimed),
    // the on-screen engine is the only one running, so the moment a wapp is
    // open its logs were the ones going nowhere.
    if (_engine.logs.isNotEmpty) {
      for (final l in _engine.logs) {
        LogService.instance.add('[$_wappName] ${l.message}');
      }
      _engine.logs.clear();
    }
    final messages = _engine.drainOutbox();
    if (messages.isEmpty) return;
    var changed = false;
    for (final raw in messages) {
      try {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        final type = data['type'] as String? ?? '';
        if (type == 'ui.append') {
          final item = data['item'] as Map<String, dynamic>? ?? {};
          _outputLines.add(
            _OutputLine(
              item['text'] as String? ?? '',
              item['level'] as String? ?? 'out',
            ),
          );
          changed = true;
        } else if (type == 'ui.data') {
          // Structured cards (Wapp Store catalog). Replace the current set.
          final target = data['target'] as String? ?? '';
          if (target == 'catalog') {
            final items = (data['items'] as List?) ?? const [];
            _catalogItems
              ..clear()
              ..addAll(
                items.whereType<Map>().map((e) => Map<String, dynamic>.from(e)),
              );
            changed = true;
          }
        } else if (type == 'ui.set_field') {
          // Set one field's value from the wapp: the way a settings screen shows
          // what the host currently believes (a read-only stat, or the option
          // that is actually in force). Without this a wapp could only ever
          // build lists — which is why the Archiver briefly rendered its options
          // as a people-widget, i.e. as tabs.
          final name = '${data['name'] ?? ''}';
          if (name.isNotEmpty) {
            _fieldValues[name] = '${data['value'] ?? ''}';
            changed = true;
          }
        } else if (type == 'ui.attr') {
          // e.g. catalog layout list/grid toggle.
          if ((data['target'] as String? ?? '') == 'catalog' &&
              (data['attr'] as String? ?? '') == 'layout') {
            _catalogLayout = '${data['value'] ?? 'list'}';
            changed = true;
          }
        } else if (type == 'store.sources') {
          // Install wapp push: the current source list straight out
          // of its KV store. Mirror it to _fieldValues['source'] as
          // a newline-joined string so the sources group renderer
          // (and any other reader) sees the same shape the wapp has
          // on disk.
          final list = data['sources'] as List?;
          final asStrings = list == null
              ? <String>[]
              : list.whereType<String>().toList();
          _fieldValues['source'] = asStrings.join('\n');
          _storeSources = asStrings;
          _sourcesLoaded = true;
          changed = true;
        } else if (type == 'ui.log.append') {
          // Append a single line to a $type:"log" field's buffer.
          // The wapp addresses the target field by name. If the
          // field's backing list doesn't exist yet (first line
          // before the renderer ran) we create it lazily.
          final fieldName = data['field'] as String? ?? 'output';
          final line = data['line'] as String? ?? '';
          final existing = _fieldValues[fieldName];
          final List<String> buf;
          if (existing is List<String>) {
            buf = existing;
          } else {
            buf = <String>[];
            _fieldValues[fieldName] = buf;
          }
          buf.add(line);
          changed = true;
        } else if (type == 'ui.log.clear') {
          // Empty a $type:"log" field's buffer (e.g. before a fresh run).
          final fieldName = data['field'] as String? ?? 'output';
          final existing = _fieldValues[fieldName];
          if (existing is List && existing.isNotEmpty) {
            existing.clear();
            changed = true;
          }
        } else if (type == 'ui.map.viewport') {
          _mapLat = (data['lat'] as num?)?.toDouble() ?? _mapLat;
          _mapLon = (data['lon'] as num?)?.toDouble() ?? _mapLon;
          _mapZoom = (data['zoom'] as num?)?.toInt() ?? _mapZoom;
          changed = true;
        } else if (type == 'ui.map.locate') {
          // Show one place: switch to the screen with the map, leave any open
          // panel, centre on it and zoom in (a "Show on map" from a list).
          _locateFromMessage(data);
          changed = true;
        } else if (type == 'ui.map.prefetch') {
          _prefetchMapArea(data);
        } else if (type == 'ui.map.marker') {
          // Upsert a pin on the map keyed by id (e.g. a callsign). The
          // wapp pushes one of these per position it wants shown; the
          // SlippyMap overlay renders them. Re-sending the same id
          // moves/relabels the existing pin.
          final id = data['id'] as String? ?? '';
          final lat = (data['lat'] as num?)?.toDouble();
          final lon = (data['lon'] as num?)?.toDouble();
          if (id.isNotEmpty && lat != null && lon != null) {
            _mapMarkers[id] = {
              'id': id,
              'lat': lat,
              'lon': lon,
              'label': data['label'] as String? ?? id,
              if (data['color'] != null) 'color': data['color'],
              if (data['kind'] != null) 'kind': data['kind'],
              if (data['heard'] != null) 'heard': data['heard'],
              if (data['detail'] != null) 'detail': data['detail'],
              if (data['actions'] is List) 'actions': data['actions'],
              if (data['tags'] is List) 'tags': data['tags'],
              if (data['filled'] == true) 'filled': true,
              if (data['coords'] == false) 'coords': false,
            };
            changed = true;
          }
        } else if (type == 'ui.menu.set') {
          // The wapp's own entries in the options menu: [{label, icon,
          // command, id, detail, checked, danger}] or {divider: true}. A pick
          // sends `command` with `menu_id`. Replaces what it said before.
          _wappMenu = [
            for (final it in (data['items'] as List? ?? const []))
              if (it is Map) it.map((k, v) => MapEntry(k.toString(), v)),
          ];
          changed = true;
        } else if (type == 'ui.drawer') {
          // Move a map screen's drawer: {state: peek|half|full}.
          final st = '${data['state'] ?? ''}';
          if (st == 'peek' || st == 'half' || st == 'full') {
            _drawerState = st;
            _drawerDragH = null;
            if (st != 'peek') _drawerFolded = false;
            changed = true;
          }
        } else if (type == 'ui.map.markers.clear') {
          if (_mapMarkers.isNotEmpty) {
            _mapMarkers.clear();
            changed = true;
          }
        } else if (type == 'ui.map.status') {
          // Replace the transport/status indicators shown on the map. Generic:
          // the wapp supplies labelled on/off items (no app knowledge here).
          final items = data['items'];
          _mapStatus.clear();
          if (items is List) {
            for (final it in items) {
              if (it is Map) {
                _mapStatus.add({
                  'id': (it['id'] ?? '').toString(),
                  'label': (it['label'] ?? '').toString(),
                  'on': it['on'] == true,
                });
              }
            }
          }
          changed = true;
        } else if (type == 'ui.map.filter') {
          // The segments over the map (the portal's All / Archivers /
          // People / Other); a tap sends {"command":"map_filter","id"}.
          _mapFilter
            ..clear()
            ..addAll([
              for (final it in (data['items'] as List? ?? const []))
                if (it is Map) Map<String, dynamic>.from(it),
            ]);
          changed = true;
        } else if (type == 'ui.map.radius') {
          // Coverage circle: centre (my station) + filter radius (km).
          _mapCenterLat = (data['lat'] as num?)?.toDouble() ?? _mapCenterLat;
          _mapCenterLon = (data['lon'] as num?)?.toDouble() ?? _mapCenterLon;
          _mapRadiusKm = (data['km'] as num?)?.toDouble() ?? _mapRadiusKm;
          changed = true;
        } else if (type == 'host.run_command') {
          // A wapp self-triggers one of its own commands (e.g. auto-connect
          // on load). Deferred so it runs after this drain, and _sendCommand
          // bundles the current (seeded) field values.
          final c = data['command'] as String?;
          if (c != null && c.isNotEmpty) {
            Future.microtask(() {
              if (mounted) _sendCommand(c);
            });
          }
        } else if (type == 'rns.hub.add') {
          // Reticulum bootstrap-hub management (non-disruptive config from the
          // reticulum wapp). Endpoint is "host:port". Async; fire-and-forget.
          final ep = (data['endpoint'] as String? ?? '').trim();
          if (ep.isNotEmpty) {
            // ignore: discarded_futures
            RnsService.instance.addBootstrap(ep);
          }
        } else if (type == 'rns.hub.remove') {
          final ep = (data['endpoint'] as String? ?? '').trim();
          if (ep.isNotEmpty) RnsService.instance.removeBootstrap(ep);
        } else if (type == 'rns.hub.connect') {
          final ep = (data['endpoint'] as String? ?? '').trim();
          if (ep.isNotEmpty) {
            // ignore: discarded_futures
            RnsService.instance.connectBootstrap(ep);
          }
        } else if (type == 'rns.hub.disconnect') {
          final ep = (data['endpoint'] as String? ?? '').trim();
          final i = ep.lastIndexOf(':');
          if (i > 0) {
            final host = ep.substring(0, i).trim();
            final port = int.tryParse(ep.substring(i + 1).trim()) ?? 4242;
            if (host.isNotEmpty) {
              RnsService.instance.disconnectUplink(host, port);
            }
          }
        } else if (type == 'rns.passive.set') {
          RnsService.instance.setPassive(data['value'] == true);
        // THERE IS NO LXMF SEND ACTION HERE, and a test enforces its absence.
        // The mesh wapp's graph panel used to compose a 1:1 and post it to the
        // host addressed by public key, and this branch handed it to one
        // Reticulum destination: hal_lxmf_send2 rebuilt as a JSON string — a
        // wapp choosing a transport, and the one transport that cannot reach a
        // station standing in the same room. A door does not stop being a door
        // for travelling over the content channel instead of an import.
        //
        // Both halves are gone. A wapp that wants a person messaged uses
        // mesh.message below, which names a CALLSIGN and hands the
        // conversation to Chat, whose send goes through the core's own door
        // and its §12.0 bearer ranking.
        } else if (type == 'mesh.message') {
          // Bluetooth wapp envelope button: jump into the Chat wapp's 1:1
          // conversation with that callsign (deep link via initialConvo).
          final cs = (data['callsign'] as String? ?? '').trim();
          if (cs.isNotEmpty && mounted) {
            final dir = '${installedAppsDirPath()}/chat';
            // ignore: discarded_futures
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) =>
                    WappPage(wappDir: dir, title: 'Chat', initialConvo: cs),
              ),
            );
          }
        } else if (type == 'ui.profile.open') {
          // A wapp asks for the host's full profile screen for one person.
          // Generic: the host owns the screen (avatar, bio, devices, follow,
          // Chat / Mail), the wapp only says WHO. Used by Chat's nearby list —
          // a row you tap should open the person, not a modal sheet.
          final call = (data['callsign'] as String? ?? '').trim();
          final npub = (data['npub'] as String? ?? '').trim();
          if (call.isNotEmpty && mounted) {
            _openProfile(call, npub: npub.isEmpty ? null : npub);
          }
        } else if (type == 'mail.open' || type == 'messages.open') {
          // Jump into the Mail wapp's 1:1 with a callsign/npub — the ONE
          // kind-4 inbox. Chat's "New chat" panel routes NOSTR people here
          // instead of growing a second, worse copy of the same conversation.
          // `messages.open` is the pre-rename spelling, still honoured so a
          // not-yet-upgraded Chat build keeps working.
          _openMailWith((data['target'] as String? ?? '').trim());
        } else if (type == 'ui.graph.set') {
          // The wapp pushes a {nodes,edges} snapshot for the native `$type:
          // "graph"` widget. We just hand it to the ValueNotifier the _GraphView
          // listens to; it diffs the topology and (re)lays-out off the main
          // thread only when the node/edge set actually changed.
          final payload = data['payload'];
          if (payload is Map) {
            _graphData.value = payload.cast<String, dynamic>();
          }
        } else if (type == 'ui.graph.hubs') {
          // The wapp forwards the raw bootstrap-hub list for the native
          // bootstrap-manager panel.
          final payload = data['payload'];
          if (payload is List) _graphHubs.value = payload;
        } else if (type == 'ui.chat.append') {
          // Append one message to a $type:"chat" field's buffer. Each
          // message is a map {dir:'in'|'out', from, text, time}. Backing
          // list is created lazily like ui.log.append.
          final fieldName = data['field'] as String? ?? 'messages';
          final msg = data['message'];
          if (msg is Map) {
            // Activity/FEED media is tap-to-download (posts can carry large
            // images/videos the user should choose to fetch) — don't auto-pull it
            // here; the Activity card shows its size + a one-click download button.
            if (fieldName != 'activity') {
              _maybeFetchSharedMedia(
                msg['text']?.toString() ?? '',
                (msg['dir']?.toString() ?? 'in'),
                msg['from']?.toString(),
              );
            }
            if (fieldName == 'geochat') {
              // Split into Live vs Beacons (repeat detection).
              _geoChatAdd(msg);
            } else {
              final existing = _fieldValues[fieldName];
              final List<Map<String, dynamic>> buf;
              if (existing is List<Map<String, dynamic>>) {
                buf = existing;
              } else {
                buf = <Map<String, dynamic>>[];
                _fieldValues[fieldName] = buf;
              }
              final row = msg.map((k, v) => MapEntry(k.toString(), v));
              final source = (row['source'] ?? '').toString();
              final batch = (row['batch'] as num?)?.toInt() ?? 0;
              final batchMode = (row['batch_mode'] ?? '').toString();
              final batchIndex = (row['batch_index'] as num?)?.toInt() ?? -1;
              if (fieldName == 'activity' &&
                  source == 'firehose' &&
                  batch > 0 &&
                  batchIndex == 0 &&
                  batchMode != 'manual' &&
                  _lastFireBatch[fieldName] != batch) {
                _lastFireBatch[fieldName] = batch;
                buf.removeWhere((p) => (p['source'] ?? '') == 'firehose');
                _feedIds[fieldName] = {
                  for (final p in buf)
                    if ((p['mid'] ?? '').toString().isNotEmpty)
                      (p['mid'] ?? '').toString(),
                };
                _activityRev.value++;
              }
              // Recover NIP-92 imeta (video poster / blurhash / dimensions)
              // for feed posts: the wapp forwards only the text, but the full
              // event (tags included) sits in the local relay store under the
              // post's mid. A local store lookup — no network.
              if (fieldName == 'activity' || fieldName == 'search_results') {
                final mid = (row['mid'] ?? '').toString();
                final hasMeta = (row['meta'] ?? '').toString().isNotEmpty;
                final text = (row['text'] ?? '').toString();
                if (!hasMeta && mid.length == 64 && text.contains('http')) {
                  final tags = RnsService.instance.relayLocalEvent(
                    mid,
                  )?['tags'];
                  if (tags is List) {
                    final m = imetaMetaJson(tags);
                    if (m.isNotEmpty) {
                      row['meta'] = m;
                      msg['meta'] = m; // the archive persists [msg]
                    }
                  }
                }
              }
              // The SAME post, twice. A note is published to several relays and
              // comes back on several subscriptions — the firehose, discovery and
              // the follows feed all pour into `activity`, each with its own
              // seen-set — so one event id reaches this buffer more than once.
              // The id (mid) is the post's identity: a feed must never show it
              // twice, whatever route it took to get here.
              //
              // Profile cards carry no mid, so those fall back to the author.
              var dup = false;
              final mid = (row['mid'] ?? '').toString();
              if (mid.isNotEmpty) {
                dup = !_feedIds
                    .putIfAbsent(fieldName, () => <String>{})
                    .add(mid);
              } else if (fieldName == 'search_results') {
                final from = (row['from'] ?? '').toString();
                dup = buf.any(
                  (e) =>
                      (e['mid'] ?? '').toString().isEmpty &&
                      (e['from'] ?? '').toString() == from,
                );
              }
              // XPRS.md 7.6: one author and ts is one post, whatever identifier
              // it came under (the packet as sent, the same packet rebuilt from
              // its parts, a copy heard again). The row already shown stands;
              // a withdrawal of another copy withdraws it.
              if (fieldName == 'activity' &&
                  !dup &&
                  ActivityArchive.isXprsMid(mid)) {
                Map<String, dynamic>? twin;
                for (final e in buf) {
                  final em = (e['mid'] ?? '').toString();
                  if (em != mid &&
                      ActivityArchive.isXprsMid(em) &&
                      '${e['from']}' == '${row['from']}' &&
                      '${e['t']}' == '${row['t']}') {
                    twin = e;
                    break;
                  }
                }
                if (twin != null) {
                  if (row['deleted'] == true && twin['deleted'] != true) {
                    twin
                      ..['text'] = ''
                      ..['deleted'] = true
                      ..['edited'] = false
                      ..['kind'] = 'msg:deleted';
                    _activityArchive?.revise(twin['mid'].toString(), '',
                        deleted: true,
                        by: '${row['from'] ?? ''}'.toUpperCase());
                  }
                  changed = true;
                  continue;
                }
              }
              // XPRS.md 7.8: the same post again, now corrected or withdrawn.
              // A post never held is not drawn as a deleted one (there was no
              // place for it); one held has its words replaced and says so.
              if (fieldName == 'activity' && mid.isNotEmpty) {
                final deleted = row['deleted'] == true;
                final edited = row['edited'] == true;
                // A post drawn before this page opened: the store holds it,
                // and corrects it if its author said so.
                if ((deleted && !dup) || row['held'] == true) {
                  if (!dup) _feedIds[fieldName]?.remove(mid);
                  _activityArchive?.add(msg);
                  continue;
                }
                if (dup && (deleted || edited)) {
                  final words = (row['text'] ?? '').toString();
                  final by = (row['from'] ?? '').toString().toUpperCase();
                  var theirs = false;
                  for (final existing in buf) {
                    if ((existing['mid'] ?? '').toString() != mid) continue;
                    // Only the author's own correction counts (7.8.1).
                    if ((existing['from'] ?? '').toString().toUpperCase() != by) {
                      break;
                    }
                    theirs = true;
                    existing['text'] = deleted ? '' : words;
                    existing['edited'] = edited && !deleted;
                    existing['deleted'] = deleted;
                    existing['kind'] = deleted
                        ? 'msg:deleted'
                        : (edited ? 'msg:edited' : 'msg');
                    break;
                  }
                  if (theirs) {
                    _activityArchive?.revise(mid, words,
                        edited: edited, deleted: deleted, by: by);
                    if (deleted) {
                      _historyWithdrawn({'id': fieldName, 'mid': mid});
                    }
                  }
                  changed = true;
                  continue;
                }
              }
              // Persist before UI deduplication. The same event may arrive from
              // both the curated and direct-follow subscriptions; each archive
              // must make its own idempotent routing decision.
              if (fieldName == 'activity') {
                // ONE archive. Following is a filter over it (the wapp still
                // labels the row `source:"following"` for the tabs that read
                // it), not a second copy — a copy could only ever hold what
                // arrived after you followed somebody.
                _activityArchive?.add(msg);
              }
              if (!dup) {
                buf.add(row);
                // Persist the Activity feed so background-received posts survive
                // into the foreground (and across restarts). A duplicate is not
                // archived either — it would come back as a duplicate.
                if (fieldName == 'activity') {
                  _archived++;
                  final nowMs = DateTime.now().millisecondsSinceEpoch;
                  if (nowMs - _archivedLogAt > 30000) {
                    _archivedLogAt = nowMs;
                    LogService.instance.add(
                      'activity archived: $_archived posts since last report',
                    );
                    _archived = 0;
                  }
                }
              } else if (fieldName == 'activity' && mid.isNotEmpty) {
                final author = (row['author'] ?? '').toString().toLowerCase();
                if (author.length == 64) {
                  for (final existing in buf) {
                    if ((existing['mid'] ?? '').toString() == mid) {
                      existing['author'] = author;
                      break;
                    }
                  }
                  _activityArchive?.enrichAuthor(mid, author);
                }
              }
            }
            changed = true;
          }
        } else if (type == 'ui.pictures') {
          // The wapp says whether the drawn pictures are shown on its page
          // (the chat's "Drawn pictures" switch). A picture somebody set
          // themselves is shown either way.
          final on = data['drawn'] != false;
          if (on != _drawnPictures) {
            _drawnPictures = on;
            changed = true;
          }
        } else if (type == 'ui.rooms.set') {
          // Replace the $type:"rooms" rail list (the Discord-like room tree).
          final fieldName = data['field'] as String? ?? 'rooms';
          final rooms = data['rooms'];
          if (rooms is List) {
            _fieldValues[fieldName] = rooms
                .whereType<Map>()
                .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
                .toList();
            // How many conversations the person archived, and how many of
            // those hold unread: the "Archived" row at the top of the list.
            _roomsArchived[fieldName] = (
              (data['archived'] as num?)?.toInt() ?? 0,
              (data['archived_unread'] as num?)?.toInt() ?? 0,
            );
            changed = true;
          }
        } else if (type == 'ui.members.set') {
          // One page of a $type:"members" panel's roster. Offset 0 replaces
          // the rows; a later offset appends only when it continues what is
          // held, so a slow answer to a superseded query cannot splice in.
          final fieldName = data['field'] as String? ?? 'members';
          final held = _fieldValues[fieldName] is Map
              ? Map<String, dynamic>.from(_fieldValues[fieldName] as Map)
              : <String, dynamic>{};
          final offset = (data['offset'] as num?)?.toInt() ?? 0;
          final rows = data['rows'] is List
              ? (data['rows'] as List)
                    .whereType<Map>()
                    .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
                    .toList()
              : <Map<String, dynamic>>[];
          final have = held['rows'] is List ? (held['rows'] as List) : const [];
          if (data['reset'] == true) {
            _membersQuery.remove(fieldName);
            _membersFilter.remove(fieldName);
          }
          if (offset == 0) {
            held['rows'] = rows;
          } else if (offset == have.length) {
            held['rows'] = [...have, ...rows];
          }
          for (final k in const [
            'total', 'title', 'subtitle', 'actions', 'filters',
          ]) {
            if (data.containsKey(k)) held[k] = data[k];
          }
          _fieldValues[fieldName] = held;
          changed = true;
        } else if (type == 'ui.people.set') {
          // Replace a $type:"people" field's section list (the social-style
          // people list: Following / Followers with tags + row actions).
          final fieldName = data['field'] as String? ?? 'people';
          final sections = data['sections'];
          if (sections is List) {
            _fieldValues[fieldName] = sections
                .whereType<Map>()
                .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
                .toList();
            changed = true;
          }
        } else if (type == 'ui.stats.set') {
          // Replace a $type:"stats" field's tiles — the native dashboard grid
          // (big value, whispering label, optional sparkline). Statistics are
          // not a form; a read-only text box is an input somebody disabled.
          final fieldName = data['field'] as String? ?? 'stats';
          final tiles = data['tiles'];
          if (tiles is List) {
            _fieldValues[fieldName] = tiles
                .whereType<Map>()
                .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
                .toList();
            changed = true;
          }
        } else if (type == 'ui.rail.set') {
          // Replace a $type:"rail" field's items (the folder navigation rail:
          // [{id,name,icon}]). Tapping one fires `<field>_tap` with `<field>_id`.
          final fieldName = data['field'] as String? ?? 'rail';
          final items = data['items'];
          if (items is List) {
            _fieldValues[fieldName] = items
                .whereType<Map>()
                .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
                .toList();
            changed = true;
          }
        } else if (type == 'ui.chat.history') {
          // The wapp asks to (re)load archived geo-chat for a region, e.g. on
          // open or after the radius changes. Generic: the host queries the
          // archive by centre+radius and replays the matches into the feed.
          if ((data['field'] as String? ?? 'geochat') == 'geochat') {
            _loadGeoHistory(data);
          }
        } else if (type == 'ui.chat.clear') {
          final fieldName = data['field'] as String? ?? 'messages';
          if (fieldName == 'geochat') {
            _geoLive.clear();
            _geoBeacons.clear();
            changed = true;
          } else {
            final existing = _fieldValues[fieldName];
            if (existing is List && existing.isNotEmpty) {
              existing.clear();
              changed = true;
            }
            // The Activity feed is backed by a persisted archive — wipe it too,
            // else cleared posts reappear on the next rebuild/restart.
            if (fieldName == 'activity') {
              _activityArchive?.clearAll();
              changed = true;
            }
            _feedIds.remove(fieldName); // cleared feed = nothing seen in it
          }
        } else if (type == 'ui.convo.upsert') {
          final field = data['field'] as String? ?? 'conversations';
          _convStore(field).upsert(data);
          // The wapp can ask to OPEN the conversation it just upserted (e.g. the
          // "New message" flow, which should drop the user straight into the new
          // 1:1 instead of leaving them on the list). Honour `select:true` by
          // making it the open thread host-side.
          if (data['select'] == true) {
            final id = (data['id'] ?? '').toString();
            if (id.isNotEmpty) {
              _convOpenId = id;
              // The rooms layout keeps its own focus — honour select there
              // too, so "start a conversation" actually lands the user in it.
              _roomsOpenId = id;
              _openedGroup(id);
              _convStore(field).clearUnread(id);
              _syncAppBadge();
            }
          }
          changed = true;
        } else if (type == 'ui.convo.msg') {
          final field = data['field'] as String? ?? 'conversations';
          _convStore(field).addMessage(data);
          changed = true;
        } else if (type == 'ui.convo.marks') {
          // Late words the wapp marked: the view offers a jump to each.
          _convStore(data['field'] as String? ?? 'conversations')
              .setMarks(data);
          changed = true;
        } else if (type == 'ui.convo.jump') {
          // Land on one message (a tapped notification for late words).
          _convStore(data['field'] as String? ?? 'conversations')
              .setJump(data);
          changed = true;
        } else if (type == 'ui.convo.edit') {
          // XPRS.md 7.8: a message already drawn was corrected, withdrawn or
          // moderated; the wapp states what it shows now.
          final field = data['field'] as String? ?? 'conversations';
          _convStore(field).edit(data);
          if (data['deleted'] == true) _historyWithdrawn(data);
          changed = true;
        } else if (type == 'ui.convo.history') {
          // The versions of one message, oldest first, for its Info dialog.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _showEditHistory(data);
          });
        } else if (type == 'ui.chat.suggest') {
          // Completions for the @ / # word being typed (XPRS.md 7.5.2, 7.5.3).
          ChatRefsBus.publishSuggest(data);
        } else if (type == 'ui.chat.mutes') {
          // The callsigns whose mentions do not notify.
          ChatRefsBus.publishMutes(data);
        } else if (type == 'ui.convo.info') {
          // One message's details, for the Info page that asked (onInfo).
          MessageInfoBus.publish(data);
        } else if (type == 'ui.convo.reveal') {
          // Redacted text opened (docs/XPRS.md 9.2.1): show the plaintext in
          // place for THIS view only. Transient — never persisted, so the
          // message re-locks when the conversation is reopened.
          final field = data['field'] as String? ?? 'conversations';
          _convStore(field).reveal(data);
          changed = true;
        } else if (type == 'ui.convo.remove') {
          final field = data['field'] as String? ?? 'conversations';
          _convStore(field).remove(data);
          // A whole conversation gone (no `key`: not one message) while it is
          // on screen, as when the person leaves a group: back to the list,
          // not an empty pane titled with the conversation's internal id.
          final key = data['key'] as String?;
          if (key == null || key.isEmpty) {
            if (data['id'] == _convOpenId) _convOpenId = null;
            // The rooms layout (Chat) keeps its own focus.
            if (data['id'] == _roomsOpenId) _roomsOpenId = null;
          }
          changed = true;
        } else if (type == 'ui.convo.react') {
          final field = data['field'] as String? ?? 'conversations';
          final liked = _convStore(field).react(data);
          if (liked != null) {
            NotificationService.instance.show(
              likeNotification(
                wappName: _wappName,
                convo: liked.convo,
                from: liked.from,
                message: liked.message,
              ),
            );
          }
          changed = true;
        } else if (type == 'ui.convo.status') {
          // Delivery/read receipt: advance an outgoing 1:1 message's tick state
          // (sent → delivered → read), keyed by its correlation id `rid`.
          final field = data['field'] as String? ?? 'conversations';
          _convStore(field).setStatus(data);
          changed = true;
        } else if (type == 'ui.convo.blocked') {
          // The wapp STATES the blocked set, whole, the way it states the
          // rail. Blocking hides; it does not delete, so unblocking gives the
          // messages back. The wapp owns the list durably (its own KV) and
          // re-states it at every start.
          final field = data['field'] as String? ?? 'conversations';
          final from = data['from'];
          if (from is List) {
            _convStore(field).setBlocked(from.map((e) => e.toString()));
            changed = true;
          }
        } else if (type == 'ui.convo.clear') {
          final field = data['field'] as String? ?? 'conversations';
          _convStore(field).clear(data['id'] as String?);
          changed = true;
        } else if (type == 'ui.prompt.cycle') {
          // More values for the cycle of a prompt still open (asked for with
          // `prompt_more`): appended, never replacing what was shown.
          final vals = [
            for (final v in (data['values'] as List? ?? const [])) v.toString(),
          ];
          _cycleFeeds[(data['id'] ?? '').toString()]?.call(vals);
        } else if (type == 'ui.prompt') {
          // Generic prompt: the wapp asks the host to show a dialog (title +
          // optional text input + optional chips) and returns the result as a
          // "prompt" command. No app knowledge here.
          _showWappPrompt(data);
        } else if (type == 'ui.nav') {
          // In-wapp navigation chrome: the wapp reports the current title and
          // whether system-back should drill up (true) or leave the wapp
          // (false). Drives the AppBar title + back interception below.
          final t = data['title'] as String?;
          final b = data['back'] == true;
          if (_panelScreen != null) {
            _panelNavTitle = (t != null && t.isNotEmpty) ? t : null;
            _panelNavBack = b;
            changed = true;
          } else if (t != _wappNavTitle || b != _wappNavBack) {
            _wappNavTitle = (t != null && t.isNotEmpty) ? t : null;
            _wappNavBack = b;
            changed = true;
          }
        } else if (type == 'ui.screen.open') {
          // The wapp asks the host to open one of its screens as a full-size
          // panel (e.g. a per-folder Stats / Edit panel reached from a row
          // menu). Matched by screen name; no-op if unknown.
          final want = (data['name'] as String? ?? '').trim();
          // Optional dynamic title (e.g. the open folder's name instead of the
          // static screen name).
          final title = (data['title'] as String? ?? '').trim();
          for (var i = 0; i < _screens.length; i++) {
            if (_screenNames[i] == want) {
              _panelScreen = _screens[i];
              _panelName = _screenNames[i];
              _panelTitle = title.isNotEmpty ? title : null;
              _panelNavTitle = null;
              _panelNavBack = false;
              changed = true;
              break;
            }
          }
        } else if (type == 'ui.callsign.pick') {
          // A wapp asks the person to choose a callsign (a station's, when a
          // board is flashed or re-keyed). The search is the app's own screen,
          // on its own isolate: a wapp has no thread to grind keys on.
          _pickCallsign(data);
        } else if (type == 'ui.screen.close') {
          if (_panelScreen != null) {
            _panelScreen = null;
            _panelTitle = null;
            _panelNavTitle = null;
            _panelNavBack = false;
            changed = true;
          }
        } else if (type == 'ui.field.set') {
          // Set a scalar field's value (prefill an editor). The cached
          // TextEditingController re-syncs to the new value on the next build.
          final f = data['field'] as String?;
          if (f != null && f.isNotEmpty) {
            _fieldValues[f] = data['value'];
            // `<list>_query` is the host-built search bar's text. Its
            // controller is host-side, so without this a wapp that resets its
            // search state (e.g. "browse categories") leaves the old query
            // sitting in the box, contradicting the results below it.
            if (f.endsWith('_query')) {
              _searchCtl[f.substring(0, f.length - 6)]?.text =
                  '${data['value'] ?? ''}';
            }
            changed = true;
          }
        } else if (type.startsWith('coin.') || type.startsWith('atm.')) {
          // Wallet + ATM wapp bridges over the participation-coin library
          // (package:reticulum). coin.* manages held coins; atm.* operates a
          // coin's blockchain and faucet. Both return UI field updates.
          final updates = type.startsWith('atm.')
              ? _atmBridge?.handle(type, data)
              : _coinBridge?.handle(type, data);
          if (updates != null) {
            updates.forEach((field, value) => _fieldValues[field] = value);
            changed = true;
          }
        } else if (type == 'social.follow' || type == 'social.unfollow') {
          // Generic NOSTR-follow bridge: a wapp (e.g. APRS, when you follow a
          // callsign whose public key it knows) tells the host to host that
          // pubkey's content with the "followed" retention tier. App-agnostic —
          // the host just keeps a set of followed pubkeys.
          final key = (data['pubkey'] ?? '').toString();
          if (key.isNotEmpty) {
            if (type == 'social.follow') {
              RnsService.instance.followPubkey(key);
            } else {
              RnsService.instance.unfollowPubkey(key);
            }
          }
        } else if (type == 'social.identity') {
          // The APRS wapp tells the host a callsign's NOSTR pubkey (learned from
          // its key beacon), so the Activity feed + profile can show the npub.
          final call = (data['callsign'] ?? '').toString();
          final key = (data['pubkey'] ?? '').toString();
          if (call.isNotEmpty && key.isNotEmpty) {
            RnsService.instance.recordCallsignPubkey(call, key);
          }
        } else if (type == 'social.followstate' ||
            type == 'social.blockstate') {
          // The wapp tells the host whether we follow / have blocked a
          // callsign: the list is the WAPP's (following is local, XPRS.md
          // 16.2) and the host keeps a copy to render the Following tab and
          // the right buttons. Social re-announces the whole list on `ready`,
          // because this copy is memory only.
          final call = (data['callsign'] ?? '').toString().trim().toUpperCase();
          final on = data['on'] == true;
          if (call.isNotEmpty) {
            final set = type == 'social.followstate'
                ? _followedCalls
                : _blockedCalls;
            final changed = on ? set.add(call) : set.remove(call);
            // Let the RNS service keep (re)fetching followed profiles in the
            // background, retrying ones that failed earlier.
            if (type == 'social.followstate') {
              RnsService.instance.setFollowedCallsigns(_followedCalls);
            }
            // And repaint: the feed takes this set as a PARAMETER, so a tab
            // already on screen keeps filtering by the old one until something
            // rebuilds it. Nothing did, which is why a restart's re-announce
            // arrived and changed nothing anybody could see.
            if (changed && mounted) setState(() {});
          }
        } else if (type == 'ui.activity.react') {
          // A like vote on an Activity post (by mid). Tally it in the archive.
          final mid = (data['mid'] ?? '').toString();
          final from = (data['from'] ?? '').toString();
          if (mid.isNotEmpty && from.isNotEmpty) {
            _activityArchive?.setReaction(
              mid,
              from,
              data['like'] == true,
              data['mine'] == true,
            );
          }
        } else if (type == 'ui.activity.stats') {
          // A wapp reports absolute like/reply counts for a post (mid) it tracks
          // itself. Generic — the host just stores + renders them.
          final mid = (data['mid'] ?? '').toString();
          if (mid.isNotEmpty) {
            _wappPostStats[mid] = (
              likes: (data['likes'] as num?)?.toInt() ?? 0,
              replies: (data['replies'] as num?)?.toInt() ?? 0,
              mine: data['mine'] == true,
            );
            if (_wappPostStats.length > 1000) {
              _wappPostStats.remove(_wappPostStats.keys.first);
            }
            _activityRev.value++; // refresh an open thread's like/reply counts
            changed = true;
          }
        } else if (type == 'ui.profile.set') {
          // A wapp resolves one of its post authors (by the post's `from`) to a
          // display name + avatar + bio. Generic — the host just stores it.
          final key = (data['key'] ?? '').toString();
          if (key.isNotEmpty) {
            // MERGE into any existing entry so a later sparse push (e.g. just an
            // npub) never clobbers an already-resolved name/avatar.
            final merged = Map<String, String>.from(
              _wappProfiles[key] ?? const {},
            );
            for (final f in const [
              'name',
              'pic',
              'about',
              'nip05',
              'npub',
              'website',
              'lud16',
              'banner',
            ]) {
              final v = (data[f] ?? '').toString();
              if (v.isNotEmpty) merged[f] = v;
            }
            _wappProfiles[key] = merged;
            if (_wappProfiles.length > 4000) {
              _wappProfiles.remove(_wappProfiles.keys.first);
            }
            _saveWappProfilesCacheSoon(); // keep it resolved across views/restarts
            _activityRev.value++; // refresh open thread's author names/avatars
            changed = true;
          }
        } else if (type == 'ui.activity.filter') {
          // The wapp pushes the set of callsigns to hide from Activity (blocked
          // + muted). Existing + future posts from them are filtered out.
          final calls = (data['calls'] as List?) ?? const [];
          _activityHidden = {for (final c in calls) c.toString().toUpperCase()};
          changed = true;
        } else if (type == 'social.note') {
          // A wapp (APRS) tells the host to store one of OUR posts (a group
          // bulletin or Activity message) as a signed NOSTR note, so peers can
          // request our posts later. Generic on the host side.
          final text = (data['text'] ?? '').toString();
          final topic = (data['topic'] ?? '').toString();
          final parent = (data['parent'] ?? '').toString();
          if (text.isNotEmpty) {
            unawaited(() async {
              // Embed a tiny preview thumbnail so peers can show a picture for
              // this post without downloading the full media first.
              await publishWappNote(
                text,
                topic: topic,
                parent: parent,
                withThumbnail: true,
              );
            }());
          }
        } else if (type == 'ui.snack') {
          // A short answer to what the person just did, on this page and only
          // here: "Saved", "Zoom in first", "Asking X3RLY7". Not a
          // notification: the bell is for what happens while nobody looks,
          // and a page's own feedback sent there was never seen. A headless
          // engine has no page, so it never gets one.
          final text = (data['text'] ?? '').toString();
          final level = (data['level'] ?? 'info').toString();
          if (text.isNotEmpty && mounted) {
            final cs = Theme.of(context).colorScheme;
            ScaffoldMessenger.maybeOf(context)
              ?..hideCurrentSnackBar()
              ..showSnackBar(SnackBar(
                content: Text(text,
                    style: level == 'warning'
                        ? TextStyle(color: cs.onErrorContainer)
                        : null),
                behavior: SnackBarBehavior.floating,
                duration: Duration(seconds: level == 'warning' ? 5 : 3),
                backgroundColor:
                    level == 'warning' ? cs.errorContainer : null,
              ));
          }
        } else if (type == 'ui.toast') {
          // Legacy message shape — route through the unified service
          // so old wapps inherit system-tray delivery + history.
          NotificationService.instance.show(
            XprsNotification(
              level: NotificationLevel.info,
              title: _wappName,
              body: data['message'] as String? ?? '',
              source: 'wapp:$_wappName',
            ),
          );
        } else if (type == 'notify.resolve') {
          // What a notification of this wapp's said is no longer true (the
          // door was answered, the offer withdrawn): it is read, everywhere.
          // Its own notifications only, by the tag it raised them under.
          NotificationService.instance.markSeenById(
              data['tag']?.toString() ?? '',
              source: 'wapp:$_wappName');
        } else if (type == 'notify') {
          // New unified notification protocol.
          // A notification whose tap target the user cannot open is a dead
          // end: dropped before it reaches the bell, the Android shade or the
          // tile badge (see ConversationStore.mayNotifyFor).
          final convoId = data['convo']?.toString();
          if (convoId != null &&
              convoId.isNotEmpty &&
              _convStores.values.any((s) => !s.mayNotifyFor(convoId,
                  personal: data['personal'] == true))) {
            continue;
          }
          // A message for the thread already on screen is not raised: that is
          // NotificationService's rule now (show -> _onScreenNow), the same
          // for every engine and every wapp, fed by _reportOnScreen.
          final levelStr = (data['level'] as String? ?? 'info').toLowerCase();
          final level = switch (levelStr) {
            'success' => NotificationLevel.success,
            'warning' || 'warn' => NotificationLevel.warning,
            'error' || 'err' => NotificationLevel.error,
            _ => NotificationLevel.info,
          };
          // Unsaid means both, as BackgroundWappManager raises it: the page
          // engine outlives the window going to the background, and whichever
          // engine raises a tag first owns it, so an in-app-only default here
          // kept a message out of the shade. The tray backend stays quiet
          // while the app is in front.
          final scopeStr = (data['scope'] as String? ?? 'both').toLowerCase();
          final scope = switch (scopeStr) {
            'system' => NotificationScope.system,
            'app' => NotificationScope.app,
            _ => NotificationScope.both,
          };
          NotificationService.instance.show(
            XprsNotification(
              level: level,
              title: data['title'] as String? ?? _wappName,
              body: data['body'] as String?,
              source: 'wapp:$_wappName',
              tag: data['tag'] as String?,
              scope: scope,
              convo: data['convo'] as String?,
              view: data['view'] as String?,
              from: data['from'] as String?,
            ),
          );
        } else if (type == 'unread') {
          final count = (data['count'] as num?)?.toInt();
          if (count != null) {
            WappUnreadService.instance.setCount(
              _wappName,
              count,
              intent: data['intent']?.toString(),
            );
          }
        } else if (type.startsWith('hero.')) {
          // A card on the launcher's hero carousel. Handled identically here and
          // in BackgroundWappManager, because a wapp that publishes one is
          // usually headless when it does (a blog fetching in the background is
          // the motivating case).
          HeroInbox.instance.handleMessage(_wappName, data);
        } else if (type == 'wapp.fetch_index') {
          unawaited(_handleFetchIndex(data));
        } else if (type == 'wapp.install') {
          unawaited(_handleWappInstall(data));
        } else if (type == 'wapp.remove') {
          unawaited(_handleWappRemove(data));
        } else if (type == 'system.tasks.list') {
          _refreshTaskSnapshot();
          changed = true;
        } else if (type == 'system.tasks.pause') {
          TaskMonitorService.instance.pause(data['id'] as String? ?? '');
          _refreshTaskSnapshot();
          changed = true;
        } else if (type == 'system.tasks.resume') {
          TaskMonitorService.instance.resume(data['id'] as String? ?? '');
          _refreshTaskSnapshot();
          changed = true;
        } else if (type == 'system.tasks.pause_all') {
          TaskMonitorService.instance.pauseAllNonCritical();
          _refreshTaskSnapshot();
          changed = true;
        } else if (type == 'system.tasks.resume_all') {
          TaskMonitorService.instance.resumeAll();
          _refreshTaskSnapshot();
          changed = true;
        } else if (type == 'system.tasks.governor') {
          // Let the tasks wapp tune the CPU governor at runtime. Any
          // omitted field leaves that setting unchanged.
          TaskMonitorService.instance.configureGovernor(
            enabled: data['enabled'] as bool?,
            threshold: (data['threshold'] as num?)?.toDouble(),
            window: (data['window'] as num?)?.toInt(),
          );
          _refreshTaskSnapshot();
          changed = true;
        } else if (type == 'widget.request') {
          // Caller wapp is requesting a widget. Delegate to the
          // host-side broker which spins up a headless provider
          // engine and delivers the response back to this engine's
          // inbox on the next tick.
          unawaited(
            FunctionalityBroker.instance.handleRequest(
              callerEngineId: _engine.engineId,
              callerWapp: _wappName,
              functionalityId: data['widget'] as String? ?? '',
              reqId: data['req_id'] as String? ?? '',
              args: (data['args'] as Map<String, dynamic>?) ?? const {},
            ),
          );
        } else if (type == 'compile') {
          unawaited(_handleCompile(data));
        } else if (type == 'install') {
          unawaited(_handleInstall(data));
        } else if (type == 'file.pick') {
          // A wapp wants the user to pick a file (e.g. movies'
          // pick_video / pick_subtitle). Show the native picker and
          // deliver the result back as a file.open message.
          unawaited(_handleFilePick(data));
        } else if (type == 'media.session') {
          _handleMediaSession(data);
        } else if (type == 'ui.pick.picture') {
          // A wapp wants a picture for something it names (a group's face):
          // the picker, the thumbnail, and the token back as picture_picked.
          unawaited(_handlePicturePick(data));
        } else if (type == 'fs.pick') {
          // A wapp wants the user to browse and pick a file OR folder (Files
          // wapp "Add / Share"). Show the file/folder navigator; deliver the
          // result back as fs.picked {path, dir}.
          unawaited(_handleFsPick(data));
        } else if (type == 'station.share') {
          // Share a folder (or one file) from this phone as its own station:
          // the person picks, the core files it in the room of that kind.
          unawaited(_handleStationShare(data));
        } else if (type == 'wapp.open') {
          // One wapp sends the person to another, on one of its views:
          // Devices opens Check-in on the station being looked at
          // (`station:<call>`). The same door as a notification tap, so the
          // opened wapp gets the view as `view.open` like any other.
          final folder = '${data['wapp'] ?? ''}';
          final view = '${data['view'] ?? ''}';
          // A page of the host's is opened the same way (`host:position`,
          // where the place this station shares is set): one door for both.
          if (folder.isNotEmpty && mounted) {
            unawaited(openNotificationTarget(folder,
                view: view.isEmpty ? null : view,
                navigator: Navigator.maybeOf(context)));
          }
        } else if (type == 'station.manage') {
          // The owner changes a room of this phone: who sees it, a person
          // added or removed, or the share ended. The core does it and says
          // so on `core.station`.
          unawaited(stationManage(data));
        } else if (type == 'station.room') {
          // The owner makes or renames a chat room or forum category of this
          // device's station (station_rooms.dart); `core.station` says so.
          unawaited(stationRoomAct(data));
        } else if (type == 'qr.scan') {
          // Open the camera QR scanner and deliver the decoded text back as
          // qr.scanned {text}. Android only — desktop has no easy webcam grab.
          unawaited(_handleQrScan());
        } else if (type == 'video.live') {
          _handleVideoLive();
        } else if (type == 'video.load') {
          _handleVideoLoad(data);
          changed = true;
        } else if (type == 'video.subtitle') {
          _handleVideoSubtitle(data);
        } else if (type == 'video.play' ||
            type == 'video.pause' ||
            type == 'video.stop' ||
            type == 'video.seek' ||
            type == 'video.skip') {
          _handleVideoCommand(type, data);
        }
      } catch (e) {
        // A wapp emitted a message the host couldn't parse — log it (it used to
        // be swallowed silently, which hid a malformed-JSON catalog for ages).
        LogService.instance.add(
          'wapp/$_wappName: dropped unparseable message ($e, ${raw.length}B)',
        );
      }
    }
    if (changed && mounted) {
      _syncAppBadge();
      setState(() {});
      // Terminal-style wapps tail their log — auto-scroll to the
      // newest line. A screen that declares `"tail": false` (a store that
      // opens on its featured banner) keeps its place at the top.
      final tab = _tabController?.index ?? 0;
      final onScreen = tab < _tabScreens.length ? _tabScreens[tab] : null;
      if (onScreen?.getBool('tail') != false) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_scrollController.hasClients) {
            _scrollController.jumpTo(
              _scrollController.position.maxScrollExtent,
            );
          }
        });
      }
    }
  }

  Future<void> _handleFetchIndex(Map<String, dynamic> data) async {
    final source = data['source'] as String? ?? '';
    if (source.isEmpty) return;

    // A signed Reticulum folder source (npub… / hex folder id / rns: scheme):
    // browse the folder over Reticulum and build the catalog from it. Same
    // decentralized, signature-verified delivery as the app updater — the wapp
    // store can be shared peer-to-peer with no central web host.
    if (_isRnsFolderSource(source)) {
      await _fetchIndexFromRns(_rnsFolderAddr(source));
      return;
    }

    // An HTTP catalog (https://xprs.dev/apps by default): the core fetches
    // and caches it, and hands the wapp the six-field index it parses.
    if (WappCatalogService.isHttpSource(source)) {
      await _fetchIndexFromHttp(source);
      return;
    }

    // Resolve the source into (dir, file) and wrap the dir in a transient
    // ProfileStorage. The source may be either a directory (implicit
    // index.json) or an explicit path to a .json file.
    String absPath = source;
    if (!absPath.endsWith('.json')) {
      if (!absPath.endsWith('/')) absPath += '/';
      absPath += 'index.json';
    }
    final sep = platform.pathSeparator;
    final slashIdx = absPath.replaceAll(sep, '/').lastIndexOf('/');
    if (slashIdx <= 0) {
      _outputLines.add(_OutputLine('Invalid index path: $absPath', 'err'));
      if (mounted) setState(() {});
      return;
    }
    final dir = absPath.substring(0, slashIdx);
    final file = absPath.substring(slashIdx + 1);
    final dirStorage = wappPackageStorage(dir);

    final content = await dirStorage.readString(file);
    if (content == null) {
      _outputLines.add(_OutputLine('Index not found: $absPath', 'err'));
      if (mounted) setState(() {});
      return;
    }

    try {
      final contents = jsonDecode(content);
      // Enrich every catalog entry with the real publisher_npub
      // from the matching wapp's signature.json. The sibling
      // `wapps/<name>/` layout is the canonical location —
      // that's where the launcher scans built-ins and writes their
      // signatures. We also fall back to `<dir>/<name>/` in case a
      // binaries-style layout placed signature.json alongside the
      // .wapp file. If neither has a signature the entry stays
      // unsigned (empty publisher_npub) and the store card shows
      // the "unknown publisher" state.
      final enriched = _enrichCatalogWithSignatures(contents, dir);
      final msg = jsonEncode({'type': 'wapp.index', 'data': enriched});
      _engine.sendMessage(msg);
      _engine.handleEvent();
      _drainOutbox();
      if (mounted) setState(() {});
    } catch (e) {
      _outputLines.add(_OutputLine('Failed to read index: $e', 'err'));
      if (mounted) setState(() {});
    }
  }

  /// True when a wapp-store source points at a signed Reticulum folder rather
  /// than an HTTP catalog or a local path: an `npub1…` address, a 64-hex folder
  /// id, or an explicit `rns:` / `reticulum:` scheme.
  static bool _isRnsFolderSource(String s) {
    final t = s.trim();
    final lower = t.toLowerCase();
    if (lower.startsWith('rns:') || lower.startsWith('reticulum:')) return true;
    if (lower.startsWith('npub1')) return true;
    return RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(t);
  }

  /// Strip any `rns:` / `reticulum:` (optionally `//`) scheme, leaving the bare
  /// folder address (npub or hex) that RnsService.folder* accepts.
  static String _rnsFolderAddr(String s) {
    var t = s.trim();
    final lower = t.toLowerCase();
    if (lower.startsWith('reticulum://')) {
      t = t.substring(12);
    } else if (lower.startsWith('reticulum:')) {
      t = t.substring(10);
    } else if (lower.startsWith('rns://')) {
      t = t.substring(6);
    } else if (lower.startsWith('rns:')) {
      t = t.substring(4);
    }
    return t.trim();
  }

  /// The publisher npub of a browsed folder: the folder's owner key (folderId
  /// is the owner's secp256k1 public key) encoded as an npub, so the store card
  /// shows the verified publisher. Falls back to [addr] when it's already an
  /// npub and the state carries no folderId.
  static String _rnsOwnerNpub(Map<String, dynamic> state, String addr) {
    final fid = (state['folderId'] as String? ?? '').trim();
    if (RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(fid)) {
      try {
        return NostrCrypto.encodeNpub(fid.toLowerCase());
      } catch (_) {}
    }
    return addr.toLowerCase().startsWith('npub1') ? addr.trim() : '';
  }

  /// Build the store catalog from a signed Reticulum folder and hand it to the
  /// store wapp as a `wapp.index` message — the Reticulum equivalent of
  /// fetching `index.json` over HTTP. The folder is expected to hold the .wapp
  /// binaries plus (ideally) an `index.json` catalog with the same shape as the
  /// HTTP store; when present we reuse it verbatim and only rewrite each entry's
  /// `file` to the content sha (the fetch handle) so install can pull it by
  /// hash. With no index.json we synthesise a catalog from the `<id>-<ver>.wapp`
  /// filenames. Every entry is stamped with the folder owner's npub.
  Future<void> _fetchIndexFromRns(String addr) async {
    try {
      // Fast path: the local/cached folder reduction — instant when we own the
      // folder or already mirrored/cached it (e.g. the host's own catalog). Only
      // fall back to a (slow) network browse when we have nothing cached yet, so
      // the store never blocks on DHT round-trips for a folder it already holds.
      var state = RnsService.instance.folderBrowse(addr);
      var files = (state['files'] as List?) ?? const [];
      if (files.isEmpty) {
        state = await RnsService.instance.folderBrowseAsync(addr);
        files = (state['files'] as List?) ?? const [];
      }
      final ownerNpub = _rnsOwnerNpub(state, addr);

      // Index the folder by leaf filename -> {sha, size}.
      final byBasename = <String, Map<String, dynamic>>{};
      String? indexSha;
      for (final f in files) {
        if (f is! Map) continue;
        final name = (f['name'] ?? '').toString();
        final sha = (f['x'] ?? '').toString();
        if (name.isEmpty || sha.isEmpty) continue;
        final base = name.split('/').last;
        byBasename[base] = {'sha': sha, 'size': f['size']};
        if (base == 'index.json') indexSha = sha;
      }

      List<dynamic> catalog;
      if (indexSha != null) {
        final bytes = await RnsService.instance.folderFetchBytes(
          addr,
          indexSha,
        );
        if (bytes == null) {
          _outputLines.add(
            _OutputLine(
              'Could not fetch index.json from the Reticulum folder '
                  '(no provider online yet)',
              'err',
            ),
          );
          if (mounted) setState(() {});
          return;
        }
        final decoded = jsonDecode(utf8.decode(bytes));
        if (decoded is List) {
          catalog = decoded;
        } else if (decoded is Map && decoded['wapps'] is List) {
          catalog = decoded['wapps'] as List;
        } else {
          catalog = const [];
        }
      } else {
        // Synthesise from `<id>-<version>.wapp` filenames.
        catalog = [];
        final re = RegExp(
          r'^(.+)-(\d+\.\d+(?:\.\d+)?(?:-[0-9A-Za-z.]+)?)\.wapp$',
        );
        for (final base in byBasename.keys) {
          if (!base.endsWith('.wapp')) continue;
          final m = re.firstMatch(base);
          final id = m != null
              ? m.group(1)!
              : base.substring(0, base.length - 5);
          final ver = m != null ? m.group(2)! : '1.0.0';
          catalog.add(<String, dynamic>{
            'name': id,
            'version': ver,
            'file': base,
            'description': id,
          });
        }
      }

      // Rewrite each entry's `file` to the content sha so do_install can fetch
      // by hash, and stamp the verified publisher.
      _catalogIcons.clear();
      _catalogMeta.clear();
      _catalogSourceAddr = addr;
      final enriched = <dynamic>[];
      for (final raw in catalog) {
        if (raw is! Map) {
          enriched.add(raw);
          continue;
        }
        final entry = Map<String, dynamic>.from(raw.cast<String, dynamic>());
        // Keep `file` as the leaf FILENAME (e.g. "aprs-0.2.60.wapp") — the store
        // derives the wapp slug/name from it, and _installWappFromRns resolves
        // the filename back to its content sha at install time. (Rewriting it to
        // the sha here made every card's name show the hash.) Just fill size.
        final fileField = (entry['file'] ?? '').toString();
        final leaf = fileField.split('/').last;
        final hit = byBasename[leaf];
        if (hit != null && entry['size'] == null && hit['size'] != null) {
          entry['size'] = hit['size'];
        }
        if (ownerNpub.isNotEmpty) entry['publisher_npub'] = ownerNpub;
        // Lift the inline SVG icon into the host-side map (keyed by the leaf
        // filename, which is the card id the store echoes back) and strip it
        // from the entry so the wasm payload stays small.
        final iconStr = (entry['icon'] ?? '').toString();
        if (iconStr.isNotEmpty && leaf.isNotEmpty) {
          try {
            _catalogIcons[leaf] = Uint8List.fromList(utf8.encode(iconStr));
          } catch (_) {}
          entry.remove('icon');
        }
        // Record version + leaf by slug so the host can decide install/update
        // state and drive "Update all".
        if (leaf.isNotEmpty) {
          _catalogMeta[_wappSlug(leaf)] = {
            'version': (entry['version'] ?? '').toString(),
            'file': leaf,
          };
        }
        enriched.add(entry);
      }

      await _refreshInstalledVersions();
      _engine.sendMessage(jsonEncode({'type': 'wapp.index', 'data': enriched}));
      // Pump until the wapp has consumed every queued message — it handles one
      // per call, so a single handleEvent() could process a stale message ahead
      // of ours and leave wapp.index unprocessed.
      var guard = 0;
      while (_engine.inboxLength > 0 && guard++ < 64) {
        _engine.handleEvent();
      }
      _drainOutbox();
      if (mounted) setState(() {});
    } catch (e) {
      _outputLines.add(
        _OutputLine('Failed to read Reticulum folder: $e', 'err'),
      );
      if (mounted) setState(() {});
    }
  }

  /// Walk [catalog] (the parsed index.json) and fill in each entry's
  /// `publisher_npub` from the actual wapp's `signature.json` sidecar.
  /// The canonical source tree for built-ins is `wapps/<name>/`;
  /// [indexDir] is the directory of the index.json (e.g. `apps/binaries/`)
  /// and we look up the signing side at `../archive/<name>/` relative
  /// to it. The fallback path checks `<indexDir>/<name>/` in case the
  /// consumer put signatures next to the binaries.
  dynamic _enrichCatalogWithSignatures(dynamic catalog, String indexDir) {
    if (catalog is! List) return catalog;
    // Compute the two candidate lookup roots once.
    final normalized = indexDir.replaceAll(platform.pathSeparator, '/');
    final parent = normalized.contains('/')
        ? normalized.substring(0, normalized.lastIndexOf('/'))
        : normalized;
    // Built-in wapps live directly under the apps/ root (the parent of
    // apps/binaries/), not under an apps/archive/ subtree — that path
    // went away with the archive->flat move.
    final archiveRoot = parent;
    final result = <dynamic>[];
    for (final rawEntry in catalog) {
      if (rawEntry is! Map<String, dynamic>) {
        result.add(rawEntry);
        continue;
      }
      final entry = Map<String, dynamic>.of(rawEntry);
      final fileField = entry['file'] as String? ?? '';
      // Derive folder name from the "file" path, e.g.
      // "maps/maps-1.0.0.wapp" → "maps".
      final slashIdx = fileField.indexOf('/');
      if (slashIdx > 0) {
        final name = fileField.substring(0, slashIdx);
        final candidates = <String>['$archiveRoot/$name', '$indexDir/$name'];
        for (final candidate in candidates) {
          final pkg = wappPackageStorage(candidate);
          if (pkg.existsSync('signature.json')) {
            final npub = WappSigningService.instance.readPublisherNpubSync(pkg);
            if (npub.isNotEmpty) {
              entry['publisher_npub'] = npub;
              break;
            }
          }
        }
      }
      result.add(entry);
    }
    return result;
  }

  /// Build the store catalog from an HTTP source through WappCatalogService
  /// (fetched once an hour, kept across runs, the old copy surviving a failed
  /// fetch) and hand it to the store wapp as a `wapp.index` message. The
  /// package URL, size and sha256 of every app stay host-side in
  /// [_catalogMeta] so install downloads exactly what the catalog promised;
  /// the icons are fetched once per version and shown before install.
  Future<void> _fetchIndexFromHttp(String source) async {
    final svc = WappCatalogService.instance;
    final doc = await svc.fetch(source);
    if (doc == null) {
      final why = svc.lastError.isEmpty ? 'unreachable' : svc.lastError;
      _outputLines.add(_OutputLine('Catalog $source: $why', 'err'));
      // Tell the wapp the fetch ended so it moves on and shows what it has.
      _engine.sendMessage(jsonEncode({'type': 'wapp.index', 'data': []}));
      _pumpEngine();
      if (mounted) setState(() {});
      return;
    }
    _catalogHttpSource = source;
    final entries = <Map<String, dynamic>>[];
    for (final app in doc.apps) {
      _catalogMeta[app.name] = {
        'version': app.version,
        'file': app.file,
        'url': app.url,
        'sha256': app.sha256,
        'size': '${app.size}',
        'summary': app.summary,
      };
      entries.add(app.toIndexEntry());
    }
    await _refreshInstalledVersions();
    _engine.sendMessage(jsonEncode({'type': 'wapp.index', 'data': entries}));
    _pumpEngine();
    if (mounted) setState(() {});

    // Icons after the list is up: each one is a small GET, cached on disk,
    // and the cards repaint as they arrive.
    for (final app in doc.apps) {
      if (!mounted) return;
      final bytes = await svc.icon(app);
      if (bytes == null || bytes.isEmpty) continue;
      _catalogIcons[app.name] = bytes;
      _catalogIcons[app.file] = bytes;
      if (mounted) setState(() {});
    }
  }

  /// Pump the wasm until it has consumed every queued message: it handles
  /// one per call, so a single handleEvent() could process a stale message
  /// ahead of ours and leave the one we just sent unprocessed.
  void _pumpEngine() {
    var guard = 0;
    while (_engine.inboxLength > 0 && guard++ < 64) {
      _engine.handleEvent();
    }
    _drainOutbox();
  }

  /// The wapp asked to remove an installed wapp (`{"type":"wapp.remove"}`,
  /// from its `remove <name>` command or a card's remove action). The
  /// store cannot remove itself while it runs.
  /// Whether the app ships this wapp (seeding.dart). True until known, so
  /// Uninstall is never offered by mistake.
  bool _bundled = true;

  /// Remove this wapp from the device, after asking. Its saved data stays,
  /// as with the store's own uninstall.
  Future<void> _uninstallThisWapp() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('wapp_host.uninstall.title', {'name': widget.title})),
        content: Text(tr('wapp_host.uninstall.body')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('common.cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              tr('wapp_host.menu.uninstall'),
              style: const TextStyle(color: Color(0xFFda3633)),
            ),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await BackgroundWappManager.instance.stop(_wappName);
    final result = await WappInstallerService.instance.uninstall(_wappName);
    if (!mounted) return;
    if (!result.ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(result.error ?? 'Uninstall failed')),
      );
      return;
    }
    Navigator.of(context).maybePop();
  }

  Future<void> _handleWappRemove(Map<String, dynamic> data) async {
    final name = _wappSlug(data['name'] as String? ?? '');
    if (name.isEmpty || name == _wappName) return;
    // A wapp asking to remove another never removes a system one (the store,
    // the file manager): those are part of the host, whoever asks.
    final target = await _installed.readJson('$name/manifest.json');
    if (target?['kind'] == 'system') return;
    final result = await WappInstallerService.instance.uninstall(name);
    if (!result.ok) {
      _outputLines.add(_OutputLine(result.error ?? 'Uninstall failed', 'err'));
    } else {
      _outputLines.add(_OutputLine('$name uninstalled', 'info'));
    }
    await _refreshInstalledVersions();
    _engine.sendMessage(jsonEncode({'type': 'wapp.removed', 'name': name}));
    _pumpEngine();
    if (mounted) setState(() {});
  }

  /// Install [slug] from the HTTP catalog it was listed in: the package URL,
  /// size and sha256 recorded by [_fetchIndexFromHttp]. Returns false when
  /// the catalog holds no download for it.
  Future<bool> _installFromHttpCatalog(String slug) async {
    final meta = _catalogMeta[slug];
    final url = meta?['url'] ?? '';
    if (url.isEmpty) return false;
    final version = meta?['version'] ?? '';
    final result = await WappInstallerService.instance.installFromUrl(
      wappId: slug,
      url: url,
      sha256: meta?['sha256'],
      size: int.tryParse(meta?['size'] ?? ''),
    );
    if (!result.ok) {
      _outputLines.add(_OutputLine(result.error ?? 'Install failed', 'err'));
      if (mounted) setState(() {});
      return true;
    }
    _engine.sendMessage(jsonEncode({
      'type': 'wapp.installed',
      'name': slug,
      'version': version,
    }));
    _pumpEngine();
    await _refreshInstalledVersions();
    _outputLines.add(_OutputLine('$slug v$version installed', 'info'));
    if (mounted) setState(() {});
    return true;
  }

  Future<void> _handleWappInstall(Map<String, dynamic> data) async {
    final source = data['source'] as String? ?? '';
    final filePath = data['file'] as String? ?? '';
    final name = data['name'] as String? ?? '';
    final version = data['version'] as String? ?? '';
    if (source.isEmpty || filePath.isEmpty || name.isEmpty) return;

    // Signed Reticulum folder source: fetch the .wapp bytes by content sha over
    // Reticulum (the enriched catalog put the sha in `file`), verify-on-fetch,
    // and install. Records an `rns` reload source so Reload re-fetches P2P.
    if (_isRnsFolderSource(source)) {
      await _installWappFromRns(
        _rnsFolderAddr(source),
        filePath,
        name,
        version,
      );
      return;
    }

    // An HTTP catalog: the download the catalog named, checked against the
    // size and sha256 it published.
    if (WappCatalogService.isHttpSource(source) &&
        await _installFromHttpCatalog(_wappSlug(name))) {
      return;
    }

    // Resolve the source dir (may be a .json path or a plain directory).
    var baseDir = source;
    if (baseDir.endsWith('.json')) {
      final slashIdx = baseDir
          .replaceAll(platform.pathSeparator, '/')
          .lastIndexOf('/');
      if (slashIdx <= 0) return;
      baseDir = baseDir.substring(0, slashIdx);
    }

    final lowered = baseDir.toLowerCase();
    final isRemote =
        lowered.startsWith('http://') || lowered.startsWith('https://');

    try {
      // Hand the .wapp (ZIP) bytes to the installer service, which
      // extracts, validates app.wasm, records source.json for Reload,
      // signs, and fires WappLoadedEvent so the launcher rescans.
      // Centralising here keeps the store install and the dependency
      // "Install…" flow on the exact same code path.
      final InstallResult result;
      if (isRemote) {
        // A remote index the catalog service did not resolve (an older
        // store layout): the source is used verbatim, dir + file is the
        // byte URL. installFromUrl records a WappSource.url so Reload
        // re-fetches.
        final base = baseDir.endsWith('/')
            ? baseDir.substring(0, baseDir.length - 1)
            : baseDir;
        result = await WappInstallerService.instance.installFromUrl(
          wappId: _wappSlug(name),
          url: '$base/$filePath',
        );
      } else {
        final srcStorage = wappPackageStorage(baseDir);
        if (!await srcStorage.exists(filePath)) {
          _outputLines.add(
            _OutputLine('File not found: $baseDir/$filePath', 'err'),
          );
          if (mounted) setState(() {});
          return;
        }
        final archiveBytes = await srcStorage.readBytes(filePath);
        if (archiveBytes == null || archiveBytes.isEmpty) {
          _outputLines.add(
            _OutputLine('Empty or missing .wapp: $filePath', 'err'),
          );
          if (mounted) setState(() {});
          return;
        }
        result = await WappInstallerService.instance.installFromBytes(
          wappId: _wappSlug(name),
          zipBytes: Uint8List.fromList(archiveBytes),
          source: WappSource.file('$baseDir/$filePath'),
        );
      }
      if (!result.ok) {
        _outputLines.add(_OutputLine(result.error ?? 'Install failed', 'err'));
        if (mounted) setState(() {});
        return;
      }

      // Confirm installation to the module so it updates its KV.
      final confirmMsg = jsonEncode({
        'type': 'wapp.installed',
        'name': name,
        'version': version,
      });
      _engine.sendMessage(confirmMsg);
      _engine.handleEvent();
      _drainOutbox();
      await _refreshInstalledVersions();

      _outputLines.add(_OutputLine('$name v$version installed', 'info'));
      if (mounted) setState(() {});
    } catch (e) {
      _outputLines.add(_OutputLine('Install failed: $e', 'err'));
      if (mounted) setState(() {});
    }
  }

  /// Install a wapp from a signed Reticulum folder. [fileRef] is the content
  /// sha (set by the enriched catalog); if it isn't a bare sha we resolve it by
  /// leaf filename against a fresh browse. The bytes are fetched + content-
  /// verified by RnsService.folderFetchBytes; the device then re-seeds the
  /// .wapp so the store works peer-to-peer.
  Future<void> _installWappFromRns(
    String addr,
    String fileRef,
    String name,
    String version,
  ) async {
    try {
      var sha = fileRef.trim();
      if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sha)) {
        // Resolve a filename back to its sha via a fresh browse.
        final state = await RnsService.instance.folderBrowseAsync(addr);
        final base = sha.split('/').last;
        sha = '';
        for (final f in (state['files'] as List?) ?? const []) {
          if (f is! Map) continue;
          if ((f['name'] ?? '').toString().split('/').last == base) {
            sha = (f['x'] ?? '').toString();
            break;
          }
        }
      }
      if (sha.isEmpty) {
        _outputLines.add(_OutputLine('Not found in folder: $fileRef', 'err'));
        if (mounted) setState(() {});
        return;
      }
      final bytes = await RnsService.instance.folderFetchBytes(
        addr,
        sha,
        ext: '.wapp',
      );
      if (bytes == null) {
        _outputLines.add(
          _OutputLine(
            'Could not fetch $name over Reticulum (no provider online yet)',
            'err',
          ),
        );
        if (mounted) setState(() {});
        return;
      }
      final result = await WappInstallerService.instance.installFromBytes(
        // Install under the stable slug so it overwrites the bundled wapp
        // (a real update) instead of creating a versioned junk directory.
        wappId: _wappSlug(name),
        zipBytes: bytes,
        source: WappSource.rns(addr, sha),
      );
      if (!result.ok) {
        _outputLines.add(_OutputLine(result.error ?? 'Install failed', 'err'));
        if (mounted) setState(() {});
        return;
      }
      _engine.sendMessage(
        jsonEncode({
          'type': 'wapp.installed',
          'name': name,
          'version': version,
        }),
      );
      _engine.handleEvent();
      _drainOutbox();
      await _refreshInstalledVersions();
      _outputLines.add(_OutputLine('$name v$version installed', 'info'));
      if (mounted) setState(() {});
    } catch (e) {
      _outputLines.add(_OutputLine('Install failed: $e', 'err'));
      if (mounted) setState(() {});
    }
  }

  Future<void> _uninstallWapp(String name) async {
    // Delete via the service so WappUnloadedEvent fires and the
    // launcher drops the tile on its next rescan.
    await WappInstallerService.instance.uninstall(name);
    _sendCommand('remove $name');
    _engine.handleEvent();
    _drainOutbox();
    if (mounted) setState(() {});
  }

  // ── Media session (Player music/radio: background + lock-screen) ─────
  /// The wapp reported its playback state. Forward it to the native
  /// MediaSession (lock-screen / notification controls) and track whether
  /// audio is active so we keep this page's engine alive in the background.
  void _handleMediaSession(Map<String, dynamic> data) {
    final state = (data['state'] as String? ?? 'stopped');
    final active = state == 'playing' || state == 'paused';
    _mediaActive = active;
    if (active) {
      // Make sure the OS routes transport buttons back to this page.
      AndroidForegroundService.instance.onMediaAction = _onMediaAction;
      unawaited(
        AndroidForegroundService.instance.mediaUpdate({
          'state': state,
          'title': data['title']?.toString() ?? '',
          'artist': data['artist']?.toString() ?? '',
          'durationMs': (data['durationMs'] as num?)?.toInt() ?? 0,
          'positionMs': (data['positionMs'] as num?)?.toInt() ?? 0,
          'canNext': data['canNext'] == true,
          'canPrev': data['canPrev'] == true,
        }),
      );
    } else {
      unawaited(AndroidForegroundService.instance.mediaStop());
    }
  }

  /// A lock-screen / notification transport button was pressed. Forward it to
  /// the wapp as the matching command (the Player handles these already).
  void _onMediaAction(String action) {
    final cmd = switch (action) {
      'play' || 'pause' => 'playpause',
      'next' => 'next',
      'previous' || 'prev' => 'prev',
      'stop' => 'playpause',
      _ => '',
    };
    if (cmd.isEmpty) return;
    _sendCommand(cmd);
    _engine.handleEvent();
    _drainOutbox();
  }

  /// One engine tick driven by the native heartbeat while this page is the
  /// background media owner (keeps decoding + feeding the speaker, screen off).
  void _bgTick() {
    try {
      _engine.tick();
      _drainOutbox();
    } catch (_) {}
  }

  // ── Video bridge (movies wapp `$type:"video"` group) ────────────────

  /// Lazily create a [MediaSession] from the active media.video backend
  /// the first time the wapp asks to load a video. No-op (stays null)
  /// when the mediapack capability isn't installed/supported.
  void _ensureVideoStack() {
    if (_mediaSession != null) return;
    final session = MediaCapabilities.newSession();
    if (session == null) return;
    _mediaSession = session;
    // Wire THIS wapp's wasm decoder to the render session. The frame-sink
    // imports forward decoded RGBA/PCM from _engine to the session; both
    // live in this State, so routing is 1:1 (no global session registry).
    if (session is WasmVideoSession) {
      _engine.onVideoConfig = session.configure;
      _engine.onVideoFrame = session.pushFrame;
      _engine.onVideoEnd = session.markEnded;
      // Audio stays on _audioOut (wired at load); the session uses it as the
      // A/V master clock so video tracks its real playback position.
      session.masterClock = () =>
          _audioOut?.active == true ? _audioOut!.playedPosition : null;
    }
  }

  /// {type:"video.live"} — a wapp that decodes its OWN frames asks for a
  /// surface to put them on.
  ///
  /// `video.load` opens a file through the platform's media engine; a live
  /// stream has no file and no seekable duration. The Things wapp pulls a
  /// doorbell's H.264 off a socket and decodes it in wasm, and all it needs
  /// from the host is somewhere for the pixels to land — which is the same
  /// session the player uses, minus the open().
  void _handleVideoLive() {
    _ensureVideoStack();
    final session = _mediaSession;
    if (session == null) return;
    // A file player starts its clock when somebody presses play. A live
    // stream has nobody to press it, and a stopped clock shows the first
    // frame and then nothing -- which is exactly what a doorbell looked like
    // before this line: one picture of the doorstep, frozen, while the
    // frames kept arriving behind it.
    session.play();
    if (mounted) setState(() {});
  }

  /// {type:"video.load","path":"…","autoplay":true} — open a local file.
  void _handleVideoLoad(Map<String, dynamic> data) {
    final path = (data['path'] as String? ?? '').trim();
    if (path.isEmpty) return;
    _ensureVideoStack();
    final session = _mediaSession;
    if (session == null) return; // capability unavailable
    final autoplay = data['autoplay'] != false;
    // Re-loading the file that's already open just resumes it instead
    // of restarting from scratch.
    if (path == _videoCurrentPath) {
      if (autoplay) session.play();
      return;
    }
    _videoCurrentPath = path;
    session.open(path, autoplay: autoplay);
    if (mounted) setState(() {});
  }

  /// {type:"video.subtitle","path":"…"} — attach an external subtitle.
  void _handleVideoSubtitle(Map<String, dynamic> data) {
    final path = (data['path'] as String? ?? '').trim();
    if (path.isEmpty) return;
    _mediaSession?.setSubtitle(path);
  }

  /// Transport controls: play / pause / stop / seek / skip.
  void _handleVideoCommand(String type, Map<String, dynamic> data) {
    final session = _mediaSession;
    if (session == null) return;
    switch (type) {
      case 'video.play':
        session.play();
        break;
      case 'video.pause':
        session.pause();
        break;
      case 'video.stop':
        session.stop();
        _videoCurrentPath = null;
        if (mounted) setState(() {});
        break;
      case 'video.seek':
        final ms = (data['ms'] as num?)?.toInt();
        if (ms != null) session.seek(Duration(milliseconds: ms));
        break;
      case 'video.skip':
        final deltaMs = (data['ms'] as num?)?.toInt() ?? 0;
        session.skip(Duration(milliseconds: deltaMs));
        break;
    }
  }

  /// {type:"file.pick","extensions":[…],"title":"…","mode":"view"} —
  /// show the native picker and return a file.open to the module.
  Future<void> _handleFilePick(Map<String, dynamic> data) async {
    final extensions = (data['extensions'] as List?)
        ?.map((e) => e.toString().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toList();
    final title = (data['title'] as String?) ?? tr('wapp_host.file.pick');
    final mode = (data['mode'] as String?) ?? 'view';
    try {
      final typeGroup = XTypeGroup(
        label: title,
        extensions: (extensions != null && extensions.isNotEmpty)
            ? extensions
            : null,
      );
      final XFile? file = await openFile(acceptedTypeGroups: [typeGroup]);
      if (file == null) return;
      final path = file.path;
      final dot = path.lastIndexOf('.');
      final ext = dot >= 0 ? path.substring(dot + 1).toLowerCase() : '';
      _engine.sendMessage(
        jsonEncode({
          'type': 'file.open',
          'path': path,
          'name': file.name,
          'extension': ext,
          'mode': mode,
          'size': -1,
        }),
      );
      _engine.handleEvent();
      _drainOutbox();
    } catch (_) {}
  }

  /// Attach files to the chat composer: pick one or several (native dialog),
  /// keep each in the shared media archive as it is, byte for byte, advertise
  /// it on Reticulum so receivers can fetch it, and return their
  /// `file:<sha>.<ext>` tokens, one space between (ComposeDraft.attach stages
  /// each).
  Future<String?> _attachFileToChat() async {
    try {
      final images = XTypeGroup(
        label: tr('wapp_host.file.images'),
        extensions: ['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'heic'],
      );
      final any = XTypeGroup(label: tr('wapp_host.file.all'));
      final files = await openFiles(acceptedTypeGroups: [images, any]);
      final tokens = <String>[];
      for (final file in files) {
        // Same ceiling as the wapp verb: a conversation carries files a phone
        // can hold once; anything bigger is shared from a folder.
        if (await file.length() > kMediaPutMaxBytes) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                content: Text(tr('wapp_host.file.too_large',
                    {'name': file.name, 'mb': kMediaPutMaxBytes >> 20}))));
          }
          continue;
        }
        final bytes = await file.readAsBytes();
        if (bytes.isEmpty) continue;
        final dot = file.name.lastIndexOf('.');
        final ext =
            dot >= 0 ? file.name.substring(dot + 1).toLowerCase() : 'bin';
        final token = await attachMediaFile(bytes, ext, name: file.name);
        if (token != null && token.isNotEmpty) tokens.add(token);
      }
      return tokens.isEmpty ? null : tokens.join(' ');
    } catch (_) {
      return null;
    }
  }

  /// Pick a picture for something a wapp names (`ui.pick.picture {id}`), and
  /// answer with the command `picture_picked {picture_id, picture_token}`.
  ///
  /// The picture is what every station picture is: a small square JPEG the
  /// core makes on a worker (XprsProfiles.pictureTokenFor, performance.md
  /// 8.17), kept in the media archive so any station that asks is answered.
  /// The original is neither kept nor advertised, unlike an attachment.
  Future<void> _handlePicturePick(Map<String, dynamic> data) async {
    final id = (data['id'] ?? '').toString();
    if (id.isEmpty) return;
    void say(String m) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
      }
    }

    try {
      final images = XTypeGroup(
        label: tr('wapp_host.file.images'),
        extensions: ['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp'],
      );
      final file = await openFile(acceptedTypeGroups: [images]);
      if (file == null) return;
      if (await file.length() > kPreviewSourceMax) {
        say(tr('wapp_host.picture.too_large', {'name': file.name}));
        return;
      }
      // arch-ignore: no-whole-file-read a picked picture is decoded whole to make an 8 KiB thumbnail, refused above kPreviewSourceMax
      final source = await file.readAsBytes();
      final token = await XprsProfiles.instance.pictureTokenFor(source);
      if (token == null) {
        say(tr('wapp_host.picture.unreadable'));
        return;
      }
      _fieldValues['picture_id'] = id;
      _fieldValues['picture_token'] = token;
      _sendCommand('picture_picked');
    } catch (_) {}
  }

  static const Map<String, Set<String>> _shareExts = {
    'gallery': {'jpg', 'jpeg', 'png', 'gif', 'webp', 'mp4', 'webm', 'mov', 'm4v'},
    'music': {'mp3', 'flac', 'ogg', 'oga', 'opus', 'm4a', 'wav', 'aac'},
  };

  /// data: {kind: "gallery"|"music"|"library", private: bool}. The person
  /// picks files of that kind and names the folder they go in. Progress reaches the
  /// wapp as `core.station` (StationShare.state).
  Future<void> _handleStationShare(Map<String, dynamic> data) async {
    final kind = '${data['kind'] ?? ''}';
    if (!StationShare.roomNames.containsKey(kind)) return;
    void say(String key, [Map<String, String>? a]) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(tr(key, a ?? const {}))));
    }
    if (StationShare.instance.busy) return say('wapp_host.share.busy');
    try {
      // The system's own picker: several files at once, and no storage
      // permission to grant (the folder navigator needs all-files access).
      final want = _shareExts[kind];
      final picked = await openFiles(acceptedTypeGroups: [
        if (want != null)
          XTypeGroup(label: tr('wapp_host.share.pick_$kind'), extensions: want.toList()),
      ]);
      if (picked.isEmpty || !mounted) return;
      final paths = <String>[
        for (final f in picked.take(500))
          if (f.path.isNotEmpty &&
              (want == null || want.contains(f.name.split('.').last.toLowerCase())))
            f.path,
      ];
      if (paths.isEmpty) return say('wapp_host.share.none');
      final now = DateTime.now();
      final name = TextEditingController(
          text: '${now.year}-${'${now.month}'.padLeft(2, '0')}-${'${now.day}'.padLeft(2, '0')}');
      final folder = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('wapp_host.share.name')),
          content: TextField(controller: name, autofocus: true, maxLength: 40),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('common.cancel'))),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, name.text.trim()),
                child: Text(tr('common.share'))),
          ],
        ),
      );
      if (folder == null || folder.isEmpty) return;
      say('wapp_host.share.started', {'n': '${paths.length}'});
      final ok = await StationShare.instance.add(
          kind: kind,
          folder: folder,
          paths: paths,
          private: data['private'] == true);
      ownStationChanged();
      // The picker handed over copies in the app's cache: filed now, not kept twice.
      for (final p in paths) {
        if (p.contains('/cache/')) unawaited(fs.file(p).delete().catchError((_) => fs.file(p)));
      }
      say(ok ? 'wapp_host.share.done' : 'wapp_host.share.failed', {
        'n': '${StationShare.instance.done}',
        'f': '${StationShare.instance.failed}',
      });
    } catch (e) {
      LogService.instance.add('wapp/$_wappName: share failed (${e.runtimeType})');
    }
  }

  /// Browse and pick a file OR folder; return it to the wapp as fs.picked.
  /// data: {title, mode: "both"|"file"|"folder", initial}
  Future<void> _handleFsPick(Map<String, dynamic> data) async {
    final mode = (data['mode'] as String?) ?? 'both';
    try {
      final res = await FileFolderPicker.show(
        context,
        title: (data['title'] as String?) ?? 'Add / Share',
        initialDirectory: data['initial'] as String?,
        allowFileSelect: mode != 'folder',
        allowFolderSelect: mode != 'file',
      );
      if (res == null) return;
      final name = res.path.split('/').last;
      _engine.sendMessage(
        jsonEncode({
          'type': 'fs.picked',
          'path': res.path,
          'name': name,
          'dir': res.isDir,
        }),
      );
      _engine.handleEvent();
      _drainOutbox();
    } catch (_) {}
  }

  /// Answer a wapp's `qr.scan` with `qr.scanned {text:"", error:"nocamera"}`.
  ///
  /// Reading a QR code needs a camera decoder, and the only practical one for
  /// Flutter on Android (mobile_scanner) bundles Google's ML Kit — a 4.2 MB
  /// proprietary blob (libbarhopper_v3.so). This app ships no non-free
  /// binaries, so the decoder is gone and every platform now answers the same
  /// way, which is the reply desktop always gave. Wapps already handle it (see
  /// wapps/torrents `qr.scanned`): they fall back to pasting the link.
  ///
  /// GENERATING QR codes is unaffected — that is qr_flutter, pure Dart, and it
  /// is what the other side of this exchange actually needs.
  Future<void> _handleQrScan() async {
    _engine.sendMessage(
      jsonEncode({'type': 'qr.scanned', 'text': '', 'error': 'nocamera'}),
    );
    _engine.handleEvent();
    _drainOutbox();
  }

  /// Render a `$type:"video"` screen: the media_kit surface fills the
  /// body; everything else on the screen (the header-actions menu) is
  /// laid over the top-right so the user can still pick a video.
  Widget _buildVideoScreen(GeoUiBlock screen, GeoUiBlock videoGroup) {
    final overlayChildren = screen.children
        .where((c) => !(c.keyword == 'group' && c.type == 'video'))
        .toList();

    Widget? overlay;
    if (overlayChildren.isNotEmpty) {
      overlay = Container(
        decoration: BoxDecoration(
          color: Colors.black.withAlpha(140),
          borderRadius: BorderRadius.circular(28),
        ),
        child: IconTheme(
          data: const IconThemeData(color: Colors.white),
          child: GeoUiScreenRenderer(
            screen: GeoUiBlock(keyword: 'screen', children: overlayChildren),
            bindings: _WappFieldBindings(
              _engine,
              _fieldValues,
              () => setState(() {}),
              _secretFields,
            ),
            i18n: _i18n,
            onAction: (action) {
              _engine.sendMessage(
                jsonEncode({'type': 'action', 'action': action}),
              );
              _engine.handleEvent();
              _drainOutbox();
            },
          ),
        ),
      );
    }

    Widget body;
    final session = _mediaSession;
    if (session != null) {
      // A video is loaded (or about to be) — paint the backend surface.
      final fit = _videoFitFromName(videoGroup.getString('fit') ?? 'contain');
      // `<group>__caption`, the same convention an image field uses: the wapp
      // writes the time on the picture, because a live view and a frozen one
      // look identical until something on them moves.
      final capRaw = _fieldValues['${videoGroup.name ?? ''}__caption'];
      final caption = capRaw is String ? capRaw : '';
      body = ColoredBox(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            session.buildSurface(fit),
            if (caption.isNotEmpty)
              Align(
                alignment: Alignment.bottomLeft,
                child: Container(
                  margin: const EdgeInsets.all(12),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: const Color(0xCC000000),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    caption,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                  ),
                ),
              ),
          ],
        ),
      );
    } else if (!MediaCapabilities.backendAvailable) {
      body = _videoPlaceholder(
        Icons.videocam_off_outlined,
        tr('wapp_host.video.unsupported'),
        tr('wapp_host.video.unsupported.help'),
      );
    } else if (MediaCapabilities.active == null) {
      body = _videoPlaceholder(
        Icons.extension_outlined,
        tr('wapp_host.video.no_mediapack'),
        tr('wapp_host.video.no_mediapack.help'),
      );
    } else {
      body = _videoPlaceholder(
        Icons.movie_outlined,
        tr('wapp_host.video.none'),
        tr('wapp_host.video.none.help'),
      );
    }

    if (overlay == null) return body;
    return Stack(
      fit: StackFit.expand,
      children: [
        body,
        Positioned(top: 8, right: 8, child: overlay),
      ],
    );
  }

  BoxFit _videoFitFromName(String name) {
    switch (name) {
      case 'cover':
        return BoxFit.cover;
      case 'fill':
        return BoxFit.fill;
      case 'fitWidth':
        return BoxFit.fitWidth;
      case 'fitHeight':
        return BoxFit.fitHeight;
      case 'none':
        return BoxFit.none;
      case 'scaleDown':
        return BoxFit.scaleDown;
      case 'contain':
      default:
        return BoxFit.contain;
    }
  }

  /// Centered icon + title + subtitle placeholder for the video surface
  /// (no media loaded, capability missing, or platform unsupported).
  Widget _videoPlaceholder(IconData icon, String title, String subtitle) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 64),
            const SizedBox(height: 12),
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// `ui.callsign.pick` {field, prefix, length, current}: open the one
  /// callsign picker ([CallsignPickerPage]) and hand the choice back as the
  /// command `<field>_picked` with `<field>_call` among its fields.
  ///
  /// The key comes back too, as `<field>_nsec`, a secret field: it rides
  /// that one command, is never stored with the wapp's settings, and is
  /// dropped right after.
  Future<void> _pickCallsign(Map<String, dynamic> data) async {
    final field = (data['field'] ?? 'callsign').toString();
    var prefix = (data['prefix'] ?? 'X1').toString().toUpperCase();
    // A group's callsign derives from its founding (XPRS.md 10.1), so X5 is
    // not picked.
    if (!RegExp(r'^X[1-4]$').hasMatch(prefix)) prefix = 'X1';
    final want = (data['length'] as num?)?.toInt();
    final length = want != null &&
            want >= kMinCallsignLength &&
            want <= kMaxCallsignLength
        ? want
        : null;
    final picked = await _openCallsignPicker(
      prefix,
      current: (data['current'] ?? '').toString(),
      length: length,
    );
    if (!mounted || picked == null) return;
    final secret = '${field}_nsec';
    _fieldValues['${field}_call'] = picked.callsign;
    if (picked.nsec.isNotEmpty) {
      _secretFields.add(secret);
      _fieldValues[secret] = picked.nsec;
    }
    _sendCommand('${field}_picked');
    _fieldValues.remove(secret);
  }

  /// The callsign picker for a kind. Every kind searches on the picker's
  /// worker isolate (docs/performance.md 8.1).
  Future<PickedCallsign?> _openCallsignPicker(String prefix,
      {String current = '', int? length}) async {
    return Navigator.of(context).push<PickedCallsign>(
      MaterialPageRoute(
        builder: (_) => CallsignPickerPage(
          source: IsolateCallsignSource(prefix),
          currentCallsign: current,
          fixedLength: length,
        ),
      ),
    );
  }

  /// Close an open `ui.screen.open` panel AND tell the wapp it went.
  ///
  /// The arrow on a panel's app bar is the host's, so a wapp used to learn
  /// nothing when a person left one of its screens: whatever that screen had
  /// started went on running behind the list. The Things wapp watching a
  /// doorbell is the case that found it -- a live view kept pulling frames off
  /// the camera, over a socket nobody was looking at, until its own three
  /// minute cap expired. This is not knowledge of any wapp: a screen was
  /// opened by name and is now closed, which is the kind of thing its owner is
  /// entitled to hear.
  void _closePanelScreen() {
    final name = _panelName;
    setState(() {
      _panelScreen = null;
      _panelTitle = null;
      _panelNavTitle = null;
      _panelNavBack = false;
    });
    if (name.isNotEmpty) _sendCommand('screen_closed');
  }

  /// The panel's one arrow (and system back): up a level of the wapp's own
  /// while it says it is inside something, else the panel closes.
  void _panelBack() {
    if (_panelNavBack) {
      _sendCommand('nav_back');
    } else {
      _closePanelScreen();
    }
  }

  /// The person leaves this wapp's page. The wapp is told
  /// `{"type":"host.leave"}` so it ends what lasts one visit (the chat's
  /// late-word marks), and of its answer only its unread count is taken:
  /// nothing is drawn any more. Runs first in dispose, while the engine and
  /// the conversation database are open.
  void _leavePage() {
    // Read is what was SHOWN, nothing more (2026-12-23): a conversation is
    // read when it is opened (clearUnread, and NotificationService.viewing
    // for its notifications), so a room never opened keeps its count and its
    // notification. Until then every conversation was zeroed here, and a
    // message a notification had named lost its mark to a visit elsewhere.
    _geoUnread = 0;
    final folder = BackgroundWappManager.folderName(widget.wappDir);
    _syncAppBadge();
    // What names no conversation and no view is about the wapp itself, and
    // the wapp was on screen.
    NotificationService.instance.markSeen('wapp:$_wappName');
    if (!_engine.isLoaded) return;
    _engine.sendMessage(jsonEncode({'type': 'host.leave'}));
    var pumps = 0;
    do {
      _engine.handleEvent();
    } while (_engine.inboxLength > 0 && ++pumps < 32);
    for (final raw in _engine.drainOutbox()) {
      try {
        final data = jsonDecode(raw);
        if (data is Map && data['type'] == 'unread') {
          final n = (data['count'] as num?)?.toInt();
          if (n != null) {
            WappUnreadService.instance
                .setCount(folder, n, intent: data['intent']?.toString());
          }
        }
      } catch (_) {}
    }
  }

  void _sendCommand(String cmd) {
    // Bundle a scalar projection of the current field values so the
    // wapp's module_handle_event can read (source, wapp_id, ...) from
    // a single message without round-tripping through a separate save
    // step. Non-scalar entries — primarily the List<String> log
    // buffers — are dropped so we don't ship log history with every
    // action click. Wapps that only read data['command'] ignore the
    // extra "fields" key harmlessly.
    final scalarFields = <String, dynamic>{};
    for (final entry in _fieldValues.entries) {
      final v = entry.value;
      if (v is String || v is num || v is bool) {
        scalarFields[entry.key] = v;
      }
    }
    // Persist settings so a background/headless run of this wapp (autostart)
    // uses the user's configuration rather than bare defaults. Never a secret:
    // the wapp gets it in this one message, and that is the only copy.
    PreferencesService.instanceSync?.setWappFields(
      _wappName,
      jsonEncode(wappStorableFields(scalarFields, _secretFields)),
    );
    // User actions only (not per-frame), so this stays cheap — and "did the
    // wapp even get my send?" was unanswerable without it.
    LogService.instance.add('wapp $_wappName: cmd $cmd');
    _engine.sendMessage(jsonEncode({'command': cmd, 'fields': scalarFields}));
    // module_handle_event consumes ONE queued message per call, and other
    // messages (broker events, earlier commands) may sit ahead of this one.
    // A single pump then processed a stale message and left the user's click
    // in the queue — the wapp "ignored" the button. Pump until the inbox is
    // empty, with a cap so a wapp that enqueues from its own handler can't
    // wedge the UI thread.
    var pumps = 0;
    do {
      _engine.handleEvent();
    } while (_engine.inboxLength > 0 && ++pumps < 32);
    _drainOutbox();
  }

  // ── Generic conversations primitive ($type:"conversations") ─────────
  // Renders the wapp-owned ConversationStore. Carries no app knowledge:
  // titles/badges/icons/pinned are supplied by the wapp via ui.convo.*, and
  // user intent is forwarded as generic, field-name-derived commands.
  /// `$type:"rooms"` — the Discord-like layout (icon rail + chat + members).
  /// Reuses the conversations store for the open room's messages and the people
  /// list for members. All room/moderation meaning stays in the wapp.
  Widget _buildRoomsScreen(GeoUiBlock screen, GeoUiBlock group) {
    final field = group.name ?? 'rooms';
    final store = _convStore(
      'conversations',
    ); // room messages arrive as ui.convo.*
    final rooms = (_fieldValues[field] is List)
        ? (_fieldValues[field] as List)
              .whereType<Map>()
              .map((m) => m.cast<String, dynamic>())
              .toList()
        : const <Map<String, dynamic>>[];
    // Opening a room is one path whoever asks: a tap on the list, or the
    // default the wide layout picks below.
    _roomsRows = rooms;
    _roomsFieldName = field;
    void openRoom(String id) {
      final tap = Stopwatch()..start();
      setState(() => _roomsOpenId = id);
      _openedGroup(id);
      store.clearUnread(id);
      // Persist the cleared count NOW — the debounced save otherwise waits
      // for the next message event, and a restart in between resurrects a
      // badge the user already dismissed by reading.
      _syncAppBadge();
      _fieldValues['${field}_convo'] = id;
      _convStore(field).relock(id); // reopened conversations start locked (9.2.1)
      // What the wapp's answer cost, and the whole open up to the frame
      // that drew it: said when it took 100 ms or more, so a slow room on
      // somebody's phone names itself (performance.md 8.51).
      // [first]: the tap to the first frame that drew the room (what the
      // person waited for); null when the wapp is asked before that frame.
      void tell([int? first]) {
        final held = store.items[id]?.messages.length ?? 0;
        final (n0, us0) = WappCost.total(_wappName, 'db');
        final sw = Stopwatch()..start();
        _sendCommand('${field}_open');
        final wappMs = sw.elapsedMilliseconds;
        final (n1, us1) = WappCost.total(_wappName, 'db');
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final ms = tap.elapsedMilliseconds;
          if ((first ?? ms) < 100 && ms < 250) return;
          LogService.instance.add('perf: room open ${first ?? ms}ms to the '
              'frame, ${ms}ms with the wapp (wapp ${wappMs}ms, db '
              '${(us1 - us0) ~/ 1000}ms in ${n1 - n0} statements, held '
              '$held, drawn ${store.items[id]?.messages.length ?? 0})');
        });
      }

      // The host holds this room's newest messages (read ahead while its
      // row was on screen, or it was open before): the tap's own frame
      // draws them, and the wapp is told right after it. A room it holds
      // nothing of is asked for now, so its first frame is not an empty one.
      if (store.items[id]?.messages.isNotEmpty ?? false) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _roomsOpenId != id) return;
          _fieldValues['${field}_convo'] = id;
          tell(tap.elapsedMilliseconds);
        });
      } else {
        tell();
      }
    }

    // Default the open room to the one the wapp marked selected, else the first.
    var openId = _roomsOpenId;
    // On a NARROW screen the thread fills the display, so auto-adopting the
    // wapp's persisted "selected" room meant Chat opened straight into an old
    // thread instead of the conversation list — with no visible way to know
    // where you were. A phone starts at the LIST; only the wide layout (list
    // and chat side by side) preselects a room.
    final narrowRooms = MediaQuery.of(context).size.width < 640;
    if (openId == null && !narrowRooms && rooms.isNotEmpty) {
      // Open the room the user was last TALKING in, not whichever one the wapp
      // persisted as "selected". After a restart that default was an empty
      // room, so the app came up showing "No messages yet" beside a list full
      // of live conversations — indistinguishable from "messaging is broken".
      Map<String, Object?>? best;
      var bestTs = -1;
      for (final r in rooms) {
        final id = '${r['id'] ?? ''}';
        if (id.isEmpty) continue;
        final it = store.items[id];
        // "Has anything been said here", asked of the thread row rather than
        // of its messages — which are no longer loaded until the room is
        // opened. activityTs is exactly that fact, and is what the comparison
        // below already ranks on.
        if (it == null || it.activityTs <= 0) continue;
        if (it.activityTs > bestTs) {
          bestTs = it.activityTs;
          best = r;
        }
      }
      final sel =
          best ??
          rooms.firstWhere(
            (r) => r['selected'] == true,
            orElse: () => rooms.first,
          );
      openId = '${sel['id'] ?? ''}';
      if (openId.isEmpty) openId = null;
      // Adopt the default as the REAL open room, through the same path as a
      // tap. Reading it must clear its unread exactly like a tap would, and
      // the wapp must be told it is open: the wapp paints a room's history
      // when it is opened, so a default that only the host knew about sat
      // highlighted on the list beside an empty pane.
      if (openId != null) {
        final adopted = openId;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _roomsOpenId != null) return;
          openRoom(adopted);
        });
      }
    }
    final roomsField = RoomsField(
      // The private/plain switch for the next 1:1 (docs/XPRS.md section 9.2).
      // The host holds the current position only so the icon can draw it; the
      // wapp owns the decision and stamps each bubble with the form actually
      // used, which is what the label must report.
      // The lock is the OPEN conversation's own state, which the wapp keeps
      // and reports on its row (a 1:1 is sealed unless somebody marked it
      // clear). A host-side flag drew a closed lock whatever the room said.
      privacyOn: openId == null
          ? true
          : (store.items[openId]?.private ?? true),
      // No switch where the wapp says nothing can be sealed.
      onTogglePrivacy: openId != null && store.items[openId]?.sealable == false
          ? null
          : () {
              _fieldValues['${field}_convo'] = _roomsOpenId ?? '';
              _sendCommand('${field}_private');
            },
      rooms: rooms,
      store: store,
      openId: openId,
      onOpenRoom: openRoom,
      // Read ahead of a tap, where the wapp asks for it: one room, no log
      // line and no settings write (this is the host's own turn, not an act
      // of the person).
      onWarm: group.getBool('warm') == true
          ? (id) {
              _engine.sendMessage(jsonEncode({
                'command': '${field}_warm',
                'fields': {'${field}_warm': id},
              }));
              var pumps = 0;
              do {
                _engine.handleEvent();
              } while (_engine.inboxLength > 0 && ++pumps < 32);
              _drainOutbox();
            }
          : null,
      // A phone walks into a group: the bar above is the way back out.
      browseId: _roomsBrowseId,
      onBrowse: (id) => setState(() => _roomsBrowseId = id),
      hostHeader: narrowRooms,
      archivedCount: _roomsArchived[field]?.$1 ?? 0,
      archivedUnread: _roomsArchived[field]?.$2 ?? 0,
      onArchived: () => _sendCommand('${field}_archived'),
      // The row menu. The wapp owns the conversations, so it is the one that
      // archives or deletes; the host only lets go of the room if it was open.
      // The room's notifications switch (row menu and header bell). The
      // wapp flips it and restates the row's muted flag.
      onToggleNotify: (id) {
        _fieldValues['${field}_convo'] = id;
        _sendCommand('${field}_notify');
      },
      onShare: (id) {
        _fieldValues['${field}_convo'] = id;
        _sendCommand('${field}_share');
      },
      // "Mark all as read": the wapp zeroes the counts and restates the
      // rows; what the bell and the shade hold about these rooms is seen.
      onMarkRead: (id, folders) {
        _fieldValues['${field}_convo'] = id;
        _sendCommand('${field}_markread');
        for (final c in [id, ...folders]) {
          NotificationService.instance.markSeen('wapp:$_wappName', convo: c);
        }
      },
      onArchive: (id) {
        if (_roomsOpenId == id) setState(() => _roomsOpenId = null);
        _fieldValues['${field}_convo'] = id;
        _sendCommand('${field}_archive');
      },
      onDelete: (id) {
        if (_roomsOpenId == id) setState(() => _roomsOpenId = null);
        _fieldValues['${field}_convo'] = id;
        _sendCommand('${field}_delete');
      },
      onSend: (id, text, parent) {
        _fieldValues['${field}_convo'] = id;
        _fieldValues['${field}_input'] = text;
        _fieldValues['${field}_parent'] = parent;
        _sendCommand('${field}_send');
      },
      onLike: (id, mid, on) {
        _fieldValues['${field}_convo'] = id;
        _fieldValues['${field}_mid'] = mid;
        _fieldValues['${field}_on'] = on ? '1' : '0';
        _sendCommand('${field}_like');
      },
      onNewRoom: (parent) {
        _fieldValues['${field}_convo'] = parent;
        _sendCommand('${field}_new');
      },
      onNewChat: () => _sendCommand('${field}_newchat'),
      // Late words (ui.convo.marks): the marked bubbles the person has now
      // seen, and the rows down from one the view wants to jump to.
      onMarksSeen: (id, mids) {
        _fieldValues['${field}_convo'] = id;
        _fieldValues['${field}_seen'] = mids.join(',');
        _sendCommand('${field}_seen');
        _fieldValues.remove('${field}_seen');
      },
      onAround: (id, mid) {
        _fieldValues['${field}_convo'] = id;
        _fieldValues['${field}_around'] = mid;
        _sendCommand('${field}_around');
        _fieldValues.remove('${field}_around');
      },
      // Scrolled up to the oldest message drawn: `<field>_older` names the
      // room and that message, and a wapp that keeps more sends the page
      // before it as `ui.convo.msg` rows. One that does not ignores it.
      onOlder: (id, mid) {
        _fieldValues['${field}_convo'] = id;
        _fieldValues['${field}_older'] = mid;
        _sendCommand('${field}_older');
        _fieldValues.remove('${field}_older');
      },
      // XPRS.md 7.8: the author's (or a moderator's) correction and withdrawal
      // of a message, and the list of its versions. The wapp judges each act.
      onEdit: (m, text) {
        _fieldValues['${field}_convo'] = _roomsOpenId ?? '';
        _fieldValues['${field}_mid'] = '${m['mid'] ?? ''}';
        _fieldValues['${field}_input'] = text;
        _sendCommand('${field}_edit');
      },
      onUnsend: (m) {
        _fieldValues['${field}_convo'] = _roomsOpenId ?? '';
        _fieldValues['${field}_mid'] = '${m['mid'] ?? ''}';
        _sendCommand('${field}_unsend');
      },
      onRepeat: (m) {
        _fieldValues['${field}_convo'] = _roomsOpenId ?? '';
        _fieldValues['${field}_mid'] = '${m['mid'] ?? ''}';
        _sendCommand('${field}_repeat');
      },
      onHistory: (m) {
        _fieldValues['${field}_convo'] = _roomsOpenId ?? '';
        _fieldValues['${field}_mid'] = '${m['mid'] ?? ''}';
        _sendCommand('${field}_history');
      },
      // A message's Info page: the wapp answers with ui.convo.info, which
      // fills the page in (MessageInfoBus).
      onInfo: (m) {
        _fieldValues['${field}_convo'] = _roomsOpenId ?? '';
        _fieldValues['${field}_mid'] = '${m['mid'] ?? ''}';
        _sendCommand('${field}_info');
      },
      // One of ours waiting for the recipient's key, sent now unsealed.
      onSendPlain: (m) {
        _fieldValues['${field}_convo'] = _roomsOpenId ?? '';
        _fieldValues['${field}_mid'] = '${m['mid'] ?? ''}';
        _sendCommand('${field}_sendplain');
      },
      // The header's people button: the wapp pushes the first page of the
      // room's members and opens its members screen.
      onMembers: () {
        _fieldValues['${field}_convo'] = _roomsOpenId ?? '';
        _sendCommand('${field}_members');
      },
      // A sender's name opens what the owner knows of them (lib/people):
      // their nickname, note, tags and supposed location. The bubble's
      // ⋮ still holds Info, Message directly and Block.
      onSenderTap: (from) => PersonPage.open(context, from),
      onReveal: (mid) {
        // Redacted bubble tapped (9.2.1): ask the wapp to open it by id. The
        // wapp tries remembered passphrases, prompts if none fit, and sends
        // back the plaintext on ui.convo.reveal.
        _fieldValues['reveal_mid'] = mid;
        _sendCommand('reveal');
      },
      // Same wapp-side handlers the conversations layout uses — the store is
      // shared, so the hide keys and block ids mean the same thing here.
      onHide: (id, key) {
        _fieldValues['conversations_convo'] = id;
        _fieldValues['conversations_hidekey'] = key;
        _sendCommand('conversations_hide');
      },
      onBlock: (from) {
        _fieldValues['conversations_blockcall'] = from;
        _sendCommand('conversations_block');
      },
      // Chat is a group client — the 1:1 lives wherever the profile's
      // "Message" button goes (the lxmf/npub thread), so route there.
      onDirectMessage: (from) => _openChatWithPeer(from),
      // XPRS.md 7.5.2: a mention is a person, opened as "Message directly"
      // opens one, or a closed group (its X5 callsign), opened as a room.
      // 7.5.3: a #GROUP is an open group's room.
      self: ProfileService.instance.wireCallsignNotifier.value,
      onMention: (call) => _openMention(call),
      onMentionFrom: (call, from) => _openMention(call, from: from),
      onGroup: (name) => _openConvoById('#${name.toUpperCase()}'),
      // The `@` / `#` word being typed: the wapp answers ui.chat.suggest.
      onSuggest: (room, q) {
        _fieldValues['${field}_convo'] = room;
        _fieldValues['${field}_q'] = q;
        _sendCommand('${field}_suggest');
      },
      onMuteMentions: (from, mute) {
        _fieldValues['${field}_call'] = from;
        _fieldValues['${field}_on'] = mute ? '1' : '0';
        _sendCommand('${field}_mutementions');
      },
      // The same host-side pick the conversations layout uses: the core reads
      // the file, stores it once and mints the reference. The wapp is handed a
      // token in the text it is about to send and never sees a byte
      // (docs/architecture.md §3).
      onAttach: _attachFileToChat,
    );
    // A message still on its way says so where it happened — on its own bubble,
    // by having no tick yet (chat_view_field's _statusBadge: nothing while
    // pending, one tick delivered, two read). A banner across the top of the
    // thread said the same thing in a worse place: it covered the conversation,
    // it spoke for the whole thread rather than for the message just sent, and
    // it stayed up while the user read older messages that had long arrived.
    return roomsField;
  }

  Widget _buildConversationsScreen(GeoUiBlock screen, GeoUiBlock group) {
    final field = group.name ?? 'conversations';
    final store = _convStore(field);
    // Only room actions are rendered by the widget; slot:"list" actions go to
    // the AppBar (_convListActions) so they cost no screen row.
    final roomActions = <ConvAction>[];
    for (final a in group.childrenOf('action')) {
      if ((a.getString('slot') ?? 'list') != 'room') continue;
      roomActions.add(
        ConvAction(
          a.name ?? '',
          a.getString('icon') ?? 'add',
          a.getString('tip') ?? a.name ?? '',
          label: a.getString('label') ?? '',
        ),
      );
    }
    // Composer toggles: bool field children. State is held in _fieldValues so
    // it rides along with conversations_send like any other scalar field.
    final toggles = <ComposerToggle>[];
    for (final f in group.childrenOf('field')) {
      if (f.type != 'bool') continue;
      final name = f.name ?? '';
      if (name.isEmpty) continue;
      final cur = _fieldValues[name];
      final value = cur is bool ? cur : (f.getBool('default') ?? false);
      _fieldValues[name] = value;
      // slot:"menu" → rendered as a checkable item in the room options menu
      // (top-right ☰), not as a checkbox above the composer.
      if ((f.getString('slot') ?? '') == 'menu') continue;
      toggles.add(
        ComposerToggle(
          name,
          f.getString('label') ?? name,
          value,
          localOnly: f.getBool('localOnly') ?? false,
        ),
      );
    }
    return ConversationsField(
      store: store,
      roomActions: roomActions,
      toggles: toggles,
      // Host-controlled selection: in portrait the AppBar carries the open
      // thread's title + back arrow, so the widget skips its own header.
      openId: _convOpenId,
      onOpenChanged: (id) => setState(() {
        _convOpenId = id;
        // Opening a thread hands the AppBar to it — leave search behind.
        if (id != null) _convSearching = false;
      }),
      // The search icon lives in the AppBar (_convListActions); the widget only
      // renders the search field + results while this is on.
      searchOpen: _convSearching,
      onSearchClose: () => setState(() => _convSearching = false),
      showRoomHeader: false,
      // Sub-folder rail shown by default inside an open conversation; the wapp
      // pushes it (ui.rail.set field "conv_rail") when a conversation opens.
      roomRail: (_fieldValues['conv_rail'] is List)
          ? (_fieldValues['conv_rail'] as List)
                .whereType<Map>()
                .map((m) => m.cast<String, dynamic>())
                .toList()
          : const <Map<String, dynamic>>[],
      onRoomRailTap: (id) {
        _fieldValues['conv_rail_id'] = id;
        _sendCommand('conv_rail_tap');
      },
      onToggle: (name, value) => setState(() => _fieldValues[name] = value),
      onLocate: _locateFromMessage,
      onSenderTap: _showProfile,
      onReveal: (mid) {
        _fieldValues['reveal_mid'] = mid;
        _sendCommand('reveal');
      },
      // Find-a-user search: the local database (known callsign↔key contacts +
      // follows) unioned with everyone currently visible on the Reticulum
      // network (observed announces). Tapping a result opens the full profile.
      onSearchPeople: (q) => RnsService.instance.searchPeople(q),
      onOpenProfile: (callsign, npub) =>
          _openProfile(callsign, npub: npub.isEmpty ? null : npub),
      onAttach: _attachFileToChat,
      onSelect: (id) {
        setState(() => store.clearUnread(id));
        _syncAppBadge();
        // Tell the wapp a conversation opened so it can populate the folder rail.
        _fieldValues['${field}_convo'] = id;
        _convStore(field).relock(id); // reopened conversations start locked (9.2.1)
        _sendCommand('${field}_open');
      },
      onSend: (id, text, parent) {
        _fieldValues['${field}_convo'] = id;
        _fieldValues['${field}_input'] = text;
        _fieldValues['${field}_parent'] = parent;
        _sendCommand('${field}_send');
      },
      onLike: (id, mid, on) {
        _fieldValues['${field}_convo'] = id;
        _fieldValues['${field}_mid'] = mid;
        _fieldValues['${field}_on'] = on ? '1' : '0';
        _sendCommand('${field}_like');
      },
      onAction: (name, openId) {
        _fieldValues['${field}_convo'] = openId;
        _sendCommand(name);
      },
      onForward: (id, m) => _showForwardPanel(field, store, m),
      onHide: (id, key) {
        _fieldValues['${field}_convo'] = id;
        _fieldValues['${field}_hidekey'] = key;
        _sendCommand('${field}_hide');
      },
      onBlock: (id, from) {
        if (id.isEmpty && from.isEmpty) return;
        // Confirm first — blocking takes the thread and its messages off the
        // screen. The helper sends both the conversation id (the address; a
        // pubkey for Mail) and the display name (what a callsign-keyed wapp
        // blocks on).
        // ignore: discarded_futures
        _confirmBlockConversation(field, id, from.isNotEmpty ? from : id);
      },
      onDirectMessage: (from) => _openChatWithPeer(from),
      onMute: (id, muted) {
        setState(() => store.setMuted(id, muted));
        _syncAppBadge(); // muting drops it from the app-wide badge
      },
      onClose: (id) {
        setState(() {
          store.setClosed(id, true);
          if (_convOpenId == id) _convOpenId = null;
        });
        // Tell the wapp to unsubscribe so we stop receiving the group entirely.
        _fieldValues['${field}_convo'] = id;
        _sendCommand('${field}_close');
        _syncAppBadge();
      },
    );
  }

  // ── Forward a message ──────────────────────────────────────────────────
  // A WhatsApp/Telegram-style picker: search a known contact (any conversation
  // we already have — DMs and group rooms) or type a fresh callsign / #group,
  // then re-send the message's text there. Forwarding reuses the normal send
  // path (no wire marker, so non-XPRS stations read it cleanly).
  void _showForwardPanel(
    String field,
    ConversationStore store,
    Map<String, dynamic> m,
  ) {
    final raw = (m['text'] ?? '').toString();
    if (raw.isEmpty) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) => _ForwardPanel(
        contacts: store.ordered(),
        onPick: (target) {
          Navigator.pop(sheet);
          final id = target.trim();
          if (id.isEmpty) return;
          _fieldValues['${field}_convo'] = id;
          _fieldValues['${field}_input'] = raw;
          _sendCommand('${field}_send');
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(tr('wapp_host.forwarded', {'id': id})),
                duration: const Duration(seconds: 1),
              ),
            );
          }
        },
      ),
    );
  }

  // Show a chat message's sender on the map: switch to the screen hosting the
  // map and frame the sender's location alongside our own (the radius centre)
  // so the two can be compared. Coordinates come from the message (lat/lon).
  // Highlighted target from the last "locate" tap (drawn as a reticle on the
  // map so the station is unmistakable).
  double? _locateLat, _locateLon;
  // The marker a locate names (`id`), opened with its popup; the count
  // tells the map a new locate asked for it again.
  String? _locateId;
  int _locateSeq = 0;

  // An incoming chat message can carry a media token plus the seeder's
  // BitTorrent infohash + LAN peer hint ("file:<sha>.<ext> … ih:<40hex>
  // pa:<ip>:<port>"). The actual fetch lives in shared_media_fetch.dart so the
  // background manager runs it too (media arrives whatever screen we're on).
  void _maybeFetchSharedMedia(String text, String dir, [String? from]) =>
      maybeFetchSharedMedia(text, dir, from: from);

  void _locateFromMessage(Map<String, dynamic> m) {
    final lat = (m['lat'] as num?)?.toDouble();
    final lon = (m['lon'] as num?)?.toDouble();
    if (lat == null || lon == null) return;
    final idx = _tabScreens.indexWhere(
      (s) => s.children.any((c) => c.keyword == 'group' && c.type == 'map'),
    );
    var switching = false;
    if (idx >= 0) {
      if (_panelScreen != null) _panelScreen = null; // leave any open panel
      if (_tabController != null && _tabController!.index != idx) {
        _tabController!.animateTo(idx);
        switching = true;
      }
    }
    // Centre directly on the target and zoom in so it's clearly visible. The
    // zoom adapts to how far the station is from us (closer → tighter) but is
    // clamped to a zoomed-in range so the target is always easy to see.
    final myLat = _mapCenterLat, myLon = _mapCenterLon;
    int zoom = 14;
    if (myLat != null && myLon != null) {
      final span =
          (max((myLat - lat).abs(), (myLon - lon).abs()) * 2.2) + 0.003;
      zoom = (log(360 * 700 / (256 * span)) / log(2)).clamp(12, 16).floor();
    }
    // A wapp that knows how big the place is says how close to show it.
    final asked = (m['zoom'] as num?)?.toInt();
    if (asked != null) zoom = asked.clamp(2, 18);
    void apply() => setState(() {
          // The place is on the map: a phone's drawer folds to show it.
          _drawerState = 'peek';
          _drawerDragH = null;
          _mapLat = lat;
          _mapLon = lon;
          _mapZoom = zoom;
          _locateLat = lat;
          _locateLon = lon;
          final id = m['id']?.toString();
          if (id != null && id.isNotEmpty) {
            _locateId = id;
            _locateSeq++;
          }
          // Show the located station, not the fitted coverage circle, when
          // the map (re)mounts for this navigation.
          _mapAutoFit = false;
        });
    apply();
    // Coming from another tab, the map is built during the tab animation and
    // reports the view it was built with, which overwrote this one: the
    // person landed on the default view with only a ring on the place. Say
    // it again once the map is on screen.
    if (switching) {
      Future<void>.delayed(kTabScrollDuration + const Duration(milliseconds: 80),
          () {
        if (mounted) apply();
      });
    }
  }

  // Generic prompt dialog requested by a wapp via ui.prompt. Shows a title,
  // optional body, optional chips (single-select), and an optional text
  // input, then returns the result as a "prompt" command with fields
  // prompt_id / prompt_value / prompt_input. No app knowledge here.
  /// A screen's text that may be an `@key`: translated, or null when unset.
  String? _resolveOrNull(String? v) => v == null ? null : _i18n.resolve(v);

  void _showWappPrompt(Map<String, dynamic> data) {
    final id = (data['id'] ?? '').toString();
    final title = (data['title'] ?? '').toString();
    final body = (data['body'] ?? '').toString();
    // Optional: text the user can copy to the clipboard (e.g. a file token /
    // sha). Renders a Copy button under the body — the only way to grab a
    // reference on a touch device.
    final copyText = (data['copy'] ?? '').toString();
    // Optional: render the value as a scannable QR code (share a link by showing
    // a code). Generation works on every platform.
    final qrText = (data['qr'] ?? '').toString();
    // Optional: an http(s) link with an Open button that hands it to the
    // system browser (a station's web page, beside its copy and its QR).
    final openUrl = (data['open'] ?? '').toString();
    final chips =
        (data['chips'] as List?)
            ?.whereType<Map>()
            .map(
              (c) => MapEntry(
                (c['label'] ?? '').toString(),
                (c['value'] ?? '').toString(),
              ),
            )
            .toList() ??
        const <MapEntry<String, String>>[];
    final instant = (data['chipMode'] ?? 'instant') == 'instant';
    final input = data['input'] as Map?;
    // A prompt that asks for TEXT always gets a button. Without one the only
    // way to submit was the keyboard's Enter, so a prompt whose own body said
    // "leave it blank for the default" (the redaction passphrase, §6.2.1) had
    // no reachable answer but Cancel. A wapp naming its own label still wins.
    final confirmLabel =
        (data['confirm'] ?? (input != null ? 'OK' : '')).toString();
    // And the other answer's words, when "Cancel" is not what it means (an
    // invitation is put off, not cancelled).
    final cancelLabel = (data['cancel'] ?? '').toString();
    // Optional boolean toggle (e.g. a Local/Global scope switch). Generic: the
    // wapp gets its state back as prompt_toggle.
    final toggle = data['toggle'] as Map?;
    final toggleLabel = (toggle?['label'] ?? '').toString();
    // Optional: one value out of several the wapp offers, shown one at a time
    // with a "next" button and a "back" to the one shown before (e.g. the
    // callsign a new group will wear). Generic: the wapp gets the value shown
    // back as prompt_cycle.
    final cycle = data['cycle'] as Map?;
    final cycleValues = [
      for (final v in (cycle?['values'] as List? ?? const [])) v.toString(),
    ];
    final cycleLabel = (cycle?['label'] ?? '').toString();
    final cycleNext = (cycle?['next'] ?? '').toString();
    final cycleBack = (cycle?['back'] ?? '').toString();
    var cycleAt = 0;
    // What "back" returns to: every value shown before, newest last, so it
    // still walks back after "next" wrapped round the list.
    final cycleShown = <int>[];
    // `more: true`: the list has no end. Near its end the wapp is asked for
    // more (`prompt_more`, answered with ui.prompt.cycle) instead of the
    // dialog going round the same few again.
    final cycleMore = cycle?['more'] == true;
    // `search: "X5"`: a search button beside the arrows opens the callsign
    // picker for that kind, and the one chosen joins the values, shown. Only
    // a group's, whose keys the core pool keeps: the dialog hands back the
    // value, so the key behind it has to be somewhere the wapp can create by.
    var cycleAsked = false;
    var cycleWaiting = false;
    void Function(VoidCallback)? cycleSet;
    void askMore() {
      if (!cycleMore || cycleAsked) return;
      cycleAsked = true;
      _fieldValues['prompt_id'] = id;
      _sendCommand('prompt_more');
    }

    _cycleFeeds[id] = (vals) {
      void apply() {
        final start = cycleValues.length;
        for (final v in vals) {
          if (v.isNotEmpty && !cycleValues.contains(v)) cycleValues.add(v);
        }
        cycleAsked = false;
        if (cycleWaiting && cycleValues.length > start) {
          cycleShown.add(cycleAt);
          cycleAt = start;
          cycleWaiting = false;
        }
      }

      final set = cycleSet;
      set == null ? apply() : set(apply);
    };

    final controller = TextEditingController(
      text: (input?['value'] ?? '').toString(),
    );
    // Selection + toggle state live in the method scope so they persist across
    // StatefulBuilder rebuilds and are shared by the dialog and full-screen
    // renderers below.
    String selected = '';
    bool toggleOn = (toggle?['default'] == true);
    // A wapp can request a full-screen panel (vs the compact centred dialog)
    // for prompts that deserve more room — e.g. the "Add a group" picker.
    final fullscreen = data['fullscreen'] == true;
    void result(String value, String text) {
      _fieldValues['prompt_id'] = id;
      _fieldValues['prompt_value'] = value;
      _fieldValues['prompt_input'] = text;
      _fieldValues['prompt_toggle'] = toggleOn;
      _fieldValues['prompt_cycle'] =
          cycleValues.isEmpty ? '' : cycleValues[cycleAt];
      _sendCommand('prompt');
    }

    void confirm(BuildContext ctx) {
      final t = controller.text.trim();
      // AN EMPTY TEXT FIELD IS AN ANSWER. It means the default -- the
      // passphrase of §6.2.1, an unnamed file, a cleared value -- and the wapp
      // that asked is the one that knows what its blank means. Only a prompt
      // with nothing to type in (chips alone) still needs a choice made. One
      // with neither chips nor a field is a plain yes/no, and its button is
      // the yes: refusing it left a dead "Join" on the screen.
      if (selected.isEmpty && input == null && t.isEmpty && chips.isNotEmpty) {
        return;
      }
      Navigator.pop(ctx);
      result(selected, t);
    }

    // The prompt body, shared by both renderers. The toggle (e.g. a Local/
    // Global scope switch) is rendered FIRST — on top — so the scope choice is
    // the first thing the user sees and sets.
    Widget content(BuildContext ctx, void Function(VoidCallback) setLocal) {
      cycleSet = setLocal;
      final cs = Theme.of(ctx).colorScheme;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (toggleLabel.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(toggleLabel, style: const TextStyle(fontSize: 14)),
                value: toggleOn,
                onChanged: (v) => setLocal(() => toggleOn = v),
              ),
            ),
          if (cycleValues.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  if (cycleLabel.isNotEmpty)
                    Text(cycleLabel,
                        style: TextStyle(
                            color: cs.onSurfaceVariant, fontSize: 13)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SelectableText(
                      cycleValues[cycleAt],
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                        fontFamily: 'monospace',
                        letterSpacing: 1.5,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.undo),
                    tooltip: cycleBack.isNotEmpty ? cycleBack : null,
                    onPressed: cycleShown.isNotEmpty
                        ? () => setLocal(() => cycleAt = cycleShown.removeLast())
                        : null,
                  ),
                  IconButton.filledTonal(
                    icon: const Icon(Icons.autorenew),
                    tooltip: cycleNext.isNotEmpty ? cycleNext : null,
                    onPressed: cycleValues.length > 1 || cycleMore
                        ? () => setLocal(() {
                              final last = cycleAt >= cycleValues.length - 1;
                              if (cycleMore && last) {
                                // Shown when the answer comes (one message).
                                cycleWaiting = true;
                                askMore();
                                return;
                              }
                              cycleShown.add(cycleAt);
                              cycleAt = (cycleAt + 1) % cycleValues.length;
                              // Ask ahead, so "next" rarely waits.
                              if (cycleValues.length - cycleAt <= 3) askMore();
                            })
                        : null,
                  ),
                ],
              ),
            ),
          if (body.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: SelectableText(
                body,
                style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12.5),
              ),
            ),
          if (qrText.isNotEmpty)
            Center(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: QrImageView(
                    data: qrText,
                    size: 200,
                    backgroundColor: Colors.white,
                  ),
                ),
              ),
            ),
          if (openUrl.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: FilledButton.tonalIcon(
                icon: const Icon(Icons.open_in_new, size: 16),
                label: Text(tr('common.open')),
                onPressed: () => unawaited(openExternalLink(openUrl)),
              ),
            ),
          if (copyText.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: OutlinedButton.icon(
                icon: const Icon(Icons.copy, size: 16),
                label: Text(tr('common.copy')),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: copyText));
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(tr('wapp_host.copied')),
                      duration: const Duration(seconds: 1),
                    ),
                  );
                },
              ),
            ),
          if (chips.isNotEmpty)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final c in chips)
                  instant
                      ? ActionChip(
                          label: Text(c.key),
                          onPressed: () {
                            Navigator.pop(ctx);
                            result(c.value, '');
                          },
                        )
                      : ChoiceChip(
                          label: Text(c.key),
                          selected: selected == c.value,
                          onSelected: (_) => setLocal(() => selected = c.value),
                        ),
              ],
            ),
          // A picker of passphrases this device has used before (docs/XPRS.md
          // 9.2.1), most-used first. The list is read from the core store HERE,
          // in the host -- the wapp never sees a stored key. Tapping one fills
          // the field below; the user can still type a new one. Shown only when
          // the wapp asks (compose), and only if there is anything to offer.
          if (data['passphrases'] == true) ...[
            Builder(builder: (_) {
              final keys = XprsPassphrases.instance.all();
              if (keys.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(tr('wapp_host.passphrases.previous'),
                        style:
                            TextStyle(color: cs.onSurfaceVariant, fontSize: 11)),
                    const SizedBox(height: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 132),
                      child: SingleChildScrollView(
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final k in keys)
                              ActionChip(
                                label: Text(
                                  k.length > 28 ? '${k.substring(0, 28)}\u2026' : k,
                                  style: const TextStyle(fontSize: 12),
                                ),
                                onPressed: () =>
                                    setLocal(() => controller.text = k),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }),
          ],
          if (input != null) ...[
            const SizedBox(height: 14),
            TextField(
              controller: controller,
              autofocus: true,
              maxLength: (input['max'] as num?)?.toInt(),
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                hintText: (input['hint'] ?? '').toString(),
                prefixText: (input['prefix'] ?? '').toString(),
                border: const OutlineInputBorder(),
                isDense: true,
                counterText: '',
              ),
              onSubmitted: (_) => confirm(ctx),
            ),
          ],
        ],
      );
    }

    void closed(void _) {
      _cycleFeeds.remove(id);
      cycleSet = null;
    }

    if (fullscreen) {
      // A dedicated full-screen panel: roomy, with the title + actions in an
      // app bar so the picker isn't cramped.
      showDialog<void>(
        context: context,
        useSafeArea: false,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setLocal) => Dialog.fullscreen(
            child: Scaffold(
              appBar: AppBar(
                leading: IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.pop(ctx),
                ),
                title: Text(title),
                actions: [
                  if (confirmLabel.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: FilledButton(
                        onPressed: () => confirm(ctx),
                        child: Text(confirmLabel),
                      ),
                    ),
                ],
              ),
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: content(ctx, setLocal),
              ),
            ),
          ),
        ),
      ).then(closed);
      return;
    }

    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final mq = MediaQuery.of(ctx).size;
          return AlertDialog(
            title: Text(title),
            // A roomy, easily-scrollable panel — nearly full width and up to
            // 70% of the screen height — so a long chip list scrolls
            // comfortably instead of a cramped little dialog.
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 24,
            ),
            content: SizedBox(
              width: mq.width,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: mq.height * 0.7),
                child: SingleChildScrollView(child: content(ctx, setLocal)),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(cancelLabel.isNotEmpty ? cancelLabel : tr('common.cancel')),
              ),
              if (confirmLabel.isNotEmpty)
                FilledButton(
                  onPressed: () => confirm(ctx),
                  child: Text(confirmLabel),
                ),
            ],
          );
        },
      ),
    ).then(closed);
  }

  /// A nickname, a note or a tag changed: names on screen are redrawn.
  void _peopleChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _leavePage();
    for (final v in _fieldValues.values) {
      if (v is StationScreen) v.dispose();
    }
    PeopleBook.instance.revision.removeListener(_peopleChanged);
    XprsProfiles.instance.revision.removeListener(_peopleChanged);
    for (final stop in List.of(_pendingOpens)) {
      stop();
    }
    // App Creator edits not yet installed are installed on the way out.
    if (_editorSaveDue != null) {
      _editorSaveDue!.cancel();
      _editorSaveDue = null;
      unawaited(_editorAutoSave());
    }
    NotificationService.instance.leftView('wapp:$_wappName');
    WidgetsBinding.instance.removeObserver(this);
    RnsService.instance.removeProfileListener(_onProfilesChanged);
    RnsService.instance.removeNostrListener(_onNostrChanged);
    _nostrSearchCtl.dispose();
    _feedBackfill?.dispose();
    unawaited(_feedWritten?.cancel());
    _feedBackfill = null;
    // Stop the one-shot firehose poller: no more polls once nobody is looking.
    _tickTimer?.cancel();
    // Flush any pending conversation writes so the latest messages aren't lost.
    _convDb?.close();
    _convDb = null;
    TaskMonitorService.instance.unregister(_tickTaskId);
    EventBus().fire(WappUnloadedEvent(wappId: _wappName, wappName: _wappName));
    _localeSub?.cancel();
    // Tear down the media session if the video group was used. Drop the
    // engine's frame-sink callbacks first so a late frame can't touch a
    // disposed session.
    _engine.onVideoConfig = null;
    _engine.onVideoFrame = null;
    _engine.onAudioPcm = null;
    _engine.onVideoEnd = null;
    _mediaSession?.dispose();
    _mediaSession = null;
    // Tear down media keep-alive + the lock-screen notification.
    if (_bgKeepAlive) {
      BackgroundWappManager.instance.releasePage(_wappName);
      _bgKeepAlive = false;
    }
    if (_mediaActive) {
      AndroidForegroundService.instance.onMediaAction = null;
      unawaited(AndroidForegroundService.instance.mediaStop());
      _mediaActive = false;
    }
    _audioOut?.dispose();
    _audioOut = null;
    _searchDebounce?.cancel();
    for (final c in _searchCtl.values) {
      c.dispose();
    }
    _searchCtl.clear();
    for (final c in _peopleInputs.values) {
      c.dispose();
    }
    _peopleInputs.clear();
    _videoCurrentPath = null;
    _graphData.dispose();
    _graphHubs.dispose();
    _engine.dispose();
    // Page closed: hand the wapp back, then restart the background service if
    // the user enabled autostart for it (so it keeps receiving once its engine
    // ref is released). Our database handle is already closed above, so the
    // headless engine opens it cleanly.
    BackgroundWappManager.instance.release(widget.wappDir);
    unawaited(BackgroundWappManager.instance.resume(widget.wappDir));
    _cmdController.dispose();
    _scrollController.dispose();
    _sourcesInputController.dispose();
    _tabController?.dispose();
    _editorTabController?.dispose();
    super.dispose();
  }

  /// A tab label, with an unread-count badge on the map screen's tab when
  /// geo-chat messages have arrived while the chat box was closed.
  /// Hex pubkey behind an npub. "Keep data" is stored against the hex key
  /// because the mirror, the retention tiers and the relay store all speak hex;
  /// null for a contact we only know by callsign.
  static String? _keepHexOf(String? npub) {
    if (npub == null || npub.isEmpty) return null;
    try {
      final hex = NostrCrypto.decodeNpub(npub);
      return hex.length == 64 ? hex.toLowerCase() : null;
    } catch (_) {
      return null;
    }
  }

  /// The AppBar title, with a reachability dot when a 1:1 conversation is open.
  ///
  /// Green: there is a path to this peer right now, so a message leaves as you
  /// send it. Grey: there is not, and LXMF holds it until one appears — a
  /// normal state on this network rather than an error, so it is a quiet dot
  /// and not a warning.
  ///
  /// 1:1 only. Every room and channel id starts with '#' (including the scope
  /// room #LOCAL), and "is the room reachable" has no single answer.
  Widget _titleWithReach(String fallback) {
    final id = _roomsOpenId;
    if (id == null) return Text(fallback);
    // Name the conversation, not the wapp. The room header underneath used to
    // carry the callsign and the AppBar said "Chat"; with the duplicate header
    // gone for a 1:1 the bar is the only place left to say who you are talking
    // to, and the wapp only sends a nav title on some paths.
    final open = _convStore('conversations').items[id];
    var title = (open?.title ?? '').isNotEmpty ? open!.title : fallback;
    final direct = !id.startsWith('#');
    // A room draws its own header row under the bar (avatar, the whole name,
    // the members button), so naming it here too said it twice, the bar's
    // copy cut short. The bar keeps the wapp's name.
    if (!direct) return Text(fallback);
    // A chat on another network (a bridge) goes by its name: its address is
    // a number nobody reads, and whether it is reachable is that network's
    // business, so no dot.
    if (xprsNetworkOf(id) != null) {
      final n = ChatViewField.nameOf?.call(id);
      if (n != null && n.isNotEmpty) title = n;
      final t = Text(title, maxLines: 1, overflow: TextOverflow.ellipsis);
      // A group there has a page (its IDs, its topics): the name opens it,
      // where the wapp offers one.
      if (!roomsBarOffers(_roomsRows, id, open: true).contains('members')) {
        return t;
      }
      return InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: () {
          _fieldValues['${_roomsFieldName}_convo'] = id;
          _sendCommand('${_roomsFieldName}_members');
        },
        child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10), child: t),
      );
    }
    final reachable = _peerReachable(id);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Tooltip(
          message: tr(reachable
              ? 'wapp_host.reach.now'
              : 'wapp_host.reach.waiting'),
          child: Container(
            width: 9,
            height: 9,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: reachable
                  ? const Color(0xFF4CAF50)
                  : Theme.of(context).colorScheme.outline,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ],
    );
  }

  /// Up one level in the rooms layout on a phone, read off the tree rather
  /// than a history: from a folder to the group that lists it, from a group
  /// with folders (its conversation, or its list) outward, and from a plain
  /// conversation to the list.
  void _roomsUp() {
    final rows = _roomsRows;
    String parentOf(String id) {
      for (final r in rows) {
        if (r['id'] == id) {
          final up = '${r['parent'] ?? ''}';
          return rows.any((x) => x['id'] == up) ? up : '';
        }
      }
      return '';
    }

    setState(() {
      final open = _roomsOpenId;
      if (open != null) {
        _roomsOpenId = null;
        if (roomsKids(rows, open).isNotEmpty) {
          _roomsBrowseId = open; // its "General" closes onto its own list
        } else {
          final up = parentOf(open);
          _roomsBrowseId = up.isEmpty ? null : up;
        }
        return;
      }
      final at = _roomsBrowseId;
      if (at == null) return;
      final up = parentOf(at);
      _roomsBrowseId = up.isEmpty ? null : up;
    });
  }

  /// The bar's title in a room: where this is, as a path the person can
  /// walk back along. "Family › Recipes": each group named before the last
  /// step is a button that opens that group's list.
  Widget _roomsCrumbs() {
    final rows = _roomsRows;
    final open = _roomsOpenId;
    final at = open ?? _roomsBrowseId ?? '';
    final path = roomsPath(rows, at);
    final store = _convStore('conversations');
    // A step is the group's own name: not its path (the steps before it say
    // that) and not its callsign (the group's page does).
    String nameOf(Map<String, dynamic> r) {
      final id = '${r['id'] ?? ''}';
      var t = store.items[id]?.title ?? '';
      // A chat on another network goes by its name there, never its number.
      if (!id.startsWith('#') && xprsNetworkOf(id) != null) {
        t = ChatViewField.nameOf?.call(id) ?? t;
      }
      return roomsLeaf(t.isNotEmpty ? t : '${r['name'] ?? id}')
          .replaceFirst(RegExp(r'\s*\(X5[A-Z0-9]+\)$'), '');
    }

    if (path.isEmpty) {
      // A room that is not on the list (yet): its title alone.
      final t = store.items[at]?.title ?? '';
      return Text(t.isEmpty ? at : t, maxLines: 1, overflow: TextOverflow.ellipsis);
    }
    final leaf = path.last;
    final leafId = '${leaf['id'] ?? ''}';
    // A group's own conversation, opened from its list, is its "General".
    final general = open != null && roomsKids(rows, open).isNotEmpty;
    void goTo(String id) => setState(() {
          _roomsOpenId = null;
          _roomsBrowseId = id;
        });
    // Every step with where its tap leads (null: this is where we are).
    final all = <(String, String?)>[
      for (var i = 0; i < path.length; i++)
        (
          nameOf(path[i]),
          i == path.length - 1 && !general ? null : '${path[i]['id'] ?? ''}',
        ),
      if (general) (tr('geoui.rooms.general'), null),
    ];
    const sep = Icon(Icons.chevron_right, size: 20, color: ChatPalette.secondary);
    // The name of where we are opens its page (members, IDs, details), as a
    // messenger opens a group's info from its title: where the wapp offers
    // one for this room (the menu's first item).
    final hasPage = at.isNotEmpty &&
        roomsBarOffers(rows, at, open: open != null).contains('members');
    void openPage() {
      _fieldValues['${_roomsFieldName}_convo'] = at;
      _sendCommand('${_roomsFieldName}_members');
    }

    Widget step(String label, String? to) {
      final last = to == null;
      final text = Text(
        label,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 18,
          fontWeight: last ? FontWeight.w600 : FontWeight.w400,
          color: last ? ChatPalette.text : ChatPalette.secondary,
        ),
      );
      return Flexible(
        child: last
            ? (hasPage
                ? InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: openPage,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: text,
                    ),
                  )
                : text)
            : InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () => goTo(to),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: text,
                ),
              ),
      );
    }

    Widget dots(String to) => InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => goTo(to),
          child: const Padding(
            padding: EdgeInsets.symmetric(vertical: 10, horizontal: 2),
            child: Text('…',
                style: TextStyle(fontSize: 18, color: ChatPalette.secondary)),
          ),
        );
    return Row(
      children: [
        roomAvatar(leafId, '${leaf['name'] ?? leafId}', 34),
        const SizedBox(width: 8),
        Expanded(
          // Where we are is never cut to make room for where we came from:
          // the group it is in is named when both fit, and is the "…" (a
          // tap away) when they do not. Anything further up is always "…".
          child: LayoutBuilder(builder: (ctx, box) {
            double wide(String t, FontWeight w) => (TextPainter(
                  text: TextSpan(
                      text: t, style: TextStyle(fontSize: 18, fontWeight: w)),
                  textDirection: TextDirection.ltr,
                  textScaler: MediaQuery.textScalerOf(ctx),
                  maxLines: 1,
                )..layout())
                    .width;
            final here = all.last;
            final up = all.length > 1 ? all[all.length - 2] : null;
            final more = all.length > 2 ? all[all.length - 3] : null;
            const sepW = 20.0, dotsW = 22.0;
            final pair = up == null
                ? 0.0
                : wide(here.$1, FontWeight.w600) +
                    wide(up.$1, FontWeight.w400) +
                    sepW;
            // The group above is named when it fits, even when the "…" for
            // what is further up has to go: that is one step back from it.
            final both = up != null && pair <= box.maxWidth;
            final lead =
                both && more != null && pair + dotsW + sepW <= box.maxWidth;
            return Row(children: [
              if (up != null && both) ...[
                if (lead) ...[dots(more.$2 ?? leafId), sep],
                step(up.$1, up.$2),
                sep,
              ] else if (up != null) ...[
                dots(up.$2 ?? leafId),
                sep,
              ],
              step(here.$1, here.$2),
            ]);
          }),
        ),
      ],
    );
  }

  /// The room's own buttons, in the bar: a new folder where the wapp allows
  /// one here, the bell, and the group's page (members, its name, picture).
  List<Widget> _roomsBarActions() {
    final field = _roomsFieldName;
    final open = _roomsOpenId;
    final at = open ?? _roomsBrowseId;
    if (at == null) return const [];
    final rows = _roomsRows;
    final nests = rows.any((r) => r['id'] == at && r['nest'] == true);
    final store = _convStore('conversations');
    final muted = store.items[at]?.muted ?? false;
    void cmd(String name) {
      _fieldValues['${field}_convo'] = at;
      _sendCommand('${field}_$name');
    }

    // One menu, so the path has the bar: on a phone three buttons left a
    // folder two levels down with room for a single letter of its name.
    final canFolder = nests && (open == null || roomsKids(rows, at).isEmpty);
    PopupMenuItem<String> item(String v, IconData icon, String label) =>
        PopupMenuItem<String>(
          value: v,
          child: ListTile(
            leading: Icon(icon),
            title: Text(label),
            contentPadding: EdgeInsets.zero,
            dense: true,
          ),
        );
    final offers = roomsBarOffers(rows, at,
        open: open != null, canFolder: canFolder);
    if (offers.isEmpty) return const [];
    return [
      PopupMenuButton<String>(
        // The same three lines as the wapp's menu everywhere else.
        icon: const Icon(Icons.menu),
        tooltip: tr('wapp_host.menu.options'),
        onSelected: cmd,
        itemBuilder: (_) => [
          // The group's page: its members, its name, its picture, who reads.
          if (offers.contains('members'))
            item('members', Icons.info_outline, tr('geoui.rooms.group_info')),
          if (offers.contains('share'))
            item('share', Icons.share_outlined, tr('geoui.rooms.share')),
          // A folder is made INSIDE its group.
          if (offers.contains('new'))
            item('new', Icons.create_new_folder_outlined,
                tr('geoui.rooms.new_folder')),
          if (offers.contains('notify'))
            item(
              'notify',
              muted
                  ? Icons.notifications_outlined
                  : Icons.notifications_off_outlined,
              tr(muted ? 'geoui.rooms.unmute' : 'geoui.rooms.mute'),
            ),
        ],
      ),
    ];
  }

  /// Is [id]'s peer being heard on the air right now?
  ///
  /// A chat conversation is keyed on the peer's CALLSIGN, so reachability is
  /// "have we heard that station lately" — the same in-earshot set
  /// hal_xprs_stations serves the wapp's people list from, so the header dot,
  /// the rail dot and the list all agree. A cached path is NOT the test: a
  /// path can linger for a peer that has gone, and be absent for one that is
  /// plainly here — being heard recently is what decides the dot, and whether
  /// a message leaves now or waits.
  bool _peerReachable(String id) {
    if (id.isEmpty || id.startsWith('#')) return false;
    // The verdict is the core's (heard on the air OR reachable over the
    // internet); the screen draws it.
    return RnsService.instance.inReach(id);
  }

  /// A view this page pushed over itself (a Status thread, `post:<id>`), so
  /// the notifications about it are the ones that count as seen meanwhile.
  String? _openView;
  String? _reportedOnScreen;

  /// Tell the notification core what this page is showing: the open
  /// conversation, a view pushed over it, or the wapp itself. Whatever wapp
  /// this is; the rule for what that makes SEEN is the core's
  /// (NotificationService.markSeen). Reported after the frame, and only when it
  /// changed, because marking seen updates other widgets.
  void _reportOnScreen() {
    final convo = _roomsOpenId ?? _convOpenId;
    final view = _openView;
    final key = '${convo ?? ''}\u0001${view ?? ''}';
    if (key == _reportedOnScreen) return;
    _reportedOnScreen = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      NotificationService.instance
          .viewing('wapp:$_wappName', convo: convo, view: view);
    });
  }

  @override
  Widget build(BuildContext context) => DrawnPictures(
    on: _drawnPictures,
    child: _font == null ? _buildPage(context) : _inFont(context, _font!),
  );

  /// The typeface the wapp declared (`"font"` in its manifest), over the
  /// whole page: the theme's text styles name a family, so it goes there,
  /// and in the default style for text that names none.
  String? _font;
  Widget _inFont(BuildContext context, String family) {
    final t = Theme.of(context);
    return Theme(
      data: t.copyWith(
        textTheme: t.textTheme.apply(fontFamily: family),
        primaryTextTheme: t.primaryTextTheme.apply(fontFamily: family),
      ),
      child: DefaultTextStyle.merge(
        style: TextStyle(fontFamily: family),
        child: Builder(builder: _buildPage),
      ),
    );
  }

  Widget _buildPage(BuildContext context) {
    _reportOnScreen();
    if (_tabController == null) {
      // Give the open a voice: the wapp's status line under a spinner.
      final loadingLabel = _status.isEmpty ? tr('common.loading') : _status;
      return Scaffold(
        appBar: AppBar(title: Text(widget.title)),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(height: 16),
              Text(loadingLabel, style: const TextStyle(fontSize: 15)),
            ],
          ),
        ),
      );
    }

    if (_isAppCreator) {
      // Opened to edit one specific wapp (the per-wapp Edit menu): show
      // the full editor (Code / UI / Translations / Settings tabs) with
      // the Projects tab filtered out — same scaffold as the App Creator
      // editor, just titled "Edit — <wapp>" and with a "Done" back arrow.
      if (_singleTargetEdit) return _buildAppCreatorEditor();
      return _editorMode
          ? _buildAppCreatorEditor()
          : _buildAppCreatorProjects();
    }

    // A menu screen opened as a full panel: shares this state (so live updates
    // still flow) and has a back arrow that returns to the tab view.
    if (_panelScreen != null) {
      // Management actions on a folder-view panel (rail + chat) collapse into a
      // single top-right gear menu. Settings-form panels render their own action
      // buttons inline, so they don't get the gear (avoids duplicates).
      final isFolderView = _panelScreen!.children.any(
        (c) => c.keyword == 'field' && c.type == 'rail',
      );
      final panelActions = isFolderView
          ? _panelScreen!.children
                .where(
                  (c) => c.keyword == 'action' && (c.name ?? '').isNotEmpty,
                )
                .toList()
          : const <GeoUiBlock>[];
      return PopScope(
        canPop: false,
        onPopInvoked: (didPop) {
          if (!didPop) _panelBack();
        },
        child: Scaffold(
          appBar: AppBar(
            leading: IconButton(
              icon: const Icon(Icons.arrow_back),
              tooltip: tr('common.back'),
              onPressed: _panelBack,
            ),
            title: Text(_panelNavTitle ?? _panelTitle ?? _i18n.resolve(_panelName),
                maxLines: 1, overflow: TextOverflow.ellipsis),
            actions: [
              ..._titleBarActions(_panelScreen),
              if (panelActions.isNotEmpty)
                PopupMenuButton<String>(
                  icon: const Icon(Icons.settings_outlined),
                  tooltip: tr('common.settings'),
                  onSelected: _sendCommand,
                  itemBuilder: (_) => [
                    for (final a in panelActions)
                      PopupMenuItem<String>(
                        value: a.name!,
                        child: Row(
                          children: [
                            Icon(
                              geoUiResolveIcon(
                                a.getString('icon') ?? 'settings',
                              ),
                              size: 20,
                            ),
                            const SizedBox(width: 10),
                            Text(
                              _i18n.resolve(a.getString('label') ?? a.name!),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
            ],
          ),
          body: _buildScreen(_panelScreen!),
        ),
      );
    }

    final tabView = TabBarView(
      controller: _tabController,
      physics: const NeverScrollableScrollPhysics(),
      children: [
        for (var i = 0; i < _tabScreens.length; i++)
          _buildScreen(_tabScreens[i]),
      ],
    );
    // Top-tab navigation: the primary screens (Activity, Messages, Geochat,
    // Follows…) are equal tabs in a horizontal bar at the top — tapping one
    // switches content inline, no per-panel back button.
    final idx = _tabController!.index;
    final showTabs = _tabScreens.length > 1;

    // Thread chrome: in portrait, an open conversation takes over the AppBar
    // (its title + a back arrow that returns to the list) — the conversations
    // widget itself renders headerless. The wide side-by-side layout keeps its
    // own in-panel header instead. This back arrow is intra-Messages (closing a
    // conversation), distinct from tab navigation.
    final convGroup = _tabScreens[idx].children
        .where((c) => c.keyword == 'group' && c.type == 'conversations')
        .firstOrNull;
    ConversationItem? thread;
    var convField = '';
    if (convGroup != null &&
        _convOpenId != null &&
        MediaQuery.of(context).size.width < 640) {
      convField = convGroup.name ?? 'conversations';
      thread = _convStore(convField).items[_convOpenId];
    }

    // In-wapp drill navigation (e.g. folder → subfolder): the wapp owns the
    // depth; back drills up one level until it reports back:false at its root.
    final navBack = thread == null && _wappNavBack;

    // An open room/conversation in the rooms layout is a place the user
    // navigated INTO, so back must leave it before it leaves the wapp —
    // otherwise reading one message and pressing back drops you at the
    // launcher, losing the whole app. Only when the rail is hidden behind the
    // chat (narrow) does this matter; a wide window shows both at once.
    final roomsOpen =
        _roomsOpenId != null &&
        MediaQuery.of(context).size.width < 640 &&
        _tabScreens[idx].children.any(
          (c) => c.keyword == 'group' && c.type == 'rooms',
        );

    // Inside a group (its folder list), or in a room of the rooms layout on a
    // phone: the bar is the breadcrumb, and back goes up ONE level.
    final roomsNarrow = MediaQuery.of(context).size.width < 640 &&
        _tabScreens[idx].children.any(
          (c) => c.keyword == 'group' && c.type == 'rooms',
        );
    final roomsInside =
        roomsNarrow && (_roomsOpenId != null || _roomsBrowseId != null);
    // A room (a group, a folder), as against a conversation with one person,
    // which keeps the callsign and reach dot it always had.
    final roomsCrumbs = roomsInside &&
        (_roomsOpenId == null || _roomsOpenId!.startsWith('#'));

    return PopScope(
      // Intercept system-back to close an open reticulum-graph panel, a
      // conversation thread, or to drill up one in-wapp level. Otherwise back
      // leaves for the launcher.
      canPop: _graphPanelBack == null &&
          thread == null &&
          !navBack &&
          !roomsOpen &&
          !roomsInside &&
          !_drawerBackFolds(),
      onPopInvoked: (didPop) {
        if (didPop) return;
        if (_drawerBackFolds()) {
          _drawerTo('peek');
        } else if (_graphPanelBack != null) {
          _graphPanelBack!();
        } else if (thread != null) {
          setState(() => _convOpenId = null);
        } else if (navBack) {
          _sendCommand('nav_back');
        } else if (roomsInside) {
          _roomsUp();
        } else if (roomsOpen) {
          setState(() => _roomsOpenId = null);
        }
      },
      child: Scaffold(
        backgroundColor: ChatPalette.windowBg,
        appBar: AppBar(
          backgroundColor: ChatPalette.windowBg,
          foregroundColor: ChatPalette.text,
          leading: _graphPanelBack != null
              // A reticulum-graph full-screen panel is open: the single back
              // arrow closes it (no second in-panel arrow).
              ? IconButton(
                  icon: const Icon(Icons.arrow_back),
                  tooltip: tr('common.back'),
                  onPressed: _graphPanelBack,
                )
              : thread != null
              ? IconButton(
                  icon: const Icon(Icons.arrow_back),
                  tooltip: tr('common.back'),
                  onPressed: () => setState(() => _convOpenId = null),
                )
              : roomsInside
              // A room, or a group's folder list, fills the screen: the
              // single AppBar arrow goes up one level (folder, group, the
              // conversation list). Nothing below draws an arrow of its own.
              ? IconButton(
                  icon: const Icon(Icons.arrow_back),
                  tooltip: tr('common.back'),
                  onPressed: _roomsUp,
                )
              : roomsOpen
              ? IconButton(
                  icon: const Icon(Icons.arrow_back),
                  tooltip: tr('common.back'),
                  onPressed: () => setState(() => _roomsOpenId = null),
                )
              : navBack
              ? IconButton(
                  icon: const Icon(Icons.arrow_back),
                  tooltip: tr('wapp_host.nav.up'),
                  onPressed: () => _sendCommand('nav_back'),
                )
              : null, // default "←" pops back to the launcher
          title: _graphPanelTitle != null
              ? Text(_graphPanelTitle!)
              : thread != null
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      thread.title.isEmpty ? thread.id : thread.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (thread.badge.isNotEmpty)
                      Text(
                        thread.badge,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                )
              : roomsCrumbs
              ? _roomsCrumbs()
              : _titleWithReach(navBack ? _wappNavTitle! : widget.title),
          titleSpacing: roomsCrumbs ? 0 : null,
          // The horizontal tab bar lives under the title. Hidden while a
          // conversation thread or a graph panel takes over the screen.
          bottom: (showTabs && thread == null && _graphPanelTitle == null)
              ? TabBar(
                  controller: _tabController,
                  labelColor: ChatPalette.accent,
                  indicatorColor: ChatPalette.accent,
                  unselectedLabelColor: ChatPalette.secondary,
                  isScrollable: _tabScreens.length > 4,
                  tabAlignment: _tabScreens.length > 4
                      ? TabAlignment.start
                      : TabAlignment.fill,
                  // Up to four tabs share the width, so the label is compact
                  // to fit a quarter-width tab ("Messages"). More than four
                  // scroll: then each tab gets room of its own and a smaller
                  // label, or icons and names run into each other.
                  labelPadding: EdgeInsets.symmetric(
                      horizontal: _tabScreens.length > 4 ? 12 : 2),
                  labelStyle: TextStyle(
                    fontSize: _tabScreens.length > 4 ? 10.5 : 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                  unselectedLabelStyle: TextStyle(
                      fontSize: _tabScreens.length > 4 ? 10.5 : 11.5),
                  onTap: (i) {
                    _mapAutoFit =
                        true; // manual nav → frame the coverage circle
                    // Another tab's list is a different search context.
                    if (_convSearching) {
                      setState(() => _convSearching = false);
                    }
                    _setGeoChatOpen(_isGeoChatScreen(_tabScreens[i]));
                  },
                  tabs: [
                    for (var i = 0; i < _tabScreens.length; i++)
                      Tab(
                        icon: _railIcon(
                          i,
                          selected: _tabController!.index == i,
                        ),
                        iconMargin: const EdgeInsets.only(bottom: 2),
                        // Large system text clipped "My archivers" at the
                        // tab's edge; a long name now shrinks to fit instead.
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            _i18n.resolve(_tabNames[i]),
                            maxLines: 1,
                            softWrap: false,
                          ),
                        ),
                      ),
                  ],
                )
              : null,
          actions: _graphPanelTitle != null
              ? const [] // a graph panel owns the screen — no wapp options menu
              : roomsCrumbs
              // In a room the bar is the room's: the path and its buttons.
              // Search, the wapp's menu and the list's actions belong to the
              // list, one step back.
              ? _roomsBarActions()
              : [
                  ..._channelIndicators(),
                  // The screen's own title-bar icons ("appbar": true).
                  ..._titleBarActions(_tabScreens[idx]),
                  // A menu screen that asks for it ("appbar": true) also gets a
                  // direct icon here, left of the ☰. Search is the case this is
                  // for: burying it in a menu makes people not use it, and a
                  // whole tab for something you reach for once an hour is worse.
                  ..._appBarPanelButtons(),
                  // The conversation list's own actions (search + the wapp's
                  // slot:"list" actions) — here rather than in a row of their own
                  // above the list.
                  ..._convListActions(convGroup, threadOpen: thread != null),
                  // A single top-right options menu (☰). When a conversation thread is
                  // open its room actions (e.g. Recurring bulletin, Private) are folded
                  // in at the top — no separate gear icon.
                  _buildWappOptionsMenu(
                    roomActions: (thread != null && convGroup != null)
                        ? convGroup
                              .childrenOf('action')
                              .where(
                                (a) =>
                                    (a.getString('slot') ?? 'list') == 'room',
                              )
                              .toList()
                        : const [],
                    // Per-conversation toggles (e.g. Include my location) folded into the
                    // same menu, checkable, when a conversation room is open.
                    roomToggles: (thread != null && convGroup != null)
                        ? convGroup
                              .childrenOf('field')
                              .where(
                                (f) =>
                                    f.type == 'bool' &&
                                    (f.getString('slot') ?? '') == 'menu',
                              )
                              .toList()
                        : const [],
                    roomConvField: convField,
                    roomConvId: _convOpenId,
                    // Independent of `thread` (which is narrow-layout only):
                    // a wide window shows list + thread side by side and still
                    // needs Block/Mute/Close for whatever is open.
                    convActionsField: convGroup?.name ?? 'conversations',
                    convActionsId: convGroup == null ? null : _convOpenId,
                  ),
                ],
        ),
        body: tabView,
      ),
    );
  }

  /// Icon for a tab screen: the screen's declared `icon`, else inferred from
  /// its name.
  IconData _tabIcon(int i) {
    final declared = _tabScreens[i].getString('icon');
    if (declared != null && declared.isNotEmpty)
      return geoUiResolveIcon(declared);
    return _iconForScreen(_tabNames[i]);
  }

  /// True if [s] is the dedicated Geo Chat tab (a screen whose content is the
  /// `geochat` chat field).
  bool _isGeoChatScreen(GeoUiBlock s) => s.children.any(
    (c) => c.keyword == 'field' && c.type == 'chat' && c.name == 'geochat',
  );

  /// Push this wapp's total unread (all conversation stores + geo-chat) to the
  /// launcher tile badge (e.g. the APRS app icon on the main panel), keyed by
  /// the same folder id the launcher uses.
  void _syncAppBadge() {
    var total = _geoUnread;
    for (final s in _convStores.values) {
      total += s.totalUnread;
    }
    WappUnreadService.instance.setCount(
      BackgroundWappManager.folderName(widget.wappDir),
      total,
    );
  }

  /// Total unread across the conversation stores of a tab screen (Messages).
  int _tabUnread(int i) {
    var n = 0;
    for (final g in _tabScreens[i].children) {
      if (g.keyword == 'group' && g.type == 'conversations') {
        n += _convStore(g.name ?? 'conversations').totalUnread;
      }
    }
    return n;
  }

  /// Rail/tab icon for tab [i] with an unread badge: the Geo Chat tab uses the
  /// geo-chat counter; a Messages (conversations) tab uses the summed unread of
  /// its conversations.
  Widget _railIcon(int i, {required bool selected}) {
    final icon = Icon(
      _tabIcon(i),
      color: selected ? ChatPalette.accent : ChatPalette.secondary,
    );
    final count = _isGeoChatScreen(_tabScreens[i]) ? _geoUnread : _tabUnread(i);
    if (count <= 0) return icon;
    return Badge(
      label: Text(count > 99 ? '99+' : '$count'),
      textColor: Colors.white,
      backgroundColor: const Color(0xFFda3633),
      child: icon,
    );
  }

  /// An icon for a menu-screen entry, picked from its name (falls back to a
  /// generic panel icon). Purely cosmetic.
  IconData _iconForScreen(String name) {
    switch (name.toLowerCase()) {
      case 'activity':
      case 'home':
      case 'feed':
        return Icons.home_outlined;
      case 'messenger':
      case 'messages':
        return Icons.mail_outline;
      case 'map':
        return Icons.map_outlined;
      case 'geo chat':
      case 'geochat':
      case 'chat':
        return Icons.forum_outlined;
      case 'follows':
      case 'following':
        return Icons.people_outline;
      case 'folders':
        return Icons.folder_shared;
      case 'sharing':
      case 'share':
        return Icons.share;
      case 'library':
      case 'files':
        return Icons.folder;
      case 'settings':
        return Icons.settings;
      case 'tools':
        return Icons.build;
      case 'keys':
        return Icons.key;
      case 'beacon':
        return Icons.cell_tower;
      case 'about':
        return Icons.info_outline;
      default:
        return Icons.dashboard_outlined;
    }
  }

  /// Screen-level actions of the active tab when it is a people screen. People
  /// screens fill the body, so their actions have no inline home — they live in
  /// the top-right options menu instead of a separate in-panel dropdown.
  /// The icon a menu screen shows (its declared `icon`, else the name mapper).
  IconData _panelIcon(int i) {
    final declared = _menuScreens[i].getString('icon');
    return (declared != null && declared.isNotEmpty)
        ? geoUiResolveIcon(declared)
        : _iconForScreen(_menuNames[i]);
  }

  /// Fire one wapp action by name (the same message an inline `<action>` sends).
  void _onWappAction(String action) {
    _engine.sendMessage(jsonEncode({'type': 'action', 'action': action}));
    _engine.handleEvent();
    _drainOutbox();
  }

  /// Icon buttons in the app bar for menu screens flagged `"appbar": true`.
  /// They open exactly the same panel the options menu would — unless the screen
  /// also says `"popup": true`, in which case its actions ARE the button: a
  /// popup menu that fires them directly. A "+" that costs one tap to reach
  /// "Open a link" / "Share a folder" should not open a page to do it.
  /// A screen's `$type:"header-actions"` group that says `"appbar": true`,
  /// drawn in the title bar (wapp-interfaces.md 14.2): its actions as icons,
  /// a nested `$type:"menu"` group as a popup. The screen does not draw it
  /// again (GeoUiScreenRenderer skips it). An action the wapp hid
  /// (`<name>__hidden`) is left out, so the icons follow the state shown.
  List<Widget> _titleBarActions(GeoUiBlock? screen) {
    if (screen == null) return const [];
    bool hidden(String n) => _fieldValues['${n}__hidden'] == true;
    Widget button(GeoUiBlock a) => IconButton(
          icon: Icon(geoUiResolveIcon(a.getString('icon') ?? 'settings')),
          tooltip: _i18n.resolve(a.getString('tip') ??
              a.getString('label') ??
              a.name!),
          onPressed: () => _sendCommand(a.name!),
        );
    final out = <Widget>[];
    for (final g in screen.children) {
      if (g.keyword != 'group' ||
          g.type != 'header-actions' ||
          g.getBool('appbar') != true) {
        continue;
      }
      for (final c in g.children) {
        if (c.keyword == 'action' && (c.name ?? '').isNotEmpty) {
          if (!hidden(c.name!)) out.add(button(c));
        } else if (c.keyword == 'group' && c.type == 'menu') {
          final items = c
              .childrenOf('action')
              .where((a) => (a.name ?? '').isNotEmpty && !hidden(a.name!))
              .toList();
          if (items.isEmpty) continue;
          out.add(PopupMenuButton<String>(
            icon: Icon(geoUiResolveIcon(c.getString('icon') ?? 'more_vert')),
            tooltip: _i18n.resolve(c.getString('tip') ?? 'More'),
            onSelected: _sendCommand,
            itemBuilder: (_) => [
              for (final a in items)
                PopupMenuItem<String>(
                  value: a.name!,
                  child: Row(children: [
                    Icon(geoUiResolveIcon(a.getString('icon') ?? 'settings'),
                        size: 20),
                    const SizedBox(width: 10),
                    Text(_i18n.resolve(a.getString('label') ?? a.name!)),
                  ]),
                ),
            ],
          ));
        }
      }
    }
    return out;
  }

  List<Widget> _appBarPanelButtons() {
    final out = <Widget>[];
    for (var i = 0; i < _menuScreens.length; i++) {
      if (_menuScreens[i].getBool('appbar') != true) continue;
      final name = _menuNames[i];

      if (_menuScreens[i].getBool('popup') == true) {
        final actions = _menuScreens[i]
            .childrenOf('action')
            .where((a) => (a.name ?? '').isNotEmpty)
            .toList();
        if (actions.isEmpty) continue;
        // One action → the icon IS the action. A menu holding a single item
        // asks for a second tap to say what the icon already said.
        if (actions.length == 1) {
          // A normal-sized IconButton: the shrunk app-bar constraints make the
          // tappable box noticeably smaller than the glyph, and a primary
          // action you reach for constantly must not need an accurate aim.
          out.add(
            IconButton(
              icon: Icon(_panelIcon(i)),
              tooltip: _i18n.resolve(actions.first.getString('label') ?? name),
              // Same slim box as the ☰ beside it: the default 48dp one left a
              // visible hole between this icon and the menu. Tall enough to
              // hit, not wide enough to push the neighbours away.
              padding: _kAppBarIconPad,
              constraints: const BoxConstraints(minWidth: 0, minHeight: 48),
              visualDensity: VisualDensity.compact,
              // The theme pads every button's tap target out to 48dp, which
              // is what kept the gap open however slim the box was made.
              style: IconButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () => _onWappAction(actions.first.name!),
            ),
          );
          continue;
        }
        out.add(
          PopupMenuButton<String>(
            tooltip: _i18n.resolve(name),
            icon: Icon(_panelIcon(i)),
            padding: _kAppBarIconPad,
            onSelected: _onWappAction,
            itemBuilder: (_) => [
              for (final a in actions)
                PopupMenuItem<String>(
                  value: a.name!,
                  child: Row(
                    children: [
                      if ((a.getString('icon') ?? '').isNotEmpty) ...[
                        Icon(geoUiResolveIcon(a.getString('icon')!), size: 20),
                        const SizedBox(width: 10),
                      ],
                      Text(_i18n.resolve(a.getString('label') ?? a.name!)),
                    ],
                  ),
                ),
            ],
          ),
        );
        continue;
      }
      // The screen's own `icon` first — the name mapper only knows a handful
      // of well-known screens and falls back to a generic dashboard glyph,
      // which is how a Search panel ended up with a grid icon.
      // A notifications panel carries its unread count on the icon — that badge
      // IS the reason to look at it.
      final isNotif = _menuScreens[i].children.any(
        (c) => c.keyword == 'field' && c.name == 'notifications',
      );
      // Any panel can carry a count on its icon by naming the field that holds
      // it (`"badge": "<field>"`). A panel you have to open to find out whether
      // it is worth opening is a panel nobody opens — the number on the glyph
      // IS the reason to look.
      final badgeField = _menuScreens[i].getString('badge') ?? '';
      final declared = badgeField.isEmpty
          ? 0
          : switch (_fieldValues[badgeField]) {
              final int v => v,
              final num v => v.toInt(),
              final String v => int.tryParse(v.trim()) ?? 0,
              _ => 0,
            };
      final unread = isNotif
          ? RnsService.instance.nostrNotificationsUnread()
          : declared;

      // A screen may be a doorway rather than a panel: `"open_wapp": "<folder>"`
      // makes its icon open that installed wapp instead of a panel of this one.
      final openWapp = _menuScreens[i].getString('open_wapp') ?? '';
      Widget button = IconButton(
        icon: Icon(_panelIcon(i)),
        tooltip: _i18n.resolve(name),
        padding: _kAppBarIconPad,
        constraints: _kAppBarIconConstraints,
        visualDensity: VisualDensity.compact,
        onPressed: () {
          if (openWapp.isNotEmpty) {
            openWappByFolder(openWapp, navigator: Navigator.of(context));
            return;
          }
          // (marking read happens in _buildNotificationsScreen, so every route
          // into the panel clears the badge — not just this one)
          setState(() {
            _panelScreen = _menuScreens[i];
            _panelName = name;
            // A title left behind by an earlier ui.screen.open belongs to THAT
            // panel — without this, opening Search after a torrent's Listing
            // shows the torrent's name over the search box.
            _panelTitle = null;
          });
        },
      );
      if (unread > 0) {
        button = Badge.count(count: unread, child: button);
      }
      out.add(button);
    }
    return out;
  }

  /// The conversation list's actions, rendered in the AppBar left of the ☰:
  /// people-search plus the wapp's `slot:"list"` actions (e.g. "New message",
  /// "Join a group"). They used to be a blue icon row above the list, which cost
  /// a whole screen row to carry two or three icons. Hidden while a thread is
  /// open — that thread owns the AppBar, and its `slot:"room"` actions are in ☰.
  List<Widget> _convListActions(
    GeoUiBlock? convGroup, {
    required bool threadOpen,
  }) {
    if (convGroup == null || threadOpen) return const [];
    final field = convGroup.name ?? 'conversations';
    // Compact hit boxes: a wapp can declare three of these (Circles: new, join,
    // plus search) and at the default 48dp pitch they sprawl across the bar and
    // squeeze the title. Grouped tight, they read as one cluster next to the ☰.
    const dense = BoxConstraints.tightFor(width: 36, height: 36);
    return [
      IconButton(
        tooltip: tr(_convSearching ? 'wapp_host.search.close' : 'wapp_host.search.find_user'),
        icon: Icon(_convSearching ? Icons.close : Icons.search),
        padding: EdgeInsets.zero,
        constraints: dense,
        visualDensity: VisualDensity.compact,
        onPressed: () => setState(() => _convSearching = !_convSearching),
      ),
      for (final a in convGroup.childrenOf('action'))
        if ((a.getString('slot') ?? 'list') != 'room')
          IconButton(
            tooltip: _i18n.resolve(
              a.getString('tip') ?? a.getString('label') ?? a.name ?? '',
            ),
            icon: Icon(convIcon(a.getString('icon') ?? 'add')),
            padding: EdgeInsets.zero,
            constraints: dense,
            visualDensity: VisualDensity.compact,
            onPressed: () {
              _fieldValues['${field}_convo'] = _convOpenId ?? '';
              _sendCommand(a.name ?? '');
            },
          ),
      const SizedBox(width: 4),
    ];
  }

  List<GeoUiBlock> _activeScreenMenuActions() {
    final tc = _tabController;
    if (tc == null || _tabScreens.isEmpty) return const [];
    final s = _tabScreens[tc.index];
    // Screens whose body is a full-bleed field (people list or chat feed) can't
    // show inline action buttons, so their actions surface in the options menu.
    final fullBleed = s.children.any(
      (c) =>
          (c.keyword == 'field' &&
              ((c.type == 'people' && c.getBool('inline') != true) ||
                  c.type == 'chat')) ||
          (c.keyword == 'group' && c.type == 'map'),
    );
    if (!fullBleed) return const [];
    return s.children.where((c) => c.keyword == 'action').toList();
  }

  /// Compact channel/transport indicators for the AppBar (left of the menu),
  /// driven by the wapp's `ui.map.status` items. Each known channel shows as a
  /// small chip (NET, BLE, … future LoRa/radio) — coloured when active, dimmed
  /// when configured-but-inactive. Same colour scheme as the chat origin chips.
  List<Widget> _channelIndicators() {
    if (_mapStatus.isEmpty) return const [];
    // Only show a channel tag when that channel is actually available — a dimmed
    // "off" tag read as still-usable. Available ones are all green.
    const green = Color(0xFF34C759);
    final chips = <Widget>[];
    for (final s in _mapStatus) {
      final label = (s['label'] ?? '').toString();
      if (label.isEmpty || s['on'] != true) continue; // hide unavailable
      chips.add(
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            decoration: BoxDecoration(
              color: green.withAlpha(40),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: green.withAlpha(130), width: 0.6),
            ),
            child: Text(
              label.toUpperCase(),
              style: const TextStyle(
                color: green,
                fontSize: 9,
                height: 1.1,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.4,
              ),
            ),
          ),
        ),
      );
    }
    if (chips.isEmpty) return const [];
    return [
      Center(
        child: Row(mainAxisSize: MainAxisSize.min, children: chips),
      ),
      const SizedBox(width: 4),
    ];
  }

  /// Confirm, then fire the wapp's `<field>_block` for an open conversation.
  /// Same command the long-press "Block" sheet sends, so a wapp implements it
  /// once. The wapp decides what blocking means (Mail drops the sender's key,
  /// Chat drops a callsign) — the host only asks and forwards.
  Future<void> _confirmBlockConversation(
    String field,
    String id,
    String title,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('wapp_host.block.title', {'name': title})),
        content: Text(tr('wapp_host.block.body')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('common.cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              tr('wapp_host.block.button'),
              style: const TextStyle(color: Color(0xFFda3633)),
            ),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _fieldValues['${field}_convo'] = id;
    _fieldValues['${field}_blockcall'] = title;
    _sendCommand('${field}_block');
    setState(() {
      if (_convOpenId == id) _convOpenId = null;
    });
  }

  /// The command of a screen whose entire content is a single `<action>` —
  /// null when the screen has fields, groups or more than one action. Used to
  /// collapse "a panel containing one link" into the link itself.
  String? _soleAction(GeoUiBlock screen) {
    final kids = screen.children.where((c) => c.keyword != 'label').toList();
    if (kids.length != 1) return null;
    final a = kids.first;
    if (a.keyword != 'action') return null;
    final n = a.name ?? '';
    return n.isEmpty ? null : n;
  }

  /// Top-right options menu: the active screen's actions (for people screens),
  /// then any screens flagged `"menu": true` (open as panels), plus "Edit".
  Widget _buildWappOptionsMenu({
    List<GeoUiBlock> roomActions = const [],
    List<GeoUiBlock> roomToggles = const [],
    String roomConvField = '',
    String? roomConvId,
    String convActionsField = '',
    String? convActionsId,
  }) {
    final actions = _activeScreenMenuActions();
    // The open conversation's own actions (block / mute / close). They exist on
    // the message long-press sheet too, but a long-press is invisible: someone
    // being spammed looks for a menu, and this is the menu. Shown whenever a
    // conversation is open, in EVERY layout — the narrow-screen thread chrome
    // is a rendering detail, not a precondition for wanting to block.
    final convOpen = (convActionsId ?? '').isNotEmpty;
    final convItem = convOpen
        ? _convStore(convActionsField).items[convActionsId]
        : null;
    final convTitle = (convItem?.title.isNotEmpty ?? false)
        ? convItem!.title
        : (convActionsId ?? '');
    return PopupMenuButton<String>(
      icon: const Icon(Icons.menu),
      tooltip: tr('wapp_host.menu.options'),
      padding: _kAppBarIconPad,
      onSelected: (value) {
        if (value == 'edit') {
          _editThisWapp();
        } else if (value == 'uninstall') {
          unawaited(_uninstallThisWapp());
        } else if (value.startsWith('toggle:')) {
          // A per-conversation local toggle (e.g. Include my location): flip the
          // field value the next conversations_send will read.
          final n = value.substring(7);
          setState(() => _fieldValues[n] = !(_fieldValues[n] == true));
        } else if (value.startsWith('room:')) {
          // A conversation room action (e.g. Private, Recurring): tell the wapp
          // which conversation it applies to, then fire it.
          _fieldValues['${roomConvField}_convo'] = roomConvId;
          _sendCommand(value.substring(5));
        } else if (value == 'conv:block') {
          // Blocking drops the thread off the screen, so ask first — the
          // messages go with it. The wapp owns the list; this only fires the
          // same command the long-press sheet does.
          // ignore: discarded_futures
          _confirmBlockConversation(
            convActionsField,
            convActionsId!,
            convTitle,
          );
        } else if (value == 'conv:mute') {
          final store = _convStore(convActionsField);
          final was = store.items[convActionsId]?.muted ?? false;
          setState(() => store.setMuted(convActionsId!, !was));
          _syncAppBadge(); // muting drops it from the app-wide badge
        } else if (value == 'conv:close') {
          final store = _convStore(convActionsField);
          setState(() {
            store.setClosed(convActionsId!, true);
            if (_convOpenId == convActionsId) _convOpenId = null;
          });
          // Tell the wapp too (same as the long-press sheet's Close): it
          // persists the closed list and mutes the peer at ingest, so no
          // further messages OR notifications arrive for this conversation.
          _fieldValues['${convActionsField}_convo'] = convActionsId!;
          _sendCommand('${convActionsField}_close');
          _syncAppBadge();
        } else if (value.startsWith('action:')) {
          _sendCommand(value.substring(7));
        } else if (value.startsWith('wmenu:')) {
          final i = int.tryParse(value.substring(6)) ?? -1;
          if (i >= 0 && i < _wappMenu.length) {
            final it = _wappMenu[i];
            final cmd = '${it['command'] ?? ''}';
            if (cmd.isNotEmpty) {
              _fieldValues['menu_id'] = '${it['id'] ?? ''}';
              _sendCommand(cmd);
            }
          }
        } else if (value.startsWith('panel:')) {
          final i = int.tryParse(value.substring(6)) ?? -1;
          if (i >= 0 && i < _menuScreens.length) {
            // Doorway screens (`"open_wapp"`) route to the other wapp from the
            // options menu too, so both ways in behave identically.
            final target = _menuScreens[i].getString('open_wapp') ?? '';
            if (target.isNotEmpty) {
              openWappByFolder(target, navigator: Navigator.of(context));
              return;
            }
            // A menu screen whose whole body is ONE action is a button wearing
            // a screen's clothes: pushing a full page to show a single link
            // ("Start a chat" → "New chat") is a step that exists only because
            // of how the wapp declared it. Fire the action instead.
            final only = _soleAction(_menuScreens[i]);
            if (only != null) {
              _sendCommand(only);
              return;
            }
            setState(() {
              _panelScreen = _menuScreens[i];
              _panelName = _menuNames[i];
              _panelTitle = null; // same leak as the appbar route
            });
          }
        }
      },
      itemBuilder: (_) => [
        if (convOpen) ...[
          PopupMenuItem<String>(
            value: 'conv:mute',
            child: ListTile(
              leading: Icon(
                (convItem?.muted ?? false)
                    ? Icons.notifications_off
                    : Icons.notifications_none,
              ),
              title: Text(
                tr((convItem?.muted ?? false) ? 'wapp_host.conv.unmute' : 'wapp_host.conv.mute'),
              ),
              contentPadding: EdgeInsets.zero,
              dense: true,
            ),
          ),
          PopupMenuItem<String>(
            value: 'conv:close',
            child: ListTile(
              leading: const Icon(Icons.close),
              title: Text(tr('wapp_host.conv.close')),
              contentPadding: EdgeInsets.zero,
              dense: true,
            ),
          ),
          PopupMenuItem<String>(
            value: 'conv:block',
            child: ListTile(
              leading: const Icon(Icons.block, color: Color(0xFFda3633)),
              title: Text(
                'Block $convTitle',
                style: const TextStyle(color: Color(0xFFda3633)),
                overflow: TextOverflow.ellipsis,
              ),
              contentPadding: EdgeInsets.zero,
              dense: true,
            ),
          ),
          const PopupMenuDivider(),
        ],
        for (final f in roomToggles)
          CheckedPopupMenuItem<String>(
            value: 'toggle:${f.name ?? ''}',
            checked: _fieldValues[f.name] == true,
            child: Text(_i18n.resolve(f.getString('label') ?? f.name ?? '')),
          ),
        if (roomToggles.isNotEmpty && (roomActions.isNotEmpty))
          const PopupMenuDivider(),
        for (final a in roomActions)
          PopupMenuItem<String>(
            value: 'room:${a.name ?? ''}',
            child: ListTile(
              leading: Icon(convIcon(a.getString('icon') ?? 'settings')),
              title: Text(_i18n.resolve(a.getString('label') ?? a.name ?? '')),
              contentPadding: EdgeInsets.zero,
              dense: true,
            ),
          ),
        if (roomActions.isNotEmpty || roomToggles.isNotEmpty)
          const PopupMenuDivider(),
        // The wapp's own entries (`ui.menu.set`), first: what it lists there
        // changes with its state (a mailbox's folders and their counts).
        for (var i = 0; i < _wappMenu.length; i++)
          if (_wappMenu[i]['divider'] == true)
            const PopupMenuDivider()
          else
            PopupMenuItem<String>(
              value: 'wmenu:$i',
              child: _wappMenuTile(_wappMenu[i]),
            ),
        if (_wappMenu.isNotEmpty) const PopupMenuDivider(),
        for (final a in actions)
          PopupMenuItem<String>(
            value: 'action:${a.name ?? ''}',
            child: ListTile(
              leading: Icon(
                geoUiResolveIcon(a.getString('icon') ?? 'settings'),
              ),
              title: Text(_i18n.resolve(a.getString('label') ?? a.name ?? '')),
              contentPadding: EdgeInsets.zero,
              dense: true,
            ),
          ),
        if (actions.isNotEmpty) const PopupMenuDivider(),
        for (var i = 0; i < _menuScreens.length; i++)
          // `"appbar_only": true`: the icon in the bar is the way in, so the
          // menu does not list it a second time.
          if (_menuScreens[i].getBool('appbar_only') != true)
          PopupMenuItem<String>(
            value: 'panel:$i',
            child: ListTile(
              // The screen's own icon when it declares one — the name mapper
              // only knows a few well-known screens (Search and Relay servers
              // both came out as a generic grid).
              leading: Icon(_panelIcon(i)),
              title: Text(_i18n.resolve(_menuNames[i])),
              contentPadding: EdgeInsets.zero,
              dense: true,
            ),
          ),
        if (_menuScreens.isNotEmpty) const PopupMenuDivider(),
        PopupMenuItem<String>(
          value: 'edit',
          child: ListTile(
            leading: const Icon(Icons.edit),
            // "Edit" alone reads as "edit something in this wapp" — the note,
            // the message, whatever is on screen. It opens the wapp's SOURCE in
            // the editor, which is a very different thing to click by accident.
            title: Text(tr('wapp_host.menu.edit_wapp')),
            contentPadding: EdgeInsets.zero,
            dense: true,
          ),
        ),
        // A wapp the app did not ship (installed from a file, or passed on
        // by someone) is listed in no store, so its own menu is where it is
        // removed.
        if (!_bundled && !_isAppCreator)
          PopupMenuItem<String>(
            value: 'uninstall',
            child: ListTile(
              leading: const Icon(Icons.delete_outline),
              title: Text(tr('wapp_host.menu.uninstall')),
              contentPadding: EdgeInsets.zero,
              dense: true,
            ),
          ),
      ],
    );
  }

  Widget _buildScreen(GeoUiBlock screen) {
    // Check if this screen has a map group
    final mapGroup = screen.children
        .where((c) => c.keyword == 'group' && c.type == 'map')
        .firstOrNull;
    if (mapGroup != null) return _buildMapScreen(screen, mapGroup);

    // Native graph group — a generic `$type:"graph"` node-link surface,
    // rendered full-bleed by the graph3d 3D engine. Mirrors the map
    // full-bleed branch.
    final graphGroup = screen.children
        .where((c) => c.keyword == 'group' && c.type == 'graph')
        .firstOrNull;
    if (graphGroup != null) return _buildGraphScreen(screen, graphGroup);

    // Conversations (generic, data-driven messenger primitive) — host renders
    // the contact list + chat view from the wapp-pushed ConversationStore.
    // Rooms view — a `$type:"rooms"` group renders the Discord-like layout
    // (icon rail + chat + members). Checked before conversations.
    final roomsGroup = screen.children
        .where((c) => c.keyword == 'group' && c.type == 'rooms')
        .firstOrNull;
    if (roomsGroup != null) return _buildRoomsScreen(screen, roomsGroup);

    final convoGroup = screen.children
        .where((c) => c.keyword == 'group' && c.type == 'conversations')
        .firstOrNull;
    if (convoGroup != null)
      return _buildConversationsScreen(screen, convoGroup);

    // Folder view — a `$type:"rail"` field renders a left navigation rail of
    // (permitted) sub-folders alongside the active area (a chat field). Generic:
    // the wapp pushes rail items via ui.rail.set and the chat via ui.chat.*.
    final railField = screen.children
        .where((c) => c.keyword == 'field' && c.type == 'rail')
        .firstOrNull;
    if (railField != null) return _buildFolderView(screen, railField);

    // Video group (movies wapp) — host renders the media_kit surface
    // with the screen's other children (the header-actions menu) as an
    // overlay so pick_video / pick_subtitle stay reachable.
    final videoGroup = screen.children
        .where((c) => c.keyword == 'group' && c.type == 'video')
        .firstOrNull;
    if (videoGroup != null) return _buildVideoScreen(screen, videoGroup);

    // Tasks viewer — host renders cards from the cached MonitoredTask
    // snapshot kept in _taskSnapshot, refreshed each time the wapp polls.
    final hasTasksGroup = screen.children.any(
      (c) => c.keyword == 'group' && c.type == 'tasks',
    );
    if (hasTasksGroup) {
      return _buildTasksScreen();
    }

    // Projects picker (App Creator) — host renders a list of installed
    // wapps so the user can pick one to edit or start a new one.
    final hasProjectsGroup = screen.children.any(
      (c) => c.keyword == 'group' && c.type == 'projects',
    );
    if (hasProjectsGroup) {
      return _buildProjectsScreen();
    }

    // Output-only screen (e.g. Shop catalog) — no command input
    final hasOutputGroup = screen.children.any(
      (c) => c.keyword == 'group' && c.type == 'output',
    );
    if (hasOutputGroup) {
      return _buildOutputScreen();
    }

    // Cards screen (Wapp Store catalog) — the wapp pushes structured cards via
    // `ui.data` (target "catalog") and the host renders + drives their actions.
    final cardsGroup = screen.children
        .where((c) => c.keyword == 'group' && c.type == 'cards')
        .firstOrNull;
    if (cardsGroup != null) {
      return _buildCardsScreen(screen, cardsGroup);
    }

    // Functionalities browser — system wapp that lists all registered
    // functionalities, their providers, and lets the user pick defaults.
    final hasFunctionalitiesGroup = screen.children.any(
      (c) => c.keyword == 'group' && c.type == 'functionalities',
    );
    if (hasFunctionalitiesGroup) {
      return _buildFunctionalitiesScreen();
    }

    // Sources manager — install wapp's Settings tab. Shows the
    // current repository list (pushed by the wapp via store.sources)
    // with add+remove affordances and URL validation.
    final hasSourcesGroup = screen.children.any(
      (c) => c.keyword == 'group' && c.type == 'sources',
    );
    if (hasSourcesGroup) {
      return _buildSourcesScreen();
    }

    // UI editor — App Creator's UI tab. A split Code/Visual editor
    // that lets the author click-to-edit GeoUI blocks or drop into
    // raw JSON. Bound to `_fieldValues['source_ui']`.
    final hasUiEditorGroup = screen.children.any(
      (c) => c.keyword == 'group' && c.type == 'ui-editor',
    );
    if (hasUiEditorGroup) {
      return _buildUiEditorScreen();
    }

    // Tests — App Creator's Tests tab. Custom panel that lists the
    // edited wapp's test cases and runs them (see _buildTestsScreen).
    // Only in the editor; the generic Tests screen (button + log) is
    // replaced by the richer panel.
    if (_isAppCreator &&
        ((screen.name ?? '') == 'Tests' ||
            screen.children.any(
              (c) => c.keyword == 'action' && c.name == 'run-tests',
            ))) {
      return _buildTestsScreen();
    }

    // Translations editor — App Creator's Translations tab. Edits
    // the wapp's `lang/<locale>.json` sidecars as a flat key-value
    // table per locale; the install pipeline ships whichever locales
    // the author filled in.
    // The Translations screen in home.ui.json carries only a generic
    // `$type:"split"` group — same as the Files screen — so a type check
    // can't tell them apart and it used to fall through to the Files
    // editor. Disambiguate by the (non-localized) screen name. The
    // `contains` also matches an `@screen.translations` i18n sentinel.
    final hasTranslationsGroup =
        screen.children.any(
          (c) => c.keyword == 'group' && c.type == 'translations',
        ) ||
        (screen.name ?? '').toLowerCase().contains('translation');
    if (hasTranslationsGroup) {
      return _buildTranslationsScreen();
    }

    // Terminal screen — has output + command input
    final hasTerminal = screen.children.any(
      (c) =>
          c.keyword == 'group' && c.children.any((gc) => gc.keyword == 'watch'),
    );
    if (hasTerminal) {
      return _buildTerminalScreen();
    }

    // Files screen (App Creator) — a `$type:"split"` group. Render the
    // proper file-list + full-height code editor instead of falling
    // through to the Settings form (which is the wrong UI and overflows
    // because of its fixed-height identity box).
    final hasSplit = screen.children.any(
      (c) => c.keyword == 'group' && c.type == 'split',
    );
    if (hasSplit) return _filesEditorBody();

    // People screen — a screen carrying a `$type:"people"` field renders as
    // a full-height social list (sections + rows + actions) with the screen's
    // own action buttons (e.g. "Follow a callsign") as a compact header row.
    final membersField = screen.children
        .where((c) => c.keyword == 'field' && c.type == 'members')
        .firstOrNull;
    if (membersField != null) return _buildMembersScreen(membersField);
    // `"inline": true` keeps a people list inside an ordinary screen, among
    // its other fields and buttons (Devices' "Reaches" on a station's page):
    // the full-height list would swallow everything else on it.
    final peopleField = screen.children
        .where((c) =>
            c.keyword == 'field' &&
            c.type == 'people' &&
            c.getBool('inline') != true)
        .firstOrNull;
    if (peopleField != null) return _buildPeopleScreen(screen, peopleField);

    // The internet side of NOSTR: relays (where posts come from) and Blossom
    // servers (where their images come from). Host-built — the wapp owns
    // neither list — and opted into with a field named `nostr_internet`.
    final netField = screen.children
        .where((c) => c.keyword == 'field' && c.name == 'nostr_internet')
        .firstOrNull;
    if (netField != null) return _buildNostrInternetScreen();

    // Notifications panel — who reacted to, replied to or reposted MY posts.
    // Host-built (the data is NOSTR, not the wapp's), opted into with a field
    // named `notifications`.
    final notifField = screen.children
        .where((c) => c.keyword == 'field' && c.name == 'notifications')
        .firstOrNull;
    if (notifField != null) return _buildNotificationsScreen();

    // Search panel — a query box on top of a read-only results feed. Detected
    // by a `search_results` chat field (any wapp can opt in with that name).
    final searchField = screen.children
        .where(
          (c) =>
              c.keyword == 'field' &&
              c.type == 'chat' &&
              c.name == 'search_results',
        )
        .firstOrNull;
    if (searchField != null) return _buildSearchScreen(screen, searchField);

    // Feed screen — a screen whose only content is a single `$type:"chat"`
    // field (e.g. the Activity tab) renders as a full-height feed + composer
    // (Twitter-style), not a fixed-height box inside a scroll form.
    final directChat = screen.children
        .where((c) => c.keyword == 'field' && c.type == 'chat')
        .toList();
    final hasGroups = screen.children.any((c) => c.keyword == 'group');
    if (directChat.length == 1 && !hasGroups) {
      // The geo-chat field gets the dedicated Live|Beacons panel; any other
      // chat-only screen is a plain full-height feed.
      if ((directChat.first.name ?? '') == 'geochat') {
        return _buildGeoChatScreen();
      }
      return _buildChatFeedScreen(directChat.first);
    }

    // Settings-like screen — use GeoUI renderer
    return _buildSettingsScreen(screen);
  }

  /// Search panel: a query box over a read-only results feed (the post cards +
  /// tap→thread/profile wiring), and — when the wapp declares them — its own
  /// filter fields between the two.
  ///
  /// Searching happens AS YOU TYPE (debounced): a Search button that has to be
  /// pressed is one step nobody takes, and the wapp's query fans out to the
  /// local index and every relay, internet and Reticulum alike.
  Widget _buildSearchScreen(GeoUiBlock screen, GeoUiBlock chatField) {
    void run() {
      _fieldValues['search_input'] = _nostrSearchCtl.text.trim();
      _sendCommand('search_go');
    }

    // Everything the wapp put on the panel other than the query box and the
    // results feed: its filters. Rendered through the normal GeoUI renderer so
    // a wapp can add a filter without the host learning about it.
    final filters = screen.children
        .where(
          (c) =>
              c.keyword == 'field' &&
              c.name != 'search_results' &&
              c.name != 'search_input',
        )
        .toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _nostrSearchCtl,
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => run(),
                  onChanged: (_) {
                    setState(() {}); // the clear button
                    _searchDebounce?.cancel();
                    _searchDebounce = Timer(
                      const Duration(milliseconds: 250),
                      run,
                    );
                  },
                  decoration: InputDecoration(
                    hintText: tr('wapp_host.nostr.search_hint'),
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _nostrSearchCtl.text.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.close, size: 18),
                            tooltip: tr('wapp_host.search.clear'),
                            onPressed: () {
                              _nostrSearchCtl.clear();
                              run();
                              setState(() {});
                            },
                          ),
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        // The wapp's filters, as one compact line of chips.
        //
        // Rendering them through the ordinary form renderer gave a stack of
        // full-width segmented buttons that wrapped their own labels ("Everyt
        // hing", "An y tim e") and pushed the results off the screen. Filters
        // are an adjustment, not a form: they belong on one scrollable line.
        if (filters.isNotEmpty) _buildSearchFilterBar(filters),
        Divider(
          height: 1,
          color: Theme.of(context).colorScheme.outlineVariant.withAlpha(60),
        ),
        Expanded(child: _buildChatFeedScreen(chatField)),
      ],
    );
  }

  /// Relays + Blossom servers, both editable.
  ///
  /// Before this the relay list was read-only (you could see them and nothing
  /// else) and the Blossom servers — the machines every image in the feed is
  /// fetched from, and every picture you share is uploaded TO — were a constant
  /// buried in the transfer code. You could not see them, let alone choose them.
  Widget _buildNostrInternetScreen() {
    final cs = Theme.of(context).colorScheme;
    final rns = RnsService.instance;
    final relays = rns.nostrRelays();
    final blossom = rns.blossomServers();

    Color statusColour(String s) => switch (s) {
      'connected' => const Color(0xFF4CC38A),
      'connecting' => const Color(0xFFE0A93A),
      _ => cs.onSurfaceVariant,
    };

    Widget sectionTitle(String text, String tip) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            text,
            style: TextStyle(
              color: cs.primary,
              fontWeight: FontWeight.w700,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 2),
          Text(tip, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
        ],
      ),
    );

    Widget addRow({
      required TextEditingController ctl,
      required String hint,
      required VoidCallback onAdd,
    }) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: ctl,
              onSubmitted: (_) => onAdd(),
              decoration: InputDecoration(
                isDense: true,
                hintText: hint,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(onPressed: onAdd, child: Text(tr('common.add'))),
        ],
      ),
    );

    return ListView(
      children: [
        sectionTitle(
          tr('wapp_host.nostr.relays'),
          tr('wapp_host.nostr.relays.help'),
        ),
        for (final r in relays)
          SwitchListTile(
            value: r['enabled'] != false,
            onChanged: (on) {
              rns.nostrRelayEnable('${r['uri']}', on);
              setState(() {});
            },
            title: Text(
              '${r['uri']}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
            subtitle: Row(
              children: [
                Icon(
                  Icons.circle,
                  size: 8,
                  color: statusColour('${r['status']}'),
                ),
                const SizedBox(width: 6),
                Text(
                  '${r['status']} · ${r['scheme']}',
                  style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                ),
              ],
            ),
            secondary: IconButton(
              icon: const Icon(Icons.delete_outline, size: 20),
              tooltip: tr('common.remove'),
              onPressed: () {
                rns.nostrRelayRemove('${r['uri']}');
                setState(() {});
              },
            ),
            dense: true,
          ),
        addRow(
          ctl: _relayAddCtl,
          hint: 'wss://relay.example.com  |  rns://<id>  |  local',
          onAdd: () {
            if (rns.nostrRelayAdd(_relayAddCtl.text.trim())) {
              _relayAddCtl.clear();
            }
            setState(() {});
          },
        ),
        const SizedBox(height: 8),
        sectionTitle(
          tr('wapp_host.nostr.blossom'),
          tr('wapp_host.nostr.blossom.help'),
        ),
        for (final b in blossom)
          ListTile(
            dense: true,
            leading: Icon(Icons.image_outlined, color: cs.onSurfaceVariant),
            title: Text(
              b,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline, size: 20),
              tooltip: tr('common.remove'),
              onPressed: () {
                rns.blossomRemove(b);
                setState(() {});
              },
            ),
          ),
        if (blossom.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              tr('wapp_host.nostr.blossom.none'),
              style: TextStyle(fontSize: 11, color: cs.error),
            ),
          ),
        addRow(
          ctl: _blossomAddCtl,
          hint: 'https://blossom.example.com',
          onAdd: () {
            if (rns.blossomAdd(_blossomAddCtl.text.trim())) {
              _blossomAddCtl.clear();
            }
            setState(() {});
          },
        ),
        const SizedBox(height: 24),
      ],
    );
  }

  final _relayAddCtl = TextEditingController();
  final _blossomAddCtl = TextEditingController();

  /// Reactions, replies and reposts of MY posts — the Twitter "Notifications"
  /// tab. Rows read as a sentence ("X liked your post"), with the post they are
  /// about underneath, and tapping one opens the thread.
  Widget _buildNotificationsScreen() {
    final cs = Theme.of(context).colorScheme;
    final events = RnsService.instance.nostrNotifications();

    // Looking at the panel IS reading them. This is the one choke point every
    // route ends up at — the appbar icon, the overflow menu, and ui.screen.open
    // — so marking here covers all three, where before only the appbar icon did
    // (and the badge stayed lit for the other two).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      RnsService.instance.nostrNotificationsMarkRead();
      // And the bell and the OS shade agree: this panel lists every
      // notification of this wapp, so they are all seen (one rule, the core's).
      NotificationService.instance.markSeen('wapp:$_wappName', all: true);
      if (mounted) setState(() {});
    });
    if (events.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.notifications_none,
              size: 40,
              color: cs.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text(tr('wapp_host.activity.none'), style: TextStyle(color: cs.onSurfaceVariant)),
            const SizedBox(height: 4),
            Text(
              tr('wapp_host.activity.none.help'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
          ],
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: events.length,
      separatorBuilder: (_, _) =>
          Divider(height: 1, color: cs.outlineVariant.withAlpha(45)),
      itemBuilder: (_, i) {
        final e = events[i];
        final kind = (e['kind'] as num?)?.toInt() ?? 0;
        final pubkey = (e['pubkey'] ?? '').toString();
        final short = pubkey.length >= 12 ? pubkey.substring(0, 12) : pubkey;
        final prof = RnsService.instance.nostrProfileByShort12(short);
        // Name resolution order: a known profile name, else the callsign for the
        // pubkey (observed one, else the derived X1<short>), and only as a last
        // resort the raw hex prefix — a 12-char hex string like "1b4e5d3686a0"
        // is unreadable and was showing verbatim in the notifications panel.
        final call = pubkey.length == 64
            ? RnsService.instance.callsignForHex(pubkey)
            : '';
        final who = (prof['name'] ?? '').isNotEmpty
            ? prof['name']!
            : (call.isNotEmpty ? call : (short.isEmpty ? 'someone' : short));
        final content = (e['content'] ?? '').toString();

        // What happened, in the user's words.
        // A kind-1 that p-tags me is only a REPLY when it e-tags one of my
        // posts. Without that it is a mention — and calling every mention a
        // reply sent people looking for a conversation that does not exist.
        final isReply =
            kind == 1 &&
            (((e['tags'] as List?) ?? const []).any(
              (t) => t is List && t.isNotEmpty && '${t[0]}' == 'e',
            ));
        final (IconData icon, Color colour, String what) = switch (kind) {
          7 =>
            content.trim() == '-' || content.trim() == '👎'
                ? (
                    Icons.thumb_down,
                    const Color(0xFFE05561),
                    'downvoted your post',
                  )
                : content.trim() == '+' || content.trim() == '👍'
                ? (Icons.thumb_up, const Color(0xFF4CC38A), 'upvoted your post')
                : (Icons.favorite, Colors.pink, 'liked your post'),
          6 => (Icons.repeat, const Color(0xFF00BA7C), 'reposted your post'),
          _ =>
            isReply
                ? (Icons.chat_bubble, ChatPalette.accent, 'replied to you')
                : (Icons.alternate_email, ChatPalette.accent, 'mentioned you'),
        };

        // The post it is about: a reply carries its text, a reaction does not.
        final body = kind == 1 ? content : '';
        final ts = ((e['created_at'] as num?)?.toInt() ?? 0) * 1000;

        return ListTile(
          leading: CircleAvatar(
            radius: 18,
            backgroundColor: colour.withValues(alpha: 0.15),
            child: Icon(icon, size: 18, color: colour),
          ),
          title: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: who,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                TextSpan(text: ' $what'),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: body.isEmpty
              ? (ts > 0
                    ? Text(
                        timeAgo(DateTime.fromMillisecondsSinceEpoch(ts)),
                        style: TextStyle(
                          fontSize: 11,
                          color: cs.onSurfaceVariant,
                        ),
                      )
                    : null)
              : Text(body, maxLines: 2, overflow: TextOverflow.ellipsis),
          onTap: () => _openNotificationTarget(e),
        );
      },
    );
  }

  /// Open the post a notification is about.
  ///
  /// The post is usually in the local archive (it is normally MY post), but it
  /// does not have to be — a reaction can arrive for something I wrote on
  /// another device, and then the tap did nothing at all. So: archive first,
  /// then the relay store, then ask the relays and open it when it lands.
  void _openNotificationTarget(Map<String, dynamic> e) {
    String rootId = '';
    final tags = (e['tags'] as List?) ?? const [];
    for (final t in tags) {
      if (t is List && t.length >= 2 && '${t[0]}' == 'e') {
        rootId = '${t[1]}';
        break;
      }
    }

    // A mention (a kind-1 that p-tags me but e-tags nothing of mine) IS the
    // post — open it, not a root it does not have.
    if (rootId.isEmpty) rootId = (e['id'] ?? '').toString();
    if (rootId.isEmpty) return;

    final local = _postFromArchive(rootId);
    if (local != null) {
      _openActivityThread(local);
      return;
    }

    final ev = RnsService.instance.nostrEventById(rootId);
    if (ev != null) {
      _openActivityThread(_postFromEvent(ev));
      return;
    }
    // Not here yet — it has just been requested from the relays. Say so, and
    // open it as soon as it lands rather than leaving the tap looking broken.
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(tr('wapp_host.nostr.fetching'))));
    _openWhenFound<Map<String, dynamic>>(
      () => RnsService.instance.nostrEventById(rootId),
      (ev) => _openActivityThread(_postFromEvent(ev)),
      listen: RnsService.instance.addNostrListener,
      unlisten: RnsService.instance.removeNostrListener,
      giveUp: const Duration(seconds: 6),
    );
  }

  /// Opens what [lookup] finds, now or at the first change [listen] reports
  /// after which it finds it; quietly gives up after [giveUp]. No polling:
  /// the activity archive ([_activityRev]) and the NOSTR hub both say when
  /// something landed.
  void _openWhenFound<T extends Object>(
    T? Function() lookup,
    void Function(T) open, {
    required void Function(VoidCallback) listen,
    required void Function(VoidCallback) unlisten,
    Duration giveUp = const Duration(seconds: 12),
  }) {
    final now = lookup();
    if (now != null) {
      open(now);
      return;
    }
    Timer? deadline;
    late final VoidCallback check;
    void stop() {
      deadline?.cancel();
      unlisten(check);
      _pendingOpens.remove(stop);
    }

    check = () {
      if (!mounted) return stop();
      final got = lookup();
      if (got == null) return;
      stop();
      open(got);
    };
    listen(check);
    deadline = Timer(giveUp, stop);
    _pendingOpens.add(stop);
  }

  /// Cancels of [_openWhenFound] waits still pending, run on dispose.
  final List<VoidCallback> _pendingOpens = [];

  Map<String, dynamic>? _postFromArchive(String mid) =>
      _activityArchive?.byMid(mid);

  /// A raw NOSTR event as the feed's post shape.
  Map<String, dynamic> _postFromEvent(Map<String, dynamic> ev) {
    final pubkey = (ev['pubkey'] ?? '').toString();
    final content = (ev['content'] ?? '').toString();
    return {
      'mid': (ev['id'] ?? '').toString(),
      'from': pubkey.length >= 12 ? pubkey.substring(0, 12) : pubkey,
      // The card reads `text` — `body` is only the list key. Setting the wrong
      // one opened the post with an empty body.
      'text': content,
      'body': content,
      'dir': 'in',
      't': ((ev['created_at'] as num?)?.toInt() ?? 0) * 1000,
    };
  }

  /// One line of filter chips for the search panel, built from the wapp's own
  /// filter fields: `enum` → a chip per option (single choice), `bool` → a
  /// toggle chip. Each carries the field's `apply` command, so touching one
  /// re-runs the search immediately.
  Widget _buildSearchFilterBar(List<GeoUiBlock> filters) {
    final cs = Theme.of(context).colorScheme;

    void fire(GeoUiBlock f) {
      final apply = f.getString('apply');
      if (apply != null && apply.isNotEmpty) _sendCommand(apply);
    }

    final chips = <Widget>[];
    for (final f in filters) {
      final name = f.name ?? '';
      if (name.isEmpty) continue;

      if (f.type == 'enum') {
        final options = f.childrenOf('option');
        final current =
            _fieldValues[name]?.toString() ??
            f.getString('default') ??
            (options.isNotEmpty ? (options.first.name ?? '') : '');
        for (final o in options) {
          final value = o.name ?? '';
          final label = _i18n.resolve(o.getString('label') ?? value);
          chips.add(
            ChoiceChip(
              label: Text(label),
              selected: current == value,
              visualDensity: VisualDensity.compact,
              labelStyle: const TextStyle(fontSize: 12.5),
              onSelected: (_) {
                setState(() => _fieldValues[name] = value);
                fire(f);
              },
            ),
          );
        }
      } else if (f.type == 'bool') {
        final on = _fieldValues[name] == true;
        chips.add(
          FilterChip(
            avatar: Icon(
              Icons.image_outlined,
              size: 16,
              color: on ? cs.onSecondaryContainer : cs.onSurfaceVariant,
            ),
            label: Text(_i18n.resolve(f.getString('label') ?? name)),
            selected: on,
            visualDensity: VisualDensity.compact,
            labelStyle: const TextStyle(fontSize: 12.5),
            onSelected: (v) {
              setState(() => _fieldValues[name] = v);
              fire(f);
            },
          ),
        );
      }
    }
    if (chips.isEmpty) return const SizedBox.shrink();

    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        itemCount: chips.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (_, i) => Center(child: chips[i]),
      ),
    );
  }

  /// Show a station's profile: forwarded to the wapp as the generic
  /// `profile` command with `profile_call`; the wapp answers with a prompt
  /// (title/body/actions) describing whatever a "profile" means to it.
  void _showProfile(String from) {
    if (from.isEmpty) return;
    _fieldValues['profile_call'] = from;
    _sendCommand('profile');
  }

  /// An empty-state drawing (`empty_art`) shipped inside this wapp. Only an
  /// .svg path within the package is read; anything else is refused.
  Future<String?> _readWappArt(String path) async {
    if (!path.endsWith('.svg') || path.contains('..') || path.startsWith('/')) {
      return null;
    }
    return _pkg.readString(path);
  }

  /// A full-height people list (Following / Followers, tags, row actions).
  ///
  /// Two optional headers render above the list:
  ///  • a `<group $type="player">` → a now-playing + transport bar (the Player
  ///    wapp's music controls; stateful icons driven by np_* field values);
  ///  • when the screen sets `"toolbar": true`, its top-level `<action>`s render
  ///    as a button row at the top (so a list panel can carry an "Add" button
  ///    without an options menu). Otherwise actions stay in the ⋮ options menu.
  /// A screen carrying a `$type:"members"` field is the reusable members
  /// panel (members_panel_field.dart): the wapp keeps the roster and answers a
  /// page at a time, so a group of hundreds costs the rows on screen.
  Widget _buildMembersScreen(GeoUiBlock field) {
    final name = field.name ?? 'members';
    final held = _fieldValues[name];
    void page(int offset) {
      _fieldValues['${name}_query'] = _membersQuery[name] ?? '';
      _fieldValues['${name}_filter'] = _membersFilter[name] ?? '';
      _fieldValues['${name}_offset'] = offset;
      _sendCommand('${name}_page');
    }

    return MembersPanelField(
      fieldName: name,
      data: held is Map ? Map<String, dynamic>.from(held) : const {},
      query: _membersQuery[name] ?? '',
      filter: _membersFilter[name] ?? '',
      emptyText: _resolveOrNull(field.getString('empty')),
      onSearch: (q) {
        setState(() => _membersQuery[name] = q);
        page(0);
      },
      onFilter: (f) {
        setState(() => _membersFilter[name] = f);
        page(0);
      },
      onMore: page,
      onTap: (id) {
        _fieldValues['${name}_id'] = id;
        _sendCommand('${name}_tap');
      },
      onAction: (id) {
        _fieldValues['${name}_id'] = id;
        _sendCommand('${name}_action');
      },
    );
  }

  Widget _buildPeopleScreen(GeoUiBlock screen, GeoUiBlock field) {
    final name = field.name ?? 'people';
    final stored = _fieldValues[name];
    final sections = stored is List
        ? stored
              .whereType<Map>()
              .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
              .toList()
        : const <Map<String, dynamic>>[];
    // `"profiles": true`: the people are authors of the feed (by callsign or
    // key). The host fills in the names and pictures it knows, and a tap
    // opens the person's profile, like a tap on an author in the feed.
    final profiles = field.getBool('profiles') ?? false;
    final hydrated =
        profiles ? _hydrateFollowingPeople(sections, name) : sections;
    // Filter tabs (`"tabs": "People,Groups"` on the screen): a row of chips
    // under the search box. "All" shows every section; another one shows the
    // sections the wapp tagged `"tab": "<that label>"`. Purely a view filter,
    // so choosing one costs no command and no re-query.
    final tabLabels = (screen.getString('tabs') ?? '')
        .split(',')
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toList();
    final tab = _peopleTab[name] ?? '';
    final displaySections = tabLabels.isEmpty || !tabLabels.contains(tab)
        ? hydrated
        : hydrated.where((s) => s['tab'] == tab).toList();
    final playerGroup = screen.children
        .where((c) => c.keyword == 'group' && c.type == 'player')
        .firstOrNull;
    // `{"$":"group","$type":"selection"}` with actions: rows can be picked
    // several at a time (a long press, or a tap on the picture), and a bar of
    // these actions stands over the list while any are picked. An action is
    // sent with `<field>_ids`, the picked ids joined by commas.
    final selectionActions = screen.children
        .where((c) => c.keyword == 'group' && c.type == 'selection')
        .expand((g) => g.children)
        .where((c) => c.keyword == 'action' && (c.name ?? '').isNotEmpty)
        .toList();
    final picked = _peoplePicked.putIfAbsent(name, () => <String>{});
    if (picked.isNotEmpty) {
      // Rows the wapp took away (moved, deleted, another folder) are no
      // longer picked.
      final shown = {
        for (final s in displaySections)
          for (final it in ((s['items'] as List?) ?? const []).whereType<Map>())
            '${it['id'] ?? ''}',
      };
      picked.removeWhere((id) => !shown.contains(id));
    }
    final showToolbar = screen.getBool('toolbar') == true;
    final toolbarActions = showToolbar
        ? screen.children
              .where((c) => c.keyword == 'action' && (c.name ?? '').isNotEmpty)
              .toList()
        : const <GeoUiBlock>[];
    // A `$type:"stats"` field on a people screen renders as a dashboard strip
    // above the list — the people body used to swallow every sibling field, so
    // a wapp could have a list OR a dashboard but never both on one screen.
    final statsFields = screen.children
        .where(
          (c) =>
              c.keyword == 'field' &&
              c.type == 'stats' &&
              (c.name ?? '').isNotEmpty,
        )
        .toList();
    // Same reasoning as the stats strip above, for a SETTING that belongs to
    // the list under it — "carry mail for other stations" over the list of
    // what is being carried. Without this the people body swallows it and the
    // screen offers no way to change the thing it is describing.
    final switchFields = screen.children
        .where(
          (c) =>
              c.keyword == 'field' &&
              c.type == 'bool' &&
              (c.name ?? '').isNotEmpty,
        )
        .toList();
    // And its text boxes: the people body used to swallow these too, so a
    // toolbar action that reads one ("Follow a callsign" reads the callsign)
    // was a button that did nothing. Enter runs the first toolbar action;
    // the box empties after any of them, the words having been acted on.
    final inputFields = screen.children
        .where(
          (c) =>
              c.keyword == 'field' &&
              c.type == 'string' &&
              (c.name ?? '').isNotEmpty,
        )
        .toList();
    void clearInputs() {
      for (final f in inputFields) {
        _peopleInputs[f.name!]?.clear();
        _fieldValues[f.name!] = '';
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (playerGroup != null) _buildPlayerBar(),
        for (final f in statsFields)
          if (_fieldValues[f.name!] is List &&
              (_fieldValues[f.name!] as List).isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
              child: StatsGridField(
                tiles: (_fieldValues[f.name!] as List)
                    .whereType<Map>()
                    .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
                    .toList(),
                onTap: (id) {
                  _fieldValues['${f.name!}_id'] = id;
                  _sendCommand('${f.name!}_tap');
                },
              ),
            ),
        // And a `$type:"route"` field: how the station this list is about is
        // reached, over the list of what it offers.
        for (final f in screen.children.where((c) =>
            c.keyword == 'field' && c.type == 'route' && (c.name ?? '').isNotEmpty))
          if (_fieldValues[f.name!] is Map)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
              // Several ways can be long: the list under it keeps its room.
              child: ConstrainedBox(
                constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * 0.42),
                child: SingleChildScrollView(
                  child: RouteField(
                      value: (_fieldValues[f.name!] as Map)
                          .cast<String, dynamic>()),
                ),
              ),
            ),
        for (final f in switchFields)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
            child: SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _fieldValues[f.name!] == true,
              title: Text(f.getString('label') ?? f.name!),
              subtitle: (f.getString('tip') ?? '').isEmpty
                  ? null
                  : Text(
                      f.getString('tip')!,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
              onChanged: (v) {
                setState(() => _fieldValues[f.name!] = v);
                final apply = f.getString('apply');
                if (apply != null && apply.isNotEmpty) _sendCommand(apply);
              },
            ),
          ),
        for (final f in inputFields)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            child: TextField(
              controller: _peopleInputs.putIfAbsent(
                f.name!,
                () => TextEditingController(
                    text: (_fieldValues[f.name!] ?? '').toString()),
              ),
              textInputAction: (f.getString('submit') ?? '').isEmpty
                  ? TextInputAction.done
                  : TextInputAction.send,
              onChanged: (v) => _fieldValues[f.name!] = v.trim(),
              onSubmitted: (v) {
                // `"submit": "<command>"`, as on a screen without a list: the
                // line is sent and stays, the wapp clears it if it wants to.
                if (f.getString('submit') case final cmd? when cmd.isNotEmpty) {
                  _fieldValues[f.name!] = v.trim();
                  _sendCommand(cmd);
                  return;
                }
                if (toolbarActions.isEmpty || v.trim().isEmpty) return;
                _fieldValues[f.name!] = v.trim();
                _sendCommand(toolbarActions.first.name!);
                setState(clearInputs);
              },
              decoration: InputDecoration(
                labelText: _resolveOrNull(f.getString('label')),
                hintText: _resolveOrNull(f.getString('hint')),
                isDense: true,
                border: const OutlineInputBorder(),
                suffixIcon: (f.getString('submit') ?? '').isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.send),
                        tooltip: _resolveOrNull(f.getString('hint')),
                        onPressed: () => _sendCommand(f.getString('submit')!),
                      ),
              ),
            ),
          ),
        if (toolbarActions.isNotEmpty)
          _toolbarRow(toolbarActions,
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
              after: inputFields.isEmpty ? null : () => setState(clearInputs)),
        if (picked.isNotEmpty)
          _buildSelectionBar(name, picked, selectionActions, displaySections)
        else if (screen.getBool('search') == true)
          _buildSearchBar(name,
              autofocus: screen.getBool('hidden') == true),
        for (final f in screen.children.where((c) =>
            c.keyword == 'field' && c.type == 'chips' && (c.name ?? '').isNotEmpty))
          _buildChipsField(f),
        if (tabLabels.isNotEmpty)
          _buildPeopleTabs(name, tabLabels, tab),
        Expanded(
          child: PeopleViewField(
            fieldName: name,
            sections: displaySections,
            emptyText: _resolveOrNull(field.getString('empty')),
            emptyTitle: _resolveOrNull(field.getString('empty_title')),
            emptyArt: field.getString('empty_art'),
            loadAsset: _readWappArt,
            headers: field.getString('layout') == 'headers',
            selected: picked,
            onSelect: selectionActions.isEmpty
                ? null
                : (id) => setState(
                    () => picked.contains(id) ? picked.remove(id) : picked.add(id),
                  ),
            onTap: (id) {
              if (profiles) {
                _openNostrProfile(id);
                return;
              }
              _fieldValues['${name}_id'] = id;
              _sendCommand('${name}_tap');
            },
            onAction: (action, id) {
              _fieldValues['${name}_id'] = id;
              _sendCommand(action);
            },
          ),
        ),
      ],
    );
  }

  List<Map<String, dynamic>> _hydrateFollowingPeople(
    List<Map<String, dynamic>> sections,
    String field,
  ) {
    return [
      for (final section in sections)
        {
          ...section,
          'items': [
            for (final raw in ((section['items'] as List?) ?? const []))
              if (raw is Map)
                () {
                  final item = raw.map(
                    (key, value) => MapEntry(key.toString(), value),
                  );
                  final id = (item['id'] ?? '').toString().toLowerCase();
                  // An installed wapp can retain a pre-upgrade people payload
                  // until its first tick. Keep this destructive action explicit
                  // even for that short-lived cached shape.
                  item['action'] ??= '${field}_unfollow';
                  item['actionLabel'] ??= 'Unfollow';
                  // A CALLSIGN is the id on an XPRS feed, and it is short:
                  // `X1ARKL` is six characters. Everything below resolves a
                  // 12-char NOSTR key prefix, which a callsign is not — so it
                  // is offered its Unfollow (above) and left as it is. It used
                  // to return before the action was set, which is why a
                  // followed callsign could be listed and never removed.
                  if (id.length < 12) return item;
                  final short = id.substring(0, 12);
                  final profile = {
                    ...RnsService.instance.nostrProfileByShort12(short),
                    ...?_wappProfiles[short],
                  };
                  final feedProfile = _feedProfileFor(short);
                  final profileName = (profile['name'] ?? '').trim();
                  if (profileName.isNotEmpty) {
                    item['title'] = profileName;
                  } else if (feedProfile.name?.trim().isNotEmpty == true) {
                    item['title'] = feedProfile.name!;
                  }
                  final pic = (profile['pic'] ?? '').trim();
                  if (pic.isNotEmpty) item['avatar'] = pic;
                  final npub = (profile['npub'] ?? '').trim().isNotEmpty
                      ? profile['npub']!
                      : RnsService.instance.npubForCallsign(short);
                  if (npub != null && npub.isNotEmpty) {
                    item['subtitle'] = npub;
                  }
                  return item;
                }(),
          ],
        },
    ];
  }

  /// A screen's actions as ONE row of buttons. On a phone they did not fit
  /// and wrapped into a stack, three rows deep over a map; one row that
  /// scrolls sideways keeps the content where the person looks, and on a
  /// wide screen it is the same row it always was.
  Widget _toolbarRow(List<GeoUiBlock> actions,
      {required EdgeInsets padding, VoidCallback? after}) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: padding,
      child: Row(
        children: [
          for (var i = 0; i < actions.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            _toolbarButton(actions[i], after: after),
          ],
        ],
      ),
    );
  }

  Widget _toolbarButton(GeoUiBlock a, {VoidCallback? after}) {
    final name = a.name!;
    final label = _i18n.resolve(a.getString('label') ?? name);
    final icon = a.getString('icon');
    final primary = (a.getString('style') ?? '') == 'primary';
    final ico = icon != null ? Icon(geoUiResolveIcon(icon), size: 18) : null;
    // `"open"`: the same link to a host page or another wapp as a button in
    // the body (geoui_renderer `_renderAction`).
    final open = a.getString('open') ?? '';
    void onTap() {
      if (open.isEmpty) {
        _sendCommand(name);
        after?.call();
        return;
      }
      openNotificationTarget(open, navigator: Navigator.maybeOf(context))
          .then((_) {
        if (mounted) _sendCommand(name);
      });
    }
    if (primary) {
      return ico != null
          ? FilledButton.icon(onPressed: onTap, icon: ico, label: Text(label))
          : FilledButton(onPressed: onTap, child: Text(label));
    }
    return ico != null
        ? OutlinedButton.icon(onPressed: onTap, icon: ico, label: Text(label))
        : OutlinedButton(onPressed: onTap, child: Text(label));
  }

  /// The chosen filter tab of each people screen, by field ('' is "All").
  final Map<String, String> _peopleTab = {};
  /// The wapp's own options-menu entries (`ui.menu.set`).
  List<Map<String, dynamic>> _wappMenu = const [];

  /// One of the wapp's options-menu entries: its icon, its label, a count or
  /// note at the end (`detail`), bold with a tinted icon when it is the one
  /// in use (`checked`), red when it destroys something (`danger`).
  Widget _wappMenuTile(Map<String, dynamic> it) {
    final cs = Theme.of(context).colorScheme;
    final checked = it['checked'] == true;
    final danger = it['danger'] == true;
    final color = danger ? cs.error : (checked ? cs.primary : null);
    final detail = '${it['detail'] ?? ''}';
    return ListTile(
      leading: Icon(
        geoUiResolveIcon('${it['icon'] ?? 'chevron_right'}'),
        color: color,
      ),
      title: Text(
        _i18n.resolve('${it['label'] ?? ''}'),
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: color,
          fontWeight: checked ? FontWeight.w700 : null,
        ),
      ),
      trailing: detail.isEmpty
          ? null
          : Text(
              detail,
              style: TextStyle(
                color: checked ? cs.primary : cs.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
      contentPadding: EdgeInsets.zero,
      dense: true,
    );
  }

  /// Rows picked on each list ([_buildSelectionBar]), by field name.
  final Map<String, Set<String>> _peoplePicked = {};
  // A $type:"members" panel's search text and filter, per field.
  final Map<String, String> _membersQuery = {};
  final Map<String, String> _membersFilter = {};

  Widget _buildPeopleTabs(String field, List<String> labels, String current) {
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        children: [
          for (final l in ['All', ...labels])
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                // Shown translated, matched raw: the wapp compares the tab it
                // is sent byte for byte against its own `tabs` list, so only
                // the label changes. A wapp names a translation `tab.<label
                // in lower case>`; without one the raw label shows.
                label: Text(l == 'All' ? tr('common.all') : _tabLabel(l)),
                selected: l == 'All' ? current.isEmpty : l == current,
                onSelected: (_) =>
                    setState(() => _peopleTab[field] = l == 'All' ? '' : l),
              ),
            ),
        ],
      ),
    );
  }

  String _tabLabel(String raw) {
    final key = 'tab.${raw.toLowerCase()}';
    return _i18n.primary[key] ?? _i18n.fallback[key] ?? raw;
  }

  // Per-field search controllers + a debounce so live typing doesn't fire a
  // command on every keystroke.
  final Map<String, TextEditingController> _searchCtl = {};
  Timer? _searchDebounce;

  /// The text boxes a people screen declares (`$type:"string"` fields), by
  /// field name: what its toolbar action acts on, e.g. the callsign Status's
  /// "Follow a callsign" follows.
  final Map<String, TextEditingController> _peopleInputs = {};

  /// A persistent search box above a people list. As the user types it sends
  /// `<field>_search` with the query in `<field>_query`; the wapp filters and
  /// re-renders the list. Empty query restores the normal view.
  ///
  /// [autofocus] on a screen that exists only to search (a hidden one, opened
  /// by a Search action): the person came to type, and their first keys went
  /// nowhere. Not on a tab, where it would raise a phone's keyboard unasked.
  /// The bar over a list while rows are picked: how many, all of them, and
  /// the screen's selection actions (`$type:"selection"` group). An action
  /// sends `<field>_ids` and leaves nothing picked.
  Widget _buildSelectionBar(
    String field,
    Set<String> picked,
    List<GeoUiBlock> actions,
    List<Map<String, dynamic>> sections,
  ) {
    final cs = Theme.of(context).colorScheme;
    final all = [
      for (final s in sections)
        for (final it in ((s['items'] as List?) ?? const []).whereType<Map>())
          '${it['id'] ?? ''}',
    ].where((id) => id.isNotEmpty).toList();
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 10, 12, 2),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: cs.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.close),
            tooltip: tr('wapp_host.select.clear'),
            onPressed: () => setState(picked.clear),
          ),
          // The number alone, as mail apps show it: the phrase ("3
          // selected") is long in some languages and the bar is narrow.
          Expanded(
            child: Semantics(
              label: trn('wapp_host.select.count', picked.length),
              excludeSemantics: true,
              child: Text(
                '${picked.length}',
                maxLines: 1,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: cs.onSecondaryContainer,
                ),
              ),
            ),
          ),
          if (picked.length < all.length)
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.select_all),
              tooltip: tr('wapp_host.select.all'),
              onPressed: () => setState(() => picked.addAll(all)),
            ),
          for (final a in actions)
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(geoUiResolveIcon(a.getString('icon') ?? 'check')),
              tooltip: _resolveOrNull(a.getString('label')) ?? a.name,
              onPressed: () {
                _fieldValues['${field}_ids'] = picked.join(',');
                setState(picked.clear);
                _sendCommand(a.name!);
              },
            ),
        ],
      ),
    );
  }

  Widget _buildSearchBar(String field, {bool autofocus = false}) {
    final ctl = _searchCtl.putIfAbsent(field, () => TextEditingController());
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
      child: TextField(
        controller: ctl,
        autofocus: autofocus,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          isDense: true,
          filled: true,
          hintText: tr('common.search'),
          prefixIcon: const Icon(Icons.search, size: 20),
          suffixIcon: ctl.text.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  tooltip: tr('wapp_host.search.clear'),
                  onPressed: () {
                    ctl.clear();
                    _runSearch(field, '');
                    setState(() {});
                  },
                ),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 8,
            vertical: 6,
          ),
        ),
        onChanged: (q) {
          setState(() {}); // refresh the clear button
          _searchDebounce?.cancel();
          _searchDebounce = Timer(
            const Duration(milliseconds: 250),
            () => _runSearch(field, q),
          );
        },
        onSubmitted: (q) => _runSearch(field, q),
      ),
    );
  }

  void _runSearch(String field, String query) {
    _fieldValues['${field}_query'] = query;
    _sendCommand('${field}_search');
  }

  /// Now-playing + transport bar for the Player wapp's music mode. Reads the
  /// wapp's np_* field values (set via ui.field.set) so the play/pause, shuffle
  /// and repeat icons reflect live state; each control sends its command.
  Widget _buildPlayerBar() {
    final cs = Theme.of(context).colorScheme;
    String fv(String k) => _fieldValues[k]?.toString() ?? '';
    bool fb(String k) => fv(k) == 'true' || fv(k) == '1';
    final rawTitle = fv('np_title');
    final title = rawTitle.isEmpty ? tr('wapp_host.player.nothing') : rawTitle;
    final time = fv('np_time');
    final playing = fb('np_playing');
    final shuffle = fb('np_shuffle');
    final repeat = fb('np_repeat');
    final progress = (double.tryParse(fv('np_progress')) ?? 0) / 1000.0;
    Widget ctl(
      IconData i,
      String cmd, {
      bool active = false,
      double size = 24,
      bool filled = false,
    }) => filled
        ? IconButton.filled(
            iconSize: size,
            icon: Icon(i),
            onPressed: () => _sendCommand(cmd),
          )
        : IconButton(
            iconSize: size,
            icon: Icon(i),
            color: active ? cs.primary : cs.onSurfaceVariant,
            onPressed: () => _sendCommand(cmd),
          );
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 10, 12, 6),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              // Always determinate (empty when position/duration unknown) — an
              // indeterminate bar would imply buffering, which it isn't.
              value: progress.isFinite ? progress.clamp(0.0, 1.0) : 0.0,
              minHeight: 4,
              backgroundColor: cs.surfaceContainer,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            time.isEmpty ? ' ' : time,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              ctl(Icons.shuffle, 'shuffle', active: shuffle, size: 22),
              ctl(Icons.skip_previous, 'prev', size: 30),
              ctl(
                playing ? Icons.pause : Icons.play_arrow,
                'playpause',
                size: 30,
                filled: true,
              ),
              ctl(Icons.skip_next, 'next', size: 30),
              ctl(Icons.repeat, 'repeat', active: repeat, size: 22),
            ],
          ),
        ],
      ),
    );
  }

  /// Folder view: a left navigation rail of sub-folders + the active area (the
  /// folder's chat). The rail is data-driven (ui.rail.set); tapping an item
  /// fires `<rail>_tap` with `<rail>_id`. The chat shows the folder's messages
  /// when `<chat>_active` is true, else a "select a folder" placeholder.
  Widget _buildFolderView(GeoUiBlock screen, GeoUiBlock railField) {
    final cs = Theme.of(context).colorScheme;
    final railName = railField.name ?? 'folderrail';
    final stored = _fieldValues[railName];
    final items = stored is List
        ? stored.whereType<Map>().map((m) => m.cast<String, dynamic>()).toList()
        : const <Map<String, dynamic>>[];
    final selId = (_fieldValues['${railName}_sel'] ?? '').toString();

    final rail = Container(
      width: 96,
      color: cs.surfaceContainerHigh,
      child: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          for (final it in items)
            _railItem(cs, railName, it, (it['id'] ?? '').toString() == selId),
        ],
      ),
    );

    final chatField = screen.children
        .where((c) => c.keyword == 'field' && c.type == 'chat')
        .firstOrNull;
    Widget detail;
    if (chatField != null) {
      final cname = chatField.name ?? 'folderchat';
      final active = _fieldValues['${cname}_active'] == true;
      if (!active) {
        detail = Center(
          child: Text(
            tr('wapp_host.folders.select'),
            style: TextStyle(color: cs.onSurfaceVariant),
          ),
        );
      } else {
        final msgs = _castList(cname);
        detail = ChatViewField(
          fieldName: cname,
          label: '',
          hint: chatField.getString('hint') ?? 'Message…',
          fill: true,
          safeBottom: true,
          messages: msgs,
          onSenderTap: _showProfile,
          onAttach: _attachFileToChat,
          onSend: (text, parent) {
            _fieldValues['${cname}_input'] = text;
            _fieldValues['${cname}_parent'] = parent;
            _sendCommand('${cname}_send');
          },
        );
      }
    } else {
      detail = const SizedBox.shrink();
    }

    // No sub-folders to navigate → don't show an empty left column at all.
    if (items.isEmpty) return detail;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        rail,
        const VerticalDivider(width: 1),
        Expanded(child: detail),
      ],
    );
  }

  Widget _railItem(
    ColorScheme cs,
    String field,
    Map<String, dynamic> it,
    bool selected,
  ) {
    final id = (it['id'] ?? '').toString();
    final name = (it['name'] ?? '').toString();
    final icon = (it['icon'] ?? '').toString();
    final fg = selected ? cs.onSecondaryContainer : cs.onSurfaceVariant;
    return InkWell(
      onTap: () {
        _fieldValues['${field}_id'] = id;
        _sendCommand('${field}_tap');
      },
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        color: selected ? cs.secondaryContainer : null,
        child: Column(
          children: [
            railIconFor(id, icon, fg),
            const SizedBox(height: 4),
            Text(
              name,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: fg),
            ),
          ],
        ),
      ),
    );
  }

  /// Keep a post's remote media in the disk cache (exempt from LRU eviction)
  /// because the logged-in user interacted with it (saved / opened its thread).
  void _keepPostMedia(Map<String, dynamic> post) {
    final urls = activityMediaUrls(
      activityStrip((post['text'] ?? '').toString()),
    );
    if (urls.isNotEmpty) {
      // ignore: discarded_futures
      MediaDiskCache.instance.keepAll(urls);
    }
  }

  /// Resolve a post author to name+avatar: prefer a wapp-pushed profile
  /// (ui.profile.set), else the built-in stream profile lookup.
  static final RegExp _xprsAuthor = RegExp(r'^[A-Z0-9]{3,10}(-[0-9]{1,2})?$');

  /// A NOSTR kind-0 picture for an XPRS author that announced none itself.
  ImageProvider? _feedProfileAvatarFallback(String from) {
    final pic = _wappProfiles[from]?['pic'];
    return pic == null ? null : avatarImage(pic);
  }

  ({String? name, ImageProvider? avatar}) _feedProfileFor(String from) {
    // A callsign author: our own posts carry our profile, and anybody else's
    // carry what that station said about itself, signed (XPRS.md 6.3.1/6.3.2;
    // "an unsigned or unverifiable nickname is a claim by nobody"). Both rank
    // above the name caches below, which once held a stale name for our own
    // callsign and showed it on every post we made.
    if (isOwnCallsign(from)) {
      final self = ProfileService.instance.activeProfile;
      final nick = (self?.nickname ?? '').trim();
      return (
        name: nick.isNotEmpty ? nick : self?.wireCallsign,
        avatar: stationAvatarImage(from, px: 128, want: false),
      );
    }
    // An XPRS station (a callsign, not a NOSTR key prefix): its name is the
    // nickname it announced and signed, or its callsign. "A receiver that
    // cannot check the signature shows the callsign and not the nickname"
    // (6.3.1), so no cached name outranks that; the caches below once showed
    // X3ARK on posts from X1ARKL.
    if (_xprsAuthor.hasMatch(from)) {
      final announced = XprsProfiles.instance.decorationFor(from);
      final pic = stationAvatarImage(from, px: 128);
      return (
        name: announced?.nick ?? from,
        avatar: pic ?? _feedProfileAvatarFallback(from),
      );
    }
    final p = _wappProfiles[from];
    if (p != null && (p['name'] != null || p['pic'] != null)) {
      final pic = p['pic'];
      return (name: p['name'], avatar: avatarImage(pic));
    }
    // Persistent engine store (any author whose kind-0 we've EVER fetched),
    // keyed by the 12-char prefix — resolves Saved/old-thread authors that
    // aren't in the current live feed.
    final eng = RnsService.instance.nostrProfileByShort12(from);
    final eName = eng['name'];
    if ((eName != null && eName.isNotEmpty) ||
        (eng['pic']?.isNotEmpty == true)) {
      final pic = eng['pic'];
      return (name: eName, avatar: avatarImage(pic));
    }
    // My own posts/replies: use my local profile so my name + avatar always
    // show (my kind-0 isn't fetched from relays — I am the author).
    final selfHex = RnsService.instance.nostrSelfHex();
    if (selfHex != null &&
        selfHex.length >= 12 &&
        from == selfHex.substring(0, 12)) {
      final self = _loadSelfProfile();
      if ((self.name != null && self.name!.isNotEmpty) || self.avatar != null) {
        return (name: self.name, avatar: self.avatar);
      }
      // No display name set → show MY callsign, never a hex prefix.
      final cs = ProfileService.instance.activeProfile?.wireCallsign;
      if (cs != null && cs.isNotEmpty) return (name: cs, avatar: self.avatar);
    }
    // A NOSTR author (reticulum pubkey) with no kind-0 nickname: show a real
    // callsign (observed or derived from the key), NOT a raw hex string.
    final fullHex = _fullPubkeyFor(from);
    if (fullHex != null && fullHex.length == 64) {
      final cs = RnsService.instance.callsignForHex(fullHex);
      if (cs.isNotEmpty) return (name: cs, avatar: null);
    }
    return _streamProfileFor(from);
  }

  /// Tapping an author: open the full-screen profile page (banner, bio, links,
  /// their posts + Message/Follow/Mute/Block), seeded from exactly what the feed
  /// already shows so the header is never blank.
  void _feedSenderTap(String from) => _openNostrProfile(from);

  /// Open the profile of a MENTIONED author. A mention decodes to a full 64-char
  /// pubkey; the feed (and every profile route) keys an author by the first 12
  /// chars of it, so this is the same screen the author's avatar opens — no
  /// second profile path to keep in step.
  /// The full 64-char pubkey behind a feed's 12-char author key. The host knows
  /// this from the profile store and from the archive — it does not need the
  /// wapp's ring of recent authors, which is exactly what used to fail.
  String? _fullPubkeyFor(String from) {
    final short = from.trim().toLowerCase();
    if (short.length == 64) return short;
    if (short.startsWith('npub1')) {
      final hex = RnsService.instance.nostrHexFromNpub(short);
      if (hex != null && hex.length == 64) return hex;
    }
    final npub =
        _wappProfiles[from]?['npub'] ??
        RnsService.instance.nostrProfileByShort12(short)['npub'] ??
        RnsService.instance.npubForCallsign(from);
    if (npub != null && npub.isNotEmpty) {
      final hex = RnsService.instance.nostrHexFromNpub(npub);
      if (hex != null && hex.length == 64) return hex;
    }
    // Last resort: the feed archive keeps the full pubkey of a row's author,
    // so a card shows a callsign instead of a hex prefix.
    final fromArch = _activityArchive?.authorForShort(short);
    if (fromArch != null && fromArch.length == 64) return fromArch;
    return null;
  }

  // Identity-cached conversion of a _fieldValues list to the typed shape the
  // feed/chat widgets take. The naked `.cast<String,dynamic>()` here used to
  // run on EVERY build and defeated ChatViewField's identity-based memo
  // (chat_view_field.dart _refreshDerived): Map.cast() allocates a fresh
  // CastMap wrapper, so identityHashCode(first/last) changed every frame and
  // the O(messages) reaction/threading walks — the exact regression that doc
  // comment says was fixed — ran per frame again. Caching by the SOURCE
  // list's identity restores the memo.
  //
  // Identity alone is not enough: `ui.chat.append` adds to the SAME list and
  // `ui.chat.clear` empties it in place, so a field whose list was cast while
  // empty kept answering "empty" forever -- Search always said "No results."
  // with the results sitting in the buffer. The key is the list plus its
  // length and its first and last rows: an append, a clear, a refill and a
  // trim each change one of them, and an unchanged feed still hits the memo.
  final Map<String, (Object?, int, Object?, Object?, List<Map<String, dynamic>>)>
      _castCache = {};

  List<Map<String, dynamic>> _castList(String name) {
    final raw = _fieldValues[name];
    if (raw is! List) return const <Map<String, dynamic>>[];
    final first = raw.isEmpty ? null : raw.first;
    final last = raw.isEmpty ? null : raw.last;
    final hit = _castCache[name];
    if (hit != null &&
        identical(hit.$1, raw) &&
        hit.$2 == raw.length &&
        identical(hit.$3, first) &&
        identical(hit.$4, last)) {
      return hit.$5;
    }
    final out = raw
        .whereType<Map>()
        .map((m) => m.cast<String, dynamic>())
        .toList(growable: false);
    _castCache[name] = (raw, raw.length, first, last, out);
    return out;
  }

  // Memoised feed list: fetching recent() (a 200-300 row synchronous store
  // SELECT) on EVERY build lagged the UI badly — build runs on scroll, image
  // loads, any setState. Recompute only when the archive actually changed
  // (_activityRev) or the tab switched (_rankedCacheFilter).
  List<Map<String, dynamic>>? _rankedCache;
  int _rankedCacheRev = -1;
  String _rankedCacheFilter = '';

  List<Map<String, dynamic>> _feedPosts() {
    // Cache hit: same archive revision, same tab. _activityRev is bumped at
    // every write site (adds, reactions, profile updates), so rev+filter is a
    // complete invalidation key. Without this, every build() ran a 200-300 row
    // synchronous SELECT on the UI thread.
    final filter = '$_wappName/$_feedFilter';
    if (_rankedCache != null &&
        _rankedCacheRev == _activityRev.value &&
        _rankedCacheFilter == filter) {
      return _rankedCache!;
    }
    // Every tab reads the same rows, newest first, uncurated; the feed
    // narrows them (Following is a filter over Mesh, activity_feed.dart
    // `_filtered`), so following somebody is retroactive. Older rows page in
    // through onLoadOlder.
    final posts =
        _activityArchive?.recent(limit: 200) ?? const <Map<String, dynamic>>[];
    _rankedCache = posts;
    _rankedCacheRev = _activityRev.value;
    _rankedCacheFilter = filter;
    return posts;
  }

  Future<List<Map<String, dynamic>>> _loadOlderFeedPosts(int beforeMs) async {
    // `following` pages the same archive as `all` — the feed filters it.
    return _activityArchive?.olderBefore(beforeMs) ??
        const <Map<String, dynamic>>[];
  }

  bool _isFollowingNostr(String from) {
    final pubkey = _fullPubkeyFor(from);
    return pubkey != null &&
        RnsService.instance.nostrFollowPubkeys().contains(pubkey);
  }

  /// Follow/unfollow an author of a post, by their full key. An unfollow that
  /// cannot be resolved must SAY so rather than pretend it worked.
  void _applyNostrFollow(String from, bool follow) {
    final hex = _fullPubkeyFor(from);
    // No key on this device yet? The wapp command still went out, and the follow
    // will resolve when the author's profile lands. Say NOTHING: a warning here
    // fires on a perfectly ordinary follow and is pure noise — the user reported
    // it as "a stupid error appearing when I follow someone", and they were right.
    if (hex == null) return;
    if (follow) {
      RnsService.instance.followPubkey(hex);
      // No copy anywhere: the Following tab filters the archive this row is
      // already in.
    } else {
      RnsService.instance.unfollowPubkey(hex);
    }
  }

  void _openNostrProfileByHex(String hex) {
    if (hex.length < 12) return;
    _openNostrProfile(hex.substring(0, 12));
  }

  /// Full-screen Twitter-style profile for a NOSTR author: banner + avatar +
  /// name + bio + nip05/website/lightning + their posts, with Message, Follow,
  /// Mute and Block actions.
  void _openNostrProfile(String from) {
    final arch = _activityArchive;
    final profileKey = from.length == 64 ? from.substring(0, 12) : from;
    final uc = profileKey.toUpperCase();
    // Our own name (a tap on our post or on an @mention of us) opens OUR
    // profile, with Edit, not Follow and Chat with ourselves.
    final self = ProfileService.instance.activeProfile;
    if (self != null && uc == self.callsign.toUpperCase()) {
      _openProfile(self.callsign);
      return;
    }
    // Merge the persistent engine profile (banner/website/npub/…) under any
    // wapp-pushed one so Saved/old-thread authors get the full rich page too.
    final p = <String, String>{
      ...RnsService.instance.nostrProfileByShort12(profileKey),
      ...?_wappProfiles[profileKey],
    };
    // Seed name + avatar from the SAME resolver the feed uses — guarantees the
    // profile header matches the feed even when the wapp hasn't pushed a full
    // profile yet.
    final feedProf = _feedProfileFor(profileKey);
    final npub = (p['npub']?.isNotEmpty == true)
        ? p['npub']
        : RnsService.instance.npubForCallsign(profileKey);
    Navigator.of(context)
        .push(
          MaterialPageRoute(
            builder: (_) => ProfileRoute(
              // Same publications, same card, same wiring as the stream.
              voteInfo: (mid) => RnsService.instance.nostrVotes(mid),
              onVote: !_feedVotes
                  ? null
                  : (mid, vote) {
                      final author = _activityAuthorHex(mid);
                      RnsService.instance.nostrVote(mid, author, vote);
                      setState(() {});
                    },
              isSaved: (mid) => _activityArchive?.isSaved(mid) ?? false,
              onSave: (post) {
                _activityArchive?.toggleSaved(post);
                _keepPostMedia(post);
                setState(() {});
              },
              profileFor: _feedProfileFor,
              npubFor: (c) =>
                  _wappProfiles[c]?['npub'] ??
                  RnsService.instance.npubForCallsign(c),
              callsign: profileKey,
              npub: npub,
              metadata: p.isEmpty ? null : p,
              presetName: feedProf.name,
              presetAvatar: feedProf.avatar,
              // Pull the fresh kind-0 (banner, website, lightning, name, pic) when we
              // can resolve an npub — non-destructive, only fills what's missing.
              fetchMetadata: npub == null
                  ? null
                  : () => RnsService.instance.fetchProfileMetadata(npub),
              firstSeenMs: arch?.firstSeenMs(profileKey),
              postCount: arch?.postCount(profileKey) ?? 0,
              posts: arch?.byAuthor(profileKey) ?? const [],
              onPostTap: (post) {
                Navigator.of(context).pop();
                _openActivityThread(post);
              },
              // Per-post Like / Reply / Retweet, same wiring as the feed.
              mentionResolver: RnsService.instance.nostrMentionName,
              onMentionTap: _openNostrProfileByHex,
              likeInfo: _likeInfoFor,
              onLike: _likePost,
              replyCount: _replyCountFor,
              onReplyPost: (post) {
                Navigator.of(context).pop();
                _openActivityThread(post);
              },
              isReposted: (m) => _wappReposted.contains(m),
              onRepost: _feedReposts ? _repostPost : null,
              following: _isFollowingNostr(from),
              blocked: _activityHidden.contains(uc),
              muted: RnsService.instance.isMutedCallsign(uc),
              onMessage: () {
                final hex = npub == null
                    ? null
                    : RnsService.instance.nostrHexFromNpub(npub);
                Navigator.of(context).pop();
                if (hex != null) _openChatWithPeer(hex);
              },
              onSetFollow: (follow) {
                // The CALLSIGN, both ways, and the same two commands the ⋯
                // menu uses. This used to send the npub — which the wapp
                // stores as a "callsign" that matches no post — and, for an
                // unfollow, `follows_list_tap`, which the wapp does not
                // handle at all: the button moved and nothing else did.
                _fieldValues['profile_target'] = uc;
                if (follow) {
                  _followedCalls.add(uc);
                  _sendCommand('profile_follow');
                } else {
                  _followedCalls.remove(uc);
                  _sendCommand('profile_unfollow');
                }
                // …and durably, host-side, with the full key: the wapp commands
                // above are a courtesy, not the record.
                _applyNostrFollow(npub ?? from, follow);
                setState(() {});
              },
              onSetBlock: (block) {
                _fieldValues['activity_call'] = from;
                _sendCommand('activity_block');
                setState(() {});
              },
              // "Keep data": host their posts + media on this device.
              keepData:
                  _keepHexOf(npub) != null &&
                  RnsService.instance.isKeepData(_keepHexOf(npub)!),
              onSetKeep: _keepHexOf(npub) == null
                  ? null
                  : (keep) {
                      RnsService.instance.setKeepData(_keepHexOf(npub)!, keep);
                      if (mounted) setState(() {});
                    },
              onSetMute: (mute) {
                // The mute lives in the HOST, persisted. The wapp is told too
                // (it may keep its own list), but the feed must not depend on a
                // wapp round-trip to stop showing someone: the button was doing
                // nothing at all, because no wapp ever implemented the command.
                RnsService.instance.setMutedCallsign(from, mute);
                _fieldValues['activity_call'] = from;
                _sendCommand('activity_mute');
                setState(() {});
              },
              resolveAvatar: _imageForPicture,
            ),
          ),
        )
        .then((_) {
          if (!mounted) return;
          _sendCommand('activity_refresh');
          setState(() {});
        });
  }

  void _showWappProfileSheet(String from, Map<String, String> p) {
    final pic = p['pic'];
    final banner = p['banner'];
    final name = p['name'] ?? from;
    final about = p['about'];
    final npub = p['npub'];
    final nip05 = p['nip05'];
    final website = p['website'];
    final lud16 = p['lud16'];
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        Widget kv(IconData icon, String text, {Color? color}) => Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 17, color: color ?? cs.onSurfaceVariant),
              const SizedBox(width: 8),
              Expanded(
                child: SelectableText(
                  text,
                  style: TextStyle(fontSize: 13, color: color ?? cs.onSurface),
                ),
              ),
            ],
          ),
        );
        return SingleChildScrollView(
          child: Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.of(ctx).viewInsets.bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (banner != null && banner.isNotEmpty)
                  ClipRRect(
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(16),
                    ),
                    child: Image.network(
                      banner,
                      height: 120,
                      width: double.infinity,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          CircleAvatar(
                            radius: 30,
                            backgroundImage: avatarImage(pic),
                            child: (pic == null || pic.isEmpty)
                                ? Text(
                                    name.isNotEmpty
                                        ? name[0].toUpperCase()
                                        : '?',
                                  )
                                : null,
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  name,
                                  style: const TextStyle(
                                    fontSize: 19,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                if (nip05 != null)
                                  Text(
                                    nip05,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: cs.primary,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      if (about != null) ...[
                        const SizedBox(height: 14),
                        SelectableText(
                          about,
                          style: const TextStyle(fontSize: 14, height: 1.35),
                        ),
                      ],
                      if (website != null && website.isNotEmpty)
                        kv(Icons.link, website, color: cs.primary),
                      if (lud16 != null && lud16.isNotEmpty)
                        kv(Icons.bolt, lud16, color: const Color(0xFFF7931A)),
                      if (npub != null) kv(Icons.key, npub),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// A full-height chat feed (the chat field fills the tab; the composer sits
  /// at the bottom). Used for screens that are just a `$type:"chat"` field.
  /// The Activity screen's per-post limit (its field's `"max"`), null for none.
  int? _activityMaxBytes;

  /// `"max": "packet"`: a post is one packet, measured as it will be sent
  /// (a picture takes its real share), not counted against a number.
  ComposeRoom? _activityRoom;

  static int _statusRoom(String text, {String? replyTo}) =>
      XprsPublisher.instance.statusRoom(text, replyTo: replyTo);

  /// What the wapp's feed field declares (its UI file), read when the feed is
  /// built. `"reactions": "wapp"`: a like is the wapp's to send, not the
  /// host's NOSTR reaction.
  bool _feedReactsInWapp = false;

  /// The feed's votes and reposts, as its field declares them: every view of
  /// its posts (the stream, a thread, a profile) offers the same buttons.
  bool _feedVotes = true;
  bool _feedReposts = true;

  Widget _buildChatFeedScreen(GeoUiBlock chat) {
    final name = chat.name ?? 'activity';
    // A wapp's `@key` hint in its own language, like every other label.
    final rawHint = chat.getString('hint');
    final hint = rawHint == null ? 'Message…' : _i18n.resolve(rawHint);
    // The Activity feed gets a Twitter-style layout (compose on top, centered
    // post stream) and renders from the PERSISTED archive, so posts received in
    // the background (app closed) appear alongside live ones.
    if (name == 'activity') {
      final posts = _feedPosts();
      // The wapp's size limit for one post (`"max"`, UTF-8 bytes), kept for
      // the thread page's reply box too.
      _activityMaxBytes = chat.getNumber('max')?.toInt();
      _activityRoom = chat.getString('max') == 'packet' ? _statusRoom : null;
      // What this feed offers, as its field declares it: corrections and
      // withdrawals (`"edit": true`, XPRS.md 7.8), votes and reposts (on
      // unless `false`: a feed whose wire has no such packet turns them off,
      // and the widget then omits buttons that would lie).
      _feedReactsInWapp = chat.getString('reactions') == 'wapp';
      final editable = chat.getBool('edit') ?? false;
      final votes = _feedVotes = chat.getBool('votes') ?? true;
      final reposts = _feedReposts = chat.getBool('repost') ?? true;
      return ActivityFeed(
        posts: posts,
        maxBytes: _activityMaxBytes,
              room: _activityRoom,
        replyCount: _replyCountFor,
        onAttach: _attachImageOrVideoToChat,
        onItemTap: _openConvoFromFeed,
        onSenderTap: _feedSenderTap,
        npubFor: (c) =>
            _wappProfiles[c]?['npub'] ?? RnsService.instance.npubForCallsign(c),
        // Follow set for the "Following" filter: the host's own follows PLUS my
        // NOSTR contact list (kind-3), keyed to match a post's `from`.
        followedCalls: {
          ..._followedCalls,
          ...RnsService.instance.nostrFollowShort12(),
        },
        // Null: nobody here follows by key.
        //
        // Social used to pass the NOSTR contact list, which put the feed on the
        // strict pubkey predicate — it needs a 64-hex author, an XPRS row
        // carries the CALLSIGN as its author, so every row was dropped and the
        // Following tab was empty however many people you followed. The
        // callsign path (`followedCalls`, activity_feed.dart _isFollowed) was
        // unreachable code. Social was the only caller that ever set these
        // three; they stay on the widget for a feed whose authors really are
        // keys, and are not used by any wapp this app ships.
        followedPubkeys: null,
        selfPubkey: null,
        authorPubkeyFor: null,
        hiddenCalls: {
          ..._activityHidden,
          ...RnsService.instance.mutedCallsigns,
        },
        // XPRS.md 7.8: posts can be corrected and withdrawn by their author,
        // and an edited one lists its versions. The wapp judges each.
        onEdit: editable ? _editActivityPost : null,
        onUnsend: editable ? _unsendActivityPost : null,
        onHistory: editable ? _activityHistory : null,
        onBlock: (from) {
          if (from.isEmpty) return;
          _fieldValues['activity_call'] = from;
          _sendCommand('activity_block');
        },
        onMute: (from) {
          if (from.isEmpty) return;
          RnsService.instance.setMutedCallsign(from, true);
          _fieldValues['activity_call'] = from;
          _sendCommand('activity_mute');
          setState(() {});
        },
        // Follow straight from a post. The wapp does the NOSTR side (kind-3);
        // the host reflects it at once so the ⋯ menu and the Following filter
        // do not lie to the user while the relay round-trips.
        onFollow: (from, follow) {
          if (from.isEmpty) return;
          final uc = from.toUpperCase();
          setState(() {
            if (follow) {
              _followedCalls.add(uc);
            } else {
              _followedCalls.remove(uc);
            }
          });
          // Do the follow HOST-side with the full key. Handing the wapp a 12-char
          // prefix and hoping it can resolve it was a silent failure: the wapp
          // looks the prefix up in a 96-entry ring of recently-seen authors, and
          // if the account had scrolled out of that ring the follow set was never
          // touched at all — so an unfollow did nothing and the account was back
          // on the next rebuild.
          _applyNostrFollow(from, follow);
          _fieldValues['profile_target'] = from;
          _sendCommand(follow ? 'profile_follow' : 'profile_unfollow');
        },
        likeInfo: _likeInfoFor,
        // Votes are host-side NOSTR (NIP-25 "+"/"-"): the wapp does not need to
        // know, and every other NOSTR client reads them.
        // Off when the field says `"votes": false` (an XPRS feed: section 27
        // has no vote packet).
        voteInfo: (mid) => RnsService.instance.nostrVotes(mid),
        onVote: !votes
            ? null
            : (mid, vote) {
                final author = _activityAuthorHex(mid);
                RnsService.instance.nostrVote(mid, author, vote);
                setState(() {});
              },
        isSaved: (mid) => _activityArchive?.isSaved(mid) ?? false,
        savedPosts: () =>
            _activityArchive?.savedPosts() ?? const <Map<String, dynamic>>[],
        onLike: _likePost,
        onSave: (post) {
          _activityArchive?.toggleSaved(post);
          _keepPostMedia(post); // pinned/saved — keep its media
          setState(() {});
        },
        isReposted: (mid) => _wappReposted.contains(mid),
        onRepost: reposts ? _repostPost : null,
        onSelfTap: () {
          final self = ProfileService.instance.activeProfile;
          if (self != null) _openProfile(self.callsign);
        },
        selfAvatar: _loadSelfProfile().avatar,
        profileFor: _feedProfileFor,
        mentionResolver: RnsService.instance.nostrMentionName,
        onMentionTap: _openNostrProfileByHex,
        onOpenThread: _openActivityThread,
        onRefresh: (filter) async {
          // A pull-to-refresh is a request for MORE, now.
          // 1. Wake the network: reconnect any socket Android froze while the
          //    app was backgrounded and re-ask the firehose for the missed
          //    window (since-bounded — one fetch, not the churn loop that got
          //    the subscription dropped).
          // 2. Hand over the best 100 the curator is holding rather than making
          //    the user wait out its ten-second trickle.
          // Reopen the wapp subscription before asking the host for a batch.
          // Doing this afterwards raced tab changes: the host returned zero,
          // then Social finally subscribed when the refresh had already ended.
          _sendCommand('${name}_refresh');
          await Future<void>.delayed(const Duration(milliseconds: 250));
          if (filter == 'all') {
            final count = await RnsService.instance.nostrRefreshBurst(n: 100);
            LogService.instance.add('social refresh: filter=all burst=$count');
          } else {
            RnsService.instance.nostrResume();
            LogService.instance.add('social refresh: filter=$filter reopened');
          }
        },
        onLoadOlder: _loadOlderFeedPosts,
        // Remember the All/Following/Saved tab across restarts, per wapp.
        initialFilter: _feedFilter,
        onFilterChanged: (f) {
          PreferencesService.instanceSync?.setWappUiPref(
            _wappName,
            'feedFilter',
            f,
          );
          _fieldValues['activity_filter'] = f;
          _sendCommand('activity_filter_changed');
          if (_feedFilter != f) {
            setState(() => _feedFilter = f);
          }
        },
        onSend: (text) {
          _fieldValues['${name}_input'] = text;
          _sendCommand('${name}_send');
          // And that is all the host does with a post.
          //
          // This used to publish the status here as well, for one named wapp,
          // because a post made through the wapp had once vanished. The cause
          // was a 6 KB buffer in the wapp truncating the text to empty — fixed
          // in the same commit that added this workaround, which then outlived
          // it. The wapp asks the core to publish (hal_xprs_post), the core
          // owns every transport decision as always, and the wapp draws its
          // own row at once from the §5 identifier the call hands back. A host
          // that publishes on a wapp's behalf is a host that knows what that
          // wapp is for.
        },
      );
    }
    // Search results: a read-only Twitter-style stream reusing the post cards
    // and their tap→thread / tap-author→profile wiring, fed from _fieldValues
    // (NOT the persisted archive), so it never pollutes the main feed.
    if (name == 'search_results') {
      final results = _castList(name);
      return ActivityFeed(
        posts: results,
        readOnly: true,
        onSend: (_) {},
        npubFor: (c) =>
            _wappProfiles[c]?['npub'] ?? RnsService.instance.npubForCallsign(c),
        profileFor: _feedProfileFor,
        mentionResolver: RnsService.instance.nostrMentionName,
        onMentionTap: _openNostrProfileByHex,
        onSenderTap: _feedSenderTap,
        onOpenThread: _openActivityThread,
        replyCount: _replyCountFor,
        likeInfo: _likeInfoFor,
      );
    }
    final messages = _castList(name);
    return ChatViewField(
      fieldName: name,
      label: '',
      hint: hint,
      fill: true,
      safeBottom: true,
      messages: messages,
      onLocate: _locateFromMessage,
      onSenderTap: _showProfile,
      onItemTap: _openConvoFromFeed,
      // Activity posts can carry an image or video (only those, for now).
      onAttach: _attachImageOrVideoToChat,
      onSend: (text, parent) {
        _fieldValues['${name}_input'] = text;
        _fieldValues['${name}_parent'] = parent;
        _sendCommand('${name}_send');
      },
    );
  }

  /// Pick an image for a `$type:"image"` field: store it content-addressed,
  /// set the field to its `file:<sha>.<ext>` token, and forward [action] so the
  /// wapp persists the new picture.
  Future<void> _pickImageForField(String field, String action) async {
    final token = await _attachImageOnly();
    if (token == null) return;
    _fieldValues[field] = token;
    _editorEdited();
    if (mounted) setState(() {});
    _sendCommand(action);
  }

  /// Pick an image only (no video), archive it content-addressed, and return the
  /// `file:<sha>.<ext>` token.
  Future<String?> _attachImageOnly() async {
    try {
      final images = XTypeGroup(
        label: tr('wapp_host.file.images'),
        extensions: ['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'heic'],
      );
      final file = await openFile(acceptedTypeGroups: [images]);
      if (file == null) return null;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return null;
      final dot = file.name.lastIndexOf('.');
      final ext = dot >= 0 ? file.name.substring(dot + 1).toLowerCase() : 'png';
      return attachMediaFile(bytes, ext, name: file.name);
    } catch (_) {
      return null;
    }
  }

  /// Attach an image or video (only) to a composer: pick, archive, advertise on
  /// Reticulum, return the `file:<sha>.<ext>` token to insert.
  Future<String?> _attachImageOrVideoToChat() async {
    try {
      final images = XTypeGroup(
        label: tr('wapp_host.file.images'),
        extensions: ['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'heic'],
      );
      final videos = XTypeGroup(
        label: tr('wapp_host.file.videos'),
        extensions: ['mp4', 'mov', 'webm', 'mkv', 'avi', 'm4v', '3gp'],
      );
      final file = await openFile(acceptedTypeGroups: [images, videos]);
      if (file == null) return null;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return null;
      final dot = file.name.lastIndexOf('.');
      final ext = dot >= 0 ? file.name.substring(dot + 1).toLowerCase() : 'bin';
      return attachMediaFile(bytes, ext, name: file.name);
    } catch (_) {
      return null;
    }
  }

  // Tapping an Activity-feed item jumps to its conversation in the Messages tab
  // so the user can continue it. The item carries a `convo` ("#GROUP" or a
  // callsign); we switch to the conversations tab and open that room (creating
  // the row if it doesn't exist yet, e.g. a brand-new BLE contact).
  void _openConvoFromFeed(Map<String, dynamic> m) {
    final convo = (m['convo'] ?? '').toString().trim();
    if (convo.isEmpty) return;
    // "#GROUP" opens as-is; a callsign has to become that peer's lxmf thread
    // or Chat will show an empty room and swallow every send.
    if (convo.startsWith('#')) {
      _openConvoById(convo);
    } else {
      _openChatWithPeer(convo);
    }
  }

  /// The feed or a group is on the screen: what was missed is asked for. The
  /// core decides whether and whom ([FeedBackfill]).
  void _recoverPosts() {
    (_feedBackfill ??= FeedBackfill(
      archive: () =>
          _fieldValues.containsKey('activity') ? _activityArchive : null,
      groupTopics: _openGroupTopics,
      onGroupNotes: _mergeGroupNotes,
      onChanged: _onActivityBackfilled,
    )).start();
  }

  /// A conversation was opened: a group named by a topic is asked about.
  void _openedGroup(String id) {
    if (id.startsWith('#')) _recoverPosts();
  }

  /// The topic (`NAME` of `#NAME` / `#NAME*`) of the group on the screen: what
  /// [FeedBackfill] asks peers about.
  Set<String> _openGroupTopics() {
    final id = _roomsOpenId ?? _convOpenId ?? '';
    if (!id.startsWith('#')) return const {};
    if (_convStores['conversations']?.items[id]?.closed ?? true) return const {};
    final t = id.substring(1).split('*').first;
    return t.isEmpty ? const {} : {t};
  }

  /// Merges notes [FeedBackfill] recovered for [topic] into the group's open
  /// conversations (global and/or local), skipping any already there: the id
  /// is the wapp's own group msg_id, so a backfilled copy of a live message
  /// is the same message. Backfilled history does not ring the badge.
  void _mergeGroupNotes(String topic, List<BackfillNote> notes) {
    final store = _convStores['conversations'];
    if (store == null || !mounted) return;
    var added = 0;
    for (final convId in ['#$topic*', '#$topic']) {
      final it = store.items[convId];
      if (it == null || it.closed) continue;
      final have = <String>{
        for (final m in store.messagesOf(convId))
          if ((m['mid'] ?? '').toString().isNotEmpty) m['mid'].toString(),
      };
      final preUnread = it.unread;
      for (final n in notes) {
        if (!have.add(n.mid)) continue;
        store.addMessage({...n.toRow(), 'id': convId, 'key': n.mid});
        added++;
      }
      it.unread = preUnread;
    }
    if (added > 0) setState(() {});
  }

  void _onActivityBackfilled() {
    _activityRev.value++;
    if (mounted) setState(() {});
  }

  /// Open a publication's full-screen forum thread (the post + its replies).
  /// Replies post via the same `activity_reply` wire (the wapp wraps them as
  /// "+<mid> text"). The thread refreshes live via [_activityRev].
  /// Like tally for a post, best source first: the wapp's live stats push,
  /// the wapp's own archive, then the NOSTR engine — whose tallies are now
  /// seeded from persisted reaction receipts, so a hero-opened thread shows
  /// its counts instantly instead of waiting for a relay round trip.

  // Per-revision memo for the store-backed card stats. _actionRow asks for
  // like and reply counts for EVERY visible card on EVERY frame, and the
  // reply tally is a recursive CTE (threadReplyCount) — three store queries per
  // card per frame before this cache. Every write path (archive adds,
  // reactions, nostr stat arrivals) bumps _activityRev, so rev + tab is a
  // complete invalidation key. The live in-memory source (_wappPostStats)
  // stays UNCACHED in front of the like lookup — it is a map read.
  int _statsCacheRev = -1;
  String _statsCacheTab = '';
  final Map<String, ({int count, bool mine})> _likeStatCache = {};
  final Map<String, int> _replyStatCache = {};

  void _statsCacheCheck() {
    final tab = '$_wappName/$_feedFilter';
    if (_statsCacheRev == _activityRev.value && _statsCacheTab == tab) return;
    _statsCacheRev = _activityRev.value;
    _statsCacheTab = tab;
    _likeStatCache.clear();
    _replyStatCache.clear();
  }

  ({int count, bool mine}) _likeInfoFor(String mid) {
    _statsCacheCheck();
    final s = _wappPostStats[mid];
    if (s != null) return (count: s.likes, mine: s.mine);
    final cached = _likeStatCache[mid];
    if (cached != null) return cached;
    final a = _activityArchive?.likeInfo(mid) ?? (count: 0, mine: false);
    final hub = a.count > 0 ? null : RnsService.instance.nostrStats(mid);
    final out = a.count > 0
        ? a
        : (hub!.likes > 0 ? (count: hub.likes, mine: hub.mine) : a);
    _likeStatCache[mid] = out;
    return out;
  }

  /// Reply tally, same source order as [_likeInfoFor]. Counts the WHOLE thread
  /// (nested replies included) so the badge matches the messages the thread view
  /// expands — a reply-to-reply shouldn't be invisible in the count.
  int _replyCountFor(String mid) {
    _statsCacheCheck();
    final cached = _replyStatCache[mid];
    if (cached != null) return cached;
    final archived = _activityArchive?.threadReplyCount(mid) ?? 0;
    final live = _wappPostStats[mid]?.replies;
    final out = archived > 0
        ? archived
        : (live != null && live > 0
              ? live
              : RnsService.instance.nostrStats(mid).replies);
    _replyStatCache[mid] = out;
    return out;
  }

  /// Open the thread for [mid] as soon as its post exists in the activity
  /// archive. On a fresh launch the post usually isn't stored yet — the wapp
  /// has just been told (via `view.open`) to subscribe to it — so wait for it
  /// to land instead of opening a blank thread. Gives up quietly after 12 s:
  /// the feed is still on screen, which is a sane place to land.
  void _openPostWhenAvailable(String mid) {
    if (mid.isEmpty) return;
    _openWhenFound<Map<String, dynamic>>(
      () => _activityArchive?.byMid(mid),
      _openActivityThread,
      listen: _activityRev.addListener,
      unlisten: _activityRev.removeListener,
    );
  }

  void _openActivityThread(Map<String, dynamic> post, {bool reply = false}) {
    final mid = (post['mid'] ?? '').toString();
    if (mid.isEmpty) return;
    _keepPostMedia(post); // opening a thread = an interaction — keep its media
    // The thread is a view of its own: what was said about it is seen now.
    final outer = _openView;
    _openView = 'post:$mid';
    _reportOnScreen();
    Navigator.of(context)
        .push(
          MaterialPageRoute(
            builder: (_) => ActivityThreadPage(
              root: post,
              maxBytes: _activityMaxBytes,
              room: _activityRoom,
              focusReply: reply,
              revision: _activityRev,
              loadThread: (rootMid) =>
                  _activityArchive?.threadReplies(rootMid) ??
                  const <Map<String, dynamic>>[],
              replyCount: _replyCountFor,
              likeInfo: _likeInfoFor,
              onLike: _likePost,
              // The thread shows the SAME votes as the stream — without these
              // an upvote cast in the feed vanished the moment you opened the
              // post, which reads as a vote that was lost.
              voteInfo: (m) => RnsService.instance.nostrVotes(m),
              onVote: !_feedVotes
                  ? null
                  : (m, vote) {
                      RnsService.instance.nostrVote(m, _activityAuthorHex(m), vote);
                      _activityRev.value++;
                      setState(() {});
                    },
              isSaved: (m) => _activityArchive?.isSaved(m) ?? false,
              onSave: (p) {
                _activityArchive?.toggleSaved(p);
                _activityRev.value++;
              },
              isReposted: (m) => _wappReposted.contains(m),
              onRepost: !_feedReposts
                  ? null
                  : (p) {
                      _repostPost(p);
                      _activityRev.value++;
                    },
              onReply: (parentMid, text) {
                final body = text.trim();
                if (body.isEmpty) return;
                _fieldValues['activity_target_mid'] = parentMid;
                _fieldValues['activity_input'] = body;
                _sendCommand('activity_reply');
              },
              onSenderTap: _feedSenderTap,
              profileFor: _feedProfileFor,
              mentionResolver: RnsService.instance.nostrMentionName,
              onMentionTap: _openNostrProfileByHex,
              npubFor: (c) =>
                  _wappProfiles[c]?['npub'] ??
                  RnsService.instance.npubForCallsign(c),
              onAttach: _attachImageOrVideoToChat,
            ),
          ),
        )
        .then((_) {
          // Back on the stream: pull the latest + repaint so posts that arrived
          // while reading the thread appear ("updates falling in").
          if (!mounted) return;
          _openView = outer;
          _sendCommand('activity_refresh');
          setState(() {});
        });
  }

  /// Open the Mail wapp on the 1:1 with [target] (a pubkey hex / npub, or a
  /// callsign the Mail wapp resolves). One place, because three callers want
  /// it: the `mail.open` outbox type, the profile screen's Mail button, and
  /// the legacy `messages.open` spelling.
  void _openMailWith(String target, {String name = ''}) {
    if (target.isEmpty || !mounted) return;
    // Mail keys every conversation by the 64-char HEX pubkey — that is what it
    // encrypts to. Handing it an npub opened a thread titled `npub1…` whose
    // send path then refused the id (`is_hex64` fails) and dropped the message
    // without a word. Convert here, where the encoding is known.
    final hex = _keepHexOf(target);
    final convo = hex ?? target;
    final dir = '${installedAppsDirPath()}/mail';
    // ignore: discarded_futures
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => WappPage(
          wappDir: dir,
          title: name.isNotEmpty ? name : 'Mail',
          initialConvo: convo,
          // …and the person's name, so the thread says X1RD89 and not 64 hex
          // characters. Same door the Chat wapp uses.
          initialConvoName: name,
        ),
      ),
    );
  }

  /// Turn whatever the caller has — a callsign, an npub/hex key, or an id that
  /// is already a thread — into an id CHAT CAN ACTUALLY USE.
  ///
  /// Chat is XPRS-only and keys every conversation on the peer's CALLSIGN (or
  /// a `#room`/`#group`); it cannot render or send in an `lxmf:` id
  /// (room_renderable, room.c). So a deep-link resolves to a callsign, never
  /// an LXMF destination — a callsign the wapp opens and sends on straight
  /// away (hal_xprs_post). An npub/hex is only usable if the network has
  /// paired it with a callsign; without one there is nobody to XPRS-address,
  /// and the caller is told rather than dropped into a dead thread.
  String? _chatThreadIdFor(String target) {
    final t = target.trim();
    if (t.isEmpty) return null;
    // A room/group id is already what chat uses.
    if (t.startsWith('#')) return t;
    // A callsign is the id: chat keys on it directly.
    if (xprsAddressesStation(t)) return t.toUpperCase();
    // An npub or a raw key: usable only if the directory pairs it with a
    // callsign the radios can address. No callsign -> no XPRS conversation.
    final wanted = t.toUpperCase();
    for (final e in RnsService.instance.messagingDirectory('')) {
      final call = (e['callsign'] ?? '').toString().trim();
      if (call.isEmpty) continue;
      final npub = (e['npub'] ?? '').toString();
      if (call.toUpperCase() == wanted || (npub.isNotEmpty && npub == t)) {
        return call.toUpperCase();
      }
    }
    return null;
  }

  /// "Chat" from a profile: open the peer's real thread, or say why we can't.
  /// A tapped @mention (XPRS.md 7.5.2): a closed group (X5) opens as a room,
  /// a torrent or something in one (X6, 10.11: `@X6ABCD-PHOTOS`) opens in
  /// the wapp that claims `xprs://in/x6` links, asking [from] (who wrote
  /// it) first; anybody else is a person to message.
  void _openMention(String call, {String from = ''}) {
    if (RegExp(r'^X5[A-Z0-9]{4}$').hasMatch(call)) {
      _openConvoById('#$call');
    } else if (RegExp(r'^X6([A-Z0-9]{2,5}|[A-Z0-9]{58})([-/]|$)').hasMatch(call)) {
      // Who wrote it is asked first; in one's own message nobody is.
      final me = ProfileService.instance.wireCallsignNotifier.value
          .split('-').first.toUpperCase();
      var at = from.split('-').first.trim();
      if (at.toUpperCase() == me) at = '';
      unawaited(DeepLinkService.instance.open('xprs://in/${call.toLowerCase()}'
          '${at.isEmpty ? '' : '?at=${Uri.encodeQueryComponent(at.toLowerCase())}'}'));
    } else {
      _openChatWithPeer(call);
    }
  }

  void _openChatWithPeer(String target, {String? npub}) {
    // Prefer the key this screen is ALREADY showing. Re-deriving it from the
    // callsign only works if RnsService happened to learn that mapping, which
    // is not the case for a peer the wapp discovered itself — the profile
    // displayed npub1rd8… while the host lookup returned nothing, so "Chat"
    // silently did nothing at all.
    final id =
        _chatThreadIdFor((npub != null && npub.isNotEmpty) ? npub : target) ??
        _chatThreadIdFor(target);
    if (id == null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(tr('wapp_host.chat.no_address', {'target': target})),
        ),
      );
      return;
    }
    _openConvoById(id, name: target);
  }

  void _openConvoById(String convo, {String name = ''}) {
    if (convo.isEmpty) return;
    // The rooms layout (Chat) has no `conversations` group — its rail IS the
    // conversation list, sharing the same store. Deep-linking a peer must land
    // there too, or "message this device" from the graph opens the wapp on
    // whatever room happened to be selected.
    final roomsIdx = _tabScreens.indexWhere(
      (s) => s.children.any((c) => c.keyword == 'group' && c.type == 'rooms'),
    );
    if (roomsIdx >= 0) {
      final store = _convStore('conversations');
      if (!store.items.containsKey(convo)) store.upsert({'id': convo});
      // Tell the wapp as well: it owns the persisted subscription list, so a
      // thread opened this way survives the next launch.
      _fieldValues['rooms_convo'] = convo;
      _sendCommand('rooms_open');
      // The wapp refused it (ui.convo.remove: nothing a conversation can
      // be with, as a damaged link names): the list stays, not an empty
      // pane. Its answer may also come after this turn; the remove handler
      // closes the pane then.
      if (!store.items.containsKey(convo)) {
        if (_roomsOpenId == convo) setState(() => _roomsOpenId = null);
        return;
      }
      // Hand over the human name too, or the thread shows "LXMF 85cdc031"
      // one tap after the profile said X16JK8.
      if (name.isNotEmpty) {
        _fieldValues['convo_name_id'] = convo;
        _fieldValues['convo_name'] = name;
        _sendCommand('convo_name');
      }
      setState(() {
        _panelScreen = null;
        _roomsOpenId = convo;
        _openedGroup(convo);
        store.clearUnread(convo);
        if (_tabController != null && _tabController!.index != roomsIdx) {
          _tabController!.animateTo(roomsIdx);
        }
      });
      _syncAppBadge();
      return;
    }
    final idx = _tabScreens.indexWhere(
      (s) => s.children.any(
        (c) => c.keyword == 'group' && c.type == 'conversations',
      ),
    );
    if (idx < 0) {
      // NEITHER GROUP IS ON THIS PAGE, so there is nothing here to open the
      // conversation in — this returned silently, which is why the profile's
      // Chat button did nothing at all when the profile was opened from the
      // Mesh screen or the social feed. Hand it to the Chat wapp instead,
      // through the one door that exists for opening an installed wapp from
      // outside the launcher (`openWappByFolder`).
      unawaited(openWappByFolder('chat', convo: convo, navigator: Navigator.of(context)));
      return;
    }
    const field = 'conversations';
    final store = _convStore(field);
    if (!store.items.containsKey(convo)) store.upsert({'id': convo});
    setState(() {
      _panelScreen = null;
      _convOpenId = convo;
      store.clearUnread(convo);
      if (_tabController != null && _tabController!.index != idx) {
        _tabController!.animateTo(idx);
      }
    });
    _syncAppBadge();
  }

  /// Open a full, Twitter-style profile page for [callsign]: identity details
  /// (npub, first seen, post count) + the posts they've written.
  void _openProfile(String callsign, {String? npub}) {
    final c = callsign.trim();
    if (c.isEmpty) return;
    final arch = _activityArchive;
    final self = ProfileService.instance.activeProfile;
    final isSelf =
        self != null && c.toUpperCase() == self.callsign.toUpperCase();
    // For our own profile, prefer the local identity's npub (we may not have a
    // learned callsign->key mapping for ourselves). Otherwise use the caller's
    // hint (e.g. from a network search result) before falling back to the local
    // callsign→key map.
    final resolvedNpub = isSelf
        ? (self.npub.isNotEmpty ? self.npub : null)
        : (npub ?? RnsService.instance.npubForCallsign(c));
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ProfileRoute(
          // Same publications, same card, same wiring as the stream.
          voteInfo: (mid) => RnsService.instance.nostrVotes(mid),
          onVote: !_feedVotes
              ? null
              : (mid, vote) {
                  final author = _activityAuthorHex(mid);
                  RnsService.instance.nostrVote(mid, author, vote);
                  setState(() {});
                },
          isSaved: (mid) => _activityArchive?.isSaved(mid) ?? false,
          onSave: (post) {
            _activityArchive?.toggleSaved(post);
            _keepPostMedia(post);
            setState(() {});
          },
          profileFor: _feedProfileFor,
          npubFor: (c) =>
              _wappProfiles[c]?['npub'] ??
              RnsService.instance.npubForCallsign(c),
          callsign: c,
          npub: resolvedNpub,
          isSelf: isSelf,
          // Hosting your OWN posts is not a choice — they already live here.
          keepData:
              !isSelf &&
              _keepHexOf(resolvedNpub) != null &&
              RnsService.instance.isKeepData(_keepHexOf(resolvedNpub)!),
          onSetKeep: isSelf || _keepHexOf(resolvedNpub) == null
              ? null
              : (keep) {
                  RnsService.instance.setKeepData(
                    _keepHexOf(resolvedNpub)!,
                    keep,
                  );
                  if (mounted) setState(() {});
                },
          firstSeenMs: arch?.firstSeenMs(c),
          postCount: arch?.postCount(c) ?? 0,
          posts: arch?.byAuthor(c) ?? const [],
          onPostTap: (post) {
            Navigator.of(context).pop();
            _openConvoFromFeed(post);
          },
          // Per-post Like / Reply / Repost, the feed's own wiring: a profile
          // is the same posts, so it offers what the feed offers.
          mentionResolver: RnsService.instance.nostrMentionName,
          onMentionTap: _openNostrProfileByHex,
          likeInfo: _likeInfoFor,
          onLike: _likePost,
          replyCount: _replyCountFor,
          onReplyPost: (post) {
            Navigator.of(context).pop();
            _openActivityThread(post);
          },
          isReposted: (m) => _wappReposted.contains(m),
          onRepost: _feedReposts ? _repostPost : null,
          onMessage: isSelf
              ? null
              : () {
                  Navigator.of(context).pop();
                  _openChatWithPeer(c, npub: resolvedNpub);
                },
          // Mail is a different destination from chat, not a synonym. It is
          // keyed by the person's KEY — but a callsign works too: the Mail
          // wapp resolves callsign -> key through the relay directory, which
          // is exactly what its New-message box does. Hiding the button
          // because we have not learned their key YET would strand someone
          // who is standing right next to you.
          onMail: isSelf
              ? null
              : () {
                  Navigator.of(context).pop();
                  _openMailWith(
                    (resolvedNpub ?? '').isNotEmpty ? resolvedNpub! : c,
                    name: c,
                  );
                },
          following: _followedCalls.contains(c.toUpperCase()),
          blocked: _blockedCalls.contains(c.toUpperCase()),
          onSetFollow: isSelf
              ? null
              : (follow) {
                  final uc = c.toUpperCase();
                  if (follow) {
                    _followedCalls.add(uc);
                  } else {
                    _followedCalls.remove(uc);
                  }
                  _fieldValues['profile_target'] = c;
                  _sendCommand(follow ? 'profile_follow' : 'profile_unfollow');
                },
          onSetBlock: isSelf
              ? null
              : (block) {
                  final uc = c.toUpperCase();
                  if (block) {
                    _blockedCalls.add(uc);
                  } else {
                    _blockedCalls.remove(uc);
                  }
                  _fieldValues['profile_target'] = c;
                  _sendCommand(block ? 'profile_block' : 'profile_unblock');
                },
          loadSelf: isSelf ? _loadSelfProfile : null,
          onEdit: isSelf ? _editOwnProfile : null,
          fetchMetadata: isSelf || resolvedNpub == null
              ? null
              : () => RnsService.instance.fetchProfileMetadata(resolvedNpub),
          // The Reticulum devices this user has been seen announcing from, with a
          // live online/last-seen status — resolved by callsign (each device
          // beacons the same callsign). Refreshed each time the panel opens.
          fetchDevices: () async => RnsService.instance.devicesForCallsign(c),
          resolveAvatar: _imageForPicture,
        ),
      ),
    );
  }

  /// Open the shared full profile page for a XPRS device tapped in the
  /// Reticulum graph — the same page NOSTR/Chat show (Follow / Message / Mute),
  /// plus the reticulum facts: observed first-seen + the hubs it's reachable via.
  void _openReticulumProfile({
    required String callsign,
    String? npub,
    int? firstSeenMs,
    List<String> reachableVia = const [],
  }) {
    final c = callsign.trim();
    if (c.isEmpty) return;
    final arch = _activityArchive;
    final resolvedNpub = (npub != null && npub.isNotEmpty)
        ? npub
        : RnsService.instance.npubForCallsign(c);
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ProfileRoute(
          // Same publications, same card, same wiring as the stream.
          voteInfo: (mid) => RnsService.instance.nostrVotes(mid),
          onVote: !_feedVotes
              ? null
              : (mid, vote) {
                  final author = _activityAuthorHex(mid);
                  RnsService.instance.nostrVote(mid, author, vote);
                  setState(() {});
                },
          isSaved: (mid) => _activityArchive?.isSaved(mid) ?? false,
          onSave: (post) {
            _activityArchive?.toggleSaved(post);
            _keepPostMedia(post);
            setState(() {});
          },
          profileFor: _feedProfileFor,
          npubFor: (c) =>
              _wappProfiles[c]?['npub'] ??
              RnsService.instance.npubForCallsign(c),
          callsign: c,
          npub: resolvedNpub,
          firstSeenMs: firstSeenMs ?? arch?.firstSeenMs(c),
          reachableVia: reachableVia,
          postCount: arch?.postCount(c) ?? 0,
          posts: arch?.byAuthor(c) ?? const [],
          onPostTap: (post) {
            Navigator.of(context).pop();
            _openConvoFromFeed(post);
          },
          onMessage: () {
            Navigator.of(context).pop();
            _openChatWithPeer(c, npub: resolvedNpub);
          },
          following: _followedCalls.contains(c.toUpperCase()),
          blocked: _blockedCalls.contains(c.toUpperCase()),
          muted: RnsService.instance.isMutedCallsign(c),
          onSetFollow: (follow) {
            final uc = c.toUpperCase();
            if (follow) {
              _followedCalls.add(uc);
            } else {
              _followedCalls.remove(uc);
            }
            _applyNostrFollow(c, follow);
            _fieldValues['profile_target'] = c;
            _sendCommand(follow ? 'profile_follow' : 'profile_unfollow');
          },
          onSetBlock: (block) {
            final uc = c.toUpperCase();
            if (block) {
              _blockedCalls.add(uc);
            } else {
              _blockedCalls.remove(uc);
            }
            _fieldValues['profile_target'] = c;
            _sendCommand(block ? 'profile_block' : 'profile_unblock');
          },
          onSetMute: (mute) {
            RnsService.instance.setMutedCallsign(c, mute);
            if (mounted) setState(() {}); // re-filter the graph lists
          },
          // "Keep data": this device becomes a home for their posts and media.
          // Keyed by hex pubkey — what the mirror, the retention tiers and the
          // relay store all speak — so it is only offered for accounts we can
          // resolve an npub for.
          keepData:
              _keepHexOf(resolvedNpub) != null &&
              RnsService.instance.isKeepData(_keepHexOf(resolvedNpub)!),
          onSetKeep: _keepHexOf(resolvedNpub) == null
              ? null
              : (keep) {
                  RnsService.instance.setKeepData(
                    _keepHexOf(resolvedNpub)!,
                    keep,
                  );
                  if (mounted) setState(() {});
                },
          fetchMetadata: resolvedNpub == null
              ? null
              : () => RnsService.instance.fetchProfileMetadata(resolvedNpub),
          fetchDevices: () async => RnsService.instance.devicesForCallsign(c),
          resolveAvatar: _imageForPicture,
        ),
      ),
    );
  }

  /// Resolve a stream post author's callsign to its display name + avatar. Our
  /// own callsign uses the local identity; others use the auto-fetched NOSTR
  /// profile cache (populated only for people we follow).
  ({String? name, ImageProvider? avatar}) _streamProfileFor(String callsign) {
    final self = ProfileService.instance.activeProfile;
    if (self != null && callsign.toUpperCase() == self.callsign.toUpperCase()) {
      return (
        name: self.nickname.trim().isEmpty ? null : self.nickname.trim(),
        avatar: _loadSelfProfile().avatar,
      );
    }
    // The picture the station announced itself (XPRS.md 6.3.2) wins; the
    // NOSTR kind-0 note below is for stations that only speak NOSTR.
    final announced = stationAvatarImage(callsign, px: 256);
    final announcedNick = XprsProfiles.instance.nickSeen(callsign);
    final meta = RnsService.instance.profileMetaFor(callsign);
    if (announced != null || (announcedNick ?? '').isNotEmpty) {
      final pic = (meta?['picture'] ?? '').toString();
      return (
        name: announcedNick,
        avatar: announced ?? (pic.isEmpty ? null : _imageForPicture(pic)),
      );
    }
    if (meta == null) {
      // Not cached yet — if we follow this callsign, auto-fetch its NOSTR
      // profile (deduped + TTL-gated in the service; repaints via the listener).
      if (_followedCalls.contains(callsign.trim().toUpperCase())) {
        RnsService.instance.fetchFollowedProfile(callsign);
      }
      return (name: null, avatar: null);
    }
    final name = (meta['name'] ?? meta['display_name'] ?? '').toString().trim();
    final pic = (meta['picture'] ?? '').toString();
    return (
      name: name.isEmpty ? null : name,
      avatar: pic.isEmpty ? null : _imageForPicture(pic),
    );
  }

  /// Read our own profile (nickname/description/avatar) for the profile view.
  /// The picture is the one other stations see, from the media store; the
  /// profile's storage is not touched here (it may be an encrypted container,
  /// and a synchronous file check does not belong on this isolate).
  SelfData _loadSelfProfile() {
    final p = ProfileService.instance.activeProfile;
    if (p == null) return (name: null, about: null, avatar: null);
    return (
      name: p.nickname,
      about: p.description,
      avatar: stationAvatarImage(p.wireCallsign, px: 256, want: false),
    );
  }

  /// Open the profile editor. Saving is all it takes: the core puts the
  /// changed name, picture and description on the air (XprsProfiles), as a
  /// `t:identity` decoration and a NOSTR kind-0 note, whichever editor saved.
  Future<void> _editOwnProfile() async {
    final p = ProfileService.instance.activeProfile;
    if (p == null) return;
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => ProfileEditPage(profile: p)),
    );
  }

  /// Resolve a profile `picture` field to an avatar image: an inline `data:` URI
  /// (preferred — bytes are right there) or a `file:<sha>` media token resolved
  /// from the local media archive (swarm fetch kicked off if missing).
  ImageProvider? _imageForPicture(String picture) {
    final pic = picture.trim();
    if (pic.isEmpty) return null;
    if (pic.startsWith('data:')) {
      final comma = pic.indexOf(',');
      if (comma < 0) return null;
      try {
        // Bounded, because a wapp can hand this anything: the Things wapp
        // fetches a still off a camera on the LAN, and a 5 MP one decoded at
        // full size is a 20 MB texture and an OOM on a budget phone
        // (docs/performance.md §8.14). 720 px wide is more than any field
        // this is drawn in.
        return ResizeImage(
          MemoryImage(base64Decode(pic.substring(comma + 1))),
          width: 720,
          allowUpscaling: false,
        );
      } catch (_) {
        return null;
      }
    }
    // A picture on the web (a board's product photo from the firmware
    // catalogue), decoded bounded like every network image here.
    if (pic.startsWith('https://') || pic.startsWith('http://')) {
      return thingImage(pic, width: 720);
    }
    final refs = MediaRef.findAll(pic);
    if (refs.isEmpty) return null;
    final ref = refs.first;
    final bytes = sharedMediaArchive()?.get(ref.sha256);
    if (bytes != null) return MemoryImage(bytes);
    maybeFetchSharedMedia(ref.token, 'in');
    return null;
  }

  // ── Tasks viewer ──────────────────────────────────────────────────

  Widget _buildTasksScreen() {
    final cs = Theme.of(context).colorScheme;
    final tasks = _taskSnapshot;

    final running = tasks.where((t) => t.status == TaskStatus.running).length;
    final idle = tasks.where((t) => t.status == TaskStatus.idle).length;
    final paused = tasks.where((t) => t.status == TaskStatus.paused).length;
    final errored = tasks.where((t) => t.status == TaskStatus.error).length;

    return Column(
      children: [
        // Header summary + bulk actions
        Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(color: cs.outlineVariant.withAlpha(80)),
            ),
          ),
          child: Row(
            children: [
              _StatusPill(
                label: 'running',
                count: running,
                color: Colors.green,
              ),
              const SizedBox(width: 6),
              _StatusPill(label: 'idle', count: idle, color: cs.primary),
              const SizedBox(width: 6),
              _StatusPill(label: 'paused', count: paused, color: Colors.amber),
              const SizedBox(width: 6),
              _StatusPill(label: 'error', count: errored, color: cs.error),
              const Spacer(),
              TextButton.icon(
                onPressed: () => _sendCommand('pause-all'),
                icon: const Icon(Icons.pause_circle, size: 18),
                label: Text(tr('wapp_host.tasks.pause_all')),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
              ),
              TextButton.icon(
                onPressed: () => _sendCommand('resume-all'),
                icon: const Icon(Icons.play_circle, size: 18),
                label: Text(tr('wapp_host.tasks.resume_all')),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: tasks.isEmpty
              ? Center(
                  child: Text(
                    tr('wapp_host.tasks.none'),
                    style: const TextStyle(color: Colors.grey),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  itemCount: tasks.length,
                  itemBuilder: (context, i) => _buildTaskCard(tasks[i], cs),
                ),
        ),
      ],
    );
  }

  Widget _buildTaskCard(MonitoredTask task, ColorScheme cs) {
    final statusColor = switch (task.status) {
      TaskStatus.running => Colors.green,
      TaskStatus.idle => cs.primary,
      TaskStatus.paused => Colors.amber,
      TaskStatus.error => cs.error,
    };
    final priorityColor = switch (task.priority) {
      TaskPriority.critical => cs.error,
      TaskPriority.normal => cs.primary,
      TaskPriority.low => cs.onSurfaceVariant,
    };
    final bootColor = switch (task.bootStart) {
      BootStart.sequential => Colors.deepOrange,
      BootStart.parallel => Colors.cyan,
      BootStart.none => cs.onSurfaceVariant,
    };
    final isCritical = task.priority == TaskPriority.critical;
    final isPaused = task.status == TaskStatus.paused;
    final lastMs = task.lastDuration?.inMilliseconds;

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: cs.outlineVariant.withAlpha(80)),
      ),
      color: cs.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Title row: name + pills
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        task.name,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        task.id,
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 11,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                _MiniPill(label: task.status.name, color: statusColor),
                const SizedBox(width: 4),
                _MiniPill(label: task.priority.name, color: priorityColor),
                const SizedBox(width: 4),
                _MiniPill(label: task.type.name, color: cs.onSurfaceVariant),
                if (task.bootStart != BootStart.none) ...[
                  const SizedBox(width: 4),
                  _MiniPill(
                    label: 'boot:${task.bootStart.name}',
                    color: bootColor,
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            // Stats
            Wrap(
              spacing: 14,
              runSpacing: 4,
              children: [
                _Stat(label: 'service', value: task.serviceName),
                _Stat(label: 'runs', value: '${task.runCount}'),
                _Stat(label: 'ok', value: '${task.successCount}'),
                _Stat(label: 'fail', value: '${task.failCount}'),
                if (lastMs != null) _Stat(label: 'last', value: '${lastMs}ms'),
                _Stat(label: 'cpu', value: '${task.totalCpuMs}ms'),
                if (task.interval != null)
                  _Stat(
                    label: 'every',
                    value: '${task.interval!.inMilliseconds}ms',
                  ),
              ],
            ),
            if (task.lastError != null) ...[
              const SizedBox(height: 6),
              Text(
                task.lastError!,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11,
                  color: cs.error,
                ),
              ),
            ],
            const SizedBox(height: 8),
            // Actions
            Row(
              children: [
                if (!isCritical && !isPaused)
                  TextButton.icon(
                    onPressed: () => _sendCommand('pause ${task.id}'),
                    icon: const Icon(Icons.pause, size: 16),
                    label: Text(tr('wapp_host.tasks.pause')),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                if (isPaused)
                  TextButton.icon(
                    onPressed: () => _sendCommand('resume ${task.id}'),
                    icon: const Icon(Icons.play_arrow, size: 16),
                    label: Text(tr('wapp_host.tasks.resume')),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                const Spacer(),
                if (isCritical)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(
                      'critical — cannot pause',
                      style: TextStyle(
                        fontSize: 11,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ── Output-only screen (Shop catalog) ──────────────────────────────

  // ── Palette ─────────────────────────────────────────────────────

  // ── Canvas ──────────────────────────────────────────────────────

  // ── Drop handling ──────────────────────────────────────────────

  /// Deep clone a JSON-shaped map so palette templates are inserted
  /// as independent instances. `jsonDecode(jsonEncode(x))` is the
  /// canonical way to deep-copy a JSON value in Dart.
  Map<String, dynamic> _deepClone(Map<String, dynamic> source) {
    return jsonDecode(jsonEncode(source)) as Map<String, dynamic>;
  }

  // ── Inspector (right pane) ─────────────────────────────────────

  // ── Translations editor ───────────────────────────────────────

  /// Convert whatever's sitting in `_fieldValues['translations']`
  /// into the strongly-typed shape the installer expects. Returns
  /// null when there's nothing usable so the installer can skip
  /// the lang/ write path entirely.
  Map<String, Map<String, String>>? _coerceTranslations(dynamic raw) {
    if (raw is Map<String, Map<String, String>>) {
      return raw.isEmpty ? null : raw;
    }
    if (raw is Map) {
      final out = <String, Map<String, String>>{};
      for (final e in raw.entries) {
        final loc = e.key.toString();
        final inner = e.value;
        if (inner is Map) {
          final map = <String, String>{};
          for (final kv in inner.entries) {
            map[kv.key.toString()] = kv.value?.toString() ?? '';
          }
          if (map.isNotEmpty) out[loc] = map;
        }
      }
      return out.isEmpty ? null : out;
    }
    return null;
  }

  Widget _buildSourcesScreen() {
    final cs = Theme.of(context).colorScheme;

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        // Header.
        Text(
          'Repositories',
          style: Theme.of(
            context,
          ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 4),
        Text(
          tr('wapp_host.store.sources.help'),
          style: TextStyle(color: cs.onSurfaceVariant, height: 1.35),
        ),
        const SizedBox(height: 20),

        // Existing repositories list.
        if (!_sourcesLoaded)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_storeSources.isEmpty)
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: cs.surfaceContainerLow,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: cs.outlineVariant.withAlpha(80)),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline, color: cs.onSurfaceVariant),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    tr('wapp_host.store.sources.none'),
                    style: TextStyle(color: cs.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          )
        else
          for (var i = 0; i < _storeSources.length; i++)
            _buildSourceRow(_storeSources[i], i, cs),

        const SizedBox(height: 24),

        // Add new.
        Text(
          tr('wapp_host.store.sources.add'),
          style: Theme.of(
            context,
          ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: cs.surfaceContainerLow,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: cs.outlineVariant.withAlpha(80)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _sourcesInputController,
                      enabled: !_sourcesBusy,
                      decoration: InputDecoration(
                        hintText: 'https://example.com',
                        prefixIcon: const Icon(Icons.link, size: 20),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        isDense: true,
                      ),
                      onSubmitted: (_) => _addSource(),
                      onChanged: (_) {
                        if (_sourcesError.isNotEmpty) {
                          setState(() => _sourcesError = '');
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton.icon(
                    onPressed: _sourcesBusy ? null : _addSource,
                    icon: _sourcesBusy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.add, size: 18),
                    label: Text(tr('common.add')),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 14,
                      ),
                    ),
                  ),
                ],
              ),
              if (_sourcesError.isNotEmpty) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Icon(Icons.error_outline, size: 16, color: cs.error),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _sourcesError,
                        style: TextStyle(fontSize: 12, color: cs.error),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              Text(
                tr('wapp_host.store.sources.url_help'),
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// One row inside the repositories list — shows the host chip,
  /// the raw URL in monospace, and a red remove button.
  Widget _buildSourceRow(String url, int index, ColorScheme cs) {
    final host = _extractHostForDisplay(url);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: cs.outlineVariant.withAlpha(80)),
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: cs.primaryContainer,
              borderRadius: BorderRadius.circular(10),
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.cloud_outlined,
              size: 20,
              color: cs.onPrimaryContainer,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(host, style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(
                  url,
                  style: TextStyle(
                    fontSize: 11,
                    color: cs.onSurfaceVariant,
                    fontFamily: 'monospace',
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: _sourcesBusy ? null : () => _removeSource(index),
            icon: Icon(Icons.delete_outline, color: cs.error),
            tooltip: tr('common.remove'),
          ),
        ],
      ),
    );
  }

  /// Human-readable host extracted from a URL / path. Mirrors the
  /// wapp's own `extract_host` behaviour so chips look the same on
  /// both sides.
  String _extractHostForDisplay(String url) {
    var p = url;
    if (p.startsWith('https://')) {
      p = p.substring(8);
    } else if (p.startsWith('http://')) {
      p = p.substring(7);
    } else {
      return 'local';
    }
    final end = p.indexOf(RegExp(r'[/:?]'));
    return end < 0 ? p : p.substring(0, end);
  }

  /// Kick off the Add flow: validate the URL, and if it passes,
  /// append it to [_storeSources] and push the new list to the wapp.
  Future<void> _addSource() async {
    final raw = _sourcesInputController.text.trim();
    if (raw.isEmpty) return;
    if (_storeSources.contains(raw)) {
      setState(() => _sourcesError = tr('wapp_host.store.sources.dup'));
      return;
    }
    setState(() {
      _sourcesBusy = true;
      _sourcesError = '';
    });
    try {
      final resolved = await _validateSource(raw);
      if (resolved == null) {
        if (mounted) {
          setState(() {
            _sourcesBusy = false;
            _sourcesError = tr('wapp_host.store.sources.invalid');
          });
        }
        return;
      }
      if (_storeSources.contains(resolved)) {
        if (mounted) {
          setState(() {
            _sourcesBusy = false;
            _sourcesError =
                tr('wapp_host.store.sources.dup_as', {'url': resolved});
          });
        }
        return;
      }
      final next = [..._storeSources, resolved];
      _pushSources(next);
      if (mounted) {
        _sourcesInputController.clear();
        setState(() {
          _sourcesBusy = false;
          _sourcesError = '';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _sourcesBusy = false;
          _sourcesError = tr('wapp_host.store.sources.failed', {'error': e});
        });
      }
    }
  }

  /// Drop the entry at [index] from [_storeSources] and push the
  /// shorter list back to the wapp. The wapp will echo the new
  /// store.sources and trigger a catalog refresh.
  void _removeSource(int index) {
    if (index < 0 || index >= _storeSources.length) return;
    final next = [..._storeSources];
    next.removeAt(index);
    _pushSources(next);
  }

  /// Send the authoritative sources list back to the wapp as a
  /// `set_sources` action. The wapp persists, re-parses, re-fetches,
  /// and echoes store.sources so this widget rebuilds with the
  /// confirmed state.
  void _pushSources(List<String> next) {
    _fieldValues['source'] = next.join('\n');
    setState(() => _storeSources = next);
    _engine.sendMessage(
      jsonEncode({
        'type': 'action',
        'action': 'set_sources',
        'fields': {'source': next.join('\n')},
      }),
    );
    _engine.handleEvent();
    _drainOutbox();
  }

  /// Probe [raw] for a valid wapp index. Tries `<raw>/wapps/index.json`
  /// first, falls back to `<raw>/index.json`, and finally accepts the
  /// bare URL if it already points at a `.json` file. Returns the
  /// normalised URL that will be stored on success, or null on
  /// failure. Local paths are checked via filesystem I/O.
  Future<String?> _validateSource(String raw) async {
    final lowered = raw.toLowerCase();
    final isUrl =
        lowered.startsWith('http://') || lowered.startsWith('https://');
    if (isUrl) {
      // Build candidate URLs to try in priority order.
      final trimmed = raw.endsWith('/')
          ? raw.substring(0, raw.length - 1)
          : raw;
      final candidates = <String>[];
      if (lowered.endsWith('.json')) {
        candidates.add(raw);
      } else {
        candidates.add('$trimmed/catalog.json');
        candidates.add('$trimmed/wapps/index.json');
        candidates.add('$trimmed/index.json');
      }
      for (final candidate in candidates) {
        if (await _probeJsonUrl(candidate)) {
          // Store the candidate that worked — the wapp uses it as-is
          // because it ends with .json.
          return candidate;
        }
      }
      return null;
    }
    // Local filesystem candidates. Skipped entirely on web — the
    // browser has no filesystem so a local path here is nonsense.
    if (kIsWeb) return null;
    final candidates = <String>[];
    if (lowered.endsWith('.json')) {
      candidates.add(raw);
    } else {
      final base = raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
      candidates.add('$base/wapps/index.json');
      candidates.add('$base/index.json');
    }
    for (final candidate in candidates) {
      try {
        final bytes = platform.readArbitraryFileBytesSync(candidate);
        if (bytes == null) continue;
        final contents = utf8.decode(bytes);
        try {
          final parsed = jsonDecode(contents);
          if (parsed is List) return candidate;
        } catch (_) {}
      } catch (_) {}
    }
    return null;
  }

  /// Fetch [url] and return true if it responds 200 with a JSON array
  /// body. Goes through the connections internet transport so the same
  /// code runs on desktop and web. Six-second deadline matches the
  /// previous implementation.
  Future<bool> _probeJsonUrl(String url) async {
    try {
      final resp = await HttpTransport.shared.get(
        Uri.parse(url),
        timeout: const Duration(seconds: 6),
      );
      if (!resp.isOk) return false;
      final parsed = jsonDecode(resp.bodyString);
      if (parsed is List) return true;
      return parsed is Map &&
          '${parsed['schema'] ?? ''}'.startsWith('xprs.apps.catalog/') &&
          parsed['apps'] is List;
    } catch (_) {
      return false;
    }
  }

  /// Wapp Store catalog: render the structured cards a wapp pushed via
  /// `ui.data` (target "catalog"), plus the screen's header-actions menu (the
  /// top-right ⋮). Tapping a card's action dispatches it back to the wapp (e.g.
  /// "install:<slug>" → the store's do_install), so the store stays in control.
  Widget _buildCardsScreen(GeoUiBlock screen, GeoUiBlock cardsGroup) {
    final cs = Theme.of(context).colorScheme;
    final updates = _catalogUpdateSlugs();

    void dispatch(String name) {
      if (name.isEmpty) return;
      _engine.sendMessage(jsonEncode({'type': 'action', 'action': name}));
      _engine.handleEvent();
      _drainOutbox();
    }

    // Collect the header-actions menu items (the top-right ⋮).
    final menuItems = <GeoUiBlock>[];
    for (final g in screen.children.where(
      (c) => c.keyword == 'group' && c.type == 'header-actions',
    )) {
      for (final m in g.children.where(
        (c) => c.keyword == 'group' && c.type == 'menu',
      )) {
        menuItems.addAll(m.children.where((c) => c.keyword == 'action'));
      }
      menuItems.addAll(g.children.where((c) => c.keyword == 'action'));
    }

    final tip = _i18n.resolve(screen.getString('tip') ?? '');
    final empty = _i18n.resolve(
      cardsGroup.getString('empty') ?? tr('wapp_host.store.empty'),
    );
    final query = _storeSearch.trim().toLowerCase();
    final shown = query.isEmpty
        ? _catalogItems
        : _catalogItems.where((it) {
            final hay = '${it['id'] ?? ''} ${it['title'] ?? ''} '
                    '${it['subtitle'] ?? ''} ${it['description'] ?? ''}'
                .toLowerCase();
            return hay.contains(query);
          }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 6, 4),
          child: Row(
            children: [
              Expanded(
                child: tip.isEmpty
                    ? const SizedBox.shrink()
                    : Text(
                        tip,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
              ),
              if (updates.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Badge(
                    label: Text('${updates.length}'),
                    child: Icon(
                      Icons.system_update,
                      color: cs.onSurfaceVariant,
                      size: 22,
                    ),
                  ),
                ),
              if (menuItems.isNotEmpty)
                PopupMenuButton<String>(
                  icon: const Icon(Icons.more_vert),
                  tooltip: tr('wapp_host.menu.options'),
                  onSelected: dispatch,
                  itemBuilder: (_) => [
                    for (final a in menuItems)
                      PopupMenuItem<String>(
                        value: a.name ?? '',
                        child: Row(
                          children: [
                            Icon(
                              geoUiResolveIcon(a.getString('icon') ?? 'tune'),
                              size: 20,
                            ),
                            const SizedBox(width: 10),
                            Text(
                              _i18n.resolve(
                                a.getString('label') ?? a.name ?? '',
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
        if (updates.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Material(
              color: cs.tertiaryContainer,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                child: Row(
                  children: [
                    Icon(
                      Icons.system_update,
                      color: cs.onTertiaryContainer,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        updates.length == 1
                            ? '1 update available'
                            : '${updates.length} updates available',
                        style: TextStyle(
                          color: cs.onTertiaryContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: _updatingAll ? null : () => _updateAll(),
                      icon: _updatingAll
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.upgrade, size: 16),
                      label: Text(tr(_updatingAll ? 'wapp_host.store.updating' : 'wapp_host.store.update_all')),
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (_catalogItems.isNotEmpty || query.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Container(
              decoration: BoxDecoration(
                color: cs.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: cs.outlineVariant.withAlpha(80)),
              ),
              child: TextField(
                textInputAction: TextInputAction.search,
                onChanged: (v) => setState(() => _storeSearch = v),
                decoration: InputDecoration(
                  hintText: tr('wapp_host.store.search_apps'),
                  prefixIcon: Icon(Icons.search, color: cs.onSurfaceVariant),
                  suffixIcon: _storeSearch.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.close),
                          onPressed: () => setState(() => _storeSearch = ''),
                        ),
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 12),
                ),
              ),
            ),
          ),
        Expanded(
          child: shown.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                      query.isEmpty ? empty : tr('wapp_host.store.no_match', {'query': _storeSearch}),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: cs.onSurfaceVariant),
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                  itemCount: shown.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (_, i) => _catalogCard(shown[i], cs, dispatch),
                ),
        ),
      ],
    );
  }

  Widget _catalogCard(
    Map<String, dynamic> item,
    ColorScheme cs,
    void Function(String) dispatch,
  ) {
    final id = '${item['id'] ?? ''}';
    final title = '${item['title'] ?? (id.isEmpty ? 'Wapp' : id)}';
    final subtitle = '${item['subtitle'] ?? ''}';
    final desc = '${item['description'] ?? ''}';
    final chips = (item['chips'] as List?) ?? const [];
    final actions = (item['actions'] as List?) ?? const [];
    final action = actions.isNotEmpty && actions.first is Map
        ? Map<String, dynamic>.from(actions.first as Map)
        : null;

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: cs.primaryContainer,
                borderRadius: BorderRadius.circular(10),
              ),
              child: _storeIconWidget(
                id,
                size: 26,
                color: cs.onPrimaryContainer,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 15,
                    ),
                  ),
                  if (subtitle.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        subtitle,
                        style: TextStyle(
                          fontSize: 12,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                  if (desc.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      // A forum post's body is formatted text (XPRS.md
                      // 4.11): links tap, emphasis shows.
                      child: xprsMdHasMarkup(desc)
                          ? XprsMdText(desc,
                              style: TextStyle(
                                  fontSize: 13, color: cs.onSurface),
                              linkColor: cs.primary,
                              mutedColor: cs.onSurfaceVariant,
                              maxLines: 3)
                          : Text(
                              desc,
                              style: const TextStyle(fontSize: 13),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                    ),
                  if (chips.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final c in chips.whereType<Map>())
                            _catalogChip(
                              '${c['label'] ?? ''}',
                              '${c['icon'] ?? ''}',
                              cs,
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            _catalogTrailing(_wappSlug(id), title, action, cs, dispatch),
          ],
        ),
      ),
    );
  }

  /// The trailing controls of a catalog card: the Install/Update/Installed
  /// button, plus an Uninstall (delete) button for anything installed on this
  /// device — except the store itself, which can't remove itself while running.
  Widget _catalogTrailing(
    String slug,
    String title,
    Map<String, dynamic>? action,
    ColorScheme cs,
    void Function(String) dispatch,
  ) {
    final btn = action != null
        ? _catalogActionButton(slug, action, cs, dispatch)
        : const SizedBox.shrink();
    final installed = _catalogState(slug) != 'install';
    final canUninstall = installed && slug != 'install' && slug != _wappName;
    if (!canUninstall) return btn;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        btn,
        IconButton(
          icon: const Icon(Icons.delete_outline, size: 20),
          tooltip: tr('common.uninstall'),
          visualDensity: VisualDensity.compact,
          color: cs.error,
          onPressed: () => _confirmUninstallFromStore(slug, title),
        ),
      ],
    );
  }

  /// Confirm, then remove an installed wapp from this device. The folder/catalog
  /// is untouched, so the card flips back to "Install" and the wapp can be
  /// reinstalled anytime.
  Future<void> _confirmUninstallFromStore(String slug, String title) async {
    final name = title.isEmpty ? slug : title;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final dcs = Theme.of(ctx).colorScheme;
        return AlertDialog(
          title: Text(tr('wapp_host.store.uninstall.title', {'name': name})),
          content: Text(tr('wapp_host.store.uninstall.body')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('common.cancel')),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: dcs.error,
                foregroundColor: dcs.onError,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('common.uninstall')),
            ),
          ],
        );
      },
    );
    if (ok != true) return;
    final result = await WappInstallerService.instance.uninstall(slug);
    if (!result.ok) {
      _outputLines.add(_OutputLine(result.error ?? 'Uninstall failed', 'err'));
    } else {
      _outputLines.add(_OutputLine('$name uninstalled', 'info'));
      // The wapp keeps its own installed list in KV; keep it in step.
      _engine.sendMessage(jsonEncode({'type': 'wapp.removed', 'name': slug}));
      _pumpEngine();
    }
    await _refreshInstalledVersions();
    if (mounted) setState(() {});
  }

  Widget _catalogChip(String label, String icon, ColorScheme cs) {
    if (label.isEmpty) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: cs.onSurfaceVariant.withAlpha(28),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon.isNotEmpty) ...[
            Icon(geoUiResolveIcon(icon), size: 13, color: cs.onSurfaceVariant),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  /// Render a catalog card's button from the host-computed install state for
  /// [slug] (authoritative — based on what's actually installed on the device),
  /// not the label the store guessed. The action name is still the store's
  /// (e.g. "install:<file>") so the dispatch reaches do_install.
  Widget _catalogActionButton(
    String slug,
    Map<String, dynamic> a,
    ColorScheme cs,
    void Function(String) dispatch,
  ) {
    final name = '${a['name'] ?? 'install:$slug'}';
    switch (_catalogState(slug)) {
      case 'installed':
        return OutlinedButton.icon(
          onPressed: null,
          icon: const Icon(Icons.check, size: 16),
          label: Text(tr('wapp_host.store.installed')),
          style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
        );
      case 'update':
        return FilledButton.icon(
          onPressed: () => dispatch(name),
          icon: const Icon(Icons.upgrade, size: 16),
          label: Text(tr('common.update')),
          style: FilledButton.styleFrom(
            visualDensity: VisualDensity.compact,
            backgroundColor: cs.tertiary,
            foregroundColor: cs.onTertiary,
          ),
        );
      default:
        return FilledButton.icon(
          onPressed: () => dispatch(name),
          icon: const Icon(Icons.download, size: 16),
          label: Text(tr('common.install')),
          style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
        );
    }
  }

  Widget _buildOutputScreen() {
    // Parse output lines into wapp entries for card display. The wapp's
    // main.c still speaks a text-log protocol, so we regex-lift the
    // structured catalog rows out of it on the host side. Format:
    //   [info] N wapp(s) available:
    //   [out]   name            vX.Y.Z  (NKB)  [installed] or [update: ...]
    //   [out]     Description text
    //   [out]     @host.example.com       <- optional source chip
    //   [out]     by:npub1…              <- optional publisher chip
    //
    // The description / host / publisher lines all use a 4-space
    // indent and are attached to the most recently emitted wapp
    // entry. That lets the wapp emit them in any order without
    // needing a strict grammar on the host side.
    final wapps = <_CatalogWapp>[];
    final errors = <String>[];

    for (var i = 0; i < _outputLines.length; i++) {
      final line = _outputLines[i];
      final text = line.text;

      final match = RegExp(
        r'^\s{2}(\S+)\s+v(\S+)(?:\s+\(([^)]+)\))?(.*)$',
      ).firstMatch(text);
      if (match != null && line.level == 'out') {
        final name = match.group(1)!;
        final version = match.group(2)!;
        final size = match.group(3) ?? '';
        final status = match.group(4)?.trim() ?? '';

        final actuallyInstalled = _installed.existsSync('$name/app.wasm');

        wapps.add(
          _CatalogWapp(
            name: name,
            version: version,
            size: size,
            installed: actuallyInstalled,
            updateAvailable: status.contains('[update:'),
          ),
        );
        continue;
      }

      // Metadata line attached to the previously-added wapp. The
      // four-space indent is the wapp's way of saying "this belongs
      // to the entry above me".
      if (line.level == 'out' && text.startsWith('    ') && wapps.isNotEmpty) {
        final meta = text.trimLeft();
        final last = wapps.last;
        if (meta.startsWith('@')) {
          last.sourceHost = meta.substring(1);
        } else if (meta.startsWith('by:')) {
          last.publisherNpub = meta.substring(3);
        } else if (last.description.isEmpty) {
          last.description = meta;
        }
        continue;
      }

      if (line.level == 'err') {
        errors.add(text);
      }
    }

    // Enrich catalog entries with NDF store metadata.
    for (final wapp in wapps) {
      _enrichCatalogWapp(wapp);
    }

    final cs = Theme.of(context).colorScheme;
    final source = (_fieldValues['source'] as String?) ?? '';
    final query = _storeSearch.toLowerCase();
    final visibleWapps = query.isEmpty
        ? wapps
        : wapps
              .where(
                (w) =>
                    w.name.toLowerCase().contains(query) ||
                    w.description.toLowerCase().contains(query),
              )
              .toList();

    final hasCatalog = wapps.isNotEmpty;

    return CustomScrollView(
      controller: _scrollController,
      slivers: [
        // Store header — search + refresh + source chip. Pinned so it
        // stays visible while the catalog scrolls.
        // Plain adapter rather than a pinned persistent header — the
        // latter requires a fixed extent that Flutter's layout engine
        // clamps against the child's paintExtent, and any mismatch
        // throws "layoutExtent exceeds paintExtent" which tears down
        // the whole CustomScrollView before any card can render.
        // Losing the pin-on-scroll behaviour is a fair trade for a
        // store view that actually shows content.
        SliverToBoxAdapter(child: _buildStoreHeader(cs, total: wapps.length)),

        // Featured banner for the first catalog entry — a little
        // Play-Store-flavoured spotlight on what's "new" in the repo.
        if (hasCatalog)
          SliverToBoxAdapter(child: _buildFeaturedCard(wapps.first, cs)),

        // Error strip — only shown when the wapp emitted [err] lines.
        if (errors.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: cs.errorContainer.withAlpha(120),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: cs.error.withAlpha(120)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.error_outline, size: 18, color: cs.error),
                        const SizedBox(width: 8),
                        Text(
                          tr('wapp_host.store.error'),
                          style: TextStyle(
                            color: cs.onErrorContainer,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    for (final err in errors)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          err,
                          style: TextStyle(
                            color: cs.onErrorContainer,
                            fontSize: 12,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),

        // Section heading above the list.
        if (hasCatalog)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
              child: Row(
                children: [
                  Text(
                    tr(query.isEmpty ? 'wapp_host.store.all' : 'wapp_host.store.results'),
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: cs.primaryContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '${visibleWapps.length}',
                      style: TextStyle(
                        color: cs.onPrimaryContainer,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),

        // Empty / error states.
        if (!hasCatalog)
          SliverFillRemaining(
            hasScrollBody: false,
            child: _buildStoreEmptyState(cs, source: source),
          )
        else if (visibleWapps.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: Text(
                  tr('wapp_host.store.no_match', {'query': _storeSearch}),
                  style: TextStyle(color: cs.onSurfaceVariant),
                ),
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            sliver: SliverGrid(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 220,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 1.45,
              ),
              delegate: SliverChildBuilderDelegate(
                (_, i) => _buildWappCard(visibleWapps[i], cs),
                childCount: visibleWapps.length,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildStoreHeader(ColorScheme cs, {required int total}) {
    return Container(
      color: cs.surface,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Row(
        children: [
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: cs.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: cs.outlineVariant.withAlpha(80)),
              ),
              child: TextField(
                textInputAction: TextInputAction.search,
                onChanged: (v) => setState(() => _storeSearch = v),
                decoration: InputDecoration(
                  hintText: tr('wapp_host.store.search_wapps'),
                  prefixIcon: Icon(Icons.search, color: cs.onSurfaceVariant),
                  suffixIcon: _storeSearch.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.close),
                          onPressed: () => setState(() => _storeSearch = ''),
                        ),
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Material(
            color: cs.surfaceContainerHigh,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () {
                _sendCommand('list');
                _engine.handleEvent();
                _drainOutbox();
              },
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Icon(Icons.refresh, color: cs.primary),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStoreEmptyState(ColorScheme cs, {required String source}) {
    final hasSource = source.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 96,
            height: 96,
            decoration: BoxDecoration(
              color: cs.primaryContainer,
              borderRadius: BorderRadius.circular(28),
            ),
            alignment: Alignment.center,
            child: Icon(Icons.storefront, size: 56, color: cs.primary),
          ),
          const SizedBox(height: 20),
          Text(
            tr(hasSource ? 'wapp_host.store.loading' : 'wapp_host.store.no_repo'),
            style: Theme.of(
              context,
            ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Text(
            tr(hasSource
                ? 'wapp_host.store.loading.help'
                : 'wapp_host.store.no_repo.help'),
            textAlign: TextAlign.center,
            style: TextStyle(color: cs.onSurfaceVariant, height: 1.4),
          ),
          if (!hasSource) ...[
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: () {
                if (_tabController != null) _tabController!.animateTo(1);
              },
              icon: const Icon(Icons.settings, size: 18),
              label: Text(tr('wapp_host.store.open_settings')),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFeaturedCard(_CatalogWapp wapp, ColorScheme cs) {
    final color = _storeCardColor(wapp.name);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [color.withAlpha(180), color.withAlpha(90)],
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: Colors.white.withAlpha(40),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Colors.white.withAlpha(90)),
              ),
              alignment: Alignment.center,
              child: _storeIconWidget(wapp.name, size: 40),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Featured',
                    style: TextStyle(
                      color: Colors.white.withAlpha(200),
                      fontSize: 11,
                      letterSpacing: 1.2,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    wapp.name,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 4),
                  if (wapp.description.isNotEmpty)
                    Text(
                      wapp.description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withAlpha(230),
                        fontSize: 13,
                        height: 1.3,
                      ),
                    ),
                  const SizedBox(height: 10),
                  _storeActionButton(wapp, cs, dark: true),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Enrich a catalog wapp with NDF store metadata — reads
  /// `store/description.json` and `social.zx` from the wapp
  /// package (installed copy or built-in archive).
  void _enrichCatalogWapp(_CatalogWapp wapp) {
    // Resolve the wapp's own package storage — installed copy first,
    // then built-in archive. Never fall back to the current wapp's
    // storage (_pkg) since that's the install wapp itself.
    Uint8List? _readFromWapp(String relativePath) {
      // 1. Installed copy
      if (_installed.existsSync('${wapp.name}/manifest.json')) {
        final bytes = ScopedProfileStorage(
          _installed,
          wapp.name,
        ).readBytesSync(relativePath);
        if (bytes != null) return bytes;
      }
      // 2. Built-in archive
      final archivePkg = wappPackageStorage(
        '${platform.currentDirectory()}/../apps/${wapp.name}',
      );
      return archivePkg.readBytesSync(relativePath);
    }

    final effectiveBytes = _readFromWapp('store/description.json');

    if (effectiveBytes != null) {
      try {
        final desc =
            jsonDecode(utf8.decode(effectiveBytes)) as Map<String, dynamic>;
        final descriptions =
            desc['descriptions'] as Map<String, dynamic>? ?? {};
        // Resolve by active locale, fallback to en.
        final prefs = PreferencesService.instanceSync;
        final locale = prefs?.activeLocale() ?? 'en';
        final langCode = locale.split('_').first;
        final localeDesc =
            (descriptions[locale] ??
                    descriptions[langCode] ??
                    descriptions['en'])
                as Map<String, dynamic>?;
        if (localeDesc != null) {
          wapp.storeTitle = (localeDesc['title'] as String?) ?? '';
          wapp.storeSummary = (localeDesc['summary'] as String?) ?? '';
          wapp.storeBody = (localeDesc['body'] as String?) ?? '';
        }
        wapp.changelog = (desc['changelog'] as String?) ?? '';
        final shots = desc['screenshots'];
        if (shots is List) {
          wapp.screenshotPaths = shots.cast<String>();
        }
      } catch (_) {}
    }

    // Read permissions.json for interaction settings.
    final permBytes = _readFromWapp('permissions.json');
    if (permBytes != null) {
      try {
        final perm = jsonDecode(utf8.decode(permBytes)) as Map<String, dynamic>;
        final access = perm['access'] as Map<String, dynamic>? ?? {};
        final commentAccess = access['comment'] as Map<String, dynamic>?;
        final reactAccess = access['react'] as Map<String, dynamic>?;
        wapp.permitComments = commentAccess?['type'] != 'none';
        wapp.permitLikes = reactAccess?['type'] != 'none';
      } catch (_) {}
    }

    // If no store description was found, try reading the manifest's
    // description field as a title fallback.
    if (wapp.storeTitle.isEmpty) {
      final manifestBytes = _readFromWapp('manifest.json');
      if (manifestBytes != null) {
        try {
          final m =
              jsonDecode(utf8.decode(manifestBytes)) as Map<String, dynamic>;
          wapp.storeTitle = (m['description'] as String?) ?? '';
        } catch (_) {}
      }
    }

    // Read the social.zx counts.
    if (!kIsWeb) {
      // Find the wapp directory that holds social.zx.
      String? wappDir;
      if (_installed.existsSync('${wapp.name}/manifest.json')) {
        wappDir = _installed.getAbsolutePath(wapp.name);
      } else {
        final archiveDir =
            '${platform.currentDirectory()}/../apps/${wapp.name}';
        wappDir = archiveDir;
      }
      wapp.likeCount = WappSocialStore.instance.reactionCount(wappDir);
      wapp.commentCount = WappSocialStore.instance.commentCount(wappDir);
    }
  }

  Widget _buildWappCard(_CatalogWapp wapp, ColorScheme cs) {
    final tileColor = _storeCardColor(wapp.name);
    final profile = ProfileService.instance.activeProfile;
    final myNpub = profile?.npub ?? '';
    final liked = myNpub.isNotEmpty && wapp.permitLikes
        ? _isLiked(wapp)
        : false;
    // Title: store description > manifest description > name slug.
    // Avoid showing the name slug ("install") as title when we have
    // a proper human-readable name from the store description or
    // the manifest's description field.
    final displayTitle = wapp.storeTitle.isNotEmpty
        ? wapp.storeTitle
        : (wapp.description.isNotEmpty ? wapp.description : wapp.name);
    final displayDesc = wapp.storeSummary.isNotEmpty ? wapp.storeSummary : '';

    return Card(
      elevation: 1,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      clipBehavior: Clip.antiAlias,
      color: cs.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Icon + title row ──
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: tileColor,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  alignment: Alignment.center,
                  child: _storeIconWidget(wapp.name, size: 20),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        displayTitle,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        'v${wapp.version}',
                        style: TextStyle(
                          fontSize: 10,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // ── Description ──
          if (displayDesc.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
              child: Text(
                displayDesc,
                style: TextStyle(
                  fontSize: 11,
                  color: cs.onSurfaceVariant,
                  height: 1.3,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),

          const Spacer(),

          // ── Bottom bar: social + install ──
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 0, 6, 6),
            child: Row(
              children: [
                // Like
                if (wapp.permitLikes)
                  InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: myNpub.isNotEmpty
                        ? () => _toggleLike(wapp, myNpub)
                        : null,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 4,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            liked ? Icons.thumb_up : Icons.thumb_up_outlined,
                            size: 14,
                            color: liked ? cs.primary : cs.onSurfaceVariant,
                          ),
                          if (wapp.likeCount > 0) ...[
                            const SizedBox(width: 3),
                            Text(
                              '${wapp.likeCount}',
                              style: TextStyle(
                                fontSize: 11,
                                color: liked ? cs.primary : cs.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                // Comment
                if (wapp.permitComments)
                  InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () => _showComments(wapp),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 4,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.comment_outlined,
                            size: 14,
                            color: cs.onSurfaceVariant,
                          ),
                          if (wapp.commentCount > 0) ...[
                            const SizedBox(width: 3),
                            Text(
                              '${wapp.commentCount}',
                              style: TextStyle(
                                fontSize: 11,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                const Spacer(),
                // Install / Update
                SizedBox(height: 28, child: _storeActionButton(wapp, cs)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Social actions ──────────────────────────────────────────────

  String _wappDirFor(_CatalogWapp wapp) {
    if (_installed.existsSync('${wapp.name}/manifest.json')) {
      return _installed.getAbsolutePath(wapp.name);
    }
    return '${platform.currentDirectory()}/../apps/${wapp.name}';
  }

  bool _isLiked(_CatalogWapp wapp) {
    final npub = ProfileService.instance.activeProfile?.npub ?? '';
    if (npub.isEmpty) return false;
    return WappSocialStore.instance.hasReacted(_wappDirFor(wapp), npub);
  }

  void _toggleLike(_CatalogWapp wapp, String npub) {
    final dir = _wappDirFor(wapp);
    final store = WappSocialStore.instance;
    if (store.hasReacted(dir, npub)) {
      // Find and remove the reaction.
      final reactions = store.reactions(dir);
      for (final r in reactions) {
        if (r['npub'] == npub) {
          store.removeReaction(dir, r['id'] as String);
          break;
        }
      }
      wapp.likeCount = (wapp.likeCount - 1).clamp(0, 999999);
    } else {
      final id =
          '${npub.hashCode.abs()}_${DateTime.now().millisecondsSinceEpoch}';
      store.addReaction(dir, id: id, npub: npub);
      wapp.likeCount++;
    }
    setState(() {});
  }

  void _showComments(_CatalogWapp wapp) {
    final dir = _wappDirFor(wapp);
    final store = WappSocialStore.instance;
    final comments = store.topLevelComments(dir);
    final profile = ProfileService.instance.activeProfile;
    final myNpub = profile?.npub ?? '';
    final commentController = TextEditingController();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final currentComments = store.topLevelComments(dir);
            return DraggableScrollableSheet(
              initialChildSize: 0.6,
              minChildSize: 0.3,
              maxChildSize: 0.9,
              expand: false,
              builder: (ctx, scrollController) {
                final cs = Theme.of(ctx).colorScheme;
                return Column(
                  children: [
                    // Handle
                    Padding(
                      padding: const EdgeInsets.only(top: 8, bottom: 4),
                      child: Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: cs.onSurfaceVariant.withAlpha(80),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                      child: Row(
                        children: [
                          Text(
                            'Comments',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: cs.onSurface,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '${currentComments.length}',
                            style: TextStyle(
                              fontSize: 14,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    // Comment list
                    Expanded(
                      child: currentComments.isEmpty
                          ? Center(
                              child: Text(
                                tr('wapp_host.store.comments.none'),
                                style: TextStyle(color: cs.onSurfaceVariant),
                              ),
                            )
                          : ListView.builder(
                              controller: scrollController,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                              ),
                              itemCount: currentComments.length,
                              itemBuilder: (ctx, i) {
                                final c = currentComments[i];
                                final author = c['npub'] as String? ?? '';
                                final short = author.length > 16
                                    ? '${author.substring(0, 10)}...'
                                    : author;
                                final ts = c['created_at'] as int? ?? 0;
                                final date =
                                    DateTime.fromMillisecondsSinceEpoch(
                                      ts * 1000,
                                    );
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Icon(
                                            Icons.person_outline,
                                            size: 14,
                                            color: cs.onSurfaceVariant,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            short,
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color: cs.primary,
                                              fontFamily: 'monospace',
                                            ),
                                          ),
                                          const Spacer(),
                                          Text(
                                            '${date.day}/${date.month}/${date.year}',
                                            style: TextStyle(
                                              fontSize: 10,
                                              color: cs.onSurfaceVariant,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        c['content'] as String? ?? '',
                                        style: TextStyle(
                                          fontSize: 13,
                                          color: cs.onSurface,
                                          height: 1.4,
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                    ),
                    // Add comment input
                    if (myNpub.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.fromLTRB(16, 8, 8, 16),
                        decoration: BoxDecoration(
                          border: Border(
                            top: BorderSide(
                              color: cs.outlineVariant.withAlpha(80),
                            ),
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: commentController,
                                style: const TextStyle(fontSize: 13),
                                decoration: InputDecoration(
                                  hintText: tr('wapp_host.store.comments.hint'),
                                  isDense: true,
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                ),
                                onSubmitted: (text) {
                                  if (text.trim().isEmpty) return;
                                  final id =
                                      '${myNpub.hashCode.abs()}_${DateTime.now().millisecondsSinceEpoch}';
                                  store.addComment(
                                    dir,
                                    id: id,
                                    content: text.trim(),
                                    npub: myNpub,
                                  );
                                  commentController.clear();
                                  wapp.commentCount++;
                                  setSheetState(() {});
                                  setState(() {});
                                },
                              ),
                            ),
                            IconButton(
                              icon: Icon(
                                Icons.send,
                                color: cs.primary,
                                size: 20,
                              ),
                              onPressed: () {
                                final text = commentController.text.trim();
                                if (text.isEmpty) return;
                                final id =
                                    '${myNpub.hashCode.abs()}_${DateTime.now().millisecondsSinceEpoch}';
                                store.addComment(
                                  dir,
                                  id: id,
                                  content: text,
                                  npub: myNpub,
                                );
                                commentController.clear();
                                wapp.commentCount++;
                                setSheetState(() {});
                                setState(() {});
                              },
                            ),
                          ],
                        ),
                      ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  /// Render the right-side action button for a store card. Same widget
  /// used by both the featured banner and the list cards — the `dark`
  /// flag flips it to a white-on-transparent variant for the banner's
  /// coloured background.
  Widget _storeActionButton(
    _CatalogWapp wapp,
    ColorScheme cs, {
    bool dark = false,
  }) {
    // The card of the wapp showing this catalog (the store's own) is
    // what is running right now: no install action, a muted "Running"
    // chip.
    if (wapp.name == _wappName) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: (dark ? Colors.white : cs.onSurfaceVariant).withAlpha(40),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          'Running',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: dark ? Colors.white : cs.onSurfaceVariant,
          ),
        ),
      );
    }

    if (wapp.installed && !wapp.updateAvailable) {
      return OutlinedButton.icon(
        onPressed: () => _uninstallWapp(wapp.name),
        icon: const Icon(Icons.check, size: 16),
        label: Text(tr('wapp_host.store.installed')),
        style: OutlinedButton.styleFrom(
          foregroundColor: dark ? Colors.white : cs.primary,
          side: BorderSide(
            color: dark
                ? Colors.white.withAlpha(160)
                : cs.primary.withAlpha(120),
          ),
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        ),
      );
    }

    final label = wapp.updateAvailable ? 'Update' : 'Install';
    void onPressed() {
      _sendCommand('install ${wapp.name}');
      _engine.handleEvent();
      _drainOutbox();
    }

    if (dark) {
      return FilledButton.icon(
        onPressed: onPressed,
        icon: Icon(
          wapp.updateAvailable ? Icons.upgrade : Icons.download_rounded,
          size: 16,
        ),
        label: Text(label),
        style: FilledButton.styleFrom(
          backgroundColor: Colors.white,
          foregroundColor: Colors.black87,
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
        ),
      );
    }
    return FilledButton.icon(
      onPressed: onPressed,
      icon: Icon(
        wapp.updateAvailable ? Icons.upgrade : Icons.download_rounded,
        size: 16,
      ),
      label: Text(label),
      style: FilledButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
    );
  }

  /// Resolve a wapp's `manifest.icon` sidecar SVG to its raw bytes
  /// for store-card rendering. Matches the priority the launcher
  /// grid uses for [WappManifest.svgIconPath]:
  ///
  ///   1. If the named wapp is the currently-running one, read its
  ///      package storage (works for the Install/Store wapp itself).
  ///   2. Otherwise, read from the active profile's installed-apps
  ///      folder. Catalog entries that haven't been installed yet
  ///      return null — the caller falls back to [wappIconFor].
  ///
  /// Returns null when no `.svg` path is declared or the sidecar
  /// doesn't exist in the storage. Using `readBytesSync` instead of
  /// a `fs.file(path).existsSync()` lookup means the web fetch-based
  /// [MemoryProfileStorage] resolves identically to the desktop
  /// [FilesystemProfileStorage].
  /// Reduce a .wapp leaf filename to its stable slug — the install directory
  /// name. "aprs-0.2.60.wapp" -> "aprs", "app-creator-0.3.4.wapp" ->
  /// "app-creator", "widget_demo-1.0.1.wapp" -> "widget_demo". The slug matches
  /// both the bundled wapp folders and what the catalog card echoes back, so it
  /// is the single key for install/update/installed state.
  static String _wappSlug(String fileOrId) {
    var s = fileOrId.split('/').last;
    if (s.toLowerCase().endsWith('.wapp')) s = s.substring(0, s.length - 5);
    final m = RegExp(
      r'^(.+)-(\d+\.\d+(?:\.\d+)?(?:[-.][0-9A-Za-z.]+)?)$',
    ).firstMatch(s);
    return m != null ? m.group(1)! : s;
  }

  /// Compare two dotted version strings numerically. Returns >0 when [a] is
  /// newer than [b], 0 when equal, <0 when older. Non-numeric suffixes
  /// (e.g. "-beta.4") are reduced to their leading integer per segment.
  static int _versionCmp(String a, String b) {
    List<int> parts(String v) => v.split(RegExp(r'[.\-+]')).map((s) {
      final m = RegExp(r'^\d+').firstMatch(s);
      return m != null ? int.parse(m.group(0)!) : 0;
    }).toList();
    final pa = parts(a), pb = parts(b);
    for (var i = 0; i < pa.length || i < pb.length; i++) {
      final x = i < pa.length ? pa[i] : 0;
      final y = i < pb.length ? pb[i] : 0;
      if (x != y) return x.compareTo(y);
    }
    return 0;
  }

  /// Re-read the version of every installed wapp (keyed by its folder slug) so
  /// the store can show Install / Update / Installed and an update counter.
  Future<void> _refreshInstalledVersions() async {
    final next = <String, String>{};
    try {
      if (await _installed.directoryExists('')) {
        for (final e in await _installed.listDirectory('')) {
          if (!e.isDirectory) continue;
          try {
            final m = await wappPackageStorage(
              _installed.getAbsolutePath(e.path),
            ).readJson('manifest.json');
            final ver = (m?['version'] ?? '').toString();
            if (ver.isNotEmpty) next[e.name] = ver;
          } catch (_) {}
        }
      }
    } catch (_) {}
    _installedVersions
      ..clear()
      ..addAll(next);
  }

  /// The install state of a catalog card by its slug: 'install' (not present),
  /// 'update' (installed, catalog is newer), or 'installed' (up to date).
  String _catalogState(String slug) {
    final inst = _installedVersions[slug];
    if (inst == null) return 'install';
    final cat = _catalogMeta[slug]?['version'] ?? '';
    if (cat.isEmpty) return 'installed';
    return _versionCmp(cat, inst) > 0 ? 'update' : 'installed';
  }

  /// Slugs that have a newer version available in the catalog.
  List<String> _catalogUpdateSlugs() => _catalogMeta.keys
      .where((slug) => _catalogState(slug) == 'update')
      .toList();

  /// Re-install every wapp that has a newer version in the catalog, in turn,
  /// straight from the signed Reticulum folder the catalog came from.
  Future<void> _updateAll() async {
    if (_updatingAll) return;
    final slugs = _catalogUpdateSlugs();
    if (slugs.isEmpty ||
        (_catalogSourceAddr.isEmpty && _catalogHttpSource.isEmpty)) {
      return;
    }
    setState(() => _updatingAll = true);
    try {
      for (final slug in slugs) {
        final meta = _catalogMeta[slug];
        final file = meta?['file'] ?? '';
        final version = meta?['version'] ?? '';
        if (file.isEmpty) continue;
        // An HTTP catalog entry carries its own URL and sha256; otherwise
        // _installWappFromRns fetches by content sha. Both install under the
        // slug and refresh _installedVersions on success.
        if (await _installFromHttpCatalog(slug)) continue;
        if (_catalogSourceAddr.isEmpty) continue;
        await _installWappFromRns(_catalogSourceAddr, file, slug, version);
      }
    } finally {
      await _refreshInstalledVersions();
      if (mounted) setState(() => _updatingAll = false);
    }
  }

  Uint8List? _storeSvgBytesFor(String name) {
    // 0. A catalog icon shipped inline in the folder's index.json (so a wapp
    //    that isn't installed yet still shows its authored icon in the store).
    final catalog = _catalogIcons[name];
    if (catalog != null && catalog.isNotEmpty) return catalog;
    // Try multiple sources for the wapp's manifest + icon:
    // 1. Current running wapp (if name matches)
    // 2. Installed copy under the profile
    // 3. Built-in archive
    final candidates = <ProfileStorage>[
      if (name == _wappName) _pkg,
      if (_installed.existsSync('$name/manifest.json'))
        ScopedProfileStorage(_installed, name),
      wappPackageStorage('${platform.currentDirectory()}/../apps/$name'),
    ];

    for (final pkg in candidates) {
      final manifestBytes = pkg.readBytesSync('manifest.json');
      if (manifestBytes == null) continue;
      try {
        final manifest =
            jsonDecode(utf8.decode(manifestBytes)) as Map<String, dynamic>;
        final icon = manifest['icon'] as String?;
        if (icon == null || icon.isEmpty) continue;
        if (!icon.toLowerCase().endsWith('.svg')) continue;
        if (!icon.contains('/') && !icon.contains('\\')) continue;
        final svgBytes = pkg.readBytesSync(icon);
        if (svgBytes != null && svgBytes.isNotEmpty) return svgBytes;
      } catch (_) {}
    }
    return null;
  }

  /// Build the icon widget that goes inside a store card's coloured
  /// tile. Prefers the wapp's own SVG (matches the launcher grid),
  /// falls back to the shared Material heuristic. [size] matches the
  /// enclosing tile so a white-on-colour Material icon fills cleanly.
  /// SVGs pass through a srcIn white colour filter so wapps whose
  /// icons are authored in dark strokes still read cleanly on the
  /// coloured tile.
  Widget _storeIconWidget(
    String name, {
    required double size,
    Color color = Colors.white,
  }) {
    final svgBytes = _storeSvgBytesFor(name);
    if (svgBytes != null) {
      return Padding(
        padding: EdgeInsets.all(size * 0.12),
        child: SvgPicture.memory(
          svgBytes,
          fit: BoxFit.contain,
          theme: SvgTheme(currentColor: color),
          placeholderBuilder: (_) =>
              Icon(wappIconFor(name), size: size, color: color),
        ),
      );
    }
    return Icon(wappIconFor(name), size: size, color: color);
  }

  /// Small pill-shaped chip used on store cards to show origin and
  /// publisher metadata. Tooltipable so the user can hover-reveal a
  /// truncated npub. Keeps the visual weight light so it doesn't
  /// compete with the primary action button.
  Widget _storeMetaChip({
    required IconData icon,
    required String label,
    required ColorScheme cs,
    String? tooltip,
  }) {
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cs.outlineVariant.withAlpha(110)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: cs.onSurfaceVariant),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              color: cs.onSurfaceVariant,
              fontFamily: 'monospace',
            ),
          ),
        ],
      ),
    );
    return tooltip == null ? chip : Tooltip(message: tooltip, child: chip);
  }

  /// Format a publisher identity for display on a store card. Given
  /// a bech32 npub (or any string), produces `X1ABCD (npub1abcd…wxyz)`
  /// — the X1-prefixed callsign derived from the key, followed by a
  /// shortened form of the key in parentheses. The full npub goes
  /// into the tooltip so the user can read or copy-paste it.
  /// Non-npub strings are shown as-is (truncated if long).
  String _formatPublisher(String raw) {
    if (raw.isEmpty) return '';
    String shortNpub;
    if (raw.length <= 16) {
      shortNpub = raw;
    } else {
      final head = raw.substring(0, 9);
      final tail = raw.substring(raw.length - 4);
      shortNpub = '$head…$tail';
    }
    if (!raw.toLowerCase().startsWith('npub1') || raw.length < 10) {
      return shortNpub;
    }
    // Callsign: X1 + first 4 chars after 'npub1', uppercased.
    final callsign = 'X1${raw.substring(5, 9).toUpperCase()}';
    return '$callsign ($shortNpub)';
  }

  /// Deterministic card-tile colour based on the wapp name so every
  /// entry has a stable, recognisable swatch.
  Color _storeCardColor(String name) {
    const palette = <Color>[
      Color(0xFF6750A4),
      Color(0xFF3F6CFF),
      Color(0xFF0A8754),
      Color(0xFFCC4A1B),
      Color(0xFF1E6091),
      Color(0xFF7B3F98),
      Color(0xFFCF8D2E),
      Color(0xFF2E7D32),
    ];
    return palette[name.hashCode.abs() % palette.length];
  }

  // ── Terminal screen ────────────────────────────────────────────────

  Widget _buildTerminalScreen() {
    return Column(
      children: [
        Expanded(
          child: ListView.builder(
            controller: _scrollController,
            padding: const EdgeInsets.all(12),
            itemCount: _outputLines.length,
            itemBuilder: (context, i) {
              final line = _outputLines[i];
              return Text(
                line.text,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 13,
                  color: _outputColor(line.level),
                ),
              );
            },
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: Colors.grey.shade800)),
          ),
          child: Row(
            children: [
              const Text(
                '\$ ',
                style: TextStyle(
                  fontFamily: 'monospace',
                  color: Color(0xFF7EE787),
                  fontSize: 13,
                ),
              ),
              Expanded(
                child: TextField(
                  controller: _cmdController,
                  autofocus: true,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                  decoration: const InputDecoration(
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: EdgeInsets.zero,
                    // arch-ignore: no-raw-ui-string functionality tester, a developer surface kept in English with its HAL contract text
                    hintText: 'Type a command...',
                  ),
                  onSubmitted: (v) {
                    if (v.trim().isNotEmpty) _sendCommand(v.trim());
                    _cmdController.clear();
                  },
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Color _outputColor(String level) => switch (level) {
    'cmd' => const Color(0xFF7EE787),
    'err' || 'error' => const Color(0xFFF85149),
    'info' => const Color(0xFF58A6FF),
    'warn' || 'warning' => const Color(0xFFE3B341),
    _ => const Color(0xFFE6EDF3),
  };

  // ── Functionalities screen ─────────────────────────────────────────

  /// State for the "Try it" results, keyed by endpoint name.
  final Map<String, String> _tryResults = {};

  /// Input controllers for endpoint params, keyed by "endpoint.param".
  final Map<String, TextEditingController> _tryInputs = {};

  Widget _buildFunctionalitiesScreen() {
    final cs = Theme.of(context).colorScheme;
    final registry = FunctionalityRegistry.instance;
    final allIds = registry.allFunctionalityIds.toList()..sort();

    if (allIds.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            'No functionalities registered.\n\n'
            'Wapps declare functionalities in their manifest under '
            '"provides.functionalities". Install a wapp that provides '
            'one (e.g. Functionality Demo) to see it listed here.',
            textAlign: TextAlign.center,
            style: TextStyle(color: cs.onSurfaceVariant, height: 1.4),
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      itemCount: allIds.length,
      itemBuilder: (context, index) {
        final funcId = allIds[index];
        final providers = registry.providersFor(funcId);
        return _buildFunctionalityCard(funcId, providers, cs);
      },
    );
  }

  Widget _buildFunctionalityCard(
    String funcId,
    List<WappManifest> providers,
    ColorScheme cs,
  ) {
    final def = FunctionalityRegistry.instance.defFor(funcId);
    final isCore = funcId.startsWith('hal.');
    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 14),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: cs.outlineVariant.withAlpha(60)),
      ),
      color: cs.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Header bar ──
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
            decoration: BoxDecoration(
              color: isCore
                  ? cs.primaryContainer.withAlpha(50)
                  : cs.tertiaryContainer.withAlpha(50),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(12),
              ),
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: isCore ? cs.primary : cs.tertiary,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    isCore ? 'CORE' : 'WAPP',
                    style: const TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    funcId,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      fontFamily: 'monospace',
                      color: cs.onSurface,
                    ),
                  ),
                ),
              ],
            ),
          ),
          // ── Description ──
          if (def != null && def.description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(
                def.description,
                style: TextStyle(
                  fontSize: 13,
                  color: cs.onSurface,
                  height: 1.3,
                ),
              ),
            ),
          // ── Providers ──
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: Text(
              'Providers',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: cs.onSurfaceVariant,
                letterSpacing: 0.3,
              ),
            ),
          ),
          for (final provider in providers)
            _buildProviderRow(funcId, provider, providers, cs),
          // ── Endpoints ──
          if (def != null && def.endpoints.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
              child: Text(
                'Endpoints',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurfaceVariant,
                  letterSpacing: 0.3,
                ),
              ),
            ),
            for (final ep in def.endpoints) _buildEndpointRow(ep, cs),
            // Per-functionality JSON spec button
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
              child: OutlinedButton.icon(
                onPressed: () => _showFunctionalitySpec(funcId, def, providers),
                icon: const Icon(Icons.data_object, size: 14),
                // arch-ignore: no-raw-ui-string functionality tester, a developer surface kept in English with its HAL contract text
                label: const Text('View JSON spec'),
                style: OutlinedButton.styleFrom(
                  textStyle: const TextStyle(fontSize: 11),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
              ),
            ),
          ],
          const SizedBox(height: 10),
        ],
      ),
    );
  }

  Widget _buildEndpointRow(EndpointDef ep, ColorScheme cs) {
    final result = _tryResults[ep.name];
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withAlpha(80),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: cs.outlineVariant.withAlpha(50)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Method signature line
          Row(
            children: [
              Expanded(
                child: RichText(
                  text: TextSpan(
                    style: TextStyle(
                      fontSize: 13,
                      fontFamily: 'monospace',
                      color: cs.onSurface,
                    ),
                    children: [
                      TextSpan(
                        text: ep.name,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      TextSpan(
                        text: '(',
                        style: TextStyle(color: cs.onSurfaceVariant),
                      ),
                      if (ep.params.isNotEmpty)
                        TextSpan(
                          text: ep.params
                              .map((p) => '${p.type} ${p.name}')
                              .join(', '),
                          style: TextStyle(color: cs.primary, fontSize: 12),
                        ),
                      TextSpan(
                        text: ')',
                        style: TextStyle(color: cs.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: cs.tertiaryContainer.withAlpha(120),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  '→ ${ep.returns.type}',
                  style: TextStyle(
                    fontSize: 10,
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w600,
                    color: cs.onTertiaryContainer,
                  ),
                ),
              ),
            ],
          ),
          // Description
          if (ep.description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                ep.description,
                style: TextStyle(
                  fontSize: 11,
                  color: cs.onSurfaceVariant,
                  height: 1.3,
                ),
              ),
            ),
          // Parameters — input fields for each
          if (ep.params.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final p in ep.params)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          SizedBox(
                            width: 90,
                            child: RichText(
                              text: TextSpan(
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontFamily: 'monospace',
                                ),
                                children: [
                                  TextSpan(
                                    text: p.name,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      color: cs.onSurface,
                                    ),
                                  ),
                                  TextSpan(
                                    text: ' ${p.type}',
                                    style: TextStyle(color: cs.primary),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: SizedBox(
                              height: 32,
                              child: TextField(
                                controller: _tryInputs.putIfAbsent(
                                  '${ep.name}.${p.name}',
                                  () => TextEditingController(),
                                ),
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontFamily: 'monospace',
                                ),
                                decoration: InputDecoration(
                                  hintText: p.description.isNotEmpty
                                      ? p.description
                                      : p.type,
                                  hintStyle: TextStyle(
                                    fontSize: 11,
                                    color: cs.onSurfaceVariant.withAlpha(120),
                                  ),
                                  isDense: true,
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 6,
                                  ),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                ),
                                keyboardType:
                                    p.type == 'int' ||
                                        p.type == 'uint32' ||
                                        p.type == 'uint64'
                                    ? TextInputType.number
                                    : TextInputType.text,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          // Returns
          if (ep.returns.description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: RichText(
                text: TextSpan(
                  style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                  children: [
                    const TextSpan(
                      text: 'Returns: ',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    TextSpan(text: ep.returns.description),
                  ],
                ),
              ),
            ),
          // Try it button + result
          const SizedBox(height: 8),
          SizedBox(
            height: 32,
            child: FilledButton.icon(
              onPressed: () => _tryEndpoint(ep),
              icon: const Icon(Icons.play_arrow, size: 16),
              label: const Text('Run'),
              style: FilledButton.styleFrom(
                textStyle: const TextStyle(fontSize: 12),
                padding: const EdgeInsets.symmetric(horizontal: 14),
              ),
            ),
          ),
          if (result != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerLowest,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: cs.outlineVariant.withAlpha(80)),
                ),
                child: SelectableText(
                  result,
                  style: TextStyle(
                    fontSize: 12,
                    fontFamily: 'monospace',
                    color: cs.onSurface,
                    height: 1.4,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  void _showFunctionalitySpec(
    String funcId,
    FunctionalityDef def,
    List<WappManifest> providers,
  ) {
    final spec = <String, dynamic>{
      'functionality': funcId,
      'description': def.description,
      'providers': [
        for (final p in providers)
          {'id': p.id, 'name': p.title.isNotEmpty ? p.title : p.name},
      ],
      'endpoints': [
        for (final ep in def.endpoints)
          <String, dynamic>{
            'name': ep.name,
            'description': ep.description,
            'params': [
              for (final p in ep.params)
                <String, dynamic>{
                  'name': p.name,
                  'type': p.type,
                  if (p.description.isNotEmpty) 'description': p.description,
                },
            ],
            'returns': <String, dynamic>{
              'type': ep.returns.type,
              if (ep.returns.description.isNotEmpty)
                'description': ep.returns.description,
              if (ep.returns.fields.isNotEmpty) 'fields': ep.returns.fields,
            },
          },
      ],
    };
    final jsonText = const JsonEncoder.withIndent('  ').convert(spec);

    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _ApiJsonExportPage(title: funcId, json: jsonText),
      ),
    );
  }

  void _tryEndpoint(EndpointDef ep) {
    // Collect input values from controllers.
    final args = <String, String>{};
    for (final p in ep.params) {
      final ctrl = _tryInputs['${ep.name}.${p.name}'];
      args[p.name] = ctrl?.text ?? '';
    }
    String result;
    try {
      result = _executeHalTest(ep.name, args);
    } catch (e) {
      result = 'Error: $e';
    }
    setState(() => _tryResults[ep.name] = result);
  }

  String _executeHalTest(String name, Map<String, String> args) {
    final now = DateTime.now();
    switch (name) {
      // ── Time ──
      case 'hal_time_ms':
        return '${now.millisecondsSinceEpoch} ms';
      case 'hal_time_epoch':
        return '${now.millisecondsSinceEpoch ~/ 1000} s\n${now.toIso8601String()}';

      // ── Platform / Heap ──
      case 'hal_platform':
        return platform.currentDirectory().isNotEmpty ? 'linux-desktop' : 'web';
      case 'hal_heap_free':
        return 'N/A on desktop (no heap limit)';

      // ── Log ──
      case 'hal_log':
        final level = int.tryParse(args['level'] ?? '') ?? 1;
        final msg = args['msg'] ?? '(empty)';
        final labels = ['DEBUG', 'INFO', 'WARN', 'ERROR'];
        final label = level >= 0 && level < 4 ? labels[level] : 'L$level';
        return '[$label] $msg\nLogged at ${now.toIso8601String()}';

      // ── Yield ──
      case 'hal_yield':
        return 'OK — no-op on desktop';

      // ── Sensors ──
      case 'hal_sensor_temperature':
        return 'INT32_MIN\nNo sensor hardware on this platform.\nOn ESP32: returns centidegrees C (e.g. 2500 = 25.00°C)';
      case 'hal_sensor_humidity':
        return 'INT32_MIN\nNo sensor hardware on this platform.\nOn ESP32: returns centipercent (e.g. 6500 = 65.00%)';
      case 'hal_sensor_battery':
        return 'INT32_MIN\nNo sensor hardware on this platform.\nOn ESP32: returns millivolts (e.g. 3700 = 3.7V)';
      case 'hal_sensor_gps_lat':
        return 'INT32_MIN\nNo GPS on this platform.\nOn device: returns latitude × 1e7';
      case 'hal_sensor_gps_lon':
        return 'INT32_MIN\nNo GPS on this platform.\nOn device: returns longitude × 1e7';

      // ── Display ──
      case 'hal_display_width':
        return '${MediaQuery.of(context).size.width.toInt()} px';
      case 'hal_display_height':
        return '${MediaQuery.of(context).size.height.toInt()} px';
      case 'hal_display_clear':
        return 'OK — display cleared (no-op on desktop)';
      case 'hal_display_text':
        final x = args['x'] ?? '0';
        final y = args['y'] ?? '0';
        final color = args['color'] ?? '1';
        final text = args['text'] ?? '';
        return 'Drew "$text" at ($x, $y) color=$color\n(No-op on desktop — renders on ESP32/embedded display)';
      case 'hal_display_pixel':
        return 'Drew pixel at (${args['x'] ?? 0}, ${args['y'] ?? 0}) color=${args['color'] ?? 0}\n(No-op on desktop)';
      case 'hal_display_rect':
        return 'Drew rect at (${args['x']}, ${args['y']}) ${args['w']}×${args['h']} color=${args['color']}\n(No-op on desktop)';
      case 'hal_display_flush':
        return 'OK — buffer flushed (no-op on desktop)';

      // ── GPIO ──
      case 'hal_gpio_mode':
        final modes = {0: 'INPUT', 1: 'OUTPUT', 2: 'INPUT_PULLUP'};
        final mode = int.tryParse(args['mode'] ?? '') ?? 0;
        return 'Pin ${args['pin'] ?? '?'} set to ${modes[mode] ?? 'UNKNOWN'}\n(No-op on desktop — ESP32 only)';
      case 'hal_gpio_read':
        return '0\nPin ${args['pin'] ?? '?'} (stub on desktop — always 0)';
      case 'hal_gpio_write':
        return 'OK — pin ${args['pin'] ?? '?'} = ${args['value'] ?? '?'}\n(No-op on desktop)';

      // ── LoRa ──
      case 'hal_lora_available_hw':
        return '0\nNo LoRa hardware detected on this platform.';
      case 'hal_lora_send':
        final data = args['data'] ?? '';
        return data.isEmpty
            ? 'Error: no data provided'
            : '-1\nNo LoRa hardware. Would send ${data.length} bytes.';
      case 'hal_lora_available':
        return '0\nNo LoRa hardware — no data available.';
      case 'hal_lora_recv':
        return '0 bytes\nNo LoRa hardware.';

      // ── BLE ──
      case 'hal_ble_scan_start':
        return '-1\nBLE not available on desktop.';
      case 'hal_ble_scan_stop':
        return 'OK (no-op on desktop)';
      case 'hal_ble_scan_read':
        return '[]\nNo BLE scan results.';
      case 'hal_ble_advertise':
        return '-1\nBLE not available on desktop.';
      case 'hal_ble_advertise_stop':
        return 'OK (no-op on desktop)';

      // ── Messaging ──
      case 'hal_msg_send':
        final json = args['json'] ?? '';
        return json.isEmpty
            ? 'Error: empty message'
            : 'Sent ${json.length} bytes to host';
      case 'hal_msg_available':
        return '0\nNo pending messages.';
      case 'hal_msg_recv':
        return '(empty)\nNo pending messages to receive.';

      // ── KV ──
      case 'hal_kv_get':
        final key = args['key'] ?? '';
        return key.isEmpty
            ? 'Error: key is empty'
            : 'Requires wapp context.\nWould look up key "$key" in the module\'s scoped store.';
      case 'hal_kv_set':
        final key = args['key'] ?? '';
        final value = args['value'] ?? '';
        return key.isEmpty
            ? 'Error: key is empty'
            : 'Requires wapp context.\nWould set "$key" = "$value" (${value.length} bytes).';
      case 'hal_kv_delete':
        return 'Requires wapp context.\nWould delete key "${args['key'] ?? ''}"';
      case 'hal_kv_list':
        return 'Requires wapp context.\nWould list keys matching prefix "${args['prefix'] ?? ''}"';
      case 'hal_kv_exists':
        return 'Requires wapp context.\nWould check if key "${args['key'] ?? ''}" exists.';
      case 'hal_kv_size':
        return 'Requires wapp context.\nWould return size of key "${args['key'] ?? ''}".';

      // ── i18n ──
      case 'hal_i18n_get':
        final key = args['key'] ?? '';
        if (key.isEmpty) return 'Error: key is empty';
        final resolved = _i18n.resolve('@$key');
        return resolved.startsWith('@')
            ? 'Not found: "$key"\nNo translation in current locale.'
            : 'Resolved: "$resolved"';

      // ── File ──
      case 'hal_file_open':
        return 'Requires wapp context.\nWould open "${args['path'] ?? ''}" mode=${args['mode'] ?? 0}';
      case 'hal_file_read':
        return 'Requires wapp context + open handle.';
      case 'hal_file_write':
        return 'Requires wapp context + open handle.';
      case 'hal_file_close':
        return 'Requires wapp context + open handle.';

      // ── HTTP ──
      case 'hal_http_request':
        final methods = {0: 'GET', 1: 'POST', 2: 'PUT', 3: 'DELETE'};
        final method = int.tryParse(args['method'] ?? '') ?? 0;
        final url = args['url'] ?? '';
        return url.isEmpty
            ? 'Error: URL is empty'
            : 'Would send ${methods[method] ?? 'GET'} $url\n(Async — poll with hal_http_poll)';
      case 'hal_http_poll':
        return 'Requires active request_id from hal_http_request.';
      case 'hal_http_read_response':
        return 'Requires completed request_id.';
      case 'hal_http_status':
        return 'Requires active request_id.';
      case 'hal_http_free':
        return 'Requires active request_id.';

      // ── Events ──
      case 'hal_event_subscribe':
        return 'Requires wapp context.\nWould subscribe to topic "${args['topic'] ?? ''}"';
      case 'hal_event_unsubscribe':
        return 'Requires wapp context.\nWould unsubscribe from "${args['topic'] ?? ''}"';
      case 'hal_event_publish':
        return 'Requires wapp context.\nWould publish to "${args['topic'] ?? ''}" (${(args['data'] ?? '').length} bytes)';
      case 'hal_event_available':
        return '0\nNo pending events.';
      case 'hal_event_recv':
        return '(empty)\nNo pending events.';

      // ── Lib ──
      case 'hal_lib_call':
        return 'Requires wapp context.\nWould call ${args['fn_name'] ?? '?'} on lib ${args['lib_id'] ?? '?'}\nArgs: ${args['args'] ?? '{}'}';

      default:
        return 'No test handler for $name';
    }
  }

  Widget _buildProviderRow(
    String funcId,
    WappManifest provider,
    List<WappManifest> allProviders,
    ColorScheme cs,
  ) {
    final prefs = PreferencesService.instanceSync;
    final preferredId = prefs?.getPreferredProvider(funcId);
    final isDefault =
        allProviders.length == 1 ||
        provider.id == preferredId ||
        (preferredId == null && provider == allProviders.first);

    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: allProviders.length > 1
          ? () async {
              final p = await PreferencesService.instance();
              p.setPreferredProvider(funcId, provider.id);
              if (mounted) setState(() {});
            }
          : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        child: Row(
          children: [
            if (allProviders.length > 1)
              Icon(
                isDefault
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                size: 16,
                color: isDefault ? cs.primary : cs.onSurfaceVariant,
              )
            else
              Icon(Icons.check_circle_outline, size: 16, color: cs.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                provider.title.isNotEmpty ? provider.title : provider.name,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: isDefault ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
            Text(
              provider.id,
              style: TextStyle(
                fontSize: 10,
                fontFamily: 'monospace',
                color: cs.onSurfaceVariant,
              ),
            ),
            if (isDefault) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: cs.primaryContainer,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'DEFAULT',
                  style: TextStyle(
                    fontSize: 9,
                    color: cs.onPrimaryContainer,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.3,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ── Settings screen ────────────────────────────────────────────────

  Widget _buildSettingsScreen(GeoUiBlock screen) {
    final renderer = GeoUiScreenRenderer(
      screen: screen,
      bindings: _WappFieldBindings(
        _engine,
        _fieldValues,
        () {
          setState(() {});
          _editorEdited();
        },
        _secretFields,
      ),
      i18n: _i18n,
      resolveImage: _imageForPicture,
      loadAsset: _readWappArt,
      pickImage: _attachImageOnly,
      onAction: (action) {
        // A `$type:"image"` field's Choose button fires `<field>__pickimage`.
        // The host owns the native picker + the content-addressed archive, so it
        // handles the pick here: store the image, set the field to its token, and
        // forward the command so the wapp persists the new picture.
        if (action.endsWith('__pickimage')) {
          final base = action.substring(
            0,
            action.length - '__pickimage'.length,
          );
          _pickImageForField(base, action);
          return;
        }
        if (action == 'save') {
          _engine.sendMessage(
            jsonEncode({
              'type': 'action',
              'action': 'save',
              'fields': _fieldValues,
            }),
          );
          _engine.handleEvent();
          _drainOutbox();

          // Switch to first tab (Shop) to show results
          if (_tabController != null && _tabController!.index != 0) {
            _tabController!.animateTo(0);
          }
        } else {
          // Any other action name is forwarded to the wapp as a plain
          // command string. Lets debug/test wapps use standard GeoUI
          // action buttons without needing custom Flutter code.
          _sendCommand(action);
        }
      },
    );

    // App Creator: full custom settings screen with proper dependency
    // pickers instead of the generic GeoUI renderer. This chrome (signing
    // identity, identity fields, category, HAL, provides) only belongs on
    // the Settings screen — identified by its `identity` group. Other
    // settings-like App Creator screens (e.g. Tests) fall through here too,
    // so render their own GeoUI verbatim rather than the settings form.
    if (!_isAppCreator) return renderer;
    final isSettingsScreen = screen.children.any(
      (c) => c.keyword == 'group' && c.name == 'identity',
    );
    if (!isSettingsScreen) return renderer;
    return _buildAppCreatorSettings(renderer);
  }

  // Available HAL capability groups — derived from xprs_wasm_hal.h.
  // Each entry maps a manifest requires.hal tag to a human description.
  static const _halCapabilities = <String, String>{
    'log': 'Logging',
    'time': 'Time functions',
    'kv': 'Key-value storage',
    'i18n': 'Translations',
    'file': 'File I/O',
    'http': 'HTTP requests',
    'socket': 'Raw TCP sockets',
    'msg': 'Inter-wapp messaging',
    'event': 'Event pub/sub',
    'lib': 'Library calls',
    'lora': 'LoRa radio',
    'ble': 'Bluetooth LE',
    'sensor': 'Sensors',
    'display': 'Display/screen',
    'video': 'Codec-free A/V sink',
    'gpio': 'GPIO pins',
  };

  Future<void> _addProvidesFunctionality(List<String> provides) async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        // arch-ignore: no-raw-ui-string functionality tester, a developer surface kept in English with its HAL contract text
        title: const Text('Add functionality'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'e.g. weather_card'),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('common.cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: Text(tr('common.add')),
          ),
        ],
      ),
    );
    if (name != null && name.isNotEmpty && !provides.contains(name)) {
      setState(() {
        provides.add(name);
        _fieldValues['wapp_provides_functionalities'] = provides;
        _editorEdited();
      });
    }
  }

  Future<void> _importNsec() async {
    final controller = TextEditingController();
    final nsec = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('wapp_host.key.import.title')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(tr('wapp_host.key.import.body')),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              obscureText: true,
              decoration: const InputDecoration(
                hintText: 'nsec1…',
                border: OutlineInputBorder(),
              ),
              onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('common.cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: Text(tr('wapp_host.key.import.button')),
          ),
        ],
      ),
    );
    if (nsec == null || nsec.isEmpty) return;
    try {
      final profile = ProfileService.instance.buildFromNsec(nsec);
      await ProfileService.instance.saveAndActivate(profile);
      if (mounted) {
        await restartIntoNextProfile(Navigator.of(context), ask: true);
      }
      if (mounted) {
        setState(() {});
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(tr('wapp_host.key.imported', {'callsign': profile.wireCallsign})),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(tr('wapp_host.key.invalid', {'error': e})),
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    }
  }

  /// Split a comma-separated string into a trimmed, non-empty list.
  static List<String> _splitCsv(String csv) =>
      csv.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();

  // ── Map screen ─────────────────────────────────────────────────────

  // Live-drag radius (km) for the map's radius bar; null when not dragging.
  // (Map builders + widgets live in wapp_maps.dart.)
  double? _mapDragKm;
}

/// Full-screen page showing the complete API definition as copyable
/// JSON. Opened from the Functionalities screen's "Export API as JSON"
/// button.
class _ApiJsonExportPage extends StatelessWidget {
  final String title;
  final String json;
  const _ApiJsonExportPage({required this.title, required this.json});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        actions: [
          IconButton(
            icon: const Icon(Icons.copy),
            tooltip: tr('wapp_host.copy_clipboard'),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: json));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('API JSON copied to clipboard'),
                  duration: Duration(seconds: 2),
                ),
              );
            },
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: SelectableText(
          json,
          style: TextStyle(
            fontSize: 12,
            fontFamily: 'monospace',
            color: cs.onSurface,
            height: 1.4,
          ),
        ),
      ),
    );
  }
}

class _OutputLine {
  final String text;
  final String level;
  _OutputLine(this.text, this.level);
}

// ── Tasks screen helper widgets ──────────────────────────────────────

class _StatusPill extends StatelessWidget {
  final String label;
  final int count;
  final Color color;
  const _StatusPill({
    required this.label,
    required this.count,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withAlpha(40),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        '$count $label',
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _MiniPill extends StatelessWidget {
  final String label;
  final Color color;
  const _MiniPill({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withAlpha(35),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.3,
        ),
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  final String label;
  final String value;
  const _Stat({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return RichText(
      text: TextSpan(
        children: [
          TextSpan(
            text: '$label ',
            style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
          ),
          TextSpan(
            text: value,
            style: TextStyle(
              fontSize: 11,
              fontFamily: 'monospace',
              color: cs.onSurface,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _CatalogWapp {
  final String name;
  final String version;
  final String size;
  final bool installed;
  final bool updateAvailable;
  // Mutable metadata — attached by [_WappPageState._buildOutputScreen]
  // after the entry has been pushed, in order to keep the line-by-line
  // text-log parser simple (one walk, no lookahead).
  String description = '';
  String sourceHost = '';
  String publisherNpub = '';
  // NDF store enrichment — populated by _enrichCatalogWapp after parse.
  String storeTitle = '';
  String storeSummary = '';
  String storeBody = '';
  String changelog = '';
  List<String> screenshotPaths = const [];
  int likeCount = 0;
  int commentCount = 0;
  bool permitLikes = true;
  bool permitComments = true;

  _CatalogWapp({
    required this.name,
    required this.version,
    this.size = '',
    this.installed = false,
    this.updateAvailable = false,
  });
}

class _WappFieldBindings implements GeoUiBindings {
  final WappEngine _engine;
  final Map<String, dynamic> _values;
  final VoidCallback _onChange;
  final Set<String> _secrets;
  _WappFieldBindings(this._engine, this._values, this._onChange,
      [this._secrets = const {}]);

  @override
  dynamic getValue(String fieldName) => _values[fieldName];

  @override
  void setValue(String fieldName, dynamic value) {
    _values[fieldName] = value;
    // A secret is typed in and handed over with its action, never stored.
    if (_secrets.contains(fieldName)) {
      _onChange();
      return;
    }
    // Mirror scalar edits straight into the module's KV so the wapp
    // reads them via hal_kv_get — this is how settings forms (e.g. the
    // terminal's) actually take effect. Without it, edits live only in
    // a host-side map the module never sees.
    if (value is String) {
      _engine.kvSetSoon(fieldName, value);
    } else if (value is num || value is bool) {
      _engine.kvSet(fieldName, value.toString());
    }
    // Settings field that drives the host media auto-download threshold (MB).
    if (fieldName == 'media_auto_mb') {
      final mb = int.tryParse('$value'.trim());
      if (mb != null) PreferencesService.instanceSync?.mediaAutoMaxMb = mb;
    }
    _onChange();
  }
}

// ── Forward-message picker ───────────────────────────────────────────────
// A search box over existing conversations (DMs + group rooms) plus a free
// callsign/#group field, used to forward a message somewhere else.
class _ForwardPanel extends StatefulWidget {
  final List<ConversationItem> contacts;
  final void Function(String target) onPick;
  const _ForwardPanel({required this.contacts, required this.onPick});

  @override
  State<_ForwardPanel> createState() => _ForwardPanelState();
}

class _ForwardPanelState extends State<_ForwardPanel> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final q = _search.text.trim().toUpperCase();
    final matches = [
      for (final c in widget.contacts)
        if (q.isEmpty ||
            c.id.toUpperCase().contains(q) ||
            c.title.toUpperCase().contains(q))
          c,
    ];
    // Offer the typed text itself as a fresh target (callsign or #group) when it
    // isn't already an exact existing conversation.
    final typed = _search.text.trim();
    final exact = widget.contacts.any((c) => c.id.toUpperCase() == q);
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SafeArea(
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.6,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                child: Row(
                  children: [
                    const Icon(Icons.forward, size: 20),
                    const SizedBox(width: 8),
                    Text(
                      tr('wapp_host.forward.title'),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: TextField(
                  controller: _search,
                  autofocus: true,
                  textCapitalization: TextCapitalization.characters,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: tr('wapp_host.forward.hint'),
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (v) {
                    if (v.trim().isNotEmpty) widget.onPick(v.trim());
                  },
                ),
              ),
              const SizedBox(height: 4),
              Expanded(
                child: ListView(
                  children: [
                    if (typed.isNotEmpty && !exact)
                      ListTile(
                        leading: CircleAvatar(
                          backgroundColor: cs.primaryContainer,
                          child: const Icon(Icons.send, size: 18),
                        ),
                        title: Text(tr('wapp_host.forward.send_to', {'typed': typed})),
                        subtitle: Text(tr('wapp_host.forward.new')),
                        onTap: () => widget.onPick(typed),
                      ),
                    for (final c in matches)
                      ListTile(
                        leading: CircleAvatar(
                          backgroundColor: cs.secondaryContainer,
                          child: Icon(
                            c.id.startsWith('#') ? Icons.groups : Icons.person,
                            size: 18,
                          ),
                        ),
                        title: Text(c.title.isEmpty ? c.id : c.title),
                        subtitle: c.title.isEmpty || c.title == c.id
                            ? null
                            : Text(c.id),
                        onTap: () => widget.onPick(c.id),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Slippy tile map widget ───────────────────────────────────────────

/// Full-screen camera QR scanner. Pops with the first decoded string (empty on
/// cancel). Android-only path (see _handleQrScan).
/// A one-line "waiting to deliver" banner for an open LXMF thread. Rebuilds
/// itself off RnsService's LXMF listener, so it disappears the moment a retry
/// gets through.
