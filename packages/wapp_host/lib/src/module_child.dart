/*
 * module_child -- the process one or more modules run in
 * (`xprs-server module-host`, `xprs torrents --module`; started by
 * module_process.dart and by nobody else). It does one thing after another: read a frame, run the module, say
 * what it said. A host call the module makes that only the server can answer
 * is asked over the pipe and waited for; work that comes meanwhile waits here.
 *
 * It ends when the server does: the pipe closes. It holds no key and opens no
 * file or connection of its own.
 */
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:wasm_run/wasm_run.dart';
import 'package:xprs_core/src/services/log_service.dart';
import 'package:xprs_core/src/storage/store_db.dart';

import 'module_wire.dart';
import 'wasm_host.dart';

Future<void> moduleChildMain() async {
  // When memory runs short this goes, not the server.
  try {
    File('/proc/self/oom_score_adj').writeAsStringSync('700');
  } catch (_) {}
  final c = _Child(File('/proc/self/fd/0').openSync(),
      File('/proc/self/fd/1').openSync(mode: FileMode.writeOnly));
  LogService.instance.onLine = (l) => c.say({'op': 'log', 'text': l});
  c.say({'op': 'hello', 'pid': pid});
  await c.serve();
  exit(0);
}

class _Child {
  _Child(this._in, this._out);
  final RandomAccessFile _in, _out;
  final Map<String, _Module> _modules = {};
  final List<Frame> _waiting = [];

  void say(Map<String, Object?> head, [Uint8List? blob]) =>
      _out.writeFromSync(frameOf(head, blob));

  Uint8List? _exactly(int n) {
    final b = Uint8List(n);
    var at = 0;
    while (at < n) {
      final got = _in.readIntoSync(b, at);
      if (got <= 0) return null;
      at += got;
    }
    return b;
  }

  Frame? _read() {
    final l = _exactly(4);
    if (l == null) return null;
    final b = _exactly(ByteData.sublistView(l).getUint32(0));
    return b == null ? null : frameIn(b);
  }

  /// The server's answer to a host call of [m].
  Frame ask(String m, String name, List<Object?> args, Uint8List blob) {
    say({'op': 'call', 'm': m, 'name': name, 'args': args}, blob);
    while (true) {
      final f = _read();
      if (f == null) exit(0);
      if (f.head['op'] == 'answer') return f;
      _waiting.add(f);
    }
  }

  Future<void> serve() async {
    while (true) {
      final f = _waiting.isNotEmpty ? _waiting.removeAt(0) : _read();
      if (f == null) return;
      final h = f.head;
      final m = '${h['m'] ?? ''}';
      String? error;
      try {
        switch (h['op']) {
          case 'open':
            final n = _Module(this, m, h);
            await n.loadModule(await WasmHost.compile(f.blob));
            _modules[m] = n..now = h['n'] as int;
            n.run('module_init');
          case 'run':
            _modules[m]
              ?..now = h['n'] as int
              ..run('${h['export']}');
          case 'event':
            _modules[m]
              ?..now = h['n'] as int
              ..events.add(('${h['topic']}', '${h['data']}'))
              ..run('module_handle_event');
          case 'send':
            _modules[m]
              ?..now = h['n'] as int
              ..take('${h['msg']}');
          case 'close':
            final n = _modules.remove(m);
            n
              ?..run('module_destroy')
              ..dispose();
        }
      } catch (e) {
        error = '$e';
      }
      say({'op': 'done', 'n': h['n'], 'error': ?error});
    }
  }
}

class _Module extends WasmHost {
  _Module(this._c, this.id, Map<String, dynamic> h)
      : label = '${h['label']}',
        _shapes = (h['calls'] as Map).cast<String, String>(),
        _fixed = (h['fixed'] as Map).cast<String, Object>(),
        _words = (h['words'] as Map).cast<String, String>(),
        _ownDbs = h['db'] == 'memory',
        sharesKeys = h['all'] == true {
    (h['kv'] as Map).forEach((k, v) => kv['$k'] = base64Decode('$v'));
  }

  final _Child _c;
  final String id;
  @override
  final String label;
  final Map<String, String> _shapes;
  final Map<String, Object> _fixed;
  final Map<String, String> _words;
  final bool _ownDbs;

  /// Whoever waits for the answer to what they typed is told that none comes: an
  /// event that held it was lost, and `ls` stood still for ever (2027-01-01).
  @override
  void failed(String export) {
    if (export != 'module_handle_event') return;
    for (final m in const [
      '{"type":"cli.bad","text":"This did not work. Please try again."}',
      '{"type":"cli.over","text":""}',
    ]) {
      _c.say({'op': 'out', 'm': id, 'n': now, 'msg': m});
    }
  }

  // What all visitors share is the server's to keep: asked each time, since
  // another person's module may have changed it a moment ago.
  @override
  final bool sharesKeys;
  @override
  Uint8List? sharedGet(String key) {
    final r = _c.ask(id, 'kv_all', [key, 0], Uint8List(0));
    return r.head['out'] == true ? r.blob : null;
  }

  @override
  void sharedSet(String key, Uint8List value) => _c.ask(id, 'kv_all', [key, 1], value);

  /// The work being done: what is said now belongs to it.
  int now = 0;

  /// A message for it, taken whole: the module reads one per call.
  void take(String msg) {
    inbox.add(msg);
    for (var i = 0; i < 16 && inbox.isNotEmpty; i++) {
      run('module_handle_event');
    }
  }

  // ---- databases: a person's are here, in memory, and go with the module ----

