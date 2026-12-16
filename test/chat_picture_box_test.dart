import 'dart:ui' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/widgets/media_view.dart' show chatPictureBox;

/// The box a chat picture gets, Telegram's way: ordinary shapes whole at the
/// bubble's width, tall and wide ones held to limits and cut to the box.
void main() {
  const w = 280.0;
  test('a landscape photo fills the width, its own shape', () {
    expect(chatPictureBox(4 / 3, maxW: w), const Size(280, 210));
  });
  test('a square picture is whole', () {
    expect(chatPictureBox(1, maxW: w), const Size(280, 280));
  });
  test('Karma card (576 x 624) is whole', () {
    final b = chatPictureBox(576 / 624, maxW: w);
    expect(b.width, 280);
    expect(b.height, closeTo(303.3, 0.1));
  });
  test('a tall photo (3:4 portrait) is held in height and narrows', () {
    final b = chatPictureBox(3 / 4, maxW: w);
    expect(b.height, closeTo(322, 0.01));
    expect(b.width, closeTo(241.5, 0.01));
  });
  test('a phone screenshot narrows to the minimum width', () {
    final b = chatPictureBox(9 / 19.5, maxW: w);
    expect(b, const Size(150, 322));
  });
  test('a very tall picture keeps the minimum width and is cut', () {
    final b = chatPictureBox(1 / 5, maxW: w);
    expect(b, const Size(150, 322));
  });
  test('a panorama keeps the minimum height and is cut', () {
    final b = chatPictureBox(5, maxW: w);
    expect(b, const Size(280, 100));
  });
  test('a broken shape falls back to a plain box', () {
    expect(chatPictureBox(0, maxW: w), const Size(280, 210));
  });
}
