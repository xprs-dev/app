/*
 * XprsHistoryServer tests — the cmd:history responder: 404 with the
 * command's id, 202 → replay (the records, via: added) → 200/206 paging, only: filter,
 * metering tiers, one-replay-in-flight, and advert-echo dedup. A replayed
 * record carries this station in via: (XPRS.md 11.2.1).
 */
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:reticulum/reticulum.dart' show XprsCrypto;
import 'package:xprs/services/xprs/xprs_archive.dart';
import 'package:xprs/services/xprs/xprs_gossip.dart';
import 'package:xprs/services/xprs/xprs_group_read.dart';
import 'package:xprs/services/xprs/xprs_groups.dart';
import 'package:xprs/util/nostr_crypto.dart';
import 'package:hex/hex.dart';
import 'package:xprs/services/xprs/xprs_history_server.dart';
import 'package:xprs/services/xprs/xprs_sig.dart';
import 'package:xprs/services/xprs/xprs_folder.dart';
import 'package:xprs/services/xprs/xprs_files.dart';
import 'package:xprs/services/xprs/xprs_id.dart';
import 'package:xprs/services/xprs/xprs_ingest.dart';
import 'package:xprs/services/xprs/xprs_packet.dart';
import 'package:xprs/services/xprs/xprs_publisher.dart';
import 'package:xprs/services/xprs/xprs_vocab.dart';
import 'package:xprs/services/xprs/xprs_monitor.dart';
import 'package:xprs_core/src/services/xprs/xprs_same_station.dart';
import 'package:xprs_core/src/services/xprs/xprs_group_keys.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xprs/services/preferences_service.dart';

import 'support/founded_group.dart';

final BigInt _d =
    BigInt.parse('1234567890abcdef1234567890abcdef', radix: 16);

XprsPacket _p(String wire) => XprsPacket.parse(wire)!;

/// A bearer that only records. Two of these stand in for "this device has
/// more than one radio", which is the whole point of the test below.
class _RecordingBearer implements XprsBearer {
  _RecordingBearer(this.name);
  @override
  final String name;
  @override
  String get archiveBearer => name;
  @override
  bool get shortRange => true;
  @override
  Future<bool> get active async => true;
  final List<String> sent = [];
  final List<Duration?> ttls = [];
  @override
  Future<XprsSendResult> send(String wire,
      {required int part, String slot = 'status', Duration? ttl, bool datagram = false, bool verbatim = false}) async {
    sent.add(wire);
    ttls.add(ttl);
    return XprsSendResult.sent;
  }
}


