// The widget that draws formatted text (lib/wapp/geoui/widgets/xprs_md_text.dart)
// with tappable links. The reading itself is core's xprs_md.dart, tested there
// against the vectors the web chat shares.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/widgets/xprs_md_text.dart';

void main() {
  testWidgets('tapping a link in the text opens it', (tester) async {
    String? opened;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: XprsMdText('**go** to https://xprs.dev now, @X1QZ3N',
            style: const TextStyle(fontSize: 14, color: Colors.white),
            linkColor: Colors.blue,
            mutedColor: Colors.grey,
            onLink: (u) => opened = u),
      ),
    ));
    final rich = tester.widget<RichText>(find.byType(RichText).first);
    expect(rich.text.toPlainText(), 'go to https://xprs.dev now, @X1QZ3N');
    TextSpan? link;
    rich.text.visitChildren((s) {
      if (s is TextSpan && s.recognizer != null) link = s;
      return true;
    });
    expect(link?.text, 'https://xprs.dev');
    (link!.recognizer! as TapGestureRecognizer).onTap!();
    expect(opened, 'https://xprs.dev');
  });

  testWidgets('a Meshtastic mention shows the name the room knows',
      (tester) async {
    String? opened;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: XprsMdText('@!92550b8c schon, @7811 auch, @0b8c nicht',
            style: const TextStyle(fontSize: 14, color: Colors.white),
            linkColor: Colors.blue,
            mutedColor: Colors.grey,
            onMention: (c) => opened = c,
            mentionWho: (t) => switch (t) {
                  'MT92550B8C' => (call: t, name: 'Otto'),
                  '7811' => (call: 'MTB5747811', name: null),
                  _ => null,
                }),
      ),
    ));
    final rich = tester.widget<RichText>(find.byType(RichText).first);
    expect(rich.text.toPlainText(), '@Otto schon, @7811 auch, @0b8c nicht');
    final taps = <String, TapGestureRecognizer>{};
    rich.text.visitChildren((s) {
      if (s is TextSpan && s.recognizer != null) {
        taps[s.text!] = s.recognizer! as TapGestureRecognizer;
      }
      return true;
    });
    expect(taps.keys, ['@Otto', '@7811'],
        reason: 'a short name nobody here has is words');
    taps['@Otto']!.onTap!();
    expect(opened, 'MT92550B8C');
    taps['@7811']!.onTap!();
    expect(opened, 'MTB5747811');
  });
}
