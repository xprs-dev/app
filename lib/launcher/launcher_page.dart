part of 'launcher.dart';

// ── Launcher ──────────────────────────────────────────────────────────

/// Outcome of the unmet-dependency dialog shown before launching a wapp.
enum _DepAction { cancel, openAnyway }

class LauncherPage extends StatefulWidget {
  const LauncherPage({super.key});

  @override
  State<LauncherPage> createState() => _LauncherPageState();
}

class _LauncherPageState extends State<LauncherPage> with RouteAware {
  List<WappManifest>? _wapps;
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  @override
  void initState() {
    super.initState();
    // The last scan's list is drawn at once; the scan below replaces it. A
    // scan at start waits its turn behind everything else starting (6 s on
    // TANK2 behind a spinner, 2026-12-13, performance.md 8.41).
    _wapps = _fromSnapshot();
    _scanArchive();
    // Re-scan whenever the user switches profiles so the grid
    // reflects the new profile's apps/ folder. storage_paths.dart
    // already routes through the active profile, so just triggering
    // a rescan is enough.
    ProfileService.instance.activeProfileNotifier.addListener(
      _onProfileChanged,
    );
    // A wapp installed while another page is on top (the Install wapp's
    // "Install a file...", the editor's own install) is known at once: its
    // tile, and what it provides to the functionality registry, which the
    // editor asks for "wapp.build" and "wapp.edit".
    // WappInstalledEvent, not WappLoadedEvent: that one fires on every page
    // open, and a rescan of every installed wapp per open is waste.
    _installedSub = EventBus().on<WappInstalledEvent>((_) => _scanArchive());
  }

  EventSubscription<WappInstalledEvent>? _installedSub;

