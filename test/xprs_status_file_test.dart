// A picture in a status (XPRS.md 7.7.7, section 27): the reference is a field
// beside the words with the size a receiver decides with, a picture too big for
// the packet lane travels as its preview, and a picture with no words is a
// packet with no `m:` at all. The same lift a message gets (xprs_file_lift).
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/services/xprs/xprs_file_lift.dart';
import 'package:xprs/services/xprs/xprs_packet.dart';
import 'package:xprs/services/xprs/xprs_publisher.dart';
import 'package:xprs_core/src/services/xprs/xprs_sig.dart' show xprsSignNostr;

const _orig = 'A6CIaMWn2YqtvxOsXv_PyxY_d7M3IJaYgeBjW5pmS-w';
const _prev = 'nYxKzGm4vT2pQ8dW5jR7cL0aFbNs9hUe3oXiC6EkM1w';

void main() {
  setUp(() {
    XprsFileLift.meta = (sha) => switch (sha) {
          _orig => (size: 724396, name: 'photo.jpg'),
          _prev => (size: 19901, name: null),
          _ => null,
        };
    XprsFileLift.preview = (sha) => sha == _orig ? '$_prev.jpg' : null;
  });
  tearDown(() {
    XprsFileLift.meta = null;
    XprsFileLift.preview = null;
  });

  XprsPacket one(List<String> w) {
    expect(w, hasLength(1));
    return XprsPacket.parse(w.single)!;
  }

  test('a large photo travels as its preview, a field with its size', () {
    final p = one(XprsPublisher.instance
        .debugStatusWires('X16JK8', 'the antenna file:$_orig.jpg'));
    expect(p.type, 'status');
    expect(p['file'], '$_prev.jpg', reason: 'the preview, not the original');
    expect(p['size'], '19901');
    expect(p['m'], 'the antenna', reason: 'the words, without the token');
    expect(p.encode().indexOf('file:'), lessThan(p.encode().indexOf(' m:')),
        reason: 'a field before m:, never caption text');
  });

  test('a small picture travels as itself', () {
    XprsFileLift.preview = (_) => null;
    final p = one(XprsPublisher.instance
        .debugStatusWires('X16JK8', 'tiny file:$_prev.jpg'));
    expect(p['file'], '$_prev.jpg');
    expect(p['size'], '19901');
  });

  test('a picture with no words has no m: at all', () {
    final p = one(
        XprsPublisher.instance.debugStatusWires('X16JK8', 'file:$_orig.jpg'));
    expect(p['file'], '$_prev.jpg');
    expect(p.has('m'), isFalse);
  });

  test('words alone are unchanged', () {
    final p = one(
        XprsPublisher.instance.debugStatusWires('X16JK8', 'good morning'));
    expect(p.has('file'), isFalse);
    expect(p['m'], 'good morning');
  });

  test('a correction names its original, and a reply stays a reply (7.8.1)', () {
    final edited = one(XprsPublisher.instance
        .debugStatusWires('X16JK8', 'meet at seven', editOf: '3F8923'));
    expect(edited.type, 'status');
    expect(edited['edit'], '3f8923', reason: 'identifiers are lower case');
    expect(edited['m'], 'meet at seven');
    expect(edited.fits, isTrue);
    final plain = one(XprsPublisher.instance
        .debugStatusWires('X16JK8', 'meet at seven', editOf: 'not-an-id'));
    expect(plain.has('edit'), isFalse, reason: 'a bad identifier is not sent');
  });

  // Status keeps a post to one packet (the person's choice, 2026-12-06): the
  // composer counts down from what is really left once a picture takes its
  // share, so it must agree with the signed packet byte for byte.
  test('the room a status has left is the signed packet\'s, to the byte', () {
    final key = BigInt.parse('1f3a5c7e9b2d4f6a8c0e1d3b5a7c9e2f4d6b8a0c1e3f5a7b9d2c4e6f8a0b1c3d', radix: 16);
    for (final (text, reply) in [
      ('good morning', null),
      ('the antenna file:$_orig.jpg', null),
      ('file:$_orig.jpg', null),
      ('meet at the harbour', 'a1b2c3'),
    ]) {
      final left = XprsPublisher.instance.statusRoom(text, replyTo: reply, callsign: 'X16JK8');
      final wires = XprsPublisher.instance.debugStatusWires('X16JK8', text, signingKey: key, replyTo: reply);
      expect(wires, hasLength(1));
      // A picture alone has no m: yet; the room for words already counts it.
      final noWords = !text.replaceAll('file:$_orig.jpg', '').trim().isNotEmpty;
      expect(XprsPacket.maxBytes - XprsPacket.parse(wires.single)!.byteLength - (noWords ? 3 : 0),
          left, reason: text);
    }
    // The count drops by one per letter from the very first one.
    final empty = XprsPublisher.instance.statusRoom('', callsign: 'X16JK8');
    expect(XprsPublisher.instance.statusRoom('a', callsign: 'X16JK8'), empty - 1);
    expect(XprsPublisher.instance.statusRoom('ab', callsign: 'X16JK8'), empty - 2);
    // Words that would not fit say so.
    expect(XprsPublisher.instance.statusRoom('x' * 300, callsign: 'X16JK8'), lessThan(0));
    // A picture leaves less room for words than none does.
    expect(XprsPublisher.instance.statusRoom('hi file:$_orig.jpg', callsign: 'X16JK8'),
        lessThan(XprsPublisher.instance.statusRoom('hi', callsign: 'X16JK8') - 50));
  });

  // A web page signs through the browser's NOSTR extension (XPRS.md 6.1.3):
  // a BIP-340 signature, 20 bytes longer than the app's. The room says so.
  test('a post a browser extension signs has its longer signature counted', () {
    final key = BigInt.parse('1f3a5c7e9b2d4f6a8c0e1d3b5a7c9e2f4d6b8a0c1e3f5a7b9d2c4e6f8a0b1c3d', radix: 16);
    final p = XprsPacket.parse(XprsPublisher.instance.debugStatusWires('X16JK8', 'good morning').single)!;
    final signed = xprsSignNostr(p, key);
    expect(XprsPublisher.instance.statusRoom('good morning', callsign: 'X16JK8', nostrSigned: true),
        XprsPacket.maxBytes - signed.byteLength);
  });
}
