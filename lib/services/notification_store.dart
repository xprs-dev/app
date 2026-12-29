import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../platform/platform.dart' as platform;
import '../profile/profile_service.dart';
import '../profile/storage_paths.dart';
import 'event_bus.dart';
import 'notification_service.dart';

class StoredNotification {
  final String id;
  final NotificationLevel level;
  final String title;
  final String? body;
  final String source;

  /// Conversation inside the source wapp this is about — the tap target.
  final String? convo;

  /// The tap target for a wapp whose target is not a conversation: Social's
  /// is a THREAD, `post:<id>`. Persisted with the row, because the row
  /// outlives the app: a notification the user comes back to tomorrow must
  /// still open what it was about.
  final String? view;

  final DateTime timestamp;

  /// Whether the user has already seen this notification.
  ///
  /// Per ROW, deliberately, rather than one global "seen before this time"
  /// watermark. The watermark had two moving operands: it moved forward when
  /// the user read the list, and the row's timestamp moved forward whenever a
  /// replayed event was re-recorded -- so an already-read notification jumped
  /// back above the line and re-lit the bell. A flag cannot be un-set by a
  /// replay, so a notification the user has seen stays seen.
  ///
  /// Null means "written by a build that predated this field": the loader
  /// resolves those against the legacy watermark, so the first launch after
  /// the upgrade shows exactly what the old build showed.
  final bool? seen;

  /// For a row that stands for a conversation: the identity
  /// ([NotificationService.idOf]) of the newest notification it took in, so
  /// a tap on that one notification anywhere (the system shade, a card)
  /// reads this row, and the same event announced twice is not counted twice.
  final String? last;

  /// How many notifications this row stands for since it was last read. A
  /// conversation is ONE row however many messages arrived in it: fifty
  /// lines of a busy group are one thing to look at, not fifty.
  final int count;

  /// A conversation's row that the bell list has shown since its newest
  /// words arrived: the person was told, so it no longer counts on the bell
  /// (2026-12-23). It is still unread ([seen] false, drawn bold) until the
  /// conversation is opened, and the room keeps its own count. New words
  /// make a new row state, not shown.
  final bool shown;

  const StoredNotification({
    required this.id,
    required this.level,
    required this.title,
    this.body,
    required this.source,
    this.convo,
    this.view,
    required this.timestamp,
    this.seen,
    this.last,
    this.count = 1,
    this.shown = false,
  });

  StoredNotification copyWith(
          {bool? seen, DateTime? timestamp, int? count, bool? shown}) =>
      StoredNotification(
        id: id,
        level: level,
        title: title,
        body: body,
        source: source,
        convo: convo,
        view: view,
        timestamp: timestamp ?? this.timestamp,
        seen: seen ?? this.seen,
        last: last,
        count: count ?? this.count,
        shown: shown ?? this.shown,
      );

  factory StoredNotification.fromJson(Map<String, dynamic> json) {
    return StoredNotification(
      id: (json['id'] ?? '').toString(),
      level: _levelFromString((json['level'] ?? 'info').toString()),
      title: (json['title'] ?? '').toString(),
      body: json['body']?.toString(),
      source: (json['source'] ?? '').toString(),
      convo: json['convo']?.toString(),
      view: json['view']?.toString(),
      timestamp: DateTime.fromMillisecondsSinceEpoch(
        (json['timestamp'] as num?)?.toInt() ?? 0,
      ),
      seen: json['seen'] as bool?,
      last: json['last']?.toString(),
      count: (json['count'] as num?)?.toInt() ?? 1,
      shown: json['shown'] == true,
    );
  }

  /// The row a notification is kept under. One about a conversation shares
  /// the conversation's row; any other is its own, by its identity.
  static String rowIdOf(XprsNotification n) =>
      (n.source.startsWith('wapp:') && (n.convo?.isNotEmpty ?? false))
          ? 'convo|${n.source}|${n.convo}'
          : NotificationService.idOf(n);

