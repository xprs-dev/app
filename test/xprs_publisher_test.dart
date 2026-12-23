// The status publisher against the spec: one signed packet when it fits,
// section 6.6 parts when it does not (same ts:, split at spaces, sig on the
// last part covering the REASSEMBLED packet), and scope: deciding which
// bearers may carry it. Bearers are fakes — this tests the policy, not radios.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xprs/services/xprs/xprs_parts.dart';
import 'package:xprs/services/preferences_service.dart';

import 'package:hex/hex.dart';
import 'package:xprs/services/xprs/xprs_archive.dart';
import 'package:xprs/services/xprs/xprs_groups.dart';
import 'package:xprs/services/xprs/xprs_id.dart';
import 'package:xprs/services/xprs/xprs_packet.dart';
import 'package:xprs/services/xprs/xprs_publisher.dart';
import 'package:xprs/services/xprs/xprs_self.dart';
import 'package:xprs/profile/iwi_profile.dart';
import 'package:xprs/services/xprs/xprs_sig.dart';
import 'package:xprs/services/xprs/xprs_vocab.dart';
import 'package:xprs/util/nostr_crypto.dart';
import 'package:pointycastle/ecc/curves/secp256k1.dart';

import 'support/founded_group.dart';

class _FakeBearer implements XprsBearer {
  _FakeBearer(this.name, {required this.shortRange});
  final bool up = true;
  @override
  final String name;
  @override
  String get archiveBearer => name;
  @override
  final bool shortRange;
  final List<String> sent = [];
  @override
  Future<bool> get active async => up;
  /// The rotation slot the publisher chose, so a test can prove two asks to
  /// two stations no longer share one advert key.
  final List<String> slots = [];
  final List<Duration?> ttls = [];

  /// Whether the publisher said "this is not ours" for each wire. A bearer
  /// has to know: the Reticulum one hands anything of ours to the courier.
  final List<bool> verbatims = [];
  @override
  Future<XprsSendResult> send(String wire,
      {required int part,
      String slot = 'status',
      Duration? ttl,
      bool datagram = false,
      bool verbatim = false}) async {
    sent.add(wire);
    slots.add(slot);
    ttls.add(ttl);
    verbatims.add(verbatim);
    return XprsSendResult.sent;
  }
}

