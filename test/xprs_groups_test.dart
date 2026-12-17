/*
 * Section 26.4 replay. These rules exist "so that two implementations reach
 * the same answer from the same packets", so they are worth testing as rules
 * rather than as whatever the code happens to do.
 */
import 'dart:io';
import 'dart:typed_data';

import 'package:xprs/services/xprs/xprs_groups.dart';
import 'package:xprs/services/xprs/xprs_id.dart';
import 'package:xprs/services/xprs/xprs_packet.dart';
import 'package:xprs/services/xprs/xprs_sig.dart';
import 'package:xprs/util/nostr_crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/services/xprs/xprs_group_keys.dart';
import 'package:xprs_core/src/services/xprs/xprs_group_act.dart';
import 'package:hex/hex.dart';
import 'package:xprs_core/src/services/xprs/xprs_vocab.dart' show xprsNowTs;

/// The founder and first admin (XPRS.md 10.1), and the group's chosen
/// archiver, which this station is in these tests: every act it holds is
/// one its witness recorded (10.6.1).
const adm = 'X1ADMN';
const witness = 'X3WTNS';
final XprsPacket _founding = XprsGroupAct.found(
    npub: NostrCrypto.encodeNpub(HEX.encode(_keyFor(adm).pub)),
    scalar: _keyFor(adm).d,
    hold: const [witness],
    nick: 'Lisboa',
    nowMs: DateTime.parse('2026-08-01T00:00:00Z').millisecondsSinceEpoch)!;
final String g = _founding['f']!;
int _ts(String s) => DateTime.parse('${s}Z').millisecondsSinceEpoch;

BigInt _scalar(String privHex) {
  var d = BigInt.zero;
  for (final b in HEX.decode(privHex)) {
    d = (d << 8) | BigInt.from(b);
  }
  return d;
}

/// Every signer gets a real keypair, so the tests exercise verification too --
/// section 26 rests entirely on signatures and a roster that moved on an
/// unverified act would be worthless.
final _keys = <String, ({BigInt d, Uint8List pub})>{};
({BigInt d, Uint8List pub}) _keyFor(String callsign) =>
    _keys.putIfAbsent(callsign, () {
      final kp = NostrCrypto.generateKeyPair();
      return (
        d: _scalar(kp.privateKeyHex),
        pub: Uint8List.fromList(HEX.decode(kp.publicKeyHex))
      );
    });

/// A `t:moderate` as section 26.3 writes them, signed by its `f:`.
XprsPacket _act(String signer, String when, String rest) => xprsSign(
      XprsPacket.parse('t:moderate f:$signer d:$g ts:$when $rest')!,
      _keyFor(signer).d,
    );

/// A member consenting, signed by them (26.3.1). [grantId] is the section 5
/// identifier of the grant being accepted.
XprsPacket _accept(String member, String when, String grantId,
        {String role = 'member'}) =>
    xprsSign(
      XprsPacket.parse(
          't:moderate f:$member d:$g ts:$when r:$grantId accept:$role')!,
      _keyFor(member).d,
    );

XprsPacket _leave(String member, String when) => xprsSign(
      XprsPacket.parse('t:moderate f:$member d:$g ts:$when leave:group')!,
      _keyFor(member).d,
    );

