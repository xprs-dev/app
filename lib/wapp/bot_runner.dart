/*
 * BotRunner -- one engine per scripted bot (XPRS.md 3.3, apps/sdk/bot.h).
 *
 * A bot's key and the gate in front of it are the core's (XprsBots). What a
 * bot DOES is either the Bots wapp's command words, or a script its owner
 * wrote: C, compiled on the device by the bundled compiler into a module of
 * its own. This runs those modules:
 *
 *   - a bot is one archive, `bots/bot_<CALL>.zx` (XprsBotArchive, core):
 *     its key and gate, its source and module, what its owner approved,
 *     its figures and log, its files and its tables, so the file is the
 *     bot, to keep, synchronise or share;
 *   - each scripted, running bot gets its own headless WappEngine living in
 *     that archive (WappEngine.ownStore, its files in it), and no
 *     permission but `bots.run`: no raw Reticulum, no sockets;
 *   - the core's `xprs.bot` rows reach it through the event broker; bot.h
 *     keeps the ones whose `bot` is its own, after the runner has told it
 *     who it is (`bot.start`);
 *   - its clock is once a minute (bot.h's every_minute), driven here while
 *     the app runs;
 *   - what it costs is counted here, where the script cannot change it:
 *     packets handed to it, answers it said, time spent in it, errors,
 *     starts and builds (`usage` in its archive, out of the script's reach).
 *
 * Layer (docs/architecture.md 3): host. The core does not know scripts
 * exist; the Bots wapp asks for builds and figures through hal_bots /
 * hal_bot_build and is told on `core.bots`.
 */
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:xprs_core/src/services/xprs/xprs_bot_archive.dart';
import 'package:xprs_core/src/services/xprs/xprs_bots.dart';

import '../editor/wapp_compiler_service.dart';
import '../profile/storage_paths.dart';
import '../services/event_bus.dart';
import '../services/log_service.dart';
import '../services/preferences_service.dart';
import 'package:xprs_core/src/profile/profile_storage.dart';
import 'android_foreground_service.dart';
import 'functionality_broker.dart';
import '../services/background_service.dart';
import 'hal_permissions.dart';
import 'wapp_engine.dart';
import 'wapp_event_broker.dart';

/// What one bot heard, said and cost, counted by the runner: it sees every
/// packet for a scripted bot whether the Bots wapp is open or not, and a
/// script cannot alter it. Each figure on the bot's page opens a panel of
/// its own (apps/bots), drawn from what is kept here.
class BotUsage {
  int packetsIn = 0;
  int answersOut = 0;

  /// Today (UTC day): packets in, answers out, who wrote, errors.
  int inToday = 0;
  int outToday = 0;
  List<String> peopleToday = [];
  int errorsToday = 0;
  int day = 0;

  /// Packets in, and answers out, on each of the seven days before today,
  /// oldest first.
  List<int> week = List<int>.filled(7, 0);
  List<int> weekOut = List<int>.filled(7, 0);

  /// Everybody who ever wrote (callsigns), for "all time".
  Set<String> people = {};

  /// Each writer: [messages, first seen, last seen] (epoch s), the most
  /// recent [whoMax] kept. Writers from before this was kept are [0, 0, 0]
  /// (they wrote, nobody knows how often or when).
  Map<String, List<int>> who = {};
  static const whoMax = 1000;

  /// The last messages, newest first: {ts (epoch s), from, text}.
  List<Map<String, dynamic>> recent = [];
  static const recentMax = 30;

  /// The last answers, newest first: {ts, to, text}.
  List<Map<String, dynamic>> answers = [];

  /// The last errors, newest first: {ts, text}.
  List<Map<String, dynamic>> errorLog = [];
  static const errorLogMax = 20;

  /// How long runs took: under 10 ms, 50, 200, 1000, and longer.
  List<int> runs = List<int>.filled(5, 0);
  static const runLimits = [10, 50, 200, 1000];

  static int _now() => DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;

  static String _cut(String s) => s.length > 140 ? '${s.substring(0, 140)}...' : s;

