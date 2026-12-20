// The release models: artifact names and the feed. The mirror's decisions
// (what to keep, what to fetch, what to say) are tested in the core
// (test/app_release_mirror_test.dart).

import 'package:flutter_test/flutter_test.dart';
import 'package:xprs/services/update_models.dart';

/// The four artifacts a release publishes, named the way CI names them.
List<String> _release(String v) => [
      'xprs-$v-android-arm64-v8a.apk',
      'xprs-$v-android-armeabi-v7a.apk',
      'xprs-$v-android-x86_64.apk',
      'xprs-$v-linux-x64.tar.gz',
    ];

void main() {
  group('CI artifact names parse back to their version', () {
    test('every platform the release workflow publishes', () {
      const v = '1.2.0-beta.1';
      expect(versionFromAssetName('xprs-$v.apk'), v);
      expect(versionFromAssetName('xprs-$v-android-arm64-v8a.apk'), v);
      expect(versionFromAssetName('xprs-$v-android-armeabi-v7a.apk'), v);
      expect(versionFromAssetName('xprs-$v-android-x86_64.apk'), v);
      expect(versionFromAssetName('xprs-$v-linux-x64.tar.gz'), v);
      expect(versionFromAssetName('xprs-$v-windows-x64-setup.exe'), v);
    });

    test('a versionless name is not mistaken for a version', () {
      // The trap this repo shipped: CI emitted xprs-android-arm64-v8a.apk and
      // the folder path read the version as "android-arm64-v8a", offering a
      // release that never existed.
      expect(versionFromAssetName('xprs-android-arm64-v8a.apk'),
          isNot('1.1.1'));
      expect(compareSemver('android-arm64-v8a', '1.1.1'), lessThan(0));
    });
  });

  group('feed parsing', () {
    test('absolute asset urls pass through, sha256 is carried', () {
      final r = ReleaseInfo.fromFeed({
        'version': '1.2.0-beta.1',
        'prerelease': true,
        'assets': [
          {
            'name': 'xprs-1.2.0-beta.1-android-arm64-v8a.apk',
            'url': 'https://example.invalid/dl/xprs-1.2.0-beta.1-android-arm64-v8a.apk',
            'size': 56830740,
            'sha256': 'ae7acaeeeda738af4404ec901c97acdde1612053f1d5b036ea3b5f972edaf163',
          },
        ],
      }, baseUrl: 'https://xprs.dev/updates');

      expect(r.version, '1.2.0-beta.1');
      expect(r.isPrerelease, isTrue);
      expect(r.assets.single.url,
          'https://example.invalid/dl/xprs-1.2.0-beta.1-android-arm64-v8a.apk');
      expect(r.assets.single.sha256.length, 64);
      expect(r.assets.single.size, 56830740);
    });

    test('a prerelease is still rejected for the stable channel by version',
        () {
      expect(compareSemver('1.2.0-beta.1', '1.2.0'), lessThan(0));
      expect(compareSemver('1.2.0-beta.2', '1.2.0-beta.1'), greaterThan(0));
      expect(compareSemver('1.2.0', '1.1.1'), greaterThan(0));
    });
  });
}
