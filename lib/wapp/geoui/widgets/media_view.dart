/* XPRS · GeoUI media widgets (XPRS.md section 16 media references)
 *
 * Reusable, wapp-agnostic rendering for `file:<sha256>.<ext>` tokens:
 *
 *   MediaThumbnail — a compact preview card for one token, resolved against
 *     the device's shared MediaArchive. Shows the stored screenshot (or
 *     decodes the image bytes directly), a play overlay for video/audio, or
 *     a file chip for generic attachments / unknown hashes. Tapping opens
 *     MediaViewerPage.
 *
 *   MediaViewerPage — the full-size view: pinch-zoom image, a native video
 *     player through the `media.video` capability when a backend + the
 *     mediapack wapp are present (graceful fallback otherwise), and a
 *     details card for everything else.
 *
 * Any wapp using the generic chat widgets gets these for free — the host
 * spots the tokens in message text (media_ref.dart) and renders them here.
 * No transport: an unknown hash renders as a chip stating the media is not
 * in the local archive (fetching is future work, XPRS section 16.5).
 */

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, visibleForTesting;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show KeyDownEvent, KeyRepeatEvent, LogicalKeyboardKey;

import '../../../profile/storage_paths.dart';
import '../../../services/preferences_service.dart';
import '../../../services/i18n/core_i18n.dart';
import '../../../services/i18n/format.dart';
import '../../../services/media/media_fetch.dart';
import '../../../services/media/media_ref_index.dart'
    show MediaAttachment, MediaRefInfo;
import '../../../services/xprs/xprs_inline_file.dart' show kInlineMaxBytes;
import '../../../services/reticulum/rns_service.dart';
import '../../../util/media_archive.dart';
import '../../../util/media_ref.dart';
import '../../shared_media_fetch.dart' show resolveSharedMedia;
import '../../native/inline_video_player.dart';
import '../../native/wasm_video_player.dart';
import 'media_gallery.dart';

/// The device's shared media archive (devices/&lt;id&gt;/data/media.zx),
/// or null when storage isn't ready (e.g. web).
MediaArchive? sharedMediaArchive() {
  final test = debugSharedMediaArchive;
  if (test != null) return test;
  if (kIsWeb) return null;
  final prefs = PreferencesService.instanceSync;
  if (prefs == null) return null;
  return MediaArchive.forDirectory(wappsDataStorage(prefs).getAbsolutePath(''));
}

/// A test's store in place of the device's.
@visibleForTesting
MediaArchive? debugSharedMediaArchive;

/// The box a picture gets in a chat bubble, as Telegram lays one out: the
/// bubble's width for an ordinary picture, its own shape kept; a tall one is
/// held to [maxW] x 1.15 in height (what Telegram on Android shows of a
/// tall picture) and narrows to keep its shape, down to [minW]; a wide one
/// keeps at least [minH] of height. Past those limits the picture is cut to
/// the box (cover), so a screenshot or a panorama never fills the screen.
Size chatPictureBox(double aspect,
    {required double maxW, double minW = 150, double minH = 100}) {
  if (aspect <= 0 || !aspect.isFinite) return Size(maxW, maxW * 0.75);
  final maxH = maxW * 1.15;
  var w = maxW, h = maxW / aspect;
  if (h > maxH) {
    h = maxH;
    w = (h * aspect).clamp(minW, maxW);
  }
  if (h < minH) h = minH;
  return Size(w, h);
}

/// Compact preview card for one media token inside a chat bubble. While the
/// bytes aren't in the local archive yet it shows a "looking on the network"
/// spinner (a fetch was triggered by the chat for incoming media) and swaps to
/// the image the moment it arrives. Falls back to "not available" only after a
/// long wait with no result.
class MediaThumbnail extends StatefulWidget {
  final MediaRef ref;
  /// Size in bytes from the message's `sz:` hint (so we can show it and decide
  /// whether to auto-download). Null when the sender didn't include it.
  final int? size;
  /// Sender callsign — lets a tap-to-download fetch directly from them over RNS.
  final String? from;
  /// Never auto-download — always show a size + tap-to-download card until the
  /// user taps. Used on the Activity feed, where posts can carry large media the
  /// user should choose to fetch.
  final bool tapOnly;

  /// With [tapOnly], still fetch on sight a file the packet lane carries
  /// (XPRS.md 7.7.7: "a file the packet lane can carry, previews included,
  /// may be fetched on sight"). A status picture is a preview of known size;
  /// the original behind it still waits for a tap.
  final bool fetchSmallOnSight;

  /// Draw the size badge on the thumbnail. On a chat/download tile it tells you
  /// how big a fetch will be; on a listing poster it is noise, so the gallery
  /// turns it off.
  final bool showSize;
  /// A tiny PNG preview embedded with the post (`tn:` token). When the full file
  /// isn't local yet, this is shown as the thumbnail so the user sees a preview
  /// WITHOUT downloading; tapping fetches the full-resolution media.
  final Uint8List? inlineThumb;

  /// A picture that is here is shown whole, at its own shape, up to the
  /// bubble's width, with no size badge: what a chat app does (Telegram,
  /// WhatsApp). Off, it is cropped to the fixed tile a gallery lines up.
  final bool wholePicture;
  const MediaThumbnail(
      {super.key,
      required this.ref,
      this.size,
      this.from,
      this.tapOnly = false,
      this.fetchSmallOnSight = false,
      this.showSize = true,
      this.inlineThumb,
      this.wholePicture = false});

  @override
  State<MediaThumbnail> createState() => _MediaThumbnailState();
}

class _MediaThumbnailState extends State<MediaThumbnail> {
  static const double _w = 200, _h = 140;
  /// Width a chat picture is decoded at ([wholePicture]): sharp at the
  /// largest box on a dense screen, never the full camera image.
  static const int _decodeW = 960;

  /// Width / height of each chat picture, by file, learned from its decode
  /// (the archive does not keep dimensions). Bounded, oldest out.
  static final Map<String, double> _aspects = {};
  ImageStream? _aspectStream;
  ImageStreamListener? _aspectListener;

  void _learnAspect(ImageProvider provider) {
    if (_aspectStream != null) return;
    final sha = ref.sha256;
    final stream = provider.resolve(ImageConfiguration.empty);
    late final ImageStreamListener l;
    l = ImageStreamListener((info, _) {
      final w = info.image.width, h = info.image.height;
      if (w > 0 && h > 0) {
        if (_aspects.length >= 500) _aspects.remove(_aspects.keys.first);
        _aspects[sha] = w / h;
      }
      stream.removeListener(l);
      _aspectStream = null;
      if (mounted) setState(() {});
    }, onError: (_, __) {
      stream.removeListener(l);
      _aspectStream = null;
    });
    _aspectStream = stream;
    _aspectListener = l;
    stream.addListener(l);
  }
  // Try actively for 5 minutes, then back off. A thumbnail whose bytes can't be
  // found (the seeder is gone) stops spinning and waits — auto-retrying at most
  // once a day, or immediately when the user taps the retry button. The attempt
  // window is tracked per file hash and shared across every bubble + survives
  // re-renders, so a chat tick (or scrolling the message back into view) doesn't
  // restart the spinner. This is what keeps the icon from rotating forever.
  static const int _windowSec = 300; // active attempt window (5 min)
  static const int _findSec = 60; // give up finding a peer after 1 min (no bytes)
  static const int _cooldownMs = 24 * 60 * 60 * 1000; // auto-retry once a day
  static final Map<String, int> _windowStartMs = {}; // sha256 -> window start ms

  // True once the attempt window ended without ever receiving a byte — i.e. no
  // peer holding this file was reachable. Drives a clear "no peers" card.
  bool _findFailed = false;
  // Highest received-byte count seen + when it last increased (transfer-stall
  // detection: a started transfer that stops making progress is abandoned).
  int _lastReceived = 0;
  int _lastByteMs = 0;