  /// A new UTC day moves today's counts into the week.
  void _roll() {
    final d = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 86400000;
    if (d == day) return;
    final gap = day == 0 ? 7 : d - day;
    for (var i = 0; i < gap && i < 7; i++) {
      week = [...week.skip(1), i == 0 ? inToday : 0];
      weekOut = [...weekOut.skip(1), i == 0 ? outToday : 0];
    }
    day = d;
    inToday = 0;
    outToday = 0;
    errorsToday = 0;
    peopleToday = [];
  }

  void heard(String from, String text) {
    _roll();
    final now = _now();
    packetsIn++;
    inToday++;
    // Somebody counted before writers were kept has no first day (0).
    final known = people.contains(from);
    if (from.isNotEmpty && !peopleToday.contains(from)) peopleToday.add(from);
    if (from.isNotEmpty && people.length < 5000) people.add(from);
    if (from.isNotEmpty) {
      final w = who.remove(from) ?? [0, known ? 0 : now, now];
      who[from] = [w[0] + 1, w[1], now];
      // The map keeps insertion order: the first is the longest silent.
      while (who.length > whoMax) {
        who.remove(who.keys.first);
      }
    }
    recent.insert(0, {'ts': now, 'from': from, 'text': _cut(text)});
    if (recent.length > recentMax) recent.removeLast();
  }

  void said([String to = '', String text = '']) {
    _roll();
    answersOut++;
    outToday++;
    answers.insert(0, {'ts': _now(), 'to': to, 'text': _cut(text)});
    if (answers.length > recentMax) answers.removeLast();
  }

  void ran(int ms) {
    calls++;
    totalMs += ms;
    if (ms > worstMs) {
      worstMs = ms;
      worstAt = _now();
    }
    var i = 0;
    while (i < runLimits.length && ms >= runLimits[i]) {
      i++;
    }
    runs[i]++;
  }

  void failed(String said) {
    _roll();
    errors++;
    errorsToday++;
    lastError = said;
    errorLog.insert(0, {'ts': _now(), 'text': said});
    if (errorLog.length > errorLogMax) errorLog.removeLast();
  }

  int calls = 0;
  int totalMs = 0;
  int worstMs = 0;
  int worstAt = 0;
  int errors = 0;
  int stops = 0;
  int starts = 0;
  int startedAt = 0;
  int builds = 0;
  int builtAt = 0;
  String lastError = '';
  String lastBuild = '';

  Map<String, dynamic> toJson() => {
        'in': packetsIn,
        'out': answersOut,
        'inToday': inToday,
        'outToday': outToday,
        'peopleToday': peopleToday,
        'people': people.toList(),
        'who': who,
        'week': week,
        'weekOut': weekOut,
        'recent': recent,
        'answers': answers,
        'day': day,
        'calls': calls,
        'ms': totalMs,
        'worstMs': worstMs,
        'worstAt': worstAt,
        'runs': runs,
        'errors': errors,
        'errorsToday': errorsToday,
        'errorLog': errorLog,
        'stops': stops,
        'starts': starts,
        'startedAt': startedAt,
        'builds': builds,
        'builtAt': builtAt,
        'lastError': lastError,
        'lastBuild': lastBuild,
      };

  /// What the Bots wapp is handed (hal_bots usage): the same figures, the
  /// long lists cut to what a page shows, so the answer stays small however
  /// many people wrote. `peopleN` and `peopleTodayN` are the full counts;
  /// `who` is the [n] most recent writers, {c, n, f, l}, newest first.
  Map<String, dynamic> view({int n = 100}) {
    final writers = who.entries.toList().reversed.take(n);
    return {
      ...toJson(),
      'people': const <String>[],
      'peopleN': people.length,
      'peopleToday': peopleToday.take(n).toList(),
      'peopleTodayN': peopleToday.length,
      'who': [
        for (final e in writers)
          {'c': e.key, 'n': e.value[0], 'f': e.value[1], 'l': e.value[2]},
      ],
    };
  }

