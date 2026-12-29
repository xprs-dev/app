/*
 * HostedTextWapp -- a wapp in a terminal, its module in a process of its own,
 * for a host that has one person: the keeper of the `xprs` command. What the
 * wapp asks is answered by [answer]; a call it is not given does not exist.
 *
 * The server's PersonWapp is the same for many people at once, each with their
 * own reading of what the station keeps.
 */
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:xprs_core/src/services/events/wapp_event_broker.dart';
import 'package:xprs_core/src/services/wapps/geoui/geoui_ast.dart';
import 'package:xprs_core/src/services/wapps/text/text_wapp.dart';

import 'module_process.dart';
import 'module_wire.dart';
import 'wapp_package.dart';

class HostedTextWapp implements TextWapp {
  HostedTextWapp._(this.name, this._pkg, this._topics) : _id = 'terminal-${_next++}';
  static int _next = 1;

  @override
  final String name;
  final WappPackage _pkg;

  /// What it may subscribe to.
  final Set<String> _topics;
  final String _id;
  late final ModuleLink _link;
  bool _closed = false;

  /// Starts the wapp in [package] as [name]. [calls]: the host calls it gets, by
  /// their shape; [answer] answers those that are not [fixed].
  static Future<HostedTextWapp> open(
    WappPackage package, {
    required String name,
    required Map<String, Shape> calls,
    required Answer Function(String call, List args, Uint8List blob) answer,
    Map<String, int> fixed = const {},
    Set<String> topics = const {},
    Map<String, Uint8List> kv = const {},
    void Function(Map<String, Uint8List> kv)? onKv,
  }) async {
    final w = HostedTextWapp._(name, package, topics);
    final broker = WappEventBroker.instance;
    w._link = ModuleLink(await ModuleProcess.start('terminal $name'), 'terminal $name',
        onCall: (call, args, blob) => switch (call) {
              'event_subscribe' =>
                Answer(w._topics.contains(args[0]) ? broker.subscribe(w._id, '${args[0]}') : 0),
              'event_unsubscribe' => Answer(broker.unsubscribe(w._id, '${args[0]}')),
              _ => answer(call, args, blob),
            },
        onOut: w._out,
        onKv: onKv,
        lost: w._lost);
    try {
      broker.registerEngine(w._id, onEvent: w._news);
      await w._link.open(package.wasm,
          calls: {'event_subscribe': 's>i', 'event_unsubscribe': 's>i', 'ui_attached': '>i', ...calls},
          fixed: {'ui_attached': 2, ...fixed}, // 2: a terminal
          words: package.words.fallback,
          kv: kv,
          ownDb: true);
      await w._link.send(const {'type': 'ready'});
      return w;
    } catch (_) {
      w.close();
      rethrow;
    }
  }

  void _news() {
    while (true) {
      final ev = WappEventBroker.instance.recv(_id);
      if (ev == null) break;
      _link.event(ev.topic, ev.data);
    }
  }

  void _lost(String why) {
    if (_closed) return;
    close();
    onEnd?.call(why);
  }

  @override
  void Function(String why)? onEnd;

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    WappEventBroker.instance.unregisterEngine(_id);
    _link.close();
    _link.process.close();
  }

  @override
  String get title => _pkg.title;
  @override
  List<GeoUiBlock> get screens => _pkg.screens;
  @override
  List<GeoUiBlock> get commands => _pkg.commands;
  @override
  String words(String label) => _pkg.words.resolve(label);

  /// What it says before a screen is there.
  final List<Map<String, dynamic>> _early = [];
  void Function(Map<String, dynamic>)? _screen;

  @override
  void Function(Map<String, dynamic> msg)? get onMessage => _screen;

  @override
  set onMessage(void Function(Map<String, dynamic> msg)? f) {
    _screen = f;
    if (f == null) return;
    final e = List.of(_early);
    _early.clear();
    e.forEach(f);
  }

  static Map<String, dynamic>? _said(String json) {
    try {
      final m = jsonDecode(json);
      return m is Map<String, dynamic> ? m : null;
    } catch (_) {
      return null;
    }
  }

  void _out(String json) {
    final m = _said(json);
    if (m == null || _closed) return;
    final s = _screen;
    if (s != null) return s(m);
    if (_early.length < 500) _early.add(m);
  }

  @override
  Future<void> send(Map<String, Object?> msg,
      {void Function(Map<String, dynamic> msg)? onMessage}) async {
    if (_closed) return;
    try {
      await _link.send(msg,
          most: ModuleProcess.typedPatience,
          onOut: onMessage == null
              ? null
              : (j) {
                  final m = _said(j);
                  if (m != null && !_closed) onMessage(m);
                });
    } on ModuleLost {
      // Said by [onEnd].
    }
  }
}
