/*
 * Hello world with a bot, through a station (XPRS.md 3.3, 12.7, 12.8.1).
 *
 * A person writes to a bot that lives on somebody else's phone. The two
 * phones are never awake at the same moment; a station is always there.
 * The message goes to the station, the station hands it to the phone when
 * it comes back, the bot there reads it and answers, the answer goes to the
 * station and from there to the person.
 *
 * The bench is test/support/mail_relay_sim.dart: the real receive funnel,
 * the real custody store, the real mailbox logic and the real bot gate
 * (XprsBots), one station at a time. What the bot DOES is the wapp's
 * (apps/bots, tested there); here it is one line: "hello" -> "hello world".
 */
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hex/hex.dart';
import 'package:xprs/services/mesh/mesh_store.dart';
import 'package:xprs/services/xprs/xprs_archive.dart';
import 'package:xprs/services/xprs/xprs_mailbox.dart';
import 'package:xprs/services/xprs/xprs_packet.dart';
import 'package:xprs/services/xprs/xprs_sig.dart';
import 'package:xprs/util/nostr_key_generator.dart';
import 'package:xprs_core/src/services/xprs/xprs_bots.dart';

import 'support/mail_relay_sim.dart';

// One clock for the whole run, taken when it starts. It used to be a fixed
// 2026-11-28 12:00 for the bot while the station read the real clock, so from
// 72 hours later the bot's answer was "from the future" to the station and
// was not held: the test went red at 13:00 UTC on 1 December, whatever the
// code.
final DateTime _start = DateTime.now().toUtc();
String _two(int n) => n.toString().padLeft(2, '0');
final String _ts = '${_start.year}-${_two(_start.month)}-${_two(_start.day)}_'
    '${_two(_start.hour)}:${_two(_start.minute)}:${_two(_start.second)}';

