// XPRS stations heard over the air join the Mesh wapp's graph snapshot as
// kind:"xprs" nodes edged to self — and stay OUT of it by default, so the
// localOnly consumers (the Chat wapp's nearby list) never see them.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:xprs/services/preferences_service.dart';
import 'package:xprs/services/reticulum/rns_service.dart';
import 'package:xprs/services/xprs/xprs_vocab.dart';
import 'package:xprs_core/src/services/xprs/xprs_activity.dart';
import 'package:xprs/services/xprs/xprs_monitor.dart';
import 'package:xprs/services/xprs/xprs_packet.dart';
import 'package:xprs/services/xprs/xprs_sig.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the snapshot says what each device IS, and counts them once', () {
    // The screen used to bucket whatever was on the canvas by the first two
    // characters of a label, and its "XPRS devices" list used a different rule
    // again — so the same station was counted as a station and again as
    // "other", while a nameless Reticulum destination was counted as a person.
    XprsMonitor.instance.clear();
    for (final w in [
      't:observation f:X1VCVM link:lan peers:1',
      't:observation f:X3DCK0 link:lan peers:2',
    ]) {
      XprsMonitor.instance.offer(XprsPacket.parse(w)!,
          bearer: 'lan', selfCallsign: 'X1TEST');
    }

    final snap = RnsService.instance.graphSnapshot(includeXprs: true);
    final nodes = (snap['nodes'] as List).cast<Map<String, dynamic>>();
    Map<String, dynamic> node(String id) =>
        nodes.firstWhere((n) => n['id'] == id);

    expect(node('xprs:X1VCVM')['class'], 'user', reason: 'X1 is a person');
    expect(node('xprs:X3DCK0')['class'], 'station');
    expect(node('xprs:X3DCK0')['mobility'], 'fixed', reason: 'X3 does not move');
    expect((node('xprs:X1VCVM')['meta'] as Map)['bearers'], contains('lan'),
        reason: 'the row must say HOW it is reached');

    final counts = (snap['counts'] as Map).cast<String, dynamic>();
    expect((counts['users'] as Map)['seen'], 1);
    expect((counts['stations'] as Map)['seen'], 1);
    expect((counts['devices'] as Map)['seen'], 2,
        reason: 'each device counted once, in exactly one bucket');
    expect(counts['unnamed'], isA<int>(),
        reason: 'nodes running XPRS we cannot name are reported, not hidden '
            'silently');
  });

  test('a hub is never a device, and carries no class', () {
    XprsMonitor.instance.clear();
    final snap = RnsService.instance.graphSnapshot(includeXprs: true);
    for (final n in (snap['nodes'] as List).cast<Map<String, dynamic>>()) {
      if (n['kind'] == 'hub') {
        expect(n['class'], '',
            reason: 'a gateway claims nothing (XPRS.md 12.8)');
      }
    }
  });

  test('an XPRS beacon becomes a graph node with its stability account', () {
    XprsMonitor.instance.clear();
    final beacon = XprsPacket.parse(
        't:observation f:X3JS7Y link:ble peers:2 mail:3 uptime:26h lifetime:38day');
    expect(beacon, isNotNull);
    XprsMonitor.instance.offer(beacon!,
        bearer: 'ble', selfCallsign: 'X1TEST', rssi: -49);

    final snap = RnsService.instance.graphSnapshot(includeXprs: true);
    final nodes = (snap['nodes'] as List).cast<Map<String, dynamic>>();
    final st =
        nodes.where((n) => n['id'] == 'xprs:X3JS7Y').toList();
    expect(st, hasLength(1), reason: 'the station must appear exactly once');
    expect(st.first['kind'], 'xprs');
    expect(st.first['via'], 'ble');
    expect(st.first['xprs'], true);
    final meta = st.first['meta'] as Map;
    expect(meta['rssi'], -49);
    expect(meta['uptime'], '26h');
    expect(meta['lifetime'], '38day');
    expect(meta['mail'], 3);

    final edges = (snap['edges'] as List).cast<Map<String, dynamic>>();
    expect(
        edges.any((e) => e['to'] == 'xprs:X3JS7Y' && e['kind'] == 'xprs'), true,
        reason: 'the station is edged to self — it was heard HERE');

    // Default off: the same snapshot without the opt-in carries no xprs nodes.
    final plain = RnsService.instance.graphSnapshot();
    expect(
        (plain['nodes'] as List)
            .cast<Map<String, dynamic>>()
            .any((n) => n['kind'] == 'xprs'),
        false);

    // localOnly (the Chat nearby list) never sees them, even when asked.
    final local = RnsService.instance
        .graphSnapshot(localOnly: true, includeXprs: true);
    expect(
        (local['nodes'] as List)
            .cast<Map<String, dynamic>>()
            .any((n) => n['kind'] == 'xprs'),
        false);

    XprsMonitor.instance.clear();
  });

  test('a station that says serve:archive reads as an archiver', () {
    XprsMonitor.instance.clear();
    // Section 24's vocabulary. `archive` is one claim covering all of it:
    // keeping a spool, re-airing it on cmd:history, and holding mail for
    // stations that named this one. There is no separate `index`, `history`
    // or `mailbox` word -- a packet claiming those claims nothing, because
    // xprsServices drops anything section 24 does not define.
    final svc = XprsPacket.parse('t:service f:X3WWAJ '
        'serve:relay,archive count:212');
    // No `ts:` on purpose: the graph draws who is active, and a fixed date
    // of last summer would be a replay of old words (XprsMonitor.saidMs).
    XprsMonitor.instance
        .offer(svc!, bearer: 'lan', selfCallsign: 'X1TEST');

    final node = (RnsService.instance.graphSnapshot(includeXprs: true)['nodes']
            as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((n) => n['id'] == 'xprs:X3WWAJ');
    expect((node['services'] as List), containsAll(['relay', 'archive']));
    expect((node['meta'] as Map)['role'], 'archive',
        reason: 'serve:archive is the whole difference from a passing phone');
    expect((node['meta'] as Map)['count'], 212);

    // A service filter now SELECTS these stations instead of dropping them.
    final archivers = (RnsService.instance.graphSnapshot(
        includeXprs: true, service: 'archive')['nodes'] as List)
        .cast<Map<String, dynamic>>();
    expect(archivers.any((n) => n['id'] == 'xprs:X3WWAJ'), true);
    final files = (RnsService.instance
            .graphSnapshot(includeXprs: true, service: 'files')['nodes'] as List)
        .cast<Map<String, dynamic>>();
    expect(files.any((n) => n['id'] == 'xprs:X3WWAJ'), false,
        reason: 'it never claimed files');

    XprsMonitor.instance.clear();
  });

  test('an older station\'s serve:archive,super parses as plain archive', () {
    XprsMonitor.instance.clear();
    // `super` was this app\'s own word for "always on" and section 13\'s
    // vocabulary never had it: only this implementation aired it, and only
    // this implementation could read it. Dropping it from kXprsServices IS
    // the compatibility -- a station still running the old build announces
    // `archive,super` and is heard, correctly, as an archiver.
    expect(kXprsServices.contains('super'), false);
    final p = XprsPacket.parse('t:service f:X3SUPR serve:archive,super');
    expect(xprsServices(p!), ['archive']);
    // The whitelist still holds for everything else.
    expect(
        xprsServices(XprsPacket.parse('t:service f:X3SUPR serve:archive,bogus')!),
        ['archive']);

    XprsMonitor.instance.offer(p, bearer: 'lan', selfCallsign: 'X1TEST');
    final node = (RnsService.instance.graphSnapshot(includeXprs: true)['nodes']
            as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((n) => n['id'] == 'xprs:X3SUPR');
    expect((node['services'] as List), ['archive']);
    expect((node['meta'] as Map)['role'], 'archive',
        reason: 'it announced no depth and no uptime, so it is an archiver '
            'like any other -- the claim alone never made it always-on');
    XprsMonitor.instance.clear();
  });

  test('always-on is read off the qualities, never off a word (12.9.4)',
      () async {
    PreferencesService.resetForTest();
    SharedPreferences.setMockInitialValues({});
    await PreferencesService.instance();
    XprsMonitor.instance.clear();
    void hear(String wire, {String bearer = 'lan'}) => XprsMonitor.instance
        .offer(XprsPacket.parse(wire)!, bearer: bearer, selfCallsign: 'X1TEST');

    // Deep and addressable: the archive role, reachable off-radio, holding
    // more records than any pocket device ever will.
    hear('t:service f:X3DEEP serve:archive count:52869');
    // The same depth with nothing but a radio in front of it is a station you
    // have to stand next to -- not one to lean on while you are away.
    hear('t:service f:X3LORA serve:archive count:52869', bearer: 'lora');
    // Long awake counts as well as deep (10.5 spells the uptime `7d`).
    hear('t:service f:X3AWKE serve:archive uptime:9d');
    // Addressable and shallow: an ordinary archiver.
    hear('t:service f:X3ARCH serve:archive count:12');

    String roleOf(String call) => ((RnsService.instance
                .graphSnapshot(includeXprs: true)['nodes'] as List)
            .cast<Map<String, dynamic>>()
            .firstWhere((n) => n['id'] == 'xprs:$call')['meta']
        as Map)['role'] as String;

    expect(roleOf('X3DEEP'), 'always-on archive');
    expect(roleOf('X3AWKE'), 'always-on archive');
    expect(roleOf('X3ARCH'), 'archive');
    expect(roleOf('X3LORA'), 'archive',
        reason: 'not addressable: depth on a radio-only station is not a '
            'promise you can collect on from somewhere else');
    XprsMonitor.instance.clear();
  });

  test('the role filter buckets always-on, archivers and normal nodes',
      () async {
    PreferencesService.resetForTest();
    SharedPreferences.setMockInitialValues({});
    await PreferencesService.instance();
    XprsMonitor.instance.clear();
    void hear(String wire) => XprsMonitor.instance
        .offer(XprsPacket.parse(wire)!, bearer: 'lan', selfCallsign: 'X1TEST');
    hear('t:service f:X3SUPR serve:archive count:52869');
    hear('t:service f:X3ARCH serve:archive');
    hear('t:observation f:X3PHON link:lan peers:1');

    List<String> idsFor(String? role) => (RnsService.instance
            .graphSnapshot(includeXprs: true, role: role)['nodes'] as List)
        .cast<Map<String, dynamic>>()
        .map((n) => n['id'] as String)
        .toList();

    // Each bucket answers a question the others do not, so assert what each
    // one EXCLUDES too -- a predicate that accidentally matches everything
    // passes every "contains" check ever written.
    expect(idsFor(null),
        containsAll(['xprs:X3SUPR', 'xprs:X3ARCH', 'xprs:X3PHON']));

    final alwaysOn = idsFor('alwayson');
    expect(alwaysOn, contains('xprs:X3SUPR'));
    expect(alwaysOn, isNot(contains('xprs:X3ARCH')));
    expect(alwaysOn, isNot(contains('xprs:X3PHON')));

    // The retired spelling still selects the same bucket for one release, so
    // an installed wapp built against it keeps filtering.
    expect(idsFor('super'), alwaysOn);

    // Disjoint on purpose: an always-on archiver announces `archive` too, so
    // an archivers bucket holding it as well would answer nothing new.
    final archivers = idsFor('archive');
    expect(archivers, contains('xprs:X3ARCH'));
    expect(archivers, isNot(contains('xprs:X3SUPR')));
    expect(archivers, isNot(contains('xprs:X3PHON')));

    final normal = idsFor('normal');
    expect(normal, contains('xprs:X3PHON'));
    expect(normal, isNot(contains('xprs:X3SUPR')));
    expect(normal, isNot(contains('xprs:X3ARCH')));

    // Hubs and self are emitted before the filter and survive every bucket:
    // a role filter asks what these stations DO, and a gateway does nothing
    // of the sort.
    for (final r in [null, 'alwayson', 'archive', 'normal']) {
      final nodes = (RnsService.instance
              .graphSnapshot(includeXprs: true, role: r)['nodes'] as List)
          .cast<Map<String, dynamic>>();
      expect(nodes.any((n) => n['kind'] == 'self'), true,
          reason: 'self is the centre the scene is built around ($r)');
    }
    XprsMonitor.instance.clear();
  });

  test('an operator-named archiver counts even with no depth to show',
      () async {
    // The case the whole design turns on: an archiver reached only over the
    // internet is never heard on a radio, so it has no numbers to judge.
    // The device suffix must not hide it either (section 3.1).
    // resetForTest first: the singleton caches its SharedPreferences, so a
    // mock set after it exists would be read by nobody.
    PreferencesService.resetForTest();
    SharedPreferences.setMockInitialValues({
      'xprs.namedArchivers': ['X3WWAJ'],
    });
    await PreferencesService.instance();
    XprsMonitor.instance.clear();
    XprsMonitor.instance.offer(
        XprsPacket.parse('t:service f:X3WWAJ-2 serve:archive')!,
        bearer: 'lan',
        selfCallsign: 'X1TEST');

    final alwaysOn = (RnsService.instance
            .graphSnapshot(includeXprs: true, role: 'alwayson')['nodes'] as List)
        .cast<Map<String, dynamic>>()
        .map((n) => n['id'] as String);
    // The node keeps the callsign it aired (suffix and all -- that IS the
    // device); what the suffix must not do is stop the match.
    expect(alwaysOn, contains('xprs:X3WWAJ-2'),
        reason: 'named by the operator, and the -2 suffix is the same station');

    // ...and it must NOT also show up under archivers.
    final archivers = (RnsService.instance
            .graphSnapshot(includeXprs: true, role: 'archive')['nodes'] as List)
        .cast<Map<String, dynamic>>()
        .map((n) => n['id'] as String);
    expect(archivers, isNot(contains('xprs:X3WWAJ-2')));

    PreferencesService.resetForTest();
    SharedPreferences.setMockInitialValues({});
    await PreferencesService.instance();
    XprsMonitor.instance.clear();
  });

  test('a station is badged by the spool\'s verdict, and a forgery sticks', () {
    XprsMonitor.instance.clear();
    final beacon =
        XprsPacket.parse('t:observation f:X3WWAJ link:lan peers:1');
    XprsMonitor.instance
        .offer(beacon!, bearer: 'lan', selfCallsign: 'X1TEST');

    Map meta() => ((RnsService.instance.graphSnapshot(includeXprs: true)['nodes']
                as List)
            .cast<Map<String, dynamic>>()
            .firstWhere((n) => n['id'] == 'xprs:X3WWAJ')['meta'] as Map);

    // Nothing judged yet says nothing — which is not the same as "unsigned".
    expect(meta().containsKey('sig'), false);

    XprsMonitor.instance.recordVerdict('X3WWAJ', XprsSigState.verified);
    expect(meta()['sig'], 'verified');

    // One forgery outranks any number of good packets, and does not wash out.
    XprsMonitor.instance.recordVerdict('X3WWAJ', XprsSigState.forged);
    XprsMonitor.instance.recordVerdict('X3WWAJ', XprsSigState.verified);
    expect(meta()['sig'], 'forged',
        reason: 'a later good packet must not clear a forgery');
    expect(meta()['sigForged'], 1);

    // A verdict for a station the air view never heard is not a sighting.
    XprsMonitor.instance.recordVerdict('X9GHOST', XprsSigState.verified);
    expect(
        (RnsService.instance.graphSnapshot(includeXprs: true)['nodes'] as List)
            .cast<Map<String, dynamic>>()
            .any((n) => n['id'] == 'xprs:X9GHOST'),
        false);

    XprsMonitor.instance.clear();
  });

  test('hears: carries through to the snapshot, and a relayed copy does not '
      'count as directly heard', () {
    XprsMonitor.instance.clear();
    final beacon = XprsPacket.parse(
        't:observation f:X3WWAJ link:lan peers:3 hears:X1TEST,X1BOA3');
    XprsMonitor.instance
        .offer(beacon!, bearer: 'lan', selfCallsign: 'X1TEST');

    final meta = ((RnsService.instance.graphSnapshot(includeXprs: true)['nodes']
                as List)
            .cast<Map<String, dynamic>>()
            .firstWhere((n) => n['id'] == 'xprs:X3WWAJ')['meta'] as Map);
    expect(meta['hears'], ['X1TEST', 'X1BOA3'],
        reason: 'our own callsign in here is the station saying it hears us');
    expect(meta['peers'], 3);

    // A station known ONLY through a digipeater is not directly heard, so it
    // must never enter our own hears: list (section 10.6.3).
    final relayed =
        XprsPacket.parse('t:observation f:X5FAR1 link:lan via:X3WWAJ');
    XprsMonitor.instance
        .offer(relayed!, bearer: 'lan', selfCallsign: 'X1TEST');
    final direct = XprsMonitor.instance.directlyHeard();
    expect(direct, contains('X3WWAJ'));
    expect(direct, isNot(contains('X5FAR1')));

    XprsMonitor.instance.clear();
  });

  // ── Reachability and readings, the two things the node panel asks for ──

  test('a station heard on two bearers is reachable on both, not the last one',
      () {
    XprsMonitor.instance.clear();
    final p = XprsPacket.parse('t:observation f:X3DUAL link:lan peers:1')!;
    // Same station, two radios. Before bearers were a set, the second offer
    // simply overwrote the first and the station claimed only ESP-NOW -- so a
    // device you could reach two ways showed one, and the BLE5 legend chip
    // could read 0 with a BLE5 device on the canvas.
    XprsMonitor.instance.offer(p, bearer: 'ble', selfCallsign: 'X1TEST');
    XprsMonitor.instance.offer(p, bearer: 'espnow', selfCallsign: 'X1TEST');

    final st = XprsMonitor.instance.stations['X3DUAL']!;
    expect(st.bearers.keys, containsAll(['ble', 'espnow']));
    expect(st.bearer, 'espnow', reason: 'still the most recent, for one-word readers');

    final now = DateTime.now().millisecondsSinceEpoch;
    expect(st.bearersFresh(now, 600000), containsAll(['ble', 'espnow']));
    // Each bearer ages on its own clock: BLE5 going quiet is not the LAN
    // going quiet.
    st.bearers['ble'] = now - 900000;
    expect(st.bearersFresh(now, 600000), ['espnow']);

    final node = (RnsService.instance.graphSnapshot(includeXprs: true)['nodes']
            as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((n) => n['id'] == 'xprs:X3DUAL');
    expect((node['meta'] as Map)['bearers'], contains('espnow'));
    XprsMonitor.instance.clear();
  });

  test('what a station measured reaches the panel, unit and all', () {
    XprsMonitor.instance.clear();
    final wx = XprsPacket.parse('t:observation f:X3WX01 link:lan '
        'temp:14.2C hum:78% batt:64% source:solar')!;
    XprsMonitor.instance.offer(wx, bearer: 'lan', selfCallsign: 'X1TEST');

    final st = XprsMonitor.instance.stations['X3WX01']!;
    // The TEXT, never a parsed number: the unit is part of the value
    // (section 4.4), and 14.2 alone has lost what it measured.
    expect(st.readings['temp'], '14.2C');
    expect(st.readings['hum'], '78%');
    expect(st.readings['batt'], '64%');
    expect(st.readings['source'], 'solar');

    final node = (RnsService.instance.graphSnapshot(includeXprs: true)['nodes']
            as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((n) => n['id'] == 'xprs:X3WX01');
    expect(((node['meta'] as Map)['readings'] as Map)['temp'], '14.2C');
    XprsMonitor.instance.clear();
  });

  test('energy readings reach the panel as sent (section 15.5.2)', () {
    XprsMonitor.instance.clear();
    final home = XprsPacket.parse('t:observation f:X1HOME source:solar '
        'produces:1900W consumes:4410W grid:0W storage:2510W charged:36% '
        'lifegridin:1200000Wh ts:2026-09-14_14:36:00')!;
    XprsMonitor.instance.offer(home, bearer: 'lan', selfCallsign: 'X1TEST');

    final st = XprsMonitor.instance.stations['X1HOME']!;
    expect(st.readings['source'], 'solar');
    expect(st.readings['produces'], '1900W');
    expect(st.readings['consumes'], '4410W');
    expect(st.readings['grid'], '0W');
    expect(st.readings['storage'], '2510W');
    expect(st.readings['charged'], '36%');
    expect(st.readings['lifegridin'], '1200000Wh');

    // A plug reports one appliance under `load:`, never the house's consumes.
    final plug = XprsPacket.parse('t:observation f:X1PLUG state:on load:65W '
        'lifeload:12400Wh ts:2026-09-14_14:36:00')!;
    XprsMonitor.instance.offer(plug, bearer: 'lan', selfCallsign: 'X1TEST');
    final ps = XprsMonitor.instance.stations['X1PLUG']!;
    expect(ps.readings['load'], '65W');
    expect(ps.readings['lifeload'], '12400Wh');
    expect(ps.readings.containsKey('consumes'), isFalse);
    XprsMonitor.instance.clear();
  });

  test('a station that measured nothing carries no readings key', () {
    XprsMonitor.instance.clear();
    final b = XprsPacket.parse('t:observation f:X3BARE link:lan peers:1')!;
    XprsMonitor.instance.offer(b, bearer: 'lan', selfCallsign: 'X1TEST');
    final node = (RnsService.instance.graphSnapshot(includeXprs: true)['nodes']
            as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((n) => n['id'] == 'xprs:X3BARE');
    expect((node['meta'] as Map).containsKey('readings'), isFalse,
        reason: 'absent is not the same as empty; the panel shows no section');
    XprsMonitor.instance.clear();
  });

  test('the graph draws who a gateway brought in from a radio network, and nobody of Telegram', () {
    XprsMonitor.instance.clear();
    final was = XprsActivity.archiveSince;
    addTearDown(() {
      XprsActivity.archiveSince = was;
      XprsActivity.reset();
    });
    final t = DateTime.now().millisecondsSinceEpoch - 60000;
    XprsActivity.archiveSince = (_) => [
          (call: 'MT0C39F654', tsMs: t, net: ''),
          (call: 'CT2XYZ', tsMs: t, net: 'aprs'),
          (call: 'TG1234567890', tsMs: t, net: ''),
          (call: 'X1GONE', tsMs: t, net: ''),
        ];
    XprsActivity.reset();
    // The gateway aired the words of the node on the LAN, and a replay of
    // somebody who said nothing today came by: both are in the monitor.
    for (final w in [
      't:message f:MT0C39F654 via:X3GATE m:hello',
      't:message f:X1LONGAGO ts:2026-01-01_00:00:00 m:old',
    ]) {
      XprsMonitor.instance
          .offer(XprsPacket.parse(w)!, bearer: 'lan', selfCallsign: 'X1TEST');
    }
    final snap = RnsService.instance.graphSnapshot(includeXprs: true);
    final nodes = (snap['nodes'] as List).cast<Map<String, dynamic>>();
    final ids = {for (final n in nodes) n['id']};
    expect(ids, isNot(contains('xprs:MT0C39F654')),
        reason: 'a node of another network is one dot, under its network');
    expect(ids, isNot(contains('xprs:X1LONGAGO')),
        reason: 'a replay of old words draws nobody');
    expect(ids, contains('net:meshtastic:MT0C39F654'));
    expect(ids, contains('net:aprs:CT2XYZ'));
    expect(ids.any((i) => '$i'.contains('TG1234567890')), false,
        reason: 'a network behind an account is not drawn');
    final mt = nodes.firstWhere((n) => n['id'] == 'net:meshtastic:MT0C39F654');
    expect(mt['via'], 'radio');
    expect((mt['meta'] as Map)['role'], 'Meshtastic');
    // "Who is in the room" is another question.
    final local = RnsService.instance.graphSnapshot(localOnly: true, includeXprs: true);
    expect((local['nodes'] as List).any((n) => '${(n as Map)['id']}'.startsWith('net:')), false);
    XprsMonitor.instance.clear();
  });

  test('a node hangs from the gateway that brought it in, and from both when two hear it', () {
    XprsMonitor.instance.clear();
    final was = XprsActivity.archiveSince;
    final wasBy = RnsService.graphBroughtBy;
    addTearDown(() {
      XprsActivity.archiveSince = was;
      RnsService.graphBroughtBy = wasBy;
      XprsActivity.reset();
      XprsMonitor.instance.clear();
    });
    final t = DateTime.now().millisecondsSinceEpoch - 60000;
    XprsActivity.archiveSince = (_) => [
          (call: 'MT0C39F654', tsMs: t, net: ''),
          (call: 'MT11111111', tsMs: t, net: ''),
          (call: 'MT22222222', tsMs: t, net: ''),
          (call: 'X1RELAYD', tsMs: t, net: ''),
        ];
    // What the archive kept: one node heard by two gateways, one by one,
    // and one whose gateway nobody wrote down.
    RnsService.graphBroughtBy = (_) => {
          'MT0C39F654': ['X3GATE', 'X3OTHER'],
          'MT11111111': ['X3GATE'],
        };
    XprsActivity.reset();
    // Somebody of XPRS whose words a station passed on.
    XprsMonitor.instance.offer(
        XprsPacket.parse('t:message f:X1RELAYD m:hello via:X3MIDDLE')!,
        bearer: 'lan',
        selfCallsign: 'X1TEST');
    final snap = RnsService.instance.graphSnapshot(includeXprs: true);
    final nodes = {
      for (final n in (snap['nodes'] as List).cast<Map<String, dynamic>>())
        n['id'] as String: n,
    };
    final edges = (snap['edges'] as List).cast<Map<String, dynamic>>();
    final self = nodes.values.firstWhere((n) => n['kind'] == 'self')['id'];
    Set<Object?> into(String id) =>
        {for (final e in edges) if (e['to'] == id) e['from']};

    final both = nodes['net:meshtastic:MT0C39F654']!;
    expect(both['relayer'], 'xprs:X3GATE');
    expect((both['meta'] as Map)['relayers'], ['xprs:X3GATE', 'xprs:X3OTHER']);
    expect(into('net:meshtastic:MT0C39F654'), {'xprs:X3GATE', 'xprs:X3OTHER'},
        reason: 'a line to each gateway, none from here');
    expect(into('net:meshtastic:MT11111111'), {'xprs:X3GATE'});
    expect(nodes.keys, containsAll(['xprs:X3GATE', 'xprs:X3OTHER']),
        reason: 'a gateway is drawn for what hangs from it');

    final lost = nodes['net:meshtastic:MT22222222']!;
    expect((lost['meta'] as Map)['path'], 'unknown');
    expect(into('net:meshtastic:MT22222222'), isEmpty,
        reason: 'no line that nobody measured');

    final relayed = nodes['xprs:X1RELAYD']!;
    expect(relayed['relayer'], 'xprs:X3MIDDLE');
    expect(into('xprs:X1RELAYD'), {'xprs:X3MIDDLE'});
    expect(into('xprs:X1RELAYD'), isNot(contains(self)));
  });
}
