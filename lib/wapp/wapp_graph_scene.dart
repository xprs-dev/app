// Scene assembly for the reticulum wapp's 3D network graph: turns the wapp's
// `ui.graph.set` {nodes,edges} snapshot into a graph3d scene — node parsing,
// interface classification, uplink grouping, orb styling, ego layout. Pure
// data + math, no widgets, so it is unit-testable and keeps wapp_graph.dart
// (a part of wapp_page.dart) free of extra imports.
//
// The point of the whole view: show WHAT is connected to this device and
// FROM WHERE. The snapshot alone can't say — a hub floods hundreds of cached
// announces at us and most arrive with no relayer (the transport path table
// only records a nextHop for destinations it routed), so naively every
// remote node looks like a direct neighbour and the graph collapses into an
// unreadable starburst. What every announce DOES carry is `via`: the local
// connection it arrived through ('tcp:host:port', 'lan', 'ble'). So the view
// groups by uplink: the hops==1 node heard on a tcp connection anchors it,
// everything else heard on that connection clusters behind the anchor, and
// the overview is self + one orb per uplink + true local peers.

import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart' show Colors;
import 'package:graph3d/graph3d.dart';
import 'package:vector_math/vector_math_64.dart' show Quaternion, Vector3;

import '../services/reticulum/rns_iface_kind.dart';
import '../services/i18n/core_i18n.dart';

/// The network a device is reached over, grouped the way a person thinks
/// about them: LAN and WiFi are one local network, TCP and UDP are both just
/// "the internet". The palette is the graph's primary code — blue, green,
/// yellow, purple and red, far apart on a dark background. LoRa and packet
/// radio are not carried by the Dart stack yet; their chips render dimmed.
enum RnsIface {
  ble('BLE5', Color(0xFF4FC3F7)),
  lanWifi('LAN/WiFi', Color(0xFF66BB6A)),
  internet('Reticulum', Color(0xFFFFD54F)),
  lora('LoRa', Color(0xFFB388FF), forwardLooking: true),
  radio('Radio', Color(0xFFFF5252), forwardLooking: true);

  const RnsIface(this.label, this.color, {this.forwardLooking = false});

  final String label;
  final Color color;

  /// A bearer XPRS specifies but this build cannot carry traffic on yet. The
  /// legend still lists it, dimmed, rather than hiding it -- an absent chip
  /// reads as "no such thing", a dim one as "nothing here right now".
  final bool forwardLooking;
}

/// The bearer word the wire uses (`ble`, `lan`, `espnow`, `lora`, `vhf`...)
/// mapped onto the network the legend groups by. ESP-NOW and WiFi are both
/// carried on the same radio as the LAN as far as a person reading the graph
/// is concerned; LoRa, VHF/UHF/HF are their own things.
RnsIface ifaceForBearer(String bearer) {
  switch (bearer.toLowerCase()) {
    case 'ble':
      return RnsIface.ble;
    case 'lan':
    case 'wifi':
    case 'espnow':
      return RnsIface.lanWifi;
    case 'lora':
      return RnsIface.lora;
    case 'vhf':
    case 'uhf':
    case 'hf':
      return RnsIface.radio;
    default:
      return RnsIface.internet;
  }
}

/// Classify a node's `via` tag (the local interface its announce arrived on:
/// 'lan', 'ble', 'ble5', 'tcp:host:port', 'wfd…'). An empty via — the
/// synthesized self node or a hub we route through but never heard announce —
/// falls back to its relayer's network, else the internet (bootstrap hubs are
/// TCP endpoints today).
RnsIface classifyVia(String via, {RnsIface? relayerIface}) {
  // The rule itself lives in rns_iface_kind.dart, because the Chat wapp asks
  // the same question ("is this device reachable without the internet?") and
  // two copies of it is exactly how a device ended up on the graph and missing
  // from the nearby list. This function owns only the mapping to a colour.
  switch (rnsIfaceKind(via)) {
    case 'ble':
      return RnsIface.ble;
    case 'lan':
      return RnsIface.lanWifi;
    case 'lora':
      return RnsIface.lora;
    case 'radio':
      return RnsIface.radio;
    case 'internet':
      return RnsIface.internet;
    default:
      return relayerIface ?? RnsIface.internet;
  }
}

/// One node of the observed-network snapshot (see RnsService.graphSnapshot).
class RnsGraphNode {
  final String id;
  final String label;
  final String kind; // self | hub | leaf (as the snapshot saw it)
  final bool xprs;
  final String relayer;
  final List<String> services;
  final int hops;
  final String via;
  final Map<String, dynamic> meta;
  final int childCount;
  // 1:1 reachability hint from the host: 'lxmf' | 'sf' | 'chat' | ''.
  final String dm;
  final String npub;
  final int firstSeenMs;
  final List<String> relayers;

