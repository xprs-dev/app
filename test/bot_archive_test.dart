/*
 * A bot is one archive (XprsBotArchive, core): bots/bot_<CALL>.zx holds its
 * key and gate, its build, its figures, its files and its tables.
 *
 *   flutter test test/bot_archive_test.dart
 */
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xprs_core/src/profile/storage_paths.dart' show wappPackageStorage;
import 'package:xprs_core/src/services/xprs/xprs_bot_archive.dart';
import 'package:xprs_core/src/services/xprs/xprs_bots.dart';

void main() {
  late Directory root;
  final bots = XprsBots.instance;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('bot-archive-');
    XprsBotArchive.root = () => wappPackageStorage(root.path);
    bots
      ..resetForTest()
      ..air = null
      ..bind = null
      ..lx = null
      ..owners = (() => ['X1OWNR']);
  });
  tearDown(() async {
    bots.resetForTest();
    XprsBotArchive.closeAll();
    await root.delete(recursive: true);
  });

  test('a bot made is an archive named after it, its key inside', () async {
    final b = (await bots.create(nick: 'Weather'))!;
    final name = 'bot_${b.callsign}.zx';
    expect(XprsBotArchive.fileNameOf(b.callsign), name);
    expect(File('${root.path}/bots/$name').existsSync(), isTrue);
    final id = XprsBotArchive.of(b.callsign)!.json('identity')!;
    expect(id['callsign'], b.callsign);
    expect(id['npub'], b.npub);
    expect(id['nsec'], startsWith('nsec1'), reason: 'the private key is in it');
    expect(id['nick'], 'Weather');

    await bots.update(b.callsign, about: 'Says the weather', on: true);
    bots.resetForTest();
    XprsBotArchive.closeAll();
    await bots.ensure();
    final again = bots.bot(b.callsign)!;
    expect(again.npub, b.npub, reason: 'read back from its archive');
    expect(again.about, 'Says the weather');
    expect(again.on, isTrue);
    expect(bots.scalarFor(b.callsign), isNotNull, reason: 'it can sign again');
  });

  test('its files, its build and its tables are in the same archive', () async {
    final b = (await bots.create())!;
    final a = XprsBotArchive.of(b.callsign)!;
    a.putBuild('void setup(void) {}', Uint8List.fromList([0, 0x61, 0x73, 0x6d]), ['web']);
    await a.files.writeString('kv.json', '{"count":"7"}');
    await a.files.writeString('out/report.txt', 'rain at 3');
    a.db.execute('CREATE TABLE seen (who TEXT)');
    a.db.execute("INSERT INTO seen VALUES ('X1ANA0')");
    XprsBotArchive.closeAll();

    expect(Directory('${root.path}/bots').listSync().map((e) => e.uri.pathSegments.last)
        .where((n) => !n.endsWith('.zx-lock')), ['bot_${b.callsign}.zx']);
    final back = XprsBotArchive.of(b.callsign)!;
    expect(back.hasModule, isTrue);
    expect(back.text('source'), 'void setup(void) {}');
    expect(back.uses, ['web']);
    expect(await back.files.readString('kv.json'), '{"count":"7"}');
    expect(await back.files.readString('out/report.txt'), 'rain at 3');
    expect((await back.files.listDirectory('out')).single.name, 'report.txt');
    expect(back.db.select('SELECT who FROM seen').first['who'], 'X1ANA0');
  });

  test("the script's SQL never reaches the host's part (its key is there)", () {
    expect(XprsBotArchive.touchesHost('SELECT value FROM xprs_bot'), isTrue);
    expect(XprsBotArchive.touchesHost('select * from "XPRS_BOT"'), isTrue);
    expect(XprsBotArchive.touchesHost('SELECT * FROM seen'), isFalse);
    expect(XprsBotArchive.readableKeys.contains('identity'), isFalse);
    expect(XprsBotArchive.ownerKeys, {'draft', 'who'});
  });

  test('a bot removed takes its archive with it', () async {
    final b = (await bots.create())!;
    final keep = (await bots.create())!;
    await bots.remove(b.callsign);
    expect(File('${root.path}/bots/bot_${b.callsign}.zx').existsSync(), isFalse);
    expect(await XprsBotArchive.calls(), [keep.callsign]);
  });
}