  factory StoredNotification.fromNotification(XprsNotification n) {
    final ts = n.timestamp;
    final own = NotificationService.idOf(n);
    final row = rowIdOf(n);
    return StoredNotification(
      // The tag, when there is one, IS the identity: the same event announced
      // twice must be the same ROW. A timestamp id made every repeat a new row,
      // so the bell could never stop counting the same thing.
      id: row,
      last: row == own ? null : own,
      level: n.level,
      title: n.title,
      body: n.body,
      source: n.source,
      convo: n.convo,
      view: n.view,
      timestamp: ts,
      seen: false,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'level': level.name,
    'title': title,
    if (body != null) 'body': body,
    'source': source,
    if (convo != null && convo!.isNotEmpty) 'convo': convo,
    if (view != null && view!.isNotEmpty) 'view': view,
    'timestamp': timestamp.millisecondsSinceEpoch,
    // Written, or a restart forgets which rows were read and falls back to
    // the watermark, which reads every row older than the last thing marked.
    if (seen != null) 'seen': seen,
    if (last != null) 'last': last,
    if (count != 1) 'count': count,
    if (shown) 'shown': true,
  };
}

NotificationLevel _levelFromString(String raw) {
  return switch (raw.toLowerCase()) {
    'success' => NotificationLevel.success,
    'warning' || 'warn' => NotificationLevel.warning,
    'error' || 'err' => NotificationLevel.error,
    _ => NotificationLevel.info,
  };
}

class NotificationStore {
  NotificationStore._();
  static final NotificationStore instance = NotificationStore._();

  static const int maxItems = 300;
  static const String _itemsFile = 'notifications/history.jsonl';
  static const String _seenFile = 'notifications/seen_ms.txt';

  final ValueNotifier<List<StoredNotification>> items =
      ValueNotifier<List<StoredNotification>>(const []);
  final ValueNotifier<int> unreadCount = ValueNotifier<int>(0);

  EventSubscription<NotificationShownEvent>? _sub;
  EventSubscription<NotificationsSeenEvent>? _seenSub;
  bool _initialised = false;
  int _seenMs = 0;

  void init() {
    if (_initialised) return;
    _initialised = true;
    _sub = EventBus().on<NotificationShownEvent>((e) {
      unawaited(record(e.notification).catchError((_) {}));
    });
    // Shown what they were about (NotificationService.markSeen): the same
    // rule that withdraws them from the OS shade marks them read here.
    _seenSub = EventBus().on<NotificationsSeenEvent>((e) {
      // A conversation's row answers to its own id and to the notification
      // it last took in: a tap on that one reads the row.
      unawaited(_markSeenWhere((n) =>
              e.coversRow(
                  id: n.id, source: n.source, convo: n.convo, view: n.view) ||
              (e.id != null &&
                  n.last != null &&
                  e.coversRow(
                      id: n.last!,
                      source: n.source,
                      convo: n.convo,
                      view: n.view)))
          .catchError((_) {}));
    });
    ProfileService.instance.activeProfileNotifier.addListener(_reload);
    _loading = _load();
    unawaited(_loading);
  }

  /// The history load in flight. A notification recorded before it lands
  /// waits for it: the load REPLACES the list, so one raised at startup was
  /// recorded and then wiped off the bell by its own history arriving.
  Future<void>? _loading;

  /// Everything that was announced is on the bell, a conversation's
  /// messages included (2026-12-23): a notification the person saw on a card
  /// or in the system shade must be findable afterwards, and the bell is the
  /// one place for it. A conversation is one row ([StoredNotification.rowIdOf]).
  Future<void> record(XprsNotification n) async {
    await _loading;
    var incoming = StoredNotification.fromNotification(n);
    // Same id = same notification. Replace it in place instead of stacking
    // another copy on top of it -- and carry the OLD row's seen flag and
    // first-seen time onto the replacement. A repeat is not a new event: the
    // wapps re-ingest their backlog on every start, so without this a replay
    // both re-lights the bell and jumps the row to "Today". This makes
    // history.jsonl a second, independent dedupe guard, which matters because
    // the tag guard can lose a write (AnnouncedTagsStore's debounce).
    StoredNotification? prior;
    for (final e in items.value) {
      if (e.id == incoming.id) {
        prior = e;
        break;
      }
    }
    if (prior != null && incoming.last != null) {
      // A conversation's row. The notification it already took in, announced
      // again, changes nothing; a new one is news: the row is unread, moves
      // up, and counts one more since it was last read.
      if (prior.last == incoming.last) return;
      final wasSeen = prior.seen ?? _legacySeen(prior);
      incoming = incoming.copyWith(count: wasSeen ? 1 : prior.count + 1);
    } else if (prior != null) {
      incoming = incoming.copyWith(
        seen: prior.seen ?? _legacySeen(prior),
        timestamp: prior.timestamp,
      );
    }
    final next = [
      incoming,
      ...items.value.where((e) => e.id != incoming.id),
    ].take(maxItems).toList(growable: false);
    items.value = next;
    _recomputeUnread();
    try {
      await _persistItems(next);
    } catch (_) {}
  }

