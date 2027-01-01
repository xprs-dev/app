/*
 * `$type:"scene"` — a whole page a person steps through by tapping: a game,
 * a tutorial, a quiz, a setup guide.
 *
 * The other fields show facts or take input; none of them can be PLAYED. A
 * wapp that had scenes and choices could only print lines into a log and ask
 * for a number to be typed, which is a terminal drawn inside an app. Here the
 * wapp says what stands on the page and what can be done, block by block, and
 * the host draws it at a size a thumb can use. It fills the screen: the page
 * scrolls, and the choices that matter stay at the bottom (`dock`).
 *
 * The wapp sets the field (`ui.field.set`) to
 *
 *   {"key": "table-3",        a new key is a new page: it starts at the top
 *    "color": "#0E7490",      the accent of this page
 *    "blocks": [ ... ], "dock": [ ... ], "bar": [ ... ]}
 *
 * `bar` is a row of small buttons under everything, for what is always within
 * reach (the character, the way back). On a wide window the pictures and the
 * words stand on the left and everything that can be tapped on the right.
 *
 * A tap sends `<field>_tap` with `<field>_id` (the `id` of what was tapped)
 * and, from a number picker, `<field>_n`. Blocks, by `k`:
 *
 *   tiles    items [{id, pic, title, sub, note, color, big}]  cards to open; a big
 *                                                        one has its picture on top
 *   head     title                                       a heading
 *   chips    items [{label, value}]                      a few short facts
 *   meters   items [{label, value, max, color}]          health bars
 *   pic      pic, height, color, wide                    an SVG of the wapp, from
 *                                                        side to side when wide (see
 *            [_tinted] for the colour)
 *   draw     text                                        a drawing in letters
 *   text     text, tone (good | bad | quiet | big | title)  words
 *   cards    items [{rank, suit} | {back:true}]          playing cards
 *   range    min, max, lo, hi                            what is left of a range
 *   dots     n, of, label                                tries left
 *   race     ms, pic, items [{title, color, end, place, me, sub}]
 *   rows     items [{title, sub, trail, me, color}]      a list to read
 *            close: true                                 the rows in one table
 *   year     day, marks, months, days, less, more        how much on each day up to
 *                                                        `day` (from 1970), `0` to `z`
 *   choices  items [{id, label, sub, trail, icon, color, plain, key}], cols; `key`
 *                                                        does the same on a keyboard
 *                                                        (it is not shown)
 *   number   id, min, max, value, button, quick [{label, n}]
 *   input    id, hint, button, max                       a line to write; the tap
 *                                                        hands over its words
 *
 * `"after": ms` on a block holds it back until then (what a race decides is
 * not told before it is run). The host knows nothing of what a page is about.
 */
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

class SceneField extends StatefulWidget {
  const SceneField({
    super.key,
    required this.value,
    required this.onTap,
    required this.iconFor,
    this.loadAsset,
    this.onWords,
    this.waiting = false,
  });

  final Map<String, dynamic> value;

  /// The `id` of what was tapped, and the number for a number picker.
  final void Function(String id, int? n) onTap;
  final IconData Function(String name) iconFor;

  /// The words of an `input`, by its `id`.
  final void Function(String id, String words)? onWords;

  /// The next page is on its way: what is tapped now would be for that one.
  final bool waiting;

  /// A file of the wapp by its path (an SVG), read once and kept.
  final Future<String?> Function(String path)? loadAsset;

  @override
  State<SceneField> createState() => _SceneFieldState();
}

