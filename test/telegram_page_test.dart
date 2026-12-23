// The Telegram page (lib/bridges/telegram_page.dart): not linked, it offers a
// QR code or a phone number (the build carries the API key); the overview
// lists Telegram beside the other networks.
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

  testWidgets('linked, Telegram switches off without logging out',
      (tester) async {
    tester.view.physicalSize = const Size(900, 3600);
    addTearDown(tester.view.resetPhysicalSize);
    final tg = XprsTelegram.instance;
    tg.debugSession('{"dc":2}');
    await tester.runAsync(
        () => bridges.act({'action': 'telegram.enable', 'on': false}));
    // Logged out after, so the next test starts not linked.
    addTearDown(() => tester.runAsync(
        () => bridges.act({'action': 'telegram.logout'})));
    await tester.runAsync(bridges.ensureIdentities);
    await tester.pumpWidget(MaterialApp(home: BridgesPage(service: bridges)));
    await tester.pump();
    // Its own card: SSH and e-mail say on and off on this page too.
    final card = find.widgetWithText(ListTile, 'Telegram');
    expect(find.descendant(of: card, matching: find.text('Off')),
        findsOneWidget);
    expect(find.descendant(of: card, matching: find.byType(Switch)),
        findsOneWidget);
    await tester.pumpWidget(
        MaterialApp(home: TelegramBridgePage(service: bridges)));
    await tester.pump();
    expect(find.text('Use Telegram'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse);
    expect(find.text('Log out'), findsOneWidget);
    expect(find.text('Link with a QR code'), findsNothing);
  });

  testWidgets('not linked, it offers a QR code or a phone number',
      (tester) async {
    tester.view.physicalSize = const Size(900, 2000);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
        MaterialApp(home: TelegramBridgePage(service: bridges)));
    await tester.pump();
    expect(find.text('API ID'), findsNothing);
    expect(find.text('Link with a QR code'), findsOneWidget);
    expect(find.text('Use a phone number'), findsOneWidget);
    await tester.tap(find.text('Use a phone number'));
    await tester.pump();
    expect(find.text('Phone number with country code'), findsOneWidget);
    expect(find.textContaining('kept on this device only'), findsOneWidget);
  });

  testWidgets('groups are chosen for Chat one by one, found by name',
      (tester) async {
    tester.view.physicalSize = const Size(900, 2000);
    addTearDown(tester.view.resetPhysicalSize);
    XprsTelegram.instance.debugChats([
      (key: 'ch1352835624', title: 'Escola de Radio', forum: true),
      (key: 'c19315837', title: 'Hams of Lisbon', forum: false),
      (key: 'u555666777', title: 'Bob', forum: false),
    ]);
    await tester.pumpWidget(
        MaterialApp(home: TelegramGroupsPage(service: bridges)));
    await tester.pump();
    expect(find.text('Escola de Radio'), findsOneWidget);
    expect(find.text('Hams of Lisbon'), findsOneWidget);
    expect(find.text('Bob'), findsNothing); // a person, always in Chat
    expect(find.text('Topics'), findsOneWidget);
    // None is in Chat until chosen.
    for (final s in tester.widgetList<Switch>(find.byType(Switch))) {
      expect(s.value, isFalse);
    }
    await tester.enterText(find.byType(TextField), 'escola');
    await tester.pump();
    expect(find.text('Hams of Lisbon'), findsNothing);
    await tester.runAsync(() async {
      await tester.tap(find.byType(Switch));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    expect(
        XprsTelegram.instance.stationOf('TG1352835624H')!['carried'], isTrue);
    expect(XprsTelegram.instance.stationOf('TG19315837G')!['carried'], isFalse);
  });

  testWidgets('a group opens to its latest messages, with the same switch',
      (tester) async {
    tester.view.physicalSize = const Size(900, 2000);
    addTearDown(tester.view.resetPhysicalSize);
    XprsTelegram.instance.debugChats([
      (key: 'c19315837', title: 'Hams of Lisbon', forum: false),
    ]);
    await tester.pumpWidget(
        MaterialApp(home: TelegramGroupsPage(service: bridges)));
    await tester.pump();
    await tester.tap(find.text('Hams of Lisbon'));
    await tester.pumpAndSettle();
    // The preview: the group's name on top, its switch, and (no account
    // here) nothing to read.
    expect(find.byType(TelegramGroupPreviewPage), findsOneWidget);
    expect(find.text('Show in Chat'), findsOneWidget);
    expect(find.text('No messages to show.'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse);
  });

  testWidgets('a topic opens to its own messages, under its group',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: TelegramGroupPreviewPage(
            call: 'TG1352835624H57',
            name: 'Avisos',
            group: 'Embaixada',
            service: bridges)));
    await tester.pumpAndSettle();
    // Its name and the group's; no switch (that is the group's), and its
    // messages (none here, no account).
    expect(find.text('Avisos'), findsOneWidget);
    expect(find.text('Embaixada'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(find.text('No messages to show.'), findsOneWidget);
  });

  testWidgets('storage: the figures, and Delete only once something is '
      'chosen; Everything chooses all', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
        MaterialApp(home: TelegramStoragePage(service: bridges)));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(find.text('Archive on this device'), findsOneWidget);
    expect(find.text('Not downloaded'), findsOneWidget);
    expect(find.textContaining('Files over '), findsNWidgets(2),
        reason: 'a figure and a choice');
    FilledButton delete() => tester.widget<FilledButton>(
        find.ancestor(of: find.text('Delete').last, matching: find.byWidgetPredicate((w) => w is FilledButton)));
    expect(delete().onPressed, isNull);
    await tester.tap(find.text('Everything'));
    await tester.pump();
    final boxes = tester.widgetList<CheckboxListTile>(
        find.byType(CheckboxListTile)).toList();
    expect(boxes.every((b) => b.value == true), isTrue);
    expect(boxes.where((b) => b.onChanged == null).length, 3,
        reason: 'the others follow Everything');
    expect(delete().onPressed, isNotNull);
    await tester.scrollUntilVisible(find.text('Remove all groups'), 300);
    expect(find.text('Remove all groups'), findsOneWidget);
  });
}
