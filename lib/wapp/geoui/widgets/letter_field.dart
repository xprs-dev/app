/*
 * `$type:"letter"` — one letter, read as a page: what it is about, who wrote
 * it and when, the words, the pictures in it, the files with it, and what can
 * be done about it.
 *
 * A mail was drawn as an article (`markdown` with a title and a line under
 * it) below a list row for its attachments, which gave a letter the look of a
 * blog post: a headline, no writer, lines broken twice (2026-12-23). This is
 * the shape of a letter instead, for any wapp that has one to show. The wapp
 * says what is in it; how text cut by a mail program, quoted letters and
 * links are shown is decided here (lib/util/letter_text.dart).
 *
 * Value (ui.field.set):
 *
 *   {"subject": "Lunch?",
 *    "name": "Ann Example", "address": "ann@example.org", "seed": "ann@…",
 *    "time": "22 Dec, 18:35", "line": "to x1abcd@xprs.chat",
 *    "text": "…", "markdown": false,
 *    "notice": "",                      a line the reader must not miss
 *    "busy": "Downloading",             work in hand, "" for none
 *    "fetch": {"label": "Download, 3 MB", "command": "m_download"},
 *    "files": [{"id": "0", "name": "plan.pdf", "detail": "120 KB",
 *               "icon": "attachment", "picture": "/path", "busy": false}],
 *    "actions": [{"command": "m_reply", "label": "Reply", "icon": "reply"}]}
 *
 * Everything but `text` is optional. A file with a `picture` (a picture on
 * this device) is shown, in the text where the text names it (`[plan.jpg]`),
 * else under it. A tap on a file or picture sends the field's `open` command
 * with `<field>_id`.
 */
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../../services/i18n/core_i18n.dart';
import '../../../util/letter_text.dart';
import '../local_image.dart';
import 'generated_avatar.dart';
import 'markdown_editor_field.dart' show XprsMdPicture;
import 'xprs_md_text.dart';

class LetterField extends StatefulWidget {
  const LetterField({
    super.key,
    required this.value,
    required this.iconFor,
    required this.onCommand,
    this.openCommand = '',
  });

  final Map<String, dynamic> value;
  final IconData Function(String name) iconFor;

  /// [id] names the file, or is empty.
  final void Function(String command, String id) onCommand;

  /// What a tapped file sends.
  final String openCommand;

  @override
  State<LetterField> createState() => _LetterFieldState();
}

class _LetterFieldState extends State<LetterField> {
  /// The quoted parts opened by the reader, by their place in the text.
  final Set<int> _open = {};
  String _text = '';
  List<LetterBlock> _blocks = const [];

  String _s(String k) => (widget.value[k] ?? '').toString();

  List<Map<String, dynamic>> _list(String k) => [
        for (final m in (widget.value[k] is List ? widget.value[k] as List : const []))
          if (m is Map) m.cast<String, dynamic>()
      ];

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void didUpdateWidget(LetterField old) {
    super.didUpdateWidget(old);
    if (_s('text') != _text) {
      _open.clear();
      _read();
    }
  }