  /// Every bearer this node is reachable on right now, freshest first, as the
  /// host resolved it (`meta.bearers`). Usually one; a dongle on BLE5 and
  /// ESP-NOW, or a phone on the LAN that is also advertising, has several, and
  /// [iface] can only ever name the newest of them.
  final List<String> bearers;

  /// The local bearers this node is heard on FIRST-HAND (`meta.links`): a
  /// line from here for each. Empty for a node reached through another.
  final List<String> links;

  /// The core knows no way to it (`meta.path` is `unknown`): heard neither
  /// first-hand nor through a station it can name.
  final bool pathUnknown;

  /// The networks a line is drawn for, in the legend's order: one per local
  /// bearer heard first-hand, else the one network of [iface].
  List<RnsIface> get lineIfaces {
    if (links.isEmpty) return [iface];
    final set = {for (final b in links) ifaceForBearer(b)};
    return [
      for (final i in RnsIface.values)
        if (set.contains(i)) i,
    ];
  }

  /// Everybody this node hangs from on the canvas: [effectiveRelayer] first,
  /// then the others of [relayers] (a node two gateways hear).
  List<String> waysIn = const [];

  /// What [regroupByUplink] made of a synthesized anchor: `unknown` (the
  /// nodes the core knows no way to) or `shared` (the many nodes two
  /// gateways both hear), empty for a real node.
  String anchorOf = '';

  /// Those bearers as networks the legend groups by, deduplicated.
  Set<RnsIface> get ifaces => bearers.isEmpty
      ? {iface}
      : {for (final b in bearers) ifaceForBearer(b)};

  /// What the CORE decided this is: `user` (X1, a person), `station`
  /// (X3), `bot` (X2), `device` (X4 equipment), or empty for a hub and
  /// for anything that is not one of ours. Read, never derived — the screen
  /// used to guess it from the first two characters of a label.
  final String cls;

  /// `fixed` or `movable` for a station, empty otherwise.
  final String mobility;

  /// Whether the core can reach it right now, as against merely having seen it.
  final bool reachable;

  /// True when this is one of ours: a named XPRS device.
  bool get isDevice => cls.isNotEmpty;

  /// How many XPRS devices are clustered behind this anchor. [members] counts
  /// every node for the layout; this counts the ones a person cares about.
  int xprsMembers = 0;

  /// The network this node is reached over — resolved after parsing.
  RnsIface iface = RnsIface.internet;

  /// Who this node actually sits behind on the canvas. Starts as the
  /// snapshot's relayer; [regroupByUplink] fills it in from the shared `via`
  /// connection when the snapshot left it empty. Empty = a true direct peer.
  String effectiveRelayer = '';

  /// Promoted to an uplink anchor by [regroupByUplink]: the direct node a
  /// whole connection's worth of remote announces clusters behind.
  bool promotedHub = false;

  /// Members clustered behind this node (snapshot children + regrouped).
  int members = 0;

  /// How the view treats this node, after regrouping.
  String get effectiveKind => kind == 'self'
      ? 'self'
      : (kind == 'hub' || promotedHub)
          ? 'hub'
          : 'leaf';

  RnsGraphNode(Map<String, dynamic> m)
      : id = (m['id'] ?? '').toString(),
        label = (m['label'] ?? m['id'] ?? '').toString(),
        kind = (m['kind'] ?? 'leaf').toString(),
        dm = (m['dm'] ?? '').toString(),
        npub = ((m['meta'] as Map?)?['npub'] ?? '').toString(),
        xprs = m['xprs'] == true,
        relayer = (m['relayer'] ?? '').toString(),
        cls = (m['class'] ?? '').toString(),
        mobility = (m['mobility'] ?? '').toString(),
        reachable = ((m['meta'] as Map?)?['reachable'] ?? false) == true,
        services =
            (m['services'] as List?)?.map((e) => e.toString()).toList() ??
                const [],
        hops = (m['hops'] as num?)?.toInt() ?? 0,
        via = (m['via'] ?? '').toString(),
        meta = (m['meta'] as Map?)?.cast<String, dynamic>() ?? const {},
        firstSeenMs = ((m['meta'] as Map?)?['firstSeen'] as num?)?.toInt() ?? 0,
        relayers = ((m['meta'] as Map?)?['relayers'] as List?)
                ?.map((e) => e.toString())
                .toList() ??
            const [],
        bearers = ((m['meta'] as Map?)?['bearers'] as List?)
                ?.map((e) => e.toString())
                .where((e) => e.isNotEmpty)
                .toList() ??
            const [],
        links = ((m['meta'] as Map?)?['links'] as List?)
                ?.map((e) => e.toString())
                .where((e) => e.isNotEmpty)
                .toList() ??
            const [],
        pathUnknown = (m['meta'] as Map?)?['path'] == 'unknown',
        childCount = ((m['meta'] as Map?)?['children'] as num?)?.toInt() ?? 0 {
    effectiveRelayer = relayer;
    members = childCount;
  }

