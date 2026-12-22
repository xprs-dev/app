// hal_xprs_groups lists a station's own groups before the ones it only
// heard of: Chat keeps 48, and TANK2 knew 52 (2026-12-14), so the invitation
// to the newest group was cut and never shown.
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/wapp_groups_order.dart';

void main() {
  test('ours first, then followed, then the rest, each in the order heard', () {
    final heard = [
      for (var i = 0; i < 60; i++) 'X5S${i.toString().padLeft(3, '0')}',
      'X5FOLO',
      'X5INVT',
      'X5MINE',
    ];
    final o = wappGroupsOursFirst(heard,
        admin: (c) => c == 'X5MINE',
        ours: (c) => c == 'X5INVT',
        followed: (c) => c == 'X5FOLO');
    expect(o.take(3), ['X5MINE', 'X5INVT', 'X5FOLO']);
    expect(o.take(48), contains('X5INVT'),
        reason: 'the invitation is inside what the wapp keeps');
    expect(o.skip(3).take(2), ['X5S000', 'X5S001']);
    expect(o, hasLength(heard.length));
  });

  test('a folder ranks with its group, so a bridged group keeps every folder', () {
    final heard = [
      for (var i = 0; i < 60; i++) 'X5S${i.toString().padLeft(3, '0')}',
      for (var i = 0; i < 22; i++) 'X5F${i.toString().padLeft(3, '0')}',
      'X5EMBX',
    ];
    final o = wappGroupsOursFirst(heard,
        admin: (_) => false,
        ours: (c) => c == 'X5EMBX',
        followed: (_) => false,
        parentOf: (c) => c.startsWith('X5F') ? 'X5EMBX' : null);
    expect(o.take(23).toSet(), {'X5EMBX', for (var i = 0; i < 22; i++) 'X5F${i.toString().padLeft(3, '0')}'},
        reason: 'the group and all its folders before strangers');
    expect(o, hasLength(heard.length));
  });

  // Embaixada's newest identity said which Telegram group it is and carried
  // no name: its room stayed "Group X5PTZG" (2026-12-22).
  group('the name a group is shown by', () {
    const tg = 't:identity f:X5PTZG ts:2026-12-21_18:02:10 idtype:telegram data:TG1';
    const founding = 't:identity f:X5PTZG ts:2026-12-21_18:02:10 nick:Embaixada';
    test("the chain's name first", () {
      expect(
          wappGroupName('X5PTZG',
              chainNick: 'Embaixada_Coimbra', identityWires: const [tg, founding]),
          'Embaixada Coimbra');
    });
    test('else the newest identity that carries a name', () {
      expect(
          wappGroupName('X5PTZG', chainNick: '', identityWires: const [tg, founding]),
          'Embaixada');
    });
    test('another callsign is not this group', () {
      expect(
          wappGroupName('X5OTHR', chainNick: '', identityWires: const [founding]),
          '');
    });
  });
}
