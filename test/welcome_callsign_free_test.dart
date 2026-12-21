// The welcome page asks hub1 whether a random callsign is taken (XPRS.md
// 6.4.2, XprsCallsignFree) and draws another if it is. The preview is on
// screen before any answer: the network only adds to it.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/profile/welcome_page.dart';
import 'package:xprs_core/src/services/xprs/xprs_callsign_free.dart';

const _other =
    'npub1watt585dqju7agda06973etnhyad6n9l6wy2heamr0mxw0nmgl5sdrsnac';

String _takenBy(String call) => jsonEncode({
      'ok': true,
      'rows': [
        {
          'type': 'identity',
          'sig': 'verified',
          'wire': 't:identity f:$call ts:2026-12-21_01:00:00 k:$_other sig:x',
        }
      ],
    });

const _nobody = '{"ok":true,"rows":[]}';

/// The X1 callsigns on screen.
Set<String> _shown(WidgetTester tester) => {
      for (final t in tester.widgetList<Text>(find.byType(Text)))
        if (RegExp(r'^X1[0-9A-Z]{4}$').hasMatch(t.data ?? '')) t.data!,
    };

void main() {
  tearDown(XprsCallsignFree.debugReset);

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(home: WelcomePage(onComplete: () {})));
    await tester.pump();
  }

  testWidgets('a taken random callsign is drawn again until a free one',
      (tester) async {
    final asked = <String>[];
    final answers = Completer<void>();
    XprsCallsignFree.fetch = (u) async {
      final call = u.queryParameters['call']!;
      asked.add(call);
      if (asked.length >= 3 && !answers.isCompleted) answers.complete();
      return asked.length < 3 ? _takenBy(call) : _nobody;
    };
    await open(tester);
    for (var i = 0; i < 10 && asked.length < 3; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    // The preview's switch animation has the old callsign fading out.
    await tester.pump(const Duration(seconds: 2));
    expect(asked, hasLength(3), reason: 'two taken, the third free');
    expect(asked.toSet(), hasLength(3), reason: 'a new key each time');
    expect(_shown(tester), contains(asked.last),
        reason: 'the free one is the preview');
    expect(_shown(tester), isNot(contains(asked.first)));
  });

  testWidgets('offline the preview stays, and nothing is said', (tester) async {
    final asked = <String>[];
    XprsCallsignFree.fetch = (u) async {
      asked.add(u.queryParameters['call']!);
      return null;
    };
    await open(tester);
    final first = _shown(tester);
    await tester.pump(const Duration(milliseconds: 50));
    expect(asked, hasLength(1));
    expect(_shown(tester), first);
    expect(find.textContaining('already held'), findsNothing);
  });

  testWidgets('always taken: after a few draws it says so instead of looping',
      (tester) async {
    final asked = <String>[];
    XprsCallsignFree.fetch = (u) async {
      final call = u.queryParameters['call']!;
      asked.add(call);
      return _takenBy(call);
    };
    await open(tester);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(asked, hasLength(6), reason: 'the first and five more');
    expect(_shown(tester), contains(asked.last));
    // The message, translated or (with no strings loaded) its key.
    expect(
        find.byWidgetPredicate((w) =>
            w is Text &&
            ((w.data ?? '').contains('already held') ||
                (w.data ?? '').contains('onboarding.welcome.taken'))),
        findsOneWidget);
  });
}
