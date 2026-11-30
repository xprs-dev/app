import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/people/people_book.dart';
import 'package:xprs/people/people_page.dart';
import 'package:xprs/people/person_page.dart';
import 'package:xprs_core/src/services/xprs/xprs_distance.dart';
import 'package:xprs_core/src/services/xprs/xprs_monitor.dart';
import 'package:xprs_core/src/services/xprs/xprs_packet.dart';

void main() {
  late Directory dir;
  late PeopleBook book;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('person_page_');
    var n = 0;
    book = PeopleBook(
      pathOf: () => '${dir.path}/people_book.zx',
      makeKey: () {
        n += 1;
        return (npub: 'npub$n', nsec: 'nsec$n', callsign: 'X1P00$n');
      },
    );
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> openFor(WidgetTester t, String id) async {
    await t.pumpWidget(MaterialApp(
      home: Builder(
        builder: (c) => TextButton(
          onPressed: () => Navigator.of(c).push(MaterialPageRoute<void>(
            builder: (_) => PersonPage(anyId: id, book: book),
          )),
          child: const Text('open'),
        ),
      ),
    ));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
  }

  testWidgets('a nickname and a tag typed for a Meshtastic sender are kept '
      'when the page closes', (t) async {
    await openFor(t, 'MT1A2B3C4D');
    expect(find.text('MT1A2B3C4D'), findsWidgets);
    expect(book.of('MT1A2B3C4D'), isNull, reason: 'looking makes no record');

    await t.enterText(find.byType(TextField).at(0), 'Rui - Porto');
    await t.enterText(find.byType(TextField).at(2), 'repeater');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    expect(find.widgetWithText(InputChip, 'repeater'), findsOneWidget);

    await t.pageBack();
    await t.pumpAndSettle();
    final p = book.of('MT1A2B3C4D')!;
    expect(p.nick, 'Rui - Porto');
    expect(p.tags, ['repeater']);
    expect(p.id, 'X1P001');
  });

  testWidgets('what a Meshtastic node said of itself shows on its page, '
      'with how far it is', (t) async {
    // A gateway's translation of the node's Position and DeviceMetrics
    // (XPRS.md 9.11.5): Sintra, two decimals, as its sender kept it.
    XprsMonitor.instance.clear();
    XprsMonitor.instance.offer(
      XprsPacket.parse('t:observation f:MT1A2B3C4D ts:2026-11-30_20:00:00 '
          'scope:regional pos:38.80,-9.38 acc:1100m batt:87% volt:4.1V '
          'busy:12% uptime:3day zmid:1a2b3c4d5e01f2aa via:X3DCK0')!,
      bearer: 'lan',
      selfCallsign: 'X1SELF',
    );
    XprsDistance.here = () => (lat: 38.7100, lon: -9.1400);
    addTearDown(() => XprsMonitor.instance.clear());
    await openFor(t, 'MT1A2B3C4D');
    expect(find.text('23 km'), findsOneWidget);
    expect(find.text('87%'), findsOneWidget);
    expect(find.text('4.1V'), findsOneWidget);
    expect(find.text('12%'), findsOneWidget);
    expect(find.text('3day'), findsOneWidget);
    expect(find.textContaining('38.80,-9.38'), findsOneWidget);
  });

  testWidgets('somebody only looked at leaves nothing behind', (t) async {
    await openFor(t, 'X1LOOK');
    await t.pageBack();
    await t.pumpAndSettle();
    expect(book.people(), isEmpty);
  });

  testWidgets('the People list filters by tag', (t) async {
    final a = book.create(knownAs: 'MT00000001')!..nick = 'Ana';
    a.tags.add('family');
    book.save(a);
    final c = book.create(knownAs: 'MT00000002')!..nick = 'Carlos';
    c.tags.add('club');
    book.save(c);
    await t.pumpWidget(MaterialApp(home: PeoplePage(book: book)));
    await t.pumpAndSettle();
    expect(find.text('Ana'), findsOneWidget);
    expect(find.text('Carlos'), findsOneWidget);
    await t.tap(find.widgetWithText(FilterChip, 'club'));
    await t.pumpAndSettle();
    expect(find.text('Ana'), findsNothing);
    expect(find.text('Carlos'), findsOneWidget);
    // Opened by the ID they were met under, not the X1 the book made.
    await t.tap(find.text('Carlos'));
    await t.pumpAndSettle();
    expect(find.text('MT00000002'), findsWidgets);
    expect(find.text(c.id), findsNothing);
  });
}
