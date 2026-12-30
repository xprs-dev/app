/*
 * ChatViewField — a messenger-style message list + compose bar for the
 * GeoUI renderer, backing the `$type:"chat"` field.
 *
 * The wapp owns the data: the host appends messages to the field's
 * backing `List<Map>` (via `ui.chat.append`) — each entry is
 * `{dir:'in'|'out', from, text, time}` — and rebuilds. This widget only
 * renders bubbles and surfaces a compose box; on send it calls [onSend]
 * with the typed text (the renderer routes that to the wapp as a
 * `<field>_send` action carrying a `<field>_input` value).
 *
 * Colours and type sizes come from [ChatPalette]: Telegram's blue outgoing
 * bubble (#2B5278), incoming #202C33, on a pure black chat background, with the
 * message text at the size WhatsApp uses on the same platform.
 */

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../../../util/media_ref.dart';
import '../../../util/xprs_md.dart';
import '../../shared_media_fetch.dart';
import '../../../services/i18n/core_i18n.dart';
import '../../../services/xprs/xprs_presence.dart';
import 'chat_palette.dart';
import 'chat_refs.dart';
import 'compose_draft.dart';
import 'media_gallery.dart';
import 'media_view.dart';
import 'message_info_page.dart';
import 'xprs_md_text.dart';

/// `2026-09-08` as somebody would say it: today and yesterday by name, the
/// last week by weekday, this year without the year, anything older in full.
/// A day separator is only useful if it reads like a person talking.
///
/// [now] exists so the answer can be pinned in a test; it defaults to the
/// clock. An unparseable date is returned as it came, which is better than
/// inventing a day.
String chatDayLabel(String ymd, {DateTime? now}) {
  final d = DateTime.tryParse(ymd);
  if (d == null) return ymd;
  final n = now ?? DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  final that = DateTime(d.year, d.month, d.day);
  final days = today.difference(that).inDays;
  if (days == 0) return tr('geoui.day.today');
  if (days == 1) return tr('geoui.day.yesterday');
  // Inside the last week a weekday is the clearest thing to read.
  if (days > 1 && days < 7) return tr('geoui.weekday.${that.weekday}');
  final month = tr('geoui.month.${that.month}');
  if (that.year == today.year) {
    return tr('geoui.day.month', {'day': that.day, 'month': month});
  }
  return tr('geoui.day.full',
      {'day': that.day, 'month': month, 'year': that.year});
}

