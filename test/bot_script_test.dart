/*
 * A bot's script, end to end in one process: the template script
 * (apps/bots/template.c, including apps/sdk/bot.h) compiled by the BUNDLED
 * compiler as a phone compiles it, run by BotRunner in its own engine
 * against the real core (XprsBots), with its own database. Only the air is
 * a list.
 *
 * Needs the WASM runtime's native library and the apps checkout, so it is
 * skipped without them:
 *
 *   WASM_RUN_DART_DYNAMIC_LIBRARY=build/linux/arm64/release/bundle/lib/libwasm_run_dart.so \
 *   flutter test test/bot_script_test.dart
 */
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hex/hex.dart';
import 'package:xprs/editor/wapp_compiler_backend_io.dart';
import 'package:xprs/services/xprs/xprs_packet.dart';
import 'package:xprs/services/xprs/xprs_sig.dart';
import 'package:xprs/services/xprs/xprs_vocab.dart';
import 'package:xprs/util/nostr_crypto.dart';
import 'package:xprs/wapp/bot_runner.dart';
import 'package:xprs_core/src/profile/storage_paths.dart'
    show wappPackageStorage;
import 'package:xprs_core/src/services/xprs/xprs_bot_archive.dart';
import 'package:xprs_core/src/services/xprs/xprs_bots.dart';
import 'package:xprs_core/src/storage/store_db.dart' show openStoreDb;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final template = File('../apps/bots/t_hello.c');
  final ready =
      Platform.environment['WASM_RUN_DART_DYNAMIC_LIBRARY'] != null &&
          template.existsSync();
  const skip = 'needs WASM_RUN_DART_DYNAMIC_LIBRARY and ../apps';

  test('the template builds on the device and answers as the bot', () async {
    final root = await Directory.systemTemp.createTemp('bot-script-');
    addTearDown(() => root.delete(recursive: true));
    final bots = XprsBots.instance;
    final runner = BotRunner.instance;
    final aired = <XprsPacket>[];
    final me = NostrCrypto.generateKeyPair();
    var myKey = BigInt.zero;
    for (final b in HEX.decode(me.privateKeyHex)) {
      myKey = (myKey << 8) | BigInt.from(b);
    }
    final myPub = Uint8List.fromList(
        HEX.decode(NostrCrypto.derivePublicKey(me.privateKeyHex)));
    // Every bot is its archive, bots/bot_<CALL>.zx, under this folder.
    XprsBotArchive.root = () => wappPackageStorage(root.path);
    bots
      ..resetForTest()
      ..air = ((w) async => aired.add(XprsPacket.parse(w)!))
      ..keyOf = ((c) => c == 'X1OWNR' ? myPub : null)
      ..owners = (() => ['X1OWNR'])
      ..holds = null
      ..handTo = null
      ..receiptHolders = null
      ..bind = null
      ..lx = null;
    runner
      ..dirOf = ((c) => wappPackageStorage('${root.path}/build/$c'))
      ..compile = ((src, dir) => const BundledCompilerBackend()
          .compile(source: src, pkg: dir, workStorage: dir));
    addTearDown(() async {
      await runner.stopAll();
      bots.resetForTest();
      XprsBotArchive.closeAll();
    });

    Future<void> settle([int n = 10]) async {
      for (var i = 0; i < n; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    final bot = (await bots.create(nick: 'Script', runner: 'bots'))!;
    await bots.update(bot.callsign, on: true);
    await runner.start();
    aired.clear();

    // Build the template, as the Script screen's hammer does.
    await runner.build(bot.callsign, template.readAsStringSync());
    await settle();
    var use = runner.usageOf(bot.callsign);
    expect(use['script'], isTrue, reason: '${use['lastBuild']} ${use['log']}');
    expect(use['uses'], ['web', 'database'],
        reason: 'read from the module: it fetches pages and keeps a database');
    expect(use['approved'], isFalse);
    expect(use['running'], isFalse, reason: 'nothing runs before its owner allows it');

    XprsPacket from(String wire) => xprsSign(XprsPacket.parse(wire)!, myKey);
    final ts = xprsNowTs();

    // Written to while it waits: held, not lost, and answered once it runs.
    bots.offer(from('t:message f:X1OWNR d:${bot.callsign} ts:$ts m:early'),
        bearer: 'lan');
    await settle();
    expect(aired.where((p) => p.type == 'message'), isEmpty);

    await runner.approve(bot.callsign);
    await settle(30);
    final early = aired.lastWhere((p) => p.type == 'message');
    expect(early['m'], 'hello world, nice to meet you',
        reason: 'the message that came before it ran is answered when it runs');
    use = runner.usageOf(bot.callsign);
    expect(use['approved'], isTrue);
    expect(use['running'], isTrue);
    expect((use['log'] as List).join('\n'), contains('started'),
        reason: 'setup() ran and logged');

    bots.offer(from('t:message f:X1OWNR d:${bot.callsign} ts:$ts m:hello'),
        bearer: 'lan');
    await settle();
    final first = aired.lastWhere((p) => p.type == 'message');
    expect(first['m'], 'hello world, you again');
    expect(first['f'], bot.callsign);

    bots.offer(from('t:message f:X1OWNR d:${bot.callsign} ts:$ts m:again'),
        bearer: 'lan');
    await settle();
    expect(aired.lastWhere((p) => p.type == 'message')['m'],
        'hello world, you again',
        reason: "the bot's own database counted the first message");

    // A bot is one archive: bot_<CALL>.zx carried alone to another place
    // is the same bot there, with its key, its script, its figures, its
    // owner's yes and its database. Nothing else of it is anywhere.
    await runner.stopAll();
    final file = '${root.path}/bots/${XprsBotArchive.fileNameOf(bot.callsign)}';
    expect(
        Directory(root.path).listSync(recursive: true).whereType<File>().map(
            (f) => f.path.substring(root.path.length + 1)).where(
            (p) => !p.startsWith('build/') && !p.endsWith('.zx-lock')),
        ['bots/${XprsBotArchive.fileNameOf(bot.callsign)}'],
        reason: 'the archive is all there is of the bot');
    final moved = await Directory.systemTemp.createTemp('bot-moved-');
    addTearDown(() => moved.delete(recursive: true));
    Directory('${moved.path}/bots').createSync();
    File(file).copySync('${moved.path}/bots/${XprsBotArchive.fileNameOf(bot.callsign)}');
    XprsBotArchive.root = () => wappPackageStorage(moved.path);
    runner.dirOf = (c) => wappPackageStorage('${moved.path}/build/$c');
    bots.resetForTest();
    await bots.ensure();
    expect(bots.bot(bot.callsign)?.npub, bot.npub, reason: 'its key came in the file');
    expect(bots.bot(bot.callsign)?.on, isTrue);
    await runner.start();
    await settle(30);
    use = runner.usageOf(bot.callsign);
    expect(use['script'], isTrue, reason: 'its module came in the file');
    expect(use['in'], 3, reason: 'its figures came in the file');
    expect(use['approved'], isTrue, reason: "its owner's yes came in the file");
    expect(use['running'], isTrue);
    bots.offer(from('t:message f:X1OWNR d:${bot.callsign} ts:$ts m:moved'),
        bearer: 'lan');
    await settle();
    expect(aired.lastWhere((p) => p.type == 'message')['m'],
        'hello world, you again',
        reason: 'its database came in the file');

    bots.offer(
        from('t:command f:X1OWNR d:${bot.callsign} ts:$ts cmd:hello'),
        bearer: 'lan');
    await settle();
    final res = aired.lastWhere((p) => p.type == 'result');
    expect(res['code'], '200');
    expect(res['m'], 'hello world');

    final after = runner.usageOf(bot.callsign);
    expect(after['in'], 5);
    expect(after['out'], 5);
    // Counted by the runner as they arrive, whether the Bots wapp is open
    // or not: today, who wrote, and the last ones (a command as /word).
    expect(after['inToday'], 5);
    expect(after['peopleToday'], ['X1OWNR']);
    final recent = (after['recent'] as List).cast<Map>();
    expect(recent.map((r) => r['text']), ['/hello', 'moved', 'again', 'hello', 'early']);
    expect(recent.first['from'], 'X1OWNR');
    expect(after['errors'], 0);

    // A script that does not build says why, and the bot keeps its old one.
    await runner.build(bot.callsign, 'void setup(void) { nope }');
    await settle();
    expect(runner.usageOf(bot.callsign)['lastBuild'], 'failed');
    expect(runner.usageOf(bot.callsign)['running'], isTrue);

    // A loop that never ends: stopped by its fuel, said in words the owner
    // reads, and the app goes on (this test would hang here without it).
    await runner.build(bot.callsign, '''
#include "../sdk/bot.h"
void setup(void) { }
void on_message(msg_t *m) { volatile unsigned x = 0; (void)m; for (;;) x++; }
void on_command(cmd_t *c) { (void)c; }
void every_minute(void) { }
void on_stop(void) { }
''');
    await settle(30);
    expect(runner.usageOf(bot.callsign)['running'], isTrue,
        reason: '${runner.usageOf(bot.callsign)['log']}');
    for (var i = 0; i < 3; i++) {
      bots.offer(from('t:message f:X1OWNR d:${bot.callsign} ts:$ts m:loop$i'),
          bearer: 'lan');
      await settle(30);
    }
    final looped = runner.usageOf(bot.callsign);
    expect(looped['errors'], 3, reason: '${looped['log']}');
    expect(looped['lastError'], startsWith('Runtime error'));
    expect(looped['lastError'], contains('ran too long'));
    expect((looped['log'] as List).join('\n'),
        contains('stopped: 3 errors within a minute'));
    expect(bots.bot(bot.callsign)!.on, isFalse,
        reason: 'three errors in a minute switch it off');
  }, skip: ready ? false : skip, timeout: const Timeout(Duration(minutes: 4)));

  test('a bot of v1.15.8 keeps its script, its figures and its database', () async {
    final root = await Directory.systemTemp.createTemp('bot-folder-');
    addTearDown(() => root.delete(recursive: true));
    final bots = XprsBots.instance;
    final runner = BotRunner.instance;
    final aired = <XprsPacket>[];
    final me = NostrCrypto.generateKeyPair();
    var myKey = BigInt.zero;
    for (final b in HEX.decode(me.privateKeyHex)) {
      myKey = (myKey << 8) | BigInt.from(b);
    }
    final myPub = Uint8List.fromList(
        HEX.decode(NostrCrypto.derivePublicKey(me.privateKeyHex)));
    XprsBotArchive.root = () => wappPackageStorage(root.path);
    bots
      ..resetForTest()
      ..air = ((w) async => aired.add(XprsPacket.parse(w)!))
      ..keyOf = ((c) => c == 'X1OWNR' ? myPub : null)
      ..owners = (() => ['X1OWNR'])
      ..holds = null
      ..handTo = null
      ..receiptHolders = null
      ..bind = null
      ..lx = null;
    runner
      ..dirOf = ((c) => wappPackageStorage('${root.path}/build/$c'))
      ..folderOf = ((c) => Directory('${root.path}/old/$c').existsSync()
          ? wappPackageStorage('${root.path}/old/$c')
          : null);
    addTearDown(() async {
      await runner.stopAll();
      bots.resetForTest();
      XprsBotArchive.closeAll();
    });
    Future<void> settle([int n = 10]) async {
      for (var i = 0; i < n; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    // The bot as v1.15.8 left it: a folder with its script, its module,
    // its owner's yes, its figures, a file it wrote and its database.
    final bot = (await bots.create(nick: 'Old', runner: 'bots'))!;
    await bots.update(bot.callsign, on: true);
    final old = wappPackageStorage('${root.path}/old/${bot.callsign}');
    final source = template.readAsStringSync();
    final res = await const BundledCompilerBackend().compile(
        source: source,
        pkg: wappPackageStorage('${root.path}/b0'),
        workStorage: wappPackageStorage('${root.path}/b0'));
    expect(res.ok, isTrue, reason: res.stderr);
    final uses = botUses(res.wasmBytes!, source);
    await old.writeString('script.c', source);
    await old.writeBytes('script.wasm', res.wasmBytes!);
    await old.writeJson('uses.json', {'uses': uses});
    await old.writeJson('approved.json', {'uses': uses});
    await old.writeJson('usage.json', {
      'in': 141, 'out': 141, 'people': ['X1OWNR', 'X1ANA0'],
      'log': ['12:00 started'],
    });
    await old.writeString('kv.json', '{"count":"7"}');
    final db = openStoreDb('${root.path}/old/${bot.callsign}/bot.zx');
    db.execute('create table seen(who text primary key, n integer)');
    db.execute("insert into seen values ('X1OWNR', 4)");
    db.dispose();

    await runner.start();
    await settle(30);
    expect(Directory('${root.path}/old/${bot.callsign}').existsSync(), isFalse,
        reason: 'the folder is gone once moved');
    final a = XprsBotArchive.of(bot.callsign)!;
    expect(a.text('source'), source);
    expect(await a.files.readString('kv.json'), '{"count":"7"}');
    final use = runner.usageOf(bot.callsign);
    expect(use['script'], isTrue);
    expect(use['approved'], isTrue);
    expect(use['in'], 141);
    expect(use['running'], isTrue, reason: '${use['log']}');

    final ts = xprsNowTs();
    bots.offer(
        xprsSign(XprsPacket.parse(
            't:message f:X1OWNR d:${bot.callsign} ts:$ts m:hi')!, myKey),
        bearer: 'lan');
    await settle();
    expect(aired.lastWhere((p) => p.type == 'message')['m'],
        'hello world, you again',
        reason: 'its table came along: it knew X1OWNR');
  }, skip: ready ? false : skip, timeout: const Timeout(Duration(minutes: 4)));

  test('a runtime error reads as what went wrong and where', () {
    expect(
        BotRunner.runtimeError('error while executing at wasm backtrace:\n'
            '    0: 0x1a2b - <unknown>!checked\n'
            '    1: 0x1c00 - <unknown>!bot__http_done\n'
            '    2: 0x1d00 - <unknown>!module_handle_event\n\n'
            'Caused by:\n    wasm trap: out of bounds memory access'),
        'Runtime error in checked: out of bounds memory access');
    expect(BotRunner.runtimeError('all fuel consumed by WebAssembly'),
        'Runtime error: ran too long and was stopped (a loop that never ends?)');
  });

  test('every template builds with the on-device compiler', () async {
    final root = await Directory.systemTemp.createTemp('bot-templates-');
    addTearDown(() => root.delete(recursive: true));
    for (final t in ['hello', 'echo', 'watch', 'digest', 'chat', 'guard']) {
      final src = File('../apps/bots/t_$t.c').readAsStringSync();
      final dir = wappPackageStorage('${root.path}/$t');
      final res = await const BundledCompilerBackend()
          .compile(source: src, pkg: dir, workStorage: dir);
      expect(res.ok, isTrue, reason: '$t: ${res.error}\n${res.stderr}');
      final uses = botUses(res.wasmBytes!, src);
      expect(uses, {
        'hello': ['web', 'database'],
        'echo': <String>[],
        'watch': ['web'],
        'digest': ['database'],
        'chat': ['ai'],
        // Reads the groups' posts: its owner is asked first.
        'guard': ['groups'],
      }[t], reason: t);
    }
  }, skip: ready ? false : skip, timeout: const Timeout(Duration(minutes: 4)));

  // The Script screen's Insert examples, all of them in the functions they
  // are meant for, next to the template's own names: what a person drops in
  // builds with the compiler on the phone (gcc passed what this one did not:
  // a helper bot.h had only in the apps checkout).
  test('every Insert example builds with the on-device compiler', () async {
    final root = await Directory.systemTemp.createTemp('bot-snippets-');
    addTearDown(() => root.delete(recursive: true));
    final src = File('../apps/bots/tests/native/snippets_all.c')
        .readAsStringSync()
        .replaceFirst('#include "../../../sdk/bot.h"', '#include "../sdk/bot.h"');
    final dir = wappPackageStorage('${root.path}/snippets');
    final res = await const BundledCompilerBackend()
        .compile(source: src, pkg: dir, workStorage: dir);
    expect(res.ok, isTrue, reason: '${res.error}\n${res.stderr}');
  }, skip: ready ? false : skip, timeout: const Timeout(Duration(minutes: 4)));
}
