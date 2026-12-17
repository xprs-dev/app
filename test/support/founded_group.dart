/*
 * A closed group founded as XPRS.md 10.1 says, for tests: a person signs the
 * founding with their own key and names a chosen archiver, and every act is
 * signed by whoever makes it. A group has no key.
 *
 * [TestGroup.found] tells XprsGroups that this station IS the chosen
 * archiver, so every act it is offered counts as witnessed (10.6.1); a test
 * about witnesses sets `isOurs` itself. With `ours`, this station is also
 * the admin's own device.
 */
import 'dart:typed_data';

import 'package:hex/hex.dart';
import 'package:xprs/services/xprs/xprs_group_act.dart';
import 'package:xprs/services/xprs/xprs_groups.dart';
import 'package:xprs/services/xprs/xprs_packet.dart';
import 'package:xprs/services/xprs/xprs_sig.dart';
import 'package:xprs/util/nostr_crypto.dart';

/// One person in a test: a callsign, their key and its public half.
class TestPerson {
  TestPerson(this.call)
      : _kp = NostrCrypto.generateKeyPair() {
    var v = BigInt.zero;
    for (final b in HEX.decode(_kp.privateKeyHex)) {
      v = (v << 8) | BigInt.from(b);
    }
    d = v;
  }

  final String call;
  final NostrKeyPair _kp;
  late final BigInt d;
  String get pubHex => _kp.publicKeyHex;
  String get npub => _kp.npub;
  Uint8List get pub => Uint8List.fromList(HEX.decode(_kp.publicKeyHex));

  /// [wire] (without `sig:`) signed by this person.
  XprsPacket sign(String wire) => xprsSign(XprsPacket.parse(wire)!, d);
}

/// The chosen archiver every test group names.
const kTestWitness = 'X3WTNS';

class TestGroup {
  TestGroup._(this.admin, this.founding) : call = founding['f']!;

  final TestPerson admin;
  final XprsPacket founding;
  final String call;

  /// Found a group with [admin] as its founder; offered to XprsGroups, which
  /// is told this station is the group's witness and taught [admin]'s key
  /// through [keys] when given.
  static TestGroup found(TestPerson admin,
      {String nick = '',
      List<String> hold = const [kTestWitness],
      int? nowMs,
      bool ours = false,
      Map<String, Uint8List>? keys}) {
    final p = XprsGroupAct.found(
        npub: admin.npub,
        scalar: admin.d,
        hold: hold,
        nick: nick,
        nowMs: nowMs ??
            DateTime.now().millisecondsSinceEpoch - 30 * 24 * 3600 * 1000)!;
    keys?[admin.call] = admin.pub;
    final m = XprsGroups.instance;
    m.isOurs = (c) => hold.contains(c);
    // [ours]: this station is the admin's own, so it administers the group.
    m.isOurKey = ours ? (h) => h == admin.pubHex : null;
    m.callForKey = ours ? (h) => h == admin.pubHex ? admin.call : null : null;
    m.offerIdentity(p);
    return TestGroup._(admin, p);
  }

  /// `t:moderate f:<admin> d:<group> ts:[when] [rest]`, signed by the admin.
  XprsPacket act(String rest, String when) =>
      admin.sign('t:moderate f:${admin.call} d:$call ts:$when $rest');
}