  static List<int> _ints(Object? l, int len) => [
        for (final n in ((l as List?) ?? const []).take(len)) (n as num?)?.toInt() ?? 0,
        for (var i = ((l as List?) ?? const []).length; i < len; i++) 0,
      ];

  static List<Map<String, dynamic>> _rows(Object? l) => [
        for (final r in (l as List? ?? const []))
          if (r is Map) r.map((k, v) => MapEntry('$k', v)),
      ];

  static BotUsage fromJson(Map<String, dynamic> j) => BotUsage()
    ..packetsIn = (j['in'] as num?)?.toInt() ?? 0
    ..answersOut = (j['out'] as num?)?.toInt() ?? 0
    ..inToday = (j['inToday'] as num?)?.toInt() ?? 0
    ..outToday = (j['outToday'] as num?)?.toInt() ?? 0
    ..peopleToday = [for (final c in (j['peopleToday'] as List? ?? const [])) '$c']
    ..people = {for (final c in (j['people'] as List? ?? const [])) '$c'}
    ..who = {
      for (final c in (j['people'] as List? ?? const []))
        if (((j['who'] as Map?) ?? const {})['$c'] == null) '$c': [0, 0, 0],
      for (final e in ((j['who'] as Map?) ?? const {}).entries)
        if (e.value is List && (e.value as List).length == 3)
          '${e.key}': _ints(e.value, 3),
    }
    ..week = _ints(j['week'], 7)
    ..weekOut = _ints(j['weekOut'], 7)
    ..recent = _rows(j['recent'])
    ..answers = _rows(j['answers'])
    ..errorLog = _rows(j['errorLog'])
    ..day = (j['day'] as num?)?.toInt() ?? 0
    ..calls = (j['calls'] as num?)?.toInt() ?? 0
    ..totalMs = (j['ms'] as num?)?.toInt() ?? 0
    ..worstMs = (j['worstMs'] as num?)?.toInt() ?? 0
    ..worstAt = (j['worstAt'] as num?)?.toInt() ?? 0
    ..runs = _ints(j['runs'], 5)
    ..errors = (j['errors'] as num?)?.toInt() ?? 0
    ..errorsToday = (j['errorsToday'] as num?)?.toInt() ?? 0
    ..stops = (j['stops'] as num?)?.toInt() ?? 0
    ..starts = (j['starts'] as num?)?.toInt() ?? 0
    ..startedAt = (j['startedAt'] as num?)?.toInt() ?? 0
    ..builds = (j['builds'] as num?)?.toInt() ?? 0
    ..builtAt = (j['builtAt'] as num?)?.toInt() ?? 0
    ..lastError = (j['lastError'] ?? '').toString()
    ..lastBuild = (j['lastBuild'] ?? '').toString();
}

/// The `hal` functions a WASM module imports, read from its import section
/// (no instantiation). Empty for anything that does not parse.
Set<String> botHalImports(Uint8List b) {
  final out = <String>{};
  if (b.length < 8 || b[0] != 0 || b[1] != 0x61 || b[2] != 0x73 || b[3] != 0x6d) {
    return out;
  }
  var i = 8;
  int leb() {
    var r = 0, shift = 0;
    while (i < b.length) {
      final x = b[i++];
      r |= (x & 0x7f) << shift;
      if (x & 0x80 == 0) break;
      shift += 7;
    }
    return r;
  }

  String name() {
    final n = leb();
    final s = utf8.decode(b.sublist(i, i + n), allowMalformed: true);
    i += n;
    return s;
  }

  while (i < b.length) {
    final id = b[i++];
    final size = leb();
    final end = i + size;
    if (id != 2) {
      i = end;
      continue;
    }
    final count = leb();
    for (var k = 0; k < count && i < end; k++) {
      final mod = name();
      final field = name();
      final kind = b[i++];
      if (kind == 0) {
        leb();
      } else if (kind == 1) {
        i++;
        final f = leb();
        leb();
        if (f & 1 == 1) leb();
      } else if (kind == 2) {
        final f = leb();
        leb();
        if (f & 1 == 1) leb();
      } else if (kind == 3) {
        i += 2;
      }
      if (mod == 'hal') out.add(field);
    }
    break;
  }
  return out;
}

