// `$type:"markdown"`: writing and reading formatted text (XPRS.md 4.11), the
// Markdown a post carries.
//
// Writing is super_editor's (a maintained WYSIWYG document editor): the person
// sees headings, bold and lists as they will read, never the marks. What comes
// out is exactly the Markdown 4.11 reads and nothing else
// ([xprsMdFromDocument]): super_editor's own serializer writes strikethrough as
// `~` and a line break as two spaces, which a 4.11 reader would show as text.
// Markdown coming in (a post opened again) is read by super_editor's reader.
//
// Reading is [XprsMdText], the app's one reader of 4.11, with its pictures
// drawn ([MarkdownArticle]).
//
// The value is the Markdown with plain newlines. A wapp turns them into the
// wire's separators when it sends (4.11 "Lines"); a value read off the wire is
// taken either way ([xprsMdFromWire]).
import 'dart:convert' show utf8;

import 'package:flutter/material.dart';
import 'package:super_editor/super_editor.dart';

import '../../../services/i18n/core_i18n.dart';
import '../../../util/media_ref.dart';
import '../../../util/xprs_md.dart';
import '../../../editor/code_editor_field.dart';
import 'media_view.dart' show MediaThumbnail, sharedMediaArchive;
import 'xprs_md_text.dart';

// ── Markdown out: XPRS.md 4.11, nothing else ──────────────────────────────

/// A document as the Markdown of XPRS.md 4.11: `#`/`##`/`###` headings,
/// `**bold**`, `_italic_`, `~~struck~~`, `` `code` ``, `- ` and `1. ` lists,
/// `> ` quotes, `---`, `[words](https://...)` and `![words](<ref>)`. Blocks
/// are separated by an empty line, list items of one list by a newline, and a
/// line break inside a paragraph is a newline.
String xprsMdFromDocument(Document doc) {
  final out = StringBuffer();
  DocumentNode? prev;
  var number = 0;
  for (final node in doc) {
    final md = _block(node, () => ++number);
    if (node is! ListItemNode || node.type != ListItemType.ordered) number = 0;
    if (md == null || md.isEmpty) {
      continue;
    }
    if (out.isNotEmpty) {
      final sameList = prev is ListItemNode && node is ListItemNode;
      out.write(sameList ? '\n' : '\n\n');
    }
    out.write(md);
    prev = node;
  }
  return out.toString();
}

String? _block(DocumentNode node, int Function() nextNumber) {
  if (node is HorizontalRuleNode) return '---';
  if (node is ImageNode) {
    final alt = node.altText.replaceAll(RegExp(r'[\[\]\n]'), ' ').trim();
    return '![${alt.isEmpty ? 'picture' : alt}](${node.imageUrl})';
  }
  if (node is ListItemNode) {
    final body = _inline(node.text).replaceAll('\n', ' ');
    if (body.trim().isEmpty) return null;
    return node.type == ListItemType.ordered ? '${nextNumber()}. $body' : '- $body';
  }
  if (node is TextNode) {
    final body = _inline(node.text);
    if (body.trim().isEmpty) return null;
    final type = node.getMetadataValue(NodeMetadata.blockType);
    if (type == header1Attribution) return '# ${body.replaceAll('\n', ' ')}';
    if (type == header2Attribution) return '## ${body.replaceAll('\n', ' ')}';
    if (type == header3Attribution ||
        type == header4Attribution ||
        type == header5Attribution ||
        type == header6Attribution) {
      return '### ${body.replaceAll('\n', ' ')}';
    }
    if (type == blockquoteAttribution) {
      return body.split('\n').map((l) => '> $l').join('\n');
    }
    return body;
  }
  return null;
}

// The marks of 4.11, outermost first. Italic is `_` so that it never runs
// into bold's `**` (`***` is read differently by different readers).
const _styles = <(Attribution, String)>[
  (boldAttribution, '**'),
  (italicsAttribution, '_'),
  (strikethroughAttribution, '~~'),
  (codeAttribution, '`'),
];

/// One text's runs with their marks. Each line is written on its own (a mark
/// never spans a line break, as 4.11 reads line by line), marks open and close
/// in a fixed order so they always nest, and spaces stay outside them
/// (`** word**` is not bold to any reader).
String _inline(AttributedText text) {
  final s = text.toPlainText();
  final out = StringBuffer();
  var start = 0;
  while (true) {
    final nl = s.indexOf('\n', start);
    final end = nl < 0 ? s.length : nl;
    _line(text, s, start, end, out);
    if (nl < 0) break;
    out.write('\n');
    start = nl + 1;
  }
  return out.toString();
}