  /// A synthesized anchor that is not a connection: the nodes with no known
  /// way (`unknown`), or the nodes two gateways have in common (`shared`).
  RnsGraphNode.group(this.id, this.label, this.anchorOf,
      {this.relayers = const []})
      : kind = 'hub',
        dm = '',
        npub = '',
        xprs = false,
        cls = '',
        mobility = '',
        reachable = false,
        relayer = relayers.isEmpty ? '' : relayers.first,
        services = const [],
        hops = 1,
        via = '',
        meta = const {},
        firstSeenMs = 0,
        bearers = const [],
        links = const [],
        pathUnknown = false,
        childCount = 0 {
    effectiveRelayer = relayer;
  }

  /// A synthesized uplink anchor for a connection whose direct peer we never
  /// heard announce (e.g. the hub only forwards). Keyed by the via string so
  /// it keeps its identity — and any expansion state — across snapshots.
  RnsGraphNode.uplink(String viaTag)
      : id = 'uplink:$viaTag',
        label = uplinkLabel(viaTag),
        kind = 'hub',
        dm = '',
        npub = '',
        xprs = false,
        cls = '', // infrastructure is never one of ours
        mobility = '',
        reachable = true,
        relayer = '',
        services = const [],
        hops = 1,
        via = viaTag,
        meta = const {},
        firstSeenMs = 0,
        relayers = const [],
        bearers = const [],
        links = const [],
        pathUnknown = false,
        childCount = 0;
}

/// The id of the anchor that holds the nodes the core knows no way to.
const String kUnknownPathId = 'unknown:path';

/// A cluster of at most this many is drawn open: a gateway with a dozen
/// nodes needs no tap to show them. Larger ones fold behind their count.
const int kOpenCluster = 12;

/// At most this many nodes of open clusters on the canvas at once; past it
/// the remaining clusters stay folded until tapped.
const int kOpenBudget = 120;

/// 'tcp:use.inertia.chat:4242' → 'use.inertia.chat' — the readable name of a
/// connection when no announce named its far end.
String uplinkLabel(String via) {
  final parts = via.split(':');
  return parts.length >= 2 ? parts[1] : via;
}

/// Resolve every node's network, letting empty-via nodes inherit from their
/// relayer.
void resolveIfaces(List<RnsGraphNode> nodes) {
  final byId = {for (final n in nodes) n.id: n};
  for (final n in nodes) {
    n.iface = classifyVia(n.via);
  }
  for (final n in nodes) {
    if (n.via.isEmpty && n.relayer.isNotEmpty) {
      final relay = byId[n.relayer];
      if (relay != null) n.iface = relay.iface;
    }
  }
}