void main() {
  _identityAndSlots();
  _oversizeWires();
  _replayIsNotOurs();
  _pathChoice();
  _statusIdentity();
  _archiverDeposit();
  TestWidgetsFlutterBinding.ensureInitialized();

  // A grant used to fan out to the EXISTING members only, so the person being
  // invited — role `invited`, and therefore skipped — never received their own
  // offer unless they overheard the radio copy. A phone on cellular could not
  // be invited at all. The act's own `grant:`/`revoke:` names are targets.
  test('a group act names the people it is about (26.3.1: the offer must '
      'reach the invitee)', () {
    final grant = XprsPacket.parse(
        't:moderate f:X5A3F2 d:X5A3F2 ts:2026-08-08_14:26:40 '
        'grant:X1RD89,x32dva role:member')!;
    expect(XprsPublisher.namedInAct(grant), ['X1RD89', 'X32DVA']);
    final revoke = XprsPacket.parse(
        't:moderate f:X5A3F2 d:X5A3F2 ts:2026-08-08_14:26:40 revoke:X1PZ4Q')!;
    expect(XprsPublisher.namedInAct(revoke), ['X1PZ4Q']);
    // A post to the group names nobody: members only, as before.
    final post = XprsPacket.parse(
        't:message f:X1RD89 d:X5A3F2 ts:2026-08-08_14:26:40 m:hello')!;
    expect(XprsPublisher.namedInAct(post), isEmpty);
    expect(XprsPublisher.namedInAct(null), isEmpty);
  });

  // 11.4: a command past its window is refused where it lands, so nobody
  // relays or holds it.
  test('an expired command is not carried', () {
    final now = DateTime.utc(2026, 11, 17, 7).millisecondsSinceEpoch;
    XprsPacket cmd(int ageS) => XprsPacket.parse('t:command f:X12X3T d:X3APDH '
        'ts:${xprsNowTs(now - ageS * 1000)} cmd:history kind:message')!;
    expect(xprsCommandExpired(cmd(60), nowMs: now), isFalse);
    expect(xprsCommandExpired(cmd(900), nowMs: now), isTrue);
    final msg = XprsPacket.parse('t:message f:X12X3T d:X3APDH '
        'ts:${xprsNowTs(now - 900000)} m:hi')!;
    expect(xprsCommandExpired(msg, nowMs: now), isFalse,
        reason: 'mail is held for its recipient however old');
  });

  // 26.7's sending side, decided in the core for every caller: a post to a
  // closed group this station is proven not to belong to is not aired. A
  // roster we cannot verify refuses nothing.
  test('mayAir: a non-member\'s post to a closed group is refused; '
      'a member\'s and an unverifiable one are not', () {
    final g = XprsGroups.instance;
    g.clear();
    final keys = <String, ({BigInt d, Uint8List pub})>{};
    ({BigInt d, Uint8List pub}) keyFor(String c) => keys.putIfAbsent(c, () {
          final kp = NostrCrypto.generateKeyPair();
          var d = BigInt.zero;
          for (final b in HEX.decode(kp.privateKeyHex)) {
            d = (d << 8) | BigInt.from(b);
          }
          return (d: d, pub: Uint8List.fromList(HEX.decode(kp.publicKeyHex)));
        });
    final adm = TestPerson('X1ADMN');
    g.keyResolver = (c) => c == adm.call ? adm.pub : keys[c]?.pub;
    final group = TestGroup.found(adm,
        nowMs: DateTime.parse('2026-08-01T00:00:00Z').millisecondsSinceEpoch);
    final grp = group.call;
    final grant = group.act('grant:X1RD89', '2026-08-08_10:00:00');
    g.offer(grant);
    g.offer(xprsSign(
        XprsPacket.parse('t:moderate f:X1RD89 d:$grp ts:2026-08-08_11:00:00 '
            'r:${xprsIdentifier(grant)} accept:member')!,
        keyFor('X1RD89').d));
    final pub = XprsPublisher.instance;
    XprsPacket post(String from, String to) =>
        XprsPacket.parse('t:message f:$from d:$to ts:2026-08-08_12:00:00 m:x')!;

    XprsArchive.instance.selfCallsign = 'X1RD89';
    expect(pub.mayAir(post('X1RD89', grp)), isTrue, reason: 'a member');
    XprsArchive.instance.selfCallsign = 'X1PZ4Q';
    expect(pub.mayAir(post('X1PZ4Q', grp)), isFalse, reason: 'a stranger');
    expect(pub.mayAir(post('X1RD89', grp)), isTrue,
        reason: "a member's post this non-member only relays is carried");
    expect(pub.mayAir(post('X1PZ4Q', 'X5ZZZZ')), isTrue,
        reason: 'no record of that group: nothing to verify, fails open');
    expect(pub.mayAir(post('X1PZ4Q', 'X1RD89')), isTrue,
        reason: 'not a group at all');
    // A reaction is the same door as a post (6.5 counts callsigns; a
    // stranger's is not counted).
    XprsPacket react(String from, String to) => XprsPacket.parse(
        't:reaction f:$from d:$to ts:2026-08-08_12:00:00 r:abc123 add:like')!;
    expect(pub.mayAir(react('X1PZ4Q', grp)), isFalse, reason: 'stranger');
    XprsArchive.instance.selfCallsign = 'X1RD89';
    expect(pub.mayAir(react('X1RD89', grp)), isTrue, reason: 'member');
    XprsArchive.instance.selfCallsign = '';
    g.clear();
  });

  // No active profile in a unit test: the publisher must refuse politely.
  test('no profile -> nothing published', () async {
    final ble = _FakeBearer('ble5', shortRange: true);
    XprsPublisher.instance.bearers = [ble];
    final r = await XprsPublisher.instance.publishStatus('hello out there');
    expect(r, isEmpty);
    expect(ble.sent, isEmpty);
  });

  // The wire-building policy is where the spec lives; test it through the
  // publisher's splitter via a synthetic head (no profile needed).
  test('splitter: parts share ts, split at spaces, sig on last, rejoin',
      () async {
    const head = 't:status f:X1TEST ts:2026-08-13_12:00:00';
    final words = List.generate(120, (i) => 'word$i').join(' ');
    final wires = XprsPublisher.instance.debugWires(head, words);
    expect(wires.length, greaterThan(1));
    expect(wires.length, lessThanOrEqualTo(9));

    final parts = [for (final w in wires) XprsPacket.parse(w)!];
    for (var i = 0; i < parts.length; i++) {
      expect(parts[i]['ts'], '2026-08-13_12:00:00');
      expect(parts[i]['n'], '${i + 1}/${parts.length}');
      expect(parts[i].fits, true, reason: 'part ${i + 1} must fit 250B');
      // Unsigned in a test (no profile key) — sig only ever on the last.
      if (i < parts.length - 1) expect(parts[i]['sig'], isNull);
    }
    // Reassembly (6.6): joined with single spaces = the original text.
    final joined = parts.map((p) => p['m']).join(' ');
    expect(joined, words);
  });

  test('short status is one packet', () {
    const head = 't:status f:X1TEST ts:2026-08-13_12:00:00';
    final wires = XprsPublisher.instance.debugWires(head, 'all quiet here');
    expect(wires, hasLength(1));
    final p = XprsPacket.parse(wires.single)!;
    expect(p.type, 'status');
    expect(p['m'], 'all quiet here');
    expect(p['n'], isNull);
  });

  test('signed when a key is provided: sig verifies over reassembled packet',
      () {
    const head = 't:status f:X1TEST ts:2026-08-13_12:00:00';
    final d = BigInt.parse('1234567890abcdef1234567890abcdef', radix: 16);
    final words = List.generate(80, (i) => 'w$i').join(' ');
    final wires =
        XprsPublisher.instance.debugWires(head, words, signingKey: d);
    final parts = [for (final w in wires) XprsPacket.parse(w)!];
    final sig = parts.last['sig'];
    expect(sig, isNotNull);
    expect(sig!.length, 60); // base85 of a 48-byte short-Schnorr

    // The signature must cover the REASSEMBLED packet (9.1.1): rebuild it,
    // attach the sig, and verify against the x-only public key of [d].
    final joined =
        XprsPacket.parse('$head m:${parts.map((p) => p['m']).join(' ')}')!
            .with_('sig', sig);
    final q = (ECCurve_secp256k1().G * d)!;
    final xHex = q.x!.toBigInteger()!.toRadixString(16).padLeft(64, '0');
    final pub = Uint8List.fromList([
      for (var i = 0; i < 64; i += 2)
        int.parse(xHex.substring(i, i + 2), radix: 16)
    ]);
    expect(xprsVerify(joined, pub), XprsSigState.verified);
    // And it must NOT verify as a signature over any single part.
    final lastAlone = parts.last;
    expect(xprsVerify(lastAlone, pub), isNot(XprsSigState.verified));
  });
}