  // The launcher stays MOUNTED under every pushed wapp page, so "am I built?"
  // says nothing about whether anyone can see me. RouteAware is what actually
  // knows, and the hero's timers hang off it.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) {
      launcherRouteObserver.subscribe(this, route);
    }
  }

  @override
  void didPush() => LauncherVisibility.instance.setRouteOnTop(true);

  /// A wapp page (or settings, or a profile) was pushed over us.
  @override
  void didPushNext() => LauncherVisibility.instance.setRouteOnTop(false);

  /// It was popped — we are back on top.
  @override
  void didPopNext() => LauncherVisibility.instance.setRouteOnTop(true);

  @override
  void dispose() {
    // RouteAware subscriptions leak across hot reload if this is skipped.
    launcherRouteObserver.unsubscribe(this);
    _installedSub?.cancel();
    LauncherVisibility.instance.setRouteOnTop(false);
    ProfileService.instance.activeProfileNotifier.removeListener(
      _onProfileChanged,
    );
    super.dispose();
  }

  void _onProfileChanged() {
    setState(() => _wapps = _fromSnapshot());
    _scanArchive();
  }

  /// The wapps the last scan listed for the active profile, with their
  /// icons, or null when there is none (the spinner until the scan ends).
  List<WappManifest>? _fromSnapshot() {
    final profile = ProfileService.instance.activeProfile?.id;
    final raw = profile == null
        ? null
        : PreferencesService.instanceSync?.launcherSnapshot(profile);
    if (raw == null) return null;
    try {
      final rows = jsonDecode(raw) as List;
      return [
        for (final r in rows.cast<Map<String, dynamic>>())
          () {
            final svg = r['svg'] as String?;
            final m = WappManifest.fromJson(
                Map<String, dynamic>.from(r['j'] as Map), r['d'] as String,
                publisherNpub: r['p'] as String? ?? '');
            final path = m.svgIconPath;
            if (svg != null && path != null && path.isNotEmpty) {
              _svgIconCache[path] = base64Decode(svg);
            }
            return m;
          }(),
      ];
    } catch (_) {
      return null;
    }
  }

  /// Keeps what this scan listed for [_fromSnapshot] at the next start.
  void _keepSnapshot(List<WappManifest> wapps, Map<String, (Map<String, dynamic>, String)> raw) {
    final profile = ProfileService.instance.activeProfile?.id;
    final prefs = PreferencesService.instanceSync;
    if (profile == null || prefs == null) return;
    prefs.setLauncherSnapshot(
        profile,
        jsonEncode([
          for (final m in wapps)
            if (raw[m.dirPath] case (final j, final p))
              {
                'j': j,
                'd': m.dirPath,
                'p': p,
                if (m.svgIconPath case final s? when s.isNotEmpty)
                  if (_svgIconCache[s] case final b?) 'svg': base64Encode(b),
              },
        ]));
  }

  // The battery-optimization exemption used to be requested from HERE, the
  // moment the launcher first rendered — which is the moment right after the
  // user picked a callsign. That is precisely the "why is it asking me for
  // something else now?" prompt we set out to kill. It is now offered on the
  // permissions intro alongside everything else (an optional item there, so it
  // cannot trap anyone), and the launcher asks for nothing.

  Future<void> _scanArchive() async {
    // Wrap the scan in the task monitor so its startup time and any
    // failures are visible in the same place as every other startup
    // step. This is the canonical "template process method" pattern —
    // every startup task should go through runMonitoredStartup.
    await runMonitoredStartup(
      'launcher.scan',
      'Scan installed wapps',
      _scanArchiveBody,
      description:
          'Reads the in-repo install wapp + every installed-apps '
          'subdirectory and parses their manifest.json',
    );
    if (_wapps != null) {
      EventBus().fire(AppStartedEvent());
    }
  }

  Future<void> _scanArchiveBody() async {
    // The grid shows ONLY wapps installed in the active profile. The
    // default set is installed once at boot by [ensureProfileSeeded];
    // the shared ../apps library is the catalog, never shown directly.
    final wapps = <WappManifest>[];
    final hidden = <WappManifest>[];
    final seen = <String>{};
    final raw = <String, (Map<String, dynamic>, String)>{};

    final installed = installedAppsStorage();
    // The wapp editor lives at its own location (editor_install.dart); an old
    // profile may also hold a copy among its wapps, from before it moved.
    // Its id is how that copy is known, whatever the folder is called.
    try {
      _editorId = (await editorWappStorage().readJson('manifest.json'))?['id']
          as String?;
    } catch (_) {}
    if (await installed.directoryExists('')) {
      final entries = await installed.listDirectory('');
      for (final entry in entries) {
        if (!entry.isDirectory) continue;
        final pkg = wappPackageStorage(installed.getAbsolutePath(entry.path));
        await _scanManifest(pkg, wapps, hidden, seen, raw);
      }
    }

    // Rebuild the widget registry from the fresh scan. Wapps that
    // got uninstalled since last scan stop appearing as providers;
    // newly installed ones immediately become available.
    FunctionalityRegistry.instance.clear();
    FunctionalityRegistry.instance.registerCore();
    for (final m in [...wapps, ...hidden.where((m) => m.fileHandlers.isNotEmpty)]) {
      FunctionalityRegistry.instance.register(m);
    }

    // Warm the SVG icon cache BEFORE the grid builds with these wapps. Each
    // read is a platform-channel round trip; hitting them all inside one
    // build frame was a one-shot ~700ms stall. One await per icon spreads
    // the reads across event-loop turns instead.
    for (final m in wapps) {
      final svg = m.svgIconPath;
      if (svg == null || svg.isEmpty) continue;
      await Future<void>.delayed(Duration.zero);
      // Read again, never kept from the snapshot: an updated wapp keeps its
      // icon's path, and the snapshot's bytes are the old version's.
      _svgIconCache.remove(svg);
      _svgIconBytes(svg);
    }

    // Anything installed since the user last looked (a wapp added by an app
    // update, or one they just installed) is marked fresh, which is what puts
    // it on the home screen instead of leaving it buried in the grid.
    await NewWappTracker.instance.reconcile([
      for (final m in wapps)
        if (m.kind == 'app') BackgroundWappManager.folderName(m.dirPath),
    ]);

    _keepSnapshot(wapps, raw);
    if (mounted) setState(() => _wapps = wapps);
  }

  /// The installed wapp editor's id, read at each scan.
  String? _editorId;

  Future<void> _scanManifest(
    ProfileStorage pkg,
    List<WappManifest> wapps,
    List<WappManifest> hidden,
    Set<String> seen,
    Map<String, (Map<String, dynamic>, String)> raw,
  ) async {
    final json = await pkg.readJson('manifest.json');
    if (json == null) return;
    try {
      // Backfill signature on the fly when missing — phase 1 of the
      // wapp-signing plan. If the active profile has no nsec yet the
      // sign step is a no-op and publisherNpub stays empty. Signing
      // writes a `signature.json` sidecar into the wapp's directory
      // so built-ins (writable in dev checkouts) and user installs
      // (writable under the profile data dir) both get covered.
      var publisher = await WappSigningService.instance.readPublisherNpub(pkg);
      if (publisher.isEmpty && ProfileService.instance.activeProfile != null) {
        final wappId = (json['id'] as String?) ?? '';
        final wappVersion = (json['version'] as String?) ?? '1.0.0';
        if (wappId.isNotEmpty) {
          final ok = await WappSigningService.instance.signPackage(
            pkg,
            wappId: wappId,
            wappVersion: wappVersion,
          );
          if (ok) {
            publisher = await WappSigningService.instance.readPublisherNpub(
              pkg,
            );
          }
        }
      }
      final manifest = WappManifest.fromJson(
        json,
        pkg.basePath,
        publisherNpub: publisher,
      );
      raw[manifest.dirPath] = (json, publisher);
      // 'library' wapps have no UI and never appear on the grid (the
      // body filters by app/system/addon), but they MUST be scanned so
      // they register as providers in the FunctionalityRegistry and
      // count as installed when the resolver checks requires.libraries.
      const validKinds = {'app', 'system', 'addon', 'library'};
      // The editor's old copy in wapps/ (from before it moved) is not a wapp.
      if (manifest.id == _editorId) return;
      if (validKinds.contains(manifest.kind) && seen.add(manifest.id)) {
        // `"launcher": false` keeps a wapp off the grid, not out of the host:
        // what it provides (the Player's file handlers, a functionality) is
        // still registered, or a song in a chat had "no media player".
        (manifest.onLauncher ? wapps : hidden).add(manifest);
      }
    } catch (_) {}
  }

  Future<void> _openWapp(
    WappManifest manifest, {
    String? initialView,
    Map<String, dynamic>? initialPost,
  }) async {
    // Install-driven dependency gate: if this wapp declares requires
    // that no installed wapp satisfies, prompt the user to install a
    // provider instead of letting it fail at runtime. The user can
    // still open it anyway (a missing optional dependency shouldn't
    // hard-block experimentation).
    final unmet = DependencyResolver.resolve(manifest, _wapps ?? const []);
    if (unmet.isNotEmpty) {
      final action = await _showDependencyDialog(manifest, unmet);
      if (action == null || action == _DepAction.cancel) return;
      // _DepAction.openAnyway falls through to the normal launch. The Wapp
      // Store is a tile again, but a provider is only installable from it
      // once it is in the catalog, so the dialog still offers no shortcut.
    }
    if (!mounted) return;
    // Opening clears the tile's unread badge; the wapp re-publishes its live
    // count (from its conversation stores) once it's running. Count a launch
    // only after dependency gating has actually allowed navigation.
    final wappId = BackgroundWappManager.folderName(manifest.dirPath);
    WappUnreadService.instance.clearAll(wappId);
    // Opening a newly arrived wapp is the whole acknowledgement: it stops
    // being badged and stops being pulled into the dock.
    await NewWappTracker.instance.markSeen(wappId);
    await LaunchCountStore.instance.increment(wappId);
    // Opening the feed (whichever wapp provides the `social` intent) IS
    // looking at it: the status bar's "N new posts" counts
    // what followed accounts posted since this moment, so it drops to nothing
    // once you have read them — which is what makes the number worth a glance.
    if (manifest.providedIntents.contains('social')) {
      PreferencesService.instanceSync?.socialLastSeenMs =
          DateTime.now().millisecondsSinceEpoch;
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => WappPage(
          wappDir: manifest.dirPath,
          title: manifest.title.isNotEmpty ? manifest.title : manifest.name,
          initialView: initialView,
          initialPost: initialPost,
        ),
      ),
    );
    _scanArchive(); // Rescan after returning (new installs)
  }

  Future<void> _openWappIntent(String intent) async {
    final normalized = intent.trim().toLowerCase();
    final manifest = _wappForIntent(normalized);
    if (manifest == null) return;
    await _openWapp(manifest, initialView: normalized);
  }

  /// Hero-card tap: open the item in the wapp it came from.
  ///
  /// Two ways in, because a hero item has two origins. A NOSTR post is a *host*
  /// item with no wapp behind it, so it routes by intent — whatever wapp
  /// declares `social` shows the thread. A wapp-published card (a blog entry,
  /// say) routes back to its publisher by id, falling back to its declared
  /// intent if the wapp has since been uninstalled and reinstalled elsewhere.
  Future<void> _openHeroItem(HeroItem item) async {
    if (item.id.isEmpty) return;
    if (item.sourceId == kHeroSourceArchiver) {
      await Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => const ArchiverPage()));
      return;
    }

    if (item.isNostr) {
      final manifest = _wappForIntent(item.intent ?? 'social');
      if (manifest == null) return;
      final pubkey = item.authorPubkey ?? '';
      // Hand the post we already hold to the wapp page, so the thread opens
      // instantly with the hero's content instead of waiting for the wapp to
      // re-download it. Same row shape the activity archive emits; 'from' is
      // the 12-char pubkey prefix the feed uses to key author profiles.
      await _openWapp(
        manifest,
        initialView: item.deepLink,
        initialPost: {
          't': item.createdAt.millisecondsSinceEpoch,
          'dir': 'in',
          'from': pubkey.length >= 12 ? pubkey.substring(0, 12) : pubkey,
          'text': (item.payload?['content'] ?? '').toString(),
          'kind': 'msg',
          'mid': (item.payload?['id'] ?? '').toString(),
          'parent': '',
          'time': '',
          'pop': 0,
        },
      );
      return;
    }

    final manifest = _wappForSource(item.sourceId) ??
        (item.intent == null ? null : _wappForIntent(item.intent!));
    if (manifest == null) {
      // Its publisher is gone; the card would open nothing. Drop it rather than
      // leave a dead tile on the hero.
      HeroInbox.instance.forget(item.sourceId);
      return;
    }
    await _openWapp(manifest, initialView: item.deepLink);
  }

  /// The description shown under a wapp's name on the home bars.
  ///
  /// Manifests routinely open with the wapp's own title ("Social — follow
  /// people…", "Mail — one inbox…"), which is written for a store listing,
  /// where the name is not already three centimetres above it. On the launcher
  /// the row shows the name AND this line, so the title is simply said twice and
  /// the useful half of a one-line description gets pushed off the end. Strip a
  /// leading self-reference; anything else is left exactly as the author wrote it.
  static String _describe(WappManifest wapp) {
    final text =
        wapp.description.isNotEmpty ? wapp.description : wapp.summary;
    final title = wapp.title.isNotEmpty ? wapp.title : wapp.name;
    if (title.isEmpty || !text.toLowerCase().startsWith(title.toLowerCase())) {
      return text;
    }
    // Only when a separator follows — a description that legitimately BEGINS
    // with the word ("Maps of the world") must not be beheaded.
    final rest = text.substring(title.length).trimLeft();
    final m = RegExp(r'^[—–\-:·|]\s*').firstMatch(rest);
    if (m == null) return text;
    final out = rest.substring(m.end).trimLeft();
    if (out.isEmpty) return text;
    // Re-capitalise: "follow people…" reads as a fragment mid-row.
    return out[0].toUpperCase() + out.substring(1);
  }

  /// The status bar's tap: open the wapp that can actually explain the numbers
  /// it is showing. A no-op if the user uninstalled it — the bar is still worth
  /// reading on its own.
  Future<void> _openStatusWapp() async {
    final manifest = _wappForSource(_kStatusBarWapp);
    if (manifest == null) return;
    await _openWapp(manifest);
  }

  /// The installed wapp whose folder name is [sourceId] — the same id the wapp
  /// message dispatchers key on when a wapp publishes a hero item.
  WappManifest? _wappForSource(String sourceId) {
    for (final w in _wapps ?? const <WappManifest>[]) {
      if (BackgroundWappManager.folderName(w.dirPath) == sourceId) return w;
    }
    return null;
  }

  WappManifest? _wappForIntent(String intent) {
    final wapps = _wapps;
    if (wapps == null) return null;
    final normalized = intent.trim().toLowerCase();
    for (final w in wapps) {
      if (w.kind == 'library') continue;
      if (w.providedIntents.contains(normalized)) return w;
    }
    return null;
  }

  /// Open the built-in editor focused on [wapp] (the per-tile "Edit" action).
  /// Pushes the App Creator package (installed at boot to its own location,
  /// outside the grid) with [WappPage.editWappDir] set so it auto-loads this
  /// wapp and skips the Projects picker.
  Future<void> _editWapp(WappManifest wapp) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => WappPage(
          wappDir: editorWappDirPath(),
          // arch-ignore: no-raw-ui-string the wapp's proper name, not a sentence
          title: 'App Creator',
          editWappDir: wapp.dirPath,
        ),
      ),
    );
    _scanArchive(); // Rescan after returning (edits may change metadata)
  }

  Future<_DepAction?> _showDependencyDialog(
    WappManifest manifest,
    UnmetDependencies unmet,
  ) {
    final cs = Theme.of(context).colorScheme;
    Widget section(String label, List<String> items) {
      if (items.isEmpty) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 8),
          Text(
            label,
            style: TextStyle(
              color: cs.primary,
              fontWeight: FontWeight.w600,
              fontSize: 13,
            ),
          ),
          for (final id in items)
            Padding(
              padding: const EdgeInsets.only(left: 8, top: 2),
              child: Text(
                '• $id',
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ),
        ],
      );
    }

    return showDialog<_DepAction>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('launcher.deps.title', {'wapp': manifest.title})),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(tr('launcher.deps.body')),
            section(tr('launcher.deps.functionalities'), unmet.functionalities),
            section(tr('launcher.deps.libraries'), unmet.libraries),
            section(tr('launcher.deps.runtime'), unmet.hal),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, _DepAction.cancel),
            child: Text(tr('common.cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, _DepAction.openAnyway),
            child: Text(tr('launcher.deps.open_anyway')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: _scaffoldKey,
      drawer: _AppDrawer(
        onSettings: () async {
          Navigator.of(context).pop();
          await Navigator.of(
            context,
          ).push(MaterialPageRoute(builder: (_) => const IwiSettingsPage()));
        },
      ),
      appBar: _HomeHeader(
        onMenu: () => _scaffoldKey.currentState?.openDrawer(),
        onNotifications: () {
          Navigator.of(
            context,
          ).push(MaterialPageRoute(builder: (_) => const NotificationsPage()));
        },
        mailWapp: _wappForIntent('mail'),
        chatWapp: _wappForIntent('chat'),
        onMail: () => _openWappIntent('mail'),
        onChat: () => _openWappIntent('chat'),
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_wapps == null) {
      return const Center(child: CircularProgressIndicator());
    }

    final entries = _launcherEntries();

    if (entries.isEmpty) {
      return Center(
        child: Text(tr('launcher.empty'),
            style: const TextStyle(color: Colors.grey)),
      );
    }

    return Stack(
      children: [
        SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 180),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _HeroCarousel(onOpenItem: _openHeroItem),
              // Owns the gap under the carousel: the same 20 dp with no
              // reading, the temperature line when there is one.
              const _ClimateGlance(),
              // Only while Bluetooth is refused (Android); otherwise nothing.
              const _PermissionBanner(),
              // Only while an update is downloaded and waiting to be installed.
              const _UpdateReadyBanner(),
              _ModuleBars(
                entries: entries,
                onStatusTap: _openStatusWapp,
              ),
            ],
          ),
        ),
        _AllAppsSheet(entries: entries),
      ],
    );
  }

  List<_LauncherEntry> _launcherEntries() {
    final wapps = _wapps ?? const <WappManifest>[];
    final apps = wapps.where((w) => w.kind == 'app').toList();
    final systemWapps = wapps.where((w) => w.kind == 'system').toList();
    final addonWapps = wapps.where((w) => w.kind == 'addon').toList();

    return <_LauncherEntry>[
      for (final wapp in apps)
        _LauncherEntry(
          name: wapp.title.isNotEmpty ? wapp.title : wapp.name,
          icon: wapp.iconData,
          textIcon: wapp.textIcon,
          svgIconPath: wapp.svgIconPath,
          color: wapp.color,
          modified: wapp.userModified,
          onTap: () => _openWapp(wapp),
          onEdit: () => _editWapp(wapp),
          wappId: BackgroundWappManager.folderName(wapp.dirPath),
          wappDir: wapp.dirPath,
          subtitle: _describe(wapp),
        ),
      if (systemWapps.isNotEmpty)
        _LauncherEntry(
          name: tr('launcher.folder.system'),
          icon: Icons.settings_applications,
          color: const Color(0xFF37474F),
          onTap: () => _openFolder(tr('launcher.folder.system'), systemWapps),
        ),
      if (addonWapps.isNotEmpty)
        _LauncherEntry(
          name: tr('launcher.folder.addons'),
          icon: Icons.extension,
          color: const Color(0xFF4E342E),
          onTap: () => _openFolder(tr('launcher.folder.addons'), addonWapps),
        ),
    ];
  }

  void _openFolder(String title, List<WappManifest> wapps) {
    Navigator.of(context)
        .push(
          MaterialPageRoute(
            builder: (_) => _FolderPage(
              title: title,
              wapps: wapps,
              onOpenWapp: _openWapp,
              onEditWapp: _editWapp,
            ),
          ),
        )
        .then((_) => _scanArchive());
  }
}

