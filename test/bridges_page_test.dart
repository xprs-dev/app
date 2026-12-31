// The Bridges pages (lib/bridges): the three networks listed, each page
// showing this device's identity and the name from the profile, a chosen
// name taking over, and no private key anywhere on screen.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/bridges/bridges_page.dart';
import 'package:xprs_core/src/profile/iwi_profile.dart';
import 'package:xprs_core/src/services/bridges/bridge_identities.dart';
import 'package:xprs_core/src/services/bridges/xprs_bridges.dart';

void main() {
  late Directory dir;
  late XprsBridges bridges;
  var identities = <StatedIdentities>[];
  var nick = 'Max';

  setUp(() {
    dir = Directory.systemTemp.createTempSync('bridges_page_');
    identities = [];
    nick = 'Max';
    bridges = XprsBridges(
      pathOf: () => '${dir.path}/bridges.zx',
      profileOf: () =>
          (nick: nick, callsign: 'X1WATT', identities: identities),
      saveIdentities: (l) async => identities = l,
      lxmfOf: () => (
        address: '3f9a01c2b4d5e6f708192a3b4c5d6e7f',
        identity: '00112233445566778899aabbccddeeff',
        lastAnnounceMs: 0,
        announceName: 'Max X1WATT',
      ),
      lxmfNameChanged: () {},
    );
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> show(WidgetTester tester, Widget page) async {
    await tester.runAsync(bridges.ensureIdentities);
    await tester.pumpWidget(MaterialApp(home: page));
    await tester.pump();
  }

  testWidgets('the overview lists the three networks with this device\'s '
      'names and nodes', (tester) async {
    await show(tester, BridgesPage(service: bridges));
    expect(find.text('Bridges'), findsOneWidget);
    expect(find.text('Meshtastic'), findsOneWidget);
    expect(find.text('MeshCore'), findsOneWidget);
    expect(find.text('LXMF / Reticulum'), findsOneWidget);
    expect(find.textContaining(bridges.meshtastic!.bang), findsOneWidget);
    expect(find.textContaining(bridges.meshcore!.id), findsOneWidget);
    expect(find.textContaining('Max X1WATT'), findsNWidgets(3));
  });

  testWidgets('the Meshtastic page shows the node, the public key and the '
      'names, never the private key', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await show(tester,
        BridgeNetworkPage(network: BridgeNetwork.meshtastic, service: bridges));
    final mt = bridges.meshtastic!;
    expect(find.text(mt.bang), findsOneWidget);
    expect(find.text(mt.publicKeyBase64), findsOneWidget);
    expect(find.text('Max X1WATT'), findsOneWidget);
    expect(find.text('WATT'), findsOneWidget);
    expect(find.text(base64.encode(mt.privateKey)), findsNothing);
    expect(find.text('Renew'), findsOneWidget);
    expect(find.text('Import'), findsOneWidget);

    // A chosen name takes over from the profile's.
    await tester.tap(find.text('Use my XPRS profile name'));
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'Radio Max');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(bridges.customName(BridgeNetwork.meshtastic), 'Radio Max');
    expect(find.text('Radio Max X1WATT'), findsOneWidget);
  });

  testWidgets('with no nickname, choosing a name starts from the callsign',
      (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    nick = '';
    await show(tester,
        BridgeNetworkPage(network: BridgeNetwork.meshcore, service: bridges));
    await tester.tap(find.text('Use my XPRS profile name'));
    await tester.pump();
    final field = tester.widget<TextField>(find.byType(TextField).first);
    expect(field.controller!.text, 'X1WATT');
    expect(bridges.customName(BridgeNetwork.meshcore), 'X1WATT');
    expect(find.text('X1WATT'), findsWidgets);
  });

  testWidgets('another node of the person is added and listed', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await show(tester,
        BridgeNetworkPage(network: BridgeNetwork.meshcore, service: bridges));
    expect(find.text('MeshCore'), findsOneWidget);
    expect(find.text('Import'), findsNothing,
        reason: 'import is for Meshtastic');
    await tester.enterText(find.byType(TextField).last, 'MC1A2B3C4D');
    await tester.runAsync(() async {
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(identities.single.values, ['MC1A2B3C4D']);
    expect(find.text('MC1A2B3C4D'), findsOneWidget);
  });

  testWidgets('the LXMF page shows the address with its QR code and the '
      'name its announce carries', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await show(tester,
        BridgeNetworkPage(network: BridgeNetwork.lxmf, service: bridges));
    expect(find.text('3f9a01c2b4d5e6f708192a3b4c5d6e7f'), findsOneWidget);
    expect(find.text('Max X1WATT'), findsOneWidget);
    expect(find.text('Renew'), findsNothing);
  });

  testWidgets('carrying words of other networks is off until its owner '
      'switches it on, per mesh', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await show(tester,
        BridgeNetworkPage(network: BridgeNetwork.meshtastic, service: bridges));
    expect(bridges.carries(BridgeNetwork.meshtastic), isFalse);
    await tester.tap(find.text('Carry messages to people here'));
    await tester.pump();
    expect(bridges.carries(BridgeNetwork.meshtastic), isTrue);
    expect(bridges.carries(BridgeNetwork.meshcore), isFalse);
    // Kept, as a restart reads it.
    bridges.reset();
    expect(bridges.carries(BridgeNetwork.meshtastic), isTrue);
    await show(tester,
        BridgeNetworkPage(network: BridgeNetwork.lxmf, service: bridges));
    expect(find.text('Carry messages to people here'), findsNothing);
  });
}