void _identityAndSlots() {
  // A station cannot check a single signature of ours until it has heard the
  // key our callsign signs with, and until then it meters us as a stranger:
  // two history replays an hour instead of six (section 31.2). The packet that
  // fixes that is section 9.3, and it MUST be self-signed — both station
  // firmwares drop one whose signature does not verify against the k: it
  // carries, so an unsigned announcement binds nothing anywhere.
  test('the identity announcement signs for the key it publishes', () {
    final d = BigInt.parse(
        '7b2c3d4e5f60718293a4b5c6d7e8f90112233445566778899aabbccddeeff001',
        radix: 16);
    final q = (ECCurve_secp256k1().G * d)!;
    final xHex = q.x!.toBigInteger()!.toRadixString(16).padLeft(64, '0');
    final pub = Uint8List.fromList([
      for (var i = 0; i < 64; i += 2)
        int.parse(xHex.substring(i, i + 2), radix: 16)
    ]);
    const npub =
        'npub1a67x63c0y4s79lwssfztkt9uryqlvmc2ylujaxdgfqjtu7vpc0xqtrdgfw';

    final wire = XprsPublisher.instance.debugIdentityWire(
        call: 'X1A67X', npub: npub, signingKey: d);
    expect(wire, isNotNull);

    final p = XprsPacket.parse(wire!)!;
    expect(p.type, 'identity');
    expect(p['f'], 'X1A67X');
    expect(p['k'], npub);
    expect(p.has('ts'), isTrue);
    expect(xprsVerify(p, pub), XprsSigState.verified);

    // 171 bytes in the spec, within the 250-byte packet of every transport
    // (XPRS.md 4). The name travels in the decoration, not here.
    expect(p.fits, isTrue);
    expect(wire.length, lessThanOrEqualTo(XprsPacket.maxBytes));
  });

  // Re-registering an advert key REPLACES that rotation entry. Every publish
  // used to share one key, so a sweep asking N stations back to back put only
  // the last ask on air and took the user's status with it.
  test('two asks to two stations occupy two advert slots', () async {
    final b = _FakeBearer('ble5', shortRange: true);
    XprsPublisher.instance.bearers = [b];

    await XprsPublisher.instance
        .publishWire('t:command f:X1SELF d:X3AAAA ts:x scope:local cmd:history');
    await XprsPublisher.instance
        .publishWire('t:command f:X1SELF d:X3BBBB ts:x scope:local cmd:history');

    expect(b.sent, hasLength(2));
    expect(b.slots, ['command:X3AAAA', 'command:X3BBBB']);
    expect(b.slots.toSet(), hasLength(2),
        reason: 'sharing one slot is what silently dropped every ask but one');
  });
}

