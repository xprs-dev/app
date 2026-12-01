/*
 * Update models — release shapes for the in-app Updates panel.
 *
 * Releases are published into signed Reticulum mutable folders (see
 * update_service.dart): each per-platform binary is a content-addressed folder
 * entry named `xprs-<version>-<platform>` (legacy `aurora-*`). releasesFromFolder() turns a
 * browsed folder's entries into the ReleaseInfo/ReleaseAsset shapes below;
 * assetFor() then resolves the right artifact for the running platform exactly
 * as before. Pure Dart on purpose (no Flutter) so the adapter is testable and
 * reusable; the only platform-detection helper lives in update_platform.dart.
 */

enum UpdateChannel { stable, beta }

enum UpdatePlatform { android, linux, windows, macos, unknown }

/// One downloadable file attached to a release.
class ReleaseAsset {
  final String name;
  final String url; // absolute download URL from the feed
  final int size;
  final String sha256; // lowercase hex, or '' when the feed didn't advertise one
  const ReleaseAsset(
      {required this.name,
      required this.url,
      required this.size,
      this.sha256 = ''});
}

/// One release, as announced by the xprs.dev update feed.
class ReleaseInfo {
  final String version; // tag without leading 'v' (e.g. "1.2.3")
  final String tagName; // e.g. "v1.2.3"
  final String? name; // release title
  final String? body; // markdown notes
  final String? publishedAt; // ISO 8601
  final bool isPrerelease;
  final List<ReleaseAsset> assets;

  const ReleaseInfo({
    required this.version,
    required this.tagName,
    required this.assets,
    this.name,
    this.body,
    this.publishedAt,
    this.isPrerelease = false,
  });

  static String _stripV(String tag) =>
      tag.startsWith('v') ? tag.substring(1) : tag;

  /// Parse a self-hosted xprs.dev feed object (updates/stable.json or
  /// updates/beta.json). Schema:
  ///   {
  ///     "version": "1.2.3", "tagName": "v1.2.3",
  ///     "name": "...", "body": "...notes...",
  ///     "publishedAt": "2026-06-09T12:00:00Z", "prerelease": false,
  ///     "assets": [ {"name": "xprs.apk", "url": "v1.2.3/xprs.apk",
  ///                  "size": 12345, "sha256": "abc…"}, ... ]
  ///   }
  /// `size` and `sha256` are optional but recommended: the downloader verifies
  /// both before installing, turning a truncated/corrupt transfer into a clean
  /// "retry" instead of Android's "package appears to be invalid".
  /// Asset `url`s may be relative — they are resolved against [baseUrl] (the
  /// directory the feed JSON was fetched from, e.g.
  /// "https://xprs.dev/updates"). Absolute http(s) urls pass through.
  /// snake_case keys are accepted as aliases so a feed written by an older
  /// publisher still parses.
  factory ReleaseInfo.fromFeed(Map<String, dynamic> json, {String baseUrl = ''}) {
    final tag = (json['tagName'] as String?) ??
        (json['tag_name'] as String?) ??
        (json['version'] != null ? 'v${json['version']}' : '');
    final version = (json['version'] as String?) ?? _stripV(tag);

    String resolve(String url) {
      if (url.isEmpty) return url;
      final lower = url.toLowerCase();
      if (lower.startsWith('http://') || lower.startsWith('https://')) {
        return url;
      }
      if (baseUrl.isEmpty) return url;
      final b = baseUrl.endsWith('/')
          ? baseUrl.substring(0, baseUrl.length - 1)
          : baseUrl;
      final rel = url.startsWith('/') ? url.substring(1) : url;
      return '$b/$rel';
    }

    final assets = <ReleaseAsset>[];
    final rawAssets = json['assets'];
    if (rawAssets is List) {
      for (final a in rawAssets) {
        if (a is Map) {
          final url = (a['url'] as String?) ??
              (a['browser_download_url'] as String?) ??
              '';
          assets.add(ReleaseAsset(
            name: (a['name'] as String?) ?? '',
            url: resolve(url),
            size: (a['size'] as num?)?.toInt() ?? 0,
            sha256: ((a['sha256'] ?? a['sha'] ?? '') as String).toLowerCase(),
          ));
        }
      }
    }
    return ReleaseInfo(
      version: _stripV(version),
      tagName: tag,
      name: json['name'] as String?,
      body: json['body'] as String?,
      publishedAt:
          (json['publishedAt'] as String?) ?? (json['published_at'] as String?),
      isPrerelease: ((json['prerelease'] as bool?) ??
              (json['isPrerelease'] as bool?) ??
              false) ||
          isBetaVersion(_stripV(version)),
      assets: assets,
    );
  }

