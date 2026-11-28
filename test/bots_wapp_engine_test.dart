/*
 * The Bots wapp as a phone runs it: the real app.wasm in the real engine,
 * speaking to the real core through hal_bots and hal_bot_say, woken by the
 * real event broker. Only the air is a list, and the bot store is in memory.
 *
 * A person creates a bot, teaches it a word, starts it, and writes to it:
 * "/" gets the menu, "hello" gets "hello world", and a signed command gets a
 * signed-for result.
 *
 * Needs the WASM runtime's native library, so it is skipped without it:
 *
 *   WASM_RUN_DART_DYNAMIC_LIBRARY=build/linux/arm64/release/bundle/lib/libwasm_run_dart.so \
 *   flutter test test/bots_wapp_engine_test.dart
 */
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hex/hex.dart';
import 'package:xprs/services/xprs/xprs_packet.dart';
import 'package:xprs/services/xprs/xprs_sig.dart';
import 'package:xprs/services/xprs/xprs_vocab.dart';
import 'package:xprs/util/nostr_crypto.dart';
import 'package:xprs/wapp/hal_permissions.dart';
import 'package:xprs/wapp/wapp_engine.dart';
import 'package:xprs_core/src/services/xprs/xprs_bots.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final wasm = File('../apps/bots/app.wasm');
  final ready =
      Platform.environment['WASM_RUN_DART_DYNAMIC_LIBRARY'] != null &&
          wasm.existsSync();
  const skip = 'needs WASM_RUN_DART_DYNAMIC_LIBRARY and ../apps/bots/app.wasm';

  test('create a bot, teach it, start it, and talk to it', () async {
    final bots = XprsBots.instance;
    Map<String, dynamic>? stored;
    final aired = <XprsPacket>[];
    // The person who owns the phone, with a key of their own.
    final me = NostrCrypto.generateKeyPair();
    var myKey = BigInt.zero;
    for (final b in HEX.decode(me.privateKeyHex)) {
      myKey = (myKey << 8) | BigInt.from(b);
    }
    final myPub = Uint8List.fromList(
        HEX.decode(NostrCrypto.derivePublicKey(me.privateKeyHex)));
    bots
      ..resetForTest()
      ..read = (() async => stored)
      ..write = ((d) async => stored = jsonDecode(jsonEncode(d)))
      ..air = ((w) async => aired.add(XprsPacket.parse(w)!))
      ..keyOf = ((c) => c == 'X1OWNR' ? myPub : null)
      ..owners = (() => ['X1OWNR'])
      ..holds = null
      ..handTo = null
      ..receiptHolders = null
      ..bind = null
      ..lx = null;
    addTearDown(bots.resetForTest);

    final engine = WappEngine(headless: true)
      ..setAppId('bots')
      ..grantedPermissions = const {
        HalPermission.bots,
        HalPermission.people,
        HalPermission.spool,
      };
    addTearDown(engine.dispose);
    await engine.load(wasm.readAsBytesSync());
    engine.init();

    Future<void> settle() async {
      // create/update/remove are asynchronous in the core, and their
      // `core.bots` event calls the engine back.
      for (var i = 0; i < 6; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    void command(Map<String, dynamic> m) {
      engine.sendMessage(jsonEncode(m));
      engine.handleEvent();
    }

    // New bot: the wapp asks the core; the core creates the key.
    command({'command': 'new_bot'});
    await settle();
    final bot = bots.all.single;
    expect(bot.callsign, startsWith('X2'));
    expect(bot.runner, 'bots', reason: 'it belongs to the wapp that asked');
    expect(bot.on, isFalse);

    // Teach it and start it, as the Bot page does.
    command({
      'command': 'b_save',
      'fields': {
        'b_nick': 'Hello',
        'b_about': 'Says hello world',
        'b_rules': 'hello = hello world\nforecast = Rain from 16:00',
        'b_hello': '',
        'b_ai': false,
        'b_prompt': '',
        'b_allow': 'owner',
        'b_list': '',
      },
    });
    await settle();
    expect(bots.all.single.nick, 'Hello');
    command({'command': 'b_start'});
    await settle();
    expect(bots.runs(bot.callsign), isTrue);
    final id = aired.firstWhere((p) => p.type == 'identity');
    expect(id['nick'], 'Hello', reason: 'it announced itself, by name');
    aired.clear();

    XprsPacket from(String wire) => xprsSign(XprsPacket.parse(wire)!, myKey);
    final ts = xprsNowTs();

    // "/" in a chat: the menu, as slash words.
    bots.offer(from('t:message f:X1OWNR d:${bot.callsign} ts:$ts m:/'),
        bearer: 'lan');
    await settle();
    final menu = aired.firstWhere((p) => p.type == 'message');
    expect(menu['f'], bot.callsign);
    expect(menu['d'], 'X1OWNR');
    expect(menu['m'], 'I know: /hello /forecast /help');
    expect(aired.any((p) => p.type == 'receipt' && p['s'] == 'read'), isTrue,
        reason: 'the bot acknowledged what it read');
    aired.clear();

    // hello -> hello world.
    final hello = from('t:message f:X1OWNR d:${bot.callsign} ts:$ts m:hello');
    bots.offer(hello, bearer: 'lan');
    await settle();
    final world = aired.firstWhere((p) => p.type == 'message');
    expect(world['m'], 'hello world');
    expect(world['r'], isNotNull, reason: 'a reply to my message');
    aired.clear();

    // A command (11): signed by the owner, answered with a result.
    bots.offer(
        from('t:command f:X1OWNR d:${bot.callsign} ts:$ts cmd:forecast'),
        bearer: 'lan');
    await settle();
    final result = aired.singleWhere((p) => p.type == 'result');
    expect(result['code'], '200');
    expect(result['m'], 'Rain from 16:00');

    // Somebody else's command is refused by the core, and never reaches
    // the wapp.
    aired.clear();
    final other = NostrCrypto.generateKeyPair();
    var otherKey = BigInt.zero;
    for (final b in HEX.decode(other.privateKeyHex)) {
      otherKey = (otherKey << 8) | BigInt.from(b);
    }
    bots.keyOf = (c) => c == 'X1OWNR'
        ? myPub
        : Uint8List.fromList(
            HEX.decode(NostrCrypto.derivePublicKey(other.privateKeyHex)));
    bots.offer(
        xprsSign(
            XprsPacket.parse(
                't:command f:X1ELSE d:${bot.callsign} ts:$ts cmd:forecast')!,
            otherKey),
        bearer: 'lan');
    await settle();
    expect(aired.single['code'], '403');
  }, skip: ready ? false : skip);
}
