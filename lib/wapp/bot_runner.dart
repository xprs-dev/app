/*
 * BotRunner -- one engine per scripted bot (XPRS.md 3.3, apps/sdk/bot.h).
 *
 * A bot's key and the gate in front of it are the core's (XprsBots). What a
 * bot DOES is either the Bots wapp's command words, or a script its owner
 * wrote: C, compiled on the device by the bundled compiler into a module of
 * its own. This runs those modules:
 *
 *   - each scripted, running bot gets its own headless WappEngine, with its
 *     own data folder (`bots/<CALL>/` under the wapps' data: its key-value
 *     store, its zx database `bot.zx`, its source and its module), and no
 *     permission but `bots.run`: no raw Reticulum, no sockets;
 *   - the core's `xprs.bot` rows reach it through the event broker; bot.h
 *     keeps the ones whose `bot` is its own, after the runner has told it
 *     who it is (`bot.start`);
 *   - its clock is once a minute (bot.h's every_minute), driven here while
 *     the app runs;
 *   - what it costs is counted here, where the script cannot change it:
 *     packets handed to it, answers it said, time spent in it, errors,
 *     starts and builds (`usage.json` beside the script).
 *
 * Layer (docs/architecture.md 3): host. The core does not know scripts
 * exist; the Bots wapp asks for builds and figures through hal_bots /
 * hal_bot_build and is told on `core.bots`.
 */
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:xprs_core/src/services/xprs/xprs_bots.dart';

import '../editor/wapp_compiler_service.dart';
import '../profile/storage_paths.dart';
import '../services/event_bus.dart';
import '../services/log_service.dart';
import '../services/preferences_service.dart';
import 'package:xprs_core/src/profile/profile_storage.dart';
import 'functionality_broker.dart';
import 'hal_permissions.dart';
import 'wapp_engine.dart';
import 'wapp_event_broker.dart';

/// What one bot has cost, counted by the runner.
class BotUsage {
  int packetsIn = 0;
  int answersOut = 0;
  int calls = 0;
  int totalMs = 0;
  int worstMs = 0;
  int errors = 0;
  int starts = 0;
  int builds = 0;
  String lastError = '';
  String lastBuild = '';

  Map<String, dynamic> toJson() => {
        'in': packetsIn,
        'out': answersOut,
        'calls': calls,
        'ms': totalMs,
        'worstMs': worstMs,
        'errors': errors,
        'starts': starts,
        'builds': builds,
        'lastError': lastError,
        'lastBuild': lastBuild,
      };

  static BotUsage fromJson(Map<String, dynamic> j) => BotUsage()
    ..packetsIn = (j['in'] as num?)?.toInt() ?? 0
    ..answersOut = (j['out'] as num?)?.toInt() ?? 0
    ..calls = (j['calls'] as num?)?.toInt() ?? 0
    ..totalMs = (j['ms'] as num?)?.toInt() ?? 0
    ..worstMs = (j['worstMs'] as num?)?.toInt() ?? 0
    ..errors = (j['errors'] as num?)?.toInt() ?? 0
    ..starts = (j['starts'] as num?)?.toInt() ?? 0
    ..builds = (j['builds'] as num?)?.toInt() ?? 0
    ..lastError = (j['lastError'] ?? '').toString()
    ..lastBuild = (j['lastBuild'] ?? '').toString();
}

class _Running {
  _Running(this.call, this.engine, this.storage);
  final String call;
  final WappEngine engine;
  final ProfileStorage storage;
  bool drainScheduled = false;
}

class BotRunner {
  BotRunner._();
  static final BotRunner instance = BotRunner._();

  final Map<String, _Running> _running = {};
  final Map<String, BotUsage> _usage = {};
  final Set<String> _scripted = {};
  final Set<String> _starting = {};
  EventSubscription<WappEventBridgeEvent>? _sub;
  Timer? _minute;
  bool _started = false;

  /// Lines a script logged, newest last, per bot (bounded).
  final Map<String, List<String>> _logs = {};

  /// Compile a source; replaced in tests.
  Future<CompileResult> Function(String source, ProfileStorage dir) compile =
      (source, dir) => WappCompilerService.instance.backend
          .compile(source: source, pkg: dir, workStorage: dir);

  /// A bot's own folder: its key-value store, its database, its source and
  /// its module. Replaced in tests.
  ProfileStorage? Function(String call) dirOf = (call) {
    final prefs = PreferencesService.instanceSync;
    if (prefs == null) return null;
    return wappDataStorageFor(prefs, 'bots/${call.trim().toUpperCase()}');
  };

  ProfileStorage? _dirOf(String call) => dirOf(call);