  final Map<String, ZxSqlDb> _byName = {};
  final Map<int, ZxSqlDb> _dbs = {};
  final Stopwatch _since = Stopwatch()..start(); // hal_time_ms
  int _nextDb = 1;

  @override
  ZxSqlDb? dbOf(int h, String sql) => _dbs[h];

  @override
  void dispose() {
    super.dispose();
    for (final db in _byName.values) {
      db.dispose();
    }
  }

  @override
  void kvChanged() => _c.say({
        'op': 'kv', 'm': id, //
        'kv': {for (final e in kv.entries) e.key: base64Encode(e.value)}
      });

  // ---- host calls ----

  @override
  List<WasmImport> imports() {
    const i32 = ValueTy.i32, i64 = ValueTy.i64;
    WasmImport here(String n, int params, Function body) => WasmImport('hal', n,
        WasmFunction(body, params: List.filled(params, i32), results: const [i32]));
    return [
      WasmImport('hal', 'msg_send', WasmFunction.voidReturn(
          (int p, int n) => _c.say({'op': 'out', 'm': id, 'n': now, 'msg': readStr(p, n)}),
          params: const [i32, i32])),
      here('msg_available', 0, () => inbox.isEmpty ? 0 : utf8.encode(inbox.first).length),
      here('kv_delete', 2, (int p, int n) {
        final k = readStr(p, n);
        // A shared one is there for whoever deletes it first, and for nobody else.
        if (sharesKeys && WasmHost.isShared(k)) {
          return _c.ask(id, 'kv_all', [k, 2], Uint8List(0)).head['v'] == 1 ? 0 : -1;
        }
        if (kv.remove(k) == null) return -1;
        kvChanged();
        return 0;
      }),
      WasmImport('hal', 'time_epoch', WasmFunction(
          () => DateTime.now().millisecondsSinceEpoch ~/ 1000,
          params: const [], results: const [i64])),
      WasmImport('hal', 'time_ms', WasmFunction(() => _since.elapsedMilliseconds,
          params: const [], results: const [i64])),
      here('time_utc_offset', 0, () => DateTime.now().timeZoneOffset.inMinutes),
      here('i18n_get', 4, (int k, int kn, int o, int cap) {
        final v = _words[readStr(k, kn).replaceFirst('@', '')];
        return v == null ? 0 : writeStr(o, cap, v);
      }),
      if (_ownDbs) ...[
        here('db_open', 2, (int p, int n) {
          if (_byName.length >= 64) return -1;
          final db = _byName[readStr(p, n)] ??= openMemoryStoreDb();
          final h = _nextDb++;
          _dbs[h] = db;
          return h;
        }),
        // Its tables stay while the module does: a room opened again is there.
        WasmImport('hal', 'db_close', WasmFunction.voidReturn((int h) {
          _dbs.remove(h);
        }, params: const [i32])),
      ],
      for (final e in _shapes.entries) _remote(e.key, e.value),
    ];
  }

  WasmImport _remote(String name, Shape shape) {
    final takes = shape.split('>').first, answers = shape.endsWith('i');
    final n = takes.split('').fold(0, (n, c) => n + (c == 'i' ? 1 : 2));
    final fixed = _fixed[name];
    int? ask(List<int> a) {
      if (fixed != null) return fixed as int;
      final args = <Object?>[];
      var blob = Uint8List(0);
      (int, int, String)? room;
      var at = 0;
      for (final c in takes.split('')) {
        switch (c) {
          case 'i':
            args.add(a[at++]);
          case 's':
            args.add(readStr(a[at], a[at + 1]));
            at += 2;
          case 'b':
            if (a[at + 1] > 0) blob = readBytes(a[at], a[at + 1]);
            args.add(a[at + 1]);
            at += 2;
          default:
            args.add(a[at + 1]);
            room = (a[at], a[at + 1], c);
            at += 2;
        }
      }
      final r = _c.ask(id, name, args, blob);
      final code = (r.head['r'] as num?)?.toInt();
      if (room == null || r.head['out'] != true) return code ?? 0;
      final (p, cap, how) = room;
      final b = r.blob;
      if (cap <= 0) return code ?? 0;
      if (how == 'o' && b.length > cap) return -b.length;
      final w = writeBytes(p, how == 'z' ? cap - 1 : cap, b);
      if (how == 'z') mem[p + w] = 0;
      return code ?? w;
    }

    // One that answers nothing must return nothing: the runtime stands still on
    // a value it did not expect.
    int? run(List<int> a) {
      final r = ask(a);
      return answers ? r : null;
    }

    final params = List.filled(n, ValueTy.i32);
    final Function body = switch (n) {
      0 => () => run(const []),
      1 => (int a) => run([a]),
      2 => (int a, int b) => run([a, b]),
      3 => (int a, int b, int c) => run([a, b, c]),
      4 => (int a, int b, int c, int d) => run([a, b, c, d]),
      5 => (int a, int b, int c, int d, int e) => run([a, b, c, d, e]),
      6 => (int a, int b, int c, int d, int e, int f) => run([a, b, c, d, e, f]),
      7 => (int a, int b, int c, int d, int e, int f, int g) => run([a, b, c, d, e, f, g]),
      8 => (int a, int b, int c, int d, int e, int f, int g, int h) =>
        run([a, b, c, d, e, f, g, h]),
      _ => throw ArgumentError('$name takes too much'),
    };
    return WasmImport(
        'hal',
        name,
        answers
            ? WasmFunction(body, params: params, results: const [ValueTy.i32])
            : WasmFunction.voidReturn(body, params: params));
  }
}