class _SceneFieldState extends State<SceneField>
    with SingleTickerProviderStateMixin {
  final _scroll = ScrollController();
  final Map<String, String?> _pics = {};
  final List<Timer> _due = [];
  late final AnimationController _run = AnimationController(vsync: this);
  String _key = '';
  int _shownMs = 0;
  final _keys = FocusNode(debugLabel: 'scene');
  String _digits = '';
  Timer? _digitsDue;

  void _tap(String id, [int? n]) {
    _digits = '';
    _digitsDue?.cancel();
    if (!widget.waiting) widget.onTap(id, n);
  }

  /// A key of a keyboard taps the button it stands on. Where there are more
  /// than nine, a digit that may begin a longer number waits for the next.
  KeyEventResult _keyed(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent || !node.hasPrimaryFocus) return KeyEventResult.ignored;
    final k = HardwareKeyboard.instance;
    if (k.isControlPressed || k.isAltPressed || k.isMetaPressed) return KeyEventResult.ignored;
    final by = <String, String>{
      for (final part in ['bar', 'dock', 'blocks'])
        for (final b in _list(widget.value[part]))
          if (b['k'] == 'choices' && _shownMs >= _int(b['after']))
            for (final c in _list(b['items']))
              if ('${c['key'] ?? ''}'.isNotEmpty) '${c['key']}': '${c['id'] ?? ''}',
    };
    if (e.logicalKey == LogicalKeyboardKey.escape) {
      final back = '${widget.value['back'] ?? ''}';
      if (back.isEmpty) return KeyEventResult.ignored;
      _tap(back);
      return KeyEventResult.handled;
    }
    final c = (e.character ?? '').toLowerCase();
    if (c.length != 1) return KeyEventResult.ignored;
    final word = _digits + c;
    final id = by[word] ?? by[c];
    if (id == null) return KeyEventResult.ignored;
    final at = by.containsKey(word) ? word : c;
    _digitsDue?.cancel();
    if (at != '0' && by.keys.any((x) => x.length > at.length && x.startsWith(at))) {
      _digits = at;
      _digitsDue = Timer(const Duration(milliseconds: 700), () {
        if (mounted) _tap(id);
      });
    } else {
      _tap(id);
    }
    return KeyEventResult.handled;
  }

  List<Map<String, dynamic>> _list(Object? v) => v is List
      ? [
          for (final e in v)
            if (e is Map) e.map((k, x) => MapEntry('$k', x))
        ]
      : const [];

  @override
  void initState() {
    super.initState();
    _begin();
  }

  @override
  void didUpdateWidget(SceneField old) {
    super.didUpdateWidget(old);
    if ('${widget.value['key'] ?? ''}' != _key) {
      _begin();
      if (_scroll.hasClients) _scroll.jumpTo(0);
    }
  }

  /// A new page: what is held back is held back again, a race starts.
  void _begin() {
    _key = '${widget.value['key'] ?? ''}';
    _digits = '';
    _digitsDue?.cancel();
    for (final t in _due) {
      t.cancel();
    }
    _due.clear();
    _shownMs = 0;
    _run.stop();
    _run.value = 0;
    final all = [
      ..._list(widget.value['blocks']),
      ..._list(widget.value['dock']),
    ];
    for (final ms in {for (final b in all) _int(b['after'])}) {
      if (ms <= 0) continue;
      _due.add(Timer(Duration(milliseconds: ms), () {
        if (mounted) setState(() => _shownMs = math.max(_shownMs, ms));
      }));
    }
    for (final b in all) {
      if (b['k'] != 'race') continue;
      _run.duration = Duration(milliseconds: math.max(1, _int(b['ms'], 1)));
      // A page opened in the middle of a race joins it where it is.
      final from = _int(b['from']) / math.max(1, _int(b['ms'], 1));
      _run.forward(from: from.clamp(0.0, 1.0));
    }
  }

  @override
  void dispose() {
    for (final t in _due) {
      t.cancel();
    }
    _digitsDue?.cancel();
    _keys.dispose();
    _run.dispose();
    _scroll.dispose();
    super.dispose();
  }

  static int _int(Object? v, [int d = 0]) =>
      v is num ? v.toInt() : int.tryParse('$v') ?? d;

  static Color? _color(Object? v) {
    final s = '$v';
    if (!s.startsWith('#') || s.length != 7) return null;
    final n = int.tryParse(s.substring(1), radix: 16);
    return n == null ? null : Color(0xFF000000 | n);
  }

  Color get _accent =>
      _color(widget.value['color']) ?? Theme.of(context).colorScheme.primary;

  static Color _on(Color c) =>
      ThemeData.estimateBrightnessForColor(c) == Brightness.dark
          ? Colors.white
          : Colors.black;

  /// An accent as words on the page's own ground: a dark colour is lifted on
  /// a dark page, a light one lowered on a light page.
  Color _ink(Color c) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final h = HSLColor.fromColor(c);
    return h
        .withLightness(dark
            ? h.lightness.clamp(0.66, 0.9)
            : h.lightness.clamp(0.2, 0.42))
        .toColor();
  }

  @override
  Widget build(BuildContext context) {
    final blocks = _list(widget.value['blocks']);
    final dock = _list(widget.value['dock']);
    final bar = [
      for (final b in _list(widget.value['bar'])) ..._list(b['items']),
    ];
    final cs = Theme.of(context).colorScheme;
    Widget column(List<Map<String, dynamic>> items, {double wide = 560}) => Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: wide),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final b in items) _held(b),
              ],
            ),
          ),
        );
    final whole = LayoutBuilder(builder: (context, box) {
      _wide = box.maxWidth >= 840;
      // With many places to go, what can be tapped needs the room more.
      _many = [...blocks, ...dock].fold(0, (n, b) => n + (b['k'] == 'choices' ? _list(b['items']).length : 0)) > 6;
      bool acts(Map<String, dynamic> b) => const {'choices', 'number', 'input'}.contains(b['k']);
      final done = [...blocks.where(acts), ...dock];
      if (_wide && done.isNotEmpty) {
        // Two sides of one page: what is seen, and what can be done.
        Widget side(List<Map<String, dynamic>> items, {ScrollController? c}) =>
            SingleChildScrollView(
              controller: c,
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
              child: column(items),
            );
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1240),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: side([for (final b in blocks) if (!acts(b)) b], c: _scroll)),
              Expanded(child: side(done)),
            ]),
          ),
        );
      }
      if (_wide) {
        return SingleChildScrollView(
          controller: _scroll,
          padding: const EdgeInsets.all(20),
          child: column(blocks, wide: 1000),
        );
      }
      final page = SingleChildScrollView(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: column(blocks),
      );
      if (dock.isEmpty) return page;
      return Column(children: [
        Expanded(child: page),
        // The choices keep to the bottom, where the thumb is; on a very low
        // window they scroll instead of pushing the page away.
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: box.maxHeight * 0.62),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: cs.surfaceContainerLow,
              border: Border(top: BorderSide(color: cs.outlineVariant.withAlpha(90))),
            ),
            child: SafeArea(
              top: false,
              bottom: bar.isEmpty,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                child: column(dock),
              ),
            ),
          ),
        ),
      ]);
    });
    return Focus(
      focusNode: _keys,
      autofocus: true,
      onKeyEvent: _keyed,
      child: Column(children: [
        // Only on a slow way: a page that comes at once shows nothing of it.
        SizedBox(
          height: 2,
          child: AnimatedOpacity(
            opacity: widget.waiting ? 1 : 0,
            duration: const Duration(milliseconds: 500),
            child: widget.waiting
                ? LinearProgressIndicator(minHeight: 2, color: _ink(_accent), backgroundColor: Colors.transparent)
                : null,
          ),
        ),
        Expanded(child: whole),
        if (bar.isNotEmpty) _bar(bar),
      ]),
    );
  }

  bool _wide = false, _many = false;

  Widget _bar(List<Map<String, dynamic>> items) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        border: Border(top: BorderSide(color: cs.outlineVariant.withAlpha(90))),
      ),
      child: SafeArea(
        top: false,
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Row(children: [
              for (final b in items)
                Expanded(
                  child: Semantics(
                    button: true,
                    child: InkWell(
                      canRequestFocus: false,
                      onTap: () => _tap('${b['id'] ?? ''}'),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Icon(widget.iconFor('${b['icon'] ?? ''}'), size: 24, color: cs.onSurface),
                          const SizedBox(height: 4),
                          Text('${b['label'] ?? ''}',
                              maxLines: 1, overflow: TextOverflow.ellipsis, style: tt.labelMedium),
                        ]),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _held(Map<String, dynamic> b) {
    final after = _int(b['after']);
    final w = Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: _block(b),
    );
    if (after <= 0) return w;
    final on = _shownMs >= after;
    // It keeps its room, so nothing jumps when it comes.
    return IgnorePointer(
      ignoring: !on,
      child: ExcludeSemantics(
        excluding: !on,
        child: AnimatedOpacity(
          opacity: on ? 1 : 0,
          duration: const Duration(milliseconds: 250),
          child: w,
        ),
      ),
    );
  }

  Widget _block(Map<String, dynamic> b) => switch ('${b['k']}') {
        'tiles' => _tiles(_list(b['items'])),
        'head' => _head('${b['title'] ?? ''}'),
        'chips' => _chips(_list(b['items'])),
        'meters' => _meters(_list(b['items'])),
        'pic' when b['wide'] == true => ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: AspectRatio(
              aspectRatio: _many && !_wide ? 2.7 : 1.6,
              child: ColoredBox(
                color: Theme.of(context).colorScheme.surfaceContainer,
                child: _pic('${b['pic'] ?? ''}', fit: BoxFit.cover),
              ),
            ),
          ),
        // A photograph fills its frame: the same picture, out of focus, behind it.
        'pic' when b['color'] == null && b['height'] != null => ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: SizedBox(
              height: _int(b['height'], 160) * (_wide ? 1.9 : _many ? 0.68 : 1.15),
              child: Stack(fit: StackFit.expand, children: [
                ColoredBox(color: Theme.of(context).colorScheme.surfaceContainer),
                // Only its colours: a second nose and tail beside it look wrong.
                RepaintBoundary(
                  child: ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(sigmaX: 28, sigmaY: 28, tileMode: TileMode.clamp),
                    child: _pic('${b['pic'] ?? ''}', fit: BoxFit.cover),
                  ),
                ),
                _pic('${b['pic'] ?? ''}'),
              ]),
            ),
          ),
        'pic' => _panel(SizedBox(
            height: _int(b['height'], 160).toDouble(),
            child: _tinted('${b['pic'] ?? ''}', _color(b['color']) ?? _accent),
          )),
        'year' => _year(b),
        'input' => _LineInput(
            key: ValueKey('$_key/${b['id']}'),
            spec: b,
            accent: _accent,
            on: _on(_accent),
            onDone: (w) {
              if (!widget.waiting) widget.onWords?.call('${b['id'] ?? ''}', w);
            },
          ),
        'draw' => _draw('${b['text'] ?? ''}'),
        'text' => _text('${b['text'] ?? ''}', '${b['tone'] ?? ''}'),
        'cards' => _cards(_list(b['items'])),
        'range' => _range(b),
        'dots' => _dots(b),
        'race' => _race(b),
        'rows' => b['close'] == true ? _table(_list(b['items'])) : _rows(_list(b['items'])),
        'choices' => _choices(_list(b['items']), _int(b['cols'], 1)),
        'number' => _NumberPick(
            key: ValueKey('$_key/${b['id']}'),
            spec: b,
            quick: _list(b['quick']),
            accent: _accent,
            on: _on(_accent),
            onDone: (n) => _tap('${b['id'] ?? ''}', n),
          ),
        _ => const SizedBox.shrink(),
      };

  // ── words ────────────────────────────────────────────────────────────

  Widget _head(String t) => Padding(
        padding: const EdgeInsets.only(top: 8, left: 2),
        child: Text(t, style: Theme.of(context).textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700)),
      );

  Widget _text(String t, String tone) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    if (tone == 'title') {
      return Text(t,
          textAlign: _wide ? TextAlign.start : TextAlign.center,
          style: tt.titleMedium?.copyWith(
              color: _ink(_accent), letterSpacing: 1.2, fontWeight: FontWeight.w800));
    }
    if (tone == 'big') {
      return Text(t,
          textAlign: TextAlign.center,
          style: tt.headlineSmall?.copyWith(fontWeight: FontWeight.w700));
    }
    if (tone == 'good' || tone == 'bad') {
      final c = tone == 'good' ? const Color(0xFF16A34A) : const Color(0xFFDC2626);
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: c.withAlpha(38),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(children: [
          Icon(tone == 'good' ? Icons.check_circle_rounded : Icons.cancel_rounded,
              color: _ink(c), size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Text(t, style: tt.titleSmall?.copyWith(height: 1.35)),
          ),
        ]),
      );
    }
    return Text(t,
        style: tone == 'quiet'
            ? tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant, height: 1.45)
            : tt.bodyLarge?.copyWith(height: 1.5));
  }

  Widget _chips(List<Map<String, dynamic>> items) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Row(children: [
      for (var i = 0; i < items.length; i++) ...[
        if (i > 0) const SizedBox(width: 8),
        Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 6),
            decoration: BoxDecoration(
              color: cs.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(children: [
              Text('${items[i]['value'] ?? ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tt.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 1),
              Text('${items[i]['label'] ?? ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant)),
            ]),
          ),
        ),
      ],
    ]);
  }

  Widget _meters(List<Map<String, dynamic>> items) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Column(children: [
      for (final m in items)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Column(children: [
            Row(children: [
              Expanded(
                child: Text('${m['label'] ?? ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: tt.labelLarge),
              ),
              Text('${_int(m['value'])} / ${_int(m['max'])}',
                  style: tt.labelLarge?.copyWith(color: cs.onSurfaceVariant)),
            ]),
            const SizedBox(height: 5),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: TweenAnimationBuilder<double>(
                tween: Tween(
                    end: (_int(m['value']) / math.max(1, _int(m['max'], 1)))
                        .clamp(0.0, 1.0)),
                duration: const Duration(milliseconds: 450),
                curve: Curves.easeOut,
                builder: (_, v, _) => LinearProgressIndicator(
                  value: v,
                  minHeight: 11,
                  color: _color(m['color']) ?? _accent,
                  backgroundColor: cs.surfaceContainerHighest,
                ),
              ),
            ),
          ]),
        ),
    ]);
  }

  // ── pictures ─────────────────────────────────────────────────────────

  /// A panel in the page's accent, for what is looked at.
  Widget _panel(Widget child, {EdgeInsets pad = const EdgeInsets.all(14)}) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: pad,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.alphaBlend(_accent.withAlpha(88), cs.surfaceContainerLow),
            Color.alphaBlend(_accent.withAlpha(26), cs.surfaceContainerLow),
          ],
        ),
        borderRadius: BorderRadius.circular(16),
      ),
      child: child,
    );
  }

  Widget _pic(String path, {BoxFit fit = BoxFit.contain}) {
    if (path.isEmpty) return const SizedBox.shrink();
    if (!_pics.containsKey(path)) {
      _pics[path] = null;
      widget.loadAsset?.call(path).then((s) {
        if (mounted && s != null) setState(() => _pics[path] = s);
      });
    }
    final s = _pics[path];
    return s == null
        ? const SizedBox.shrink()
        : SvgPicture.string(s, fit: fit, excludeFromSemantics: true);
  }

  Widget _draw(String t) => _panel(
        SizedBox(
          height: 150,
          child: FittedBox(
            child: Text(t,
                softWrap: false,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 14,
                  height: 1.15,
                  letterSpacing: 0,
                  fontWeight: FontWeight.w600,
                  color: _ink(_accent),
                )),
          ),
        ),
      );

  Widget _tiles(List<Map<String, dynamic>> items) {
    if (!_wide) {
      return Column(children: [
        for (final g in items)
          Padding(padding: const EdgeInsets.only(bottom: 12), child: _tile(g, g['big'] == true)),
      ]);
    }
    // Side by side on a wide window, each with its picture on top.
    return Column(children: [
      for (var i = 0; i < items.length; i += 2)
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: _tile(items[i], true)),
            const SizedBox(width: 16),
            Expanded(child: i + 1 < items.length ? _tile(items[i + 1], true) : const SizedBox()),
          ]),
        ),
    ]);
  }

  Widget _tile(Map<String, dynamic> g, bool big) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    // The picture fills its place and has no say in how large that is.
    final pic = ColoredBox(
      color: _color(g['color']) ?? _accent,
      child: Stack(fit: StackFit.expand, children: [
        _pic('${g['pic'] ?? ''}', fit: BoxFit.cover),
      ]),
    );
    return Material(
            color: cs.surfaceContainer,
            borderRadius: BorderRadius.circular(18),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              canRequestFocus: false,
              onTap: () => _tap('${g['id'] ?? ''}'),
              child: Flex(
                direction: big ? Axis.vertical : Axis.horizontal,
                mainAxisSize: big ? MainAxisSize.min : MainAxisSize.max,
                crossAxisAlignment: big ? CrossAxisAlignment.stretch : CrossAxisAlignment.center,
                children: [
                  SizedBox(width: big ? null : 112, height: big ? (_wide ? 210 : 190) : 112, child: pic),
                  Flexible(
                    fit: big ? FlexFit.loose : FlexFit.tight,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text('${g['title'] ?? ''}',
                              style: tt.titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w700)),
                          const SizedBox(height: 3),
                          Text('${g['sub'] ?? ''}',
                              style: tt.bodySmall?.copyWith(
                                  color: cs.onSurfaceVariant, height: 1.35)),
                          if ('${g['note'] ?? ''}'.isNotEmpty) ...[
                            const SizedBox(height: 7),
                            Text('${g['note']}',
                                style: tt.labelMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                    color: _ink(_color(g['color']) ?? _accent))),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _cards(List<Map<String, dynamic>> items) => _panel(
        SizedBox(
          height: 190,
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            for (var i = 0; i < items.length; i++) ...[
              if (i > 0) const SizedBox(width: 18),
              Flexible(
                child: AspectRatio(
                  aspectRatio: 0.7,
                  // The newest card is turned over in front of the player.
                  child: i == items.length - 1 && items[i]['back'] != true
                      ? TweenAnimationBuilder<double>(
                          key: ValueKey(_key),
                          tween: Tween(begin: 0, end: 1),
                          duration: const Duration(milliseconds: 420),
                          builder: (_, v, _) => Transform(
                            alignment: Alignment.center,
                            transform: Matrix4.identity()
                              ..setEntry(3, 2, 0.0012)
                              ..rotateY((1 - v) * math.pi),
                            child: v < 0.5
                                ? const _PlayingCard()
                                : _PlayingCard(
                                    rank: '${items[i]['rank']}',
                                    suit: '${items[i]['suit']}'),
                          ),
                        )
                      : items[i]['back'] == true
                          ? const _PlayingCard()
                          : _PlayingCard(
                              rank: '${items[i]['rank']}',
                              suit: '${items[i]['suit']}'),
                ),
              ),
            ],
          ]),
        ),
        pad: const EdgeInsets.symmetric(vertical: 18, horizontal: 14),
      );

  Widget _range(Map<String, dynamic> b) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final min = _int(b['min']), max = _int(b['max'], 1);
    final lo = _int(b['lo'], min), hi = _int(b['hi'], max);
    final span = math.max(1, max - min + 1);
    return _panel(Column(children: [
      Text(lo == hi ? '$lo' : '$lo – $hi',
          style: tt.displaySmall?.copyWith(fontWeight: FontWeight.w800)),
      const SizedBox(height: 14),
      LayoutBuilder(builder: (_, box) {
        final w = box.maxWidth;
        return ClipRRect(
          borderRadius: BorderRadius.circular(9),
          child: Container(
            height: 18,
            color: cs.surfaceContainerHighest,
            child: Stack(children: [
              AnimatedPositioned(
                duration: const Duration(milliseconds: 450),
                curve: Curves.easeOut,
                left: w * (lo - min) / span,
                width: math.max(8, w * (hi - lo + 1) / span),
                top: 0,
                bottom: 0,
                child: ColoredBox(color: _ink(_accent)),
              ),
            ]),
          ),
        );
      }),
      const SizedBox(height: 6),
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Text('$min', style: tt.labelMedium?.copyWith(color: cs.onSurfaceVariant)),
        Text('$max', style: tt.labelMedium?.copyWith(color: cs.onSurfaceVariant)),
      ]),
    ]));
  }

  Widget _dots(Map<String, dynamic> b) {
    final cs = Theme.of(context).colorScheme;
    final n = _int(b['n']);
    return Wrap(alignment: WrapAlignment.center, crossAxisAlignment: WrapCrossAlignment.center, runSpacing: 6, children: [
      Text('${b['label'] ?? ''}',
          style: Theme.of(context)
              .textTheme
              .labelLarge
              ?.copyWith(color: cs.onSurfaceVariant)),
      const SizedBox(width: 10),
      for (var i = 0; i < _int(b['of']); i++)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Icon(i < n ? Icons.circle : Icons.circle_outlined,
              size: 15, color: i < n ? _ink(_accent) : cs.outline),
        ),
    ]);
  }

  // ── a race ───────────────────────────────────────────────────────────

  /// Every runner ends at its own time (`end`, a part of the whole), and none
  /// runs evenly, so that the lead changes; the same on every phone.
  static double _at(double t, double end, int seed) {
    final x = (t / end).clamp(0.0, 1.0);
    if (x >= 1) return 1;
    final wob = math.sin(x * math.pi * 3 + seed * 1.9) * 0.055 +
        math.sin(x * math.pi * 7 + seed * 0.7) * 0.02;
    return (x + wob * math.sin(x * math.pi)).clamp(0.0, 0.985);
  }

  Widget _race(Map<String, dynamic> b) {
    final items = _list(b['items']);
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final pic = '${b['pic'] ?? ''}';
    return _panel(
      AnimatedBuilder(
        animation: _run,
        builder: (_, _) => Column(children: [
          for (var i = 0; i < items.length; i++)
            Builder(builder: (_) {
              final r = items[i];
              final c = _color(r['color']) ?? _accent;
              final end = (_int(r['end'], 100) / 100).clamp(0.1, 1.0);
              final p = _at(_run.value, end, i + 1);
              final me = r['me'] == true;
              return Container(
                margin: const EdgeInsets.symmetric(vertical: 3),
                padding: const EdgeInsets.fromLTRB(10, 5, 10, 5),
                decoration: BoxDecoration(
                  color: me ? c.withAlpha(70) : cs.surface.withAlpha(110),
                  borderRadius: BorderRadius.circular(12),
                  border: me ? Border.all(color: _ink(c), width: 1.6) : null,
                ),
                child: Column(children: [
                  Row(children: [
                    Expanded(
                      child: Text('${r['title'] ?? ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tt.labelLarge?.copyWith(
                              fontWeight:
                                  me ? FontWeight.w800 : FontWeight.w600)),
                    ),
                    AnimatedOpacity(
                      opacity: p >= 1 ? 1 : 0,
                      duration: const Duration(milliseconds: 180),
                      child: Text('${r['place'] ?? ''}',
                          style: tt.titleSmall?.copyWith(
                              color: _ink(c), fontWeight: FontWeight.w800)),
                    ),
                  ]),
                  SizedBox(
                    height: 30,
                    child: LayoutBuilder(builder: (_, box) {
                      const w = 52.0;
                      final x = (box.maxWidth - w - 6) * p;
                      return Stack(clipBehavior: Clip.none, children: [
                        Positioned(
                          left: 0, right: 0, bottom: 3, height: 2,
                          child: ColoredBox(color: cs.outlineVariant),
                        ),
                        Positioned(
                          right: 0, top: 2, bottom: 3, width: 3,
                          child: ColoredBox(color: cs.onSurfaceVariant),
                        ),
                        Positioned(
                          left: x,
                          // It runs: a small hop, none once it is home.
                          bottom: 3 +
                              (p >= 1 || _run.value == 0
                                  ? 0
                                  : 2.5 *
                                      math
                                          .sin(_run.value * 60 + i * 2)
                                          .abs()),
                          width: w,
                          height: 27,
                          child: _tinted(pic, c),
                        ),
                      ]);
                    }),
                  ),
                ]),
              );
            }),
        ]),
      ),
      pad: const EdgeInsets.all(8),
    );
  }

  /// The runner in its own colour: `#RUNNER` in the drawing is replaced.
  Widget _tinted(String path, Color c) {
    if (path.isEmpty) return DecoratedBox(decoration: BoxDecoration(color: c, shape: BoxShape.circle));
    _pic(path);
    final s = _pics[path];
    if (s == null) return const SizedBox.shrink();
    final hex = (_ink(c).toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0');
    return SvgPicture.string(s.replaceAll('#RUNNER', '#$hex'),
        excludeFromSemantics: true);
  }

  // ── lists and choices ────────────────────────────────────────────────

  Widget _rows(List<Map<String, dynamic>> items) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Column(children: [
      for (final r in items)
        Container(
          margin: const EdgeInsets.only(bottom: 6),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: r['me'] == true
                ? Color.alphaBlend(_accent.withAlpha(70), cs.surfaceContainer)
                : cs.surfaceContainer,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${r['title'] ?? ''}',
                    style: tt.bodyLarge?.copyWith(fontWeight: FontWeight.w600)),
                if ('${r['sub'] ?? ''}'.isNotEmpty)
                  Text('${r['sub']}',
                      style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
              ]),
            ),
            if ('${r['trail'] ?? ''}'.isNotEmpty)
              Text('${r['trail']}',
                  style: tt.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          ]),
        ),
    ]);
  }

  /// The same as a table: a name and what it is worth on each line.
  Widget _table(List<Map<String, dynamic>> items) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
          color: cs.surfaceContainer, borderRadius: BorderRadius.circular(14)),
      child: Column(children: [
        for (final (i, r) in items.indexed)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: i == 0
                ? null
                : BoxDecoration(
                    border: Border(top: BorderSide(color: cs.outlineVariant.withAlpha(70)))),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: Text('${r['title'] ?? ''}', style: tt.bodyMedium)),
              if ('${r['trail'] ?? ''}'.isNotEmpty) ...[
                const SizedBox(width: 12),
                Flexible(
                  child: Text('${r['trail']}',
                      textAlign: TextAlign.end,
                      style: tt.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
                ),
              ],
            ]),
          ),
      ]),
    );
  }

  /// A year of days, a column for each week, Monday on top, the newest on the
  /// right; on a narrow screen the last weeks that fit.
  Widget _year(Map<String, dynamic> b) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final small = tt.labelSmall?.copyWith(color: cs.onSurfaceVariant);
    final day = _int(b['day']), marks = '${b['marks'] ?? ''}';
    final days = '${b['days'] ?? ''}'.split('|'), months = '${b['months'] ?? ''}'.split('|');
    const green = Color(0xFF22C55E);
    Color shade(int v) => v <= 0
        ? cs.surfaceContainerHighest
        : Color.lerp(cs.surfaceContainerHighest, green, v < 2 ? 0.35 : v < 7 ? 0.55 : v < 15 ? 0.78 : 1)!;
    int of(int d) {
      final i = marks.length - 1 - (day - d);
      return i < 0 || i >= marks.length ? 0 : int.tryParse(marks[i], radix: 36) ?? 0;
    }

    Widget cell(Color? c, double s) => Container(
        width: s, height: s, margin: const EdgeInsets.all(1.5),
        decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3)));
    return _panel(LayoutBuilder(builder: (_, box) {
      const s = 12.0, step = s + 3, left = 34.0;
      final weeks = ((box.maxWidth - left) / step).floor().clamp(4, 53);
      final monday = day - (day + 3) % 7, from = monday - 7 * (weeks - 1);
      final names = <Widget>[];
      var was = -1;
      for (var w = 0; w < weeks; w++) {
        final m = DateTime.fromMillisecondsSinceEpoch((from + 7 * w + 6) * 86400000, isUtc: true).month - 1;
        if (m != was && (w > 0 || weeks < 5) && w < weeks - 1 && m < months.length) {
          names.add(Positioned(left: left + w * step, child: Text(months[m], style: small)));
        }
        was = m;
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(height: 18, width: box.maxWidth, child: Stack(children: names)),
        for (var d = 0; d < 7; d++)
          Row(children: [
            SizedBox(width: left, height: step,
                child: d.isEven && d < days.length ? Text(days[d], style: small) : null),
            for (var w = 0; w < weeks; w++)
              cell(from + 7 * w + d > day ? null : shade(of(from + 7 * w + d)), s),
          ]),
        const SizedBox(height: 8),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          Text('${b['less'] ?? ''}', style: small),
          const SizedBox(width: 4),
          for (final v in const [0, 1, 4, 10, 20]) cell(shade(v), s),
          const SizedBox(width: 4),
          Text('${b['more'] ?? ''}', style: small),
        ]),
      ]);
    }));
  }

  Widget _choices(List<Map<String, dynamic>> items, int cols) {
    final rows = <Widget>[];
    for (var i = 0; i < items.length; i += cols) {
      final left = items.length - i;
      rows.add(Padding(
        padding: EdgeInsets.only(top: i == 0 ? 0 : 10),
        child: IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (var c = 0; c < cols && c < left; c++) ...[
              if (c > 0) const SizedBox(width: 10),
              Expanded(
                  child: _choice(items[i + c],
                      (cols > 1 && !_many) || items.length == 1, small: cols > 1 && _many)),
            ],
          ]),
        ),
      ));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
  }

  /// [narrow]: its words in the middle, for a button alone or one of a pair.
  Widget _choice(Map<String, dynamic> c, bool narrow, {bool small = false}) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final plain = c['plain'] == true;
    final own = _color(c['color']);
    final bg = plain ? cs.surfaceContainerHigh : _accent;
    final fg = plain ? cs.onSurface : _on(_accent);
    final icon = '${c['icon'] ?? ''}';
    final sub = '${c['sub'] ?? ''}', trail = '${c['trail'] ?? ''}';
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        canRequestFocus: false,
        onTap: () => _tap('${c['id'] ?? ''}'),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 54),
          child: Row(children: [
            if (own != null) Container(width: 7, color: own),
            Expanded(
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: small ? 12 : 16, vertical: small ? 8 : 10),
                child: Row(
                  mainAxisAlignment:
                      narrow ? MainAxisAlignment.center : MainAxisAlignment.start,
                  children: [
                    if (icon.isNotEmpty) ...[
                      Icon(widget.iconFor(icon), color: fg, size: 24),
                      const SizedBox(width: 10),
                    ],
                    Flexible(
                      fit: narrow ? FlexFit.loose : FlexFit.tight,
                      child: Column(
                        crossAxisAlignment: narrow
                            ? CrossAxisAlignment.center
                            : CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text('${c['label'] ?? ''}',
                              textAlign: narrow ? TextAlign.center : TextAlign.start,
                              style: tt.titleSmall?.copyWith(
                                  color: fg,
                                  fontSize: small ? 14.5 : 16,
                                  height: small ? 1.15 : null,
                                  fontWeight: FontWeight.w600)),
                          if (sub.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(sub,
                                  maxLines: small ? 2 : null,
                                  overflow: small ? TextOverflow.ellipsis : null,
                                  textAlign:
                                      narrow ? TextAlign.center : TextAlign.start,
                                  style: tt.bodySmall
                                      ?.copyWith(color: fg.withAlpha(200))),
                            ),
                        ],
                      ),
                    ),
                    if (trail.isNotEmpty) ...[
                      const SizedBox(width: 10),
                      Text(trail,
                          style: tt.titleSmall?.copyWith(
                              color: plain ? _ink(own ?? _accent) : fg,
                              fontWeight: FontWeight.w800)),
                    ],
                  ],
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// A number chosen without a keyboard: the number large, a slider for the
/// distance, two buttons for the last step, and the usual ones as chips.
class _NumberPick extends StatefulWidget {
  const _NumberPick({
    super.key,
    required this.spec,
    required this.quick,
    required this.accent,
    required this.on,
    required this.onDone,
  });

  final Map<String, dynamic> spec;
  final List<Map<String, dynamic>> quick;
  final Color accent, on;
  final void Function(int n) onDone;

  @override
  State<_NumberPick> createState() => _NumberPickState();
}

class _NumberPickState extends State<_NumberPick> {
  late int _n = _SceneFieldState._int(widget.spec['value'], _min);

  int get _min => _SceneFieldState._int(widget.spec['min']);
  int get _max => math.max(_min, _SceneFieldState._int(widget.spec['max']));

  void _set(num v) => setState(() => _n = v.round().clamp(_min, _max));

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final n = _n.clamp(_min, _max);
    Widget step(IconData i, int d, String tip) => IconButton(
          style: IconButton.styleFrom(
            backgroundColor: cs.surfaceContainerHighest,
            foregroundColor: cs.onSurface,
            disabledBackgroundColor: cs.surfaceContainer,
          ),
          tooltip: tip,
          iconSize: 26,
          padding: const EdgeInsets.all(12),
          onPressed: n + d < _min || n + d > _max ? null : () => _set(n + d),
          icon: Icon(i),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        step(Icons.remove_rounded, -1, '−1'),
        SizedBox(
          width: 132,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text('$n',
                style: tt.displayMedium?.copyWith(fontWeight: FontWeight.w800)),
          ),
        ),
        step(Icons.add_rounded, 1, '+1'),
      ]),
      if (_max > _min)
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            activeTrackColor: widget.accent,
            inactiveTrackColor: cs.surfaceContainerHighest,
            thumbColor: cs.onSurface,
            overlayColor: widget.accent.withAlpha(50),
            trackHeight: 8,
          ),
          child: Slider(
            value: n.toDouble(),
            min: _min.toDouble(),
            max: _max.toDouble(),
            onChanged: _set,
          ),
        ),
      if (widget.quick.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final q in widget.quick)
                ChoiceChip(
                  label: Text('${q['label']}'),
                  selected: n == _SceneFieldState._int(q['n']),
                  showCheckmark: false,
                  selectedColor: widget.accent,
                  backgroundColor: cs.surfaceContainerHigh,
                  side: BorderSide.none,
                  labelStyle: tt.labelLarge?.copyWith(
                      color: n == _SceneFieldState._int(q['n'])
                          ? widget.on
                          : cs.onSurface),
                  padding: const EdgeInsets.symmetric(
                      horizontal: 8, vertical: 10),
                  onSelected: (_) => _set(_SceneFieldState._int(q['n'])),
                ),
            ],
          ),
        ),
      Material(
        color: widget.accent,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => widget.onDone(n),
          child: SizedBox(
            height: 54,
            child: Center(
              child: Text('${widget.spec['button'] ?? ''}',
                  style: tt.titleSmall?.copyWith(
                      fontSize: 16, color: widget.on, fontWeight: FontWeight.w700)),
            ),
          ),
        ),
      ),
    ]);
  }
}

