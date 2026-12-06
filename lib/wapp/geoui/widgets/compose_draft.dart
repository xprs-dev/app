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

  /// Ask [pick] for a file and stage it. Something that is not a file token
  /// goes into the words instead.
  Future<void> attach(Future<String?> Function() pick) async {
    if (!canAttach) return;
    final token = await pick();
    if (token == null || token.isEmpty || _disposed) return;
    final refs = MediaRef.findAll(token);
    if (refs.isNotEmpty) {
      pending.add((token: token, ref: refs.first));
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
  /// is chosen: card words and picture, then the picture alone, then none.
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
    ]) {
      if (fits == null || fits(t)) return t;
    }
    return plain;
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
