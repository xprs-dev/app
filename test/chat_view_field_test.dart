// The chat composer's contract with the wapp: a reply is the words and the
// id they answer, a heart is the id and whether it is liked -- two asks,
// never text. Writing them into the words ("+9eb5 OK", "+like:9eb5 ...") is
// how a reply once rendered its marker as a bubble and how an open group's
// likes went on the air as messages.
import 'package:xprs/wapp/geoui/widgets/chat_refs.dart';
import 'package:xprs/wapp/geoui/widgets/chat_view_field.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'i18n_english.dart';

Map<String, dynamic> msg(
  String text, {
  String dir = 'in',
  String from = 'X1A33T',
  String mid = '',
  String parent = '',
  int likes = 0,
  bool liked = false,
}) =>
    {
      'dir': dir,
      'from': from,
      'text': text,
      'time': '13:33',
      if (mid.isNotEmpty) 'mid': mid,
      if (parent.isNotEmpty) 'parent': parent,
      if (likes > 0) 'likes': likes,
      if (liked) 'liked': true,
    };

void main() {
  installEnglishForTest();
  late List<String> sent;

  Future<void> pump(WidgetTester tester, List<Map<String, dynamic>> messages,
      {Size size = const Size(1000, 800)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ChatViewField(
          fieldName: 'chat',
          label: 'Chat',
          fill: true,
          messages: messages,
          onSend: (t, p) => sent.add(p.isEmpty ? t : '$p|$t'),
          onLike: (mid, on) => sent.add('${on ? 'like' : 'unlike'}:$mid'),
        ),
      ),
    ));
    await tester.pump();
  }

  setUp(() => sent = <String>[]);

  // XPRS.md 7.5.2 and 7.5.3: what the words name opens, the box offers the
  // @ / # word being typed, and what is sent is uppercase.
  group('mentions and group names', () {
    late List<String> did;
    Future<void> pumpRefs(WidgetTester tester, List<Map<String, dynamic>> m,
        {String self = ''}) async {
      did = <String>[];
      tester.view.physicalSize = const Size(1000, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ChatViewField(
            fieldName: 'chat',
            label: 'Chat',
            fill: true,
            messages: m,
            onSend: (t, p) => sent.add(t),
            self: self,
            onMention: (c) => did.add('@$c'),
            onGroup: (g) => did.add('#$g'),
            onSuggest: (q) => did.add('q:$q'),
          ),
        ),
      ));
      await tester.pump();
    }

    bool tapSpan(WidgetTester tester, String word) {
      for (final rt in tester.widgetList<RichText>(find.byType(RichText))) {
        var hit = false;
        rt.text.visitChildren((span) {
          if (span is TextSpan && span.text == word && span.recognizer is TapGestureRecognizer) {
            (span.recognizer as TapGestureRecognizer).onTap!();
            hit = true;
            return false;
          }
          return true;
        });
        if (hit) return true;
      }
      return false;
    }

    testWidgets('a mention and a group name in a bubble open what they name',
        (tester) async {
      await pumpRefs(tester,
          [msg('ask @X1QZ3N in #LISBOA, #lisboa or #русский', mid: 'a1')]);
      expect(tapSpan(tester, '@X1QZ3N'), isTrue);
      expect(tapSpan(tester, '#LISBOA'), isTrue);
      // Any case, any script: the group is the name in uppercase (7.5.3).
      expect(tapSpan(tester, '#lisboa'), isTrue);
      expect(tapSpan(tester, '#русский'), isTrue);
      expect(did, ['@X1QZ3N', '#LISBOA', '#LISBOA', '#РУССКИЙ']);
    });

    testWidgets('your own mention is drawn but opens nothing', (tester) async {
      await pumpRefs(tester, [msg('hi @X1TEST-2 and @X1QZ3N', mid: 'a2')], self: 'X1TEST');
      expect(tapSpan(tester, '@X1TEST-2'), isFalse);
      expect(tapSpan(tester, '@X1QZ3N'), isTrue);
      expect(did, ['@X1QZ3N']);
    });

    testWidgets('typing an @ word asks, the answer is offered, a pick fills it in',
        (tester) async {
      await pumpRefs(tester, const []);
      await tester.enterText(find.byType(TextField), 'hi @x1');
      await tester.pump();
      expect(did, contains('q:@X1'));
      ChatRefsBus.publishSuggest({
        'q': '@X1',
        'items': [
          {'value': '@X1ANA', 'label': 'Ana'},
          {'value': '@X3MAST', 'label': 'Hill mast'},
        ],
      });
      await tester.pump();
      expect(find.text('@X1ANA · Ana'), findsOneWidget);
      expect(find.textContaining('@X3MAST'), findsNothing, reason: 'not what is typed');
      await tester.tap(find.text('@X1ANA · Ana'));
      await tester.pump();
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'hi @X1ANA ');
    });

    testWidgets('what is sent writes mentions and group names uppercase',
        (tester) async {
      await pumpRefs(tester, const []);
      await tester.enterText(find.byType(TextField), 'ask @x1qz3n in #lisboa, mail me@x1qz3n');
      await tester.pump();
      await tester.tap(find.byIcon(Icons.send));
      await tester.pump();
      expect(sent, ['ask @X1QZ3N in #LISBOA, mail me@x1qz3n']);
    });
  });

  group('the heart', () {
    // A like names the message by its id; the wapp asks the core for the
    // reaction (XPRS.md 7.5). Never words.
    testWidgets('asks for a like on the message by its id',
        (tester) async {
      await pump(tester, [msg('smth', mid: '9eb5')]);
      await tester.tap(find.byIcon(Icons.favorite_border).first);
      await tester.pump();
      expect(sent, ['like:9eb5']);
    });

    testWidgets('sends an unlike when already liked', (tester) async {
      await pump(tester, [msg('smth', mid: '9eb5', likes: 1, liked: true)]);
      await tester.tap(find.byIcon(Icons.favorite).first);
      await tester.pump();
      expect(sent, ['unlike:9eb5']);
    });

    // Whatever the message, the like names only its id.
    testWidgets('names only the id on a long message', (tester) async {
      await pump(tester, [msg('x' * 3000, mid: '9eb5')]);
      await tester.tap(find.byIcon(Icons.favorite_border).first);
      await tester.pump();
      expect(sent.single.length, lessThan(40));
    });

    // A media-only bubble is liked the same way.
    testWidgets('likes a message with no text by its id', (tester) async {
      await pump(tester, [msg('', mid: '9eb5')]);
      await tester.tap(find.byIcon(Icons.favorite_border).first);
      await tester.pump();
      expect(sent, ['like:9eb5']);
    });

    // Without a mid there is nothing to vote on — offering the heart would
    // send a vote naming nothing.
    testWidgets('is not offered on a message with no id', (tester) async {
      await pump(tester, [msg('smth')]);
      expect(find.byIcon(Icons.favorite_border), findsNothing);
    });

    // Our own bubble shows the tally, never a button: liking yourself is not a
    // thing, and a 0 tally is noise.
    testWidgets('on our own message shows the count and does not vote',
        (tester) async {
      await pump(tester, [
        msg('mine', dir: 'out', mid: 'aa11'),
        msg('mine liked', dir: 'out', mid: 'bb22', likes: 2),
      ]);
      // Nothing at all on the un-liked one, a tally on the other. The heart is
      // FILLED: on our own message it cannot mean "I liked this" (we do not
      // like our own), so it means "this has been liked". It used to draw the
      // hollow outline beside a count of 2, which read as nobody had.
      expect(find.byIcon(Icons.favorite_border), findsNothing);
      expect(find.byIcon(Icons.favorite), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      // Still read-only: tapping our own tally must not cast a vote.
      await tester.tap(find.byIcon(Icons.favorite));
      await tester.pump();
      expect(sent, isEmpty);
    });
  });

  group('replying', () {
    testWidgets('puts the parent id on the wire, not in the text',
        (tester) async {
      await pump(tester, [msg('smth', mid: '9eb5')]);
      await tester.tap(find.text('Reply').first);
      await tester.pump();
      await tester.enterText(find.byType(TextField).last, 'OK');
      await tester.tap(find.byIcon(Icons.send));
      await tester.pump();
      expect(sent, ['9eb5|OK']);
    });

    // The words come right after Reply: the first keys used to go nowhere
    // on the desktop because the box did not have the cursor.
    testWidgets('Reply puts the cursor in the box', (tester) async {
      await pump(tester, [msg('smth', mid: '9eb5')]);
      final field = find.byType(TextField).last;
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isFalse);
      await tester.tap(find.text('Reply').first);
      await tester.pump();
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    });

    testWidgets('a plain message carries no marker', (tester) async {
      await pump(tester, [msg('smth', mid: '9eb5')]);
      await tester.enterText(find.byType(TextField).last, 'hello');
      await tester.tap(find.byIcon(Icons.send));
      await tester.pump();
      expect(sent, ['hello']);
    });

    testWidgets('quotes the parent it is threaded under', (tester) async {
      await pump(tester, [
        msg('smth', mid: '9eb5'),
        msg('OK', dir: 'out', from: 'X16JK8', mid: 'aa11', parent: '9eb5'),
      ]);
      // The quote shows the parent's text, so the reply reads as an answer.
      expect(find.textContaining('smth'), findsWidgets);
      expect(find.text('OK'), findsOneWidget);
    });
  });

  // Sending rebuilds the thread; the composer used to lose focus with it, so
  // every second message needed a click back into the field.
  testWidgets('the composer keeps focus after sending', (tester) async {
    await pump(tester, [msg('smth', mid: '9eb5')]);
    final field = find.byType(TextField).last;
    await tester.tap(field);
    await tester.pump();
    await tester.enterText(field, 'first');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();

    final node = tester.widget<TextField>(field).focusNode;
    expect(node, isNotNull, reason: 'the composer needs a focus node to keep');
    expect(node!.hasFocus, isTrue);

    // And the field is empty and ready, so the next message needs no click.
    expect(tester.widget<TextField>(field).controller!.text, '');
  });

  // A phone messenger shows nothing until the message is somewhere. There is no
  // server here to take custody, so "pending" is a real and sometimes long
  // state — a tick on a message nobody has received is a lie the user acts on.
  group('delivery ticks', () {
    testWidgets('an unacknowledged message shows no tick at all',
        (tester) async {
      await pump(tester, [msg('on my way', dir: 'out', mid: 'aa11')]);
      expect(find.byIcon(Icons.done), findsNothing);
      expect(find.byIcon(Icons.done_all), findsNothing);
    });

    testWidgets('reaching the other device is a single tick', (tester) async {
      await pump(tester, [
        {...msg('on my way', dir: 'out', mid: 'aa11'), 'status': 'delivered'}
      ]);
      expect(find.byIcon(Icons.done), findsOneWidget);
      expect(find.byIcon(Icons.done_all), findsNothing);
    });

    testWidgets('being read is a double tick', (tester) async {
      await pump(tester, [
        {...msg('on my way', dir: 'out', mid: 'aa11'), 'status': 'read'}
      ]);
      expect(find.byIcon(Icons.done_all), findsOneWidget);
      expect(find.byIcon(Icons.done), findsNothing);
    });

    testWidgets('their messages never carry our ticks', (tester) async {
      await pump(tester, [
        {...msg('hello', mid: 'bb22'), 'status': 'read'}
      ]);
      expect(find.byIcon(Icons.done), findsNothing);
      expect(find.byIcon(Icons.done_all), findsNothing);
    });
  });

  group('the day a message fell on', () {
    // Pinned "now": a Wednesday, so the weekday branch is unambiguous.
    final now = DateTime(2026, 9, 9, 15, 30);

    test('today and yesterday are named, not dated', () {
      expect(chatDayLabel('2026-09-09', now: now), 'Today');
      expect(chatDayLabel('2026-09-08', now: now), 'Yesterday');
    });

    test('the last week reads as a weekday', () {
      expect(chatDayLabel('2026-09-07', now: now), 'Monday');
      expect(chatDayLabel('2026-09-04', now: now), 'Friday');
    });

    test('older this year drops the year; older still keeps it', () {
      expect(chatDayLabel('2026-09-02', now: now), '2 September');
      expect(chatDayLabel('2026-01-31', now: now), '31 January');
      expect(chatDayLabel('2025-12-25', now: now), '25 December 2025');
    });

    test('a time of day never changes the answer', () {
      expect(chatDayLabel('2026-09-09', now: DateTime(2026, 9, 9, 0, 0)), 'Today');
      expect(chatDayLabel('2026-09-09', now: DateTime(2026, 9, 9, 23, 59)), 'Today');
    });

    test('something unparseable is returned as it came, not invented', () {
      expect(chatDayLabel('', now: now), '');
      expect(chatDayLabel('not a date', now: now), 'not a date');
    });
  });

  group('every 1:1 bubble shows its lock', () {
    testWidgets('sealed shows a closed lock, clear text an open one',
        (tester) async {
      await pump(tester, [
        {...msg('sealed words', mid: 'a1'), 'enc': true},
        {...msg('clear words', dir: 'out', mid: 'a2'), 'plain': true},
      ]);
      expect(find.byIcon(Icons.lock), findsOneWidget);
      expect(find.byIcon(Icons.lock_open), findsOneWidget);
    });

    testWidgets('a message with no statement (a group) shows no lock',
        (tester) async {
      await pump(tester, [msg('hello group', mid: 'g1')]);
      expect(find.byIcon(Icons.lock), findsNothing);
      expect(find.byIcon(Icons.lock_open), findsNothing);
    });

    testWidgets('the composer lock follows the conversation, and flips it',
        (tester) async {
      var taps = 0;
      Future<void> withLock(bool on) async {
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: ChatViewField(
              fieldName: 'chat',
              label: 'Chat',
              fill: true,
              messages: const [],
              onSend: (t, p) => sent.add(p.isEmpty ? t : '$p|$t'),
          onLike: (mid, on) => sent.add('${on ? 'like' : 'unlike'}:$mid'),
              privacyOn: on,
              onTogglePrivacy: () => taps++,
            ),
          ),
        ));
        await tester.pump();
      }

      await withLock(true);
      expect(find.byIcon(Icons.lock), findsOneWidget);
      await tester.tap(find.byIcon(Icons.lock));
      expect(taps, 1);
      await withLock(false);
      expect(find.byIcon(Icons.lock_open), findsOneWidget);
    });
  });

  group('the composer on a narrow screen', () {
    // A long message used to be squeezed into a column between the attach, lock
    // and send buttons. Past one line the text takes the whole pill and the
    // tools drop to its right-hand corner.
    testWidgets('a long message moves the buttons below, to the right',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ChatViewField(
            fieldName: 'chat',
            label: 'Chat',
            fill: true,
            messages: const [],
            onSend: (t, p) => sent.add(p.isEmpty ? t : '$p|$t'),
          onLike: (mid, on) => sent.add('${on ? 'like' : 'unlike'}:$mid'),
            onAttach: () async => null,
            onTogglePrivacy: () {},
          ),
        ),
      ));
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pump();

      final field = find.byType(TextField);
      final send = find.byIcon(Icons.send);

      // One short line: the buttons sit beside the text.
      await tester.enterText(field, 'hi');
      await tester.pump();
      final shortField = tester.getRect(field);
      final shortSend = tester.getRect(send);
      expect(shortSend.left, greaterThan(shortField.right - 1),
          reason: 'beside the field');

      // A long one: the field takes the width and the buttons go underneath.
      await tester.enterText(
          field,
          'this message is long enough that it cannot possibly fit on a '
          'single line of a phone held upright, so it wraps');
      await tester.pump();
      final longField = tester.getRect(field);
      final longSend = tester.getRect(send);
      expect(longSend.top, greaterThanOrEqualTo(longField.bottom - 1),
          reason: 'below the text');
      expect(longSend.right, greaterThan(300), reason: 'at the right edge');
      expect(longField.width, greaterThan(shortField.width),
          reason: 'the text uses the full width');
      expect(find.byIcon(Icons.attach_file), findsOneWidget);
      expect(tester.getRect(find.byIcon(Icons.attach_file)).top,
          greaterThanOrEqualTo(longField.bottom - 1));

      // Back to one line when the text is cleared, and still typing in it.
      await tester.enterText(field, '');
      await tester.pump();
      expect(tester.getRect(send).left,
          greaterThan(tester.getRect(field).right - 1));
    });

    testWidgets('moving the buttons keeps the field focused', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ChatViewField(
            fieldName: 'chat',
            label: 'Chat',
            fill: true,
            messages: const [],
            onSend: (t, p) => sent.add(p.isEmpty ? t : '$p|$t'),
          onLike: (mid, on) => sent.add('${on ? 'like' : 'unlike'}:$mid'),
            onAttach: () async => null,
          ),
        ),
      ));
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pump();
      await tester.tap(find.byType(TextField));
      await tester.pump();
      await tester.enterText(
          find.byType(TextField),
          'this message is long enough that it cannot possibly fit on a '
          'single line of a phone held upright, so it wraps');
      await tester.pump();
      final focused = tester
          .widget<EditableText>(find.byType(EditableText))
          .focusNode
          .hasFocus;
      expect(focused, isTrue);
    });
  });

  group('correcting and withdrawing what was said (XPRS.md 7.8)', () {
    Future<void> pumpWith(WidgetTester tester, List<Map<String, dynamic>> messages,
        {bool moderator = false,
        void Function(Map<String, dynamic>, String)? onEdit,
        void Function(Map<String, dynamic>)? onUnsend,
        void Function(Map<String, dynamic>)? onHistory}) async {
      tester.view.physicalSize = const Size(600, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ChatViewField(
            fieldName: 'chat',
            label: 'Chat',
            fill: true,
            messages: messages,
            onSend: (t, p) => sent.add(p.isEmpty ? t : '$p|$t'),
          onLike: (mid, on) => sent.add('${on ? 'like' : 'unlike'}:$mid'),
            onEdit: onEdit,
            onUnsend: onUnsend,
            onHistory: onHistory,
            canModerate: moderator,
          ),
        ),
      ));
      await tester.pump();
    }

    testWidgets('an edited message says edited, a moderated one says by whom',
        (tester) async {
      await pumpWith(tester, [
        {...msg('new wording', mid: 'a1', dir: 'out'), 'edited': true},
        {
          ...msg('[removed]', mid: 'a2', from: 'X1PZ4Q'),
          'edited': true,
          'editedBy': 'X32DVA'
        },
      ]);
      expect(find.text('edited'), findsOneWidget);
      expect(find.text('edited by moderator X32DVA'), findsOneWidget);
    });

    testWidgets('a withdrawn message is a place that says so, with no words',
        (tester) async {
      await pumpWith(tester, [
        {...msg('', mid: 'a1', dir: 'out'), 'deleted': true},
        {...msg('', mid: 'a2', from: 'X1PZ4Q'), 'deleted': true, 'editedBy': 'X32DVA'},
      ]);
      expect(find.text('This message was deleted'), findsOneWidget);
      expect(find.text('Removed by moderator X32DVA'), findsOneWidget);
    });

    testWidgets('our own message offers Edit and Delete for everyone',
        (tester) async {
      await pumpWith(tester, [msg('mine', mid: 'a1', dir: 'out')],
          onEdit: (_, _) {}, onUnsend: (_) {});
      await tester.longPress(find.text('mine'));
      await tester.pumpAndSettle();
      expect(find.text('Edit'), findsOneWidget);
      expect(find.text('Delete for everyone'), findsOneWidget);
    });

    testWidgets('somebody else\'s is offered nothing, unless we are a moderator',
        (tester) async {
      await pumpWith(tester, [msg('theirs', mid: 'a1')],
          onEdit: (_, _) {}, onUnsend: (_) {});
      await tester.longPress(find.text('theirs'));
      await tester.pumpAndSettle();
      expect(find.text('Edit'), findsNothing);
      expect(find.text('Delete for everyone'), findsNothing);
      await tester.tapAt(const Offset(10, 10)); // close the menu
      await tester.pumpAndSettle();
      await pumpWith(tester, [msg('theirs', mid: 'a1')],
          moderator: true, onEdit: (_, _) {}, onUnsend: (_) {});
      await tester.longPress(find.text('theirs'));
      await tester.pumpAndSettle();
      expect(find.text('Edit as moderator'), findsOneWidget);
      expect(find.text('Remove as moderator'), findsOneWidget);
    });

    testWidgets('Edit puts the words in the composer, and send corrects them',
        (tester) async {
      final calls = <String>[];
      await pumpWith(tester, [msg('meet at six', mid: 'a1', dir: 'out')],
          onEdit: (m, t) => calls.add('${m['mid']}=$t'), onUnsend: (_) {});
      await tester.longPress(find.text('meet at six'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Editing'), findsOneWidget);
      final field = find.byType(TextField);
      expect(tester.widget<TextField>(field).controller!.text, 'meet at six');
      await tester.enterText(field, 'meet at seven');
      await tester.tap(find.byIcon(Icons.send));
      await tester.pump();
      expect(calls, ['a1=meet at seven']);
      expect(sent, isEmpty, reason: 'a correction is not a new message');
      expect(find.textContaining('Editing'), findsNothing);
    });

    testWidgets('sending the words unchanged is not an edit', (tester) async {
      final calls = <String>[];
      await pumpWith(tester, [msg('same', mid: 'a1', dir: 'out')],
          onEdit: (m, t) => calls.add(t), onUnsend: (_) {});
      await tester.longPress(find.text('same'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.send));
      await tester.pump();
      expect(calls, isEmpty);
    });

    // On a phone the keyboard's key is Enter and adds a line; the button
    // beside the message sends. A line break travels as U+2028 (4.11).
    testWidgets('on a phone Enter adds a line and the button sends',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      sent.clear();
      await pumpWith(tester, const []);
      final field = find.byType(TextField);
      final tf = tester.widget<TextField>(field);
      expect(tf.textInputAction, TextInputAction.newline);
      expect(tf.keyboardType, TextInputType.multiline);
      await tester.enterText(field, 'first\nsecond');
      await tester.pump();
      expect(sent, isEmpty);
      await tester.tap(find.byIcon(Icons.send));
      await tester.pump();
      expect(sent, ['first\u2028second']);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('with a real keyboard Enter still sends', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      sent.clear();
      await pumpWith(tester, const []);
      final field = find.byType(TextField);
      expect(tester.widget<TextField>(field).textInputAction, TextInputAction.send);
      await tester.enterText(field, 'one line');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump();
      expect(sent, ['one line']);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('Delete for everyone asks first, then withdraws', (tester) async {
      final gone = <String>[];
      await pumpWith(tester, [msg('regret', mid: 'a1', dir: 'out')],
          onEdit: (_, _) {}, onUnsend: (m) => gone.add('${m['mid']}'));
      await tester.longPress(find.text('regret'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete for everyone'));
      await tester.pumpAndSettle();
      expect(find.textContaining('cannot be undone'), findsOneWidget);
      expect(gone, isEmpty, reason: 'nothing until it is confirmed');
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(gone, ['a1']);
    });

    testWidgets('Info offers the edit history for an edited message only',
        (tester) async {
      final asked = <String>[];
      await pumpWith(
          tester,
          [
            {...msg('new', mid: 'a1', dir: 'out'), 'edited': true},
            msg('plain', mid: 'a2', dir: 'out'),
          ],
          onEdit: (_, _) {},
          onUnsend: (_) {},
          onHistory: (m) => asked.add('${m['mid']}'));
      await tester.longPress(find.text('new'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Info'));
      await tester.pumpAndSettle();
      expect(find.text('Edit history'), findsOneWidget);
      await tester.tap(find.text('Edit history'));
      await tester.pumpAndSettle();
      expect(asked, ['a1']);
      // Info is a page now (MessageInfoPage): back to the conversation.
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.longPress(find.text('plain'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Info'));
      await tester.pumpAndSettle();
      expect(find.text('Edit history'), findsNothing);
    });
  });

  group('talking to a bot (XPRS.md 3.3)', () {
    testWidgets('a slash word in a bot\'s message sends itself when tapped',
        (tester) async {
      await pump(tester, [
        msg('I know: /forecast /open', from: 'X2WX7K', mid: 'b1'),
      ]);
      final rich = tester.widget<RichText>(find.byWidgetPredicate((w) =>
          w is RichText && w.text.toPlainText() == 'I know: /forecast /open'));
      TapGestureRecognizer? tap;
      rich.text.visitChildren((span) {
        if (span is TextSpan && span.text == '/forecast') {
          tap = span.recognizer as TapGestureRecognizer?;
          return false;
        }
        return true;
      });
      expect(tap, isNotNull, reason: 'the word is a button');
      tap!.onTap!();
      expect(sent, ['/forecast']);
    });

    testWidgets('a person\'s slash word is only words', (tester) async {
      await pump(tester, [msg('see /etc/hosts or /help', from: 'X1A33T')]);
      expect(find.text('see /etc/hosts or /help'), findsOneWidget);
    });

    testWidgets('a slash typed first offers the words the bot named',
        (tester) async {
      await pump(tester, [
        msg('I know: /forecast /open', from: 'X2WX7K', mid: 'b1'),
      ]);
      expect(find.byType(ActionChip), findsNothing);
      await tester.enterText(find.byType(TextField), '/');
      await tester.pump();
      expect(find.widgetWithText(ActionChip, '/forecast'), findsOneWidget);
      expect(find.widgetWithText(ActionChip, '/open'), findsOneWidget);
      expect(find.widgetWithText(ActionChip, '/help'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '/f');
      await tester.pump();
      expect(find.widgetWithText(ActionChip, '/open'), findsNothing);
      await tester.tap(find.widgetWithText(ActionChip, '/forecast'));
      await tester.pump();
      expect(sent, ['/forecast']);
      expect(find.byType(ActionChip), findsNothing, reason: 'the box is empty');
      // Let the link-card pause run out.
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('no bot here, no offer', (tester) async {
      await pump(tester, [msg('hello', from: 'X1A33T')]);
      await tester.enterText(find.byType(TextField), '/');
      await tester.pump();
      expect(find.byType(ActionChip), findsNothing);
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('a message with hidden text (XPRS.md 6.2.1)', () {
    testWidgets('its other words are formatted before it is opened',
        (tester) async {
      await pump(tester, [
        {
          ...msg('things like **markdown** or \u2588\u2588\u2588\u2588 messages',
              mid: 'c3d4e5', dir: 'out'),
          'obfuscated': true,
          'tip': 'Tap to reveal hidden text',
        },
      ]);
      expect(find.textContaining('**markdown**'), findsNothing,
          reason: 'the marks are formatting, not words');
      final rich = tester.widgetList<RichText>(find.byType(RichText)).firstWhere(
          (w) => w.text.toPlainText().contains('markdown'));
      var bold = false;
      rich.text.visitChildren((span) {
        if (span is TextSpan &&
            span.text == 'markdown' &&
            span.style?.fontWeight == FontWeight.w700) {
          bold = true;
        }
        return true;
      });
      expect(bold, isTrue);
      expect(find.text('Tap to reveal hidden text'), findsOneWidget);
    });
  });
}
