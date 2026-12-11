// The owner makes and changes the chat rooms and forum categories this
// device's own station hosts, from a wapp (the Homepage wapp's Forum and
// Chat tabs). The station already has the whole API for it, the same one its
// web page's Administration uses (`POST /api/rooms`, API-HTTP.md); this asks
// it as the owner, through the station's own visitor session, exactly as
// `StationShare` does for photo and file rooms. Nothing new on the wire.
//
// A wapp sends `{"type":"station.room","action":"create","kind":"forum",
// "name":…,"about":…,"visibility":"public"}`, or `rename` with `room`,
// `name` and `about`. What changed reaches every wapp on `core.station`;
// the wapp reads the rooms again with `hal_station_read {"get":"offers"}`.
import 'dart:convert';
import 'dart:typed_data';

import 'package:xprs_core/src/services/station/station_browse.dart';
import 'package:xprs_core/src/services/station/station_host.dart';

import '../services/log_service.dart';
import '../services/receive/core_state.dart';

/// The kinds a wapp may make here: talk, not files (files have
/// `station.share`, which also fills the room).
const Set<String> kStationRoomKinds = {'chat', 'forum'};

/// Do [action] (`create` or `rename`) on this device's own station. Returns
/// the room's callsign on success, '' when the station refused.
Future<String> stationRoomAct(Map<String, dynamic> data) async {
  final action = '${data['action'] ?? ''}';
  final v = StationHost.instance.own();
  final s = await v?.session();
  if (v == null || s == null || !await StationHost.instance.ensureOwner()) {
    LogService.instance.add('station: room $action refused (not the owner yet)');
    return '';
  }
  String clean(Object? x, int max) {
    final t = '${x ?? ''}'.replaceAll(RegExp(r'\s+'), ' ').trim();
    return t.length > max ? t.substring(0, max) : t;
  }

  final body = <String, Object?>{'session': s};
  switch (action) {
    case 'create':
      final kind = '${data['kind'] ?? ''}';
      final name = clean(data['name'], 32);
      if (!kStationRoomKinds.contains(kind) || name.isEmpty) return '';
      final private = data['visibility'] == 'private';
      body.addAll({
        'action': 'create',
        'kind': kind,
        'name': name,
        'about': clean(data['about'], 120),
        'visibility': private ? 'private' : 'public',
        'posting': private ? 'members' : 'anyone',
      });
    case 'rename':
      final room = clean(data['room'], 16).toUpperCase();
      final name = clean(data['name'], 32);
      if (!room.startsWith('X5') || name.isEmpty) return '';
      body.addAll({
        'action': 'update',
        'call': room,
        'name': name,
        if (data['about'] != null) 'about': clean(data['about'], 120),
      });
    default:
      return '';
  }
  final r = await v.call('POST', '/api/rooms', const {},
      Uint8List.fromList(utf8.encode(jsonEncode(body))));
  final ok = r != null && r.ok;
  final room = ok
      ? '${r.json['room'] ?? (action == 'rename' ? body['call'] : '')}'
      : '';
  LogService.instance
      .add('station: room $action ${ok ? 'done' : 'refused (${r?.status})'}');
  StationBrowse.instance.forget(v.station);
  CoreState.instance.changed(CoreState.station);
  return room;
}
