/*
 * StationScreen -- what a `$type:"terminal"` field of a wapp shows: the text
 * screen of that wapp played on the main station (the same text a terminal
 * gets there), and where its keys go.
 *
 * The page makes one per field and closes it when it goes. The core does
 * the work (StationTextClient: the visit over Reticulum, the proof of the
 * key, what is typed up and what is written down); this holds the screen
 * model the widget draws and says when it changed.
 *
 * With `"scenes": true` on the field it is a screen with pictures and buttons
 * (StationSceneField): the wapp on the station draws pages, a tap goes up as
 * the line it stands for, and nothing is typed. A station that knows no pages
 * answers with text, and the text is shown.
 *
 * Which station that is, is the choice of the person for this wapp (a field
 * `"$type": "station"`, StationChoiceField); [playOn] moves there at once.
 */
import 'package:flutter/foundation.dart';
import 'package:xprs_core/src/services/terminal/station_text_client.dart';
import 'package:xprs_core/src/services/terminal/term_screen.dart';

class StationScreen extends ChangeNotifier {
  StationScreen(String wappTitle,
      {this.scenes = false, StationTextClient Function(StationScreen)? client})
      : wapp = StationTextClient.folderOf(wappTitle),
        _make = client {
    _client = _new();
  }

  /// The folder of the wapp at a station.
  final String wapp;
  final StationTextClient Function(StationScreen)? _make;
  late StationTextClient _client;

  StationTextClient _new() =>
      _make?.call(this) ??
      StationTextClient(wapp,
          onOut: wrote, onState: stateIs, onSaid: saidTo, onScene: scenes ? sceneIs : null);

  /// The field asks for pages with pictures and buttons.
  final bool scenes;

  /// The page shown now; null before the first one.
  Map<String, dynamic>? scene;

  /// Something was tapped and the next page is not here yet.
  bool waiting = false;

  void sceneIs(Map<String, dynamic> page) {
    if (_gone) return;
    scene = page;
    waiting = false;
    notifyListeners();
  }

  /// A button of the page: what it stands for, as a line. One at a time: a
  /// second tap would be for a page nobody has seen.
  void tap(String line) {
    if (_gone || waiting) return;
    waiting = state == 'open';
    _client.type('$line\r');
    notifyListeners();
  }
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

  /// The station it is played on, to say where the screen is.
  String get station => StationTextClient.stationOf(wapp);

  /// Play on [call] (empty: the main station). What the old station showed is
  /// gone at once, and the new one is asked. False when it is no station.
  bool playOn(String call) {
    final was = station;
    if (_gone || !StationTextClient.choose(wapp, call)) return false;
    if (station != was) _moved();
    notifyListeners();
    return true;
  }

  /// [call] is taken off the list of the person.
  void forget(String call) {
    final was = station;
    StationTextClient.forget(wapp, call);
    if (!_gone && station != was) _moved();
    if (!_gone) notifyListeners();
  }

  void _moved() {
    _client.close();
    scene = null;
    why = '';
    lastSaidTo = '';
    waiting = false;
    state = 'closed';
    screen.clear();
    _client = _new()..open(screen.cols, screen.rows);
  }

  void wrote(String text) {
    if (_gone) return;
    screen.write(text);
    notifyListeners();
  }

  void stateIs(String s, String reason) {
    if (_gone) return;
    state = s;
    why = reason;
    if (s != 'open') waiting = false;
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
