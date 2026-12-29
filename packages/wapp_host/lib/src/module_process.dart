/*
 * ModuleProcess -- the processes modules run in, and the eye kept on them.
 *
 * Whatever a module does, it does in a process of its own (module_child.dart):
 * it can hang, crash or eat memory there and the server goes on. The server
 * sends work and never waits for it. Watched are:
 *
 *   - an answer owed for longer than [patience] (a sign of life is asked every
 *     minute, so an idle one is watched too)
 *   - a process that ended
 *   - one that grew past [maxMemory]
 *
 * In each case the process is ended, the incident is told with what it was
 * doing ([ModuleProcess.onIncident]), and whose
 * module it was is told ([ModuleLink.lost]): a bot is started again
 * ([Restarts] says when), a person in a terminal has the wapp opened again
 * where they were.
 */
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:xprs_core/src/services/log_service.dart';

import 'module_wire.dart';

/// What a host call answers: a number, what goes into the room it gave, or
/// both.
class Answer {
  const Answer(this.code, [this.out]);
  Answer.text(String s, [this.code]) : out = utf8.encode(s);
  final int? code;
  final Uint8List? out;
}

/// Said to whoever waited for work of a module that is gone.
class ModuleLost implements Exception {
  const ModuleLost(this.why);
  final String why;
  @override
  String toString() => why;
}

class ModuleProcess {
  ModuleProcess._(this.name, this._p) {
    final frames = FrameReader();
    _p.stdout.listen((b) {
      for (final f in frames.add(b)) {
        _take(f);
      }
    }, onError: (_) {});
    final said = Completer<void>();
    _p.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen((l) {
      if (l.trim().isEmpty) return;
      _last.add(l);
      if (_last.length > 5) _last.removeFirst();
    }, onError: (_) {}, onDone: said.complete);
    // A pipe to a process that is gone: its end is told by exitCode.
    unawaited(_p.stdin.done.then((_) {}, onError: (_) {}));
    // Its last words come through the pipe a moment after it ended.
    unawaited(_p.exitCode.then((c) async {
      await said.future.timeout(const Duration(milliseconds: 300), onTimeout: () {});
      // Told to end, as everything is when the service stops: no incident.
      _asked = c == -ProcessSignal.sigterm.signalNumber;
      _ended(c < 0 ? 'signal ${-c}' : 'exit code $c');
    }));
  }

  /// How the process is started: this program, told to be one.
  static List<String> command = [Platform.resolvedExecutable, 'module-host'];

  /// What it is told besides (where the library that runs modules lies).
  static Map<String, String> environment = const {};

  /// Told when one ended that was not told to (the server's file of incidents),
  /// and what is being answered for a module now ('' when that is done): what a
  /// standstill of the host is blamed on. A host may leave them out.
  static void Function(String what, String done, {Map<String, Object?> more})? onIncident;
  static void Function(String what)? onDoing;

  static Duration patience = const Duration(seconds: 20);

  /// Compiling a large module takes a small machine a while.
  static Duration openPatience = const Duration(seconds: 90);
  /// For what somebody typed and waits for.
  static Duration typedPatience = const Duration(seconds: 10);
  static int maxMemory = 300 << 20;

  static final Set<ModuleProcess> all = {};
  static Timer? _minute;

  static Future<ModuleProcess> start(String name) async {
    // Compiling a module takes 50 MB for a moment; told to, the C library gives
    // them back (79 MB a process became 31).
    final p = await Process.start(command.first, command.sublist(1), environment: {
      ...environment,
      'MALLOC_ARENA_MAX': '1',
      'MALLOC_TRIM_THRESHOLD_': '65536',
      'MALLOC_MMAP_THRESHOLD_': '65536',
    });
    final m = ModuleProcess._(name, p);
    all.add(m);
    _minute ??= Timer.periodic(const Duration(minutes: 1), (_) => check());
    LogService.instance.add('modules: $name runs in process ${p.pid}');
    return m;
  }

  static int _checks = 0;

  /// Once a minute: is each alive, and how large. Once an hour it is said.
  static Future<void> check() async {
    final say = _checks++ % 60 == 0;
    for (final m in all.toList()) {
      m._work({'op': 'ping'}, 'a sign of life');
      var size = 0;
      try {
        final s = await File('/proc/${m._p.pid}/status').readAsString();
        size = int.parse(RegExp(r'RssAnon:\s+(\d+)').firstMatch(s)![1]!) << 10;
      } catch (_) {}
      if (size > maxMemory) m.end('it grew to ${size >> 20} MB');
      if (say && !m._over) {
        LogService.instance.add('modules: ${m.name} is well: process ${m._p.pid}, '
            '${size >> 20} MB, ${m._links.length} open');
      }
    }
  }