/// Group the flood behind its uplinks. Remote nodes (hops > 1) whose snapshot
/// relayer is empty cluster behind the direct (hops == 1) node heard on the
/// same point-to-point connection — its `via` names the connection. Local
/// broadcast networks (lan/ble) have no single far end, so their nodes are
/// left as they came. Returns the full node list, plus a synthesized anchor
/// per connection that had remote nodes but no direct peer to anchor them.
///
/// Call AFTER [resolveIfaces]; mutates effectiveRelayer/promotedHub/members.
List<RnsGraphNode> regroupByUplink(List<RnsGraphNode> nodes) {
  bool pointToPoint(String via) =>
      via.startsWith('tcp') || via.startsWith('udp');

  // One anchor per connection: prefer the snapshot's own hub for that via,
  // else the direct node with the most to say for itself (a relay, then the
  // most services), else synthesize.
  final anchorByVia = <String, RnsGraphNode>{};
  for (final n in nodes) {
    if (n.hops != 1 || !pointToPoint(n.via)) continue;
    final current = anchorByVia[n.via];
    if (current == null || _anchorRank(n) > _anchorRank(current)) {
      anchorByVia[n.via] = n;
    }
  }

  final out = List<RnsGraphNode>.from(nodes);
  final needAnchor = <String>{};
  for (final n in nodes) {
    if (n.effectiveRelayer.isNotEmpty) continue; // snapshot already knew
    if (n.effectiveKind != 'leaf') continue;
    if (n.hops <= 1 || !pointToPoint(n.via)) continue;
    final anchor = anchorByVia[n.via];
    if (anchor != null) {
      n.effectiveRelayer = anchor.id;
    } else {
      n.effectiveRelayer = 'uplink:${n.via}';
      needAnchor.add(n.via);
    }
  }
  for (final via in needAnchor) {
    final synth = RnsGraphNode.uplink(via)..iface = classifyVia(via);
    anchorByVia[via] = synth;
    out.add(synth);
  }

  // THE WAY TO EACH (2027-01-01). The core says who each node hangs from
  // (`relayer`, and every gateway that hears it in `relayers`), and which
  // ones it knows no way to. Two things are made of that here:
  //
  //  - the nodes with no known way gather behind one anchor that says so,
  //    instead of each getting a line from here that nobody measured;
  //  - a node two gateways hear keeps a line to each. When a pair has many
  //    in common they fold behind one orb between the two, like any cluster.
  final present = {for (final n in out) n.id};
  final unknown = [
    for (final n in out)
      if (n.pathUnknown && n.effectiveRelayer.isEmpty && n.kind != 'self') n,
  ];
  if (unknown.isNotEmpty) {
    for (final n in unknown) {
      n.effectiveRelayer = kUnknownPathId;
    }
    out.add(RnsGraphNode.group(
        kUnknownPathId, tr('graph.way.unknown'), 'unknown')
      ..iface = RnsIface.internet);
  }
  final sharedBy = <String, List<RnsGraphNode>>{};
  for (final n in out) {
    if (n.anchorOf.isNotEmpty) continue;
    final ways = <String>[
      for (final r in n.relayers)
        if (present.contains(r) && r != n.id) r,
    ];
    if (ways.length < 2 || !ways.contains(n.effectiveRelayer)) {
      n.waysIn =
          n.effectiveRelayer.isEmpty ? const [] : [n.effectiveRelayer];
      continue;
    }
    n.waysIn = [
      n.effectiveRelayer,
      for (final r in ways)
        if (r != n.effectiveRelayer) r,
    ];
    final pair = [...ways]..sort();
    sharedBy.putIfAbsent(pair.join('|'), () => []).add(n);
  }
  sharedBy.forEach((key, list) {
    if (list.length <= kOpenCluster) return;
    final ways = key.split('|');
    final byId = {for (final n in out) n.id: n};
    final anchor = RnsGraphNode.group(
        'shared:$key', tr('graph.way.common_title'), 'shared',
        relayers: ways)
      ..iface = byId[ways.first]?.iface ?? RnsIface.radio
      ..waysIn = ways;
    out.add(anchor);
    for (final n in list) {
      n.effectiveRelayer = anchor.id;
      n.waysIn = [anchor.id];
    }
  });

  // Promote anchors and count each one's clustered members.
  //
  // XPRS devices only: the badge on a hub answers "how many of MY people are
  // behind it", and counting every Reticulum destination made that badge read
  // 119 on a screen whose subject is the six devices running this software.
  //
  // TWO counts, because they answer two questions. Whether an anchor is a hub
  // at all is structural — it is a hub if things hang off it, XPRS or not, and
  // counting only ours would leave a gateway drawn as a leaf. What its BADGE
  // says is "how many of my devices are behind it", which is the count a
  // reader of this screen wants and the one that used to read 119.
  final memberCount = <String, int>{};
  final deviceCount = <String, int>{};
  for (final n in out) {
    if (n.effectiveRelayer.isEmpty) continue;
    // Every station a node hangs from counts it: a second gateway hears it
    // as much as the first, and is an anchor for it.
    final ways = n.waysIn.isEmpty ? [n.effectiveRelayer] : n.waysIn;
    for (final w in ways) {
      memberCount[w] = (memberCount[w] ?? 0) + 1;
      if (n.isDevice) deviceCount[w] = (deviceCount[w] ?? 0) + 1;
    }
  }
  final byId = {for (final n in out) n.id: n};
  memberCount.forEach((id, count) {
    final anchor = byId[id];
    if (anchor == null) return;
    // `members` is STRUCTURE — how many nodes are clustered here. The layout
    // cones them behind the anchor by it, so it counts everything.
    anchor.members = math.max(anchor.childCount, count);
    // `xprsMembers` is what a reader is told: how many of OUR devices are
    // behind this gateway. The badge used to show the structural number, so a
    // hub wore "119" on a screen about six devices.
    anchor.xprsMembers = math.max(anchor.childCount, deviceCount[id] ?? 0);
    if (anchor.effectiveKind == 'leaf') anchor.promotedHub = true;
  });
  return out;
}

int _anchorRank(RnsGraphNode n) {
  var rank = 0;
  if (n.kind == 'hub') rank += 100;
  if (n.services.contains('relay')) rank += 10;
  rank += n.services.length;
  return rank;
}

// Ego-layout shells (world units; graph3d's own scale reference is a
// 120-wide card, orbs 17-46).
const double kPeerShell = 620; // direct neighbours
const double kHubShell = 1300; // uplink anchors / relayers
const double kHopSpacing = 340; // extra radius per hop behind an anchor

/// Screen pixels between two lines that join the same two nodes.
const double kParallelGapPx = 6;

/// The projected core radius below which a label is not worth drawing at all.
/// This is a floor on absurdity — "is this orb even a dot" — NOT the density
/// control. What keeps the view readable is the painter's screen-space
/// de-collision pass (placeLabels), which measures the pixels the text
/// actually eats; a threshold on orb size never could.
const double kRnsLabelFloorPx = 3.0;

/// Peers per concentric sub-shell before a new ring starts.
const int kPeersPerRing = 9;

