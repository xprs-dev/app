// A conversation the wapp says cannot be sealed (a chat on another network,
// through a bridge) offers no lock; every other keeps it.
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/conversation_store.dart';

void main() {
  test('sealable is the wapp\'s to state, and stays until it says again', () {
    final store = ConversationStore()
      ..upsert({'id': 'X1PEER', 'title': 'Ann', 'private': true})
      ..upsert({'id': 'TG19315837G', 'title': 'Hams', 'sealable': false});
    expect(store.items['X1PEER']!.sealable, isTrue);
    expect(store.items['TG19315837G']!.sealable, isFalse);
    // A row restated without the key keeps what was said.
    store.upsert({'id': 'TG19315837G', 'title': 'Hams of Lisbon'});
    expect(store.items['TG19315837G']!.sealable, isFalse);
  });

  test('a group with folders says its own line apart', () {
    final store = ConversationStore()
      ..upsert({'id': 'TG1H', 'subtitle': 'Ana: in a topic', 'ownLine': '',
          'ownTs': 0});
    expect(store.items['TG1H']!.ownLine, '');
    expect(store.items['TG1H']!.subtitle, 'Ana: in a topic');
    expect(ConversationStore()..upsert({'id': 'X1PEER'}),
        predicate<ConversationStore>((s) => s.items['X1PEER']!.ownLine == null));
  });
}
