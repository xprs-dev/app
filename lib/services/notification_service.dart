/*
 * NotificationService — unified notification surface for xprs.
 *
 * Every user-visible notification in XPRS (from host services or
 * from wapps) must go through this service. No wapp or service should
 * call ScaffoldMessenger or notify-send directly; routing through here
 * lets us add per-wapp mute settings, notification history, do-not-
 * disturb windows, and multi-backend delivery (in-app + system tray +
 * future: mesh relay) without touching every call site.
 *
 * Wire protocol for wapps (via hal_msg_send):
 *
 *   {"type":"notify",
 *    "level":"info|success|warning|error",
 *    "title":"...",
 *    "body":"...",
 *    "tag":"optional dedupe key",
 *    "scope":"app|system|both"}
 *
 * The host routes the message through this service from wapp_page's
 * _drainOutbox handler.
 */

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../platform/platform.dart' as platform;
import '../launcher/launcher.dart' show rootNavigatorKey;
import '../wapp/wapp_open.dart';
import 'announced_tags_store.dart';
import 'event_bus.dart';
import 'i18n/core_i18n.dart';
import 'log_service.dart';
import 'package:xprs_core/src/services/notifications/notification.dart';

// The data types live in the core (raised there through CoreHost.notify).
export 'package:xprs_core/src/services/notifications/notification.dart';

/// A delivery backend. Implementations must be side-effect-only —
/// throwing or hanging is silently swallowed by the service so a
/// broken backend cannot starve the others.
abstract class NotificationBackend {
  String get name;

  /// Whether this backend handles [scope]. Returning false causes the
  /// service to skip this backend for that delivery.
  bool handlesScope(NotificationScope scope);

  Future<void> show(XprsNotification n);
}

// ── In-app display ──────────────────────────────────────────────────
//
// There is deliberately no InAppNotificationBackend. In-app display is
// handled by [NotificationLayer] (see below) — it subscribes directly
// to [NotificationShownEvent] on the [EventBus] and maintains a stack
// of visible cards. Using an overlay instead of ScaffoldMessenger
// lets multiple notifications be visible simultaneously (Android-style
// stacking), which SnackBar cannot do — it queues and shows one at a
// time, replacing the current one when a new one arrives.

// ── System tray backend (Linux / macOS) ─────────────────────────────

class SystemTrayNotificationBackend implements NotificationBackend {
  @override
  String get name => 'system-tray';

  @override
  bool handlesScope(NotificationScope scope) =>
      scope == NotificationScope.system || scope == NotificationScope.both;

  @override
  Future<void> show(XprsNotification n) async {
    // Not while the user is looking at the app. A system heads-up drops a bar
    // over the top of whatever they are reading — including the very chat the
    // notification is about — and the in-app card (bottom of the screen, and
    // tappable) already tells them. The tray is for when they are elsewhere.
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      return;
    }
    // Native OS routing (notify-send / osascript) lives in the
    // platform abstraction so this file stays dart:io-free and the
    // web build can compile it. On web the call is a no-op; the
    // in-app NotificationLayer is the only source of truth.
    // A host notification with a page of its own (`host:updates`) is routed
    // like a wapp: Android carries it in xprs://open?wapp=.
    final wapp = n.source.startsWith('wapp:')
        ? n.source.substring(5)
        : (isHostNotificationTarget(n.source) ? n.source : null);
    // NOT awaited: a toast with a button stays up until it is answered or
    // times out, and the notification service has other backends to run.
    unawaited(platform
        .showSystemNotification(
      title: n.title,
      body: n.body,
      error: n.level == NotificationLevel.error,
      // Android routes taps through xprs://open — hand over the wapp
      // folder and the conversation so the tap can land on the thread.
      wapp: wapp,
      convo: n.convo,
      view: n.view,
      id: NotificationService.idOf(n),
      picture: n.picture,
      actions: n.actions,
      onAct: (act) => NotificationService.instance.act(NotificationService.idOf(n), act),
    )
        .then((acted) async {
      if (!acted || wapp == null || wapp.isEmpty) return;
      // Worth a line: a notification that was ACTED on is the one moment the
      // app is asked to be somewhere, and when it fails to arrive there is
      // nothing else to read afterwards.
      LogService.instance.add(
          'Notification opened: wapp=$wapp view=${n.view ?? ''}');
      // The same door the in-app card and the Android tray tap go through.
      await platform.raiseAppWindow();
      await openNotificationTarget(
        wapp,
        convo: n.convo,
        view: n.view,
        notificationId: NotificationService.idOf(n),
        navigator: rootNavigatorKey.currentState,
      );
    }));
  }
}

