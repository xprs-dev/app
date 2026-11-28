// Mark where somebody probably is: the app's map (SlippyMap) with its
// coverage circle. Long-press puts the circle there, a drag inside moves it,
// a drag on its edge resizes it; Save hands the circle back.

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
  });

  final String title;

  /// The place already marked, if any.
  final PersonPlace? place;

  /// Where they last said they were, shown as a pin and used to start from
  /// when nothing is marked yet.
  final double? heardLat, heardLon;

  /// Opens the map; the marked place, or null when the person backed out.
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
  double _radiusKm = 2;
  double? _viewLat, _viewLon;
  int _zoom = 2;

  /// The middle of the map as it is now, for "Mark here": the map moves the
  /// circle on a long-press only once there is one.
  double? _midLat, _midLon;

  @override
  void initState() {
    super.initState();
    final p = widget.place;
    if (p != null) {
      _lat = p.lat;
      _lon = p.lon;
      _radiusKm = p.radiusKm;
      _viewLat = p.lat;
      _viewLon = p.lon;
      _zoom = 12;
    } else if (widget.heardLat != null && widget.heardLon != null) {
      _viewLat = widget.heardLat;
      _viewLon = widget.heardLon;
      _zoom = 12;
    } else {
      _startNearMe();
    }
  }

  Future<void> _startNearMe() async {
    ({double lat, double lon})? me;
    try {
      me = await LocationService.instance.currentPosition();
    } catch (_) {}
    if (!mounted || me == null || _viewLat != null) return;
    setState(() {
      _viewLat = me!.lat;
      _viewLon = me.lon;
      _zoom = 12;
    });
  }

  void _place(double lat, double lon) => setState(() {
        _lat = lat;
        _lon = lon;
      });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final marked = _lat != null && _lon != null;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          TextButton(
            onPressed: marked
                ? () => Navigator.of(context)
                    .pop(PersonPlace(_lat!, _lon!, _radiusKm))
                : null,
            child: Text(tr('common.save')),
          ),
        ],
      ),
      body: Stack(
        children: [
          SlippyMap(
            // A new key when the start point arrives, so the map opens there.
            key: ValueKey('$_viewLat,$_viewLon'),
            lat: _viewLat ?? 20,
            lon: _viewLon ?? 0,
            zoom: _zoom,
            minZoom: 2,
            maxZoom: 18,
            tileUrl: kDefaultTileUrl,
            tileStyle: 'dark',
            showSearch: false,
            embedChat: false,
            onViewportChanged: (lat, lon, _) {
              _midLat = lat;
              _midLon = lon;
            },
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
            onCenterChanged: _place,
            onRadiusChanged: (km) => setState(() => _radiusKm = km < 1 ? 1 : km),
          ),
          Positioned(
            left: 12,
            right: 12,
            bottom: 16,
            child: Material(
              color: cs.surfaceContainerHigh.withAlpha(235),
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        marked
                            ? tr('people.place.hint_marked',
                                {'km': _radiusKm.toStringAsFixed(0)})
                            : tr('people.place.hint_empty'),
                        style: TextStyle(color: cs.onSurface),
                      ),
                    ),
                    if (!marked)
                      TextButton(
                        onPressed: () {
                          final la = _midLat ?? _viewLat, lo = _midLon ?? _viewLon;
                          if (la != null && lo != null) _place(la, lo);
                        },
                        child: Text(tr('people.place.here')),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
