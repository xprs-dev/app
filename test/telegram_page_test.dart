// The Telegram page (lib/bridges/telegram_page.dart): not linked, it offers a
// QR code or a phone number, and asks for an API key when the build has
// none; the overview lists Telegram beside the other networks.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/bridges/bridges_page.dart';
import 'package:xprs/bridges/telegram_page.dart';
import 'package:xprs_core/src/services/bridges/telegram/xprs_telegram.dart';
import 'package:xprs_core/src/services/bridges/xprs_bridges.dart';

void main() {
  late Directory dir;
  late XprsBridges bridges;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('telegram_page_');
    XprsTelegram.instance.pathOf = () => '${dir.path}/telegram.zx';
    bridges = XprsBridges(
      pathOf: () => '${dir.path}/bridges.zx',
      profileOf: () => (nick: 'Max', callsign: 'X1WATT', identities: []),
      saveIdentities: (_) async {},
      lxmfOf: () => (
            address: null,
            identity: null,
            lastAnnounceMs: 0,
            announceName: null,
          ),
      lxmfNameChanged: () {},
    );
  });
  tearDown(() {
    XprsTelegram.instance.pathOf = null;
    dir.deleteSync(recursive: true);
  });

  testWidgets('the overview lists Telegram, not linked', (tester) async {
    await tester.runAsync(bridges.ensureIdentities);
    await tester.pumpWidget(MaterialApp(home: BridgesPage(service: bridges)));
    await tester.pump();
    expect(find.text('Telegram'), findsOneWidget);
    expect(find.text('Not linked'), findsOneWidget);
  });

  testWidgets('without an API key it asks for one; with one it offers a QR '
      'code or a phone number', (tester) async {
    tester.view.physicalSize = const Size(900, 2000);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
        MaterialApp(home: TelegramBridgePage(service: bridges)));
    await tester.pump();
    expect(find.text('API ID'), findsOneWidget);
    expect(find.text('Link with a QR code'), findsNothing);
    await tester.enterText(find.widgetWithText(TextField, 'API ID'), '12345');
    await tester.enterText(find.widgetWithText(TextField, 'API hash'),
        '0123456789abcdef0123456789abcdef');
    await tester.tap(find.text('Save'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(find.text('Link with a QR code'), findsOneWidget);
    expect(find.text('Use a phone number'), findsOneWidget);
    await tester.tap(find.text('Use a phone number'));
    await tester.pump();
    expect(find.text('Phone number with country code'), findsOneWidget);
    expect(find.textContaining('kept on this device only'), findsOneWidget);
  });
}
