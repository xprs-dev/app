/*
 * The core routes; the wapp subscribes. Nothing pulls from a shared pool.
 *
 * What this replaces: `_lxmfInbox` was one flat list of human correspondence
 * with no recipient test on it, handed through `hal_lxmf_recv` to whichever
 * wapp asked. "This belongs to chat" was decided nowhere in the core -- chat
 * was simply the only wapp that called it. Any wapp that added the import
 * would have received every private message on the device and could have
 * raised its own notifications for them, because the engine offers every HAL
 * import to every module and swallows the failure when it is not declared.
 *
 * Fine while every wapp is ours; not fine the moment a stranger's wapp can be
 * installed. So: the core picks a topic, publishes once, and the broker
 * delivers only to engines that asked for it.
 */
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hex/hex.dart';
import 'package:xprs/services/receive/packet_gateway.dart';
import 'package:xprs/services/receive/wapp_delivery.dart';
import 'package:xprs/wapp/wapp_engine.dart';
import 'package:xprs/services/xprs/xprs_archive.dart';
import 'package:xprs/services/xprs/xprs_groups.dart';
import 'package:xprs/services/xprs/xprs_id.dart';
import 'package:xprs/services/xprs/xprs_packet.dart';
import 'package:xprs/services/xprs/xprs_sig.dart';
import 'package:xprs/util/nostr_crypto.dart';
import 'package:xprs/wapp/wapp_event_broker.dart';

import 'support/founded_group.dart';