void _line(AttributedText text, String s, int from, int to, StringBuffer out) {
  final open = <String>[]; // marks open now, outermost first
  String? link; // the url of the link open now
  var pendingSpace = '';

  void closeTo(int keep) {
    while (open.length > keep) {
      out.write(open.removeLast());
    }
  }

  void closeLink() {
    if (link == null) return;
    closeTo(0);
    out.write('](${link!})');
    link = null;
  }

  var i = from;
  while (i < to) {
    final at = text.getAllAttributionsAt(i);
    var j = i + 1;
    while (j < to && _sameStyle(text.getAllAttributionsAt(j), at)) {
      j++;
    }
    final run = s.substring(i, j);
    final core = run.trim();
    if (core.isEmpty) {
      pendingSpace += run;
      i = j;
      continue;
    }
    final lead = run.substring(0, run.indexOf(core));
    final trail = run.substring(run.indexOf(core) + core.length);
    final want = [
      for (final (a, mark) in _styles)
        if (at.contains(a)) mark,
    ];
    final url = _linkOf(at);
    if (url != link) closeLink();
    // Keep the marks both runs share, from the outside in; close the rest.
    var keep = 0;
    while (keep < open.length && keep < want.length && open[keep] == want[keep]) {
      keep++;
    }
    closeTo(keep);
    out.write(pendingSpace);
    out.write(lead);
    pendingSpace = '';
    if (url != null && link == null) {
      out.write('[');
      link = url;
    }
    for (final mark in want.skip(open.length)) {
      out.write(mark);
      open.add(mark);
    }
    out.write(core);
    pendingSpace = trail;
    i = j;
  }
  closeTo(0);
  closeLink();
  out.write(pendingSpace);
}

bool _sameStyle(Set<Attribution> a, Set<Attribution> b) {
  for (final (s, _) in _styles) {
    if (a.contains(s) != b.contains(s)) return false;
  }
  return _linkOf(a) == _linkOf(b);
}

/// Only http and https are links in 4.11; anything else is text.
String? _linkOf(Set<Attribution> at) {
  for (final a in at) {
    if (a is LinkAttribution) {
      final u = a.plainTextUri;
      if (u.startsWith('https://') || u.startsWith('http://')) return u;
    }
  }
  return null;
}

// ── Markdown in ───────────────────────────────────────────────────────────

/// Markdown (or a post's `m:` as it came off the wire) as a document to edit.
MutableDocument xprsMdToDocument(String markdown) {
  final text = xprsMdFromWire(markdown).replaceAll('\r', '').trim();
  if (text.isEmpty) return MutableDocument.empty();
  try {
    return deserializeMarkdownToDocument(_hardBreaks(text), syntax: MarkdownSyntax.normal);
  } catch (_) {
    // Whatever the reader cannot take is kept as the words it is.
    return MutableDocument(
      nodes: [
        for (final p in text.split(RegExp(r'\n{2,}')))
          ParagraphNode(id: Editor.createNodeId(), text: AttributedText(p)),
      ],
    );
  }
}

final _blockStart = RegExp(r'^(#{1,6} |[-*+] |\d+\. |> |---\s*$)');

/// A newline inside a paragraph is a line break in 4.11 and only a space in
/// CommonMark, which super_editor's reader follows: mark it as a hard break.
String _hardBreaks(String text) {
  final lines = text.split('\n');
  for (var i = 0; i + 1 < lines.length; i++) {
    final here = lines[i], next = lines[i + 1];
    if (here.trim().isEmpty || next.trim().isEmpty) continue;
    if (_blockStart.hasMatch(next) || _blockStart.hasMatch(here)) continue;
    lines[i] = '${here.trimRight()}  ';
  }
  return lines.join('\n');
}

/// What [markdown] costs on the wire, in bytes (4.11: a line break is three).
int xprsMdWireBytes(String markdown) => utf8.encode(xprsMdToWire(markdown)).length;

// ── Pictures by reference ─────────────────────────────────────────────────

/// A picture named by its reference (4.11 `![words](<ref>)`): drawn from the
/// media archive when held, otherwise the thumbnail that fetches it.
class XprsMdPicture extends StatelessWidget {
  const XprsMdPicture(this.ref, {super.key, this.alt = '', this.maxHeight = 420});
  final String ref;
  final String alt;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final refs = MediaRef.findAll('file:$ref');
    if (refs.isEmpty) {
      return Text(
        alt.isEmpty ? ref : alt,
        style: TextStyle(color: cs.onSurfaceVariant, fontStyle: FontStyle.italic),
      );
    }
    final bytes = sharedMediaArchive()?.get(refs.first.sha256);
    if (bytes == null) return MediaThumbnail(ref: refs.first, showSize: false);
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Image(
          image: ResizeImage(MemoryImage(bytes), width: 1080, allowUpscaling: false),
          fit: BoxFit.contain,
          semanticLabel: alt.isEmpty ? null : alt,
        ),
      ),
    );
  }
}

// ── Reading ───────────────────────────────────────────────────────────────