/// Wapp SVG icon bytes, read once per path. The tiles used to hit the disk on
/// EVERY build — a sheet drag rebuilds the whole grid each frame, and the
/// repeated synchronous reads were the launcher's biggest build-time stall
/// (frames >700ms in the perf log). Icons don't change while installed; an
/// install, update or edit goes through a rescan, which reads each again.
final Map<String, Uint8List?> _svgIconCache = {};

Uint8List? _svgIconBytes(String path) => _svgIconCache.putIfAbsent(path, () {
      final raw = platform.readArbitraryFileBytesSync(path);
      return raw == null ? null : Uint8List.fromList(raw);
    });

class _LauncherEntry {
  final String name;
  final IconData icon;
  final String? textIcon;
  final String? svgIconPath;
  final Color color;
  final VoidCallback onTap;

  /// True when this tile is a wapp the user customized via the App
  /// Creator — the tile shows a small "edited" badge.
  final bool modified;

  /// "Edit" action for the tile's context menu; null for folder tiles.
  final VoidCallback? onEdit;

  /// Wapp identity for the "run in background" context-menu toggle; null for
  /// folder tiles.
  final String? wappId;
  final String? wappDir;

  /// One-line explanation shown under the name on the home module bars. Empty
  /// for folder tiles and for wapps whose manifest carries no description.
  final String subtitle;

