import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:xprs_core/src/services/xprs/xprs_presence.dart' show xprsNetworkOf;

import '../conversation_store.dart';
import '../../../services/reticulum/rns_service.dart';
import '../../../profile/station_avatar.dart';
import '../../../services/i18n/core_i18n.dart';
import 'chat_palette.dart';
import 'generated_avatar.dart';
import 'chat_view_field.dart';
import 'compose_draft.dart' show sealedFits;

/// What the menu of room [at] offers on a narrow screen, as the command each
/// item sends (`<field>_<name>`), in the order shown. Read from what the wapp
/// states on the room's rail entry in [rows]: `page` (it has a page of its
/// own: members, name, picture; a wapp that does not say is taken to have
/// one), `share` (it can be passed on as a link). A folder where
/// [canFolder]; the bell only for an [open] conversation.
List<String> roomsBarOffers(
  List<Map<String, dynamic>> rows,
  String at, {
  required bool open,
  bool canFolder = false,
}) {
  bool says(String word, bool value) =>
      rows.any((r) => r['id'] == at && r[word] == value);
  return [
    if (!says('page', false)) 'members',
    if (says('share', true)) 'share',
    if (canFolder) 'new',
    if (open) 'notify',
  ];
}

/// `$type:"rooms"` — a Discord-like chat layout, driven entirely by the wapp.
///
/// A thin left icon rail of rooms that expands on a left→right drag into a panel
/// of room names + the nested sub-room tree (a `+` creates a room, a bottom gear
/// opens settings); a center chat pane; and a member list that slides in from the
/// right. The widget is app-agnostic: it renders the room list, chat messages and
/// members it is given, and reports taps back. NIP-72 / moderation semantics live
/// in the wapp.
///
/// Data in: `ui.rooms.set {rooms:[{id,name,icon,parent,depth,nest,unread,selected}]}`
/// (`nest`: the wapp lets this station add a folder below that room)
/// for the rail, the usual `ui.convo.*` for the open room's messages, and
/// the header's people button, which asks the host to open the members panel.
class RoomsField extends StatefulWidget {
  /// Rail rooms, pre-ordered (root first, children after their parent).
  final List<Map<String, dynamic>> rooms;

  /// Message store; the open room's messages are `store.items[openId]?.messages`.
  final ConversationStore store;

  /// The selected room id (whose chat is shown), or null.
  final String? openId;

  final void Function(String id) onOpenRoom;
  final void Function(String id, String text, String parent) onSend;

  /// A heart on message [mid] in conversation [id], or taking it back.
  final void Function(String id, String mid, bool on)? onLike;
  /// "New folder": add a room below [parentId]. Offered on a room's menu and
  /// in its header only where its rail entry says `nest`.
  final void Function(String parentId) onNewRoom;

  /// "New chat" — find a PERSON (NomadNet/LXMF peer, callsign, npub) and start
  /// a direct conversation. Distinct from onNewRoom, which creates a place.
  final VoidCallback? onNewChat;

  /// The header's people button: open the members panel for the open room.
  final void Function() onMembers;
  final void Function(String from)? onSenderTap;

  /// A message's Info page opened (ChatViewField.onInfo), and one of ours
  /// waiting for a key sent unsealed (ChatViewField.onSendPlain).
  final void Function(Map<String, dynamic> m)? onInfo;
  final void Function(Map<String, dynamic> m)? onSendPlain;
  final void Function(String mid)? onReveal;

  /// Flip the private/plain form for the next message (docs/XPRS.md 9.2).
  final VoidCallback? onTogglePrivacy;

  /// Correct, withdraw, or list the versions of a message (XPRS.md 7.8).
  final void Function(Map<String, dynamic> m, String text)? onEdit;
  final void Function(Map<String, dynamic> m)? onUnsend;

  /// One of our own messages, to be sent again as it was.
  final void Function(Map<String, dynamic> m)? onRepeat;
  final void Function(Map<String, dynamic> m)? onHistory;
  final bool privacyOn;

  /// Long-press bubble actions, same contract as the conversations widget:
  /// hide one message (by its content key) / block its sender. The rooms
  /// layout embeds the same chat view, and without these the ONLY layout most
  /// users see had no way to make a spammy sender go away.
  final void Function(String id, String key)? onHide;
  final void Function(String from)? onBlock;

  /// "Message <sender> directly" from a room bubble: the host asks the wapp to
  /// open (or create) the 1:1 with that callsign.
  final void Function(String from)? onDirectMessage;

  /// Mentions and group names in the open room (XPRS.md 7.5.2, 7.5.3): the
  /// taps, the completions asked for while typing, and muting a sender's
  /// mentions. Passed to the room's ChatViewField as they are.
  final void Function(String call)? onMention;
  final void Function(String call, String from)? onMentionFrom;

  /// This person's callsign (ChatViewField.self).
  final String self;
  final void Function(String name)? onGroup;
  final void Function(String room, String q)? onSuggest;
  final void Function(String from, bool mute)? onMuteMentions;

  /// Pick a file to send with the next message. Returns the `file:` token the
  /// core minted for it, or null when the user backed out. The rooms layout is
  /// the one most people ever see, and without this it was the only chat in
  /// the app that could not send a picture.
  final Future<String?> Function()? onAttach;

  /// Late words (ConversationStore.marks): the marked messages of room [id]
  /// that have now been on screen, and a message the view wants the rows
  /// down to before it jumps there.
  final void Function(String id, List<String> mids)? onMarksSeen;
  final void Function(String id, String mid)? onAround;

  /// The open room [id] scrolled near its oldest message [mid]: the page
  /// before it, please (ChatViewField.onOlder).
  final void Function(String id, String mid)? onOlder;

  /// Conversations the person archived, and how many of them hold unread.
  /// When there are any, an "Archived" row heads the list and [onArchived]
  /// opens them.
  final int archivedCount;
  final int archivedUnread;
  final VoidCallback? onArchived;

  /// The three-dots menu on a row: archive the conversation, or delete it.
  final void Function(String id)? onArchive;

  /// "Share link" on a room the wapp marked `share`: the wapp shows the link.
  final void Function(String id)? onShare;
  final void Function(String id)? onDelete;

