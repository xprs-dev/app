/*
 * CodeEditorField — syntax-highlighted monospace editor for use inside
 * the GeoUI renderer. Backs the new `$type:"code"` field type.
 *
 * The editor is a single [TextField] whose controller is a
 * [SyntaxHighlightController]; that controller re-parses on every
 * text change and returns styled [TextSpan]s via
 * `buildTextSpan(...)`. Syntax colouring is therefore free — no
 * repainting in this widget — we only handle the chrome (border,
 * label, tip, optional line-number gutter).
 */

import 'package:flutter/material.dart';

import 'syntax_highlight_controller.dart';

class CodeEditorField extends StatefulWidget {
  /// GeoUI field name used as the key in the bindings map.
  final String fieldName;

  /// Label shown above the editor. May be empty.
  final String label;

  /// Short help text shown below the editor. May be null.
  final String? tip;

  /// highlight.js language id — `c`, `cpp`, `dart`, etc. See
  /// [extensionToLanguageId] for the full list.
  final String languageId;

  /// Initial text. Subsequent updates come through [onChanged].
  final String initialValue;

  /// Fired on every keystroke with the full current text.
  final ValueChanged<String> onChanged;

  /// When true, the underlying [TextField] is read-only (text still
  /// selectable for copy, but no edits) and the text dims. Used by
  /// App Creator to lock the Code tab when a loaded wapp doesn't
  /// ship `main.c` so the user can't accidentally type into a
  /// nothing-burger.
  final bool readOnly;

  /// When true the editor fills its parent's height (used inside the
  /// single-wapp editor's split pane) instead of the default
  /// 240–520px box. The parent must give it bounded height (e.g. an
  /// Expanded), and the label/tip are dropped to maximise editor area.
  final bool expand;

  /// Examples a person drops in at the cursor, from the wapp
  /// (`<field>__snippets`, wapp-interfaces.md 14.0.5):
  /// `{"button","title","where","nowhere","groups":[{"name","items":[
  /// {"label","about","code","top"?}]}]}`. `top` goes after the last
  /// `#include` (a callback the code names), once. Null: no Insert button.
  final Map<String, dynamic>? snippets;

  /// What is wrong and where, from the wapp (`<field>__error`,
  /// wapp-interfaces.md 14.0.6): `{"line": 4, "text": "Line 4: unexpected
  /// token"}`; null or `{}` for nothing. As Turbo Pascal did: a red bar over
  /// the code says it, the line's number is marked, and the view goes there.
  final Map<String, dynamic>? error;

  const CodeEditorField({
    super.key,
    required this.fieldName,
    required this.label,
    required this.languageId,
    required this.initialValue,
    required this.onChanged,
    this.tip,
    this.readOnly = false,
    this.expand = false,
    this.snippets,
    this.error,
  });

  @override
  State<CodeEditorField> createState() => _CodeEditorFieldState();
}

class _CodeEditorFieldState extends State<CodeEditorField> {
  late final SyntaxHighlightController _controller;

  // Matched between the editor and the gutter so line numbers align.
  static const double _fontSize = 13;
  static const double _lineHeight = 1.45;
  static const String _fontFamily = 'monospace';

