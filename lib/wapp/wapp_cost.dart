import 'package:xprs_core/src/platform/core_host.dart';

/// What each wapp costs the isolate that draws, said once a minute as
/// `perf: wapps <wapp>.<what>Ms=… <wapp>.<what>N=… <wapp>.<what>Max=…`.
///
/// `event` is a wake by the broker (`module_handle_event`), `tick` its
/// clock, `db` its own store (`hal_db_*`), `history` the archive
/// (`hal_xprs_history`); `db` and `history` run inside `event` or `tick`.
/// The receive door's `wapps` stage (`perf: rx`) said a LAN packet's
/// delivery cost a Hotwav tens of milliseconds, and nothing could say
/// which wapp (2026-12-09). Only what took a total of [minMs] or more in
/// the minute is said.
class WappCost {
  WappCost._();

  static const int minMs = 20;

  static final Map<String, int> _us = {};
  static final Map<String, int> _n = {};
  static final Map<String, int> _max = {};
  static bool _wired = false;

  /// Calls and microseconds since the start, never reset: what one act cost
  /// is the difference between two reads ([since]).
  static final Map<String, (int, int)> _all = {};

  /// [appId]'s [what] so far, as (calls, microseconds).
  static (int, int) total(String appId, String what) =>
      _all['${appId.split('.').last}.$what'] ?? (0, 0);

  /// [appId]'s [what] took [micros].
  static void add(String appId, String what, int micros) {
    if (!_wired) {
      _wired = true;
      CoreHost.perfSources['wapps'] = drain;
    }
    final k = '${appId.split('.').last}.$what';
    _us[k] = (_us[k] ?? 0) + micros;
    _n[k] = (_n[k] ?? 0) + 1;
    if (micros > (_max[k] ?? 0)) _max[k] = micros;
    final (n, us) = _all[k] ?? (0, 0);
    _all[k] = (n + 1, us + micros);
  }

  static Map<String, int> drain() {
    final out = <String, int>{};
    final keys = _us.keys.toList()
      ..sort((a, b) => _us[b]!.compareTo(_us[a]!));
    for (final k in keys) {
      final ms = _us[k]! ~/ 1000;
      if (ms < minMs) continue;
      out['${k}Ms'] = ms;
      out['${k}N'] = _n[k] ?? 0;
      out['${k}Max'] = (_max[k] ?? 0) ~/ 1000;
    }
    _us.clear();
    _n.clear();
    _max.clear();
    return out;
  }
}
