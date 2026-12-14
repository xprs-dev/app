// Draws formatted text (XPRS.md 4.11, read by lib/util/xprs_md.dart) as ONE
// Text.rich, so it shrink-wraps inside a chat bubble's IntrinsicWidth like the
// plain Text it replaces. Links (written [words](https://...) or bare) open in
// the system browser on tap; everything else is styling.
//
// Cost: the text is parsed once per change of [text], not per frame; the tap
// recognizers are rebuilt with the spans and disposed with them.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../services/social/note_text.dart';
import '../../../util/xprs_md.dart';

/// Open an http(s) link outside the app. False when nothing could open it.
Future<bool> openExternalLink(String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return false;
  }
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

class XprsMdText extends StatefulWidget {
  const XprsMdText(
    this.text, {
    super.key,
    required this.style,
    required this.linkColor,
    required this.mutedColor,
    this.codeBackground = const Color(0x33FFFFFF),
    this.onLink,
    this.maxLines,
    this.onMention,
    this.mentionWho,
    this.self = '',
    this.onGroup,
    this.noteName,
    this.onNoteMention,
    this.collapseAfter,
    this.imageFor,
  });

  final String text;
  final TextStyle style;
  final Color linkColor;

  /// Quotes, rules and references.
  final Color mutedColor;
  final Color codeBackground;

  /// What a tapped link does; null opens it with [openExternalLink].
  final void Function(String url)? onLink;

  /// Cut after this many lines with an ellipsis (a card's preview); null: all.
  final int? maxLines;

  /// Tapping an @CALL mention (XPRS.md 7.5.2); null: drawn bold, not tappable.
  final void Function(String call)? onMention;

  /// Who a mention's token is in this conversation (`call`, and a `name` to
  /// show for it), or null to show it as written. Meshtastic people write
  /// `@7811`, a short name only the room can resolve (xprsMdMeshMention).
  final ({String call, String? name})? Function(String token)? mentionWho;

  /// This person's own callsign: their own @CALL is drawn bold, never a link
  /// (it would open a conversation with themselves).
  final String self;

  /// Tapping a #GROUP (XPRS.md 7.5.3), given the name without `#`; null:
  /// drawn as a mention is, not tappable.
  final void Function(String name)? onGroup;

  /// A NOSTR `nostr:npub…` reference's display name, given its token; null
  /// when it is not known yet (a short form is shown).
  final String? Function(String token)? noteName;

  /// Tapping a NOSTR person reference, given its 64-hex key; null: not tappable.
  final void Function(String pubkeyHex)? onNoteMention;

  /// A text longer than this many characters shows its start and a More
  /// that opens the rest; null: all of it.
  final int? collapseAfter;

  /// Draws a picture named by reference (`![words](<ref>)`), given the ref
  /// and its words; null: the words in italics, as in a chat bubble. With it
  /// the text is laid out as a page (an article): pictures and rules take the
  /// whole width, so it no longer shrink-wraps.
  final Widget Function(String ref, String alt)? imageFor;

  @override
  State<XprsMdText> createState() => _XprsMdTextState();
}

class _XprsMdTextState extends State<XprsMdText> {
  bool _expanded = false;
  bool get _long =>
      widget.collapseAfter != null && widget.text.length > widget.collapseAfter!;
  String get _shown => !_long || _expanded
      ? widget.text
      : '${widget.text.substring(0, widget.collapseAfter!).trimRight()}…';
  late List<XprsMdBlock> _blocks = parseXprsMd(_shown);
  final List<TapGestureRecognizer> _taps = [];