  MediaRef get ref => widget.ref;
  /// Watching an attempt: the file's MediaFetch events (arrival, and bytes
  /// moving on any lane) and the moments a new holder may be reachable.
  final List<StreamSubscription<Object?>> _watch = [];

  /// One-shot: the peer-find deadline, then the stall deadline.
  Timer? _giveUp;
  bool get _watching => _watch.isNotEmpty;
  bool _requested = false; // a tap-to-download was triggered
  bool _playing = false; // video tapped → playing embedded in the stream
  // An explicit Play tap on a clip that wasn't local yet: start playback the
  // moment the download completes (single-tap UX). Never set by auto-fetch.
  bool _playWhenReady = false;

  /// Bump when the poster-generation algorithm improves so already-thumbnailed
  /// videos regenerate once with the better picker. v4: the player wapp
  /// gained HEVC/H.265 + AV1 decoders, so clips whose poster generation
  /// failed under v3 (typically phone videos) get one retry.
  static const int _thumbAlgoVersion = 4;

  /// sha256 of videos we've tried to thumbnail THIS session (the frequently
  /// rebuilt widget must only kick off one decode per clip).
  static final Set<String> _thumbTried = {};

  /// sha256 of videos whose poster was generated at [_thumbAlgoVersion],
  /// persisted across launches so we neither regenerate every session nor
  /// leave old first-frame posters in place. Loaded once, lazily.
  static Set<String>? _thumbDone;
  static Future<void>? _thumbLoad;

  static Future<void> _loadThumbDone() {
    if (_thumbDone != null) return Future<void>.value();
    return _thumbLoad ??= () async {
      try {
        final j = await activeProfileRoot().readJson('video_thumbs.json');
        _thumbDone = (j != null && (j['algo'] as int?) == _thumbAlgoVersion)
            ? {for (final s in (j['shas'] as List? ?? const [])) s.toString()}
            : <String>{};
      } catch (_) {
        _thumbDone = <String>{};
      }
    }();
  }

  static Future<void> _persistThumbDone() async {
    try {
      await activeProfileRoot().writeJson('video_thumbs.json',
          {'algo': _thumbAlgoVersion, 'shas': _thumbDone!.toList()});
    } catch (_) {}
  }

  /// Generate an attractive poster (best of the first frames) for a video and
  /// persist it as the archive screenshot (reused forever), then refresh to
  /// show it. Upgrades older first-frame posters too (via [_thumbAlgoVersion]).
  Future<void> _ensureVideoThumb(MediaArchive archive) async {
    final sha = ref.sha256;
    if (_thumbTried.contains(sha)) return;
    await _loadThumbDone();
    if (_thumbDone!.contains(sha)) return; // already at the current algo
    final bytes = archive.get(sha);
    if (bytes == null) return; // bytes not local yet — nothing to decode
    _thumbTried.add(sha);
    final png = await WasmVideoThumbnailer.generate(bytes, ref.ext);
    _thumbDone!.add(sha); // record even on failure so we don't retry forever
    unawaited(_persistThumbDone());
    if (png != null) {
      archive.setScreenshot(sha, png);
      if (mounted) setState(() => _preview = null); // re-read the new poster
    }
  }
  int get _nowMs => DateTime.now().millisecondsSinceEpoch;
  // Decoded-once preview bytes: cached so parent rebuilds (the chat re-renders
  // every tick) reuse the SAME Uint8List → MemoryImage cache hit, no re-decode,
  // no flicker.
  Uint8List? _preview;

  /// The size the sender announced: the hint the caller passed, else the one
  /// the core recorded from the packet's `size:` field. Read once per file, in
  /// initState, never per build (a store read per frame is performance.md 8.7).
  int? _size;

  void _readSize() =>
      _size = widget.size ?? MediaFetch.instance.describe(ref.sha256)?.size;

  bool get _tapOnly =>
      widget.tapOnly &&
      !(widget.fetchSmallOnSight && _size != null && _size! <= kInlineMaxBytes);

  /// True when the file is over the auto-download threshold (or auto-download is
  /// off) — it waits for an explicit tap instead of fetching automatically.
  bool get _tooLargeForAuto {
    final maxMb = PreferencesService.instanceSync?.mediaAutoMaxMb ?? 10;
    if (maxMb <= 0) return true; // auto-download disabled
    final sz = _size;
    return sz != null && sz > maxMb * 1024 * 1024;
  }

  @override
  void initState() {
    super.initState();
    _readSize();
    final a = sharedMediaArchive();
    final have = a != null && a.getMeta(ref.sha256) != null;
    // Auto-fetching (small/unknown size) → run/resume an attempt window. Large
    // files — and anything in tap-only mode (Activity) — wait for an explicit
    // tap (download chip; no auto window).
    // Not here, and a connector on this device brought it (Telegram's
    // archive): offered for a tap, which fetches it again from there.
    _byConnector = !have && MediaFetch.instance.fromConnector(ref.sha256);
    if (!have && !_tooLargeForAuto && !_tapOnly && !_byConnector) {
      _maybeBeginWindow();
    }
    _resolveOriginal();
  }

  bool _byConnector = false;

  // ---- The original behind a carried preview (XPRS.md 7.7.7) -----------
  //
  // A large picture travels as a small preview the message carries, and a
  // `t:file r:` names the original. The preview is what crosses any lane at
  // once; it is not what a person should be left looking at. A chat bubble
  // ([MediaThumbnail.wholePicture]) therefore draws the original as soon as
  // this device holds it (the sender always does), and asks for it through
  // the one door; the core decides whether a lane may carry it unasked.

  /// The original the companion named, when it is a picture. Read once per
  /// file and again when the core says it was just named, never per build.
  MediaRefInfo? _orig;
  MediaRef? _origRef;
  StreamSubscription<MediaEvent>? _origWatch;

  /// The original is on this device. Looked up when it is named and when
  /// its fetch moves, never per build (performance.md 8.7).
  bool _origHeld = false;

  bool _hasOriginal() {
    final r = _origRef;
    return _origHeld =
        r != null && (sharedMediaArchive()?.has(r.sha256) ?? false);
  }

  /// What the bubble draws: the original once held, else what was carried.
  MediaRef get _shown => _origHeld ? _origRef! : ref;

  void _resolveOriginal() {
    unawaited(_origWatch?.cancel());
    _origWatch = null;
    _orig = null;
    _origRef = null;
    if (!widget.wholePicture || ref.kind != MediaKind.image) return;
    final o = MediaFetch.instance.originalOf(ref.sha256);
    final r = o == null ? null : MediaRef.parse('file:${o.sha}.${o.ext}');
    if (r != null && r.kind == MediaKind.image) {
      _orig = o;
      _origRef = r;
    }
    if (_hasOriginal()) {
      _preview = null; // the next build reads the original
      return;
    }
    // Told, not asked: under the preview's hash when its original is named
    // (MediaFetch.noteDescribed), under the original's as its bytes move.
    final mine = ref.sha256;
    _origWatch = MediaFetch.instance.events.listen((e) {
      if (!mounted) return;
      if (_origRef == null) {
        if (e.sha == mine) _resolveOriginal();
        if (_origRef != null) setState(() {});
        return;
      }
      if (e.sha != _origRef!.sha256) return;
      if (_hasOriginal()) {
        unawaited(_origWatch?.cancel());
        _origWatch = null;
        _preview = null; // the next build reads the original
      }
      setState(() {});
    });
    final want = _origRef;
    if (want != null) {
      // Not a tap: within the operator's ceiling and never over a shared
      // radio (MediaFetch.decide). Opening the viewer is the tap.
      unawaited(MediaFetch.instance
          .want(want, from: o?.from ?? widget.from, size: o?.size)
          .catchError((_) => false));
    }
  }

