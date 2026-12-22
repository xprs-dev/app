// Bridges > SSH and Telnet: off by default, the owner opens a door and picks
// the port and the callsigns, and a person sets up access with a
// password that is typed twice.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reticulum/reticulum.dart';
import 'package:xprs/bridges/terminal_page.dart';
import 'package:xprs_core/src/platform/key_value_store.dart';
import 'package:xprs_core/src/services/bridges/terminal/xprs_terminal.dart';
import 'package:xprs_core/src/services/terminal/terminal_doors_io.dart';
import 'package:xprs_core/src/services/terminal/terminal_keys.dart';

void main() {
  late Directory dir;
  late XprsTerminal t;
  late MemoryKeyValueStore store;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('terminal_page_');
    store = MemoryKeyValueStore();
    final k = NostrKeyGenerator.generateKeyPair(
        callsignLength: NostrCrypto.kDefaultCallsignLength);
    t = XprsTerminal(
      doors: TerminalDoors.forTest('${dir.path}/t', TerminalKeys.forTest()),
      settings: store,
      person: () => (call: 'X1WATT', npub: k.npub, nsec: k.nsec),
      device: () => 'X3PHNE',
      admits: (_) => true,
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

  testWidgets('both doors are off, on 2222 and 2323', (tester) async {
    await show(tester);
    final switches = tester.widgetList<SwitchListTile>(find.byType(SwitchListTile));
    expect(switches.map((s) => s.value), [false, false]);
    expect(find.text('2222'), findsOneWidget);
    expect(find.text('2323'), findsOneWidget);
    expect(find.textContaining('ssh -p'), findsNothing);
  });

  testWidgets('the owner sets a port, opens SSH and sees how to connect',
      (tester) async {
    final port = (await tester.runAsync(() async {
      final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final p = s.port;
      await s.close();
      return p;
    }))!;
    await show(tester);
    await tester.enterText(find.text('2222'), '$port');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester, () => store.getInt('door.ssh.port') == port);
    await tester.tap(find.byType(SwitchListTile).first);
    await settle(tester, () => shows(find.textContaining('SHA256:')));
    expect(t.doors.sshPort, port, reason: t.doors.sshError);
    expect(find.text('ssh -p $port x1watt@192.168.1.20'), findsOneWidget);
    expect(find.textContaining('SHA256:'), findsOneWidget);
    await tester.runAsync(t.doors.close);
  });

  testWidgets('the allowed callsigns are saved', (tester) async {
    await show(tester);
    await tester.enterText(find.byType(TextField).at(2), 'x1anna, x1max');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester, () => t.allowed.length == 2);
    expect(t.allowed, ['X1ANNA', 'X1MAX']);
  });

  testWidgets('access: two different passwords are refused, then it is listed',
      (tester) async {
    await show(tester);
    await tester.tap(find.text('Set up access'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(1), '12345678');
    await tester.enterText(find.byType(TextField).at(2), '12345679');
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(find.text('The two passwords are different'), findsOneWidget);
    for (final i in [1, 2]) {
      await tester.enterText(find.byType(TextField).at(i), 'schöne Grüße');
    }
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(find.textContaining('8 to 64 characters'), findsNWidgets(2),
        reason: 'the help and the refusal');
    for (final i in [1, 2]) {
      await tester.enterText(find.byType(TextField).at(i), 'A long one, 64%');
    }
    await tester.tap(find.text('Save'));
    await settle(tester, () => shows(find.text('X3PHNE (this device)')));
    expect(find.text('X3PHNE (this device)'), findsOneWidget);
    expect(store.getString('door.mine'), isNot(contains('A long one')));
    await tester.runAsync(t.doors.close);
  });
}
