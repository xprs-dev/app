// A chat room's notifications switch: the row menu and the open room's
// header offer it, label it by the row's muted flag, and hand the id back.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/conversation_store.dart';
import 'package:xprs/wapp/geoui/widgets/chat_palette.dart';
import 'package:xprs/wapp/geoui/widgets/rooms_field.dart';

import 'i18n_english.dart';
import 'rooms_row_menu.dart';

void main() {
  installEnglishForTest();

  Future<List<String>> pumpRooms(WidgetTester tester,
      {required bool globalMuted, String? open}) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final store = ConversationStore()
      ..upsert({'id': '#GLOBAL', 'title': 'Global chat', 'muted': globalMuted})
      ..upsert({'id': '#LOCAL', 'title': 'Local chat', 'muted': false});
    final toggled = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: RoomsField(
          rooms: const [
            {'id': '#LOCAL', 'name': 'Local chat'},
            {'id': '#GLOBAL', 'name': 'Global chat'},
          ],
          store: store,
          openId: open,
          onOpenRoom: (_) {},
          onSend: (_, _, _) {},
          onNewRoom: (_) {},
          onMembers: () {},
          onArchive: (_) {},
          onToggleNotify: toggled.add,
        ),
      ),
    ));
    await tester.pump();
    return toggled;
  }

  // The count of a room whose notifications are off is drawn grey: there is
  // something not read, and it is not asking for attention.
  testWidgets('a muted room counts in grey, a room that notifies in blue',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final store = ConversationStore()
      ..upsert({'id': '#GLOBAL', 'title': 'Global chat', 'muted': true, 'unread': 51})
      ..upsert({'id': '#LOCAL', 'title': 'Local chat', 'muted': false, 'unread': 3});
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: RoomsField(
          rooms: const [
            {'id': '#LOCAL', 'name': 'Local chat'},
            {'id': '#GLOBAL', 'name': 'Global chat'},
          ],
          store: store,
          openId: null,
          onOpenRoom: (_) {},
          onSend: (_, _, _) {},
          onNewRoom: (_) {},
          onMembers: () {},
          onArchive: (_) {},
          onToggleNotify: (_) {},
        ),
      ),
    ));
    await tester.pump();
    Color? badge(String count) {
      final box = tester.widget<Container>(find
          .ancestor(of: find.text(count), matching: find.byType(Container))
          .first);
      return (box.decoration as BoxDecoration?)?.color;
    }

    expect(badge('51'), ChatPalette.quietBadge);
    expect(badge('3'), ChatPalette.accent);
  });

  testWidgets('a muted room offers to turn notifications on', (tester) async {
    final toggled = await pumpRooms(tester, globalMuted: true);
    await openRowMenu(tester, 'Global chat');
    await tester.pumpAndSettle();
    expect(find.text('Turn on notifications'), findsOneWidget);
    await tester.tap(find.text('Turn on notifications'));
    await tester.pumpAndSettle();
    expect(toggled, ['#GLOBAL']);
  });

  testWidgets('a room that notifies offers to mute', (tester) async {
    final toggled = await pumpRooms(tester, globalMuted: true);
    await openRowMenu(tester, 'Local chat');
    await tester.pumpAndSettle();
    expect(find.text('Mute notifications'), findsOneWidget);
    await tester.tap(find.text('Mute notifications'));
    await tester.pumpAndSettle();
    expect(toggled, ['#LOCAL']);
  });

  testWidgets('a long press on a row opens no menu', (tester) async {
    await pumpRooms(tester, globalMuted: true);
    await tester.longPress(find.text('Global chat').first);
    await tester.pumpAndSettle();
    expect(find.text('Turn on notifications'), findsNothing);
    expect(find.text('Archive'), findsNothing);
    expect(rowMenuButton('Global chat'), findsOneWidget,
        reason: 'the three dots are the way in');
  });

  testWidgets('a muted row shows a bell, and the open room has the switch',
      (tester) async {
    final toggled =
        await pumpRooms(tester, globalMuted: true, open: '#GLOBAL');
    expect(find.byTooltip('Notifications off'), findsOneWidget);
    await tester.tap(find.byTooltip('Turn on notifications'));
    await tester.pump();
    expect(toggled, ['#GLOBAL']);
  });
}