/// Stable colour for a transport/channel label ("NET", "BLE", "LORA", …),
/// derived from the string so each gets a distinct, consistent hue with no
/// domain knowledge. Shared by the chat origin chips and the AppBar channel
/// indicators so they match.
Color viaTagColor(String s) {
  var h = 0;
  for (final c in s.toUpperCase().codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return HSLColor.fromAHSL(1, (h % 360).toDouble(), 0.55, 0.62).toColor();
}

class ChatViewField extends StatefulWidget {
  /// The name a sender gave themselves (their verified `t:identity`), set by
  /// the host: a bubble reads "Bea (X13SUZ)" rather than the callsign alone.
  /// Null, or a null answer, keeps the callsign.
  static String? Function(String call)? nameOf;

  /// How far a sender is, as a person reads it ("38 km", "~9.0 km"), set by
  /// the host from what the sender said of their own position (the core's
  /// XprsDistance): any room, any sender, a Meshtastic node through a
  /// gateway as much as one of ours. Null, or a null answer, shows nothing.
  static String? Function(String call)? distanceOf;

  /// What a bubble calls [from]: the name with the callsign beside it; a
  /// chat on another network (a bridge) by its name alone, its address
  /// being a number nobody reads.
  static String senderLabel(String from) {
    final n = from.isEmpty ? null : nameOf?.call(from);
    if (n == null || n.isEmpty) return from;
    return xprsNetworkOf(from) != null ? n : '$n ($from)';
  }

  final String fieldName;
  final String label;
  final String? tip;
  final String hint;

  /// Message list shared with the host. Each entry:
  /// `{dir:'in'|'out', from, text, time}`. Read-only here.
  final List<Map<String, dynamic>> messages;

  /// Fired when the user hits send: the words, and the `mid` of the message
  /// they answer ('' for none). The parent is never written into the words:
  /// the wapp hands it to the core, which puts it in `r:` (XPRS.md 7.4).
  final void Function(String text, String parent) onSend;

  /// A heart on someone else's message, or taking it back: its `mid` and
  /// whether it is now liked. Null where the surface has no likes; the count
  /// is then shown read-only.
  final void Function(String mid, bool on)? onLike;

  /// Flip the form the next message goes out in, and what it is right now
  /// (docs/XPRS.md section 9.2). Null on surfaces where the choice does not
  /// apply -- a group or a room, which has no single recipient to seal to.
  final VoidCallback? onTogglePrivacy;
  final bool privacyOn;

  /// When true the widget fills its parent's bounded height (no min/max
  /// box, no label/tip chrome) — used inside the map's floating overlay.
  final bool fill;

  /// When true the compose bar pads its bottom by the system inset
  /// (MediaQuery.viewPadding.bottom) so it clears the Android gesture/navigation
  /// bar. Set only for a full-screen chat that sits at the screen's bottom edge;
  /// leave false for floating/embedded chats (e.g. the map overlay).
  final bool safeBottom;

  /// Optional widget rendered just above the compose bar (a generic slot for
  /// composer extras — e.g. host-declared toggles). No semantics here.
  final Widget? composerAccessory;

  /// Tapping a message's meta line calls this with the message map. The host
  /// decides what to do (e.g. show the sender on a map). Only offered when the
  /// message carries `lat`/`lon`.
  final void Function(Map<String, dynamic>)? onLocate;

  /// Tapping a sender's name on an incoming bubble (e.g. open their profile).
  /// Null opens the same menu the bubble's ⋮ opens, which already holds
  /// everything a person can do about somebody's message: message them
  /// directly, block them, read the message's info.
  final void Function(String from)? onSenderTap;

  /// The message's Info page is opening: ask the wapp for its details (the
  /// words as first written, the versions, how the packet travelled), which
  /// it answers with `ui.convo.info` (MessageInfoBus). Null = the page shows
  /// what the bubble carries.
  final void Function(Map<String, dynamic> m)? onInfo;

  /// Send one of OUR messages that waits for its recipient's key (status
  /// `key`) now, unsealed. Offered in its menu and on its Info page.
  final void Function(Map<String, dynamic> m)? onSendPlain;

  /// A person tapped a redacted bubble (docs/XPRS.md 9.2.1): ask the core
  /// to open the message with this section-5 id. Null = not tappable.
  final void Function(String mid)? onReveal;

  /// Attach a file: when set, an attach (paperclip) button appears in the
  /// composer. Returns a `file:<sha>.<ext>` token to insert into the input
  /// (the host archives the file + advertises it), or null if cancelled.
  final Future<String?> Function()? onAttach;

  /// Whether a form of the message being sent may go as it is: asked of each
  /// form a link's card would give it (ComposeDraft.finish `fits`), largest
  /// first. Null: every form may. The room knows (a sealed one-to-one chat
  /// has little room beside a picture, `sealedFits`); this view does not.
  final bool Function(String text)? cardFits;

  /// Long-press message actions. When set, the bubble menu offers each one.
  /// Forward gives the whole message; hide gives it (host reads its `key`);
  /// block gives it (host reads its `from`). All purely local on the host.
  final void Function(Map<String, dynamic> m)? onForward;

  /// Send one of our own messages again, exactly as it was (the same packet,
  /// so nobody receives it twice): for a person moving between stations who
  /// wants the same word left at each. Null hides the menu item.
  final void Function(Map<String, dynamic> m)? onRepeat;
  final void Function(Map<String, dynamic> m)? onHide;

  /// XPRS.md 7.8: correct a message ([onEdit], with the new words), withdraw it
  /// ([onUnsend]) or list its versions ([onHistory]). The menu offers the first
  /// two on our own messages, and on other people's only where
  /// [canModerate] says we hold authority (10.4.1); the wapp judges each act.
  final void Function(Map<String, dynamic> m, String text)? onEdit;
  final void Function(Map<String, dynamic> m)? onUnsend;
  final void Function(Map<String, dynamic> m)? onHistory;
  final bool canModerate;

  /// With [canModerate]: other people's messages can be removed, not
  /// corrected (the wapp said so on the room's row).
  final bool moderateRemoveOnly;

  /// Not null: this station cannot write here, and this is why. The note
  /// stands where the message box would be.
  final String? closedNote;
  final void Function(Map<String, dynamic> m)? onBlock;

  /// "Message (sender) directly" on someone else's bubble: the host opens (or
  /// creates) the 1:1 conversation with that callsign. Offered only when the
  /// bubble isn't already in a 1:1 with its sender.
  final void Function(String from)? onDirectMessage;

  /// Tapping a feed item that carries a `convo` (e.g. the Activity feed). The
  /// host opens that conversation. Only items with a non-empty `convo` are
  /// tappable; others ignore the tap.
  final void Function(Map<String, dynamic> m)? onItemTap;

  /// Messages the reader should be able to jump to, oldest first, by `mid`
  /// (ConversationStore.marks): words that arrived after newer ones were
  /// already here, drawn up the history. A button over the list jumps to the
  /// oldest not yet seen; a mark is reported through [onMarksSeen] once its
  /// bubble has been on screen.
  final List<String> marks;

  /// A message to land on as soon as it is drawn (a tapped notification),
  /// taken once.
  final String? Function()? takeJump;
  final void Function(List<String> mids)? onMarksSeen;

  /// The jump target is not among [messages]: ask for the rows down to it.
  final void Function(String mid)? onAround;

  /// Scrolled near the oldest message drawn: ask for the page before [mid],
  /// which arrives through a rebuild (`ui.convo.msg` rows the store files by
  /// time). Asked once per oldest message, so a room with nothing older is
  /// asked once.
  final void Function(String mid)? onOlder;

  /// Tapping an @CALL in a message (XPRS.md 7.5.2), or a #GROUP (7.5.3, the
  /// name without `#`). Null: drawn, not tappable.
  final void Function(String call)? onMention;

  /// The same tap with the author of the message it is in (a reference to
  /// something they hold, `@X6ABCD`, is asked of them first). Wins over
  /// [onMention] when set.
  final void Function(String call, String from)? onMentionFrom;

  /// This person's callsign: their own mention is not a link.
  final String self;
  final void Function(String name)? onGroup;

  /// The `@` or `#` word being typed (uppercase; '' when none): the wapp
  /// answers with `ui.chat.suggest` (ChatRefsBus). Null: no completions.
  final void Function(String q)? onSuggest;

  /// "Mute mentions from (sender)" in an incoming message's menu, and its
  /// undoing; the wapp states the list back with `ui.chat.mutes`.
  final void Function(String from, bool mute)? onMuteMentions;

  const ChatViewField({
    super.key,
    required this.fieldName,
    required this.label,
    required this.messages,
    required this.onSend,
    this.onLike,
    this.onTogglePrivacy,
    this.privacyOn = true,
    this.tip,
    this.hint = 'Message…',
    this.fill = false,
    this.safeBottom = false,
    this.composerAccessory,
    this.onLocate,
    this.onSenderTap,
    this.onInfo,
    this.onSendPlain,
    this.onReveal,
    this.onAttach,
    this.cardFits,
    this.onForward,
    this.onRepeat,
    this.onHide,
    this.onEdit,
    this.onUnsend,
    this.onHistory,
    this.canModerate = false,
    this.moderateRemoveOnly = false,
    this.closedNote,
    this.onBlock,
    this.onDirectMessage,
    this.onItemTap,
    this.marks = const [],
    this.takeJump,
    this.onMarksSeen,
    this.onAround,
    this.onOlder,
    this.onMention,
    this.onMentionFrom,
    this.self = '',
    this.onGroup,
    this.onSuggest,
    this.onMuteMentions,
  });

  @override
  State<ChatViewField> createState() => _ChatViewFieldState();
}

class _ChatViewFieldState extends State<ChatViewField> {
  /// The words, the staged attachments and the link's card: the same
  /// draft every composer uses (compose_draft.dart).
  final ComposeDraft _draft = ComposeDraft();
  TextEditingController get _input => _draft.input;
  /// Keeps the caret in the composer after a send. Sending rebuilds the thread
  /// (new bubble, scroll to bottom) and the field lost focus with it, so every
  /// second message needed a click into the box first.
  final _inputFocus = FocusNode();
  final _scroll = ScrollController();
  int _lastCount = 0;

  List<({String token, MediaRef ref})> get _pending => _draft.pending;

  /// Messages whose reveal has been asked for and not yet come back (§6.2.1).
  /// The derivation is 100k rounds of PBKDF2 and takes seconds on a phone, so
  /// the bubble has to SAY it is working -- a tap that answers nothing reads as
  /// a tap that missed, and the next tap buys another derivation. Held here and
  /// not on the message map: those are written through to the store, and this is
  /// worth exactly as much as the widget that shows it. The State survives the
  /// host's rebuilds (the element is keyed per conversation), so the mark is
  /// still here when the answer lands.
  final Set<String> _revealing = {};

  /// Gives up on a reveal nobody answered. There is no failure event to wait
  /// for: a wrong passphrase loops back into another prompt, and cancelling
  /// one sends the wapp nothing at all -- so a spinner that is never told
  /// anything has to stop by itself.
  Timer? _revealTimeout;

  /// Lookup of message-id -> message so a reply can show a quoted snippet of
  /// the message it answers (threading). Threading ids are opaque (the wapp
  /// sets `mid`/`parent`); the host only renders the relation. Rebuilt when the
  /// thread changes — see [_refreshDerived].
  final Map<String, Map<String, dynamic>> _byMid = {};

  /// Number of direct replies each message id has (for the "N replies" hint and
  /// to know which messages are thread-openable). Rebuilt when the thread
  /// changes — see [_refreshDerived].
  final Map<String, int> _replyCount = {};

  /// The Meshtastic writers of this conversation by their default short name,
  /// the node id's last four digits (upper case): `@7811` is MTB5747811 when
  /// one writer here ends so, '' when two do. Rebuilt with [_byMid].
  final Map<String, String> _meshShort = {};

  /// When non-null, the list shows only one thread (its root id + every reply in
  /// it) — a focused "4chan-style" view. Tapping a threaded message opens it;
  /// the back arrow returns to the full conversation.
  String? _threadRootMid;

  /// The message currently being replied to (null = composing a new message).
  Map<String, dynamic>? _replyingTo;

  /// Whether the view is pinned to the bottom. New messages only auto-scroll
  /// while this is true, so reading back through history isn't interrupted by
  /// incoming traffic. Becomes true again once the user scrolls back down.
  bool _atBottom = true;

  // ── late words: jumping to a marked message (widget.marks) ────────────────
  //
  // Only marked bubbles (and a jump target) carry a GlobalKey, so finding one
  // on screen costs nothing for the rest of the list. Seen is checked after a
  // scroll settles or a frame that drew a mark, through one one-shot timer,
  // never on every scroll tick.
  final Map<String, GlobalKey> _markKeys = {};
  final GlobalKey _listKey = GlobalKey();
  final Set<String> _seenMarks = {};
  final Set<String> _askedAround = {};
  String? _pendingJump;
  String? _jumping; // the jump whose bounded retries are running
  String? _flashMid;
  Timer? _flashTimer;
  Timer? _seenWait;

  GlobalKey _markKey(String mid) => _markKeys.putIfAbsent(mid, GlobalKey.new);

  List<String> get _unseenMarks =>
      [for (final m in widget.marks) if (!_seenMarks.contains(m)) m];

  // ── derived state, computed when the thread changes (NOT every frame) ─────
  //
  // Both the reaction filter and the threading indexes are O(number of
  // messages), and build() runs on every frame the view is involved in: a
  // message arriving, a scroll, a keyboard, an animation tick. On a long
  // conversation that turned into a regex match plus two full walks per frame,
  // allocating maps and strings faster than a slow phone could collect them —
  // the heap ran away and the app was killed for not answering input. The work
  // itself was never wrong; doing it again for an unchanged list was.
  //
  // The signature is cheap and sufficient: messages are appended, and the
  // fields these indexes read (`mid`, `parent`, `text`) never change on a
  // message that is already in the list. Likes and delivery ticks mutate other
  // fields and correctly do NOT invalidate this.
  List<Map<String, dynamic>> _visible = const [];
  int _sigLen = -1;
  int _sigFirst = 0;
  int _sigLast = 0;

  void _refreshDerived(List<Map<String, dynamic>> src) {
    final len = src.length;
    final first = len == 0 ? 0 : identityHashCode(src.first);
    final last = len == 0 ? 0 : identityHashCode(src.last);
    if (len == _sigLen && first == _sigFirst && last == _sigLast) return;
    _sigLen = len;
    _sigFirst = first;
    _sigLast = last;
    _visible = List.of(src);
    _byMid.clear();
    _replyCount.clear();
    _meshShort.clear();
    for (final m in _visible) {
      final mid = (m['mid'] ?? '').toString();
      if (mid.isNotEmpty) _byMid[mid] = m;
      final from = (m['from'] ?? '').toString();
      if (from.length == 10 && from.startsWith('MT')) {
        final k = from.substring(6);
        final had = _meshShort[k];
        _meshShort[k] = (had == null || had == from) ? from : '';
      }
    }
    for (final m in _visible) {
      final p = (m['parent'] ?? '').toString();
      if (p.isNotEmpty) _replyCount[p] = (_replyCount[p] ?? 0) + 1;
    }
    _gallery.invalidate();
  }

  /// The pictures and videos of the messages drawn, oldest first, that a
  /// viewer opened from a bubble swipes through ([MediaGallery]). Read only
  /// when a viewer opens or, while one is open, after the list changed.
  late final LazyMediaGallerySource _gallery =
      LazyMediaGallerySource(_galleryItems, onOlder: _askOlder);

  List<MediaRef> _galleryItems() => [
        for (final m in _visible)
          if (m['deleted'] != true)
            ..._refsIn((m['text'] ?? '').toString()),
      ];

  static const _outColor = ChatPalette.outBubble;
  static const _inColor = ChatPalette.inBubble;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _input.addListener(_onTyped);
    _draft.addListener(_onDraft);
    ChatRefsBus.suggest.addListener(_onRefsBus);
  }

  void _onRefsBus() {
    if (mounted && _ref != null) setState(() {});
  }

  // ── Talking to a bot (XPRS.md 3.3) ────────────────────────────────────
  //
  // A bot says which words it takes by writing them with a slash (`/help`
  // answers with the list). In what a bot wrote, such a word is a button
  // that sends it; and a slash typed first in the box offers the words the
  // bots of this conversation have named so far. Nothing is asked of the
  // network for this: it is read off the messages already here.

  static final RegExp _commandWord =
      RegExp(r'(?<![\w/])/[A-Za-z0-9][A-Za-z0-9_-]{0,30}');

  static bool _isBot(String from) => xprsKindOf(from) == XprsKind.bot;

  /// A slash is being typed as the first thing in the box, and what of it.
  bool _slash = false;
  String _slashTyped = '';

  void _noteSlash() {
    final t = _input.text;
    final on = _editing == null &&
        t.startsWith('/') &&
        !t.contains(' ') &&
        !t.contains('\n');
    if (on == _slash && (!on || t == _slashTyped)) return;
    setState(() {
      _slash = on;
      _slashTyped = t;
    });
  }

  /// The words the bots here have named, newest first, `/help` always
  /// among them. Empty when no bot has written in this conversation.
  List<String> _botCommands() {
    final out = <String>[];
    var any = false, looked = 0;
    for (var i = widget.messages.length - 1; i >= 0 && looked < 300; i--) {
      final m = widget.messages[i];
      if (!_isBot((m['from'] ?? '').toString())) continue;
      any = true;
      looked++;
      for (final w in _commandWord.allMatches((m['text'] ?? '').toString())) {
        final c = w.group(0)!.toLowerCase();
        if (!out.contains(c) && out.length < 24) out.add(c);
      }
    }
    if (any && !out.contains('/help')) out.add('/help');
    return out;
  }

  void _sendCommand(String word) {
    widget.onSend(word, '');
    if (_slash) _input.clear();
  }

  // ── Mentions and group names (XPRS.md 7.5.2, 7.5.3) ───────────────────
  //
  // An `@` or `#` word being typed asks the wapp for completions (it knows
  // the room's people, the person's groups and the names the archivers
  // hold); its answer comes back on ChatRefsBus. Picking one writes it in
  // full, uppercase, as the wire has it.

  /// The `@` / `#` word before the cursor, uppercase; null when none.
  String? _ref;

  void _noteRef() {
    if (widget.onSuggest == null) return;
    final sel = _input.selection;
    final t = _input.text;
    final at = sel.isValid && sel.isCollapsed ? sel.baseOffset : t.length;
    final q = _editing == null && at >= 0 && at <= t.length
        ? xprsMdTypingRef(t.substring(0, at))
        : null;
    if (q == _ref) return;
    setState(() => _ref = q);
    widget.onSuggest!(q ?? '');
  }

  void _pickRef(String value) {
    final t = _input.text;
    final sel = _input.selection;
    final at = sel.isValid && sel.isCollapsed ? sel.baseOffset : t.length;
    final before = t.substring(0, at);
    final cut = before.lastIndexOf(RegExp(r'[@#]'));
    if (cut < 0) return;
    final head = '${before.substring(0, cut)}$value ';
    final tail = t.substring(at);
    _input.value = TextEditingValue(
      text: head + tail,
      selection: TextSelection.collapsed(offset: head.length),
    );
    _inputFocus.requestFocus();
  }

  /// The strip over the message box while an `@` or `#` word is typed.
  Widget? _refStrip() {
    final q = _ref;
    if (q == null) return null;
    final got = ChatRefsBus.suggest.value;
    // An answer for another word (a reply still on its way) is not shown.
    if (got.q != q) return null;
    final items = [
      for (final it in got.items)
        if (it.value.toUpperCase().startsWith(q) ||
            it.label.toUpperCase().contains(q.substring(1)))
          it,
    ];
    if (items.isEmpty) return null;
    return Container(
      width: double.infinity,
      color: ChatPalette.windowBg,
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (final it in items.take(12))
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ActionChip(
                label: Text(it.label.isEmpty || it.label == it.value
                    ? it.value
                    : '${it.value} · ${it.label}'),
                visualDensity: VisualDensity.compact,
                onPressed: () => _pickRef(it.value),
              ),
            ),
        ]),
      ),
    );
  }

  /// The strip over the message box while a slash is being typed.
  Widget? _commandStrip() {
    if (!_slash) return null;
    final typed = _slashTyped.toLowerCase();
    final words = [
      for (final c in _botCommands())
        if (c.startsWith(typed)) c,
    ];
    if (words.isEmpty) return null;
    return Container(
      width: double.infinity,
      color: ChatPalette.windowBg,
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (final c in words)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ActionChip(
                label: Text(c),
                visualDensity: VisualDensity.compact,
                onPressed: () => _sendCommand(c),
              ),
            ),
        ]),
      ),
    );
  }

  /// A message's words; in a bot's message its slash words send themselves.
  Widget _body(String t, String from) {
    if (!_isBot(from) || xprsMdHasMarkup(t) || !_commandWord.hasMatch(t)) {
      return _bodyText(t, from: from);
    }
    return _CommandText(t,
        pattern: _commandWord,
        style: _bodyStyle,
        wordColor: ChatPalette.link,
        onWord: _sendCommand);
  }

  /// The words changed: look for a link once the typing pauses. Nothing is
  /// asked while a message is being corrected (a correction carries words
  /// only, XPRS.md 7.8.1).
  void _onTyped() {
    _noteSlash();
    _noteRef();
    _draft.cardsOn = _editing == null;
    _draft.typed();
  }

  void _onDraft() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _input.removeListener(_onTyped);
    _draft.removeListener(_onDraft);
    ChatRefsBus.suggest.removeListener(_onRefsBus);
    _revealTimeout?.cancel();
    _flashTimer?.cancel();
    _seenWait?.cancel();
    _draft.dispose();
    _inputFocus.dispose();
    _scroll.dispose();
    _gallery.dispose();
    super.dispose();
  }

  // The lists are drawn from the newest message up (`reverse`): offset 0 is
  // the foot of the room, where a room opens, and older pages join at the far
  // end without moving what is on screen. Drawn top down, a room opened at a
  // bottom the list could only estimate, so it jumped up to eight frames in a
  // row laying out every bubble on the way (performance.md 8.36).
  void _onScroll() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    _atBottom = pos.pixels - pos.minScrollExtent <= 48;
    if (pos.maxScrollExtent - pos.pixels <= 400) _askOlder();
  }

  /// The oldest message drawn, asked about once ([ChatViewField.onOlder]).
  void _askOlder() {
    final ask = widget.onOlder;
    if (ask == null || _threadRootMid != null) return;
    for (final m in _visible) {
      final mid = (m['mid'] ?? '').toString();
      if (mid.isEmpty) continue;
      if (_askedOlder.add(mid)) ask(mid);
      return;
    }
  }

  final Set<String> _askedOlder = {};

  /// Pin the view to the newest message: the start of the reversed list.
  void _autoScroll() {
    if (!_scroll.hasClients) return;
    _scroll.jumpTo(_scroll.position.minScrollExtent);
    _atBottom = true;
  }

  /// A line break as it travels (XPRS.md 4.11): a packet is one line, so a
  /// break inside the words is U+2028, with the spaces around it dropped.
  /// LF never goes out.
  static String wireLines(String text) =>
      text.trim().replaceAll(RegExp(r'[ \t]*\r?\n[ \t]*'), '\u2028');

  /// The same words for the message box: lines again.
  static String boxLines(String text) =>
      text.replaceAll('\u2029', '\n\n').replaceAll('\u2028', '\n');

  void _send() {
    if (_editing != null) {
      final target = _editing!;
      final words = xprsMdUpcaseRefs(wireLines(_input.text));
      if (words.isEmpty) return;
      _cancelEdit();
      // Unchanged is not an edit: nothing is sent and nothing is marked edited.
      if (words != (target['text'] ?? '').toString().trim()) {
        widget.onEdit?.call(target, words);
      }
      return;
    }
    // The link's card and the staged attachments travel with the words:
    // one file per message (XPRS.md 7.7.7), so several files are several
    // messages, the words with the first.
    final texts = _draft.finishEach(
        xprsMdUpcaseRefs(wireLines(_input.text)),
        fits: widget.cardFits);
    if (texts.isEmpty) return;
    // Reply target: an explicit pick, else — inside a focused thread — the
    // thread itself, so a plain post stays in the thread (4chan style).
    var target = (_replyingTo?['mid'] ?? '').toString();
    if (target.isEmpty && _threadRootMid != null) target = _threadRootMid!;
    for (final text in texts) {
      widget.onSend(text, target);
    }
    _draft.clear();
    if (_replyingTo != null) setState(() => _replyingTo = null);
    _atBottom = true;
    // Type, Enter, type again — no click in between. Requested after the frame
    // so it survives the rebuild the new bubble triggers.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _inputFocus.requestFocus();
      // Scroll here too, not only when the message count changes: the echoed
      // bubble can arrive a frame or several later (it goes through the wapp
      // engine and back), and the composer growing/shrinking moves the bottom
      // on its own. Landing on the newest message is what the sender asked for
      // by pressing send.
      _autoScroll();
    });
  }

  /// The message being corrected, or null. The composer carries its words, and
  /// sending answers [ChatViewField.onEdit] instead of [ChatViewField.onSend].
  Map<String, dynamic>? _editing;

  void _startEdit(Map<String, dynamic> m) {
    if ((m['mid'] ?? '').toString().isEmpty) return;
    setState(() {
      _editing = m;
      _replyingTo = null;
    });
    _input.text = boxLines((m['text'] ?? '').toString());
    _input.selection = TextSelection.collapsed(offset: _input.text.length);
    _inputFocus.requestFocus();
  }

  void _cancelEdit() {
    setState(() => _editing = null);
    _input.clear();
  }

  /// "Delete for everyone" is a request every holder is asked to honour, not a
  /// guarantee (XPRS.md 7.8.2), so the dialog says what it can and cannot do.
  Future<void> _confirmUnsend(Map<String, dynamic> m, {required bool mine}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(mine
            ? 'geoui.chat.unsend.title.mine'
            : 'geoui.chat.unsend.title.other')),
        content: Text(tr(mine
            ? 'geoui.chat.unsend.body.mine'
            : 'geoui.chat.unsend.body.other')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('common.cancel'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr(mine ? 'common.delete' : 'common.remove'))),
        ],
      ),
    );
    if (ok == true) widget.onUnsend?.call(m);
  }

  void _startReply(Map<String, dynamic> m) {
    if ((m['mid'] ?? '').toString().isEmpty) return; // not threadable
    setState(() => _replyingTo = m);
    // The words come next: the cursor is in the box, as after Edit. Without
    // it the first keys after Reply went nowhere on the desktop.
    _inputFocus.requestFocus();
  }

  /// Toggle a like on someone else's message (outgoing ones show the count
  /// read-only). The wapp asks the core for the reaction (XPRS.md 7.5) and
  /// reports the tally back.
  void _toggleLike(Map<String, dynamic> m) {
    final mid = (m['mid'] ?? '').toString();
    if (mid.isEmpty) return;
    widget.onLike?.call(mid, m['liked'] != true);
  }

  static bool _isOut(Map<String, dynamic> m) =>
      (m['dir']?.toString() ?? 'in') == 'out';

  /// Secondary foreground *inside* a bubble (timestamps, badge labels, action
  /// icons). The outgoing bubble is a mid-tone green that dims the same greys
  /// further, so outgoing gets a little more weight to read alike.
  static Color _onBubbleFg(bool outgoing, int incomingAlpha) => ChatPalette
      .text
      .withAlpha(outgoing ? (incomingAlpha + 30).clamp(0, 255) : incomingAlpha);

  /// Signature verdict badge (xprs). verified=green, forged=red,
  /// unverified=grey (signed but sender key unknown). Nothing for unsigned.
  /// `carried:<network>`: a gateway carried it from another network, which
  /// vouched for the author (XPRS.md 9.11.5): trusted, named by that network.
  /// On the blue outgoing bubble those hues are unreadable, so verified and
  /// unverified go white and forged goes pale pink — still a warning, but legible.
  Widget _authBadge(Map<String, dynamic> m) {
    final a = (m['auth'] ?? '').toString();
    // `open:<network>`: brought in from one where anybody can say any name.
    // Nothing was checked, so nothing is claimed.
    if (a.isEmpty || a.startsWith('open:')) return const SizedBox.shrink();
    final out = _isOut(m);
    final IconData icon;
    final Color color;
    final String label;
    switch (a.startsWith('carried:') ? 'carried' : a) {
      case 'carried':
        final net = a.substring(8);
        icon = Icons.verified_outlined;
        color = out ? Colors.white : const Color(0xFF4CAF82);
        label = net.isEmpty
            ? 'carried'
            : 'from ${net[0].toUpperCase()}${net.substring(1)}';
        break;
      case 'verified':
        icon = Icons.verified_user;
        color = out ? Colors.white : const Color(0xFF4CAF82);
        label = 'verified';
        break;
      case 'bad':
        icon = Icons.gpp_bad;
        color = out ? const Color(0xFFFFC9D2) : const Color(0xFFE0607A);
        label = 'forged';
        break;
      default: // unverified
        icon = Icons.shield_outlined;
        color = _onBubbleFg(out, 120);
        label = 'unverified';
    }
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 12, color: color),
        const SizedBox(width: 2),
        Text(label,
            style: TextStyle(
                color: color, fontSize: 9.5, fontWeight: FontWeight.w600)),
      ]),
    );
  }

  /// `edited` on a message its author corrected (XPRS.md 7.8.1). A moderator's
  /// change is attributed on a line of its own instead.
  Widget _editedBadge(Map<String, dynamic> m) {
    if (m['edited'] != true || (m['editedBy'] ?? '').toString().isNotEmpty) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: Text(
        tr('geoui.chat.edited'),
        style: TextStyle(
            color: _onBubbleFg(_isOut(m), 150),
            fontSize: ChatPalette.metaSize,
            fontStyle: FontStyle.italic),
      ),
    );
  }

  /// The lock on a 1:1 message: closed when its body travelled sealed to or
  /// from this peer, open when it crossed as clear text. The wapp says which
  /// (`enc` / `plain`, section 9.2: privacy is a property of each packet), and
  /// says nothing for a group or a note, which have no lock to show. It is the
  /// wire's verdict on THIS message, never the composer's setting now.
  Widget _encBadge(Map<String, dynamic> m) {
    final sealed = m['enc'] == true;
    if (!sealed && m['plain'] != true) return const SizedBox.shrink();
    // A legacy "private" message is labelled by _privBadge instead.
    if (m['private'] == true) return const SizedBox.shrink();
    final color = sealed
        ? (_isOut(m) ? Colors.white : const Color(0xFF63B0E8))
        : const Color(0xFFE0A030);
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: Tooltip(
        message: tr(sealed ? 'geoui.chat.encrypted' : 'geoui.chat.clear_text'),
        child: Icon(sealed ? Icons.lock : Icons.lock_open,
            size: 13, color: color),
      ),
    );
  }

  /// Private badge: this message travelled Reticulum-only (never over APRS) —
  /// tags it as distinct from public APRS traffic. The wapp sets `private`.
  Widget _privBadge(Map<String, dynamic> m) {
    if (m['private'] != true) return const SizedBox.shrink();
    final color = _onBubbleAccent(_isOut(m));
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.lock, size: 12, color: color),
        const SizedBox(width: 2),
        Text(tr('geoui.chat.private'),
            style: TextStyle(
                color: color, fontSize: 9.5, fontWeight: FontWeight.w600)),
      ]),
    );
  }

  /// Delivery ticks on our own 1:1 messages, the way a phone messenger does it:
  /// **nothing** while it is still on its way, ✓ once it reached the other
  /// device, ✓✓ once it was read.
  ///
  /// Nothing-means-pending is the important half. There is no server here to
  /// take custody, so a message can genuinely sit undelivered for a long time
  /// (the peer is out of range, and section 13.7.2 of docs/XPRS.md deliberately
  /// stops re-airing at it) — and an optimistic tick on a message nobody has
  /// received would be a lie the user acts on.
  ///
  /// The wapp only sets `status` on outgoing 1:1 messages, so groups, geochat
  /// and Activity never show a tick.
  Widget _statusBadge(Map<String, dynamic> m) {
    final s = (m['status'] ?? '').toString();
    final IconData icon;
    final Color color;
    switch (s) {
      case 'read':
        // WhatsApp's blue double-tick for read, a grey single one for
        // delivered.
        icon = Icons.done_all;
        color = ChatPalette.link;
        break;
      case 'delivered':
        icon = Icons.done;
        color = _onBubbleFg(true, 150);
        break;
      // Waiting in the core's outbox for the recipient's key: not lost, not
      // sent, and it leaves sealed when the key arrives.
      case 'key':
        return Padding(
          padding: const EdgeInsets.only(left: 6),
          child: Tooltip(
            message: tr('geoui.chat.status.key'),
            child: Icon(Icons.key, size: 14, color: _onBubbleFg(true, 170)),
          ),
        );
      case 'expired':
        return Padding(
          padding: const EdgeInsets.only(left: 6),
          child: Tooltip(
            message: tr('geoui.chat.status.expired'),
            child: const Icon(Icons.error_outline,
                size: 15, color: Color(0xFFFFB4A9)),
          ),
        );
      default:
        // Pending, or a state we do not render: show nothing at all.
        return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: Icon(icon, size: 15, color: color),
    );
  }

  static const _likeColor = Color(0xFFE8638F);

  /// Heart + like count for a message. Interactive on others' messages;
  /// read-only (just the count) on our own. Hidden when not threadable.
  Widget _likeButton(Map<String, dynamic> m, {bool big = false}) {
    final mid = (m['mid'] ?? '').toString();
    if (mid.isEmpty) return const SizedBox.shrink();
    final outgoing = _isOut(m);
    final liked = m['liked'] == true;
    final count = (m['likes'] as num?)?.toInt() ?? 0;
    // Hide entirely on our own messages with no likes yet (nothing to show).
    if (outgoing && count == 0) return const SizedBox.shrink();
    // On OUR message the heart cannot mean "I liked this" — we do not like our
    // own — so it means "this HAS been liked". Showing the hollow outline next
    // to a count of 1 read as nobody had, which is the opposite of what
    // happened. On someone else's message it still reports OUR vote.
    final filled = outgoing ? count > 0 : liked;
    // The pink heart vanishes against the solid blue outgoing bubble, so the
    // filled state goes white there, like the ticks and thread accent do.
    final color = filled
        ? (outgoing ? Colors.white : _likeColor)
        : _onBubbleFg(outgoing, 140);
    final child = Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(filled ? Icons.favorite : Icons.favorite_border,
          size: big ? 16 : 13, color: color),
      if (count > 0) ...[
        const SizedBox(width: 3),
        Text('$count',
            style: TextStyle(
                color: color,
                fontSize: big ? 12.5 : 10,
                fontWeight: FontWeight.w600)),
      ],
    ]);
    if (outgoing || widget.onLike == null) {
      return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
          child: child);
    }
    return InkWell(
      onTap: () => _toggleLike(m),
      borderRadius: BorderRadius.circular(4),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
        child: child,
      ),
    );
  }

  /// Walk up the parent chain to the visible root of a message's thread.
  String _rootMid(Map<String, dynamic> m) {
    var cur = m;
    final seen = <String>{};
    while (true) {
      final p = (cur['parent'] ?? '').toString();
      if (p.isEmpty) break;
      final parent = _byMid[p];
      if (parent == null) break; // parent not loaded → cur is the visible root
      final cmid = (cur['mid'] ?? '').toString();
      if (cmid.isNotEmpty) seen.add(cmid);
      final pmid = (parent['mid'] ?? '').toString();
      if (pmid.isEmpty || seen.contains(pmid)) break; // cycle guard
      cur = parent;
    }
    return (cur['mid'] ?? '').toString();
  }

  /// A message participates in a thread if it replies to something or has replies.
  bool _isThreaded(Map<String, dynamic> m) {
    final mid = (m['mid'] ?? '').toString();
    return (m['parent'] ?? '').toString().isNotEmpty ||
        (mid.isNotEmpty && (_replyCount[mid] ?? 0) > 0);
  }

  void _openThread(Map<String, dynamic> m) {
    final root = _rootMid(m);
    if (root.isEmpty) return;
    setState(() => _threadRootMid = root);
    _atBottom = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoScroll());
  }

  /// One-line snippet of a message for quoted-reply display.
  String _snippet(Map<String, dynamic> m) {
    final call = (m['from'] ?? '').toString();
    final n = call.isEmpty ? null : ChatViewField.nameOf?.call(call);
    final from = (n == null || n.isEmpty) ? call : n;
    var text = (m['text'] ?? '').toString().replaceAll('\n', ' ');
    if (text.length > 60) text = '${text.substring(0, 60)}…';
    return from.isEmpty ? text : '$from: $text';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    _refreshDerived(widget.messages);
    final messages = _visible;

    final asked = widget.takeJump?.call();
    if (asked != null && asked.isNotEmpty) _pendingJump = asked;
    if (_pendingJump != null &&
        _jumping != _pendingJump &&
        _byMid.containsKey(_pendingJump)) {
      final mid = _jumping = _pendingJump!;
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToMid(mid));
    }
    if (widget.marks.isNotEmpty) _scheduleSeenCheck();

    if (messages.length != _lastCount) {
      final grew = messages.length > _lastCount;
      _lastCount = messages.length;
      // Only follow new messages when already at the bottom; otherwise hold
      // the current scroll position so history reading isn't disrupted.
      // A jump being made (a tapped notification) owns the scroll.
      if (grew && _atBottom && _pendingJump == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _autoScroll());
      }
    }

    // Fill mode: fill the parent's bounded height with list + compose,
    // no min/max box or label/tip (used in the map's floating overlay).
    if (widget.fill) {
      return Container(
        color: ChatPalette.chatBg,
        child: Column(
          children: [
            Expanded(child: _messageList(cs, messages)),
            if (widget.composerAccessory != null) widget.composerAccessory!,
            _composeBar(cs),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.label.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 6),
              child: Text(
                widget.label,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: ChatPalette.accent,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ),
          Container(
            constraints: const BoxConstraints(minHeight: 200, maxHeight: 460),
            decoration: BoxDecoration(
              color: ChatPalette.chatBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: cs.outlineVariant.withAlpha(80)),
            ),
            child: Column(
              children: [
                Expanded(child: _messageList(cs, messages)),
                const Divider(height: 1),
                if (widget.composerAccessory != null) widget.composerAccessory!,
                _composeBar(cs),
              ],
            ),
          ),
          if (widget.tip != null && widget.tip!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 4, top: 6),
              child: Text(
                widget.tip!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
              ),
            ),
        ],
      ),
    );
  }

  /// Widest a bubble may grow: most of the pane, as on a phone, but not a
  /// line so long it is hard to read on a desktop window.
  double _bubbleMaxW = 440;

  Widget _messageList(ColorScheme cs, List<Map<String, dynamic>> messages) =>
      MediaGallery(source: _gallery, child: _messageListBody(cs, messages));

  Widget _messageListBody(
          ColorScheme cs, List<Map<String, dynamic>> messages) =>
      LayoutBuilder(builder: (context, c) {
        _bubbleMaxW = (c.maxWidth * 0.8).clamp(160.0, 560.0);
        final rows = NotificationListener<ScrollEndNotification>(
          onNotification: (_) {
            if (widget.marks.isNotEmpty) _scheduleSeenCheck();
            return false;
          },
          child: KeyedSubtree(key: _listKey, child: _messageRows(cs, messages)),
        );
        final unseen = _threadRootMid == null ? _unseenMarks : const <String>[];
        if (unseen.isEmpty) return rows;
        return Stack(
          children: [
            Positioned.fill(child: rows),
            Positioned(right: 14, bottom: 14, child: _lateButton(unseen)),
          ],
        );
      });

  /// The way to words that arrived late: an up arrow with how many there are
  /// to see. A tap lands on the oldest of them.
  Widget _lateButton(List<String> unseen) => Tooltip(
        message: tr('geoui.chat.late'),
        child: Material(
          color: ChatPalette.raised,
          shape: const StadiumBorder(),
          elevation: 3,
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: () => _jumpTo(unseen.first),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.arrow_upward,
                      size: 18, color: ChatPalette.accent),
                  const SizedBox(width: 6),
                  Text(
                    '${unseen.length}',
                    style: const TextStyle(
                        color: ChatPalette.accent,
                        fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

  /// Land on [mid]: at once when it is drawn, otherwise once the wapp has sent
  /// the rows down to it (onAround), which arrive through a rebuild.
  void _jumpTo(String mid) {
    _pendingJump = mid;
    if (_byMid.containsKey(mid)) {
      _jumping = mid;
      _scrollToMid(mid);
    } else if (widget.onAround != null && _askedAround.add(mid)) {
      widget.onAround!(mid);
    } else {
      // Nothing more can bring it here (withdrawn, or the wapp has no rows):
      // count it as seen so the button does not point at nothing.
      _pendingJump = null;
      _markSeen([mid]);
    }
  }

  /// Bring [mid]'s bubble into view. The list is built lazily with bubbles of
  /// every height, so an unbuilt bubble has no position yet: jump to where it
  /// should be by its index, let the frame lay it out, and try again. Bounded,
  /// as [_autoScroll] is.
  void _scrollToMid(String mid, {int tries = 8}) {
    if (!mounted || !_scroll.hasClients || _pendingJump != mid) {
      if (_jumping == mid) _jumping = null;
      return;
    }
    final ctx = _markKeys[mid]?.currentContext;
    if (ctx != null) {
      _pendingJump = null;
      _jumping = null;
      _atBottom = false;
      Scrollable.ensureVisible(ctx,
          alignment: 0.3, duration: const Duration(milliseconds: 250));
      setState(() => _flashMid = mid);
      _flashTimer?.cancel();
      _flashTimer = Timer(const Duration(milliseconds: 1600), () {
        if (mounted) setState(() => _flashMid = null);
      });
      _scheduleSeenCheck();
      return;
    }
    if (tries <= 0) {
      _pendingJump = null;
      _jumping = null;
      return;
    }
    final i = _visible.indexWhere((m) => (m['mid'] ?? '') == mid);
    if (i < 0) {
      _jumping = null;
      return;
    }
    final n = _visible.length;
    final pos = _scroll.position;
    _atBottom = false;
    // Reversed: the newest message is at offset 0.
    _scroll.jumpTo(n <= 1 ? 0.0 : pos.maxScrollExtent * (n - 1 - i) / (n - 1));
    setState(() {}); // the bubble at that place now carries its key
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _scrollToMid(mid, tries: tries - 1));
  }

  void _scheduleSeenCheck() {
    _seenWait?.cancel();
    _seenWait = Timer(const Duration(milliseconds: 400), _checkSeen);
  }

  /// Which marked bubbles are inside the list's viewport now. A bubble counts
  /// once half of it (or all of a tall one's view) has been on screen.
  void _checkSeen() {
    if (!mounted) return;
    final listBox = _listKey.currentContext?.findRenderObject();
    if (listBox is! RenderBox || !listBox.hasSize) return;
    final top = listBox.localToGlobal(Offset.zero).dy;
    final bottom = top + listBox.size.height;
    final seen = <String>[];
    for (final mid in _unseenMarks) {
      final box = _markKeys[mid]?.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize || !box.attached) continue;
      final y = box.localToGlobal(Offset.zero).dy;
      final h = box.size.height;
      final shown = (y + h).clamp(top, bottom) - y.clamp(top, bottom);
      if (shown >= (h / 2).clamp(0.0, (bottom - top) / 2)) seen.add(mid);
    }
    if (seen.isNotEmpty) _markSeen(seen);
  }

  void _markSeen(List<String> mids) {
    setState(() => _seenMarks.addAll(mids));
    widget.onMarksSeen?.call(mids);
  }

  /// A marked bubble (or the jump target) wears its key, and the flash after
  /// a jump.
  Widget _marked(Map<String, dynamic> m, Widget bubble) {
    final mid = (m['mid'] ?? '').toString();
    if (mid.isEmpty ||
        !(mid == _pendingJump || mid == _flashMid || widget.marks.contains(mid))) {
      return bubble;
    }
    return KeyedSubtree(
      key: _markKey(mid),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 300),
        color: mid == _flashMid
            ? ChatPalette.accent.withAlpha(50)
            : Colors.transparent,
        child: bubble,
      ),
    );
  }

  Widget _messageRows(ColorScheme cs, List<Map<String, dynamic>> messages) {
    // Indexes are maintained by _refreshDerived (not per frame).

    // Focused thread view: the tapped thread shown forum-style — the root
    // message becomes a topic header and the replies stack beneath it.
    final root = _threadRootMid;
    if (root != null) {
      final members = [for (final m in messages) if (_rootMid(m) == root) m];
      if (members.isEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _threadRootMid = null);
        });
      }
      final op = _byMid[root];
      final replies = [for (final m in members) if ((m['mid'] ?? '') != root) m];
      var totalLikes = 0;
      for (final m in members) {
        totalLikes += (m['likes'] as num?)?.toInt() ?? 0;
      }
      return Column(
        children: [
          op != null
              ? _threadTopic(cs, op, members.length, totalLikes)
              : _threadHeader(cs, members.length),
          Expanded(
            child: ListView.builder(
              controller: _scroll,
              reverse: true,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              itemCount: op != null ? replies.length : members.length,
              itemBuilder: (context, k) {
                final list = op != null ? replies : members;
                final i = list.length - 1 - k;
                return _bubble(list[i],
                    inThread: true, first: _startsRun(list, i));
              },
            ),
          ),
        ],
      );
    }

    if (messages.isEmpty) {
      return Center(
        child: Text(tr('geoui.chat.empty'),
            style: const TextStyle(color: ChatPalette.secondary, fontSize: 14)),
      );
    }
    // Each row keeps its message's key, and the list finds it again by that
    // key: a message arriving at the foot while somebody reads further up
    // would otherwise move every row on screen by one (rows are matched by
    // position, and position 0 is the newest).
    final n = messages.length;
    final at = <String, int>{};
    for (var i = 0; i < n; i++) {
      final key = _rowKey(messages[i]);
      if (key.isNotEmpty) at[key] = n - 1 - i;
    }
    return ListView.builder(
      controller: _scroll,
      reverse: true,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
      itemCount: n,
      findChildIndexCallback: (key) =>
          key is ValueKey<String> ? at[key.value] : null,
      itemBuilder: (context, k) {
        final i = n - 1 - k;
        final head = _dayHeader(messages, i);
        final bubble = _marked(
            messages[i],
            _bubble(messages[i],
                first: head != null || _startsRun(messages, i)));
        final key = _rowKey(messages[i]);
        final row = head == null
            ? bubble
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [head, bubble],
              );
        return key.isEmpty ? row : KeyedSubtree(key: ValueKey(key), child: row);
      },
    );
  }

  /// What names a row between builds: its message id, or the wapp's key.
  static String _rowKey(Map<String, dynamic> m) {
    final mid = (m['mid'] ?? '').toString();
    if (mid.isNotEmpty) return 'm:$mid';
    final key = (m['key'] ?? '').toString();
    return key.isEmpty ? '' : 'k:$key';
  }

  /// The day separator above message [i], or null when it belongs to the same
  /// day as the one before it.
  ///
  /// A bubble carries a time and no day, which is unreadable the moment you
  /// scroll: 09:41 could be this morning or last month. The wapp tags every
  /// message with the calendar day it fell on, in the reader's own time, and
  /// the run of messages sharing one day gets a single heading — the way every
  /// messenger does it. A message stored before the wapp sent a date has none,
  /// and simply gets no heading rather than a wrong one.
  Widget? _dayHeader(List<Map<String, dynamic>> messages, int i) {
    final day = (messages[i]['date'] ?? '').toString();
    if (day.isEmpty) return null;
    if (i > 0 && (messages[i - 1]['date'] ?? '').toString() == day) return null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: ChatPalette.raised,
            borderRadius: BorderRadius.circular(ChatPalette.bubbleRadius),
          ),
          child: Text(
            _dayLabel(day),
            style: const TextStyle(
              color: ChatPalette.secondary,
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  /// Whether message [i] opens a run: the first of consecutive bubbles from
  /// one sender. Only the first carries the tail and the sender's name, and
  /// runs sit further apart than the bubbles inside one, the way WhatsApp
  /// groups a burst of messages.
  static bool _startsRun(List<Map<String, dynamic>> list, int i) {
    if (i == 0) return true;
    final a = list[i - 1], b = list[i];
    if (a['sys'] == true || b['sys'] == true) return true;
    // The name's line also says which network or frequency the words came
    // over: when that changes, it is said again.
    return _isOut(a) != _isOut(b) ||
        (a['from'] ?? '').toString() != (b['from'] ?? '').toString() ||
        (a['net'] ?? '').toString() != (b['net'] ?? '').toString();
  }

  /// `2026-09-08` as somebody would say it: today and yesterday by name, this
  /// week by weekday, this year without the year, anything older in full.
  static String _dayLabel(String ymd) => chatDayLabel(ymd);

  /// Forum-style topic header: the thread's root message rendered as the topic,
  /// with a back arrow, the original post in full, and a summary line ("N
  /// messages" + total likes in the thread) plus a like control for the topic.
  Widget _threadTopic(
      ColorScheme cs, Map<String, dynamic> op, int count, int totalLikes) {
    final from = (op['from'] ?? '').toString();
    final text = (op['text'] ?? '').toString();
    final time = (op['time'] ?? '').toString();
    final via = (op['via'] ?? '').toString();
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: ChatPalette.accent.withAlpha(26),
        border: Border(
            bottom: BorderSide(color: ChatPalette.accent.withAlpha(90), width: 1)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: () => setState(() => _threadRootMid = null),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 12, 2),
              child: Row(children: [
                const Icon(Icons.arrow_back, size: 18, color: ChatPalette.accent),
                const SizedBox(width: 6),
                Text(tr('geoui.chat.back'),
                    style: const TextStyle(
                        color: ChatPalette.accent,
                        fontSize: 12,
                        fontWeight: FontWeight.w600)),
              ]),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  if (from.isNotEmpty)
                    Flexible(
                      child: Text(ChatViewField.senderLabel(from),
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: ChatPalette.accent,
                              fontSize: 13,
                              fontWeight: FontWeight.bold)),
                    ),
                  if (via.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    _viaChip(via),
                  ],
                  if ((op['net'] ?? '').toString().isNotEmpty) ...[
                    const SizedBox(width: 4),
                    _viaChip((op['net'] ?? '').toString()),
                  ],
                  if (time.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Text(time,
                        style: TextStyle(
                            color: Colors.white.withAlpha(120), fontSize: 10)),
                  ],
                  _authBadge(op),
                ]),
                const SizedBox(height: 5),
                Text(text,
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        height: 1.25)),
                const SizedBox(height: 9),
                Row(children: [
                  Icon(Icons.forum_outlined,
                      size: 14, color: Colors.white.withAlpha(160)),
                  const SizedBox(width: 5),
                  Text(trn('geoui.chat.messages', count),
                      style: TextStyle(
                          color: Colors.white.withAlpha(180),
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600)),
                  if (totalLikes > 0) ...[
                    const SizedBox(width: 12),
                    const Icon(Icons.favorite, size: 12, color: _likeColor),
                    const SizedBox(width: 4),
                    Text('$totalLikes',
                        style: const TextStyle(
                            color: _likeColor,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600)),
                  ],
                  const Spacer(),
                  _likeButton(op, big: true),
                ]),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Header shown above a focused thread, with a back arrow to the full chat.
  Widget _threadHeader(ColorScheme cs, int count) {
    final countText = trn('geoui.chat.messages', count);
    return InkWell(
      onTap: () => setState(() => _threadRootMid = null),
      child: Container(
        padding: const EdgeInsets.fromLTRB(8, 8, 12, 8),
        decoration: BoxDecoration(
          color: ChatPalette.accent.withAlpha(22),
          border: Border(bottom: BorderSide(color: cs.outlineVariant.withAlpha(60))),
        ),
        child: Row(
          children: [
            const Icon(Icons.arrow_back, size: 18, color: ChatPalette.accent),
            const SizedBox(width: 8),
            const Icon(Icons.forum_outlined, size: 15, color: ChatPalette.accent),
            const SizedBox(width: 6),
            Text(tr('geoui.chat.thread', {'messages': countText}),
                style: const TextStyle(
                    color: ChatPalette.accent, fontSize: 13, fontWeight: FontWeight.w600)),
            const Spacer(),
            Text(tr('geoui.chat.back'),
                style: TextStyle(color: Colors.white.withAlpha(120), fontSize: 11)),
          ],
        ),
      ),
    );
  }

  /// The message text with media tokens removed (they render as thumbnails);
  /// leftover runs of whitespace collapse so the caption reads naturally.
  static String _textWithoutTokens(String text) => text
      .replaceAll(RegExp(r'file:[A-Za-z0-9_-]{43}\.[a-z0-9]{1,18}'), '')
      .replaceAll(RegExp(r'\bih:[0-9a-fA-F]{40}\b'), '') // BitTorrent hint
      .replaceAll(RegExp(r'\bsz:\d+\b'), '') // media size hint
      .replaceAll(RegExp(r'\bam:[0-9a-f]{6}\b'), '') // receipt correlation id
      // Spaces only: U+2028/U+2029 and newlines are the text's layout.
      .replaceAll(RegExp(r'[ \t]+'), ' ')
      .trim();

  /// The media references in [text], found once per text: a bubble searched
  /// its words with a pattern at every redraw (performance.md 8.36).
  static List<MediaRef> _refsIn(String text) {
    final hit = _refsByText.remove(text);
    if (hit != null) return _refsByText[text] = hit;
    final refs = MediaRef.findAll(text);
    _refsByText[text] = refs;
    if (_refsByText.length > 512) _refsByText.remove(_refsByText.keys.first);
    return refs;
  }

  static final Map<String, List<MediaRef>> _refsByText = {};

  /// Whether the media of a message with [text] may be asked for now: once a
  /// minute at most.
  static bool _fetchDue(String text) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = _fetchAskedAt[text];
    if (last != null && now - last < 60000) return false;
    _fetchAskedAt.remove(text);
    _fetchAskedAt[text] = now;
    if (_fetchAskedAt.length > 512) {
      _fetchAskedAt.remove(_fetchAskedAt.keys.first);
    }
    return true;
  }

  static final Map<String, int> _fetchAskedAt = {};

  // Shrink-wrap a text bubble's column to its content width so the meta line can
  // right-align under the text. Media bubbles skip this (Wrap has no intrinsics).
  Widget _maybeIntrinsicWidth(bool tight, Widget child) =>
      tight ? IntrinsicWidth(child: child) : child;

  /// Ask the core to open a redacted message, and remember that we did.
  ///
  /// One door for every conversation: a 1:1, the Local room and a closed group
  /// are all this widget, so opening a message works the same in all three and
  /// there is nowhere for a second implementation to grow.
  void _startReveal(String mid) {
    setState(() => _revealing.add(mid));
    _revealTimeout?.cancel();
    _revealTimeout = Timer(const Duration(seconds: 25), () {
      if (mounted) setState(_revealing.clear);
    });
    widget.onReveal!(mid);
  }

  /// A redacted message's body: the bars, a lock+tip line, and a tap that asks
  /// the core to open it (9.2.1). The reveal is transient and comes back as a
  /// ui.convo.reveal, so the reader taps every time; only the passphrase sticks.
  ///
  /// While the core is deriving the key the line becomes a spinner: 6.2.1 pays
  /// a full PBKDF2 per message BY DESIGN ("the derivation is the strength"), so
  /// the seconds are not going away and the tap has to account for them. The
  /// bars stay exactly where they are, so nothing moves under the finger.
  Widget _lockedText(String mid, String bars, String tip, bool outgoing) {
    final working = _revealing.contains(mid);
    return InkWell(
      // Inert while it works: a second tap cannot hurry a derivation, it can
      // only order another one.
      onTap: (widget.onReveal == null || mid.isEmpty || working)
          ? null
          : () => _startReveal(mid),
      borderRadius: BorderRadius.circular(4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // The words around the bars are a message like any other: bold,
          // links and line breaks are drawn before it is opened too, not
          // only after (it used to show `**bold**` until revealed).
          _bodyText(bars),
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (working)
                SizedBox(
                  width: 11,
                  height: 11,
                  child: CircularProgressIndicator(
                      strokeWidth: 1.6, color: _onBubbleFg(outgoing, 150)),
                )
              else
                Icon(Icons.lock_outline,
                    size: 11, color: _onBubbleFg(outgoing, 150)),
              const SizedBox(width: 3),
              Flexible(
                child: Text(working ? 'Opening\u2026' : tip,
                    style: TextStyle(
                        color: _onBubbleFg(outgoing, 150),
                        fontSize: 11,
                        fontStyle: FontStyle.italic)),
              ),
            ]),
          ),
        ],
      ),
    );
  }

  Widget _bubble(Map<String, dynamic> m,
      {bool inThread = false, bool first = true}) {
    // System note: a centred pill like the day separator (no avatar, name,
    // bubble or badges), the way WhatsApp shows "Messages are encrypted".
    if (m['sys'] == true) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 6),
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: ChatPalette.raised,
              borderRadius: BorderRadius.circular(ChatPalette.bubbleRadius),
            ),
            child: Text(
              m['text']?.toString() ?? '',
              textAlign: TextAlign.center,
              style: const TextStyle(
                  color: ChatPalette.secondary, fontSize: 12.5),
            ),
          ),
        ),
      );
    }
    // A message that was withdrawn (XPRS.md 7.8.2) keeps its place and loses
    // its words, which are destroyed. A moderator's removal says whose it was.
    if (m['deleted'] == true) {
      final by = (m['editedBy'] ?? '').toString();
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 6),
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: ChatPalette.raised,
              borderRadius: BorderRadius.circular(ChatPalette.bubbleRadius),
            ),
            child: Text(
              by.isEmpty
                  ? tr('geoui.chat.deleted')
                  : tr('geoui.chat.removed_by', {'by': by}),
              textAlign: TextAlign.center,
              style: const TextStyle(
                  color: ChatPalette.secondary,
                  fontSize: 12.5,
                  fontStyle: FontStyle.italic),
            ),
          ),
        ),
      );
    }
    final outgoing = (m['dir']?.toString() ?? 'in') == 'out';
    final from = m['from']?.toString() ?? '';
    final text = m['text']?.toString() ?? '';
    // Redacted content (9.2.1): a message the wapp flagged obfuscated shows its
    // bars behind a tap. `revealed` is set transiently after a successful open;
    // it is never persisted, so a reopened conversation starts locked again.
    final obf = m['obfuscated'] == true;
    final revealed = m['revealed']?.toString();
    final locked = obf && (revealed == null || revealed.isEmpty);
    final revealTip = (m['tip']?.toString() ?? '').isNotEmpty
        ? m['tip'].toString()
        : tr('geoui.chat.reveal');
    final revealMid = m['mid']?.toString() ?? '';
    // The answer landed (or the conversation re-locked): the reveal we were
    // waiting on is over, so drop the mark. No setState -- this frame is
    // already drawing the new state, and an unmarked message draws no spinner.
    if (!locked && revealMid.isNotEmpty) _revealing.remove(revealMid);
    final shownText = (revealed != null && revealed.isNotEmpty) ? revealed : text;
    // XPRS section 16 media references: render each `file:<sha256>.<ext>` token as a
    // tappable thumbnail and drop the raw token from the visible text.
    final mediaRefs = _refsIn(text);
    // Auto-fetch any referenced media we don't hold yet, using the ih:/pa: hints
    // in this same message. Idempotent (dedup + archive.has + in-flight guard);
    // asked at most once a minute per message, not at every redraw of the
    // bubble -- this catches history and live messages alike, regardless of
    // which screen is foreground.
    if (mediaRefs.isNotEmpty && _fetchDue(text)) {
      maybeFetchSharedMedia(text, m['dir']?.toString() ?? 'in', from: from);
    }
    // A text-only bubble can shrink-wrap to its content width (via IntrinsicWidth),
    // which lets the meta line (time + ⋮) right-align under the text. Media bubbles
    // keep the simple layout (Wrap doesn't support intrinsic sizing).
    final tight = mediaRefs.isEmpty;
    final time = m['time']?.toString() ?? '';
    final via = m['via']?.toString() ?? '';
    // The sender's network when bridged in (Meshtastic/MeshCore), shown as a
    // tag beside the bearer so a reader knows an MT callsign is not one of ours.
    final net = (m['net'] ?? '').toString();
    final parent = (m['parent'] ?? '').toString();
    final threadable = (m['mid'] ?? '').toString().isNotEmpty;
    final mid = (m['mid'] ?? '').toString();
    final replies = mid.isEmpty ? 0 : (_replyCount[mid] ?? 0);
    // Outside a focused thread, a message that's part of a thread opens it on tap.
    final canOpen = !inThread && _isThreaded(m);
    final bubbleColor = outgoing ? _outColor : _inColor;
    const r = Radius.circular(ChatPalette.bubbleRadius);
    // The first bubble of a run squares the corner on the sender's side and
    // grows a tail there; the rest of the run is plain rounded rectangles.
    final bubble = Container(
      padding: const EdgeInsets.fromLTRB(9, 6, 9, 5),
      constraints: BoxConstraints(maxWidth: _bubbleMaxW),
      decoration: BoxDecoration(
        color: bubbleColor,
        borderRadius: BorderRadius.only(
          topLeft: first && !outgoing ? Radius.zero : r,
          topRight: first && outgoing ? Radius.zero : r,
          bottomLeft: r,
          bottomRight: r,
        ),
      ),
      child: _maybeIntrinsicWidth(
        tight,
        Column(
        crossAxisAlignment:
            tight ? CrossAxisAlignment.stretch : CrossAxisAlignment.start,
        children: [
          // The name heads a run only: a burst from one sender reads as one
          // voice, and repeating it on every bubble was most of the noise.
          if (first && !outgoing && (from.isNotEmpty || via.isNotEmpty))
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (from.isNotEmpty)
                    Flexible(
                      // The sender name opens their profile when the host
                      // offers one (onSenderTap).
                      child: InkWell(
                        onTap: widget.onSenderTap == null
                            ? () => _showMessageMenu(m, text, from, outgoing)
                            : () => widget.onSenderTap!(from),
                        borderRadius: BorderRadius.circular(4),
                        child: Text(
                          ChatViewField.senderLabel(from),
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: ChatPalette.senderColor(from),
                              fontSize: ChatPalette.senderSize,
                              fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  if (from.isNotEmpty)
                    if (ChatViewField.distanceOf?.call(from) case final far?
                        when far.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Text(
                        far,
                        style: const TextStyle(
                            color: ChatPalette.secondary, fontSize: 11),
                      ),
                    ],
                  if (via.isNotEmpty) ...[
                    if (from.isNotEmpty) const SizedBox(width: 6),
                    _viaChip(via),
                  ],
                  if (net.isNotEmpty) ...[
                    const SizedBox(width: 4),
                    _viaChip(net),
                  ],
                ],
              ),
            ),
          // The quote sits under the sender's name, as in WhatsApp.
          // Forum-style thread view: don't re-quote the root on every reply.
          // Nested replies (parent != root) keep their quote for context.
          if (parent.isNotEmpty &&
              !(inThread && parent == _threadRootMid))
            _quotedParent(parent, outgoing),
          // A picture comes first and its words below it, as in Telegram.
          if (mediaRefs.isEmpty) ...[
            // A file the message carries without naming it yet.
            if ((m['mid'] ?? '').toString().isNotEmpty)
              MessageAttachment(
                  key: ValueKey('att:${m['mid']}'),
                  mid: m['mid'].toString(),
                  from: from),
            (locked
                ? _lockedText(revealMid, text, revealTip, outgoing)
                : _body(shownText, from)),
          ] else ...[
            Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 4),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final r in mediaRefs)
                    MediaThumbnail(
                        ref: r,
                        size: mediaSizeHint(text),
                        from: from,
                        wholePicture: true),
                ],
              ),
            ),
            if (_textWithoutTokens(shownText).isNotEmpty)
              _body(_textWithoutTokens(shownText), from),
          ],
          // A moderator changed these words: say who, never a bare "edited"
          // (XPRS.md 10.4.1), so nobody's words change without attribution.
          if (m['edited'] == true && (m['editedBy'] ?? '').toString().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                tr('geoui.chat.edited_by', {'by': m['editedBy']}),
                style: TextStyle(
                    color: _onBubbleFg(outgoing, 170),
                    fontSize: ChatPalette.metaSize,
                    fontStyle: FontStyle.italic),
              ),
            ),
          if ((m['meta']?.toString() ?? '').isNotEmpty)
            _metaLine(m, outgoing),
          Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (time.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    time,
                    style: TextStyle(
                        color: _onBubbleFg(outgoing, 150),
                        fontSize: ChatPalette.metaSize),
                  ),
                ),
              _editedBadge(m),
              _encBadge(m),
              _authBadge(m),
              _privBadge(m),
              if (outgoing) _statusBadge(m),
              if (threadable) ...[
                const SizedBox(width: 8),
                InkWell(
                  onTap: () => _startReply(m),
                  borderRadius: BorderRadius.circular(4),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.reply,
                          size: 12, color: _onBubbleFg(outgoing, 140)),
                      const SizedBox(width: 2),
                      Text(tr('geoui.chat.reply'),
                          style: TextStyle(
                              color: _onBubbleFg(outgoing, 140), fontSize: 10)),
                    ]),
                  ),
                ),
              ],
              // "N replies" opens the focused thread (only in the full chat).
              if (replies > 0 && !inThread) ...[
                const SizedBox(width: 10),
                InkWell(
                  onTap: () => _openThread(m),
                  borderRadius: BorderRadius.circular(4),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.forum_outlined,
                          size: 12, color: _onBubbleAccent(outgoing)),
                      const SizedBox(width: 3),
                      Text(trn('geoui.chat.replies', replies),
                          style: TextStyle(
                              color: _onBubbleAccent(outgoing),
                              fontSize: 10,
                              fontWeight: FontWeight.w600)),
                    ]),
                  ),
                ),
              ],
              if (threadable) ...[
                const SizedBox(width: 10),
                _likeButton(m),
              ],
              // Overflow menu (⋮): the desktop-friendly way to reach copy /
              // forward / hide / block without a long-press.
              const SizedBox(width: 8),
              InkWell(
                onTap: () => _showMessageMenu(m, text, from, outgoing),
                borderRadius: BorderRadius.circular(4),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
                  child: Icon(Icons.more_vert,
                      size: 15, color: _onBubbleFg(outgoing, 150)),
                ),
              ),
            ],
          ),
        ],
      ),
      ),
    );
    final align = outgoing ? Alignment.centerRight : Alignment.centerLeft;
    // Runs sit apart; bubbles inside one nearly touch.
    final framed = Padding(
      padding: EdgeInsets.only(top: first ? 6 : 1, bottom: 1),
      child: first
          ? Stack(
              clipBehavior: Clip.none,
              children: [
                bubble,
                Positioned(
                  top: 0,
                  left: outgoing ? null : -_tailW,
                  right: outgoing ? -_tailW : null,
                  child: CustomPaint(
                    size: const Size(_tailW, 10),
                    painter: _TailPainter(bubbleColor, outgoing),
                  ),
                ),
              ],
            )
          : bubble,
    );
    // A feed item carrying a `convo` (e.g. Activity) jumps to that conversation
    // on tap. Otherwise, tapping a threaded bubble opens its focused thread.
    final convo = (m['convo'] ?? '').toString();
    final canJump = widget.onItemTap != null && convo.isNotEmpty;
    final void Function()? onTap = canJump
        ? () => widget.onItemTap!(m)
        : (canOpen ? () => _openThread(m) : null);
    // Long-press opens a message menu (copy / forward / hide / block). The inner
    // Reply / "N replies" / meta taps still take precedence in their areas.
    return Align(
      alignment: align,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: () => _showMessageMenu(m, text, from, outgoing),
        onTap: onTap,
        child: framed,
      ),
    );
  }

  static const double _tailW = 8;

  static TextStyle get _bodyStyle =>
      TextStyle(color: ChatPalette.text, fontSize: ChatPalette.bodySize);

  /// A message's words: formatted text (XPRS.md 4.11, which a reader MAY
  /// apply to a t:message) with tappable links. Plain words keep a plain Text.
  Widget _bodyText(String t, {String from = ''}) => xprsMdHasMarkup(t)
      ? XprsMdText(t,
          style: _bodyStyle,
          linkColor: ChatPalette.link,
          mutedColor: ChatPalette.secondary,
          onMention: widget.onMentionFrom != null
              ? (c) => widget.onMentionFrom!(c, from)
              : widget.onMention,
          self: widget.self,
          onGroup: widget.onGroup,
          mentionWho: _mentionWho)
      : Text(t, style: _bodyStyle);

  /// Who a mention names here (XprsMdText.mentionWho): a Meshtastic node,
  /// `@!92550b8c` or a writer's short name `@7811`, shown by its name.
  ({String call, String? name})? _mentionWho(String token) {
    var call = token;
    if (xprsMdIsMeshShortName(token)) {
      call = _meshShort[token.toUpperCase()] ?? '';
      if (call.isEmpty) return null;
    } else if (!(token.length == 10 && token.startsWith('MT'))) {
      return null;
    }
    final n = ChatViewField.nameOf?.call(call);
    return (call: call, name: (n == null || n.isEmpty) ? null : n);
  }

  /// Whether this message can be corrected or withdrawn from here: ours, or
  /// somebody else's where we hold authority. Not a note, not one that is
  /// already gone, not one with no words to change.
  bool _mayChange(Map<String, dynamic> m, bool outgoing) {
    if (m['sys'] == true || m['deleted'] == true) return false;
    if ((m['mid'] ?? '').toString().isEmpty) return false;
    return outgoing || widget.canModerate;
  }

  /// Long-press message menu: copy plus any host-provided local actions.
  void _showMessageMenu(
      Map<String, dynamic> m, String text, String from, bool outgoing) {
    showModalBottomSheet<void>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon((m['private'] == true || m['enc'] == true)
                  ? Icons.lock_outline
                  : (m['plain'] == true ? Icons.lock_open : Icons.public)),
              title: Text(tr('geoui.chat.menu.info')),
              onTap: () {
                Navigator.pop(sheet);
                _showInfo(m);
              },
            ),
            // Ours, waiting for the recipient's key: the one choice that is
            // the person's -- send it now in the open (still signed).
            if (outgoing &&
                (m['status'] ?? '').toString() == 'key' &&
                widget.onSendPlain != null)
              ListTile(
                leading: const Icon(Icons.lock_open),
                title: Text(tr('geoui.chat.menu.send_plain')),
                subtitle: Text(tr('geoui.info.send_plain.detail')),
                onTap: () {
                  Navigator.pop(sheet);
                  widget.onSendPlain!(m);
                },
              ),
            ListTile(
              leading: const Icon(Icons.copy),
              title: Text(tr('common.copy')),
              onTap: () {
                Navigator.pop(sheet);
                _copyText(text);
              },
            ),
            if (widget.onForward != null)
              ListTile(
                leading: const Icon(Icons.forward),
                title: Text(tr('geoui.chat.menu.forward')),
                onTap: () {
                  Navigator.pop(sheet);
                  widget.onForward!(m);
                },
              ),
            if (outgoing &&
                widget.onRepeat != null &&
                (m['mid'] ?? '').toString().isNotEmpty &&
                m['deleted'] != true)
              ListTile(
                leading: const Icon(Icons.repeat),
                title: Text(tr('geoui.chat.menu.repeat')),
                onTap: () {
                  Navigator.pop(sheet);
                  widget.onRepeat!(m);
                },
              ),
            // XPRS.md 7.8: our own words can be corrected or withdrawn at any
            // time; somebody else's only by a moderator or the admin, who are
            // told which on the row (10.4.1).
            if (_mayChange(m, outgoing) &&
                widget.onEdit != null &&
                (outgoing || !widget.moderateRemoveOnly))
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: Text(tr(outgoing ? 'common.edit' : 'geoui.chat.menu.edit_mod')),
                onTap: () {
                  Navigator.pop(sheet);
                  _startEdit(m);
                },
              ),
            if (_mayChange(m, outgoing) && widget.onUnsend != null)
              ListTile(
                leading: const Icon(Icons.delete_outline),
                title: Text(tr(outgoing
                    ? 'geoui.chat.menu.delete'
                    : 'geoui.chat.menu.remove_mod')),
                onTap: () {
                  Navigator.pop(sheet);
                  _confirmUnsend(m, mine: outgoing);
                },
              ),
            if (widget.onHide != null)
              ListTile(
                leading: const Icon(Icons.visibility_off_outlined),
                title: Text(tr('geoui.chat.menu.hide')),
                onTap: () {
                  Navigator.pop(sheet);
                  widget.onHide!(m);
                },
              ),
            // A direct line to the sender — only on someone else's message, and
            // not to somebody on a network that has no closed letter: it would
            // wait for a key nobody has. The answer in the room reaches them.
            if (widget.onDirectMessage != null &&
                !outgoing &&
                from.isNotEmpty &&
                !'${m['auth'] ?? ''}'.startsWith('open:'))
              ListTile(
                leading: const Icon(Icons.alternate_email),
                title: Text(tr('geoui.chat.menu.dm', {'from': ChatViewField.senderLabel(from)})),
                onTap: () {
                  Navigator.pop(sheet);
                  widget.onDirectMessage!(from);
                },
              ),
            // Anyone may mention anyone (7.5.2), so whoever is named may
            // stop a callsign's mentions from notifying.
            if (widget.onMuteMentions != null && !outgoing && from.isNotEmpty)
              () {
                final bare = from.trim().toUpperCase().split('-').first;
                final muted = ChatRefsBus.mutes.value.contains(bare);
                final who = {'from': ChatViewField.senderLabel(from)};
                return ListTile(
                  leading: Icon(muted
                      ? Icons.notifications_active_outlined
                      : Icons.notifications_off_outlined),
                  title: Text(tr(
                      muted
                          ? 'geoui.chat.menu.unmute_mentions'
                          : 'geoui.chat.menu.mute_mentions',
                      who)),
                  onTap: () {
                    Navigator.pop(sheet);
                    widget.onMuteMentions!(bare, !muted);
                  },
                );
              }(),
            // Block only makes sense for someone else's message.
            if (widget.onBlock != null && !outgoing && from.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.block, color: Colors.red),
                title: Text(tr('geoui.chat.menu.block', {'from': ChatViewField.senderLabel(from)}),
                    style: const TextStyle(color: Colors.red)),
                onTap: () {
                  Navigator.pop(sheet);
                  widget.onBlock!(m);
                },
              ),
          ],
        ),
      ),
    );
  }

  /// Message "Info": a page of its own (MessageInfoPage), opened at once from
  /// what the bubble carries and filled in when the wapp answers [onInfo] with
  /// the words as first written, the versions, and how the packet travelled.
  /// Works for any message -- group, geochat or 1:1 -- since all share this
  /// menu; a wapp that sends no details still gets the page.
  void _showInfo(Map<String, dynamic> m) {
    MessageInfoBus.value.value = null;
    widget.onInfo?.call(m);
    MessageInfoPage.open(context, m,
        onSendPlain: widget.onSendPlain,
        onHistory: widget.onHistory,
        asked: widget.onInfo != null);
  }

  /// Copy a message's human-readable text (media tokens stripped) to the
  /// clipboard, with a brief confirmation.
  void _copyText(String raw) {
    final stripped = _textWithoutTokens(raw).trim();
    final out = stripped.isEmpty ? raw.trim() : stripped;
    if (out.isEmpty) return;
    Clipboard.setData(ClipboardData(text: out));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(tr('geoui.chat.copied')),
            duration: const Duration(seconds: 1)),
      );
    }
  }

  /// Quoted snippet of the message this one replies to (threading). Shows the
  /// parent's author + text when it's loaded, else just the short reference id.
  Widget _quotedParent(String parentMid, bool outgoing) {
    final p = _byMid[parentMid];
    final label = p != null ? _snippet(p) : '#$parentMid';
    final accent = _onBubbleAccent(outgoing);
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.fromLTRB(8, 3, 8, 3),
      decoration: BoxDecoration(
        color: Colors.black.withAlpha(50),
        borderRadius: BorderRadius.circular(6),
        border: Border(left: BorderSide(color: accent, width: 4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.subdirectory_arrow_right,
              size: 12, color: accent.withAlpha(200)),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  color: ChatPalette.text.withAlpha(170), fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  /// Accent colour for links/actions drawn *inside* a bubble. The palette
  /// accent is the same blue as the outgoing bubble, so on an outgoing bubble
  /// it would be invisible — fall back to white there.
  static Color _onBubbleAccent(bool outgoing) =>
      outgoing ? Colors.white : ChatPalette.accent;

  /// The small meta/distance line under a bubble. When the message carries a
  /// location and a handler is set, it becomes a tappable link.
  Widget _metaLine(Map<String, dynamic> m, bool outgoing) {
    final tappable =
        widget.onLocate != null && m['lat'] != null && m['lon'] != null;
    final color = tappable
        ? _onBubbleAccent(outgoing)
        : _onBubbleFg(outgoing, 165);
    final row = Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.near_me, size: 11, color: color),
          const SizedBox(width: 3),
          Text(
            m['meta'].toString(),
            style: TextStyle(
              color: color,
              fontSize: 10.5,
              decoration: tappable ? TextDecoration.underline : null,
              decorationColor: color,
            ),
          ),
        ],
      ),
    );
    if (!tappable) return row;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(onTap: () => widget.onLocate!(m), child: row),
    );
  }

  /// A small uppercase origin chip ("BLE", "NET", …). The wapp supplies the
  /// label as opaque text; the colour is derived from the string so distinct
  /// transports get distinct, stable colours without any domain knowledge here.
  Widget _viaChip(String via) {
    final color = _viaColor(via);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: color.withAlpha(40),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withAlpha(130), width: 0.6),
      ),
      child: Text(
        via.toUpperCase(),
        style: TextStyle(
          color: color,
          fontSize: 9,
          height: 1.1,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.4,
        ),
      ),
    );
  }

  Color _viaColor(String s) => viaTagColor(s);

  Widget _replyBanner(ColorScheme cs) {
    final m = _replyingTo!;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
      color: ChatPalette.windowBg,
      child: Row(
        children: [
          const Icon(Icons.reply, size: 14, color: ChatPalette.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              tr('geoui.chat.replying', {'snippet': _snippet(m)}),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Colors.white.withAlpha(180), fontSize: 12),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 16),
            color: Colors.white.withAlpha(150),
            visualDensity: VisualDensity.compact,
            onPressed: () => setState(() => _replyingTo = null),
          ),
        ],
      ),
    );
  }

  Widget _editBanner(ColorScheme cs) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
      color: ChatPalette.windowBg,
      child: Row(
        children: [
          const Icon(Icons.edit_outlined, size: 14, color: ChatPalette.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              tr('geoui.chat.editing', {'snippet': _snippet(_editing!)}),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Colors.white.withAlpha(180), fontSize: 12),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 16),
            tooltip: tr('geoui.chat.cancel_edit'),
            color: Colors.white.withAlpha(150),
            visualDensity: VisualDensity.compact,
            onPressed: _cancelEdit,
          ),
        ],
      ),
    );
  }

  Widget _composeBar(ColorScheme cs) {
    final note = widget.closedNote;
    if (note != null) {
      return SafeArea(
        top: false,
        child: Container(
          width: double.infinity,
          color: ChatPalette.windowBg,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.lock_outline,
                  size: 18, color: ChatPalette.secondary),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  note,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: ChatPalette.secondary),
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (_editing != null) {
      return Column(mainAxisSize: MainAxisSize.min, children: [
        _editBanner(cs),
        _composeRow(cs),
      ]);
    }
    if (_replyingTo != null) {
      return Column(mainAxisSize: MainAxisSize.min, children: [
        _replyBanner(cs),
        _composeRow(cs),
      ]);
    }
    final commands = _refStrip() ?? _commandStrip();
    if (commands != null) {
      return Column(
          mainAxisSize: MainAxisSize.min,
          children: [commands, _composeRow(cs)]);
    }
    return _composeRow(cs);
  }

  /// Stage a file as a thumbnail chip rather than pasting its raw token.
  Future<void> _attach() => _draft.attach(widget.onAttach!);

  /// The one text field, kept alive by a key because the composer re-parents
  /// it when a message grows past a line (below): focus, cursor and any IME
  /// composition survive the move.
  final GlobalKey _inputKey = GlobalKey();

  /// A touch keyboard: its Enter adds a line, and sending is the button's.
  static bool get _enterAddsLine =>
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  Widget _textField({bool tall = false}) => TextField(
        key: _inputKey,
        controller: _input,
        focusNode: _inputFocus,
        // A message is written as a sentence: capital first letter.
        textCapitalization: TextCapitalization.sentences,
        style:
            TextStyle(color: ChatPalette.text, fontSize: ChatPalette.bodySize),
        cursorColor: ChatPalette.accent,
        minLines: 1,
        maxLines: 5,
        // On a phone the keyboard shows Enter and it adds a line; the
        // button beside the field sends. With a real keyboard (a desktop)
        // Enter sends, as it always has there.
        keyboardType:
            _enterAddsLine ? TextInputType.multiline : TextInputType.text,
        textInputAction:
            _enterAddsLine ? TextInputAction.newline : TextInputAction.send,
        onSubmitted: _enterAddsLine ? null : (_) => _send(),
        decoration: InputDecoration(
          hintText: widget.hint,
          hintStyle: TextStyle(
              color: ChatPalette.secondary, fontSize: ChatPalette.bodySize),
          isDense: true,
          border: InputBorder.none,
          // Under a tall message the buttons are right below: no slack.
          contentPadding: EdgeInsets.only(top: 12, bottom: tall ? 2 : 12),
        ),
      );

  List<Widget> _composeTools() => [
        if (widget.onAttach != null)
          IconButton(
            icon: const Icon(Icons.attach_file),
            tooltip: tr('geoui.chat.attach'),
            color: ChatPalette.secondary,
            onPressed: _attach,
          ),
        // The private/plain switch. It sits in the composer rather than in a
        // menu because it applies to the NEXT message and may be flipped
        // between any two of them: in XPRS the wire form is per packet
        // (section 9.2), so there is no mode to enter and nothing to agree
        // with the other end.
        if (widget.onTogglePrivacy != null)
          IconButton(
            icon: Icon(widget.privacyOn ? Icons.lock : Icons.lock_open),
            iconSize: 20,
            tooltip: tr(widget.privacyOn
                ? 'geoui.chat.privacy.on'
                : 'geoui.chat.privacy.off'),
            color: widget.privacyOn
                ? ChatPalette.secondary
                : Colors.orangeAccent.withAlpha(200),
            onPressed: widget.onTogglePrivacy,
          ),
      ];

  /// The button beside the message sends. On a phone it is the ONLY send:
  /// the keyboard's own key is Enter there and adds a line (see
  /// [_enterAddsLine]), so a message can have more than one.
  Widget _sendButton() => SizedBox(
        width: 48,
        height: 48,
        child: Material(
          color: ChatPalette.accent,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: IconButton(
            icon: const Icon(Icons.send, size: 22),
            color: ChatPalette.onAccent,
            tooltip: tr('common.send'),
            onPressed: _send,
          ),
        ),
      );

  /// Would [text] need more than one line with the tools BESIDE the field?
  /// Always measured at that narrow width, never at the width the field has
  /// once the tools drop below: asking the wide layout would let a message
  /// that just wrapped fit again, move the tools back, and wrap again.
  bool _needsMoreThanOneLine(String text, double narrowWidth) {
    if (text.contains('\n')) return true;
    if (text.isEmpty || narrowWidth <= 0) return false;
    final tp = TextPainter(
      text: TextSpan(
          text: text,
          style: TextStyle(fontSize: ChatPalette.bodySize)),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: narrowWidth);
    final lines = tp.computeLineMetrics().length;
    tp.dispose();
    return lines > 1;
  }

  Widget _composeRow(ColorScheme cs) {
    // On a full-screen chat, pad past the Android nav bar so the input isn't
    // hidden behind it; embedded/floating chats keep a flush 6px bottom.
    final extraBottom =
        widget.safeBottom ? MediaQuery.of(context).viewPadding.bottom : 0.0;
    final tools = _composeTools();
    // WhatsApp's composer: a rounded pill floating on the chat, holding the
    // text and its tools, beside a round send button. A message that grows
    // past one line takes the pill's whole width and the tools move down to
    // its right-hand corner, so long text is not squeezed into a column
    // between buttons.
    final row = LayoutBuilder(builder: (context, box) {
      // The pane's real width, not the window's (a wide layout puts the chat
      // beside a rail). Beside the field the pill holds: 16 left padding, the
      // tools (48 each), 4 right padding; outside it the 6 gap and the 48
      // send button; the row has 6 of padding each side.
      final narrowField =
          box.maxWidth - 12 - 6 - 48 - 16 - 4 - 48.0 * tools.length;
      return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _input,
      builder: (context, value, _) {
        final tall = _needsMoreThanOneLine(value.text, narrowField);
        if (tall) {
          return Container(
            color: ChatPalette.chatBg,
            padding: EdgeInsets.fromLTRB(6, 6, 6, 6 + extraBottom),
            child: Container(
              decoration: BoxDecoration(
                color: ChatPalette.raised,
                borderRadius: BorderRadius.circular(24),
              ),
              padding: const EdgeInsets.fromLTRB(16, 0, 6, 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _textField(tall: true),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      ...tools,
                      const SizedBox(width: 4),
                      _sendButton(),
                    ],
                  ),
                ],
              ),
            ),
          );
        }
        return Container(
          color: ChatPalette.chatBg,
          padding: EdgeInsets.fromLTRB(6, 6, 6, 6 + extraBottom),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Container(
                  constraints: const BoxConstraints(minHeight: 48),
                  decoration: BoxDecoration(
                    color: ChatPalette.raised,
                    borderRadius: BorderRadius.circular(24),
                  ),
                  padding: const EdgeInsets.only(left: 16, right: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(child: _textField()),
                      ...tools,
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _sendButton(),
            ],
          ),
        );
      },
    );
    });
    if (_pending.isEmpty && _draft.cardUrl == null) return row;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_draft.cardUrl != null)
          Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
              child: ComposeLinkCard(_draft)),
        if (_pending.isNotEmpty)
          Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
              child: ComposeAttachments(_draft)),
        row,
      ],
    );
  }
}

