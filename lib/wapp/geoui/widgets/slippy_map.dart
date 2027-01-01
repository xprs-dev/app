// The slippy map every wapp map screen draws: tiles, pins (clustered when
// they would overlap), a coverage circle, address search, the floating geo
// chat and the gestures. Its own library so it can be built and tested
// without the whole wapp page; wapp_maps.dart wires it to a page's state.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../connections/internet/http_transport.dart';
import '../../../services/i18n/core_i18n.dart';
import '../map_cluster_index.dart';
import '../../../services/map_status.dart';
import '../tile_cache.dart';
import '../tile_math.dart' as tiles;
import 'chat_view_field.dart';

export '../tile_cache.dart' show kHostedTiles;

/// The map's ground where no tile is drawn (yet, or off the grid with none
/// kept): the web map's (chat_page.html mapBase, Protomaps black).
const Color kMapGround = Color(0xFF2B2B2B);

/// Paints the coverage/filter radius circle on the map.
class _RadiusCirclePainter extends CustomPainter {
  final double cx, cy, radiusPx;
  _RadiusCirclePainter(
      {required this.cx, required this.cy, required this.radiusPx});

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(cx, cy);
    canvas.drawCircle(
        c, radiusPx, Paint()..color = const Color(0x2258A6FF));
    canvas.drawCircle(
        c,
        radiusPx,
        Paint()
          ..color = const Color(0xAA58A6FF)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
    // small dot at the center (my station)
    canvas.drawCircle(c, 4, Paint()..color = const Color(0xFF58A6FF));
  }

  @override
  bool shouldRepaint(_RadiusCirclePainter o) =>
      o.cx != cx || o.cy != cy || o.radiusPx != radiusPx;
}

/// The wapp map on its own, for widget tests of its gestures: no tile source,
/// no search, no chat. [onViewportChanged] hears where it settles.
Widget slippyMapForTest({
  double lat = 38.7223,
  double lon = -9.1393,
  int zoom = 10,
  required void Function(double lat, double lon, int zoom) onViewportChanged,
  List<Map<String, dynamic>> markers = const [],
  void Function(String id)? onMarkerTap,
  void Function(String id, String action)? onMarkerAction,
  void Function(List<String> ids)? onMarkersHere,
  String? openId,
  int openSeq = 0,
  List<Map<String, dynamic>> status = const [],
}) =>
    SlippyMap(
      lat: lat,
      lon: lon,
      zoom: zoom,
      tileUrl: '',
      showSearch: false,
      minZoom: 2,
      maxZoom: 18,
      onViewportChanged: onViewportChanged,
      markers: markers,
      onMarkerTap: onMarkerTap,
      onMarkerAction: onMarkerAction,
      onMarkersHere: onMarkersHere,
      openId: openId,
      openSeq: openSeq,
      status: status,
      embedChat: false,
    );

class SlippyMap extends StatefulWidget {
  final double lat, lon;
  final int zoom, minZoom, maxZoom;
  /// The tiles under the map: the hosted map ([kHostedTiles]), or none ('').
  final String tileUrl;

  /// The address search box over the map (map group `search`, default on).
  final bool showSearch;

  final void Function(double lat, double lon, int zoom) onViewportChanged;

  /// Pins to overlay on the map. Each map is {id, lat, lon, label, color?,
  /// kind?} pushed by the wapp via `ui.map.marker`.
  final List<Map<String, dynamic>> markers;

  /// Called with a marker's id when its pin is tapped.
  final void Function(String id)? onMarkerTap;

  /// Called with a marker's id and one of its `actions` (the buttons its
  /// popup shows) when that button is pressed.
  final void Function(String id, String action)? onMarkerAction;

  /// Markers too many to fan out on one point (more than [spiderMax]): the
  /// wapp is handed their ids to list them (Mesh opens its drawer on them).
  /// Without it they fan out anyway, on a spiral.
  final void Function(List<String> ids)? onMarkersHere;

  /// A marker to open, centred and with its popup (fanned out first when it
  /// shares its point): set with a new [openSeq] each time (ui.map.locate
  /// with an id, the portal's mapFocus).
  final String? openId;
  final int openSeq;

  /// Coverage circle: filter radius (km) drawn around the station at
  /// [centerLat]/[centerLon]. Null disables the circle + slider.
  final double? radiusKm;
  final double? centerLat;
  final double? centerLon;

  /// Fired (on slider release) with the new radius in km.
  final void Function(double km)? onRadiusChanged;

  /// Fired (on drag release) with the new circle centre when the user
  /// drags the centre handle to move the coverage area.
  final void Function(double lat, double lon)? onCenterChanged;

  /// Floating geo-chat, split into Live (unique/manual) and Beacons
  /// (messages seen repeating within 10 min). Each {from,text,time,...}.
  final List<Map<String, dynamic>> chatLive;
  final List<Map<String, dynamic>> chatBeacons;

  /// Fired with the composed text from the floating chat box.
  final void Function(String text)? onChatSend;

  /// Fired to clear a geo-chat tab (0 = Live, 1 = Beacons).
  final void Function(int tab)? onClearChat;

  /// Tapping a geo-chat message's location meta (carries lat/lon).
  final void Function(Map<String, dynamic>)? onLocate;

  /// A highlighted point (the last "locate" target) drawn as a reticle.
  final double? highlightLat, highlightLon;

  /// Transport/status indicators pushed by the wapp via `ui.map.status`.
  /// Each {id, label, on:bool} renders as a labelled dot (green on / grey off).
  final List<Map<String, dynamic>> status;

  /// Geo-chat panel open/closed — owned by the parent so the unread badge on
  /// the Map tab survives tab switches. Null falls back to internal state.
  final bool? chatOpen;
  final void Function(bool open)? onChatOpenChanged;

  /// When false the map shows only the transport status pills, not the full
  /// geo-chat overlay (the chat lives in its own tab instead).
  final bool embedChat;

  /// On mount, frame the coverage circle (centerLat/centerLon + radiusKm):
  /// centre on it and pick the zoom that fits it in the view. Off when the
  /// host is steering the viewport somewhere specific (e.g. locate-on-map).
  final bool autoFitCircle;

  /// Toggle the full-screen map. When set, a button is shown that calls this:
  /// in the embedded map it opens the full-screen page; in the full-screen
  /// page it pops back. Null hides the button.
  final VoidCallback? onExpand;

  /// True when this instance IS the full-screen page (picks the exit icon).
  final bool isFullscreen;

  /// How much of the map's bottom something else covers (a drawer over it):
  /// the zoom, locate and full-screen buttons sit just above it, and hide
  /// when it covers nearly all of the map.
  final double bottomInset;

  /// A filter over the map (`ui.map.filter`): segments [{id,label,count,on}],
  /// the portal's All / Archivers / People / Other. A tap is [onFilter].
  final List<Map<String, dynamic>> filter;
  final void Function(String id)? onFilter;

  /// A button the host stacks above the zoom control (the map/graph
  /// switch), so both views keep it in the same place.
  final Widget? extraControl;

  /// Centre the coverage circle on the device's current GPS position. Wired
  /// only where a fix is possible (mobile); returns true on success. Null hides
  /// the "my location" button.
  final Future<bool> Function()? onUseMyLocation;

  /// A map for marking a place: the map pans and zooms as every other map
  /// (one finger, two fingers, the wheel) and a tap puts the circle's centre
  /// there. The circle is not moved or resized by dragging it.
  final bool placeOnTap;

  /// The zoom and locate buttons in a column at the top right, clear of
  /// whatever the page puts along the bottom.
  final bool controlsTop;

  /// The coordinates and zoom in the bottom-left corner.
  final bool showCoords;

  const SlippyMap({
    super.key,
    required this.lat,
    required this.lon,
    required this.zoom,
    this.tileUrl = kHostedTiles,
    this.showSearch = true,
    required this.minZoom,
    required this.maxZoom,
    required this.onViewportChanged,
    this.markers = const [],
    this.onMarkerTap,
    this.onMarkerAction,
    this.onMarkersHere,
    this.openId,
    this.openSeq = 0,
    this.bottomInset = 0,
    this.filter = const [],
    this.onFilter,
    this.extraControl,
    this.radiusKm,
    this.centerLat,
    this.centerLon,
    this.onRadiusChanged,
    this.onCenterChanged,
    this.chatLive = const [],
    this.chatBeacons = const [],
    this.onChatSend,
    this.onClearChat,
    this.onLocate,
    this.highlightLat,
    this.highlightLon,
    this.status = const [],
    this.chatOpen,
    this.onChatOpenChanged,
    this.embedChat = true,
    this.autoFitCircle = false,
    this.onExpand,
    this.isFullscreen = false,
    this.onUseMyLocation,
    this.placeOnTap = false,
    this.controlsTop = false,
    this.showCoords = true,
  });

  @override
  State<SlippyMap> createState() => _SlippyMapState();
}