  const _LauncherEntry({
    required this.name,
    required this.icon,
    required this.color,
    required this.onTap,
    this.textIcon,
    this.svgIconPath,
    this.modified = false,
    this.onEdit,
    this.wappId,
    this.wappDir,
    this.subtitle = '',
  });
}

/// Sub-page for System / Addons folder tiles. Shows the same grid
/// layout as the main launcher, filtered to one category.
class _FolderPage extends StatelessWidget {
  final String title;
  final List<WappManifest> wapps;
  final void Function(WappManifest) onOpenWapp;
  final void Function(WappManifest) onEditWapp;

  const _FolderPage({
    required this.title,
    required this.wapps,
    required this.onOpenWapp,
    required this.onEditWapp,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: GridView.builder(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 120,
            mainAxisSpacing: 20,
            crossAxisSpacing: 20,
          ),
          itemCount: wapps.length,
          itemBuilder: (context, index) {
            final wapp = wapps[index];
            return _AppIcon(
              name: wapp.title.isNotEmpty ? wapp.title : wapp.name,
              icon: wapp.iconData,
              textIcon: wapp.textIcon,
              svgIconPath: wapp.svgIconPath,
              color: wapp.color,
              modified: wapp.userModified,
              onTap: () => onOpenWapp(wapp),
              onEdit: () => onEditWapp(wapp),
              wappId: BackgroundWappManager.folderName(wapp.dirPath),
              wappDir: wapp.dirPath,
            );
          },
        ),
      ),
    );
  }
}

