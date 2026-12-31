// Settings > Hardware > File sharing, and the request that waits for an answer.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:reticulum/reticulum.dart' show NetKind;
import 'package:xprs/launcher/giving_page.dart';
import 'package:xprs/services/notification_service.dart';
import 'package:xprs/services/preferences_service.dart';
import 'package:xprs_core/src/platform/core_host.dart';
import 'package:xprs_core/src/services/files/capacity_governor.dart';
import 'package:xprs_core/src/services/files/giving.dart';
import 'package:xprs_core/src/services/notifications/notification.dart';

void main() {

  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    return PreferencesService.instance();
  });

  testWidgets('a request is shown, answered on the page and by its notification',
      (tester) async {

    final g = XprsGiving.instance
      ..net = (() => NetKind.cellular)
      ..powered = (() => false)
      ..awake = ((_) {})
      ..about = ((s) => s == 'a' * 64 ? (what: 'X6FILM', name: 'Films', bytes: 5 << 20) : null);
    final raised = <XprsNotification>[];
    CoreHost.notify = (n) {
      raised.add(n);
      return true;
    };
    askTheOwnerToGive();
    await tester.pumpWidget(const MaterialApp(home: GivingPage()));
    expect(find.text('Waiting for your answer'), findsNothing);
    expect(find.text('Ask me'), findsNWidgets(2));
    expect(find.text('Always'), findsNWidgets(2));

    final said = <bool>[];
    expect(g.wants('X3ASKR', 'a' * 64, name: 'a.mp4', bytes: 1, later: said.add), isNull);
    await tester.pump();
    await tester.pump();
    expect(find.text('X3ASKR asks for Films (5.0 MB). This device is on battery and mobile data.'),
        findsOneWidget);
    expect(raised.single.actions.values, ['Allow this download', 'Refuse']);
    await tester.tap(find.text('Allow this download'));
    await tester.pump();
    await tester.pump();
    expect(said, [true]);
    expect(find.text('Waiting for your answer'), findsNothing);

    // Another person: refused from the notification, the page not touched.
    g.wants('X3ELSE', 'a' * 64, name: 'a.mp4', bytes: 1, later: said.add);
    await tester.pump();
    await tester.pump();
    raised.last.onAct!('no');
    await tester.pump();
    expect(said, [true, false]);

    // Never, from the list.
    await tester.tap(find.text('Ask me').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Never').last);
    await tester.pumpAndSettle();
    expect(g.ruleOf(GiveWhen.batteryCellular), GiveRule.never);
    g.debugStop();
    CapacityGovernor.instance.stop();
  });

  test('a pressed button finds the notification it is of', () {
    final heard = <String>[];
    final n = XprsNotification(
        level: NotificationLevel.info, title: 'a', source: GivingPage.target, tag: 'giving:x', onAct: heard.add);
    NotificationService.instance.history.add(n);
    NotificationService.instance.act('giving:x', 'yes');
    NotificationService.instance.act('giving:y', 'yes');
    expect(heard, ['yes']);
  });
}