  /// Start watching: the bot list and the packets. Idempotent.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    _sub = EventBus().on<WappEventBridgeEvent>(_onBridge);
    _minute = Timer.periodic(const Duration(minutes: 1), (_) => _tickAll());
    await sync();
  }

  void _onBridge(WappEventBridgeEvent e) {
    if (e.topic == XprsBots.changedTopic) {
      unawaited(sync());
    } else if (e.topic == XprsBots.topic) {
      try {
        final row = jsonDecode(e.data) as Map<String, dynamic>;
        final call = (row['bot'] ?? '').toString();
        if (_running.containsKey(call)) _use(call).packetsIn++;
      } catch (_) {}
    } else if (e.topic == 'system.error') {
      for (final r in _running.values) {
        if (r.engine.engineId == e.fromEngineId) _fail(r.call, e.data);
      }
    }
  }

  BotUsage _use(String call) => _usage.putIfAbsent(call, () => BotUsage());

  /// Whether [call] has a built script (it is run here, not by the wapp).
  bool hasScript(String call) => _scripted.contains(call.trim().toUpperCase());

  /// The figures for [call], with whether it is running now.
  Map<String, dynamic> usageOf(String call) {
    final c = call.trim().toUpperCase();
    return {
      ..._use(c).toJson(),
      'running': _running.containsKey(c),
      'script': hasScript(c),
      'log': List<String>.of(_logs[c] ?? const []),
    };
  }

  /// A running bot of ours said something (hal_bot_say).
  void noteSaid(String call) {
    final c = call.trim().toUpperCase();
    if (_running.containsKey(c)) _use(c).answersOut++;
  }

  /// Bring the engines in line with the bots: a running bot with a script
  /// has one, anything else has none.
  Future<void> sync() async {
    await XprsBots.instance.ensure();
    final want = <String>{};
    for (final b in XprsBots.instance.all) {
      final dir = _dirOf(b.callsign);
      if (dir == null) continue;
      final has = await dir.exists('script.wasm');
      if (has) {
        _scripted.add(b.callsign);
      } else {
        _scripted.remove(b.callsign);
      }
      if (b.on && has) want.add(b.callsign);
    }
    for (final c in _running.keys.toList()) {
      if (!want.contains(c)) await _stop(c);
    }
    for (final c in want) {
      if (!_running.containsKey(c)) await _start(c);
    }
  }

  Future<void> _start(String call) async {
    if (!_starting.add(call)) return;
    try {
      final dir = _dirOf(call);
      if (dir == null) return;
      await _loadUsage(call, dir);
      final wasm = await dir.readBytes('script.wasm');
      if (wasm == null) return;
      final engine = WappEngine(headless: true)
        ..setStorage(dir)
        ..setAppId('bots')
        ..grantedPermissions = const {HalPermission.bots};
      await engine.load(Uint8List.fromList(wasm));
      final r = _running[call] = _Running(call, engine, dir);
      engine.onOutbox = () {
        if (r.drainScheduled) return;
        r.drainScheduled = true;
        scheduleMicrotask(() {
          r.drainScheduled = false;
          _drain(r);
        });
      };
      _timed(r, engine.init);
      engine.sendMessage(jsonEncode({'type': 'bot.start', 'call': call}));
      _timed(r, engine.handleEvent);
      _use(call).starts++;
      _note(call, 'started');
      unawaited(_saveUsage(call));
    } catch (e) {
      _fail(call, 'could not start: $e');
      _running.remove(call);
    } finally {
      _starting.remove(call);
    }
  }

  Future<void> _stop(String call) async {
    final r = _running.remove(call);
    if (r == null) return;
    try {
      r.engine.sendMessage(jsonEncode({'type': 'bot.stop'}));
      _timed(r, r.engine.handleEvent);
      _drain(r);
      r.engine.dispose();
    } catch (_) {}
    _note(call, 'stopped');
    await _saveUsage(call);
  }

  void _tickAll() {
    for (final r in _running.values.toList()) {
      _timed(r, r.engine.tick);
      _drain(r);
    }
    for (final c in _running.keys) {
      unawaited(_saveUsage(c));
    }
  }

  /// Run one call into a script, timed and caught. A script that throws is
  /// counted and logged; one that fails three times in a row is stopped.
  void _timed(_Running r, void Function() f) {
    final sw = Stopwatch()..start();
    try {
      f();
    } catch (e) {
      _fail(r.call, '$e');
    }
    final ms = sw.elapsedMilliseconds;
    final u = _use(r.call);
    u.calls++;
    u.totalMs += ms;
    if (ms > u.worstMs) u.worstMs = ms;
  }

  void _fail(String call, String why) {
    final u = _use(call);
    u.errors++;
    u.lastError = why.length > 300 ? why.substring(0, 300) : why;
    _note(call, 'error: ${u.lastError}');
    LogService.instance.add('bot $call: ${u.lastError}');
  }

  void _note(String call, String line) {
    final l = _logs.putIfAbsent(call, () => []);
    final t = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    l.add('${two(t.hour)}:${two(t.minute)} $line');
    if (l.length > 50) l.removeAt(0);
  }

  void _drain(_Running r) {
    final e = r.engine;
    if (e.logs.isNotEmpty) {
      for (final l in e.logs) {
        _note(r.call, l.message);
        LogService.instance.add('[bot ${r.call}] ${l.message}');
      }
      e.logs.clear();
    }
    for (final raw in e.drainOutbox()) {
      Map<String, dynamic> data;
      try {
        data = jsonDecode(raw) as Map<String, dynamic>;
      } catch (_) {
        continue;
      }
      // A script asks the AI (bot.h ask_ai) as any wapp asks another.
      if (data['type'] == 'widget.request') {
        unawaited(FunctionalityBroker.instance.handleRequest(
          callerEngineId: e.engineId,
          callerWapp: 'bots',
          functionalityId: data['widget'] as String? ?? '',
          reqId: data['req_id'] as String? ?? '',
          args: (data['args'] as Map<String, dynamic>?) ?? const {},
        ));
      }
    }
  }

  /// Compile [source] for [call] and, when it builds, keep it and (re)start
  /// the bot if it is running. The answer goes out on `core.bots`:
  /// {"build":call,"ok":bool,"ms":n,"log":compiler messages}.
  Future<void> build(String call, String source) async {
    final c = call.trim().toUpperCase();
    final dir = _dirOf(c);
    if (dir == null) return;
    await dir.writeString('script.c', source);
    final sw = Stopwatch()..start();
    CompileResult res;
    try {
      res = await compile(source, dir);
    } catch (e) {
      res = CompileResult.failure('$e');
    }
    final ok = res.ok && res.wasmBytes != null;
    final log = [res.error ?? '', res.stderr, res.stdout]
        .where((s) => s.trim().isNotEmpty)
        .join('\n');
    final u = _use(c);
    u.builds++;
    u.lastBuild = ok ? 'built in ${sw.elapsedMilliseconds} ms' : 'failed';
    if (ok) {
      await dir.writeBytes('script.wasm', res.wasmBytes!);
      _scripted.add(c);
      _note(c, 'built (${res.wasmBytes!.length} bytes)');
      if (_running.containsKey(c)) await _stop(c);
    } else {
      _note(c, 'build failed');
    }
    await _saveUsage(c);
    WappEventBroker.instance.publish(
        'core',
        XprsBots.changedTopic,
        jsonEncode({
          'build': c,
          'ok': ok,
          'ms': sw.elapsedMilliseconds,
          'log': log.length > 4000 ? log.substring(0, 4000) : log,
        }));
    await sync();
  }

  /// The source last built for [call], or null.
  Future<String?> sourceOf(String call) async {
    final dir = _dirOf(call);
    if (dir == null || !await dir.exists('script.c')) return null;
    return dir.readString('script.c');
  }

  /// Drop the script: the bot goes back to the Bots wapp's command words.
  Future<void> dropScript(String call) async {
    final c = call.trim().toUpperCase();
    await _stop(c);
    final dir = _dirOf(c);
    if (dir != null && await dir.exists('script.wasm')) {
      await dir.delete('script.wasm');
    }
    _scripted.remove(c);
    _note(c, 'script removed');
    WappEventBroker.instance
        .publish('core', XprsBots.changedTopic, jsonEncode({'script': c}));
  }

  Future<void> _loadUsage(String call, ProfileStorage dir) async {
    if (_usage.containsKey(call)) return;
    try {
      final j = await dir.readJson('usage.json');
      if (j != null) _usage[call] = BotUsage.fromJson(j);
    } catch (_) {}
  }

  Future<void> _saveUsage(String call) async {
    final dir = _dirOf(call);
    final u = _usage[call];
    if (dir == null || u == null) return;
    try {
      await dir.writeJson('usage.json', u.toJson());
    } catch (_) {}
  }

  /// Tests only.
  Future<void> stopAll() async {
    for (final c in _running.keys.toList()) {
      await _stop(c);
    }
    _sub?.cancel();
    _sub = null;
    _minute?.cancel();
    _minute = null;
    _started = false;
    _usage.clear();
    _scripted.clear();
    _logs.clear();
  }
}