/// World units of arc each peer wants for itself. NOTE: growing the shells
/// uniformly does NOTHING on screen — the camera auto-fits the scene radius,
/// so a bigger sphere is framed from further away and projects identically.
/// This exists to keep the peer ring's spacing sane *relative* to the hub
/// shell as the mix changes, not to de-crowd by itself.
const double kPeerArc = 210;

/// Hub elevations, in radians off the equator: ±19°, ±33°. Index 0 stays on
/// the equator so the primary anchor sits where it always did.
const List<double> kHubTilts = <double>[
  0.0, 0.34, -0.34, 0.58, -0.58, 0.22, -0.22,
];

/// Shell radius for [count] peers sharing [sweep] radians of azimuth. Capped,
/// or a 200-peer interface would push the ring out until the hub shell became
/// a dot in the middle.
double peerShellFor(int count, double sweep) {
  // Bucketed by fours: a shell that resized on every arrival would make the
  // whole ring breathe in and out as devices announce.
  final bucket = ((count + 3) ~/ 4) * 4;
  final wanted = kPeerArc * bucket / math.max(sweep, 0.6);
  return wanted.clamp(kPeerShell, kPeerShell * 2.2);
}



/// Which nodes are on the canvas: self, every uplink anchor and true direct
/// peer always; clustered members only while their anchor is the expanded
/// one (one cluster at a time keeps busy-hub snapshots bounded).
List<RnsGraphNode> visibleRnsNodes(
  List<RnsGraphNode> allNodes,
  String? expandedHubId,
) {
  final seen = <String>{};
  final vis = <RnsGraphNode>[];
  void add(RnsGraphNode n) {
    if (seen.add(n.id)) vis.add(n);
  }

  // Sorted by id within each class, because rnsEgoLayout assigns azimuth
  // slots BY INDEX: if the daemon ever hands us the same set in a different
  // order, every node swaps wedges and the whole ring twitches. Sorting makes
  // the layout a pure function of the node SET.
  final anchors = <RnsGraphNode>[];
  final leaves = <RnsGraphNode>[];
  // Small clusters are drawn open, smallest first, while the canvas has
  // room: the way to a dozen nodes should not need a tap to be seen.
  final byId = {for (final n in allNodes) n.id: n};
  final small = [
    for (final n in allNodes)
      // Behind a station or a group, never behind an internet hub: what
      // a hub floods at us stays one orb, however little of it there is.
      if (n.effectiveKind == 'hub' &&
          (n.kind == 'xprs' || n.anchorOf.isNotEmpty) &&
          n.members > 0 &&
          n.members <= kOpenCluster &&
          n.id != expandedHubId)
        n,
  ]..sort((a, b) => a.members != b.members
      ? a.members.compareTo(b.members)
      : a.id.compareTo(b.id));
  final open = <String>{};
  var room = kOpenBudget;
  for (final h in small) {
    if (h.members > room) break;
    room -= h.members;
    open.add(h.id);
  }
  for (final n in allNodes) {
    if (n.effectiveKind == 'self' || n.effectiveKind == 'hub') {
      anchors.add(n);
    } else if (n.effectiveKind == 'leaf' &&
        (n.effectiveRelayer.isEmpty ||
            n.effectiveRelayer == expandedHubId ||
            open.contains(n.effectiveRelayer) ||
            // In common between two gateways, and few enough to show: that
            // IS the picture somebody judging the mesh is after.
            (n.waysIn.length > 1 && byId[n.effectiveRelayer] != null))) {
      leaves.add(n);
    }
  }
  // Self stays first — it is the origin of the ego layout.
  anchors.sort((a, b) {
    if (a.effectiveKind != b.effectiveKind) {
      return a.effectiveKind == 'self' ? -1 : 1;
    }
    return a.id.compareTo(b.id);
  });
  leaves.sort((a, b) => a.id.compareTo(b.id));
  for (final n in anchors) {
    add(n);
  }
  for (final n in leaves) {
    add(n);
  }
  return vis;
}