/// A line to write, with the button that hands it over.
class _LineInput extends StatefulWidget {
  const _LineInput({super.key, required this.spec, required this.accent, required this.on, required this.onDone});
  final Map<String, dynamic> spec;
  final Color accent, on;
  final void Function(String words) onDone;
  @override
  State<_LineInput> createState() => _LineInputState();
}

class _LineInputState extends State<_LineInput> {
  final _words = TextEditingController();

  @override
  void dispose() {
    _words.dispose();
    super.dispose();
  }

  void _done() {
    final w = _words.text.replaceAll(RegExp(r'[\x00-\x1f\x7f]+'), ' ').trim();
    if (w.isNotEmpty) widget.onDone(w);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(
        child: TextField(
          controller: _words,
          autofocus: true,
          minLines: 1,
          maxLines: 4,
          maxLength: _SceneFieldState._int(widget.spec['max'], 200),
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.send,
          onSubmitted: (_) => _done(),
          decoration: InputDecoration(
            hintText: '${widget.spec['hint'] ?? ''}',
            filled: true,
            fillColor: cs.surfaceContainerHigh,
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
          ),
        ),
      ),
      const SizedBox(width: 10),
      FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: widget.accent,
          foregroundColor: widget.on,
          minimumSize: const Size(84, 54),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
        onPressed: _done,
        child: Text('${widget.spec['button'] ?? ''}'),
      ),
    ]);
  }
}

