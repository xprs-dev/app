// Mark where somebody probably is: the app's map (SlippyMap), a normal map
// that pans and zooms, with a circle of a fixed 5 km. The page opens already
// marked at the likeliest place (the place marked before, the last position
// they sent, or where this phone is), close enough to see the circle whole,
// so often there is nothing to do but look and go back. A tap puts the circle
// there. Going back hands it to the person page, with no Save.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../services/i18n/core_i18n.dart';
import '../services/location_service.dart';
import '../wapp/geoui/widgets/place_map_field.dart' show kDefaultTileUrl;
import '../wapp/geoui/widgets/slippy_map.dart';
import 'people_book.dart';

class MarkPlacePage extends StatefulWidget {
  const MarkPlacePage({
    super.key,
    required this.title,
    this.place,
    this.heardLat,
    this.heardLon,
    this.locate,
    this.tileUrl = kDefaultTileUrl,
  });

  final String title;

  /// The place already marked, if any.
  final PersonPlace? place;

  /// Where they last said they were: a pin, and the start when nothing is
  /// marked yet.
  final double? heardLat, heardLon;

  /// Where this device is, for the start and the locate button. Tests pass
  /// their own; null uses [LocationService.quickPosition].
  final Future<({double lat, double lon})?> Function()? locate;

  /// The tiles (tests draw none).
  final String tileUrl;

  /// How far around the marked place they probably are: always 5 km, there
  /// is nothing to set (we already know roughly where they are).
  static const double radiusKm = 5;

  /// Opens the map; the marked place, or null when nothing was marked.
  static Future<PersonPlace?> open(BuildContext context,
      {required String title,
      PersonPlace? place,
      double? heardLat,
      double? heardLon}) {
    return Navigator.of(context).push<PersonPlace>(MaterialPageRoute(
      builder: (_) => MarkPlacePage(
        title: title,
        place: place,
        heardLat: heardLat,
        heardLon: heardLon,
      ),
    ));
  }

  @override
  State<MarkPlacePage> createState() => _MarkPlacePageState();
}

class _MarkPlacePageState extends State<MarkPlacePage> {
  double? _lat, _lon;
  static const double _radiusKm = MarkPlacePage.radiusKm;

  /// Where the map looks. It starts on the world only when there is nothing
  /// better, and moves (without being rebuilt) when this device's position
  /// arrives.
  double _viewLat = 20, _viewLon = 0;
  int _zoom = 2;

  Future<({double lat, double lon})?> _whereAmI() =>
      (widget.locate ?? LocationService.instance.quickPosition)();

  @override
  void initState() {
    super.initState();
    final p = widget.place;
    if (p != null) {
      _put(p.lat, p.lon);
    } else if (widget.heardLat != null && widget.heardLon != null) {
      _put(widget.heardLat!, widget.heardLon!);
    } else {
      _startHere();
    }
  }

  /// Zoom 12 shows the 5 km circle whole on a phone in portrait.
  static const int _markedZoom = 12;

  /// Mark [lat]/[lon] and look at it, close enough to see the circle whole.
  void _put(double lat, double lon) {
    _lat = lat;
    _lon = lon;
    _viewLat = lat;
    _viewLon = lon;
    _zoom = _markedZoom;
  }

  Future<void> _startHere() async {
    final me = await _whereAmI();
    if (!mounted || me == null || _lat != null) return;
    setState(() => _put(me.lat, me.lon));
  }

  Future<bool> _locateButton() async {
    final me = await _whereAmI();
    if (!mounted || me == null) return false;
    setState(() => _put(me.lat, me.lon));
    return true;
  }

  PersonPlace? get _current =>
      _lat == null || _lon == null ? null : PersonPlace(_lat!, _lon!, _radiusKm);

  bool get _mouse {
    switch (defaultTargetPlatform) {
      case TargetPlatform.linux:
      case TargetPlatform.windows:
      case TargetPlatform.macOS:
        return true;
      default:
        return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final marked = _current != null;
    return PopScope<PersonPlace>(
      // Going back is how the place is kept: hand it over on the way out.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_current);
      },
      child: Scaffold(
        appBar: AppBar(title: Text(widget.title)),
        body: Stack(
          children: [
            SlippyMap(
              lat: _viewLat,
              lon: _viewLon,
              zoom: _zoom,
              minZoom: 2,
              maxZoom: 18,
              tileUrl: widget.tileUrl,
              tileStyle: 'dark',
              showSearch: false,
              embedChat: false,
              placeOnTap: true,
              controlsTop: true,
              showCoords: false,
              onViewportChanged: (_, _, _) {},
              onUseMyLocation: _locateButton,
              markers: [
                if (widget.heardLat != null && widget.heardLon != null)
                  {
                    'id': 'heard',
                    'lat': widget.heardLat,
                    'lon': widget.heardLon,
                    'label': tr('people.place.heard_here'),
                    'color': '#42A5F5',
                  },
              ],
              radiusKm: marked ? _radiusKm : null,
              centerLat: _lat,
              centerLon: _lon,
              onCenterChanged: (lat, lon) => setState(() {
                _lat = lat;
                _lon = lon;
              }),
            ),
            Positioned(
              left: 12,
              right: 12,
              bottom: 16,
              child: IgnorePointer(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHigh.withAlpha(230),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (marked)
                        Text(
                          tr('people.place.around',
                              {'km': '${_radiusKm.round()} km'}),
                          style: TextStyle(
                              color: cs.onSurface,
                              fontWeight: FontWeight.w600),
                        ),
                      Text(
                        tr(_mouse
                            ? 'people.place.hint_mouse'
                            : 'people.place.hint_touch'),
                        style: TextStyle(
                            color: cs.onSurfaceVariant, fontSize: 12.5),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