/// What a script uses, in words a person approves: `web`, `database`,
/// `ai` (asked through the broker, so read from the source).
///
/// bot.h itself refers to the web and database calls (its event loop
/// finishes a fetch whether or not the script makes one), so the module's
/// imports say only what is possible; what the script calls is read from
/// its source, and the module must agree (a call it cannot make is not
/// listed). A mention inside a comment only over-reports, never hides.
List<String> botUses(Uint8List wasm, String source) {
  final imp = botHalImports(wasm);
  return [
    if ((source.contains('http_get(') || source.contains('http_post(')) &&
        imp.contains('http_request2'))
      'web',
    if ((source.contains('db_exec(') || source.contains('db_query(')) &&
        imp.contains('db_open'))
      'database',
    if (source.contains('ask_ai(')) 'ai',
    // Reads the posts of the owner's groups (and may hide them where the
    // owner moderates): asked like the rest.
    if ((source.contains('watch_groups(') ||
            source.contains('bridge_groups(') ||
            source.contains('watch_likes(')) &&
        imp.contains('event_subscribe'))
      'groups',
  ];
}

class _Running {
  _Running(this.call, this.engine);
  final String call;
  final WappEngine engine;
  bool drainScheduled = false;
}

class BotRunner {
  BotRunner._();
  static final BotRunner instance = BotRunner._();

  final Map<String, _Running> _running = {};
  final Map<String, BotUsage> _usage = {};
  final Set<String> _scripted = {};
  final Map<String, List<String>> _usesCache = {};
  final Map<String, bool> _approvedCache = {};
  final Set<String> _starting = {};
  EventSubscription<WappEventBridgeEvent>? _sub;
  bool _holding = false;
  _BotClock? _clock;
  bool _started = false;

  /// Lines a script logged, newest last, per bot (bounded).
  final Map<String, List<String>> _logs = {};

  /// Instructions one call into a script may run (wasmtime fuel): about a
  /// second on a Raspberry Pi. A loop that never ends is stopped with an
  /// error the owner reads, instead of freezing the app for good.
  static const fuelPerCall = 200000000;

  /// When each bot's last errors came: three within a minute stop it.
  final Map<String, List<DateTime>> _errorTimes = {};

  /// Bots with a "usage" notice already scheduled (one per turn, however many
  /// lines a call logged).
  final Set<String> _noticeDue = {};

  /// Compile a source; replaced in tests.
  Future<CompileResult> Function(String source, ProfileStorage dir) compile =
      (source, dir) => WappCompilerService.instance.backend
          .compile(source: source, pkg: dir, workStorage: dir);

  /// Where a build works: scratch the compiler empties again, not part of
  /// any bot. Replaced in tests.
  ProfileStorage? Function(String call) dirOf = (call) {
    final prefs = PreferencesService.instanceSync;
    if (prefs == null) return null;
    return wappDataStorageFor(prefs, 'bots-build/${call.trim().toUpperCase()}');
  };

  /// [call]'s archive (XprsBotArchive), opened once.
  XprsBotArchive? archiveOf(String call) => XprsBotArchive.of(call);

  /// Where v1.15.8 kept a bot: a folder of its own. Replaced in tests.
  ProfileStorage? Function(String call) folderOf = (call) {
    final prefs = PreferencesService.instanceSync;
    if (prefs == null) return null;
    return wappDataStorageFor(prefs, 'bots/${call.trim().toUpperCase()}');
  };

