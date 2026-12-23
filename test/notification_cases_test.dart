/// EVERY SITUATION OF "IS THIS NOTIFICATION READ", as one table.
///
/// One notification arrives; the person does something; the bell row is read
/// or it is not. Each line is a situation the owner met or asked about
/// (2026-12-23). A new door or a new rule adds a line here. The matching
/// table for "may this room ask for attention at all" is the Chat wapp's
/// (apps/chat/tests/native/test_room.c, the_table_of_who_may_ask_for_attention).
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:xprs/launcher/launcher.dart' show rootNavigatorKey;
import 'package:xprs/services/deep_link_service.dart';
import 'package:xprs/services/notification_service.dart';
import 'package:xprs/services/notification_store.dart';
import 'package:xprs_core/src/profile/storage_paths.dart'
    show setStorageRootForTest;

var _serial = 0;

/// A message in conversation [convo] of the chat.
XprsNotification _said(String convo, String mid) => XprsNotification(
      level: NotificationLevel.info,
      title: convo,
      body: 'words $mid',
      source: 'wapp:chat',
      convo: convo,
      tag: 'chat:$convo:$mid',
    );

/// Something a wapp says that names no conversation.
XprsNotification _about(String source, String tag) => XprsNotification(
      level: NotificationLevel.info, title: 'a notice', source: source, tag: tag);

typedef _Act = Future<void> Function(String convo, String mid);

Future<void> _settle() => Future<void>.delayed(Duration.zero);

final _svc = NotificationService.instance;
final _store = NotificationStore.instance;

/// What a person can do after a notification arrived.
final Map<String, _Act> _acts = {
  'nothing': (_, _) async {},
  'looks at the bell list': (_, _) => _store.markAllSeen(),
  'opens that conversation': (c, _) async {
    _svc.markSeen('wapp:chat', convo: c);
    await _settle();
  },
  'opens another conversation': (c, _) async {
    _svc.markSeen('wapp:chat', convo: '${c}_OTHER');
    await _settle();
  },
  'opens the wapp and leaves, no conversation opened': (_, _) async {
    // WappPage._leavePage
    _svc.markSeen('wapp:chat');
    await _settle();
  },
  'taps it in the system shade or on its card': (c, mid) async {
    // openNotificationTarget(notificationId:), DeepLinkService
    _svc.markSeenById('chat:$c:$mid');
    await _settle();
  },
  'opens another wapp': (_, _) async {
    _svc.markSeen('wapp:mail');
    await _settle();
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // The bell keeps its rows on disk. A folder of this run's own: the shared
  // one holds what other test files, and earlier runs, wrote (a row already
  // read there, with the same name, came back read).
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('notif_cases');
    setStorageRootForTest(dir.path);
    _store
      ..reset()
      ..init();
  });
  tearDown(() {
    _store.reset();
    dir.deleteSync(recursive: true);
  });

  group('a message in a conversation is read', () {
    const table = <(String, bool)>[
      ('nothing', false),
      ('looks at the bell list', false),
      ('opens that conversation', true),
      ('opens another conversation', false),
      ('opens the wapp and leaves, no conversation opened', false),
      ('taps it in the system shade or on its card', true),
      ('opens another wapp', false),
    ];
    for (final (act, read) in table) {
      test('${read ? 'when' : 'not when'} the person $act', () async {
        final convo = 'X1CASE${_serial++}';
        await _store.record(_said(convo, 'm1'));
        final before = _store.items.value.firstWhere((r) => r.convo == convo);
        expect(before.seen, isFalse, reason: 'it arrives unread, on the bell');
        await _acts[act]!(convo, 'm1');
        final after = _store.items.value.firstWhere((r) => r.convo == convo);
        expect(after.seen, read);
      });
    }
  });

  group('a message in a conversation counts on the bell', () {
    const table = <(String, bool)>[
      ('nothing', true),
      ('looks at the bell list', false),
      ('opens that conversation', false),
      ('opens another conversation', true),
      ('taps it in the system shade or on its card', false),
    ];
    for (final (act, counts) in table) {
      test('${counts ? 'still, when' : 'no longer, when'} the person $act',
          () async {
        final convo = 'X1CASE${_serial++}';
        await _store.record(_said(convo, 'm1'));
        await _acts[act]!(convo, 'm1');
        final row = _store.items.value.firstWhere((r) => r.convo == convo);
        expect(!row.shown && row.seen == false, counts);
      });
    }

    test('again, when new words arrive after the list was looked at',
        () async {
      final convo = 'X1CASE${_serial++}';
      await _store.record(_said(convo, 'm1'));
      await _store.markAllSeen();
      await _store.record(_said(convo, 'm2'));
      final row = _store.items.value.firstWhere((r) => r.convo == convo);
      expect(!row.shown && row.seen == false, isTrue);
    });
  });

  group('what names no conversation is read', () {
    test('when the bell list is looked at', () async {
      final tag = 'case:${_serial++}';
      await _store.record(_about('wapp:mesh', tag));
      await _store.markAllSeen();
      expect(_store.items.value.firstWhere((r) => r.id == tag).seen, isTrue);
    });
    test('when its wapp was on screen, and not by another wapp', () async {
      final tag = 'case:${_serial++}';
      await _store.record(_about('wapp:mesh', tag));
      _svc.markSeen('wapp:chat');
      await _settle();
      expect(_store.items.value.firstWhere((r) => r.id == tag).seen, isFalse);
      _svc.markSeen('wapp:mesh');
      await _settle();
      expect(_store.items.value.firstWhere((r) => r.id == tag).seen, isTrue);
    });
  });

  group('a conversation is one row', () {
    test('more messages: one row, counted, unread again after a read',
        () async {
      final convo = 'X1CASE${_serial++}';
      await _store.record(_said(convo, 'm1'));
      await _store.record(_said(convo, 'm2'));
      await _store.record(_said(convo, 'm2')); // announced twice
      var row = _store.items.value.where((r) => r.convo == convo).single;
      expect(row.count, 2);
      expect(row.body, 'words m2');
      _svc.markSeen('wapp:chat', convo: convo);
      await _settle();
      await _store.record(_said(convo, 'm3'));
      row = _store.items.value.where((r) => r.convo == convo).single;
      expect(row.seen, isFalse);
      expect(row.count, 1);
    });
  });

  // Where a tap leads. The Android status line carries home=1; an event
  // notification carries its wapp (and is read by the tap, case above).
  testWidgets('the status line link shows the main screen, whatever was open',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    String? held;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('com.xprs.app/links'), (call) async {
      if (call.method != 'getInitialLink') return null;
      final l = held;
      held = null;
      return l;
    });
    await tester.pumpWidget(MaterialApp(
      navigatorKey: rootNavigatorKey,
      home: const Scaffold(body: Text('main screen')),
    ));
    await tester.runAsync(() => DeepLinkService.instance.start());
    final nav = rootNavigatorKey.currentState!;
    nav.push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('mesh page'))));
    nav.push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('a chat room'))));
    await tester.pumpAndSettle();
    expect(find.text('a chat room'), findsOneWidget);

    held = 'xprs://open?home=1';
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(find.text('main screen'), findsOneWidget);
    expect(find.text('a chat room'), findsNothing);
    expect(nav.canPop(), isFalse);
    debugDefaultTargetPlatformOverride = null;
  });
}
