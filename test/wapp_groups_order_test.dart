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
}