/// Compact AppBar title showing the active profile's display name
/// with a popup menu to switch to any other profile or add a new one.
/// Listens directly to [ProfileService.instance.activeProfileNotifier]
/// so the label updates the instant `switchTo` fires.
class _ProfileSwitcher extends StatefulWidget {
  const _ProfileSwitcher();

  @override
  State<_ProfileSwitcher> createState() => _ProfileSwitcherState();
}

class _ProfileSwitcherState extends State<_ProfileSwitcher> {
  @override
  void initState() {
    super.initState();
    ProfileService.instance.activeProfileNotifier.addListener(_refresh);
    // revision fires on in-place edits (nickname/avatar/colour) too.
    ProfileService.instance.revision.addListener(_refresh);
  }

  @override
  void dispose() {
    ProfileService.instance.activeProfileNotifier.removeListener(_refresh);
    ProfileService.instance.revision.removeListener(_refresh);
    super.dispose();
  }

  Future<void> _editProfileFlow(IwiProfile p) async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => ProfileEditPage(profile: p)));
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _addProfileFlow() async {
    // Push the welcome page as a modal to generate / import another
    // profile. canCancel adds a back arrow and leaves the user inside the
    // current profile if they bail out.
    //
    // Capture the Navigator BEFORE the await: on completion the WelcomePage
    // calls saveAndActivate, which flips activeProfileNotifier and rebuilds
    // the launcher's home subtree under a NEW profile-id key — deactivating
    // THIS page's context. Popping via `Navigator.of(context)` inside the
    // onComplete callback would then look up a deactivated widget and throw
    // (the "something was null" error the user saw, even though the profile
    // had already been saved). The Navigator state itself survives the
    // rebuild, so hold a direct reference and pop through that.
    final navigator = Navigator.of(context);
    await navigator.push(
      MaterialPageRoute(
        builder: (_) => WelcomePage(
          canCancel: true,
          onComplete: () {
            if (navigator.canPop()) navigator.pop();
          },
        ),
        fullscreenDialog: true,
      ),
    );
    await restartIntoNextProfile(navigator);
  }

  @override
  Widget build(BuildContext context) {
    final service = ProfileService.instance;
    final active = service.activeProfile;
    // "Nickname (CALLSIGN)" when a nickname is set, otherwise just the
    // callsign — never "CALLSIGN (CALLSIGN)" (displayName falls back to the
    // callsign when there's no nickname).
    final label = active == null
        ? tr('launcher.profile.none')
        : (active.nickname.trim().isNotEmpty
              ? '${active.nickname.trim()} (${active.wireCallsign})'
              : active.wireCallsign);
    final cs = Theme.of(context).colorScheme;

    return PopupMenuButton<String>(
      tooltip: tr('launcher.profile.switch'),
      offset: const Offset(0, 40),
      onSelected: (value) async {
        if (value == '__add__') {
          await _addProfileFlow();
        } else if (active != null && value == active.id) {
          // The profile in use is edited by tapping it: there is no separate
          // "Edit profile" entry to find.
          await _editProfileFlow(active);
        } else {
          final navigator = Navigator.of(context);
          await service.switchTo(value);
          await restartIntoNextProfile(navigator);
        }
      },
      itemBuilder: (ctx) => [
        for (final p in service.profiles)
          PopupMenuItem<String>(
            value: p.id,
            child: Row(
              children: [
                ProfileAvatar(profile: p, size: 28),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        p.displayName,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      // Only show the callsign sub-line when a nickname is set,
                      // so a profile without one isn't listed as "X1ABCD" twice.
                      if (p.nickname.trim().isNotEmpty)
                        Text(
                          p.wireCallsign,
                          style: TextStyle(
                            fontSize: 11,
                            color: cs.onSurfaceVariant,
                            fontFamily: 'monospace',
                          ),
                        ),
                    ],
                  ),
                ),
                if (ProfileEncryption.isEncrypted(p.id))
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Icon(
                      ProfileEncryption.isUnlocked(p.id)
                          ? Icons.lock_open
                          : Icons.lock,
                      size: 14,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                if (p.id == active?.id) ...[
                  Icon(Icons.check, size: 18, color: cs.primary),
                  const SizedBox(width: 6),
                  Icon(Icons.edit_outlined, size: 18, color: cs.primary),
                ],
              ],
            ),
          ),
        const PopupMenuDivider(),
        PopupMenuItem<String>(
          value: '__add__',
          child: Row(
            children: [
              const Icon(Icons.person_add, size: 18),
              const SizedBox(width: 8),
              Text(tr('launcher.profile.add')),
            ],
          ),
        ),
      ],
      child: Row(
        mainAxisSize: MainAxisSize.min,
        // Name and callsign only, no picture (2026-12-07): the drawn
        // pictures read as childish to some, and the bar is about who is
        // in use, which the words already say. The menu below keeps them.
        children: [
          const SizedBox(width: 4),
          Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
          const Icon(Icons.arrow_drop_down, size: 20),
        ],
      ),
    );
  }
}