  /// A small mark on a preview whose original is not here: its progress
  /// while it comes, else its size (a tap opens the viewer, which gets it).
  Widget? _originalMark() {
    final r = _origRef;
    if (r == null || _origHeld) return null;
    final p = MediaFetch.instance.progress(r.sha256);
    final size = _orig?.size ?? p.total;
    final coming =
        p.state == MediaState.seeking || p.state == MediaState.fetching;
    final String label;
    if (coming && p.received > 0 && size > 0) {
      label = '${(100 * p.received / size).clamp(0, 100).round()}%';
    } else if (size > 0) {
      label = formatBytes(size);
    } else {
      return null;
    }
    return Positioned(
      left: 6,
      bottom: 6,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: Colors.black.withAlpha(150),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (coming)
            const SizedBox(
                width: 10,
                height: 10,
                child: CircularProgressIndicator(
                    strokeWidth: 1.5, color: Colors.white))
          else
            const Icon(Icons.hd_outlined, size: 13, color: Colors.white),
          const SizedBox(width: 5),
          Text(label,
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600)),
        ]),
      ),
    );
  }

  @override
  void didUpdateWidget(covariant MediaThumbnail old) {
    super.didUpdateWidget(old);
    // If this State gets reused for a DIFFERENT file (list rebuilds can recycle
    // State objects when widgets lack a stable key), drop the cached preview and
    // playback so we don't render the previous file's image for the new ref.
    if (old.ref.sha256 != widget.ref.sha256) {
      _readSize();
      _preview = null;
      _playing = false;
      _playWhenReady = false;
      _requested = false;
      _stopWatch();
      final a = sharedMediaArchive();
      final have = a != null && a.getMeta(ref.sha256) != null;
      if (!have && !_tooLargeForAuto && !_tapOnly) _maybeBeginWindow();
      _resolveOriginal();
    }
  }

  /// Decide whether to (re)start the 5-minute attempt window for this file,
  /// honouring the once-a-day cooldown and resuming a window another bubble for
  /// the same file may already be running.
  void _maybeBeginWindow() {
    final start = _windowStartMs[ref.sha256];
    if (start == null || _nowMs - start >= _cooldownMs) {
      _beginWindow(); // never tried, or last try was over a day ago
    } else if (_nowMs - start < _windowSec * 1000) {
      _startWatch(); // a window is still active → resume watching (no re-fetch)
    }
    // else: window finished and still within the day cooldown → stay idle and
    // show the static "not available" card with its retry button (no spinner).
  }

  /// Start a fresh attempt: actively trigger a fetch and watch for arrival for
  /// the next 5 minutes. The spinner is shown during this window only.
  void _beginWindow() {
    _windowStartMs[ref.sha256] = _nowMs;
    _findFailed = false;
    _lastReceived = 0;
    _lastByteMs = _nowMs;
    // ignore: discarded_futures
    MediaFetch.instance.want(ref,
        from: widget.from, size: _size, userTapped: _requested);
    _startWatch();
  }

  void _startWatch() {
    _stopWatch();
    final sha = ref.sha256;
    _watch.add(MediaFetch.instance.events
        .where((e) => e.sha == sha)
        .listen((_) => _onMediaMoved()));
    // While no holder has answered, ask again when one may have become
    // reachable (the resolve is content-addressed and guarded, so a repeat
    // is harmless) — not on a clock.
    void rewant(void _) {
      if ((_progress()?.received ?? 0) > 0) return;
      // ignore: discarded_futures
      MediaFetch.instance.want(ref,
          from: widget.from, size: _size, userTapped: _requested);
    }

    _watch
      ..add(RnsService.instance.uplinkUps.listen(rewant))
      ..add(RnsService.instance.relayPeerFound.listen(rewant));
    _armGiveUp();
  }

  void _stopWatch() {
    for (final s in _watch) {
      unawaited(s.cancel());
    }
    _watch.clear();
    _giveUp?.cancel();
    _giveUp = null;
  }

  /// Arms the one-shot deadline: a minute from the window's start while no
  /// byte has come (peer-find phase), else five minutes after the last byte.
  void _armGiveUp() {
    _giveUp?.cancel();
    final start = _windowStartMs[ref.sha256] ?? _nowMs;
    final dueMs = _lastReceived <= 0
        ? start + _findSec * 1000
        : _lastByteMs + _windowSec * 1000;
    _giveUp = Timer(Duration(milliseconds: (dueMs - _nowMs).clamp(0, 1 << 31)),
        _onGiveUp);
  }

  void _onGiveUp() {
    // Bytes may have come in since the deadline was armed, without an event.
    final received = _progress()?.received ?? 0;
    if (received > _lastReceived) {
      _lastReceived = received;
      _lastByteMs = _nowMs;
      _armGiveUp();
      return;
    }
    // Peer-find phase over with no holder answering, or a transfer stalled
    // with no new bytes for 5 minutes: stop, and show the retry card.
    _stopWatch();
    _findFailed = true;
    if (mounted) setState(() {});
  }

  /// The file's fetch moved: it arrived, or bytes landed on some lane.
  void _onMediaMoved() {
    if (!mounted) return _stopWatch();
    final arch = sharedMediaArchive();
    if (arch != null && arch.getMeta(ref.sha256) != null) {
      _stopWatch(); // complete — the bytes are local now
      if (_playWhenReady) {
        _playWhenReady = false;
        _playing = true; // explicit Play tap → start playback on arrival
      }
      setState(() {});
      return;
    }
    final received = _progress()?.received ?? 0;
    if (received > _lastReceived) {
      final wasFinding = _lastReceived <= 0;
      _lastReceived = received;
      _lastByteMs = _nowMs; // bytes are still flowing
      if (wasFinding) _armGiveUp(); // now the stall deadline applies
    }
    setState(() {});
  }

  /// Current download progress (received bytes; total from the live transfer or,
  /// failing that, the message's `sz:` hint), or null if none yet.
  ({int received, int total})? _progress() {
    // Every lane, one reading: the packet lane's assembled bytes, the bulk
    // lane's .part, or an internet fetch. Before this it asked Reticulum only,
    // so a file arriving over Bluetooth or in chunks showed no progress at all
    // and the card gave up while the bytes were landing.
    final p = MediaFetch.instance.progress(ref.sha256);
    if (p.received <= 0) return null;
    final total = p.total > 0 ? p.total : (_size ?? 0);
    return (received: p.received, total: total);
  }

  /// Explicitly fetch a large file the user tapped to download.
  void _download() {
    if (_requested) return;
    _requested = true;
    _playWhenReady =
        ref.kind == MediaKind.video || ref.kind == MediaKind.audio;
    _beginWindow();
    if (mounted) setState(() {});
  }

  /// User tapped the retry icon on the "not available" card — start a new
  /// attempt window now (resets this file's once-a-day cooldown).
  void _retry() {
    _requested = true;
    _playWhenReady =
        ref.kind == MediaKind.video || ref.kind == MediaKind.audio;
    _beginWindow();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _stopWatch();
    unawaited(_origWatch?.cancel());
    final l = _aspectListener;
    if (l != null) _aspectStream?.removeListener(l);
    super.dispose();
  }

  String? get _sizeLabel =>
      _size == null ? null : formatBytes(_size!);

  /// A terse "received/total (pct)" label while the bytes stream in over
  /// Reticulum, or null when no transfer progress is available yet.
  // Two lines: a title (phase) + a subtitle (detail). While no bytes have
  // arrived we're still finding a holder (for up to a minute); once bytes
  // flow we show a live percentage + received/total.
  (String, String) _statusLines() {
    final p = _progress();
    final received = p?.received ?? 0;
    final total = p?.total ?? 0;
    if (received <= 0) {
      return (tr('geoui.media.looking'), tr('geoui.media.no_holder'));
    }
    if (total > 0) {
      final pct = ((received / total) * 100).clamp(0, 100).round();
      return (tr('geoui.media.downloading_pct', {'pct': pct}),
          '${formatBytes(received)} / ${formatBytes(total)}');
    }
    return (tr('geoui.media.downloading'), formatBytes(received));
  }

  // A two-line "finding / downloading" card: spinner + a phase title and a
  // detail line (peer-find countdown, or live percentage + bytes).
  Widget _lookingChip(ColorScheme cs) {
    final (title, sub) = _statusLines();
    return Container(
      width: _w,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withAlpha(160),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title,
                    style: const TextStyle(
                        fontSize: 12.5, fontWeight: FontWeight.w600)),
                Text(sub,
                    style:
                        TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Static "couldn't find it" card with an explicit retry button — no spinner.
  /// The auto-attempt has finished (it retries on its own at most once a day);
  /// the refresh button forces another look now.
  Widget _notAvailableChip(ColorScheme cs) => Container(
        width: _w,
        padding: const EdgeInsets.only(left: 10, top: 6, bottom: 6, right: 2),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest.withAlpha(160),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(_findFailed ? Icons.cloud_off : Icons.image_not_supported_outlined,
                size: 22, color: cs.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(tr(_findFailed ? 'geoui.media.unreachable' : 'geoui.media.unavailable'),
                      style: const TextStyle(
                          fontSize: 12.5, fontWeight: FontWeight.w600)),
                  Text(
                      _findFailed
                          ? '${_sizeLabel == null ? '' : '$_sizeLabel · '}${tr('geoui.media.none_online')}'
                          : tr('geoui.media.retry_hint', {'ext': ref.ext}),
                      style:
                          TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                ],
              ),
            ),
            IconButton(
              icon: const Icon(Icons.refresh),
              iconSize: 20,
              visualDensity: VisualDensity.compact,
              tooltip: tr('geoui.media.retry'),
              color: cs.primary,
              onPressed: _retry,
            ),
          ],
        ),
      );

  /// Tap-to-download card for a large image we haven't fetched yet.
  Widget _downloadChip(ColorScheme cs) => InkWell(
        onTap: _download,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: _w,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          decoration: BoxDecoration(
            color: cs.primaryContainer.withAlpha(120),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: cs.primary.withAlpha(120), width: 0.7),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.download, size: 22, color: cs.primary),
              const SizedBox(width: 10),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(tr('geoui.media.tap_download'),
                        style: const TextStyle(
                            fontSize: 12.5, fontWeight: FontWeight.w600)),
                    Text(
                        _sizeLabel == null
                            ? '.${ref.ext}'
                            : '$_sizeLabel · .${ref.ext}',
                        style:
                            TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                  ],
                ),
              ),
            ],
          ),
        ),
      );

  /// The embedded `tn:` preview shown as a real thumbnail while the full file
  /// isn't local. A download badge (or live progress when fetching) overlays it;
  /// tapping fetches the full-resolution media.
  Widget _inlinePreview(ColorScheme cs) {
    final fetching = _watching;
    final (title, sub) = fetching ? _statusLines() : ('', '');
    final isClip =
        ref.kind == MediaKind.video || ref.kind == MediaKind.audio;
    return InkWell(
      onTap: fetching ? null : _download,
      borderRadius: BorderRadius.circular(10),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: SizedBox(
          width: _w,
          height: _h,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.memory(
                widget.inlineThumb!,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                cacheWidth: (_w * 2).toInt(), // drawn in a _w x _h box
                errorBuilder: (_, __, ___) => _iconBox(cs),
              ),
              // Dim the preview so the overlay reads clearly.
              Container(color: Colors.black.withAlpha(fetching ? 110 : 60)),
              if (fetching)
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white)),
                      const SizedBox(height: 8),
                      Text(title,
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700)),
                      Text(sub,
                          style: TextStyle(
                              color: Colors.white.withAlpha(220),
                              fontSize: 10.5)),
                    ],
                  ),
                )
              else
                Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 7),
                    decoration: BoxDecoration(
                      color: Colors.black.withAlpha(140),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(isClip ? Icons.play_arrow : Icons.download,
                            size: 18, color: Colors.white),
                        const SizedBox(width: 6),
                        Text(isClip ? 'Play' : 'Download',
                            style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w700)),
                      ],
                    ),
                  ),
                ),
              // Size badge.
              if (_sizeLabel != null)
                Positioned(
                  right: 4,
                  bottom: 4,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 5, vertical: 1),
                    decoration: BoxDecoration(
                      color: Colors.black.withAlpha(150),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(_sizeLabel!,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9,
                            fontWeight: FontWeight.w600)),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final archive = sharedMediaArchive();
    final meta = archive?.getMeta(ref.sha256);

    // Not in the local archive yet. If the post embedded a tiny preview (`tn:`),
    // ALWAYS show it as a real thumbnail (with a download overlay / progress) so
    // media posts have a picture even before the full file is fetched.
    if (archive == null || meta == null) {
      if (widget.inlineThumb != null) return _inlinePreview(cs);
      if (_watching) return _lookingChip(cs);
      if ((_tooLargeForAuto || _tapOnly || _byConnector) && !_requested) {
        return _downloadChip(cs);
      }
      return _notAvailableChip(cs);
    }

    // Tapped a video/audio clip: play it EMBEDDED right here in the stream
    // (a headless decoder feeds the codec-free sink), with a fullscreen
    // button. The bytes must be local (they are — the thumbnail showed).
    if (_playing &&
        (ref.kind == MediaKind.video || ref.kind == MediaKind.audio)) {
      final bytes = archive.get(ref.sha256);
      if (bytes != null) {
        final isAudio = ref.kind == MediaKind.audio;
        return ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            width: _w,
            height: isAudio ? 72 : _h, // audio: a compact control bar
            child: inlineVideoPlayer(
              mediaBytes: bytes,
              ext: ref.ext,
              fit: BoxFit.contain,
              isAudio: isAudio,
              title: meta.name,
            ),
          ),
        );
      }
      _playing = false; // bytes vanished — fall back to the thumbnail
    }

    // Preview bytes: the stored screenshot wins; otherwise images decode their
    // own (small) data directly. Read ONCE and cache (see [_preview]).
    // A carried preview whose original is here is drawn from the original.
    final shown = _shown;
    _preview ??= shown.sha256 != ref.sha256
        ? archive.get(shown.sha256)
        : archive.getScreenshot(ref.sha256) ??
            (ref.kind == MediaKind.image ? archive.get(ref.sha256) : null);
    // Ensure the clip has an attractive poster (generates once, persisted +
    // reused; upgrades old first-frame posters). Self-guards against repeats.
    if (ref.kind == MediaKind.video) {
      unawaited(_ensureVideoThumb(archive));
    }
    final preview = _preview;

    // A picture in a chat: the box Telegram gives it ([chatPictureBox]).
    // Its shape is learned from the decode that draws it, once per file.
    if (widget.wholePicture && ref.kind == MediaKind.image && preview != null) {
      final maxW = (MediaQuery.sizeOf(context).shortestSide * 0.7)
          .clamp(180.0, 320.0);
      // Never drawn larger than the file is: a small picture stays sharp
      // at its own size on the decode and is only scaled by the box.
      final provider = ResizeImage(MemoryImage(preview),
          width: _decodeW, allowUpscaling: false);
      final aspect = _aspects[ref.sha256];
      final mark = _originalMark();
      if (aspect == null) _learnAspect(provider);
      final box = aspect == null
          ? Size(maxW, maxW * 0.75)
          : chatPictureBox(aspect, maxW: maxW);
      return InkWell(
        onTap: () => MediaViewerPage.open(context, ref),
        borderRadius: BorderRadius.circular(10),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            width: box.width,
            height: box.height,
            child: aspect == null
                ? ColoredBox(color: cs.surfaceContainerHighest)
                : Stack(fit: StackFit.expand, children: [
                    Image(
                      image: provider,
                      fit: BoxFit.cover,
                      filterQuality: FilterQuality.medium,
                      gaplessPlayback: true,
                      errorBuilder: (_, __, ___) => _iconBox(cs),
                    ),
                    if (mark != null) mark,
                  ]),
          ),
        ),
      );
    }

    final Widget inner;
    if (preview != null) {
      inner = Stack(
        fit: StackFit.expand,
        children: [
          Image.memory(
            preview,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            cacheWidth: (_w * 2).toInt(),
            errorBuilder: (_, __, ___) => _iconBox(cs),
          ),
          // Tappable play button: starts playback INLINE in the stream
          // (no navigation). It's an interactive Material on top of the
          // thumbnail, so its tap wins over the enclosing post's
          // open-thread InkWell.
          if (ref.kind == MediaKind.video || ref.kind == MediaKind.audio)
            Center(child: _playButton()),
          // Size badge (from the wire hint or the stored size).
          if (widget.showSize && (_sizeLabel != null || meta.size > 0))
            Positioned(
              right: 4,
              bottom: 4,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: Colors.black.withAlpha(150),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  _sizeLabel ?? formatBytes(meta.size),
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 9,
                      fontWeight: FontWeight.w600),
                ),
              ),
            ),
        ],
      );
    } else if (ref.kind == MediaKind.video || ref.kind == MediaKind.audio) {
      inner = Stack(
        fit: StackFit.expand,
        children: [
          _iconBox(cs,
              icon: ref.kind == MediaKind.audio
                  ? Icons.audiotrack
                  : Icons.movie_outlined),
          Center(child: _playButton()),
        ],
      );
    } else {
      // Generic attachment — a chip is friendlier than an empty frame.
      return InkWell(
        onTap: () => MediaViewerPage.open(context, ref),
        borderRadius: BorderRadius.circular(10),
        child: _chip(
          cs,
          icon: Icons.insert_drive_file_outlined,
          title: meta.name ?? 'file.${meta.ext}',
          subtitle: '.${meta.ext} · ${formatBytes(meta.size)}',
        ),
      );
    }

    final isVideo =
        ref.kind == MediaKind.video || ref.kind == MediaKind.audio;
    return InkWell(
      onTap: () {
        if (isVideo) {
          setState(() => _playing = true); // play embedded in the stream
        } else {
          MediaViewerPage.open(context, ref);
        }
      },
      borderRadius: BorderRadius.circular(10),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: SizedBox(width: _w, height: _h, child: inner),
      ),
    );
  }

  Widget _iconBox(ColorScheme cs, {IconData icon = Icons.broken_image}) =>
      Container(
        color: cs.surfaceContainerHighest,
        alignment: Alignment.center,
        child: Icon(icon, size: 42, color: cs.onSurfaceVariant),
      );

  /// A tappable play button overlaid on a video/audio thumbnail. Tapping it
  /// starts playback INLINE in the stream (sets [_playing]); being an
  /// interactive Material on top, its tap wins over the post's open-thread tap.
  Widget _playButton() => Material(
        color: Colors.black54,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: () => setState(() => _playing = true),
          child: const Padding(
            padding: EdgeInsets.all(10),
            child: Icon(Icons.play_arrow, color: Colors.white, size: 34),
          ),
        ),
      );

  Widget _chip(ColorScheme cs,
      {required IconData icon, required String title, String? subtitle}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withAlpha(160),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 22, color: cs.onSurfaceVariant),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title,
                  style: const TextStyle(
                      fontSize: 12.5, fontWeight: FontWeight.w600)),
              if (subtitle != null)
                Text(subtitle,
                    style:
                        TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
            ],
          ),
        ],
      ),
    );
  }
}

