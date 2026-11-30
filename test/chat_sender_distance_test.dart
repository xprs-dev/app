// A bubble says how far its sender is beside the name (ChatViewField
// .distanceOf, set by the host from the core's XprsDistance): any room, any
// sender that said where it is, ours or a Meshtastic node through a gateway;
// nothing for one that did not.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/wapp/geoui/widgets/chat_view_field.dart';

import 'i18n_english.dart';

void main() {
  installEnglishForTest();

  testWidgets('the distance heads a sender\'s run, and only when known',
      (t) async {
    ChatViewField.distanceOf = (c) => switch (c) {
          'X1FARR' => '1,240 km',
          'MTA1B2C3D4' => '~9.0 km',
          _ => null,
        };
    addTearDown(() => ChatViewField.distanceOf = null);
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ChatViewField(
          fieldName: 'chat',
          label: 'Global chat',
          fill: true,
          messages: [
            {'dir': 'in', 'from': 'X1FARR', 'text': 'hello from Berlin', 'time': '21:01'},
            {'dir': 'in', 'from': 'X1FARR', 'text': 'still me', 'time': '21:01'},
            {'dir': 'in', 'from': 'MTA1B2C3D4', 'text': 'hi', 'time': '21:02', 'net': 'meshtastic'},
            {'dir': 'in', 'from': 'X1NOPOS', 'text': 'where am I', 'time': '21:03'},
            {'dir': 'out', 'from': 'X1SELF', 'text': 'mine', 'time': '21:04'},
          ],
          onSend: (_, __) {},
        ),
      ),
    ));
    await t.pumpAndSettle();
    // Once per run of one sender, not on every bubble.
    expect(find.text('1,240 km'), findsOneWidget);
    expect(find.text('~9.0 km'), findsOneWidget);
    expect(find.textContaining(' km'), findsNWidgets(2));
  });
}
