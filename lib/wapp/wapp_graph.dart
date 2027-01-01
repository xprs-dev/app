// Native node-link graph widget for the generic GeoUI `$type:"graph"` group,
// rendered by the graph3d 3D engine (glowing orbs, Google-Earth navigation,
// depth fog). Scene assembly — snapshot parsing, interface classification,
// orb styling, ego layout — lives in wapp_graph_scene.dart; this file wires
// it to the wapp's data stream and hosts the chrome.
//
// All chrome lives in this widget as full-height side panels (no popups): a
// node detail panel, a hub device-list (tap a hub → its peers; tap a peer →
// select it on the graph), a bootstrap-hub manager, and a settings panel —
// reached from a compact icon row at the top-right. Clustering keeps it
// scalable: hubs collapse their peers behind a count badge by default and
// only one hub is expanded at a time.
//
// Part of the wapp_page library — see wapp_page.dart.
part of 'wapp_page.dart';

// Palette (GitHub-dark to match the host).
const _gBg = Color(0xFF0D1117);
const _gPanel = Color(0xFF161B22);
const _gBorder = Color(0xFF30363D);
const _gFg = Color(0xFFC9D1D9);
const _gMuted = Color(0xFF8B949E);
const _gSelf = Color(0xFF58A6FF);
const _gHub = Color(0xFFD29922);
const _gGeo = Color(0xFF3FB950);
const _gGeneric = Color(0xFF6E7681);

// ── The widget ─────────────────────────────────────────────────────────────
class _GraphView extends StatefulWidget {
  const _GraphView({
    required this.data,
    required this.hubs,
    required this.onCommand,
    this.onPanelNav,
    this.onOpenProfile,
    this.avatarFor,
    this.bottomInset = 0,
    this.extraControl,
    super.key,
  });

  /// How much of its bottom a drawer covers: the recenter button and the
  /// bearer chips sit above it.
  final double bottomInset;

  /// A button the host stacks above the recenter one (the map/graph
  /// switch), so both views keep it in the same place.
  final Widget? extraControl;

  /// The latest {nodes,edges,…} snapshot (ui.graph.set).
  final ValueListenable<Map<String, dynamic>?> data;

  /// The configured bootstrap hubs [{endpoint,connected}] (ui.graph.hubs).
  final ValueListenable<List<dynamic>?> hubs;

  /// Forward a command (a JSON-able map with a "command" key) to the wapp.
  final void Function(Map<String, dynamic> cmd) onCommand;

  /// Report the open full-screen panel to the host so its app bar shows the
  /// panel title + a single back arrow (title null = graph, back closes panel).
  /// Avoids a second in-panel back arrow.
  final void Function(String? title, VoidCallback? back)? onPanelNav;

  /// Open the shared profile page for a XPRS device (callsign + its NOSTR
  /// npub), with the reticulum facts (observed first-seen + reachable-via hubs).
  final void Function(String callsign, String? npub, int? firstSeenMs,
      List<String> reachableVia)? onOpenProfile;

  /// Resolve a peer's NOSTR npub to its profile avatar (cached kind-0 picture),
  /// for the device rows. Null = no avatar yet (row falls back to a dot).
  final ImageProvider? Function(String npub)? avatarFor;

  @override
  State<_GraphView> createState() => _GraphViewState();
}

// Which side panel is open.
enum _Panel {
  none,
  detail,
  devices, // all reachable devices (from the badge's "N devices")
  hubDevices,
  xprsDevices,
  hubs,
  settings,
  chats, // the People directory (messaging itself lives in the Chat wapp)
  page, // a NomadNet node page (browser)
}

class _GraphViewState extends State<_GraphView> with TickerProviderStateMixin {
  List<RnsGraphNode> _allNodes = const [];

  /// `{users:{seen,reachable}, stations:{…}, devices:{…}, hubs:n, unnamed:n}`
  /// exactly as the core reported it.
  Map<String, dynamic> _counts = const {};

  /// Whether the hubs and their beams are drawn. They are not devices and are
  /// the only non-XPRS thing left on the canvas (XPRS.md 12.8: a gateway
  /// claims nothing), so they are the one thing worth a toggle.
  bool _showHubs = true;
  // Other Reticulum devices (NOT xprs, NOT hubs) heard on the hubs — the full
  // observed set (NOT gated on re-announce), refreshed each data tick. This is
  // what the badge's "N devices" list shows.
  List<RnsGraphNode> _otherDevices = const [];

  // The 3D scene. Node keys are identity hashes, so the wapp's 2s snapshot
  // refresh glides persisting nodes to their new poses (and keeps selection)
  // instead of rebuilding from scratch.
  late final GraphSceneController<RnsGraphNode> _scene =
      GraphSceneController<RnsGraphNode>(vsync: this)
        ..camera.rotateSpeed = 0.24
        ..camera.dampingFactor = 0.18;
  /// Viewport aspect (w/h) at the last frame — the framing maths needs it,
  /// and a portrait phone is a very different problem from a desktop window.
  double _aspect = 1.0;

  /// What the last built scene looked like, so an identical snapshot does not
  /// restart every node's transition. See _rebuildScene.
  String? _sceneSignature;

  String? _expandedHubId; // one expanded hub cluster max
  RnsIface? _focusedIface; // legend-chip group focus
  bool _framedOnce = false; // first non-empty snapshot frames the view
  // The camera follows the growing network (announces trickle in for minutes
  // after connect) until the user takes the stick; the recenter button hands
  // control back.
  bool _userNavigated = false;
  double _framedRadius = 0;

  // Panel state.
  _Panel _panel = _Panel.none;
  String? _selectedId; // highlighted node
  String? _panelHubId; // hub whose devices are listed
  String? _lastNavTitle = ' '; // last title reported to the host app bar

  // The title the host app bar should show for the open panel (null = graph).
  String? _panelTitle() {
    switch (_panel) {
      case _Panel.none:
        return null;
      case _Panel.detail:
        final n = _allNodes.where((e) => e.id == _selectedId).firstOrNull;
        return n?.label ?? tr('graph.panel.device');
      case _Panel.devices:
        return tr('graph.panel.devices');
      case _Panel.hubDevices:
        final hub = _allNodes.where((e) => e.id == _panelHubId).firstOrNull;
        return hub == null
            ? tr('graph.panel.devices')
            : '${tr('graph.panel.devices')} · ${hub.label}';
      case _Panel.xprsDevices:
        return tr('graph.panel.xprs_devices');
      case _Panel.hubs:
        return tr('graph.panel.hubs');
      case _Panel.settings:
        return tr('common.settings');
      case _Panel.chats:
        return tr('graph.panel.people');
      case _Panel.page:
        return _pageLabel.isNotEmpty ? _pageLabel : tr('graph.panel.page');
    }
  }

  // The single back arrow (in the host app bar) closes the current panel back
  // to the graph.
  void _closePanel() {
    // Inside the page browser, back walks the page history first.
    if (_panel == _Panel.page && _pageHistory.isNotEmpty) {
      _loadPage(_pageHistory.removeLast());
      return;
    }
    setState(() => _panel = _Panel.none);
  }