/// A file a message says it carries without naming it yet (`size:` and
/// `name:`, the network it came from still holding it): a card to fetch it
/// by the message, and the file itself once described (XPRS.md 7.7.7).
/// Nothing for a message that carries no such file.
class MessageAttachment extends StatefulWidget {
  const MessageAttachment({super.key, required this.mid, this.from});

  /// The message's identifier (section 5).
  final String mid;
  final String? from;

  @override
  State<MessageAttachment> createState() => _MessageAttachmentState();
}

class _MessageAttachmentState extends State<MessageAttachment> {
  MediaAttachment? _a;
  MediaRef? _file;
  bool _asked = false, _failed = false;
  StreamSubscription<MediaEvent>? _sub;

  @override
  void initState() {
    super.initState();
    // One keyed read, once (performance.md 8.7).
    _a = MediaFetch.instance.attachmentOf(widget.mid);
    _file = _a?.file;
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  void _fetch() {
    if (_asked) return;
    setState(() {
      _asked = true;
      _failed = false;
    });
    // The bytes are said under the message's identifier as they come.
    _sub ??= MediaFetch.instance.events
        .where((e) => e.sha == widget.mid)
        .listen((_) {
      if (mounted) setState(() {});
    });
    unawaited(MediaFetch.instance
        .wantOfMessage(widget.mid, userTapped: true)
        .then((ref) {
      if (!mounted) return;
      setState(() {
        _asked = false;
        _file = ref;
        _failed = ref == null;
      });
    }));
  }

  @override
  Widget build(BuildContext context) {
    final a = _a;
    if (a == null) return const SizedBox.shrink();
    final file = _file;
    if (file != null) {
      return MediaThumbnail(
          ref: file, size: a.size, from: widget.from, wholePicture: true);
    }
    final cs = Theme.of(context).colorScheme;
    final size = a.size == null ? '' : formatBytes(a.size!);
    final name = a.name ?? '';
    final p = _asked ? MediaFetch.instance.progress(widget.mid) : null;
    final (title, sub) = p != null && p.received > 0 && p.total > 0
        ? (
            tr('geoui.media.downloading_pct',
                {'pct': ((p.received / p.total) * 100).clamp(0, 100).round()}),
            '${formatBytes(p.received)} / ${formatBytes(p.total)}'
          )
        : (
            tr(_failed ? 'geoui.media.unavailable' : 'geoui.media.tap_download'),
            [name, size].where((s) => s.isNotEmpty).join(' · ')
          );
    return InkWell(
      onTap: _asked ? null : _fetch,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: 200,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: cs.primaryContainer.withAlpha(120),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: cs.primary.withAlpha(120), width: 0.7),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_asked)
              const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2))
            else
              Icon(_failed ? Icons.refresh : Icons.download,
                  size: 22, color: cs.primary),
            const SizedBox(width: 10),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title,
                      style: const TextStyle(
                          fontSize: 12.5, fontWeight: FontWeight.w600)),
                  if (sub.isNotEmpty)
                    Text(sub,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11, color: cs.onSurfaceVariant)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String formatBytes(int b) => trBytes(b);

