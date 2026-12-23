// What a message being written carries besides its words, for every composer
// (the chat's, the Status feed's and its thread page's): the pictures and
// files attached, and the card of the first link in it (LinkCards). One copy,
// so whatever the chat composer learns the feed's has too.
//
// The draft owns the text controller and the staged attachments; the screen
// owns its layout and draws [ComposeAttachments] and [ComposeLinkCard] where
// it wants them. [finish] turns the words into what is sent.
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../services/i18n/core_i18n.dart';
import '../../../services/xprs/xprs_body.dart' show xprsSealedKeepsWords;
import '../../link_cards.dart';
import 'media_view.dart' show sharedMediaArchive;
import '../../../util/media_ref.dart';

class ComposeDraft extends ChangeNotifier {
  ComposeDraft({this.maxFiles});

  /// The words.
  final TextEditingController input = TextEditingController();

  /// At most this many attachments (a feed that keeps a post to one packet
  /// carries one file); null: no limit.
  final int? maxFiles;

  /// Staged attachments, drawn as chips and appended to the words on send.
  final List<({String token, MediaRef ref})> pending = [];

  /// The card of the first link in the words: null while it is being made
  /// ([cardUrl] set) or when there is none.
  LinkCard? card;
  String? cardUrl;
  final Set<String> _dropped = {};
  Timer? _cardWait;
  bool _disposed = false;

  /// False while the words are a correction: a correction carries words only
  /// (XPRS.md 7.8.1), so no card is looked for.
  bool cardsOn = true;

  bool get isEmpty => input.text.trim().isEmpty && pending.isEmpty;
  bool get canAttach => maxFiles == null || pending.length < maxFiles!;

  void _tell() {
    if (!_disposed) notifyListeners();
  }

  /// Call when the words change: the link is looked for once typing pauses.
  void typed() {
    _cardWait?.cancel();
    _cardWait = Timer(const Duration(milliseconds: 700), () {
      if (_disposed) return;
      final url = cardsOn ? LinkCards.firstUrl(input.text) : null;
      if (url == cardUrl) return;
      if (url == null || _dropped.contains(url)) {
        if (cardUrl != null) {
          _clearCard();
          _tell();
        }
        return;
      }
      cardUrl = url;
      card = null;
      _tell();
      LinkCards.instance.cardFor(url).then((c) {
        if (_disposed || cardUrl != url) return;
        if (c == null) {
          _clearCard();
        } else {
          card = c;
        }
        _tell();
      });
    });
  }

  void _clearCard() {
    card = null;
    cardUrl = null;
  }

  /// The card is not wanted: the link goes without it.
  void dropCard() {
    final url = cardUrl;
    if (url != null) _dropped.add(url);
    _clearCard();
    _tell();
  }

  /// Ask [pick] for files and stage them: every file token it answers (one
  /// picker visit may bring several), up to [maxFiles]. Something that is not
  /// a file token goes into the words instead.
  Future<void> attach(Future<String?> Function() pick) async {
    if (!canAttach) return;
    final token = await pick();
    if (token == null || token.isEmpty || _disposed) return;
    final refs = MediaRef.findAll(token);
    if (refs.isNotEmpty) {
      for (final ref in refs) {
        if (!canAttach) break;
        if (pending.any((p) => p.ref.sha256 == ref.sha256)) continue;
        pending.add((token: ref.token, ref: ref));
      }
    } else {
      final cur = input.text;
      input.text = cur.isEmpty ? token : '$cur $token';
      input.selection = TextSelection.collapsed(offset: input.text.length);
    }
    _tell();
  }

  void removeAttachment(int i) {
    if (i < 0 || i >= pending.length) return;
    pending.removeAt(i);
    _tell();
  }

  /// What is sent for [words]: the link's card (its words after the message,
  /// its picture as the message's file unless a file is attached already —
  /// a message carries one file, XPRS.md 7.7.7, and the person's own comes
  /// first), then the attachments. With [fits], the largest form that fits
  /// is chosen: card words and picture, then the picture alone, then the
  /// card words alone, then none.
  String finish(String words, {bool Function(String text)? fits}) {
    final tokens = pending.map((p) => p.token).join(' ');
    String withTokens(String t) =>
        tokens.isEmpty ? t : (t.isEmpty ? tokens : '$t $tokens');
    final plain = withTokens(words);
    final c = card;
    if (c == null || !words.contains(c.url)) return plain;
    final pic = pending.isEmpty && c.token != null ? c.token! : null;
    final worded = LinkCards.withCard(words, c);
    for (final t in [
      withTokens(pic == null ? worded : '$worded $pic'),
      if (pic != null) withTokens('$words $pic'),
      // The picture is what does not fit (a sealed message leaves little
      // room beside a file): the card's words go without it.
      if (pic != null) worded,
    ]) {
      if (fits == null || fits(t)) return t;
    }
    return plain;
  }

  /// What is sent for [words] where a message carries one file (XPRS.md
  /// 7.7.7: one `file:` beside the words, with its own `size:`, `name:` and,
  /// for a large picture, its own preview and description): the first
  /// message is [finish] with the first attachment, and each further
  /// attachment is a message of its own with no words. With one attachment
  /// or none this is [finish].
  List<String> finishEach(String words, {bool Function(String text)? fits}) {
    if (pending.length < 2) {
      final one = finish(words, fits: fits);
      return one.isEmpty ? const [] : [one];
    }
    final rest = pending.sublist(1);
    pending.removeRange(1, pending.length);
    final first = finish(words, fits: fits);
    pending.addAll(rest);
    return [first, for (final p in rest) p.token];
  }

