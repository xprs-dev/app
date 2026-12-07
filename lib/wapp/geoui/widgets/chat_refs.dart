// What a wapp tells a chat view about mentions and group names (XPRS.md
// 7.5.2, 7.5.3), apart from the messages themselves:
//
//   ui.chat.suggest  {q, items:[{value, label}]}  the completions for the
//                    `@` or `#` word being typed (q, uppercase), answering
//                    the view's `<field>_suggest`;
//   ui.chat.mutes    {calls:[...]}                the callsigns whose
//                    mentions do not notify, so the message menu says
//                    Mute or Unmute.
//
// Held here, not in each view: the page receives them once and whichever
// chat view is on screen reads them (as MessageInfoBus does for Info).
import 'package:flutter/foundation.dart';

class ChatRefsBus {
  ChatRefsBus._();

  /// The last completions, for the word [q] they answer.
  static final ValueNotifier<({String q, List<({String value, String label})> items})>
      suggest = ValueNotifier((q: '', items: const []));

  /// Callsigns (bare, uppercase) whose mentions are muted.
  static final ValueNotifier<Set<String>> mutes = ValueNotifier(const {});

  static void publishSuggest(Map<String, dynamic> data) {
    final items = <({String value, String label})>[];
    final raw = data['items'];
    if (raw is List) {
      for (final it in raw) {
        if (it is! Map) continue;
        final v = '${it['value'] ?? ''}'.trim();
        if (v.isEmpty) continue;
        items.add((value: v, label: '${it['label'] ?? ''}'.trim()));
      }
    }
    suggest.value = (q: '${data['q'] ?? ''}'.toUpperCase(), items: items);
  }

  static void publishMutes(Map<String, dynamic> data) {
    final raw = data['calls'];
    mutes.value = {
      if (raw is List)
        for (final c in raw) '$c'.trim().toUpperCase().split('-').first,
    }..remove('');
  }
}