  /// Turn a conversation's notifications on or off. The wapp owns the
  /// switch and states it as the row's `muted` flag, which is what the menu
  /// entry, the row's bell and the header's bell draw.
  final void Function(String id)? onToggleNotify;

  /// "Mark all as read" on a row's menu: the conversation and the folders
  /// below it ([folders], their ids) read as seen without being opened. The
  /// wapp owns the counts and restates each row.
  final void Function(String id, List<String> folders)? onMarkRead;

  /// A phone's navigation INTO a group (the narrow layout only). The list
  /// shows the groups and conversations, and nothing below them; a group
  /// that has folders opens on [browseId], its own list: the group's
  /// conversation first ("General"), then its folders, and "New folder"
  /// where the wapp allows one. The host holds the position and draws the
  /// way back, as the breadcrumb in its one bar ([hostHeader]): this widget
  /// only reports where a tap leads through [onBrowse].
  final String? browseId;
  final void Function(String? id)? onBrowse;

  /// The host's bar names the open room and carries its buttons, so the
  /// room draws no header row of its own under it.
  final bool hostHeader;

  /// Read ahead of a tap (the wapp declares `"warm": true` on its rooms
  /// group): called with a room whose row is on screen and whose messages
  /// the store does not hold, one room per idle turn, each room once while
  /// this list lives. Null: nothing is read before a room is opened.
  final void Function(String id)? onWarm;

  const RoomsField({
    super.key,
    this.onTogglePrivacy,
    this.onEdit,
    this.onUnsend,
    this.onRepeat,
    this.onHistory,
    this.privacyOn = true,
    required this.rooms,
    required this.store,
    required this.openId,
    required this.onOpenRoom,
    required this.onSend,
    this.onLike,
    required this.onNewRoom,
    this.onNewChat,
    required this.onMembers,
    this.onSenderTap,
    this.onInfo,
    this.onSendPlain,
    this.onReveal,
    this.onHide,
    this.onBlock,
    this.onDirectMessage,
    this.onMention,
    this.onMentionFrom,
    this.self = '',
    this.onGroup,
    this.onSuggest,
    this.onMuteMentions,
    this.onAttach,
    this.onMarksSeen,
    this.onAround,
    this.onOlder,
    this.onWarm,
    this.archivedCount = 0,
    this.archivedUnread = 0,
    this.onArchived,
    this.onArchive,
    this.onShare,
    this.onDelete,
    this.onToggleNotify,
    this.onMarkRead,
    this.browseId,
    this.onBrowse,
    this.hostHeader = false,
  });

  @override
  State<RoomsField> createState() => _RoomsFieldState();
}

class _RoomsFieldState extends State<RoomsField> {
  // ── reading ahead of a tap (performance.md 8.51) ──────────────────
  // The rows on screen name their rooms as they are built ([_roomTile]);
  // one room is asked for per idle turn of the scheduler (no frame due, no
  // animation running), and only while the list is what is shown. No timer:
  // a turn asks for the next one, and the chain ends with the queue.
  static const int _warmMost = 24;
  final Set<String> _warmSeen = {};
  final List<String> _warmQueue = [];
  bool _warmDue = false;

  void _warmWant(String id) {
    if (widget.onWarm == null || _warmSeen.length >= _warmMost) return;
    if (!_warmSeen.add(id)) return;
    _warmQueue.add(id);
  }

  void _warmKick() {
    if (_warmDue || _warmQueue.isEmpty || widget.onWarm == null) return;
    _warmDue = true;
    SchedulerBinding.instance.scheduleTask<void>(() {
      _warmDue = false;
      // A room is open, or the list is gone: the next build of the list
      // takes it up again.
      if (!mounted || widget.openId != null || _warmQueue.isEmpty) return;
      final id = _warmQueue.removeAt(0);
      // Already held (it was opened, or its messages arrived): nothing to ask.
      if (widget.store.items[id]?.messages.isEmpty ?? true) widget.onWarm!(id);
      _warmKick();
    }, Priority.idle);
  }

  static const double _collapsed = 64;
  static const double _expanded = 248;
  static const double _threshold = 150;
  double _railW = _collapsed;

  bool get _railExpanded => _railW > _threshold;

  void _dragUpdate(DragUpdateDetails d) {
    _userSized = true; // the user's width choice outranks the auto sizing
    setState(() => _railW = (_railW + d.delta.dx).clamp(_collapsed, _expanded));
  }

  void _dragEnd(DragEndDetails d) {
    setState(() => _railW = _railExpanded ? _expanded : _collapsed);
  }