/// The full-size viewer, pushed as a route with its own back arrow. Opened
/// inside a [MediaGallery] it swipes through the gallery's pictures and
/// videos (left for the next, right for the previous; the arrow keys and the
/// edge buttons on a desktop); otherwise it shows the one item.
class MediaViewerPage extends StatefulWidget {
  const MediaViewerPage({super.key, required this.mediaRef, this.gallery});

  final MediaRef mediaRef;
  final MediaGallerySource? gallery;

  /// Opens [ref]: in the gallery of [items] when given, else in the nearest
  /// [MediaGallery] above [context] that holds it, else on its own.
  static void open(
    BuildContext context,
    MediaRef ref, {
    List<MediaRef>? items,
  }) {
    MediaGallerySource? g;
    if (mediaInGallery(ref)) {
      g = items != null
          ? ListMediaGallerySource(items)
          : MediaGallery.maybeOf(context);
      if (g != null && mediaGalleryIndex(g.items, ref) < 0) g = null;
    }
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MediaViewerPage(mediaRef: ref, gallery: g),
      ),
    );
  }

  @override
  State<MediaViewerPage> createState() => _MediaViewerPageState();
}

class _MediaViewerPageState extends State<MediaViewerPage> {
  late List<MediaRef> _items;
  late int _index;
  PageController? _pages;
  bool _zoomed = false;
  final FocusNode _focus = FocusNode();