// ── Service ─────────────────────────────────────────────────────────

class NotificationService with WidgetsBindingObserver {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  // ── Seen: one rule for every notification, from every wapp ──────────
  //
  // A notification is SEEN once the person has been shown what it is about:
  // the conversation it names (`convo`), the view it names (`view`), or, when
  // it names neither, its wapp. Seen means it leaves the OS shade and the bell.
  // Nothing here knows any wapp: the page that hosts a wapp says what it is
  // showing ([viewing]), whichever wapp that is, and this decides. The same
  // rule keeps a notification about what is on screen from being raised at all
  // ([show]), whichever engine raised it.

  /// Whether a notification from [nSource] about [nConvo]/[nView] is about the
  /// target ([source], [convo], [view]) the person is being shown.
  static bool isAbout({
    required String nSource,
    String? nConvo,
    String? nView,
    required String source,
    String? convo,
    String? view,
  }) {
    if (nSource != source) return false;
    if ((nConvo ?? '').isNotEmpty) return nConvo == convo;
    if ((nView ?? '').isNotEmpty) return nView == view;
    return true; // about the wapp itself: seen once any of it is on screen
  }

  /// The one identity of a notification, everywhere it is shown: its bell
  /// row, its in-app card, its entry in the OS shade and the link a tap on
  /// that entry carries (`xprs://open?...&n=<id>`). The tag when there is one
  /// (the same event announced twice is the same notification), otherwise its
  /// instant and source.
  static String idOf(XprsNotification n) =>
      (n.tag != null && n.tag!.isNotEmpty)
          ? n.tag!
          : '${n.timestamp.microsecondsSinceEpoch}:${n.source}';

  /// The pages showing something a notification can be about, the one in
  /// front last. A stack, because a host page (Updates) opens over a wapp
  /// page and, closed again, leaves that wapp page on screen.
  final List<({String source, String? convo, String? view})> _shown = [];
  ({String source, String? convo, String? view})? get _onScreen =>
      _shown.isEmpty ? null : _shown.last;
  bool _foreground = true;

  /// A page is showing [convo] or [view] of [source] (or [source] with
  /// neither): a wapp page (`wapp:<name>`), or a host page through
  /// [NotificationTargetView] (`host:updates`). Cheap to call on every build:
  /// it acts only on a change.
  void viewing(String source, {String? convo, String? view}) {
    final c = (convo ?? '').isEmpty ? null : convo;
    final v = (view ?? '').isEmpty ? null : view;
    final s = _onScreen;
    if (s != null && s.source == source && s.convo == c && s.view == v) return;
    _shown.removeWhere((e) => e.source == source);
    _shown.add((source: source, convo: c, view: v));
    if (_foreground) markSeen(source, convo: c, view: v);
  }

  /// The page for [source] is gone; nothing of it is on screen.
  void leftView(String source) {
    _shown.removeWhere((e) => e.source == source);
  }

  /// The person has been shown this target: withdraw the notifications about
  /// it from the OS shade, and mark them seen on the bell. [all] is a screen
  /// that lists every notification of [source] (a wapp's own notifications
  /// panel): looking at it is seeing all of them.
  void markSeen(String source, {String? convo, String? view, bool all = false}) {
    EventBus().fire(
        NotificationsSeenEvent(source, convo: convo, view: view, all: all));
    // The shade files a notification under what its tap opens: the wapp
    // folder, or the host page's own source (`host:updates`).
    final target = source.startsWith('wapp:')
        ? source.substring(5)
        : (isHostNotificationTarget(source) ? source : '');
    if (target.isNotEmpty) {
      unawaited(platform.withdrawSystemNotifications(
          wapp: target, convo: convo, view: view, all: all));
    }
  }

