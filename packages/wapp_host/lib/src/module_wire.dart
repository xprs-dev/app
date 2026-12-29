/*
 * module_wire -- what passes between this server and the processes its wapps
 * and bots run in (module_process.dart, module_child.dart).
 *
 * A module (WebAssembly) calls its host and has the answer when the call
 * returns, so its process asks over a pipe and waits. Never the other way
 * round: the server sends work and goes on. That is why nothing a module does
 * can hold the server, which a freeze of eleven minutes taught (2026-12-23).
 *
 * A frame is [length][length of the head][head: JSON][blob]. The blob is a
 * module or what a call read or answered.
 */
import 'dart:convert';
import 'dart:typed_data';

typedef Frame = ({Map<String, dynamic> head, Uint8List blob});

final Uint8List _none = Uint8List(0);

Uint8List frameOf(Map<String, Object?> head, [Uint8List? blob]) {
  final h = utf8.encode(jsonEncode(head));
  final b = blob ?? _none;
  final out = Uint8List(8 + h.length + b.length);
  ByteData.sublistView(out)
    ..setUint32(0, 4 + h.length + b.length)
    ..setUint32(4, h.length);
  out
    ..setRange(8, 8 + h.length, h)
    ..setRange(8 + h.length, out.length, b);
  return out;
}

Frame frameIn(Uint8List body) {
  final n = ByteData.sublistView(body).getUint32(0);
  return (
    head: jsonDecode(utf8.decode(Uint8List.sublistView(body, 4, 4 + n))) as Map<String, dynamic>,
    blob: Uint8List.sublistView(body, 4 + n)
  );
}

/// Frames out of a stream of bytes that knows nothing of them.
class FrameReader {
  Uint8List _left = _none;

  Iterable<Frame> add(List<int> more) sync* {
    final b = BytesBuilder(copy: false)
      ..add(_left)
      ..add(more);
    final all = b.takeBytes();
    var at = 0;
    while (all.length - at >= 4) {
      final n = ByteData.sublistView(all, at).getUint32(0);
      if (all.length - at - 4 < n) break;
      yield frameIn(Uint8List.sublistView(all, at + 4, at + 4 + n));
      at += 4 + n;
    }
    _left = Uint8List.fromList(Uint8List.sublistView(all, at));
  }
}

/// A host call by its shape: what it takes, then what it answers.
///
///   s  text (pointer, length)         b  bytes (pointer, length)
///   i  a number
///   o  room for an answer (pointer, size); one that does not fit is refused
///      with minus the size it needs
///   t  the same, cut to what fits
///   z  the same, cut and ended with a zero
///
/// The answer is a number (`>i`), or nothing (`>v`): `xprs_history` is `so>i`.
typedef Shape = String;