  /// The list was looked at: the bell has nothing left to say, so its
  /// number goes (2026-12-23: a count that stayed after the list was seen
  /// forced the person to open every conversation). What the list showed
  /// whole is read. A conversation's row shows only its newest words: it is
  /// [StoredNotification.shown], no longer counted, and stays unread (bold
  /// here, and with its own count in the wapp) until the conversation itself
  /// is opened.
  Future<void> markAllSeen() async {
    await _markSeenWhere((n) => n.last == null,
        shown: (n) => n.last != null);
    // Read in-app = read everywhere: drop the Android shade's event
    // notifications (and with them the launcher-icon dot). One lifecycle —
    // the shade must never disagree with the notification center.
    if (unreadCount.value == 0) {
      unawaited(platform.clearSystemNotifications());
    }
  }

  /// Flag every row matching [pick] as seen and persist. No-op when nothing
  /// changes, so a second call (page open then page close) costs nothing.
  ///
  /// [shown] picks the rows the list showed without reading them.
  Future<void> _markSeenWhere(bool Function(StoredNotification) pick,
      {bool Function(StoredNotification)? shown}) async {
    await _loading; // or the load lands afterwards with the unseen rows
    var changed = false;
    final next = <StoredNotification>[];
    for (final n in items.value) {
      if (n.seen != true && pick(n)) {
        changed = true;
        next.add(n.copyWith(seen: true));
      } else if (shown != null &&
          !n.shown &&
          !(n.seen ?? _legacySeen(n)) &&
          shown(n)) {
        changed = true;
        next.add(n.copyWith(seen: false, shown: true));
      } else {
        next.add(n.seen == null ? n.copyWith(seen: _legacySeen(n)) : n);
      }
    }
    // The watermark is still written so a downgrade, or a row this build has
    // not rewritten yet, keeps behaving.
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now > _seenMs) _seenMs = now;
    if (!changed) return;
    items.value = next;
    _recomputeUnread();
    try {
      final root = activeProfileRoot();
      // First, so its place in the line of writes is that of its list.
      await _persistItems(next);
      await root.writeString(_seenFile, '$_seenMs');
    } catch (_) {}
  }

  Future<void> clear() async {
    // Clears the visible history only. Deliberately does NOT touch
    // AnnouncedTagsStore: clearing the list must not re-arm announcement of
    // events that replay on the next start.
    items.value = const [];
    unreadCount.value = 0;
    unawaited(platform.clearSystemNotifications());
    try {
      final root = activeProfileRoot();
      await root.delete(_itemsFile);
      await root.delete(_seenFile);
    } catch (_) {}
  }

  @visibleForTesting
  void reset() {
    _sub?.cancel();
    _sub = null;
    _seenSub?.cancel();
    _seenSub = null;
    _initialised = false;
    _loading = null;
    _seenMs = 0;
    items.value = const [];
    unreadCount.value = 0;
    ProfileService.instance.activeProfileNotifier.removeListener(_reload);
  }

  void _reload() {
    _loading = _load();
    unawaited(_loading);
  }

  Future<void> _load() async {
    try {
      final root = activeProfileRoot();
      final seenRaw = await root.readString(_seenFile);
      _seenMs = int.tryParse((seenRaw ?? '').trim()) ?? 0;
      final raw = await root.readString(_itemsFile);
      if (raw == null || raw.trim().isEmpty) {
        items.value = const [];
        unreadCount.value = 0;
        return;
      }
      final loaded = <StoredNotification>[];
      for (final line in const LineSplitter().convert(raw)) {
        if (line.trim().isEmpty) continue;
        try {
          final decoded = jsonDecode(line);
          if (decoded is Map<String, dynamic>) {
            loaded.add(StoredNotification.fromJson(decoded));
          }
        } catch (_) {}
      }
      loaded.sort((a, b) => b.timestamp.compareTo(a.timestamp));
      items.value = loaded.take(maxItems).toList(growable: false);
      _recomputeUnread();
    } catch (_) {
      items.value = const [];
      unreadCount.value = 0;
    }
  }

  /// The write before this one. One after another, in the order the lists were
  /// made: two at once could leave the older list on the disk, and a
  /// notification that came while others were marked read was gone after a
  /// restart (2026-12-29).
  Future<void> _written = Future<void>.value();

  Future<void> _persistItems(List<StoredNotification> list) {
    final root = activeProfileRoot();
    final mine = _written.then((_) async {
      await root.createDirectory('notifications');
      await root.writeString(
        _itemsFile,
        list.map((n) => jsonEncode(n.toJson())).join('\n'),
      );
    });
    _written = mine.catchError((Object _) {});
    return mine;
  }

  /// A row written before the `seen` flag existed: fall back to the watermark
  /// this build still maintains, so the upgrade shows what the old build did.
  bool _legacySeen(StoredNotification n) =>
      n.timestamp.millisecondsSinceEpoch <= _seenMs;

  void _recomputeUnread() {
    unreadCount.value = items.value
        .where((n) => !n.shown && !(n.seen ?? _legacySeen(n)))
        .length;
  }
}
