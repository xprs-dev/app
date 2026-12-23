import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/util/letter_text.dart';

void main() {
  test('lines a program cut are joined, a person line breaks are kept', () {
    final b = letterBlocks(
        "This message is an automatic response from Port25's authentication verifier\n"
        'service at verifier.port25.com.  The service allows email senders to perform\n'
        'a simple check of various sender authentication mechanisms.\n'
        '\n'
        'Thank you,\n'
        'The team');
    expect(b, hasLength(1));
    expect(
        b.single.text,
        "This message is an automatic response from Port25's authentication "
        'verifier service at verifier.port25.com.  The service allows email '
        'senders to perform a simple check of various sender authentication '
        'mechanisms.\n\nThank you,\nThe team');
  });

  test('columns, lists and an address block stay as written', () {
    final b = letterBlocks('SPF check:          pass\n'
        'DKIM check:         pass\n\n'
        'Bring:\n- the long rope that is in the shed behind the house, and the ladder\n'
        '- water\n\nRua Nova 1\n3000 Coimbra');
    expect(b.single.text, contains('SPF check:  pass\nDKIM check:  pass'));
    expect(b.single.text, contains('ladder\n- water'));
    expect(b.single.text, contains('Rua Nova 1\n3000 Coimbra'));
  });

  test('rows of signs are one rule, and none at the ends', () {
    final b = letterBlocks('=======\nTitle\n=======\n-------\nWords\n=======');
    expect(b.map((e) => '$e'), ['text:Title', 'rule:', 'text:Words']);
  });

  test('the earlier letter is apart, with the line that names its writer', () {
    final b = letterBlocks('Yes, at nine.\n\n'
        'On Mon, 22 Dec 2026 at 18:35, Ann Example\n<ann@example.org> wrote:\n\n'
        '> Shall we meet?\n>\n> Ann\n');
    expect(b, hasLength(2));
    expect(b.first.text, 'Yes, at nine.');
    expect(b.last.part, LetterPart.quote);
    expect(b.last.text, contains('wrote:\nShall we meet?\n\nAnn'));
  });

  test('cut lines inside a quote are joined as well', () {
    final b = letterBlocks('Yes.\n\nOn Mon, Ann Example wrote:\n'
        '> Saturday works for me. Shall we take the big boat or the small one? I would\n'
        '> rather have the small one.\n>\n> Ann\n>> Earlier\n>> words');
    expect(
        b.last.text,
        'On Mon, Ann Example wrote:\nSaturday works for me. Shall we take the '
        'big boat or the small one? I would rather have the small one.\n\n'
        'Ann\n> Earlier\n> words');
  });

  test('answers written between the quotes stay between them', () {
    final b = letterBlocks('> One?\nYes.\n> Two?\nNo.');
    expect(b.map((e) => '$e'),
        ['quote:One?', 'text:Yes.', 'quote:Two?', 'text:No.']);
  });

  test('a forwarded letter is shown, one under an answer is folded', () {
    const old = '-----Original Message-----\nFrom: Ann\n\nHello';
    expect(letterBlocks(old).single.part, LetterPart.text);
    expect(letterBlocks('See below.\n\n$old').last.part, LetterPart.quote);
  });

  test('a web address ends before the full stop or the bracket', () {
    String link(String t) {
      final (a, b) = letterLinks(t).single;
      return t.substring(a, b);
    }

    expect(link('See https://xprs.dev/a.'), 'https://xprs.dev/a');
    expect(link('(https://xprs.dev)'), 'https://xprs.dev');
    expect(link('https://e.org/a_(b)'), 'https://e.org/a_(b)');
  });

  test('a large letter by a stranger takes no time', () {
    final sw = Stopwatch()..start();
    letterBlocks('> a\n\n' * 20000);
    letterBlocks('On ${'x' * 200000}');
    letterBlocks('-' * 200000);
    letterBlocks('${'\n' * 200000}x');
    expect(sw.elapsedMilliseconds, lessThan(3000));
  });
}
