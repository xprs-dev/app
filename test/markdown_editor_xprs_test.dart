// The writing surface (markdown_editor_field.dart) reads Markdown into
// super_editor's document and writes it back as XPRS.md 4.11. A post opened
// again and saved must come out as it went in, and what is written must be
// what a 4.11 reader (lib/util/xprs_md.dart) reads.
import 'package:flutter_test/flutter_test.dart';
import 'package:super_editor/super_editor.dart';
import 'package:xprs/util/xprs_md.dart';
import 'package:xprs/wapp/geoui/widgets/markdown_editor_field.dart';

String roundTrip(String md) => xprsMdFromDocument(xprsMdToDocument(md));

void main() {
  const ref = 'nYxKzGm4vT2pQ8dW5jR7cL0aFbNs9hUe3oXiC6EkM1w.jpg';

  test('every form 4.11 reads comes back as it went in', () {
    for (final md in [
      '# The dipole',
      '## Measuring',
      '### Feed point',
      'Rebuilt and **measured** at last.',
      'It was _three_ centimetres off.',
      'The ~~old~~ new balun.',
      'Set `cfg set own1` first.',
      '- wire\n- balun\n- coax',
      '1. cut\n2. solder\n3. measure',
      '> The wire ends are the whole job.',
      '---',
      'See [the notes](https://xprs.dev/notes) for more.',
      '![the feed point]($ref)',
      'first line\nsecond line',
      'Mixed **bold and _italic_ inside** words.',
    ]) {
      expect(roundTrip(md), md, reason: md);
    }
  });

  test('a whole post keeps its blocks and their order', () {
    const post = '# Antenna day\n\nWe met at **the club**.\n\n'
        '- coax\n- balun\n\n![the mast]($ref)\n\n> Bring tea.\n\n---\n\nThanks!';
    expect(roundTrip(post), post);
  });

  test('a post off the wire (U+2028/U+2029) opens as the same text', () {
    const wire = '## The dipole Rebuilt and **measured**. Twice.';
    expect(roundTrip(wire), '## The dipole\n\nRebuilt and **measured**.\nTwice.');
  });

  test('marks keep spaces outside them and close before a line break', () {
    final doc = MutableDocument(nodes: [
      ParagraphNode(
        id: '1',
        text: AttributedText(
          'say hello there',
          AttributedSpans(attributions: [
            const SpanMarker(attribution: boldAttribution, offset: 3, markerType: SpanMarkerType.start),
            const SpanMarker(attribution: boldAttribution, offset: 9, markerType: SpanMarkerType.end),
          ]),
        ),
      ),
    ]);
    // " hello " is bold with its spaces: the marks go around the word only.
    expect(xprsMdFromDocument(doc), 'say **hello** there');
  });

  test('only http and https are links', () {
    final doc = MutableDocument(nodes: [
      ParagraphNode(
        id: '1',
        text: AttributedText(
          'mail me',
          AttributedSpans(attributions: [
            SpanMarker(
                attribution: LinkAttribution.fromUri(Uri.parse('mailto:a@b.c')),
                offset: 0,
                markerType: SpanMarkerType.start),
            SpanMarker(
                attribution: LinkAttribution.fromUri(Uri.parse('mailto:a@b.c')),
                offset: 6,
                markerType: SpanMarkerType.end),
          ]),
        ),
      ),
    ]);
    expect(xprsMdFromDocument(doc), 'mail me');
  });

  test('what is written is what the 4.11 reader reads', () {
    const post = '## Notes\n\n**bold** _it_ ~~gone~~ `c`\n\n- a\n- b\n\n![pic]($ref)';
    final blocks = parseXprsMd(roundTrip(post));
    expect(blocks.map((b) => b.kind).toList(), [
      XprsMdBlockKind.heading,
      XprsMdBlockKind.paragraph,
      XprsMdBlockKind.bullets,
      XprsMdBlockKind.paragraph,
    ]);
    final spans = blocks[1].lines.first;
    expect(spans.where((s) => s.bold).map((s) => s.text), ['bold']);
    expect(spans.where((s) => s.italic).map((s) => s.text), ['it']);
    expect(spans.where((s) => s.strike).map((s) => s.text), ['gone']);
    expect(spans.where((s) => s.code).map((s) => s.text), ['c']);
    final pic = blocks[3].lines.first.single;
    expect(pic.image, isTrue);
    expect(pic.ref, ref);
  });

  test('the wire cost counts a line break as three bytes', () {
    expect(xprsMdWireBytes('a\nb'), 5);
    expect(xprsMdWireBytes('a\n\nb'), 5);
  });
}
