/*
 * TerminalField -- `$type:"terminal"`: the text screen of the wapp as a
 * terminal shows it, in a fixed-width font, with the same keys: a row of
 * digits, Enter and backspace under it, and letters from the keyboard.
 *
 * It draws a StationScreen (lib/wapp/station_screen.dart) and hands it the
 * keys; it decides nothing else.
 */
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xprs_core/src/services/terminal/term_screen.dart';

import '../../../services/i18n/core_i18n.dart';
import '../../station_screen.dart';

class TerminalField extends StatefulWidget {
  const TerminalField({super.key, required this.link});
  final StationScreen link;

  @override
  State<TerminalField> createState() => _TerminalFieldState();
}

class _TerminalFieldState extends State<TerminalField> {
  static const _bg = Color(0xFF101418), _fg = Color(0xFFD8DEE4);
  final _scroll = ScrollController();
  final _typed = TextEditingController();
  final _focus = FocusNode();
  int _seen = -1;

  /// Where the field begins on the screen, measured after a frame: it takes
  /// the room from there to the bottom (or to the keyboard).
  double? _top;

  @override
  void initState() {
    super.initState();
    widget.link.addListener(_changed);
  }

  @override
  void didUpdateWidget(TerminalField old) {
    super.didUpdateWidget(old);
    if (old.link != widget.link) {
      old.link.removeListener(_changed);
      widget.link.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.link.removeListener(_changed);
    _scroll.dispose();
    _typed.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _send(String keys) {
    widget.link.type(keys);
    if (!_focus.hasFocus && _wide) _focus.requestFocus();
  }

  bool _wide = false;

  /// Keys the text box does not hand over as text.
  KeyEventResult _key(FocusNode n, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final String? keys = k == LogicalKeyboardKey.backspace
        ? '\x7f'
        : k == LogicalKeyboardKey.arrowUp
            ? '\x1b[A'
            : k == LogicalKeyboardKey.arrowDown
                ? '\x1b[B'
                : k == LogicalKeyboardKey.arrowRight
                    ? '\x1b[C'
                    : k == LogicalKeyboardKey.arrowLeft
                        ? '\x1b[D'
                        : k == LogicalKeyboardKey.tab
                            ? '\t'
                            : k == LogicalKeyboardKey.escape
                                ? '\x1b'
                                : null;
    if (keys == null) return KeyEventResult.ignored;
    widget.link.type(keys);
    return KeyEventResult.handled;
  }

  TextStyle _style(double size) => TextStyle(
        fontFamily: 'monospace',
        fontFamilyFallback: const ['DejaVu Sans Mono', 'Liberation Mono', 'Courier New'],
        fontSize: size,
        height: 1.25,
        color: _fg,
        letterSpacing: 0,
        fontFeatures: const [FontFeature.disable('liga')],
      );

  Color _ink(int c, {required bool back}) =>
      c < 0 ? (back ? _bg : _fg) : Color(0xFF000000 | TermScreen.rgbOf(c));

  TextSpan _row(TermScreen s, int row, TextStyle base, bool cursor) {
    final runs = s.runsOf(row);
    final spans = <TextSpan>[];
    var col = 0;
    final at = cursor ? s.cursorCol : -1;
    void add(String text, TermRun? r) {
      // The cursor is one cell drawn the other way round.
      if (at >= col && at < col + text.length) {
        final i = at - col;
        if (i > 0) add(text.substring(0, i), r);
        spans.add(TextSpan(
            // An empty cell is drawn as a block: the background of a space
            // at the end of a line is not painted.
            text: text[i] == ' ' ? '\u2588' : text.substring(i, i + 1),
            style: text[i] == ' '
                ? const TextStyle(color: _fg)
                : const TextStyle(color: _bg, backgroundColor: _fg)));
        col++;
        if (i + 1 < text.length) add(text.substring(i + 1), r);
        return;
      }
      col += text.length;
      spans.add(r == null
          ? TextSpan(text: text)
          : TextSpan(
              text: text,
              style: TextStyle(
                color: _ink(r.fg, back: false).withValues(alpha: r.dim ? 0.6 : 1),
                backgroundColor: r.bg < 0 ? null : _ink(r.bg, back: true),
                fontWeight: r.bold ? FontWeight.bold : null,
              )));
    }

    for (final r in runs) {
      add(r.text, r.fg < 0 && r.bg < 0 && !r.bold && !r.dim ? null : r);
    }
    if (at >= col) add('${' ' * (at - col)} ', null);
    return TextSpan(style: base, children: spans.isEmpty ? const [TextSpan(text: ' ')] : spans);
  }

  Widget _button(String label, String keys, {IconData? icon, int flex = 1}) => Expanded(
        flex: flex,
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: Material(
            color: const Color(0xFF242B33),
            borderRadius: BorderRadius.circular(6),
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () => _send(keys),
              child: SizedBox(
                height: 44,
                child: Center(
                  child: icon != null
                      ? Icon(icon, size: 20, color: _fg, semanticLabel: label)
                      : Text(label,
                          style: const TextStyle(
                              color: _fg, fontSize: 17, fontWeight: FontWeight.w600)),
                ),
              ),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final link = widget.link;
    final s = link.screen;
    return LayoutBuilder(builder: (context, box) {
      _wide = box.maxWidth >= 700;
      // Eighty columns where they fit at a size that reads; else the size
      // that reads, and the station folds its text to what fits.
      final probe = TextPainter(
          text: TextSpan(text: 'M' * 10, style: _style(100)), textDirection: TextDirection.ltr)
        ..layout();
      final perSize = probe.width / 10 / 100;
      probe.dispose();
      final room = box.maxWidth - 16;
      final size = (room / 80 / perSize).clamp(13.0, 16.0);
      final base = _style(size);
      final cols = (room / (size * perSize)).floor().clamp(20, 200);
      final keysHeight = 44.0 * 2 + 12 + 8;
      final media = MediaQuery.of(context);
      final below = media.size.height - media.viewInsets.bottom - media.padding.bottom;
      final high = box.maxHeight.isFinite
          ? box.maxHeight
          : (_top == null ? media.size.height * 0.7 : below - _top! - 4).clamp(240.0, 4000.0);
      final rows = ((high - keysHeight - 16) / (size * 1.25)).floor().clamp(8, 100);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final me = context.findRenderObject();
        if (me is RenderBox && me.hasSize) {
          final top = me.localToGlobal(Offset.zero).dy;
          if (_top == null || (top - _top!).abs() > 1) {
            setState(() => _top = top);
            return;
          }
        }
        link.fit(cols, rows);
        if (_seen != s.revision && _scroll.hasClients) {
          _seen = s.revision;
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
      });
      final note = switch (link.state) {
        'open' => '',
        'connecting' || 'closed' => tr('wapp_host.terminal.connecting', {'station': link.station}),
        'ended' => tr('wapp_host.terminal.ended'),
        'refused' => link.why,
        _ => tr('wapp_host.terminal.offline', {'station': link.station}),
      };
      return Container(
        color: _bg,
        height: high,
        child: Column(children: [
          Expanded(
            child: GestureDetector(
              onTap: _focus.requestFocus,
              child: Stack(children: [
                Scrollbar(
                  controller: _scroll,
                  child: ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.all(8),
                    itemCount: s.length,
                    itemExtent: size * 1.25,
                    itemBuilder: (context, i) => Text.rich(
                      _row(s, i, base, link.state == 'open' && i == s.cursorRow),
                      softWrap: false,
                      overflow: TextOverflow.clip,
                      maxLines: 1,
                    ),
                  ),
                ),
                if (note.isNotEmpty)
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 0,
                    child: Material(
                      color: const Color(0xFF3A2F12),
                      child: InkWell(
                        onTap: link.state == 'connecting' ? null : () => link.type('\r'),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          child: Row(children: [
                            if (link.state == 'connecting' || link.state == 'closed')
                              const Padding(
                                padding: EdgeInsets.only(right: 10),
                                child: SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(strokeWidth: 2)),
                              ),
                            Expanded(
                                child: Text(note,
                                    style: const TextStyle(color: Color(0xFFF2E3B3), fontSize: 13))),
                            if (link.state != 'connecting' && link.state != 'closed')
                              Text(tr('wapp_host.terminal.again'),
                                  style: const TextStyle(
                                      color: Color(0xFFF2E3B3),
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600)),
                          ]),
                        ),
                      ),
                    ),
                  ),
              ]),
            ),
          ),
          Container(
            color: const Color(0xFF171C22),
            padding: const EdgeInsets.fromLTRB(6, 4, 6, 6),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                for (final d in const ['1', '2', '3', '4', '5', '6', '7', '8', '9', '0'])
                  _button(d, d),
              ]),
              Row(children: [
                Expanded(
                  flex: 6,
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: SizedBox(
                      height: 44,
                      child: Focus(
                        onKeyEvent: _key,
                        child: TextField(
                          controller: _typed,
                          focusNode: _focus,
                          autofocus: _wide,
                          autocorrect: false,
                          enableSuggestions: false,
                          keyboardType: TextInputType.visiblePassword,
                          textInputAction: TextInputAction.send,
                          style: const TextStyle(color: _fg, fontSize: 15),
                          cursorColor: _fg,
                          decoration: InputDecoration(
                            isDense: true,
                            filled: true,
                            fillColor: const Color(0xFF242B33),
                            hintText: tr('wapp_host.terminal.type'),
                            hintStyle: const TextStyle(color: Color(0xFF7D8894), fontSize: 14),
                            prefixIcon:
                                const Icon(Icons.keyboard, size: 18, color: Color(0xFF7D8894)),
                            border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(6),
                                borderSide: BorderSide.none),
                            contentPadding:
                                const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                          ),
                          // Every key goes as it is typed, as on a terminal:
                          // the station shows it, so the box stays empty.
                          onChanged: (v) {
                            if (v.isEmpty) return;
                            _typed.clear();
                            widget.link.type(v);
                          },
                          onSubmitted: (_) {
                            widget.link.type('\r');
                            _focus.requestFocus();
                          },
                        ),
                      ),
                    ),
                  ),
                ),
                _button(tr('wapp_host.terminal.backspace'), '\x7f',
                    icon: Icons.backspace_outlined, flex: 2),
                _button(tr('wapp_host.terminal.enter'), '\r',
                    icon: Icons.keyboard_return, flex: 2),
              ]),
            ]),
          ),
        ]),
      );
    });
  }
}