  /// This ONE notification is done with: it was opened (a tap on it in the
  /// Android shade, on the desktop toast, on its in-app card or on its row),
  /// or what it said stopped being true (a wapp's `notify.resolve`). It is
  /// marked read on the bell and leaves the shade and the cards, whatever
  /// else its source still has unread. [source], when given, limits it to
  /// that source's notification: a wapp resolves only its own.
  void markSeenById(String id, {String? source}) {
    if (id.isEmpty) return;
    EventBus().fire(NotificationsSeenEvent.one(id, source: source));
    unawaited(platform.withdrawSystemNotificationById(id));
  }

  /// The button [act] of notification [id] was pressed, wherever it was shown:
  /// whoever raised it hears it, and it is read.
  void act(String id, String act) {
    for (final n in history.reversed) {
      if (idOf(n) != id) continue;
      markSeenById(id);
      n.onAct?.call(act);
      return;
    }
  }

  bool _onScreenNow(XprsNotification n) {
    final s = _onScreen;
    if (!_foreground || s == null) return false;
    return isAbout(
        nSource: n.source,
        nConvo: n.convo,
        nView: n.view,
        source: s.source,
        convo: s.convo,
        view: s.view);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    // Coming back to a screen is being shown it again: what arrived about it
    // while the app was away was posted to the shade, and is seen now.
    final s = _onScreen;
    if (_foreground && s != null) markSeen(s.source, convo: s.convo, view: s.view);
  }

  final List<NotificationBackend> _backends = [];

  /// Rolling in-memory history. Capped at [maxHistory]. Reserved for a
  /// future history / debug UI.
  final List<XprsNotification> history = [];
  static const int maxHistory = 200;

  EventSubscription<ErrorEvent>? _errorSub;
  bool _initialised = false;

  /// One-shot initialiser. On desktop platforms registers the system
  /// tray backend. Subscribes to [ErrorEvent] so internal errors
  /// auto-surface as error-level notifications. In-app display is
  /// handled separately by [NotificationLayer] subscribing to
  /// [NotificationShownEvent] — nothing to do here for that channel.
  ///
  /// Must be called exactly once — second calls are no-ops.
  void init() {
    if (_initialised) return;
    _initialised = true;
    // A headless engine has no lifecycle and nothing on screen.
    final lc = WidgetsBinding.instance.lifecycleState;
    _foreground = lc == null || lc == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);

    // The system-tray backend defers its actual per-OS routing to
    // the platform abstraction, so we always register it — on web
    // its show() becomes a no-op anyway.
    _backends.add(SystemTrayNotificationBackend());

    _errorSub = EventBus().on<ErrorEvent>((e) {
      show(XprsNotification(
        level: NotificationLevel.error,
        title: tr('common.error'),
        body: e.message,
        source: e.source,
        scope: NotificationScope.app,
      ));
    });