/// Build the graph3d scene for one snapshot: visible nodes keyed by identity
/// (so the 2s refresh glides instead of flickering), edges DERIVED from the
/// grouping (the snapshot's own edges predate it), and the ego layout.
({GraphScene<RnsGraphNode> scene, LayoutStrategy<RnsGraphNode> layout})
    buildRnsScene({
  required List<RnsGraphNode> allNodes,
  required String? expandedHubId,
}) {
  final vis = visibleRnsNodes(allNodes, expandedHubId);
  final idOf = <String, int>{
    for (var i = 0; i < vis.length; i++) vis[i].id: i + 1,
  };
  int? selfId;
  for (final n in vis) {
    if (n.effectiveKind == 'self') selfId = idOf[n.id];
  }

  final nodes = <SceneNode<RnsGraphNode>>[
    for (final n in vis) SceneNode<RnsGraphNode>(key: n.id, data: n),
  ];

  final edges = <SceneEdge>[];
  // From here to a node heard here: one line per network it is heard on,
  // side by side, each in its colour (LAN, Bluetooth and LoRa at once are
  // three ways that work, and read as three).
  void fromHere(RnsGraphNode n, int to, {required bool anchor}) {
    if (selfId == null) return;
    final lines = n.lineIfaces;
    for (var i = 0; i < lines.length; i++) {
      edges.add(SceneEdge(
        selfId,
        to,
        style: EdgeStyle(
          color: lines[i].color.withValues(alpha: anchor ? 0.75 : 0.65),
          width: anchor ? 1.6 : 1.0,
          glow: true,
          crawler: anchor,
          pulseCount: anchor ? 2 : 1,
          offsetPx: (i - (lines.length - 1) / 2) * kParallelGapPx,
        ),
      ));
    }
  }

  // From each station a node hangs from to the node.
  bool fromWays(RnsGraphNode n, int to, {required bool anchor}) {
    var drawn = false;
    for (final w in n.waysIn) {
      final from = idOf[w];
      if (from == null || from == to) continue;
      drawn = true;
      // Extra hops render as ghost ticks.
      final ghost = !anchor && n.hops > 2;
      edges.add(SceneEdge(
        from,
        to,
        style: EdgeStyle(
          color: n.iface.color.withValues(alpha: anchor ? 0.6 : 0.3),
          width: anchor ? 1.2 : 0.8,
          dashed: ghost,
          ticks: ghost ? n.hops - 2 : 0,
          crawler: false,
        ),
      ));
    }
    return drawn;
  }

  for (final n in vis) {
    final to = idOf[n.id]!;
    switch (n.effectiveKind) {
      case 'self':
        break;
      case 'hub':
        if (n.anchorOf == 'unknown') {
          // Nobody measured a way to these: a ghost line, so the group is
          // not adrift, and not a claim that they are heard here.
          if (selfId != null) {
            edges.add(SceneEdge(
              selfId,
              to,
              style: EdgeStyle(
                color: const Color(0xFF8B949E).withValues(alpha: 0.45),
                width: 0.8,
                dashed: true,
                crawler: false,
              ),
            ));
          }
        } else if (!fromWays(n, to, anchor: true)) {
          // uplink: self → anchor, traffic crawling along it
          fromHere(n, to, anchor: true);
        }
      default:
        if (n.effectiveRelayer.isEmpty) {
          // A true local peer.
          fromHere(n, to, anchor: false);
        } else {
          fromWays(n, to, anchor: false);
        }
    }
  }

  return (
    scene: GraphScene<RnsGraphNode>(nodes: nodes, edges: edges),
    layout: rnsEgoLayout,
  );
}

/// Azimuth sector per network present on the direct ring (anchors + direct
/// peers), width proportional to sqrt(member count), fixed enum order.
Map<RnsIface, (double, double)> _egoSectors(List<RnsGraphNode> all) {
  final counts = <RnsIface, int>{};
  for (final n in all) {
    if (n.effectiveKind == 'hub' ||
        (n.effectiveKind == 'leaf' && n.effectiveRelayer.isEmpty)) {
      counts[n.iface] = (counts[n.iface] ?? 0) + 1;
    }
  }
  final present = <RnsIface>[
    for (final iface in RnsIface.values)
      if (counts.containsKey(iface)) iface,
  ];
  if (present.isEmpty) return const {};
  final weights = <double>[
    for (final iface in present) math.max(math.sqrt(counts[iface]!), 1.4),
  ];
  final total = weights.fold(0.0, (a, b) => a + b);
  final sectors = <RnsIface, (double, double)>{};
  // Snap boundaries to 15°. Weighting by a live sqrt(count) meant ONE node
  // joining re-apportioned every wedge and rotated the entire ring — motion
  // that says nothing about the network. Quantised, the wedges move only on a
  // real change of shape.
  const quantum = math.pi / 12;
  var theta = 0.0;
  var acc = 0.0;
  for (var i = 0; i < present.length; i++) {
    acc += 2 * math.pi * weights[i] / total;
    final end = i == present.length - 1
        ? 2 * math.pi
        : (acc / quantum).round() * quantum;
    sectors[present[i]] = (theta, math.max(end - theta, quantum));
    theta = end;
  }
  return sectors;
}