class _SlippyMapState extends State<SlippyMap>
    with TickerProviderStateMixin {
  static const _tileSize = 256.0;

  late double _pxX, _pxY; // top-left in world pixels
  late int _zoom;
  // The scale the tiles are drawn at: 1 at rest, between about 0.7 and 1.4
  // while a pinch sits between two zoom levels (tile_math.dart MapView).
  double _fs = 1.0;
  Offset? _dragStart;

  // One gesture (pan, pinch, or both at once): the world point that was under
  // the fingers when it began and the zoom then. Every update puts that point
  // back under the fingers at the new zoom, so the map follows them.
  (double, double) _gPoint = (0, 0);
  double _gZoom = 0;
  Offset _gFocal = Offset.zero;
  bool _gPinched = false; // two fingers were down at some point
  int _down = 0; // fingers on the map now

  // Easing to a whole zoom after a pinch, a double tap, the wheel or a fling.
  late final AnimationController _ease;
  (double, double) _ePoint = (0, 0);
  Offset _eFrom = Offset.zero, _eTo = Offset.zero;
  double _eZ0 = 0, _eZ1 = 0;
  Offset? _doubleTapAt;

  // Circle interaction: 'move' (drag anywhere inside) or 'resize' (drag the
  // edge band); null means the pan moves the map. Drag overrides apply live.
  String? _circleDrag;
  double? _dragCenterLat, _dragCenterLon, _dragRadiusKm;
  Offset? _circleC0; // circle centre (screen px) captured when a move begins

  // Id of the marker whose info popup is open (null = none).
  String? _popupId;

  // The markers' groups per zoom level (map_cluster_index.dart), built again
  // only when the markers change.
  MarkerClusterIndex? _cx;
  int _cxSig = 0;
  // The level drawn and the one it is moving from: as the zoom crosses a
  // level, markers slide out of their group (closer) or into it (further).
  int? _lvl, _lvlFrom;
  late final AnimationController _lvlAnim;
  // A group fanned out around its point (Leaflet's spiderfy): level, node.
  (int, int)? _spider;
  late final AnimationController _spiderAnim;
  // Where each marker's point was drawn this frame (a fanned one away from
  // its point), for its popup; absent while it is inside a group.
  final Map<String, Offset> _shownAt = {};
  // The open fan on screen (its point and reach), so a popup keeps clear.
  Rect? _fanRect;
  // A marker the wapp asked to open (openId), once the map is drawn there.
  String? _pendingOpen;
  static const spiderMax = 40;

  // Search
  final _searchController = TextEditingController();
  final _searchFocus = FocusNode();
  List<_SearchResult>? _searchResults;
  bool _searching = false;
  Timer? _debounce;

  // Floating geo-chat visibility + active tab (0 = Live, 1 = Beacons).
  bool _showChat = true;
  int _geoTab = 0;

  // True while a "centre on my GPS location" fetch is in flight (button shows a
  // spinner so the user knows it's working — a fix can take a moment).
  bool _locating = false;

  // Chat open/closed: parent-owned when provided (so the Map-tab unread badge
  // can react), else internal.
  bool get _chatVisible => widget.chatOpen ?? _showChat;
  void _setChatVisible(bool v) {
    if (widget.onChatOpenChanged != null) {
      widget.onChatOpenChanged!(v);
    } else {
      setState(() => _showChat = v);
    }
  }

  /// Current circle centre in screen pixels (honouring an in-progress
  /// move drag), or null when there's no circle.
  Offset? _circleCenterPx() {
    if (widget.centerLat == null || widget.radiusKm == null) return null;
    final lat = _dragCenterLat ?? widget.centerLat!;
    final lon = _dragCenterLon ?? widget.centerLon!;
    return Offset(_sx(lon), _sy(lat));
  }

  /// Radius in screen pixels at the current zoom (Web-Mercator ground
  /// resolution at the circle's latitude).
  double _radiusPx(double km) {
    final lat = _dragCenterLat ?? widget.centerLat ?? widget.lat;
    final groundRes =
        cos(lat * pi / 180) * 2 * pi * 6378137 / (_tileSize * pow(2, _zoom));
    return (km * 1000) / groundRes * _fs;
  }

  /// True when the whole viewport sits inside the circle, so its edge isn't
  /// visible anywhere. In that state the circle is just a full-screen tint
  /// that would hijack every drag — so we stop drawing it and let drags pan
  /// the map normally (zoom out to bring the circle back into play).
  bool _circleEngulfsView(double w, double h) {
    final c = _circleCenterPx();
    if (c == null) return false;
    final rPx = _radiusPx(_dragRadiusKm ?? widget.radiusKm!);
    var far = 0.0;
    for (final p in [
      const Offset(0, 0),
      Offset(w, 0),
      Offset(0, h),
      Offset(w, h),
    ]) {
      far = max(far, (p - c).distance);
    }
    return far < rPx;
  }

  List<Widget> _buildChatOverlay(double w, double h) {
    // Chat lives in its own tab — keep only the transport status pills on the
    // map so connection/BLE state stays visible without covering the map.
    if (!widget.embedChat) {
      // Sit just under the search bar so the pills don't cover it.
      return widget.status.isEmpty
          ? const []
          : [Positioned(top: 64, left: 12, child: _statusPills())];
    }
    // Portrait / phone: the panel can't sit full-height on the right or it
    // covers the map — show a bottom sheet (map visible above) instead.
    final narrow = w < 600;
    if (!_chatVisible) {
      // Minimised: a FAB to reopen, plus the transport indicators stay visible
      // (just under the search bar) so connection/BLE state is always readable.
      return [
        Positioned(top: 64, left: 12, child: _statusPills()),
        Positioned(
          right: 12,
          bottom: narrow ? 16 : 70,
          child: FloatingActionButton.small(
            heroTag: 'geochat-toggle',
            onPressed: () => _setChatVisible(true),
            child: const Icon(Icons.chat_bubble_outline),
          ),
        ),
      ];
    }
    final panel = _chatPanel();
    if (narrow) {
      // Portrait/phone: the panel fills the whole tab so the chat is usable;
      // the header's minimise button collapses it back to the FAB so the map
      // can be panned.
      return [
        Positioned(left: 8, right: 8, top: 8, bottom: 8, child: panel),
      ];
    }
    return [
      Positioned(right: 12, top: 64, bottom: 60, width: 320, child: panel),
    ];
  }

  /// Compact transport/status indicators (e.g. APRS-IS, BLE) — a coloured dot
  /// (green = on, grey = off) with a label. Driven by `ui.map.status`; empty
  /// for map wapps that push no status.
  /// The filter over the map, one segmented control as the portal's: each
  /// segment its label and how many, the chosen one filled.
  Widget _filterBar() {
    final cs = Theme.of(context).colorScheme;
    // Each segment keeps its own width and a size that is read at a glance;
    // a bar wider than the phone is moved sideways with a finger. The
    // segments used to share the width and shrink to fit: with six of them
    // the words came out at half their size (TANK2, 2027-01-01).
    return Container(
      key: const ValueKey('map_filter'),
      height: 46,
      // A phone's width; on a desktop it does not run across the whole map.
      constraints: const BoxConstraints(maxWidth: 560),
      padding: const EdgeInsets.all(4),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: const Color(0xF0141312),
        borderRadius: BorderRadius.circular(23),
        border: Border.all(color: const Color(0xFF30363d)),
        boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 6, offset: Offset(0, 1))],
      ),
      // With a mouse too: a desktop in a narrow window has no finger.
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(
          scrollbars: false,
          dragDevices: PointerDeviceKind.values.toSet(),
        ),
        child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final f in widget.filter)
              GestureDetector(
                key: ValueKey('map_filter_${f['id']}'),
                behavior: HitTestBehavior.opaque,
                onTap: () => widget.onFilter?.call('${f['id']}'),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    color: f['on'] == true ? cs.primary : Colors.transparent,
                    borderRadius: BorderRadius.circular(19),
                  ),
                  child: Text.rich(
                    TextSpan(children: [
                      TextSpan(text: '${f['label']}'),
                      if (f['count'] != null)
                        TextSpan(
                          text: ' ${f['count']}',
                          style: TextStyle(
                            fontWeight: FontWeight.w500,
                            color: (f['on'] == true ? cs.onPrimary : Colors.white).withAlpha(170),
                          ),
                        ),
                    ]),
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: f['on'] == true ? cs.onPrimary : Colors.white,
                    ),
                  ),
                ),
              ),
          ],
        ),
        ),
      ),
    );
  }

  Widget _statusPills() {
    final items = widget.status;
    if (items.isEmpty) return const SizedBox.shrink();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final s in items)
          Container(
            margin: const EdgeInsets.only(right: 6),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.black.withAlpha(140),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFF30363d)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: (s['on'] == true)
                        ? const Color(0xFF3FB950)
                        : const Color(0xFF6E7681),
                  ),
                ),
                const SizedBox(width: 4),
                Text((s['label'] ?? '').toString(),
                    style:
                        const TextStyle(color: Colors.white70, fontSize: 10.5)),
              ],
            ),
          ),
      ],
    );
  }

  /// What the hosted map is doing, while there is something to say: looking
  /// for a station that shares one, reading it from that station, how far
  /// the tiles on screen are (a bar in the portal's orange). Nothing once
  /// they are drawn. Rebuilds alone, on the map's own events.
  Widget _mapStatusPill() => ValueListenableBuilder<MapStatus>(
        valueListenable: mapStatus,
        builder: (context, st, _) {
          if (st.phase == MapPhase.ready) return const SizedBox.shrink();
          final from = st.from.isEmpty ? tr('wapp_host.maps.status.this_station') : st.from;
          final got = _bytesText(st.bytes);
          final text = switch (st.phase) {
            MapPhase.finding => tr('wapp_host.maps.status.finding'),
            MapPhase.none => tr('wapp_host.maps.status.none'),
            MapPhase.unreachable => tr('wapp_host.maps.status.unreachable', {'from': from}),
            MapPhase.opening => tr('wapp_host.maps.status.opening', {'from': from, 'got': got}),
            MapPhase.drawing => tr('wapp_host.maps.status.drawing', {'from': from, 'percent': '${st.percent}'}),
            MapPhase.ready => '',
          };
          final busy = st.phase == MapPhase.finding || st.phase == MapPhase.opening || st.phase == MapPhase.drawing;
          return Container(
            key: const ValueKey('map_status'),
            margin: const EdgeInsets.only(top: 6),
            constraints: const BoxConstraints(maxWidth: 280),
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 5),
            decoration: BoxDecoration(
              color: Colors.black.withAlpha(170),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFF30363d)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text, style: const TextStyle(color: Colors.white70, fontSize: 10.5)),
                if (busy) ...[
                  const SizedBox(height: 4),
                  SizedBox(
                    width: 120,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                        // Finding and opening cannot say how far; drawing can.
                        value: st.phase == MapPhase.drawing ? st.percent / 100 : null,
                        minHeight: 3,
                        color: const Color(0xFFFFA86A),
                        backgroundColor: const Color(0x33FFA86A),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      );

  static String _bytesText(int n) => n >= 1 << 20
      ? '${(n / (1 << 20)).toStringAsFixed(1)} MB'
      : '${(n >> 10).clamp(0, 1 << 20)} KB';

  /// A dark, translucent square icon button matching the map overlay style
  /// (used for the full-screen toggle).
  Widget _mapIconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.black.withAlpha(160),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: const BorderSide(color: Color(0xFF30363d)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Tooltip(
          message: tooltip,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Icon(icon, size: 22, color: Colors.white70),
          ),
        ),
      ),
    );
  }

  Widget _chatPanel() {
    final live = widget.chatLive;
    final beacons = widget.chatBeacons;
    final showing = _geoTab == 0 ? live : beacons;
    return Container(
      decoration: BoxDecoration(
        color: Colors.black.withAlpha(230),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF30363d)),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 2, 0),
            child: Row(
              children: [
                const Icon(Icons.chat_bubble_outline,
                    size: 16, color: Colors.white70),
                const SizedBox(width: 8),
                Text(tr('wapp_host.geochat.title'),
                    style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 14)),
                const Spacer(),
                _statusPills(),
                IconButton(
                  icon: const Icon(Icons.delete_sweep,
                      size: 18, color: Colors.white60),
                  tooltip: tr(_geoTab == 0 ? 'wapp_host.geochat.clear_live' : 'wapp_host.geochat.clear_beacons'),
                  visualDensity: VisualDensity.compact,
                  onPressed: showing.isEmpty
                      ? null
                      : () => widget.onClearChat?.call(_geoTab),
                ),
                IconButton(
                  icon: const Icon(Icons.close,
                      size: 16, color: Colors.white54),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _setChatVisible(false),
                ),
              ],
            ),
          ),
          // Live | Beacons tabs.
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
            child: Row(
              children: [
                _geoTabButton('Live', live.length, 0),
                const SizedBox(width: 6),
                _geoTabButton('Beacons', beacons.length, 1),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ChatViewField(
              key: ValueKey('geochat-$_geoTab'),
              fieldName: 'geochat',
              label: '',
              hint: tr(_geoTab == 0 ? 'wapp_host.geochat.hint' : 'wapp_host.geochat.beacons_hint'),
              fill: true,
              messages: showing,
              onLocate: widget.onLocate,
              onSend: (t, _) => widget.onChatSend?.call(t),
            ),
          ),
        ],
      ),
    );
  }

  Widget _geoTabButton(String label, int count, int idx) {
    final sel = _geoTab == idx;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _geoTab = idx),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 5),
          decoration: BoxDecoration(
            color: sel ? const Color(0x332B5278) : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
                color: sel ? const Color(0xFF2B5278) : const Color(0x33FFFFFF)),
          ),
          alignment: Alignment.center,
          child: Text('$label ($count)',
              style: TextStyle(
                  color: sel ? Colors.white : Colors.white60,
                  fontSize: 12,
                  fontWeight: sel ? FontWeight.bold : FontWeight.normal)),
        ),
      ),
    );
  }

  late final AnimationController _pulse;

  /// The ring around the place shown moves while there is one, and no longer:
  /// a controller that repeats draws the page sixty times a second, also with
  /// nothing on it that moves (performance.md 8.67).
  void _pulseWhenShown() {
    final on = widget.highlightLat != null && widget.highlightLon != null;
    if (on == _pulse.isAnimating) return;
    on ? _pulse.repeat() : _pulse.stop();
  }

  /// The ring breathing out of a station heard in the last 15 minutes;
  /// runs only while one is drawn ([_liveDrawn], settled after each frame).
  late final AnimationController _breathe;
  bool _liveDrawn = false;

  /// The ring breathes a few times when a station is new on the map, then the
  /// map is still: on a busy network one was always live, and the page was
  /// drawn without a pause.
  static const int _breaths = 3;
  bool _liveNew = false;
  final Set<String> _liveSeen = {};
  String? _hoverId;

  @override
  void initState() {
    super.initState();
    // The map opened after some tiles could not be had: draw them now.
    tilesChanged.addListener(_onTilesChanged);
    _zoom = widget.zoom;
    _centerOn(widget.lat, widget.lon);
    // _viewSize is a guess until the first layout (the render box doesn't
    // exist yet), which mis-centres the view — especially in portrait, where
    // the real map area is far from the fallback size. Re-centre (and, when
    // asked, fit the coverage circle) once the actual size is known.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {
        if (widget.autoFitCircle &&
            widget.radiusKm != null &&
            widget.centerLat != null &&
            widget.centerLon != null) {
          _fitCircle();
        } else {
          _centerOn(widget.lat, widget.lon);
        }
      });
      _syncViewport();
    });
    _pulse = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1200));
    _pulseWhenShown();
    _breathe = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 2400));
    _lvlAnim = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 300), value: 1)
      ..addListener(() => setState(() {}));
    _spiderAnim = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 240), value: 1)
      ..addListener(() => setState(() {}));
    _pendingOpen = widget.openId;
    _ease = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 260))
      ..addListener(_easeTick)
      ..addStatusListener((st) {
        if (st == AnimationStatus.completed) _syncViewport();
      });
  }

  /// The view as tile_math sees it.
  tiles.MapView get _view => (zoom: _zoom, x: _pxX, y: _pxY, scale: _fs);
  void _setView(tiles.MapView v) {
    _zoom = v.zoom;
    _pxX = v.x;
    _pxY = v.y;
    _fs = v.scale;
    _levelCheck();
  }

  /// The zoom crossed a level of the groups: slide the markers between the
  /// two (from a gesture or an ease, never from a build).
  void _levelCheck() {
    final cx = _cx;
    if (cx == null) return;
    final l = cx.levelFor((tiles.viewZoom(_view) + 1e-6).floor());
    if (_lvl == null || l == _lvl) {
      _lvl = l;
      return;
    }
    _lvlFrom = _lvl;
    _lvl = l;
    _spider = null; // a fan folds when the zoom moves, as Leaflet's
    _lvlAnim.forward(from: 0);
  }

  /// Width of the view at the last layout, in screen pixels.
  double _vw = 0;

  /// A world x (pixels at [_zoom]) moved to the copy of the world nearest
  /// the middle of the view. The tiles repeat east and west, so a view
  /// panned across the date line is still a map, but [_pxX] keeps counting:
  /// without this every marker sat one world away, off the screen, and a
  /// map left there opened empty (2026-12-08).
  double _near(double px) {
    final world = _tileSize * pow(2, _zoom);
    final mid = _pxX + _vw / (2 * _fs);
    return px - world * ((px - mid) / world).roundToDouble();
  }

  /// Screen position of a longitude / latitude, and back.
  double _sx(double lon) => (_near(_lon2px(lon, _zoom)) - _pxX) * _fs;
  double _sy(double lat) => (_lat2px(lat, _zoom) - _pxY) * _fs;
  double _lonAt(double sx) => _px2lon(_pxX + sx / _fs, _zoom);
  double _latAt(double sy) => _px2lat(_pxY + sy / _fs, _zoom);

  /// Ease to [zoom] around screen point [focal], sliding that point by
  /// [slide] on the way (a fling).
  void _easeTo(double zoom, Offset focal, [Offset slide = Offset.zero]) {
    _ease.stop();
    _ePoint = tiles.viewPoint(_view, focal.dx, focal.dy);
    _eFrom = focal;
    _eTo = focal + slide;
    _eZ0 = tiles.viewZoom(_view);
    _eZ1 = zoom
        .clamp(widget.minZoom.toDouble(), widget.maxZoom.toDouble())
        .toDouble();
    _ease.forward(from: 0);
  }

  void _easeTick() {
    final t = Curves.easeOutCubic.transform(_ease.value);
    final z = t >= 1 ? _eZ1 : _eZ0 + (_eZ1 - _eZ0) * t;
    final f = Offset.lerp(_eFrom, _eTo, t)!;
    setState(() => _setView(tiles.viewAt(_ePoint.$1, _ePoint.$2, f.dx, f.dy,
        z, widget.minZoom, widget.maxZoom)));
  }

  /// Centre on the coverage circle and zoom so its diameter fits ~85% of the
  /// view's smaller side — the whole circle is visible in any orientation.
  void _fitCircle() {
    final lat = widget.centerLat!, lon = widget.centerLon!;
    final rM = widget.radiusKm! * 1000.0;
    final size = _viewSize;
    final minDim = min(size.width, size.height);
    if (rM <= 0 || minDim <= 0) {
      _centerOn(lat, lon);
      return;
    }
    final mppTarget = (2 * rM) / (0.85 * minDim);   // metres/px to fit
    final z = log(cos(lat * pi / 180) * 2 * pi * 6378137 /
            (_tileSize * mppTarget)) /
        ln2;
    _zoom = z.floor().clamp(widget.minZoom, widget.maxZoom);
    _centerOn(lat, lon);
  }

  @override
  void didUpdateWidget(SlippyMap old) {
    super.didUpdateWidget(old);
    _pulseWhenShown();
    if (widget.openSeq != old.openSeq && widget.openId != null) {
      _pendingOpen = widget.openId;
      _spider = null;
      _popupId = null;
    }
    if ((old.lat - widget.lat).abs() > 0.0001 ||
        (old.lon - widget.lon).abs() > 0.0001 ||
        old.zoom != widget.zoom) {
      _ease.stop();
      _zoom = widget.zoom;
      _centerOn(widget.lat, widget.lon);
    }
  }

  void _onTilesChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    tilesChanged.removeListener(_onTilesChanged);
    _searchController.dispose();
    _searchFocus.dispose();
    _debounce?.cancel();
    _pulse.dispose();
    _breathe.dispose();
    _ease.dispose();
    _lvlAnim.dispose();
    _spiderAnim.dispose();
    super.dispose();
  }

  Future<void> _doSearch(String query) async {
    if (query.trim().isEmpty) {
      setState(() => _searchResults = null);
      return;
    }
    setState(() => _searching = true);

    // Check if it's raw coordinates (lat, lon)
    final coordMatch = RegExp(r'^(-?\d+\.?\d*)\s*[,\s]\s*(-?\d+\.?\d*)$')
        .firstMatch(query.trim());
    if (coordMatch != null) {
      final lat = double.tryParse(coordMatch.group(1)!);
      final lon = double.tryParse(coordMatch.group(2)!);
      if (lat != null && lon != null) {
        setState(() {
          _searchResults = [_SearchResult('$lat, $lon', 'Coordinates', lat, lon)];
          _searching = false;
        });
        return;
      }
    }

    try {
      final uri = Uri.https('nominatim.openstreetmap.org', '/search', {
        'q': query,
        'format': 'json',
        'limit': '8',
        'addressdetails': '1',
      });
      final resp = await HttpTransport.shared.get(
        uri,
        headers: const {'User-Agent': 'XPRS/1.0'},
        timeout: const Duration(seconds: 10),
      );
      final body = resp.bodyString;

      final results = (jsonDecode(body) as List).map((r) {
        final lat = double.tryParse(r['lat']?.toString() ?? '') ?? 0;
        final lon = double.tryParse(r['lon']?.toString() ?? '') ?? 0;
        final name = r['display_name'] as String? ?? '';
        final type = r['type'] as String? ?? '';
        return _SearchResult(name, type, lat, lon);
      }).toList();

      // Sort by distance from current center
      final size = _viewSize;
      final cLat = _latAt(size.height / 2);
      final cLon = _lonAt(size.width / 2);
      results.sort((a, b) {
        final da = _distDeg(a.lat, a.lon, cLat, cLon);
        final db = _distDeg(b.lat, b.lon, cLat, cLon);
        return da.compareTo(db);
      });

      setState(() { _searchResults = results; _searching = false; });
    } catch (_) {
      setState(() { _searchResults = []; _searching = false; });
    }
  }

  double _distDeg(double lat1, double lon1, double lat2, double lon2) {
    final dlat = lat1 - lat2, dlon = lon1 - lon2;
    return sqrt(dlat * dlat + dlon * dlon);
  }

  void _goToResult(_SearchResult r) {
    setState(() {
      _searchResults = null;
      _searchController.clear();
      _zoom = 15;
      _centerOn(r.lat, r.lon);
    });
    _syncViewport();
  }

  void _centerOn(double lat, double lon) {
    final size = _viewSize;
    _fs = 1.0;
    _pxX = _lon2px(lon, _zoom) - size.width / 2;
    _pxY = _lat2px(lat, _zoom) - size.height / 2;
  }

  Size get _viewSize {
    final ctx = context;
    final rb = ctx.findRenderObject() as RenderBox?;
    return rb?.size ?? const Size(800, 600);
  }

  double _lon2px(double lon, int z) =>
      ((lon + 180) / 360) * _tileSize * pow(2, z);
  double _lat2px(double lat, int z) {
    final r = pi / 180 * lat;
    return (1 - log(tan(r) + 1 / cos(r)) / pi) / 2 * _tileSize * pow(2, z);
  }
  double _px2lon(double px, int z) =>
      px / (_tileSize * pow(2, z)) * 360 - 180;
  double _px2lat(double py, int z) {
    final n = pi - 2 * pi * py / (_tileSize * pow(2, z));
    return 180 / pi * atan(0.5 * (exp(n) - exp(-n)));
  }

  /// Web Mercator in [0, 1) of a marker, null when it has no place.
  static (double, double)? _merc(Map<String, dynamic> m) {
    final lat = (m['lat'] as num?)?.toDouble();
    final lon = (m['lon'] as num?)?.toDouble();
    if (lat == null || lon == null) return null;
    final r = pi / 180 * lat.clamp(-85.0511, 85.0511);
    return ((lon + 180) / 360, (1 - log(tan(r) + 1 / cos(r)) / pi) / 2);
  }

  /// A Mercator point on the screen now.
  Offset _scr(ClusterNode n) {
    final world = _tileSize * pow(2, _zoom);
    return Offset((_near(n.x * world) - _pxX) * _fs, (n.y * world - _pxY) * _fs);
  }

  /// The groups of the markers now: built again only when one was added,
  /// moved or removed. Everybody is counted alike, archivers too.
  MarkerClusterIndex _index() {
    final ms = widget.markers;
    var sig = ms.length;
    for (final m in ms) {
      sig = Object.hash(sig, m['id'], m['lat'], m['lon'], m['kind']);
    }
    if (_cx == null || sig != _cxSig) {
      _cxSig = sig;
      _cx = MarkerClusterIndex.build(
        [for (final m in ms) _merc(m)],
        minZoom: widget.minZoom,
        maxZoom: widget.maxZoom,
      );
      _spider = null;
      _lvlFrom = null;
    }
    return _cx!;
  }

  /// The markers as the portal's map draws them: the groups of the zoom
  /// level the map is at as circles sized by how many they hold, sliding
  /// out of their group when the zoom crosses a level closer and into it
  /// further out; a group tapped zooms in to where it comes apart, or fans
  /// out around its point when no zoom would part it, the rest of the map
  /// dimmed. Smaller circles lie on bigger ones, single markers on top.
  List<Widget> _clusterMarkers(double w, double h) {
    _shownAt.clear();
    final wasLive = _liveDrawn;
    _liveDrawn = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_liveNew && !_breathe.isAnimating) {
        _breathe.repeat(count: _breaths);
      } else if (!_liveDrawn && wasLive) {
        _breathe.stop();
      }
      _liveNew = false;
    });
    final cx = _index();
    final ms = widget.markers;
    final l = cx.levelFor((tiles.viewZoom(_view) + 1e-6).floor());
    if (_lvl != l) {
      // A new view from the wapp (no gesture): straight there.
      _lvl = l;
      _lvlFrom = null;
    }
    final moving = _lvlFrom != null && _lvlFrom != l && _lvlAnim.isAnimating;
    final t = Curves.easeOutCubic.transform(_lvlAnim.value);
    // Each node drawn: its level, index, where now.
    final drawn = <(int, int, ClusterNode, Offset)>[];
    const margin = 80.0;
    bool onScreen(Offset p) =>
        p.dx > -margin && p.dx < w + margin && p.dy > -margin && p.dy < h + margin;
    if (moving && _lvlFrom! < l) {
      // Closer: this level's nodes come out of their group of the last one.
      final from = cx.at(_lvlFrom!);
      final nodes = cx.at(l);
      for (var i = 0; i < nodes.length; i++) {
        final p1 = _scr(nodes[i]);
        final p0 = _scr(from[cx.ancestor(l, i, _lvlFrom!)]);
        final p = Offset.lerp(p0, p1, t)!;
        if (onScreen(p) || onScreen(p1)) drawn.add((l, i, nodes[i], p));
      }
    } else if (moving) {
      // Further: the last level's nodes go into their group of this one.
      final into = cx.at(l);
      final nodes = cx.at(_lvlFrom!);
      for (var i = 0; i < nodes.length; i++) {
        final p0 = _scr(nodes[i]);
        final p1 = _scr(into[cx.ancestor(_lvlFrom!, i, l)]);
        final p = Offset.lerp(p0, p1, t)!;
        if (onScreen(p) || onScreen(p0)) drawn.add((_lvlFrom!, i, nodes[i], p));
      }
    } else {
      final nodes = cx.at(l);
      for (var i = 0; i < nodes.length; i++) {
        final p = _scr(nodes[i]);
        if (onScreen(p)) drawn.add((l, i, nodes[i], p));
      }
    }

    // A marker the wapp asked to open: its popup, fanned out first when it
    // shares its group (after this frame: a build starts no animation).
    final want = _pendingOpen;
    if (want != null && !moving) {
      _pendingOpen = null;
      final nodes = cx.at(l);
      for (var i = 0; i < nodes.length; i++) {
        if (!nodes[i].points.any((k) => ms[k]['id']?.toString() == want)) continue;
        final group = nodes[i].count > 1;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          setState(() {
            _popupId = want;
            if (group) _spider = (l, i);
          });
          if (group) _spiderAnim.forward(from: 0);
        });
        break;
      }
    }

    _fanRect = null;
    final sp = moving ? null : _spider;
    final out = <Widget>[];
    // Under everything: a tap on the map folds a fan and closes a popup.
    if (_spider != null || _popupId != null) {
      out.add(Positioned.fill(
        child: GestureDetector(
          key: const ValueKey('map_dismiss'),
          behavior: HitTestBehavior.translucent,
          onTap: () => setState(() {
            _spider = null;
            _popupId = null;
          }),
        ),
      ));
    }
    // The busiest group in view sets the scale of the circles.
    var busiest = 1;
    for (final d in drawn) {
      busiest = max(busiest, d.$3.count);
    }
    final groups = [for (final d in drawn) if (d.$3.count > 1) d]
      ..sort((a, b) => b.$3.count - a.$3.count);
    final dim = sp != null;
    Widget? top;
    for (final d in groups) {
      if (sp != null && sp.$1 == d.$1 && sp.$2 == d.$2) continue; // fanned below
      out.add(_buildCluster(d.$4, d.$1, d.$2, d.$3, busiest, dim: dim));
    }
    for (final d in drawn) {
      final n = d.$3;
      if (n.count != 1) continue;
      final m = ms[n.points.first];
      final id = m['id']?.toString() ?? '';
      _shownAt[id] = d.$4;
      final wgt = _buildMarker(m, d.$4, chosen: id == _popupId, dim: dim);
      if (id == _popupId) {
        top = wgt;
      } else {
        out.add(wgt);
      }
    }
    // The fan: legs from the point to each marker, the markers at their feet.
    if (sp != null && sp.$1 == l && sp.$2 < cx.at(l).length) {
      final n = cx.at(l)[sp.$2];
      final c = _scr(n);
      final e = Curves.easeOutBack.transform(_spiderAnim.value);
      final offs = spiderOffsets(n.count);
      final feet = [for (final o in offs) c + Offset(o.$1, o.$2) * e];
      var reach = 0.0;
      for (final f in feet) {
        reach = max(reach, (f - c).distance);
      }
      _fanRect = Rect.fromCircle(center: c, radius: reach + 30);
      out.add(Positioned.fill(
        child: IgnorePointer(
          child: CustomPaint(painter: _SpiderLegs(c, feet, _groupColor(n), e.clamp(0.0, 1.0))),
        ),
      ));
      for (var k = 0; k < n.count; k++) {
        final m = ms[n.points[k]];
        final id = m['id']?.toString() ?? '';
        // The leg ends in the middle of the mark (every mark is centred
        // on its point).
        final at = feet[k];
        _shownAt[id] = at;
        final wgt = _buildMarker(m, at, chosen: id == _popupId, fan: true);
        if (id == _popupId) {
          top = wgt;
        } else {
          out.add(wgt);
        }
      }
    }
    if (top != null) out.add(top);
    return out;
  }

  /// Fan out node [i] of level [lvl] around its point, or, when there are
  /// more than [spiderMax] and the wapp lists them, hand it their ids.
  void _openSpider(int lvl, int i) {
    final n = _cx!.at(lvl)[i];
    if (n.count > spiderMax && widget.onMarkersHere != null) {
      widget.onMarkersHere!([for (final k in n.points) widget.markers[k]['id']?.toString() ?? '']);
      return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      _popupId = null;
      _spider = (lvl, i);
    });
    _spiderAnim.forward(from: 0);
  }

  /// Info popup anchored next to a tapped marker: its position, when it was
  /// last heard, and the message/comment it sent.
  List<Widget> _buildMarkerPopup(double w, double h) {
    final id = _popupId;
    if (id == null) return const [];
    Map<String, dynamic>? m;
    for (final x in widget.markers) {
      if (x['id']?.toString() == id) { m = x; break; }
    }
    if (m == null) return const [];
    final lat = (m['lat'] as num?)?.toDouble();
    final lon = (m['lon'] as num?)?.toDouble();
    if (lat == null || lon == null) return const [];
    // Where it is drawn (a fanned marker away from its point); inside a
    // group now, it has no popup.
    final shown = _shownAt[id];
    if (shown == null) return const [];
    final px = shown.dx;
    final py = shown.dy - 8;
    final label = (m['label'] as String?) ?? id;
    final heard = (m['heard'] as num?)?.toInt();
    final detail = (m['detail'] as String?) ?? '';
    final actions = [
      for (final a in (m['actions'] as List?) ?? const [])
        if (a is Map && '${a['id'] ?? ''}'.isNotEmpty) a,
    ];
    final coords = '${lat.toStringAsFixed(5)}, ${lon.toStringAsFixed(5)}';
    final showCoords = m['coords'] != false;
    final tags = [for (final t in (m['tags'] as List?) ?? const []) '$t'];

    const pw = 230.0;
    final left = (px - pw / 2).clamp(8.0, (w - pw - 8).clamp(8.0, w));
    final lines = '\n'.allMatches(detail).length;
    final tall = 132.0 + (lines > 2 ? (lines - 2) * 16.0 : 0) + (actions.isEmpty ? 0 : 40);
    // Clear of what sits over the top of the map (the filter, the pills).
    final ceiling = 8.0 + (widget.filter.isNotEmpty ? 44 : 0) + (widget.status.isNotEmpty ? 36 : 0);
    final below = py < ceiling + tall + 18; // no room above → below the pin
    var top = (below ? (py + 14).clamp(ceiling, max(ceiling, h - 40)) : (py - tall).clamp(ceiling, max(ceiling, h))).toDouble();
    // A fanned marker's popup clears the whole fan: below it when the fan
    // is in the top half, above it otherwise.
    final fan = _fanRect;
    if (fan != null && fan.inflate(4).contains(Offset(px, py))) {
      top = fan.center.dy < h / 2 ? min(fan.bottom + 4, h - tall - 8) : max(ceiling, fan.top - tall - 4);
    }

    return [
      Positioned(
        left: left,
        top: top,
        width: pw,
        child: Container(
          padding: const EdgeInsets.fromLTRB(10, 8, 6, 10),
          decoration: BoxDecoration(
            color: const Color(0xF0161b22),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0xFF30363d)),
            boxShadow: const [
              BoxShadow(color: Colors.black54, blurRadius: 6, offset: Offset(0, 2)),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 13)),
                  ),
                  InkWell(
                    onTap: () => setState(() => _popupId = null),
                    child: const Icon(Icons.close, size: 16, color: Color(0xFF8b949e)),
                  ),
                ],
              ),
              if (tags.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6, bottom: 2),
                  child: Wrap(
                    spacing: 5,
                    runSpacing: 5,
                    children: [
                      for (final t in tags)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: t == 'Keeps your messages' || t == 'Archive' || t == 'Archiver'
                                ? const Color(0x33FFC107)
                                : const Color(0x1FFFFFFF),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                                color: t == 'Keeps your messages' || t == 'Archive' || t == 'Archiver'
                                    ? const Color(0xAAFFC107)
                                    : const Color(0xFF30363d)),
                          ),
                          child: Text(t,
                              style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  color: t == 'Keeps your messages' || t == 'Archive' || t == 'Archiver'
                                      ? const Color(0xFFFFC107)
                                      : const Color(0xFFc9d1d9))),
                        ),
                    ],
                  ),
                ),
              const SizedBox(height: 4),
              // Coordinates with a copy button (not for a station: its popup
              // is about the station).
              if (showCoords)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.place, size: 13, color: Color(0xFF8b949e)),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(coords,
                          style: const TextStyle(
                              color: Color(0xFFe6edf3), fontSize: 11.5)),
                    ),
                    InkWell(
                      onTap: () {
                        Clipboard.setData(ClipboardData(text: coords));
                        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                          SnackBar(
                            content: Text(tr('wapp_host.maps.coords_copied')),
                            duration: const Duration(seconds: 1),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                      },
                      child: const Padding(
                        padding: EdgeInsets.only(left: 4),
                        child: Icon(Icons.copy,
                            size: 14, color: Color(0xFF7FB0E0)),
                      ),
                    ),
                  ],
                ),
              ),
              if (heard != null)
                _popupRow(Icons.schedule, tr('wapp_host.maps.last_heard', {'time': _relativeTime(heard)})),
              if (detail.isNotEmpty)
                showCoords
                    ? _popupRow(Icons.message, detail)
                    : Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(detail,
                            maxLines: 9,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Color(0xFFb1bac4), fontSize: 12, height: 1.35)),
                      ),
              // What the wapp offers from here (`actions` on the marker):
              // the host sends marker_action with the marker and the action.
              if (actions.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final a in actions)
                        FilledButton.tonal(
                          key: ValueKey('marker_action_${a['id']}'),
                          style: FilledButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            minimumSize: const Size(0, 32),
                            textStyle: const TextStyle(fontSize: 12.5),
                          ),
                          onPressed: () {
                            setState(() => _popupId = null);
                            widget.onMarkerAction?.call(id, '${a['id']}');
                          },
                          child: Text('${a['label'] ?? a['id']}'),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    ];
  }

  /// "just now" / "N minutes ago" / "N hours ago" / "N days ago" from an
  /// epoch (seconds).
  String _relativeTime(int epochSeconds) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var s = now - epochSeconds;
    if (s < 0) s = 0;
    if (s < 45) return 'just now';
    if (s < 3600) {
      final m = (s / 60).round();
      return '$m minute${m == 1 ? "" : "s"} ago';
    }
    if (s < 86400) {
      final hrs = (s / 3600).round();
      return '$hrs hour${hrs == 1 ? "" : "s"} ago';
    }
    final d = (s / 86400).round();
    return '$d day${d == 1 ? "" : "s"} ago';
  }

  Widget _popupRow(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 13, color: const Color(0xFF8b949e)),
          const SizedBox(width: 6),
          Expanded(
            child: Text(text,
                style: const TextStyle(
                    color: Color(0xFFe6edf3), fontSize: 11.5, height: 1.3),
                maxLines: 9,
                overflow: TextOverflow.ellipsis),
          ),
        ],
      ),
    );
  }

  /// Draw a pulsing reticle on the last "locate" target so the user can
  /// immediately spot it among the other pins.
  List<Widget> _buildHighlight(double w, double h) {
    final lat = widget.highlightLat, lon = widget.highlightLon;
    if (lat == null || lon == null) return const [];
    final px = _sx(lon);
    final py = _sy(lat);
    if (px < -80 || px > w + 80 || py < -80 || py > h + 80) return const [];
    const box = 120.0;
    return [
      Positioned(
        left: px - box / 2,
        top: py - box / 2,
        width: box,
        height: box,
        child: IgnorePointer(
          child: AnimatedBuilder(
            animation: _pulse,
            builder: (context, _) {
              final t = _pulse.value; // 0..1
              final ringSize = 26.0 + t * 70.0;
              return Stack(
                alignment: Alignment.center,
                children: [
                  // Expanding fading pulse ring.
                  Opacity(
                    opacity: (1 - t) * 0.7,
                    child: Container(
                      width: ringSize,
                      height: ringSize,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                            color: const Color(0xFF00E5FF), width: 3),
                      ),
                    ),
                  ),
                  // Steady reticle: bright ring + centre dot.
                  Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border:
                          Border.all(color: const Color(0xFF00E5FF), width: 3),
                      boxShadow: const [
                        BoxShadow(color: Colors.black54, blurRadius: 4),
                      ],
                    ),
                  ),
                  Container(
                    width: 8,
                    height: 8,
                    decoration: const BoxDecoration(
                      color: Color(0xFF00E5FF),
                      shape: BoxShape.circle,
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    ];
  }

  /// The colour a group is drawn in: its markers' own (the wapp's), else
  /// the app's accent.
  Color _groupColor(ClusterNode n) {
    final raw = widget.markers[n.points.first]['color'];
    return raw is String && raw.isNotEmpty ? _markerColor(raw) : Theme.of(context).colorScheme.primary;
  }

  /// A group: a see-through circle with a crisp rim and how many, its area
  /// growing with its count against the [busiest] group in view (the
  /// portal's); a white ring inside when your station (`filled`) is among
  /// them. A tap zooms
  /// in to the level where it comes apart, centred on it, the markers
  /// sliding out as it goes; when no zoom would part it (one point, or the
  /// deepest zoom) it fans out around its point. A long press always fans
  /// it out. [dim]: another group is fanned out.
  Widget _buildCluster(Offset at, int lvl, int i, ClusterNode n, int busiest, {bool dim = false}) {
    final count = n.count;
    final color = _groupColor(n);
    final sz = clusterDiameter(count, busiest);
    final base = n.points.any((k) => widget.markers[k]['filled'] == true);
    final body = Container(
      decoration: BoxDecoration(
        color: color.withAlpha(77),
        shape: BoxShape.circle,
        border: Border.all(color: color, width: 1.5),
      ),
      foregroundDecoration: base
          ? BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2, strokeAlign: BorderSide.strokeAlignInside))
          : null,
      alignment: Alignment.center,
      child: Text(clusterCountText(count),
          maxLines: 1,
          style: TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w700,
              fontSize: sz >= 40 ? 13 : 11,
              fontFeatures: const [FontFeature.tabularFigures()],
              shadows: const [Shadow(color: Color(0xE6000000), blurRadius: 2), Shadow(color: Colors.black, blurRadius: 1)])),
    );
    return Positioned(
      key: ValueKey('cluster_${lvl}_$i'),
      left: at.dx - sz / 2,
      top: at.dy - sz / 2,
      width: sz,
      height: sz,
      child: Opacity(
        opacity: dim ? 0.22 : 1,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onLongPress: () => _openSpider(lvl, i),
          onTap: () {
            final ez = _cx!.expansionZoom(lvl, i);
            if (ez == null || ez > widget.maxZoom) {
              _openSpider(lvl, i);
              return;
            }
            setState(() {
              _popupId = null;
              _spider = null;
            });
            final c = _viewSize.center(Offset.zero);
            _easeTo(ez.toDouble(), at, c - at);
          },
          child: body,
        ),
      ),
    );
  }

  /// One marker drawn at [at] (its point, or its foot in a fan), as the
  /// portal draws a station (chat_page.html mapDotIcon): a small solid dot
  /// in its colour with a dark edge; `filled` (your station: the archiver
  /// that keeps this phone's messages, the portal's "base") white, ringed in
  /// that colour; heard in the last 15 minutes (`heard`), a thin ring
  /// breathing out of it. Its callsign on a dark chip beside it when close
  /// in (zoom 12), fanned out, chosen or pointed at. [dim]: a group is
  /// fanned out and this marker is not in it.
  Widget _buildMarker(Map<String, dynamic> m, Offset at,
      {bool chosen = false, bool dim = false, bool fan = false}) {
    final id = m['id']?.toString() ?? '';
    final label = (m['label'] as String?) ?? id;
    final raw = m['color'];
    final color = raw is String && raw.isNotEmpty ? _markerColor(raw) : Theme.of(context).colorScheme.primary;
    final base = m['filled'] == true;
    final heard = (m['heard'] as num?)?.toInt();
    final live = heard != null &&
        DateTime.now().millisecondsSinceEpoch ~/ 1000 - heard < _liveS;
    if (live) {
      _liveDrawn = true;
      if (!_liveSeen.contains(id)) {
        if (_liveSeen.length > 2000) _liveSeen.clear();
        _liveSeen.add(id);
        _liveNew = true;
      }
    }
    final named = label.isNotEmpty &&
        (fan || chosen || _hoverId == id || tiles.viewZoom(_view) >= _namedZoom);
    const edge = Color(0xE60A0A0B);
    const box = 22.0;
    final grow = chosen || _hoverId == id ? 1.35 : 1.0;
    final Widget dot = Transform.scale(
      scale: grow,
      child: Container(
        width: 10,
        height: 10,
        decoration: BoxDecoration(
          color: base ? Colors.white : color,
          shape: BoxShape.circle,
          boxShadow: base
              ? [BoxShadow(color: color, spreadRadius: 2), const BoxShadow(color: edge, spreadRadius: 3.5)]
              : const [BoxShadow(color: edge, spreadRadius: 1.5)],
        ),
      ),
    );
    return Positioned(
      key: ValueKey('pin_$id'),
      left: at.dx - box / 2,
      top: at.dy - box / 2,
      width: box,
      height: box,
      child: Opacity(
        opacity: dim ? 0.22 : 1,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hoverId = id),
          onExit: (_) {
            if (_hoverId == id) setState(() => _hoverId = null);
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              widget.onMarkerTap?.call(id);
              setState(() => _popupId = _popupId == id ? null : id);
            },
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: [
                if (live)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: RepaintBoundary(
                        child: CustomPaint(painter: _Breathe(_breathe, color)),
                      ),
                    ),
                  ),
                dot,
                if (named)
                  Positioned(
                    left: box / 2 + 11,
                    top: (box - 18) / 2,
                    height: 18,
                    child: IgnorePointer(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7),
                        decoration: BoxDecoration(
                          color: const Color(0xD1121110),
                          borderRadius: BorderRadius.circular(9),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          label,
                          maxLines: 1,
                          softWrap: false,
                          style: const TextStyle(
                              color: Color(0xFFF2F0EE),
                              fontSize: 10.5,
                              height: 1.3,
                              letterSpacing: 0.3,
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Heard this recently: the breathing ring (the portal's 900 s).
  static const int _liveS = 900;

  /// From this zoom every callsign is shown (the portal's `z>=12`).
  static const double _namedZoom = 12;

  Color _markerColor(dynamic raw) {
    if (raw is String && raw.isNotEmpty) {
      var s = raw.replaceAll('#', '');
      if (s.length == 6) s = 'FF$s';
      final v = int.tryParse(s, radix: 16);
      if (v != null) return Color(v);
      switch (raw.toLowerCase()) {
        case 'red':
          return const Color(0xFFE53935);
        case 'green':
          return const Color(0xFF43A047);
        case 'blue':
          return const Color(0xFF1E88E5);
        case 'orange':
          return const Color(0xFFFB8C00);
      }
    }
    return const Color(0xFFE53935);
  }

  void _syncViewport() {
    final size = _viewSize;
    final lat = _latAt(size.height / 2);
    final lon = _lonAt(size.width / 2);
    widget.onViewportChanged(lat, lon, _zoom);
  }

  /// One whole zoom step in or out around [focus] (the centre by default),
  /// eased. Steps pressed while one is still easing add up.
  void _zoomBy(int delta, [Offset? focus]) {
    final size = _viewSize;
    final from = _ease.isAnimating ? _eZ1 : tiles.viewZoom(_view);
    final target = (from.round() + delta)
        .clamp(widget.minZoom, widget.maxZoom)
        .toDouble();
    if (target == tiles.viewZoom(_view) && !_ease.isAnimating) return;
    _easeTo(target,
        focus ?? (_ease.isAnimating ? _eTo : size.center(Offset.zero)));
  }

  void _onScaleStart(ScaleStartDetails d, double w, double h) {
    _ease.stop();
    _popupId = null; // any drag dismisses an open marker popup
    _circleDrag = null;
    if (d.pointerCount >= 2) _gPinched = true;
    // One finger on the coverage circle: the edge band resizes it, anywhere
    // else inside moves it (relative to the grab, so it doesn't jump). When
    // the circle engulfs the whole view it's not manipulable, so the drag
    // pans the map.
    // A map for placing (placeOnTap) has no circle to grab: one finger pans.
    final c = !widget.placeOnTap &&
            d.pointerCount == 1 &&
            !_circleEngulfsView(w, h)
        ? _circleCenterPx()
        : null;
    if (c != null) {
      final dist = (d.localFocalPoint - c).distance;
      final rPx = _radiusPx(_dragRadiusKm ?? widget.radiusKm!);
      if ((dist - rPx).abs() <= 16) {
        _circleDrag = 'resize';
        _dragRadiusKm = widget.radiusKm;
        return;
      }
      if (dist < rPx) {
        _circleDrag = 'move';
        _circleC0 = c;
        _dragStart = d.localFocalPoint;
        _dragCenterLat = widget.centerLat;
        _dragCenterLon = widget.centerLon;
        return;
      }
    }
    _gPoint = tiles.viewPoint(_view, d.localFocalPoint.dx, d.localFocalPoint.dy);
    _gZoom = tiles.viewZoom(_view);
    _gFocal = d.localFocalPoint;
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    if (_circleDrag == 'move') {
      // Move the centre by the same delta as the pointer (relative).
      final np = _circleC0! + (d.localFocalPoint - _dragStart!);
      setState(() {
        _dragCenterLon = _lonAt(np.dx);
        _dragCenterLat = _latAt(np.dy);
      });
      return;
    }
    if (_circleDrag == 'resize') {
      final c = _circleCenterPx()!;
      final dist = (d.localFocalPoint - c).distance;
      final lat = _dragCenterLat ?? widget.centerLat ?? widget.lat;
      final groundRes = cos(lat * pi / 180) * 2 * pi * 6378137 /
          (_tileSize * pow(2, _zoom) * _fs);
      final km = (dist * groundRes) / 1000.0;
      setState(() => _dragRadiusKm = km.clamp(1.0, 1000.0));
      return;
    }
    _gFocal = d.localFocalPoint;
    final z = _gZoom + log(d.scale) / ln2;
    setState(() => _setView(tiles.viewAt(_gPoint.$1, _gPoint.$2,
        _gFocal.dx, _gFocal.dy, z, widget.minZoom, widget.maxZoom)));
  }

  void _onScaleEnd(ScaleEndDetails d) {
    if (_circleDrag == 'move') {
      final la = _dragCenterLat, lo = _dragCenterLon;
      _circleDrag = null;
      setState(() {
        _dragCenterLat = null;
        _dragCenterLon = null;
      });
      if (la != null && lo != null) widget.onCenterChanged?.call(la, lo);
      return;
    }
    if (_circleDrag == 'resize') {
      final km = _dragRadiusKm;
      _circleDrag = null;
      setState(() => _dragRadiusKm = null);
      if (km != null) widget.onRadiusChanged?.call(km.roundToDouble());
      return;
    }
    // A finger lifted with another still down. The recogniser reports no
    // end when that last finger lifts without moving, so settle now; if it
    // does move, a new gesture starts from wherever the map is.
    if (d.pointerCount > 0) {
      _easeTo(tiles.viewZoom(_view).roundToDouble(), _gFocal);
      return;
    }
    final pinched = _gPinched;
    // A one-finger flick carries on a little; a pinch's release does not
    // (the fingers rarely leave together, and that is not a throw).
    var slide = Offset.zero;
    final v = d.velocity.pixelsPerSecond;
    if (!pinched && v.distance > 250) {
      slide = v * 0.22;
      if (slide.distance > 700) slide = slide / slide.distance * 700;
    }
    final z = tiles.viewZoom(_view);
    if (slide == Offset.zero && _fs == 1.0) {
      _syncViewport();
      return;
    }
    // Settle on a whole zoom, where the tiles are sharp.
    _easeTo(z.roundToDouble(), _gFocal, slide);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final w = constraints.maxWidth, h = constraints.maxHeight;
      _vw = w;
      // The world pixels on screen: more of them while a pinch draws the
      // tiles smaller, fewer while it draws them larger.
      final vw = w / _fs, vh = h / _fs;
      final tileXMin = (_pxX / _tileSize).floor();
      final tileYMin = (_pxY / _tileSize).floor();
      final tileXMax = ((_pxX + vw) / _tileSize).floor();
      final tileYMax = ((_pxY + vh) / _tileSize).floor();
      final maxTile = pow(2, _zoom).toInt() - 1;

      // The tiles of a {z}/{x}/{y} template; one that cannot be had shows
      // the map's ground.
      List<Widget> buildTiles(String template) {
        final out = <Widget>[];
        if (template.isEmpty) return out; // no tile source: background only
        for (var ty = tileYMin; ty <= tileYMax; ty++) {
          for (var tx = tileXMin; tx <= tileXMax; tx++) {
            final wrappedX =
                ((tx % (maxTile + 1)) + (maxTile + 1)) % (maxTile + 1);
            if (ty < 0 || ty > maxTile) continue;
            final url = template
                .replaceAll('{z}', '$_zoom')
                .replaceAll('{x}', '$wrappedX')
                .replaceAll('{y}', '$ty');
            out.add(Positioned(
              left: tx * _tileSize - _pxX,
              top: ty * _tileSize - _pxY,
              width: _tileSize,
              height: _tileSize,
              child: Image(
                image: tileImageProvider(url),
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (_, __, ___) => const SizedBox.shrink(),
              ),
            ));
          }
        }
        return out;
      }

      final baseTiles = buildTiles(widget.tileUrl);
      // The tiles, drawn at the pinch's scale, clipped to the map: tiles at
      // the edges reach past it, and a filter layer that let them paint there
      // covered whatever sat above the map (a screen's toolbar row). A double
      // tap on the map itself (not on a pin or a button) zooms in there.
      final tileLayer = Positioned.fill(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onDoubleTapDown: (d) => _doubleTapAt = d.localPosition,
          onDoubleTap: () => _zoomBy(1, _doubleTapAt),
          child: ClipRect(
            child: Container(
              color: kMapGround,
              child: Transform.scale(
                scale: _fs,
                alignment: Alignment.topLeft,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: baseTiles,
                ),
              ),
            ),
          ),
        ),
      );

      final centerLat = _latAt(h / 2);
      final centerLon = _lonAt(w / 2);

      final mapStack = GestureDetector(
        // A map for placing: a tap puts the circle there. On the others a
        // long press anywhere recentres the coverage circle on that spot (an
        // easier alternative to dragging the centre handle, especially on a
        // phone). Only active when there IS a circle.
        onTapUp: widget.placeOnTap && widget.onCenterChanged != null
            ? (d) {
                widget.onCenterChanged!
                    .call(_latAt(d.localPosition.dy), _lonAt(d.localPosition.dx));
              }
            : null,
        onLongPressStart: widget.placeOnTap ? null : (d) {
          if (widget.onCenterChanged == null || widget.radiusKm == null) return;
          final lat = _latAt(d.localPosition.dy);
          final lon = _lonAt(d.localPosition.dx);
          HapticFeedback.selectionClick();
          setState(() {
            _popupId = null;
            _circleDrag = null;
            _dragCenterLat = null;
            _dragCenterLon = null;
          });
          widget.onCenterChanged!.call(lat, lon);
        },
        // One recogniser for one finger and two: a pan is a scale of 1, so a
        // second finger joining a pan turns it into a pinch without a jump.
        // (Pan callbacks alone saw a pinch as a drag of whichever finger
        // moved last, and the map jumped between the two.)
        // Measured from where the fingers went DOWN, not from where the
        // gesture won the arena: with the default (start) the spread before
        // acceptance is lost, and a pinch from 80 px to 320 px zoomed by
        // one and a third levels instead of two.
        dragStartBehavior: DragStartBehavior.down,
        onScaleStart: (d) => _onScaleStart(d, w, h),
        onScaleUpdate: _onScaleUpdate,
        onScaleEnd: _onScaleEnd,
        child: Listener(
          // A touch on an empty map starts a fresh gesture: whether the last
          // one was a pinch no longer matters.
          onPointerDown: (_) {
            if (_down++ == 0) _gPinched = false;
          },
          onPointerUp: (_) => _down = max(0, _down - 1),
          onPointerCancel: (_) => _down = max(0, _down - 1),
          onPointerSignal: (event) {
            if (event is PointerScrollEvent) {
              final delta = event.scrollDelta.dy < 0 ? 1 : -1;
              _zoomBy(delta, event.localPosition);
            }
          },
          child: Stack(
            clipBehavior: Clip.hardEdge,
            children: [
              tileLayer,
              // Coverage radius circle (filter area). Centre + radius
              // honour an in-progress move/resize drag for live feedback.
              // Hidden when it engulfs the whole view (zoomed in past its
              // edge) so the map stays clear and pannable. Drawing only:
              // its drags are worked out from the touch position.
              if (widget.radiusKm != null &&
                  widget.centerLat != null &&
                  !_circleEngulfsView(w, h))
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _RadiusCirclePainter(
                        cx: _sx(_dragCenterLon ?? widget.centerLon!),
                        cy: _sy(_dragCenterLat ?? widget.centerLat!),
                        radiusPx: _radiusPx(_dragRadiusKm ?? widget.radiusKm!),
                      ),
                    ),
                  ),
                ),
              // Marker pins (clustered when they would overlap).
              ..._clusterMarkers(w, h),
              // Highlighted "locate" target — a pulsing reticle on top.
              ..._buildHighlight(w, h),
              // Info popup for a tapped marker.
              ..._buildMarkerPopup(w, h),
              // Full-screen toggle in the bottom-RIGHT corner. The coordinates
              // sit bottom-left and the zoom control is higher up, so this
              // corner is clear; when the geo-chat FAB is showing (plain map,
              // chat minimised) we shift left of it so they don't overlap.
              // Not over a drawer: the drawer's map is the screen already.
              if (widget.onExpand != null && widget.bottomInset == 0)
                Positioned(
                  right: (widget.embedChat && !_chatVisible) ? 64 : 12,
                  bottom: 12 + widget.bottomInset,
                  child: _mapIconButton(
                    icon: widget.isFullscreen
                        ? Icons.fullscreen_exit
                        : Icons.fullscreen,
                    tooltip: tr(widget.isFullscreen
                        ? 'wapp_host.maps.exit_fullscreen'
                        : 'wapp_host.maps.fullscreen'),
                    onTap: widget.onExpand!,
                  ),
                ),
              // Search bar
              if (widget.showSearch)
              Positioned(
                top: 12,
                left: 12,
                right: 12,
                child: Column(
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        color: const Color(0xF0161b22),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: const Color(0xFF30363d)),
                      ),
                      child: Row(
                        children: [
                          const Padding(
                            padding: EdgeInsets.only(left: 12),
                            child: Icon(Icons.search, size: 18, color: Color(0xFF8b949e)),
                          ),
                          Expanded(
                            child: TextField(
                              controller: _searchController,
                              focusNode: _searchFocus,
                              style: const TextStyle(fontSize: 13, color: Color(0xFFe6edf3)),
                              decoration: InputDecoration(
                                hintText: tr('wapp_host.maps.search_hint'),
                                hintStyle: const TextStyle(color: Color(0xFF8b949e), fontSize: 13),
                                border: InputBorder.none,
                                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                                isDense: true,
                              ),
                              onChanged: (v) {
                                _debounce?.cancel();
                                _debounce = Timer(const Duration(milliseconds: 400), () => _doSearch(v));
                              },
                              onSubmitted: _doSearch,
                            ),
                          ),
                          if (_searching)
                            const Padding(
                              padding: EdgeInsets.only(right: 10),
                              child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                            )
                          else if (_searchController.text.isNotEmpty)
                            IconButton(
                              icon: const Icon(Icons.close, size: 16, color: Color(0xFF8b949e)),
                              onPressed: () {
                                _searchController.clear();
                                setState(() => _searchResults = null);
                              },
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                            ),
                        ],
                      ),
                    ),
                    if (_searchResults != null && _searchResults!.isNotEmpty)
                      Container(
                        margin: const EdgeInsets.only(top: 4),
                        constraints: const BoxConstraints(maxHeight: 240),
                        decoration: BoxDecoration(
                          color: const Color(0xF0161b22),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0xFF30363d)),
                        ),
                        child: ListView.separated(
                          shrinkWrap: true,
                          padding: EdgeInsets.zero,
                          itemCount: _searchResults!.length,
                          separatorBuilder: (_, __) => const Divider(height: 1, color: Color(0xFF30363d)),
                          itemBuilder: (context, i) {
                            final r = _searchResults![i];
                            return InkWell(
                              onTap: () => _goToResult(r),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      r.name.length > 80 ? '${r.name.substring(0, 80)}...' : r.name,
                                      style: const TextStyle(fontSize: 12, color: Color(0xFFe6edf3)),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    Text(
                                      '${r.lat.toStringAsFixed(5)}, ${r.lon.toStringAsFixed(5)}',
                                      style: const TextStyle(fontSize: 10, fontFamily: 'monospace', color: Color(0xFF8b949e)),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    if (_searchResults != null && _searchResults!.isEmpty && !_searching)
                      Container(
                        margin: const EdgeInsets.only(top: 4),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xF0161b22),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0xFF30363d)),
                        ),
                        child: Text(tr('wapp_host.maps.no_results'), style: const TextStyle(fontSize: 12, color: Color(0xFF8b949e))),
                      ),
                  ],
                ),
              ),
              // Zoom controls. Portrait/phone: bottom-right, above the chat
              // FAB \u2014 where phone-map users expect them. Landscape: left,
              // vertically centred so they stay clear of the right-side chat
              // panel.
              if (widget.controlsTop)
                Positioned(right: 12, top: 12, child: _withExtra(_buildZoomControl()))
              else if (w < 600 && widget.bottomInset > 0)
                // Over a drawer: just above its edge, moving with it, gone
                // when it covers the map.
                if (widget.bottomInset < h - 150)
                  Positioned(right: 12, bottom: widget.bottomInset + 14, child: _withExtra(_buildZoomControl()))
                else
                  const SizedBox.shrink()
              else if (w < 600)
                Positioned(right: 12, bottom: 84, child: _withExtra(_buildZoomControl()))
              else
                Positioned(
                  left: 12,
                  top: h / 2 - 44,
                  child: _withExtra(_buildZoomControl()),
                ),
              // Coordinates — always bottom-left, leaving the bottom-right
              // corner for the full-screen toggle in both orientations. Not
              // over a drawer: a map of places has no use for them there.
              if (widget.bottomInset == 0 && widget.showCoords)
              Positioned(
                left: 12,
                bottom: 12,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '${centerLat.toStringAsFixed(5)}, ${centerLon.toStringAsFixed(5)} z$_zoom',
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                      color: Color(0xFF8b949e),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );

      // The geo-chat overlay sits OUTSIDE the map's GestureDetector/Listener
      // so drags and the mouse wheel over it drive the chat (scroll/compose),
      // never the map underneath.
      return Stack(
        clipBehavior: Clip.hardEdge,
        children: [
          Positioned.fill(child: mapStack),
          if (widget.onChatSend != null) ...[
            ..._buildChatOverlay(w, h),
            if (widget.tileUrl.isNotEmpty) Positioned(top: 12, left: 12, child: _mapStatusPill()),
          ]
          // A map without chat still shows its status pills (a count, an
          // "Updated" time), at the top, under the search bar if any, and
          // under them what the map itself is doing.
          else
            Positioned(
                top: widget.showSearch ? 64 : 12,
                left: 12,
                right: 12,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.filter.isNotEmpty) _filterBar(),
                    if (widget.filter.isNotEmpty && widget.status.isNotEmpty) const SizedBox(height: 6),
                    if (widget.status.isNotEmpty) _statusPills(),
                    if (widget.tileUrl.isNotEmpty) _mapStatusPill(),
                  ],
                )),
        ],
      );
    });
  }

  Widget _withExtra(Widget zoom) => widget.extraControl == null
      ? zoom
      : Column(mainAxisSize: MainAxisSize.min, children: [widget.extraControl!, const SizedBox(height: 10), zoom]);

  /// A single unified zoom control (+ over −, split by a divider) — the
  /// familiar map widget, with a rounded translucent body and a shadow.
  Widget _buildZoomControl() {
    final hasLocate = widget.onUseMyLocation != null;
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xF0161b22),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF30363d)),
        boxShadow: const [
          BoxShadow(color: Colors.black54, blurRadius: 6, offset: Offset(0, 2)),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // "Centre on my location" — fetch the GPS fix and move the circle.
          if (hasLocate) ...[
            _locateBtn(
                radius: const BorderRadius.vertical(top: Radius.circular(10))),
            Container(width: 30, height: 1, color: const Color(0xFF30363d)),
          ],
          _zoomBtn(Icons.add, () => _zoomBy(1),
              radius: hasLocate
                  ? BorderRadius.zero
                  : const BorderRadius.vertical(top: Radius.circular(10))),
          Container(width: 30, height: 1, color: const Color(0xFF30363d)),
          _zoomBtn(Icons.remove, () => _zoomBy(-1),
              radius: const BorderRadius.vertical(bottom: Radius.circular(10))),
        ],
      ),
    );
  }

  /// The "centre on my GPS location" button (top of the zoom control). Shows a
  /// spinner while acquiring a fix, and a snackbar if it can't get one.
  Widget _locateBtn({required BorderRadius radius}) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: radius,
        onTap: _locating ? null : _useMyLocation,
        child: SizedBox(
          width: 42,
          height: 40,
          child: Center(
            child: _locating
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Color(0xFFE6EDF3)),
                  )
                : const Icon(Icons.my_location,
                    size: 20, color: Color(0xFFE6EDF3)),
          ),
        ),
      ),
    );
  }

  Future<void> _useMyLocation() async {
    final cb = widget.onUseMyLocation;
    if (cb == null || _locating) return;
    setState(() => _locating = true);
    bool ok = false;
    try {
      ok = await cb();
    } finally {
      if (mounted) setState(() => _locating = false);
    }
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(tr('wapp_host.maps.no_location')),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  Widget _zoomBtn(IconData icon, VoidCallback onTap,
      {required BorderRadius radius}) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: radius,
        onTap: onTap,
        child: SizedBox(
          width: 42,
          height: 40,
          child: Center(
            child: Icon(icon, size: 20, color: const Color(0xFFE6EDF3)),
          ),
        ),
      ),
    );
  }
}

