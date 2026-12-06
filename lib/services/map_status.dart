// What the hosted map is doing, for the pill over every map: looking for a
// station that shares one, opening it, drawing the tiles a view asked for,
// or nothing to say. HostedMap (services/hosted_map_io.dart) sets it as
// things happen; the web build has no map and stays [MapPhase.ready].

enum MapPhase {
  /// Nothing to tell: the tiles on screen are drawn, or none were asked.
  ready,

  /// Asking this device's station which world map it shares or can borrow.
  finding,

  /// No station in reach shares a world map (asked again when one may be).
  none,

  /// A station shares one, but it could not be read yet.
  unreachable,

  /// Reading the map's index from the station that holds it.
  opening,

  /// Drawing the tiles the view asked for.
  drawing,
}

class MapStatus {
  const MapStatus(this.phase, {this.from = '', this.asked = 0, this.ready = 0, this.bytes = 0});

  static const MapStatus idle = MapStatus(MapPhase.ready);

  final MapPhase phase;

  /// The station the map is read from ('' when it is this device's own).
  final String from;

  /// Tiles the views asked to be drawn since the last time all were ready,
  /// and how many of them are.
  final int asked, ready;

  /// Bytes read from the station since the map was looked for.
  final int bytes;

  /// How far the tiles on screen are, 0..100.
  int get percent => asked == 0 ? 0 : (ready * 100 ~/ asked).clamp(0, 100);

  MapStatus copyWith({MapPhase? phase, String? from, int? asked, int? ready, int? bytes}) => MapStatus(
        phase ?? this.phase,
        from: from ?? this.from,
        asked: asked ?? this.asked,
        ready: ready ?? this.ready,
        bytes: bytes ?? this.bytes,
      );

  @override
  bool operator ==(Object o) =>
      o is MapStatus && o.phase == phase && o.from == from && o.asked == asked && o.ready == ready && o.bytes == bytes;

  @override
  int get hashCode => Object.hash(phase, from, asked, ready, bytes);
}
