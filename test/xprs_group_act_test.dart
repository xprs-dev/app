/*
 * Composing a group's packets (XPRS.md 10.1-10.6). A group has no key: its
 * founder signs the founding, and every act is signed by the person making
 * it with their own key.
 */
import 'dart:typed_data';

import 'package:xprs/services/xprs/xprs_group_act.dart';
import 'package:xprs_core/src/services/xprs/xprs_group_chain.dart';
import 'package:xprs/services/xprs/xprs_groups.dart';
import 'package:xprs/services/xprs/xprs_id.dart';
import 'package:xprs/services/xprs/xprs_sig.dart';
import 'package:xprs/util/nostr_crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hex/hex.dart';

void main() {
  final kp = NostrCrypto.generateKeyPair();
  final pub = Uint8List.fromList(HEX.decode(kp.publicKeyHex));
  final d = () {
    var v = BigInt.zero;
    for (final b in HEX.decode(NostrCrypto.decodeNsec(kp.nsec))) {
      v = (v << 8) | BigInt.from(b);
    }
    return v;
  }();
  final now = DateTime.parse('2026-08-08T14:26:40Z').millisecondsSinceEpoch;
  final adm = 'X1${NostrCrypto.deriveCallsign(kp.publicKeyHex)}';
  final founding = XprsGroupAct.found(
      npub: kp.npub, scalar: d, hold: const ['X3ARC'], nick: 'lisboa-net',
      nowMs: now)!;
  final g = founding['f']!;

  test('a group is founded by a person, naming its witnesses (10.1)', () {
    expect(founding.type, 'identity');
    expect(founding['k'], kp.npub, reason: 'the founder, not a group key');
    expect(founding['hold'], 'X3ARC');
    expect(founding['nick'], 'lisboa-net');
    expect(xprsVerify(founding, pub), XprsSigState.verified);
    expect(g, xprsFoundedCall(kp.npub, founding['ts']!),
        reason: 'the X5 derives from the founder key and the moment');
    expect(g.length, 6);
  });

  test('a later identity is signed by the admin; hold is deduplicated', () {
    final p = XprsGroupAct.identities(
        group: g, npub: kp.npub, scalar: d, nick: 'lisboa-net',
        hold: ['x3arc', 'X3NET', 'X3ARC', g, ' ', 'X3C', 'X3D', 'X3E'],
        nowMs: now).single;
    expect(p['f'], g);
    expect(p['hold'], 'X3ARC,X3NET,X3C,X3D',
        reason: 'in order, once each, never itself, four at most');
    expect(xprsVerify(p, pub), XprsSigState.verified);
  });

  test('a handover names the next admin and the newest link (10.6)', () {
    final p = XprsGroupAct.handover(
        group: g, signer: adm, to: 'X1BBBB', link: xprsIdentifier(founding),
        scalar: d, nowMs: now)!;
    expect(p['f'], adm);
    expect(p['d'], g);
    expect(p['grant'], 'X1BBBB');
    expect(p['role'], 'admin');
    expect(p['r'], xprsIdentifier(founding));
  });

  test('a grant carries a list, and role:mod appoints', () {
    final p = XprsGroupAct.grant(
        group: g, callsigns: ['X1RD89', 'X32DVA'], scalar: d, signer: adm, nowMs: now)!;
    expect(p.type, 'moderate');
    expect(p['f'], adm, reason: 'the admin signs as themselves');
    expect(p['d'], g);
    expect(p['grant'], 'X1RD89,X32DVA');
    expect(p.has('role'), isFalse, reason: 'no role word = ordinary member');

    final mod = XprsGroupAct.grant(
        group: g, callsigns: ['X32DVA'], scalar: d, signer: adm, role: 'mod', nowMs: now)!;
    expect(mod['role'], 'mod');
  });

  test('a suspension is a revocation with an end', () {
    final p = XprsGroupAct.revoke(
        group: g,
        callsigns: ['X1PZ4Q'],
        scalar: d,
        signer: adm,
        until: '2026-08-15_00:00:00',
        nowMs: now)!;
    expect(p['revoke'], 'X1PZ4Q');
    expect(p['until'], '2026-08-15_00:00:00');
  });

  test('since: voids a moderator record', () {
    final p = XprsGroupAct.revoke(
        group: g,
        callsigns: ['X32DVA'],
        scalar: d,
        signer: adm,
        since: '2026-08-01_00:00:00',
        nowMs: now)!;
    expect(p['since'], '2026-08-01_00:00:00');
  });

  test('hide names the packet, and cannot unsend it', () {
    final p = XprsGroupAct.hide(
        group: g, messageId: '89a9c8', scalar: d, signer: adm, nowMs: now)!;
    expect(p['r'], '89a9c8');
    expect(p['hide'], 'message');
  });

  test('a duplicate callsign is listed once; an empty list is no packet', () {
    final p = XprsGroupAct.grant(
        group: g, callsigns: ['X1RD89', 'x1rd89', ' '], scalar: d, signer: adm, nowMs: now)!;
    expect(p['grant'], 'X1RD89');
    expect(XprsGroupAct.grant(group: g, callsigns: [], scalar: d, signer: adm),
        isNull);
  });

  test('what it composes is what the roster then reads', () {
    // The two halves have to agree or nothing works end to end -- including
    // the consent half: a grant is an offer until the member signs (26.3.1).
    final member = NostrCrypto.generateKeyPair();
    final memberD = () {
      var v = BigInt.zero;
      for (final b in HEX.decode(NostrCrypto.decodeNsec(member.nsec))) {
        v = (v << 8) | BigInt.from(b);
      }
      return v;
    }();
    final mCall = 'X1${NostrCrypto.deriveCallsign(member.publicKeyHex)}';
    final mPub = Uint8List.fromList(HEX.decode(member.publicKeyHex));

    final m = XprsGroups.instance..clear();
    m.keyResolver = (c) => c == adm ? pub : (c == mCall ? mPub : null);
    m.isOurs = (c) => c == 'X3ARC'; // this station is the witness
    m.offerIdentity(founding);

    final offer =
        XprsGroupAct.grant(group: g, callsigns: [mCall], scalar: d, signer: adm, nowMs: now)!;
    m.offer(offer, nowMs: now);
    expect(m.rosterOf(g, nowMs: now).roles[mCall], XprsRole.invited,
        reason: 'an offer, not yet a membership');
    expect(m.mayPost(g, mCall, nowMs: now), isFalse);

    m.offer(
        XprsGroupAct.accept(
            group: g,
            member: mCall,
            grantId: xprsIdentifier(offer),
            scalar: memberD,
            // A minute later: an acceptance comes after the offer it names.
            // Sharing a ts: would leave the order to the section 26.4
            // identifier tie-break -- deterministic, but not the story here.
            nowMs: now + 60000)!,
        nowMs: now);
    expect(m.rosterOf(g, nowMs: now).roles[mCall], XprsRole.member);
    expect(m.mayPost(g, mCall, nowMs: now), isTrue);

    m.offer(
        XprsGroupAct.leave(
            group: g, member: mCall, scalar: memberD, nowMs: now + 120000)!,
        nowMs: now);
    expect(m.mayPost(g, mCall, nowMs: now), isFalse,
        reason: 'a signed record that they went');
  });
}