  /// This release in the feed's own schema (asset URLs absolute), so
  /// [ReleaseInfo.fromFeed] reads it back unchanged: what a check found is
  /// kept across restarts in this form.
  Map<String, dynamic> toFeed() => {
        'version': version,
        'tagName': tagName,
        if (name != null) 'name': name,
        if (body != null) 'body': body,
        if (publishedAt != null) 'publishedAt': publishedAt,
        'prerelease': isPrerelease,
        'assets': [
          for (final a in assets)
            {'name': a.name, 'url': a.url, 'size': a.size, 'sha256': a.sha256}
        ],
      };

  /// The asset to download for [platform], or null if this release has none.
  /// Suffix-matched, so both `xprs-*` and legacy `aurora-*` names qualify.
  ///
  /// [androidAbis] is the device's supported ABIs in preference order
  /// (Build.SUPPORTED_ABIS): when set, the matching per-ABI split APK
  /// (`…-<ver>-android-<abi>.apk`) is chosen; otherwise (or if no split
  /// matches) it falls back to any non-debug `.apk` (e.g. a universal build).
  ReleaseAsset? assetFor(UpdatePlatform platform,
      {List<String> androidAbis = const []}) {
    bool ext(String s) => assets.any((a) => a.name.toLowerCase().endsWith(s));
    ReleaseAsset? pick(bool Function(String name) test) {
      for (final a in assets) {
        if (test(a.name.toLowerCase())) return a;
      }
      return null;
    }

    switch (platform) {
      case UpdatePlatform.android:
        // Prefer the split APK matching the device's ABI (most-preferred first).
        for (final abi in androidAbis) {
          final a = abi.toLowerCase();
          final hit = pick((n) =>
              n.endsWith('.apk') && !n.contains('debug') && n.contains(a));
          if (hit != null) return hit;
        }
        // Fallback: any non-debug apk (a universal build).
        return pick((n) => n.endsWith('.apk') && !n.contains('debug'));
      case UpdatePlatform.linux:
        return pick((n) => n.endsWith('linux-x64.tar.gz')) ??
            pick((n) => n.endsWith('.tar.gz'));
      case UpdatePlatform.windows:
        return pick((n) => n.endsWith('setup.exe')) ??
            pick((n) => n.endsWith('.exe')) ??
            (ext('.zip') ? pick((n) => n.endsWith('.zip')) : null);
      case UpdatePlatform.macos:
        return pick((n) => n.endsWith('.zip'));
      case UpdatePlatform.unknown:
        return null;
    }
  }
}

/// Known per-platform artifact suffixes, longest/most-specific first so the
/// version can be split off the filename unambiguously.
const List<String> _kArtifactSuffixes = [
  '-linux-x64.tar.gz',
  // Most specific first, always: '-setup.exe' would otherwise match
  // xprs-1.2.0-windows-x64-setup.exe and report the version as
  // "1.2.0-windows-x64".
  '-windows-x64-setup.exe',
  '-setup.exe',
  // Per-ABI Android splits (most-specific first so the version splits cleanly).
  '-android-arm64-v8a.apk',
  '-android-armeabi-v7a.apk',
  '-android-x86_64.apk',
  '.apk',
  '.tar.gz',
  '.zip',
  '.exe',
  '.dmg',
];

/// Extract the semver version from an `xprs-<version>-<platform>` artifact
/// name (legacy `aurora-*` still parses), or null when unrecognised. The version
/// may itself contain '-' (e.g. `1.0.3-beta.4`), which is exactly the channel
/// signal `isPrerelease` reads.
String? versionFromAssetName(String name) {
  // The product is XPRS; releases used to be published as `aurora-*` and a
  // station updating FROM an old release folder must still recognise them.
  // New releases say `xprs-*`; both parse, the prefix decides nothing else.
  const prefix = 'aurora-';
  const prefixNew = 'xprs-';
  final String rest0;
  if (name.startsWith(prefixNew)) {
    rest0 = name.substring(prefixNew.length);
  } else if (name.startsWith(prefix)) {
    rest0 = name.substring(prefix.length);
  } else {
    return null;
  }
  var rest = rest0;
  for (final suf in _kArtifactSuffixes) {
    if (rest.endsWith(suf) && rest.length > suf.length) {
      return rest.substring(0, rest.length - suf.length);
    }
  }
  return null;
}

