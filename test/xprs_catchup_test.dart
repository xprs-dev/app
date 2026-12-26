// The catch-up poller against section 12.10.1.
//
// The behaviours that had to be wrong for a station's held mail to never
// arrive, each of which cost a real replay:
//   * asking at all when the station's beacon says nothing changed — a replay
//     is metered (six an hour known, two a stranger, section 31.2), so an ask
//     that can only be answered "nothing" is the one thing this must not spend;
//   * asking without `only:`, so the twelve-record page came back full of the
//     `t:observation` beacons the archive also keeps and the messages were
//     below the fold;
//   * treating `code:206` as "window done" and advancing the watermark past
//     everything the station could not fit, permanently.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:xprs/services/preferences_service.dart';
import 'package:xprs/services/xprs/xprs_archive.dart';
import 'package:xprs/services/xprs/xprs_catchup.dart';
import 'package:xprs/services/xprs/xprs_vocab.dart';
import 'package:xprs/services/xprs/xprs_publisher.dart';
import 'package:xprs/services/xprs/xprs_monitor.dart';
import 'package:xprs/services/xprs/xprs_id.dart';
import 'package:xprs/services/xprs/xprs_packet.dart';
import 'dart:typed_data';
import 'package:hex/hex.dart';
import 'package:xprs/services/xprs/xprs_groups.dart';
import 'package:xprs_core/src/platform/core_host.dart';
import 'package:xprs_core/src/services/xprs/xprs_group_index.dart';
import 'package:xprs_core/src/services/xprs/xprs_own_devices.dart';
import 'package:xprs/services/xprs/xprs_sig.dart';
import 'package:xprs/util/nostr_crypto.dart';

import 'support/founded_group.dart';

/// A short-range bearer that is up. Without one the poller correctly refuses
/// to ask anything at all, and every test below would pass for the wrong
/// reason.
class _UpBearer implements XprsBearer {
  @override
  String get name => 'fake';
  @override
  String get archiveBearer => 'ble';
  @override
  bool get shortRange => true;
  @override
  Future<bool> get active async => true;
  @override
  Future<XprsSendResult> send(String wire,
          {required int part, String slot = 'status', Duration? ttl, bool datagram = false, bool verbatim = false}) async =>
      XprsSendResult.sent;
}

const _self = 'X1SELF';
const _station = 'X3WWAJ';

/// A beacon from [_station] claiming an archive of [count] records.
void _beacon(int nowMs, {required int count, int? mail}) {
  final m = mail == null ? '' : ' mail:$mail';
  final p = XprsPacket.parse(
      't:observation f:$_station link:ble peers:1 serve:archive count:$count$m');
  XprsMonitor.instance
      .offer(p!, bearer: 'ble', selfCallsign: _self, rssi: -50, nowMs: nowMs);
}

