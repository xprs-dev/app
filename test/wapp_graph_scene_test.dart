// The reticulum graph's uplink grouping: the snapshot marks most hub-flooded
// announces relayer-less, so the scene groups them behind the direct node of
// the tcp connection they arrived on. These invariants keep the overview at
// "self + one orb per uplink + true local peers" no matter how big the flood.
import 'package:xprs/wapp/wapp_graph_scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:graph3d/graph3d.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

RnsGraphNode node(
  String id, {
  String kind = 'leaf',
  int hops = 2,
  String via = 'tcp:hub.example.net:4242',
  String relayer = '',
  List<String> services = const [],
  bool xprs = false,
  Map<String, dynamic> meta = const <String, dynamic>{},
}) =>
    RnsGraphNode({
      'id': id,
      'label': id,
      'kind': kind,
      'hops': hops,
      'via': via,
      'relayer': relayer,
      'xprs': xprs,
      'services': services,
      'meta': meta,
    });

List<RnsGraphNode> prepared(List<RnsGraphNode> nodes) {
  resolveIfaces(nodes);
  return regroupByUplink(nodes);
}

void main() {
  group('classifyVia', () {
    test('maps interface tags onto the five networks', () {
      expect(classifyVia('ble'), RnsIface.ble);
      expect(classifyVia('ble5'), RnsIface.ble);
      expect(classifyVia('lan'), RnsIface.lanWifi);
      expect(classifyVia('wfd0'), RnsIface.lanWifi);
      expect(classifyVia('tcp:h:1'), RnsIface.internet);
      expect(classifyVia('udp'), RnsIface.internet);
      expect(classifyVia('lora0'), RnsIface.lora);
      expect(classifyVia('aprs'), RnsIface.radio);
      expect(classifyVia('', relayerIface: RnsIface.ble), RnsIface.ble);
      expect(classifyVia(''), RnsIface.internet);
    });
  });

  group('regroupByUplink', () {
    test('relayer-less remote nodes cluster behind their connection anchor',
        () {
      final all = prepared([
        node('self', kind: 'self', hops: 0, via: ''),
        node('relay-a', hops: 1, services: ['relay', 'lxmf']),
        node('r1'),
        node('r2', hops: 4),
        node('r3'),
      ]);
      final anchor = all.firstWhere((n) => n.id == 'relay-a');
      expect(anchor.effectiveKind, 'hub', reason: 'promoted');
      expect(anchor.members, 3);
      for (final id in ['r1', 'r2', 'r3']) {
        expect(all.firstWhere((n) => n.id == id).effectiveRelayer, 'relay-a');
      }
      // Overview: self + anchor only; members hidden until expanded.
      expect(visibleRnsNodes(all, null).map((n) => n.id),
          unorderedEquals(['self', 'relay-a']));
      expect(visibleRnsNodes(all, 'relay-a').length, 5);
    });

    test('a connection with no direct peer gets a synthetic anchor', () {
      final all = prepared([
        node('self', kind: 'self', hops: 0, via: ''),
        node('r1', via: 'tcp:use.inertia.chat:4242'),
        node('r2', via: 'tcp:use.inertia.chat:4242'),
      ]);
      final synth =
          all.firstWhere((n) => n.id == 'uplink:tcp:use.inertia.chat:4242');
      expect(synth.effectiveKind, 'hub');
      expect(synth.label, 'use.inertia.chat');
      expect(synth.members, 2);
      expect(synth.iface, RnsIface.internet);
      expect(all.firstWhere((n) => n.id == 'r1').effectiveRelayer, synth.id);
      // Synthetic id is derived from the via string, so expansion state
      // survives the 2s snapshot refresh.
      expect(RnsGraphNode.uplink('tcp:use.inertia.chat:4242').id, synth.id);
    });

    test('local (lan/ble) and snapshot-relayed nodes are left alone', () {
      final all = prepared([
        node('self', kind: 'self', hops: 0, via: ''),
        node('laptop', hops: 1, via: 'lan'),
        node('phone', hops: 1, via: 'ble'),
        node('hub-x', kind: 'hub', hops: 1),
        node('known', relayer: 'hub-x'),
      ]);
      expect(all.firstWhere((n) => n.id == 'laptop').effectiveRelayer, '');
      expect(all.firstWhere((n) => n.id == 'phone').effectiveRelayer, '');
      expect(all.firstWhere((n) => n.id == 'known').effectiveRelayer, 'hub-x');
      expect(all.firstWhere((n) => n.id == 'hub-x').members, 1);
      // Direct peers stay on the canvas when nothing is expanded.
      expect(visibleRnsNodes(all, null).map((n) => n.id),
          unorderedEquals(['self', 'laptop', 'phone', 'hub-x']));
    });

    test('the snapshot hub outranks a chatty leaf as connection anchor', () {
      final all = prepared([
        node('self', kind: 'self', hops: 0, via: ''),
        node('leafy', hops: 1, services: ['lxmf', 'chat', 'files']),
        node('hubby', kind: 'hub', hops: 1),
        node('r1'),
      ]);
      expect(all.firstWhere((n) => n.id == 'r1').effectiveRelayer, 'hubby');
    });
  });

  group('buildRnsScene', () {
    test('edges derive from the grouping: uplinks, directs, members', () {
      final all = prepared([
        node('self', kind: 'self', hops: 0, via: ''),
        node('laptop', hops: 1, via: 'lan'),
        node('relay-a', hops: 1, services: ['relay']),
        node('r1'),
        node('r2', hops: 5),
      ]);
      final collapsed = buildRnsScene(allNodes: all, expandedHubId: null);
      // self + laptop + anchor; one uplink edge + one direct edge.
      expect(collapsed.scene.nodes.length, 3);
      expect(collapsed.scene.edges.length, 2);

      final expanded = buildRnsScene(allNodes: all, expandedHubId: 'relay-a');
      expect(expanded.scene.nodes.length, 5);
      expect(expanded.scene.edges.length, 4);
      // The 5-hop member rides a ghost edge with one tick per unknown hop.
      final nodes = expanded.scene.nodes;
      final r2Index =
          nodes.indexWhere((n) => n.data.id == 'r2') + 1; // 1-based
      final ghost = expanded.scene.edges.firstWhere((e) => e.to == r2Index);
      expect(ghost.style.dashed, isTrue);
      expect(ghost.style.ticks, 3);
    });

    test('layout: anchors on the hub shell, members coned behind by hops', () {
      final all = prepared([
        node('self', kind: 'self', hops: 0, via: ''),
        node('relay-a', hops: 1, services: ['relay']),
        node('r1', hops: 2),
        node('r2', hops: 4),
      ]);
      final built = buildRnsScene(allNodes: all, expandedHubId: 'relay-a');
      final geometry = built.layout(built.scene.nodes);
      final byId = {
        for (var i = 0; i < built.scene.nodes.length; i++)
          built.scene.nodes[i].data.id: geometry.poses[i].position,
      };
      expect(byId['self']!.length, 0);
      expect(byId['relay-a']!.length, closeTo(kHubShell, 1e-6));
      expect(byId['r1']!.length, closeTo(kHubShell + kHopSpacing, 1));
      expect(byId['r2']!.length, closeTo(kHubShell + 3 * kHopSpacing, 1));
    });

    test('layout is a pure function of the node SET, not its order', () {
      // rnsEgoLayout hands out azimuth slots by index, so a reordered snapshot
      // used to permute every wedge — the twitch you see with nothing moving.
      final forward = prepared([
        node('self', kind: 'self', hops: 0, via: ''),
        node('relay-a', hops: 1, services: ['relay']),
        node('p1', hops: 1),
        node('p2', hops: 1),
        node('p3', hops: 1),
      ]);
      final shuffled = prepared([
        node('p3', hops: 1),
        node('relay-a', hops: 1, services: ['relay']),
        node('p1', hops: 1),
        node('self', kind: 'self', hops: 0, via: ''),
        node('p2', hops: 1),
      ]);
      Map<String, Object> posesOf(List<RnsGraphNode> all) {
        final built = buildRnsScene(allNodes: all, expandedHubId: null);
        final g = built.layout(built.scene.nodes);
        return {
          for (var i = 0; i < built.scene.nodes.length; i++)
            built.scene.nodes[i].data.id: g.poses[i].position,
        };
      }

      final a = posesOf(forward);
      final b = posesOf(shuffled);
      expect(a.keys.toSet(), b.keys.toSet());
      for (final id in a.keys) {
        expect('${a[id]}', '${b[id]}', reason: id);
      }
    });

    test('several hubs do not share one horizontal band', () {
      final all = prepared([
        node('self', kind: 'self', hops: 0, via: ''),
        node('relay-a',
            hops: 1, services: ['relay'], via: 'tcp:a.example.net:4242'),
        node('relay-b',
            hops: 1, services: ['relay'], via: 'tcp:b.example.net:4242'),
        node('relay-c',
            hops: 1, services: ['relay'], via: 'tcp:c.example.net:4242'),
        node('ra1', via: 'tcp:a.example.net:4242'),
        node('rb1', via: 'tcp:b.example.net:4242'),
        node('rc1', via: 'tcp:c.example.net:4242'),
      ]);
      final built = buildRnsScene(allNodes: all, expandedHubId: null);
      final g = built.layout(built.scene.nodes);
      final ys = <double>[
        for (var i = 0; i < built.scene.nodes.length; i++)
          if (built.scene.nodes[i].data.effectiveKind == 'hub')
            g.poses[i].position.y,
      ];
      expect(ys.length, 3);
      expect(ys.toSet().length, 3, reason: 'each hub sits at its own height');
      // …and they stay on the shell: tilt is applied at constant radius.
      for (var i = 0; i < built.scene.nodes.length; i++) {
        if (built.scene.nodes[i].data.effectiveKind != 'hub') continue;
        expect(g.poses[i].position.length, closeTo(kHubShell, 1e-6));
      }
    });
  });

  group('the way to each node', () {
    RnsGraphNode station(String id,
            {List<String> links = const [],
            String relayer = '',
            List<String> relayers = const [],
            bool unknown = false,
            String via = 'lan'}) =>
        node(id, kind: 'xprs', hops: 1, via: via, relayer: relayer, meta: {
          if (links.isNotEmpty) 'links': links,
          if (relayers.isNotEmpty) 'relayers': relayers,
          if (unknown) 'path': 'unknown',
        });
    List<SceneEdge> edgesTo(
        ({GraphScene<RnsGraphNode> scene, LayoutStrategy<RnsGraphNode> layout})
            built,
        String id) {
      final to = built.scene.nodes.indexWhere((n) => n.data.id == id) + 1;
      return [for (final e in built.scene.edges) if (e.to == to) e];
    }

    String fromOf(
        ({GraphScene<RnsGraphNode> scene, LayoutStrategy<RnsGraphNode> layout})
            built,
        SceneEdge e) =>
        built.scene.nodes[e.from - 1].data.id;

    test('heard on three bearers: three lines side by side, each its colour',
        () {
      final built = buildRnsScene(
          allNodes: prepared([
            node('self', kind: 'self', hops: 0, via: ''),
            station('xprs:X3HOME', links: ['lan', 'ble', 'lora']),
            station('xprs:X3ONE', links: ['espnow']),
          ]),
          expandedHubId: null);
      final three = edgesTo(built, 'xprs:X3HOME');
      expect(three.length, 3);
      expect({for (final e in three) e.style.color.toARGB32() & 0xFFFFFF}, {
        RnsIface.ble.color.toARGB32() & 0xFFFFFF,
        RnsIface.lanWifi.color.toARGB32() & 0xFFFFFF,
        RnsIface.lora.color.toARGB32() & 0xFFFFFF,
      });
      expect({for (final e in three) e.style.offsetPx}.length, 3,
          reason: 'stacked on one another they would read as one');
      expect(three.every((e) => fromOf(built, e) == 'self'), isTrue);
      final one = edgesTo(built, 'xprs:X3ONE');
      expect(one.length, 1);
      expect(one.single.style.offsetPx, 0);
    });

    test('a node of a radio network hangs from its gateway, not from here',
        () {
      final built = buildRnsScene(
          allNodes: prepared([
            node('self', kind: 'self', hops: 0, via: ''),
            station('xprs:X3GATE', links: ['lan']),
            for (var i = 0; i < 3; i++)
              station('net:meshtastic:MT$i',
                  via: 'radio',
                  relayer: 'xprs:X3GATE',
                  relayers: ['xprs:X3GATE']),
          ]),
          expandedHubId: null);
      // A few nodes behind a station are drawn open, with no tap.
      expect(built.scene.nodes.length, 5);
      for (var i = 0; i < 3; i++) {
        final e = edgesTo(built, 'net:meshtastic:MT$i');
        expect(e.length, 1);
        expect(fromOf(built, e.single), 'xprs:X3GATE');
      }
      final gate = edgesTo(built, 'xprs:X3GATE');
      expect(gate.length, 1);
      expect(fromOf(built, gate.single), 'self');
      expect(built.scene.edges.length, 4, reason: 'one line from here, not four');
    });

    test('a node two gateways hear has a line to each, and sits between them',
        () {
      final built = buildRnsScene(
          allNodes: prepared([
            node('self', kind: 'self', hops: 0, via: ''),
            station('xprs:X3A', links: ['lan']),
            station('xprs:X3B', links: ['ble']),
            station('net:meshtastic:MTBOTH',
                via: 'radio',
                relayer: 'xprs:X3A',
                relayers: ['xprs:X3A', 'xprs:X3B']),
            station('net:meshtastic:MTONLYA',
                via: 'radio', relayer: 'xprs:X3A', relayers: ['xprs:X3A']),
          ]),
          expandedHubId: null);
      final both = edgesTo(built, 'net:meshtastic:MTBOTH');
      expect({for (final e in both) fromOf(built, e)}, {'xprs:X3A', 'xprs:X3B'});
      expect(edgesTo(built, 'net:meshtastic:MTONLYA').length, 1);
      final g = built.layout(built.scene.nodes);
      Vector3 at(String id) => g
          .poses[built.scene.nodes.indexWhere((n) => n.data.id == id)].position;
      final a = at('xprs:X3A'), b = at('xprs:X3B'), m = at('net:meshtastic:MTBOTH');
      expect(m.distanceTo(a) - m.distanceTo(b), closeTo(0, 400),
          reason: 'about as far from one gateway as from the other');
    });

    test('many in common between two gateways fold into one orb between them',
        () {
      final all = prepared([
        node('self', kind: 'self', hops: 0, via: ''),
        station('xprs:X3A', links: ['lan']),
        station('xprs:X3B', links: ['lan']),
        for (var i = 0; i < 40; i++)
          station('net:meshtastic:MT$i',
              via: 'radio',
              relayer: 'xprs:X3A',
              relayers: ['xprs:X3A', 'xprs:X3B']),
      ]);
      final built = buildRnsScene(allNodes: all, expandedHubId: null);
      expect(built.scene.nodes.length, 4, reason: 'me, two gateways, the group');
      final group = built.scene.nodes
          .firstWhere((n) => n.data.anchorOf == 'shared')
          .data;
      expect(group.members, 40);
      expect({for (final e in edgesTo(built, group.id)) fromOf(built, e)},
          {'xprs:X3A', 'xprs:X3B'});
      final open = buildRnsScene(allNodes: all, expandedHubId: group.id);
      expect(open.scene.nodes.length, 44);
    });

    test('no known way: no line from here, one group that says so', () {
      final built = buildRnsScene(
          allNodes: prepared([
            node('self', kind: 'self', hops: 0, via: ''),
            station('xprs:X3NEAR', links: ['lan']),
            station('xprs:X1FAR', via: 'rns', unknown: true),
            station('net:aprs:CT2XYZ', via: 'radio', unknown: true),
          ]),
          expandedHubId: null);
      for (final id in ['xprs:X1FAR', 'net:aprs:CT2XYZ']) {
        final e = edgesTo(built, id);
        expect(e.length, 1);
        expect(fromOf(built, e.single), kUnknownPathId);
      }
      final ghost = edgesTo(built, kUnknownPathId).single;
      expect(ghost.style.dashed, isTrue);
    });

    test('two thousand nodes behind one gateway are one orb and one line',
        () {
      final sw = Stopwatch()..start();
      final all = prepared([
        node('self', kind: 'self', hops: 0, via: ''),
        station('xprs:X3GATE', links: ['lan', 'ble']),
        for (var i = 0; i < 2000; i++)
          station('net:meshtastic:MT$i',
              via: 'radio', relayer: 'xprs:X3GATE', relayers: ['xprs:X3GATE']),
      ]);
      final built = buildRnsScene(allNodes: all, expandedHubId: null);
      built.layout(built.scene.nodes);
      sw.stop();
      expect(built.scene.nodes.length, 2);
      expect(built.scene.edges.length, 2, reason: 'LAN and Bluetooth to the gateway');
      expect(built.scene.nodes.last.data.members, 2000);
      expect(sw.elapsedMilliseconds, lessThan(500));
    });
  });
}
