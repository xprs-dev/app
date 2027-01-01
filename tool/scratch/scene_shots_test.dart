// Draws pages kept by the games' UI test (apps/games/tests/native/test_ui.c)
// with the real widget, for a look at them:
//   PAGES=<folder> WAPP=<games folder> flutter test --update-goldens tool/scratch/scene_shots_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/geoui_renderer.dart' show geoUiResolveIcon;
import 'package:xprs/wapp/geoui/widgets/scene_field.dart';

void main() {
  final dir = Directory(Platform.environment['PAGES']!);
  final media = Platform.environment['WAPP']!;
  setUpAll(() async {
    Future<void> font(String family, String path) async {
      final l = FontLoader(family)
        ..addFont(Future.value(
            ByteData.sublistView(File(path).readAsBytesSync())));
      await l.load();
    }
    await font('Roboto', '/usr/share/fonts/truetype/ubuntu/Ubuntu[wdth,wght].ttf');
    await font('monospace', '/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf');
    final root = Platform.environment['FLUTTER_ROOT'] ?? '';
    final icons = File('$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
    if (icons.existsSync()) await font('MaterialIcons', icons.path);
  });
  final files = dir.listSync().whereType<File>().where((f) => f.path.endsWith('.json')).toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final (f, wide) in [for (final f in files) for (final w in [false, true]) (f, w)]) {
    final name = '${f.uri.pathSegments.last.replaceAll('.json', '')}${wide ? '-wide' : ''}';
    testWidgets(name, (tester) async {
      tester.view.physicalSize = wide ? const Size(1280, 800) : const Size(412 * 2, 870 * 2);
      tester.view.devicePixelRatio = wide ? 1 : 2;
      final v = (jsonDecode(f.readAsStringSync()) as Map).cast<String, dynamic>();
      final home = name.contains('home');
      await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
            useMaterial3: true,
            fontFamily: 'Roboto',
            colorScheme: const ColorScheme.dark(
                primary: Colors.white,
                onPrimary: Colors.black,
                surface: Colors.black,
                surfaceContainerLow: Color(0xFF0E0F12),
                surfaceContainer: Color(0xFF17181C),
                surfaceContainerHigh: Color(0xFF212328),
                surfaceContainerHighest: Color(0xFF2C2F36))),
        home: Scaffold(
          appBar: AppBar(title: Text(home ? 'Games' : 'Game')),
          body: SceneField(
            value: v,
            iconFor: geoUiResolveIcon,
            loadAsset: (p) => Future.value(File('$media/$p').readAsStringSync()),
            onTap: (_, _) {},
          ),
        ),
      ));
      await tester.pump();
      for (var i = 0; i < 12; i++) {
        await tester.pump(Duration(milliseconds: name.contains('race') ? 250 : 800));
      }
      expect(tester.takeException(), isNull);
      // A photograph inside an SVG is decoded in real time, not in the time of the test.
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('${dir.path}/$name.png'));
      await tester.pump(const Duration(seconds: 10));
    });
  }
}
