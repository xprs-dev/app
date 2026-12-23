// Bridges > SSH: how the person logs in, with nothing to set up, then this
// device, off until switched on.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/bridges/terminal_page.dart';
import 'package:xprs_core/src/platform/key_value_store.dart';
import 'package:xprs_core/src/services/bridges/terminal/xprs_terminal.dart';
import 'package:xprs_core/src/services/terminal/terminal_doors_io.dart';

void main() {
  late Directory dir;
  late XprsTerminal t;
  late MemoryKeyValueStore store;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('terminal_page_');
    store = MemoryKeyValueStore();
    t = XprsTerminal(
      doors: TerminalDoors.forTest('${dir.path}/t'),
      settings: store,
      person: () => 'X1WATT',
      device: () => 'X3PHNE',
      admits: (_) => true,
      owners: () => ['X1WATT'],
    );
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> show(WidgetTester tester, {String nsec = 'nsec1test'}) async {
    tester.view.physicalSize = const Size(900, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        home: TerminalBridgePage(
            service: t,
            nsec: () => nsec,
            addresses: () async => ['192.168.1.20'])));
    await tester.pump();
  }

  /// Files and sockets answer in real time, the page in the test's own:
  /// turns of each until [done]; at most 30 s, and then the expectation after
  /// it says what is missing.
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

  Future<void> advanced(WidgetTester tester) async {
    await tester.tap(find.text('Advanced'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('the account first: the command, no field and no switch; then '
      'the device, off', (tester) async {
    await show(tester);
    final me = find.text('ssh x1watt@xprs.chat');
    final device = find.byType(SwitchListTile);
    expect(me, findsOneWidget);
    expect(device, findsOneWidget);
    expect(tester.widget<SwitchListTile>(device).value, isFalse);
    expect(tester.getTopLeft(me).dy,
        lessThan(tester.getTopLeft(find.byType(Divider).first).dy));
    expect(tester.getTopLeft(find.byType(Divider).first).dy,
        lessThan(tester.getTopLeft(device).dy));
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('nsec1test'), findsNothing,
        reason: 'the key is never on the screen');
  });

  testWidgets('the key is copied, and what it is worth is said',
      (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform, (c) async {
      if (c.method == 'Clipboard.setData') {
        copied = (c.arguments as Map)['text'] as String;
      }
      return null;
    });
    await show(tester);
    await tester.tap(find.text('Copy private key'));
    await tester.pump();
    expect(copied, 'nsec1test');
    expect(find.textContaining('Whoever has this key is you'), findsOneWidget);
  });

  testWidgets('a locked profile has no key to copy', (tester) async {
    await show(tester, nsec: '');
    expect(find.text('Copy private key'), findsNothing);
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
    await tester.tap(find.byType(SwitchListTile));
    await settle(tester, () => shows(find.textContaining('SHA256:')));
    expect(t.doors.sshPort, port, reason: t.doors.sshError);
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
