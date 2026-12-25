// What a pocket device is willing to write down.
//
// Measured on a phone with two stations in earshot: 89% of everything it
// archived was presence chatter and 3% was messages, at roughly twenty thousand
// store writes an hour for rows nothing reads. The responder had already
// decided it would not serve those rows -- a `cmd:history` naming no `kind:`
// is answered from kXprsTalk -- so the archive was paying to store, prune and
// carry traffic it would never hand to anyone.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:xprs/services/preferences_service.dart';
import 'package:xprs/services/xprs/xprs_archive.dart';
import 'package:xprs/services/xprs/xprs_ingest.dart';
import 'package:xprs/services/xprs/xprs_monitor.dart';
import 'package:xprs/services/xprs/xprs_packet.dart';

const _self = 'X1A67X';

void main() {
  _countSemantics();
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> admitted;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await PreferencesService.instance();
    XprsMonitor.instance.debugReset();
    // These tests are the POCKET case. Both defaults resolve from the platform
    // and the suite runs on a desktop, where keeping the spool and being a
    // public archiver are right, so both are stated rather than inherited.
    await PreferencesService.instanceSync!.setXprsKeepChatter(false);
    await PreferencesService.instanceSync!.setXprsPublicArchiver(false);
    XprsIngest.reloadPolicy();
    admitted = [];
    XprsArchive.instance.debugOnAdmit = (p) => admitted.add(p.type);
  });

  tearDown(() => XprsArchive.instance.debugOnAdmit = null);

  void heard(String wire) => XprsIngest.heard(XprsPacket.parse(wire)!,
      bearer: 'ble', selfCallsign: _self);

  test('a stranger\'s presence is not written down', () {
    heard('t:observation f:X3R8XX link:ble peers:4');
    expect(admitted, isEmpty,
        reason: 'presence repeats forever and nothing reads it');
  });

  test("but an archiver's offer is: every station keeps it (XPRS 13.0.5)", () {
    // core 96c43cc: t:service is a kind the core follows, kept newest-only,
    // so the device can choose an archiver (xprsKnownArchivers).
    heard('t:service f:X3R8XX serve:archive count:212');
    expect(admitted, ['service'],
        reason: 'the archiver choice reads the newest offer of each archiver');
  });

  test("but a stranger's KEY BINDING is", () {
    // `identity` used to be in this set, and the reason given — "presence
    // repeats forever and nothing reads it" — turned out to be false on both
    // counts. It does not repeat forever: `XprsArchive._collapseIdentities`
    // keeps the newest row per shape, two per callsign, ever. And plenty reads
    // it: every signature check goes through `keyResolver`, and
    // `XprsIngest.rebindFromArchive` replays it at startup so a restart does
    // not reopen §18.1's half-hour hole.
    //
    // Measured on the bench before this changed: a phone that was not a
    // always-on archiver held ZERO key bindings, and so could not verify a single
    // receipt — fifteen of them arrived and all fifteen counted as
    // `unverifiable`, which §13.7.1 correctly treats as changing nothing. The
    // station was doing exactly what it was told and getting nowhere.
    heard('t:identity f:X3R8XX ts:2026-08-22_06:00:00 k:npub1zzz');
    expect(admitted, ['identity'],
        reason: 'without the binding, nothing this station signs can be checked');
  });

  test("and neither is a stranger's conversation, until the operator says so",
      () async {
    // The tiers of XPRS.md 12: a pocket phone keeps "its operator's own words
    // and those of the callsigns they follow", and "holds nothing for
    // strangers until its operator says so". This device kept every stranger's
    // message it overheard, by default, and its own screen offered no way to
    // say otherwise. The room catch-up is the operator saying so for the
    // rooms (XprsArchivePolicy.followRooms), so it is off here.
    await PreferencesService.instanceSync!.setXprsCatchup(false);
    XprsIngest.reloadPolicy();
    heard('t:message f:X3R8XX ts:2026-08-22_06:00:00 scope:local m:hello');
    expect(admitted, isEmpty);
  });

  test('a room the operator catches up on keeps what is said in it', () async {
    // 2026-10-25: Chat refills Local/Regional/Global from this archive, so a
    // room message dropped at the door was lost on the next open.
    await PreferencesService.instanceSync!.setXprsCatchup(true);
    XprsIngest.reloadPolicy();
    heard('t:message f:X3R8XX ts:2026-08-22_06:00:00 scope:local m:hello');
    expect(admitted, ['message']);
  });

  // TANK2, 2026-12-25: its archive had 34 statuses, the phone none of them.
  // One was shown only when the Status page was open as it was heard.
  test("and so is a stranger's status, which is read later (16)", () async {
    await PreferencesService.instanceSync!.setXprsCatchup(true);
    XprsIngest.reloadPolicy();
    heard('t:status f:X3R8XX ts:2026-08-22_06:00:00 m:new here');
    expect(admitted, ['status']);
    admitted.clear();
    heard('t:status f:X3R8XX d:X5AAAA ts:2026-08-22_06:01:00 m:to a group');
    expect(admitted, isEmpty, reason: 'a group timeline is not the room');
  });

  test('a public archiver keeps it', () async {
    await PreferencesService.instanceSync!.setXprsPublicArchiver(true);
    XprsIngest.reloadPolicy();
    heard('t:message f:X3R8XX ts:2026-08-22_06:00:00 scope:local m:hello');
    expect(admitted, ['message']);
  });

  test('and so does a private phone, for somebody it follows', () {
    XprsArchive.instance.followed = const {'X3R8XX'};
    addTearDown(() => XprsArchive.instance.followed = const {});
    heard('t:message f:X3R8XX ts:2026-08-22_06:00:00 scope:local m:hello');
    expect(admitted, ['message'],
        reason: 'the middle tier, and what a pocket archiver is for');
  });

  test('presence addressed to US survives the filter', () {
    // The forUs bypass is what keeps our own mail safe whatever shape it takes.
    heard('t:observation f:X3R8XX d:$_self link:ble peers:4');
    expect(admitted, ['observation']);
  });

  test('our own conversation is kept, our own beacons are not', () {
    XprsIngest.own('t:message f:$_self ts:2026-08-22_06:00:00 m:said it',
        bearer: 'ble');
    XprsIngest.own('t:observation f:$_self link:ble peers:0', bearer: 'ble');
    expect(admitted, ['message'],
        reason: 'section 12.5 keeps our log, not our heartbeat');
  });

  test('a public archiver that wants chatter can still spool presence',
      () async {
    await PreferencesService.instanceSync!.setXprsPublicArchiver(true);
    await PreferencesService.instanceSync!.setXprsKeepChatter(true);
    XprsIngest.reloadPolicy();
    heard('t:observation f:X3R8XX link:ble peers:4');
    expect(admitted, ['observation'],
        reason: 'an archiver answering for somebody else wants the spool');
  });

  test('presence still reaches the live view either way', () {
    heard('t:observation f:X3R8XX link:ble peers:4');
    expect(XprsMonitor.instance.stations.containsKey('X3R8XX'), isTrue,
        reason: 'the graph and the station list read the monitor, not the store');
  });
}

// `count:` means records on an archiver's announcement and files on a folder
// listing (XPRS.md 24.0.1 and 6.7.3). Reading the second as the first would
// have a folder announcement move a station's news counter and trigger a
// metered history replay for nothing.
void _countSemantics() {
  test('count: is read from an archive announcement, not a folder listing', () {
    const call = 'X3ARC1';
    XprsMonitor.instance.offer(
        XprsPacket.parse('t:service f:$call serve:archive count:1234')!,
        bearer: 'ble', selfCallsign: _self);
    expect(XprsMonitor.instance.stations[call]?.count, 1234);

    XprsMonitor.instance.offer(
        XprsPacket.parse('t:file f:$call kind:folder count:34 file:abc.xfl')!,
        bearer: 'ble', selfCallsign: _self);
    expect(XprsMonitor.instance.stations[call]?.count, 1234,
        reason: 'a folder listing is not an archive size');
  });

  test('a station that says nothing has a null count, which is not zero', () {
    const call = 'X3QUIET';
    XprsMonitor.instance.offer(
        XprsPacket.parse('t:observation f:$call link:ble peers:2')!,
        bearer: 'ble', selfCallsign: _self);
    expect(XprsMonitor.instance.stations[call]?.count, isNull);
  });
}