// A caller-composed wire that outgrew one packet.
//
// `hal_xprs_send` refused these on the same line as a wire that did not parse,
// so a wapp with 300 bytes to say had no way to say it — which is one of the
// reasons a wapp kept a long-message transport of its own.
void _oversizeWires() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('publishWire: an oversize wire is split at spaces, not refused',
      () async {
    final ble = _FakeBearer('ble5', shortRange: true);
    XprsPublisher.instance.bearers = [ble];
    final words = List.generate(90, (i) => 'w$i').join(' ');
    final wire = 't:message f:X1TEST d:X1PEER '
        'ts:2026-09-02_12:00:00 m:$words';
    expect(XprsPacket.parse(wire)!.fits, isFalse,
        reason: 'the fixture has to be over the limit to test anything');

    await XprsPublisher.instance.publishWire(wire, verbatim: true);
    // verbatim relays somebody else's packet: in parts that rejoin into it,
    // under the identity it had (xprsPartsOf). Refused until 2026-12-23, so
    // long messages were relayed on no lane of single packets.
    expect(ble.sent.length, greaterThan(1));
    final table = XprsPartTable();
    XprsReassembled? whole;
    for (final w in ble.sent) {
      final q = XprsPacket.parse(w)!;
      expect(q.fits, isTrue);
      whole = table.offer(q, clear: q['m'] ?? '') ?? whole;
    }
    expect(xprsIdentifier(whole!.packet),
        xprsIdentifier(XprsPacket.parse(wire)!));
    ble.sent.clear();
    // One that cannot be cut without cutting a word is still refused: it
    // would not rejoin into the same packet.
    await XprsPublisher.instance.publishWire(
        't:message f:X1TEST d:X1PEER ts:2026-09-02_12:00:00 m:${'a' * 400}',
        verbatim: true);
    expect(ble.sent, isEmpty);

    await XprsPublisher.instance.publishWire(wire);
    expect(ble.sent.length, greaterThan(1));
    // Every part is a whole packet, carries n:i/total, and none exceeds the
    // limit that made the original too long.
    final bodies = <String>[];
    for (var i = 0; i < ble.sent.length; i++) {
      final p = XprsPacket.parse(ble.sent[i]);
      expect(p, isNotNull);
      expect(p!.fits, isTrue);
      expect(p['n'], '${i + 1}/${ble.sent.length}');
      expect(p['d'], 'X1PEER', reason: 'the envelope rides on every part');
      bodies.add(p['m'] ?? '');
    }
    expect(bodies.join(' '), words, reason: 'rejoins to the original body');
  });
  // A home text a few bytes under the limit unsigned went out whole with its
  // sig: and every lane refused it; the station kept nothing (2026-12-11).
  test('needsParts: a packet that fits only unsigned goes as parts when signed',
      () {
    String pad(int n) => List.filled(n, 'a').join();
    XprsPacket packet(int m) => XprsPacket.parse(
        't:blog f:X1TEST ts:2026-12-11_15:41:36 title:home m:${pad(m)}')!;
    // The longest body that still fits unsigned.
    var m = 1;
    while (packet(m + 1).fits) {
      m++;
    }
    final near = packet(m);
    expect(near.fits, isTrue);
    expect(XprsPublisher.needsParts(near, willSign: false), isFalse);
    expect(XprsPublisher.needsParts(near, willSign: true), isTrue,
        reason: 'its signature would put it over the limit');
    final short = packet(20);
    expect(XprsPublisher.needsParts(short, willSign: true), isFalse);
    expect(XprsPublisher.needsParts(packet(m + 1), willSign: false), isTrue);
  });
}