void main() {
  late XprsGroups m;
  final now = _ts('2026-08-20T00:00:00');

  setUp(() {
    m = XprsGroups.instance;
    m.clear();
    m.keyResolver = (call) => _keys[call]?.pub;
    m.isOurs = (c) => c == witness;
    m.isOurKey = null;
    m.callForKey = null;
    m.offerIdentity(_founding);
  });

  group('membership', () {
    test('a grant alone is an OFFER — nobody is a member without saying so', () {
      m.offer(_act(adm, '2026-08-08_10:00:00', 'grant:X1RD89,X32DVA'),
          nowMs: now);
      final r = m.rosterOf(g, nowMs: now);
      expect(r.roles['X1RD89'], XprsRole.invited);
      expect(r.roles['X32DVA'], XprsRole.invited);
      expect(m.mayPost(g, 'X1RD89', nowMs: now), isFalse,
          reason: 'a pending grant confers no right to post (26.3.1)');
    });

    test('acceptance makes the member', () {
      final grant = _act(adm, '2026-08-08_10:00:00', 'grant:X1RD89');
      m.offer(grant, nowMs: now);
      m.offer(_accept('X1RD89', '2026-08-08_11:00:00', xprsIdentifier(grant)),
          nowMs: now);
      expect(m.rosterOf(g, nowMs: now).roles['X1RD89'], XprsRole.member);
      expect(m.mayPost(g, 'X1RD89', nowMs: now), isTrue);
    });

    test('a grant and its acceptance at the SAME ts still make the member', () {
      // A self-grant on group creation signs the grant and the acceptance in
      // the same second. 26.4: membership begins at the acceptance's ts if the
      // grant was in force then — and a same-ts grant is in force. The replay
      // must not drop the acceptance because the id tie-break happened to sort
      // it before its own grant.
      const when = '2026-08-08_10:00:00';
      final grant = _act(adm, when, 'grant:X1RD89');
      m.offer(_accept('X1RD89', when, xprsIdentifier(grant)), nowMs: now);
      m.offer(grant, nowMs: now); // arrival order deliberately reversed too
      expect(m.rosterOf(g, nowMs: now).roles['X1RD89'], XprsRole.member);
    });

    test('an acceptance naming the wrong grant does nothing', () {
      m.offer(_act(adm, '2026-08-08_10:00:00', 'grant:X1RD89'), nowMs: now);
      m.offer(_accept('X1RD89', '2026-08-08_11:00:00', 'ffffff'), nowMs: now);
      expect(m.mayPost(g, 'X1RD89', nowMs: now), isFalse,
          reason: 'the acceptance is evidence of a SPECIFIC offer');
    });

    test('a stranger cannot accept their way in', () {
      final grant = _act(adm, '2026-08-08_10:00:00', 'grant:X1RD89');
      m.offer(grant, nowMs: now);
      // X1PZ4Q was never offered anything, and names somebody else's grant.
      m.offer(_accept('X1PZ4Q', '2026-08-08_11:00:00', xprsIdentifier(grant)),
          nowMs: now);
      expect(m.mayPost(g, 'X1PZ4Q', nowMs: now), isFalse);
    });

    test('leaving ends it, and consent does not carry across a departure', () {
      final g1 = _act(adm, '2026-08-08_10:00:00', 'grant:X1RD89');
      m.offer(g1, nowMs: now);
      m.offer(_accept('X1RD89', '2026-08-08_11:00:00', xprsIdentifier(g1)),
          nowMs: now);
      m.offer(_leave('X1RD89', '2026-08-09_10:00:00'), nowMs: now);
      expect(m.mayPost(g, 'X1RD89', nowMs: now), isFalse);

      // Re-offered, but silent this time: an old offer must not re-add them.
      m.offer(_act(adm, '2026-08-10_10:00:00', 'grant:X1RD89'), nowMs: now);
      expect(m.mayPost(g, 'X1RD89', nowMs: now), isFalse,
          reason: 'a later grant needs a NEW acceptance (26.4)');
    });

    test('the founder is the admin; the group signs nothing (10.1)', () {
      m.offer(_act(adm, '2026-08-08_10:00:00', 'grant:X1RD89'), nowMs: now);
      final r = m.rosterOf(g, nowMs: now);
      expect(r.roles[adm], XprsRole.admin);
      expect(r.admin, adm);
      expect(r.roles[g], isNull);
    });

    test('revoke removes', () {
      m.offer(_act(adm, '2026-08-08_10:00:00', 'grant:X1PZ4Q'), nowMs: now);
      m.offer(_act(adm, '2026-08-09_10:00:00', 'revoke:X1PZ4Q'), nowMs: now);
      expect(m.mayPost(g, 'X1PZ4Q', nowMs: now), isFalse);
    });
  });

  group('two tiers — only the admin may appoint', () {
    test('a moderator may revoke — once they have accepted the role', () {
      final appoint = _act(adm, '2026-08-08_10:00:00', 'grant:X32DVA role:mod');
      m.offer(appoint, nowMs: now);
      m.offer(
          _accept('X32DVA', '2026-08-08_10:30:00', xprsIdentifier(appoint),
              role: 'mod'),
          nowMs: now);
      final gr = _act(adm, '2026-08-08_11:00:00', 'grant:X1PZ4Q');
      m.offer(gr, nowMs: now);
      m.offer(_accept('X1PZ4Q', '2026-08-08_11:30:00', xprsIdentifier(gr)),
          nowMs: now);
      expect(m.mayPost(g, 'X1PZ4Q', nowMs: now), isTrue);

      m.offer(_act('X32DVA', '2026-08-09_10:00:00', 'revoke:X1PZ4Q'),
          nowMs: now);
      expect(m.mayPost(g, 'X1PZ4Q', nowMs: now), isFalse);
    });

    test('an appointed moderator who never accepted cannot act', () {
      m.offer(_act(adm, '2026-08-08_10:00:00', 'grant:X32DVA role:mod'),
          nowMs: now);
      final gr = _act(adm, '2026-08-08_11:00:00', 'grant:X1PZ4Q');
      m.offer(gr, nowMs: now);
      m.offer(_accept('X1PZ4Q', '2026-08-08_11:30:00', xprsIdentifier(gr)),
          nowMs: now);
      m.offer(_act('X32DVA', '2026-08-09_10:00:00', 'revoke:X1PZ4Q'),
          nowMs: now);
      expect(m.mayPost(g, 'X1PZ4Q', nowMs: now), isTrue,
          reason: 'an unaccepted appointment carries no authority');
    });

    test('a moderator may NOT appoint', () {
      m.offer(_act(adm, '2026-08-08_10:00:00', 'grant:X32DVA role:mod'),
          nowMs: now);
      m.offer(_act('X32DVA', '2026-08-09_10:00:00', 'grant:X1PZ4Q'),
          nowMs: now);
      expect(m.mayPost(g, 'X1PZ4Q', nowMs: now), isFalse,
          reason: 'two tiers is the whole hierarchy (26.3)');
    });

    // 10.3 as amended: a moderator lets people in (somebody who asked to
    // join), but appointing stays the admin's.
    void appointMod(String who, String at, String acceptAt) {
      final ap = _act(adm, at, 'grant:$who role:mod');
      m.offer(ap, nowMs: now);
      m.offer(_accept(who, acceptAt, xprsIdentifier(ap), role: 'mod'),
          nowMs: now);
    }

    test('a moderator may grant membership, which the person accepts', () {
      appointMod('X32DVA', '2026-08-08_10:00:00', '2026-08-08_10:30:00');
      final gr = _act('X32DVA', '2026-08-09_10:00:00', 'grant:X1PZ4Q');
      m.offer(gr, nowMs: now);
      expect(m.mayPost(g, 'X1PZ4Q', nowMs: now), isFalse,
          reason: 'an offer, not membership (26.3.1)');
      m.offer(_accept('X1PZ4Q', '2026-08-09_10:30:00', xprsIdentifier(gr)),
          nowMs: now);
      expect(m.mayPost(g, 'X1PZ4Q', nowMs: now), isTrue);
    });

    // TANK2, 2026-12-14: an acceptance made the moment the grant arrived,
    // on a clock a second ahead, was dated before the grant and answered
    // nothing. The roster says when the offer was made, so the acceptance is
    // never dated earlier; one that is still answers nothing (26.4).
    test('the offer says when it was made; an earlier acceptance answers nothing',
        () {
      final gr = _act(adm, '2026-08-09_10:00:05', 'grant:X1PZ4Q');
      m.offer(gr, nowMs: now);
      final r = m.rosterOf(g, nowMs: now);
      expect(r.offerTs['X1PZ4Q'],
          DateTime.utc(2026, 8, 9, 10, 0, 5).millisecondsSinceEpoch);
      m.offer(_accept('X1PZ4Q', '2026-08-09_10:00:04', xprsIdentifier(gr)),
          nowMs: now);
      expect(m.mayPost(g, 'X1PZ4Q', nowMs: now), isFalse);
      m.offer(_accept('X1PZ4Q', '2026-08-09_10:00:05', xprsIdentifier(gr)),
          nowMs: now);
      expect(m.mayPost(g, 'X1PZ4Q', nowMs: now), isTrue,
          reason: 'the same second as the grant stands (it walks after it)');
    });

    test('a moderator may not appoint another moderator', () {
      appointMod('X32DVA', '2026-08-08_10:00:00', '2026-08-08_10:30:00');
      final gr = _act('X32DVA', '2026-08-09_10:00:00', 'grant:X1PZ4Q role:mod');
      m.offer(gr, nowMs: now);
      m.offer(
          _accept('X1PZ4Q', '2026-08-09_10:30:00', xprsIdentifier(gr),
              role: 'mod'),
          nowMs: now);
      expect(m.rosterOf(g, nowMs: now).roles['X1PZ4Q'],
          isNot(XprsRole.mod));
      expect(m.mayPost(g, 'X1PZ4Q', nowMs: now), isFalse);
    });

    test("a moderator's grant cannot demote another moderator", () {
      appointMod('X32DVA', '2026-08-08_10:00:00', '2026-08-08_10:30:00');
      appointMod('X1OTHR', '2026-08-08_11:00:00', '2026-08-08_11:30:00');
      m.offer(_act('X32DVA', '2026-08-09_10:00:00', 'grant:X1OTHR'),
          nowMs: now);
      expect(m.rosterOf(g, nowMs: now).roles['X1OTHR'], XprsRole.mod);
    });

    // 10.3: the admin's grant to somebody already in changes their role,
    // never their place.
    test('a member asked to moderate keeps posting until they accept', () {
      final gr = _act(adm, '2026-08-08_10:00:00', 'grant:X1PZ4Q');
      m.offer(gr, nowMs: now);
      m.offer(_accept('X1PZ4Q', '2026-08-08_10:30:00', xprsIdentifier(gr)),
          nowMs: now);
      final ap = _act(adm, '2026-08-09_10:00:00', 'grant:X1PZ4Q role:mod');
      m.offer(ap, nowMs: now);
      var r = m.rosterOf(g, nowMs: now);
      expect(r.roles['X1PZ4Q'], XprsRole.member);
      expect(r.offerRoles['X1PZ4Q'], XprsRole.mod);
      expect(m.mayPost(g, 'X1PZ4Q', nowMs: now), isTrue);
      m.offer(
          _accept('X1PZ4Q', '2026-08-09_10:30:00', xprsIdentifier(ap),
              role: 'mod'),
          nowMs: now);
      r = m.rosterOf(g, nowMs: now);
      expect(r.roles['X1PZ4Q'], XprsRole.mod);
      expect(r.offers.containsKey('X1PZ4Q'), isFalse);
    });

    test("the admin's plain grant takes the moderator role back at once", () {
      appointMod('X32DVA', '2026-08-08_10:00:00', '2026-08-08_10:30:00');
      m.offer(_act(adm, '2026-08-09_10:00:00', 'grant:X32DVA'),
          nowMs: now);
      final r = m.rosterOf(g, nowMs: now);
      expect(r.roles['X32DVA'], XprsRole.member);
      expect(r.offers.containsKey('X32DVA'), isFalse,
          reason: 'taking power away needs no consent');
    });

    test('the admin re-inviting a member does not unseat them', () {
      final gr = _act(adm, '2026-08-08_10:00:00', 'grant:X1PZ4Q');
      m.offer(gr, nowMs: now);
      m.offer(_accept('X1PZ4Q', '2026-08-08_10:30:00', xprsIdentifier(gr)),
          nowMs: now);
      m.offer(_act(adm, '2026-08-09_10:00:00', 'grant:X1PZ4Q'), nowMs: now);
      expect(m.mayPost(g, 'X1PZ4Q', nowMs: now), isTrue);
    });

    test('a stranger may do nothing', () {
      final gr = _act(adm, '2026-08-08_10:00:00', 'grant:X1RD89');
      m.offer(gr, nowMs: now);
      m.offer(_accept('X1RD89', '2026-08-08_10:30:00', xprsIdentifier(gr)),
          nowMs: now);
      m.offer(_act('X1NOPE', '2026-08-09_10:00:00', 'revoke:X1RD89'),
          nowMs: now);
      expect(m.mayPost(g, 'X1RD89', nowMs: now), isTrue);
    });
  });

  group('a suspension is a revocation with an end', () {
    test('in force before its moment, lapsed after', () {
      final gr = _act(adm, '2026-08-08_10:00:00', 'grant:X1PZ4Q');
      m.offer(gr, nowMs: now);
      m.offer(_accept('X1PZ4Q', '2026-08-08_10:30:00', xprsIdentifier(gr)),
          nowMs: now);
      m.offer(
          _act(adm, '2026-08-09_10:00:00',
              'revoke:X1PZ4Q until:2026-08-15_00:00:00'),
          nowMs: now);
      expect(m.mayPost(g, 'X1PZ4Q', nowMs: _ts('2026-08-10T00:00:00')), isFalse);
      expect(m.mayPost(g, 'X1PZ4Q', nowMs: _ts('2026-08-16T00:00:00')), isTrue,
          reason: 'removes them until that moment and no longer');
    });

    test('an until: more than a year past its ts is discarded', () {
      m.offer(_act(adm, '2026-08-08_10:00:00', 'grant:X1PZ4Q'), nowMs: now);
      m.offer(
          _act(adm, '2026-08-09_10:00:00',
              'revoke:X1PZ4Q until:2030-01-01_00:00:00'),
          nowMs: now);
      expect(m.mayPost(g, 'X1PZ4Q', nowMs: now), isFalse,
          reason: 'the until: is dropped, so it is a plain revocation');
    });
  });

  group('reading the log', () {
    test('a ts far in the future is discarded', () {
      expect(m.offer(_act(adm, '2030-01-01_00:00:00', 'grant:X1RD89'), nowMs: now),
          isFalse);
      // Nothing was taken.
      expect(m.rosterOf(g, nowMs: now).roles['X1RD89'], isNull);
    });

    test('authority is judged at the moment of the act', () {
      // The moderator acts, and is only removed afterwards. The act stands.
      final ap = _act(adm, '2026-08-01_10:00:00', 'grant:X32DVA role:mod');
      m.offer(ap, nowMs: now);
      m.offer(
          _accept('X32DVA', '2026-08-01_10:30:00', xprsIdentifier(ap),
              role: 'mod'),
          nowMs: now);
      final gr = _act(adm, '2026-08-01_11:00:00', 'grant:X1PZ4Q');
      m.offer(gr, nowMs: now);
      m.offer(_accept('X1PZ4Q', '2026-08-01_11:30:00', xprsIdentifier(gr)),
          nowMs: now);
      m.offer(_act('X32DVA', '2026-08-02_10:00:00', 'revoke:X1PZ4Q'),
          nowMs: now);
      m.offer(_act(adm, '2026-08-03_10:00:00', 'revoke:X32DVA'), nowMs: now);
      expect(m.mayPost(g, 'X1PZ4Q', nowMs: now), isFalse,
          reason: 'removing a moderator must not undo their legitimate work');
    });

    test('the admin can void a moderator record with since:', () {
      final ap = _act(adm, '2026-08-01_10:00:00', 'grant:X32DVA role:mod');
      m.offer(ap, nowMs: now);
      m.offer(
          _accept('X32DVA', '2026-08-01_10:30:00', xprsIdentifier(ap),
              role: 'mod'),
          nowMs: now);
      final gr = _act(adm, '2026-08-01_11:00:00', 'grant:X1PZ4Q');
      m.offer(gr, nowMs: now);
      m.offer(_accept('X1PZ4Q', '2026-08-01_11:30:00', xprsIdentifier(gr)),
          nowMs: now);
      m.offer(_act('X32DVA', '2026-08-02_10:00:00', 'revoke:X1PZ4Q'),
          nowMs: now);
      m.offer(
          _act(adm, '2026-08-03_10:00:00',
              'revoke:X32DVA since:2026-08-02_00:00:00'),
          nowMs: now);
      expect(m.mayPost(g, 'X1PZ4Q', nowMs: now), isTrue,
          reason: 'the compromised moderator\'s acts go with them');
    });

    test('order of arrival does not change the answer', () {
      // Same packets, reversed. The replay sorts, so the result must match.
      final g1 = _act(adm, '2026-08-01_10:00:00', 'grant:X1RD89');
      final g2 = _act(adm, '2026-08-03_10:00:00', 'grant:X1RD89');
      final wires = [
        g1,
        _accept('X1RD89', '2026-08-01_11:00:00', xprsIdentifier(g1)),
        _act(adm, '2026-08-02_10:00:00', 'revoke:X1RD89'),
        g2,
        _accept('X1RD89', '2026-08-03_11:00:00', xprsIdentifier(g2)),
      ];
      for (final w in wires) {
        m.offer(w, nowMs: now);
      }
      final forward = m.mayPost(g, 'X1RD89', nowMs: now);
      m.clear();
      for (final w in wires.reversed) {
        m.offer(w, nowMs: now);
      }
      expect(m.mayPost(g, 'X1RD89', nowMs: now), forward);
      expect(forward, isTrue);
    });

    test('a repeated act is heard once', () {
      final a = _act(adm, '2026-08-08_10:00:00', 'grant:X1RD89');
      m.offer(a, nowMs: now);
      m.offer(a, nowMs: now);
      expect(m.groupJson(g)['acts'], 1);
    });
  });

  group('keeping the record', () {
    test('a group act concerns us when it names us, even though d: is the group',
        () {
      m.clear(); // a group whose record this station does not keep yet
      final act = _act(adm, '2026-08-08_10:00:00', 'grant:X1RD89');
      // The funnel's "addressed to us" test is about d:, and d: is the GROUP.
      expect(m.concernsUs(act, 'X1RD89'), isTrue,
          reason: 'being granted is our own record, not somebody else’s');
      expect(m.concernsUs(act, 'X1NOPE'), isFalse);
    });

    test('a restart replays the roster from the acts we kept', () {
      final grant = _act(adm, '2026-08-08_10:00:00', 'grant:X1RD89');
      final accept =
          _accept('X1RD89', '2026-08-08_10:01:00', xprsIdentifier(grant));
      final wires = [_founding.encode(), grant.encode(), accept.encode()];

      m.clear();
      m.keyResolver = (call) => _keys[call]?.pub;
      expect(m.rosterOf(g, nowMs: now).roles['X1RD89'], isNull,
          reason: 'a fresh station knows nothing');

      expect(m.hydrate(wires), 3);
      expect(m.rosterOf(g, nowMs: now).roles['X1RD89'], XprsRole.member,
          reason: 'the record replays to the same answer it had before');
    });
  });

  group('what a client shows', () {
    test('an acceptance is not a hide — `r:` alone hides nothing (26.3.1)', () {
      final grant = _act(adm, '2026-08-08_10:00:00', 'grant:X1RD89');
      m.offer(grant, nowMs: now);
      m.offer(_accept('X1RD89', '2026-08-08_10:01:00', xprsIdentifier(grant)),
          nowMs: now);
      final r = m.rosterOf(g, nowMs: now);
      expect(r.roles['X1RD89'], XprsRole.member);
      expect(r.hidden, isEmpty,
          reason: 'consent names the grant with r:, it does not hide it');
    });

    test('hide:message collects the identifier', () {
      final ap = _act(adm, '2026-08-08_10:00:00', 'grant:X32DVA role:mod');
      m.offer(ap, nowMs: now);
      m.offer(
          _accept('X32DVA', '2026-08-08_10:30:00', xprsIdentifier(ap),
              role: 'mod'),
          nowMs: now);
      m.offer(_act('X32DVA', '2026-08-09_10:00:00', 'r:89a9c8 hide:message'),
          nowMs: now);
      expect(m.rosterOf(g, nowMs: now).hidden, contains('89a9c8'));
    });

    test('without the key it fails OPEN and says so', () {
      // A group whose founding this station never received (10.6.2).
      m.clear();
      m.keyResolver = (call) => _keys[call]?.pub;
      m.offer(_act(adm, '2026-08-08_10:00:00', 'grant:X1RD89'), nowMs: now);
      final r = m.rosterOf(g, nowMs: now);
      expect(r.verified, isFalse);
      expect(m.mayPost(g, 'X1PZ4Q', nowMs: now), isTrue,
          reason: 'must look broken rather than empty (10.7)');
    });
  });

  group('an act that does not verify moves nothing', () {
    test('a forged grant is refused', () {
      // Signed by somebody else, wearing the group's callsign in f:.
      final impostor = xprsSign(
          XprsPacket.parse(
              't:moderate f:$g d:$g ts:2026-08-08_10:00:00 grant:X1PZ4Q')!,
          _keyFor('X1NOPE').d);
      expect(m.offer(impostor, nowMs: now), isFalse);
      expect(m.rosterOf(g, nowMs: now).roles['X1PZ4Q'], isNull);
    });

    test('a key we do not hold yet is counted, not trusted', () {
      // The admin's key is the founding's (10.1); somebody else's is not
      // known until their identity arrives.
      m.keyResolver = (_) => null; // nothing learned yet
      expect(m.offer(_act('X1RD89', '2026-08-08_10:00:00', 'grant:X1ZZZZ'), nowMs: now),
          isFalse);
      expect(m.statusJson()['unverified'], 1);
      expect(m.statusJson()['rejected'], 0,
          reason: 'a missing key is a bootstrap state, not a lie');
    });

    test('an acceptance that beat its signer\'s key counts once the key is learned',
        () {
      // The admin holds the group's key but has never heard the invitee's
      // t:identity, so the invitee's acceptance cannot be checked on arrival.
      final asked = <String>[];
      m.onUnknownSigner = asked.add;
      addTearDown(() => m.onUnknownSigner = null);
      final known = <String>{adm};
      m.keyResolver = (call) => known.contains(call) ? _keys[call]?.pub : null;
      final grant = _act(adm, '2026-08-08_10:00:00', 'grant:X1RD89');
      m.offer(grant, nowMs: now);
      final accept =
          _accept('X1RD89', '2026-08-08_11:00:00', xprsIdentifier(grant));
      expect(m.offer(accept, nowMs: now), isFalse);
      expect(m.offer(accept, nowMs: now), isFalse); // heard twice, asked once
      expect(m.rosterOf(g, nowMs: now).roles['X1RD89'], XprsRole.invited);
      expect(asked, ['X1RD89'], reason: 'the signer is asked for its key (18.1)');
      // Its t:identity arrives.
      known.add('X1RD89');
      m.keyLearned('X1RD89');
      expect(m.rosterOf(g, nowMs: now).roles['X1RD89'], XprsRole.member);
      // Nothing left parked: learning the key again changes nothing.
      m.keyLearned('X1RD89');
      expect(m.statusJson()['accepted'], 2);
    });
  });

  test('role:sub lists a subgroup and confers nothing', () {
    m.offer(_act(adm, '2026-08-08_10:00:00', 'grant:X5K2M9 role:sub'),
        nowMs: now);
    final r = m.rosterOf(g, nowMs: now);
    expect(r.roles['X5K2M9'], XprsRole.sub);
    expect(m.mayPost(g, 'X5K2M9', nowMs: now), isFalse,
        reason: 'listing confers no authority (26.2)');
  });

  group('folders: the tree role:sub listings make (10.2)', () {
    test('a listed group hangs under the group that lists it', () {
      m.offer(_act(adm, '2026-08-08_10:00:00', 'grant:X5K2M9,X5T4WD role:sub'),
          nowMs: now);
      final t = m.parents();
      expect(t['X5K2M9'], g);
      expect(t['X5T4WD'], g);
      expect(t[g], isNull, reason: 'a root has no parent');
    });

    test('a delisted folder is a root again', () {
      m.offer(_act(adm, '2026-08-08_10:00:00', 'grant:X5K2M9 role:sub'),
          nowMs: now);
      m.offer(_act(adm, '2026-08-08_11:00:00', 'revoke:X5K2M9'), nowMs: now);
      expect(m.parents()['X5K2M9'], isNull);
    });

    test('a listing by somebody other than the group lists nothing', () {
      // Only the admin may appoint (26.3); a member signing role:sub is not
      // the group speaking.
      m.offer(_act('X1RD89', '2026-08-08_10:00:00', 'grant:X5K2M9 role:sub'),
          nowMs: now);
      expect(m.parents()['X5K2M9'], isNull);
    });

    test('five levels counting the root; a deeper listing is ignored', () {
      final t = XprsGroups.treeOf({
        'X5L1': ['X5L2'],
        'X5L2': ['X5L3'],
        'X5L3': ['X5L4'],
        'X5L4': ['X5L5'],
        'X5L5': ['X5L6'],
      });
      expect(t['X5L5'], 'X5L4');
      expect(XprsGroups.depthIn(t, 'X5L5'), 5);
      expect(t.containsKey('X5L6'), isFalse);
    });

    test('a listing that closes a cycle is ignored, whoever drew it', () {
      final t = XprsGroups.treeOf({
        'X5AA': ['X5BB'],
        'X5BB': ['X5AA'],
        'X5CC': ['X5DD'],
      });
      expect(t.containsKey('X5AA') && t.containsKey('X5BB'), isFalse);
      expect(t['X5DD'], 'X5CC');
      expect(XprsGroups.treeOf({'X5AA': ['X5AA']}), isEmpty,
          reason: 'a group listing itself is not a folder');
    });

    test('two parents: every station picks the same one', () {
      final a = XprsGroups.treeOf({'X5PB': ['X5KID'], 'X5PA': ['X5KID']});
      final b = XprsGroups.treeOf({'X5PA': ['X5KID'], 'X5PB': ['X5KID']});
      expect(a['X5KID'], 'X5PA');
      expect(b['X5KID'], 'X5PA');
    });
  });

  group('durable store — a member survives a restart', () {
    late Directory tmp;
    late String path;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('xprsgroupsrestart');
      path = '${tmp.path}/xprs_groups.zx';
      XprsGroupKeys.instance.init(path);
    });
    tearDown(() {
      XprsGroupKeys.instance.close();
      m.onActVerified = null;
      tmp.deleteSync(recursive: true);
    });

    void wireStore() {
      final store = XprsGroupKeys.instance;
      m.onActVerified = (grp, id, wire, ts) => store.putAct(grp, id, wire, ts);
      m.onIdentityKept = (grp, id, wire, ts) => store.putAct(grp, id, wire, ts);
      m.onWitnessed = store.putWitnessed;
      // A member's station, not the witness: what counts is what the
      // chosen archiver served.
      m.isOurs = null;
    }

    void restart() {
      m.clear();
      m.keyResolver = (call) => _keys[call]?.pub;
      var replayed = 0;
      for (final grp in XprsGroupKeys.instance.followedGroups()) {
        m.witnessedFromStore(grp, XprsGroupKeys.instance.witnessedFor(grp));
        m.hydrate(XprsGroupKeys.instance.actsFor(grp));
        replayed++;
      }
      expect(replayed, greaterThan(0));
    }

    tearDown(() {
      m.onIdentityKept = null;
      m.onWitnessed = null;
    });

    test('the founding and acts are replayed, and the roster is FULL after a restart',
        () {
      m.clear();
      m.keyResolver = (call) => _keys[call]?.pub;
      wireStore();
      m.offerIdentity(_founding, carrier: witness);
      final grant = _act(adm, '2026-08-08_10:00:00', 'grant:X1RD89');
      m.offer(grant, nowMs: now, carrier: witness);
      m.offer(_accept('X1RD89', '2026-08-08_11:00:00', xprsIdentifier(grant)),
          nowMs: now, carrier: witness);
      expect(m.rosterOf(g, nowMs: now).roles['X1RD89'], XprsRole.member);

      restart();

      final r = m.rosterOf(g, nowMs: now);
      expect(m.foundingOf(g), isNotNull, reason: 'the founding is in the store');
      expect(r.verified, isTrue);
      expect(r.admin, adm);
      expect(r.roles['X1RD89'], XprsRole.member,
          reason: 'membership survived the restart, from the group store');
    });

    test('an admin act no witness served stays void after a restart', () {
      m.clear();
      m.keyResolver = (call) => _keys[call]?.pub;
      wireStore();
      m.offerIdentity(_founding, carrier: witness);
      final grant = _act(adm, '2026-08-08_10:00:00', 'grant:X1RD89');
      m.offer(grant, nowMs: now, carrier: 'X1SOME');
      m.offer(_accept('X1RD89', '2026-08-08_11:00:00', xprsIdentifier(grant)),
          nowMs: now, carrier: 'X1SOME');

      restart();

      expect(m.rosterOf(g, nowMs: now).roles['X1RD89'], isNot(XprsRole.member));
    });
  });

  // XPRS.md 10.4.1: a moderator's or the admin's edit and removal of somebody
  // else's publication. The replay records those that are in force; whether
  // one binds the author is the holder's judgement, against roleAt.
  group('moderating what somebody said (10.4.1)', () {
    // admin g, moderator X32DVA, member X1PZ4Q, all accepted.
    void roster() {
      final ap = _act(adm, '2026-08-01_10:00:00', 'grant:X32DVA role:mod');
      m.offer(ap, nowMs: now);
      m.offer(
          _accept('X32DVA', '2026-08-01_10:30:00', xprsIdentifier(ap),
              role: 'mod'),
          nowMs: now);
      final gr = _act(adm, '2026-08-01_11:00:00', 'grant:X1PZ4Q');
      m.offer(gr, nowMs: now);
      m.offer(_accept('X1PZ4Q', '2026-08-01_11:30:00', xprsIdentifier(gr)),
          nowMs: now);
    }

    test('a moderator\'s edit and removal are recorded, with their role', () {
      roster();
      m.offer(
          _act('X32DVA', '2026-08-09_10:00:00',
              'edit:49e3cd m:[number removed by a moderator]'),
          nowMs: now);
      m.offer(_act('X32DVA', '2026-08-09_10:05:00', 'r:abcdef remove:message'),
          nowMs: now);
      final acts = m.moderationOf(g);
      expect(acts.map((a) => a.kind), ['edit', 'remove']);
      expect(acts[0].target, '49e3cd');
      expect(acts[0].text, '[number removed by a moderator]');
      expect(acts[0].signerRole, XprsRole.mod);
      expect(acts[1].target, 'abcdef', reason: 'a removal names its target in r:');
    });

    test('the admin signs as the group, and ranks above a moderator', () {
      roster();
      m.offer(_act(adm, '2026-08-09_10:00:00', 'r:49e3cd remove:message'),
          nowMs: now);
      expect(m.moderationOf(g).single.signerRole, XprsRole.admin);
    });

    test('a member or a stranger moderates nothing', () {
      roster();
      m.offer(_act('X1PZ4Q', '2026-08-09_10:00:00', 'edit:49e3cd m:mine now'),
          nowMs: now);
      m.offer(_act('X9ZZZZ', '2026-08-09_10:01:00', 'r:49e3cd remove:message'),
          nowMs: now);
      expect(m.moderationOf(g), isEmpty);
    });

    test('authority is judged at the moment of the act', () {
      roster();
      // The moderator acts, and is revoked afterwards: the act stands.
      m.offer(_act('X32DVA', '2026-08-09_10:00:00', 'edit:49e3cd m:fixed'),
          nowMs: now);
      m.offer(_act(adm, '2026-08-10_10:00:00', 'revoke:X32DVA'), nowMs: now);
      expect(m.moderationOf(g), hasLength(1));
      // Acting before being appointed counts for nothing.
      m.offer(_act('X1PZ4Q', '2026-07-30_10:00:00', 'edit:111111 m:early'),
          nowMs: now);
      expect(m.moderationOf(g).map((a) => a.target), ['49e3cd']);
    });

    test('voiding a moderator takes their acts with them', () {
      roster();
      m.offer(_act('X32DVA', '2026-08-09_10:00:00', 'edit:49e3cd m:fixed'),
          nowMs: now);
      m.offer(
          _act(adm, '2026-08-10_10:00:00',
              'revoke:X32DVA since:2026-08-05_00:00:00'),
          nowMs: now);
      expect(m.moderationOf(g), isEmpty,
          reason: 'the version the edit replaced comes back into view');
    });

    test('roleAt answers for a moment, not for now', () {
      roster();
      int at(String when) => DateTime.parse('${when}Z').millisecondsSinceEpoch;
      expect(m.roleAt(g, 'X32DVA', at('2026-08-01T10:15:00')),
          isNot(XprsRole.mod), reason: 'appointed, not yet accepted');
      expect(m.roleAt(g, 'X32DVA', at('2026-08-02T00:00:00')), XprsRole.mod);
      expect(m.roleAt(g, 'X1PZ4Q', at('2026-08-02T00:00:00')), XprsRole.member);
      expect(m.roleAt(g, adm, at('2026-08-02T00:00:00')), XprsRole.admin);
      expect(m.roleAt(g, 'X9ZZZZ', at('2026-08-02T00:00:00')), XprsRole.none);
      // Demoted later: it still says what they were then.
      m.offer(_act(adm, '2026-08-10_10:00:00', 'revoke:X32DVA'), nowMs: now);
      expect(m.roleAt(g, 'X32DVA', at('2026-08-09T00:00:00')), XprsRole.mod);
      expect(m.roleAt(g, 'X32DVA', at('2026-08-11T00:00:00')), XprsRole.none);
      // roleAt never disturbs the cache a normal roster read uses.
      expect(m.rosterOf(g, nowMs: now).roles['X32DVA'], isNot(XprsRole.mod));
    });
  });

  // Findings of the 2026-11-19 review, each a rule of section 10.
  group('the record cannot be bent', () {
    void join(String who, String at, {bool mod = false}) {
      final gr = _act(adm, at, 'grant:$who${mod ? ' role:mod' : ''}');
      m.offer(gr, nowMs: now);
      m.offer(
          _accept(who, at, xprsIdentifier(gr), role: mod ? 'mod' : 'member'),
          nowMs: now);
    }

    test('a member cannot slip authority into their own acceptance', () {
      join('X1RD89', '2026-08-08_10:00:00');
      final gr = _act(adm, '2026-08-09_10:00:00', 'grant:X1PZ4Q');
      m.offer(gr, nowMs: now);
      // X1PZ4Q accepts, and in the same act tries to remove X1RD89 and hide a
      // message: only the acceptance is theirs to sign (10.3, 10.4.1).
      m.offer(
          xprsSign(
              XprsPacket.parse('t:moderate f:X1PZ4Q d:$g ts:2026-08-09_11:00:00 '
                  'r:${xprsIdentifier(gr)} accept:member revoke:X1RD89 hide:message')!,
              _keyFor('X1PZ4Q').d),
          nowMs: now);
      final r = m.rosterOf(g, nowMs: now);
      expect(r.roles['X1PZ4Q'], XprsRole.member, reason: 'the acceptance stands');
      expect(r.roles['X1RD89'], XprsRole.member, reason: 'the revoke does not');
      expect(r.hidden, isEmpty);
    });

    test('a revoked grant cannot be accepted afterwards', () {
      final gr = _act(adm, '2026-08-09_10:00:00', 'grant:X1PZ4Q');
      m.offer(gr, nowMs: now);
      m.offer(_act(adm, '2026-08-09_10:30:00', 'revoke:X1PZ4Q'), nowMs: now);
      m.offer(_accept('X1PZ4Q', '2026-08-09_11:00:00', xprsIdentifier(gr)),
          nowMs: now);
      expect(m.rosterOf(g, nowMs: now).roles['X1PZ4Q'], isNot(XprsRole.member));
    });

    test('a grant with until: lapses', () {
      final gr = _act(adm, '2026-08-09_10:00:00',
          'grant:X1PZ4Q until:2026-08-10_00:00:00');
      m.offer(gr, nowMs: now);
      m.offer(_accept('X1PZ4Q', '2026-08-09_11:00:00', xprsIdentifier(gr)),
          nowMs: now);
      expect(m.rosterOf(g, nowMs: _ts('2026-08-09T12:00:00')).roles['X1PZ4Q'],
          XprsRole.member);
      expect(m.mayPost(g, 'X1PZ4Q', nowMs: now), isFalse,
          reason: 'past its until: the grant no longer stands');
    });
  });

  // XPRS.md 10.4.2: a group closed to new posts.
  group('closed to new posts', () {
    void join(String who, String at, {bool mod = false}) {
      final gr = _act(adm, at, 'grant:$who${mod ? ' role:mod' : ''}');
      m.offer(gr, nowMs: now);
      m.offer(
          _accept(who, at, xprsIdentifier(gr), role: mod ? 'mod' : 'member'),
          nowMs: now);
    }

    setUp(() {
      join('X1RD89', '2026-08-08_10:00:00');
      join('X32DVA', '2026-08-08_10:00:01', mod: true);
    });

    test('a group nobody closed is open', () {
      expect(m.rosterOf(g, nowMs: now).closed, isFalse);
      expect(m.mayPostNow(g, 'X1RD89', nowMs: now), isTrue);
    });

    test('closed: its admin and moderators post, a member does not', () {
      m.offer(_act(adm, '2026-08-09_12:00:00', 'state:closed'), nowMs: now);
      expect(m.rosterOf(g, nowMs: now).closed, isTrue);
      expect(m.mayPostNow(g, 'X1RD89', nowMs: now), isFalse);
      expect(m.mayPostNow(g, 'X32DVA', nowMs: now), isTrue);
      expect(m.mayPostNow(g, adm, nowMs: now), isTrue);
      expect(m.mayPost(g, 'X1RD89', nowMs: now), isTrue,
          reason: 'closing removes nobody: they are still a member');
    });

    test('what was said before it closed stands, what came after does not', () {
      m.offer(_act(adm, '2026-08-09_12:00:00', 'state:closed'), nowMs: now);
      expect(m.postStands(g, 'X1RD89', _ts('2026-08-09T11:59:00')), isTrue);
      expect(m.postStands(g, 'X1RD89', _ts('2026-08-09T12:01:00')), isFalse);
      expect(m.postStands(g, 'X32DVA', _ts('2026-08-09T12:01:00')), isTrue);
    });

    test('a moderator may open it again, and the newest act decides', () {
      m.offer(_act(adm, '2026-08-09_12:00:00', 'state:closed'), nowMs: now);
      m.offer(_act('X32DVA', '2026-08-10_09:00:00', 'state:open'), nowMs: now);
      expect(m.rosterOf(g, nowMs: now).closed, isFalse);
      expect(m.mayPostNow(g, 'X1RD89', nowMs: now), isTrue);
      // The stretch it was closed for stays closed.
      expect(m.postStands(g, 'X1RD89', _ts('2026-08-09T18:00:00')), isFalse);
      expect(m.postStands(g, 'X1RD89', _ts('2026-08-10T10:00:00')), isTrue);
    });

    test('a member cannot close a group, nor a stranger', () {
      m.offer(_act('X1RD89', '2026-08-09_12:00:00', 'state:closed'),
          nowMs: now);
      _keyFor('X1NOBD');
      m.offer(_act('X1NOBD', '2026-08-09_12:00:01', 'state:closed'),
          nowMs: now);
      expect(m.rosterOf(g, nowMs: now).closed, isFalse);
    });

    test('a device state on the act says nothing about the group', () {
      m.offer(_act(adm, '2026-08-09_12:00:00', 'state:locked'), nowMs: now);
      expect(m.rosterOf(g, nowMs: now).closed, isFalse);
    });

    test('unverifiable fails open', () {
      // A station that never received the founding (10.6.2).
      m.clear();
      m.keyResolver = (call) => _keys[call]?.pub;
      m.offer(_act(adm, '2026-08-09_12:00:00', 'state:closed'), nowMs: now);
      expect(m.mayPostNow(g, 'X1RD89', nowMs: now), isTrue);
    });
  });

  group("10.10: a station's open rooms", () {
    const st = 'X3XZTZ';
    XprsPacket room(String signer, String when, String rest) => xprsSign(
          XprsPacket.parse('t:moderate f:$signer d:$st ts:$when $rest')!,
          _keyFor(signer).d,
        );

    test('a grant without role: after an appointment invites nobody', () {
      // TANK2, 2026-12-13: the station appointed X1WATT, then dismissed them
      // with a plain grant; every phone of theirs asked them to join.
      m.offer(room(st, '2026-08-08_10:00:00', 'grant:X1WATT role:mod'),
          nowMs: now);
      expect(m.rosterOf(st, nowMs: now).roles['X1WATT'], XprsRole.invited,
          reason: 'an appointment still waits on accept:mod');
      m.offer(room(st, '2026-08-08_10:40:00', 'grant:X1WATT'), nowMs: now);
      final r = m.rosterOf(st, nowMs: now);
      expect(r.roles.containsKey('X1WATT'), isFalse);
      expect(r.offers.containsKey('X1WATT'), isFalse);
    });

    test('it ends a moderator\'s role and lifts a revocation', () {
      final appoint = room(st, '2026-08-08_10:00:00', 'grant:X32DVA role:mod');
      m.offer(appoint, nowMs: now);
      m.offer(
          xprsSign(
              XprsPacket.parse('t:moderate f:X32DVA d:$st '
                  'ts:2026-08-08_10:05:00 r:${xprsIdentifier(appoint)} '
                  'accept:mod')!,
              _keyFor('X32DVA').d),
          nowMs: now);
      expect(m.rosterOf(st, nowMs: now).roles['X32DVA'], XprsRole.mod);
      m.offer(room(st, '2026-08-08_11:00:00', 'revoke:X1PZ4Q'), nowMs: now);
      expect(m.rosterOf(st, nowMs: now).away.containsKey('X1PZ4Q'), isTrue);
      m.offer(room(st, '2026-08-08_12:00:00', 'grant:X32DVA,X1PZ4Q'),
          nowMs: now);
      final r = m.rosterOf(st, nowMs: now);
      expect(r.roles.containsKey('X32DVA'), isFalse);
      expect(r.roles.containsKey('X1PZ4Q'), isFalse);
      expect(r.away.containsKey('X1PZ4Q'), isFalse);
    });

    test('in a closed group the same grant is still an invitation', () {
      m.offer(_act(adm, '2026-08-08_10:00:00', 'grant:X1WATT'), nowMs: now);
      expect(m.rosterOf(g, nowMs: now).roles['X1WATT'], XprsRole.invited);
    });
  });

  group('the chain of admins (10.6)', () {
    const b = 'X1BBBB', c = 'X1CCCC';
    String foundingId() => xprsIdentifier(_founding);
    XprsPacket handover(String from, String to, String when, String link) =>
        _act(from, when, 'r:$link grant:$to role:admin');

    // A member who has not met the founder yet still names the admin: the
    // callsign the founder's key derives, then the f: of the founder's own
    // act once one is heard (the desktop/TANK2 round, 2026-12-17).
    test('the founder is named before this station knows their key', () {
      final derived =
          'X1${NostrCrypto.deriveCallsign(HEX.encode(_keyFor(adm).pub))}';
      expect(m.rosterOf(g, nowMs: now).admin, derived);
      m.offer(_act(adm, '2026-08-08_10:00:00', 'grant:X1RD89'), nowMs: now);
      expect(m.rosterOf(g, nowMs: now).admin, adm);
      expect(m.chainOf(g)!.links.single.call, adm);
    });

    // A brand-new admin whose key nobody announced yet: the founding names
    // it (k:), so members and the witness check the admin's acts with it.
    test('the founder\'s key comes from the founding when nothing else knows it',
        () {
      m.keyResolver = (call) => call == adm ? null : _keys[call]?.pub;
      final act = _act(adm, xprsNowTs(), 'grant:X1RD89');
      expect(m.refusesAsWitness(act), isFalse,
          reason: 'the witness records it: the chain names the key');
      expect(m.offer(act), isTrue);
      expect(m.rosterOf(g).roles['X1RD89'], XprsRole.invited);
      // Somebody else signing as the admin is still refused.
      final forged = xprsSign(
          XprsPacket.parse('t:moderate f:$adm d:$g ts:${xprsNowTs()} grant:X1EVIL')!,
          _keyFor('X1EVIL').d);
      expect(m.offer(forged), isFalse);
    });

    // Over Reticulum the carrier is the sender's LXMF address, not a
    // callsign: an act from the witness's address is the witness's record
    // (the desktop/TANK2 round, 2026-12-17).
    test('an act carried from the witness\'s internet address counts', () {
      const witnessLx = '0123456789abcdef0123456789abcdef';
      const strangerLx = 'ffffffffffffffffffffffffffffffff';
      m.isOurs = (_) => false; // somebody else is the witness
      m.carrierIs = (c, call) => call == witness && c.toLowerCase() == witnessLx;
      addTearDown(() => m.carrierIs = null);
      m.offer(_act(adm, '2026-08-08_10:00:00', 'grant:X1RD89'),
          nowMs: now, carrier: strangerLx);
      expect(m.rosterOf(g, nowMs: now).roles['X1RD89'], isNot(XprsRole.invited),
          reason: 'carried by somebody who is not the witness');
      m.offer(_act(adm, '2026-08-08_10:00:00', 'grant:X1RD89'),
          nowMs: now, carrier: witnessLx);
      expect(m.rosterOf(g, nowMs: now).roles['X1RD89'], XprsRole.invited);
    });

    test('a handover counts once accepted; the old admin keeps a place', () {
      final h = handover(adm, b, '2026-08-08_10:00:00', foundingId());
      m.offer(h, nowMs: now);
      expect(m.rosterOf(g, nowMs: now).admin, adm, reason: 'not accepted yet');
      expect(m.rosterOf(g, nowMs: now).handover?.to, b);
      m.offer(_accept(b, '2026-08-08_10:05:00', xprsIdentifier(h), role: 'admin'),
          nowMs: now);
      final r = m.rosterOf(g, nowMs: now);
      expect(r.admin, b);
      expect(r.roles[b], XprsRole.admin);
      expect(r.roles[adm], XprsRole.member);
      expect(r.handover, isNull);
    });

    test('after the acceptance the previous admin counts for nothing', () {
      final h = handover(adm, b, '2026-08-08_10:00:00', foundingId());
      m.offer(h, nowMs: now);
      m.offer(_accept(b, '2026-08-08_10:05:00', xprsIdentifier(h), role: 'admin'),
          nowMs: now);
      m.offer(_act(adm, '2026-08-09_10:00:00', 'grant:X1PZ4Q'), nowMs: now);
      m.offer(_act(adm, '2026-08-09_10:01:00', 'revoke:$b'), nowMs: now);
      final r = m.rosterOf(g, nowMs: now);
      expect(r.roles['X1PZ4Q'], isNull);
      expect(r.admin, b);
      // The new admin's own act counts.
      m.offer(_act(b, '2026-08-09_11:00:00', 'grant:X1PZ4Q'), nowMs: now);
      expect(m.rosterOf(g, nowMs: now).roles['X1PZ4Q'], XprsRole.invited);
    });

    test('a handover not naming the newest link makes nobody admin', () {
      final h = handover(adm, b, '2026-08-08_10:00:00', 'abcdef');
      m.offer(h, nowMs: now);
      m.offer(_accept(b, '2026-08-08_10:05:00', xprsIdentifier(h), role: 'admin'),
          nowMs: now);
      expect(m.rosterOf(g, nowMs: now).admin, adm);
    });

    test('of two accepted continuations from one link the oldest wins (10.6.2)', () {
      final hc = handover(adm, c, '2026-08-08_10:00:00', foundingId());
      final hb = handover(adm, b, '2026-08-08_11:00:00', foundingId());
      // Arrival order must not matter.
      m.offer(hb, nowMs: now);
      m.offer(_accept(b, '2026-08-08_11:01:00', xprsIdentifier(hb), role: 'admin'),
          nowMs: now);
      m.offer(hc, nowMs: now);
      m.offer(_accept(c, '2026-08-08_12:00:00', xprsIdentifier(hc), role: 'admin'),
          nowMs: now);
      expect(m.rosterOf(g, nowMs: now).admin, c);
    });

    test('only what a chosen archiver recorded counts as the admin\'s (10.6.1)', () {
      m.isOurs = (_) => false; // a member's station, not the witness
      m.clear();
      m.keyResolver = (call) => _keys[call]?.pub;
      m.offerIdentity(_founding);
      final gr = _act(adm, '2026-08-08_10:00:00', 'grant:X1PZ4Q');
      m.offer(gr, nowMs: now, carrier: 'X1SOME');
      expect(m.rosterOf(g, nowMs: now).roles['X1PZ4Q'], isNull,
          reason: 'heard from a station that is no witness');
      m.offer(gr, nowMs: now, carrier: witness);
      expect(m.rosterOf(g, nowMs: now).roles['X1PZ4Q'], XprsRole.invited,
          reason: 'served by the chosen archiver');
    });

    test('a founding without chosen archivers confirms no admin (10.6.2)', () {
      m.clear();
      m.keyResolver = (call) => _keys[call]?.pub;
      final bare = XprsGroupAct.found(
          npub: NostrCrypto.encodeNpub(HEX.encode(_keyFor(adm).pub)),
          scalar: _keyFor(adm).d,
          hold: const [],
          nowMs: DateTime.parse('2026-08-02T00:00:00Z').millisecondsSinceEpoch)!;
      expect(m.offerIdentity(bare), isTrue);
      final g2 = bare['f']!;
      expect(m.rosterOf(g2, nowMs: now).verified, isFalse);
    });

    test('the witness refuses a former admin and a misdated act', () {
      final h = handover(adm, b, '2026-08-08_10:00:00', foundingId());
      m.offer(h, nowMs: now);
      final acc = _accept(b, '2026-08-08_10:05:00', xprsIdentifier(h), role: 'admin');
      m.offer(acc, nowMs: now);
      final soon = _ts('2026-08-09T10:00:00');
      expect(m.refusesAsWitness(_act(adm, '2026-08-09_10:00:00', 'grant:X1PZ4Q'),
          nowMs: soon), isTrue, reason: 'no longer the admin');
      expect(m.refusesAsWitness(_act(b, '2026-08-09_09:00:00', 'grant:X1PZ4Q'),
          nowMs: soon), isTrue, reason: 'dated an hour off');
      expect(m.refusesAsWitness(_act(b, '2026-08-09_10:00:00', 'grant:X1PZ4Q'),
          nowMs: soon), isFalse);
      expect(m.refusesAsWitness(
              handover(b, c, '2026-08-09_10:00:00', foundingId()), nowMs: soon),
          isTrue, reason: 'a handover must name the newest link');
      expect(m.refusesAsWitness(
              handover(b, c, '2026-08-09_10:00:00', xprsIdentifier(acc)), nowMs: soon),
          isFalse);
    });

    test('the founding derives the callsign; another key cannot found it', () {
      expect(g.startsWith('X5'), isTrue);
      final forged = xprsSign(
          XprsPacket.parse(_founding.encode().replaceAll(RegExp(r' sig:\S+'), ''))!,
          _keyFor('X1NOPE').d);
      m.clear();
      expect(m.offerIdentity(forged), isFalse);
      expect(m.foundingOf(g), isNull);
    });
  });
}
