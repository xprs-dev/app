// The architecture guard, tested: every rule still catches the shape it was
// written for, the poll rules catch each way a poll has been written here
// (and not the ways that are not polls), and the tree holds no violation the
// baseline does not already list, nor a baseline entry that has been fixed.
//
// This is what makes `flutter test` fail on a new violation, not only the
// pre-commit hook and CI's arch job: a session that never commits through the
// hook still runs the tests.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/arch_guard.dart' as guard;

// A set: the sibling list repeats rules of the app's own (the poll rules, the
// web build), and a rule listed twice would report every sample twice.
final _all = <guard.Rule>{
  ...guard.rules,
  ...guard.siblingRules,
  ...guard.wappRules,
}.toList();

/// The rule ids [src] violates when it sits at [path].
List<String> _hits(String path, String src) => guard
    .checkLines(path, src.split('\n'), _all)
    .map((h) => h.rule)
    .toSet()
    .toList();

void main() {
  group('every rule catches the shape it was written for', () {
    // One known violation per rule id, at a path the rule applies to.
    const samples = <String, (String, String)>{
      'no-native-import-outside-io-file': (
        'lib/services/x.dart',
        "import 'dart:io';",
      ),
      'no-sqlite': ('lib/services/x.dart', "import 'package:sqlite3/sqlite3.dart';"),
      'no-zx-internals': ('lib/services/x.dart', "import 'package:zx/src/db.dart';"),
      'one-packet-codec': (
        'lib/services/x.dart',
        "final w = 't:command f:\$me d:\$x cmd:history';",
      ),
      'no-blocking-io-on-ui': ('lib/ui/x.dart', 'final s = f.readAsStringSync();'),
      'one-receive-door': ('lib/services/x.dart', 'XprsIngest.heard(p);'),
      'no-platform-channel-off-main': (
        'lib/services/x.dart',
        'BackgroundIsolateBinaryMessenger.ensureInitialized(t);',
      ),
      'telegram-client-off-main': (
        'lib/services/bridges/telegram/xprs_telegram.dart',
        'final a = TgAccount(c, state: saved);',
      ),
      'no-transport-in-wapp-layer': (
        'lib/wapp/x.dart',
        "import '../services/mesh/mesh_courier.dart';",
      ),
      'no-app-logic-in-core': ('lib/services/x.dart', "if (wappId == 'social') {}"),
      'core-imports-ui': ('lib/services/x.dart', "import '../wapp/wapp_page.dart';"),
      'no-wapp-special-case-in-host': (
        'lib/wapp/x.dart',
        "if (_wappName == 'social') {}",
      ),
      'no-tile-server': (
        'lib/wapp/x.dart',
        "const u = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';",
      ),
      'no-core-calls-from-screen': (
        'lib/ui/x.dart',
        'RnsService.instance.publishNote(t);',
      ),
      'hal-budget': (
        'lib/wapp/functionality_registry.dart',
        "EndpointDef('hal_rns_has_path', 1),",
      ),
      'no-page-fetch-to-count': (
        'lib/services/x.dart',
        "final n = db.select('SELECT 1 FROM t').length;",
      ),
      'no-whole-file-read': ('lib/services/x.dart', 'final b = f.readAsBytesSync();'),
      'reticulum-is-the-internet-path': (
        'lib/services/x.dart',
        'final i = RnsBleInterface(radio: r, onPacket: f);',
      ),
      'no-sub-minute-poll': (
        'lib/services/x.dart',
        'Timer.periodic(const Duration(seconds: 5), (_) => tick());',
      ),
      'no-sub-minute-interval-constant': (
        'lib/services/x.dart',
        'static const Duration _pollEvery = Duration(seconds: 5);',
      ),
      'no-sleep-loop-poll': (
        'lib/services/x.dart',
        'while (true) {\n  await Future.delayed(const Duration(milliseconds: 200));\n}',
      ),
      'no-content-in-log': (
        'lib/services/x.dart',
        'LogService.instance.add(ev.content);',
      ),
      'no-store-work-in-ui-layer': (
        'lib/ui/x.dart',
        "db.execute('DELETE FROM t WHERE k = ?', [k]);",
      ),
      'no-scan-for-one-row': (
        'lib/services/x.dart',
        'for (final r in archive.recent(limit: 500)) {}',
      ),
      'no-unbounded-select': (
        'lib/services/x.dart',
        "final rows = db.select('SELECT * FROM t');",
      ),
      'no-raw-ui-string': ('lib/launcher/x.dart', "Text('Hello there')"),
      'no-transport-logic-in-wapps-repo': ('chat/main.c', 'bh_arm(peer);'),
      'one-packet-codec-wapp': (
        'devices/wire.c',
        'snprintf(w, n, "t:command f:%s d:%s", me, st);',
      ),
    };

    test('a sample exists for every rule', () {
      expect(samples.keys.toSet(), _all.map((r) => r.id).toSet());
    });

    for (final e in samples.entries) {
      test(e.key, () {
        expect(_hits(e.value.$1, e.value.$2), contains(e.key));
      });
    }
  });

  group('the Telegram client lives only on its worker', () {
    const engine = 'lib/services/bridges/telegram/telegram_engine.dart';
    const bridge = 'lib/services/bridges/telegram/xprs_telegram.dart';
    test('made in the engine, nowhere else', () {
      expect(_hits(engine, 'final a = TgAccount(c, state: saved);'), isEmpty);
      expect(_hits(bridge, 'TgClient? _c;'), contains('telegram-client-off-main'));
      expect(_hits(bridge, 'await TgAuth(a.c).logOut();'),
          contains('telegram-client-off-main'));
    });
    test('the engine is imported by the worker entry only', () {
      const imp = "import 'telegram_engine.dart';";
      expect(_hits('lib/services/bridges/telegram/telegram_worker_io.dart', imp),
          isEmpty);
      expect(_hits(bridge, imp), contains('telegram-client-off-main'));
    });
  });

  group('a packet is built and read only by the codec', () {
    const path = 'lib/services/x.dart';
    const bad = <String, String>{
      'a glued wire': "final w = 't:message f:\$me ts:\$ts';",
      'a field glued on': "line += ' d:\$dest';",
      'the words glued on': "final w = head + ' m:\$text';",
      'a hand split': "final head = wire.split(' m:').first;",
      'a hand search': "final i = wire.indexOf(' sig:');",
      'a StringBuffer wire': "final b = StringBuffer('t:file f:\$me');",
    };
    for (final e in bad.entries) {
      test(e.key, () => expect(_hits(path, e.value), contains('one-packet-codec')));
    }
    const good = <String, String>{
      'the codec': "XprsPacket.of({'t': 'message', 'f': me, 'm': text}).encode()",
      'a read': "final r = XprsPacket.parse(wire)?['r'];",
      'a sentence': "Text(tr('chat.sent'))",
    };
    for (final e in good.entries) {
      test('not: ${e.key}',
          () => expect(_hits(path, e.value), isNot(contains('one-packet-codec'))));
    }
  });

  group('a poll is caught however it is written', () {
    const path = 'lib/launcher/x.dart';
    const polls = <String, String>{
      'a literal, the formatter splitting it over lines': '''
_t = Timer.periodic(
  const Duration(
    seconds: 5,
  ), (_) => _sample());''',
      'milliseconds': 'Timer.periodic(Duration(milliseconds: 400), (t) {});',
      'a variable interval': 'Timer.periodic(Duration(milliseconds: ms), (_) {});',
      'Stream.periodic': 'Stream.periodic(const Duration(seconds: 1)).listen(f);',
      'the interval passed by name': '''
static const Duration _every = Duration(seconds: 5);
void start() {
  _timer = Timer.periodic(_every, (_) => _sample());
}''',
      'the name split from the call by the formatter': '''
const Duration _scanEvery = Duration(milliseconds: 500);
void init() {
  _scan ??= Timer.periodic(
      _scanEvery, (_) => _kick());
}''',
      'a sleep in a while loop': '''
Future<void> wait() async {
  while (DateTime.now().difference(t0) < wait) {
    await Future.delayed(const Duration(milliseconds: 200));
    if (done) return;
  }
}''',
      'a sleep in a for loop': '''
for (var i = 0; i < 20; i++) {
  if (ready) break;
  await Future.delayed(const Duration(seconds: 1));
}''',
      'a sleep in a do loop': '''
do {
  await Future.delayed(const Duration(milliseconds: 600));
} while (!found());''',
      'Future<void>.delayed with the interval by name': '''
for (var i = 0; i < maxPolls && !have; i++) {
  await Future<void>.delayed(pollInterval);
  have = hasPathForDest?.call(destHash) ?? false;
}''',
      'a sleep nested in an if inside the loop': '''
while (DateTime.now().isBefore(deadline)) {
  if (!t.hasPath(dest)) {
    await Future<void>.delayed(const Duration(milliseconds: 400));
  }
}''',
      'a sleep far down a long loop body': '''
while (running) {
  a();
  b();
  c();
  d();
  e();
  f();
  g();
  h();
  i();
  j();
  k();
  l();
  m();
  await Future<void>.delayed(const Duration(milliseconds: 20));
}''',
      'a lookup retried until it lands': '''
var tries = 0;
Timer.periodic(const Duration(milliseconds: 600), (t) {
  final row = archive.byMid(mid);
  if (row != null || ++tries >= 20) t.cancel();
});''',
    };
    for (final e in polls.entries) {
      test(e.key, () {
        final hits = _hits(path, e.value);
        expect(
            hits.any((r) => r == 'no-sub-minute-poll' || r == 'no-sleep-loop-poll'),
            isTrue,
            reason: 'got $hits');
      });
    }
  });

  group('what is not a poll is left alone', () {
    const path = 'lib/launcher/x.dart';
    const fine = <String, String>{
      'a minute or slower': 'Timer.periodic(const Duration(minutes: 1), (_) {});',
      'a named interval of minutes': '''
static const Duration _ageEvery = Duration(minutes: 1);
void start() => _timer = Timer.periodic(_ageEvery, (_) => _sample());''',
      'a one-shot debounce': 'Timer(const Duration(milliseconds: 350), _emit);',
      'a one-shot deadline': '_giveUp = Timer(Duration(seconds: 12), stop);',
      'a single delay outside a loop': '''
Future<void> settle() async {
  await Future.delayed(const Duration(milliseconds: 300));
  apply();
}''',
      'a listener': 'MediaFetch.instance.events.where((e) => e.sha == s).listen(f);',
      'pacing between the items of a list': '''
for (final w in job.wires) {
  await publish(w);
  await Future<void>.delayed(gap);
}''',
      'a retry after a failure, in its catch': '''
for (var attempt = 0; attempt < 8; attempt++) {
  try {
    await s.bind();
    return true;
  } catch (e) {
    await Future<void>.delayed(const Duration(milliseconds: 800));
  }
}''',
      'a pause in a closure built inside a loop': '''
for (var i = 0; i < n; i++) {
  hooks.add((wire) async {
    await Future<void>.delayed(const Duration(milliseconds: 200));
    send(wire);
  });
}''',
      'a yield in a work loop': '''
while (pending.isNotEmpty) {
  work();
  await Future<void>.delayed(Duration.zero);
}''',
      'a single collection window after a loop over clients': '''
for (final c in clients) {
  c.subscribe('p', f);
}
await Future<void>.delayed(_collect2);''',
      'a poll in prose': '// Timer.periodic(const Duration(seconds: 1), ...) was here',
      'an interval named elsewhere, defined as minutes': '''
const Duration cadence = Duration(minutes: 3);
void start() => _timer = Timer.periodic(cadence, (_) => sweep());''',
    };
    for (final e in fine.entries) {
      test(e.key, () {
        final hits = _hits(path, e.value);
        expect(hits.where((r) => r.contains('poll')), isEmpty, reason: 'got $hits');
      });
    }
  });

  test('a named interval is reported once, where it is defined, in the core',
      () {
    const src = '''
static const Duration _tick = Duration(seconds: 3);
void start() => _timer ??= Timer.periodic(_tick, (_) => _drain());''';
    final hits = guard.checkLines('lib/services/x.dart', src.split('\n'), _all);
    expect(hits.map((h) => (h.line, h.rule)),
        [(0, 'no-sub-minute-interval-constant')]);
  });

  test('an arch-ignore with a reason silences one line, without a reason not',
      () {
    const silenced = '''
// arch-ignore: no-sub-minute-poll a frame clock for an on-screen video
Timer.periodic(const Duration(milliseconds: 16), (_) => frame());''';
    const bare = '''
// arch-ignore: no-sub-minute-poll
Timer.periodic(const Duration(milliseconds: 16), (_) => frame());''';
    expect(_hits('lib/wapp/x.dart', silenced), isNot(contains('no-sub-minute-poll')));
    expect(_hits('lib/wapp/x.dart', bare), contains('no-sub-minute-poll'));
  });

  group('the tree', () {
    // Reads every Dart file in this repo, the core, reticulum-dart and the
    // wapps once: a regex pass, a few seconds.
    final tree = guard.scanTree();
    final baseline = guard.readBaseline();

    test('holds no violation the baseline does not list', () {
      final fresh = [
        for (final k in tree.keys)
          if (!baseline.contains(k)) tree.detail[k] ?? k,
      ];
      expect(fresh, isEmpty,
          reason: 'New architecture violations (docs/architecture.md §5, '
              'docs/performance.md §8). Fix them; do not baseline them.');
    });

    test('lists nothing in the baseline that has been fixed', () {
      final found = tree.keys.toSet();
      // An entry of a sibling repository that is not checked out here (CI's
      // test job fetches the core and reticulum-dart, not the wapps) is not
      // fixed, it is unseen.
      bool seen(String k) {
        final file = k.split(' :: ').first;
        if (!file.startsWith('../')) return true;
        final repo = file.split('/').take(2).join('/');
        return Directory(repo).existsSync();
      }

      final stale = [
        for (final k in baseline)
          if (!found.contains(k) && seen(k)) k
      ];
      expect(stale, isEmpty,
          reason: 'Fixed, so shrink the baseline: '
              'dart tool/arch_guard.dart --baseline (it may only shrink).');
    });
  });
}