/// Ego layout: self at the origin, direct peers scattered on their network's
/// sector of the inner shell, uplink anchors on the equator of the outer
/// shell, and an expanded anchor's members coned behind it with radius
/// growing by hop count (equal-hop nodes read as rings).
LayoutGeometry rnsEgoLayout(List<SceneNode<RnsGraphNode>> nodes) {
  final all = <RnsGraphNode>[for (final n in nodes) n.data];
  final sectors = _egoSectors(all);

  final positions = List<Vector3?>.filled(all.length, null);
  final azimuthOf = <String, double>{};
  // A tilted anchor's cluster has to tilt with it, or the cone visually
  // detaches from the hub it belongs to.
  final elevationOf = <String, double>{};

  final byIfacePeers = <RnsIface, List<int>>{};
  final byIfaceHubs = <RnsIface, List<int>>{};
  for (var i = 0; i < all.length; i++) {
    final n = all[i];
    if (n.effectiveKind == 'self') {
      positions[i] = Vector3.zero();
    } else if (n.effectiveKind == 'hub') {
      byIfaceHubs.putIfAbsent(n.iface, () => <int>[]).add(i);
    } else if (n.effectiveRelayer.isEmpty) {
      byIfacePeers.putIfAbsent(n.iface, () => <int>[]).add(i);
    }
  }

  byIfacePeers.forEach((iface, indices) {
    final (start, sweep) = sectors[iface] ?? (0.0, 2 * math.pi);
    final usable = sweep * 0.84;
    final base = start + sweep * 0.08;
    // Concentric sub-shells instead of one crowded ring. Twenty peers on a
    // single shell sit 18° apart and read as noise; in rings of nine they sit
    // 40° apart AND gain parallax — orbiting now separates them instead of
    // sliding them past each other as one wall.
    final rings = (indices.length / kPeersPerRing).ceil().clamp(1, 6);
    for (var r = 0; r < rings; r++) {
      final ringIdx = <int>[
        for (var k = r; k < indices.length; k += rings) indices[k],
      ];
      if (ringIdx.isEmpty) continue;
      final radius = peerShellFor(ringIdx.length, usable) * (1 + 0.38 * r);
      // Half-slot stagger on odd rings so rings don't line up radially.
      final stagger = r.isOdd ? usable / (ringIdx.length * 2) : 0.0;
      final poses = sectorShellPoses(
        ringIdx.length,
        radius: radius,
        thetaStart: base + stagger,
        thetaSweep: usable,
        phiSpread: math.pi / 2.4 + 0.10 * r,
      );
      for (var j = 0; j < ringIdx.length; j++) {
        positions[ringIdx[j]] = poses[j].position;
        azimuthOf[all[ringIdx[j]].id] =
            base + stagger + (j + 0.5) / ringIdx.length * usable;
      }
    }
  });

  byIfaceHubs.forEach((iface, indices) {
    final (start, sweep) = sectors[iface] ?? (0.0, 2 * math.pi);
    for (var j = 0; j < indices.length; j++) {
      final theta = start + sweep * (j + 1) / (indices.length + 1);
      // Off the equator. Four hubs pinned at y=0 projected onto one horizontal
      // band with every uplink edge a parallel spoke; a deterministic tilt
      // table (not jitter — three random tilts look like a mistake) separates
      // them in depth while the first, highest-ranked hub keeps the equator.
      final phi = math.pi / 2 + kHubTilts[j % kHubTilts.length];
      // Fixed shell, deliberately: the anchors are the map's landmarks, and a
      // radius that tracked a live member count would slide them outward every
      // time somebody's device announced.
      const radius = kHubShell;
      positions[indices[j]] = Vector3(
        radius * math.sin(phi) * math.sin(theta),
        radius * math.cos(phi),
        radius * math.sin(phi) * math.cos(theta),
      );
      azimuthOf[all[indices[j]].id] = theta;
      elevationOf[all[indices[j]].id] = phi;
    }
  });

  // Expanded-cluster members: a cone of hop shells behind the anchor,
  // golden-ratio elevation jitter so big clusters fill the fan.
  final perHubCount = <String, int>{};
  for (final n in all) {
    if (n.effectiveKind == 'leaf' && n.effectiveRelayer.isNotEmpty) {
      perHubCount[n.effectiveRelayer] =
          (perHubCount[n.effectiveRelayer] ?? 0) + 1;
    }
  }
  final perHubSeen = <String, int>{};
  const golden = 0.6180339887498949;
  // A node two gateways hear sits between the two, further out, so that
  // both lines are seen; several of one pair fan up and down.
  final indexOf = <String, int>{
    for (var i = 0; i < all.length; i++) all[i].id: i,
  };
  final perPairSeen = <String, int>{};
  for (var i = 0; i < all.length; i++) {
    if (positions[i] != null) continue;
    final n = all[i];
    if (n.waysIn.length < 2) continue;
    final ia = indexOf[n.waysIn[0]], ib = indexOf[n.waysIn[1]];
    if (ia == null || ib == null) continue;
    final a = positions[ia], b = positions[ib];
    if (a == null || b == null) continue;
    final mid = (a + b) * 0.5;
    if (mid.length < 1) continue;
    final pair = ([n.waysIn[0], n.waysIn[1]]..sort()).join('|');
    final k = perPairSeen.update(pair, (v) => v + 1, ifAbsent: () => 0);
    final out = mid.normalized() * (kHubShell + kHopSpacing * (1 + 0.3 * (k % 3)));
    // Alternate above and below the line between the two.
    final lift = ((k + 1) ~/ 2) * 95.0 * (k.isOdd ? 1 : -1);
    positions[i] = Vector3(out.x, out.y + lift, out.z);
  }
  for (var i = 0; i < all.length; i++) {
    if (positions[i] != null) continue;
    final n = all[i];
    final hubAzimuth = azimuthOf[n.effectiveRelayer] ?? 0;
    final siblings = perHubCount[n.effectiveRelayer] ?? 1;
    final ordinal =
        perHubSeen.update(n.effectiveRelayer, (v) => v + 1, ifAbsent: () => 0);
    final spreadHalf = siblings > 40 ? 0.5 : 0.28;
    final theta =
        hubAzimuth + ((ordinal + 0.5) / siblings - 0.5) * 2 * spreadHalf;
    final phi = (elevationOf[n.effectiveRelayer] ?? math.pi / 2) +
        (((ordinal * golden) % 1.0) - 0.5) * (siblings > 40 ? 0.9 : 0.45);
    final radius = kHubShell + kHopSpacing * math.max(1, n.hops - 1);
    positions[i] = Vector3(
      radius * math.sin(phi) * math.sin(theta),
      radius * math.cos(phi),
      radius * math.sin(phi) * math.cos(theta),
    );
  }

  return LayoutGeometry.fromPoses(<Pose>[
    for (final position in positions) Pose(position!, Quaternion.identity()),
  ]);
}