// Section 12.0's path choice, isolated from the radios: a lane whose route is
// PROVEN is never suppressed by one a peer only CLAIMS. These drive the pure
// decision directly, so no transport, GATT peer or monitor is needed.
void _pathChoice() {
  group('choosePreferredBearer (§12.0: proven beats claimed)', () {
    String? pick({
      bool session = false,
      bool net = false,
      Set<String> declared = const {},
    }) =>
        XprsPublisher.choosePreferredBearer(
            bleSessionProven: session, netProven: net, declaredLocal: declared);

    test('a live BLE session wins outright — fastest AND proven', () {
      // Same-desk phones: prove the short-range lane and it beats everything,
      // including a live internet route (no 18 hops to the same desk).
      expect(pick(session: true, net: true, declared: {'ble5'}), 'ble5');
      expect(pick(session: true), 'ble5');
    });

    test('a claimed local link does NOT suppress a proven internet route', () {
      // THE BUG: a phone on another network still advertises `link:ble` into
      // our ear (relayed, indistinguishable without via:). With a live rns
      // route and no session to prove the ble claim, fan out so reticulum — the
      // one path we can prove — gets its copy. This is the receipt case.
      expect(pick(net: true, declared: {'ble5'}), isNull);
      expect(pick(net: true, declared: {'lan'}), isNull);
      expect(pick(net: true, declared: {'lan', 'ble5'}), isNull);
    });

    test('a local mesh with no internet route uses the declared link', () {
      // An ESP32 or radio-only peer: the beacon `link:` is the best evidence
      // there is, ranked by bandwidth. Nothing to be suppressed by here.
      expect(pick(declared: {'ble5'}), 'ble5');
      expect(pick(declared: {'lan', 'ble5'}), 'lan');
      // lora is deliberately absent from the bandwidth ranking (its bearer
      // refuses sends until a radio ships), so a lora-only claim fans out — the
      // same as before this change.
      expect(pick(declared: {'lora'}), isNull);
    });

    test('a proven route and nothing local takes the internet lane', () {
      // A peer only the hubs can reach: pin reticulum rather than fan a
      // directed packet onto every radio.
      expect(pick(net: true), 'reticulum');
    });

    test('no evidence at all fans out', () {
      expect(pick(), isNull);
    });

    test('a declared bearer we do not rank is not chosen', () {
      // declaredLocal only ever carries lan/ble5/lora; anything else means the
      // caller mislabelled a lane, and pinning an unknown name would silence
      // the fan-out. Fall through instead.
      expect(pick(declared: {'espnow'}), isNull);
    });
  });
}