  /// Everything sent: the words go, the draft starts over.
  void clear() {
    input.clear();
    pending.clear();
    _cardWait?.cancel();
    _clearCard();
    _dropped.clear();
    _tell();
  }

  @override
  void dispose() {
    _disposed = true;
    _cardWait?.cancel();
    input.dispose();
    super.dispose();
  }
}

/// A `fits` for [ComposeDraft.finish] in a sealed one-to-one chat ([from]
/// to [to]): whether [text] keeps every word whole once sealed beside the
/// file it names. Every part of a sealed message repeats its `file:`, which
/// leaves so little room that a web address is cut and arrives broken
/// (the core's xprsSealedKeepsWords); a link's card then goes without its
/// picture. A picture the person attached is not the draft's to drop.
bool sealedFits(String text, {required String from, required String to}) {
  final refs = MediaRef.findAll(text);
  if (refs.isEmpty) return xprsSealedKeepsWords(text, from: from, to: to);
  final ref = refs.first;
  final words =
      text.replaceFirst(ref.token, '').replaceAll(RegExp(' {2,}'), ' ').trim();
  return xprsSealedKeepsWords(words,
      from: from, to: to, file: ref.token.substring('file:'.length));
}

/// The staged attachments as thumbnail chips, each with a remove button.
/// Images are drawn from the local archive at the size of the chip; other
/// files show a typed icon.
class ComposeAttachments extends StatelessWidget {
  const ComposeAttachments(this.draft, {super.key, this.size = 56});
  final ComposeDraft draft;
  final double size;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: draft,
        builder: (context, _) => draft.pending.isEmpty
            ? const SizedBox.shrink()
            : Wrap(spacing: 8, runSpacing: 8, children: [
                for (var i = 0; i < draft.pending.length; i++)
                  _chip(draft.pending[i].ref, i),
              ]),
      );

  Widget _chip(MediaRef ref, int index) {
    Widget inner;
    if (ref.kind == MediaKind.image) {
      final bytes = sharedMediaArchive()?.get(ref.sha256);
      inner = bytes != null
          // Decoded at the size it is drawn at, not the size the camera took.
          ? Image.memory(bytes,
              fit: BoxFit.cover, gaplessPlayback: true, cacheWidth: (size * 3).round())
          : Container(
              color: Colors.black26,
              child: const Icon(Icons.image, color: Colors.white70, size: 22));
    } else {
      final icon = ref.kind == MediaKind.video
          ? Icons.movie
          : (ref.kind == MediaKind.audio ? Icons.audiotrack : Icons.insert_drive_file);
      inner = Container(
        color: Colors.black54,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: Colors.white, size: 22),
            const SizedBox(height: 2),
            Text(ref.ext.toUpperCase(),
                style: const TextStyle(color: Colors.white70, fontSize: 8)),
          ],
        ),
      );
    }
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ClipRRect(borderRadius: BorderRadius.circular(8), child: inner),
          Positioned(
            top: -6,
            right: -6,
            child: IconButton(
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
              iconSize: 18,
              icon: const Icon(Icons.cancel, color: Colors.white),
              tooltip: tr('common.remove'),
              onPressed: () => draft.removeAttachment(index),
            ),
          ),
        ],
      ),
    );
  }
}

/// The link card that will go out with the message, drawn from what the
/// add-on put in the media store. While it is being made a thin line says
/// so; ✕ sends the link without it. Nothing when there is no link.
class ComposeLinkCard extends StatelessWidget {
  const ComposeLinkCard(this.draft, {super.key});
  final ComposeDraft draft;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: draft,
        builder: (context, _) {
          if (draft.cardUrl == null) return const SizedBox.shrink();
          final cs = Theme.of(context).colorScheme;
          final card = draft.card;
          final ref = card?.token == null ? null : MediaRef.parse(card!.token!);
          final bytes = ref == null ? null : sharedMediaArchive()?.get(ref.sha256);
          return Container(
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(10),
              border: Border(left: BorderSide(color: cs.primary, width: 3)),
            ),
            padding: const EdgeInsets.fromLTRB(8, 6, 0, 6),
            child: Row(
              children: [
                if (bytes != null)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: Image.memory(bytes,
                          width: 48,
                          height: 48,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                          cacheWidth: 144),
                    ),
                  ),
                Expanded(
                  child: card == null
                      ? Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: LinearProgressIndicator(minHeight: 2, color: cs.primary),
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(card.title.isNotEmpty ? card.title : card.site,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontWeight: FontWeight.w600, fontSize: 13)),
                            if (card.summary.isNotEmpty)
                              Text(card.summary,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                          ],
                        ),
                ),
                IconButton(
                  iconSize: 18,
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close),
                  tooltip: tr('common.remove'),
                  onPressed: draft.dropCard,
                ),
              ],
            ),
          );
        },
      );
}

/// Bytes left for [text] (as it would be sent, [ComposeDraft.finish]) as a
/// reply to [replyTo] or not; below zero it cannot be sent. A feed that keeps
/// a post to one packet measures it with the core (XprsPublisher.statusRoom).
typedef ComposeRoom = int Function(String text, {String? replyTo});
