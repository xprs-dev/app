// A picture in a chat bubble is the picture, not its preview. A large one
// travels as a small preview the message carries, with a t:file r: naming
// the original (XPRS.md 7.7.7); the bubble draws the original as soon as the
// device holds it, told by MediaFetch's events, and the viewer's Save keeps
// the original's own bytes.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:xprs/services/media/media_fetch.dart';
import 'package:xprs/services/media/media_ref_index.dart';
import 'package:xprs/services/xprs/xprs_packet.dart';
import 'package:xprs/util/media_archive.dart';
import 'package:xprs/util/media_ref.dart';
import 'package:xprs/wapp/geoui/widgets/media_view.dart';

Uint8List jpeg(int w, int h, int shade) {
  final im = img.Image(width: w, height: h);
  img.fill(im, color: img.ColorRgb8(shade, 90, 160));
  return Uint8List.fromList(img.encodeJpg(im, quality: 90));
}

/// The bytes the bubble's picture is decoded from.
int drawnBytes(WidgetTester t) {
  final image = t.widget<Image>(find.byType(Image).first).image;
  return ((image as ResizeImage).imageProvider as MemoryImage).bytes.length;
}

Future<void> settle(WidgetTester t) async {
  // The decode that teaches the bubble its shape runs outside fake time.
  for (var i = 0; i < 5; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await t.pump();
  }
}

void main() {
  late Directory tmp;
  late MediaArchive archive;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('chatpic');
    archive = MediaArchive.forDirectory('${tmp.path}/store');
    archive.onPut = MediaFetch.instance.notePut;
    debugSharedMediaArchive = archive;
    MediaFetch.instance.archive = () => archive;
    MediaRefIndex.instance.init('${tmp.path}/refs.zx');
    MediaRefIndex.instance.onOriginal = MediaFetch.instance.noteDescribed;
  });
  tearDown(() {
    debugSharedMediaArchive = null;
    MediaFetch.instance.archive = null;
    MediaRefIndex.instance.onOriginal = null;
    MediaRefIndex.instance.close();
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  testWidgets('the bubble draws the preview, then the original once it is here',
      (t) async {
    final small = jpeg(64, 48, 10);
    final big = jpeg(640, 480, 200);
    late MediaRef preview;
    late String originalValue;
    await t.runAsync(() async {
      preview = MediaRef.parse(archive.putBytes(small, 'jpg'))!;
      // The original's name, without holding it: put, read, remove.
      final tok = MediaArchive.forDirectory('${tmp.path}/other')
          .putBytes(big, 'jpg');
      originalValue = tok.substring('file:'.length);
    });
    // The message is drawn before its description arrives.
    MediaRefIndex.instance.note(
        XprsPacket.parse('t:message f:X1ARKL d:X1WATT ts:2026-09-08_10:00:00 '
            'file:${preview.sha256}.jpg size:${small.length} m:x')!,
        msgId: 'aa11bb');
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MediaThumbnail(
                ref: preview, from: 'X1ARKL', wholePicture: true))));
    await settle(t);
    expect(drawnBytes(t), small.length);
    expect(find.byIcon(Icons.hd_outlined), findsNothing);

    // The description names the original: the bubble marks it with its size.
    MediaRefIndex.instance.note(
        XprsPacket.parse('t:file f:X1ARKL d:X1WATT ts:2026-09-08_10:00:01 '
            'r:aa11bb file:$originalValue size:${big.length} name:mast.jpg')!,
        msgId: 'x');
    await settle(t);
    expect(drawnBytes(t), small.length);
    expect(MediaFetch.instance.originalOf(preview.sha256)?.name, 'mast.jpg');

    // The original lands (any lane: the store says so): it is what is drawn.
    await t.runAsync(() async => archive.putBytes(big, 'jpg', name: 'mast.jpg'));
    await settle(t);
    expect(drawnBytes(t), big.length);
    expect(find.byIcon(Icons.hd_outlined), findsNothing);
    // The ask's own half-hour deadline (MediaFetch.want) is let run out.
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(minutes: 31));
  });

  testWidgets('a bubble built with the original already here draws it at once',
      (t) async {
    final small = jpeg(64, 48, 10);
    final big = jpeg(640, 480, 200);
    late MediaRef preview, original;
    await t.runAsync(() async {
      preview = MediaRef.parse(archive.putBytes(small, 'jpg'))!;
      original = MediaRef.parse(archive.putBytes(big, 'jpg', name: 'mast.jpg'))!;
    });
    MediaRefIndex.instance.note(
        XprsPacket.parse('t:message f:X1WATT d:X1ARKL ts:2026-09-08_10:00:00 '
            'file:${preview.sha256}.jpg size:${small.length} m:x')!,
        msgId: 'cc22dd');
    MediaRefIndex.instance.note(
        XprsPacket.parse('t:file f:X1WATT d:X1ARKL ts:2026-09-08_10:00:01 '
            'r:cc22dd file:${original.sha256}.jpg size:${big.length}')!,
        msgId: 'y');
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MediaThumbnail(ref: preview, wholePicture: true))));
    await settle(t);
    expect(drawnBytes(t), big.length);

    // Tapped: the viewer shows the original too, named as the picture, with
    // Save in its bar.
    await t.tap(find.byType(MediaThumbnail));
    await settle(t);
    expect(find.byType(MediaViewerPage), findsOneWidget);
    expect(find.text('mast.jpg'), findsOneWidget);
    expect(find.byIcon(Icons.download), findsOneWidget);
    final shown = t
        .widgetList<Image>(find.descendant(
            of: find.byType(MediaViewerItem), matching: find.byType(Image)))
        .first
        .image;
    expect(((shown as ResizeImage).imageProvider as MemoryImage).bytes.length,
        big.length);
    // When it was looked at is written two seconds later.
    await t.pump(const Duration(seconds: 3));
  });
}