  /// Wide layouts open with the rail EXPANDED (names visible); narrow ones
  /// collapse it, because there the rail OVERLAYS the chat and an expanded
  /// one hides the conversation you just opened. Re-evaluated whenever the
  /// width crosses the threshold (a resized desktop window is the same
  /// problem as a phone), but the user's own drag wins from then on.
  bool _userSized = false;
  double? _autoW;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    // Tell the store which room is on screen, exactly as ConversationsField
    // does. Without it the store believed NOTHING was open, so a message
    // arriving in the very thread the user was reading bumped its unread
    // badge — a "1" sitting on the row you are looking at.
    widget.store.openId = widget.openId;
    final open = widget.openId;
    if (open != null) widget.store.clearUnread(open);
    // After this frame, when the list is what it drew: the rows it built
    // have named their rooms by then.
    if (open == null && widget.onWarm != null) {
      SchedulerBinding.instance.addPostFrameCallback((_) => _warmKick());
    }
    return LayoutBuilder(
      builder: (ctx, c) {
        if (!_userSized) {
          final want = c.maxWidth >= 900 ? _expanded : _collapsed;
          if (_autoW != want) {
            _autoW = want;
            _railW = want;
          }
        }
        _narrowNow = c.maxWidth < 640;
        if (!_narrowNow) return _wide(cs);
        return _narrow(cs, c.maxWidth);
      },
    );
  }

  Widget _railBox(ColorScheme cs) => GestureDetector(
    onHorizontalDragUpdate: _dragUpdate,
    onHorizontalDragEnd: _dragEnd,
    behavior: HitTestBehavior.opaque,
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      width: _railW,
      color: ChatPalette.windowBg,
      child: _rail(cs),
    ),
  );

  // Wide (tablet/desktop): all three panes side by side.
  Widget _wide(ColorScheme cs) {
    return Row(
      children: [
        _railBox(cs),
        const VerticalDivider(
            width: 1, thickness: 1, color: ChatPalette.divider),
        Expanded(child: _chat(cs)),
      ],
    );
  }

  // Narrow (phone): the chat keeps full width behind a collapsed rail; the
  // expanded rail and the member panel OVERLAY it (Discord-mobile style) with a
  // tap-to-close scrim, so the chat is never squeezed.
  // Narrow (phone): the standard list<->detail pattern. No room open — the
  // conversation list fills the screen. A room open — the chat fills the
  // screen, and the ONE back arrow (the wapp AppBar's, wired by the host)
  // returns to the list. The old layout kept a collapsed rail beside the chat
  // and grew a second arrow in the thread header; two stacked back buttons
  // with different meanings helped nobody.
  Widget _narrow(ColorScheme cs, double maxW) {
    if (widget.openId == null) {
      _railW = _expanded; // list fills the screen
      final at = widget.browseId;
      if (_browse && at != null && roomsKids(widget.rooms, at).isNotEmpty) {
        return Material(color: ChatPalette.windowBg, child: _folders(cs, at));
      }
      return Material(color: ChatPalette.windowBg, child: _rail(cs));
    }
    return _chat(cs);
  }

  /// A phone walks INTO a group instead of unfolding it in the list.
  bool _narrowNow = false;
  bool get _browse => _narrowNow && widget.onBrowse != null;

  /// What is inside the group [at]: its own conversation and its folders
  /// (the busiest first). Nothing else: adding a folder is an act, and acts
  /// are in the bar's menu, not a row among the folders.
  Widget _folders(ColorScheme cs, String at) {
    final self = widget.rooms.where((r) => r['id'] == at).toList();
    final kids = roomsKids(widget.rooms, at)
      ..sort((a, b) => _rank(b).compareTo(_rank(a)));
    // Built as they scroll in (see [_rail]).
    return SafeArea(
      right: false,
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 6),
        itemCount: self.length + kids.length,
        itemBuilder: (_, i) => i < self.length
            ? _roomTile(cs, self[i], true, general: true)
            : _roomTile(cs, kids[i - self.length], true),
      ),
    );
  }

  int _rank(Map<String, dynamic> r) {
    final id = '${r['id'] ?? ''}';
    final ts = widget.store.items[id]?.activityTs ?? 0;
    if (ts > 0) return ts;
    final seen = (r['seen'] as num?)?.toInt() ?? 0;
    return seen > 0 ? seen * 1000 : 0; // wapp reports epoch SECONDS
  }

  Widget _rail(ColorScheme cs) {
    final expanded = _railExpanded;
    return SafeArea(
      right: false,
      child: Column(
        children: [
          Expanded(child: Builder(builder: (_) {
            // Only the rows on screen are built, as they scroll in: every
            // row was built on every redraw of the page (a receipt, a
            // reaction, any message in any room), each one asking for its
            // name, its presence and what was last said (performance.md
            // 8.36).
            final rows = _byRecency();
            final head =
                widget.archivedCount > 0 && widget.onArchived != null ? 1 : 0;
            return ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 6),
              itemCount: head + rows.length,
              itemBuilder: (_, i) => i < head
                  ? _archivedTile(expanded)
                  : _roomTile(cs, rows[i - head], expanded),
            );
          })),
        ],
      ),
    );
  }

  /// Rail rows, most recently active first — the rail's job is to lead with
  /// what you actually use, and it used to render subscription order, so a
  /// conversation you had never opened sat above the one you were in.
  ///
  /// The store is the authority within a session (it stamps `activityTs` on
  /// every message and unread); the wapp's `seen` (epoch seconds, persisted)
  /// carries the order across a restart, when the store's messages are
  /// reloaded but its timestamps are older than the app itself.
  List<Map<String, dynamic>> _byRecency() {
    final rows = [...widget.rooms];
    int rank(Map<String, dynamic> r) {
      final id = '${r['id'] ?? ''}';
      final ts = widget.store.items[id]?.activityTs ?? 0;
      if (ts > 0) return ts;
      final seen = (r['seen'] as num?)?.toInt() ?? 0;
      return seen > 0 ? seen * 1000 : 0; // wapp reports epoch SECONDS
    }

    final tree = roomsTreeByRank(rows, rank);
    if (_browse) {
      // Groups and conversations only: what is inside a group is shown
      // inside it. A branch still rises with its busiest folder.
      final ids = {for (final r in rows) '${r['id'] ?? ''}'};
      return [
        for (final r in tree)
          if (!ids.contains('${r['parent'] ?? ''}') ||
              '${r['parent'] ?? ''}' == '${r['id'] ?? ''}')
            r,
      ];
    }
    // The folder open now: the groups above it unfold, so the person sees
    // where they are and the chevron says so.
    final parentOf = {
      for (final r in rows) '${r['id'] ?? ''}': '${r['parent'] ?? ''}'
    };
    var up = parentOf[widget.openId ?? ''] ?? '';
    for (var i = 0; i < 8 && up.isNotEmpty; i++) {
      _unfolded.add(up);
      up = parentOf[up] ?? '';
    }
    return roomsFolded(tree, _unfolded, keepOpen: widget.openId);
  }

  /// Rooms whose folders are shown. Folded is the default: a group with a
  /// dozen topics is one row until somebody asks to see them. Kept for the
  /// session across rebuilds and re-entries of the list.
  static final Set<String> _unfolded = {};

  /// Rows listed under [id] (any depth): what folding it hides, and whose
  /// unread a folded row carries so nothing waiting goes unseen.
  ///
  /// From an index of the rows by parent, made once per list of rooms: each
  /// row walked the whole list up to eight times, so drawing the list cost
  /// the square of its length.
  List<Map<String, dynamic>> _below(String id) {
    final rows = widget.rooms;
    if (!identical(_kidsOf, rows)) {
      _kidsOf = rows;
      _kids.clear();
      _belowOf.clear();
      for (final r in rows) {
        (_kids['${r['parent'] ?? ''}'] ??= []).add(r);
      }
    }
    return _belowOf.putIfAbsent(id, () {
      final out = <Map<String, dynamic>>[];
      var frontier = [id];
      for (var depth = 0; depth < 8 && frontier.isNotEmpty; depth++) {
        final next = <String>[];
        for (final f in frontier) {
          for (final r in _kids[f] ?? const <Map<String, dynamic>>[]) {
            final rid = '${r['id'] ?? ''}';
            if (rid == id) continue;
            out.add(r);
            next.add(rid);
          }
        }
        frontier = next;
      }
      return out;
    });
  }

  List<Map<String, dynamic>>? _kidsOf;
  final Map<String, List<Map<String, dynamic>>> _kids = {};
  final Map<String, List<Map<String, dynamic>>> _belowOf = {};


  static final RegExp _likeVote = RegExp(r'^[0-9a-f]{8,64}:(?:un)?like$');
  static final RegExp _leadCall = RegExp(r'^([A-Z0-9][A-Z0-9/-]{2,15}): ');

  /// "2m" / "4h" / "yd" / "3d" — a chat list wants an age, not a clock.
  static String _ago(int ms) {
    if (ms <= 0) return '';
    final d = DateTime.now().difference(
      DateTime.fromMillisecondsSinceEpoch(ms),
    );
    if (d.inMinutes < 1) return 'now';
    if (d.inMinutes < 60) return '${d.inMinutes}m';
    if (d.inHours < 24) return '${d.inHours}h';
    if (d.inDays == 1) return 'yd';
    if (d.inDays < 7) return '${d.inDays}d';
    return '${(d.inDays / 7).floor()}w';
  }

  /// [general]: the row is a group's own conversation, listed first inside
  /// the group it belongs to.
  Widget _roomTile(ColorScheme cs, Map<String, dynamic> r, bool expanded,
      {bool general = false}) {
    final id = '${r['id'] ?? ''}';
    if (id.isEmpty) return const SizedBox.shrink();
    if (widget.openId == null) _warmWant(id);
    final browse = _browse;
    final fullName = '${r['name'] ?? id}';
    // Inside a group a folder goes by its own name: the bar above already
    // says where this is.
    var name = general
        ? tr('geoui.rooms.general')
        : browse && widget.browseId != null
            ? roomsLeaf(fullName)
            : fullName;
    // A conversation with one person reads by the name the owner gave them
    // (or they gave themselves), with the callsign beside it. A chat on
    // another network (a bridge) by its name alone: its address is a number
    // nobody reads.
    // Inside a group its own conversation is "General", whatever the group
    // is called (the bar above names the group).
    if (!general && !id.startsWith('#')) {
      final n = ChatViewField.nameOf?.call(id);
      if (n != null && n.isNotEmpty && !name.contains(n)) {
        name = xprsNetworkOf(id) != null ? n : '$n ($id)';
        // A bridged folder (a Telegram topic) is named by its path too.
        if (browse && widget.browseId != null) {
          name = roomsLeaf(name);
        }
      }
    }
    final depth = browse ? 0 : (r['depth'] as num?)?.toInt() ?? 0;
    // The wapp rarely knows the unread count — the conversation store does
    // (it tracks arrivals against the open room). Fall back to it, so a room
    // or channel with waiting messages actually says so on the rail.
    final below = general ? const <Map<String, dynamic>>[] : _below(id);
    final folds = below.isNotEmpty;
    final folded = folds && (browse || !_unfolded.contains(id));
    int unreadOf(Map<String, dynamic> x) =>
        (x['unread'] as num?)?.toInt() ??
        widget.store.items['${x['id'] ?? ''}']?.unread ??
        0;
    // A folded row counts what waits in its folders too.
    final unread = unreadOf(r) +
        (folded ? below.fold<int>(0, (n, x) => n + unreadOf(x)) : 0);
    // Whether any of it asks for attention: unread in a conversation whose
    // notifications are on. With all of it silent the count is drawn grey.
    bool loudOf(Map<String, dynamic> x) =>
        unreadOf(x) > 0 &&
        !(widget.store.items['${x['id'] ?? ''}']?.muted ?? false);
    final loud = loudOf(r) || (folded && below.any(loudOf));
    final badgeColor = loud ? ChatPalette.accent : ChatPalette.quietBadge;
    final selected = r['selected'] == true || id == widget.openId;
    final item = widget.store.items[id];
    // Reachability is the core's, not the wapp's: a callsign room is "live"
    // the core's presence verdict (RnsService.inReach), the same one the
    // header dot reads; a '#room' has no single peer.
    final live = RnsService.instance.inReach(id);

    // The second line: what was last said here, else what this place IS.
    // "N people seen" is the wapp's count of DISTINCT senders observed — never
    // a membership roster, which neither rooms nor LXMF groups publish.
    // Newest message that is actually a message. A like arrives as a
    // "<mid>:like" vote and is filtered out of the timeline — quoting one as
    // the preview would show a hex blob as the last thing anybody said.
    // The stored preview, written when the message arrived. Deriving it here
    // meant every room on the rail had to have its messages loaded, which is
    // the whole history in the database for a line of text per row.
    var lastMsg = item?.lastLine ?? '';
    // A group with folders: on the list it reads as its newest folder does
    // (the wapp's subtitle), inside as its own "General".
    final own = item?.ownLine;
    if (own != null) lastMsg = general ? own : (item?.subtitle ?? '');
    // A room already open (its tail is in memory) can still refine it — and an
    // older row written before lastLine existed has nothing else to fall back
    // on until its next message.
    for (final m in (lastMsg.isNotEmpty ? const [] : (item?.messages ?? const []))
        .reversed) {
      final text = (m['text'] ?? '').toString().trim();
      if (text.isEmpty) continue;
      if (_likeVote.hasMatch(text)) continue;
      if (m['sys'] == true) continue;
      final from = (m['from'] ?? '').toString();
      lastMsg = from.isEmpty ? text : '$from: $text';
      break;
    }
    final people = (r['people'] as num?)?.toInt() ?? 0;
    var sub = lastMsg.isNotEmpty
        ? lastMsg
        : (item?.subtitle.isNotEmpty ?? false ? item!.subtitle : '');
    // "X13SUZ: text" reads "Bea: text" once the sender has named themselves.
    final lead = _leadCall.firstMatch(sub);
    if (lead != null) {
      final n = ChatViewField.nameOf?.call(lead.group(1)!);
      if (n != null && n.isNotEmpty) sub = '$n: ${sub.substring(lead.end)}';
    }
    if (sub.isEmpty && people > 0) {
      sub = trn('geoui.rooms.people_seen', people);
    }
    if (sub.startsWith(': ')) sub = sub.substring(2);

    var ts = item?.activityTs ?? 0;
    var seenSec = (r['seen'] as num?)?.toInt() ?? 0;
    if (own != null) {
      ts = 0;
      seenSec = general ? item!.ownTs : seenSec;
    }
    final age = _ago(ts > 0 ? ts : seenSec * 1000);

    var icon = _avatar(cs, id, fullName, selected, expanded ? 48 : 44);
    // Collapsed rail: there is no row space beside a 44px avatar in a 64px
    // rail, so the count rides ON the avatar as a corner chip (a badge in the
    // row overflowed it). Expanded keeps the inline pill next to the name.
    if (!expanded && unread > 0) {
      icon = Stack(
        clipBehavior: Clip.none,
        children: [
          icon,
          Positioned(
            top: -3,
            right: -3,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 0.5),
              constraints: const BoxConstraints(minWidth: 16),
              decoration: BoxDecoration(
                color: badgeColor,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: ChatPalette.windowBg, width: 1.5),
              ),
              child: Text(
                unread > 99 ? '99+' : '$unread',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: ChatPalette.onAccent,
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      );
    }
    final hasMenu = widget.onArchive != null ||
        widget.onDelete != null ||
        widget.onToggleNotify != null ||
        widget.onMarkRead != null ||
        (!browse && _nests(id));
    final tile = InkWell(
      // Right-click on a desktop: the same menu as the three dots, which
      // the collapsed rail has no room for. A phone has the three dots only.
      onSecondaryTapUp: hasMenu
          ? (d) => _menuAt(d.globalPosition, id, name)
          : null,
      onTap: () {
        // A group with folders opens on its own list; anything else is a
        // conversation.
        if (browse && folds) {
          widget.onBrowse!(id);
          return;
        }
        widget.onOpenRoom(id);
        // Narrow: the expanded rail is an overlay ON the chat, so picking a
        // conversation has to get out of the way — otherwise you tap a room
        // and still see the list.
        if (MediaQuery.of(context).size.width < 900 && _railExpanded) {
          setState(() => _railW = _collapsed);
        }
      },
      // A WhatsApp list row: avatar, then the name with its age on the right,
      // and under it the last line said with the unread count on the right.
      child: Container(
        color: selected && expanded ? ChatPalette.raised : null,
        padding: EdgeInsets.fromLTRB(
            expanded ? 12.0 + depth * 14 : 10, expanded ? 9 : 5, 10,
            expanded ? 9 : 5),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            icon,
            if (expanded) ...[
              const SizedBox(width: 13),
              // Two lines: who, and what was last said. A list of bare names
              // cannot tell an active conversation from a dead one.
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (live) ...[
                          Container(
                            width: 8,
                            height: 8,
                            decoration: const BoxDecoration(
                              color: ChatPalette.accent,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        Expanded(
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: ChatPalette.text,
                              fontSize: ChatPalette.rowTitleSize,
                              fontWeight: unread > 0
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                        if (age.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: Text(
                              age,
                              style: TextStyle(
                                fontSize: ChatPalette.rowMetaSize,
                                color: loud
                                    ? ChatPalette.accent
                                    : ChatPalette.secondary,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            sub,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: ChatPalette.rowSubtitleSize,
                              color: ChatPalette.secondary,
                            ),
                          ),
                        ),
                        if (item?.muted ?? false)
                          Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: Tooltip(
                              message: tr('geoui.rooms.muted'),
                              child: const Icon(
                                  Icons.notifications_off_outlined,
                                  size: 16,
                                  color: ChatPalette.secondary),
                            ),
                          ),
                        if (unread > 0)
                          Container(
                            margin: const EdgeInsets.only(left: 6),
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            constraints: const BoxConstraints(
                                minWidth: 20, minHeight: 20),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: badgeColor,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              unread > 99 ? '99+' : '$unread',
                              style: const TextStyle(
                                color: ChatPalette.onAccent,
                                fontSize: ChatPalette.rowMetaSize,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              if (folds && browse)
                // Not a switch here: the whole row leads into the group.
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('${below.length}',
                          style: const TextStyle(
                              fontSize: ChatPalette.rowMetaSize,
                              color: ChatPalette.secondary)),
                      const SizedBox(width: 2),
                      const Icon(Icons.folder_outlined,
                          size: 16, color: ChatPalette.secondary),
                    ],
                  ),
                ),
              if (folds && !browse)
                SizedBox(
                  width: 40,
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    tooltip: folded
                        ? trn('geoui.rooms.show_folders', below.length)
                        : tr('geoui.rooms.hide_folders'),
                    icon: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (folded)
                          Text('${below.length}',
                              style: const TextStyle(
                                  fontSize: ChatPalette.rowMetaSize,
                                  color: ChatPalette.secondary)),
                        Icon(folded ? Icons.expand_more : Icons.expand_less,
                            size: 20, color: ChatPalette.secondary),
                      ],
                    ),
                    onPressed: () => setState(() {
                      if (!_unfolded.remove(id)) _unfolded.add(id);
                    }),
                  ),
                ),
              if (hasMenu)
                SizedBox(
                  width: 28,
                  child: PopupMenuButton<String>(
                    tooltip: tr('common.more'),
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.more_vert,
                        size: 20, color: ChatPalette.secondary),
                    color: ChatPalette.raised,
                    itemBuilder: (_) => _menuItems(id),
                    onSelected: (v) => _rowAction(v, id, name),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
    // No long-press menu: a press held a little long while scrolling or
    // tapping opened it by accident. The three dots open it (and a right
    // click on a desktop).
    // Collapsed: hovering tells the full name (desktop); the abbreviated
    // avatar label already carries the gist.
    return expanded ? tile : Tooltip(message: name, child: tile);
  }

  /// The head of the list when anything is archived, as in WhatsApp: an icon,
  /// "Archived", and how many conversations it holds (green when one of them
  /// has something unread).
  Widget _archivedTile(bool expanded) {
    final n = widget.archivedCount;
    final hot = widget.archivedUnread > 0;
    final icon = SizedBox(
      width: expanded ? 48 : 44,
      height: expanded ? 30 : 44,
      child: const Icon(Icons.archive_outlined,
          color: ChatPalette.accent, size: 22),
    );
    final tile = InkWell(
      onTap: widget.onArchived,
      child: Padding(
        padding: EdgeInsets.fromLTRB(expanded ? 12 : 10, 8, 10, 8),
        child: Row(
          children: [
            icon,
            if (expanded) ...[
              const SizedBox(width: 13),
              Expanded(
                child: Text(
                  tr('geoui.rooms.archived'),
                  style: TextStyle(
                    color: ChatPalette.text,
                    fontSize: ChatPalette.rowTitleSize,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              Text(
                '${hot ? widget.archivedUnread : n}',
                style: TextStyle(
                  color: hot ? ChatPalette.accent : ChatPalette.secondary,
                  fontSize: ChatPalette.rowMetaSize,
                  fontWeight: hot ? FontWeight.w700 : FontWeight.w400,
                ),
              ),
              const SizedBox(width: 8),
            ],
          ],
        ),
      ),
    );
    return expanded
        ? tile
        : Tooltip(message: 'Archived ($n)', child: tile);
  }

  /// The wapp lets this station add a folder below [id] (its rail entry's
  /// `nest`, restated whole with every ui.rooms.set).
  bool _nests(String id) =>
      widget.rooms.any((r) => r['id'] == id && r['nest'] == true);

  /// The wapp says this room can be passed on as a link (its rail entry's
  /// `share`, like `nest`).
  bool _shares(String id) =>
      widget.rooms.any((r) => r['id'] == id && r['share'] == true);

  List<PopupMenuEntry<String>> _menuItems(String id) => [
    if (_shares(id) && widget.onShare != null)
      PopupMenuItem(
        value: 'share',
        child: Row(children: [
          const Icon(Icons.share_outlined,
              size: 20, color: ChatPalette.secondary),
          const SizedBox(width: 12),
          Flexible(
            child: Text(tr('geoui.rooms.share'),
                style: const TextStyle(color: ChatPalette.text)),
          ),
        ]),
      ),
    if (_nests(id) && !_browse)
      PopupMenuItem(
        value: 'folder',
        child: Row(children: [
          const Icon(Icons.create_new_folder_outlined,
              size: 20, color: ChatPalette.secondary),
          const SizedBox(width: 12),
          Flexible(
            child: Text(tr('geoui.rooms.new_folder'),
                style: const TextStyle(color: ChatPalette.text)),
          ),
        ]),
      ),
    if (widget.onMarkRead != null)
      PopupMenuItem(
        value: 'read',
        child: Row(children: [
          const Icon(Icons.done_all, size: 20, color: ChatPalette.secondary),
          const SizedBox(width: 12),
          Flexible(
            child: Text(tr('geoui.rooms.mark_read'),
                style: const TextStyle(color: ChatPalette.text)),
          ),
        ]),
      ),
    if (widget.onToggleNotify != null)
      PopupMenuItem(
        value: 'notify',
        child: Row(children: [
          Icon(
              _muted(id)
                  ? Icons.notifications_outlined
                  : Icons.notifications_off_outlined,
              size: 20,
              color: ChatPalette.secondary),
          const SizedBox(width: 12),
          // Flexible: "Benachrichtigungen stummschalten" is wider than the
          // menu's minimum width.
          Flexible(
            child: Text(
                tr(_muted(id) ? 'geoui.rooms.unmute' : 'geoui.rooms.mute'),
                style: const TextStyle(color: ChatPalette.text)),
          ),
        ]),
      ),
    if (widget.onArchive != null)
      PopupMenuItem(
        value: 'archive',
        child: Row(children: [
          const Icon(Icons.archive_outlined, size: 20, color: ChatPalette.secondary),
          const SizedBox(width: 12),
          Text(tr('geoui.rooms.archive'), style: const TextStyle(color: ChatPalette.text)),
        ]),
      ),
    if (widget.onDelete != null)
      PopupMenuItem(
        value: 'delete',
        child: Row(children: [
          const Icon(Icons.delete_outline, size: 20, color: Color(0xFFF15C6D)),
          const SizedBox(width: 12),
          Text(tr('geoui.rooms.delete'), style: const TextStyle(color: Color(0xFFF15C6D))),
        ]),
      ),
  ];

  Future<void> _menuAt(Offset at, String id, String name) async {
    final v = await showMenu<String>(
      context: context,
      color: ChatPalette.raised,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: _menuItems(id),
    );
    if (v != null) _rowAction(v, id, name);
  }

  bool _muted(String id) => widget.store.items[id]?.muted ?? false;

  /// The bell that turns a conversation's notifications on or off: the row
  /// menu's entry and the open room's header button are this one switch.
  Widget _notifyButton(String id) => IconButton(
        tooltip: tr(_muted(id) ? 'geoui.rooms.unmute' : 'geoui.rooms.mute'),
        color: ChatPalette.secondary,
        icon: Icon(_muted(id)
            ? Icons.notifications_off_outlined
            : Icons.notifications_outlined),
        onPressed: () => widget.onToggleNotify?.call(id),
      );

  Future<void> _rowAction(String action, String id, String name) async {
    if (action == 'notify') {
      widget.onToggleNotify?.call(id);
      return;
    }
    if (action == 'read') {
      widget.onMarkRead?.call(
          id, [for (final r in _below(id)) '${r['id'] ?? ''}']);
      return;
    }
    if (action == 'folder') {
      widget.onNewRoom(id);
      return;
    }
    if (action == 'share') {
      widget.onShare?.call(id);
      return;
    }
    if (action == 'archive') {
      widget.onArchive?.call(id);
      return;
    }
    if (action != 'delete') return;
    // Deleting cannot be undone, so it is asked once, by name.
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: ChatPalette.raised,
        title: Text(tr('geoui.rooms.delete.title', {'name': name}),
            style: const TextStyle(color: ChatPalette.text)),
        content: Text(
          tr('geoui.rooms.delete.body'),
          style: const TextStyle(color: ChatPalette.secondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: Text(tr('common.cancel'),
                style: const TextStyle(color: ChatPalette.accent)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(d, true),
            child: Text(tr('geoui.rooms.delete'),
                style: const TextStyle(color: Color(0xFFF15C6D))),
          ),
        ],
      ),
    );
    if (ok == true) widget.onDelete?.call(id);
  }

  Widget _avatar(
          ColorScheme cs, String id, String name, bool selected, double size) =>
      roomAvatar(id, name, size, selected: selected);

  Widget _chat(ColorScheme cs) {
    final open = widget.openId;
    final room = open == null ? null : widget.store.items[open];
    // Who you are talking to. The store title is the display name.
    //
    // A ROOM gets this header: it names the room and opens the member list.
    // A 1:1 does not: the AppBar already shows the callsign, and a chat
    // conversation is identified by that callsign — there is no address to
    // show and nothing to resolve.
    // Every room and channel id starts with '#', including the scope room
    // (#LOCAL). Anything else is a conversation with one person (a callsign).
    final isDirect = open != null && !open.startsWith('#');
    var name = room?.title ?? '';
    if (name.isEmpty) name = open ?? '';
    return Column(
      children: [
        // room header: who + members toggle (and, on a narrow window where the
        // rail is hidden behind the chat, the way back to it). Rooms only —
        // see isDirect above.
        if (!isDirect && !widget.hostHeader)
          Container(
          height: 52,
          padding: const EdgeInsets.only(left: 4, right: 12),
          decoration: const BoxDecoration(
            color: ChatPalette.windowBg,
            border: Border(
              bottom: BorderSide(color: ChatPalette.divider, width: 1),
            ),
          ),
          child: Row(
            children: [
              // No back arrow here: the wapp AppBar's single arrow is the
              // back (the host closes the room on narrow). A second arrow in
              // this header sat directly under it doing something different.
              const SizedBox(width: 8),
              // A closed group shows its face here too (XPRS.md 10.1).
              if (open != null && open.startsWith('#X5')) ...[
                _avatar(cs, open, name, false, 34),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // The name opens the room's page, like the people
                    // button beside it.
                    InkWell(
                      borderRadius: BorderRadius.circular(6),
                      onTap: widget.onMembers,
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: ChatPalette.text,
                          fontSize: ChatPalette.rowTitleSize,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              // A topic folder inside this group, where the wapp allows one.
              if (open != null && _nests(open))
                IconButton(
                  tooltip: tr('geoui.rooms.new_folder'),
                  color: ChatPalette.secondary,
                  icon: const Icon(Icons.create_new_folder_outlined),
                  onPressed: () => widget.onNewRoom(open),
                ),
              // A link to this group, for passing on.
              if (open != null && _shares(open) && widget.onShare != null)
                IconButton(
                  tooltip: tr('geoui.rooms.share'),
                  color: ChatPalette.secondary,
                  icon: const Icon(Icons.share_outlined),
                  onPressed: () => widget.onShare?.call(open),
                ),
              if (widget.onToggleNotify != null && open != null)
                _notifyButton(open),
              IconButton(
                tooltip: tr('geoui.rooms.members'),
                color: ChatPalette.secondary,
                icon: const Icon(Icons.group_outlined),
                onPressed: widget.onMembers,
              ),
            ],
          ),
        ),
        Expanded(
          child: open == null
              ? ColoredBox(
                  color: ChatPalette.chatBg,
                  child: Center(
                    child: Text(
                      tr('geoui.rooms.pick'),
                      style: const TextStyle(color: ChatPalette.secondary),
                    ),
                  ),
                )
              : GestureDetector(
                  child: ChatViewField(
                    key: ValueKey('room-$open'),
                    fieldName: 'rooms_chat',
                    label: '',
                    hint: tr('geoui.rooms.message'),
                    fill: true,
                    safeBottom: true,
                    // The OPEN room, so this is where its tail is read from
                    // the database (the rail above needs none — an unopened
                    // room falls back to its stored preview line).
                    messages: open.isEmpty
                        ? const []
                        : widget.store.messagesOf(open),
                    onSend: (t, parent) => widget.onSend(open, t, parent),
                    onLike: widget.onLike == null
                        ? null
                        : (mid, on) => widget.onLike!(open, mid, on),
                    // Only a 1:1 has a single recipient to seal to. A group is
                    // several stations behind one name (6.3), so there is no
                    // key to seal a group message with and the switch is not
                    // offered there.
                    onTogglePrivacy: isDirect ? widget.onTogglePrivacy : null,
                    // Sealed to one person: a link's card keeps its
                    // picture only while the link stays whole.
                    cardFits: isDirect && widget.privacyOn && widget.self.isNotEmpty
                        ? (t) => sealedFits(t, from: widget.self, to: open)
                        : null,
                    onEdit: widget.onEdit,
                    onUnsend: widget.onUnsend,
                    onRepeat: widget.onRepeat,
                    onHistory: widget.onHistory,
                    canModerate: room?.mod ?? false,
                    moderateRemoveOnly: room?.modRemoveOnly ?? false,
                    closedNote: (room?.noPost ?? false)
                        ? tr('geoui.rooms.closed_note')
                        : null,
                    privacyOn: widget.privacyOn,
                    onSenderTap: widget.onSenderTap,
                    onInfo: widget.onInfo,
                    onSendPlain: widget.onSendPlain,
                    onReveal: widget.onReveal,
                    onHide: widget.onHide == null
                        ? null
                        : (m) =>
                              widget.onHide!(open, (m['key'] ?? '').toString()),
                    onBlock: widget.onBlock == null
                        ? null
                        : (m) => widget.onBlock!((m['from'] ?? '').toString()),
                    onDirectMessage: widget.onDirectMessage,
                    onMention: widget.onMention,
                    onMentionFrom: widget.onMentionFrom,
                    self: widget.self,
                    onGroup: widget.onGroup,
                    onSuggest: widget.onSuggest == null || open.isEmpty
                        ? null
                        : (q) => widget.onSuggest!(open, q),
                    onMuteMentions: widget.onMuteMentions,
                    onAttach: widget.onAttach,
                    marks: open.isEmpty
                        ? const []
                        : (widget.store.marks[open] ?? const []),
                    takeJump: open.isEmpty
                        ? null
                        : () => widget.store.jumps.remove(open),
                    onMarksSeen: widget.onMarksSeen == null || open.isEmpty
                        ? null
                        : (mids) => widget.onMarksSeen!(open, mids),
                    onAround: widget.onAround == null || open.isEmpty
                        ? null
                        : (mid) => widget.onAround!(open, mid),
                    onOlder: widget.onOlder == null || open.isEmpty
                        ? null
                        : (mid) => widget.onOlder!(open, mid),
                  ),
                ),
        ),
      ],
    );
  }
}

/// [rows] ordered most recent first, with each row that names a `parent`
/// on the list drawn under it rather than among the roots: a folder inside
/// a group (XPRS.md 10.2) belongs beside its group, not wherever its last
/// message put it. Siblings are ordered the same way the roots are, and a
/// branch moves up with its busiest row. A row whose parent is not on the
/// list is a root. Pure, so the order is a test rather than a screenshot.
/// [rows] (in tree order, `parent` naming the row above) without the rows
/// under a folded one. A row is shown when every row above it is in
/// [unfolded]; the room open now ([keepOpen]) and the rows above it stay
/// shown, so folding never hides where the person is.
List<Map<String, dynamic>> roomsFolded(
    List<Map<String, dynamic>> rows, Set<String> unfolded,
    {String? keepOpen}) {
  final parentOf = {
    for (final r in rows) '${r['id'] ?? ''}': '${r['parent'] ?? ''}'
  };
  final keep = <String>{};
  var c = keepOpen ?? '';
  for (var i = 0; i < 8 && c.isNotEmpty && keep.add(c); i++) {
    c = parentOf[c] ?? '';
  }
  bool shown(String id) {
    var up = parentOf[id] ?? '';
    for (var i = 0; i < 8 && up.isNotEmpty && parentOf.containsKey(up); i++) {
      if (!unfolded.contains(up) && !keep.contains(up)) return false;
      up = parentOf[up] ?? '';
    }
    return true;
  }

  return [for (final r in rows) if (shown('${r['id'] ?? ''}')) r];
}

List<Map<String, dynamic>> roomsTreeByRank(
    List<Map<String, dynamic>> rows, int Function(Map<String, dynamic>) rank) {
  final idx = {for (var i = 0; i < rows.length; i++) '${rows[i]['id']}': i};
  final kids = <String, List<Map<String, dynamic>>>{};
  final roots = <Map<String, dynamic>>[];
  for (final r in rows) {
    final up = '${r['parent'] ?? ''}';
    if (up.isNotEmpty && up != '${r['id']}' && idx.containsKey(up)) {
      kids.putIfAbsent(up, () => []).add(r);
    } else {
      roots.add(r);
    }
  }
  final best = <String, int>{};
  int branch(Map<String, dynamic> r, Set<String> seen) {
    final id = '${r['id']}';
    final hit = best[id];
    if (hit != null) return hit;
    var b = rank(r);
    if (seen.add(id)) {
      for (final k in kids[id] ?? const <Map<String, dynamic>>[]) {
        final kb = branch(k, seen);
        if (kb > b) b = kb;
      }
    }
    return best[id] = b;
  }

  int order(Map<String, dynamic> a, Map<String, dynamic> b) {
    final ra = branch(a, {}), rb = branch(b, {});
    if (ra != rb) return rb.compareTo(ra);
    // Never-touched rows keep their given order (the room tree's shape).
    return (idx['${a['id']}'] ?? 0).compareTo(idx['${b['id']}'] ?? 0);
  }

  final out = <Map<String, dynamic>>[];
  final placed = <String>{};
  void place(Map<String, dynamic> r) {
    if (!placed.add('${r['id']}')) return;
    out.add(r);
    for (final k in [...?kids['${r['id']}']]..sort(order)) {
      place(k);
    }
  }

  for (final r in roots..sort(order)) {
    place(r);
  }
  // A cycle of parents has no root to hang from; draw it flat.
  for (final r in rows) {
    place(r);
  }
  return out;
}

/// A room's face: the picture a closed group or a station announced, else
/// the one its callsign draws (an open room's is a balloon with a hash). The
/// list rows and the host's breadcrumb draw the same one.
Widget roomAvatar(String id, String name, double size,
    {bool selected = false}) {
  final border =
      selected ? Border.all(color: ChatPalette.accent, width: 2.5) : null;
  final drawn = GeneratedAvatar(seed: id, size: size, name: name);
  // A closed group is a station too (XPRS.md 10.1) and may announce a
  // picture of its own; an open room never does.
  final Widget face = id.startsWith('#X5')
      ? StationAvatar(callsign: id.substring(1), size: size, fallback: drawn)
      : id.startsWith('#')
          ? drawn
          : StationAvatar(callsign: id, size: size, fallback: drawn);
  if (border == null) return face;
  return Container(
    width: size,
    height: size,
    foregroundDecoration: BoxDecoration(shape: BoxShape.circle, border: border),
    child: face,
  );
}

/// The folders listed directly under [id].
List<Map<String, dynamic>> roomsKids(
        List<Map<String, dynamic>> rows, String id) =>
    [
      for (final r in rows)
        if ('${r['parent'] ?? ''}' == id && '${r['id'] ?? ''}' != id) r,
    ];

/// The rows from the root group down to [id] (which is last); empty when
/// [id] is not on the list. Stops at a cycle, as the tree itself does
/// (XPRS.md 10.2).
List<Map<String, dynamic>> roomsPath(
    List<Map<String, dynamic>> rows, String id) {
  final by = {for (final r in rows) '${r['id'] ?? ''}': r};
  final out = <Map<String, dynamic>>[];
  final seen = <String>{};
  var c = id;
  for (var i = 0; i < 8 && c.isNotEmpty && seen.add(c); i++) {
    final r = by[c];
    if (r == null) break;
    out.insert(0, r);
    c = '${r['parent'] ?? ''}';
  }
  return out;
}

/// A folder's own name: the wapp titles it by its path ("Family › Travel").
String roomsLeaf(String name) =>
    name.contains('›') ? name.split('›').last.trim() : name;
