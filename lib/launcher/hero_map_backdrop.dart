/*
 * HeroMapBackdrop: the launcher's hero cards draw on a piece of the dark mesh
 * map (OpenStreetMap tiles, recoloured "dark" and kept on disk like the Mesh
 * wapp's own) instead of a flat gradient.
 *
 *  - A status from somebody who said where they are shows their own area,
 *    with a soft pin where they are (the position they stated, as the monitor
 *    keeps it; blurred digits stay blurred: the zoom is a town's).
 *  - The Archiver card shows this station's own area.
 *  - Anything else gets a place picked from the card's id, so a card keeps
 *    its map across refreshes and two cards rarely share one.
 *
 * Each card has a colour of its own laid over the map (the accent), faded so
 * the text on top reads first. No tiles (offline, never fetched) leaves the
 * accent gradient underneath, which is what the card drew before.
 */
import 'package:flutter/material.dart';
import 'package:xprs_core/src/services/xprs/xprs_distance.dart';
import 'package:xprs_core/src/services/xprs/xprs_shared_position.dart'
    show xprsPosCell;

import '../wapp/geoui/tile_cache.dart' show tileImageProvider;
import '../wapp/geoui/tile_math.dart' show worldPointOf, viewAt;
import '../wapp/geoui/widgets/place_map_field.dart' show kDefaultTileUrl;

/// Where a card's map is centred, and whether that is the poster's own place.
typedef HeroPlace = ({double lat, double lon, bool own});

/// Places with shape on a map (coast, river, a dense centre), for cards that
/// bring no place of their own.
const List<(double, double)> _places = [
  (38.7139, -9.1394), // Lisbon
  (41.1496, -8.6110), // Porto
  (40.2089, -8.4265), // Coimbra
  (52.3730, 4.8924), // Amsterdam
  (45.4381, 12.3266), // Venice
  (41.0151, 28.9795), // Istanbul
  (22.2855, 114.1577), // Hong Kong
  (-22.9519, -43.2105), // Rio de Janeiro
  (37.8044, -122.4100), // San Francisco
  (-33.9180, 18.4233), // Cape Town
  (-33.8568, 151.2153), // Sydney
  (64.1466, -21.9426), // Reykjavik
  (59.3293, 18.0686), // Stockholm
  (40.7061, -74.0087), // New York
  (35.6586, 139.7454), // Tokyo
  (41.3851, 2.1734), // Barcelona
  (50.0875, 14.4213), // Prague
  (60.1699, 24.9384), // Helsinki
  (1.2903, 103.8520), // Singapore
];

/// The place a card's map shows: [call]'s stated position when it has one,
/// this station's for [ownStation], else one picked from [seed].
HeroPlace heroPlaceFor({String? call, bool ownStation = false, required int seed}) {
  try {
    if (ownStation) {
      final me = XprsDistance.here();
      if (me != null) return (lat: me.lat, lon: me.lon, own: true);
    } else if (call != null && call.isNotEmpty) {
      final pos = XprsDistance.heard(call)?['pos']?.toString() ?? '';
      final c = pos.isEmpty ? null : xprsPosCell(pos);
      if (c != null) return (lat: c.lat, lon: c.lon, own: true);
    }
  } catch (_) {
    // No monitor yet (first frames of the app): a picked place will do.
  }
  final p = _places[seed.abs() % _places.length];
  return (lat: p.$1, lon: p.$2, own: false);
}

class HeroMapBackdrop extends StatelessWidget {
  final HeroPlace place;
  final Color accent;

  /// What the card drew before: shown under the tiles until they arrive, and
  /// alone when they never do.
  final Widget under;

  const HeroMapBackdrop({
    super.key,
    required this.place,
    required this.accent,
    required this.under,
  });

  /// A town and its streets: close enough to read as a real place, far
  /// enough that a blurred position is not pinned to a house.
  static const int zoom = 13;
  static const double _tile = 256;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth, h = box.maxHeight;
      final n = 1 << zoom;
      // The card's top-left on the world map, with the place under its
      // middle; a poster's own place sits right of centre, above the text,
      // where its pin is not covered (tile_math's worldPointOf and viewAt).
      final (nx, ny) = worldPointOf(place.lat, place.lon);
      final view = viewAt(nx, ny, w * (place.own ? 0.68 : 0.5),
          h * (place.own ? 0.36 : 0.45), zoom.toDouble(), zoom, zoom);
      final cx = view.x, cy = view.y;
      final x0 = (cx / _tile).floor(), y0 = (cy / _tile).floor();
      final x1 = ((cx + w) / _tile).floor(), y1 = ((cy + h) / _tile).floor();
      final tiles = <Widget>[
        for (var ty = y0; ty <= y1; ty++)
          for (var tx = x0; tx <= x1; tx++)
            if (ty >= 0 && ty < n)
              Positioned(
                left: tx * _tile - cx,
                top: ty * _tile - cy,
                width: _tile,
                height: _tile,
                child: Image(
                  image: tileImageProvider(
                      kDefaultTileUrl
                          .replaceAll('{z}', '$zoom')
                          .replaceAll('{x}', '${tx % n}')
                          .replaceAll('{y}', '$ty'),
                      style: 'dark'),
                  fit: BoxFit.fill,
                  gaplessPlayback: true,
                  filterQuality: FilterQuality.medium,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
      ];
      return Stack(
        fit: StackFit.expand,
        children: [
          under,
          // Faded, so the map is a texture under the words, not a map to read.
          Opacity(opacity: 0.72, child: Stack(children: tiles)),
          // The card's colour, laid on the map's own light and dark.
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topRight,
                end: Alignment.bottomLeft,
                colors: [
                  accent.withValues(alpha: 0.42),
                  accent.withValues(alpha: 0.22),
                  const Color(0xFF0B0D10).withValues(alpha: 0.55),
                ],
                stops: const [0.0, 0.5, 1.0],
              ),
              backgroundBlendMode: BlendMode.overlay,
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topRight,
                end: Alignment.bottomLeft,
                colors: [
                  accent.withValues(alpha: 0.20),
                  Colors.transparent,
                ],
              ),
            ),
          ),
          if (place.own)
            Positioned(
              left: w * 0.68 - 40,
              top: h * 0.36 - 40,
              width: 80,
              height: 80,
              child: _Pin(accent: accent),
            ),
        ],
      );
    });
  }
}

/// Where the poster is: a glow and a dot, in the card's colour.
class _Pin extends StatelessWidget {
  final Color accent;
  const _Pin({required this.accent});

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(colors: [
            accent.withValues(alpha: 0.55),
            accent.withValues(alpha: 0.18),
            accent.withValues(alpha: 0),
          ], stops: const [0.0, 0.35, 1.0]),
        ),
        child: Center(
          child: Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              color: accent,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2),
            ),
          ),
        ),
      );
}
