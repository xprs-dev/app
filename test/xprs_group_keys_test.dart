/*
 * The per-group durable store (XPRS.md 10): a group's record and what its
 * witnesses recorded survive a restart, so a member's roster is rebuilt from the
 * group's own record and not scavenged from the general archive. A restart is
 * simulated by close() + a fresh init() on the same file.
 */
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/services/xprs/xprs_group_keys.dart';

void main() {
  late Directory tmp;
  late String path;


  setUp(() {
    tmp = Directory.systemTemp.createTempSync('xprsgroupkeys');
    path = '${tmp.path}/xprs_groups.zx';
    XprsGroupKeys.instance.init(path);
  });

  tearDown(() {
    XprsGroupKeys.instance.close();
    tmp.deleteSync(recursive: true);
  });

  const g = 'X5A3F2';

  test('a group record survives a restart', () {
    final k = XprsGroupKeys.instance;
    k.putAct(g, 'aaa111', 't:moderate f:$g d:$g ts:2026-08-08_10:00:00 grant:X1RD89', 1000);
    k.putAct(g, 'bbb222', 't:moderate f:X1RD89 d:$g ts:2026-08-08_11:00:00 r:aaa111 accept:member', 2000);

    // Restart.
    k.close();
    k.init(path);

    expect(k.actsFor(g), [
      't:moderate f:$g d:$g ts:2026-08-08_10:00:00 grant:X1RD89',
      't:moderate f:X1RD89 d:$g ts:2026-08-08_11:00:00 r:aaa111 accept:member',
    ], reason: 'oldest first, both acts');
    expect(k.followedGroups(), contains(g));
  });

  test('what a witness recorded survives a restart; forget clears it', () {
    final k = XprsGroupKeys.instance;
    k.putAct(g, 'aaa111', 't:moderate one', 1000);
    k.putWitnessed(g, 'aaa111');
    k.putWitnessed(g, 'aaa111');
    k.close();
    k.init(path);
    expect(k.witnessedFor(g), ['aaa111']);
    k.forget(g);
    expect(k.witnessedFor(g), isEmpty);
  });

  test('a repeated act is stored once; forget clears the group', () {
    final k = XprsGroupKeys.instance;
    k.putAct(g, 'aaa111', 't:moderate one', 1000);
    k.putAct(g, 'aaa111', 't:moderate one', 1000); // same id
    expect(k.actsFor(g), hasLength(1));
    k.forget(g);
    expect(k.actsFor(g), isEmpty);
    expect(k.followedGroups(), isNot(contains(g)));
  });

  test('no group key is minted; a collection still gets its own (10.11)', () {
    final k = XprsGroupKeys.instance;
    expect(k.create(nick: 'g', prefix: 'X5'), isNull);
    final c = k.create(nick: 'shelf', prefix: 'X6')!;
    expect(c.callsign.startsWith('X6'), isTrue);
    expect(k.holdsKey(c.callsign), isTrue);
    expect(k.scalarFor(c.callsign), isNotNull);
  });
}