/// A post as it reads: its title, a line under it (the date), and the text
/// with its pictures.
class MarkdownArticle extends StatelessWidget {
  const MarkdownArticle({super.key, required this.text, this.title = '', this.meta = ''});
  final String text;
  final String title;
  final String meta;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final body = theme.textTheme.bodyLarge!.copyWith(height: 1.55, color: cs.onSurface);
    // A reading column, like the writing one: centred, never wider than a
    // comfortable line.
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 736),
        child: Container(
          // The whole width up to that line: a short text starts at the
          // left edge instead of being centred as a block.
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (title.isNotEmpty)
                Text(
                  title,
                  style: theme.textTheme.headlineMedium!.copyWith(fontWeight: FontWeight.w700, height: 1.2),
                ),
              if (meta.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(meta, style: theme.textTheme.bodyMedium!.copyWith(color: cs.onSurfaceVariant)),
                ),
              if (title.isNotEmpty || meta.isNotEmpty) const SizedBox(height: 20),
              XprsMdText(
                xprsMdFromWire(text),
                style: body,
                linkColor: cs.primary,
                mutedColor: cs.onSurfaceVariant,
                codeBackground: cs.surfaceContainerHighest,
                imageFor: (ref, alt) => XprsMdPicture(ref, alt: alt),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Writing ───────────────────────────────────────────────────────────────

/// The writing surface: a title line, a toolbar of the formats 4.11 reads,
/// the document, and what is left of the post's room.
class MarkdownEditorField extends StatefulWidget {
  const MarkdownEditorField({
    super.key,
    required this.value,
    required this.onChanged,
    this.title,
    this.onTitleChanged,
    this.titleHint,
    this.hint,
    this.limit,
    this.titleHeading = false,
    this.pickImage,
    this.fill = false,
    this.source = false,
  });

  /// The Markdown; a new value from the wapp (another post opened) replaces
  /// the document, the person's own typing does not come back through here.
  final String value;
  final void Function(String markdown) onChanged;

  /// The title line, when the field has one (`title_field`).
  final String? title;
  final void Function(String title)? onTitleChanged;
  final String? titleHint;
  final String? hint;

  /// The post's room on the wire in bytes (`limit`), counted down under it.
  final int? limit;

  /// The title is sent as the first line, `# title` (`title_heading`), so it
  /// is counted with the text.
  final bool titleHeading;

  /// Asks the person for a picture and keeps it; the `file:<ref>` token, or
  /// null when nothing was picked.
  final Future<String?> Function()? pickImage;

  /// Fill the height the parent gives (a writing screen); otherwise a box.
  final bool fill;

  /// Offer the Markdown itself beside the formatted view (`"source": true`):
  /// a switch in the toolbar, for those who write the marks by hand. The
  /// value is the same Markdown either way.
  final bool source;

  @override
  State<MarkdownEditorField> createState() => _MarkdownEditorFieldState();
}

enum _Block { paragraph, h1, h2, h3, quote, bullets, numbers }

class _MarkdownEditorFieldState extends State<MarkdownEditorField> {
  late MutableDocument _doc;
  late MutableDocumentComposer _composer;
  late Editor _editor;
  final FocusNode _focus = FocusNode();
  final ScrollController _scroll = ScrollController();
  late final TextEditingController _title = TextEditingController(text: widget.title ?? '');
  String _emitted = '';
  int _bytes = 0;

  /// Showing the Markdown itself ([MarkdownEditorField.source]), in the
  /// app's code editor.
  bool _showSource = false;

  @override
  void initState() {
    super.initState();
    _open(widget.value);
  }

  void _open(String markdown) {
    _doc = xprsMdToDocument(markdown);
    _composer = MutableDocumentComposer();
    _editor = createDefaultDocumentEditor(document: _doc, composer: _composer, isHistoryEnabled: true);
    _editor.addListener(FunctionalEditListener(_edited));
    _composer.selectionNotifier.addListener(_moved);
    _emitted = xprsMdFromDocument(_doc);
    _bytes = _count(_emitted);
  }

  void _close() {
    _composer.selectionNotifier.removeListener(_moved);
    _editor.dispose();
    _composer.dispose();
  }

  @override
  void didUpdateWidget(MarkdownEditorField old) {
    super.didUpdateWidget(old);
    if (widget.value != _emitted && widget.value != old.value) {
      _close();
      _open(widget.value);
    }
    final t = widget.title ?? '';
    if (t != _title.text && t != (old.title ?? '')) _title.text = t;
  }

  @override
  void dispose() {
    _close();
    _focus.dispose();
    _scroll.dispose();
    _title.dispose();
    super.dispose();
  }

  int _count(String body) {
    if (!widget.titleHeading) return xprsMdWireBytes(body);
    final t = _title.text.trim();
    return xprsMdWireBytes(t.isEmpty ? body : '# $t\n\n$body');
  }

  void _edited(List<EditEvent> _) {
    final md = xprsMdFromDocument(_doc);
    if (md != _emitted) {
      _emitted = md;
      widget.onChanged(md);
    }
    setState(() => _bytes = _count(md));
  }

  void _moved() {
    if (mounted) setState(() {});
  }

  /// Between the formatted view and the Markdown: the text goes across as
  /// Markdown, so nothing is lost either way.
  void _setSource(bool on) {
    if (on == _showSource) return;
    setState(() {
      if (!on) {
        _close();
        _open(_emitted);
      }
      _showSource = on;
    });
  }

  void _caretToEnd() {
    if (_focus.hasFocus && _sel != null) return;
    final last = _doc.isEmpty ? null : _doc.last;
    if (last != null) {
      _editor.execute([
        ChangeSelectionRequest(
          DocumentSelection.collapsed(
            position: DocumentPosition(nodeId: last.id, nodePosition: last.endPosition),
          ),
          SelectionChangeType.placeCaret,
          SelectionReason.userInteraction,
        ),
      ]);
    }
    _focus.requestFocus();
  }

  void _sourceEdited(String md) {
    _emitted = md;
    widget.onChanged(md);
    setState(() => _bytes = _count(md));
  }

  /// [compact]: icons only (a phone), the words stay as tooltips.
  Widget _sourceSwitch(ColorScheme cs) => Padding(
    padding: const EdgeInsets.only(left: 6),
    child: SegmentedButton<bool>(
      showSelectedIcon: false,
      style: SegmentedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      segments: [
        ButtonSegment(
          value: false,
          icon: const Icon(Icons.text_format, size: 18),
          label: Text(tr('geoui.editor.formatted')),
          tooltip: tr('geoui.editor.formatted_tip'),
        ),
        ButtonSegment(
          value: true,
          icon: const Icon(Icons.code, size: 18),
          label: Text(tr('geoui.editor.source')),
          tooltip: tr('geoui.editor.source_tip'),
        ),
      ],
      selected: {_showSource},
      onSelectionChanged: (v) => _setSource(v.first),
    ),
  );

  // ── what the selection is ──

  DocumentSelection? get _sel => _composer.selection;

  TextNode? get _textNode {
    final s = _sel;
    if (s == null) return null;
    final n = _doc.getNodeById(s.extent.nodeId);
    return n is TextNode ? n : null;
  }

  _Block get _block {
    final n = _textNode;
    if (n is ListItemNode) {
      return n.type == ListItemType.ordered ? _Block.numbers : _Block.bullets;
    }
    final t = n?.getMetadataValue(NodeMetadata.blockType);
    if (t == header1Attribution) return _Block.h1;
    if (t == header2Attribution) return _Block.h2;
    if (t == header3Attribution) return _Block.h3;
    if (t == blockquoteAttribution) return _Block.quote;
    return _Block.paragraph;
  }

  bool _has(Attribution a) {
    final s = _sel;
    if (s == null) return false;
    if (s.isCollapsed) return _composer.preferences.currentAttributions.contains(a);
    final n = _textNode;
    if (n == null || s.base.nodeId != s.extent.nodeId) return false;
    final from = (s.base.nodePosition as TextNodePosition).offset;
    final to = (s.extent.nodePosition as TextNodePosition).offset;
    final lo = from < to ? from : to, hi = from < to ? to : from;
    if (hi <= lo) return false;
    return n.text.hasAttributionsThroughout(attributions: {a}, range: SpanRange(lo, hi - 1));
  }

  bool get _hasLink {
    final s = _sel;
    final n = _textNode;
    if (s == null || n == null) return false;
    final at = (s.extent.nodePosition as TextNodePosition).offset;
    final off = at > 0 ? at - 1 : 0;
    return n.text.getAllAttributionsAt(off).any((a) => a is LinkAttribution);
  }

  // ── actions ──

  void _toggle(Attribution a) {
    final s = _sel;
    if (s == null) return;
    if (s.isCollapsed) {
      _composer.preferences.toggleStyle(a);
      setState(() {});
    } else {
      _editor.execute([
        ToggleTextAttributionsRequest(documentRange: s, attributions: {a}),
      ]);
    }
    _focus.requestFocus();
  }

  void _setBlock(_Block want) {
    final n = _textNode;
    if (n == null) return;
    final was = _block;
    if (was == want) want = _Block.paragraph; // a second tap undoes it
    final isList = want == _Block.bullets || want == _Block.numbers;
    final wasList = was == _Block.bullets || was == _Block.numbers;
    final type = want == _Block.numbers ? ListItemType.ordered : ListItemType.unordered;
    final blockType = switch (want) {
      _Block.h1 => header1Attribution,
      _Block.h2 => header2Attribution,
      _Block.h3 => header3Attribution,
      _Block.quote => blockquoteAttribution,
      _ => paragraphAttribution,
    };
    if (isList && wasList) {
      _editor.execute([ChangeListItemTypeRequest(nodeId: n.id, newType: type)]);
    } else if (isList) {
      _editor.execute([ConvertParagraphToListItemRequest(nodeId: n.id, type: type)]);
    } else if (wasList) {
      _editor.execute([
        ConvertListItemToParagraphRequest(
          nodeId: n.id,
          paragraphMetadata: {NodeMetadata.blockType: blockType},
        ),
      ]);
    } else {
      _editor.execute([ChangeParagraphBlockTypeRequest(nodeId: n.id, blockType: blockType)]);
    }
    _focus.requestFocus();
  }

  Future<void> _link() async {
    final s = _sel;
    if (s == null) return;
    if (_hasLink && s.isCollapsed) return _unlink();
    // Nothing selected: the words are written in the dialog too.
    final got = await _askLink(words: s.isCollapsed);
    if (got == null || !mounted) return;
    final u = got.url.trim();
    if (!u.startsWith('https://') && !u.startsWith('http://')) {
      _say(tr('geoui.editor.link_scheme'));
      return;
    }
    final link = LinkAttribution.fromUri(Uri.parse(u));
    if (s.isCollapsed) {
      final words = got.words.trim().isEmpty ? u : got.words.trim();
      final at = s.extent;
      final off = (at.nodePosition as TextNodePosition).offset;
      _editor.execute([
        InsertAttributedTextRequest(
          at,
          AttributedText(
            words,
            AttributedSpans(
              attributions: [
                SpanMarker(attribution: link, offset: 0, markerType: SpanMarkerType.start),
                SpanMarker(attribution: link, offset: words.length - 1, markerType: SpanMarkerType.end),
              ],
            ),
          ),
        ),
        ChangeSelectionRequest(
          DocumentSelection.collapsed(
            position: DocumentPosition(
              nodeId: at.nodeId,
              nodePosition: TextNodePosition(offset: off + words.length),
            ),
          ),
          SelectionChangeType.placeCaret,
          SelectionReason.userInteraction,
        ),
      ]);
      // Typing on after the link is plain text again.
      _composer.preferences.removeStyle(link);
      _focus.requestFocus();
      return;
    }
    _editor.execute([
      AddTextAttributionsRequest(documentRange: s, attributions: {LinkAttribution.fromUri(Uri.parse(u))}),
    ]);
    _focus.requestFocus();
  }

  void _unlink() {
    final n = _textNode;
    if (n == null) return;
    // The whole link the caret is in.
    final at = (_sel!.extent.nodePosition as TextNodePosition).offset;
    final off = at > 0 ? at - 1 : 0;
    final link = n.text.getAllAttributionsAt(off).whereType<LinkAttribution>().first;
    final span = n.text.getAttributedRange({link}, off);
    _editor.execute([
      RemoveTextAttributionsRequest(
        documentRange: DocumentSelection(
          base: DocumentPosition(
            nodeId: n.id,
            nodePosition: TextNodePosition(offset: span.start),
          ),
          extent: DocumentPosition(
            nodeId: n.id,
            nodePosition: TextNodePosition(offset: span.end + 1),
          ),
        ),
        attributions: {link},
      ),
    ]);
  }

  void _rule() {
    if (_sel == null) return;
    _editor.execute([InsertNodeAtCaretRequest(node: HorizontalRuleNode(id: Editor.createNodeId()))]);
    _focus.requestFocus();
  }

  Future<void> _picture() async {
    final pick = widget.pickImage;
    if (pick == null) return;
    final token = await pick();
    if (token == null || token.isEmpty || !mounted) return;
    final ref = token.startsWith('file:') ? token.substring(5) : token;
    final node = ImageNode(id: Editor.createNodeId(), imageUrl: ref, altText: 'picture');
    if (_sel == null) {
      _editor.execute([InsertNodeAtEndOfDocumentRequest(node)]);
    } else {
      _editor.execute([InsertNodeAtCaretRequest(node: node)]);
    }
    _focus.requestFocus();
  }

  void _say(String m) => ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(m)));

  Future<({String words, String url})?> _askLink({required bool words}) {
    final text = TextEditingController();
    final url = TextEditingController(text: 'https://');
    return showDialog<({String words, String url})>(
      context: context,
      builder: (ctx) {
        void done() => Navigator.pop(ctx, (words: text.text, url: url.text));
        return AlertDialog(
          title: Text(tr('geoui.editor.insert_link')),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (words)
                  TextField(
                    controller: text,
                    autofocus: true,
                    decoration: InputDecoration(labelText: tr('geoui.editor.link_text')),
                    textInputAction: TextInputAction.next,
                  ),
                if (words) const SizedBox(height: 12),
                TextField(
                  controller: url,
                  autofocus: !words,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(labelText: tr('geoui.editor.link_address')),
                  onSubmitted: (_) => done(),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('common.cancel'))),
            FilledButton(onPressed: done, child: Text(tr('geoui.editor.insert'))),
          ],
        );
      },
    ).whenComplete(() {
      text.dispose();
      url.dispose();
    });
  }

  // ── drawing ──

  Stylesheet _stylesheet(ThemeData theme, double side) {
    final cs = theme.colorScheme;
    final base = theme.textTheme.bodyLarge!.copyWith(color: cs.onSurface, height: 1.55);
    return defaultStylesheet.copyWith(
      documentPadding: EdgeInsets.fromLTRB(side, 12, side, 96),
      // Plain values (a width) are not overridden by a later rule in
      // super_editor's merge, only text styles and padding: the width goes
      // first so it wins over the default 640.
      addRulesBefore: [
        StyleRule(BlockSelector.all, (doc, node) => {Styles.maxWidth: _columnWidth}),
      ],
      addRulesAfter: [
        StyleRule(
          BlockSelector.all,
          (doc, node) => {
            Styles.padding: const CascadingPadding.symmetric(horizontal: 0),
            Styles.textStyle: base,
          },
        ),
        StyleRule(
          const BlockSelector('header1'),
          (doc, node) => {
            Styles.padding: const CascadingPadding.only(top: 20, bottom: 4),
            Styles.textStyle: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w700,
              height: 1.25,
              color: cs.onSurface,
            ),
          },
        ),
        StyleRule(
          const BlockSelector('header2'),
          (doc, node) => {
            Styles.padding: const CascadingPadding.only(top: 16, bottom: 2),
            Styles.textStyle: TextStyle(
              fontSize: 23,
              fontWeight: FontWeight.w700,
              height: 1.3,
              color: cs.onSurface,
            ),
          },
        ),
        StyleRule(
          const BlockSelector('header3'),
          (doc, node) => {
            Styles.padding: const CascadingPadding.only(top: 12),
            Styles.textStyle: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w600,
              height: 1.35,
              color: cs.onSurface,
            ),
          },
        ),
        StyleRule(
          const BlockSelector('blockquote'),
          (doc, node) => {
            Styles.textStyle: TextStyle(color: cs.onSurfaceVariant, fontStyle: FontStyle.italic),
          },
        ),
        StyleRule(
          const BlockSelector('paragraph'),
          (doc, node) => {Styles.padding: const CascadingPadding.only(top: 10)},
        ),
        // A list reads as one block: items close together, the list apart.
        StyleRule(
          const BlockSelector('listItem'),
          (doc, node) => {Styles.padding: const CascadingPadding.only(top: 4)},
        ),
        StyleRule(
          const BlockSelector('listItem').after('paragraph'),
          (doc, node) => {Styles.padding: const CascadingPadding.only(top: 10)},
        ),
        StyleRule(
          const BlockSelector('paragraph').after('listItem'),
          (doc, node) => {Styles.padding: const CascadingPadding.only(top: 12)},
        ),
      ],
      inlineTextStyler: (attributions, style) {
        var s = defaultInlineTextStyler(attributions, style);
        if (attributions.contains(codeAttribution)) {
          s = s.copyWith(
            fontFamily: 'monospace',
            backgroundColor: cs.surfaceContainerHighest,
            color: cs.onSurface,
          );
        }
        if (attributions.any((a) => a is LinkAttribution)) {
          s = s.copyWith(color: cs.primary, decorationColor: cs.primary);
        }
        return s;
      },
    );
  }

  /// The title, the toolbar and the text share one column on a wide screen
  /// (the text's own 720 plus its padding), centred like the text.
  static const double _columnWidth = 736;
  static Widget _column(Widget child) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: _columnWidth),
      child: child,
    ),
  );

  Widget _toolbar(ThemeData theme) {
    final cs = theme.colorScheme;
    if (_showSource) {
      // The marks are typed by hand here; the buttons belong to the
      // formatted view.
      return Container(
        decoration: BoxDecoration(
          color: cs.surfaceContainerLow,
          border: Border(bottom: BorderSide(color: cs.outlineVariant)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        child: _column(
          LayoutBuilder(
            builder: (context, box) => Row(
              children: [
                const Spacer(),
                if (box.maxWidth >= 600)
                  _sourceSwitch(cs)
                else
                  TextButton.icon(
                    onPressed: () => _setSource(false),
                    icon: const Icon(Icons.text_format, size: 18),
                    label: Text(tr('geoui.editor.formatted_tip')),
                  ),
              ],
            ),
          ),
        ),
      );
    }
    final on = _sel != null;
    final block = _block;
    Widget btn(IconData icon, String tip, VoidCallback? tap, {bool active = false}) => IconButton(
      icon: Icon(icon, size: 20),
      tooltip: tip,
      isSelected: active,
      style: IconButton.styleFrom(
        backgroundColor: active ? cs.secondaryContainer : null,
        foregroundColor: active ? cs.onSecondaryContainer : cs.onSurfaceVariant,
        minimumSize: const Size(38, 38),
        fixedSize: const Size(38, 38),
        // 38 wide as drawn: the default 48 touch box pushed the last
        // buttons of a phone's one row off the screen.
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      onPressed: on || tap == null ? tap : null,
    );
    Widget gap() => Container(
      width: 1,
      height: 22,
      margin: const EdgeInsets.symmetric(horizontal: 6),
      color: cs.outlineVariant,
    );
    final styleNames = {
      _Block.paragraph: tr('geoui.editor.text'),
      _Block.h1: tr('geoui.editor.heading1'),
      _Block.h2: tr('geoui.editor.heading2'),
      _Block.h3: tr('geoui.editor.heading3'),
    };
    final styleNow = styleNames[block] ?? tr('geoui.editor.text');
    final style = PopupMenuButton<_Block>(
      enabled: on,
      tooltip: tr('geoui.editor.text_style'),
      onSelected: (b) => _setBlock(b == block ? _Block.paragraph : b),
      itemBuilder: (_) => [
        for (final e in styleNames.entries)
          CheckedPopupMenuItem(
            value: e.key,
            checked: e.key == block,
            child: Text(
              e.value,
              style: switch (e.key) {
                _Block.h1 => const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                _Block.h2 => const TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
                _Block.h3 => const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                _ => null,
              },
            ),
          ),
      ],
      child: Container(
        height: 38,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        alignment: Alignment.center,
        child: Row(
          children: [
            SizedBox(
              width: 74,
              child: Text(
                styleNow,
                style: theme.textTheme.labelLarge!.copyWith(
                  color: on ? cs.onSurface : cs.onSurfaceVariant.withAlpha(120),
                ),
              ),
            ),
            Icon(Icons.arrow_drop_down, color: cs.onSurfaceVariant),
          ],
        ),
      ),
    );
    final marks = [
      btn(
        Icons.format_bold,
        tr('geoui.editor.bold'),
        () => _toggle(boldAttribution),
        active: _has(boldAttribution),
      ),
      btn(
        Icons.format_italic,
        tr('geoui.editor.italic'),
        () => _toggle(italicsAttribution),
        active: _has(italicsAttribution),
      ),
      btn(
        Icons.format_strikethrough,
        tr('geoui.editor.strikethrough'),
        () => _toggle(strikethroughAttribution),
        active: _has(strikethroughAttribution),
      ),
      btn(Icons.code, tr('geoui.editor.code'), () => _toggle(codeAttribution), active: _has(codeAttribution)),
      btn(
        Icons.link,
        _hasLink ? tr('geoui.editor.remove_link') : tr('geoui.editor.link'),
        _link,
        active: _hasLink,
      ),
    ];
    final blocks = [
      btn(
        Icons.format_list_bulleted,
        tr('geoui.editor.bullets'),
        () => _setBlock(_Block.bullets),
        active: block == _Block.bullets,
      ),
      btn(
        Icons.format_list_numbered,
        tr('geoui.editor.numbers'),
        () => _setBlock(_Block.numbers),
        active: block == _Block.numbers,
      ),
      btn(
        Icons.format_quote,
        tr('geoui.editor.quote'),
        () => _setBlock(_Block.quote),
        active: block == _Block.quote,
      ),
      btn(Icons.horizontal_rule, tr('geoui.editor.divider'), _rule),
      if (widget.pickImage != null)
        btn(Icons.add_photo_alternate_outlined, tr('geoui.editor.picture'), _picture),
    ];
    final history = [
      btn(Icons.undo, tr('geoui.editor.undo'), _editor.history.isEmpty ? null : () => _editor.undo()),
      btn(Icons.redo, tr('geoui.editor.redo'), _editor.future.isEmpty ? null : () => _editor.redo()),
    ];
    // The text style as one icon (a phone has no room for its name).
    final styleIcon = PopupMenuButton<_Block>(
      enabled: on,
      tooltip: tr('geoui.editor.text_style'),
      onSelected: (b) => _setBlock(b == block ? _Block.paragraph : b),
      itemBuilder: (_) => [
        for (final e in styleNames.entries)
          CheckedPopupMenuItem(value: e.key, checked: e.key == block, child: Text(e.value)),
      ],
      child: SizedBox(
        width: 38,
        height: 38,
        child: Icon(
          Icons.text_fields,
          size: 20,
          color: on ? cs.onSurfaceVariant : cs.onSurfaceVariant.withAlpha(96),
        ),
      ),
    );
    // What is seldom used on a phone, kept one tap away.
    PopupMenuItem<VoidCallback> item(IconData icon, String label, VoidCallback? tap, {bool active = false}) =>
        PopupMenuItem<VoidCallback>(
          value: tap,
          enabled: tap != null,
          child: Row(
            children: [
              Icon(icon, size: 20, color: active ? cs.primary : cs.onSurfaceVariant),
              const SizedBox(width: 14),
              Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
            ],
          ),
        );
    final more = PopupMenuButton<VoidCallback>(
      tooltip: tr('geoui.editor.more'),
      onSelected: (tap) => tap(),
      itemBuilder: (_) => [
        item(
          Icons.format_strikethrough,
          tr('geoui.editor.strikethrough'),
          on ? () => _toggle(strikethroughAttribution) : null,
          active: _has(strikethroughAttribution),
        ),
        item(Icons.code, tr('geoui.editor.code'), on ? () => _toggle(codeAttribution) : null,
            active: _has(codeAttribution)),
        item(
          Icons.format_list_numbered,
          tr('geoui.editor.numbers'),
          on ? () => _setBlock(_Block.numbers) : null,
          active: block == _Block.numbers,
        ),
        item(Icons.horizontal_rule, tr('geoui.editor.divider'), on ? _rule : null),
        item(Icons.redo, tr('geoui.editor.redo'), _editor.future.isEmpty ? null : () => _editor.redo()),
        if (widget.source) item(Icons.data_object, tr('geoui.editor.source_tip'), () => _setSource(true)),
      ],
      child: SizedBox(
        width: 38,
        height: 38,
        child: Icon(Icons.more_horiz, size: 20, color: cs.onSurfaceVariant),
      ),
    );
    return Container(
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        border: Border(bottom: BorderSide(color: cs.outlineVariant)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: _column(
        LayoutBuilder(
          builder: (context, box) {
            // One row when everything fits; otherwise the text style and
            // undo/redo above, the formatting below, every button in sight.
            if (box.maxWidth >= 600) {
              return Row(children: [
                style, gap(), ...marks, gap(), ...blocks, const Spacer(), ...history,
                if (widget.source) _sourceSwitch(cs),
              ]);
            }
            // A phone: one row. What is used while writing a letter stays
            // in sight; the rest is one tap away under More. Three rows of
            // buttons took a fifth of the screen from the text.
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: BoxConstraints(minWidth: box.maxWidth),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    styleIcon,
                    marks[0],
                    marks[1],
                    marks[4],
                    blocks[0],
                    blocks[2],
                    if (widget.pickImage != null) blocks.last,
                    history[0],
                    more,
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _counter(ThemeData theme) {
    final cs = theme.colorScheme;
    final limit = widget.limit;
    if (limit == null) return const SizedBox.shrink();
    final left = limit - _bytes;
    final over = left < 0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      child: Row(
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: (_bytes / limit).clamp(0.0, 1.0),
                minHeight: 3,
                color: over ? cs.error : (left < limit * 0.1 ? cs.tertiary : cs.primary),
                backgroundColor: cs.surfaceContainerHighest,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Text(
            over ? trn('geoui.editor.too_long', -left) : trn('geoui.editor.left', left),
            style: theme.textTheme.labelMedium!.copyWith(color: over ? cs.error : cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    // [side]: the margin that puts the text in the title's column.
    Widget editorAt(double side) => SuperEditor(
      editor: _editor,
      focusNode: _focus,
      // The toolbar's menus and dialogs take focus for a moment; what was
      // selected must still be there when they apply to it.
      selectionPolicies: const SuperEditorSelectionPolicies(
        clearSelectionWhenEditorLosesFocus: false,
        clearSelectionWhenImeConnectionCloses: false,
      ),
      stylesheet: _stylesheet(theme, side),
      selectionStyle: SelectionStyles(selectionColor: cs.primary.withAlpha(70)),
      documentOverlayBuilders: [
        DefaultCaretOverlayBuilder(caretStyle: CaretStyle(color: cs.primary, width: 2)),
        if (theme.platform == TargetPlatform.iOS) ...[
          SuperEditorIosHandlesDocumentLayerBuilder(),
          SuperEditorIosToolbarFocalPointDocumentLayerBuilder(),
        ],
        if (theme.platform == TargetPlatform.android) ...[
          SuperEditorAndroidToolbarFocalPointDocumentLayerBuilder(),
          SuperEditorAndroidHandlesDocumentLayerBuilder(),
        ],
      ],
      componentBuilders: [
        const _PictureComponentBuilder(),
        HintComponentBuilder(
          widget.hint ?? tr('geoui.editor.hint'),
          (_) => theme.textTheme.bodyLarge!.copyWith(color: cs.onSurfaceVariant.withAlpha(150), height: 1.55),
        ),
        ...defaultComponentBuilders,
      ],
      plugins: {MarkdownInlineUpstreamSyntaxPlugin()},
    );
    final page = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.onTitleChanged != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: _column(
              TextField(
                controller: _title,
                style: theme.textTheme.headlineSmall!.copyWith(fontWeight: FontWeight.w700),
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  hintText: widget.titleHint ?? tr('geoui.editor.title_hint'),
                  border: InputBorder.none,
                  isCollapsed: false,
                ),
                onChanged: (t) {
                  widget.onTitleChanged!(t);
                  setState(() => _bytes = _count(_emitted));
                },
                onSubmitted: (_) => _focus.requestFocus(),
              ),
            ),
          ),
        _toolbar(theme),
        Expanded(
          // Its own scroller, the width of the screen: a writing screen keeps
          // the toolbar in place while the text scrolls under it. The text
          // keeps to the title's column (_column).
          child: LayoutBuilder(
            builder: (context, box) {
              final side = box.maxWidth > _columnWidth + 32 ? (box.maxWidth - _columnWidth) / 2 : 16.0;
              if (_showSource) {
                // The app's code editor, highlighting Markdown.
                return Padding(
                  padding: EdgeInsets.fromLTRB(side - 8, 8, side - 8, 8),
                  child: CodeEditorField(
                    fieldName: 'markdown',
                    label: '',
                    languageId: 'markdown',
                    initialValue: _emitted,
                    onChanged: _sourceEdited,
                    expand: true,
                  ),
                );
              }
              // A tap on the empty part of the page (below a short text) is
              // a tap on the text: the caret goes to its end. Without it a
              // phone left the keyboard on the field above.
              return GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: _caretToEnd,
                child: _OwnScroll(controller: _scroll, child: editorAt(side)),
              );
            },
          ),
        ),
        Divider(height: 1, color: cs.outlineVariant),
        _counter(theme),
      ],
    );
    if (widget.fill) return page;
    // Inside a scrolling screen: a box of its own height.
    final h = (MediaQuery.sizeOf(context).height - 260).clamp(320.0, 900.0);
    return Container(
      height: h,
      decoration: BoxDecoration(
        border: Border.all(color: cs.outlineVariant),
        borderRadius: BorderRadius.circular(12),
      ),
      clipBehavior: Clip.antiAlias,
      child: page,
    );
  }
}

/// super_editor scrolls the nearest scrolling ancestor (its documented way to
/// sit in a scroll view): this one is the writing surface's own, so the title
/// and toolbar above stay where they are while the text scrolls.
class _OwnScroll extends StatelessWidget {
  const _OwnScroll({required this.controller, required this.child});
  final ScrollController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) => Scrollbar(
    controller: controller,
    child: CustomScrollView(
      controller: controller,
      // Inside a CustomScrollView SuperEditor is a sliver itself.
      slivers: [child],
    ),
  );
}

/// Pictures by reference in the editor ([XprsMdPicture]); anything else is
/// left to the default builders.
class _PictureComponentBuilder implements ComponentBuilder {
  const _PictureComponentBuilder();

  @override
  SingleColumnLayoutComponentViewModel? createViewModel(Document document, DocumentNode node) =>
      const ImageComponentBuilder().createViewModel(document, node);

  @override
  Widget? createComponent(
    SingleColumnDocumentComponentContext context,
    SingleColumnLayoutComponentViewModel vm,
  ) {
    if (vm is! ImageComponentViewModel) return null;
    return ImageComponent(
      componentKey: context.componentKey,
      imageUrl: vm.imageUrl,
      expectedSize: vm.expectedSize,
      selection: vm.selection?.nodeSelection as UpstreamDownstreamNodeSelection?,
      selectionColor: vm.selectionColor,
      opacity: vm.opacity,
      imageBuilder: (context, ref) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Center(child: XprsMdPicture(ref, maxHeight: 320)),
      ),
    );
  }
}
