// The viewer swipes through the pictures and videos of the list it was
// opened from (MediaGallery), and shows the one item without a gallery.
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reticulum/reticulum.dart' show MediaRef;
import 'package:xprs/wapp/geoui/widgets/chat_view_field.dart';
import 'package:xprs/wapp/geoui/widgets/media_gallery.dart';
import 'package:xprs/wapp/geoui/widgets/media_view.dart';

MediaRef pic(int i, [String ext = 'jpg']) =>
    MediaRef.parse('file:${i.toRadixString(16).padLeft(43, '0')}.$ext')!;

/// The last four hex digits of the item on screen, and the page index.
String onScreen(WidgetTester t) {
  final page = t.widget<PageView>(find.byType(PageView));
  final i = (page.controller!.page ?? 0).round();
  final active = t
      .widgetList<MediaViewerItem>(find.byType(MediaViewerItem))
      .firstWhere((w) => w.active);
  return '${active.mediaRef.sha256.substring(39)}@$i';
}

Future<void> openIn(WidgetTester t, MediaGallerySource g, MediaRef at) async {
  await t.pumpWidget(
    MaterialApp(
      home: MediaGallery(
        source: g,
        child: Builder(
          builder: (c) => TextButton(
            onPressed: () => MediaViewerPage.open(c, at),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('open'));
  await t.pumpAndSettle();
}

Future<void> swipe(WidgetTester t, double dx) async {
  await t.fling(find.byType(PageView), Offset(dx, 0), 1500);
  await t.pumpAndSettle();
}

void main() {
  chatMain();
  testWidgets('opens at the tapped picture and swipes both ways', (t) async {
    final g = ListMediaGallerySource([pic(1), pic(2), pic(3)]);
    await openIn(t, g, pic(2));
    expect(onScreen(t), '0002@1');
    await swipe(t, -400);
    expect(onScreen(t), '0003@2', reason: 'swipe left: the next one');
    await swipe(t, 400);
    await swipe(t, 400);
    expect(onScreen(t), '0001@0', reason: 'swipe right: the previous ones');
  });

  testWidgets('a mouse drags pages too (a desktop)', (t) async {
    final g = ListMediaGallerySource([pic(1), pic(2), pic(3)]);
    await openIn(t, g, pic(1));
    final c = t.getCenter(find.byType(PageView));
    final m = await t.startGesture(c, kind: PointerDeviceKind.mouse);
    for (var i = 0; i < 10; i++) {
      await m.moveBy(const Offset(-40, 0));
      await t.pump(const Duration(milliseconds: 16));
    }
    await m.up();
    await t.pumpAndSettle();
    expect(onScreen(t), '0002@1');
  });

  testWidgets('a zoomed picture pans: the page stays until it is back to fit', (
    t,
  ) async {
    final g = ListMediaGallerySource([pic(1), pic(2), pic(3)]);
    await openIn(t, g, pic(2));
    // Zoom as a pinch would: the item reports it, the pages stop.
    t
        .widget<MediaViewerItem>(
          find.byWidgetPredicate((w) => w is MediaViewerItem && w.active),
        )
        .onZoomed!(true);
    await t.pump();
    expect(
      t.widget<PageView>(find.byType(PageView)).physics,
      isA<NeverScrollableScrollPhysics>(),
    );
    await swipe(t, -400);
    expect(onScreen(t), '0002@1', reason: 'a zoomed picture is panned');
    t
        .widget<MediaViewerItem>(
          find.byWidgetPredicate((w) => w is MediaViewerItem && w.active),
        )
        .onZoomed!(false);
    await t.pump();
    await swipe(t, -400);
    expect(onScreen(t), '0003@2');
  });

  testWidgets('arrow keys change pictures', (t) async {
    final g = ListMediaGallerySource([pic(1), pic(2), pic(3)]);
    await openIn(t, g, pic(1));
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    expect(onScreen(t), '0002@1');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pumpAndSettle();
    expect(onScreen(t), '0001@0');
  });

  testWidgets('the first picture asks for older ones, and they join in front', (
    t,
  ) async {
    var asked = 0;
    final g = ListMediaGallerySource([pic(5), pic(6)], () => asked++);
    await openIn(t, g, pic(6));
    expect(asked, 0);
    await swipe(t, 400);
    expect(asked, 1, reason: 'standing on the first one');
    g.items = [pic(3), pic(4), pic(5), pic(6)];
    await t.pumpAndSettle();
    expect(onScreen(t), '0005@2', reason: 'the picture on screen stays');
    await swipe(t, 400);
    expect(onScreen(t), '0004@1');
  });

  testWidgets('without a gallery, one item and no pages', (t) async {
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) => TextButton(
            onPressed: () => MediaViewerPage.open(c, pic(9)),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.byType(PageView), findsNothing);
    expect(find.byType(MediaViewerItem), findsOneWidget);
  });

  testWidgets('a document opens alone even inside a gallery', (t) async {
    final g = ListMediaGallerySource([pic(1), pic(2)]);
    await openIn(t, g, pic(7, 'pdf'));
    expect(find.byType(PageView), findsNothing);
  });

  test('items are pictures and videos, each file once', () {
    final g = ListMediaGallerySource([
      pic(1),
      pic(2, 'mp4'),
      pic(1),
      pic(3, 'pdf'),
      pic(4, 'mp3'),
    ]);
    expect(g.items.map((r) => r.ext), ['jpg', 'mp4']);
    var told = 0;
    g.addListener(() => told++);
    g.items = [pic(1), pic(2, 'mp4')];
    expect(told, 0, reason: 'the same list is no change');
  });

  testWidgets('a lazy source computes only when read, tells after the change', (
    t,
  ) async {
    var runs = 0;
    var list = [pic(1)];
    final g = LazyMediaGallerySource(() {
      runs++;
      return list;
    });
    g.invalidate();
    g.invalidate();
    expect(runs, 0, reason: 'nobody read it');
    expect(g.items.length, 1);
    expect(runs, 1);
    var told = 0;
    g.addListener(() => told++);
    list = [pic(1), pic(2)];
    g.invalidate();
    expect(told, 0, reason: 'not inside the change');
    await t.pump();
    expect(told, 1);
    expect(g.items.length, 2);
  });
}

/// A chat bubble's words carrying [refs].
Map<String, dynamic> msg(
  String mid,
  List<MediaRef> refs, {
  bool deleted = false,
}) => {
  'mid': mid,
  'from': 'X1ABCD',
  'dir': 'in',
  'ts': 1765900000,
  'text': refs.map((r) => 'file:${r.sha256}.${r.ext}').join(' '),
  if (deleted) 'deleted': true,
};

void chatMain() {
  testWidgets(
    'a chat gives its bubbles the pictures of its messages, in order',
    (t) async {
      final older = <String>[];
      var messages = [
        msg('m1', [pic(1)]),
        msg('m2', [pic(2), pic(3, 'pdf'), pic(4, 'mp4')]),
        msg('m3', [pic(5)], deleted: true),
        msg('m4', [pic(6)]),
      ];
      Widget chat() => MaterialApp(
        home: Scaffold(
          body: ChatViewField(
            fieldName: 'rooms_chat',
            label: '',
            fill: true,
            messages: messages,
            onSend: (_, _) {},
            onOlder: older.add,
          ),
        ),
      );
      await t.pumpWidget(chat());
      final at = t.element(find.byType(MediaThumbnail).first);
      final g = MediaGallery.maybeOf(at)!;
      expect(
        g.items.map((r) => r.sha256.substring(39)),
        ['0001', '0002', '0004', '0006'],
        reason:
            'pictures and videos, oldest first; no document, '
            'nothing from a withdrawn message',
      );
      var told = 0;
      g.addListener(() => told++);
      messages = [
        msg('m0', [pic(7)]),
        ...messages,
      ];
      await t.pumpWidget(chat());
      await t.pump();
      expect(told, 1, reason: 'an open viewer hears of the older page');
      expect(g.items.first.sha256.substring(39), '0007');
      g.wantOlder();
      expect(older, ['m0'], reason: 'asked for what came before the oldest');
    },
  );
}