  // Tell the host app bar which panel (if any) is open, deduped on the title so
  // it isn't spammed every animation frame. Runs post-frame (never in build).
  void _reportNav() {
    final title = _panelTitle();
    if (title == _lastNavTitle) return;
    _lastNavTitle = title;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onPanelNav?.call(title, title == null ? null : _closePanel);
    });
  }

  // Filter controls.
  final TextEditingController _searchCtl = TextEditingController();
  // Starts CHECKED, matching the wapp that drives this widget: the mesh wapp
  // asks for XPRS-only by default (Reticulum gateways are exempt and come
  // through regardless). Left at false the chip claimed the filter was off
  // while the graph was plainly filtered, and the first tap then appeared to
  // do nothing because it asked for the state already in force.
  bool _geoOnly = true;
  String _service = '';
  /// Role bucket: '' (any) | 'alwayson' | 'archive' | 'normal'. Session-only, like
  /// every other chip here -- see the note in the mesh wapp's main.c on why it
  /// is deliberately not persisted on the wapp side either.
  String _role = '';
  Timer? _searchDebounce;

  // Bootstrap manager.
  final TextEditingController _hubCtl = TextEditingController();
  List<Map<String, dynamic>> _hubList = const [];


  // NomadNet page browser state.
  String _pagePub = ''; // the node's identity pubkey hex
  String _pageLabel = ''; // node label for the title
  String _pagePath = '/page/index.mu';
  String? _pageText; // fetched page bytes as text (null = loading)
  String? _pageErr;
  int _pageSeq = 0; // guards against a stale fetch overwriting a newer one
  final List<String> _pageHistory = []; // page paths visited, for in-page back
  bool _pageSource = false; // false = rendered micron, true = raw source

  @override
  void initState() {
    super.initState();
    _scene.addListener(_onSceneChange);
    widget.data.addListener(_onData);
    widget.hubs.addListener(_onHubs);
    RnsService.instance.addLxmfListener(_onLxmf);
    _onData();
    _onHubs();
  }

  void _onSceneChange() {
    if (_scene.isDragging) _userNavigated = true;
  }

  void _onLxmf() {
    if (!mounted) return;
    setState(() {}); // peer freshness in the People panel
  }

  @override
  void dispose() {
    widget.data.removeListener(_onData);
    widget.hubs.removeListener(_onHubs);
    RnsService.instance.removeLxmfListener(_onLxmf);
    _searchDebounce?.cancel();
    _searchCtl.dispose();
    _hubCtl.dispose();
    _scene.removeListener(_onSceneChange);
    _scene.dispose();
    super.dispose();
  }

  // Message a station BY CALLSIGN: ALL chatting lives in the Chat wapp — this
  // graph is a directory, not a messenger. A callsign is the one name a
  // station has on every bearer (XPRS.md section 3); Chat hands it to the
  // core's send door, which picks the lane and seals to the key it holds.
  // Handing over an LXMF delivery hash instead named a transport, and named
  // the one that cannot reach a station standing in the same room.
  void _openChat(String callsign, {String name = ''}) {
    final c = callsign.trim().toUpperCase();
    if (c.isEmpty) return;
    final dir = '${installedAppsDirPath()}/chat';
    // ignore: discarded_futures
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => WappPage(
          wappDir: dir,
          title: name.isNotEmpty ? name : 'Chat',
          initialConvo: c,
          initialConvoName: name,
        ),
      ),
    );
  }

  /// Open the Mail wapp's 1:1 with this peer — the kind-4 inbox, keyed by their
  /// key. "Chat them" and "write them mail" are different destinations, and the
  /// panel that knows both their callsign and their npub is where the choice
  /// belongs.
  void _openMail(String target) {
    if (target.isEmpty) return;
    final dir = '${installedAppsDirPath()}/mail';
    // ignore: discarded_futures
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            WappPage(wappDir: dir, title: 'Mail', initialConvo: target),
      ),
    );
  }

  void _onHubs() {
    final h = widget.hubs.value;
    if (h == null) return;
    _hubList = [
      for (final e in h)
        if (e is Map) e.cast<String, dynamic>()
    ];
    if (mounted) setState(() {});
  }

  void _onData() {
    // Seed from the host directly when the wapp has not pushed a frame yet.
    //
    // The wasm module ticks every 2s and a periodic timer fires FIRST at
    // +interval, so opening this page used to show zeros for ~5 seconds while
    // the data it needed was already sitting in memory, one synchronous call
    // away. Reading it here means the graph is populated on the first frame.
    final d =
        widget.data.value ?? RnsService.instance.graphSnapshot(includeXprs: true);
    final nodes = (d['nodes'] as List?) ?? const [];
    final parsed = [
      for (final m in nodes) RnsGraphNode((m as Map).cast<String, dynamic>())
    ];
    resolveIfaces(parsed);
    // Cluster the hub-flood behind its uplink connections — the snapshot's
    // own edges predate the grouping, so the scene derives its edges itself.
    _allNodes = regroupByUplink(parsed);
    // THE COUNTS COME FROM THE CORE (`RnsService.xprsPresence`), not from
    // counting whatever happens to be on the canvas. Three surfaces used to
    // count for themselves with three different rules; two of them disagreed
    // by one word and one of them said 715 devices on a network of six.
    _counts = ((d['counts'] as Map?) ?? const {}).cast<String, dynamic>();
    // The full observed-devices scan that used to run here, on every data
    // tick, filled a panel that has no way in any more. It was the graph's own
    // hot loop calling the heaviest read on the registry (performance.md §4.2).
    _rebuildScene();
  }

  // Rebuild the scene from the latest snapshot + expansion state. Old poses
  // are snapshotted BEFORE setScene (the controller's lists are mid-swap
  // during the diff): new nodes burst from their relayer, vanishing ones fold
  // back the same way.
  void _rebuildScene() {
    if (_expandedHubId != null &&
        !_allNodes.any((n) => n.id == _expandedHubId)) {
      _expandedHubId = null;
    }
    if (_selectedId != null && !_allNodes.any((n) => n.id == _selectedId)) {
      _selectedId = null;
      if (_panel == _Panel.detail) _panel = _Panel.none;
    }
    final built = buildRnsScene(
      // Hubs are drawn unless the operator turned them off; everything else on
      // the canvas is one of ours by the time it gets here (the host filters
      // the snapshot on `xprsOnly`, which this screen always sets).
      allNodes: _showHubs
          ? _allNodes
          : [for (final n in _allNodes) if (n.kind != 'hub') n],
      expandedHubId: _expandedHubId,
    );

    // A snapshot arrives every ~2s, and setScene relayouts unconditionally and
    // restarts a 1200ms glide for every node — so an unchanged network still
    // twitched, forever. Skip the whole thing when nothing that affects what
    // is drawn has changed. The signature has to include the render-visible
    // data (label, members, xprs), not just the topology: the controller
    // keeps the old node objects, so anything left out of it would go stale on
    // screen instead of updating.
    final signature = StringBuffer(_expandedHubId ?? '-')
      ..write(_showHubs ? '+h' : '-h');
    for (final n in built.scene.nodes) {
      final d = n.data;
      signature
        ..write('|')
        ..write(d.id)
        ..write(':')
        ..write(d.effectiveKind)
        ..write(':')
        ..write(d.effectiveRelayer)
        ..write(':')
        ..write(d.iface.index)
        ..write(':')
        ..write(d.hops)
        ..write(':')
        ..write(d.members)
        ..write(d.xprsMembers)
        ..write(':')
        ..write(d.xprs ? 1 : 0)
        ..write(':')
        // Whether this station has been caught signing something it could not
        // have signed changes its ORB, so it belongs here — see the note above:
        // anything render-visible left out of this signature goes stale on
        // screen, because the controller keeps the old node objects.
        ..write(((d.meta['sigForged'] as num?)?.toInt() ?? 0) > 0 ? 1 : 0)
        ..write(':')
        // The lines: one per network heard first-hand, one per station it
        // hangs from.
        ..write(d.links.join(','))
        ..write('>')
        ..write(d.waysIn.join(','))
        ..write(':')
        ..write(d.label);
    }
    final sig = signature.toString();
    if (sig == _sceneSignature) {
      if (mounted) setState(() {});
      return;
    }
    _sceneSignature = sig;

    _scene.advancePoses();
    final positionById = <String, Vector3>{
      for (var i = 0; i < _scene.renderNodes.length; i++)
        _scene.renderNodes[i].key: _scene.poses[i].position,
    };
    Vector3 sourceOf(RnsGraphNode n) =>
        positionById[n.effectiveRelayer] ?? Vector3.zero();

    _scene.setScene(
      built.scene,
      layout: built.layout,
      enterPoseOf: _framedOnce
          ? (node) => Pose(sourceOf(node.data), Quaternion.identity())
          : null,
      exitPoseOf: (node) => Pose(sourceOf(node.data), Quaternion.identity()),
      reframe: false,
    );

    if (!_framedOnce && _allNodes.length > 1) {
      _framedOnce = true;
      _resetView(immediate: true);
    } else if (_framedOnce && !_userNavigated && _expandedHubId == null) {
      // The network keeps growing after connect; until the user flies the
      // camera themselves, keep the whole scene in frame.
      final radius = _scene.geometry.radius;
      if (radius > _framedRadius * 1.2 || radius < _framedRadius * 0.6) {
        _resetView();
      }
    }
    if (mounted) setState(() {});
  }

  void _resetView({bool immediate = false}) {
    final radius = _scene.geometry.radius + 300;
    if (radius <= 300) return;
    _framedRadius = _scene.geometry.radius;
    // Fitting the whole ego sphere on a portrait phone would shrink the core
    // to specks; frame the heart of it and let the fringe overflow — panning
    // is tethered, nothing gets lost.
    _scene.camera.maxFrameDistance = 12500;
    _scene.camera.frameFacing(
      Pose(
        Vector3.zero(),
        lookAtQuaternion(Vector3.zero(), Vector3(0, 0.5, 1)),
      ),
      // Frame the HEART, not the whole sphere. fitDistance's horizontal term
      // is x/(tan*aspect), so on a portrait phone (aspect ~0.5) fitting the
      // full width dominated by 3.2x and shrank a peer orb to ~4px carrying
      // 11px text. Half the width, twice the orb, twice every gap between
      // labels; the fringe pans into view, and panning is tethered.
      halfExtent: Vector3(
        radius * (_aspect < 0.75 ? 0.55 : 0.85),
        radius * 0.62,
        radius * 0.72,
      ),
      sceneRadius: radius,
      durationMs: immediate ? 0 : 1200,
    );
  }

  // Frame an expanded hub's cluster from off-axis, so the hop shells behind
  // it read as depth instead of collapsing onto one line of sight. The
  // extent tracks the cluster's real footprint — a live hub can fan out a
  // hundred members over several hop shells.
  void _frameCluster(String hubId) {
    final i = _scene.renderNodes.indexWhere((n) => n.key == hubId);
    if (i < 0) return;
    _scene.advancePoses();
    _scene.camera.maxFrameDistance = 12000;
    final anchor = _scene.geometry.poses[i].position;
    final outward =
        anchor.length < 1 ? Vector3(0, 0, 1) : anchor.normalized();
    var members = 0;
    var maxHops = 2;
    for (final n in _allNodes) {
      if (n.effectiveRelayer != hubId) continue;
      members++;
      if (n.hops > maxHops) maxHops = n.hops;
    }
    final spreadHalf = members > 40 ? 0.5 : 0.28;
    final fanRadius = kHubShell + kHopSpacing * max(1, maxHops - 1);
    final depth = kHopSpacing * max(2, maxHops - 1).toDouble();
    final lateral = fanRadius * spreadHalf + 250;
    final vertical = fanRadius * (members > 40 ? 0.45 : 0.23) + 150;
    final side = Vector3(outward.z, 0, -outward.x);
    final viewDirection =
        (outward + side * 0.9 + Vector3(0, 0.42, 0)).normalized();
    final centre = anchor + outward * (depth * 0.55);
    _scene.camera.frameFacing(
      Pose(centre, lookAtQuaternion(centre, centre + viewDirection)),
      halfExtent: Vector3(lateral, vertical, depth),
      sceneRadius: fanRadius,
      durationMs: 1400,
    );
  }

  // Tap on an orb. A hub with hidden peers expands in place — its members
  // burst out of the orb and the camera swings to face the cluster; a second
  // tap opens its detail panel (device list lives there), and the recenter
  // button folds the cluster home. Everything else opens the detail panel.
  void _onNodeTap(int id) {
    if (id < 1 || id > _scene.renderNodes.length) return;
    _userNavigated = true;
    final node = _scene.renderNodes[id - 1].data;
    if (node.effectiveKind == 'hub' && node.members > 0) {
      if (_expandedHubId != node.id) {
        // First tap: the cluster bursts out of the orb, camera swings to
        // face it. The graph is the answer — no panel yet.
        setState(() {
          _expandedHubId = node.id;
          _selectedId = node.id;
          if (_panel == _Panel.detail || _panel == _Panel.hubDevices) {
            _panel = _Panel.none;
          }
        });
        _scene.selectNode(id);
        _rebuildScene();
        _frameCluster(node.id);
      } else {
        // Second tap on the open hub: its detail panel (with the device
        // list). The recenter button folds the cluster home.
        _scene.selectNode(id);
        setState(() {
          _selectedId = node.id;
          _panel = _Panel.detail;
        });
      }
      return;
    }
    _scene.selectNode(id);
    _scene.advancePoses();
    _scene.camera
        .flyToPoint(_scene.poses[id - 1].position, distance: 1500,
            durationMs: 1100);
    setState(() {
      _selectedId = node.id;
      _panel = _Panel.detail;
    });
  }

  // Select a node by identity and fly the camera to it (device-list rows).
  void _centerOn(String id) {
    final i = _scene.renderNodes.indexWhere((n) => n.key == id);
    if (i < 0) return;
    _scene.selectNode(i + 1);
    _scene.advancePoses();
    _scene.camera.flyToPoint(_scene.poses[i].position,
        distance: 1500, durationMs: 1100);
  }

  // Tapping a legend chip: light every device on that network and fly the
  // camera to face the group. Tapping the same chip again lets go.
  void _focusIface(RnsIface iface) {
    if (_focusedIface == iface) {
      setState(() => _focusedIface = null);
      _scene.highlightKeys = const <String>{};
      _resetView();
      return;
    }
    setState(() => _focusedIface = iface);
    _scene.advancePoses();
    final keys = <String>{};
    var centroid = Vector3.zero();
    var members = 0;
    for (var i = 0; i < _scene.liveCount; i++) {
      final n = _scene.renderNodes[i].data;
      // `ifaces`, not `iface`: a device on BLE and the LAN is on both, and
      // comparing the single newest bearer meant a chip counting three could
      // light one.
      if (n.kind == 'self' || !n.ifaces.contains(iface)) continue;
      keys.add(n.id);
      centroid += _scene.geometry.poses[i].position;
      members++;
    }
    _scene.highlightKeys = keys;
    if (members == 0) return;
    centroid /= members.toDouble();

    var spread = 0.0;
    for (var i = 0; i < _scene.liveCount; i++) {
      final n = _scene.renderNodes[i].data;
      if (n.kind == 'self' || n.iface != iface) continue;
      final d = (_scene.geometry.poses[i].position - centroid).length;
      if (d > spread) spread = d;
    }
    spread = max(spread + 250, 900);

    // Face the group from outside, keeping self visible behind it.
    final outward =
        centroid.length < 1 ? Vector3(0, 0, 1) : centroid.normalized();
    final side = Vector3(outward.z, 0, -outward.x);
    final viewDirection =
        (outward + side * 0.55 + Vector3(0, 0.4, 0)).normalized();
    _scene.camera.maxFrameDistance = 14000;
    _scene.camera.frameFacing(
      Pose(centroid, lookAtQuaternion(centroid, centroid + viewDirection)),
      halfExtent: Vector3(spread, spread * 0.85, spread * 0.8),
      sceneRadius: spread + 500,
      durationMs: 1400,
    );
  }

  // ── Commands ──
  void _emitFilter() => widget.onCommand({
        'command': 'graph_filter',
        'xprsOnly': _geoOnly,
        'service': _service,
        'role': _role,
        'search': _searchCtl.text.trim(),
      });

  @override
  Widget build(BuildContext context) {
    _reportNav(); // keep the host app bar's title + back in sync with the panel
    // Portrait phone vs desktop window changes how much of the sphere we can
    // frame before the orbs turn into specks — see _resetView.
    final mq = MediaQuery.maybeOf(context)?.size;
    if (mq != null && mq.height > 0) _aspect = mq.width / mq.height;
    return ColoredBox(
      color: _gBg,
      child: Stack(children: [
        // The space behind the mesh: a static starfield and a faint polar
        // grid, painted once into a picture and replayed — no per-frame cost.
        const Positioned.fill(
          child: RepaintBoundary(
            child: CustomPaint(
                painter: _GraphBackdropPainter(), size: Size.infinite),
          ),
        ),
        Positioned.fill(
          child: Graph3DView<RnsGraphNode>.sprites(
            controller: _scene,
            spriteOf: (node) =>
                spriteOfRnsNode(node, expandedHubId: _expandedHubId),
            onNodeTap: _onNodeTap,
            initialReframe: false,
          ),
        ),
        if (_allNodes.where((n) => n.kind != 'self').isEmpty) _buildEmpty(),
        // The HUD steps aside while the user flies the camera: chrome fades
        // and stops eating touches, so a drag that starts over it still moves
        // the world. The chrome's own Positioned widgets live in a nested
        // Stack — a Positioned can't sit below the fade's render objects.
        Positioned.fill(
          child: _hudFade(Stack(children: [
            _buildTopBar(),
            _buildReachBadge(),
            _buildLegend(),
            _buildRecenter(),
          ])),
        ),
        _buildPanel(),
      ]),
    );
  }

  Widget _hudFade(Widget child) => AnimatedBuilder(
        animation: _scene,
        builder: (context, _) => IgnorePointer(
          ignoring: _scene.isDragging,
          child: AnimatedOpacity(
            opacity: _scene.isDragging ? 0.08 : 1,
            duration: const Duration(milliseconds: 220),
            child: child,
          ),
        ),
      );

  // Recenter: fold the open cluster, drop focus/selection, frame everything
  // — and resume following the network as it grows.
  Widget _buildRecenter() {
    final over = widget.bottomInset > 0;
    return Positioned(
      right: 12,
      bottom: over ? widget.bottomInset + 14 : 96,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.extraControl != null) ...[widget.extraControl!, const SizedBox(height: 10)],
          _recenterButton(),
        ],
      ),
    );
  }

  Widget _recenterButton() {
    return Material(
        color: const Color(0xE6161B22),
        shape: const CircleBorder(side: BorderSide(color: _gBorder)),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: () {
            setState(() {
              _focusedIface = null;
              _expandedHubId = null;
              _selectedId = null;
              _userNavigated = false;
            });
            _scene.highlightKeys = const <String>{};
            _scene.clearSelection();
            _rebuildScene();
            _resetView();
          },
          child: const Padding(
            padding: EdgeInsets.all(12),
            child: Icon(Icons.center_focus_strong, size: 22, color: _gFg),
          ),
        ),
    );
  }

  // ── Top control bar (search + filters + Hubs/Settings icons) ──
  Widget _buildTopBar() {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Container(
        height: 46,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        color: const Color(0xE60D1117),
        child: Row(children: [
          Expanded(
            child: SizedBox(
              height: 32,
              child: TextField(
                controller: _searchCtl,
                style: const TextStyle(color: _gFg, fontSize: 13),
                decoration: const InputDecoration(
                  isDense: true,
                  prefixIcon: Icon(Icons.search, size: 16, color: _gMuted),
                  prefixIconConstraints:
                      BoxConstraints(minWidth: 30, minHeight: 30),
                  hintText: 'Search…',
                  hintStyle: TextStyle(color: _gMuted, fontSize: 13),
                  filled: true,
                  fillColor: _gPanel,
                  contentPadding: EdgeInsets.symmetric(vertical: 6),
                  border: OutlineInputBorder(borderSide: BorderSide.none),
                ),
                onChanged: (_) {
                  _searchDebounce?.cancel();
                  _searchDebounce =
                      Timer(const Duration(milliseconds: 350), _emitFilter);
                  setState(() {});
                },
              ),
            ),
          ),
          const SizedBox(width: 6),
          _filterChip(
            label: _service.isEmpty ? 'all' : _service,
            icon: Icons.filter_list,
            onTap: _pickService,
          ),
          const SizedBox(width: 4),
          // Left to right the three filters read: what it serves -> what it is
          // -> whose network.
          _filterChip(
            label: _roleLabels[_role] ?? 'role',
            icon: _role == 'alwayson'
                ? Icons.workspace_premium
                : Icons.workspace_premium_outlined,
            active: _role.isNotEmpty,
            onTap: _pickRole,
          ),
          const SizedBox(width: 4),
          // The screen shows OUR devices now, so a chip that toggled "only
          // XPRS" could no longer change anything. What is still worth hiding
          // is the infrastructure: hubs are the one non-XPRS thing on the
          // canvas, and a mesh of six devices reads better without four
          // gateways and their beams.
          _filterChip(
            label: 'hubs',
            icon: _showHubs ? Icons.check_box : Icons.check_box_outline_blank,
            active: _showHubs,
            onTap: () {
              setState(() => _showHubs = !_showHubs);
              _rebuildScene();
            },
          ),
          const SizedBox(width: 4),
          _messagesButton(),
          _iconBtn(Icons.dns_outlined, tr('graph.panel.hubs'),
              () => setState(() => _panel = _Panel.hubs),
              active: _panel == _Panel.hubs),
          _iconBtn(Icons.tune, tr('common.settings'),
              () => setState(() => _panel = _Panel.settings),
              active: _panel == _Panel.settings),
        ]),
      ),
    );
  }

  // People directory: who is reachable. Messaging opens the Chat wapp, so the
  // unread badge belongs there too — a count here would point at an inbox this
  // screen no longer owns.
  Widget _messagesButton() => _iconBtn(
        Icons.people_outline,
        tr('graph.panel.people'),
        () => setState(() => _panel = _Panel.chats),
        active: _panel == _Panel.chats,
      );

  Widget _iconBtn(IconData icon, String tip, VoidCallback onTap,
      {bool active = false}) {
    return IconButton(
      icon: Icon(icon, size: 20),
      color: active ? _gSelf : _gMuted,
      tooltip: tip,
      visualDensity: VisualDensity.compact,
      onPressed: onTap,
    );
  }

  Widget _filterChip(
      {required String label,
      required IconData icon,
      bool active = false,
      required VoidCallback onTap}) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: active ? const Color(0x3358A6FF) : _gPanel,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: active ? _gSelf : _gBorder),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 14, color: active ? _gSelf : _gMuted),
          const SizedBox(width: 4),
          Text(label,
              style: TextStyle(
                  color: active ? _gSelf : _gMuted, fontSize: 12)),
        ]),
      ),
    );
  }

  /// Chip label per bucket. Short words: the chip sits in a row that has to
  /// leave the search field room to be typed in.
  static const Map<String, String> _roleLabels = {
    '': 'role',
    'alwayson': 'always on',
    'archive': 'archives',
    'normal': 'normal',
  };

  /// Which nodes are worth looking at, by what they do for everyone else.
  /// `always on` and `archives` are disjoint, so each bucket answers a
  /// question the other does not.
  ///
  /// Honest limit, and the reason the menu says "named or heard": always-on is
  /// never a word on the wire (12.9.4). A node counts as one because the
  /// operator named it, or because what it announces has the qualities —
  /// `archive`, addressable, and either deep or long awake.
  Future<void> _pickRole() async {
    const opts = ['', 'alwayson', 'archive', 'normal'];
    const help = {
      '': 'any role',
      'alwayson': 'always-on archives',
      'archive': 'archives',
      'normal': 'normal nodes',
    };
    final sel = await showMenu<String>(
      context: context,
      position: const RelativeRect.fromLTRB(1000, 46, 8, 0),
      color: _gPanel,
      items: [
        for (final o in opts)
          PopupMenuItem<String>(
            value: o,
            child: Text(help[o]!, style: const TextStyle(color: _gFg)),
          ),
      ],
    );
    if (sel != null) {
      setState(() => _role = sel);
      _emitFilter();
    }
  }

  Future<void> _pickService() async {
    // `archive` was missing, so filtering for archivers -- which the host has
    // supported all along -- could not be reached from the UI at all.
    // `lxmf` and `rv` are gone: they are NomadNet and Sideband aspects, and
    // nothing carrying only those is a device this screen shows any more, so
    // both could only ever have selected nothing.
    const opts = ['', 'chat', 'files', 'dht', 'relay', 'archive', 'wapp'];
    final sel = await showMenu<String>(
      context: context,
      position: const RelativeRect.fromLTRB(1000, 46, 8, 0),
      color: _gPanel,
      items: [
        for (final o in opts)
          PopupMenuItem<String>(
            value: o,
            child: Text(o.isEmpty ? 'all services' : o,
                style: const TextStyle(color: _gFg)),
          ),
      ],
    );
    if (sel != null) {
      setState(() => _service = sel);
      _emitFilter();
    }
  }

  // ── Legend: one chip per network with a live device count. Tap a chip to
  // light that group on the graph and fly to face it; tap again to let go.
  // Forward-looking networks (LoRa, radio) render dimmed while empty. ──
  Widget _buildLegend() {
    final counts = <RnsIface, int>{};
    for (final n in _allNodes) {
      if (n.kind == 'self') continue;
      // OUR devices only. The chips are the answer to "how can I reach the
      // people and stations I have", so counting hubs and strangers' nodes in
      // them made "Internet 7" a number about somebody else's network.
      if (!n.isDevice) continue;
      // A node counts on EVERY network it is reachable on, not just the one
      // its last packet arrived over. A dongle heard on BLE5 and ESP-NOW is
      // genuinely both, and counting it once put it under whichever bearer
      // spoke most recently -- so the BLE5 chip could read 0 with a BLE5
      // device on the canvas.
      for (final i in n.ifaces) {
        counts[i] = (counts[i] ?? 0) + 1;
      }
    }
    return Positioned(
      left: 10,
      right: 70, // clear of the recenter column
      bottom: 12 + widget.bottomInset,
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: 6,
        runSpacing: 6,
        children: [
          // EVERY bearer, always, dimmed when empty. Hiding a chip at zero
          // meant BLE5 vanished whenever nothing was on it, which reads as
          // "this build has no Bluetooth" rather than "nothing there yet" --
          // and BLE5 is the bearer XPRS leans on hardest.
          for (final iface in RnsIface.values)
            _legendChip(iface, counts[iface] ?? 0),
        ],
      ),
    );
  }

  Widget _legendChip(RnsIface iface, int count) {
    final active = _focusedIface == iface;
    final dimmed = count == 0;
    return Opacity(
      opacity: dimmed ? 0.45 : 1,
      child: InkWell(
        onTap: dimmed ? null : () => _focusIface(iface),
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: active
                ? iface.color.withValues(alpha: 0.22)
                : const Color(0xE6161B22),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
                color: active ? iface.color : _gBorder,
                width: active ? 1.4 : 1),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 8,
              height: 8,
              margin: const EdgeInsets.only(right: 6),
              decoration:
                  BoxDecoration(color: iface.color, shape: BoxShape.circle),
            ),
            Text(iface.label,
                style: TextStyle(
                    color: active ? iface.color : _gFg, fontSize: 11.5)),
            const SizedBox(width: 5),
            Text('$count',
                style: TextStyle(
                    color: active ? iface.color : _gMuted,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700)),
          ]),
        ),
      ),
    );
  }

  // ── Reachable-devices badge (top-right) ──
  // Headline count: devices reachable right now across the connected hubs. The
  // device count is the host's unfiltered `online` (heard within the online
  // window); the hub count is how many bootstrap hubs we currently hold a link
  // to. Tapping opens the bootstrap-hubs panel.
  // ── Who is out there (top-right) ──
  //
  // Two numbers, because a callsign only has two kinds worth counting on a
  // graph: X1 is a person and X3 is a station or unattended equipment
  // (section 3). This used to show four -- peers, hubs, on air, devices --
  // and two of them were routinely the same number, which made the badge look
  // like it was reporting a fault rather than a network.
  //
  // Hubs left with them. They are still drawn on the canvas and still
  // managed, from the toolbar's own Bootstrap-hubs button; they were never
  // XPRS devices and counting infrastructure beside people was part of what
  // made the row hard to read.
  Widget _buildReachBadge() {
    // READ, do not count. This used to bucket whatever was on the canvas by
    // the first two characters of a label, which put every hub and every
    // unnamed Reticulum destination into an "other" pile — and that pile
    // opened the XPRS list, so the same devices were counted twice under two
    // headings. The core answers the question now (`RnsService.xprsPresence`)
    // and this draws the answer.
    int at(String group, String field) {
      final g = _counts[group];
      if (g is Map) {
        final v = g[field];
        if (v is int) return v;
      }
      return 0;
    }

    final users = at('users', 'reachable');
    final usersSeen = at('users', 'seen');
    final stations = at('stations', 'reachable');
    final stationsSeen = at('stations', 'seen');
    // The hubs we HOLD AN UPLINK TO, which is what the panel this segment
    // opens lists, and what the launcher's own line counts. The snapshot's
    // `hubs` is a different quantity — gateways that happen to relay for
    // somebody fresh — so using it made the badge read "1 hub" and then open
    // a list of four.
    final hubs = _hubList.where((h) => h['connected'] == true).length;

    Widget item(IconData icon, String n, String one, String many, Color c,
        {bool arrow = false, VoidCallback? onTap, int plural = 2}) {
      return InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap ?? () => setState(() => _panel = _Panel.xprsDevices),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 7, 10, 7),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 15, color: c),
            const SizedBox(width: 6),
            Text(n,
                style: const TextStyle(
                    color: _gFg, fontSize: 15, fontWeight: FontWeight.w700)),
            const SizedBox(width: 4),
            Text(plural == 1 ? one : many,
                style: const TextStyle(color: _gMuted, fontSize: 12)),
            if (arrow) ...[
              const SizedBox(width: 6),
              const Icon(Icons.chevron_right, size: 15, color: _gMuted),
            ],
          ]),
        ),
      );
    }

    return Positioned(
      top: 54,
      right: 10,
      child: Material(
        color: Colors.transparent,
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xE6161B22),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: _gBorder),
          ),
          child: IntrinsicWidth(
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              // "2/3" — reachable of seen. Two answers to the same question
              // about the same devices, which is what makes the pair readable:
              // three people known, two of them contactable right now.
              item(Icons.person_outline, '$users/$usersSeen', 'user', 'users',
                  _gSelf,
                  plural: usersSeen,
                  onTap: () => setState(() => _panel = _Panel.chats)),
              Container(width: 1, height: 20, color: _gBorder),
              item(Icons.podcasts_outlined, '$stations/$stationsSeen',
                  'station', 'stations', _gGeo,
                  plural: stationsSeen,
                  onTap: () => setState(() => _panel = _Panel.xprsDevices)),
              if (hubs > 0) ...[
                Container(width: 1, height: 20, color: _gBorder),
                item(Icons.hub_outlined, '$hubs', 'hub', 'hubs', _gMuted,
                    plural: hubs,
                    arrow: true,
                    onTap: () => setState(() => _panel = _Panel.hubs)),
              ],
            ]),
          ),
        ),
      ),
    );
  }

  // The self node projects to the exact viewport centre (it sits at the world
  // origin), so the message is dropped below it — a caption under the orb and
  // its callsign, not a veil over them. The top inset matches the search bar,
  // which overlays the graph instead of insetting it.
  Widget _buildEmpty() => Positioned.fill(
        child: IgnorePointer(
          child: Padding(
            padding: const EdgeInsets.only(top: 46),
            child: Align(
              alignment: const Alignment(0, 0.42),
              child: Text(
                  tr('graph.empty.nodes'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: _gMuted, fontSize: 14)),
            ),
          ),
        ),
      );

  // ── Side panels (full height, no popups) ──
  Widget _buildPanel() {
    if (_panel == _Panel.none) return const SizedBox.shrink();
    Widget content;
    switch (_panel) {
      case _Panel.detail:
        final n = _allNodes.where((e) => e.id == _selectedId).firstOrNull;
        if (n == null) return const SizedBox.shrink();
        content = _detailBody(n);
        break;
      case _Panel.devices:
        // Read when the panel opens, not on every data tick. Same list, and
        // the registry scan is now paid by somebody who asked to see it.
        content = _devicesBody();
        break;
      case _Panel.hubDevices:
        content = _hubDevicesBody(_panelHubId ?? '');
        break;
      case _Panel.xprsDevices:
        content = _xprsDevicesBody();
        break;
      case _Panel.hubs:
        content = _hubsBody();
        break;
      case _Panel.settings:
        content = _settingsBody();
        break;
      case _Panel.chats:
        content = _chatsBody();
        break;
      case _Panel.page:
        content = _pageBody();
        break;
      case _Panel.none:
        return const SizedBox.shrink();
    }
    // On a WIDE screen the panel docks to the right and the graph keeps the
    // rest. Covering a landscape display with a 680-wide column centred in a
    // sea of background wastes the screen and, worse, hides the thing the
    // panel is about -- you lose sight of where the node sits the moment you
    // ask about it. Tapping another orb just re-points the panel.
    //
    // Portrait keeps the full-screen sheet: there is no room beside a phone
    // held upright, and a narrow column there would be worse than the sheet.
    final size = MediaQuery.of(context).size;
    final docked = size.width >= 720 && size.width > size.height;
    if (docked) {
      final w = size.width * 0.34 < 320
          ? 320.0
          : (size.width * 0.34 > 460 ? 460.0 : size.width * 0.34);
      return Positioned(
        top: 0,
        right: 0,
        bottom: 0,
        width: w,
        child: Material(
          color: _gBg,
          child: DecoratedBox(
            decoration: const BoxDecoration(
              border: Border(left: BorderSide(color: _gBorder)),
            ),
            child: content,
          ),
        ),
      );
    }
    return Positioned.fill(
      child: Material(
        color: _gBg,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: content,
          ),
        ),
      ),
    );
  }

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(k.toUpperCase(),
              style: const TextStyle(
                  color: _gMuted, fontSize: 10, letterSpacing: 0.4)),
          const SizedBox(height: 1),
          SelectableText(v, style: const TextStyle(color: _gFg, fontSize: 13)),
        ]),
      );

  /// A walkable distance from a BLE RSSI, because "-62 dBm" means nothing to
  /// most people. Log-distance path loss (measured power -59 dBm at 1 m, path
  /// exponent 2.2 — indoor free-ish air), rounded HARD: multipath and pockets
  /// swing the reading by ±6 dB, so anything finer than "about N metres" would
  /// be a lie with decimals.
  static String bleDistanceEstimate(int rssi) {
    if (rssi >= 0) return '';
    final d = pow(10, (-59 - rssi) / 22.0).toDouble();
    if (d < 2) return '~1 m';
    if (d < 12) return '~${d.round()} m';
    if (d < 45) return '~${(d / 5).round() * 5} m';
    return '50 m +';
  }

  /// One icon stat tile of the XPRS station card. Fixed width so they flow
  /// two-up on a phone and three-up on a desktop panel.
  Widget _statTile(IconData icon, String value, String label,
          {Color color = _gSelf}) =>
      Container(
        width: 148,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFF161B22),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: _gBorder),
        ),
        child: Row(children: [
          Icon(icon, size: 22, color: color),
          const SizedBox(width: 10),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: _gFg, fontSize: 15, fontWeight: FontWeight.w700)),
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: _gMuted, fontSize: 11)),
            ]),
          ),
        ]),
      );

  /// The XPRS station card body: what the beacon said, drawn to be read at a
  /// glance (docs/XPRS.md §10.5-10.6). Distance instead of dBm, tiles instead
  /// of a key/value waterfall, and the door into the station's carried mail.

  /// Section 24's `serve:` words, as a person would say them. The wire word is
  /// terse on purpose (250 bytes); a panel has room to say what it means.
  ///
  /// The words live in assets/lang/<code>/graph.json as `graph.service.<w>`;
  /// an unknown wire word is shown as itself. Resolved when a panel is built,
  /// never in paint.
  static String _serviceLabel(String w) {
    final key = 'graph.service.$w';
    final t = tr(key);
    return t == key ? w : t;
  }

  /// Measurement keys (section 15 telemetry, 14.3 source, 15.5.2 energy),
  /// named for reading.
  /// `graph.reading.<key>` in the lang files; an unknown key shows as itself.
  static String _readingLabel(String k) {
    final key = 'graph.reading.$k';
    final t = tr(key);
    return t == key ? k : t;
  }

  /// The bearer word as the legend names it, so the panel and the chips at the
  /// bottom of the graph agree.
  static String _bearerLabel(String b) {
    switch (b.toLowerCase()) {
      case 'ble':
        return 'BLE5';
      case 'lan':
        return 'LAN';
      case 'espnow':
        return 'ESP-NOW';
      case 'wifi':
        return 'WiFi';
      case 'lora':
        return 'LoRa';
      case 'vhf':
        return 'VHF';
      case 'uhf':
        return 'UHF';
      case 'hf':
        return 'HF';
      default:
        return b.toUpperCase();
    }
  }

  /// Every way this node can be reached, one chip each, coloured like the
  /// legend. A station is often reachable several ways at once and which ones
  /// is the first thing you want when deciding whether it is worth calling.
  Widget _reachRow(List<String> bearers) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final b in bearers)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            decoration: BoxDecoration(
              color: ifaceForBearer(b).color.withAlpha(38),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: ifaceForBearer(b).color.withAlpha(120)),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                    color: ifaceForBearer(b).color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 6),
              Text(_bearerLabel(b),
                  style: const TextStyle(
                      color: _gFg, fontSize: 12, fontWeight: FontWeight.w600)),
            ]),
          ),
      ],
    );
  }

  List<Widget> _xprsStats(RnsGraphNode n, Map<String, dynamic> m) {
    final bearer = (m['bearer'] ?? '').toString();
    final rssi = (m['rssi'] as num?)?.toInt() ?? 0;
    final uptime = (m['uptime'] ?? '').toString();
    final lifetime = (m['lifetime'] ?? '').toString();
    final mail = (m['mail'] as num?)?.toInt() ?? 0;
    final packets = (m['packets'] as num?)?.toInt() ?? 0;
    final dist = bearer == 'ble' && rssi != 0 ? bleDistanceEstimate(rssi) : '';
    final count = (m['count'] as num?)?.toInt() ?? 0;
    final reach = n.bearers.isNotEmpty
        ? n.bearers
        : (bearer.isNotEmpty ? [bearer] : const <String>[]);
    final readings = (m['readings'] as Map?)?.cast<String, dynamic>() ?? const {};
    return [
      // How to reach it, first: before what it holds or how long it has been
      // up, the question is whether you can talk to it at all, and by which
      // radio.
      if (reach.isNotEmpty) ...[
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(tr('graph.heading.reachable_over'),
              style: const TextStyle(
                  color: _gMuted,
                  fontSize: 11,
                  letterSpacing: 0.6,
                  fontWeight: FontWeight.w700)),
        ),
        _reachRow(reach),
        const SizedBox(height: 12),
      ],
      Wrap(spacing: 8, runSpacing: 8, children: [
        if (count > 0)
          _statTile(Icons.inventory_2_outlined, '$count', 'callsigns archived',
              color: _gGeo),
        if (dist.isNotEmpty)
          _statTile(Icons.social_distance_outlined, dist, 'away, roughly'),
        if (uptime.isNotEmpty)
          _statTile(Icons.timer_outlined, uptime, 'running now'),
        if (lifetime.isNotEmpty)
          _statTile(Icons.history, lifetime, 'total service',
              color: _gGeo),
        if (packets > 0)
          _statTile(Icons.graphic_eq, '$packets', 'packets heard'),
        if (m['firstSeen'] != null)
          _statTile(Icons.visibility_outlined, _ago(m['firstSeen']),
              'first heard'),
        if (mail > 0)
          _statTile(Icons.markunread_mailbox_outlined, '$mail',
              'mail carried', color: const Color(0xFFFFD54F)),
      ]),
      if (dist.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('distance is a rough estimate from signal ($rssi dBm)',
              style: const TextStyle(color: _gMuted, fontSize: 11)),
        ),
      // What it last measured. Shown as the station SAID it -- `14.2C`, not a
      // number this app decided the unit of (section 4.4).
      if (readings.isNotEmpty) ...[
        const SizedBox(height: 12),
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text(tr('graph.heading.last_reported'),
              style: const TextStyle(
                  color: _gMuted,
                  fontSize: 11,
                  letterSpacing: 0.6,
                  fontWeight: FontWeight.w700)),
        ),
        for (final e in readings.entries)
          _kv(_readingLabel(e.key), e.value.toString()),
      ],
      if (mail > 0) ...[
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            icon: const Icon(Icons.luggage_outlined, size: 18),
            label: Text(tr('graph.carried_mail', {'n': mail})),
            onPressed: () => _openCarriedMail(n),
          ),
        ),
      ],
      ..._xprsSig(m),
      ..._xprsHears(m),
      const SizedBox(height: 8),
    ];
  }

  /// What this station's signatures turned out to be (`docs/XPRS.md` §9.1).
  ///
  /// The verdict is the spool's, not this widget's: checking a signature is a
  /// curve operation and doing it here would be the same work again, on the
  /// isolate that draws. Absent means nothing of theirs has been judged yet,
  /// which is why this renders nothing rather than guessing "unsigned".
  ///
  /// A forgery is stated in full and never averaged away. Everything else is a
  /// quiet line, because an unsigned packet is ordinary — small stations and
  /// sensors do not sign, and §9.1 says a receiver must still accept them.
  List<Widget> _xprsSig(Map<String, dynamic> m) {
    final sig = (m['sig'] ?? '').toString();
    if (sig.isEmpty) return const [];
    final forged = (m['sigForged'] as num?)?.toInt() ?? 0;

    if (forged > 0) {
      return [
        const SizedBox(height: 12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFFF85149).withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: const Color(0xFFF85149)),
          ),
          child: Row(children: [
            const Icon(Icons.gpp_bad_outlined,
                size: 18, color: Color(0xFFF85149)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                forged == 1
                    ? 'A packet signed with this callsign did not match its key'
                    : '$forged packets signed with this callsign did not match '
                        'its key',
                style: const TextStyle(
                    color: Color(0xFFF85149),
                    fontSize: 12,
                    fontWeight: FontWeight.w600),
              ),
            ),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
              tr('graph.sig.forged'),
              style: const TextStyle(color: _gMuted, fontSize: 11)),
        ),
      ];
    }

    final (icon, label, colour) = switch (sig) {
      'verified' => (
          Icons.verified_user_outlined,
          tr('graph.sig.verified'),
          _gGeo
        ),
      'unverified' => (
          Icons.help_outline,
          tr('graph.sig.unverified'),
          _gMuted
        ),
      _ => (Icons.lock_open_outlined, tr('graph.sig.unsigned'), _gMuted),
    };
    return [
      const SizedBox(height: 10),
      Row(children: [
        Icon(icon, size: 15, color: colour),
        const SizedBox(width: 6),
        Text(label, style: TextStyle(color: colour, fontSize: 12)),
      ]),
    ];
  }

  /// Who this station says it can hear directly (`docs/XPRS.md` section
  /// 10.6.3), and whether we are on the list.
  ///
  /// Finding our own callsign here is the station telling us, on the air, that
  /// it can hear us — which is a different and much stronger statement than our
  /// hearing it. Section 10.6.4 asks a client to show that asymmetry rather
  /// than average it away: two stations listing each other can reach each
  /// other, one listing the other cannot.
  List<Widget> _xprsHears(Map<String, dynamic> m) {
    final raw = m['hears'];
    if (raw is! List || raw.isEmpty) return const [];
    final calls = raw.map((e) => e.toString().toUpperCase()).toList();
    final self =
        (ProfileService.instance.activeProfile?.wireCallsign ?? '').toUpperCase();
    final peers = (m['peers'] as num?)?.toInt() ?? calls.length;
    final more = peers > calls.length ? peers - calls.length : 0;
    return [
      const SizedBox(height: 12),
      Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Text(
            more > 0
                ? tr('graph.hears.partial', {'n': calls.length, 'of': peers})
                : tr('graph.hears'),
            style: const TextStyle(
                color: _gMuted,
                fontSize: 11,
                letterSpacing: 0.6,
                fontWeight: FontWeight.w700)),
      ),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final c in calls)
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: c == self && self.isNotEmpty
                    ? _gGeo.withValues(alpha: 0.18)
                    : Colors.white10,
                borderRadius: BorderRadius.circular(20),
                border: c == self && self.isNotEmpty
                    ? Border.all(color: _gGeo, width: 1)
                    : null,
              ),
              child: Text(
                c == self && self.isNotEmpty
                    ? '$c · ${tr('graph.hears.reachable')}'
                    : c,
                style: TextStyle(
                    color: c == self && self.isNotEmpty ? _gGeo : Colors.white70,
                    fontSize: 12,
                    fontWeight: c == self && self.isNotEmpty
                        ? FontWeight.w700
                        : FontWeight.w400),
              ),
            ),
          if (more > 0)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Text(tr('graph.hears.not_listed', {'n': more}),
                  style: const TextStyle(color: _gMuted, fontSize: 12)),
            ),
        ],
      ),
      if (self.isNotEmpty && !calls.contains(self))
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
              tr(more > 0
                  ? 'graph.hears.you_cut'
                  : 'graph.hears.one_way'),
              style: const TextStyle(color: _gMuted, fontSize: 11)),
        ),
    ];
  }

  /// Browse a station's custody store and take chosen messages with you.
  ///
  /// Two short dials rather than one held-open session: the first fetches the
  /// listing and closes politely, the second (on "Carry") sends the pull and
  /// receives the messages over the ordinary custody lane. Between the two the
  /// user can think as long as they like without holding the radio.
  Future<void> _openCarriedMail(RnsGraphNode n) async {
    final call = (n.meta['callsign'] ?? n.label).toString();
    final picked = <String>{};
    // Plain rows from the service facade — browsing a neighbour's store is a
    // transport act, so this screen asks MeshService for it rather than
    // dialling a session itself (docs/architecture.md section 1).
    List<Map<String, dynamic>>? entries;
    var phase = 0; // 0 fetching, 1 list, 2 unreachable, 3 pulling
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF161B22),
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        if (phase == 0) {
          unawaited(MeshService.instance.carriedBy(call).then((r) {
            if (!ctx.mounted) return;
            setSheet(() {
              // Only id-keyed entries can be pulled BY NAME; frames parked
              // before the XPRS port carry no id and deliver on their own.
              entries =
                  r?.where((e) => (e['am'] ?? '').toString().isNotEmpty).toList();
              phase = r == null ? 2 : 1;
            });
          }));
          phase = -1; // fetch in flight
        }
        Widget body;
        if (phase == -1 || phase == 3) {
          body = Padding(
            padding: const EdgeInsets.all(28),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 12),
              Text(phase == 3
                      ? tr('graph.mail.taking')
                      : tr('graph.mail.asking', {'call': call}),
                  style: const TextStyle(color: _gMuted)),
            ]),
          );
        } else if (phase == 2) {
          body = Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
                tr('graph.mail.unreachable', {'call': call}),
                style: const TextStyle(color: _gMuted, fontSize: 13)),
          );
        } else if ((entries ?? const []).isEmpty) {
          body = Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
                tr('graph.mail.nothing_pickable'),
                style: const TextStyle(color: _gMuted, fontSize: 13)),
          );
        } else {
          const urgNames = ['low', 'normal', 'high', 'urgent'];
          body = Column(mainAxisSize: MainAxisSize.min, children: [
            Flexible(
              child: ListView(shrinkWrap: true, children: [
                for (final e in entries!)
                  Builder(builder: (_) {
                  final am = (e['am'] ?? '').toString();
                  final urg = (e['urg'] as num?)?.toInt() ?? 1;
                  return CheckboxListTile(
                    dense: true,
                    value: picked.contains(am),
                    onChanged: (v) => setSheet(
                        () => v == true ? picked.add(am) : picked.remove(am)),
                    title: Text(tr('graph.mail.for', {'who': e['target'] ?? '?'}),
                        style: const TextStyle(color: _gFg, fontSize: 14)),
                    subtitle: Text(
                        '${e['len'] ?? 0} B · '
                        '${tr('graph.mail.parked', {'ago': _agoS((e['ageS'] as num?)?.toInt() ?? 0)})} · '
                        '${tr('graph.mail.urgency.${urgNames[urg.clamp(0, 3)]}')} · $am',
                        style:
                            const TextStyle(color: _gMuted, fontSize: 11.5)),
                    secondary: const Icon(Icons.mail_outline,
                        size: 18, color: _gSelf),
                  );
                  }),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  icon: const Icon(Icons.luggage_outlined, size: 18),
                  label: Text(picked.isEmpty
                      ? tr('graph.mail.pick')
                      : tr('graph.mail.carry', {'n': picked.length})),
                  onPressed: picked.isEmpty
                      ? null
                      : () async {
                          setSheet(() => phase = 3);
                          final ok = await MeshService.instance
                              .takeCustody(call, picked.toList());
                          if (!ctx.mounted) return;
                          Navigator.of(ctx).pop();
                          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                              SnackBar(
                                  content: Text(ok
                                      ? trn('graph.mail.took', picked.length)
                                      : tr('graph.mail.nothing_taken',
                                          {'call': call}))));
                        },
                ),
              ),
            ),
          ]);
        }
        return SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
              child: Row(children: [
                const Icon(Icons.markunread_mailbox_outlined,
                    size: 18, color: _gSelf),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(tr('graph.mail.title', {'call': call}),
                      style: const TextStyle(
                          color: _gFg,
                          fontSize: 16,
                          fontWeight: FontWeight.w700)),
                ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                    tr('graph.mail.envelopes'),
                    style: const TextStyle(color: _gMuted, fontSize: 11.5)),
              ),
            ),
            body,
          ]),
        );
      }),
    );
  }

  static String _agoS(int s) {
    if (s < 60) return tr('graph.ago', {'t': '${s}s'});
    if (s < 3600) return tr('graph.ago', {'t': '${s ~/ 60}m'});
    if (s < 86400) return tr('graph.ago', {'t': '${s ~/ 3600}h'});
    return tr('graph.ago', {'t': '${s ~/ 86400}d'});
  }

  String _shorten(String s, {int head = 10, int tail = 6}) {
    if (s.length <= head + tail + 1) return s;
    return tail > 0
        ? '${s.substring(0, head)}…${s.substring(s.length - tail)}'
        : s.substring(0, head);
  }

  String _ago(dynamic ms) {
    final v = (ms as num?)?.toInt() ?? 0;
    if (v == 0) return '—';
    final s = ((DateTime.now().millisecondsSinceEpoch - v) / 1000).floor();
    if (s < 60) return tr('graph.ago', {'t': '${s}s'});
    if (s < 3600) return tr('graph.ago', {'t': '${s ~/ 60}m'});
    if (s < 86400) return tr('graph.ago', {'t': '${s ~/ 3600}h'});
    return tr('graph.ago', {'t': '${s ~/ 86400}d'});
  }

  Widget _detailBody(RnsGraphNode n) {
    final m = n.meta;
    // Somebody a gateway brought in from another network is named by that
    // network (the core says its name in `role`), not as an XPRS station.
    final otherNet = (m['net'] ?? '').toString().isNotEmpty
        ? (m['role'] ?? '').toString()
        : '';
    final kindName = n.effectiveKind == 'self'
        ? tr('graph.kind.self')
        : otherNet.isNotEmpty
            ? otherNet
            : n.kind == 'xprs'
            ? tr('graph.kind.xprs')
            : n.effectiveKind == 'hub'
                ? tr('graph.kind.hub')
                : tr('graph.kind.peer');
    final call = (m['callsign'] ?? '').toString();
    // CAN WE NAME IT? That is the whole question, and the old gate asked two
    // others: `dm` is a Reticulum announce property that a station heard on a
    // radio never carries (the snapshot does not even emit the key for
    // kind:'xprs'), and `pubkey` is empty for any station whose key we have
    // never learned — which is most of them on the air. So the sheet for an
    // archiver two metres away offered no way to talk to it and said "No 1:1
    // messaging heard", while the code behind the button needs neither field:
    // a callsign IS the conversation id, and a plain 1:1 needs no key.
    final canMessage = n.kind != 'self' && n.isDevice && call.isNotEmpty;
    // Mail is keyed by the person, not the device: their npub when the announce
    // carried one, else the callsign (the Mail wapp resolves that through the
    // relay directory). Devices that are only an LXMF address have neither.
    final mailTarget = n.kind == 'self'
        ? ''
        : ((m['npub'] ?? '').toString().isNotEmpty
            ? (m['npub'] ?? '').toString()
            : (m['callsign'] ?? '').toString());
    final color = n.effectiveKind == 'self'
        ? _gSelf
        : n.effectiveKind == 'hub'
            ? _gHub
            : (n.xprs ? _gGeo : _gGeneric);
    final initial = n.label.isNotEmpty ? n.label.substring(0, 1).toUpperCase() : '?';
    final dmText = switch (n.dm) {
      'lxmf' => tr('graph.dm.lxmf'),
      'sf' => tr('graph.dm.sf'),
      'chat' => tr('graph.dm.chat'),
      _ => tr('graph.dm.none'),
    };
    return ListView(padding: const EdgeInsets.all(18), children: [
      // Header: avatar + name + kind + last seen.
      Row(children: [
        Container(
          width: 58,
          height: 58,
          decoration: BoxDecoration(
              color: color.withAlpha(38),
              shape: BoxShape.circle,
              border: Border.all(color: color, width: 2)),
          child: Center(
              child: Text(initial,
                  style: TextStyle(
                      color: color, fontSize: 25, fontWeight: FontWeight.w700))),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(n.label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    color: _gFg, fontSize: 20, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(kindName + (n.xprs && n.kind != 'xprs' ? ' · XPRS' : ''),
                style: const TextStyle(color: _gMuted, fontSize: 13)),
            // The way to it, in words: heard here, through a station, by
            // two gateways, or not known.
            if (_wayText(n).isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(_wayText(n),
                    style: const TextStyle(color: _gFg, fontSize: 14)),
              ),
            if (n.kind != 'self' && m['lastSeen'] != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(tr('graph.last_seen', {'ago': _ago(m['lastSeen'])}),
                    style: const TextStyle(color: _gMuted, fontSize: 12)),
              ),
          ]),
        ),
      ]),
      const SizedBox(height: 18),
      // Prominent Message button (or a reachability note when unreachable).
      if (canMessage || (n.kind != 'self' && mailTarget.isNotEmpty))
        Row(children: [
          // Opens the Chat wapp on a 1:1 with this callsign, creating the
          // thread if it does not exist yet.
          if (canMessage)
            Expanded(
              child: FilledButton.icon(
                icon: const Icon(Icons.chat_bubble_outline, size: 18),
                label: Text(tr('graph.action.message')),
                style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 13)),
                onPressed: () => _messagePeer(n),
              ),
            ),
          // Mail stands on its own target. It used to be nested inside the
          // messaging branch, so a device with a perfectly good npub got no
          // Mail button either, for a reason that had nothing to do with mail.
          if (mailTarget.isNotEmpty) ...[
            if (canMessage) const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.mail_outline, size: 18),
                label: Text(tr('graph.action.mail')),
                style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 13)),
                onPressed: () => _openMail(mailTarget),
              ),
            ),
          ],
        ])
      // Only for something we genuinely cannot address. A hub is not owed this
      // sentence: "no 1:1 messaging heard" is not a statement about a gateway.
      else if (n.kind != 'self' && n.effectiveKind != 'hub')
        Row(children: [
          const Icon(Icons.do_not_disturb_on, size: 15, color: _gMuted),
          const SizedBox(width: 6),
          Text(dmText, style: const TextStyle(color: _gMuted, fontSize: 13)),
        ]),
      // A XPRS peer has a full profile (name/pic/about + follow/mute + its
      // reticulum facts) — open the same page the NOSTR/Chat wapps show.
      if (n.xprs && n.kind != 'self') ...[
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            icon: const Icon(Icons.account_circle_outlined, size: 18),
            label: Text(tr('graph.action.profile')),
            onPressed: () => _openPeerProfile(n),
          ),
        ),
      ],
      const SizedBox(height: 16),
      if (n.effectiveKind == 'hub' && n.xprsMembers > 0)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              icon: const Icon(Icons.list, size: 16),
              label: Text(trn('graph.list_devices', n.xprsMembers)),
              onPressed: () {
                setState(() {
                  _panelHubId = n.id;
                  _expandedHubId = n.id;
                  _panel = _Panel.hubDevices;
                });
                _rebuildScene();
              },
            ),
          ),
        ),
      // Services this device ANSWERS. They read as buttons in a chip row, so
      // they get a heading that says what they are: facts, not actions.
      if (n.services.isNotEmpty) ...[
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text(tr('graph.heading.hosts'),
              style: const TextStyle(
                  color: _gMuted,
                  fontSize: 11,
                  letterSpacing: 0.6,
                  fontWeight: FontWeight.w700)),
        ),
        // Said as a person would say it. `archive` on the wire is an archiver
        // to a reader, and a panel has the room the packet does not.
        _chips([for (final w in n.services) _serviceLabel(w)]),
      ],
      // An XPRS station gets a compact, glanceable account instead of the key/
      // value waterfall: icon tiles (distance, service record, mail) and the
      // door into its carried mail. The generic rows below mostly duplicate it
      // (callsign = the title, hops = 1, via = the bearer tile) — skipped.
      if (n.kind == 'xprs') ..._xprsStats(n, m),
      if (n.kind != 'xprs') ...[
        if ((m['nickname'] ?? '').toString().isNotEmpty &&
            (m['nickname'] ?? '').toString().toUpperCase() !=
                (m['callsign'] ?? '').toString().toUpperCase())
          _kv(tr('graph.kv.nickname'), m['nickname'].toString()),
        if ((m['callsign'] ?? '').toString().isNotEmpty)
          _kv(tr('graph.kv.callsign'), m['callsign'].toString()),
        if ((m['role'] ?? '').toString().isNotEmpty)
          _kv(tr('graph.kv.role'), m['role'].toString()),
        if (m['caps'] is List && (m['caps'] as List).isNotEmpty)
          _kv(tr('graph.kv.caps'), (m['caps'] as List).join(', ')),
        if (n.kind != 'self') _kv(tr('graph.kv.hops'), '${n.hops}'),
        if (n.via.isNotEmpty) _kv(tr('graph.kv.via'), n.via),
        if (n.effectiveKind == 'hub' && n.xprsMembers > 0)
          _kv(tr('graph.kv.behind'), '${n.members}'),
        if (m['firstSeen'] != null) _kv(tr('graph.kv.first_seen'), _ago(m['firstSeen'])),
        // The two long identifiers are things you COPY (paste into Mail, into a
        // relay query) — printed raw they are just a wall of hex you cannot use.
        if (n.npub.isNotEmpty) _kvCopy('npub', n.npub),
        if (n.id.isNotEmpty) _kvCopy(tr('graph.kv.identity'), n.id),
      ],
    ]);
  }

  // Open (or start) the Chat conversation with a graph node, keyed by its
  // CALLSIGN (meta.callsign is on every XPRS node). The key the node announced
  // is the core's to use when Chat asks for a sealed message; this panel only
  // says who.
  /// Open a 1:1 with this device. The callsign is the whole address — no key,
  /// no LXMF destination (the `pubkey` argument this used to take was never
  /// read, and gating on it is what kept stations unreachable).
  void _messagePeer(RnsGraphNode n) {
    final call = ((n.meta['callsign'] ?? '') as Object).toString().trim();
    if (call.isEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(tr('graph.no_callsign'))));
      return;
    }
    _openChat(call, name: n.label.isNotEmpty ? n.label : call);
  }

  /// A key/value row whose value is a long identifier: monospace, wrapped, and
  /// with a copy button — the only way to get it off a touch screen.
  Widget _kvCopy(String k, String v) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(k.toUpperCase(),
                style: const TextStyle(
                    color: _gMuted,
                    fontSize: 11,
                    letterSpacing: 0.6,
                    fontWeight: FontWeight.w700)),
            const Spacer(),
            InkWell(
              onTap: () {
                Clipboard.setData(ClipboardData(text: v));
                ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                    SnackBar(content: Text('$k copied'), duration: const Duration(seconds: 1)));
              },
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                child: Icon(Icons.copy, size: 14, color: _gMuted),
              ),
            ),
          ]),
          SelectableText(v,
              style: const TextStyle(
                  color: _gFg, fontSize: 12, fontFamily: 'monospace')),
        ]),
      );

  Widget _chips(List<String> svcs) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Wrap(spacing: 4, runSpacing: 4, children: [
          for (final s in svcs)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: const Color(0x2258A6FF),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0x5558A6FF)),
              ),
              child: Text(s,
                  style: const TextStyle(color: _gSelf, fontSize: 11)),
            ),
        ]),
      );

  // Devices on a hub: tap a device → select + centre it on the graph.
  // A stable dedup key for a person: their npub (cross-device identity),
  // else their callsign, else their raw id.
  String _peerKey(RnsGraphNode n) {
    if (n.npub.isNotEmpty) return 'npub:${n.npub}';
    final call = (n.meta['callsign'] ?? '').toString();
    if (call.isNotEmpty) return 'call:${call.toUpperCase()}';
    return 'id:${n.id}';
  }

  // Collapse the same person heard from several identities/hubs into one row
  // (keeps the first, which is the best-labelled after sorting).
  List<RnsGraphNode> _dedupPeers(List<RnsGraphNode> src) {
    final seen = <String>{};
    final out = <RnsGraphNode>[];
    for (final n in src) {
      if (RnsService.instance.isMutedCallsign(
          (n.meta['callsign'] ?? '').toString())) {
        continue; // muted → hidden from the lists
      }
      if (seen.add(_peerKey(n))) out.add(n);
    }
    return out;
  }

  // Hubs a peer is reachable through NOW — the labels of every node sharing this
  // peer's key (same person on several identities → several hubs).
  List<String> _reachableViaFor(RnsGraphNode n) {
    final key = _peerKey(n);
    final labels = <String>{};
    for (final o in _allNodes) {
      if (_peerKey(o) != key) continue;
      final r = o.effectiveRelayer;
      if (r.isEmpty) continue;
      final hub = _allNodes.where((h) => h.id == r).firstOrNull;
      labels.add(hub != null ? hub.label : 'hub ${_shorten(r, head: 8, tail: 0)}');
    }
    return labels.toList()..sort();
  }

  // Open the shared full profile page for a XPRS peer (Follow / Message /
  // Mute + observed first-seen + reachable-via hubs).
  void _openPeerProfile(RnsGraphNode n) {
    // NO CALLSIGN, NO PROFILE. The fallback to `n.label` is how a bare
    // Reticulum destination came to open a page offering Follow and Chat: the
    // label is a shortened identity hash, and neither button could ever have
    // worked.
    final callsign = (n.meta['callsign'] ?? '').toString();
    if (callsign.isEmpty) return;
    final firstSeen = (n.meta['firstSeen'] as num?)?.toInt();
    widget.onOpenProfile
        ?.call(callsign, n.npub.isEmpty ? null : n.npub, firstSeen,
            _reachableViaFor(n));
  }

  // Other Reticulum devices (NomadNet / Sideband / generic) — NOT XPRS and
  // NOT hubs. From the badge's "N devices" line. (XPRS → its own list; hubs →
  // the hubs panel.)
  Widget _devicesBody() {
    _otherDevices = [
      for (final m in RnsService.instance.observedDevices())
        RnsGraphNode(m.cast<String, dynamic>())
    ];
    final peers = _dedupPeers(_otherDevices.toList()
      ..sort((a, b) {
        final am = a.dm.isNotEmpty, bm = b.dm.isNotEmpty;
        if (am != bm) return am ? -1 : 1; // messageable first
        return a.label.toLowerCase().compareTo(b.label.toLowerCase());
      }));
    if (peers.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
              tr('graph.empty.devices'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: _gMuted, fontSize: 13)),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 2),
      itemCount: peers.length,
      itemBuilder: (_, i) => _peerRow(peers[i]),
    );
  }

  Widget _hubDevicesBody(String hubId) {
    final peers =
        _allNodes
            .where((n) =>
                n.effectiveRelayer == hubId || n.waysIn.contains(hubId))
            .toList()
      ..sort((a, b) {
        // Messageable people first, then by name — so the useful rows are on top.
        if (a.xprs != b.xprs) return a.xprs ? -1 : 1;
        final am = a.dm.isNotEmpty, bm = b.dm.isNotEmpty;
        if (am != bm) return am ? -1 : 1;
        return a.label.toLowerCase().compareTo(b.label.toLowerCase());
      });
    if (peers.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
              tr('graph.empty.hub_peers'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: _gMuted, fontSize: 13)),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 2),
      itemCount: peers.length,
      itemBuilder: (_, i) => _peerRow(peers[i]),
    );
  }

  // Reachable XPRS devices, compact + one-tap to message. Opened from the
  // badge's "xprs" line.
  Widget _xprsDevicesBody() {
    // `n.xprs` used to mean "announces a service that is not LXMF", so this
    // list carried nameless destinations. `cls` is the core's verdict and is
    // empty for anything that is not one of ours.
    final peers = _dedupPeers(_allNodes
        .where((n) => n.kind != 'self' && n.isDevice)
        .toList()
      ..sort((a, b) {
        // Stations, then people; reachable before merely seen; then by name.
        if (a.cls != b.cls) return a.cls == 'user' ? 1 : -1;
        if (a.reachable != b.reachable) return a.reachable ? -1 : 1;
        return a.label.toLowerCase().compareTo(b.label.toLowerCase());
      }));
    if (peers.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(tr('graph.empty.xprs'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: _gMuted, fontSize: 13)),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 2),
      itemCount: peers.length,
      itemBuilder: (_, i) => _peerRow(peers[i]),
    );
  }

  // Bootstrap-hub manager.
  Widget _hubsBody() {
    return Column(children: [
      Expanded(
        child: _hubList.isEmpty
            ? Center(
                child: Text(tr('graph.empty.hubs'),
                    style: const TextStyle(color: _gMuted)))
            : ListView.builder(
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemCount: _hubList.length,
                itemBuilder: (_, i) {
                  final h = _hubList[i];
                  final ep = (h['endpoint'] ?? '').toString();
                  final on = h['connected'] == true;
                  return Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 6),
                    child: Row(children: [
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                            color: on ? _gGeo : _gGeneric,
                            shape: BoxShape.circle),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(ep,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      color: _gFg, fontSize: 13)),
                              Text(on ? 'connected' : 'offline',
                                  style: TextStyle(
                                      color: on ? _gGeo : _gMuted,
                                      fontSize: 11)),
                            ]),
                      ),
                      IconButton(
                        icon: Icon(on ? Icons.link_off : Icons.link, size: 18),
                        color: _gMuted,
                        tooltip: tr(on ? 'graph.hub.disconnect' : 'graph.hub.connect'),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => widget.onCommand({
                          'command': on ? 'hub_disconnect' : 'hub_connect',
                          'hub_endpoint': ep,
                        }),
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline, size: 18),
                        color: const Color(0xFFDA3633),
                        tooltip: tr('common.remove'),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => widget.onCommand(
                            {'command': 'hub_remove', 'hub_endpoint': ep}),
                      ),
                    ]),
                  );
                },
              ),
      ),
      const Divider(height: 1, color: _gBorder),
      Padding(
        padding: const EdgeInsets.all(12),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: _hubCtl,
              style: const TextStyle(color: _gFg, fontSize: 13),
              decoration: const InputDecoration(
                isDense: true,
                hintText: 'host:port',
                hintStyle: TextStyle(color: _gMuted, fontSize: 13),
                filled: true,
                fillColor: _gBg,
                contentPadding:
                    EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                border: OutlineInputBorder(borderSide: BorderSide.none),
              ),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: () {
              final ep = _hubCtl.text.trim();
              if (ep.isEmpty) return;
              widget.onCommand({'command': 'hub_add', 'hub_endpoint': ep});
              _hubCtl.clear();
            },
            child: Text(tr('common.add')),
          ),
        ]),
      ),
    ]);
  }

  // ── LXMF conversations (NomadNet / Sideband / group chats) ──
  // The list of open conversations, plus a way to start a new one / join a group
  // by pasting an LXMF address. Peers can be XPRS devices, NomadNet/Sideband
  // users, or LXMF distribution-group nodes — all interoperate over LXMF.
  // The People directory: who is out there and reachable. Messaging them
  // deep-links into the Chat wapp — no conversation UI lives here any more.
  Widget _chatsBody() => _peopleList();

  // THE PEOPLE: X1 callsigns, and nothing else.
  //
  // Which now has a consequence worth stating, because an operator will
  // otherwise look for themselves here and not find themselves: a licensed
  // amateur transmitting as CT1ABC classifies as a STATION, not a user
  // (xprsKindOf, XPRS.md 6.4.1). A licence says nothing about whether its
  // holder is a person or a mast, and guessing would be worse than saying
  // station, so they appear in the Stations list. The profile screen tells
  // them so when they set it.
  //
  // This asked "can this thing receive a 1:1 message" — which is true of every
  // NomadNet and Sideband peer on the network, and of a bare Reticulum
  // destination with no name at all. The screen listed `724d76c1` as a person
  // with a Follow button, and left out X1VCVM, who is one. A person here is a
  // device the core classified as a user (XPRS.md 3.1: `X1`).
  Widget _peopleList() {
    final peers = _dedupPeers(_allNodes
        .where((n) => n.kind != 'self' && n.cls == 'user')
        .toList()
      ..sort((a, b) {
        if (a.reachable != b.reachable) return a.reachable ? -1 : 1;
        return a.label.toLowerCase().compareTo(b.label.toLowerCase());
      }));
    if (peers.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: Text(
              tr('graph.empty.people'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: _gMuted, fontSize: 13)),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 2),
      itemCount: peers.length,
      itemBuilder: (_, i) => _peerRow(peers[i]),
    );
  }

  // One compact, tappable peer row.
  //  • XPRS peer → row opens its full PROFILE (avatar + a send shortcut);
  //  • other messageable peer (NomadNet/Sideband) → row opens a chat;
  //  • bare node/relay → row opens the graph detail.
  Widget _peerRow(RnsGraphNode p) {
    final pubkey = (p.meta['pubkey'] ?? '').toString();
    final canMsg = p.dm.isNotEmpty && pubkey.isNotEmpty;
    final color = p.xprs
        ? _gGeo
        : (p.dm.isNotEmpty ? _gSelf : _gGeneric);
    // A short tag telling the peer's network apart at a glance.
    final tag = p.xprs
        ? ''
        : p.services.contains('node')
            ? 'nomadnet'
            : p.dm.isNotEmpty
                ? 'lxmf'
                : (p.services.isNotEmpty ? p.services.first : '');
    // The picture the station announced (XPRS.md 6.3.2) first, then a NOSTR
    // kind-0 picture. A list row, not the canvas: nothing here runs per frame.
    final call = ((p.meta['callsign'] ?? '') as Object).toString().trim();
    final avatar = (p.xprs && call.isNotEmpty
            ? stationAvatarImage(call, px: 96)
            : null) ??
        ((p.xprs && p.npub.isNotEmpty) ? widget.avatarFor?.call(p.npub) : null);
    void onRowTap() {
      if (p.services.contains('node')) {
        // A NomadNet node → browse its pages.
        _openNodePage((p.meta['pubkey'] ?? '').toString(), p.label);
      } else if (p.xprs) {
        _openPeerProfile(p);
      } else if (canMsg) {
        _messagePeer(p);
      } else {
        setState(() {
          _selectedId = p.id;
          _panel = _Panel.detail;
        });
        _centerOn(p.id);
      }
    }

    final sub = _peerSubtitle(p);
    return InkWell(
      onTap: onRowTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        child: Row(children: [
          // Leading: profile avatar for a XPRS peer, else a status dot.
          if (avatar != null)
            CircleAvatar(radius: 15, backgroundImage: avatar)
          else
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Container(
                  width: 8,
                  height: 8,
                  decoration:
                      BoxDecoration(color: color, shape: BoxShape.circle)),
            ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Flexible(
                      child: Text(p.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: _gFg, fontSize: 13.5)),
                    ),
                    if (tag.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Text(tag,
                          style:
                              const TextStyle(color: _gMuted, fontSize: 10.5)),
                    ],
                  ]),
                  if (sub.isNotEmpty)
                    Text(sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: _gMuted, fontSize: 11)),
                ]),
          ),
          // One of ours: the row opens its sheet, where Message lives. A
          // device the row cannot act on gets a chevron.
          //
          // This used to draw a send icon with NO onTap for every row that
          // failed the old messaging gate — an affordance that looked live and
          // did nothing, on exactly the rows (stations heard on a radio) the
          // sheet also refused to message.
          if (p.isDevice)
            InkWell(
              onTap: () => _messagePeer(p),
              borderRadius: BorderRadius.circular(16),
              child: const Padding(
                padding: EdgeInsets.all(6),
                child: Icon(Icons.send, size: 17, color: _gSelf),
              ),
            )
          else
            const Padding(
              padding: EdgeInsets.all(6),
              child: Icon(Icons.chevron_right, size: 16, color: _gMuted),
            ),
        ]),
      ),
    );
  }

  // Row subtitle: how long ago we first heard the device + which hub(s) it's
  // reachable through (or "N hubs" when present on several bridges).
  String _peerSubtitle(RnsGraphNode p) {
    final parts = <String>[];
    if (p.firstSeenMs > 0) parts.add('first seen ${_ago(p.firstSeenMs)}');
    final relayers =
        p.relayers.isNotEmpty
            ? p.relayers
            : (p.effectiveRelayer.isEmpty
                ? const <String>[]
                : [p.effectiveRelayer]);
    if (relayers.length > 1) {
      parts.add('${relayers.length} hubs');
    } else if (relayers.length == 1) {
      parts.add(_hubLabel(relayers.first));
    }
    return parts.join('  ·  ');
  }

  // How this node is reached, as the core drew it: the stations it hangs
  // from, the bearers it is heard on here, or that no way is known.
  String _wayText(RnsGraphNode n) {
    if (n.kind == 'self' || n.anchorOf.isNotEmpty) return '';
    if (n.pathUnknown) return tr('graph.way.unknown');
    final ways = n.relayers.isNotEmpty
        ? n.relayers
        : [if (n.relayer.isNotEmpty) n.relayer];
    final names = [for (final r in ways) _hubLabel(r)];
    if (names.length > 1) {
      return tr('graph.way.heard_by', {'who': names.join(', ')});
    }
    if (names.length == 1) return tr('graph.way.through', {'who': names.first});
    if (n.links.isNotEmpty) {
      return tr('graph.way.here',
          {'on': [for (final b in n.links) _bearerLabel(b)].join(', ')});
    }
    return '';
  }

  // A relayer identity → a readable hub label (its graph node's label, else a
  // short hex).
  String _hubLabel(String relayerId) {
    if (relayerId.isEmpty) return '';
    final hub = _allNodes.where((n) => n.id == relayerId).firstOrNull;
    if (hub != null && hub.label.isNotEmpty) return hub.label;
    return 'hub ${_shorten(relayerId, head: 8, tail: 0)}';
  }

  // ── NomadNet page browser ──
  // Open a node's page browser at its index (fresh history).
  void _openNodePage(String pubHex, String label,
      {String path = '/page/index.mu'}) {
    _pageHistory.clear();
    _pagePub = pubHex;
    _pageLabel = label;
    _loadPage(path);
  }

  // Fetch [path] on the current node ([_pagePub]) and show it. [fields] carries
  // dynamic-page/chatroom input.
  void _loadPage(String path, {Map<String, String>? fields}) {
    final seq = ++_pageSeq;
    setState(() {
      _pagePath = path;
      _pageText = null;
      _pageErr = null;
      _panel = _Panel.page;
    });
    if (_pagePub.isEmpty) {
      setState(() => _pageErr = tr('graph.page.no_key'));
      return;
    }
    RnsService.instance
        .fetchNomadPage(_pagePub, path, fields: fields)
        .then((bytes) {
      if (!mounted || seq != _pageSeq) return;
      setState(() {
        if (bytes == null) {
          _pageErr = tr('graph.page.no_response', {'path': path});
        } else {
          try {
            _pageText = utf8.decode(bytes, allowMalformed: true);
          } catch (_) {
            _pageText = String.fromCharCodes(bytes);
          }
        }
      });
    });
  }

  // A micron link/submit was tapped. Navigate on the same node; a ":/path"
  // target is node-relative. Pushes the current path so in-page back works.
  void _onPageLink(String url, Map<String, String> fields) {
    if (url.isEmpty) return;
    var path = url.startsWith(':') ? url.substring(1) : url;
    // A "hash:/path" target points at a DIFFERENT node — not yet supported.
    if (RegExp(r'^[0-9a-fA-F]{16,}:').hasMatch(path)) {
      setState(() => _pageErr = tr('graph.page.no_cross_links'));
      return;
    }
    if (!path.startsWith('/')) path = '/$path';
    if (path != _pagePath) _pageHistory.add(_pagePath);
    _loadPage(path, fields: fields.isEmpty ? null : fields);
  }

  Widget _pageBody() {
    if (_pageErr != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.cloud_off, size: 34, color: _gMuted),
            const SizedBox(height: 12),
            Text(_pageErr!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: _gMuted, fontSize: 13)),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              icon: const Icon(Icons.refresh, size: 16),
              label: Text(tr('common.retry')),
              onPressed: () =>
                  _openNodePage(_pagePub, _pageLabel, path: _pagePath),
            ),
          ]),
        ),
      );
    }
    if (_pageText == null) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(
              width: 26,
              height: 26,
              child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(height: 14),
          Text(tr('graph.page.loading', {'path': _pagePath}),
              style: const TextStyle(color: _gMuted, fontSize: 13)),
        ]),
      );
    }
    // A thin path/toggle bar, then the rendered micron (or raw source).
    return Column(children: [
      Container(
        padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
        color: const Color(0x11FFFFFF),
        child: Row(children: [
          Expanded(
            child: Text(_pagePath,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    color: _gMuted, fontSize: 11, fontFamily: 'monospace')),
          ),
          InkWell(
            onTap: () => setState(() => _pageSource = !_pageSource),
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Text(_pageSource ? 'rendered' : 'source',
                  style: const TextStyle(color: _gSelf, fontSize: 11.5)),
            ),
          ),
        ]),
      ),
      Expanded(
        child: _pageSource
            ? ListView(padding: const EdgeInsets.all(14), children: [
                SelectableText(_pageText!,
                    style: const TextStyle(
                        color: _gFg,
                        fontSize: 12.5,
                        fontFamily: 'monospace',
                        height: 1.4)),
              ])
            : MicronView(_pageText!, onLink: _onPageLink),
      ),
    ]);
  }


  Widget _settingsBody() {
    final d = widget.data.value ?? const {};
    final passive = d['passive'] == true;
    final stats = (d['stats'] as Map?)?.cast<String, dynamic>() ?? const {};
    final total = (stats['total'] as num?)?.toInt() ?? 0;
    final seen24h = (stats['seen24h'] as num?)?.toInt() ?? 0;
    final oldest = (stats['oldest'] as num?)?.toInt() ?? 0;
    final live = (d['observed'] as num?)?.toInt() ?? _allNodes.length;
    final online = (d['online'] as num?)?.toInt() ?? 0;
    final lxmfReach = (d['lxmfReachable'] as num?)?.toInt() ?? 0;
    String date(int ms) {
      if (ms <= 0) return '—';
      final t = DateTime.fromMillisecondsSinceEpoch(ms);
      String two(int v) => v.toString().padLeft(2, '0');
      return '${t.year}-${two(t.month)}-${two(t.day)}';
    }

    Widget stat(String label, String value, {Color? color}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                    child: Text(label,
                        style: const TextStyle(color: _gMuted, fontSize: 15))),
                const SizedBox(width: 12),
                Text(value,
                    style: TextStyle(
                        color: color ?? _gFg,
                        fontSize: 16,
                        fontWeight: FontWeight.w600)),
              ]),
        );

    // TWO BLOCKS, AND THE DIFFERENCE BETWEEN THEM IS THE WHOLE POINT.
    //
    // Everything here used to be one list under one heading, so a Reticulum
    // -wide figure ("Live now 914") sat directly beneath a count of our own
    // devices and read as the same kind of thing. Worse, "Running XPRS"
    // answered a different question from the map beside it — 715 against six —
    // because the stored column asked "announces one of our service hashes"
    // and the map asked "can I name it".
    int at(String group, String field) {
      final g = _counts[group];
      if (g is Map && g[field] is int) return g[field] as int;
      return 0;
    }

    // Only who is active is listed here (owner, 2027-01-01). "Seen all time"
    // (936 on a phone ten days old) and "running XPRS, but unnamed" (515)
    // stood under this heading and read as hundreds of XPRS devices.
    return ListView(padding: const EdgeInsets.all(14), children: [
      Text(tr('graph.stats.xprs_devices'),
          style: const TextStyle(color: _gMuted, fontSize: 12, letterSpacing: 0.5)),
      const SizedBox(height: 4),
      stat(tr('graph.stats.reachable'), '${at('devices', 'reachable')}', color: _gGeo),
      stat(tr('graph.stats.heard'), '${at('devices', 'seen')}'),
      stat(tr('graph.stats.people'), tr('graph.stats.of', {'a': at('users', 'reachable'), 'b': at('users', 'seen')})),
      stat(tr('graph.stats.stations'), tr('graph.stats.of', {'a': at('stations', 'reachable'), 'b': at('stations', 'seen')})),
      const SizedBox(height: 4),
      Text(
          tr('graph.stats.ours_help'),
          style: const TextStyle(color: _gMuted, fontSize: 13)),
      const Divider(color: _gBorder, height: 28),
      Text(tr('graph.stats.reticulum'),
          style: const TextStyle(color: _gMuted, fontSize: 12, letterSpacing: 0.5)),
      const SizedBox(height: 4),
      stat(tr('graph.stats.nodes_all'), '$total'),
      stat(tr('graph.stats.active_24h'), '$seen24h'),
      stat(tr('graph.stats.live'), '$live'),
      stat(tr('graph.stats.online'), '$online'),
      stat(tr('graph.stats.lxmf'), '$lxmfReach'),
      stat(tr('graph.stats.first_seen'), date(oldest)),
      const SizedBox(height: 4),
      Text(
          tr('graph.stats.others_help'),
          style: const TextStyle(color: _gMuted, fontSize: 13)),
      const Divider(color: _gBorder, height: 28),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(tr('graph.passive'),
            style: const TextStyle(color: _gFg, fontSize: 14)),
        subtitle: Text(
            tr('graph.passive.help'),
            style: const TextStyle(color: _gMuted, fontSize: 12)),
        value: passive,
        onChanged: (v) =>
            widget.onCommand({'command': 'apply_settings', 'passive': v}),
      ),
    ]);
  }
}