void main() {
  late MailRelaySim sim;
  late SimStation me, station, host;
  Map<String, dynamic>? stored; // the host phone's bots.json
  final bots = XprsBots.instance;
  final seen = <Map<String, dynamic>>[];
  final receipts = <String>[];

  /// Run [body] as the phone that hosts the bot: its bots are loaded and
  /// what they say travels as the publisher would send it.
  Future<T> asHost<T>(Future<T> Function() body) => sim.as(host, () async {
        bots
          ..resetForTest()
          ..read = (() async => stored)
          ..write = ((d) async => stored = jsonDecode(jsonEncode(d)))
          ..keyOf = sim.keyOf
          ..owners = (() => [host.call])
          ..holds = (() => host.archivers)
          ..handTo = ((call, wire) async => sim.air.sendTo(call, wire))
          ..receiptHolders = ((source, bot) =>
              XprsMailbox.instance.receiptFanout(source, selfBase: bot))
          ..bind = null
          ..lx = null
          ..nowMs = (() => _start.millisecondsSinceEpoch)
          // What the publisher does with a bot's wire: sign it with the
          // bot's key, send it to whoever it names (or to everybody), and
          // leave a copy with the host's stations when nobody answered.
          ..air = ((wire) async {
            var p = XprsPacket.parse(wire)!;
            if (!p.has('sig')) {
              p = xprsSign(p, bots.scalarFor(p['f'] ?? '')!);
            }
            final signed = p.encode();
            final to = (p['d'] ?? '').toUpperCase();
            if (to.isEmpty) {
              sim.air.broadcast(host.call, signed);
              return;
            }
            if (p.type == 'receipt') receipts.add(signed);
            final got = sim.air.sendTo(to, signed);
            if (!got && p.type == 'message') {
              XprsMailbox.instance.alsoOurs = bots.runs;
              final keep = XprsMailbox.instance.selfCallsign;
              // The deposit names the bot as the author it is.
              XprsMailbox.instance.selfCallsign = () => p['f']!;
              await XprsMailbox.instance.depositIfUnanswered(signed);
              XprsMailbox.instance.selfCallsign = keep;
            }
          })
          // The wapp's whole behaviour, for this test.
          ..publish = ((topic, json) {
            if (topic != XprsBots.topic) return 0;
            final row = jsonDecode(json) as Map<String, dynamic>;
            seen.add(row);
            if (row['type'] == 'message' && row['text'] == 'hello') {
              bots.say('t:message f:${row['bot']} d:${row['from']} '
                  'r:${row['id']} m:hello world');
            }
            return 1;
          });
        await bots.ensure(reload: true);
        try {
          return await body();
        } finally {
          bots.resetForTest();
        }
      });

  setUp(() {
    XprsMailboxCounters.debugReset();
    stored = null;
    seen.clear();
    receipts.clear();
    sim = MailRelaySim.build(['X1AAAA', 'X3ARCH', 'X1BBBB']);
    me = sim['X1AAAA'];
    station = sim['X3ARCH'];
    host = sim['X1BBBB'];
    me.archivers = [station.call];
    host.archivers = [station.call];
  });

  tearDown(() {
    bots.resetForTest();
    sim.dispose();
  });

  test('hello world: me -> station -> the phone with the bot -> station -> me',
      () async {
    // ── The owner creates the bot on their phone and starts it. It says who
    //    it is and that its mail is kept at the station, to everybody and
    //    to the station itself.
    late String bot;
    await asHost(() async {
      final b = (await bots.create(nick: 'hello'))!;
      bot = b.callsign;
      expect(bot, startsWith('X2'));
      sim.air.hostedAt[bot] = host.call;
      sim.extraKeys[bot] = Uint8List.fromList(
          HEX.decode(NostrKeyGenerator.getPublicKeyHex(b.npub)!));
      await bots.update(bot, on: true);
    });
    await sim.as(station, () async {
      sim.drain(station);
      expect(XprsArchive.instance.holdersFor(bot), [station.call],
          reason: 'the station knows it keeps the bot\'s mail (9.12)');
    });

    // ── I say where my own mail is kept, then write to the bot while its
    //    phone is asleep. Nothing reaches it; a copy is left at my station.
    host.online = false;
    late String hello;
    await sim.as(me, () async {
      sim.drain(me);
      await XprsMailbox.instance.declare();
      hello = await sim.send(me, 't:message f:X1AAAA d:$bot ts:$_ts m:hello');
      expect(await XprsMailbox.instance.depositIfUnanswered(hello), 1);
    });
    expect(seen, isEmpty);

    // ── The station takes it and holds it for the bot.
    await sim.as(station, () async {
      sim.drain(station);
      expect(MeshStore.instance.heldWiresFor(bot), hasLength(1),
          reason: 'held for the bot, like anybody\'s mail');
    });

    // ── I go away. The phone with the bot comes back; the station sees a
    //    path to it and hands the message over (12.8.1).
    me.online = false;
    host.online = true;
    await sim.as(station, () async {
      expect(await XprsMailbox.instance.sweepHeld(), 1);
    });

    // ── On the phone the message is the bot's, not the person's: the bot
    //    reads it, acknowledges it, and answers. I am away, so the answer
    //    is left at the station.
    await asHost(() async {
      sim.drain(host);
      expect(host.delivered, isEmpty,
          reason: 'never shown to the person as their own mail');
      expect(seen.single['text'], 'hello');
      expect(seen.single['from'], 'X1AAAA');
      expect(seen.single['sig'], 'verified');
      expect(receipts, hasLength(1), reason: 'the bot acknowledged it');
      expect(MeshStore.instance.countPending(), 0,
          reason: 'the phone does not carry its own bot\'s mail onward');
    });

    // ── The station hears the receipt and lets go of my message; it now
    //    holds the bot's answer for me.
    await sim.as(station, () async {
      sim.drain(station);
      expect(MeshStore.instance.heldWiresFor(bot), isEmpty,
          reason: 'the receipt released it');
      // Two packets wait for me: the answer, and the bot's receipt for my
      // message (a receipt is mail too, 12.8.3).
      final mine = MeshStore.instance.heldWiresFor('X1AAAA');
      expect(mine.where((w) => w.contains('m:hello world')), hasLength(1));
      expect(mine.where((w) => w.startsWith('t:receipt')), hasLength(1));
    });

    // ── The phone with the bot goes away again, I come back, and the
    //    station hands me the answer.
    host.online = false;
    me.online = true;
    await sim.as(station, () async {
      expect(await XprsMailbox.instance.sweepHeld(), 2);
    });
    await sim.as(me, () async {
      sim.drain(me);
      expect(me.delivered, hasLength(1));
      final got = me.delivered.single;
      expect(got['m'], 'hello world');
      expect(got['f'], bot, reason: 'it says it is the bot');
      expect(got['r'], isNotNull, reason: 'a reply to my message');
      expect(xprsVerify(got, sim.keyOf(bot)), XprsSigState.verified,
          reason: 'signed with the bot\'s own key');
    });
  });
}
