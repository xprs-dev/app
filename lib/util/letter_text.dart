// The plain text of a letter (an e-mail) made readable: the lines its writer's
// program cut at 72 characters joined again, the quoted text of earlier
// letters apart, rows of "=====" as rules. Pure: letter_field.dart draws it.
//
// Nothing is guessed that a wrong guess would spoil: a line is joined to the
// next only when the next line's first word would not have fitted on it, which
// is what a program that cuts lines leaves behind and a person does not.

enum LetterPart { text, quote, rule }

class LetterBlock {
  const LetterBlock(this.part, [this.text = '']);
  final LetterPart part;
  final String text;

  @override
  String toString() => '${part.name}:$text';
}

final RegExp _ruleLine = RegExp(r'^\s*([=_\-*#~])\1{4,}\s*$');
final RegExp _quoted = RegExp(r'^\s?>');

/// "On Mon, 22 Dec 2026, Ann wrote:", as the common programs write it.
final RegExp _intro = RegExp(
    r'^(On|Am|El|Le|Il|Em|No dia|Op|Den)\b.{4,200}'
    r'(wrote|schrieb.*|escribió|a écrit|ha scritto|escreveu.*|schreef.*|skrev)\s*:\s*$',
    caseSensitive: false,
    dotAll: true);

/// The line some programs put before the whole letter they answer.
final RegExp _original = RegExp(
    r'^\s*-{2,}\s*(Original Message|Ursprüngliche Nachricht|Mensagem original|'
    r'Mensaje original|Message d.origine|Messaggio originale)\s*-{2,}\s*$',
    caseSensitive: false);

/// A row of columns: joining it to its neighbour would mix them up.
final RegExp _columns = RegExp(r'\S(\t| {3,})\S');
final RegExp _bullet = RegExp(r'^\s*([-*•–+]|\d{1,3}[.)])\s');

