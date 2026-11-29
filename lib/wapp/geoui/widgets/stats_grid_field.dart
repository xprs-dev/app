import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../geoui_renderer.dart' show geoUiResolveIcon;

/// `$type:"stats"` — a native dashboard grid, because statistics are not a
/// form (docs/NOSTR.md, the Archiver UI).
///
/// GeoUI's only stat display used to be a read-only text field, which renders
/// as exactly what it is: an input box someone disabled. A dashboard needs the
/// number to be the biggest thing on the tile and the label to whisper. This
/// widget is that, and nothing else — no interaction except an optional tap id,
/// no state, one cheap CustomPaint per sparkline.
///
/// Fed by `ui.stats.set {field, tiles:[...]}`; each tile:
///   {id, label, value, unit?, hint?, spark?: [numbers],
///    progress?: 0..1, or below 0 for a bar that moves without a figure,
///    wide?: bool (the whole row, as a tile with a spark gets; a wide tile
///    with `progress` is a progress card: a big figure and a thick bar, for
///    something a person waits on, like a firmware being written),
///    alert?: bool, tap?: bool, icon?: name, color?: "#RRGGBB"}
///
/// With `icon` and `color` a tile is a score card: the glyph in a tinted
/// badge, the card washed with the colour, its sparkline and bar in it.
///
/// A tile with `tap:true` fires `<field>_tap` with `<field>_id` = its id, the
/// same contract the people rows use.
class StatsGridField extends StatelessWidget {
  final List<Map<String, dynamic>> tiles;
  final void Function(String id)? onTap;

  const StatsGridField({super.key, required this.tiles, this.onTap});

  @override
  Widget build(BuildContext context) {
    if (tiles.isEmpty) {
      return const SizedBox(height: 8);
    }
    return LayoutBuilder(builder: (context, constraints) {
      // Two columns on a phone, more on a wide window. Tiles with a sparkline
      // get the full row — a chart squeezed into half a column is decoration,
      // not information.
      final cols = math.max(2, (constraints.maxWidth / 220).floor());
      final gap = 10.0;

      // Tiles side by side share one height: a label that takes two lines
      // must not leave its neighbour looking short.
      final rows = <Widget>[];
      var pending = <Map<String, dynamic>>[];
      // A row the tiles do not fill (the last, or one cut short by a wide
      // tile) is shared by the tiles it has: four cards on a five-column
      // window left a hole where the fifth would be.
      void flush() {
        if (pending.isEmpty) return;
        final n = pending.length;
        rows.add(IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < n; i++) ...[
                if (i > 0) SizedBox(width: gap),
                Expanded(child: _StatTile(tile: pending[i], onTap: onTap)),
              ],
            ],
          ),
        ));
        pending = [];
      }

      for (final t in tiles) {
        // `wide: true` asks for the row too: a card that says what something
        // is doing, in words, is not one figure of a pair.
        final wide = t['wide'] == true ||
            (t['spark'] is List && (t['spark'] as List).isNotEmpty);
        if (wide) {
          flush();
          rows.add(_StatTile(tile: t, onTap: onTap));
        } else {
          pending.add(t);
          if (pending.length == cols) flush();
        }
      }
      flush();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) SizedBox(height: gap),
            rows[i],
          ],
        ],
      );
    });
  }
}

class _StatTile extends StatelessWidget {
  final Map<String, dynamic> tile;
  final void Function(String id)? onTap;