  /// Once per text, not per frame.
  void _read() {
    _text = _s('text');
    _blocks = widget.value['markdown'] == true ? const [] : letterBlocks(_text);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final files = _list('files');
    final fetch = widget.value['fetch'];
    final busy = _s('busy');
    final notice = _s('notice');
    // Pictures the text names are drawn there and not again under it.
    final placed = <String>{};
    final words = _words(context, files, placed);
    final pictures = [
      for (final f in files)
        if ('${f['picture'] ?? ''}'.isNotEmpty && !placed.contains('${f['id']}')) f
    ];
    final rest = [
      for (final f in files)
        if ('${f['picture'] ?? ''}'.isEmpty) f
    ];
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 736),
        child: SizedBox(
          width: double.infinity,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_s('subject').isNotEmpty)
                SelectableText(
                  _s('subject'),
                  style: t.titleLarge?.copyWith(fontWeight: FontWeight.w600, height: 1.3),
                ),
              const SizedBox(height: 14),
              _writer(context),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Divider(height: 1, color: cs.outlineVariant),
              ),
              if (notice.isNotEmpty) _notice(context, notice),
              if (busy.isNotEmpty) ...[
                const LinearProgressIndicator(minHeight: 2),
                const SizedBox(height: 8),
                Text(busy, style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                const SizedBox(height: 16),
              ],
              if (fetch is Map)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.icon(
                      onPressed: () =>
                          widget.onCommand('${fetch['command'] ?? ''}', ''),
                      icon: const Icon(Icons.download, size: 18),
                      label: Text('${fetch['label'] ?? ''}'),
                    ),
                  ),
                ),
              ...words,
              for (final f in pictures) _picture(context, f),
              if (rest.isNotEmpty) const SizedBox(height: 8),
              for (final f in rest) _file(context, f),
              if (_list('actions').isNotEmpty) _actions(context),
            ],
          ),
        ),
      ),
    );
  }

  Widget _writer(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final address = _s('address');
    final name = _s('name').isEmpty ? address : _s('name');
    final small = t.bodySmall?.copyWith(color: cs.onSurfaceVariant, height: 1.4);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GeneratedAvatar(seed: _s('seed').isEmpty ? address : _s('seed'), size: 40),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Expanded(
                    child: Text(name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.bodyLarge?.copyWith(fontWeight: FontWeight.w600)),
                  ),
                  const SizedBox(width: 8),
                  Text(_s('time'), style: small),
                ],
              ),
              // The address always beside a name: the name is a claim.
              if (name != address) SelectableText(address, maxLines: 1, style: small),
              if (_s('line').isNotEmpty)
                Text(_s('line'), maxLines: 2, overflow: TextOverflow.ellipsis, style: small),
            ],
          ),
        ),
      ],
    );
  }

  Widget _notice(BuildContext context, String text) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: cs.outline),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 18, color: cs.onSurface),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: Theme.of(context).textTheme.bodyMedium)),
        ],
      ),
    );
  }

  List<Widget> _words(BuildContext context, List<Map<String, dynamic>> files,
      Set<String> placed) {
    final cs = Theme.of(context).colorScheme;
    final body = Theme.of(context)
        .textTheme
        .bodyLarge!
        .copyWith(height: 1.5, color: cs.onSurface);
    if (_text.trim().isEmpty) return const [];
    if (widget.value['markdown'] == true) {
      return [
        XprsMdText(
          _text,
          style: body,
          linkColor: cs.primary,
          mutedColor: cs.onSurfaceVariant,
          codeBackground: cs.surfaceContainerHighest,
          imageFor: (ref, alt) => XprsMdPicture(ref, alt: alt),
        ),
        const SizedBox(height: 16),
      ];
    }
    final out = <Widget>[];
    for (var i = 0; i < _blocks.length; i++) {
      final b = _blocks[i];
      switch (b.part) {
        case LetterPart.rule:
          out.add(Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Divider(height: 1, color: cs.outlineVariant),
          ));
        case LetterPart.text:
          out.addAll(_textWithPictures(context, b.text, body, files, placed));
        case LetterPart.quote:
          out.add(_quote(context, i, b.text, body));
      }
    }
    return out;
  }

  /// [text], with the pictures it names by `[name]` in their place.
  List<Widget> _textWithPictures(BuildContext context, String text,
      TextStyle style, List<Map<String, dynamic>> files, Set<String> placed) {
    final out = <Widget>[];
    var rest = text;
    void say(String s) {
      final t = s.trim();
      if (t.isEmpty) return;
      out.add(Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: LinkedText(t, style: style),
      ));
    }

    while (true) {
      Map<String, dynamic>? first;
      var at = -1;
      for (final f in files) {
        if ('${f['picture'] ?? ''}'.isEmpty || placed.contains('${f['id']}')) continue;
        final n = rest.indexOf('[${f['name']}]');
        if (n >= 0 && (at < 0 || n < at)) {
          at = n;
          first = f;
        }
      }
      if (first == null) break;
      say(rest.substring(0, at));
      out.add(_picture(context, first));
      placed.add('${first['id']}');
      rest = rest.substring(at + '[${first['name']}]'.length);
    }
    say(rest);
    return out;
  }

  Widget _quote(BuildContext context, int at, String text, TextStyle style) {
    final cs = Theme.of(context).colorScheme;
    final open = _open.contains(at);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextButton.icon(
            style: TextButton.styleFrom(
              foregroundColor: cs.onSurfaceVariant,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              visualDensity: VisualDensity.compact,
            ),
            onPressed: () =>
                setState(() => open ? _open.remove(at) : _open.add(at)),
            icon: Icon(open ? Icons.expand_less : Icons.more_horiz, size: 20),
            label: Text(tr(open ? 'geoui.letter.quote.hide' : 'geoui.letter.quote.show')),
          ),
          if (open)
            Container(
              padding: const EdgeInsets.only(left: 12),
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: cs.outlineVariant, width: 3)),
              ),
              child: LinkedText(text,
                  style: style.copyWith(color: cs.onSurfaceVariant)),
            ),
        ],
      ),
    );
  }

  Widget _picture(BuildContext context, Map<String, dynamic> f) {
    final image = localImage('${f['picture']}', width: 1080);
    if (image == null) return _file(context, f);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 480),
          child: GestureDetector(
            onTap: () => _tapped(f),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image(
                image: image,
                fit: BoxFit.contain,
                semanticLabel: '${f['name'] ?? ''}',
                errorBuilder: (_, __, ___) => _file(context, f),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _tapped(Map<String, dynamic> f) {
    if (widget.openCommand.isNotEmpty) {
      widget.onCommand(widget.openCommand, '${f['id'] ?? ''}');
    }
  }

  Widget _file(BuildContext context, Map<String, dynamic> f) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final busy = f['busy'] == true;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Colors.transparent,
        shape: RoundedRectangleBorder(
          side: BorderSide(color: cs.outlineVariant),
          borderRadius: BorderRadius.circular(10),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: busy ? null : () => _tapped(f),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                busy
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(widget.iconFor('${f['icon'] ?? 'attachment'}'),
                        size: 22, color: cs.onSurfaceVariant),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${f['name'] ?? ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                      if ('${f['detail'] ?? ''}'.isNotEmpty)
                        Text('${f['detail']}',
                            style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _actions(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 24),
        child: Row(
          children: [
            for (final (i, a) in _list('actions').indexed) ...[
              if (i > 0) const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => widget.onCommand('${a['command'] ?? ''}', ''),
                  icon: Icon(widget.iconFor('${a['icon'] ?? ''}'), size: 18),
                  label: Text('${a['label'] ?? ''}',
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
            ],
          ],
        ),
      );
}

/// Plain words, to select, with the web addresses in them to tap. Nothing
/// else in them means anything: a letter is not markdown.
class LinkedText extends StatefulWidget {
  const LinkedText(this.text, {super.key, required this.style});
  final String text;
  final TextStyle style;

  @override
  State<LinkedText> createState() => _LinkedTextState();
}

class _LinkedTextState extends State<LinkedText> {
  final List<TapGestureRecognizer> _taps = [];
  late List<(int, int)> _links = letterLinks(widget.text);

  @override
  void didUpdateWidget(LinkedText old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text) _links = letterLinks(widget.text);
  }

  void _drop() {
    for (final t in _taps) {
      t.dispose();
    }
    _taps.clear();
  }

  @override
  void dispose() {
    _drop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_links.isEmpty) return SelectableText(widget.text, style: widget.style);
    _drop();
    final link = widget.style.copyWith(
      color: Theme.of(context).colorScheme.primary,
      decoration: TextDecoration.underline,
    );
    final spans = <TextSpan>[];
    var at = 0;
    for (final (a, b) in _links) {
      if (a > at) spans.add(TextSpan(text: widget.text.substring(at, a)));
      final url = widget.text.substring(a, b);
      final tap = TapGestureRecognizer()..onTap = () => openExternalLink(url);
      _taps.add(tap);
      spans.add(TextSpan(text: url, style: link, recognizer: tap));
      at = b;
    }
    if (at < widget.text.length) spans.add(TextSpan(text: widget.text.substring(at)));
    return SelectableText.rich(TextSpan(style: widget.style, children: spans));
  }
}
