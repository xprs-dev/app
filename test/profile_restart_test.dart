// Every flow that can change the profile ends in a restart
// (lib/profile/profile_restart.dart): a flow that forgets it leaves the
// person on the old profile until the next start, with nothing said.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/profile/profile_restart.dart';

void main() {
  test('whoever changes the profile calls the restart', () {
    final changes = RegExp(r'\.(switchTo|saveAndActivate|deleteForever)\(');
    final opens = RegExp(r'\bWelcomePage\(');
    for (final f in Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))) {
      // The welcome page asks more after making a profile, so whoever opened
      // it restarts. On the first start there is nothing to restart for.
      if (f.path.endsWith('/welcome_page.dart') ||
          f.path.endsWith('/launcher_app.dart')) {
        continue;
      }
      final code = f
          .readAsLinesSync()
          .where((l) => !l.trimLeft().startsWith('//'))
          .join('\n');
      final n = changes.allMatches(code).length;
      if (n == 0 && !opens.hasMatch(code)) continue;
      expect('restartIntoNextProfile('.allMatches(code).length,
          greaterThanOrEqualTo(n == 0 ? 1 : n),
          reason: f.path);
    }
  });

  testWidgets('nothing was chosen: no restart', (tester) async {
    var restarts = 0;
    restartForProfile = () async => restarts++;
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
        MaterialApp(navigatorKey: key, home: const SizedBox.shrink()));
    expect(await restartIntoNextProfile(key.currentState!), isFalse);
    expect(restarts, 0);
  });
}
