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
  }

  @override
  void dispose() {
    _controller.removeListener(_onTextChanged);
    _controller.dispose();
    super.dispose();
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
            child: SingleChildScrollView(
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _LineNumberGutter(
                      lineCount: _lineCount,
                      fontSize: _fontSize,
                      lineHeight: _lineHeight,
                      fontFamily: _fontFamily,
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

/// Left-hand gutter with 1-indexed line numbers. Uses the same font
/// metrics as the editor so rows line up; the editor does not wrap, so
/// every row is one line and has its number.
class _LineNumberGutter extends StatelessWidget {
  final int lineCount;
  final double fontSize;
  final double lineHeight;
  final String fontFamily;

  const _LineNumberGutter({
    required this.lineCount,
    required this.fontSize,
    required this.lineHeight,
    required this.fontFamily,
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
            SizedBox(
              height: fontSize * lineHeight,
              child: Text(
                '$i',
                style: TextStyle(
                  fontFamily: fontFamily,
                  fontSize: fontSize,
                  height: lineHeight,
                  color: Colors.white.withAlpha(100),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