  /// Once: what v1.15.8 kept in [call]'s folder goes into its archive (its
  /// script and module, what it uses and what was approved, its figures and
  /// log, the files it wrote, the tables of its databases), then the folder
  /// goes. A bot keeps its script and its history across the update.
  Future<void> _moveFolder(String call) async {
    final dir = folderOf(call);
    if (dir == null || !await dir.directoryExists('')) return;
    final a = archiveOf(call);
    if (a == null) return;
    try {
      Future<Map<String, dynamic>?> json(String n) async =>
          await dir.exists(n) ? await dir.readJson(n) : null;
      final source =
          await dir.exists('script.c') ? await dir.readString('script.c') : null;
      final module =
          await dir.exists('script.wasm') ? await dir.readBytes('script.wasm') : null;
      final uses = [
        for (final u in ((await json('uses.json'))?['uses'] as List? ?? const [])) '$u'
      ];
      if (source != null && module != null) {
        a.putBuild(source, module, uses);
      } else if (source != null) {
        a.putText('draft', source);
      }
      final approved = await json('approved.json');
      if (approved != null) a.putJson('approved', approved);
      final usage = await json('usage.json');
      if (usage != null) {
        // What was counted in memory before the move must not be saved over
        // the figures moved in: they are read again from the archive.
        a.putJson('usage', usage);
        _usage.remove(call);
        _logs.remove(call);
      }
      const host = {
        'script.c', 'script.wasm', 'uses.json', 'approved.json', 'usage.json'
      };
      for (final e in await dir.listDirectory('', recursive: true)) {
        if (e.isDirectory || host.contains(e.path)) continue;
        if (e.path.endsWith('.zx-lock')) continue;
        if (e.path.endsWith('.zx')) {
          a.takeTablesOf('${dir.basePath}/${e.path}');
          continue;
        }
        final b = await dir.readBytes(e.path);
        if (b != null) await a.files.writeBytes(e.path, b);
      }
      await dir.deleteDirectory('', recursive: true);
      LogService.instance
          .add('bot $call: moved into ${XprsBotArchive.fileNameOf(call)}');
    } catch (e) {
      LogService.instance.add('bot $call: moving its folder failed: $e');
    }
  }