class _AppIcon extends StatelessWidget {
  final String name;
  final IconData icon;
  final String? textIcon;
  final String? svgIconPath;
  final Color color;
  final VoidCallback onTap;
  final bool modified;

  /// Long-press / right-click "Edit" action — opens this wapp in the
  /// built-in editor. Null for tiles that aren't editable (folders).
  final VoidCallback? onEdit;

  /// Wapp identity for the "run in background" context-menu toggle. Folder
  /// name (autostart key) + package dir. Null for folder tiles.
  final String? wappId;
  final String? wappDir;

  const _AppIcon({
    required this.name,
    required this.icon,
    required this.color,
    required this.onTap,
    this.textIcon,
    this.svgIconPath,
    this.modified = false,
    this.onEdit,
    this.wappId,
    this.wappDir,
  });

  /// Show the tile context menu (Open / Edit / pin / autostart) at the pointer.
  /// Wapp tiles always get a menu — pinning to the home bars or the dock needs
  /// only a [wappId]. Folder tiles have neither [onEdit] nor [wappId] and stay
  /// plain tap-only.
  Future<void> _showContextMenu(BuildContext context, Offset globalPos) async {
    if (onEdit == null && wappId == null) return;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final prefs = PreferencesService.instanceSync;
    final canPin = wappId != null && prefs != null;
    final canAutostart = wappId != null && wappDir != null && prefs != null;
    final autostartOn = canAutostart && prefs.getWappAutostart(wappId!);
    final selected = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        globalPos & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        PopupMenuItem(
          value: 'open',
          child: Row(
            children: [
              const Icon(Icons.open_in_new, size: 18),
              const SizedBox(width: 10),
              Text(tr('common.open')),
            ],
          ),
        ),
        if (onEdit != null)
          PopupMenuItem(
            value: 'edit',
            child: Row(
              children: [
                const Icon(Icons.edit, size: 18),
                const SizedBox(width: 10),
                // Same action as the wapp page's overflow menu, so the same
                // words: this opens the wapp's SOURCE, not anything inside it.
                Text(tr('launcher.menu.edit_wapp')),
              ],
            ),
          ),
        // Only when there is something to clear. A conversation whose row no
        // screen can render no longer badges at all, but a count the user has
        // simply decided they are done with still needs a way out.
        if (wappId != null &&
            WappUnreadService.instance.totalFor(wappId!) > 0)
          PopupMenuItem(
            value: 'markread',
            child: Row(
              children: [
                const Icon(Icons.mark_email_read_outlined, size: 18),
                const SizedBox(width: 10),
                Text(tr('launcher.menu.mark_all_read')),
              ],
            ),
          ),
        if (canPin) ..._homePinMenuItems(prefs, wappId!),
        if (canAutostart)
          PopupMenuItem(
            value: 'autostart',
            child: Row(
              children: [
                Icon(
                  autostartOn ? Icons.check_box : Icons.check_box_outline_blank,
                  size: 18,
                ),
                const SizedBox(width: 10),
                Text(tr('launcher.menu.run_background')),
              ],
            ),
          ),
      ],
    );
    if (selected == 'open') onTap();
    if (selected == 'edit') onEdit?.call();
    if (selected == 'markread' && wappId != null) {
      await BackgroundWappManager.instance.markAllRead(wappId!);
    }
    if (canPin) await _applyHomePinChoice(selected, wappId!, prefs);
    if (selected == 'autostart' && canAutostart) {
      final enable = !autostartOn;
      await prefs.setWappAutostart(wappId!, enable);
      // Keep the on-boot auto-start flag in sync with the autostart config.
      await BackgroundWappManager.instance.syncBootAutostart(prefs);
      if (enable) {
        await BackgroundWappManager.instance.start(wappDir!);
      } else {
        await BackgroundWappManager.instance.stop(wappId!);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Icon resolution order: SVG file (picked by the user in App
    // Creator and persisted as media/icons/icon.svg), then a short
    // text label (emoji / single char), then the Material icon
    // guess from [WappManifest.iconData]. All three cases render
    // as white glyphs inside the 56x56 coloured tile: SVGs get a
    // srcIn colour filter that repaints every non-transparent pixel
    // white (SVGs in the wild are authored in black or dark
    // strokes), and emoji glyphs — which ignore TextStyle.color
    // because they come from a colour font — are wrapped in a
    // ColorFiltered so their alpha mask is repainted white too.
    // The glyph is white on a dark tile and black on a light one (a yellow
    // wapp colour, say), decided by the tile's own luminance rather than by
    // a manifest field: the manifest names one colour, and contrast follows.
    final ink = color.computeLuminance() > 0.45 ? Colors.black : Colors.white;
    final whiteFilter = ColorFilter.mode(ink, BlendMode.srcIn);
    final hasSvg = svgIconPath != null && svgIconPath!.isNotEmpty;
    final hasText = textIcon != null && textIcon!.isNotEmpty;
    // For the SVG case we read the bytes through the platform
    // helper and render via SvgPicture.memory, so the same code
    // path works on both desktop (real filesystem) and web (stub
    // returns null and we fall through to the Material icon).
    Uint8List? svgBytes;
    if (hasSvg) {
      svgBytes = _svgIconBytes(svgIconPath!);
    }
    Widget inner;
    if (svgBytes != null) {
      // Render custom SVGs with their original colors so the
      // author's design stays recognizable. Only the Material icon
      // fallback gets the white recolour.
      inner = Padding(
        padding: const EdgeInsets.all(8),
        child: SvgPicture.memory(
          svgBytes,
          fit: BoxFit.contain,
          theme: SvgTheme(currentColor: ink),
          placeholderBuilder: (_) => const SizedBox.shrink(),
        ),
      );
    } else if (hasText) {
      inner = ColorFiltered(
        colorFilter: whiteFilter,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              textIcon!,
              style: TextStyle(
                fontSize: 32,
                color: ink,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      );
    } else {
      inner = Icon(icon, size: 28, color: ink);
    }
    return GestureDetector(
      onSecondaryTapDown: onEdit == null
          ? null
          : (d) => _showContextMenu(context, d.globalPosition),
      onLongPressStart: onEdit == null
          ? null
          : (d) => _showContextMenu(context, d.globalPosition),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  alignment: Alignment.center,
                  child: inner,
                ),
                // "Edited by you" badge — a small pencil chip in the
                // top-right corner for wapps customized via App Creator.
                if (modified)
                  Positioned(
                    top: -4,
                    right: -4,
                    child: Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.primary,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Theme.of(context).scaffoldBackgroundColor,
                          width: 1.5,
                        ),
                      ),
                      child: const Icon(
                        Icons.edit,
                        size: 11,
                        color: Colors.white,
                      ),
                    ),
                  ),
                // "Arrived since you last looked" badge — a small dot in the
                // bottom-right, so a wapp that shipped in an update is
                // recognisable as the one that is new rather than being one
                // more tile in a grid of twenty. Cleared by opening it.
                if (wappId != null)
                  Positioned(
                    bottom: -2,
                    right: -2,
                    child: ValueListenableBuilder<Set<String>>(
                      valueListenable: NewWappTracker.instance.fresh,
                      builder: (context, fresh, _) {
                        if (!fresh.contains(wappId)) {
                          return const SizedBox.shrink();
                        }
                        return Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF2EA043),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: Theme.of(context).scaffoldBackgroundColor,
                              width: 1.5,
                            ),
                          ),
                          child: Text(
                            tr('launcher.badge.new'),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 8,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 0.3,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                // Unread badge — a count chip (e.g. APRS messages) in the
                // top-right, driven by WappUnreadService and updated live.
                if (wappId != null)
                  Positioned(
                    top: -6,
                    right: -6,
                    child: ValueListenableBuilder<Map<String, int>>(
                      valueListenable: WappUnreadService.instance.counts,
                      builder: (context, counts, _) {
                        final n = WappUnreadService.instance.totalFor(wappId!);
                        if (n <= 0) return const SizedBox.shrink();
                        return Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          constraints: const BoxConstraints(minWidth: 18),
                          decoration: BoxDecoration(
                            color: const Color(0xFFda3633),
                            borderRadius: BorderRadius.circular(9),
                            border: Border.all(
                              color: Theme.of(context).scaffoldBackgroundColor,
                              width: 1.5,
                            ),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            n > 99 ? '99+' : '$n',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              name,
              style: const TextStyle(fontSize: 12),
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