    // Tagged notifications buffered before the persisted announce set was
    // readable go back through the guard as soon as it is.
    unawaited(AnnouncedTagsStore.instance.ready.then((_) => _flushPending()));
  }

  void _flushPending() {
    if (_pending.isEmpty) return;
    final batch = List<XprsNotification>.of(_pending);
    _pending.clear();
    for (final n in batch) {
      show(n);
    }
  }

  /// Who [XprsNotification.from] is to the person: the name to show for
  /// that address and their picture's bytes, or null for nothing known.
  /// Wired at boot (lib/boot/core_host_app.dart).
  static ({String? name, Uint8List? picture})? Function(String from)? senderOf;

  /// [n] naming its sender: their name where the address was (the title, and
  /// the `<address>: ` a room's line starts with) and their picture.
  XprsNotification _named(XprsNotification n) {
    final from = n.from, look = senderOf;
    if (from == null || from.isEmpty || look == null || n.picture != null) {
      return n;
    }
    final s = look(from);
    if (s == null) return n;
    final name = s.name;
    var title = n.title, body = n.body;
    if (name != null && name.isNotEmpty && name != from) {
      title = title.replaceAll(from, name);
      if (body != null && body.startsWith('$from: ')) {
        body = '$name: ${body.substring(from.length + 2)}';
      }
    }
    return n.withSender(title: title, body: body, picture: s.picture);
  }

  /// Tagged notifications that arrived before [AnnouncedTagsStore] finished
  /// loading the active profile's announced set. Replayed through [show]'s
  /// guard once the store is ready, so boot-time behavior does not depend on
  /// load-vs-event timing.
  final List<XprsNotification> _pending = [];

  /// Dispatch [n] to every backend that declares it handles the
  /// notification's scope. Backend errors are swallowed so one broken
  /// backend cannot prevent the others from firing.
  ///
  /// A notification carrying a [XprsNotification.tag] is announced once,
  /// ever, ACROSS RESTARTS: the tag is its identity, persisted per profile by
  /// [AnnouncedTagsStore]. Wapps re-subscribe and re-ingest their backlog on
  /// every start (Social answers its inbox out of its store, Mail replays the
  /// relay backlog), so a process-lifetime guard would re-announce — and
  /// re-mark unread — everything the user already saw.
  ///
  /// Returns whether the user was actually told: false when the tag was
  /// already announced, and false when the notification was buffered until the
  /// guard finishes loading. Callers that mirror a notification somewhere else
  /// — a launcher badge, say — must not act on a suppressed duplicate: it told
  /// the user nothing.
  bool show(XprsNotification n) {
    n = _named(n);
    final tag = n.tag;
    if (tag != null && tag.isNotEmpty) {
      final guard = AnnouncedTagsStore.instance;
      if (!guard.loaded) {
        _pending.add(n);
        return false;
      }
      // Already announced. Showing it again would tell the user something
      // happened when nothing did.
      if (guard.contains(tag)) return false;
      guard.add(tag);
    }
    // About what the person is looking at right now: the screen already says
    // it, so there is nothing to raise (and, tagged, nothing to raise later).
    if (_onScreenNow(n)) return false;
    history.add(n);
    if (history.length > maxHistory) {
      history.removeAt(0);
    }
    EventBus().fire(NotificationShownEvent(n));
    for (final backend in _backends) {
      if (!backend.handlesScope(n.scope)) continue;
      unawaited(backend.show(n).catchError((_) {}));
    }
    return true;
  }

  /// Test helper — resets internal state so tests don't leak across
  /// cases. Not used at runtime.
  @visibleForTesting
  void reset() {
    // Only init() added it, and a test that never ran init has no binding.
    if (_initialised) WidgetsBinding.instance.removeObserver(this);
    _shown.clear();
    _foreground = true;
    _errorSub?.cancel();
    _errorSub = null;
    _backends.clear();
    history.clear();
    _pending.clear();
    _initialised = false;
  }
}

/// Fired on [EventBus] after a notification is handed to backends.
/// History / debug UIs and [NotificationLayer] subscribe to this for
/// live updates.
/// Fired when the person has been shown what notifications from [source]
/// about [convo]/[view] were about ([NotificationService.markSeen]). The bell
/// and the in-app cards drop what matches ([NotificationService.isAbout]).
class NotificationsSeenEvent extends AppEvent {
  final String source;
  final String? convo;
  final String? view;
  final bool all;

  /// One notification by its identity ([NotificationService.idOf]) rather
  /// than everything about a target; [source] then only narrows it, and may
  /// be empty.
  final String? id;
  NotificationsSeenEvent(this.source, {this.convo, this.view, this.all = false})
      : id = null;
  NotificationsSeenEvent.one(String this.id, {String? source})
      : source = source ?? '',
        convo = null,
        view = null,
        all = false;

  bool covers(XprsNotification n) => coversRow(
      id: NotificationService.idOf(n),
      source: n.source,
      convo: n.convo,
      view: n.view);

  /// The same question for a stored row, which is no [XprsNotification].
  bool coversRow({
    required String id,
    required String source,
    String? convo,
    String? view,
  }) {
    if (this.id != null) {
      return id == this.id && (this.source.isEmpty || source == this.source);
    }
    return all
        ? source == this.source
        : NotificationService.isAbout(
            nSource: source,
            nConvo: convo,
            nView: view,
            source: this.source,
            convo: this.convo,
            view: this.view);
  }
}