/// The identifier a status is known by, computed where it is composed.
///
/// A wapp draws its own post the moment the packet exists and keys the row on
/// this id; the copy that comes back — off the air, or out of the spool at the
/// next flush — must collapse onto the same row. That only holds if the sender
/// names the packet exactly as a receiver will, and a receiver names the
/// REJOINED packet (wapp_delivery `_whole`), never a part.
void _statusIdentity() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // A key so the test exercises the signed path both ways; the profile does
  // not exist in a unit test.
  final d = BigInt.parse(
      '0123456789012345678901234567890123456789012345678901234567890123',
      radix: 16);

  test('a status that fits is named by the packet that is aired', () {
    const head = 't:status f:X1TEST ts:2026-08-13_12:00:00';
    final built = XprsPublisher.instance
        .debugCompose(head, 'short enough for one packet', signingKey: d);
    expect(built.wires.length, 1);
    expect(built.whole, isNotNull);
    expect(xprsIdentifier(built.whole!),
        xprsIdentifier(XprsPacket.parse(built.wires.first)!),
        reason: 'one packet: the wire and the name are the same thing');
  });

  test('a split status is named by what its parts rejoin to (6.6, 9.1.1)', () {
    const head = 't:status f:X1TEST ts:2026-08-13_12:00:00';
    final words = List.generate(120, (i) => 'word$i').join(' ');
    final built = XprsPublisher.instance.debugCompose(head, words, signingKey: d);
    expect(built.wires.length, greaterThan(1));

    // Rejoin the way a receiver does: the m: values in order, no n:, the
    // signature from the last part.
    final parts = [for (final w in built.wires) XprsPacket.parse(w)!];
    final joined = parts.map((p) => p['m'] ?? '').join(' ');
    final last = parts.last;
    var whole = XprsPacket.parse('$head m:$joined')!;
    whole = whole.with_('sig', last['sig'] ?? '');

    expect(xprsIdentifier(built.whole!), xprsIdentifier(whole),
        reason: 'the sender names the packet the receiver will name, or the '
            'instant row and the copy off the air are two posts');
    expect(xprsIdentifier(built.whole!),
        isNot(xprsIdentifier(parts.first)),
        reason: 'and never a single part');
  });

  test('a reply carries r: and is a different packet from the same words', () {
    const head = 't:status f:X1TEST ts:2026-08-13_12:00:00';
    const withParent = '$head r:abc123';
    final a = XprsPublisher.instance.debugCompose(head, 'same words', signingKey: d);
    final b =
        XprsPublisher.instance.debugCompose(withParent, 'same words', signingKey: d);
    expect(b.whole!['r'], 'abc123');
    expect(xprsIdentifier(a.whole!), isNot(xprsIdentifier(b.whole!)));
  });
}