  /// Start watching: the bot list and the packets. Idempotent.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    _sub = EventBus().on<WappEventBridgeEvent>(_onBridge);
    // The minute rides the BackgroundService heartbeat (performance.md 8.3),
    // which the native service drives with the screen off; a bare Dart
    // timer would be throttled away once the app is in the background.
    _clock = _BotClock(this);
    await _clock!.start();
    await sync();
  }

  void _onBridge(WappEventBridgeEvent e) {
    if (e.topic == XprsBots.changedTopic) {
      // Our own "usage" notices change no bot: no sync for each packet.
      if (e.data.startsWith('{"usage"')) return;
      unawaited(sync());
    } else if (e.topic == XprsBots.topic) {
      try {
        final row = jsonDecode(e.data) as Map<String, dynamic>;
        final call = (row['bot'] ?? '').toString();
        if (_scripted.contains(call)) {
          final type = (row['type'] ?? '').toString();
          var text = (row['text'] ?? '').toString();
          if (type == 'command') {
            text = '/${_fieldOf(row, 'cmd')}';
          } else if (text.isEmpty) {
            text = '(sealed)';
          }
          _use(call).heard((row['from'] ?? '').toString(), text);
          unawaited(_saveUsage(call));
          // Told after counting, so an open page draws the new figures.
          WappEventBroker.instance.publish(
              'core', XprsBots.changedTopic, jsonEncode({'usage': call}));
        }
        if (!_running.containsKey(call) && _scripted.contains(call)) {
          // Its script is not running yet (being built, started, or waiting
          // for its owner's yes): the packet is held and handed over when it
          // runs, instead of being lost to an engine that did not exist.
          final held = _early.putIfAbsent(call, () => <String>[]);
          if (held.length >= _earlyMax) held.removeAt(0);
          held.add(e.data);
        }
      } catch (_) {}
    } else if (e.topic == 'system.error') {
      for (final r in _running.values) {
        if (r.engine.engineId == e.fromEngineId) _fail(r.call, e.data);
      }
    }
  }

  BotUsage _use(String call) => _usage.putIfAbsent(call, () => BotUsage());

  /// A packet field from a row's "packet" (its JSON form, XPRS.md 4.10).
  static String _fieldOf(Map<String, dynamic> row, String key) {
    final p = row['packet'];
    return p is Map ? '${p[key] ?? ''}' : '';
  }

  /// Packets for a scripted bot whose engine was not running yet, oldest
  /// first, handed over once it runs (`bot.packet`, sdk/bot.h).
  final Map<String, List<String>> _early = {};
  static const _earlyMax = 16;

  /// Whether [call] has a built script (it is run here, not by the wapp).
  bool hasScript(String call) => _scripted.contains(call.trim().toUpperCase());

  /// The figures for [call], with whether it is running now.
  Map<String, dynamic> usageOf(String call) {
    final c = call.trim().toUpperCase();
    _use(c)._roll();
    return {
      ..._use(c).view(),
      'running': _running.containsKey(c),
      'script': hasScript(c),
      'uses': _usesCache[c] ?? const <String>[],
      'approved': _approvedCache[c] ?? true,
      'log': List<String>.of(_logs[c] ?? const []),
    };
  }

  /// A running bot of ours said [text] to [to] (hal_bot_say).
  void noteSaid(String call, [String to = '', String text = '']) {
    final c = call.trim().toUpperCase();
    if (_running.containsKey(c)) _use(c).said(to, text);
  }

  /// Bring the engines in line with the bots: a running bot with a script
  /// has one, anything else has none.
  Future<void> sync() async {
    await XprsBots.instance.ensure();
    final want = <String>{};
    for (final b in XprsBots.instance.all) {
      final c = b.callsign;
      await _moveFolder(c);
      final store = archiveOf(c);
      final has = store != null && store.hasModule;
      if (has) {
        _loadUsage(c, store);
        _usesCache[c] = store.uses;
        _approvedCache[c] = _approved(c);
        _scripted.add(c);
      } else {
        _scripted.remove(c);
      }
      // A script runs only once its owner approved what it uses (the web,
      // a database, the AI), as read from its module.
      if (b.on && has && (_approvedCache[c] ?? false)) want.add(c);
    }
    for (final c in _running.keys.toList()) {
      if (!want.contains(c)) await _stop(c);
    }
    for (final c in want) {
      if (!_running.containsKey(c)) await _start(c);
    }
    // While a bot runs, keep the app's process up (the foreground service
    // on Android), so it answers with the app closed.
    final hold = _running.isNotEmpty;
    if (hold != _holding) {
      _holding = hold;
      try {
        if (hold) {
          await AndroidForegroundService.instance.hold('bots');
        } else {
          await AndroidForegroundService.instance.release('bots');
        }
      } catch (_) {}
    }
  }

  /// Whether the owner said yes to everything [call]'s module uses (kept
  /// in its archive, `approved`).
  bool _approved(String call) {
    final uses = _usesCache[call] ?? const <String>[];
    if (uses.isEmpty) return true;
    final ok = {
      for (final u in (archiveOf(call)?.json('approved')?['uses'] as List? ?? const []))
        '$u'
    };
    return uses.every(ok.contains);
  }

  /// The owner approved what [call]'s script uses: it may run.
  Future<void> approve(String call) async {
    final c = call.trim().toUpperCase();
    final store = archiveOf(c);
    if (store == null) return;
    final uses = _usesCache[c] ?? const <String>[];
    store.putJson('approved', {'uses': uses});
    _note(c, 'approved: ${uses.join(', ')}');
    await sync();
    // Told, so a page showing "waiting for your yes" redraws.
    WappEventBroker.instance.publish('core', XprsBots.changedTopic,
        jsonEncode({'approved': call.trim().toUpperCase()}));
  }

  Future<void> _start(String call) async {
    await _ownTurn();
    if (!_starting.add(call)) return;
    try {
      final store = archiveOf(call);
      if (store == null) return;
      _loadUsage(call, store);
      final wasm = store.bytes('module');
      if (wasm == null) return;
      final engine = WappEngine(headless: true)
        // It lives in its store: its tables and its keys are there, and
        // what the host keeps there is out of its SQL's reach.
        ..ownStore = store.db
        ..refuseSql = XprsBotArchive.touchesHost
        ..setStorage(store.files)
        ..setAppId('bots')
        ..botCallsign = call
        ..grantedPermissions = const {HalPermission.bots}
        ..fuelPerCall = fuelPerCall
        // What reaches a script is its own packets (xprs.bot); the groups'
        // posts only when its owner said yes to "groups" (watch_groups).
        ..maySubscribe = (t) =>
            (t != 'xprs.message' && t != 'xprs.reaction') ||
            (_usesCache[call] ?? const <String>[]).contains('groups');
      await engine.load(Uint8List.fromList(wasm), background: true);
      final r = _running[call] = _Running(call, engine);
      void drainSoon() {
        if (r.drainScheduled) return;
        r.drainScheduled = true;
        scheduleMicrotask(() {
          r.drainScheduled = false;
          _drain(r);
        });
      }
      engine.onOutbox = drainSoon;
      // A line the script logs shows in its Output as it is written: the
      // broker calls the module directly for a message, outside any tick.
      engine.onLog = drainSoon;
      _timed(r, engine.init);
      final owners = XprsBots.instance.owners();
      engine.sendMessage(jsonEncode({
        'type': 'bot.start',
        'call': call,
        'owner': owners.isEmpty ? '' : owners.first,
      }));
      _timed(r, engine.handleEvent);
      for (final row in _early.remove(call) ?? const <String>[]) {
        engine.sendMessage(jsonEncode({'type': 'bot.packet', 'row': row}));
        _timed(r, engine.handleEvent);
      }
      final used = _use(call);
      used.starts++;
      used.startedAt = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      _note(call, 'started');
      unawaited(_saveUsage(call));
    } catch (e) {
      _fail(call, 'could not start: $e');
      _running.remove(call);
    } finally {
      _starting.remove(call);
    }
  }

  /// A fresh turn of the event loop. A bot's engine is started, called and
  /// stopped only from one: these are reached from wapps' host calls
  /// (hal_bots unscript, remove, approve), and running one engine's module
  /// inside another engine's call blocks the app's main thread for good
  /// (seen on the desktop: choosing a mode on the Bots wapp's Edit screen).
  static Future<void> _ownTurn() => Future<void>(() {});

  Future<void> _stop(String call) async {
    await _ownTurn();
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
    _use(r.call).ran(ms);
  }

  void _fail(String call, String why) {
    final u = _use(call);
    final said = runtimeError(why);
    u.failed(said.length > 300 ? said.substring(0, 300) : said);
    _note(call, 'error: ${u.lastError}');
    LogService.instance.add('bot $call: ${u.lastError}');
    // Three within a minute: it is stopped (switched off, so it stays off
    // until its owner starts it again), not left failing on every message.
    final now = DateTime.now();
    final times = _errorTimes.putIfAbsent(call, () => [])
      ..removeWhere((t) => now.difference(t).inSeconds >= 60)
      ..add(now);
    if (times.length >= 3 && _running.containsKey(call)) {
      times.clear();
      u.stops++;
      _note(call, 'stopped: 3 errors within a minute');
      unawaited(XprsBots.instance.update(call, on: false));
    }
  }

  /// A runtime error as its owner reads it: what went wrong and in which
  /// function, from wasmtime's trap and backtrace ("Runtime error in
  /// on_message: out of bounds memory access").
  static String runtimeError(String raw) {
    final text = raw.replaceAll('\r', '');
    String what;
    if (text.contains('fuel')) {
      what = 'ran too long and was stopped (a loop that never ends?)';
    } else {
      final trap = RegExp(r'wasm trap:\s*([^\n]+)').firstMatch(text);
      what = trap != null
          ? trap.group(1)!.trim()
          : text.split('\n').firstWhere((l) => l.trim().isNotEmpty,
              orElse: () => text).trim();
    }
    // The first frame that is the script's own (bot.h's are bot__*, the
    // host's entry points module_*).
    String? where;
    for (final m in RegExp(r'!([A-Za-z_][A-Za-z0-9_]*)').allMatches(text)) {
      final f = m.group(1)!;
      if (f.startsWith('bot__') || f.startsWith('module_') ||
          f.startsWith('wapp_') || f.startsWith('__')) {
        continue;
      }
      where = f;
      break;
    }
    return where == null ? 'Runtime error: $what' : 'Runtime error in $where: $what';
  }

  void _note(String call, String line) {
    final l = _logs.putIfAbsent(call, () => []);
    final t = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    l.add('${two(t.hour)}:${two(t.minute)}:${two(t.second)} $line');
    if (l.length > 50) l.removeAt(0);
    // An open Script screen shows it at once (its Output), once per turn.
    if (_noticeDue.add(call)) {
      scheduleMicrotask(() {
        _noticeDue.remove(call);
        WappEventBroker.instance.publish(
            'core', XprsBots.changedTopic, jsonEncode({'usage': call}));
      });
    }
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
    final dir = dirOf(c);
    final store = archiveOf(c);
    if (dir == null || store == null) return;
    store.putText('draft', source);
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
    u.builtAt = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    u.lastBuild = ok ? 'built in ${sw.elapsedMilliseconds} ms' : 'failed';
    if (ok) {
      store.putBuild(source, res.wasmBytes!, botUses(res.wasmBytes!, source));
      // What it uses and whether that is approved, before "built" is said:
      // the wapp asks at once (hal_bots usage) whether to ask its owner, and
      // the figures sync() would refresh after it were the last script's
      // (a script that newly used the database was taken as approved, and
      // the message written to it waited, held, with nobody asked).
      _usesCache[c] = store.uses;
      _approvedCache[c] = _approved(c);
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

  /// Keep one of [call]'s keys its owner writes (XprsBotArchive.ownerKeys).
  bool setText(String call, String key, String value) {
    if (!XprsBotArchive.ownerKeys.contains(key)) return false;
    final s = archiveOf(call);
    if (s == null) return false;
    s.putText(key, value);
    return true;
  }

  /// Drop the script's module: the bot answers nobody until it is built.
  Future<void> dropScript(String call) async {
    final c = call.trim().toUpperCase();
    await _stop(c);
    archiveOf(c)?.remove('module');
    _scripted.remove(c);
    _early.remove(c);
    _note(c, 'script removed');
    WappEventBroker.instance
        .publish('core', XprsBots.changedTopic, jsonEncode({'script': c}));
  }

  /// The bot is deleted: its engine stops and what is held for it goes.
  /// Its archive is the core's to delete (XprsBots.remove).
  Future<void> removeBot(String call) async {
    final c = call.trim().toUpperCase();
    await _stop(c);
    _scripted.remove(c);
    _early.remove(c);
    _usage.remove(c);
    _usesCache.remove(c);
    _approvedCache.remove(c);
    _logs.remove(c);
  }

  /// The figures and the log, kept in the bot's archive.
  void _loadUsage(String call, XprsBotArchive store) {
    if (_usage.containsKey(call)) return;
    final j = store.json('usage');
    if (j == null) return;
    _usage[call] = BotUsage.fromJson(j);
    final log = j['log'];
    if (log is List && !_logs.containsKey(call)) {
      _logs[call] = [for (final l in log) '$l'];
    }
  }

  Future<void> _saveUsage(String call) async {
    final u = _usage[call];
    if (u == null) return;
    try {
      archiveOf(call)?.putJson('usage', {
        ...u.toJson(),
        'log': _logs[call] ?? const <String>[],
      });
    } catch (_) {}
  }

  /// Tests only.
  Future<void> stopAll() async {
    for (final c in _running.keys.toList()) {
      await _stop(c);
    }
    _sub?.cancel();
    _sub = null;
    await _clock?.stop();
    _clock = null;
    _started = false;
    XprsBotArchive.closeAll();
    _usage.clear();
    _scripted.clear();
    _logs.clear();
  }
}

/// The runner's minute, on the shared background heartbeat.
class _BotClock extends BackgroundService {
  _BotClock(this.runner)
      : super(
          id: 'bots.clock',
          name: 'Bots',
          interval: const Duration(minutes: 1),
          serviceName: 'bots',
          description: 'every_minute of the scripted bots',
        );
  final BotRunner runner;

  @override
  Future<void> onTick() async => runner._tickAll();
}