  const _StatTile({required this.tile, this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final alert = tile['alert'] == true;
    final label = '${tile['label'] ?? ''}';
    final value = '${tile['value'] ?? ''}';
    final unit = '${tile['unit'] ?? ''}';
    final hint = '${tile['hint'] ?? ''}';
    final spark = (tile['spark'] as List?)
        ?.map((e) => (e is num) ? e.toDouble() : 0.0)
        .toList();
    final progress = tile['progress'];
    final tappable = tile['tap'] == true && onTap != null;
    final big = tile['wide'] == true && progress is num;

    final valueColor = alert ? cs.error : cs.onSurface;
    final accent = alert ? cs.error : (_colorOf(tile['color']) ?? cs.primary);
    final tinted = tile['color'] is String || tile['icon'] is String;
    final iconName = tile['icon'] is String ? tile['icon'] as String : '';
    final heading = Text(
      label.toUpperCase(),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 11,
        letterSpacing: 0.6,
        fontWeight: FontWeight.w600,
        color: tinted ? accent.withAlpha(235) : cs.onSurfaceVariant,
      ),
    );

    final body = Container(
      decoration: BoxDecoration(
        color: tinted ? null : cs.surfaceContainerLow,
        gradient: tinted
            ? LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color.alphaBlend(accent.withAlpha(46), cs.surfaceContainerLow),
                  cs.surfaceContainerLow,
                ],
              )
            : null,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: alert
              ? cs.error.withAlpha(120)
              : tinted
                  ? accent.withAlpha(90)
                  : cs.outlineVariant.withAlpha(80),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (iconName.isNotEmpty)
            Row(children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: accent.withAlpha(48),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(geoUiResolveIcon(iconName), size: 18, color: accent),
              ),
              const SizedBox(width: 8),
              Expanded(child: heading),
            ])
          else
            heading,
          const SizedBox(height: 4),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              // A word value ("not heard") in a half-width cell inside a
              // group card was cut to "not he...": it shrinks to fit instead.
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    value,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: big ? 44 : 26,
                      height: 1.1,
                      fontWeight: FontWeight.w700,
                      color: valueColor,
                    ),
                  ),
                ),
              ),
              if (unit.isNotEmpty) ...[
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                  unit,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: cs.onSurfaceVariant,
                  ),
                  ),
                ),
              ],
            ],
          ),
          if (spark != null && spark.isNotEmpty) ...[
            const SizedBox(height: 8),
            SizedBox(
              height: 36,
              width: double.infinity,
              child: CustomPaint(
                painter: _SparklinePainter(
                  points: spark,
                  color: accent,
                  fill: accent.withAlpha(tinted ? 40 : 28),
                ),
              ),
            ),
          ],
          if (progress is num) ...[
            SizedBox(height: big ? 14 : 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(big ? 9 : 3),
              child: LinearProgressIndicator(
                value: progress < 0 ? null : progress.toDouble().clamp(0.0, 1.0),
                minHeight: big ? 18 : 5,
                backgroundColor: cs.surfaceContainerHighest,
                color: accent,
              ),
            ),
          ],
          if (hint.isNotEmpty) ...[
            SizedBox(height: big ? 10 : 6),
            Text(
              hint,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: big ? 14 : 11.5, color: cs.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );

    if (!tappable) return body;
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () => onTap!('${tile['id'] ?? ''}'),
      child: body,
    );
  }
}

/// A polyline over ≤48 points with a soft fill. Painting this costs less than
/// the text above it; no isolate, no animation, nothing to schedule.
class _SparklinePainter extends CustomPainter {
  final List<double> points;
  final Color color;
  final Color fill;

  _SparklinePainter({
    required this.points,
    required this.color,
    required this.fill,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2) {
      // One point is a level, not a line.
      final y = size.height / 2;
      canvas.drawLine(
        Offset(0, y),
        Offset(size.width, y),
        Paint()
          ..color = color.withAlpha(140)
          ..strokeWidth = 2,
      );
      return;
    }
    final maxV = points.reduce(math.max);
    final minV = points.reduce(math.min);
    final span = (maxV - minV) == 0 ? 1.0 : (maxV - minV);
    final dx = size.width / (points.length - 1);
    // 2px headroom top and bottom so the stroke never clips.
    double yOf(double v) =>
        2 + (size.height - 4) * (1 - (v - minV) / span);

    final line = Path()..moveTo(0, yOf(points[0]));
    for (var i = 1; i < points.length; i++) {
      line.lineTo(dx * i, yOf(points[i]));
    }

    final area = Path.from(line)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(area, Paint()..color = fill);
    canvas.drawPath(
      line,
      Paint()
        ..color = color
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(_SparklinePainter old) =>
      old.points != points || old.color != color;
}

/// "#RRGGBB" (or "#AARRGGBB") as a colour, null for anything else.
Color? _colorOf(Object? v) {
  if (v is! String) return null;
  var h = v.trim();
  if (h.startsWith('#')) h = h.substring(1);
  if (h.length == 6) h = 'FF$h';
  if (h.length != 8) return null;
  final n = int.tryParse(h, radix: 16);
  return n == null ? null : Color(n);
}