  final String name;
  final Process _p;
  final Map<String, ModuleLink> _links = {};
  final Queue<String> _last = Queue();

  /// Work handed over and not done yet, oldest first.
  final LinkedHashMap<int, ({String what, String m, Stopwatch since, Duration most, Completer<void> done})>
      _open = LinkedHashMap();
  int _next = 1, _nextLink = 1;
  Timer? _deadline;
  bool _over = false;
  String _call = '';

  int get pid => _p.pid;
  int get links => _links.length;
  bool get alive => !_over;

  void _send(Map<String, Object?> head, [Uint8List? blob]) {
    if (_over) return;
    try {
      _p.stdin.add(frameOf(head, blob));
    } catch (_) {}
  }

  Future<void> _work(Map<String, Object?> head, String what,
      {Uint8List? blob, Duration? most, void Function(int n)? numbered}) {
    if (_over) return Future.error(const ModuleLost('it is gone'));
    final n = _next++;
    numbered?.call(n);
    final c = Completer<void>();
    unawaited(c.future.then((_) {}, onError: (_) {}));
    _open[n] = (what: what, m: '${head['m'] ?? ''}', since: Stopwatch()..start(),
        most: most ?? patience, done: c);
    _send({...head, 'n': n}, blob);
    _arm();
    return c.future;
  }

  // One-shot, for the oldest work alone: the process does one after another.
  void _arm() {
    if (_deadline != null || _open.isEmpty) return;
    final o = _open.values.first;
    final left = o.most - o.since.elapsed;
    _deadline = Timer(left.isNegative ? Duration.zero : left, () {
      _deadline = null;
      if (_open.isEmpty) return;
      final f = _open.values.first;
      if (f.since.elapsed < f.most) return _arm();
      end('it did not answer for ${f.since.elapsed.inSeconds} s');
    });
  }

  void _take(Frame f) {
    final h = f.head;
    switch (h['op']) {
      case 'done':
        final o = _open.remove(h['n']);
        _links[o?.m]?._outs.remove(h['n']);
        _deadline?.cancel();
        _deadline = null;
        // The next one begins now, whenever it was handed over.
        if (_open.isNotEmpty) _open.values.first.since.reset();
        _arm();
        final e = h['error'];
        if (e != null) LogService.instance.add('modules: $name: ${o?.what} failed: $e');
        if (o != null && !o.done.isCompleted) {
          e == null ? o.done.complete() : o.done.completeError(ModuleLost('$e'));
        }
      case 'out':
        final l = _links['${h['m']}'];
        if (l != null) (l._outs[h['n']] ?? l.onOut)('${h['msg']}');
      case 'log':
        LogService.instance.add('${h['text']}');
      case 'kv':
        _links['${h['m']}']?.onKv?.call({
          for (final e in (h['kv'] as Map).entries) '${e.key}': base64Decode('${e.value}')
        });
      case 'call':
        final l = _links['${h['m']}'];
        _call = '${h['name']}';
        Answer a;
        onDoing?.call('$_call for ${l?.label ?? name}');
        try {
          a = l == null ? const Answer(-1) : l.onCall(_call, h['args'] as List, f.blob);
        } catch (e) {
          LogService.instance.add('modules: ${l?.label}: $_call failed: $e');
          a = const Answer(-1);
        }
        onDoing?.call('');
        _send({'op': 'answer', 'r': ?a.code, if (a.out != null) 'out': true}, a.out);
    }
  }

  /// End it, because of [why].
  void end(String why) {
    if (_over) return;
    _why = why;
    _p.kill(ProcessSignal.sigkill);
    _ended('');
  }

  String? _why;
  bool _wanted = false, _asked = false;

  /// Nobody uses it any more.
  void close() {
    _wanted = true;
    unawaited(_p.stdin.close().then((_) {}, onError: (_) {}));
    // It ends when it reads that; one that does not is not waited for.
    Timer(const Duration(seconds: 5), () => _p.kill(ProcessSignal.sigkill));
    _ended('');
  }