  @override
  void initState() {
    super.initState();
    _controller = SyntaxHighlightController(
      languageId: widget.languageId,
      text: widget.initialValue,
    );
    _controller.addListener(_onTextChanged);
    final line = _errorLine;
    if (line != null) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _goToLine(line, focus: false));
    }
  }

  void _onTextChanged() {
    widget.onChanged(_controller.text);
    // A rebuild is needed so the line-number gutter catches up.
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(CodeEditorField oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The parent (GeoUI renderer) passes `initialValue` from the
    // bindings map on every rebuild. When the host mutates those
    // bindings outside the widget (e.g. App Creator's load_existing
    // action pushes a whole new source string), the new initialValue
    // differs from BOTH the old widget value and the current
    // controller text. That combination means "someone replaced the
    // content from underneath us" — sync the controller.
    //
    // The double comparison is important: during normal typing the
    // new initialValue equals the current controller text (because
    // onChanged already ran and wrote it back to the bindings), so
    // we must not reset.
    if (oldWidget.initialValue != widget.initialValue &&
        widget.initialValue != _controller.text) {
      _controller.text = widget.initialValue;
    }
    // A new error: the view goes to its line (after this frame, once the
    // text it names is laid out).
    final line = _errorLine;
    if (line != null &&
        (line != _lineOf(oldWidget.error) ||
            _errorText != _textOf(oldWidget.error))) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _goToLine(line, focus: false));
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onTextChanged);
    _controller.dispose();
    _focus.dispose();
    _vScroll.dispose();
    super.dispose();
  }

  // ── The error mark ─────────────────────────────────────────────────

  final ScrollController _vScroll = ScrollController();

  static int? _lineOf(Map<String, dynamic>? e) {
    final l = e?['line'];
    return l is num && l > 0 ? l.toInt() : null;
  }

  static String _textOf(Map<String, dynamic>? e) => '${e?['text'] ?? ''}';

  int? get _errorLine => _lineOf(widget.error);
  String get _errorText => _textOf(widget.error);

  /// The cursor to the start of [line] and the view onto it; [focus] also
  /// opens the keyboard (a tap on the error bar), a new error does not.
  void _goToLine(int line, {required bool focus}) {
    if (!mounted) return;
    final text = _controller.text;
    var at = 0;
    for (var l = 1; l < line && at < text.length; l++) {
      final nl = text.indexOf('\n', at);
      if (nl < 0) break;
      at = nl + 1;
    }
    _controller.selection = TextSelection.collapsed(offset: at);
    if (focus) _focus.requestFocus();
    if (_vScroll.hasClients) {
      final rowH = _fontSize * _lineHeight;
      final target = ((line - 3) * rowH).clamp(
          0.0, _vScroll.position.maxScrollExtent);
      _vScroll.animateTo(target,
          duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    }
  }

  Widget _errorBar(ColorScheme cs) {
    final line = _errorLine!;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: cs.errorContainer,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _goToLine(line, focus: true),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(children: [
              Icon(Icons.error_outline, size: 20, color: cs.onErrorContainer),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _errorText.isEmpty ? 'Line $line' : _errorText,
                  style: TextStyle(
                    color: cs.onErrorContainer,
                    fontFamily: _fontFamily,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Icon(Icons.arrow_downward, size: 18, color: cs.onErrorContainer),
            ]),
          ),
        ),
      ),
    );
  }

  // ── Insert: examples dropped in at the cursor ──────────────────────

  final FocusNode _focus = FocusNode();

  List<Map<String, dynamic>> get _groups {
    final g = widget.snippets?['groups'];
    if (g is! List) return const [];
    return g.whereType<Map>().map((m) => m.cast<String, dynamic>()).toList();
  }

  String _say(String key, String fallback) {
    final v = widget.snippets?[key];
    return v is String && v.isNotEmpty ? v : fallback;
  }

  /// The line the cursor is on (1-based), or null before it was put anywhere.
  int? get _cursorLine {
    final sel = _controller.selection;
    if (!sel.isValid) return null;
    // Where an insert goes: after a selection, so its last line.
    final at = (sel.isCollapsed ? sel.start : sel.end)
        .clamp(0, _controller.text.length);
    return '\n'.allMatches(_controller.text.substring(0, at)).length + 1;
  }

  Widget _insertBar(ColorScheme cs) {
    final line = _cursorLine;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          FilledButton.tonalIcon(
            onPressed: _openSnippets,
            icon: const Icon(Icons.add_circle_outline, size: 20),
            label: Text(_say('button', 'Insert')),
          ),
          const SizedBox(width: 12),
          if (line != null)
            Text(
              'Line $line',
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: cs.onSurfaceVariant),
            ),
        ],
      ),
    );
  }

  Future<void> _openSnippets() async {
    final line = _cursorLine;
    final where = line != null
        ? '${_say('where', 'It goes where your cursor is: line ')}$line'
        : _say('nowhere', 'Tap a line first; for now it goes at the end.');
    final picked = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 760),
      builder: (_) => _SnippetSheet(
        title: _say('title', 'Insert'),
        where: where,
        groups: _groups,
        languageId: widget.languageId,
      ),
    );
    if (picked != null && mounted) _insert(picked);
  }

  /// Puts [s] in on its own lines at the cursor, indented like the code
  /// around it; its `top` part (once) after the last #include. The inserted
  /// code is left selected, so the person sees where it went.
  void _insert(Map<String, dynamic> s) {
    var text = _controller.text;
    final code = (s['code'] as String?) ?? '';
    final top = s['top'] as String?;
    final sel = _controller.selection;
    // After a selection (the example just inserted is left selected), not
    // inside it: a second example follows the first.
    var at = !sel.isValid
        ? text.length
        : (sel.isCollapsed ? sel.start : sel.end).clamp(0, text.length);

    final ls = at == 0 ? 0 : text.lastIndexOf('\n', at - 1) + 1;
    var le = text.indexOf('\n', at);
    if (le < 0) le = text.length;
    final current = text.substring(ls, le);
    String indentOf(String l) => l.substring(0, l.length - l.trimLeft().length);
    String indent;
    int start, end;
    String before = '', after = '';
    final emptyBody = RegExp(r'\{\s*\}\s*$').firstMatch(current);
    if (emptyBody != null) {
      // `void setup(void) { }`: opened up, the code inside the braces (after
      // the line it would be outside the function).
      indent = '${indentOf(current)}    ';
      start = ls + emptyBody.start + 1;
      end = le;
      before = '\n';
      after = '\n${indentOf(current)}}';
    } else if (current.trim().isEmpty) {
      // A blank line: the code takes its place, indented like the line
      // above (one step more after an opening brace).
      var prev = '';
      for (var p = ls - 1; p > 0;) {
        final s0 = text.lastIndexOf('\n', p - 1) + 1;
        final l = text.substring(s0, p);
        if (l.trim().isNotEmpty) {
          prev = l;
          break;
        }
        p = s0 - 1;
      }
      indent = indentOf(prev) + (prev.trimRight().endsWith('{') ? '    ' : '');
      start = ls;
      end = le;
    } else {
      // Mid-code: on a new line after this one.
      indent = indentOf(current) +
          (current.trimRight().endsWith('{') ? '    ' : '');
      start = le;
      end = le;
      before = '\n';
    }
    final block = code
        .split('\n')
        .map((l) => l.isEmpty ? l : '$indent$l')
        .join('\n');
    text = text.replaceRange(start, end, '$before$block$after');
    var selStart = start + before.length;
    var selEnd = selStart + block.length;

    if (top != null && top.isNotEmpty) {
      final firstLine = top.split('\n').firstWhere(
          (l) => l.trim().isNotEmpty && !l.trimLeft().startsWith('/*'),
          orElse: () => top);
      if (!text.contains(firstLine)) {
        final inc = RegExp(r'^#include.*$', multiLine: true);
        final last = inc.allMatches(text).lastOrNull;
        final pos = last?.end ?? 0;
        final add = last != null ? '\n\n$top\n' : '$top\n\n';
        text = text.replaceRange(pos, pos, add);
        if (pos <= selStart) {
          selStart += add.length;
          selEnd += add.length;
        }
      }
    }
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection(baseOffset: selStart, extentOffset: selEnd),
    );
    _focus.requestFocus();
  }

  int get _lineCount {
    final text = _controller.text;
    if (text.isEmpty) return 1;
    return '\n'.allMatches(text).length + 1;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    // Fill mode: the editor box fills its parent (the single-wapp
    // editor gives it an Expanded). No label/tip chrome — the panel
    // header supplies the heading — so the whole pane is editor.
    if (widget.expand) return _editorBox(cs, fill: true);

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.label.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 6),
              child: Text(
                widget.label,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: cs.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          if (_groups.isNotEmpty && !widget.readOnly) _insertBar(cs),
          if (_errorLine != null) _errorBar(cs),
          _editorBox(cs, fill: false),
          if (widget.tip != null && widget.tip!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 4, top: 6),
              child: Text(
                widget.tip!,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ),
        ],
      ),
    );
  }

  /// The dark editor box (gutter + highlighted TextField). When [fill]
  /// it has no max height so it expands to the bounded height its parent
  /// gives it; otherwise it uses the default 240–520px box.
  Widget _editorBox(ColorScheme cs, {required bool fill}) {
    final decoration = BoxDecoration(
      color: const Color(0xFF1E1E1E),
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: cs.outlineVariant.withAlpha(80)),
    );
    // Fill mode: a self-scrolling TextField that exactly fills the
    // bounded height its parent (an Expanded) gives it — guaranteed not
    // to overflow. (The line-number gutter needs the intrinsic-height
    // layout below, which grows with content, so it's used only in the
    // capped non-fill box.)
    if (fill) {
      // Code does not wrap: a wrapped line reads as two statements, and on
      // a phone a C line broke every two or three words. The box is as wide
      // as the longest line and scrolls sideways; text is capped at its
      // normal size (a 130% system font made every line wrap).
      return Container(
        width: double.infinity,
        decoration: decoration,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.0,
          child: LayoutBuilder(
            builder: (context, box) {
              final width = box.maxWidth.isFinite
                  ? (_longestLine * _fontSize * 0.62 + 24)
                        .clamp(box.maxWidth, 20000.0)
                        .toDouble()
                  : 2000.0;
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: width,
                  height: box.maxHeight,
                  child: _fillField(),
                ),
              );
            },
          ),
        ),
      );
    }
    return _cappedBox(cs, decoration);
  }

  /// Characters in the longest line, for the unwrapped width.
  int get _longestLine {
    var longest = 0, run = 0;
    final t = _controller.text;
    for (var i = 0; i < t.length; i++) {
      if (t.codeUnitAt(i) == 10) {
        if (run > longest) longest = run;
        run = 0;
      } else {
        run++;
      }
    }
    return run > longest ? run : longest;
  }

  Widget _fillField() {
    return TextField(
      controller: _controller,
      expands: true,
      maxLines: null,
      minLines: null,
      readOnly: widget.readOnly,
      enableInteractiveSelection: true,
      keyboardType: TextInputType.multiline,
      textAlignVertical: TextAlignVertical.top,
      cursorColor: Colors.white,
      scrollPhysics: const ClampingScrollPhysics(),
      style: TextStyle(
        fontFamily: _fontFamily,
        fontSize: _fontSize,
        height: _lineHeight,
        color: widget.readOnly ? Colors.white54 : Colors.white,
      ),
      decoration: const InputDecoration(
        border: InputBorder.none,
        isDense: true,
        isCollapsed: true,
      ),
    );
  }

  /// The width of one character of the editor's font, measured: a guess
  /// (0.62 of the size) was short for some monospace fonts, and the last
  /// characters of the longest line wrapped.
  double _charWidth() {
    final tp = TextPainter(
      text: const TextSpan(
        text: '0000000000',
        style: TextStyle(
            fontFamily: _fontFamily, fontSize: _fontSize, height: _lineHeight),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final w = tp.width / 10;
    tp.dispose();
    return w;
  }

  Widget _cappedBox(ColorScheme cs, BoxDecoration decoration) {
    // Code does not wrap here either (as in fill mode): the gutter numbers
    // lines of text, so a wrapped line pushed every number after it out of
    // step with its line, and a continuation row had no number at all. The
    // text scrolls sideways instead, the gutter stays put, and the text is
    // kept at its normal size so both keep the same row height.
    return LayoutBuilder(builder: (context, box) {
      final charW = _charWidth();
      final gutterW = '$_lineCount'.length * charW + 17; // padding, border
      // A margin over the measured width: the highlighter's spans and the
      // caret take a little more than plain text, and a wrap is what this
      // is here to prevent; extra room only scrolls.
      final textW = _longestLine * charW * 1.15 + 40;
      final room = (box.maxWidth.isFinite ? box.maxWidth : 600.0) - gutterW - 2;
      final width = textW > room ? textW : room;
      return Container(
        width: double.infinity,
        constraints: const BoxConstraints(minHeight: 240, maxHeight: 520),
        decoration: decoration,
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.0,
          child: Scrollbar(
            controller: _vScroll,
            child: SingleChildScrollView(
              controller: _vScroll,
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _LineNumberGutter(
                      lineCount: _lineCount,
                      fontSize: _fontSize,
                      lineHeight: _lineHeight,
                      fontFamily: _fontFamily,
                      errorLine: _errorLine,
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: SizedBox(
                          width: width,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 10,
                            ),
                            child: TextField(
                              controller: _controller,
                              focusNode: _focus,
                              maxLines: null,
                              minLines: 10,
                              readOnly: widget.readOnly,
                              enableInteractiveSelection: true,
                              keyboardType: TextInputType.multiline,
                              textAlignVertical: TextAlignVertical.top,
                              cursorColor: Colors.white,
                              style: TextStyle(
                                fontFamily: _fontFamily,
                                fontSize: _fontSize,
                                height: _lineHeight,
                                color: widget.readOnly
                                    ? Colors.white54
                                    : Colors.white,
                              ),
                              decoration: const InputDecoration(
                                border: InputBorder.none,
                                isDense: true,
                                isCollapsed: true,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    });
  }
}

/// The Insert sheet: a chip per group, then each example with what it does
/// and its code, coloured as it will be in the editor. A tap picks it.
class _SnippetSheet extends StatefulWidget {
  const _SnippetSheet({
    required this.title,
    required this.where,
    required this.groups,
    required this.languageId,
  });

  final String title;
  final String where;
  final List<Map<String, dynamic>> groups;
  final String languageId;

  @override
  State<_SnippetSheet> createState() => _SnippetSheetState();
}

class _SnippetSheetState extends State<_SnippetSheet> {
  int _group = 0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final g = widget.groups[_group.clamp(0, widget.groups.length - 1)];
    final items = (g['items'] is List ? g['items'] as List : const [])
        .whereType<Map>()
        .map((m) => m.cast<String, dynamic>())
        .toList();
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.8,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: Text(widget.title, style: theme.textTheme.titleLarge),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Row(children: [
              Icon(Icons.my_location, size: 16, color: cs.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(widget.where,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: cs.onSurfaceVariant)),
              ),
            ]),
          ),
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                for (var i = 0; i < widget.groups.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text('${widget.groups[i]['name'] ?? ''}'),
                      selected: i == _group,
                      onSelected: (_) => setState(() => _group = i),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, i) {
                final it = items[i];
                final top = it['top'] as String?;
                return Material(
                  color: cs.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(14),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => Navigator.of(context).pop(it),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(children: [
                            Expanded(
                              child: Text('${it['label'] ?? ''}',
                                  style: theme.textTheme.titleSmall
                                      ?.copyWith(fontWeight: FontWeight.w600)),
                            ),
                            Icon(Icons.add, size: 20, color: cs.primary),
                          ]),
                          if ('${it['about'] ?? ''}'.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text('${it['about']}',
                                  style: theme.textTheme.bodySmall
                                      ?.copyWith(color: cs.onSurfaceVariant)),
                            ),
                          const SizedBox(height: 10),
                          _CodePreview(
                              code: '${it['code'] ?? ''}',
                              languageId: widget.languageId),
                          if (top != null && top.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            _CodePreview(
                                code: top, languageId: widget.languageId),
                          ],
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// A few lines of code, coloured like the editor, scrolled sideways if long.
class _CodePreview extends StatefulWidget {
  const _CodePreview({required this.code, required this.languageId});
  final String code;
  final String languageId;

  @override
  State<_CodePreview> createState() => _CodePreviewState();
}

class _CodePreviewState extends State<_CodePreview> {
  late final SyntaxHighlightController _c =
      SyntaxHighlightController(languageId: widget.languageId, text: widget.code);

  @override
  void didUpdateWidget(_CodePreview old) {
    super.didUpdateWidget(old);
    // The list keeps this state for the same row when another group is
    // chosen: show the new example's code, not the last one's.
    if (old.code != widget.code) _c.text = widget.code;
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF1E1E1E),
        borderRadius: BorderRadius.circular(8),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: RichText(
          text: _c.buildTextSpan(
            context: context,
            withComposing: false,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 12.5,
              height: 1.4,
              color: Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}

/// Left-hand gutter with 1-indexed line numbers. Uses the same font
/// metrics as the editor so rows line up; the editor does not wrap, so
/// every row is one line and has its number.
class _LineNumberGutter extends StatelessWidget {
  final int lineCount;
  final double fontSize;
  final double lineHeight;
  final String fontFamily;
  final int? errorLine;

  const _LineNumberGutter({
    required this.lineCount,
    required this.fontSize,
    required this.lineHeight,
    required this.fontFamily,
    this.errorLine,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
      decoration: const BoxDecoration(
        color: Color(0x40000000),
        border: Border(right: BorderSide(color: Color(0x33FFFFFF))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 1; i <= lineCount; i++)
            Container(
              height: fontSize * lineHeight,
              // The error's line: its number on red, as Turbo Pascal's bar.
              decoration: i == errorLine
                  ? BoxDecoration(
                      color: const Color(0xFFD32F2F),
                      borderRadius: BorderRadius.circular(3))
                  : null,
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Text(
                '$i',
                style: TextStyle(
                  fontFamily: fontFamily,
                  fontSize: fontSize,
                  height: lineHeight,
                  color: i == errorLine
                      ? Colors.white
                      : Colors.white.withAlpha(100),
                  fontWeight: i == errorLine ? FontWeight.bold : null,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