/// A packet of a history page arriving through the receive door: the
/// original, verbatim, no via:.
void _replay(String from, int tsMs, {String to = _self, String extra = ''}) =>
    XprsCatchup.instance.noteHeard(XprsPacket.parse(
        't:message f:$from d:$to ts:${xprsNowTs(tsMs)}$extra m:x')!);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> aired;
  var now = DateTime.utc(2026, 8, 21, 12).millisecondsSinceEpoch;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await PreferencesService.instance();
    final prefs = PreferencesService.instanceSync!;
    prefs.xprsCatchupMinutes = 1;
    // The ordinary floor is section 12.10.1's ten minutes whatever this knob
    // says (it may only slow polling down), so the clock steps below are a
    // period apart in the cadence that actually applies.
    // Non-zero, or the first tick just plants the mark and returns.
    prefs.xprsCatchupWatermark = now ~/ 1000 - 3600;
    // The one-time week back (rooms now served) is its own test below.
    prefs.xprsCatchupRoomsAsked = true;

    aired = [];
    final c = XprsCatchup.instance;
    c.nowMs = () => now;
    c.sendOverride = (wire) async {
      aired.add(wire);
      return {'ble5': 'sent'};
    };
    XprsPublisher.instance.bearers = [_UpBearer()];
    c.debugReset();
    c.messagesHeldOverride = null;
    // hub1's directory is asked whatever else is (6.4.2); these tests count
    // the asks the rest of the sweep makes.
    c.primaryOverride = () => const [];
    XprsMonitor.instance.debugReset();
  });

  /// A sweep a period later: the conversation has its turn first (12.10.1),
  /// is answered, and the sweep after it is the followed fetch's.
  Future<void> sweepTwice() async {
    final c = XprsCatchup.instance;
    final before = aired.length;
    await c.tick(_self);
    for (final w in aired.skip(before).toList()) {
      final p = XprsPacket.parse(w)!;
      if ((p['kind'] ?? '').startsWith('message,')) {
        c.onResult(XprsPacket.parse('t:result f:${p['d']} d:$_self ts:x '
            'r:${xprsIdentifier(p)} code:404')!);
      }
    }
    now += const Duration(minutes: 11).inMilliseconds; // past its floor
    await c.tick(_self);
  }

  test('xprsArchivers unifies the push list and the mailbox-hold list', () {
    final prefs = PreferencesService.instanceSync!;
    prefs.xprsNamedArchivers = const ['X3RLY7', 'X32DVA'];
    prefs.xprsMailboxHold = 'X32DVA,CT1ABC'; // one overlap, one new
    // Supers first (they drive the 36 push), hold-only appended, deduped.
    expect(prefs.xprsArchivers, ['X3RLY7', 'X32DVA', 'CT1ABC']);
    // The unified setter keeps both legacy keys in step — one list, two roles.
    prefs.xprsArchivers = const ['X5AAA', 'X5BBB'];
    expect(prefs.xprsNamedArchivers, ['X5AAA', 'X5BBB']);
    expect(prefs.xprsMailboxHold, 'X5AAA,X5BBB');
    // Leave no state for the shared singleton's next test.
    prefs.xprsArchivers = const [];
  });

  test('e-mail is asked of its gateway, from the newest notice held',
      () async {
    final c = XprsCatchup.instance;
    c.emailBox = () => (gateway: 'X3GW', address: 'x1self@xprs.chat');
    addTearDown(() => c.emailBox = null);
    List<XprsPacket> asks() => [
          for (final w in aired)
            if (w.contains('only:x1self@xprs.chat')) XprsPacket.parse(w)!
        ];
    void answer(int code) => c.onResult(XprsPacket.parse(
        't:result f:X3GW d:$_self r:${xprsIdentifier(asks().last)} code:$code')!);

    await c.tick(_self);
    expect(asks(), hasLength(1));
    expect(asks().single['d'], 'X3GW');
    expect(asks().single['f'], _self);
    expect(asks().single['since'],
        xprsNowTs(now - const Duration(days: 30).inMilliseconds));

    // Three notices, relayed (`via:`), and the page is closed.
    for (final h in [1, 3, 2]) {
      c.noteHeard(XprsPacket.parse('t:message f:a@b.org d:$_self '
          'ts:${xprsNowTs(now - h * 3600000)} m:x via:X3GW')!);
    }
    answer(200);
    // Opened in a mail client: at once, not at the next period.
    now += const Duration(seconds: 20).inMilliseconds;
    final newest = now - 20000 - 3600000;
    c.askMail();
    await c.tick(_self);
    expect(asks(), hasLength(2));
    expect(asks().last['since'], xprsNowTs(newest));

    // Opened again within seconds: not asked again.
    now += 5000;
    c.askMail();
    await c.tick(_self);
    expect(asks(), hasLength(2));
  });

  test('other asks of the same station do not hold e-mail back', () async {
    final c = XprsCatchup.instance;
    c.emailBox = () => (gateway: _station, address: 'x1self@xprs.chat');
    addTearDown(() => c.emailBox = null);
    void answer() => c.onResult(XprsPacket.parse('t:result f:$_station d:$_self '
        'r:${xprsIdentifier(XprsPacket.parse(aired.last)!)} code:404')!);
    bool isMail(String w) => w.contains('only:x1self@xprs.chat');

    await c.tick(_self);
    expect(isMail(aired.last), isTrue);
    answer();
    // Its conversation, a moment before mail is due again.
    now += const Duration(minutes: 14, seconds: 50).inMilliseconds;
    _beacon(now, count: 10);
    c.pokeFor(_station);
    await c.tick(_self);
    expect(isMail(aired.last), isFalse, reason: 'the fixture: another ask');
    answer();
    now += const Duration(seconds: 15).inMilliseconds;
    await c.tick(_self);
    expect(isMail(aired.last), isTrue);
  });

  test('somebody of another network is not asked for history', () async {
    XprsMonitor.instance.offer(
        XprsPacket.parse('t:message f:TG1732480042 m:hello')!,
        bearer: 'ble', selfCallsign: _self, rssi: -50, nowMs: now);
    await XprsCatchup.instance.tick(_self);
    expect(aired.where((w) => w.contains('d:TG')), isEmpty);
  });

  test('no e-mail, or this station is the gateway: nothing is asked', () async {
    final c = XprsCatchup.instance;
    addTearDown(() => c.emailBox = null);
    for (final box in [null, (gateway: _self, address: 'x1self@xprs.chat')]) {
      c.emailBox = () => box;
      await c.tick(_self);
    }
    expect(aired.where((w) => w.contains('@')), isEmpty);
  });

  test('a station whose beacon has not changed is not asked twice', () async {
    _beacon(now, count: 10);
    await XprsCatchup.instance.tick(_self);
    expect(aired, hasLength(1), reason: 'a station never asked before is news');

    // Same numbers, a period later: there is nothing to fetch and a replay
    // must not be spent finding that out.
    now += const Duration(minutes: 5).inMilliseconds;
    _beacon(now, count: 10);
    await XprsCatchup.instance.tick(_self);
    expect(aired, hasLength(1), reason: 'unchanged count: must ask nothing');

    // The station archived something. NOW it is worth a replay.
    now += const Duration(minutes: 5).inMilliseconds;
    _beacon(now, count: 11);
    await XprsCatchup.instance.tick(_self);
    expect(aired, hasLength(2), reason: 'count: moved — ask');
  });

  // `only:` is a CALLSIGN (12.6). Sending a type in it matched a station named
  // MESSAGE, which answers 404 — and 404 counts as "window done".
  // The C61, 2026-12-01: it knew fifty archivers by their announcements and
  // fetched names from them one after another, each ask holding the one
  // slot, so the conversation loop behind them found it taken on every sweep
  // and asked nobody for a message for two days -- not even TANK2 on the
  // same table, which held a Regional message nobody else had.
  test('a neighbour is asked for the conversation before any names are '
      'fetched', () async {
    PreferencesService.instanceSync!
      ..xprsNamedArchivers = const ['X3ARK']
      ..xprsCatchupMarks = {};
    addTearDown(() =>
        PreferencesService.instanceSync!.xprsNamedArchivers = const []);
    _beacon(now, count: 5);
    await XprsCatchup.instance.tick(_self);
    final first = aired.first;
    expect(first, contains('d:$_station'));
    expect(first, contains('kind:message'),
        reason: 'the conversation is what the poll is for');
    expect(aired.where((w) => w.contains('kind:identity since:')), isEmpty,
        reason: 'one ask out at a time: the names wait their turn');
  });

  // TANK2, 2026-12-25: a member of groups that many stations were said to
  // hold asked one after the other for them, forty seconds each, and nobody
  // for a public room in two days.
  test('groups nobody answers for do not starve the conversation', () async {
    PreferencesService.instanceSync!
      ..xprsNamedArchivers = const ['X3ARK', 'X3AAA', 'X3BBB', 'X3CCC']
      ..xprsCatchupMarks = {};
    XprsArchive.instance.followedGroups = {'PICNIC', 'LISBOA', 'SAGRES'};
    addTearDown(() {
      XprsArchive.instance.followedGroups = const {};
      PreferencesService.instanceSync!.xprsNamedArchivers = const [];
    });
    bool talk(String w) => w.contains('kind:message,moderate,status,reaction');
    bool group(String w) => RegExp('only:(PICNIC|LISBOA|SAGRES)').hasMatch(w);
    for (var i = 0; i < 60; i++) {
      await XprsCatchup.instance.tick(_self);
      now += 5000;
    }
    expect(aired.where(talk).length, greaterThanOrEqualTo(2));
    expect(aired.where(group).length, greaterThanOrEqualTo(2),
        reason: 'and the groups are asked for too');

    // A group just opened goes first, and still leaves one ask a minute.
    aired.clear();
    now += const Duration(minutes: 20).inMilliseconds;
    XprsCatchup.instance.askNow('PICNIC');
    for (var i = 0; i < 60; i++) {
      await XprsCatchup.instance.tick(_self);
      now += 5000;
    }
    expect(aired.where(group), isNotEmpty);
    expect(aired.where(talk), isNotEmpty);
  });

  // A station that answered a stranger from its own words only now serves
  // the rooms it keeps (XPRS.md 12). What those answers left out is asked
  // for once more: every conversation mark goes back a week, names do not.
  test('once, the conversation marks go back a week; names marks stay',
      () async {
    final prefs = PreferencesService.instanceSync!;
    final recent = now ~/ 1000 - 600;
    prefs
      ..xprsCatchupRoomsAsked = false
      ..xprsCatchupMarks = {_station: recent, 'names@X3ARK': recent};
    _beacon(now, count: 5);
    await XprsCatchup.instance.tick(_self);
    final since = xprsParseTs(
        RegExp(r'since:(\S+)').firstMatch(aired.single)!.group(1)!)!;
    expect(since, now - XprsCatchup.maxWindow.inMilliseconds);
    expect(prefs.xprsCatchupMarks['names@X3ARK'], recent);
    expect(prefs.xprsCatchupRoomsAsked, isTrue);
  });

  // TANK2 and the C61, 2026-12-01: each heard the other as a person (X1)
  // and as a device (X3), asked both every period, and each answer spent
  // the other's hourly budget (30.2) -- so the first page of a window met
  // "over budget (429)" all afternoon. One install, one LXMF address under
  // both names: one station, asked once, under its X3.
  test('a neighbour heard as person and device is asked once, as the device',
      () async {
    final c = XprsCatchup.instance;
    final saved = c.stationKeyOf;
    c.stationKeyOf = (call) =>
        const {'X1PEER': 'a56a52', 'X3PEER': 'a56a52'}[call];
    addTearDown(() => c.stationKeyOf = saved);
    void hear(String call) => XprsMonitor.instance.offer(
        XprsPacket.parse('t:observation f:$call link:ble peers:1 '
            'serve:archive count:${now ~/ 1000}')!,
        bearer: 'ble',
        selfCallsign: _self,
        rssi: -50,
        nowMs: now);
    final asked = <String>[];
    for (var period = 0; period < 4; period++) {
      hear('X1PEER');
      hear('X3PEER');
      for (var t = 0; t < 6; t++) {
        aired.clear();
        await c.tick(_self);
        for (final w in aired) {
          final p = XprsPacket.parse(w)!;
          asked.add('${p['d']}');
          c.onResult(XprsPacket.parse(
              't:result f:${p['d']} d:$_self ts:x r:${xprsIdentifier(p)} '
              'code:404')!);
        }
        now += 5000;
      }
      now += const Duration(minutes: 10).inMilliseconds;
    }
    expect(asked, isNot(contains('X1PEER')),
        reason: 'the person is the same station as its device');
    expect(asked.where((d) => d == 'X3PEER').length, lessThanOrEqualTo(4),
        reason: 'one ask a period: $asked');
    expect(asked, contains('X3PEER'));
  });

  test('the ask names a type in kind:, never in only:', () async {
    _beacon(now, count: 3);
    await XprsCatchup.instance.tick(_self);
    expect(aired.single, contains('kind:message'));
    expect(aired.single, contains('cmd:history'));
    expect(aired.single, contains('d:$_station'));
    expect(aired.single, isNot(contains('only:')));
  });

  // ── The loop that ran for hours on the bench ──────────────────────────
  //
  // A 206 chain whose page stops moving. `_oldestReplayMs` was cleared only on
  // 200/404, so across a chain it was a running MINIMUM rather than this
  // page's oldest: once nothing older arrived it froze, and the continuation
  // asked an identical window forever. The non-progress branch DID detect it,
  // logged "made no progress", and then fell through and cleared `_askedAtMs`
  // anyway — which is what let the next sweep bypass the cadence floor and ask
  // again immediately. Measured: `until:2026-08-27_18:17:16` five times over,
  // `since:` never moving, one ask a minute for hours.
  test('a 206 chain that stops progressing is abandoned, not re-asked', () async {
    final prefs = PreferencesService.instanceSync!;
    final before = prefs.xprsCatchupMarks[_station] ?? prefs.xprsCatchupWatermark;
    final stuck = now - 600000;

    _beacon(now, count: 3);
    await XprsCatchup.instance.tick(_self);
    var ask = XprsPacket.parse(aired.last)!;

    // Round one: the page reaches back to `stuck` and the station says more.
    _replay(_station, stuck);
    XprsCatchup.instance.onResult(XprsPacket.parse(
        't:result f:$_station d:$_self ts:x r:${xprsIdentifier(ask)} code:206')!);

    // The continuation goes out at once — that part is deliberate (12.10.1:
    // the next ask is the continuation of this one).
    await XprsCatchup.instance.tick(_self);
    expect(aired, hasLength(2), reason: 'the continuation should follow');
    ask = XprsPacket.parse(aired.last)!;
    expect(aired.last, contains('until:'));

    // Round two reaches exactly as far back as round one: no progress.
    _replay(_station, stuck);
    XprsCatchup.instance.onResult(XprsPacket.parse(
        't:result f:$_station d:$_self ts:x r:${xprsIdentifier(ask)} code:206')!);

    // The chain is over. A sweep right now must NOT produce a third ask —
    // before this fix it did, every minute, indefinitely.
    await XprsCatchup.instance.tick(_self);
    expect(aired, hasLength(2),
        reason: 'a stalled chain re-asked immediately instead of standing down');

    // And nothing was skipped to achieve that.
    expect(prefs.xprsCatchupMarks[_station] ?? prefs.xprsCatchupWatermark,
        before,
        reason: 'abandoning a chain must never advance the watermark');
  });

  // The cursor is per-ASK, not per-chain. Without clearing it when the ask is
  // sent, a stale value from an abandoned chain makes the NEXT chain look
  // stalled on its very first page.
  test('a later chain is judged on its own page, not the last one', () async {
    final stuck = now - 600000;

    _beacon(now, count: 3);
    await XprsCatchup.instance.tick(_self);
    var ask = XprsPacket.parse(aired.last)!;
    _replay(_station, stuck);
    XprsCatchup.instance.onResult(XprsPacket.parse(
        't:result f:$_station d:$_self ts:x r:${xprsIdentifier(ask)} code:206')!);
    await XprsCatchup.instance.tick(_self);
    ask = XprsPacket.parse(aired.last)!;
    _replay(_station, stuck);
    XprsCatchup.instance.onResult(XprsPacket.parse(
        't:result f:$_station d:$_self ts:x r:${xprsIdentifier(ask)} code:206')!);
    final afterAbandon = aired.length;

    // Much later, a fresh sweep. Its page reaches somewhere new, so this chain
    // IS progressing and must be allowed to continue.
    now += const Duration(minutes: 30).inMilliseconds;
    _beacon(now, count: 9);
    await XprsCatchup.instance.tick(_self);
    expect(aired.length, afterAbandon + 1, reason: 'the station was never re-asked');
    ask = XprsPacket.parse(aired.last)!;

    _replay(_station, now - 1200000); // older than before
    XprsCatchup.instance.onResult(XprsPacket.parse(
        't:result f:$_station d:$_self ts:x r:${xprsIdentifier(ask)} code:206')!);
    await XprsCatchup.instance.tick(_self);
    expect(aired.length, afterAbandon + 2,
        reason: 'a progressing chain was mistaken for the stalled one');
  });

  test('206 resumes with until: and does NOT advance the watermark', () async {
    final prefs = PreferencesService.instanceSync!;
    final before = prefs.xprsCatchupMarks[_station] ?? prefs.xprsCatchupWatermark;

    _beacon(now, count: 3);
    await XprsCatchup.instance.tick(_self);
    final ask = XprsPacket.parse(aired.single)!;

    // The station served the newest slice and says it held more.
    _replay(_station, now - 600000);
    XprsCatchup.instance.onResult(XprsPacket.parse(
        't:result f:$_station d:$_self ts:x r:${xprsIdentifier(ask)} code:206')!);

    expect(prefs.xprsCatchupMarks[_station] ?? prefs.xprsCatchupWatermark,
        before,
        reason: 'a partial page does not finish the window');

    // The next sweep continues from where the page stopped, even though the
    // beacon still says the same count.
    now += const Duration(minutes: 5).inMilliseconds;
    _beacon(now, count: 3);
    await XprsCatchup.instance.tick(_self);
    expect(aired, hasLength(2), reason: 'an unfinished page is itself news');
    expect(aired.last, contains('until:'));
  });

  // Over BLE a station publishes no count:/mail: -- those ride the
  // serve:archive announcement, which the firmware sends on ESP-NOW and the LAN
  // only. Suppressing on an unchanged "-1/-1" made the first ask the last one
  // forever, while the station filled up unread.
  test('a station that advertises no archive size is re-asked on a period',
      () async {
    final p = XprsPacket.parse(
        't:observation f:$_station link:ble peers:4'); // no count:, no mail:
    void blindBeacon(int at) => XprsMonitor.instance
        .offer(p!, bearer: 'ble', selfCallsign: _self, rssi: -50, nowMs: at);

    blindBeacon(now);
    await XprsCatchup.instance.tick(_self);
    expect(aired, hasLength(1), reason: 'a new station is always news');

    // Well inside the blind period: silence, or this becomes a flood.
    now += const Duration(minutes: 4).inMilliseconds;
    blindBeacon(now);
    await XprsCatchup.instance.tick(_self);
    expect(aired, hasLength(1),
        reason: 'no signal is not a licence to ask constantly');

    // Past it: ask again, because time is the only signal this bearer gives.
    now += const Duration(minutes: 7).inMilliseconds;
    blindBeacon(now);
    await XprsCatchup.instance.tick(_self);
    expect(aired, hasLength(2), reason: 'a blind station must not go unasked');
  });

  // An archiver holding nothing answers 404, which IS an answer. With one
  // shared mark it advanced the window for every other station too, so the
  // peer next door holding a week of traffic was asked only for what came
  // after the empty one replied.
  // The backstop must not be switchable-off by state going stale.
  //
  // A phone that spends twenty minutes on WiFi learns a station's count: over
  // the LAN, then goes back to BLE where nothing can ever refresh it. If the
  // periodic ask is conditional on "this station never published a count", it
  // switches itself off at that moment and the comparison goes on succeeding
  // against a number frozen in the past. Stale knowledge is worse than none,
  // because it looks like knowledge.
  test('a station whose count went stale is still asked on the period',
      () async {
    _beacon(now, count: 7); // learned once, e.g. over another bearer
    await XprsCatchup.instance.tick(_self);
    expect(aired, hasLength(1));

    // The count never moves again -- nothing on this bearer can refresh it.
    now += const Duration(minutes: 4).inMilliseconds;
    _beacon(now, count: 7);
    await XprsCatchup.instance.tick(_self);
    expect(aired, hasLength(1), reason: 'inside the period, stay quiet');

    now += const Duration(minutes: 7).inMilliseconds;
    _beacon(now, count: 7);
    await XprsCatchup.instance.tick(_self);
    expect(aired, hasLength(2),
        reason: 'a frozen count must not silence the poller for good');
  });

  test('an empty station does not narrow the window on a full one', () async {
    const other = 'X3OTHER';
    final pOther = XprsPacket.parse(
        't:observation f:$other link:ble peers:1 serve:archive count:9');
    XprsMonitor.instance.offer(pOther!,
        bearer: 'ble', selfCallsign: _self, rssi: -50, nowMs: now);
    _beacon(now, count: 3);

    await XprsCatchup.instance.tick(_self);
    expect(aired, hasLength(1), reason: 'one ask out at a time');
    // Nobody answered within the grace: the next station is asked.
    now += const Duration(seconds: 41).inMilliseconds;
    await XprsCatchup.instance.tick(_self);
    expect(aired, hasLength(2), reason: 'both stations are new');

    final askOther = XprsPacket.parse(
        aired.firstWhere((w) => w.contains('d:$other')))!;
    final sinceBefore = XprsPacket.parse(
        aired.firstWhere((w) => w.contains('d:$_station')))!['since'];

    // The other station holds nothing for us.
    XprsCatchup.instance.onResult(XprsPacket.parse(
        't:result f:$other d:$_self ts:x r:${xprsIdentifier(askOther)} '
        'code:404')!);

    // Our full station is asked again and must still start where it did.
    now += const Duration(minutes: 12).inMilliseconds;
    _beacon(now, count: 4);
    aired.clear();
    await XprsCatchup.instance.tick(_self);
    final reAsk = aired.firstWhere((w) => w.contains('d:$_station'));
    expect(XprsPacket.parse(reAsk)!['since'], sinceBefore,
        reason: "another station's 404 must not move this one's window");
  });

  test('200 finishes the window and advances that station\'s mark', () async {
    final prefs = PreferencesService.instanceSync!;
    final before = prefs.xprsCatchupMarks[_station] ?? prefs.xprsCatchupWatermark;

    _beacon(now, count: 3);
    await XprsCatchup.instance.tick(_self);
    final ask = XprsPacket.parse(aired.single)!;

    XprsCatchup.instance.onResult(XprsPacket.parse(
        't:result f:$_station d:$_self ts:x r:${xprsIdentifier(ask)} code:200')!);
    expect(prefs.xprsCatchupMarks[_station], greaterThan(before),
        reason: 'the mark belongs to the station that answered');
  });

  test('429 answers nothing: the window stays open', () async {
    final prefs = PreferencesService.instanceSync!;
    final before = prefs.xprsCatchupMarks[_station] ?? prefs.xprsCatchupWatermark;

    _beacon(now, count: 3);
    await XprsCatchup.instance.tick(_self);
    final ask = XprsPacket.parse(aired.single)!;

    XprsCatchup.instance.onResult(XprsPacket.parse(
        't:result f:$_station d:$_self ts:x r:${xprsIdentifier(ask)} code:429')!);
    expect(prefs.xprsCatchupMarks[_station] ?? prefs.xprsCatchupWatermark,
        before);
  });

  // ── A fresh install (12.9.4 + 12.10.1 rule 4) ───────────────────────────
  //
  // The report that started this: XPRS installed on a new phone showed an
  // empty Global chat. Not a failed fetch — an absent one. The operator's
  // super list is empty until somebody types in it, a phone with nothing in
  // earshot has no heard stations either, and the sweep returns early when
  // both are empty, so no ask was ever sent and nothing said why.

  /// A device with nothing configured and nothing fetched yet.
  void freshInstall() {
    final prefs = PreferencesService.instanceSync!;
    prefs.xprsNamedArchivers = const [];
    prefs.xprsCatchupMarks = const {};
  }

  /// A beacon from [call] that claims the always-on archiver role.
  void superBeacon(String call, int nowMs) {
    final p = XprsPacket.parse(
        't:observation f:$call link:ble peers:1 serve:archive,super count:9');
    XprsMonitor.instance
        .offer(p!, bearer: 'ble', selfCallsign: _self, rssi: -50, nowMs: nowMs);
  }


  test('a station heard on the air is asked without being configured',
      () async {
    freshInstall();
    superBeacon('X3SUPR', now);
    await XprsCatchup.instance.tick(_self);
    expect(aired.where((w) => w.contains('d:X3SUPR')), hasLength(1),
        reason: 'a station in earshot is already in the heard list');
    expect(PreferencesService.instanceSync!.xprsNamedArchivers, isEmpty,
        reason: 'and nothing the radio heard may edit the operator list');
  });


  // Rule 4 bounds the POLL to seven days and says in the same breath that
  // anything older is fetched deliberately. This is that deliberate fetch.
  test('another archive of the people this one holds for is asked (12.9.9)',
      () async {
    // Nothing on the air and nothing configured: only the partner, read
    // from the declarations that name this station.
    XprsCatchup.instance.partnersOverride = () => const ['X3PART'];
    await XprsCatchup.instance.tick(_self);
    expect(
        aired.any((w) =>
            w.contains('cmd:history') &&
            w.contains('d:X3PART') &&
            w.contains('message')),
        isTrue,
        reason: 'a message left with X3PART must reach this archive');
  });

  test('the first-run backfill reaches a month back, not a week', () async {
    freshInstall();
    XprsCatchup.instance.messagesHeldOverride = () => 0;
    superBeacon('X3SUPR', now);
    await XprsCatchup.instance.tick(_self);
    final ask = aired.firstWhere((w) => w.contains('d:X3SUPR'));
    final since = RegExp(r'since:(\S+)').firstMatch(ask)!.group(1)!;
    final asked = DateTime.parse(since.replaceFirst('_', ' ') + 'Z');
    final backMs = now - asked.millisecondsSinceEpoch;
    expect(backMs,
        greaterThan(const Duration(days: 20).inMilliseconds),
        reason: 'an empty archive asks for the month, not the week');
    expect(backMs,
        lessThanOrEqualTo(const Duration(days: 31).inMilliseconds));
  });

  // ── Statuses (16), 2026-12-25 ───────────────────────────────────────────
  //
  // The ask named messages alone, so a phone's Status feed held what was said
  // while it listened and nothing else.
  void answer(XprsPacket ask, int code, {String extra = ''}) =>
      XprsCatchup.instance.onResult(XprsPacket.parse(
          't:result f:${ask['d']} d:$_self ts:x '
          'r:${xprsIdentifier(ask)} code:$code$extra')!);
  List<XprsPacket> statusAsks() => [
        for (final w in aired)
          if (XprsPacket.parse(w)!['kind'] == 'status,reaction')
            XprsPacket.parse(w)!
      ];

  test('statuses and likes are asked for with the conversation, and count',
      () async {
    _beacon(now, count: 3);
    await XprsCatchup.instance.tick(_self);
    final ask = XprsPacket.parse(aired.single)!;
    expect(ask['kind']!.split(','), containsAll(['message', 'status', 'reaction']));
    // A 206 with no until: continues from the oldest row, a status here.
    final old = now - 1800000;
    XprsCatchup.instance.noteHeard(XprsPacket.parse(
        't:status f:X1ABC ts:${xprsNowTs(old)} m:new here')!);
    answer(ask, 206);
    now += 5000;
    await XprsCatchup.instance.tick(_self);
    final next = XprsPacket.parse(aired.last)!;
    expect(xprsParseTs(next['until']), (old ~/ 1000) * 1000 + 1000);
    // And a like is the oldest row of the next page.
    XprsCatchup.instance.noteHeard(XprsPacket.parse(
        't:reaction f:X1ABC ts:${xprsNowTs(old - 60000)} add:like r:7969a7')!);
    answer(next, 206);
    now += 5000;
    await XprsCatchup.instance.tick(_self);
    expect(xprsParseTs(XprsPacket.parse(aired.last)!['until']),
        ((old - 60000) ~/ 1000) * 1000 + 1000);
  });

  test('an always-on archive is asked once for a month of statuses and likes',
      () async {
    final prefs = PreferencesService.instanceSync!;
    // Asked before likes were part of it (1.17.33): asked once more.
    prefs.xprsCatchupMarks = const {'status@X3SUPR': 1};
    prefs.xprsNamedArchivers = const ['X3SUPR'];
    addTearDown(() => prefs.xprsNamedArchivers = const []);
    final c = XprsCatchup.instance;
    await c.tick(_self);
    final talk = [for (final w in aired) XprsPacket.parse(w)!].firstWhere(
        (p) => p['d'] == 'X3SUPR' && p['kind']!.startsWith('message'));
    expect(statusAsks(), isEmpty, reason: 'the conversation goes first');
    answer(talk, 200);
    final mark = prefs.xprsCatchupMarks['X3SUPR'];

    Future<void> sweepUntil(int asks) async {
      for (var i = 0; i < 20 && statusAsks().length < asks; i++) {
        now += 45000;
        await c.tick(_self);
      }
    }

    await sweepUntil(1);
    final first = statusAsks().single;
    expect(now - xprsParseTs(first['since'])!,
        greaterThan(const Duration(days: 29).inMilliseconds));
    // More held than one page: continued from where the archive stopped.
    final stop = now - const Duration(days: 9).inMilliseconds;
    answer(first, 206, extra: ' until:${xprsNowTs(stop)}');
    await sweepUntil(2);
    final second = statusAsks().last;
    expect(second['since'], first['since']);
    expect(xprsParseTs(second['until']), (stop ~/ 1000) * 1000 + 1000);
    expect(prefs.xprsCatchupMarks['X3SUPR'], mark,
        reason: 'the look back moves no conversation mark');
    answer(second, 200);
    expect(prefs.xprsCatchupMarks.keys, contains('posts@X3SUPR'));
    expect(prefs.xprsCatchupMarks['X3SUPR'], mark);

    // Answered for the conversation again: never asked a second time.
    for (var i = 0; i < 40; i++) {
      now += 60000;
      await c.tick(_self);
      final p = XprsPacket.parse(aired.last)!;
      if (p['cmd'] == 'history') answer(p, 200);
    }
    expect(statusAsks(), hasLength(2));
  });

  test('the statuses do not wait for a long backlog of talk', () async {
    final prefs = PreferencesService.instanceSync!;
    prefs.xprsCatchupMarks = const {};
    prefs.xprsNamedArchivers = const ['X3SUPR'];
    addTearDown(() => prefs.xprsNamedArchivers = const []);
    await XprsCatchup.instance.tick(_self);
    final talk = [for (final w in aired) XprsPacket.parse(w)!].firstWhere(
        (p) => p['d'] == 'X3SUPR' && p['kind']!.startsWith('message'));
    answer(talk, 206, extra: ' until:${xprsNowTs(now - 600000)}');
    now += 5000;
    await XprsCatchup.instance.tick(_self);
    answer(statusAsks().single, 200);
    now += 5000;
    await XprsCatchup.instance.tick(_self);
    final next = XprsPacket.parse(aired.last)!;
    expect(next['kind'], startsWith('message'));
    expect(xprsParseTs(next['until']), (now - 610000) ~/ 1000 * 1000 + 1000,
        reason: 'then the backlog goes on where it stopped');
  });

  test('an archive that goes silent does not hold the look back', () async {
    final prefs = PreferencesService.instanceSync!;
    prefs.xprsCatchupMarks = const {}; // the test before asked it
    prefs.xprsNamedArchivers = const ['X3SUPR'];
    addTearDown(() => prefs.xprsNamedArchivers = const []);
    final c = XprsCatchup.instance;
    await c.tick(_self);
    answer(
        [for (final w in aired) XprsPacket.parse(w)!].firstWhere(
            (p) => p['d'] == 'X3SUPR' && p['kind']!.startsWith('message')),
        200);
    now += 5000; // the next sweep
    await c.tick(_self);
    expect(statusAsks(), hasLength(1));
    for (var i = 0; i < 8; i++) {
      now += 45000;
      await c.tick(_self);
    }
    expect(statusAsks(), hasLength(1), reason: 'not repeated into silence');
    expect(prefs.xprsCatchupMarks.keys, isNot(contains('posts@X3SUPR')));
  });

  test('the backfill is reported so a quiet first run is readable', () async {
    freshInstall();
    XprsCatchup.instance.messagesHeldOverride = () => 0;
    superBeacon('X3SUPR', now);
    await XprsCatchup.instance.tick(_self);
    final st = XprsCatchup.instance.statusJson()['backfill']
        as Map<String, dynamic>;
    expect(st['station'], 'X3SUPR');
    expect(st['target'], XprsCatchup.backfillMessages);
    expect(st['days'], XprsCatchup.backfillWindow.inDays);
  });

  // ── A closed group we belong to (26.4) ─────────────────────────────────
  //
  // A member who joined late, or was away, reads what was said from the other
  // members: the group is fetched like a followed station, its talk and acts.
  group('a group we are in', () {
    final adm = TestPerson('X1ADMN');
    late String g;
    const archiver = 'X3ARK';
    final keys = <String, ({BigInt d, Uint8List pub})>{};
    ({BigInt d, Uint8List pub}) keyFor(String c) => keys.putIfAbsent(c, () {
          final kp = NostrCrypto.generateKeyPair();
          var d = BigInt.zero;
          for (final b in HEX.decode(kp.privateKeyHex)) {
            d = (d << 8) | BigInt.from(b);
          }
          return (d: d, pub: Uint8List.fromList(HEX.decode(kp.publicKeyHex)));
        });

    setUp(() {
      PreferencesService.instanceSync!.xprsNamedArchivers = const [archiver];
      final groups = XprsGroups.instance..clear();
      groups.keyResolver = (c) => c == adm.call ? adm.pub : keyFor(c).pub;
      final group = TestGroup.found(adm, nowMs: now - 86400000);
      g = group.call;
      final t = xprsNowTs(now - 60000);
      final grant = group.act('grant:$_self', t);
      groups.offer(grant, nowMs: now);
      groups.offer(
          xprsSign(
              XprsPacket.parse('t:moderate f:$_self d:$g '
                  'ts:${xprsNowTs(now - 30000)} r:${xprsIdentifier(grant)} '
                  'accept:member')!,
              keyFor(_self).d),
          nowMs: now);
    });
    tearDown(() {
      PreferencesService.instanceSync!.xprsNamedArchivers = const [];
      XprsGroups.instance.clear();
    });

    List<String> fetches() =>
        aired.where((w) => w.contains('only:$g')).toList();

    test('its talk is asked for, a week back the first time', () async {
      expect(XprsGroups.instance.memberGroups(_self), [g]);
      await XprsCatchup.instance.tick(_self);
      // Its witness first (10.1 hold:), the one place that holds its record.
      final ask = fetches().first;
      expect(ask, contains('d:$kTestWitness'));
      expect(ask, contains('cmd:history kind:identity,mailbox,moderate,message,reaction'));
      final since = RegExp(r'since:(\S+)').firstMatch(ask)!.group(1)!;
      expect(xprsParseTs(since), now - XprsCatchup.maxWindow.inMilliseconds);
    });

    test('once answered, the next ask starts where that one did', () async {
      await XprsCatchup.instance.tick(_self);
      final asked = now;
      final ask = XprsPacket.parse(fetches().single)!;
      XprsCatchup.instance.onResult(XprsPacket.parse(
          't:result f:$archiver d:$_self ts:x r:${xprsIdentifier(ask)} '
          'code:200')!);
      now += XprsCatchup.followEveryHidden.inMilliseconds +
          const Duration(minutes: 1).inMilliseconds;
      await sweepTwice();
      final next = fetches().last;
      final since = RegExp(r'since:(\S+)').firstMatch(next)!.group(1)!;
      expect(xprsParseTs(since), asked ~/ 1000 * 1000);
    });
  });

  // An invitation heard second-hand counts only once the group's witness
  // recorded it (XPRS.md 10.6.1), so the invitee asks the witness for the
  // group before joining it (the desktop/TANK2 round, 2026-12-17).
  test('a group that names us in an act is asked of its witness', () async {
    PreferencesService.instanceSync!.xprsNamedArchivers = const ['X3ARK'];
    final adm = TestPerson('X1ADMN');
    final groups = XprsGroups.instance..clear();
    groups.keyResolver = (c) => c == adm.call ? adm.pub : null;
    addTearDown(() {
      groups.clear();
      groups.isOurs = null;
      PreferencesService.instanceSync!.xprsNamedArchivers = const [];
    });
    final group = TestGroup.found(adm, nowMs: now - 86400000);
    groups.isOurs = (_) => false; // somebody else is the witness
    groups.offer(group.act('grant:$_self', xprsNowTs(now - 60000)), nowMs: now);
    expect(groups.rosterOf(group.call, nowMs: now).roles[_self], isNot(XprsRole.invited),
        reason: 'not recorded by the witness yet');
    await XprsCatchup.instance.tick(_self);
    final ask = aired.where((w) => w.contains('only:${group.call}')).toList();
    expect(ask, isNotEmpty);
    expect(ask.first, contains('d:$kTestWitness'));
  });

  // One station's answer says nothing about what another holds: a public
  // group's reader got the admin's post from one and never the member's that
  // only another kept (the Book club round, 2026-11-17).
  test("one station's answer does not close a group at the next", () async {
    PreferencesService.instanceSync!.xprsNamedArchivers = const ['X3ARK', 'X3BOX'];
    XprsArchive.instance.followedGroups = {'PICNIC'};
    addTearDown(() {
      XprsArchive.instance.followedGroups = const {};
      PreferencesService.instanceSync!.xprsNamedArchivers = const [];
    });
    XprsCatchup.instance.askNow('PICNIC');
    await XprsCatchup.instance.tick(_self);
    final first = XprsPacket.parse(
        aired.where((w) => w.contains('only:PICNIC')).single)!;
    XprsCatchup.instance.onResult(XprsPacket.parse(
        't:result f:${first['d']} d:$_self ts:x r:${xprsIdentifier(first)} code:200')!);
    now += const Duration(seconds: 10).inMilliseconds;
    await XprsCatchup.instance.tick(_self);
    final asks = aired.where((w) => w.contains('only:PICNIC')).toList();
    expect(asks, hasLength(2));
    final second = XprsPacket.parse(asks.last)!;
    expect(second['d'], isNot(first['d']));
    expect(xprsParseTs(second['since']),
        now - XprsCatchup.backfillWindow.inMilliseconds,
        reason: 'the second station is asked for the whole window: a '
            'group just opened reaches back a month');
  });

  // A public group found in the ranking is held where the federation's
  // indexes say (12.9.7), not necessarily by the stations this one chose.
  // XPRS Bugs (2026-12-10): the reader asked two archivers that never kept
  // it and its room stayed empty while its holder served it to others.
  test('a group is asked of the holders the ranking names', () async {
    PreferencesService.instanceSync!.xprsNamedArchivers = const ['X3ARK'];
    XprsArchive.instance.followedGroups = {'PICNIC', 'CHOIR'};
    XprsGroupRanking.instance
      ..debugReset()
      ..put('X3HOLD', 'aa', {'PICNIC': XprsGroupStats('PICNIC')});
    addTearDown(() {
      XprsArchive.instance.followedGroups = const {};
      PreferencesService.instanceSync!.xprsNamedArchivers = const [];
      XprsGroupRanking.instance.debugReset();
    });
    XprsCatchup.instance.askNow('PICNIC');
    await XprsCatchup.instance.tick(_self);
    // The archive the person named answers at once, holding it or not
    // (2026-12-22); the holder is asked right after it.
    final named = XprsPacket.parse(
        aired.where((w) => w.contains('only:PICNIC')).first)!;
    expect(named['d'], 'X3ARK');
    XprsCatchup.instance.onResult(XprsPacket.parse(
        't:result f:X3ARK d:$_self ts:x r:${xprsIdentifier(named)} code:200')!);
    now += const Duration(seconds: 5).inMilliseconds;
    await XprsCatchup.instance.tick(_self);
    final ask = XprsPacket.parse(
        aired.where((w) => w.contains('only:PICNIC')).last)!;
    expect(ask['d'], 'X3HOLD', reason: 'the holder next: it is known to hold it');
    expect(xprsParseTs(ask['since']),
        now - XprsCatchup.backfillWindow.inMilliseconds,
        reason: 'a group opened is fetched a month back, once');
    // The holder of PICNIC is never asked about a group it does not hold.
    // Each ask answered at once, a tick every few seconds as the heartbeat
    // does, for an hour.
    var answered = 0;
    for (var i = 0; i < 120; i++) {
      for (final w in aired.skip(answered).toList()) {
        final p = XprsPacket.parse(w)!;
        if (p['cmd'] == 'history') {
          XprsCatchup.instance.onResult(XprsPacket.parse(
              't:result f:${p['d']} d:$_self ts:x r:${xprsIdentifier(p)} code:200')!);
        }
      }
      answered = aired.length;
      now += const Duration(seconds: 30).inMilliseconds;
      await XprsCatchup.instance.tick(_self);
    }
    expect(
        aired.where((w) => w.contains('only:CHOIR') && w.contains('d:X3HOLD')),
        isEmpty);
    expect(aired.where((w) => w.contains('only:CHOIR') && w.contains('d:X3ARK')),
        isNotEmpty);
  });

  // A closed group is counted by every member's phone, and those do not
  // answer a stranger: a fresh reader of Embaixada walked them at forty
  // seconds each and never reached the group's archive it had chosen
  // itself (2026-12-22).
  test('the archive the person named is asked before the holders', () async {
    PreferencesService.instanceSync!.xprsNamedArchivers = const ['X3ARK'];
    XprsArchive.instance.followedGroups = {'X5GRUP'};
    final ranking = XprsGroupRanking.instance..debugReset();
    for (final s in ['X3PHA', 'X3PHB', 'X3PHC']) {
      ranking.put(s, 'aa$s', {'X5GRUP': XprsGroupStats('X5GRUP')});
    }
    addTearDown(() {
      XprsArchive.instance.followedGroups = const {};
      PreferencesService.instanceSync!.xprsNamedArchivers = const [];
      XprsGroupRanking.instance.debugReset();
    });
    XprsCatchup.instance.askNow('X5GRUP');
    await XprsCatchup.instance.tick(_self);
    final ask = XprsPacket.parse(
        aired.where((w) => w.contains('only:X5GRUP')).first)!;
    expect(ask['d'], 'X3ARK');
  });

  // A page whose rows carried `via:` counted none here, and the next ask
  // was the first page again: Embaixada's newcomer got the same fifteen
  // packets twice and nine of its 22 folders (2026-12-22).
  test("a group's next page starts at the archive's own until:", () async {
    PreferencesService.instanceSync!.xprsNamedArchivers = const ['X3ARK'];
    XprsArchive.instance.followedGroups = {'PICNIC'};
    addTearDown(() {
      XprsArchive.instance.followedGroups = const {};
      PreferencesService.instanceSync!.xprsNamedArchivers = const [];
    });
    XprsCatchup.instance.askNow('PICNIC');
    await XprsCatchup.instance.tick(_self);
    final first = XprsPacket.parse(
        aired.where((w) => w.contains('only:PICNIC')).single)!;
    expect(first['until'], isNull);
    final until = xprsNowTs(now - const Duration(days: 3).inMilliseconds);
    XprsCatchup.instance.onResult(XprsPacket.parse(
        't:result f:X3ARK d:$_self ts:x r:${xprsIdentifier(first)} '
        'code:206 until:$until')!);
    // Past the archive's floor: a continuation is an ordinary ask.
    now += const Duration(minutes: 11).inMilliseconds;
    await sweepTwice();
    final next = XprsPacket.parse(
        aired.where((w) => w.contains('only:PICNIC')).last)!;
    expect(next['d'], 'X3ARK');
    expect(next['until'], until);
  });

  // Somebody opened the group and is looking at it: the rest of the
  // archive's answer is theirs too, not the background's. At the floor,
  // Embaixada's older pages (most of its folders) came one per ten minutes
  // (2026-12-22).
  test("an opened group's next page is asked at once, until it is all",
      () async {
    PreferencesService.instanceSync!.xprsNamedArchivers = const ['X3ARK'];
    XprsArchive.instance.followedGroups = {'PICNIC'};
    addTearDown(() {
      XprsArchive.instance.followedGroups = const {};
      PreferencesService.instanceSync!.xprsNamedArchivers = const [];
    });
    List<XprsPacket> asks() => [
          for (final w in aired)
            if (w.contains('only:PICNIC')) XprsPacket.parse(w)!
        ];
    void answer(XprsPacket ask, String code) => XprsCatchup.instance.onResult(
        XprsPacket.parse('t:result f:X3ARK d:$_self ts:x '
            'r:${xprsIdentifier(ask)} code:$code')!);
    XprsCatchup.instance.askNow('PICNIC');
    await XprsCatchup.instance.tick(_self);
    expect(asks(), hasLength(1));
    for (var page = 1; page <= 3; page++) {
      final until = xprsNowTs(now - Duration(days: page).inMilliseconds);
      answer(asks().last, '206 until:$until');
      now += const Duration(seconds: 5).inMilliseconds;
      await XprsCatchup.instance.tick(_self);
      expect(asks(), hasLength(page + 1), reason: 'page ${page + 1} at once');
      expect(asks().last['until'], until);
    }
    answer(asks().last, '200');
    now += const Duration(seconds: 5).inMilliseconds;
    await XprsCatchup.instance.tick(_self);
    expect(asks(), hasLength(4), reason: 'all of it held: nothing more asked');
  });

  // Embaixada's urgent round ended once every holder was asked once, and
  // n5's "more held" came after: its next page waited the floor (2026-12-22).
  test("an opened group's pages are asked at once after its first round too",
      () async {
    PreferencesService.instanceSync!.xprsNamedArchivers = const ['X3ARK'];
    XprsArchive.instance.followedGroups = {'PICNIC'};
    addTearDown(() {
      XprsArchive.instance.followedGroups = const {};
      PreferencesService.instanceSync!.xprsNamedArchivers = const [];
    });
    List<XprsPacket> asks() => [
          for (final w in aired)
            if (w.contains('only:PICNIC')) XprsPacket.parse(w)!
        ];
    void answer(String code) => XprsCatchup.instance.onResult(XprsPacket.parse(
        't:result f:X3ARK d:$_self ts:x '
        'r:${xprsIdentifier(asks().last)} code:$code')!);
    final was = CoreHost.anyoneLooking;
    CoreHost.anyoneLooking = () => true; // the room is on screen
    addTearDown(() => CoreHost.anyoneLooking = was);
    XprsCatchup.instance.askNow('PICNIC');
    await XprsCatchup.instance.tick(_self);
    answer('200');
    // The period later, the room still open: an ordinary ask, and more held.
    for (var i = 0; i < 10 && asks().length < 2; i++) {
      now += const Duration(minutes: 1).inMilliseconds;
      await XprsCatchup.instance.tick(_self);
    }
    expect(asks(), hasLength(2));
    final until = xprsNowTs(now - const Duration(days: 2).inMilliseconds);
    answer('206 until:$until');
    now += const Duration(seconds: 5).inMilliseconds;
    await XprsCatchup.instance.tick(_self);
    expect(asks(), hasLength(3), reason: 'the next page at once');
    expect(asks().last['until'], until);
  });

  // A reinstalled member of Embaixada spent n5 on `kind:service` at start,
  // and its group went to strangers for ten minutes (2026-12-22).
  test('a followed group is asked of the named archive before stations',
      () async {
    PreferencesService.instanceSync!.xprsNamedArchivers = const ['X3ARK'];
    XprsArchive.instance.followedGroups = {'PICNIC'};
    XprsArchive.instance.followedStations = {'X4PL3M'};
    addTearDown(() {
      XprsArchive.instance.followedGroups = const {};
      XprsArchive.instance.followedStations = const {};
      PreferencesService.instanceSync!.xprsNamedArchivers = const [];
    });
    await XprsCatchup.instance.tick(_self);
    final asks = [
      for (final w in aired)
        if (w.contains('cmd:history') && w.contains('d:X3ARK')) w
    ];
    expect(asks, isNotEmpty);
    expect(asks.first, contains('only:PICNIC'), reason: asks.join('\n'));
  });

  // Embaixada names three archives and two are away: a new member waited six
  // minutes for the one that answers (TANK2, 2026-12-23).
  test('the archive that answered before is asked before the others', () {
    PreferencesService.instanceSync!.setXprsArchiveAnswered('X3N5K5', 1);
    expect(XprsCatchup.instance.likeliest(['X36XK2', 'X3J0YH', 'X3N5K5']),
        ['X3N5K5', 'X36XK2', 'X3J0YH']);
  });

  test("a group nobody is looking at gets its next page at the floor",
      () async {
    PreferencesService.instanceSync!.xprsNamedArchivers = const ['X3ARK'];
    XprsArchive.instance.followedGroups = {'PICNIC'};
    addTearDown(() {
      XprsArchive.instance.followedGroups = const {};
      PreferencesService.instanceSync!.xprsNamedArchivers = const [];
    });
    await XprsCatchup.instance.tick(_self);
    final first = aired.where((w) => w.contains('only:PICNIC')).toList();
    expect(first, hasLength(1));
    XprsCatchup.instance.onResult(XprsPacket.parse(
        't:result f:X3ARK d:$_self ts:x '
        'r:${xprsIdentifier(XprsPacket.parse(first.single)!)} code:206 '
        'until:${xprsNowTs(now - const Duration(days: 1).inMilliseconds)}')!);
    now += const Duration(seconds: 5).inMilliseconds;
    await XprsCatchup.instance.tick(_self);
    expect(aired.where((w) => w.contains('only:PICNIC')), hasLength(1));
  });

  // An act lost on the way was older than every later ask's `since:`, and
  // came back only with a restart: a member kept an Embaixada folder outside
  // the group for as long as the app ran (2026-12-22).
  test("a group's roster is asked whole now and then, the acts alone",
      () async {
    PreferencesService.instanceSync!.xprsNamedArchivers = const ['X3ARK'];
    XprsArchive.instance.followedGroups = {'PICNIC'};
    addTearDown(() {
      XprsArchive.instance.followedGroups = const {};
      PreferencesService.instanceSync!.xprsNamedArchivers = const [];
    });
    List<XprsPacket> asks() => [
          for (final w in aired)
            if (w.contains('only:PICNIC')) XprsPacket.parse(w)!
        ];
    void answer(String code) => XprsCatchup.instance.onResult(XprsPacket.parse(
        't:result f:X3ARK d:$_self ts:x '
        'r:${xprsIdentifier(asks().last)} code:$code')!);
    Future<void> next() async {
      final n = asks().length;
      for (var i = 0; i < 30 && asks().length == n; i++) {
        now += const Duration(minutes: 1).inMilliseconds;
        await XprsCatchup.instance.tick(_self);
      }
    }

    await XprsCatchup.instance.tick(_self);
    expect(asks().single['kind'], contains('message'));
    answer('200');
    final markAt = now;
    await next();
    expect(asks().last['kind'], contains('message'), reason: 'the talk since');
    expect(xprsParseTs(asks().last['since']), markAt);
    answer('200');
    now += XprsCatchup.rosterEvery.inMilliseconds;
    await next();
    final roster = asks().last;
    expect(roster['kind'], 'identity,moderate');
    expect(xprsParseTs(roster['since']),
        lessThanOrEqualTo(now - const Duration(days: 6).inMilliseconds),
        reason: 'a fresh look: the archive serves the roster whole');
    answer('206 until:${xprsNowTs(now - 3600000)}');
    await next();
    expect(asks().last['kind'], contains('message'),
        reason: 'the roster is not paged; the talk goes on');
    expect(asks().last['until'], isNull);
  });

  // ── An archiver's directory, asked for when it is not heard (12.9) ────
  // Its `t:service`, which names the directory and the groups index, rides
  // its radio and LAN only; reached over the internet, it is asked for.
  Future<List<String>> directoryAsksAfterTicks(int ticks,
      {void Function()? beforeEach}) async {
    for (var i = 0; i < ticks; i++) {
      beforeEach?.call();
      await XprsCatchup.instance.tick(_self);
      // Answer whatever is in flight, so the one-ask gate opens. Twice: an
      // answer frees the slot, and the directory ask that waited for it
      // goes out then, to be answered in turn.
      for (var round = 0; round < 2; round++) {
        for (final w in List<String>.of(aired)) {
          final p = XprsPacket.parse(w);
          if (p == null || p.type != 'command') continue;
          XprsCatchup.instance.onResult(XprsPacket.parse(
              't:result f:${p['d']} d:$_self ts:x r:${xprsIdentifier(p)} code:200')!);
        }
        await Future<void>.delayed(Duration.zero);
      }
      now += const Duration(minutes: 11).inMilliseconds;
    }
    return aired.where((w) => w.contains('kind:service')).toList();
  }

  test('a chosen archiver not heard is asked for its own directory announcement',
      () async {
    PreferencesService.instanceSync!.xprsNamedArchivers = const ['X3ARK'];
    addTearDown(
        () => PreferencesService.instanceSync!.xprsNamedArchivers = const []);
    final asks = await directoryAsksAfterTicks(3);
    expect(asks, hasLength(1),
        reason: 'once, then not again within the half hour');
    final p = XprsPacket.parse(asks.single)!;
    expect(p['d'], 'X3ARK');
    expect(p['cmd'], 'history');
    expect(p['only'], 'X3ARK');
    expect(p['since'], isNotNull);
  });

  test('the archivers announced on Reticulum are asked too, not only the '
      'adopted one', () async {
    // The adopted one is far away and never answers; the others must still
    // be asked, or the groups ranking stays empty.
    PreferencesService.instanceSync!.xprsNamedArchivers = const ['X3FAR'];
    XprsCatchup.instance.announcedOverride =
        () => ['X3FAR', 'X3NEAR', _self, 'X3ALSO'];
    addTearDown(() {
      PreferencesService.instanceSync!.xprsNamedArchivers = const [];
      XprsCatchup.instance.announcedOverride = null;
    });
    final asks = await directoryAsksAfterTicks(5);
    final asked = <String?>[];
    for (final w in asks) {
      final d = XprsPacket.parse(w)!['d'];
      if (!asked.contains(d)) asked.add(d);
    }
    expect(asked, ['X3FAR', 'X3NEAR', 'X3ALSO'],
        reason: 'one a sweep, the chosen one first, never ourselves');
  });

  test('an archiver in earshot is not asked: the air brings its announcement',
      () async {
    PreferencesService.instanceSync!.xprsNamedArchivers = const [_station];
    addTearDown(
        () => PreferencesService.instanceSync!.xprsNamedArchivers = const []);
    _beacon(now, count: 0);
    final asks = await directoryAsksAfterTicks(1);
    expect(asks, isEmpty);
  });

  test('the directory ask goes out when the ask ahead of it is answered',
      () async {
    PreferencesService.instanceSync!.xprsNamedArchivers = const ['X3ARK'];
    addTearDown(
        () => PreferencesService.instanceSync!.xprsNamedArchivers = const []);
    // One sweep: its history ask takes the slot, the directory ask waits.
    await XprsCatchup.instance.tick(_self);
    expect(aired.where((w) => w.contains('kind:service')), isEmpty);
    final ahead = XprsPacket.parse(aired.single)!;
    XprsCatchup.instance.onResult(XprsPacket.parse(
        't:result f:X3ARK d:$_self ts:x r:${xprsIdentifier(ahead)} code:200')!);
    await Future<void>.delayed(Duration.zero);
    expect(aired.where((w) => w.contains('kind:service')), hasLength(1),
        reason: 'not a sweep later, when the slot is taken again');
  });

  test('a directory ask nobody answered is asked again after five minutes; '
      'an answered one waits the half hour', () async {
    PreferencesService.instanceSync!.xprsNamedArchivers = const ['X3ARK'];
    addTearDown(
        () => PreferencesService.instanceSync!.xprsNamedArchivers = const []);
    List<String> dirAsks() =>
        aired.where((w) => w.contains('kind:service')).toList();
    // Sweeps a minute apart, answering everything EXCEPT the directory ask.
    Future<void> sweep({bool answerDirectory = false}) async {
      await XprsCatchup.instance.tick(_self);
      for (var round = 0; round < 2; round++) {
        for (final w in List<String>.of(aired)) {
          final p = XprsPacket.parse(w);
          if (p == null || p.type != 'command') continue;
          if (!answerDirectory && w.contains('kind:service')) continue;
          XprsCatchup.instance.onResult(XprsPacket.parse(
              't:result f:${p['d']} d:$_self ts:x r:${xprsIdentifier(p)} code:200')!);
        }
        await Future<void>.delayed(Duration.zero);
      }
      now += const Duration(minutes: 1).inMilliseconds;
    }

    for (var i = 0; i < 4; i++) {
      await sweep();
    }
    expect(dirAsks(), hasLength(1), reason: 'not again within five minutes');
    for (var i = 0; i < 3; i++) {
      await sweep();
    }
    expect(dirAsks(), hasLength(2), reason: 'unanswered: asked again');
    for (var i = 0; i < 12; i++) {
      await sweep(answerDirectory: true);
    }
    expect(dirAsks(), hasLength(2), reason: 'answered: the half hour');
  });

  test('a station that reached us over the internet is asked for its '
      'directory, without a hub announce; a bare name is not', () async {
    XprsCatchup.instance
      ..announcedOverride = (() => const ['XPRS'])
      ..remoteOverride = (() => const ['X3PTZM', 'X1PERS', 'XPRS', 'X5GRUP']);
    addTearDown(() => XprsCatchup.instance
      ..announcedOverride = null
      ..remoteOverride = null);
    final asks = await directoryAsksAfterTicks(3);
    final asked = {for (final w in asks) XprsPacket.parse(w)!['d']};
    expect(asked, {'X3PTZM'},
        reason: 'a station; not a person, a group or a word');
  });

  test('an archiver heard only over the internet is still asked', () async {
    PreferencesService.instanceSync!.xprsNamedArchivers = const [_station];
    addTearDown(
        () => PreferencesService.instanceSync!.xprsNamedArchivers = const []);
    // Heard again before every sweep, as an archiver that keeps answering is.
    final asks = await directoryAsksAfterTicks(3,
        beforeEach: () => XprsMonitor.instance.offer(
            XprsPacket.parse(
                't:observation f:$_station serve:archive count:0')!,
            bearer: 'rns',
            selfCallsign: _self,
            nowMs: now));
    expect(asks, hasLength(1),
        reason: 'its t:service does not travel over Reticulum');
  });

  // ── An open group followed by name (7.3) ───────────────────────────────
  test('an open group this station follows is asked for by its name', () async {
    PreferencesService.instanceSync!.xprsNamedArchivers = const ['X3ARK'];
    XprsArchive.instance.followedGroups = {'PICNIC'};
    addTearDown(() {
      XprsArchive.instance.followedGroups = const {};
      PreferencesService.instanceSync!.xprsNamedArchivers = const [];
    });
    await XprsCatchup.instance.tick(_self);
    final ask = aired.where((w) => w.contains('only:PICNIC')).single;
    expect(ask, contains('cmd:history kind:'));
    expect(ask, contains('message'));
  });

  test('with no archiver named, a group is asked of the stations in earshot',
      () async {
    PreferencesService.instanceSync!.xprsNamedArchivers = const [];
    XprsArchive.instance.followedGroups = {'PICNIC'};
    addTearDown(() => XprsArchive.instance.followedGroups = const {});
    _beacon(now, count: 0);
    await XprsCatchup.instance.tick(_self);
    final ask = aired.where((w) => w.contains('only:PICNIC')).toList();
    expect(ask, isNotEmpty);
    expect(ask.first, contains('d:$_station'));
  });

  test('a group just opened is asked for at once, past the archiver floor',
      () async {
    PreferencesService.instanceSync!.xprsNamedArchivers = const [];
    XprsArchive.instance.followedGroups = {'PICNIC'};
    addTearDown(() => XprsArchive.instance.followedGroups = const {});
    _beacon(now, count: 0);
    await XprsCatchup.instance.tick(_self);
    final first = XprsPacket.parse(
        aired.where((w) => w.contains('only:PICNIC')).single)!;
    XprsCatchup.instance.onResult(XprsPacket.parse(
        't:result f:$_station d:$_self ts:x r:${xprsIdentifier(first)} code:200')!);
    // A second group, opened a minute later: the station was asked a minute
    // ago, which the floor alone would make wait ten.
    now += const Duration(minutes: 1).inMilliseconds;
    XprsArchive.instance.followedGroups = {'PICNIC', 'CHOIR'};
    XprsCatchup.instance.askNow('CHOIR');
    await XprsCatchup.instance.tick(_self);
    expect(aired.where((w) => w.contains('only:CHOIR')), hasLength(1));
  });

  // ── A station followed by callsign (XPRS.md 12.12.2) ────────────────────
  //
  // On the internet there is no broadcast to hear: a device's status reaches
  // a phone out of its earshot only because its controller deposited it with
  // an archiver and the phone asks that archiver for it.
  group('a followed station', () {
    const device = 'X4PL3M';
    const archiver = 'X3ARK';

    setUp(() {
      PreferencesService.instanceSync!.xprsNamedArchivers = const [archiver];
      XprsArchive.instance.followedStations = {device};
    });
    tearDown(() {
      PreferencesService.instanceSync!.xprsNamedArchivers = const [];
      XprsArchive.instance.followedStations = const {};
    });

    List<String> fetches() =>
        aired.where((w) => w.contains('only:$device')).toList();

    test('out of earshot, it is fetched from the chosen archiver', () async {
      await XprsCatchup.instance.tick(_self);
      final ask = fetches().single;
      expect(ask, contains('d:$archiver'));
      expect(ask, contains('cmd:history kind:identity,observation'));
      expect(ask, isNot(contains('scope:local')),
          reason: 'a directed ask; scope:local never leaves (12.12.2)');
      final since = RegExp(r'since:(\S+)').firstMatch(ask)!.group(1)!;
      expect(xprsParseTs(since),
          now - XprsCatchup.followFirstWindow.inMilliseconds);
    });

    test('in earshot, the air already carries it: no fetch', () async {
      XprsMonitor.instance.offer(
          XprsPacket.parse('t:observation f:$device state:on')!,
          bearer: 'ble',
          selfCallsign: _self,
          nowMs: now);
      await XprsCatchup.instance.tick(_self);
      expect(fetches(), isEmpty);
    });

    test('never two unanswered asks to one archiver', () async {
      await XprsCatchup.instance.tick(_self);
      expect(aired, hasLength(1),
          reason: 'the conversation\'s ask waits for this one\'s answer');
      now += const Duration(seconds: 20).inMilliseconds;
      await XprsCatchup.instance.tick(_self);
      expect(aired, hasLength(1));

      final ask = XprsPacket.parse(fetches().single)!;
      XprsCatchup.instance.onResult(XprsPacket.parse(
          't:result f:$archiver d:$_self ts:x r:${xprsIdentifier(ask)} '
          'code:200')!);
      now += XprsCatchup.followEveryHidden.inMilliseconds +
          const Duration(minutes: 1).inMilliseconds;
      await sweepTwice();
      expect(fetches(), hasLength(2), reason: 'answered, and a period later');
    });

    test('a 206 continues before the oldest row the page brought', () async {
      await XprsCatchup.instance.tick(_self);
      final ask = XprsPacket.parse(fetches().single)!;
      final oldest = now - const Duration(hours: 3).inMilliseconds;
      XprsCatchup.instance.noteHeard(XprsPacket.parse(
          't:observation f:$device volt:1V ts:${xprsNowTs(oldest)}')!);
      XprsCatchup.instance.onResult(XprsPacket.parse(
          't:result f:$archiver d:$_self ts:x r:${xprsIdentifier(ask)} '
          'code:206')!);
      now += const Duration(minutes: 11).inMilliseconds; // the archiver's floor
      await sweepTwice();
      final next = fetches().last;
      expect(fetches(), hasLength(2));
      expect(
          xprsParseTs(RegExp(r'until:(\S+)').firstMatch(next)!.group(1)!),
          oldest ~/ 1000 * 1000);
      expect(XprsCatchup.instance.followRows, 1);
    });

    test('nothing chosen, nothing fetched', () async {
      PreferencesService.instanceSync!.xprsNamedArchivers = const [];
      await XprsCatchup.instance.tick(_self);
      expect(fetches(), isEmpty);
    });
  });

  // ── The person on their other devices (XprsOwnDevices) ──────────────────
  // What they said on the desktop, or before this phone was theirs, is kept
  // by the desktop's X3: asked of it, as the person, with no kind, and never
  // held back by the floor a stranger's archiver gets.
  group('the person on another device', () {
    const desk = 'X3DESK';
    setUp(() {
      XprsOwnDevices.instance
        ..resetForTest()
        ..loadSiblings = () => const [desk];
    });
    tearDown(() {
      XprsOwnDevices.instance
        ..resetForTest()
        ..loadSiblings = () => const [];
    });

    List<String> asks() =>
        aired.where((w) => w.contains('only:$_self')).toList();

    test('asked of the other X3 as the person, everything, far back', () async {
      await XprsCatchup.instance.tick(_self);
      final ask = asks().single;
      expect(ask, contains('f:$_self'));
      expect(ask, contains('d:$desk'));
      expect(ask, isNot(contains('kind:')));
      final since = RegExp(r'since:(\S+)').firstMatch(ask)!.group(1)!;
      expect(xprsParseTs(since),
          now - XprsCatchup.selfFirstWindow.inMilliseconds);
    });

    test('answered, the next ask a period later starts at that one', () async {
      await XprsCatchup.instance.tick(_self);
      final first = XprsPacket.parse(asks().single)!;
      final firstAt = now;
      XprsCatchup.instance.onResult(XprsPacket.parse(
          't:result f:$desk d:$_self ts:x r:${xprsIdentifier(first)} '
          'code:200')!);
      now += XprsCatchup.followEveryHidden.inMilliseconds +
          const Duration(minutes: 1).inMilliseconds;
      await XprsCatchup.instance.tick(_self);
      expect(asks(), hasLength(2));
      final since = RegExp(r'since:(\S+)').firstMatch(asks().last)!.group(1)!;
      expect(xprsParseTs(since), firstAt ~/ 1000 * 1000);
    });

    test('one device: nothing asked about the person', () async {
      XprsOwnDevices.instance
        ..resetForTest()
        ..loadSiblings = () => const [];
      await XprsCatchup.instance.tick(_self);
      expect(asks(), isEmpty);
    });
  });

  // ── Names (12.9.4: bulk gossip is the history replay) ───────────────────
  // Search finds people, stations and groups this device never heard because
  // the archivers it leans on are asked for every identity they hold, from
  // where that archiver's last answer ended.
  group('names', () {
    const archiver = 'X3ARK';

    setUp(() {
      PreferencesService.instanceSync!
        ..xprsNamedArchivers = const [archiver]
        ..xprsCatchupMarks = {};
      // The names alone: the conversation poll would take the slot first
      // (pinned by 'a neighbour is asked for the conversation before any
      // names are fetched').
      XprsCatchup.instance.pollsConversation = false;
    });
    tearDown(() {
      PreferencesService.instanceSync!.xprsNamedArchivers = const [];
      XprsCatchup.instance.pollsConversation = true;
    });

    /// Answer every ask still out, so the next one is not held behind it
    /// (one ask in flight per station, 12.10.2).
    void answerAll(int code) {
      for (final w in aired) {
        final p = XprsPacket.parse(w)!;
        XprsCatchup.instance.onResult(XprsPacket.parse(
            't:result f:${p['d']} d:$_self ts:x r:${xprsIdentifier(p)} '
            'code:$code')!);
      }
    }

    List<String> asks() =>
        aired.where((w) => w.contains('cmd:history kind:identity since:')).toList();

    test('an archiver is asked for every identity, a year back the first time',
        () async {
      await XprsCatchup.instance.tick(_self);
      final ask = asks().single;
      expect(ask, contains('d:$archiver'));
      expect(ask, isNot(contains('only:')),
          reason: 'every callsign it knows, not one');
      expect(ask, isNot(contains('scope:local')));
      final since = RegExp(r'since:(\S+)').firstMatch(ask)!.group(1)!;
      expect(xprsParseTs(since),
          now - XprsCatchup.namesFirstWindow.inMilliseconds);
    });

    test('an answer is remembered across a restart, per archiver', () async {
      await XprsCatchup.instance.tick(_self);
      final ask = XprsPacket.parse(asks().single)!;
      final askedAt = now;
      XprsCatchup.instance.onResult(XprsPacket.parse(
          't:result f:$archiver d:$_self ts:x r:${xprsIdentifier(ask)} '
          'code:200')!);
      expect(PreferencesService.instanceSync!.xprsCatchupMarks['names@$archiver'],
          askedAt ~/ 1000);
      // A restart forgets everything in memory; the mark stays.
      XprsCatchup.instance.debugReset();
      now += XprsCatchup.namesEvery.inMilliseconds;
      await XprsCatchup.instance.tick(_self);
      final next = asks().last;
      expect(asks(), hasLength(2));
      expect(xprsParseTs(RegExp(r'since:(\S+)').firstMatch(next)!.group(1)!),
          askedAt ~/ 1000 * 1000);
    });

    test('not asked again inside the period, unless somebody is searching',
        () async {
      await XprsCatchup.instance.tick(_self);
      final ask = XprsPacket.parse(asks().single)!;
      XprsCatchup.instance.onResult(XprsPacket.parse(
          't:result f:$archiver d:$_self ts:x r:${xprsIdentifier(ask)} '
          'code:404')!);
      now += const Duration(minutes: 11).inMilliseconds;
      await XprsCatchup.instance.tick(_self);
      expect(asks(), hasLength(1), reason: 'names are re-announced half-hourly');
      answerAll(200);
      XprsCatchup.instance.askNames();
      await XprsCatchup.instance.tick(_self);
      expect(asks(), hasLength(2), reason: 'a person is looking at Search');
    });

    test("a 206 continues from the page's oldest row, not from noise heard "
        'meanwhile', () async {
      await XprsCatchup.instance.tick(_self);
      final ask = XprsPacket.parse(asks().single)!;
      final pageOldest = now - const Duration(hours: 2).inMilliseconds;
      // The page: two identities the archiver replayed.
      for (final t in [now - const Duration(minutes: 30).inMilliseconds, pageOldest]) {
        XprsCatchup.instance.noteHeard(XprsPacket.parse(
            't:identity f:X1P${t % 97} ts:${xprsNowTs(t)} nick:p')!);
      }
      // Heard meanwhile: a neighbour's identity relayed, and a clockless
      // board's stamped years ago. Neither is on the page.
      XprsCatchup.instance.noteHeard(XprsPacket.parse(
          't:identity f:X1REL ts:${xprsNowTs(now - const Duration(days: 3).inMilliseconds)} '
          'via:X1WATT')!);
      XprsCatchup.instance.noteHeard(XprsPacket.parse(
          't:identity f:X3OLD ts:2001-01-01_00:00:00')!);
      XprsCatchup.instance.onResult(XprsPacket.parse(
          't:result f:$archiver d:$_self ts:x r:${xprsIdentifier(ask)} '
          'code:206')!);
      now += const Duration(minutes: 11).inMilliseconds;
      await XprsCatchup.instance.tick(_self);
      final next = asks().last;
      expect(asks(), hasLength(2));
      expect(xprsParseTs(RegExp(r'until:(\S+)').firstMatch(next)!.group(1)!),
          pageOldest ~/ 1000 * 1000);
    });

    test('a names ask lost on the way is asked again soon, not in half an hour',
        () async {
      await XprsCatchup.instance.tick(_self);
      expect(asks(), hasLength(1));
      // No answer at all: the packet never reached the archiver.
      now += XprsCatchup.followEveryHidden.inMilliseconds +
          const Duration(minutes: 1).inMilliseconds;
      expect(XprsCatchup.followEveryHidden < XprsCatchup.namesEvery, isTrue);
      await XprsCatchup.instance.tick(_self);
      expect(asks(), hasLength(2));
    });

    test('a 429 holds it back', () async {
      await XprsCatchup.instance.tick(_self);
      final ask = XprsPacket.parse(asks().single)!;
      XprsCatchup.instance.onResult(XprsPacket.parse(
          't:result f:$archiver d:$_self ts:x r:${xprsIdentifier(ask)} '
          'code:429')!);
      XprsCatchup.instance.askNames();
      await XprsCatchup.instance.tick(_self);
      expect(asks(), hasLength(1), reason: "the archiver's authority (12.10.2)");
      expect(PreferencesService.instanceSync!.xprsCatchupMarks
          .containsKey('names@$archiver'), isFalse);
    });
  });

  // ── The C61, 2026-09-15 ─────────────────────────────────────────────────
  //
  // A phone polled its archiver every 25 s and never received the one reply
  // held for it: the cursor came from rows the ARCHIVER wrote, an old one of
  // those heard mid-ask pulled `until:` hours back over the gap, and every
  // refusal was followed by another ask 25 s later.
  group('the page is what arrived', () {
    Future<XprsPacket> firstAsk() async {
      _beacon(now, count: 3);
      await XprsCatchup.instance.tick(_self);
      return XprsPacket.parse(aired.last)!;
    }

    void result(XprsPacket ask, int code) =>
        XprsCatchup.instance.onResult(XprsPacket.parse(
            't:result f:$_station d:$_self ts:x r:${xprsIdentifier(ask)} '
            'code:$code')!);

    int? untilOf(String wire) {
      final m = RegExp(r'until:(\S+)').firstMatch(wire);
      return m == null ? null : xprsParseTs(m.group(1));
    }

    test('the cursor is the oldest packet received, whoever wrote it', () async {
      final ask = await firstAsk();
      final oldest = now - 1800000;
      _replay('X1UDP4', now - 600000);
      _replay('X1UDP4', oldest); // a third party's mail to us, the oldest
      _replay(_station, now - 900000);
      result(ask, 206);
      await XprsCatchup.instance.tick(_self);
      expect(aired, hasLength(2));
      // The boundary second is asked again: parts of one message share a ts:.
      expect(untilOf(aired.last), (oldest ~/ 1000) * 1000 + 1000);
    });

    // The C61 asking TANK2, 2026-12-01: with a week-back ask out on every
    // phone at once, another station's Global replay (an original, old,
    // inside the window) arrived during TANK2's page and became its
    // "oldest", and the continuation skipped two days of Regional talk. The
    // station says where its page stopped, and that is the cursor.
    test("the station's own until: on the 206 wins over what was heard",
        () async {
      final ask = await firstAsk();
      final pageOldest = now - 600000;
      _replay(_station, now - 300000);
      _replay(_station, pageOldest);
      // Somebody else's replay to somebody else, two days old.
      _replay('X1NRRD', now - 2 * 86400000, to: 'X1OTHER');
      XprsCatchup.instance.onResult(XprsPacket.parse(
          't:result f:$_station d:$_self ts:x r:${xprsIdentifier(ask)} '
          'code:206 until:${xprsNowTs(pageOldest)}')!);
      await XprsCatchup.instance.tick(_self);
      expect(untilOf(aired.last), (pageOldest ~/ 1000) * 1000 + 1000);
    });

    test('a relayed or re-aired old packet is not part of the page', () async {
      final ask = await firstAsk();
      _replay('X1UDP4', now - 600000);
      // The archiver re-airing held mail to us while we ask: via:, not a replay.
      _replay(_station, now - 5 * 3600000, extra: ' via:$_station');
      result(ask, 206);
      await XprsCatchup.instance.tick(_self);
      expect(untilOf(aired.last), ((now - 600000) ~/ 1000) * 1000 + 1000,
          reason: 'the cursor must not jump over what the page did not cover');
    });

    test('live traffic heard during the ask is not part of the page', () async {
      final ask = await firstAsk();
      _replay('X1UDP4', now - 600000);
      _replay('X1UDP4', now - 5000); // said just now: not history
      result(ask, 206);
      await XprsCatchup.instance.tick(_self);
      expect(untilOf(aired.last), ((now - 600000) ~/ 1000) * 1000 + 1000);
    });

    test('a 429 mid-chain holds the continuation back', () async {
      var ask = await firstAsk();
      _replay('X1UDP4', now - 600000);
      result(ask, 206);
      await XprsCatchup.instance.tick(_self);
      ask = XprsPacket.parse(aired.last)!;
      result(ask, 429);
      final n = aired.length;
      now += const Duration(seconds: 25).inMilliseconds;
      await XprsCatchup.instance.tick(_self);
      expect(aired, hasLength(n),
          reason: 'refused, and asked again 25 s later: the loop the C61 ran');
    });

    test('new mail is asked for ahead of an unfinished backfill', () async {
      final ask = await firstAsk();
      final firstSince = xprsParseTs(ask['since']);
      _replay('X1UDP4', now - 3 * 24 * 3600000);
      result(ask, 206); // days of backlog left
      await XprsCatchup.instance.tick(_self); // the continuation
      final cont = XprsPacket.parse(aired.last)!;
      result(cont, 206);
      // The period passes: a NEW window, from where the first one began to
      // now, goes out before the backfill resumes.
      now += const Duration(minutes: 11).inMilliseconds;
      _beacon(now, count: 4);
      await XprsCatchup.instance.tick(_self);
      final fresh = XprsPacket.parse(aired.last)!;
      expect(fresh['until'], isNull, reason: 'the newest window reaches now');
      expect(xprsParseTs(fresh['since']), greaterThan(firstSince!),
          reason: 'it starts where the first window ended, not a week back');
    });

    test('the mark moves only when every window is answered', () async {
      final prefs = PreferencesService.instanceSync!;
      final ask = await firstAsk();
      _replay('X1UDP4', now - 600000);
      result(ask, 206);
      final before = prefs.xprsCatchupMarks[_station];
      await XprsCatchup.instance.tick(_self);
      result(XprsPacket.parse(aired.last)!, 200);
      expect(prefs.xprsCatchupMarks[_station], isNot(before));
      expect(prefs.xprsCatchupMarks[_station], xprsParseTs(ask['ts'])! ~/ 1000,
          reason: 'the whole window up to the first ask is answered for');
    });
  });
}