  void _ended(String how) {
    if (_over) return;
    _over = true;
    all.remove(this);
    if (all.isEmpty) {
      _minute?.cancel();
      _minute = null;
    }
    _deadline?.cancel();
    final doing = _open.isEmpty ? 'nothing' : _open.values.first.what;
    final why = _why ?? 'it ended by itself ($how)';
    if (_asked) {
      LogService.instance.add('modules: $name was told to end');
    } else if (!_wanted) {
      LogService.instance.add('modules: $name ended: $why');
      onIncident?.call('module process $name: $why', 'ended, to be started again', more: {
        'doing': doing,
        if (_call.isNotEmpty) 'last host call': _call,
        'open': _links.values.map((l) => l.label).toSet().join(' '),
        if (_last.isNotEmpty) 'it said': _last.join(' / '),
      });
    }
    final lost = ModuleLost(why);
    for (final o in _open.values.toList()) {
      if (!o.done.isCompleted) o.done.completeError(lost);
    }
    _open.clear();
    final l = _links.values.toList();
    _links.clear();
    if (_wanted) return;
    for (final x in l) {
      x._gone = true;
      x.lost?.call(why);
    }
  }
}

/// One module in a process.
class ModuleLink {
  ModuleLink(this.process, this.label,
      {required this.onCall, required this.onOut, this.onKv, this.lost})
      : _m = 'm${process._nextLink++}' {
    process._links[_m] = this;
  }

  final ModuleProcess process;
  final String label, _m;

  /// Answers a host call; [blob] is what a `b` argument held.
  final Answer Function(String name, List args, Uint8List blob) onCall;
  final void Function(String json) onOut;
  final void Function(Map<String, Uint8List> kv)? onKv;

  /// The process is gone and the module with it.
  final void Function(String why)? lost;

  final Map<int, void Function(String json)> _outs = {};
  bool _gone = false;
  bool get gone => _gone;

  Future<void> open(Uint8List wasm,
          {required Map<String, Shape> calls,
          Map<String, int> fixed = const {},
          Map<String, String> words = const {},
          Map<String, Uint8List> kv = const {},
          bool ownDb = false,
          bool shared = false}) =>
      process._work({
        'op': 'open', 'm': _m, 'label': label, 'calls': calls, 'fixed': fixed, //
        'words': words, 'db': ownDb ? 'memory' : 'remote', 'all': shared,
        'kv': {for (final e in kv.entries) e.key: base64Encode(e.value)},
      }, '$label starts', blob: wasm, most: ModuleProcess.openPatience);

  /// Give it a message; done when it has acted on it. What it says meanwhile
  /// goes to [onOut], else where everything it says goes.
  Future<void> send(Map<String, Object?> msg,
          {void Function(String json)? onOut, Duration? most}) => _gone
      ? Future.error(const ModuleLost('it is gone'))
      : process._work({'op': 'send', 'm': _m, 'msg': jsonEncode(msg)},
          '$label: ${msg['command'] ?? msg['type'] ?? 'a message'}${msg['cli'] == null ? '' : ' ${msg['cli']}'}',
          most: most,
          numbered: onOut == null ? null : (n) => _outs[n] = onOut);

  void event(String topic, String data) {
    if (_gone) return;
    unawaited(process
        ._work({'op': 'event', 'm': _m, 'topic': topic, 'data': data}, '$label: $topic')
        .catchError((_) {}));
  }

  /// Everything handed over so far is done.
  Future<void> settled() => process._work({'op': 'ping', 'm': _m}, '$label catches up');

  void run(String export) {
    if (_gone) return;
    unawaited(process
        ._work({'op': 'run', 'm': _m, 'export': export}, '$label: $export')
        .catchError((_) {}));
  }

  void close() {
    if (_gone) return;
    _gone = true;
    unawaited(process
        ._work({'op': 'close', 'm': _m}, '$label ends')
        .catchError((_) {})
        .whenComplete(() => process._links.remove(_m)));
  }
}

/// When something that keeps failing is tried again: at once the first time,
/// then ever later, and never given up.
class Restarts {
  static const List<int> _after = [1, 5, 30, 120, 600];
  final List<DateTime> _at = [];

  Duration next() {
    final now = DateTime.now();
    _at
      ..removeWhere((t) => now.difference(t) > const Duration(minutes: 30))
      ..add(now);
    return Duration(seconds: _after[(_at.length - 1).clamp(0, _after.length - 1)]);
  }

  int get recent => _at.length;
}