/// A playing card, face up with a [rank] and a [suit] (hearts, diamonds,
/// spades, clubs), or its back.
class _PlayingCard extends StatelessWidget {
  const _PlayingCard({this.rank = '', this.suit = ''});
  final String rank, suit;

  @override
  Widget build(BuildContext context) {
    final up = rank.isNotEmpty;
    final red = suit == 'hearts' || suit == 'diamonds';
    final ink = red ? const Color(0xFFCB1C2B) : const Color(0xFF16181D);
    return LayoutBuilder(builder: (_, box) {
      final w = box.maxWidth;
      return Container(
        decoration: BoxDecoration(
          color: up ? const Color(0xFFFBFAF6) : const Color(0xFF1E3A5F),
          borderRadius: BorderRadius.circular(w * 0.1),
          boxShadow: const [
            BoxShadow(color: Color(0x66000000), blurRadius: 10, offset: Offset(0, 4))
          ],
        ),
        child: up
            ? Semantics(
                label: '$rank $suit',
                child: ExcludeSemantics(
                  child: Stack(children: [
                    for (final flip in const [false, true])
                      Positioned(
                        left: flip ? null : w * 0.08,
                        top: flip ? null : w * 0.04,
                        right: flip ? w * 0.08 : null,
                        bottom: flip ? w * 0.04 : null,
                        child: RotatedBox(
                          quarterTurns: flip ? 2 : 0,
                          child: Column(children: [
                            Text(rank,
                                style: TextStyle(
                                    color: ink,
                                    fontSize: w * 0.22,
                                    height: 1.15,
                                    fontWeight: FontWeight.w800)),
                            CustomPaint(
                                size: Size.square(w * 0.15),
                                painter: _Suit(suit, ink)),
                          ]),
                        ),
                      ),
                    Center(
                      child: CustomPaint(
                          size: Size.square(w * 0.46), painter: _Suit(suit, ink)),
                    ),
                  ]),
                ),
              )
            : Padding(
                padding: EdgeInsets.all(w * 0.07),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(w * 0.06),
                  child: const CustomPaint(painter: _Back()),
                ),
              ),
      );
    });
  }
}

