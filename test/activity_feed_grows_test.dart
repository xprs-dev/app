// The feed does not build a screenful of cards in one frame: 4, 8, then all
// (performance.md 8.60). The wapp hears the filter after the last of them.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/widgets/activity_feed.dart';

void main() {
  testWidgets('the list grows over three frames, then tells the filter',
      (t) async {
    t.view.physicalSize = const Size(400, 4000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final told = <String>[];
    var older = 0;
    int cards() => find.byType(ActivityPostCard).evaluate().length;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ActivityFeed(
          posts: [
            for (var i = 0; i < 15; i++)
              {
                'dir': 'in',
                'from': 'X1ABCD',
                'text': 'harbour note $i',
                'mid': 'a1977$i',
                't': 1796577402000 + i,
              },
          ],
          onSend: (_) {},
          onFilterChanged: told.add,
          onLoadOlder: (_) async {
            older++;
            return const [];
          },
        ),
      ),
    ));
    expect(cards(), 4);
    expect(find.text('harbour note 14'), findsOneWidget, reason: 'newest first');
    expect(told, isEmpty);
    await t.pump();
    expect(cards(), 8);
    expect(told, isEmpty);
    await t.pump();
    expect(cards(), 15);
    expect(told, ['all']);
    expect(older, 0);

    await t.tap(find.text('Following'));
    await t.pump();
    await t.tap(find.text('Mesh'));
    await t.pump();
    expect(cards(), 4, reason: 'a tab change grows the same way');
    await t.pumpAndSettle();
    expect(cards(), 15);
    expect(told, ['all', 'following', 'all']);
  });
}
