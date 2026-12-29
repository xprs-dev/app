/*
 * WappPackage -- a `.wapp` file (a zip: apps/wapps.md 2) as a host without a
 * window needs it: the module, the screens and commands it declares, its words.
 */
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xprs_core/src/services/i18n/i18n_context.dart';
import 'package:xprs_core/src/services/wapps/geoui/geoui_ast.dart';
import 'package:xprs_core/src/services/wapps/geoui/geoui_parser.dart';

/// A packaged wapp, unpacked once for everybody who uses it.
class WappPackage {
  WappPackage(this.wasm, this.screens, this.commands, this.words, this.title, this.email);

  /// It asks for the person's e-mail (`email.read`), and gets it only then.
  final bool email;
  final Uint8List wasm;
  final List<GeoUiBlock> screens, commands;
  final I18nContext words;
  final String title;

  static WappPackage read(Archive zip) {
    final screens = <GeoUiBlock>[], commands = <GeoUiBlock>[];
    void collect(GeoUiBlock b) {
      if (b.keyword == 'screen') screens.add(b);
      if (b.keyword == 'command') commands.add(b);
      if (b.keyword == 'app') b.children.forEach(collect);
    }

    for (final f in zip.files) {
      if (f.name.startsWith('screens/') && f.name.endsWith('.json')) {
        GeoUiParser(utf8.decode(fileIn(zip, f.name)!)).parse().blocks.forEach(collect);
      }
    }
    return WappPackage(
        fileIn(zip, 'app.wasm')!,
        screens,
        commands,
        I18nContext(locale: 'en', primary: const {}, fallback: {
          for (final e in (jsonIn(zip, 'lang/en.json') ?? const {}).entries)
            if (e.value is String) e.key: e.value as String
        }),
        '${jsonIn(zip, 'manifest.json')?['title'] ?? ''}',
        (jsonIn(zip, 'manifest.json')?['permissions'] as List? ?? const []).contains('email.read'));
  }

  static Uint8List? fileIn(Archive zip, String n) {
    final f = zip.findFile(n);
    return f == null ? null : Uint8List.fromList(f.content as List<int>);
  }

  static Map<String, dynamic>? jsonIn(Archive zip, String n) {
    final b = fileIn(zip, n);
    return b == null ? null : jsonDecode(utf8.decode(b)) as Map<String, dynamic>;
  }

  /// What `version` says in the manifest of the package [bytes]; '' when that is
  /// none.
  static String versionOf(List<int> bytes) {
    try {
      return '${jsonIn(ZipDecoder().decodeBytes(bytes), 'manifest.json')?['version'] ?? ''}';
    } catch (_) {
      return '';
    }
  }

  static bool newer(String a, String b) {
    List<int> n(String s) => [for (final p in s.split('.')) int.tryParse(p) ?? 0];
    final x = n(a), y = n(b);
    for (var i = 0; i < x.length || i < y.length; i++) {
      final p = i < x.length ? x[i] : 0, q = i < y.length ? y[i] : 0;
      if (p != q) return p > q;
    }
    return false;
  }
}