class _SearchResult {
  final String name;
  final String type;
  final double lat, lon;
  _SearchResult(this.name, this.type, this.lat, this.lon);
}

/// The legs of a fan: a thin line in the group's colour from the shared
/// point to each marker, and a small hub on the point (the portal's).
class _SpiderLegs extends CustomPainter {
  final Offset c;
  final List<Offset> feet;
  final Color color;
  final double t;
  _SpiderLegs(this.c, this.feet, this.color, this.t);

  @override
  void paint(Canvas canvas, Size size) {
    final leg = Paint()
      ..color = color.withAlpha(200)
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    for (final f in feet) {
      canvas.drawLine(c, f, leg);
    }
    canvas.drawCircle(c, 7, Paint()..color = color.withAlpha((77 * (1 - t * 0.4)).round()));
    canvas.drawCircle(c, 7, Paint()..color = color..style = PaintingStyle.stroke..strokeWidth = 1.5);
  }

  @override
  bool shouldRepaint(_SpiderLegs o) => o.c != c || o.feet != feet || o.color != color || o.t != t;
}

/// The portal's `mapbreathe`: a ring the dot's colour grows from the dot to
/// 2.8 times its size and fades, every 2.4 s.
class _Breathe extends CustomPainter {
  _Breathe(this.t, this.color) : super(repaint: t);
  final Animation<double> t;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final v = Curves.easeOut.transform(t.value);
    final k = 1 + 1.8 * v;
    canvas.drawCircle(
      size.center(Offset.zero),
      7 * k - k,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2 * k
        ..color = color.withValues(alpha: 0.8 * (1 - v)),
    );
  }

  @override
  bool shouldRepaint(_Breathe old) => old.color != color;
}