void main() {
  _outboxHookContract();
  late WappEventBroker bus;

  setUp(() {
    bus = WappEventBroker.instance;
    for (final id in bus.registeredEngines().toList()) {
      bus.unregisterEngine(id);
    }
    WappDelivery.debugReset();
  });

  // A wapp that already reads rows out of `hal_xprs_history` — which carry
  // `wire` — should be able to hand a LIVE packet to the same parser. Two
  // parsers for one format is how a feed comes to render a packet differently
  // depending on which way it arrived, and Social had exactly that: the spool
  // door and the live door disagreed about a field and the live post was
  // dropped as malformed.
  test('the row carries the packet parsed, like a history row', () {
    bus.registerEngine('feed');
    bus.subscribe('feed', rxTopicFor('status'));
    const wire = 't:status f:X1QZ3N ts:2026-09-03_11:04:00 m:hello';
    WappDelivery.instance
        .deliverPacket(XprsPacket.parse(wire)!, bearer: 'lan', forUs: false);
    final row = jsonDecode(bus.recv('feed')!.data) as Map<String, dynamic>;
    expect(row['packet'], XprsPacket.parse(wire)!.toJson());
    expect(row.containsKey('wire'), isFalse,
        reason: 'a wapp never reads the wire text (one codec, in the core)');
    // The packet's keys share names with the row's (`sig` the signature vs
    // the row's verdict, `ts`, `via`, `scope`): wapps that read the row's
    // own keys by scanning the JSON must meet those first. Devices dropped
    // every station answer as unverified while `packet` came first.
    expect(row.keys.last, 'packet');
    expect(row['id'], xprsIdentifier(XprsPacket.parse(wire)!),
        reason: 'and is named the same way both doors name it');
  });

  // §13.11 decides which room a broadcast lands in, and three of its four
  // spellings mean the same thing. A wapp reading `scope:` out of `fields`
  // gets the ABSENT case wrong on its first try, and the Local room would then
  // quietly show the world's traffic.
  test('the row states the scope, normalised', () {
    bus.registerEngine('chat');
    bus.subscribe('chat', rxTopicFor('message'));

    Map<String, dynamic> deliver(String wire) {
      final p = XprsPacket.parse(wire)!;
      WappDelivery.instance.deliverPacket(p, bearer: 'ble', forUs: false);
      return jsonDecode(bus.recv('chat')!.data) as Map<String, dynamic>;
    }

    const head = 't:message f:X1QZ3N ts:2026-09-03_11:04:00';
    expect(deliver('$head m:goes anywhere')['scope'], 'global',
        reason: 'absent scope: IS global — the case a wapp gets wrong');
    expect(deliver('$head scope:local m:the room')['scope'], 'local');
    expect(deliver('$head scope:PT m:this country')['scope'], 'country');
  });

  // §9.2: the lock on a 1:1 bubble is the wire's verdict. A decoded message
  // arrives AFTER the core opened it, so the core has to say it was sealed: the
  // wapp read `sealed` off this row and, finding none, drew every incoming 1:1
  // as clear text (bench 2026-10-14, desktop to phone).
  test('a decoded message states whether it arrived sealed (9.2)', () {
    bus.registerEngine('chat');
    bus.subscribe('chat', rxTopicFor('message'));
    Map<String, dynamic> decoded({required bool sealed}) {
      WappDelivery.instance.deliverMessage(
          call: 'X1QZ3N', content: 'hello', bearer: 'lan', sealed: sealed);
      return jsonDecode(bus.recv('chat')!.data) as Map<String, dynamic>;
    }

    expect(decoded(sealed: true)['sealed'], true);
    expect(decoded(sealed: false)['sealed'], false);
  });

  // §9.2.1: the row flags obfuscated content from the PRESENCE of an `xr:`
  // field (bars in the text are not the marker), and it does so whatever
  // bearer carried the packet — a redacted group/Local post travels over BLE,
  // LoRa, LAN or Reticulum alike, so the flag must not depend on the lane.
  test('the row flags obfuscated content from xr:, on any bearer (9.2.1)', () {
    bus.registerEngine('chat');
    bus.subscribe('chat', rxTopicFor('message'));

    Map<String, dynamic> deliver(String wire, String bearer) {
      WappDelivery.instance
          .deliverPacket(XprsPacket.parse(wire)!, bearer: bearer, forUs: false);
      return jsonDecode(bus.recv('chat')!.data) as Map<String, dynamic>;
    }

    const xr = 'xr:AAECAwQFBgcICQoL5tqwc_xiDDNhLVD9YLDyKZnrvw';
    const head = 't:message f:X1QZ3N ts:2026-09-03_11:04:00 scope:local';
    // Heard over BLE.
    expect(deliver('$head $xr m:meet ███ at █████', 'ble')['obfuscated'], true);
    // The identical wire over the internet lane — the bearer must not matter.
    expect(deliver('$head $xr m:meet ███ at █████', 'rns')['obfuscated'], true);
    // A plain message is not flagged.
    expect(deliver('$head m:in the clear', 'lan')['obfuscated'], false);

    // THE OTHER DOOR, which is where this went wrong: a 1:1 and a closed-group
    // post reach a wapp already decoded (deliverMessage), not as a packet, and
    // that row did not carry the flag at all. The same redacted message was
    // therefore tappable in the Local room and DEAD in a 1:1 -- bars on screen
    // that nothing could ever open. Both shapes state it or neither is trusted.
    Map<String, dynamic> decoded({required bool obf}) {
      WappDelivery.instance.deliverMessage(
          call: 'X1QZ3N',
          content: 'meet ███ at █████',
          bearer: 'ble',
          obfuscated: obf);
      return jsonDecode(bus.recv('chat')!.data) as Map<String, dynamic>;
    }

    expect(decoded(obf: true)['obfuscated'], true);
    // A message with no packet behind it (a foreign LXMF one) has no `xr:`.
    expect(decoded(obf: false)['obfuscated'], false);
  });

  // Section 26.7 at the RECEIVE door: a closed-group post from a proven
  // non-member is not handed to any wapp, a member's is, and a group whose
  // roster cannot be verified fails OPEN. Decided here, once, for every
  // bearer — no wapp has to know what a roster is.
  test('a closed-group post is handed on only from a member (26.7, at the door)',
      () {
    bus.registerEngine('chat');
    bus.subscribe('chat', rxTopicFor('message'));
    final m = XprsGroups.instance;
    m.clear();
    final keys = <String, ({BigInt d, Uint8List pub})>{};
    ({BigInt d, Uint8List pub}) keyFor(String c) => keys.putIfAbsent(c, () {
          final kp = NostrCrypto.generateKeyPair();
          var d = BigInt.zero;
          for (final b in HEX.decode(kp.privateKeyHex)) {
            d = (d << 8) | BigInt.from(b);
          }
          return (
            d: d,
            pub: Uint8List.fromList(HEX.decode(kp.publicKeyHex)),
          );
        });
    final adm = TestPerson('X1ADMN');
    m.keyResolver = (c) => c == adm.call ? adm.pub : keys[c]?.pub;
    final group = TestGroup.found(adm,
        nowMs: DateTime.parse('2026-08-01T00:00:00Z').millisecondsSinceEpoch);
    final g = group.call;
    final grant = group.act('grant:X1RD89', '2026-08-08_10:00:00');
    m.offer(grant);
    m.offer(xprsSign(
        XprsPacket.parse('t:moderate f:X1RD89 d:$g ts:2026-08-08_11:00:00 '
            'r:${xprsIdentifier(grant)} accept:member')!,
        keyFor('X1RD89').d));
    keyFor('X1PZ4Q'); // a stranger: known key, no grant

    int deliver(String wire) => WappDelivery.instance
        .deliverPacket(XprsPacket.parse(wire)!, bearer: 'lan', forUs: false);
    const ts = 'ts:2026-08-08_12:00:00';
    expect(deliver('t:message f:X1RD89 d:$g $ts m:from a member'), 1);
    expect(deliver('t:message f:X1PZ4Q d:$g $ts m:from a stranger'), 0,
        reason: 'a proven non-member is stopped at the door');
    expect(WappDelivery.refusedGroupAuthor, 1);
    // A group we hold no record of: nothing to verify against, fails open.
    expect(deliver('t:message f:X1PZ4Q d:X5ZZZZ $ts m:unverifiable'), 1);
    // A reaction to a group post: same door (6.5).
    bus.subscribe('chat', rxTopicFor('reaction'));
    expect(deliver('t:reaction f:X1PZ4Q d:$g $ts r:abc123 add:like'), 0,
        reason: 'a stranger\'s heart is not counted');
    expect(deliver('t:reaction f:X1RD89 d:$g $ts r:abc123 add:like'), 1);
    // The same rule on the content lane.
    expect(
        WappDelivery.instance.deliverMessage(
            from: 'x', call: 'X1PZ4Q', content: 'psst', title: '#$g'),
        XprsDelivery.refused);
    expect(
        WappDelivery.instance.deliverMessage(
            from: 'x', call: 'X1RD89', content: 'hi', title: '#$g'),
        XprsDelivery.delivered);
    m.clear();
  });

  test('only a subscriber is told, and it is told once', () {
    bus.registerEngine('chat');
    bus.registerEngine('nosy');
    bus.subscribe('chat', rxTopicFor('message'));
    // `nosy` subscribes to something else entirely.
    bus.subscribe('nosy', rxTopicFor('status'));

    final n = WappDelivery.instance
        .deliverMessage(from: 'X1QZ3N', content: 'hello');

    expect(n, XprsDelivery.delivered,
        reason: 'exactly one engine asked for this topic');
    expect(bus.queueDepth('chat'), 1);
    expect(bus.queueDepth('nosy'), 0,
        reason: 'a wapp that did not subscribe is not told');

    final ev = bus.recv('chat')!;
    expect(ev.topic, rxTopicFor('message'));
    expect(jsonDecode(ev.data)['content'], 'hello');
  });

  // A command signed TO us by a station whose key we have never heard: the
  // wapp can only say "I cannot tell who you are", so the core asks that
  // station for its binding at once and the re-aired copy arrives checkable.
  test('a signed packet for us from an unknown key asks for that key', () {
    bus.registerEngine('checkin');
    bus.subscribe('checkin', rxTopicFor('command'));
    XprsArchive.instance.keyResolver = (_) => null;
    final asked = <String>[];
    WappDelivery.onUnknownSigner = asked.add;
    const wire = 't:command f:X1CHSR-2 d:X3STN1 ts:2026-08-17_09:46:40 '
        'cmd:checkin scope:local sig:abcdefghij';
    WappDelivery.instance
        .deliverPacket(XprsPacket.parse(wire)!, bearer: 'lan', forUs: true);
    final row = jsonDecode(bus.recv('checkin')!.data) as Map<String, dynamic>;
    expect(row['sig'], XprsSigState.unverified.name);
    expect(asked, ['X1CHSR'], reason: 'the person, not the device');
    WappDelivery.instance
        .deliverPacket(XprsPacket.parse(wire)!, bearer: 'lan', forUs: false);
    expect(asked, hasLength(1), reason: 'somebody else\'s mail is not our question');
    const unsigned = 't:command f:X1CHSR d:X3STN1 ts:2026-08-17_09:46:41 cmd:checkin';
    WappDelivery.instance
        .deliverPacket(XprsPacket.parse(unsigned)!, bearer: 'lan', forUs: true);
    expect(asked, hasLength(1), reason: 'an unsigned packet has no key to find');
  });

  test('a packet is published on its own type, with its provenance', () {
    // XPRS.md 4.2 gives thirty types; the bus uses them directly rather than
    // inventing coarse buckets a wapp would have to filter again.
    bus.registerEngine('feed');
    bus.subscribe('feed', rxTopicFor('status'));
    bus.registerEngine('chat');
    bus.subscribe('chat', rxTopicFor('message'));

    final p = XprsPacket.parse(
        't:status f:X1QZ3N ts:2026-09-02_10:00:00 link:ble m:on the hill')!;
    WappDelivery.instance
        .deliverPacket(p, bearer: 'ble', rssi: -61, forUs: false);

    expect(bus.queueDepth('chat'), 0, reason: 'a status is not a message');
    final row = jsonDecode(bus.recv('feed')!.data) as Map<String, dynamic>;
    expect(row['type'], 'status');
    expect(row['from'], 'X1QZ3N');
    // Provenance a wapp legitimately needs: who, how it reached us, how far.
    expect(row['bearer'], 'ble');
    expect(row['rssi'], -61);
    expect(row['link'], 'ble');
    expect(row['id'], isNotEmpty, reason: 'section 5 identifier, for dedup');
    // Every field, parsed by the core, so a wapp reads a type it never
    // parses itself.
    expect(row['packet']['m'], 'on the hill');
  });

  test('a packet reaches a subscriber on EVERY link, Reticulum included', () {
    // Reticulum is how two of our stations talk over the internet: an XPRS
    // wire travels inside an LXMF message and the router hands it to the
    // funnel. For XPRS it is a link like BLE or LAN.
    //
    // It was not treated like one. `receive` published every heard packet on
    // its type topic and `receiveInternet` published nothing, so a wapp
    // subscribed to xprs.message got everything off BLE and LAN and silently
    // missed every message that came over the internet.
    XprsArchive.instance.selfCallsign = 'X1SELF';
    bus.registerEngine('chat');
    bus.subscribe('chat', rxTopicFor('message'));

    const wire = 't:message f:X1QZ3N d:X1RD89 ts:2026-09-02_10:00:00 m:hello';
    final bytes = Uint8List.fromList(utf8.encode(wire));

    PacketGateway.instance
        .receive(bytes, bearer: 'ble', lane: RxLane.advert, rssi: -55);
    PacketGateway.instance
        .receive(bytes, bearer: 'lan', lane: RxLane.advert);
    PacketGateway.instance.receiveInternet('hub', bytes);

    expect(bus.queueDepth('chat'), 3,
        reason: 'one delivery per link, Reticulum included');
    final bearers = <String>[];
    for (var i = 0; i < 3; i++) {
      bearers.add(jsonDecode(bus.recv('chat')!.data)['bearer'] as String);
    }
    expect(bearers, ['ble', 'lan', 'rns'],
        reason: 'and each says which link carried it');
  });

  test('an unknown type is published under its own name, not dropped', () {
    // 4.2: "An unknown type is ignored. It is never an error." A wapp written
    // for a type this build has never heard of works the day a peer sends it.
    bus.registerEngine('future');
    bus.subscribe('future', rxTopicFor('telemetry'));
    final p = XprsPacket.parse('t:telemetry f:X1QZ3N ts:2026-09-02_10:00:00 m:9')!;
    WappDelivery.instance
        .deliverPacket(p, bearer: 'lan', forUs: false);
    expect(bus.queueDepth('future'), 1);
  });

  test('a delivery nobody asked for is counted, not silently dropped', () {
    bus.registerEngine('chat'); // registered, but subscribed to nothing
    final n = WappDelivery.instance
        .deliverMessage(from: 'X1QZ3N', content: 'hello');
    expect(n, XprsDelivery.noSubscriber);
    expect(WappDelivery.noSubscriber, 1,
        reason: 'the old pull model made this state invisible');
    expect(n.ok, isFalse,
        reason: 'the caller must be able to tell this from a delivery: it is '
            'what stops a message being marked delivered and acked to the '
            'sender when nobody heard it');
  });

  test('the event is queued for the subscriber to read', () {
    // Delivery calls the engine (see WappEventBroker.publish); the queue is
    // what the wapp reads with hal_event_recv once it is in
    // module_handle_event. No engine is registered in this test, so only the
    // queue side is exercised here.
    bus.registerEngine('chat');
    bus.subscribe('chat', rxTopicFor('message'));
    WappDelivery.instance.deliverMessage(from: 'X1A', content: 'a');
    WappDelivery.instance.deliverMessage(from: 'X1A', content: 'b');
    expect(bus.queueDepth('chat'), 2);
    expect(jsonDecode(bus.recv('chat')!.data)['content'], 'a');
  });
  // ── Section 6.6: a part is not a message ───────────────────────────────
  //
  // A long message is aired as up to nine packets that each carry n:i/total
  // and the full envelope. Every part is a t:message, so every part used to be
  // published as a message of its own — and the chat wapp, correctly, dropped
  // anything carrying n:. A long post in the Local room therefore rendered
  // NOWHERE. The courier had joined the directed path for a while; nothing
  // joined the undirected one, which is the path a broadcast takes.

  test('a split broadcast arrives once, whole, and never as a fragment', () {
    bus.registerEngine('chat');
    bus.subscribe('chat', rxTopicFor('message'));

    const head = 't:message f:X3WWAJ ts:2026-09-03_12:00:00 scope:local';
    WappDelivery.instance.deliverPacket(
        XprsPacket.parse('$head n:1/3 m:the quick')!,
        bearer: 'ble', forUs: false);
    expect(bus.queueDepth('chat'), 0, reason: 'a partial message is not shown');
    WappDelivery.instance.deliverPacket(
        XprsPacket.parse('$head n:3/3 m:the lazy dog')!,
        bearer: 'ble', forUs: false);
    expect(bus.queueDepth('chat'), 0, reason: 'still short, and still silent');

    // Out of order on purpose: 6.6 says parts may arrive in any order.
    WappDelivery.instance.deliverPacket(
        XprsPacket.parse('$head n:2/3 m:brown fox')!,
        bearer: 'ble', forUs: false);

    expect(bus.queueDepth('chat'), 1, reason: 'one message, not three');
    final row = jsonDecode(bus.recv('chat')!.data) as Map<String, dynamic>;
    expect(row['packet']['m'], 'the quick brown fox the lazy dog',
        reason: 'joined in order, one space between parts');
    expect((row['packet'] as Map).containsKey('n'), isFalse,
        reason: 'the reassembled packet carries no n:');
    expect(row['scope'], 'local');
    expect(WappDelivery.partsJoined, 1);
  });

  test('a repeated part does not complete a set', () {
    bus.registerEngine('chat');
    bus.subscribe('chat', rxTopicFor('message'));
    const head = 't:message f:X3WWAJ ts:2026-09-03_12:05:00 scope:local';
    for (var i = 0; i < 3; i++) {
      WappDelivery.instance.deliverPacket(
          XprsPacket.parse('$head n:1/2 m:only this one')!,
          bearer: 'ble', forUs: false);
    }
    expect(bus.queueDepth('chat'), 0,
        reason: 'the same part three times is still one part');
  });

  test('an unsplit message is untouched by the part table', () {
    bus.registerEngine('chat');
    bus.subscribe('chat', rxTopicFor('message'));
    WappDelivery.instance.deliverPacket(
        XprsPacket.parse(
            't:message f:X3WWAJ ts:2026-09-03_12:10:00 scope:local m:short')!,
        bearer: 'ble', forUs: false);
    expect(bus.queueDepth('chat'), 1);
    expect(WappDelivery.partsHeld, 0);
    expect(WappDelivery.partsJoined, 0);
  });

}

/// A wapp woken by a core event writes outside any tick, and something has to
/// read what it wrote.
///
/// The broker calls `handleEvent()` on the engine directly. A page drains
/// through `WappEngine.onOutbox`; the headless runner used to drain only in
/// `onTick`, and an event-driven wapp has no tick — `module_tick_interval_ms()`
/// returns 0, which is exactly the shape CoreState was built for. The Social
/// wapp's reply notification was therefore written into an outbox nobody would
/// ever read, on the very device (a phone with the page closed) where a
/// notification is the whole point.
void _outboxHookContract() {
  test('the outbox hook fires when the wapp writes, not when it is polled', () {
    final engine = WappEngine(headless: true);
    var fired = 0;
    engine.onOutbox = () => fired++;
    // No wasm here: the contract under test is that whatever puts a message in
    // the outbox tells the owner, so a headless owner can drain immediately.
    engine.debugEmit('{"type":"notify","body":"somebody replied"}');
    expect(fired, 1);
    expect(engine.drainOutbox(), ['{"type":"notify","body":"somebody replied"}']);
  });
}
