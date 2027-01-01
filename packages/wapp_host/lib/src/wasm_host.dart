/*
 * WasmHost -- a WebAssembly module of XPRS running in a process of its own
 * (module_child.dart): its memory, its inbox and events, its fuel, and the host
 * calls every one of them has. What it may do beyond that is its own list
 * ([imports]), answered by the host: a bot's (server lib/bots/bot_host.dart), or
 * that of a wapp somebody uses in a terminal (server lib/wapps/person_wapp.dart,
 * [HostedTextWapp]). Nothing here runs in the host itself.
 */
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:wasm_run/wasm_run.dart';
import 'package:xprs_core/src/services/log_service.dart';
import 'package:xprs_core/src/storage/store_db.dart';

abstract class WasmHost {
  /// The budget of a call into it, as the app gives (bot_runner.dart).
  static const int fuelPerCall = 200000000;

  /// What its lines in the log begin with.
  String get label;

  /// The host calls of its kind, beside the ones here.
  List<WasmImport> imports();

  /// The database behind handle [h] for [sql]; null refuses it.
  ZxSqlDb? dbOf(int h, String sql);

  /// Its key-value pairs changed.
  void kvChanged() {}

  /// What everybody who uses the wapp on this station shares: a key that
  /// begins with `all/`. A host that keeps none (a bot, a test) treats such a
  /// key as any other of the module's own.
  static bool isShared(String key) => key.startsWith('all/');
  bool get sharesKeys => false;
  Uint8List? sharedGet(String key) => null;
  void sharedSet(String key, Uint8List value) {}

  /// Events for it: (topic, data).
  final Queue<(String, String)> events = Queue();

  WasmInstance? _instance;
  WasmMemory? _memory;
  final List<String> inbox = [];
  final Map<String, Uint8List> kv = {};
  final Random random = Random.secure();
  int _inModule = 0;
  bool _wakeLater = false;
  bool disposed = false;

  // ── calls into the module ──────────────────────────────────────────────

  void send(Map<String, Object?> msg) {
    inbox.add(jsonEncode(msg));
    wake();
  }

  /// Wake the module for what waits for it. From inside one of its own
  /// calls, once that call returned (the runtime holds its lock).
  void wake() {
    if (disposed) return;
    if (_inModule > 0) {
      if (_wakeLater) return;
      _wakeLater = true;
      scheduleMicrotask(() {
        _wakeLater = false;
        wake();
      });
      return;
    }
    run('module_handle_event');
  }

  /// The modules inside a call right now, whichever they are, and what was
  /// asked of modules meanwhile, in order.
  ///
  /// The runtime has ONE lock for all of them. A person wrote in a public
  /// room, the post woke a bot from inside the chat's own host call, and the
  /// bot's call waited for the lock its caller held: the whole server stood
  /// still (2026-12-23). So no module is ever run inside a call of another;
  /// it runs right after.
  static int _inAny = 0;
  static final List<(WasmHost, String)> _after = [];

  static void _runAfter() {
    while (_after.isNotEmpty) {
      final (h, export) = _after.removeAt(0);
      h.run(export);
    }
  }

  void run(String export) {
    final i = _instance;
    if (i == null || disposed) return;
    if (_inAny > 0) {
      _after.add((this, export));
      if (_after.length == 1) scheduleMicrotask(_runAfter);
      return;
    }
    final f = i.getFunction(export);
    if (f == null) return;
    final fuel = i.fuel();
    if (fuel != null) {
      final left = fuel.fuelAdded() - fuel.fuelConsumed();
      if (left < fuelPerCall) {
        fuel.addFuel(fuelPerCall - left);
      }
    }
    _inModule++;
    _inAny++;
    try {
      f.call([]);
    } catch (e) {
      LogService.instance.add('$label: $export failed: $e');
      failed(export);
    } finally {
      _inModule--;
      _inAny--;
    }
  }

  /// The module broke off in the middle of [export].
  void failed(String export) {}

  void dispose() {
    disposed = true;
    _instance = null;
    _memory = null;
  }

  // ── memory ─────────────────────────────────────────────────────────────

  Uint8List get mem => _memory!.view;

  String readStr(int ptr, int len) =>
      len <= 0 ? '' : utf8.decode(mem.sublist(ptr, ptr + len), allowMalformed: true);

  Uint8List readBytes(int ptr, int len) =>
      Uint8List.fromList(mem.sublist(ptr, ptr + len));

  int writeBytes(int ptr, int cap, List<int> b) {
    final n = b.length < cap ? b.length : cap;
    mem.setRange(ptr, ptr + n, b);
    return n;
  }

  int writeStr(int ptr, int cap, String s) => writeBytes(ptr, cap, utf8.encode(s));


  static Future<WasmModule> compile(Uint8List wasm) => compileWasmModule(
        wasm,
        config: const ModuleConfig(consumeFuel: true),
      );

  Future<void> loadModule(WasmModule module) async {
    final b = module.builder();
    final own = imports();
    final named = {for (final i in own) i.name};
    for (final imp in [
      for (final c in _common())
        if (!named.contains(c.name)) c,
      ...own,
      ...wasi()
    ]) {
      try {
        b.addImports([imp]);
      } catch (_) {
        // The module does not use it.
      }
    }
    _instance = await b.build();
    _memory = _instance!.exports['memory'] as WasmMemory?;
  }

