// One draft for every composer (compose_draft.dart): the chat's, the Status
// feed's and its thread page's carry attachments and a link's card the same
// way. Status keeps a post to one packet (2026-12-06): one file, the words
// making room for it, the card in the largest form that still fits.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/widgets/activity_feed.dart';
import 'package:xprs/wapp/geoui/widgets/compose_draft.dart';
import 'package:xprs/wapp/geoui/widgets/xprs_md_text.dart';
import 'package:xprs/wapp/link_cards.dart';

const _sha = 'A6CIaMWn2YqtvxOsXv_PyxY_d7M3IJaYgeBjW5pmS-w';
const _pic = 'nYxKzGm4vT2pQ8dW5jR7cL0aFbNs9hUe3oXiC6EkM1w';

void main() {
  const url = 'https://example.org/harbour-news';
  const card = LinkCard(
      url: url, title: 'Harbour news', summary: 'Boats in', site: 'example.org', token: 'file:$_pic.jpg');

  test('the card goes in the largest form that fits', () {
    final d = ComposeDraft()
      ..cardUrl = url
      ..card = card;
    const words = 'look $url';
    final full = d.finish(words);
    expect(full, contains('Harbour news'));
    expect(full, endsWith('file:$_pic.jpg'));
    // Room for the picture but not the card's words.
    final picOnly = d.finish(words, fits: (t) => !t.contains('Harbour'));
    expect(picOnly, '$words file:$_pic.jpg');
    // No room for the picture at all: the card's words go without it.
    final wordsOnly = d.finish(words, fits: (t) => !t.contains('file:'));
    expect(wordsOnly, contains('Harbour news'));
    expect(wordsOnly, isNot(contains(_pic)));
    // Room for nothing more.
    expect(d.finish(words, fits: (t) => t == words), words);
    // A link the words no longer hold brings no card.
    expect(d.finish('no link'), 'no link');
    d.dispose();
  });

  test("the person's own file comes first: the card's picture stays home", () async {
    final d = ComposeDraft()
      ..cardUrl = url
      ..card = card;
    await d.attach(() async => 'file:$_sha.jpg');
    final out = d.finish('look $url');
    expect(out, endsWith('file:$_sha.jpg'));
    expect(out, isNot(contains(_pic)));
    d.dispose();
  });

  test('a one-packet feed carries one file', () async {
    final d = ComposeDraft(maxFiles: 1);
    await d.attach(() async => 'file:$_sha.jpg');
    expect(d.canAttach, isFalse);
    await d.attach(() async => 'file:$_pic.jpg');
    expect(d.pending, hasLength(1));
    d.removeAttachment(0);
    expect(d.canAttach, isTrue);
    d.dispose();
  });

  test('sealed to one person, a link stays whole: its card goes without the picture',
      () {
    const wiki = 'https://en.wikipedia.org/wiki/Bulletin_board_system';
    final d = ComposeDraft()
      ..cardUrl = wiki
      ..card = const LinkCard(
          url: wiki,
          title: 'Bulletin board system',
          summary: 'A computer server running software',
          site: 'en.wikipedia.org',
          token: 'file:$_pic.jpg');
    bool fits(String t) => sealedFits(t, from: 'X1PT9T', to: 'X1EPZ2');
    final out = d.finish('see $wiki', fits: fits);
    expect(out, contains(wiki), reason: 'the link whole');
    expect(out, contains('Bulletin board system'), reason: 'the card line');
    expect(out, isNot(contains('file:')), reason: 'no picture');
    // Not sealed (no check): the picture goes as before.
    expect(d.finish('see $wiki'), endsWith('file:$_pic.jpg'));
    // A short message beside a picture is fine sealed.
    expect(fits('hello file:$_pic.jpg'), isTrue);
    d.dispose();
  });

  test('one visit to the picker stages every file it brings', () async {
    final d = ComposeDraft();
    await d.attach(() async => 'file:$_sha.jpg file:$_pic.pdf');
    expect(d.pending.map((p) => p.token),
        ['file:$_sha.jpg', 'file:$_pic.pdf']);
    // The same file picked again is not staged twice.
    await d.attach(() async => 'file:$_sha.jpg');
    expect(d.pending, hasLength(2));
    d.dispose();
  });

  test('several files are several messages, the words with the first',
      () async {
    final d = ComposeDraft();
    expect(d.finishEach(''), isEmpty);
    expect(d.finishEach('just words'), ['just words']);
    await d.attach(() async => 'file:$_sha.jpg file:$_pic.pdf');
    // One file per message (XPRS.md 7.7.7).
    expect(d.finishEach('the mast'),
        ['the mast file:$_sha.jpg', 'file:$_pic.pdf']);
    expect(d.finishEach(''), ['file:$_sha.jpg', 'file:$_pic.pdf']);
    // Nothing was taken out of the draft by asking.
    expect(d.pending, hasLength(2));
    d.removeAttachment(1);
    expect(d.finishEach('the mast'), ['the mast file:$_sha.jpg']);
    d.dispose();
  });

  testWidgets('the Status composer counts what is left of its packet', (t) async {
    final measured = <String>[];
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ActivityFeed(
          posts: const [],
          hint: 'Say something',
          onSend: (_) {},
          onAttach: () async => 'file:$_sha.jpg',
          room: (text, {replyTo}) {
            measured.add(text);
            return 100 - text.length;
          },
        ),
      ),
    ));
    await t.tap(find.text('Say something')); // open the composer
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'hello');
    await t.pump();
    expect(find.text('95'), findsOneWidget, reason: 'the room the feed measured');
    await t.tap(find.byIcon(Icons.attach_file));
    await t.pump();
    expect(measured.last, 'hello file:$_sha.jpg', reason: 'the file is measured with the words');
    final attach = t.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.attach_file));
    expect(attach.onPressed, isNull, reason: 'one file per post');
    await t.pump(const Duration(seconds: 1)); // the link wait
  });

  // Found on the desktop (2026-12-06): with nothing typed, the paperclip's
  // tap counted as a tap away from the text box and closed the composer
  // before the picker opened.
  testWidgets('an empty composer opens the picker, and stays open', (t) async {
    var asked = 0;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ActivityFeed(
          posts: const [],
          hint: 'Say something',
          onSend: (_) {},
          onAttach: () async {
            asked++;
            return 'file:$_sha.jpg';
          },
          room: (text, {replyTo}) => 100 - text.length,
        ),
      ),
    ));
    await t.tap(find.text('Say something'));
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.attach_file));
    await t.pump();
    expect(asked, 1, reason: 'the picker was asked');
    expect(find.byType(TextField), findsOneWidget, reason: 'the composer is still open');
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('a post names people that can be tapped, and folds when long', (t) async {
    final tapped = <String>[];
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: XprsMdText('ask @X1ABCD about it ${'word ' * 200}',
            style: const TextStyle(fontSize: 14),
            linkColor: Colors.blue,
            mutedColor: Colors.grey,
            collapseAfter: 100,
            onMention: tapped.add),
      ),
    ));
    expect(find.text('More'), findsOneWidget);
    await t.tapAt(t.getTopLeft(find.byType(RichText).first) + const Offset(60, 8));
    expect(tapped, ['X1ABCD']);
    await t.tap(find.text('More'));
    await t.pump();
    expect(find.text('Less'), findsOneWidget);
  });
}
