// The feed writer's signed descriptions (tool/publish_release.dart) are what
// the servers' mirror believes (core appReleaseSignedAssets): one per release
// file, verified, with its name. A stand-in key: the real one signs only in
// the site's sync.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hex/hex.dart';
import 'package:reticulum/src/util/nostr_crypto.dart';
import 'package:xprs/services/update_models.dart';
import 'package:xprs_core/src/services/updates/app_release_mirror.dart';

import '../tool/publish_release.dart' show publisherWires;

void main() {
  test('what the feed writer signs, the mirror believes', () {
    final pair = NostrCrypto.generateKeyPair();
    final pubHex = NostrCrypto.derivePublicKey(pair.privateKeyHex);
    final pub = Uint8List.fromList(HEX.decode(pubHex));
    final feed = {
      'version': '1.17.30',
      'assets': [
        for (final (i, n) in const ['android-arm64-v8a.apk', 'linux-x64.tar.gz',
            'windows-x64-setup.exe'].indexed)
          {'name': 'xprs-1.17.30-$n', 'url': 'https://x', 'size': 70803352,
            'sha256': 'a$i' * 32},
        {'name': 'notes.txt', 'url': 'https://x', 'size': 3, 'sha256': 'cd' * 32},
      ],
    };
    final r = ReleaseInfo.fromFeed(feed);
    final wires =
        publisherWires(r, BigInt.parse(pair.privateKeyHex, radix: 16), pub);
    expect(wires, hasLength(3));
    final before = appReleasePublisherKeyHex;
    appReleasePublisherKeyHex = pubHex;
    try {
      expect(appReleaseSignedAssets({...feed, 'wires': wires}, r, pub).keys.toSet(),
          {'a0' * 32, 'a1' * 32, 'a2' * 32});
    } finally {
      appReleasePublisherKeyHex = before;
    }
  });
}