void main() {
  late Directory tmp;
  late XprsArchive a;
  late XprsHistoryServer srv;
  late List<(String key, String wire)> aired;


  setUp(() async {
    // This station answers for other people, which since the archiver tiers
    // (XPRS.md 12) is a deliberate choice rather than the default: a private
    // station serves a stranger only its own publications.
    SharedPreferences.setMockInitialValues({'flutter.xprs.public': true});
    await PreferencesService.instance();
    tmp = Directory.systemTemp.createTempSync('xprshist');
    a = XprsArchive.instance;
    a
      ..selfCallsign = 'X1SELF'
      ..keyResolver = null
      ..maxBytes = 500 * 1024 * 1024
      ..maxAgeDays = 365
      ..init('${tmp.path}/xprs_archive.zx');
    srv = XprsHistoryServer.instance;
    srv.reset();
    // Who was heard where is the answer lane's evidence: none carried over.
    XprsMonitor.instance.debugReset();
    srv.signingKey = () => _d;
    aired = [];
    srv.txOverride = (key, bytes, ttl) async {
      aired.add((key, utf8.decode(bytes)));
      return true;
    };
    srv.install();
  });

  tearDown(() {
    XprsIngest.onCommand = null;
    srv.txOverride = null;
    a.close();
    tmp.deleteSync(recursive: true);
  });

  void seed(int n, {String from = 'X1AAA', int startMin = 0}) {
    for (var i = 0; i < n; i++) {
      final min = startMin + i;
      a.admit(
          _p('t:info f:$from ts:2026-08-13_10:${min.toString().padLeft(2, '0')}'
              ':00 m:packet number $i'),
          bearer: 'ble',
          nowMs: 1000 + i);
    }
    a.flush(nowMs: 100000);
  }

  void ask(String wire) => XprsIngest.heard(_p(wire),
      bearer: 'ble', selfCallsign: 'X1SELF', rssi: -60);

  /// The same command arriving off the Reticulum hub lane.
  void ask2(String wire) => XprsIngest.heard(_p(wire),
      bearer: 'rns', selfCallsign: 'X1SELF', rssi: 0);

  List<XprsPacket> results() => [
        for (final e in aired)
          if (e.$1.startsWith('xprs-hist:c')) _p(e.$2)
      ];

  test('empty window: one signed 404 carrying the command id', () {
    final cmd = _p('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:00 '
        'cmd:history since:2027-01-01_00:00:00');
    ask(cmd.encode());
    expect(aired, hasLength(1));
    final r = results().single;
    expect(r['code'], '404');
    expect(r['r'], xprsIdentifier(cmd));
    expect(r['sig'], isNotNull);
    expect(r['d'], 'X1BBB');
  });

  test('202, byte-identical page, 206 when more held, continuation to 200',
      () {
    seed(14);
    fakeAsync((async) {
      // until: bounds the window so the command itself stays out of it.
      ask('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
          'until:2026-08-13_11:00:00');
      expect(results().single['code'], '202');
      async.elapse(const Duration(seconds: 30));
      final wires = [
        for (final e in aired)
          if (!e.$1.startsWith('xprs-hist:c')) e.$2
      ];
      expect(wires, hasLength(12));
      // Newest first, and what was admitted with this station in via:
      // (11.2.1): outside the signature and the identifier, so the record
      // is the same record, and a listener does not read its author as
      // standing here (far-away people listed as Nearby, 2026-12-07).
      expect(wires.first, contains('m:packet number 13'));
      expect(wires.last, contains('m:packet number 2'));
      for (final w in wires) {
        expect(_p(w)['via'], 'X1SELF');
        expect(xprsIdentifier(_p(w)),
            xprsIdentifier(_p(w).without({'via'})));
      }
      expect(results().last['code'], '206');
      // And it says where the page stopped (11.2.1): the asker hears other
      // stations' replays too and cannot tell them from this one's.
      expect(results().last['until'], '2026-08-13_10:02:00');

      // Continue: until = oldest ts received (10:02). Different command id.
      aired.clear();
      ask('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:01:00 cmd:history '
          'until:2026-08-13_10:02:00');
      async.elapse(const Duration(seconds: 10));
      final tail = [
        for (final e in aired)
          if (!e.$1.startsWith('xprs-hist:c')) e.$2
      ];
      expect(tail, hasLength(2));
      expect(results().last['code'], '200');
    });
  });

  // TANK2 and the C61, 2026-12-01: two private phones on one table, each
  // asking the other for the conversation every ten minutes, and the
  // Regional rooms still different for days -- because a private station
  // answered a stranger from its own words alone, never from the rooms it
  // keeps. A room is undirected talk said to everybody in range: it is
  // served to whoever asks, public archiver or not (XPRS.md 12). Mail and a
  // closed group's talk still are not.
  test('a private station serves the rooms it keeps, not anybody\'s mail',
      () async {
    await PreferencesService.instanceSync!.setXprsPublicArchiver(false);
    addTearDown(
        () => PreferencesService.instanceSync!.setXprsPublicArchiver(true));
    a.admit(
        _p('t:message f:X1WATT ts:2026-08-13_10:00:00 scope:regional '
            'm:Zwingenberg, Bergstrasse'),
        bearer: 'lan',
        nowMs: 1000);
    a.admit(
        _p('t:message f:MTB887A3E8 ts:2026-08-13_10:01:00 scope:regional '
            'zmid:b887a3e83a5dba25 via:X3SEP2 m:super glatt'),
        bearer: 'ble',
        nowMs: 1001);
    a.admit(_p('t:message f:X1SELF ts:2026-08-13_10:02:00 m:mine'),
        bearer: 'ble', own: true, nowMs: 1002);
    a.admit(_p('t:message f:X1WATT d:X1BEA ts:2026-08-13_10:03:00 m:just us'),
        bearer: 'lan', nowMs: 1003);
    a.admit(_p('t:message f:X1BEA d:X5FAM1 ts:2026-08-13_10:04:00 m:family'),
        bearer: 'lan', nowMs: 1004);
    a.admit(_p('t:status f:X1BEA ts:2026-08-13_10:05:00 m:new here'),
        bearer: 'lan', nowMs: 1005);
    a.admit(_p('t:reaction f:X1BEA ts:2026-08-13_10:06:00 add:like r:7969a7'),
        bearer: 'lan', nowMs: 1006);
    a.flush(nowMs: 100000);
    fakeAsync((async) {
      ask('t:command f:X1TANK d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
          'kind:message,moderate,status,reaction since:2026-08-13_09:00:00 '
          'until:2026-08-13_11:00:00');
      async.elapse(const Duration(seconds: 30));
      final wires = [
        for (final e in aired)
          if (!e.$1.startsWith('xprs-hist:c')) e.$2
      ];
      expect(wires.where((w) => w.contains('m:Zwingenberg')), hasLength(1));
      expect(wires.where((w) => w.contains('m:super glatt')), hasLength(1));
      expect(wires.where((w) => w.contains('m:mine')), hasLength(1));
      expect(wires.where((w) => w.contains('m:new here')), hasLength(1),
          reason: 'a status is read later by whoever was away (16)');
      expect(wires.where((w) => w.contains('add:like r:7969a7')), hasLength(1),
          reason: 'and so is a like of it (7.5)');
      expect(wires.where((w) => w.contains('m:just us')), isEmpty,
          reason: 'mail is held for its addressee, never offered (12.1)');
      expect(wires.where((w) => w.contains('m:family')), isEmpty,
          reason: 'a closed group is its members\' business (26.4)');
      expect(results().last['code'], '200');
    });
  });

  // A page thinned by what may not leave on this bearer is still a page:
  // more was held, so 206 and where it stopped. Counting after the drop
  // answered 200 and closed a window that still held older records.
  test('a page thinned by scope still says 206 and where it stopped', () {
    for (var i = 0; i < 14; i++) {
      final min = i.toString().padLeft(2, '0');
      // The two newest are Local-room talk heard on the LAN.
      final local = i >= 12 ? ' scope:local' : '';
      a.admit(_p('t:info f:X1AAA ts:2026-08-13_10:$min:00$local m:n$i'),
          bearer: 'lan', nowMs: 1000 + i);
    }
    a.flush(nowMs: 100000);
    fakeAsync((async) {
      // Asked over Reticulum: a Local record may not leave on it.
      ask2('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
          'kind:info until:2026-08-13_11:00:00');
      async.elapse(const Duration(seconds: 30));
      final wires = [
        for (final e in aired)
          if (!e.$1.startsWith('xprs-hist:c')) e.$2
      ];
      expect(wires.where((w) => w.contains('scope:local')), isEmpty);
      expect(wires, hasLength(10));
      expect(results().last['code'], '206');
      expect(results().last['until'], '2026-08-13_10:02:00');
    });
  });

  // 26.4: a member who joined late, or was away, reads a closed group's talk
  // from another member. A private station (Public archiver off) keeps that
  // talk as its own mail, and serves it to a fellow member asking `only:` the
  // group; anybody else still gets this station's own publications only.
  group('a closed group, asked by a member', () {
    final adm = TestPerson('X1ADMN');
    late String g;
    late TestGroup group;
    final keys = <String, ({BigInt d, Uint8List pub})>{};
    ({BigInt d, Uint8List pub}) keyFor(String c) => keys.putIfAbsent(c, () {
          final kp = NostrCrypto.generateKeyPair();
          var d = BigInt.zero;
          for (final b in HEX.decode(kp.privateKeyHex)) {
            d = (d << 8) | BigInt.from(b);
          }
          return (d: d, pub: Uint8List.fromList(HEX.decode(kp.publicKeyHex)));
        });
    void join(String who, String at) {
      final grant = group.act('grant:$who', '2026-08-13_09:00:00');
      XprsGroups.instance.offer(grant);
      XprsGroups.instance.offer(xprsSign(
          _p('t:moderate f:$who d:$g ts:$at r:${xprsIdentifier(grant)} accept:member'),
          keyFor(who).d));
    }

    setUp(() async {
      await PreferencesService.instanceSync!.setXprsPublicArchiver(false);
      XprsGroups.instance
        ..clear()
        ..keyResolver = (c) => c == adm.call ? adm.pub : keyFor(c).pub;
      group = TestGroup.found(adm,
          nowMs: DateTime.parse('2026-08-01T00:00:00Z').millisecondsSinceEpoch);
      g = group.call;
      join('X1SELF', '2026-08-13_09:01:00');
      join('X1CAI', '2026-08-13_09:02:00');
      a.admit(_p('t:message f:X1BEA d:$g ts:2026-08-13_10:00:00 m:lunch on sunday'),
          bearer: 'ble', nowMs: 1000);
      a.flush(nowMs: 100000);
    });
    tearDown(() async {
      XprsGroups.instance.clear();
      await PreferencesService.instanceSync!.setXprsPublicArchiver(true);
    });

    List<String> replayed(FakeAsync async, String asker) {
      aired.clear();
      ask('t:command f:$asker d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
          'kind:message only:$g until:2026-08-13_11:00:00');
      async.elapse(const Duration(seconds: 30));
      return [
        for (final e in aired)
          if (!e.$1.startsWith('xprs-hist:c')) e.$2
      ];
    }

    test('a fellow member gets what was said', () {
      fakeAsync((async) {
        expect(replayed(async, 'X1CAI').single, contains('m:lunch on sunday'));
      });
    });

    // The founding names the group's key, name and archives (10.1): a page
    // of its talk is unreadable without it. A fresh reader of Embaixada got
    // its acts and never its founding (2026-12-22).
    test("the group's founding rides its page, first", () {
      a.admit(group.founding, bearer: 'ble', own: true, nowMs: 800);
      a.flush(nowMs: 100000);
      fakeAsync((async) {
        final page = replayed(async, 'X1CAI');
        expect(page.first, startsWith('t:identity f:$g'));
        expect(page.last, contains('m:lunch on sunday'));
      });
    });

    // n5 lost each Embaixada folder's founding from its archive to a rename
    // (an older collapse rule), and still held it in the group's record.
    test("the founding comes from the group's record when the archive lost it",
        () {
      final tmpK = Directory.systemTemp.createTempSync('xprskeys');
      addTearDown(() {
        XprsGroupKeys.instance.close();
        tmpK.deleteSync(recursive: true);
      });
      XprsGroupKeys.instance.init('${tmpK.path}/k.zx');
      final f = group.founding;
      XprsGroupKeys.instance.putAct(g, xprsIdentifier(f), f.encode(), 800);
      fakeAsync((async) {
        final page = replayed(async, 'X1CAI');
        expect(page.first, startsWith(f.encode()));
        expect(page.where((w) => w.startsWith(f.encode())), hasLength(1));
      });
    });

    // A reader who knew an Embaixada topic's folder and not the act that
    // lists it drew the folder as a group of its own (2026-12-22).
    test("a folder's page brings its group and the act listing it, first", () {
      final tmpK = Directory.systemTemp.createTempSync('xprskeys');
      addTearDown(() {
        XprsGroupKeys.instance.close();
        tmpK.deleteSync(recursive: true);
      });
      XprsGroupKeys.instance.init('${tmpK.path}/k.zx');
      final folder = TestGroup.found(adm,
          nowMs: DateTime.parse('2026-08-02T00:00:00Z').millisecondsSinceEpoch);
      final f = folder.call;
      final listing = group.act('grant:$f role:sub', '2026-08-13_09:30:00');
      expect(XprsGroups.instance.offer(listing), isTrue);
      expect(XprsGroups.instance.parents()[f], g);
      void keep(String call, XprsPacket p, int ts) => XprsGroupKeys.instance
          .putAct(call, xprsIdentifier(p), p.encode(), ts);
      keep(g, group.founding, 1);
      keep(g, listing, 2);
      keep(f, folder.founding, 3);
      a.admit(_p('t:message f:X1BEA d:$f ts:2026-08-13_10:05:00 m:antennas'),
          bearer: 'ble', nowMs: 1001);
      a.flush(nowMs: 100000);
      fakeAsync((async) {
        aired.clear();
        ask('t:command f:X1CAI d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
            'kind:message only:$f until:2026-08-13_11:00:00');
        async.elapse(const Duration(seconds: 30));
        final page = [
          for (final e in aired)
            if (!e.$1.startsWith('xprs-hist:c')) e.$2
        ];
        expect(page, hasLength(4), reason: page.join('\n'));
        expect(page[0], startsWith(group.founding.encode()));
        expect(page[1], startsWith(listing.encode()));
        expect(page[2], startsWith(folder.founding.encode()));
        expect(page[3], contains('m:antennas'));
      });
    });

    // A phone let into Embaixada had all 22 listings at once and drew the
    // folders one by one for minutes, as each one's own founding was fetched
    // (TANK2, 2026-12-23).
    test("a fresh look brings its folders' foundings and names", () {
      final tmpK = Directory.systemTemp.createTempSync('xprskeys');
      addTearDown(() {
        XprsGroupKeys.instance.close();
        tmpK.deleteSync(recursive: true);
      });
      XprsGroupKeys.instance.init('${tmpK.path}/k.zx');
      final folder = TestGroup.found(adm,
          nowMs: DateTime.parse('2026-08-02T00:00:00Z').millisecondsSinceEpoch);
      final f = folder.call;
      final listing = group.act('grant:$f role:sub', '2026-08-13_09:30:00');
      expect(XprsGroups.instance.offer(listing), isTrue);
      final ids = XprsGroups.instance.namedBy(f);
      expect(ids, [xprsIdentifier(folder.founding)]);
      void keep(String call, XprsPacket p, int ts) => XprsGroupKeys.instance
          .putAct(call, xprsIdentifier(p), p.encode(), ts);
      keep(g, listing, 2);
      keep(f, folder.founding, 3);
      List<String> pageOf(FakeAsync async, String kinds, String window) {
        aired.clear();
        ask('t:command f:X1CAI d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
            'kind:$kinds only:$g $window');
        async.elapse(const Duration(minutes: 2));
        return [
          for (final e in aired)
            if (!e.$1.startsWith('xprs-hist:c')) e.$2
        ];
      }

      bool founds(String w) => w.startsWith(folder.founding.encode());
      fakeAsync((async) {
        final page = pageOf(
            async, 'message,moderate,identity', 'since:2026-08-01_00:00:00');
        expect(page.where(founds), hasLength(1), reason: page.join('\n'));
        expect(page.indexWhere(founds),
            greaterThan(page.indexWhere((w) => w.startsWith(listing.encode()))),
            reason: 'after the act that lists it');
        // Not asked for, or only the news: not sent.
        expect(
            pageOf(async, 'message,moderate', 'since:2026-08-01_00:00:00')
                .where(founds),
            isEmpty);
        final now = DateTime.now().millisecondsSinceEpoch;
        expect(
            pageOf(async, 'message,moderate,identity',
                    'since:${xprsNowTs(now - 3600000)}')
                .where(founds),
            isEmpty);
      });
    });

    // n5's archive held 16 of Embaixada's 23 folder acts, its record all of
    // them; pages were served from the archive alone (2026-12-22).
    test("a group's whole roster rides its first page, from its record",
        () {
      final tmpK = Directory.systemTemp.createTempSync('xprskeys');
      addTearDown(() {
        XprsGroupKeys.instance.close();
        tmpK.deleteSync(recursive: true);
      });
      XprsGroupKeys.instance.init('${tmpK.path}/k.zx');
      // More folders than a page holds, none of them in the archive.
      final listings = [
        for (var i = 0; i < 24; i++)
          group.act(
              'grant:X5F${i.toString().padLeft(3, '0')} role:sub',
              '2026-08-13_09:${(10 + i).toString().padLeft(2, '0')}:00'),
      ];
      for (final (i, l) in listings.indexed) {
        XprsGroupKeys.instance.putAct(g, xprsIdentifier(l), l.encode(), i);
      }
      List<String> pageOf(FakeAsync async, String window) {
        aired.clear();
        ask('t:command f:X1CAI d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
            'kind:message,moderate only:$g $window');
        async.elapse(const Duration(minutes: 2));
        return [
          for (final e in aired)
            if (!e.$1.startsWith('xprs-hist:c')) e.$2
        ];
      }

      fakeAsync((async) {
        final page = pageOf(async, 'since:2026-08-01_00:00:00');
        for (final l in listings) {
          expect(page.where((w) => w.startsWith(l.encode())), hasLength(1),
              reason: 'every folder on the first page');
        }
        expect(page.where((w) => w.contains('m:lunch on sunday')), hasLength(1));
        final next = pageOf(async,
            'since:2026-08-01_00:00:00 until:2026-08-13_09:59:00');
        expect(next.where((w) => w.contains('role:sub')), isEmpty,
            reason: 'a later page carries the talk only');
        // A fresh look (a week back) is the whole roster, acts older than
        // the window too: a member joining a week after the folders were
        // made gets them all.
        final fresh = pageOf(async, 'since:2026-08-13_09:20:00');
        expect(fresh.where((w) => w.startsWith(listings.first.encode())),
            hasLength(1));
        // A short window is its acts alone.
        final now = DateTime.now().millisecondsSinceEpoch;
        final late = group.act('grant:X5LATE role:sub', xprsNowTs(now - 600000));
        XprsGroupKeys.instance
            .putAct(g, xprsIdentifier(late), late.encode(), 99);
        final short = pageOf(async, 'since:${xprsNowTs(now - 3600000)}');
        expect(short.where((w) => w.startsWith(late.encode())), hasLength(1));
        expect(short.where((w) => w.startsWith(listings.first.encode())),
            isEmpty);
      });
    });

    // Embaixada's 561 link cards were made in one morning (2026-12-23).
    test('a fresh look brings a message and its correction together', () {
      const at = '2026-08-13_10:21:00';
      final old = _p('t:message f:TG512345678 d:$g ts:$at zmid:1-3 m:https://a.example/x via:X2KARMA');
      a.admit(old, bearer: 'local', own: true, nowMs: 1000);
      a.admit(_p('t:message f:TG512345678 d:$g ts:2026-08-13_10:58:00 zmid:1-4 m:later words via:X2KARMA'),
          bearer: 'local', own: true, nowMs: 1001);
      final fix = _p('t:message f:TG512345678 d:$g ts:2026-08-14_10:00:00 edit:${xprsIdentifier(old)} m:https://a.example/x card via:X2KARMA');
      a.admit(fix, bearer: 'local', own: true, nowMs: 1002);
      // Somebody else's correction of it is nobody's.
      a.admit(_p('t:message f:TG599999999 d:$g ts:2026-08-14_11:00:00 edit:${xprsIdentifier(old)} m:not mine via:X2KARMA'),
          bearer: 'local', own: true, nowMs: 1003);
      a.flush(nowMs: 100000);
      List<String> page(FakeAsync async, String window) {
        aired.clear();
        ask('t:command f:X1CAI d:X1SELF ts:2026-08-15_12:00:00 cmd:history '
            'kind:message only:$g $window');
        async.elapse(const Duration(minutes: 1));
        return [for (final e in aired) if (!e.$1.startsWith('xprs-hist:c')) e.$2];
      }

      fakeAsync((async) {
        // The page before the day of the correction has it all the same.
        final p = page(async, 'until:2026-08-13_11:00:00');
        final i = p.indexWhere((w) => w.startsWith(old.encode()));
        expect(i, greaterThanOrEqualTo(0), reason: p.join('\n'));
        expect(p[i + 1], startsWith(fix.encode()), reason: p.join('\n'));
        expect(p.where((w) => w.contains('m:not mine')), isEmpty);
        expect(p.where((w) => w.contains('m:later words')), hasLength(1));
      });
    });

    // A member who joined read TG1255716829 where others read a name
    // (TANK2, 2026-12-23).
    test("the names of another network's people come with their words", () {
      a.admit(_p('t:identity f:TG512345678 nick:Pete ts:2026-08-01_10:00:00 via:X2KARMA'),
          bearer: 'local', own: true, nowMs: 1000);
      a.admit(_p('t:identity f:TG599999999 nick:Silent ts:2026-08-01_10:00:00 via:X2KARMA'),
          bearer: 'local', own: true, nowMs: 1000);
      a.admit(_p('t:message f:TG512345678 d:$g ts:2026-08-13_10:20:00 zmid:1-2 m:hello via:X2KARMA'),
          bearer: 'local', own: true, nowMs: 1001);
      a.flush(nowMs: 100000);
      fakeAsync((async) {
        aired.clear();
        ask('t:command f:X1CAI d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
            'kind:message,identity only:$g until:2026-08-13_11:00:00');
        async.elapse(const Duration(minutes: 1));
        final wires = [for (final e in aired) e.$2];
        expect(wires.where((w) => w.contains('nick:Pete')), hasLength(1),
            reason: wires.join('\n'));
        expect(wires.where((w) => w.contains('nick:Silent')), isEmpty);
      });
    });

    test('somebody outside the group does not', () {
      fakeAsync((async) {
        expect(replayed(async, 'X1EVE'), isEmpty);
      });
    });

    // 10.7.1: a public group is read by anyone, so a member serves its talk
    // to whoever asks; a private one still goes to members only.
    test('a public group is served to anybody', () {
      final tmpR = Directory.systemTemp.createTempSync('xprsread');
      addTearDown(() {
        XprsGroupRead.instance.close();
        tmpR.deleteSync(recursive: true);
      });
      XprsGroupRead.instance
        ..init('${tmpR.path}/r.zx')
        ..autoTend = false;
      XprsGroupRead.instance.takeKeyMessage(adm.call, 'nsec:- r:$g',
          tsMs: DateTime.parse('2026-08-13T11:00:00Z').millisecondsSinceEpoch);
      fakeAsync((async) {
        expect(replayed(async, 'X1EVE').single, contains('m:lunch on sunday'));
      });
    });
  });

  // 7.3: an open group is public. A private station that follows one serves
  // what it kept of it to whoever asks for it by name -- and naming a PERSON
  // in only: still serves none of their mail.
  group('an open group this station follows', () {
    setUp(() async {
      await PreferencesService.instanceSync!.setXprsPublicArchiver(false);
      XprsArchive.instance.followedGroups = {'PICNIC'};
      a.admit(_p('t:message f:X1BEA d:PICNIC ts:2026-08-13_10:00:00 m:picnic on saturday'),
          bearer: 'ble', nowMs: 1000);
      a.admit(_p('t:message f:X1CAI d:X1BEA ts:2026-08-13_10:01:00 m:a private word'),
          bearer: 'ble', nowMs: 1001);
      a.flush(nowMs: 100000);
    });
    tearDown(() async {
      XprsArchive.instance.followedGroups = const {};
      await PreferencesService.instanceSync!.setXprsPublicArchiver(true);
    });

    List<String> replayed(FakeAsync async, String only) {
      aired.clear();
      ask('t:command f:X1EVE d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
          'kind:message only:$only until:2026-08-13_11:00:00');
      async.elapse(const Duration(seconds: 30));
      return [
        for (final e in aired)
          if (!e.$1.startsWith('xprs-hist:c')) e.$2
      ];
    }

    // A post verifies against its author's key, and a closed group's roster
    // against its members' (10.1): a page of a group carries its authors'
    // identities first, as a page of sightings carries the observers'. A
    // station that never met X1DJ62 read every post of XPRS Bugs as a
    // stranger's and showed none (2026-12-10).
    test("the authors' identities ride the group's page, before their posts", () {
      a.admit(_p('t:identity f:X1BEA ts:2026-08-13_09:00:00 '
              'k:npub1986aclvaygcz2mv5wq35hv0pmdvf6fpfr4m43krelv57vcxx3gxqf2peq8'),
          bearer: 'ble', nowMs: 900);
      a.flush(nowMs: 100000);
      fakeAsync((async) {
        final page = replayed(async, 'PICNIC');
        final id = page.indexWhere((w) => w.startsWith('t:identity f:X1BEA'));
        final post = page.indexWhere((w) => w.contains('m:picnic on saturday'));
        expect(id, isNot(-1), reason: 'the author\'s key is on the page');
        expect(post, greaterThan(id));
        expect(page.where((w) => w.startsWith('t:identity')), hasLength(1));
      });
    });

    test('its talk is served to anybody asking by its name', () {
      fakeAsync((async) {
        expect(replayed(async, 'PICNIC').single, contains('m:picnic on saturday'));
      });
    });

    test("a person's callsign in only: serves none of their mail", () {
      fakeAsync((async) {
        expect(replayed(async, 'X1BEA'), isEmpty);
      });
    });
  });

  test('a direct cmd:history kind:mailbox replays the station own t:mailbox (13.12/12.5)',
      () {
    // The station's own declaration, archived like its daily airing would.
    a.admit(_p('t:mailbox f:X1SELF ts:2026-08-13_10:30:00 hold:X3RLY7,X32DVA'),
        bearer: 'ble', own: true, nowMs: 5000);
    a.flush(nowMs: 100000);
    fakeAsync((async) {
      ask('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
          'kind:mailbox only:X1SELF until:2026-08-13_11:00:00');
      async.elapse(const Duration(seconds: 30));
      final wires = [
        for (final e in aired)
          if (!e.$1.startsWith('xprs-hist:c')) e.$2
      ];
      expect(results().first['code'], '202');
      expect(
          wires.any((w) =>
              w.contains('t:mailbox') && w.contains('hold:X3RLY7,X32DVA')),
          isTrue,
          reason: 'a direct ask is answered with the station mailbox list');
    });
  });

  // 9.12 for a group: its key holder is a private phone, and a stranger
  // asking to join must learn where the group reads from it. The declaration
  // is a routing fact (a 404's m:try names it to anybody); nothing else of
  // the group's is served to a stranger.
  test('a private station serves where somebody reads, whoever asks',
      () async {
    await PreferencesService.instanceSync!.setXprsPublicArchiver(false);
    addTearDown(
        () => PreferencesService.instanceSync!.setXprsPublicArchiver(true));
    a.admit(_p('t:mailbox f:X5FAM1 ts:2026-08-13_10:30:00 hold:X3RLY7,X32DVA'),
        bearer: 'local', own: true, nowMs: 5000);
    a.admit(_p('t:mailbox f:X1OTHR ts:2026-08-13_10:31:00 hold:X3ELSE'),
        bearer: 'lan', nowMs: 5001);
    a.flush(nowMs: 100000);
    fakeAsync((async) {
      ask('t:command f:X1TANK d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
          'kind:mailbox only:X5FAM1 since:2026-08-13_09:00:00 '
          'until:2026-08-13_11:00:00');
      async.elapse(const Duration(seconds: 30));
      final wires = [
        for (final e in aired)
          if (!e.$1.startsWith('xprs-hist:c')) e.$2
      ];
      expect(wires.where((w) => w.contains('t:mailbox f:X5FAM1')), hasLength(1));
      expect(wires.where((w) => w.contains('hold:X3ELSE')), isEmpty,
          reason: 'only the declarations of the callsign asked about');
    });
  });

  // 10.9 / 12.9.4: a station that never heard a group finds it by its name
  // because an archiver replays the group's identity with everybody else's.
  // A station with a web API (hostedRoom set) used to strip every group's
  // identity from such an answer; only its own unshared rooms are held back.
  test('a bulk identity ask carries groups, but not an unshared hosted room',
      () {
    a.admit(_p('t:identity f:X5BOOK ts:2026-08-13_10:00:00 nick:Book-club'),
        bearer: 'rns', nowMs: 1000);
    a.admit(_p('t:identity f:X5ROOM ts:2026-08-13_10:01:00 nick:Our_room'),
        bearer: 'rns', nowMs: 1000);
    a.admit(_p('t:identity f:X1ANA ts:2026-08-13_10:02:00 nick:Ana'),
        bearer: 'rns', nowMs: 1000);
    a.flush(nowMs: 100000);
    srv.hostedRoom = (g, asker) => g == 'X5ROOM' ? false : null;
    addTearDown(() => srv.hostedRoom = null);
    fakeAsync((async) {
      ask('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:00 '
          'cmd:history kind:identity since:2026-08-01_00:00:00');
      async.elapse(const Duration(seconds: 30));
      final wires = [
        for (final e in aired)
          if (!e.$1.startsWith('xprs-hist:c')) e.$2
      ];
      expect(wires.where((w) => w.contains('f:X5BOOK')), hasLength(1));
      expect(wires.where((w) => w.contains('f:X1ANA')), hasLength(1));
      expect(wires.where((w) => w.contains('f:X5ROOM')), isEmpty);
    });
    // The socket lane answers the same, from the same rule.
    final inline = srv.serveInline(
        _p('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:01 '
            'cmd:history kind:identity since:2026-08-01_00:00:00'),
        selfBase: 'X1SELF');
    expect(inline.where((w) => w.contains('f:X5BOOK')), hasLength(1));
    expect(inline.where((w) => w.contains('f:X5ROOM')), isEmpty);
  });

  test('only: filters by sender or addressee', () {
    seed(3, from: 'X1AAA');
    seed(2, from: 'X1CCC', startMin: 30);
    fakeAsync((async) {
      ask('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
          'only:X1CCC until:2026-08-13_11:00:00');
      async.elapse(const Duration(seconds: 20));
      final wires = [
        for (final e in aired)
          if (!e.$1.startsWith('xprs-hist:c')) e.$2
      ];
      expect(wires, hasLength(2));
      expect(wires.every((w) => w.contains('f:X1CCC')), true);
    });
  });

  // XPRS.md 12.1: mail is held for its addressee and never offered to a third
  // party. On the C61 a phone's page was twelve of everybody's sealed DMs and
  // its own reply competed with all of them (2026-09-15).
  test('somebody else\'s mail is never on the asker\'s page', () {
    for (final w in [
      't:message f:X1UDP4 d:X1BBB ts:2026-08-13_10:01:00 m:for the asker',
      't:message f:X1CCC d:X1DDD ts:2026-08-13_10:02:00 m:for somebody else',
      't:message f:X1CCC ts:2026-08-13_10:03:00 m:for everybody',
    ]) {
      a.admit(_p(w), bearer: 'ble', nowMs: 1000);
    }
    a.flush(nowMs: 100000);
    fakeAsync((async) {
      ask('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
          'kind:message until:2026-08-13_11:00:00');
      async.elapse(const Duration(seconds: 20));
      final wires = [
        for (final e in aired)
          if (!e.$1.startsWith('xprs-hist:c')) e.$2
      ];
      expect(wires, hasLength(2));
      expect(wires.any((w) => w.contains('for somebody else')), isFalse);
      expect(results().last['code'], '200');
    });
  });

  test('advert echo of the same command answers once', () {
    seed(2);
    fakeAsync((async) {
      const cmd = 't:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:00 '
          'cmd:history until:2026-08-13_11:00:00';
      ask(cmd);
      async.elapse(const Duration(seconds: 20));
      final n = aired.length;
      ask(cmd); // the sender's advert re-airing the identical bytes
      async.elapse(const Duration(seconds: 20));
      expect(aired.length, n);
    });
  });

  test('stranger metering: third replay inside the hour refused out loud',
      () {
    seed(3);
    fakeAsync((async) {
      for (var i = 0; i < 3; i++) {
        // Off the internet lane: 31.2's budget is for the shared bearers.
        ask2('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:0$i:00 cmd:history '
            'until:2026-08-13_11:00:00');
        async.elapse(const Duration(seconds: 30));
      }
      final codes = [for (final r in results()) r['code']];
      expect(codes.where((c) => c == '202'), hasLength(2));
      expect(codes.last, '429');
    });
  });

  // TANK2 and the C61, 2026-12-01: a week back is several pages, and each
  // continuation was metered as a new request, so the stranger's two an hour
  // were spent on the first page and the rest was refused "over budget" for
  // as long as anybody watched. The next page of an answer this station left
  // at 206 is the same request; a new question is still metered.
  test('the pages of one answer are one request against the budget', () {
    seed(40);
    fakeAsync((async) {
      var since = '2026-08-13_09:00:00';
      var until = '2026-08-13_11:00:00';
      ask('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
          'since:$since until:$until');
      async.elapse(const Duration(seconds: 30));
      for (var i = 1; i < 4; i++) {
        final r = results().last;
        expect(r['code'], '206', reason: 'page $i');
        // The asker adds the boundary second back (XprsCatchup).
        final next = xprsParseTs(r['until'])! + 1000;
        until = xprsNowTs(next);
        ask('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:0$i:00 cmd:history '
            'since:$since until:$until');
        async.elapse(const Duration(seconds: 30));
      }
      final codes = [for (final r in results()) r['code']];
      expect(codes.where((c) => c == '429'), isEmpty,
          reason: 'four pages of one answer: ${codes.join(",")}');
      expect(codes.last, '200');
      // A new question is a new request: the stranger's budget still holds
      // where it applies, on a shared lane (31.2).
      for (var i = 0; i < 3; i++) {
        ask2('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:1$i:00 cmd:history '
            'since:2026-08-13_09:3$i:00');
        async.elapse(const Duration(seconds: 30));
      }
      expect(results().last['code'], '429');
    });
  });

  // TANK2 and the C61, 2026-12-01: two phones on one table, each asking the
  // other every period over Bluetooth, refused "over budget" all afternoon by
  // a budget made for LoRa's duty cycle and a hub's shared lane. A neighbour
  // on a short-range bearer gets 60 answers an hour; LoRa and the internet
  // keep 31.2's two to six.
  test('a Bluetooth neighbour is answered ten times an hour; Reticulum is not',
      () {
    seed(3);
    fakeAsync((async) {
      for (var i = 0; i < 10; i++) {
        ask('t:command f:X1NEAR d:X1SELF ts:2026-08-13_12:0$i:00 cmd:history '
            'until:2026-08-13_11:00:00');
        async.elapse(const Duration(seconds: 30));
      }
      var codes = [for (final r in results()) r['code']];
      expect(codes.where((c) => c == '429'), isEmpty, reason: '$codes');
      expect(codes.where((c) => c == '200'), hasLength(10));
      aired.clear();
      for (var i = 0; i < 3; i++) {
        ask2('t:command f:X1FAR d:X1SELF ts:2026-08-13_12:1$i:00 cmd:history '
            'until:2026-08-13_11:00:00');
        async.elapse(const Duration(seconds: 30));
      }
      codes = [for (final r in results()) r['code']];
      expect(codes.last, '429', reason: '$codes');
    });
  });

  // The C61 and TANK2, 2026-12-01: the C61's ask reached TANK2 relayed over
  // a hub, and TANK2 answered 404 "nothing held" for a window holding the
  // Regional message the C61 lacked -- a Regional record may not ride the
  // internet (9.11), so the page came out empty, and 404 moved the C61's
  // mark past it for good.
  group('an ask that arrived over a hub', () {
    setUp(() async {
      await PreferencesService.instanceSync!.setXprsPublicArchiver(false);
      XprsMonitor.instance.debugReset();
      a.admit(
          _p('t:message f:MTB887A3E8 ts:2026-08-13_10:01:00 scope:regional '
              'zmid:b887a3e83a5dba25 via:X3SEP2 m:super glatt'),
          bearer: 'ble',
          nowMs: 1000);
      a.flush(nowMs: 100000);
    });
    tearDown(() async {
      await PreferencesService.instanceSync!.setXprsPublicArchiver(true);
      XprsMonitor.instance.debugReset();
    });

    List<String> replayedFor(FakeAsync async, String asker) {
      ask2('t:command f:$asker d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
          'since:2026-08-13_09:00:00 until:2026-08-13_11:00:00');
      async.elapse(const Duration(seconds: 30));
      return [
        for (final e in aired)
          if (!e.$1.startsWith('xprs-hist:c')) e.$2
      ];
    }

    test('from a station on our table, it is answered on the air beside it',
        () {
      // TANK2 hears the C61 directly over Bluetooth.
      XprsMonitor.instance.offer(_p('t:observation f:X1NEAR link:ble'),
          bearer: 'ble', selfCallsign: 'X1SELF', rssi: -50);
      expect(xprsLocalLaneOfStation('X1NEAR'), 'ble');
      fakeAsync((async) {
        expect(replayedFor(async, 'X1NEAR').single, contains('m:super glatt'));
        expect(results().last['code'], '200');
      });
    });

    test('from far away, 403: held, but not this way -- never 404', () {
      fakeAsync((async) {
        expect(replayedFor(async, 'X1FAR'), isEmpty);
        expect(results().last['code'], '403');
      });
    });

    test("a device's other name heard on the air counts as the station", () {
      final saved = xprsStationKeyOf;
      xprsStationKeyOf =
          (c) => const {'X1NEAR': 'a56a52', 'X3NEAR': 'a56a52'}[c];
      addTearDown(() => xprsStationKeyOf = saved);
      XprsMonitor.instance.offer(_p('t:observation f:X1NEAR link:ble'),
          bearer: 'ble', selfCallsign: 'X1SELF', rssi: -50);
      expect(xprsLocalLaneOfStation('X3NEAR'), 'ble');
      fakeAsync((async) {
        expect(replayedFor(async, 'X3NEAR').single, contains('m:super glatt'));
      });
    });
  });

  test('serveInline: 202 + wires + 200 on the socket lane, 404 when empty',
      () {
    seed(3);
    final page = srv.serveInline(
        _p('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
            'until:2026-08-13_11:00:00'),
        selfBase: 'X1SELF');
    expect(page, hasLength(5));
    expect(_p(page.first)['code'], '202');
    expect(_p(page.last)['code'], '200');
    // The middle is the stored wires, newest first, byte-identical.
    expect(page[1], contains('m:packet number 2'));
    expect(page[3], contains('m:packet number 0'));

    final empty = srv.serveInline(
        _p('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:01:00 cmd:history '
            'since:2027-01-01_00:00:00'),
        selfBase: 'X1SELF');
    expect(empty, hasLength(1));
    expect(_p(empty.single)['code'], '404');

    // Not for us / not a history command: nothing.
    expect(
        srv.serveInline(
            _p('t:command f:X1BBB d:X1ELSE ts:2026-08-13_12:02:00 '
                'cmd:history'),
            selfBase: 'X1SELF'),
        isEmpty);
  });

  test('kind:service carries each archiver\'s newest observation after it (13.0.5)',
      () {
    for (final w in [
      't:service f:X3ARC1 serve:archive,files count:4 room:yes size:50GB ts:2026-08-13_10:00:00',
      't:observation f:X3ARC1 link:lan serve:archive source:solar uplink:satellite ts:2026-08-13_09:00:00',
      't:observation f:X3ARC1 link:lan serve:archive source:grid uplink:wifi ts:2026-08-13_08:00:00',
      't:service f:X3RLY1 serve:relay ts:2026-08-13_10:01:00',
      't:observation f:X3RLY1 link:lan ts:2026-08-13_10:01:00',
    ]) {
      a.admit(_p(w), bearer: 'ble', nowMs: 1000);
    }
    a.flush(nowMs: 100000);
    final page = srv.serveInline(
        _p('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
            'kind:service'),
        selfBase: 'X1SELF');
    final body = [for (final w in page.skip(1).take(page.length - 2)) _p(w)];
    expect([for (final p in body) '${p.type} ${p['f']}'], [
      'service X3RLY1',
      'service X3ARC1',
      'observation X3ARC1',
    ], reason: 'a relay\'s observation is not an archiver\'s; only the newest');
    expect(body.last['source'], 'solar');
  });

  test('a freely served digest (the firmware mirror) is answered past the budget',
      () {
    const sha =
        '5bf7bf3bb2f6a3d6a4b7ba7f1ad4a6a6a0d1d2d3d4d5d6d7d8d9dadbdcdddedf';
    XprsFileServer.instance.resolver = (h) => h == sha
        ? XprsHeldFile(
            path: '/tmp/tdeck.bin', shaHex: sha, size: 5000, name: 'tdeck.bin',
            ext: 'bin')
        : null;
    XprsHistoryServer.instance.freelyServed = (h) => h == sha;
    addTearDown(() {
      XprsFileServer.instance.resolver = null;
      XprsHistoryServer.instance.freelyServed = null;
    });
    fakeAsync((async) {
      for (var i = 0; i < 5; i++) {
        ask('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:0$i:00 cmd:file '
            'file:${xprsFileRefOf(sha, 'bin')}');
        async.elapse(const Duration(seconds: 30));
      }
      final codes = [for (final r in results()) r['code']];
      expect(codes, hasLength(5));
      expect(codes.where((c) => c == '429'), isEmpty, reason: 'a stranger updating its firmware is not metered');
    });
  });

  test('one replay in flight: a second requester gets 429, self unmetered',
      () {
    seed(14);
    fakeAsync((async) {
      ask('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
          'until:2026-08-13_11:00:00');
      // Mid-chain, someone else asks.
      async.elapse(const Duration(seconds: 3));
      ask('t:command f:X1CCC d:X1SELF ts:2026-08-13_12:00:05 cmd:history '
          'until:2026-08-13_11:00:00');
      final second =
          results().where((r) => r['d'] == 'X1CCC').toList();
      expect(second.single['code'], '429');
      async.elapse(const Duration(seconds: 30));

      // Our own second device asks four times: never metered.
      aired.clear();
      for (var i = 0; i < 4; i++) {
        ask('t:command f:X1SELF-2 d:X1SELF ts:2026-08-13_13:0$i:00 '
            'cmd:history until:2026-08-13_11:00:00');
        async.elapse(const Duration(seconds: 30));
      }
      final codes = [
        for (final r in results())
          if (r['d'] == 'X1SELF') r['code']
      ];
      expect(codes.where((c) => c == '202'), hasLength(4));
    });
  });

  group('an always-on archiver answers askers at once (12.9.4)', () {
    late List<(String to, String wire)> directed;
    setUp(() async {
      SharedPreferences.setMockInitialValues(
          {'flutter.xprs.public': true, 'flutter.xprs.alwaysOn': true});
      PreferencesService.resetForTest();
      await PreferencesService.instance();
      directed = [];
      srv.directedPathOverride = (to) => to != 'X1RADIO';
      srv.directedTxOverride = (to, wire) async {
        directed.add((to, wire));
        return true;
      };
    });

    tearDown(PreferencesService.resetForTest);

    List<String> codesTo(String c) => [
          for (final e in directed)
            if (_p(e.$2).type == 'result' && _p(e.$2)['d'] == c)
              _p(e.$2)['code']!
        ];

    test('a second asker with a directed path is served beside the radio',
        () {
      seed(14);
      fakeAsync((async) {
        ask('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
            'until:2026-08-13_11:00:00');
        async.elapse(const Duration(seconds: 2));
        ask2('t:command f:X1CCC d:X1SELF ts:2026-08-13_12:00:05 cmd:history '
            'until:2026-08-13_11:00:00');
        async.elapse(const Duration(seconds: 8));
        // X1CCC: 202, a full page on its own lane, 206; nothing of it aired.
        expect(codesTo('X1CCC'), ['202', '206']);
        expect(
            directed.where((e) => e.$1 == 'X1CCC' && _p(e.$2).type == 'info'),
            hasLength(XprsHistoryServer.pageSize));
        expect(results().where((r) => r['d'] == 'X1CCC'), isEmpty,
            reason: 'a directed replay keeps off the radio (12.0)');
        // X1BBB's radio replay is still running, not cancelled.
        expect(srv.replaying, isTrue);
        async.elapse(const Duration(seconds: 30));
        expect(results().where((r) => r['d'] == 'X1BBB').map((r) => r['code']),
            ['202', '206']);
      });
    });

    test('a directed send that fails stops the replay, and is counted',
        () {
      seed(14);
      fakeAsync((async) {
        // X1CCC's lane delivers the 202 and the first two packets, then
        // fails: the route went the wrong way (seen on X3PTZM).
        var sent = 0;
        srv.directedTxOverride = (to, wire) async {
          if (to != 'X1CCC') return true;
          sent++;
          directed.add((to, wire));
          return sent <= 3;
        };
        ask('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
            'until:2026-08-13_11:00:00');
        async.elapse(const Duration(seconds: 2));
        ask2('t:command f:X1CCC d:X1SELF ts:2026-08-13_12:00:05 cmd:history '
            'until:2026-08-13_11:00:00');
        async.elapse(const Duration(seconds: 8));
        expect(srv.directedLost, 1);
        expect(sent, lessThan(XprsHistoryServer.pageSize),
            reason: 'not the whole page into a lane that is failing');
        expect(codesTo('X1CCC'), ['202'],
            reason: 'no 206 or 200 claims a page that did not arrive');
        async.elapse(const Duration(seconds: 30));
      });
    });

    test('a directed 202 that fails sends no page at all', () {
      seed(14);
      fakeAsync((async) {
        srv.directedTxOverride = (to, wire) async {
          if (to == 'X1CCC') directed.add((to, wire));
          return to != 'X1CCC';
        };
        ask('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
            'until:2026-08-13_11:00:00');
        async.elapse(const Duration(seconds: 2));
        ask2('t:command f:X1CCC d:X1SELF ts:2026-08-13_12:00:05 cmd:history '
            'until:2026-08-13_11:00:00');
        async.elapse(const Duration(seconds: 8));
        expect(directed.where((e) => e.$1 == 'X1CCC'), hasLength(1),
            reason: 'the 202 only');
        expect(srv.directedLost, 1);
        async.elapse(const Duration(seconds: 30));
      });
    });

    test('an asker with no directed path is told busy', () {
      seed(14);
      fakeAsync((async) {
        ask('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
            'until:2026-08-13_11:00:00');
        async.elapse(const Duration(seconds: 2));
        ask('t:command f:X1RADIO d:X1SELF ts:2026-08-13_12:00:05 cmd:history '
            'until:2026-08-13_11:00:00');
        final r = results().where((r) => r['d'] == 'X1RADIO').single;
        expect(r['code'], '429');
        expect(r['m'], 'busy');
        async.elapse(const Duration(seconds: 30));
      });
    });

    test('one asker: a different question runs beside it, a third is busy',
        () {
      seed(14);
      fakeAsync((async) {
        ask('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
            'until:2026-08-13_11:00:00');
        async.elapse(const Duration(seconds: 2));
        // Another question (a kind:) from the same asker: beside it.
        ask2('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:03 cmd:history '
            'kind:info until:2026-08-13_11:00:00');
        async.elapse(const Duration(milliseconds: 600));
        expect(codesTo('X1BBB'), ['202']);
        // A third question would exceed two per asker: busy.
        ask2('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:04 cmd:history '
            'only:X1AAA until:2026-08-13_11:00:00');
        expect(results().where((r) => r['d'] == 'X1BBB').last['m'], 'busy');
        async.elapse(const Duration(seconds: 40));
        expect(codesTo('X1BBB'), ['202', '206']);
      });
    });

    test('an ordinary archiver keeps one replay: a stranger waits', () async {
      SharedPreferences.setMockInitialValues({'flutter.xprs.public': true});
      PreferencesService.resetForTest();
      await PreferencesService.instance();
      seed(14);
      fakeAsync((async) {
        ask('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
            'until:2026-08-13_11:00:00');
        async.elapse(const Duration(seconds: 2));
        ask2('t:command f:X1CCC d:X1SELF ts:2026-08-13_12:00:05 cmd:history '
            'until:2026-08-13_11:00:00');
        expect(results().where((r) => r['d'] == 'X1CCC').single['code'], '429');
        expect(directed, isEmpty);
        async.elapse(const Duration(seconds: 30));
      });
    });
  });

  // The bug this pins: _air used to call Ble5Bus directly, so a station that
  // asked over the LAN got its answer aired on Bluetooth and heard nothing.
  // Every other test here installs txOverride, which replaces exactly the
  // code that was wrong -- so the whole suite passed while the archive role
  // only worked on one radio. This one lets the real path run.
  group('the answer goes out on every bearer, not just Bluetooth', () {
    late _RecordingBearer ble;
    late _RecordingBearer lan;
    late List<XprsBearer> saved;

    setUp(() {
      srv.txOverride = null;               // let _air do its real work
      saved = XprsPublisher.instance.bearers;
      ble = _RecordingBearer('ble5');
      lan = _RecordingBearer('lan');
      XprsPublisher.instance.bearers = [ble, lan];
    });

    tearDown(() => XprsPublisher.instance.bearers = saved);

    test('202 and the replayed records reach both bearers', () async {
      seed(2);
      ask('t:command f:X1BBB d:X1SELF cmd:history '
          'ts:2026-08-13_12:00:00 since:2026-08-13_09:00:00');
      // The 202 is composed and aired without awaiting; give the bearer
      // probes (each an async `active`) and the path choice their turns.
      for (var i = 0; i < 60 && lan.sent.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }

      expect(ble.sent, isNotEmpty, reason: 'Bluetooth heard the answer');
      expect(lan.sent, isNotEmpty,
          reason: 'the LAN asker must hear it too — this is the regression');
      expect(lan.sent.first, contains('code:202'));
      expect(lan.sent.first, equals(ble.sent.first));

      // ...and the records that follow, not only the control packet.
      await Future<void>.delayed(
          XprsHistoryServer.interPacket + const Duration(milliseconds: 200));
      expect(lan.sent.length, greaterThan(1));
      expect(lan.sent[1], contains('packet number'));

      // A paced replay must not hold an advert slot for the advertiser's
      // 120 s default: the caller's ttl has to survive the trip.
      expect(ble.ttls.first, isNotNull);
      expect(ble.ttls.first!.inSeconds, lessThan(60));
    });

    test('an ask off the internet lane is served like any other (12.0)',
        () async {
      // The bug this pins: bearer 'rns' used to be refused outright -- the
      // guard predated the bearer-abstract _air, so an archiver on the hubs
      // beaconed serve:archive and answered nothing across the internet.
      seed(2);
      ask2('t:command f:X1BBB d:X1SELF cmd:history '
          'ts:2026-08-13_12:00:00 since:2026-08-13_09:00:00');
      for (var i = 0; i < 60 && lan.sent.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(lan.sent, isNotEmpty,
          reason: 'the rns ask must be answered, not counted and dropped');
      expect(lan.sent.first, contains('code:202'));
    });

    test('a replayed record keeps the author\'s words, says who replayed it, and is not refiled',
        () async {
      seed(1, from: 'X1AAA');
      final stored = a
          .query(limit: 50)
          .firstWhere((r) => (r['wire'] as String).contains('packet number'));
      ask('t:command f:X1BBB d:X1SELF cmd:history '
          'ts:2026-08-13_12:00:00 since:2026-08-13_09:00:00');
      await Future<void>.delayed(
          XprsHistoryServer.interPacket + const Duration(milliseconds: 250));

      final record = lan.sent.firstWhere((w) => w.contains('packet number'));
      // The author's bytes with this station in via: (11.2.1) and nothing
      // else: via: is outside the identifier, so it still matches the row
      // the asker will page against with until: (25.2.1, 12.2), and a
      // listener does not read X1AAA as standing here.
      final stored0 = stored['wire'] as String;
      expect(_p(record).without({'via'}).encode(), equals(stored0));
      expect(_p(record)['via'], 'X1SELF');
      expect(xprsIdentifier(_p(record)), xprsIdentifier(_p(stored0)));
      expect(record, contains('f:X1AAA'));
      // Re-airing another station's packet must not file a second copy of it
      // under our own name.
      final copies = a
          .query(limit: 50)
          .where((r) => r['wire'] == stored0)
          .toList();
      expect(copies, hasLength(1));
      expect(copies.single['own'], isFalse);
    });
  });

  // A miss is not a dead end (XPRS.md 12.9): the 404 names who to try, the
  // callsign's own declared holders first (13.12), then the archivers whose
  // directories list it, then whoever gossip saw it at.
  group('a miss names who to try (12.9)', () {
    late Directory gtmp;
    final g = XprsGossip.instance;
    final key = BigInt.parse('abcdef0123456789abcdef0123456789', radix: 16);

    setUp(() {
      gtmp = Directory.systemTemp.createTempSync('xprshist-gossip');
      g.init('${gtmp.path}/gossip.zx');
      g.debugReset();
      a.keyResolver = (c) => c == 'X1MOBL' ? XprsCrypto.publicKeyXOnly(key) : null;
    });
    tearDown(() {
      g.close();
      gtmp.deleteSync(recursive: true);
    });

    test('a replayed t:mailbox is consumed: holdersFor answers it, and the next miss names it first',
        () {
      // The declaration, replayed over the hubs by a peer archiver's
      // `cmd:history kind:mailbox` answer (12.9.5): the original, verifying
      // on the declaring station's signature.
      final decl = xprsSign(_p('t:mailbox f:X1MOBL ts:2026-08-13_10:00:00 hold:X3HOLD'), key);
      XprsIngest.reticulum('X1MOBL', Uint8List.fromList(utf8.encode(decl.encode())));
      expect(a.holdersFor('X1MOBL'), ['X3HOLD']);
      // Unverifiable: not acted on (9.12).
      XprsIngest.reticulum('X1FAKE', Uint8List.fromList(utf8.encode(
          't:mailbox f:X1FAKE ts:2026-08-13_10:00:00 hold:X3EVIL')));
      expect(a.holdersFor('X1FAKE'), isEmpty);

      final now = DateTime.now().millisecondsSinceEpoch;
      g.notePointers('X3KEEP', [('X1MOBL', now)]);
      g.noteHears('X3SEEN', ['X1MOBL'], link: 'ble', verified: true, nowMs: now);
      // The asker and this station know of it too: neither is named.
      g.noteHears('X1BBB', ['X1MOBL'], link: 'ble', verified: true, nowMs: now);
      g.notePointers('X1SELF', [('X1MOBL', now)]);

      ask('t:command f:X1BBB d:X1SELF ts:2026-08-13_12:00:00 cmd:history '
          'only:X1MOBL since:2027-01-01_00:00:00');
      final r = results().single;
      expect(r['code'], '404');
      expect(r['m'], 'try X3HOLD,X3KEEP,X3SEEN');
    });

    test('tryFor: each once, never us or the asker, three at most', () {
      final now = DateTime.now().millisecondsSinceEpoch;
      g.notePointers('X3ARC1', [('X1MOBL', now)]);
      g.notePointers('X3ARC2', [('X1MOBL', now - 1000)]);
      g.noteHears('X3ARC1', ['X1MOBL'], link: 'lan', verified: true, nowMs: now);
      g.noteHears('X3GW', ['X1MOBL'], link: 'lan', verified: true, nowMs: now);
      g.noteHears('X3GW2', ['X1MOBL'], link: 'lan', verified: true, nowMs: now - 5000);
      expect(XprsHistoryServer.tryFor('X1MOBL', selfBase: 'X1SELF', asker: 'X3ARC2'),
          ['X3ARC1', 'X3GW', 'X3GW2']);
      expect(XprsHistoryServer.tryFor('X1MOBL', selfBase: 'X3ARC1', asker: 'X1BBB'),
          ['X3ARC2', 'X3GW', 'X3GW2']);
      expect(XprsHistoryServer.tryFor('X1NOBODY', selfBase: 'X1SELF'), isEmpty);
    });
  });
}
