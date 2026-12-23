/// The web build: a browser tab is closed by the browser, and the menu does
/// not offer Exit there (app_drawer.dart). Nothing to stop.
Future<void> exitApp() async {}

/// Whether [restartApp] works here. A tab changes profile in place.
bool get canRestartApp => false;

Future<void> restartApp() async {}
