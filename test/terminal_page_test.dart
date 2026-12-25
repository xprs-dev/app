// Bridges > SSH: how the person logs in, with nothing to set up, then this
// device, off until switched on.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/bridges/terminal_page.dart';
import 'package:xprs_core/src/platform/key_value_store.dart';
import 'package:xprs_core/src/services/bridges/terminal/xprs_terminal.dart';
import 'package:xprs_core/src/profile/profile_storage.dart';
import 'package:xprs_core/src/services/terminal/login_file.dart';
import 'package:xprs_core/src/services/terminal/terminal_doors_io.dart';
import 'package:xprs_core/src/services/terminal/xprs_login.dart';

void main() {
  late Directory dir;
  late XprsTerminal t;
  late MemoryKeyValueStore store;
  late List<Uint8List> published;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('terminal_page_');
    store = MemoryKeyValueStore();
    published = [];
    final own = MemoryProfileStorage();
    t = XprsTerminal(
      doors: TerminalDoors.forTest('${dir.path}/t'),
      settings: store,
      person: () => 'X1WATT',
      device: () => 'X3PHNE',
      admits: (_) => true,
      owners: () => ['X1WATT'],
      login: XprsLogin(
          storage: () => own,
          scalar: () => BigInt.from(424242),
          callsign: () => 'X1WATT',
          logN: 4,
          keyOf: (c) async => c == 'X3HOME'
              ? 'f9308a019258c31049344f85f89d5229b531c845836f99b08601f113bce036f9'
              : null,
          publish: (b, w, _) async {
            published.add(b);
            return true;
          }),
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
    expect(find.textContaining('SHA256:'), findsOneWidget);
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

  testWidgets('a password: five words proposed, saved, and where it works',
      (tester) async {
    await show(tester);
    await settle(tester, () => shows(find.text('Set password')));
    await tester.tap(find.text('Set password'));
    await tester.pumpAndSettle();
    TextField field() => tester.widget<TextField>(find.byType(TextField));
    final words = field().controller!.text;
    expect(words.split(' '), hasLength(5));
    await tester.tap(find.text('Other words'));
    await tester.pump();
    expect(field().controller!.text, isNot(words));
    // One of their own that is too weak is refused, with the reason.
    await tester.enterText(find.byType(TextField), 'Harbour1');
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(find.textContaining('too short'), findsOneWidget);
    expect(published, isEmpty);
    await tester.enterText(find.byType(TextField), words);
    await tester.tap(find.text('Save'));
    await settle(tester, () => shows(find.text('Change')));
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('xprs.chat (X3N5K5)'), findsOneWidget);
    expect(find.textContaining(words), findsNothing,
        reason: 'the password is not shown again');
    expect(LoginFile.parse(published.single)!.boxes.keys, ['X3N5K5']);

    await tester.enterText(find.byType(TextField).first, 'x3nono');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester, () => shows(find.textContaining('was not found')));
    expect(published, hasLength(1));
    await tester.enterText(find.byType(TextField).first, 'x3home');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester, () => shows(find.widgetWithText(Chip, 'X3HOME')));
    expect(LoginFile.parse(published.last)!.boxes.keys, ['X3N5K5', 'X3HOME']);

    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await settle(tester, () => shows(find.text('Set password')));
    expect(LoginFile.parse(published.last)!.boxes, isEmpty);
  });
}
