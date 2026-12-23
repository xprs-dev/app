// The core file-fetch entry point: the lane it chooses by size and
// reachability, that a file already held is re-used with no wire, and that a
// second ask for the same file joins the first rather than starting a
// duplicate. The lane policy (decide) is pure and tested on its own.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/services/media/media_fetch.dart';
import 'package:xprs/services/xprs/xprs_archive.dart';
import 'package:xprs/services/xprs/xprs_ingest.dart';
import 'package:xprs/services/xprs/xprs_packet.dart';
import 'package:xprs/util/media_archive.dart';
import 'package:xprs/util/media_ref.dart';

void main() {

  const kb = 1024;
  const packetCap = 32 * 1024;

  group('decide: the lane by size and reachability', () {
    test('packet-lane sized (or unknown) always takes the packet lane', () {
      for (final tapped in [false, true]) {
        expect(
            MediaFetch.decide(
                size: 4 * kb, link: false, bleOnly: true, maxMb: 10, userTapped: tapped),
            MediaLane.packet);
        expect(
            MediaFetch.decide(
                size: null, link: false, bleOnly: false, maxMb: 0, userTapped: tapped),
            MediaLane.packet);
      }
    });

    test('a big file over a link, within the ceiling, takes bulk + internet', () {
      expect(
          MediaFetch.decide(
              size: 3 * 1024 * kb, link: true, bleOnly: false, maxMb: 10, userTapped: false),
          MediaLane.bulkAndInternet);
    });

    test('a big file reachable only over a shared radio WAITS for a tap', () {
      expect(
          MediaFetch.decide(
              size: 3 * 1024 * kb, link: false, bleOnly: true, maxMb: 10, userTapped: false),
          MediaLane.wait,
          reason: '10 MB over BLE jams the channel — never unasked');
      // Tapped, it goes (internet-only, since bleOnly means no usable link).
      expect(
          MediaFetch.decide(
              size: 3 * 1024 * kb, link: false, bleOnly: true, maxMb: 10, userTapped: true),
          MediaLane.internetOnly);
    });

    test('over the ceiling waits unless tapped', () {
      expect(
          MediaFetch.decide(
              size: 50 * 1024 * kb, link: true, bleOnly: false, maxMb: 10, userTapped: false),
          MediaLane.wait);
      expect(
          MediaFetch.decide(
              size: 50 * 1024 * kb, link: true, bleOnly: false, maxMb: 10, userTapped: true),
          MediaLane.bulkAndInternet);
    });

    test('auto-download off (maxMb 0): a big file waits, tap sends it', () {
      expect(
          MediaFetch.decide(
              size: 100 * kb, link: true, bleOnly: false, maxMb: 0, userTapped: false),
          MediaLane.wait);
      expect(
          MediaFetch.decide(
              size: 100 * kb, link: true, bleOnly: false, maxMb: 0, userTapped: true),
          MediaLane.bulkAndInternet);
    });

    test('the packet-lane cap is the real threshold', () {
      expect(
          MediaFetch.decide(
              size: packetCap, link: false, bleOnly: false, maxMb: 10, userTapped: false),
          MediaLane.packet);
      expect(
          MediaFetch.decide(
              size: packetCap + 1, link: false, bleOnly: false, maxMb: 10, userTapped: false),
          MediaLane.internetOnly);
    });
  });

  group('want: re-use and dedup', () {
    late Directory dir;
    late MediaArchive archive;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('media_fetch_test_');
      archive = MediaArchive.forDirectory(dir.path);
      MediaFetch.instance.archive = (() => archive);
      MediaFetch.instance.selfCallsign = (() => 'X1SELF');
      MediaFetch.instance.internetResolve = null; // no lane runs in this test
      archive.onPut = MediaFetch.instance.notePut;
    });

    tearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('a file already held resolves at once, no lane', () async {
      final token = archive.putBytes(Uint8List.fromList([1, 2, 3]), 'bin');
      final ref = MediaRef.parse(token)!;
      final before = MediaFetch.instance.served;
      expect(await MediaFetch.instance.want(ref), isTrue);
      expect(MediaFetch.instance.served, before + 1);
      expect(MediaFetch.instance.progress(ref.sha256).state, MediaState.ready);
    });

    test('the receive door asks for a file the message referenced', () {
      // The reference is a FIELD now (§7.7.7), so nothing in the text triggers
      // a fetch, and every trigger there used to be lived in a widget: a
      // picture arrived only if somebody happened to be looking at the
      // conversation. The core wants it at the funnel, or nobody does.
      final bytes = Uint8List.fromList(List.generate(400, (i) => i % 251));
      final token = MediaArchive.forDirectory(
              Directory.systemTemp.createTempSync('probe_').path)
          .putBytes(bytes, 'png');
      final ref = MediaRef.parse(token)!;
      final field = token.substring(5); // `file:` value, as it rides the wire

      XprsArchive.instance.selfCallsign = 'X1SELF';
      XprsIngest.heard(
          XprsPacket.parse('t:message f:X1PEER d:X1SELF '
              'ts:2026-09-08_14:26:40 file:$field size:400 m:look')!,
          bearer: 'lan',
          selfCallsign: 'X1SELF');

      expect(MediaFetch.instance.progress(ref.sha256).state,
          isNot(MediaState.absent),
          reason: 'a message addressed to us starts the fetch on sight');
    });

    test('somebody else\'s mail is not fetched — an archiver is not a hoarder',
        () {
      final bytes = Uint8List.fromList(List.generate(400, (i) => (i * 7) % 251));
      final token = MediaArchive.forDirectory(
              Directory.systemTemp.createTempSync('probe2_').path)
          .putBytes(bytes, 'png');
      final ref = MediaRef.parse(token)!;
      final field = token.substring(5);

      XprsArchive.instance.selfCallsign = 'X1SELF';
      XprsIngest.heard(
          XprsPacket.parse('t:message f:X1PEER d:X1OTHER '
              'ts:2026-09-08_14:26:40 file:$field size:400 m:look')!,
          bearer: 'lan',
          selfCallsign: 'X1SELF');

      expect(MediaFetch.instance.progress(ref.sha256).state, MediaState.absent);
    });

    MediaRef refOf(int seed) => MediaRef.parse(MediaArchive.forDirectory(
            Directory.systemTemp.createTempSync('probe_').path)
        .putBytes(Uint8List.fromList(List.generate(300, (i) => (i * seed) % 251)), 'png'))!;

    test('a holder not named before is asked too, once; an address is none',
        () async {
      final asked = <String?>[];
      MediaFetch.instance.internetResolve = (sha, ext, {from}) async {
        asked.add(from);
        return false;
      };
      final ref = refOf(11);
      unawaited(MediaFetch.instance.want(ref, from: 'ann@example.org', size: 300));
      await pumpEventQueue();
      expect(asked, isNot(contains('ann@example.org')));
      asked.clear();
      for (var i = 0; i < 3; i++) {
        unawaited(MediaFetch.instance.want(ref, from: 'X3GATE', size: 300));
        await pumpEventQueue();
      }
      expect(asked, ['X3GATE'], reason: 'joined, and asked as one more source');
    });

    test('the file of an e-mail is left to the mail reader', () {
      final ref = refOf(13);
      XprsArchive.instance.selfCallsign = 'X1SELF';
      XprsIngest.heard(
          XprsPacket.parse('t:message f:ann@example.org d:X1SELF '
              'ts:2026-12-23_07:55:00 file:${ref.sha256}.eml size:976 via:X3GATE')!,
          bearer: 'lan',
          selfCallsign: 'X1SELF');
      expect(MediaFetch.instance.progress(ref.sha256).state, MediaState.absent);
    });

    test('onPut completes a waiter — the bytes landing is the completion',
        () async {
      // A packet-lane want with no reachable holder still opens a waiter; the
      // archive receiving the bytes (any lane) is what completes it.
      final bytes = Uint8List.fromList(List.generate(500, (i) => i % 256));
      // Compute the ref the bytes will have without storing them yet.
      final token = MediaArchive.forDirectory(
              Directory.systemTemp.createTempSync('probe_').path)
          .putBytes(bytes, 'png');
      final ref = MediaRef.parse(token)!;

      final want = MediaFetch.instance.want(ref, from: 'X1PEER', size: 500);
      // Same ref again → the same future, not a second attempt.
      expect(identical(want, MediaFetch.instance.want(ref, from: 'X1PEER')), isTrue,
          reason: 'one in-flight per sha');
      // The bytes arrive by whatever lane → onPut → the waiter completes true.
      archive.putBytes(bytes, 'png');
      expect(await want, isTrue);
      expect(MediaFetch.instance.progress(ref.sha256).state, MediaState.ready);
    });
  });
}