  MediaRef get _current => _items[_index];

  @override
  void initState() {
    super.initState();
    final g = widget.gallery;
    _items = g == null ? [widget.mediaRef] : g.items;
    _index = g == null ? 0 : mediaGalleryIndex(_items, widget.mediaRef);
    if (_index < 0) {
      _items = [widget.mediaRef];
      _index = 0;
    }
    if (g != null) {
      _pages = PageController(initialPage: _index);
      g.addListener(_onItems);
      if (_index == 0) g.wantOlder();
    }
  }

  @override
  void dispose() {
    widget.gallery?.removeListener(_onItems);
    _pages?.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// The gallery changed (older items arrived, a new one came in): the item
  /// on screen stays on screen, wherever it now stands.
  void _onItems() {
    final g = widget.gallery;
    if (g == null || !mounted) return;
    final now = _current;
    final next = g.items;
    final at = mediaGalleryIndex(next, now);
    if (at < 0) return; // it left the list: keep what is shown
    // Items joined in front: a new controller that starts where the item now
    // stands, so the page view never shows another item for a frame (a jump
    // made now would be clamped to the old page count).
    final old = _pages;
    final moved = at != _index;
    setState(() {
      _items = next;
      _index = at;
      if (moved) _pages = PageController(initialPage: at);
    });
    if (moved) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old?.dispose());
    }
  }

  void _onPage(int i) {
    setState(() {
      _index = i;
      _zoomed = false;
    });
    if (i == 0) widget.gallery?.wantOlder();
  }

  void _go(int delta) {
    final p = _pages;
    final to = _index + delta;
    if (p == null || to < 0 || to >= _items.length) return;
    p.animateToPage(
      to,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  /// What Save keeps of the item on screen: the original behind a carried
  /// preview when this device holds it, else the file opened. Null while
  /// neither is here.
  ({MediaRef ref, String? name})? _savable() {
    final a = sharedMediaArchive();
    if (a == null) return null;
    final o = MediaFetch.instance.originalOf(_current.sha256);
    if (o != null && a.has(o.sha)) {
      final r = MediaRef.parse('file:${o.sha}.${o.ext}');
      if (r != null) return (ref: r, name: a.getMeta(o.sha)?.name ?? o.name);
    }
    if (!a.has(_current.sha256)) return null;
    return (
      ref: _current,
      name: a.getMeta(_current.sha256)?.name ??
          MediaFetch.instance.describe(_current.sha256)?.name
    );
  }

  bool _saving = false;

  /// Keep the file on screen in the device's own folders, as it is
  /// (RnsService.saveArchivedFile: no change to its bytes).
  Future<void> _save() async {
    if (_saving) return;
    final what = _savable();
    final messenger = ScaffoldMessenger.of(context);
    if (what == null) {
      messenger.showSnackBar(
          SnackBar(content: Text(tr('geoui.media.save_not_here'))));
      return;
    }
    setState(() => _saving = true);
    String? path;
    try {
      path = await RnsService.instance
          .saveArchivedFile(what.ref.sha256, name: what.name);
    } catch (_) {
      path = null;
    }
    if (!mounted) return;
    setState(() => _saving = false);
    messenger.showSnackBar(SnackBar(
        content: Text(path == null
            ? tr('geoui.media.save_failed')
            : tr('geoui.media.saved', {'path': _shortPath(path)}))));
  }

  /// A saved file's place as a person reads it: from the shared storage's
  /// root on a phone, from the home folder elsewhere.
  static String _shortPath(String path) {
    const phone = '/storage/emulated/0/';
    if (path.startsWith(phone)) return path.substring(phone.length);
    final parts = path.split(RegExp(r'[/\\]'));
    return parts.length <= 3
        ? path
        : parts.sublist(parts.length - 3).join('/');
  }

  static bool get _desktop =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS);

  @override
  Widget build(BuildContext context) {
    final many = _items.length > 1;
    final title = MediaViewerItem.titleOf(_current);
    final Widget body;
    final p = _pages;
    if (p == null) {
      body = MediaViewerItem(
        key: ValueKey(_current.sha256),
        mediaRef: _current,
      );
    } else {
      // A mouse and a trackpad swipe too: Flutter drags pages by touch only
      // on a desktop.
      body = ScrollConfiguration(
        behavior: ScrollConfiguration.of(
          context,
        ).copyWith(dragDevices: PointerDeviceKind.values.toSet()),
        child: PageView.builder(
          key: ObjectKey(p),
          controller: p,
          physics: _zoomed
              ? const NeverScrollableScrollPhysics()
              : const PageScrollPhysics(),
          onPageChanged: _onPage,
          itemCount: _items.length,
          itemBuilder: (_, i) => MediaViewerItem(
            key: ValueKey(_items[i].sha256),
            mediaRef: _items[i],
            active: i == _index,
            onZoomed: (z) {
              if (i == _index && z != _zoomed) setState(() => _zoomed = z);
            },
          ),
        ),
      );
    }
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              style: const TextStyle(fontSize: 16),
              overflow: TextOverflow.ellipsis,
            ),
            if (many)
              Text(
                tr('geoui.media.position', {
                  'n': _index + 1,
                  'total': _items.length,
                }),
                style: const TextStyle(fontSize: 12, color: Colors.white70),
              ),
          ],
        ),
        actions: [
          if (!kIsWeb)
            IconButton(
              tooltip: tr('geoui.media.save'),
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.download),
            ),
        ],
      ),
      body: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: (_, e) {
          if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
            return KeyEventResult.ignored;
          }
          if (e.logicalKey == LogicalKeyboardKey.arrowRight) {
            _go(1);
            return KeyEventResult.handled;
          }
          if (e.logicalKey == LogicalKeyboardKey.arrowLeft) {
            _go(-1);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            body,
            if (many && _desktop && _index > 0)
              _edge(
                Alignment.centerLeft,
                Icons.chevron_left,
                tr('geoui.media.previous'),
                () => _go(-1),
              ),
            if (many && _desktop && _index < _items.length - 1)
              _edge(
                Alignment.centerRight,
                Icons.chevron_right,
                tr('geoui.media.next'),
                () => _go(1),
              ),
          ],
        ),
      ),
    );
  }

  Widget _edge(Alignment at, IconData icon, String tip, VoidCallback go) =>
      Align(
        alignment: at,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: IconButton.filledTonal(
            tooltip: tip,
            iconSize: 32,
            style: IconButton.styleFrom(
              backgroundColor: Colors.black54,
              foregroundColor: Colors.white,
            ),
            onPressed: go,
            icon: Icon(icon),
          ),
        ),
      );
}

/// One item of the viewer, full size: a zoomable picture, a video player, or
/// a details card, with the button that fetches a carried preview's original.
/// [active]: the page on screen; a video plays only there, and a file this
/// device does not hold is fetched only there (landing on it is the tap).
class MediaViewerItem extends StatefulWidget {
  const MediaViewerItem({
    super.key,
    required this.mediaRef,
    this.active = true,
    this.onZoomed,
  });

  final MediaRef mediaRef;
  final bool active;

  /// Told when the picture is zoomed in (true) or back to fit (false): the
  /// viewer stops changing pages while a zoomed picture is being panned.
  final ValueChanged<bool>? onZoomed;

  /// The name the viewer's bar shows for [ref].
  static String titleOf(MediaRef ref) {
    // A carried preview is named as the picture it stands for.
    final o = MediaFetch.instance.originalOf(ref.sha256);
    final meta = sharedMediaArchive()?.getMeta(o?.sha ?? ref.sha256);
    return meta?.name ??
        o?.name ??
        MediaFetch.instance.describe(ref.sha256)?.name ??
        'file.${ref.ext}';
  }

  @override
  State<MediaViewerItem> createState() => _MediaViewerItemState();
}

