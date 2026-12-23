/// Deleting a profile (ProfileService.deleteForever, 2026-12-07): a user in
/// #GLOBAL could not delete a profile at all. It goes with its folder and
/// keys, never the last one, and the one in use loses its folder at the next
/// start (the services still hold its files until then).
///
/// ProfileService persists under $HOME, so this REFUSES to run unless
/// AURORA_TEST_HOME=1 is set with an isolated HOME:
///
///   HOME=$(mktemp -d) AURORA_TEST_HOME=1 flutter test \
///     test/profile_delete_test.dart
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:xprs/profile/profile_service.dart';
import 'package:xprs/profile/storage_paths.dart';

void main() {
  final isolated = Platform.environment['AURORA_TEST_HOME'] == '1';

  test('a profile goes with its folder; never the last; in use goes later',
      () async {
    // The backup waits for the settings.
    SharedPreferences.setMockInitialValues({});
    final service = ProfileService.instance;
    await service.load();
    final root = xprsRootStorage().basePath;

    final a = service.generatePreview(nickname: 'A');
    await service.saveAndActivate(a, encrypt: false);
    final b = service.generatePreview(nickname: 'B');
    await service.saveAndActivate(b, encrypt: false);
    final aDir = Directory('$root/devices/${a.id}/data')
      ..createSync(recursive: true);
    File('${aDir.path}/note.txt').writeAsStringSync('a');

    // Not in use: gone at once, folder included.
    await service.deleteForever(a.id);
    expect(service.profiles.map((p) => p.id), [b.id]);
    expect(Directory('$root/devices/${a.id}').existsSync(), isFalse);

    // The last one is replaced, never deleted.
    await expectLater(service.deleteForever(b.id), throwsStateError);
    expect(service.profiles, hasLength(1));

    // In use: switched away from; its folder is kept for the next start.
    final c = service.generatePreview(nickname: 'C');
    await service.saveAndActivate(c, encrypt: false);
    Directory('$root/devices/${c.id}/data').createSync(recursive: true);
    await service.deleteForever(c.id);
    expect(service.activeProfile!.id, b.id);
    expect(service.profiles.map((p) => p.id), [b.id]);
    expect(Directory('$root/devices/${c.id}').existsSync(), isTrue,
        reason: 'the running services still have its files open');
    final saved = jsonDecode(File('$root/profiles.json').readAsStringSync())
        as Map<String, dynamic>;
    expect(saved['purge'], [c.id]);
    expect(jsonEncode(saved['profiles']), isNot(contains(c.npub)));

    // The backup that survives a reinstall loses the deleted ones only.
    final backup = File('${Platform.environment['HOME']}'
        '/.config/xprs/identity-backup.json');
    await service.backUpIdentities(); // the writes still queued, done
    final x = service.generatePreview(nickname: 'not restored yet');
    final held = jsonDecode(backup.readAsStringSync()) as Map<String, dynamic>;
    (held['profiles'] as List).add(
        {'callsign': x.callsign, 'npub': x.npub, 'nsec': x.nsec});
    backup.writeAsStringSync(jsonEncode(held));
    await service.backUpIdentities();
    final after = jsonDecode(backup.readAsStringSync()) as Map<String, dynamic>;
    expect([for (final p in after['profiles'] as List) p['npub']],
        unorderedEquals([b.npub, x.npub]));
  }, skip: isolated ? false : 'set AURORA_TEST_HOME=1 with an isolated HOME');
}