/// Build the candidate releases from a browsed Reticulum update-folder state
/// (FolderState.toJson). Each `files` entry `{x: sha256hex, name, size}` becomes
/// a ReleaseAsset whose `url` holds the sha (the fetch handle); files are grouped
/// by the version parsed from their name into one ReleaseInfo each. The existing
/// `assetFor(platform)` (filename-based) and semver comparison then apply
/// unchanged — only the transport differs from the HTTP feed.
List<ReleaseInfo> releasesFromFolder(Map<String, dynamic> folderState) {
  final files = folderState['files'];
  if (files is! List) return const [];
  final byVersion = <String, List<ReleaseAsset>>{};
  for (final f in files) {
    if (f is! Map) continue;
    final sha = (f['x'] ?? '').toString();
    final name = (f['name'] ?? '').toString();
    if (sha.isEmpty || name.isEmpty) continue;
    final version = versionFromAssetName(name);
    if (version == null) continue;
    (byVersion[version] ??= []).add(ReleaseAsset(
      name: name,
      url: sha, // the sha is the content-addressed fetch handle
      size: (f['size'] as num?)?.toInt() ?? 0,
    ));
  }
  final out = <ReleaseInfo>[];
  byVersion.forEach((version, assets) {
    out.add(ReleaseInfo(
      version: version,
      tagName: 'v$version',
      isPrerelease: isBetaVersion(version),
      assets: assets,
    ));
  });
  return out;
}

/// The first version numbered without labels (docs/releases.md): from here
/// on `X.Y.0` is a stable release and `X.Y.Z` with Z above 0 is a beta on
/// the way to `X.(Y+1).0`. Below it a beta carries a label (`1.14.1-beta.5`)
/// and a plain `X.Y.Z` is stable whatever its last number (`1.14.3`).
const String kNumbersOnlyFrom = '1.15.0';

/// Whether [version] is a beta: a labelled one of the older releases, or a
/// non-zero last number from [kNumbersOnlyFrom] on. One copy: the update
/// folders, the feed, the mirror and the sharing of our own binary all ask
/// here, and tool/publish_release.dart imports it.
bool isBetaVersion(String version) {
  final v = version.split('+').first;
  if (v.contains('-')) return true;
  if (compareSemver(v, kNumbersOnlyFrom) < 0) return false;
  final parts = v.split('.');
  return parts.length > 2 && (int.tryParse(parts[2]) ?? 0) > 0;
}

/// Compare two version strings, pre-release aware (semver §11).
///
/// Build metadata (`+N`) is stripped and ignored: the Android versionCode
/// plays no part in deciding what is newer, only the version NAME does.
/// One copy, shared by [UpdateService], the update mirror and the tests --
/// it had already been duplicated once.
int compareSemver(String a, String b) {
  a = a.split('+').first;
  b = b.split('+').first;
  final ap = a.split('-');
  final bp = b.split('-');
  List<int> core(String s) =>
      s.split('.').map((e) => int.tryParse(e) ?? 0).toList();
  final ac = core(ap.first), bc = core(bp.first);
  for (var i = 0; i < 3; i++) {
    final x = i < ac.length ? ac[i] : 0;
    final y = i < bc.length ? bc[i] : 0;
    if (x != y) return x < y ? -1 : 1;
  }
  final aPre = ap.length > 1, bPre = bp.length > 1;
  if (aPre && !bPre) return -1; // 1.0.0-beta < 1.0.0
  if (!aPre && bPre) return 1;
  if (!aPre && !bPre) return 0;
  final aId = ap.sublist(1).join('-').split('.');
  final bId = bp.sublist(1).join('-').split('.');
  for (var i = 0; i < aId.length && i < bId.length; i++) {
    final an = int.tryParse(aId[i]), bn = int.tryParse(bId[i]);
    int c;
    if (an != null && bn != null) {
      c = an.compareTo(bn);
    } else if (an != null) {
      c = -1; // numeric identifiers rank lower than alphanumeric
    } else if (bn != null) {
      c = 1;
    } else {
      c = aId[i].compareTo(bId[i]);
    }
    if (c != 0) return c < 0 ? -1 : 1;
  }
  return aId.length.compareTo(bId.length).clamp(-1, 1);
}