class _MediaViewerItemState extends State<MediaViewerItem> {
  /// What is on screen: the reference opened, or the original behind it once
  /// that has arrived.
  late MediaRef _ref = widget.mediaRef;

  /// The full-resolution original a carried preview stands for, described by
  /// the companion `t:file r:` (XPRS.md 7.7.7). Read once, here, never per
  /// build. Null when the picture is not a preview.
  MediaRefInfo? _original;
  MediaRef? _originalRef;
  bool _asked = false;
  StreamSubscription<MediaEvent>? _events;

  @override
  void initState() {
    super.initState();
    _original = MediaFetch.instance.originalOf(widget.mediaRef.sha256);
    final o = _original;
    _originalRef = o == null ? null : MediaRef.parse('file:${o.sha}.${o.ext}');
    final r = _originalRef;
    if (r != null && (sharedMediaArchive()?.has(r.sha256) ?? false)) _ref = r;
    _zoom.addListener(_onZoom);
    if (widget.active) _getIfMissing();
  }

  @override
  void didUpdateWidget(MediaViewerItem old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) _getIfMissing();
    if (!widget.active && old.active && _zoomed) {
      _zoomed = false; // this build draws it at fit; no second one
      _zoom.value = Matrix4.identity();
    }
  }

  final TransformationController _zoom = TransformationController();
  bool _zoomed = false;
  Offset _tapAt = Offset.zero;

  void _onZoom() {
    final z = _zoom.value.getMaxScaleOnAxis() > 1.01;
    if (z == _zoomed) return;
    if (mounted) setState(() => _zoomed = z);
    widget.onZoomed?.call(z);
  }

  /// A mouse is in use (it hovered): see the picture in [_body].
  bool _mouse = false;

  /// Double tap: in to 2.5x around the finger, or back to fit.
  void _toggleZoom() {
    if (_zoomed) {
      _zoom.value = Matrix4.identity();
      return;
    }
    const k = 2.5;
    // Scale k around the finger: x' = k x + (1 - k) tap.
    _zoom.value = Matrix4.diagonal3Values(k, k, 1)
      ..setTranslationRaw(-_tapAt.dx * (k - 1), -_tapAt.dy * (k - 1), 0);
  }

  bool _gotten = false;

  /// Opened on a file this device does not hold (a track or a document in a
  /// station's listing, a picture not fetched yet): landing on it IS the
  /// tap, so it is fetched, through the one door, and shown when it lands.
  void _getIfMissing() {
    if (_gotten) return;
    _gotten = true;
    final r = _originalRef;
    // A carried preview: the viewer shows the original, so it is asked for
    // on arriving here, with no button to find first.
    if (r != null && _ref.sha256 != r.sha256) {
      _fetchOriginal(redraw: false);
      return;
    }
    if (r == null && !(sharedMediaArchive()?.has(_ref.sha256) ?? false)) {
      _getting = true;
      final want = _ref;
      _events = MediaFetch.instance.events.listen((e) {
        if (e.sha != want.sha256 || !mounted) return;
        setState(() {
          if (e.state == MediaState.failed) _getting = false;
        });
      });
      unawaited(MediaFetch.instance.want(want, userTapped: true).then((ok) {
        if (mounted) setState(() => _getting = false);
      }).catchError((_) {}));
    }
  }

  /// The opened file itself is being fetched (see [_getIfMissing]).
  bool _getting = false;

  @override
  void dispose() {
    _events?.cancel();
    _zoom.dispose();
    super.dispose();
  }

  /// Ask for the original, through the one door there is. The lane is the
  /// core's to choose (a link fetches it, a shared radio waits for a tap, and
  /// this IS the tap), and the arrival is an event, not a poll.
  void _fetchOriginal({bool redraw = true}) {
    final r = _originalRef;
    if (r == null || _asked) return;
    _asked = true;
    // Not from initState or didUpdateWidget: the build that follows draws it.
    if (redraw) setState(() {});
    _events ??= MediaFetch.instance.events.listen((e) {
      if (e.sha != r.sha256 || !mounted) return;
      if (sharedMediaArchive()?.has(r.sha256) ?? false) {
        setState(() => _ref = r);
      } else if (e.state == MediaState.failed) {
        setState(() => _asked = false);
      } else {
        setState(() {});
      }
    });
    unawaited(MediaFetch.instance
        .want(r, from: _original?.from, size: _original?.size, userTapped: true)
        .then((ok) {
      if (!mounted) return;
      // Not carried now (nobody holding it in reach): the button is back,
      // to ask again.
      setState(() {
        if (ok) {
          _ref = r;
        } else {
          _asked = false;
        }
      });
    }).catchError((_) {}));
  }

  Widget? _originalBar() {
    final r = _originalRef;
    final o = _original;
    if (r == null || o == null || _ref.sha256 == r.sha256) return null;
    final p = MediaFetch.instance.progress(r.sha256);
    final size = o.size == null ? '' : ' · ${formatBytes(o.size!)}';
    final label = !_asked
        ? tr('geoui.media.full', {'size': size})
        : (p.received > 0 && (o.size ?? 0) > 0)
            ? tr('geoui.media.getting_pct',
                {'pct': (100 * p.received / o.size!).clamp(0, 100).round()})
            : tr('geoui.media.getting');
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Align(
          heightFactor: 1,
          child: FilledButton.icon(
            onPressed: _asked ? null : _fetchOriginal,
            icon: _asked
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.hd_outlined),
            label: Text(label),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final archive = sharedMediaArchive();
    final meta = archive?.getMeta(_ref.sha256);
    final bar = _originalBar();
    return Stack(
      fit: StackFit.expand,
      children: [
        Center(child: _body(archive, meta)),
        if (bar != null) Align(alignment: Alignment.bottomCenter, child: bar),
      ],
    );
  }

  Widget _body(MediaArchive? archive, MediaMeta? meta) {
    if (archive == null || meta == null) {
      if (_getting) {
        final p = MediaFetch.instance.progress(_ref.sha256);
        return _fallback(
            Icons.downloading,
            p.total > 0 && p.received > 0
                ? tr('geoui.media.fetching_pct', {
                    'pct': (100 * p.received / p.total).clamp(0, 100).round(),
                    'size': formatBytes(p.total),
                  })
                : tr('geoui.media.fetching'));
      }
      return _fallback(Icons.help_outline, tr('geoui.media.not_local'));
    }
    switch (_ref.kind) {
      case MediaKind.image:
        final data = archive.get(_ref.sha256);
        if (data == null) {
          return _fallback(Icons.broken_image, tr('geoui.media.image_missing'));
        }
        // Decoded at most 2048 px wide: a phone photograph at its full 12
        // megapixels is a 48 MB texture for a screen a fraction of that
        // (performance.md 8.14), and the zoom has room to spare at 2048.
        Widget picture = SizedBox.expand(
          child: Image(
            image: ResizeImage(
              MemoryImage(data),
              width: 2048,
              allowUpscaling: false,
            ),
            fit: BoxFit.contain,
            gaplessPlayback: true,
          ),
        );
        // A zoom layer takes a mouse drag from the pages even with its own
        // gestures off (touch is not taken). So with a mouse, a picture at
        // fit is drawn without it, a double click zooms, and the layer
        // comes back for panning only while zoomed.
        if (!_mouse || _zoomed) {
          picture = InteractiveViewer(
            transformationController: _zoom,
            minScale: 1,
            maxScale: 6,
            child: picture,
          );
        }
        return MouseRegion(
          onHover: (_) {
            if (!_mouse) setState(() => _mouse = true);
          },
          child: Listener(
            onPointerDown: (e) {
              if (e.kind == PointerDeviceKind.touch && _mouse) {
                setState(() => _mouse = false);
              }
            },
            child: GestureDetector(
              onDoubleTapDown: (d) => _tapAt = d.localPosition,
              onDoubleTap: _toggleZoom,
              child: picture,
            ),
          ),
        );
      case MediaKind.video:
      case MediaKind.audio:
        // A video next to the one on screen shows its poster: it plays only
        // where it is looked at, and stops when swiped away.
        if (!widget.active) {
          final poster = archive.getScreenshot(_ref.sha256);
          return Stack(
            alignment: Alignment.center,
            children: [
              if (poster != null)
                Image(
                  image: ResizeImage(MemoryImage(poster), width: 1024),
                  fit: BoxFit.contain,
                ),
              const Icon(
                Icons.play_circle_outline,
                size: 72,
                color: Colors.white70,
              ),
            ],
          );
        }
        final data = archive.get(_ref.sha256);
        if (data == null) {
          return _fallback(Icons.broken_image, tr('geoui.media.media_missing'));
        }
        // Full-size playback: the decoder runs in the player wapp (wasm),
        // rendering through the host's codec-free A/V sink.
        final isAudio = _ref.kind == MediaKind.audio;
        return Center(
          child: SizedBox(
            width: double.infinity,
            height: isAudio ? 96 : double.infinity,
            child: inlineVideoPlayer(
                mediaBytes: data,
                ext: _ref.ext,
                fit: BoxFit.contain,
                allowFullscreen: false,
                isAudio: isAudio,
                title: meta.name),
          ),
        );
      case MediaKind.file:
        final said = MediaFetch.instance.describe(_ref.sha256)?.name;
        final name = meta.name ?? said ?? 'file.${meta.ext}';
        // A document, an archive, an app: this device's own viewer for the
        // type shows it. The bytes go from the store to it, off this isolate.
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _fallback(
                Icons.insert_drive_file_outlined,
                '$name\n${formatBytes(meta.size)}'
                '${meta.description == null ? '' : '\n${meta.description}'}'),
            FilledButton.icon(
              onPressed: () => unawaited(RnsService.instance
                  .openArchivedFile(_ref.sha256, name: name)
                  .catchError((_) => false)),
              icon: const Icon(Icons.open_in_new),
              label: Text(tr('common.open')),
            ),
          ],
        );
    }
  }

  Widget _fallback(IconData icon, String text) => Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 56, color: Colors.white38),
            const SizedBox(height: 14),
            Text(text,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, fontSize: 13.5)),
          ],
        ),
      );
}

