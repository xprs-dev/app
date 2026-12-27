/*
 * StationScreen -- what a `$type:"terminal"` field of a wapp shows: the text
 * screen of that wapp played on the main station (the same text a terminal
 * gets there), and where its keys go.
 *
 * The page makes one per field and closes it when it goes. The core does
 * the work (StationTextClient: the visit over Reticulum, the proof of the
 * key, what is typed up and what is written down); this holds the screen
 * model the widget draws and says when it changed.
 */
import 'package:flutter/foundation.dart';
import 'package:xprs_core/src/services/terminal/station_text_client.dart';
import 'package:xprs_core/src/services/terminal/term_screen.dart';

class StationScreen extends ChangeNotifier {
  StationScreen(String wappTitle, {StationTextClient Function(StationScreen)? client}) {
    _client = client?.call(this) ??
        StationTextClient(StationTextClient.folderOf(wappTitle),
            onOut: wrote, onState: stateIs, onSaid: saidTo);
  }

  late final StationTextClient _client;
  final TermScreen screen = TermScreen(cols: 80, rows: 24);

  /// `closed`, `connecting`, `open`, `offline`, `refused` or `ended`.
  String state = 'closed';
  String why = '';
  bool _gone = false;

  /// Who the last message sent in the name of the person went to (a letter
  /// of a game: the device signs and sends it); empty when none was.
  String lastSaidTo = '';

  /// It is not out yet: it waits on this device for the key of that person.
  bool lastSaidWaits = false;

  void saidTo(String to, String how) {
    if (_gone || how.isEmpty) return;
    lastSaidTo = to;
    lastSaidWaits = how == 'h';
    notifyListeners();
  }

  /// The station everybody plays on, to say where the screen is.
  String get station => StationTextClient.mainStation();

  void wrote(String text) {
    if (_gone) return;
    screen.write(text);
    notifyListeners();
  }

  void stateIs(String s, String reason) {
    if (_gone) return;
    state = s;
    why = reason;
    notifyListeners();
  }

  /// The widget knows how many characters fit.
  void fit(int cols, int rows) {
    if (_gone) return;
    final first = state == 'closed';
    if (cols == screen.cols && rows == screen.rows && !first) return;
    screen.resize(cols, rows);
    if (first) {
      _client.open(cols, rows);
    } else {
      _client.size(cols, rows);
    }
  }

  void type(String keys) {
    if (!_gone) _client.type(keys);
  }

  @override
  void dispose() {
    _gone = true;
    _client.close();
    super.dispose();
  }
}