/// A station keeps its own publications and hands a COPY to the archivers its
/// operator chose (XPRS.md 12, 34.3, 12.3).
///
/// THE CORE does this, for every publication type and every wapp, and no wapp
/// is involved or told: where copies of a person's words are kept is a
/// transport-and-custody decision, and a wapp cannot know which archivers this
/// station named. The rule used to live in the status fan-out alone, so what
/// was deposited depended on which function happened to air the packet.
void _archiverDeposit() {
  TestWidgetsFlutterBinding.ensureInitialized();

  XprsPacket p(String wire) => XprsPacket.parse(wire)!;

  test('a publication is deposited; mail is not', () async {
    SharedPreferences.setMockInitialValues({
      'flutter.xprs.namedArchivers': ['X3ARC1', 'X3ARC2'],
    });
    PreferencesService.resetForTest();
    await PreferencesService.instance();
    final pub = XprsPublisher.instance;
    final sent = <String>[];
    pub.depositTo = (call, wire) => sent.add('$call|$wire');
    addTearDown(() => pub.depositTo = null);

    const status = 't:status f:X1TEST ts:2026-09-10_10:00:00 m:hello';
    pub.depositArchivers([status], what: 'status');
    expect(sent, [
      'X3ARC1|$status',
      'X3ARC2|$status',
    ], reason: 'one copy per archiver the operator chose (12, 34.3)');

    sent.clear();
    const react = 't:reaction f:X1TEST ts:2026-09-10_10:00:01 add:like r:abc123';
    pub.depositArchivers([react], what: 'reaction');
    expect(sent.length, 2,
        reason: "a reaction on somebody else's post is a publication too");

    sent.clear();
    pub.depositArchivers(
        ['t:message f:X1TEST d:X1FRND ts:2026-09-10_10:00:02 m:private'],
        what: 'message');
    expect(sent, isEmpty,
        reason: 'mail has a d: and its own custody path (12.7)');

    PreferencesService.resetForTest();
  });

  test('a mailbox declaration is handed to every archive it names (12.9.9)',
      () async {
    // publishMailboxDecl hands it on with depositArchivers: an archive
    // learns it was chosen, and who else holds the same person, from the
    // person, not hours later from gossip.
    SharedPreferences.setMockInitialValues({
      'flutter.xprs.namedArchivers': ['X3ARC1', 'X3ARC2'],
    });
    PreferencesService.resetForTest();
    await PreferencesService.instance();
    final pub = XprsPublisher.instance;
    final sent = <String>[];
    pub.depositTo = (call, wire) => sent.add(call);
    addTearDown(() => pub.depositTo = null);
    const decl =
        't:mailbox f:X1TEST ts:2026-12-19_10:00:00 hold:X3ARC1,X3ARC2 sig:x';
    expect(pub.depositArchivers([decl], what: 'mailbox'), 2);
    expect(sent, ['X3ARC1', 'X3ARC2']);
    PreferencesService.resetForTest();
  });

  test('the bytes behind our publication go to ONE archiver, once (archiver.md)', () async {
    SharedPreferences.setMockInitialValues({
      'flutter.xprs.namedArchivers': ['X3ARC1', 'X3ARC2'],
    });
    PreferencesService.resetForTest();
    await PreferencesService.instance();
    final self = XprsSelf.instance;
    final before = self.profile;
    self.profile = () => const IwiProfile(
        id: 'X1TEST', nickname: '', callsign: 'X1TEST',
        npub: 'npub1x', nsec: 'nsec1x', createdAt: 1);
    final pub = XprsPublisher.instance;
    final files = <String>[];
    var accept = false;
    pub.depositTo = (call, wire) {};
    pub.depositFileTo = (call, file) async {
      files.add('$call|$file');
      return accept;
    };
    addTearDown(() {
      pub.depositTo = null;
      pub.depositFileTo = null;
      self.profile = before;
    });
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));
    const ref = 'Uc3nRw8kFa5xPd1qGz7mYb0tJe6vHs2iLoA9XfCqK4E.png';
    const badge = 't:file f:X1TEST ts:2026-09-10_10:00:00 file:$ref size:640B m:badge';

    // Refused by the first: the next one is offered it; refused by all:
    // tried again on the next airing.
    pub.depositArchivers([badge], what: 'file');
    await settle();
    expect(files, ['X3ARC1|$ref', 'X3ARC2|$ref']);
    files.clear();
    accept = true;
    pub.depositArchivers([badge], what: 'file');
    await settle();
    expect(files, ['X3ARC1|$ref'],
        reason: 'one archiver takes it; the others copy it from there');

    // Taken: an event revised with the same picture sends nothing again.
    files.clear();
    pub.depositArchivers(
        ['t:event f:X1TEST ts:2026-09-10_11:00:00 title:fd file:$ref m:again'],
        what: 'event');
    await settle();
    expect(files, isEmpty, reason: 'already placed');

    // A visitor's packet this station deposits carries no bytes of ours;
    // mail and Local-room publications never reach an archiver, nor their
    // files.
    const other = 'Zc3nRw8kFa5xPd1qGz7mYb0tJe6vHs2iLoA9XfCqK4E.png';
    pub.depositArchivers([
      't:event f:X1OTHR ts:2026-09-10_12:00:02 title:y file:$other',
      't:result f:X1TEST d:X1FRND ts:2026-09-10_12:00:00 r:abc123 code:200 file:$other',
      't:event f:X1TEST ts:2026-09-10_12:00:01 scope:local title:x file:$other',
    ], what: 'result');
    await settle();
    expect(files, isEmpty);

    PreferencesService.resetForTest();
  });

  test('airing a status deposits the very wires that went on the air', () async {
    // The whole path a wapp's post takes through the core, minus the radio:
    // compose, fan out over the bearers, hand a copy to the archiver. The
    // wapp is not in it anywhere — it called hal_xprs_status and was handed an
    // identifier, and what happens to copies of its words is the core's.
    SharedPreferences.setMockInitialValues({
      'flutter.xprs.namedArchivers': ['X3ARC1'],
    });
    PreferencesService.resetForTest();
    await PreferencesService.instance();
    final pub = XprsPublisher.instance;
    final ble = _FakeBearer('ble5', shortRange: true);
    pub.bearers = [ble];
    final sent = <String>[];
    pub.depositTo = (call, wire) => sent.add('$call|$wire');
    addTearDown(() {
      pub.depositTo = null;
      pub.bearers = [];
    });

    final d = BigInt.parse(
        '0123456789012345678901234567890123456789012345678901234567890123',
        radix: 16);
    final wires = pub.debugWires(
        't:status f:X1TEST ts:2026-09-10_10:00:04', 'on the air', signingKey: d);
    await pub.airStatus(wires);

    expect(ble.sent, wires, reason: 'it went on the air');
    expect(sent, [for (final w in wires) 'X3ARC1|$w'],
        reason: 'and the same wires went to the archiver');
    PreferencesService.resetForTest();
  });

  test('with no archiver named, nothing is deposited', () async {
    SharedPreferences.setMockInitialValues({});
    PreferencesService.resetForTest();
    await PreferencesService.instance();
    final pub = XprsPublisher.instance;
    final sent = <String>[];
    pub.depositTo = (call, wire) => sent.add(call);
    addTearDown(() => pub.depositTo = null);
    pub.depositArchivers(
        ['t:status f:X1TEST ts:2026-09-10_10:00:03 m:alone'], what: 'status');
    expect(sent, isEmpty,
        reason: 'zero archivers is a valid, private configuration (12)');
    PreferencesService.resetForTest();
  });
}

// An archiver serving a history page re-airs other people's packets. Before
// this the bearer could not tell, so the Reticulum one handed each replayed
// message to the courier: an archiver parked, re-aired and re-filed as its own
// correspondence that was delivered months ago (2026-09-16).
void _replayIsNotOurs() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a verbatim wire reaches the bearer marked as somebody else\'s', () async {
    final ble = _FakeBearer('ble5', shortRange: true);
    XprsPublisher.instance.bearers = [ble];
    const wire = 't:message f:X1UDP4 d:X1WATT ts:2026-09-15_20:51:51 m:hello';

    await XprsPublisher.instance.publishWire(wire, verbatim: true);
    expect(ble.sent, hasLength(1));
    expect(ble.verbatims.single, isTrue);

    await XprsPublisher.instance.publishWire(wire);
    expect(ble.verbatims.last, isFalse,
        reason: 'our own wire is ours to carry and to deposit');
  });
}