/// A single tile of a listing's gallery (cover, banner, screenshot, clip).
///
/// Purpose-built for a FIXED box (it fills its parent), unlike [MediaThumbnail]
/// whose states are wide chat-row cards. Three states, and they are exactly what
/// a store page needs:
///   * bytes local          → the image (a video shows its poster + a play badge);
///                            tapping opens the fullscreen viewer.
///   * mentioned, not local → a download button; tapping fetches it, and a
///                            circular wheel shows the percentage as it arrives.
///   * absent from the folder → never reaches here (the renderer omits it), so
///                            there is no dangling placeholder.
class GalleryMediaTile extends StatefulWidget {
  final MediaRef ref;

  /// Fetch automatically on mount (right for a cover/banner that a person
  /// expects to just appear). False = wait for a tap on the download button.
  final bool autoFetch;

  const GalleryMediaTile({super.key, required this.ref, this.autoFetch = true});

  @override
  State<GalleryMediaTile> createState() => _GalleryMediaTileState();
}

class _GalleryMediaTileState extends State<GalleryMediaTile> {
  Uint8List? _preview; // decoded image bytes or a video poster
  bool _fetching = false;
  StreamSubscription<MediaEvent>? _moved;

  MediaRef get ref => widget.ref;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant GalleryMediaTile old) {
    super.didUpdateWidget(old);
    if (old.ref.sha256 != ref.sha256) {
      _preview = null;
      _moved?.cancel();
      _moved = null;
      _fetching = false;
      _load();
    }
  }

  @override
  void dispose() {
    _moved?.cancel();
    super.dispose();
  }

  bool get _local {
    final a = sharedMediaArchive();
    return a != null && a.has(ref.sha256);
  }

  void _load() {
    final a = sharedMediaArchive();
    if (a == null) return;
    final preview = a.getScreenshot(ref.sha256) ??
        (ref.kind == MediaKind.image ? a.get(ref.sha256) : null);
    if (preview != null && preview.isNotEmpty) {
      setState(() => _preview = preview);
      return;
    }
    if (_local) {
      // A video/clip we hold but have no poster for — still playable.
      setState(() {});
      return;
    }
    if (widget.autoFetch) _fetch();
  }

  Uint8List? _shaBytes() {
    try {
      final b = base64Url.decode('${ref.sha256}=');
      return b.length == 32 ? b : null;
    } catch (_) {
      return null;
    }
  }

  int? _pct() {
    final sha = _shaBytes();
    if (sha == null) return null;
    final p = RnsService.instance.fileFetchProgress(sha);
    if (p == null || p.total <= 0) return null;
    return ((p.received / p.total) * 100).clamp(0, 100).round();
  }

  void _fetch() {
    if (_fetching) return;
    setState(() => _fetching = true);
    // Redrawn when the file moves (bytes on any lane, or arrival), not on a
    // clock; MediaFetch coalesces the events.
    _moved = MediaFetch.instance.events
        .where((e) => e.sha == ref.sha256)
        .listen((_) {
      if (!mounted) return;
      if (_local) {
        _moved?.cancel();
        _moved = null;
        setState(() {
          _fetching = false;
          _load();
        });
        return;
      }
      setState(() {}); // refresh the percentage
    });
    // ignore: discarded_futures
    resolveSharedMedia(ref.sha256, ref.ext).then((ok) {
      // Every lane gave up: stop the spinner (the tile can be tapped again).
      if (!ok && mounted && !_local) {
        _moved?.cancel();
        _moved = null;
        setState(() => _fetching = false);
      }
    });
  }

  void _open() => MediaViewerPage.open(context, ref);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isVideo =
        ref.kind == MediaKind.video || ref.kind == MediaKind.audio;

    Widget body;
    if (_preview != null) {
      body = Stack(fit: StackFit.expand, children: [
        Image.memory(_preview!,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            // A gallery tile is at most half the screen wide; 512 px of
            // decoded width covers that on any phone.
            cacheWidth: 512,
            errorBuilder: (_, __, ___) =>
                Container(color: cs.surfaceContainerHighest)),
        if (isVideo) Center(child: _playBadge(cs)),
      ]);
    } else if (_local) {
      body = Container(
        color: cs.surfaceContainerHighest,
        child: Center(child: isVideo ? _playBadge(cs) : _icon(cs)),
      );
    } else {
      // Not local: a download control, or a percentage wheel while it arrives.
      body = Container(
        color: cs.surfaceContainerHighest.withAlpha(140),
        child: Center(child: _fetching ? _wheel(cs) : _downloadButton(cs)),
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: GestureDetector(
        onTap: (_local || _preview != null) ? _open : null,
        child: body,
      ),
    );
  }

  Widget _icon(ColorScheme cs) =>
      Icon(Icons.image_outlined, color: cs.onSurfaceVariant, size: 28);

  Widget _playBadge(ColorScheme cs) => Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
            color: Colors.black.withAlpha(120), shape: BoxShape.circle),
        child: const Icon(Icons.play_arrow, color: Colors.white, size: 26),
      );

  Widget _downloadButton(ColorScheme cs) => IconButton(
        icon: const Icon(Icons.download),
        color: cs.primary,
        tooltip: tr('geoui.media.download'),
        onPressed: _fetch,
      );

  Widget _wheel(ColorScheme cs) {
    final p = _pct();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 30,
          height: 30,
          child: CircularProgressIndicator(
            strokeWidth: 3,
            value: p == null ? null : p / 100,
            color: cs.primary,
          ),
        ),
        if (p != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('$p%',
                style: TextStyle(
                    fontSize: 11,
                    color: cs.onSurfaceVariant,
                    fontWeight: FontWeight.w600)),
          ),
      ],
    );
  }
}