// ── Automatic updates: the decisions, pure so they can be tested ──────────

/// What the launcher shows about updates without opening the Updates page.
enum UpdateNotice { none, available, downloading, ready }

/// Package names of the F-Droid clients (keep in step with the manifest's
/// `queries` and UpdateBridge.FDROID_CLIENTS).
const Set<String> fdroidClientPackages = {
  'org.fdroid.fdroid',
  'org.fdroid.basic',
  'com.looker.droidify',
  'com.machiav3lli.fdroid',
};

/// Whether automatic updates are on before the user has chosen.
///
/// - Desktop: on.
/// - Android installed by an F-Droid client: off. That install defaults to
///   "Updates only from F-Droid" and the F-Droid client notifies.
/// - Android installed by anything else that names itself (the system package
///   installer after a download from xprs.dev, a browser, a store): on.
/// - Android with no installer on record (`adb install`): follows
///   [storeDefine], the `AUTO_UPDATE_CHECK` define. Release APKs carry
///   `false` because F-Droid ships the same file, and its reviewer's case was
///   exactly this one: the F-Droid APK installed over adb.
bool defaultAutoUpdate({
  required bool android,
  required String? installer,
  required bool storeDefine,
}) {
  if (!android) return true;
  final who = installer ?? '';
  if (fdroidClientPackages.contains(who)) return false;
  if (who.isEmpty) return storeDefine;
  return true;
}

/// Whether a scheduled check is due: never checked, the clock went backwards,
/// or [interval] has passed since [lastCheckMs].
bool updateCheckDue({
  required int? lastCheckMs,
  required int nowMs,
  required Duration interval,
}) {
  if (lastCheckMs == null || lastCheckMs <= 0) return true;
  if (nowMs < lastCheckMs) return true;
  return nowMs - lastCheckMs >= interval.inMilliseconds;
}

/// Whether a heartbeat should start an automatic round now: a check is due
/// ([updateCheckDue]) and the last attempt, answered or not, is at least
/// [retryAfter] old, so a phone with no network does not try on every beat.
bool updateRoundDue({
  required int? lastCheckMs,
  required int lastAttemptMs,
  required int nowMs,
  required Duration interval,
  required Duration retryAfter,
}) {
  if (lastAttemptMs > 0 &&
      nowMs >= lastAttemptMs &&
      nowMs - lastAttemptMs < retryAfter.inMilliseconds) {
    return false;
  }
  return updateCheckDue(
      lastCheckMs: lastCheckMs, nowMs: nowMs, interval: interval);
}

/// How long until the next scheduled check, never less than [minDelay] so a
/// start-up or a resume does not race the rest of the app for the network.
Duration updateNextCheckIn({
  required int? lastCheckMs,
  required int nowMs,
  required Duration interval,
  required Duration minDelay,
}) {
  if (updateCheckDue(
      lastCheckMs: lastCheckMs, nowMs: nowMs, interval: interval)) {
    return minDelay;
  }
  final left = Duration(milliseconds: lastCheckMs! + interval.inMilliseconds - nowMs);
  return left < minDelay ? minDelay : left;
}

/// Whether the verified download on record ([readyVersion]) can be installed
/// in place of downloading [wanted] again: same version, and newer than what
/// runs.
bool readyCovers({
  required String? readyVersion,
  required String wanted,
  required String running,
}) =>
    readyVersion != null &&
    readyVersion.isNotEmpty &&
    compareSemver(readyVersion, wanted) == 0 &&
    compareSemver(readyVersion, running) > 0;

/// Whether a download (kept, or still running) of [version] is superseded:
/// a newer release ([newest]) is known. Betas come out several times a week,
/// and a person installs the newest, never each one between: a superseded
/// download is dropped and the newest fetched instead.
bool superseded({required String version, required String? newest}) =>
    newest != null &&
    newest.isNotEmpty &&
    compareSemver(newest, version) > 0;

/// Whether a kept download is stale: installed already, or older than what
/// runs. A stale file is deleted at start-up.
bool readyIsStale({required String readyVersion, required String running}) =>
    compareSemver(readyVersion, running) <= 0;

/// What the launcher shows.
UpdateNotice updateNoticeFor({
  required bool newerKnown,
  required bool downloading,
  required bool ready,
}) {
  if (ready) return UpdateNotice.ready;
  if (downloading) return UpdateNotice.downloading;
  if (newerKnown) return UpdateNotice.available;
  return UpdateNotice.none;
}