// ── Backdrop ───────────────────────────────────────────────────────────────
// Static starfield + faint polar grid (ported from graph3d's mesh_demo).
class _GraphBackdropPainter extends CustomPainter {
  const _GraphBackdropPainter();

  static ui.Picture? _picture;
  static Size _pictureSize = Size.zero;

  static ui.Picture _record(Size size) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);

    // Deep-space wash: barely-blue at the top fading to black.
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(size.width / 2, 0),
          Offset(size.width / 2, size.height),
          const <Color>[Color(0xFF06141B), Color(0xFF020408)],
        ),
    );

    // Stars: three brightness tiers, deterministic.
    var state = 0x9E3779B9;
    double next() {
      state ^= state << 13;
      state ^= state >>> 17;
      state ^= state << 5;
      return (state & 0xFFFFFF) / 0xFFFFFF;
    }

    final star = Paint();
    for (var i = 0; i < 260; i++) {
      final x = next() * size.width;
      final y = next() * size.height;
      final tier = next();
      if (tier > 0.92) {
        star.color = const Color(0xB0CFF6FF);
        canvas.drawCircle(Offset(x, y), 1.4, star);
      } else if (tier > 0.7) {
        star.color = const Color(0x66A9D8E6);
        canvas.drawCircle(Offset(x, y), 1.0, star);
      } else {
        star.color = const Color(0x3370A5B8);
        canvas.drawCircle(Offset(x, y), 0.7, star);
      }
    }

    // A faint polar grid low in the frame: the "floor" of the scene.
    final grid = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = const Color(0x1230C8D8);
    final centre = Offset(size.width / 2, size.height * 0.58);
    for (var ring = 1; ring <= 6; ring++) {
      canvas.drawOval(
        Rect.fromCenter(
          center: centre,
          width: size.width * 0.28 * ring,
          height: size.width * 0.1 * ring,
        ),
        grid,
      );
    }
    for (var spoke = 0; spoke < 12; spoke++) {
      final angle = spoke * pi / 6;
      canvas.drawLine(
        centre,
        centre +
            Offset(
              cos(angle) * size.width * 0.9,
              sin(angle) * size.width * 0.32,
            ),
        grid,
      );
    }

    return recorder.endRecording();
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (_picture == null || _pictureSize != size) {
      _picture = _record(size);
      _pictureSize = size;
    }
    canvas.drawPicture(_picture!);
  }

  @override
  bool shouldRepaint(_GraphBackdropPainter oldDelegate) => false;
}

