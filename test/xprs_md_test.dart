// The app's formatted-text reader (lib/util/xprs_md.dart) against its cases
// (test/xprs_md_cases.json), plus the span view XprsMdText draws from.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/util/xprs_md.dart';

String _esc(String s, {bool quote = false}) {
  var r = s.replaceAll('&', '&amp;');
  if (quote) r = r.replaceAll('"', '&quot;');
  return r.replaceAll('<', '&lt;');
}

final _opts = XprsMdHtml(
  img: (r, a) => '<img src="$r" alt="${_esc(a, quote: true)}">',
  file: (r, l) => '<a data-ref="$r">${_esc(l)}</a>',
  mention: (c) => '<span class="at">@$c</span>',
  group: (g) => '<span class="hash">#$g</span>',
);

List<String> line(String s) =>
    [for (final x in parseXprsMdInline(s)) x.toString()];

void main() {
  final doc = jsonDecode(File('test/xprs_md_cases.json').readAsStringSync())
      as Map<String, dynamic>;
  group('cases', () {
    for (final v in (doc['vectors'] as List).cast<Map<String, dynamic>>()) {
      test(v['name'], () {
        expect(xprsMdToHtml(v['input'] as String, _opts), v['html']);
        expect(xprsMdToHtml(v['input'] as String), v['plain']);
      });
    }
  });

  test('spans: links, emphasis, code', () {
    expect(line('see https://xprs.dev.'),
        ['see ', 'https://xprs.dev|u=https://xprs.dev', '.']);
    expect(line('**https://a.org**'), ['https://a.org|b|u=https://a.org']);
    expect(line('*a **b** c*'), ['a |i', 'b|b|i', ' c|i']);
    expect(line('`<b>` & x'), ['<b>|c', ' & x']);
  });

  test('spans: mentions and references', () {
    expect(line('hi @X1QZ3N'), ['hi ', '@X1QZ3N|@=X1QZ3N']);
    expect(line('see #LISBOA and #lisboa'),
        ['see ', '#LISBOA|#=LISBOA', ' and ', '#lisboa|#=LISBOA']);
    expect(line('Есть #русский чат'),
        ['Есть ', '#русский|#=РУССКИЙ', ' чат'],
        reason: 'any script; the group is the name in uppercase');
    expect(xprsMdIsGroupName('русский'), isTrue);
    expect(xprsMdIsGroupName('東京'), isTrue);
    expect(xprsMdIsGroupName('ct1abc'), isFalse);
    expect(xprsMdHasMarkup('meet in #LISBOA'), isTrue);
    expect(xprsMdHasMarkup('чат #русский'), isTrue);
    expect(xprsMdIsGroupName('CT1ABC'), isFalse, reason: 'shaped like a callsign');
    expect(xprsMdIsGroupName('NET2'), isTrue, reason: 'no licence reads so');
    expect(xprsMdIsGroupName('REPEATERS'), isTrue);
    const r = 'nYxKzGm4vT2pQ8dW5jR7cL0aFbNs9hUe3oXiC6EkM1w';
    expect(line('![pic]($r.jpg) [doc]($r.pdf)'),
        ['pic|img=$r.jpg', ' ', 'doc|r=$r.pdf']);
  });

  test('spans: the address of a torrent is tapped as it stands', () {
    const x = 'X6PS3S9NMR9PQFSMTGNSRMWFQTQAA2KP9XCVLFCWLPCYYV78GUVVHQ93Z8VS';
    String? tapped(String text) =>
        parseXprsMdInline(text).map((s) => s.mention).nonNulls.firstOrNull;
    expect(tapped(x), x);
    expect(tapped('Photos of the day: $x/FIELD-DAY/PHOTOS, all of them'), '$x/FIELD-DAY/PHOTOS');
    expect(tapped('@$x'), x);
    const inv = '$x#invite=aB3-_xYz0123456789AbCd';
    expect(tapped('for you: $inv'), inv);
    expect(tapped('X6PS3S'), isNull, reason: 'the short name only as a mention');
    expect(tapped('${x}Q'), isNull);
    expect(tapped('A$x'), isNull);
  });

  test('spans: how Meshtastic people mention each other', () {
    expect(line('@!92550b8c Den habe ich'),
        ['@MT92550B8C|@=MT92550B8C', ' Den habe ich']);
    expect(line('@7811 Müssen wir'), ['@7811|@=7811', ' Müssen wir']);
    expect(line('@0b8c ja'), ['@0b8c|@=0b8c', ' ja']);
    expect(line('@cafe ja'), ['@cafe ja'], reason: 'a short name holds a digit');
    expect(xprsMdMeshMention('!92550b8c'), 'MT92550B8C');
    expect(xprsMdIsMeshShortName('0b8c'), isTrue);
    expect(xprsMdIsMeshShortName('X1QZ3N'), isFalse);
  });

  test('a composer writes mentions and group names uppercase', () {
    expect(xprsMdUpcaseRefs('hi @x1qz3n and @ct1abc/p, see #lisboa.'),
        'hi @X1QZ3N and @CT1ABC/P, see #LISBOA.');
    expect(xprsMdUpcaseRefs('me@example.com @home #1 #ct1abc https://a.org/#top'),
        'me@example.com @home #1 #ct1abc https://a.org/#top',
        reason: 'no callsign, no group: as typed');
    expect(xprsMdUpcaseRefs('`#lisboa` #lisboa'), '`#lisboa` #LISBOA');
    expect(xprsMdUpcaseRefs('чат на языке: #русский.'), 'чат на языке: #РУССКИЙ.');
    expect(xprsMdUpcaseRefs('@иван #東京'), '@иван #東京',
        reason: 'no callsign; a script with no case stays as it is');
    expect(xprsMdTypingRef('чат #рус'), '#РУС');
    expect(xprsMdTypingRef('ask @x1'), '@X1');
    expect(xprsMdTypingRef('in #'), '#');
    expect(xprsMdTypingRef('me@ex'), isNull);
    expect(xprsMdTypingRef('ask @x1 now'), isNull);
  });

  test('blocks', () {
    final b = parseXprsMd('## T - a - b > q --- x');
    expect(b.map((x) => x.kind), [
      XprsMdBlockKind.heading,
      XprsMdBlockKind.bullets,
      XprsMdBlockKind.quote,
      XprsMdBlockKind.rule,
      XprsMdBlockKind.paragraph,
    ]);
    expect(b.first.level, 2);
  });

  test('wire round trip', () {
    const typed = 'one\ntwo\n\nthree';
    expect(xprsMdToWire(typed), 'one two three');
    expect(xprsMdFromWire(xprsMdToWire(typed)), typed);
    expect(xprsMdHasMarkup('plain words only'), isFalse);
    expect(xprsMdHasMarkup('go https://a.org'), isTrue);
  });
}