  List<WasmImport> _common() {
    const i32 = ValueTy.i32;
    return [
      WasmImport('hal', 'log', WasmFunction.voidReturn(
        (int level, int p, int n) =>
            LogService.instance.add('$label: ${readStr(p, n)}'),
        params: [i32, i32, i32],
      )),
      WasmImport('hal', 'kv_get', WasmFunction(
        (int kp, int kn, int vp, int vn) {
          final k = readStr(kp, kn);
          final v = sharesKeys && isShared(k) ? sharedGet(k) : kv[k];
          return v == null ? 0 : writeBytes(vp, vn, v);
        },
        params: [i32, i32, i32, i32], results: [i32],
      )),
      WasmImport('hal', 'kv_set', WasmFunction(
        (int kp, int kn, int vp, int vn) {
          final k = readStr(kp, kn);
          if (sharesKeys && isShared(k)) {
            sharedSet(k, readBytes(vp, vn));
            return 0;
          }
          kv[k] = readBytes(vp, vn);
          kvChanged();
          return 0;
        },
        params: [i32, i32, i32, i32], results: [i32],
      )),
      WasmImport('hal', 'kv_size', WasmFunction(
        (int p, int n) {
          final k = readStr(p, n);
          return (sharesKeys && k.startsWith('all/') ? sharedGet(k) : kv[k])?.length ?? 0;
        },
        params: [i32, i32], results: [i32],
      )),
      WasmImport('hal', 'msg_recv', WasmFunction(
        (int p, int n) => inbox.isEmpty ? 0 : writeStr(p, n, inbox.removeAt(0)),
        params: [i32, i32], results: [i32],
      )),
      WasmImport('hal', 'event_available', WasmFunction(
        () => events.isEmpty ? 0 : utf8.encode(events.first.$2).length,
        params: [], results: [i32],
      )),
      WasmImport('hal', 'event_recv', WasmFunction(
        (int tp, int tn, int dp, int dn) {
          if (events.isEmpty) return 0;
          final (topic, data) = events.removeFirst();
          final tw = writeStr(tp, tn - 1, topic);
          mem[tp + tw] = 0;
          final dw = writeStr(dp, dn - 1, data);
          mem[dp + dw] = 0;
          return dw;
        },
        params: [i32, i32, i32, i32], results: [i32],
      )),
      WasmImport('hal', 'db_exec', WasmFunction(
        (int h, int sp, int sn, int pp, int pn) {
          final sql = readStr(sp, sn);
          final db = dbOf(h, sql);
          if (db == null) return -1;
          try {
            db.execute(sql, params(pp, pn));
            return 0;
          } catch (e) {
            _dbError = '$e';
            return -1;
          }
        },
        params: [i32, i32, i32, i32, i32], results: [i32],
      )),
      // Why the last statement failed, whichever store it was for.
      WasmImport('hal', 'db_error', WasmFunction(
        (int h, int op, int oc) => oc <= 0 ? 0 : writeStr(op, oc, _dbError),
        params: [i32, i32, i32], results: [i32],
      )),
      WasmImport('hal', 'db_query', WasmFunction(
        (int h, int sp, int sn, int pp, int pn, int op, int oc) {
          final sql = readStr(sp, sn);
          final db = dbOf(h, sql);
          if (oc <= 0 || db == null) return -1;
          try {
            final rs = db.select(sql, params(pp, pn));
            final cols = rs.columnNames;
            final rows = [
              for (final r in rs) {for (final c in cols) c: r[c]}
            ];
            final bytes = utf8.encode(jsonEncode(rows));
            if (bytes.length > oc) return -2;
            return writeBytes(op, oc, bytes);
          } catch (e) {
            _dbError = '$e';
            return -1;
          }
        },
        params: [i32, i32, i32, i32, i32, i32, i32], results: [i32],
      )),
      WasmImport('hal', 'crypto_random', WasmFunction(
        (int p, int n) {
          if (n <= 0) return 0;
          return writeBytes(p, n, [for (var i = 0; i < n; i++) random.nextInt(256)]);
        },
        params: [i32, i32], results: [i32],
      )),
    ];
  }

  String _dbError = '';

  List<Object?> params(int p, int n) {
    if (n <= 0) return const [];
    try {
      final v = jsonDecode(readStr(p, n));
      return v is List ? v : const [];
    } catch (_) {
      return const [];
    }
  }

  List<WasmImport> wasi() {
    const i32 = ValueTy.i32, i64 = ValueTy.i64;
    WasmFunction stub(List<ValueTy> params, int r) => WasmFunction(
        ([Object? a, Object? b, Object? c, Object? d]) => r,
        params: params,
        results: [i32]);
    WasmImport w(String n, List<ValueTy> params, int r) =>
        WasmImport('wasi_snapshot_preview1', n, stub(params, r));
    return [
      WasmImport('wasi_snapshot_preview1', 'random_get', WasmFunction(
        (int p, int n) {
          writeBytes(p, n, [for (var i = 0; i < n; i++) random.nextInt(256)]);
          return 0;
        },
        params: [i32, i32], results: [i32],
      )),
      w('args_get', [i32, i32], 0),
      w('args_sizes_get', [i32, i32], 0),
      w('environ_get', [i32, i32], 0),
      w('environ_sizes_get', [i32, i32], 0),
      w('clock_time_get', [i32, i64, i32], 0),
      w('fd_close', [i32], 0),
      w('fd_write', [i32, i32, i32, i32], 0),
      w('fd_read', [i32, i32, i32, i32], 0),
      w('fd_seek', [i32, i64, i32, i32], 29),
      w('fd_fdstat_get', [i32, i32], 0),
      w('fd_prestat_get', [i32, i32], 8),
      w('fd_prestat_dir_name', [i32, i32, i32], 8),
      w('poll_oneoff', [i32, i32, i32, i32], 0),
      WasmImport('wasi_snapshot_preview1', 'proc_exit',
          WasmFunction.voidReturn((int _) {}, params: [i32])),
    ];
  }
}
