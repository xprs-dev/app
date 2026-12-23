// Reading ahead of a tap (performance.md 8.51): the rooms whose rows are on
// screen are named to the wapp, one per idle turn, each once, only while
// the list is what is shown, and only where the wapp asked for it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/conversation_store.dart';
import 'package:xprs/wapp/geoui/widgets/rooms_field.dart';

import 'i18n_english.dart';

void main() {
  installEnglishForTest();

  List<Map<String, dynamic>> rooms(int n) => [
        for (var i = 0; i < n; i++)
          {'id': '#X5R${i.toString().padLeft(3, '0')}', 'name': 'room $i'},
      ];

  Widget field(ConversationStore store, List<Map<String, dynamic>> list,
          {String? open, void Function(String)? onWarm}) =>
      MaterialApp(
        home: Scaffold(
          body: RoomsField(
            rooms: list,
            store: store,
            openId: open,
            onOpenRoom: (_) {},
            onSend: (_, _, _) {},
            onNewRoom: (_) {},
            onMembers: () {},
            onArchive: (_) {},
            onWarm: onWarm,
          ),
        ),
      );

  ConversationStore storeOf(List<Map<String, dynamic>> list) {
    final s = ConversationStore();
    for (final r in list) {
      s.upsert({'id': r['id'], 'title': r['name']});
    }
    return s;
  }

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(420, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  testWidgets('the rows on screen are asked for, each once', (tester) async {
    phone(tester);
    final list = rooms(4);
    final store = storeOf(list);
    final asked = <String>[];
    await tester.pumpWidget(field(store, list, onWarm: asked.add));
    await tester.pumpAndSettle();
    await tester.idle();
    await tester.pumpAndSettle();
    expect(asked.toSet(), list.map((r) => r['id']).toSet());
    expect(asked.length, 4);
    // Drawn again (a message somewhere, a receipt): nobody is asked twice.
    await tester.pumpWidget(field(store, list, onWarm: asked.add));
    await tester.pumpAndSettle();
    await tester.idle();
    await tester.pumpAndSettle();
    expect(asked.length, 4);
  });

  testWidgets('a room whose messages are held is not asked for',
      (tester) async {
    phone(tester);
    final list = rooms(3);
    final store = storeOf(list)
      ..addMessage({
        'id': '#X5R001',
        'mid': 'aa01',
        'from': 'X1PEER',
        'text': 'held',
        'backfill': true,
      });
    final asked = <String>[];
    await tester.pumpWidget(field(store, list, onWarm: asked.add));
    await tester.pumpAndSettle();
    await tester.idle();
    await tester.pumpAndSettle();
    expect(asked.toSet(), {'#X5R000', '#X5R002'});
  });

  testWidgets('rows far below the screen are not asked for, and there is a '
      'ceiling', (tester) async {
    phone(tester);
    final list = rooms(200);
    final store = storeOf(list);
    final asked = <String>[];
    await tester.pumpWidget(field(store, list, onWarm: asked.add));
    await tester.pumpAndSettle();
    await tester.idle();
    await tester.pumpAndSettle();
    expect(asked, isNotEmpty);
    expect(asked.length, lessThanOrEqualTo(24));
    expect(asked.length, lessThan(200));
  });

  testWidgets('nothing is asked while a room is open, or where the wapp did '
      'not ask for it', (tester) async {
    phone(tester);
    final list = rooms(4);
    final store = storeOf(list);
    final asked = <String>[];
    await tester.pumpWidget(
        field(store, list, open: '#X5R000', onWarm: asked.add));
    await tester.pumpAndSettle();
    await tester.idle();
    await tester.pumpAndSettle();
    expect(asked, isEmpty);
    await tester.pumpWidget(field(store, list));
    await tester.pumpAndSettle();
    await tester.idle();
    await tester.pumpAndSettle();
    expect(asked, isEmpty);
  });
}
