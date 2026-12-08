// A `cmd:file` ask to a station that never answers must not hold the caller
// for the transfer's hour. Measured on the C61: the updater asked the ESP32 for
// a release it could not hold and sat at 0% for as long as anyone watched.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/services/xprs/xprs_files.dart';
import 'package:xprs/services/xprs/xprs_id.dart';
import 'package:xprs/services/xprs/xprs_packet.dart';
import 'package:xprs/services/xprs/xprs_publisher.dart';

class _Recorder implements XprsBearer {
  final List<String> sent = [];
  @override
  String get name => 'ble5';
  @override
  String get archiveBearer => 'ble';
  @override
  bool get shortRange => true;
  @override
  Future<bool> get active async => true;
  @override
  Future<XprsSendResult> send(String wire,
      {required int part, String slot = 'status', Duration? ttl, bool datagram = false, bool verbatim = false}) async {
    sent.add(wire);
    return XprsSendResult.sent;
  }
}

const _sha =
    '72088e1a542fda167831a58b2c2b07aba76d246a4673536f1ebdeba78707173a';

void main() {
  late _Recorder air;
  setUp(() {
    air = _Recorder();
    XprsPublisher.instance.bearers = [air];
    XprsFileFetch.instance.internetFetch = null;
    // The internet lane waits this long for a 202 before starting without
    // one; the tests here are about what happens after it has started.
    XprsFileFetch.internetGrace = const Duration(milliseconds: 20);
  });

  tearDown(() {
    XprsFileFetch.instance.internetFetch = null;
    XprsFileFetch.internetGrace = const Duration(seconds: 3);
  });

  String askId() {
    final ask = air.sent.firstWhere((w) => w.contains('cmd:file'));
    return xprsIdentifier(XprsPacket.parse(ask)!);
  }

  XprsPacket result(String id, int code) => XprsPacket.parse(
      't:result f:X3GSLC d:X1SELF ts:2026-08-30_08:00:00 r:$id code:$code')!;

  test('unanswered within acceptWithin gives up, long before the timeout',
      () async {
    final sw = Stopwatch()..start();
    final path = await XprsFileFetch.instance.fetch(
      archiver: 'X3GSLC',
      shaHex: _sha,
      selfCallsign: 'X1SELF',
      ext: 'apk',
      timeout: const Duration(seconds: 30),
      acceptWithin: const Duration(milliseconds: 200),
    );
    expect(path, isNull);
    expect(sw.elapsedMilliseconds, lessThan(2000),
        reason: 'the ask was unanswered; that is known in 200 ms, not 30 s');
  });

  test('a 202 in hand hands over to the transfer timeout', () async {
    final fut = XprsFileFetch.instance.fetch(
      archiver: 'X3GSLC',
      shaHex: _sha,
      selfCallsign: 'X1SELF',
      ext: 'apk',
      timeout: const Duration(seconds: 30),
      acceptWithin: const Duration(milliseconds: 200),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    XprsFileFetch.instance.onResult(result(askId(), 202));
    var done = false;
    // ignore: unawaited_futures
    fut.whenComplete(() => done = true);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(done, isFalse, reason: 'accepted — the bytes are coming');
    // The holder then refuses after all: that still ends the wait.
    XprsFileFetch.instance.onResult(result(askId(), 404));
    expect(await fut, isNull);
  });

  test('the internet lane wins the race and completes the fetch (§11.2.2)',
      () async {
    XprsFileFetch.instance.internetFetch =
        (sha, ext, archiver, destDir) async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      return '/tmp/from-internet.apk';
    };
    final path = await XprsFileFetch.instance.fetch(
      archiver: 'X3GSLC',
      shaHex: _sha,
      selfCallsign: 'X1SELF',
      ext: 'apk',
      timeout: const Duration(seconds: 30),
      acceptWithin: const Duration(seconds: 5),
    );
    expect(path, '/tmp/from-internet.apk',
        reason: 'no 202, no bulk bytes — the internet middle delivered first');
  });

  test('a later bulk arrival after the internet won is a harmless no-op',
      () async {
    XprsFileFetch.instance.internetFetch =
        (sha, ext, archiver, destDir) async => '/tmp/net.bin';
    final path = await XprsFileFetch.instance.fetch(
      archiver: 'X3GSLC',
      shaHex: _sha,
      selfCallsign: 'X1SELF',
      ext: 'bin',
      timeout: const Duration(seconds: 30),
    );
    expect(path, '/tmp/net.bin');
    // The bulk lane finishes second; the waiter is gone, so this does nothing.
    XprsFileFetch.instance.noteInboundComplete(_sha, '/tmp/bulk.bin');
  });

  test('internetFetch returning null falls through to the ordinary flow',
      () async {
    XprsFileFetch.instance.internetFetch =
        (sha, ext, archiver, destDir) async => null;
    final path = await XprsFileFetch.instance.fetch(
      archiver: 'X3GSLC',
      shaHex: _sha,
      selfCallsign: 'X1SELF',
      ext: 'apk',
      timeout: const Duration(seconds: 30),
      acceptWithin: const Duration(milliseconds: 200),
    );
    expect(path, isNull, reason: 'no internet, no answer — unchanged behaviour');
  });

  test('a holder an archiver names is reached on Reticulum by its identity',
      () async {
    // Bench 2026-12-08: the archiver answered `404 m:try X3XZTZ`, the
    // device holding the file, but the reader knew no message address for a
    // device callsign and the XPRS ask went nowhere. The bytes come on a
    // Reticulum link, which only needs the holder's stated identity: that is
    // asked of the archiver that named it, and the link is started.
    final named = <String>[];
    final pulled = <String>[];
    XprsFileFetch.instance.holderNamed = (h, by) async {
      named.add('$h<-$by');
      return true;
    };
    XprsFileFetch.instance.internetFetch = (sha, ext, from, dir) async {
      pulled.add(from);
      return from == 'X3HOLD' ? '/tmp/$sha.$ext' : null;
    };
    addTearDown(() => XprsFileFetch.instance.holderNamed = null);
    final fut = XprsFileFetch.instance.fetch(
      archiver: 'X3GSLC',
      shaHex: _sha,
      selfCallsign: 'X1SELF',
      ext: 'bin',
      timeout: const Duration(seconds: 5),
      acceptWithin: const Duration(seconds: 2),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    XprsFileFetch.instance.onResult(XprsPacket.parse(
        't:result f:X3GSLC d:X1SELF ts:2026-08-30_08:00:00 r:${askId()} '
        'code:404 m:try X3HOLD')!);
    expect(await fut, '/tmp/$_sha.bin');
    expect(named, ['X3HOLD<-X3GSLC']);
    expect(pulled, contains('X3HOLD'));
    expect(air.sent.where((w) => w.contains('d:X3HOLD')), isNotEmpty,
        reason: 'the XPRS ask still goes, for a holder that has an address');
  });

  test('the holder is tried again the moment its identity lands, not a '
      'minute later', () async {
    // Bench 2026-12-08: the identity came 5 s after the ask, but the first
    // run had already failed without it and the retry waited 60 s.
    final identity = Completer<bool>();
    var runs = 0;
    XprsFileFetch.instance.holderNamed = (h, by) => identity.future;
    XprsFileFetch.instance.internetFetch = (sha, ext, from, dir) async {
      if (from != 'X3HOLD') return null;
      runs++;
      return identity.isCompleted ? '/tmp/$sha.$ext' : null;
    };
    addTearDown(() => XprsFileFetch.instance.holderNamed = null);
    final fut = XprsFileFetch.instance.fetch(
      archiver: 'X3GSLC',
      shaHex: _sha,
      selfCallsign: 'X1SELF',
      ext: 'bin',
      timeout: const Duration(seconds: 10),
      acceptWithin: const Duration(seconds: 5),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    XprsFileFetch.instance.onResult(XprsPacket.parse(
        't:result f:X3GSLC d:X1SELF ts:2026-08-30_08:00:00 r:${askId()} '
        'code:404 m:try X3HOLD')!);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(runs, 1, reason: 'the first run, without the identity, failed');
    identity.complete(true);
    final sw = Stopwatch()..start();
    expect(await fut, '/tmp/$_sha.bin');
    expect(runs, 2);
    expect(sw.elapsed, lessThan(const Duration(seconds: 2)),
        reason: 'not on the 60 s retry timer');
  });
}
