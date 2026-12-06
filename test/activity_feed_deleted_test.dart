// A withdrawn post keeps its place in the feed and nothing else (XPRS.md 7.8):
// no like, reply, repost or save on words that are gone.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/widgets/activity_feed.dart';

Map<String, dynamic> _post(String mid, {bool deleted = false}) => {
      'dir': 'in',
      'from': 'X1ABCD',
      'text': deleted ? '' : 'hello harbour',
      'mid': mid,
      't': 1796577402,
      if (deleted) 'deleted': true,
    };

Future<void> _show(WidgetTester t, Map<String, dynamic> post) => t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ActivityFeed(
            posts: [post],
            readOnly: true,
            onSend: (_) {},
            onLike: (_, _) {},
            onRepost: (_) {},
            onOpenThread: (_, {reply = false}) {},
          ),
        ),
      ),
    );

void main() {
  testWidgets('a live post has its actions', (t) async {
    await _show(t, _post('a1977b'));
    expect(find.byIcon(Icons.favorite_border), findsOneWidget);
    expect(find.byIcon(Icons.repeat), findsOneWidget);
  });

  testWidgets('a deleted post has none', (t) async {
    await _show(t, _post('5fb68c', deleted: true));
    expect(find.byIcon(Icons.favorite_border), findsNothing);
    expect(find.byIcon(Icons.repeat), findsNothing);
    expect(find.byIcon(Icons.chat_bubble_outline), findsNothing);
  });
}