/// The small triangle on the first bubble of a run, pointing at its sender's
/// side of the chat. Its top edge is flush with the bubble's squared corner.
class _TailPainter extends CustomPainter {
  final Color color;
  final bool outgoing;

  const _TailPainter(this.color, this.outgoing);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final path = outgoing
        ? (Path()
          ..moveTo(0, 0)
          ..lineTo(w, 0)
          ..lineTo(0, h))
        : (Path()
          ..moveTo(w, 0)
          ..lineTo(0, 0)
          ..lineTo(w, h));
    canvas.drawPath(path..close(), Paint()..color = color);
  }

  @override
  bool shouldRepaint(_TailPainter old) =>
      old.color != color || old.outgoing != outgoing;
}

/// Words in which every match of [pattern] is a button: a bot's message,
/// whose slash words send themselves when tapped.
class _CommandText extends StatefulWidget {
  const _CommandText(this.text,
      {required this.pattern,
      required this.style,
      required this.wordColor,
      required this.onWord});

  final String text;
  final RegExp pattern;
  final TextStyle style;
  final Color wordColor;
  final void Function(String word) onWord;

  @override
  State<_CommandText> createState() => _CommandTextState();
}

class _CommandTextState extends State<_CommandText> {
  final List<TapGestureRecognizer> _taps = [];

  void _dropTaps() {
    for (final t in _taps) {
      t.dispose();
    }
    _taps.clear();
  }

  @override
  void dispose() {
    _dropTaps();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _dropTaps();
    final spans = <InlineSpan>[];
    final link = widget.style
        .copyWith(color: widget.wordColor, fontWeight: FontWeight.w600);
    var at = 0;
    for (final m in widget.pattern.allMatches(widget.text)) {
      if (m.start > at) {
        spans.add(TextSpan(text: widget.text.substring(at, m.start)));
      }
      final word = m.group(0)!;
      final tap = TapGestureRecognizer()..onTap = () => widget.onWord(word);
      _taps.add(tap);
      spans.add(TextSpan(text: word, style: link, recognizer: tap));
      at = m.end;
    }
    if (at < widget.text.length) {
      spans.add(TextSpan(text: widget.text.substring(at)));
    }
    return Text.rich(TextSpan(style: widget.style, children: spans));
  }
}
