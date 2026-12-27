// Whether somebody looks at the app is asked by the core for its paces: true on
// every page of the app, false out of sight and after a start with no screen.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/boot/power_app.dart';
import 'package:xprs/services/hero/launcher_visibility.dart';

void main() {
  // First in the file: no word of the lifecycle has come yet, as at boot.
  testWidgets('a start with no screen is nobody looking', (t) async {
    expect(t.binding.lifecycleState, isNull);
    observeLifecycleForPower();
    expect(appInFront(), isFalse);
  });

  testWidgets('reading in a wapp is looking; a dark screen is not', (t) async {
    observeLifecycleForPower();
    void go(List<AppLifecycleState> l) => l.forEach(t.binding.handleAppLifecycleStateChanged);
    go([AppLifecycleState.resumed]);
    // A wapp page lies over the start screen.
    LauncherVisibility.instance.setRouteOnTop(false);
    expect(LauncherVisibility.instance.visible.value, isFalse);
    expect(appInFront(), isTrue);
    go([AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
    expect(appInFront(), isFalse);
    go([AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
    expect(appInFront(), isTrue);
  });
}