class _Suit extends CustomPainter {
  const _Suit(this.suit, this.color);
  final String suit;
  final Color color;

  static void _heart(Path p, double s, {bool down = false}) {
    // [down]: the heart upside down, the body of a spade.
    double y(double v) => down ? s * (0.86 - v) : s * v;
    p
      ..moveTo(s * .5, y(.93))
      ..cubicTo(s * .1, y(.62), s * .0, y(.42), s * .06, y(.25))
      ..cubicTo(s * .14, y(.02), s * .42, y(.04), s * .5, y(.28))
      ..cubicTo(s * .58, y(.04), s * .86, y(.02), s * .94, y(.25))
      ..cubicTo(s * 1.0, y(.42), s * .9, y(.62), s * .5, y(.93))
      ..close();
  }

  static void _stem(Path p, double s) => p
    ..moveTo(s * .5, s * .5)
    ..quadraticBezierTo(s * .5, s * .88, s * .3, s * .98)
    ..lineTo(s * .7, s * .98)
    ..quadraticBezierTo(s * .5, s * .88, s * .5, s * .5)
    ..close();

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width, p = Path(), k = Paint()..color = color..isAntiAlias = true;
    switch (suit) {
      case 'hearts':
        _heart(p, s);
      case 'diamonds':
        p
          ..moveTo(s * .5, 0)
          ..quadraticBezierTo(s * .62, s * .28, s * .88, s * .5)
          ..quadraticBezierTo(s * .62, s * .72, s * .5, s)
          ..quadraticBezierTo(s * .38, s * .72, s * .12, s * .5)
          ..quadraticBezierTo(s * .38, s * .28, s * .5, 0)
          ..close();
      case 'spades':
        _heart(p, s, down: true);
        canvas.drawPath(p, k);
        p.reset();
        _stem(p, s);
      default:
        for (final c in [Offset(s * .5, s * .25), Offset(s * .25, s * .58), Offset(s * .75, s * .58)]) {
          canvas.drawCircle(c, s * .235, k);
        }
        _stem(p, s);
    }
    canvas.drawPath(p, k);
  }

  @override
  bool shouldRepaint(_Suit o) => o.suit != suit || o.color != color;
}

class _Back extends CustomPainter {
  const _Back();
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF274C77));
    final l = Paint()
      ..color = const Color(0xFF8FB3D9)
      ..strokeWidth = 1.2;
    final d = size.width / 5;
    for (var x = -size.height; x < size.width + size.height; x += d) {
      canvas
        ..drawLine(Offset(x, 0), Offset(x + size.height, size.height), l)
        ..drawLine(Offset(x, size.height), Offset(x + size.height, 0), l);
    }
  }

  @override
  bool shouldRepaint(_Back o) => false;
}