// ── _WappPageState integration ─────────────────────────────────────────────
extension _WappGraphExt on _WappPageState {
  /// Full-bleed native graph screen for a `$type:"graph"` group.
  Widget _buildGraphScreen(GeoUiBlock screen, GeoUiBlock group,
      {double bottomInset = 0, Widget? extraControl}) {
    return _GraphView(
      key: const ValueKey('wapp-graph'),
      bottomInset: bottomInset,
      extraControl: extraControl,
      data: _graphData,
      hubs: _graphHubs,
      onCommand: (cmd) {
        _engine.sendMessage(jsonEncode(cmd));
        _engine.handleEvent();
        _drainOutbox();
      },
      onPanelNav: (title, back) {
        if (!mounted) return;
        setState(() {
          _graphPanelTitle = title;
          _graphPanelBack = back;
        });
      },
      onOpenProfile: (callsign, npub, firstSeenMs, reachableVia) =>
          _openReticulumProfile(
        callsign: callsign,
        npub: npub,
        firstSeenMs: firstSeenMs,
        reachableVia: reachableVia,
      ),
      avatarFor: (npub) {
        final hex = RnsService.instance.nostrHexFromNpub(npub);
        if (hex == null) return null;
        final pic = RnsService.instance.nostrProfile(hex)['pic'] ?? '';
        if (pic.isEmpty) return null;
        return pic.startsWith('http')
            ? NetworkImage(pic)
            : _imageForPicture(pic);
      },
    );
  }
}