  @override
  void didUpdateWidget(XprsMdText old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text || old.collapseAfter != widget.collapseAfter) {
      _blocks = parseXprsMd(_shown);
    }
  }

  /// Plain words with any NOSTR references in them drawn as names.
  InlineSpan _withNotes(String text, TextStyle st) {
    if (!text.contains('nostr:')) return TextSpan(text: text, style: st);
    final marks = parseNoteMentions(text);
    if (marks.isEmpty) return TextSpan(text: text, style: st);
    final out = <InlineSpan>[];
    var i = 0;
    for (final m in marks) {
      if (m.start < i) continue;
      if (m.start > i) out.add(TextSpan(text: text.substring(i, m.start)));
      final label = mentionLabel(m, m.isPerson ? widget.noteName?.call(m.token) : null);
      final hex = m.pubkeyHex;
      final tap = widget.onNoteMention;
      if (!m.isPerson || hex == null || tap == null) {
        out.add(TextSpan(text: label, style: st.copyWith(color: widget.mutedColor)));
      } else {
        final r = TapGestureRecognizer()..onTap = () => tap(hex);
        _taps.add(r);
        out.add(TextSpan(
            text: label,
            recognizer: r,
            style: st.copyWith(color: widget.linkColor, fontWeight: FontWeight.w600)));
      }
      i = m.end;
    }
    if (i < text.length) out.add(TextSpan(text: text.substring(i)));
    return TextSpan(style: st, children: out);
  }

  @override
  void dispose() {
    _dropTaps();
    super.dispose();
  }

  void _dropTaps() {
    for (final t in _taps) {
      t.dispose();
    }
    _taps.clear();
  }

  bool _isSelf(String call) {
    String bare(String c) => c.toUpperCase().split('/').first.split('-').first;
    return widget.self.isNotEmpty && bare(call) == bare(widget.self);
  }

  void _open(String url) {
    final f = widget.onLink;
    if (f != null) {
      f(url);
    } else {
      openExternalLink(url).then((ok) {
        if (!ok && mounted) {
          ScaffoldMessenger.maybeOf(context)
              ?.showSnackBar(SnackBar(content: Text(url)));
        }
      });
    }
  }

  InlineSpan _span(XprsMdSpan s, TextStyle base) {
    var st = base;
    if (s.bold) st = st.copyWith(fontWeight: FontWeight.w700);
    if (s.italic) st = st.copyWith(fontStyle: FontStyle.italic);
    if (s.code) {
      st = st.copyWith(
          fontFamily: 'monospace',
          fontFamilyFallback: const ['Courier New', 'Courier'],
          backgroundColor: widget.codeBackground);
    }
    final url = s.url;
    if (url != null) {
      st = st.copyWith(
          color: widget.linkColor,
          decoration: TextDecoration.underline,
          decorationColor: widget.linkColor);
      final tap = TapGestureRecognizer()..onTap = () => _open(url);
      _taps.add(tap);
      return TextSpan(text: s.text, style: st, recognizer: tap);
    }
    final token = s.mention;
    if (token != null) {
      // Who the room knows by it: a Meshtastic node is shown by its name.
      final who = widget.mentionWho?.call(token);
      // A short name nobody in the room has stays words.
      if (who == null && xprsMdIsMeshShortName(token)) {
        return TextSpan(text: s.text, style: st);
      }
      final call = who?.call ?? token;
      final shown = who?.name != null ? '@${who!.name}' : s.text;
      st = st.copyWith(fontWeight: FontWeight.w600);
      final f = widget.onMention;
      if (f != null && !_isSelf(call)) {
        st = st.copyWith(color: widget.linkColor);
        final tap = TapGestureRecognizer()..onTap = () => f(call);
        _taps.add(tap);
        return TextSpan(text: shown, style: st, recognizer: tap);
      }
      return TextSpan(text: shown, style: st);
    }
    final group = s.group;
    if (group != null) {
      st = st.copyWith(fontWeight: FontWeight.w600);
      final f = widget.onGroup;
      if (f != null) {
        st = st.copyWith(color: widget.linkColor);
        final tap = TapGestureRecognizer()..onTap = () => f(group);
        _taps.add(tap);
        return TextSpan(text: s.text, style: st, recognizer: tap);
      }
    }
    if (s.ref != null) {
      st = st.copyWith(color: widget.mutedColor, fontStyle: FontStyle.italic);
    }
    if (s.strike) {
      st = st.copyWith(
          decoration: TextDecoration.combine([
        if (st.decoration != null) st.decoration!,
        TextDecoration.lineThrough,
      ]));
    }
    if (s.ref == null && !s.code) return _withNotes(s.text, st);
    return TextSpan(text: s.text, style: st);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.imageFor == null) return _build(context, null);
    return LayoutBuilder(builder: (c, box) => _build(c, box.maxWidth));
  }

  Widget _build(BuildContext context, double? pageWidth) {
    _dropTaps();
    final base = widget.style;
    final size = base.fontSize ?? 14;
    final muted = base.copyWith(color: widget.mutedColor);
    final children = <InlineSpan>[];
    void lineBreak() => children.add(const TextSpan(text: '\n'));
    for (var b = 0; b < _blocks.length; b++) {
      final block = _blocks[b];
      if (b > 0) {
        // A paragraph gap: the end of the last line, then a half-height line.
        lineBreak();
        children.add(TextSpan(
            text: '\n', style: base.copyWith(fontSize: size * 0.45)));
      }
      void line(List<XprsMdSpan> spans, TextStyle st) {
        for (final s in spans) {
          final img = widget.imageFor;
          if (img != null && pageWidth != null && s.image && s.ref != null) {
            children.add(WidgetSpan(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: SizedBox(width: pageWidth, child: Center(child: img(s.ref!, s.text))),
              ),
            ));
            continue;
          }
          children.add(_span(s, st));
        }
      }

      switch (block.kind) {
        case XprsMdBlockKind.rule:
          if (pageWidth != null) {
            children.add(WidgetSpan(
                child: SizedBox(
                    width: pageWidth,
                    child: Divider(height: size, color: widget.mutedColor.withAlpha(90)))));
          } else {
            children.add(TextSpan(text: '—' * 8, style: muted));
          }
        case XprsMdBlockKind.heading:
          final scale = const [1.0, 1.35, 1.2, 1.08][block.level.clamp(1, 3)];
          line(
              block.lines.first,
              base.copyWith(
                  fontSize: size * scale, fontWeight: FontWeight.w700));
        case XprsMdBlockKind.quote when widget.maxLines == null:
          // A quote is a block with a bar down its whole side, every
          // wrapped line included, in muted italics: quoted words (a
          // link card's page, 2026-12-13) never read as the writer's own.
          final q = muted.copyWith(fontStyle: FontStyle.italic);
          final inner = <InlineSpan>[];
          for (var i = 0; i < block.lines.length; i++) {
            if (i > 0) inner.add(const TextSpan(text: '\n'));
            for (final s in block.lines[i]) {
              inner.add(_span(s, q));
            }
          }
          children.add(WidgetSpan(
              child: Container(
            padding: const EdgeInsets.only(left: 8),
            decoration: BoxDecoration(
                border: Border(
                    left: BorderSide(color: widget.linkColor, width: 3))),
            child: Text.rich(TextSpan(style: q, children: inner)),
          )));
        case XprsMdBlockKind.paragraph:
        case XprsMdBlockKind.quote:
        case XprsMdBlockKind.bullets:
        case XprsMdBlockKind.numbers:
          for (var i = 0; i < block.lines.length; i++) {
            if (i > 0) lineBreak();
            switch (block.kind) {
              case XprsMdBlockKind.quote:
                children.add(TextSpan(
                    text: '▎ ',
                    style: base.copyWith(color: widget.linkColor)));
                line(block.lines[i], muted);
              case XprsMdBlockKind.bullets:
                children.add(TextSpan(text: '• ', style: muted));
                line(block.lines[i], base);
              case XprsMdBlockKind.numbers:
                children.add(TextSpan(text: '${i + 1}. ', style: muted));
                line(block.lines[i], base);
              default:
                line(block.lines[i], base);
            }
          }
      }
    }
    final text = Text.rich(TextSpan(style: base, children: children),
        maxLines: widget.maxLines,
        overflow: widget.maxLines == null ? null : TextOverflow.ellipsis);
    if (!_long) return text;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        text,
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() {
            _expanded = !_expanded;
            _blocks = parseXprsMd(_shown);
          }),
          child: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(_expanded ? 'Less' : 'More',
                style: base.copyWith(
                    color: widget.linkColor, fontSize: (base.fontSize ?? 14) - 1,
                    fontWeight: FontWeight.w600)),
          ),
        ),
      ],
    );
  }
}
