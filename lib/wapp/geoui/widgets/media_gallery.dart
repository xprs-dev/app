/* XPRS · GeoUI media gallery: the pictures and videos a viewer swipes through.
 *
 * A list that shows media (a conversation, a listing's shelf) puts a
 * [MediaGallery] above itself with a [MediaGallerySource]: the media in the
 * order they appear, oldest first. [MediaViewerPage.open] finds the nearest
 * one and opens the viewer at the tapped item, so a person swipes left for
 * the next item and right for the previous one, as on any phone. Without a
 * gallery above it the viewer shows the one item, as it always did.
 *
 * The source tells the viewer when its items changed (an older page of the
 * conversation arrived, a new message came in): a [Listenable], never a
 * clock. [MediaGallerySource.wantOlder] is how the viewer, standing on the
 * first item, asks the list for what came before it.
 *
 * Screen only: it reads what the list already drew and asks the list, never
 * the core, for more (architecture.md 3).
 */

import 'dart:async' show scheduleMicrotask;

import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/widgets.dart';

import '../../../util/media_ref.dart';

/// Whether [ref] is one a viewer swipes through: a picture or a video.
/// Audio and documents open on their own.
bool mediaInGallery(MediaRef ref) =>
    ref.kind == MediaKind.image || ref.kind == MediaKind.video;

/// The items of a gallery, oldest first, and what changes them.
abstract class MediaGallerySource implements Listenable {
  /// The pictures and videos, in the order they appear, each file once.
  List<MediaRef> get items;

  /// Asks for the items before the first one (an older page of messages).
  /// Answered, if ever, by a change of [items].
  void wantOlder();
}

/// A [MediaGallerySource] whose owner sets the items.
class ListMediaGallerySource extends ChangeNotifier
    implements MediaGallerySource {
  ListMediaGallerySource([List<MediaRef> items = const [], this.onOlder])
    : _items = _once(items);

  /// What [wantOlder] does; null for a list that has nothing before it.
  final VoidCallback? onOlder;

  List<MediaRef> _items;

  @override
  List<MediaRef> get items => _items;

  /// Sets the items; listeners are told only when the list really changed.
  set items(List<MediaRef> next) {
    final n = _once(next);
    if (_same(n, _items)) return;
    _items = n;
    notifyListeners();
  }

  @override
  void wantOlder() => onOlder?.call();

  static List<MediaRef> _once(List<MediaRef> refs) {
    final seen = <String>{};
    return List.unmodifiable([
      for (final r in refs)
        if (mediaInGallery(r) && seen.add(r.sha256)) r,
    ]);
  }

  static bool _same(List<MediaRef> a, List<MediaRef> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].sha256 != b[i].sha256) return false;
    }
    return true;
  }
}

/// A [MediaGallerySource] read from a list that changes often (a
/// conversation): [compute] runs only when the items are read after an
/// [invalidate], never on each change of the list, and listeners (an open
/// viewer) are told after the frame that changed it, not inside its build.
class LazyMediaGallerySource extends ChangeNotifier
    implements MediaGallerySource {
  LazyMediaGallerySource(this.compute, {this.onOlder});

  /// The pictures and videos, oldest first (filtered and made unique here).
  final List<MediaRef> Function() compute;

  /// What [wantOlder] does.
  final VoidCallback? onOlder;

  final ListMediaGallerySource _list = ListMediaGallerySource();
  bool _dirty = true;
  bool _told = false;

  @override
  List<MediaRef> get items {
    if (_dirty) {
      _dirty = false;
      _list.items = compute();
    }
    return _list.items;
  }

  /// The list behind it changed. Free while no viewer is open.
  void invalidate() {
    _dirty = true;
    if (!hasListeners || _told) return;
    _told = true;
    void tell() {
      _told = false;
      if (!hasListeners) return;
      final before = _list.items;
      if (!identical(items, before)) notifyListeners();
    }

    final b = SchedulerBinding.instance;
    if (b.schedulerPhase == SchedulerPhase.idle) {
      scheduleMicrotask(tell);
    } else {
      b.addPostFrameCallback((_) => tell());
    }
  }

  @override
  void wantOlder() => onOlder?.call();
}

/// Puts [source] above [child]: a viewer opened from inside swipes through it.
class MediaGallery extends InheritedWidget {
  const MediaGallery({super.key, required this.source, required super.child});

  final MediaGallerySource source;

  /// The nearest gallery above [context], or null. Read when a viewer is
  /// opened, so it adds no dependency to the widget asking.
  static MediaGallerySource? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<MediaGallery>()?.source;

  @override
  bool updateShouldNotify(MediaGallery oldWidget) =>
      !identical(source, oldWidget.source);
}

/// Where [ref] stands in [items] (by its file), or -1.
int mediaGalleryIndex(List<MediaRef> items, MediaRef ref) =>
    items.indexWhere((r) => r.sha256 == ref.sha256);
