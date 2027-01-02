/*
 * station_avatar: a station's picture, wherever a screen shows a callsign.
 *
 * One path for every screen: our own picture from the profile, anybody else's
 * from what they announced (XPRS.md 6.3.2, kept by XprsProfiles), the bytes
 * from the media archive, decoded at the size they are drawn at and never
 * larger (docs/performance.md 8.9, 8.14). No picture is the identicon, the
 * same one the station has always had, so nothing jumps while bytes arrive.
 *
 * Showing a callsign is what tells the core a picture is wanted: a stranger's
 * is fetched only while a screen is showing them, on a budget the core keeps.
 */
import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../services/media/media_fetch.dart';
import '../services/xprs/xprs_profiles.dart';
import '../util/media_ref.dart';
import '../wapp/geoui/widgets/generated_avatar.dart';
import 'profile_service.dart';
import '../util/observable_listenable.dart';

/// Decoded-once bytes per picture. A picture is about eight kilobytes and a
/// list shows a few dozen, so the archive is read once per picture rather than
/// once per row per frame.
final LinkedHashMap<String, Uint8List> _bytesBySha = LinkedHashMap();

/// Pictures not held when last asked, and when (ms).
final LinkedHashMap<String, int> _missedAt = LinkedHashMap();
const int _missFor = 20000;

StreamSubscription<MediaEvent>? _arrivals;

/// The last [_bytesOf] asked the store and found nothing.
bool _freshMiss = false;

/// The bytes of a held picture, read once (see [_bytesBySha]).
Uint8List? stationPictureBytes(String sha) => _bytesOf(sha);

Uint8List? _bytesOf(String sha) {
  _freshMiss = false;
  final hit = _bytesBySha.remove(sha);
  if (hit != null) {
    _bytesBySha[sha] = hit;
    return hit;
  }
  // A picture not held is asked of the archive again only after
  // [_missFor]: a row drawn without one read the store on the isolate that
  // draws at every redraw of its list (performance.md 8.36).
  // A picture that lands is asked for at the next redraw, not after the wait.
  _arrivals ??= MediaFetch.instance.events.listen((e) {
    if (e.state == MediaState.ready) _missedAt.remove(e.sha);
  });
  final now = DateTime.now().millisecondsSinceEpoch;
  final missed = _missedAt[sha];
  if (missed != null && now - missed < _missFor) return null;
  final b = MediaFetch.instance.archive?.call()?.get(sha);
  if (b == null || b.isEmpty) {
    _freshMiss = true;
    _missedAt[sha] = now;
    if (_missedAt.length > 256) _missedAt.remove(_missedAt.keys.first);
    return null;
  }
  _missedAt.remove(sha);
  _bytesBySha[sha] = b;
  if (_bytesBySha.length > 128) _bytesBySha.remove(_bytesBySha.keys.first);
  return b;
}

String _base(String call) {
  final c = call.trim().toUpperCase();
  final dash = c.indexOf('-');
  return dash < 0 ? c : c.substring(0, dash);
}

/// Our own callsign, by either of its names (XPRS.md 6.4.1).
bool isOwnCallsign(String call) {
  final p = ProfileService.instance.activeProfile;
  if (p == null) return false;
  final c = _base(call);
  return c.isNotEmpty &&
      (c == _base(p.wireCallsign) || c == _base(p.callsign));
}

/// The picture of [call], as a reference, or null when it has none known.
/// [later]: for a list, which is drawn again when a picture is found
/// ([XprsProfiles.pictureSeen]).
MediaRef? stationPictureRef(String call, {bool later = false}) {
  if (isOwnCallsign(call)) {
    return MediaRef.parse(ProfileService.instance.activeProfile?.avatar ?? '');
  }
  final profiles = XprsProfiles.instance;
  return later ? profiles.pictureSeen(call) : profiles.pictureFor(call);
}

/// The bytes of [call]'s picture, or null when none is here yet (asked for,
/// as [stationAvatarImage] does) or it is too big to hand around (a
/// notification's icon).
Uint8List? stationPictureOf(String call, {int maxBytes = 512 * 1024}) {
  final ref = stationPictureRef(call);
  if (ref == null) return null;
  final bytes = _bytesOf(ref.sha256);
  if (bytes == null) {
    if (!isOwnCallsign(call) && _freshMiss) {
      XprsProfiles.instance.wantPicture(call);
    }
    return null;
  }
  return bytes.length > maxBytes ? null : bytes;
}

/// The picture of [call] decoded at [px] pixels, or null when it has none
/// here yet. Asks for a stranger's picture when [want] (a screen showing it).
/// [later] as [stationPictureRef] has it.
ImageProvider? stationAvatarImage(String call,
    {int px = 128, bool want = true, bool later = false}) {
  final ref = stationPictureRef(call, later: later);
  if (ref == null) return null;
  final bytes = _bytesOf(ref.sha256);
  if (bytes == null) {
    // Asked again only when the store was asked again (see [_bytesOf]).
    if (want && !isOwnCallsign(call) && _freshMiss) {
      XprsProfiles.instance.wantPicture(call);
    }
    return null;
  }
  return ResizeImage(MemoryImage(bytes),
      width: px, height: px, allowUpscaling: false);
}

/// A round picture for [callsign], or [fallback] (the identicon by default).
class StationAvatar extends StatelessWidget {
  final String callsign;
  final double size;
  final Widget? fallback;

  const StationAvatar(
      {super.key, required this.callsign, this.size = 40, this.fallback});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: XprsProfiles.instance.revision.listenable,
      builder: (context, _, _) => ValueListenableBuilder<int>(
        valueListenable: ProfileService.instance.revision.listenable,
        builder: (context, _, _) {
          final dpr = MediaQuery.maybeOf(context)?.devicePixelRatio ?? 2.0;
          final img =
              stationAvatarImage(callsign, px: (size * dpr).ceil(), later: true);
          final fb = fallback ?? GeneratedAvatar(seed: callsign, size: size);
          if (img == null) return fb;
          return ClipOval(
            child: Image(
              image: img,
              width: size,
              height: size,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => fb,
            ),
          );
        },
      ),
    );
  }
}
