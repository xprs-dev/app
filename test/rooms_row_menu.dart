// Opens a chat row's menu the one way a phone has: its three dots. A long
// press on the row opens nothing (it came up by accident on a press held a
// little long).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The three dots on the row named [name].
Finder rowMenuButton(String name) => find.descendant(
      of: find
          .ancestor(of: find.text(name).first, matching: find.byType(InkWell))
          .first,
      matching: find.byTooltip('More'),
    );

Future<void> openRowMenu(WidgetTester tester, String name) async {
  await tester.tap(rowMenuButton(name));
}
