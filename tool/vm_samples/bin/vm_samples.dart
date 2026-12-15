// CPU samples of a profile build's main isolate (performance.md 8.34, 8.42).
//
//   flutter build apk --profile ...; adb install -r; open the app
//   adb logcat -d | grep -o "http://127.0.0.1:[0-9]*/[^ ]*"     # the VM service
//   adb forward tcp:14990 tcp:<port>
//   dart run bin/vm_samples.dart ws://127.0.0.1:14990/<token>/ws <seconds>
//
// Prints the share of samples whose stack holds each component, who calls
// the hot functions, the longest stretches the isolate never let go (the
// time nothing could draw) and what filled the two longest, then the
// innermost and outermost frames of ours and the leaves.
import 'dart:async';
import 'package:vm_service/vm_service.dart';
import 'package:vm_service/vm_service_io.dart';

Future<void> main(List<String> a) async {
  final s = await vmServiceConnectUri(a[0]);
  final vm = await s.getVM();
  final iso = vm.isolates!.firstWhere((i) => i.name == 'main', orElse: () => vm.isolates!.first);
  await s.setFlag('profiler', 'true');
  await s.clearCpuSamples(iso.id!);
  final t0 = (await s.getVMTimelineMicros()).timestamp!;
  await Future.delayed(Duration(seconds: int.parse(a[1])));
  final t1 = (await s.getVMTimelineMicros()).timestamp!;
  final cs = await s.getCpuSamples(iso.id!, t0, t1 - t0);
  final fns = cs.functions!;
  String name(int i) {
    final f = fns[i].function;
    if (f is FuncRef) {
      final owner = f.owner;
      final o = owner is ClassRef ? '${owner.name}.' : '';
      final lib = (f.location?.script?.uri ?? '');
      return '$o${f.name} ${lib.split('/').skip(2).join('/')}';
    }
    if (f is NativeFunction) return 'native ${f.name}';
    return '$f';
  }
  bool ours(String n) => RegExp(r'(xprs|core/|mtproto|services/|wapp/|boot/)').hasMatch(n) && !n.contains('dart:');
  final leaf = <String, int>{}, mine = <String, int>{}, outer = <String, int>{};
  final samples = cs.samples!;
  for (final x in samples) {
    final st = x.stack!;
    if (st.isEmpty) continue;
    leaf.update(name(st.first), (v) => v + 1, ifAbsent: () => 1);
    final names = st.map(name).toList();
    final m = names.firstWhere(ours, orElse: () => '(none)');
    mine.update(m, (v) => v + 1, ifAbsent: () => 1);
    final o = names.lastWhere(ours, orElse: () => '(none)');
    outer.update(o, (v) => v + 1, ifAbsent: () => 1);
  }
  void top(String t, Map<String, int> m) {
    print('== $t (of ${samples.length})');
    final e = m.entries.toList()..sort((a, b) => b.value - a.value);
    for (final x in e.take(8)) print('${(100 * x.value / samples.length).toStringAsFixed(1)}%  ${x.key}');
  }
  for (final k in ['telegram', 'mtproto', 'MtSession', 'TgAccount', 'wasm', 'WappEngine', 'rns_lan', 'rns_transport', 'XprsCrypto', 'notification', 'station_avatar']) {
    var n = 0;
    for (final x in samples) {
      if (x.stack!.any((i) => name(i).contains(k))) n++;
    }
    print('stack has $k: ${(100 * n / samples.length).toStringAsFixed(1)}%');
  }
  for (final k in ['XprsCrypto.sign', 'XprsCrypto.verify', 'RnsLanInterface.send', 'RnsService._onInbound', 'XprsOutbox.noteKept']) {
    final chains = <String, int>{};
    for (final x in samples) {
      final names = x.stack!.map(name).toList();
      final i = names.indexWhere((n) => n.startsWith(k));
      if (i < 0) continue;
      final up = names.skip(i + 1).where(ours).take(4).map((n) => n.split(' ').first).join(' < ');
      chains.update(up, (v) => v + 1, ifAbsent: () => 1);
    }
    top('callers of $k', chains);
  }
  {
    final ts = [for (final x in samples) x.timestamp!]..sort();
    final gaps = [for (var i = 1; i < ts.length; i++) ts[i] - ts[i - 1]]..sort();
    final period = gaps.isEmpty ? 1 : gaps[gaps.length ~/ 2];
    final runs = <int>[];
    var start = ts.isEmpty ? 0 : ts.first;
    for (var i = 1; i < ts.length; i++) {
      if (ts[i] - ts[i - 1] > 3 * period) {
        runs.add(ts[i - 1] - start);
        start = ts[i];
      }
    }
    // What the two longest stretches were doing.
    final spans = <(int, int)>[];
    {
      var st = ts.isEmpty ? 0 : ts.first;
      for (var i = 1; i <= ts.length; i++) {
        if (i == ts.length || ts[i] - ts[i - 1] > 3 * period) {
          spans.add((st, ts[i - 1]));
          if (i < ts.length) st = ts[i];
        }
      }
      spans.sort((a, b) => (b.$2 - b.$1) - (a.$2 - a.$1));
    }
    for (final sp in spans.take(2)) {
      final chains = <String, int>{};
      var n = 0;
      for (final x in samples) {
        if (x.timestamp! < sp.$1 || x.timestamp! > sp.$2) continue;
        n++;
        final names = x.stack!.map(name).where(ours).map((e) => e.split(' ').first).toList();
        final k = names.reversed.take(5).join(' > ') + '  ||  ' + names.take(4).join(' < ');
        chains.update(k, (v) => v + 1, ifAbsent: () => 1);
      }
      print('-- stretch ${(sp.$2 - sp.$1) ~/ 1000}ms, $n samples');
      final lf = <String, int>{};
      for (final x in samples) {
        if (x.timestamp! < sp.$1 || x.timestamp! > sp.$2) continue;
        final st = x.stack!.map(name).toList();
        // the first frame of a package (not dart:) from the leaf up
        final pk = st.take(12).map((e) => e.split(' ').first + ' ' + (e.split(' ').length > 1 ? e.split(' ')[1].split('/').first : '')).take(3).join(' < ');
        lf.update(pk, (v) => v + 1, ifAbsent: () => 1);
      }
      final le = lf.entries.toList()..sort((a, b) => b.value - a.value);
      for (final x in le.take(10)) print('  leaf ${x.value}  ${x.key}');
      final e = chains.entries.toList()..sort((a, b) => b.value - a.value);
      for (final x in e.take(6)) print('  ${x.value}  ${x.key}');
    }
    runs.sort();
    final r = runs.reversed.take(8).map((u) => '${u ~/ 1000}ms').join(' ');
    print('sample period ${period}us; longest busy stretches: $r');
    print('stretches over 100 ms: ${runs.where((u) => u > 100000).length}, over 500 ms: ${runs.where((u) => u > 500000).length}');
  }
  top('innermost frame of ours', mine);
  top('outermost frame of ours', outer);
  top('leaf', leaf);
  await s.dispose();
}