/// [text] in the order it is read. Adjacent text is one block.
List<LetterBlock> letterBlocks(String text) {
  final lines = [
    for (final l in text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n'))
      l.trimRight()
  ];
  // The next line with words, for every line: looked for once, backwards. A
  // stranger may send a hundred thousand empty lines.
  final quoteNext = List<bool>.filled(lines.length, false);
  for (var i = lines.length - 2; i >= 0; i--) {
    quoteNext[i] = lines[i + 1].isEmpty
        ? quoteNext[i + 1]
        : _quoted.hasMatch(lines[i + 1]);
  }
  final out = <LetterBlock>[];
  final para = <String>[];
  final quote = <String>[];
  bool saidSomething() => out.any((b) => b.part == LetterPart.text);
  void endPara() {
    if (para.isEmpty) return;
    final t = _joined(para);
    para.clear();
    if (t.isEmpty) return;
    if (out.isNotEmpty && out.last.part == LetterPart.text) {
      out[out.length - 1] = LetterBlock(LetterPart.text, '${out.last.text}\n\n$t');
    } else {
      out.add(LetterBlock(LetterPart.text, t));
    }
  }

  void endQuote() {
    if (quote.isEmpty) return;
    // The same cut lines as any other text; the first one names its writer.
    final parts = <String>[];
    var from = 0;
    if (_intro.hasMatch(quote.first)) {
      parts.add(quote.first);
      from = 1;
    }
    final part = <String>[];
    for (var i = from; i <= quote.length; i++) {
      if (i < quote.length && quote[i].isNotEmpty) {
        part.add(quote[i]);
        continue;
      }
      if (part.isNotEmpty) parts.add(_joined([...part]));
      if (i < quote.length && (part.isNotEmpty || i == from)) parts.add('');
      part.clear();
    }
    final t = parts.join('\n').trim();
    quote.clear();
    if (t.isNotEmpty) out.add(LetterBlock(LetterPart.quote, t));
  }

  for (var i = 0; i < lines.length; i++) {
    final l = lines[i];
    if (_original.hasMatch(l)) {
      endQuote();
      endPara();
      // Everything after it is the earlier letter. With nothing said before
      // it, it was forwarded to be read: shown.
      final rest = lines.sublist(i + 1).join('\n').trim();
      if (saidSomething()) {
        if (rest.isNotEmpty) out.add(LetterBlock(LetterPart.quote, rest));
      } else {
        out.addAll(letterBlocks(rest));
      }
      return out;
    }
    if (_quoted.hasMatch(l)) {
      if (quote.isEmpty) {
        // The line that says who is quoted goes with the quote; programs cut
        // that one in two as well.
        while (para.isNotEmpty && para.last.isEmpty) {
          para.removeLast();
        }
        for (var n = 1; n <= 2 && n <= para.length; n++) {
          final tail = para.sublist(para.length - n);
          if (_intro.hasMatch(tail.join(' '))) {
            quote.add(tail.join(' '));
            para.removeRange(para.length - n, para.length);
            break;
          }
        }
        endPara();
      }
      quote.add(l.replaceFirst(_quoted, '').replaceFirst(RegExp('^ '), ''));
      continue;
    }
    if (l.isEmpty) {
      if (quote.isNotEmpty) {
        // An empty line inside a quote is the quote's.
        if (quoteNext[i]) {
          quote.add('');
          continue;
        }
        endQuote();
        continue;
      }
      // The line naming who is quoted may stand alone, before an empty line.
      if (quoteNext[i] && para.isNotEmpty) {
        para.add('');
        continue;
      }
      endPara();
      continue;
    }
    endQuote();
    if (_ruleLine.hasMatch(l)) {
      endPara();
      if (out.isNotEmpty && out.last.part != LetterPart.rule) {
        out.add(const LetterBlock(LetterPart.rule));
      }
      continue;
    }
    para.add(l);
  }
  endQuote();
  endPara();
  while (out.isNotEmpty && out.last.part == LetterPart.rule) {
    out.removeLast();
  }
  return out;
}

/// The lines of one paragraph, joined where a program cut them.
String _joined(List<String> lines) {
  while (lines.isNotEmpty && lines.last.isEmpty) {
    lines.removeLast();
  }
  if (lines.isEmpty) return '';
  var width = 0;
  for (final l in lines) {
    if (l.length > width) width = l.length;
  }
  // Not cut by a program: either every line is short, or nothing was cut.
  final cut = width >= 50 && width <= 100;
  final b = StringBuffer(_line(lines.first));
  for (var i = 1; i < lines.length; i++) {
    final was = lines[i - 1], now = lines[i];
    final word = now.trimLeft().split(' ').first;
    final fits = was.length + 1 + word.length <= width;
    final join = cut &&
        !fits &&
        now == now.trimLeft() &&
        !_columns.hasMatch(was) &&
        !_columns.hasMatch(now) &&
        !_quoted.hasMatch(now) &&
        !_bullet.hasMatch(now);
    b
      ..write(join ? ' ' : '\n')
      ..write(_line(now));
  }
  return b.toString();
}

/// Columns made of many spaces do not line up on a phone: two are enough to
/// keep them apart.
String _line(String l) => l.replaceAll(RegExp(r'(?<=\S)(\t| {3,})(?=\S)'), '  ');

/// The web addresses in [text], as `(start, end)`; the full stop or bracket
/// that ends a sentence is not part of one.
List<(int, int)> letterLinks(String text) => [
      for (final m in RegExp(r'https?://[^\s<>"]+', caseSensitive: false)
          .allMatches(text))
        (m.start, m.start + _linkLength(m[0]!))
    ];

int _linkLength(String url) {
  var n = url.length;
  while (n > 0) {
    final c = url[n - 1];
    if ('.,;:!?\'*_'.contains(c)) {
      n--;
    } else if (c == ')' && !url.substring(0, n).contains('(') ||
        c == ']' && !url.substring(0, n).contains('[')) {
      n--;
    } else {
      break;
    }
  }
  return n;
}
