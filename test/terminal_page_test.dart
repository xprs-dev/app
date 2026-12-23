// Bridges > SSH: the account of the person first (one switch, one password),
// then this device; both off until switched on.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reticulum/reticulum.dart';
import 'package:xprs/bridges/terminal_page.dart';
import 'package:xprs_core/src/platform/key_value_store.dart';
import 'package:xprs_core/src/services/bridges/terminal/xprs_terminal.dart';
import 'package:xprs_core/src/services/station/station_api.dart';
import 'package:xprs_core/src/services/terminal/terminal_doors_io.dart';
import 'package:xprs_core/src/services/terminal/terminal_keys.dart';

class MemoryVault implements TerminalVault {
  Map<String, dynamic>? kept;
  @override
  Future<Map<String, dynamic>?> read(String call) async => kept;
  @override
  Future<void> write(String call, Map<String, dynamic> m) async => kept = m;
}

void main() {
  late MemoryVault vault;
  late Map<String, int> asked; // act: the status it gets
  var away = false;
  late Directory dir;
  late XprsTerminal t;
  late MemoryKeyValueStore store;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('terminal_page_');
    store = MemoryKeyValueStore();
    vault = MemoryVault();
    asked = {'has': 404, 'enrol': 200, 'forget': 200, 'lift': 200};
    away = false;
    final k = NostrKeyGenerator.generateKeyPair(
        callsignLength: NostrCrypto.kDefaultCallsignLength);
    t = XprsTerminal(
      doors: TerminalDoors.forTest('${dir.path}/t', TerminalKeys.forTest()),
      settings: store,
      person: () => (call: 'X1WATT', npub: k.npub, nsec: k.nsec),
      device: () => 'X3PHNE',
      admits: (_) => true,
      vault: vault,
      named: () => const [],
      visit: (call) async => away
          ? null
          : StationVisit(call, (method, path, query, body,
              {headers = const {}}) async {
              if (path == '/api/session') {
                return StationReply(200,
                    json: method == 'GET'
                        ? {'nonce': 'abcdefgh'}
                        : {'session': 's1'});
              }
              final b = jsonDecode(utf8.decode(body!)) as Map;
              return StationReply(asked[b['action']]!, json: {'ok': true});
            },
              visitor: StationVisitor(
                  call: 'X1WATT', identityWire: () => null, sign: (w) => w)),
      owners: () => ['X1WATT'],
      seal: (nsec, password) async => {
        'salt': 'AAAAAAAAAAAAAAAAAAAAAA==',
        'box': {
          'iv': 'AAAAAAAAAAAAAAAA',
          'ct': 'AAAA',
          'mac': 'AAAAAAAAAAAAAAAAAAAAAA==',
        },
      },
    );
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> show(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        home: TerminalBridgePage(
            service: t, addresses: () async => ['192.168.1.20'])));
    await tester.pump();
  }

  /// Files and sockets answer in real time, the page in the test's own:
  /// turns of each until [done], however busy the machine is; at most 30 s,
  /// and then the expectation after it says what is missing.
  Future<void> settle(WidgetTester tester, bool Function() done) async {
    final clock = Stopwatch()..start();
    while (!done() && clock.elapsed < const Duration(seconds: 30)) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump();
  }

  bool shows(Finder f) => f.evaluate().isNotEmpty;

  Finder sw(String title) => find.widgetWithText(SwitchListTile, title);
  bool isOn(WidgetTester t, String title) =>
      t.widget<SwitchListTile>(sw(title)).value;
  const me = 'Log in over SSH', device = 'Allow SSH to this device';

  Future<void> advanced(WidgetTester tester) async {
    await tester.tap(find.text('Advanced'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('the account comes first, then the device; both off, no fields',
      (tester) async {
    await show(tester);
    expect(isOn(tester, me), isFalse);
    expect(isOn(tester, device), isFalse);
    expect(tester.getTopLeft(sw(me)).dy,
        lessThan(tester.getTopLeft(find.byType(Divider).first).dy));
    expect(tester.getTopLeft(find.byType(Divider).first).dy,
        lessThan(tester.getTopLeft(sw(device)).dy));
    expect(find.text('X1WATT'), findsOneWidget);
    expect(find.text('X3PHNE'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('X3N5K5'), findsNothing);
  });

  testWidgets('switched on: one password, then the command to type',
      (tester) async {
    await show(tester);
    await tester.tap(sw(me));
    await tester.pump();
    expect(find.byType(TextField), findsOneWidget, reason: 'nothing else asked');
    await tester.enterText(find.byType(TextField), 'schöne Grüße');
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(vault.kept?['on'], isNot(true));
    expect(find.textContaining('8 to 64 characters'), findsWidgets);
    await tester.enterText(find.byType(TextField), 'A long one, 64%');
    await tester.tap(find.text('Save'));
    await settle(tester, () => shows(find.text('ssh x1watt@xprs.chat')));
    expect(find.text('ssh x1watt@xprs.chat'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(isOn(tester, me), isTrue);
    expect(jsonEncode(vault.kept), isNot(contains('A long one')));

    await tester.tap(sw(me));
    await settle(tester, () => !shows(find.textContaining('xprs.chat')));
    expect(isOn(tester, me), isFalse);
    expect(vault.kept!.containsKey('sealed'), isFalse);
  });

  testWidgets('cancelled: off again and nothing kept', (tester) async {
    await show(tester);
    await tester.tap(sw(me));
    await tester.pump();
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    expect(isOn(tester, me), isFalse);
    expect(vault.kept?['on'], isNot(true));
  });

  testWidgets('the archive is away: said, and no command yet', (tester) async {
    away = true;
    await show(tester);
    await tester.tap(sw(me));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'A long one, 64%');
    await tester.tap(find.text('Save'));
    await settle(tester, () => shows(find.textContaining('Waiting for your')));
    expect(find.textContaining('Waiting for your archive X3N5K5'),
        findsOneWidget);
    expect(find.textContaining('ssh x1watt'), findsNothing);
    away = false;
    await tester.runAsync(t.sync);
    await tester.pump();
    expect(find.text('ssh x1watt@xprs.chat'), findsOneWidget);
  });

  testWidgets('this device: a port, the door, and how to connect',
      (tester) async {
    final port = (await tester.runAsync(() async {
      final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final p = s.port;
      await s.close();
      return p;
    }))!;
    await show(tester);
    await advanced(tester);
    await tester.enterText(find.text('2222'), '$port');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester, () => shows(find.text('Saved')));
    expect(store.getInt('door.ssh.port'), port);
    await tester.tap(sw(device));
    await settle(tester, () => shows(find.textContaining('SHA256:')));
    expect(t.doors.sshPort, port, reason: t.doors.sshError);
    expect(find.textContaining('choose a password first'), findsOneWidget);
    await tester.tap(sw(me));
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'A long one, 64%');
    await tester.tap(find.text('Save'));
    await settle(tester, () => shows(find.textContaining('ssh -p $port')));
    expect(find.text('ssh -p $port x1watt@192.168.1.20'), findsOneWidget);
    await tester.runAsync(t.doors.close);
  });

  testWidgets('other people allowed on this device are saved', (tester) async {
    await show(tester);
    await advanced(tester);
    await tester.enterText(find.byType(TextField).first, 'x1anna, x1max');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester, () => t.allowed.length == 2);
    expect(t.allowed, ['X1ANNA', 'X1MAX']);
  });
}