/// A host page that a notification can be about (Updates, the archiver):
/// while it is shown, the notifications of [source] are seen, the same as a
/// wapp page showing its wapp. Wrap the page's own build in it, so every way
/// in counts, not only a tap on the notification.
class NotificationTargetView extends StatefulWidget {
  final String source;
  final Widget child;
  const NotificationTargetView(
      {super.key, required this.source, required this.child});

  @override
  State<NotificationTargetView> createState() => _NotificationTargetViewState();
}

class _NotificationTargetViewState extends State<NotificationTargetView> {
  @override
  void initState() {
    super.initState();
    // After the frame: marking seen updates other widgets (the bell).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) NotificationService.instance.viewing(widget.source);
    });
  }

  @override
  void dispose() {
    NotificationService.instance.leftView(widget.source);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class NotificationShownEvent extends AppEvent {
  final XprsNotification notification;
  NotificationShownEvent(this.notification);
}

// ── NotificationLayer — stacking in-app overlay ──────────────────────
//
// Wrap the app's home with this widget to get Android-style stacking
// notifications. Each [NotificationShownEvent] with scope other than
// system-only pushes a new card onto the visible stack at the top-
// right. Cards auto-dismiss after 3 seconds (info/success) or 6
// seconds (warning/error). Maximum of [maxVisible] cards at once;
// older ones are evicted when the stack overflows. Each card has a
// manual close button.

class NotificationLayer extends StatefulWidget {
  final Widget child;
  const NotificationLayer({super.key, required this.child});

  @override
  State<NotificationLayer> createState() => _NotificationLayerState();
}

class _NotificationLayerState extends State<NotificationLayer> {
  static const int maxVisible = 5;

  final List<_VisibleNotification> _visible = [];
  EventSubscription<NotificationShownEvent>? _sub;
  EventSubscription<NotificationsSeenEvent>? _seenSub;
  int _nextKey = 0;

  @override
  void initState() {
    super.initState();
    _sub = EventBus().on<NotificationShownEvent>(_onShown);
    // A card about what the person has just been shown has said its piece.
    _seenSub = EventBus().on<NotificationsSeenEvent>((e) {
      if (!mounted || !_visible.any((v) => e.covers(v.notification))) return;
      setState(() => _visible.removeWhere((v) => e.covers(v.notification)));
    });
  }

  void _onShown(NotificationShownEvent e) {
    final n = e.notification;
    // Skip system-only scope — that's for the OS tray, not in-app.
    if (n.scope == NotificationScope.system) return;
    if (!mounted) return;

    final entry = _VisibleNotification(n, _nextKey++);
    setState(() {
      _visible.add(entry);
      while (_visible.length > maxVisible) {
        _visible.removeAt(0);
      }
    });

    // A question waits longer than a word; after that it is in the bell.
    final durationMs = n.actions.isNotEmpty
        ? 30000
        : n.level == NotificationLevel.error
            ? 6000
            : 3000;
    Future.delayed(Duration(milliseconds: durationMs), () {
      if (!mounted) return;
      setState(() => _visible.removeWhere((v) => v.key == entry.key));
    });
  }

  void _dismiss(int key) {
    setState(() => _visible.removeWhere((v) => v.key == key));
  }

  @override
  void dispose() {
    _sub?.cancel();
    _seenSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Phones get the banner at the BOTTOM, full width; desktop keeps the
    // stacked cards top-right. A 340px card pinned top-right is a desktop
    // shape: on a 720px phone it lands under the status bar, away from the
    // thumb, and a like on your own message went unnoticed entirely.
    final w = MediaQuery.of(context).size.width;
    final phone = w < 600;
    final inset = MediaQuery.of(context).padding;
    return Stack(
      children: [
        widget.child,
        if (_visible.isNotEmpty)
          Positioned(
            top: phone ? null : 16,
            bottom: phone ? inset.bottom + 12 : null,
            right: phone ? 12 : 16,
            left: phone ? 12 : null,
            width: phone ? null : 340,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              // stretch so each card gets the full 340px width from
              // the Positioned. With `end` the cards receive unbounded
              // width constraints and the Row/Expanded chain inside
              // each card cannot resolve, causing a 99k-pixel overflow.
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final v in _visible)
                  Padding(
                    key: ValueKey(v.key),
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _NotificationCard(
                      notification: v.notification,
                      onDismiss: () => _dismiss(v.key),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _VisibleNotification {
  final XprsNotification notification;
  final int key;
  _VisibleNotification(this.notification, this.key);
}

class _NotificationCard extends StatelessWidget {
  final XprsNotification notification;
  final VoidCallback onDismiss;
  const _NotificationCard({
    required this.notification,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final n = notification;
    final color = switch (n.level) {
      NotificationLevel.info => Colors.blueGrey.shade800,
      NotificationLevel.success => Colors.green.shade800,
      NotificationLevel.warning => Colors.orange.shade900,
      NotificationLevel.error => Colors.red.shade900,
    };
    final icon = switch (n.level) {
      NotificationLevel.info => Icons.info_outline,
      NotificationLevel.success => Icons.check_circle_outline,
      NotificationLevel.warning => Icons.warning_amber_outlined,
      NotificationLevel.error => Icons.error_outline,
    };
    // A notification about something ("X liked your message") is only useful if
    // it takes you to that something. The Android tray tap already routes
    // through xprs://open -> openWappByFolder; the in-app card was a dead
    // rectangle, so a like told you it happened and then left you to find it.
    final wapp = n.source.startsWith('wapp:')
        ? n.source.substring(5)
        : (isHostNotificationTarget(n.source) ? n.source : '');
    final canOpen = wapp.isNotEmpty;
    return Material(
      color: color,
      elevation: 6,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: canOpen
            ? () {
                onDismiss();
                unawaited(openNotificationTarget(
                  wapp,
                  convo: n.convo,
                  view: n.view,
                  notificationId: NotificationService.idOf(n),
                  navigator: rootNavigatorKey.currentState,
                ));
              }
            : null,
        child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: Colors.white, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    n.title,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                  ),
                  if (n.body != null && n.body!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      n.body!,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                      ),
                    ),
                  ],
                  if (n.actions.isNotEmpty)
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final a in n.actions.entries)
                          TextButton(
                            style: TextButton.styleFrom(
                                foregroundColor: Colors.white),
                            onPressed: () => NotificationService.instance
                                .act(NotificationService.idOf(n), a.key),
                            child: Text(a.value),
                          ),
                      ],
                    ),
                ],
              ),
            ),
            // No IconButton here — IconButton's built-in Tooltip
            // requires an Overlay ancestor, which NotificationLayer
            // does not have when installed via MaterialApp.builder
            // (it sits above the Navigator's Overlay). Using a plain
            // InkWell keeps the tap target without the tooltip.
            InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: onDismiss,
              child: const Padding(
                padding: EdgeInsets.all(6),
                child: Icon(Icons.close, size: 16, color: Colors.white70),
              ),
            ),
          ],
        ),
        ),
      ),
    );
  }
}

/// "X liked your message" — the user-facing half of a reaction.
///
/// A like that only moves a counter is a like the recipient never learns
/// about; the tally is on a screen they are usually not looking at. Generic
/// conversation semantics, so it lives with the store rather than in a wapp:
/// the store is what knows whose message was liked.
XprsNotification likeNotification({
  required String wappName,
  required String convo,
  required String from,
  required Map<String, dynamic> message,
}) {
  var text = (message['text'] ?? '').toString().replaceAll('\n', ' ').trim();
  if (text.length > 80) text = '${text.substring(0, 80)}…';
  return XprsNotification(
    level: NotificationLevel.info,
    title: tr('notifications.liked', {'from': from}),
    body: text.isEmpty ? null : text,
    source: 'wapp:$wappName',
    tag: 'like:$convo:${message['mid'] ?? ''}:$from',
    scope: NotificationScope.both,
    convo: convo,
  );
}
