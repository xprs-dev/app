// An identifier handed back to a wapp ends with a NUL (writeWappId): the
// three calls that return one give a status code, not a length, and a buffer
// that already held "message" turned "e46175" into "e46175essage" -- the
// Chat wapp's own long Global post, drawn twice on the phone that sent it
// (2026-12-02).
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/wapp_engine.dart';

/// The C string at [ptr], as the wapp reads it.
String cString(Uint8List mem, int ptr) {
  var e = ptr;
  while (e < mem.length && mem[e] != 0) {
    e++;
  }
  return utf8.decode(mem.sublist(ptr, e));
}

void main() {
  test('the id ends where it ends, whatever the buffer held before', () {
    final mem = Uint8List(64);
    mem.setAll(10, utf8.encode('xmessagex'));
    writeWappId(mem, 10, 8, 'e46175');
    expect(cString(mem, 10), 'e46175');
  });

  test('an id longer than the buffer is cut, and still ends', () {
    final mem = Uint8List(16)..fillRange(0, 16, 0x41);
    writeWappId(mem, 0, 8, 'abcdefghij');
    expect(cString(mem, 0), 'abcdefg');
    expect(mem[8], 0x41, reason: 'nothing written past the buffer');
  });

  test('an empty id is an empty string, not the old contents', () {
    final mem = Uint8List(8)..setAll(0, utf8.encode('stale!'));
    writeWappId(mem, 0, 8, '');
    expect(cString(mem, 0), '');
  });
}