/// How each node looks as an orb: hierarchy by size and dressing, network by
/// colour. XPRS devices wear a green second ring (the 2D view's code).
NodeSprite spriteOfRnsNode(
  SceneNode<RnsGraphNode> node, {
  String? expandedHubId,
}) {
  final n = node.data;
  const xprsGreen = Color(0xFF3FB950);
  switch (n.effectiveKind) {
    case 'self':
      return NodeSprite(
        radius: 46,
        coreColor: const Color(0xFFA7FFF6),
        haloScale: 3.0,
        ringColor: const Color(0xFFE0FFFF),
        // Built when the scene is rebuilt (a data change), not per frame.
        label: n.label.isNotEmpty ? n.label : tr('graph.kind.self_short'),
        labelMinPx: kRnsLabelFloorPx,
        labelPriority: 3, // you are always worth naming
      );
    case 'hub' when n.anchorOf.isNotEmpty:
      // Not a device: the nodes with no known way, or what two gateways
      // have in common. Small, grey or in the radio colour, with its count.
      final lost = n.anchorOf == 'unknown';
      return NodeSprite(
        radius: 30,
        coreColor: lost ? const Color(0xFF6E7681) : n.iface.color,
        haloScale: 1.8,
        ringColor: Colors.white38,
        badge: n.members > 0 && n.id != expandedHubId ? '${n.members}' : null,
        badgeMinPx: 4.0,
        label: lost
            ? tr('graph.way.unknown')
            : tr('graph.way.common', {'n': n.members}),
        labelMinPx: kRnsLabelFloorPx,
        labelPriority: 1,
      );
    case 'hub':
      // Anchors carry the "how big is this hub" number as their badge —
      // that number IS the point of the orb, so it renders at any distance.
      return NodeSprite(
        radius: 56,
        coreColor: n.iface.color,
        haloScale: 2.6,
        ringColor: Colors.white70,
        secondaryColor: n.xprs ? xprsGreen : null,
        badge:
            n.xprsMembers > 0 && n.id != expandedHubId
                ? '${n.xprsMembers}'
                : null,
        // A pill floating on a 2px dot looks broken; match the halo floor.
        badgeMinPx: 4.0,
        label: n.label,
        labelMinPx: kRnsLabelFloorPx,
        labelPriority: 2, // the anchors are the map's landmarks
      );
    default:
      final direct = n.effectiveRelayer.isEmpty;
      // kind 'xprs' = a station heard over the air (an XPRS beacon), not an
      // RNS announce. Same leaf orb in its bearer's colour, with a soft ring
      // so the eye can tell "heard" from "routable".
      //
      // A RED ring means a packet signed with that callsign did not match the
      // key we hold for it (§9.1). It belongs on the canvas rather than only in
      // the panel: somebody using a name that is not theirs is the one thing
      // here worth noticing without clicking anything.
      final xprs = n.kind == 'xprs';
      final forged = ((n.meta['sigForged'] as num?)?.toInt() ?? 0) > 0;
      return NodeSprite(
        radius: direct ? 22 : 17,
        coreColor: n.iface.color,
        ringColor: xprs ? Colors.white38 : null,
        // The OUTER ring, which is the thick one, and red replaces the xprs
        // green rather than sitting inside it: a station that has signed
        // something with a name that is not its own should not still be wearing
        // the colour that means "one of us".
        secondaryColor: forged
            ? const Color(0xFFF85149)
            : (n.xprs ? xprsGreen : null),
        label: n.label,
        labelMinPx: direct ? kRnsLabelFloorPx : null,
        labelPriority: direct ? 1 : 0,
      );
  }
}
