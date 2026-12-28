# Updating the Android app without the internet

How a phone learns a new version exists, and how the bytes reach it — including
a phone that has no internet at all and only Bluetooth.

Related: [architecture.md](architecture.md) §4 (which lane carries what),
[mesh.md](mesh.md) §14 (the bulk lane), [ble5.md](ble5.md) §9 (what it costs),
[../releases.md](../releases.md) (cutting and publishing a release).

---

## 1. The shape: the web announces, the mesh carries

```
   tag v1.2.0-beta.3
        │
        │  release.yml — build android/linux/windows
        ▼
   GitHub Release assets  (xprs-<version>-<platform>)
        │
        │  sync.yml (site repo) — hash each artifact, write the feed
        ▼
   https://xprs.dev/updates/{stable,beta}.json     ~1 KB, JSON only
        │
        ├──────────────► a phone or desktop with internet: "is there a newer version?"
        │
        └──────────────► every LINUX SERVER (and always-on archive) reads it
                         at start, every hour and when an uplink comes up,
                         downloads the artifacts ONCE, keeps the 2 newest
                         versions per channel, and says it holds each one
                         (`t:file f:<server> ... name:<asset> tag:update`)
                              │
                              ▼
              ┌───────────────┴───────────────┐
              │                               │
     Reticulum (internet/LAN)        XPRS + MSP (Bluetooth)
     the archives name the holders;   cmd:file, then the bulk lane
     pieces from several, to disk
              │                               │
              └───────────────┬───────────────┘
                              ▼
         a phone asks its archives which versions they hold,
         fetches from the servers, and installs
```

**The feed announces; it never hosts.** It is a JSON document of a version, its
notes, and per artifact a size, a download URL and a **sha256**. No binary is
committed to the website repo, so that repo stays a few kilobytes for ever and
GitHub Pages is never asked to serve a 56 MB APK.

**The sha256 is the address on every lane.** The same digest identifies the file
over Reticulum (the holder's record and its piece list are keyed on it) and over
XPRS (`cmd:file file:<ref>`). A phone that has read the feed, or the servers'
records, can therefore take whichever lane it can reach, without anything else
being distributed to it — no folder id, no npub, no station name.

**The web is how a release enters, not how devices get it.** The servers keep
reading xprs.dev on their own, so a new release reaches them within the hour
and nobody copies files onto a server by hand. Every other device asks the
archives first and goes to the web only when no server holds the version, or
it has no Reticulum at all.

---

## 2. The feed

`updates/stable.json` and `updates/beta.json`:

```json
{
  "version": "1.2.0-beta.3",
  "tagName": "v1.2.0-beta.3",
  "name": "XPRS 1.2.0-beta.3",
  "body": "release notes (markdown)",
  "publishedAt": "2026-08-26T09:45:01Z",
  "prerelease": true,
  "assets": [
    {
      "name": "xprs-1.2.0-beta.3-android-arm64-v8a.apk",
      "url":  "https://…/xprs-1.2.0-beta.3-android-arm64-v8a.apk",
      "size": 56830760,
      "sha256": "928e3176ff054689b5b96951dbdb3cf67923ff2b1d87bf36391ae185f5f1e41a"
    }
  ]
}
```

- `beta.json` always names the newest build; `stable.json` only non-prereleases.
  A stable publish writes BOTH, so beta users get stable releases too.
- Written by `tool/publish_release.dart` — the only implementation of this
  format. `sync.yml` runs that script rather than deriving the JSON again.
- Asset names carry the version. `versionFromAssetName()` parses
  `xprs-<version>-<platform>`; a versionless name parses as a version and offers
  a release that does not exist.
- A release reaches the feed in three steps in three repositories: app's
  `release.yml` builds, `xprs-dev/downloads` serves, the site's `sync.yml`
  writes the feed. The last two only run on a schedule and cannot be
  dispatched from another repository's workflow, so `release.sh` starts
  `tool/release_follow.sh`, which dispatches each with the local `gh` login
  as soon as the step before it is done. Run it by hand to finish a release
  that stalled. (v1.9.0 waited hours behind a skipped scheduled run.)

**Checking is cheap and hosting is not.** One ~1 KB GET answers "is there
something newer"; the megabytes are a separate decision on a separate lane.

---

## 3. Deciding that a version is newer

`compareSemver` compares version **names**, pre-release aware (semver §11).
Build metadata is stripped and **the Android versionCode plays no part**.

That matters, because versionCode decides something else entirely: whether
Android will *install* what was offered. See §7.

---

## 4. The servers as the mirror (2026-12-20)

`AppReleaseMirror` (core `services/updates/app_release_mirror.dart`) runs on
every Linux server (`startAppReleaseMirror(always: true)` in
`server/lib/station.dart`), on every always-on archive, and on a device whose
owner turned on "update mirror" (`update.mirror`). It used to live in the app
and run on phones only, so no server held a release and the Reticulum lane
found nobody.

1. Reads `stable.json` and `beta.json` at start, every hour (an always-on
   machine; one small document an hour), and when an uplink comes up after a
   read found no web.
2. For each artifact of a version it keeps that it does not hold, streams the
   file to disk over HTTPS, hashes it on a worker and refuses it unless it
   matches the feed's sha256. Names without a version (`notes.txt`) are not
   artifacts.
3. Keeps the **two newest versions of each channel**, stable and beta judged
   apart (`appReleaseVersionsToKeep`), and deletes the rest: about 0.5 GB with
   the desktop builds. A third version deletes the oldest.
4. Serves every file by digest: `XprsFileServer` (Bluetooth `cmd:file`, HTTP
   ranges), the directory on Reticulum, and a provider record with the file's
   piece list (`RnsService._pieceListFor` hashes a file held on disk on a
   worker, a piece at a time).
5. Says what it holds, signed as itself (its `X3`): one
   `t:file f:<server> file:<ref> size: name:<asset> tag:update` per file
   (XPRS.md 7.7.1, 12.9.2), kept in its own archive and left with its
   archives, the key binding first. Again every 20 hours, before archives
   forget the record. No new wire word: the asset name carries the version.
6. Writes `.digests.json` beside the files, so a restart serves them at once,
   without the web.

The files it holds are served past the history budget
(`XprsHistoryServer.freelyServed`), like the firmware images.

### 4.1 Signed releases: the servers pass them among themselves

The firmware's model, for the apps, signed by the firmware's own machinery.
The firmware repository's `app-releases.yml` (hourly, and on demand) reads
the feed, signs one `t:file f:X1WATT file:<ref> size: tag:update
name:<asset>` per release file with `tools/scripts/sign_app_releases.py`,
the same C signer (`tools/xsign.c`) and the same secret
(`XPRS_PUBLISHER_NSEC` of the firmware repository) that sign the firmware
folder, and serves them at `xprs.dev/firmware/docs/app-releases.json`. The
site's `sync.yml` copies the ones naming each channel's files into that
channel document as `publisher` and `wires`, at every run. The key is the
one the core pins (`kXprsFirmwarePublisherKey`); any other fails the
signing there, and the sync attaches nothing whose publisher is not that
key. No new wire word, one packet each (the asset name carries the
version).

- **A server believes a file of the feed only when a description verifies
  and names its digest, size and name** (`appReleaseSignedAssets`). A feed
  with `wires` and a file none of them signs: the file is refused (`not
  signed:`). A feed without `wires` (written before the secret existed) is
  believed on the web's word, as before.
- **It passes the signatures on unchanged** (12.9.1: a signed original may be
  relayed by anyone): kept in its own archive, so it answers
  `cmd:history kind:file only:X1WATT`, and left with its archives beside its
  own holder record, every 20 hours. `.digests.json` keeps each file's
  description, so a restart serves and relays it without the web.
- **It learns from the other servers.** Each pass, after the feed (or with
  no web at all), it asks up to four archives for the holders' records, then
  for X1WATT's descriptions (`AppReleaseFinder.releases(signedOnly: true)`;
  one after the other: two asks at one archive at once and the second
  supersedes the first's replay). A signed file of a kept version it does
  not hold is fetched from a server that holds it, by pieces, and kept only
  if it hashes to the digest the signature names (`learned` in
  `/api/update/mirror`). Two versions per channel still: what the servers
  learned counts for the two kept.

So a release reaches every server when only one of them could read
xprs.dev, or when one was given the files by hand with the signed
descriptions: the signature is what counts, never where the bytes came from.
The servers still read xprs.dev every hour; that is how a release enters.

A phone or a desktop reads the same descriptions (`ReleaseAsset.signed`).
A desktop takes a version from the archives only when X1WATT signed its
file; Android also takes one only a server named, because the system checks
the APK's signing key before installing (`apkSameSigner`, which still runs
on every archive-only APK).

A new release is signed within the hour after the feed names it, and the
signatures reach the feed at the site's next run (every three hours, or a
manual run of `sync.yml`).

## 5. How the bytes reach an ordinary phone

`UpdateService.download()` tries the lanes in order. The first that answers
wins; the sha256 from the feed is the address for all of them.

### 5.1 Over Bluetooth — XPRS + the bulk lane

The lane that works with **no internet at all**. XPRS.md §25.2.2:

```
->  t:command cmd:file file:<ref> [off:]   (advert channel: XPRS, 250 B)
<-  t:result  code:202
    FILE_OFFER / ACCEPT / CHUNK / WIN_ACK / DONE / OK   (bulk lane: MSP)
<-  t:result  code:200
```

The XPRS packets open and close it; **MSP over a short auto-paired GATT session
carries the bytes**. Nothing is bonded — the characteristics are plain and
there is no `createBond()` anywhere (`ble5.md` §9.2).

Reply codes are §25.1's: `404` not held · `403` too large, naming the size ·
`429` over budget · `202` coming · `200` **only after the receiver has hashed
what it holds**. The final receipt is a statement about content, not about
transmission.

Two behaviours that are not optional here:

- **The ask re-airs every 45 s until answered.** The advert channel is
  fire-and-forget on a radio that transmits five seconds a minute; a `cmd:file`
  sent once is lost often enough that a six-minute attempt once ended with the
  holder's counter still at zero. The *same wire* is republished so `ts:` and
  the §5 identifier hold and the answer still correlates.
- **Resume is by offset.** MSP ends a session politely at 300 s and the
  receiver's `.part` length **is** the resume offset. A 56 MB APK crosses in
  several sessions, resuming to the byte.

**Measured**: 56,830,760 bytes, C61 → TANK2, TANK2 offline throughout, five
sessions, sha-verified on arrival. Sustained **7–19 kB/s** — plan for ~10 kB/s
and about an hour and a half for a per-ABI APK.

### 5.2 Over Reticulum

`AppReleaseFinder` (core). A check asks up to four archives, the ones this
station chose and then the always-on ones it knows, best equipped first, each
about its own files: `cmd:history kind:file only:<archive>`, sent to that
archive (XprsFetch lets a file ask go to the holder itself). The update
records that verify against each archive's key become releases, grouped by
the version in the asset name, with no web URL; the feed's release wins a tie
(it carries the notes).

The bytes come from the stations that said they hold the digest, then the
holders the archives name (`m:try`), through `XprsFileCatalog.fetch` and
`XprsFileFetch`: the `cmd:file` bracket, and on Reticulum the pieces from
several holders at once. A file over 8 MiB fetched into a folder is written
piece by piece into `<name>.part` (`RnsService.fetchContentAddressedToFile`,
`fetchByPiecesToFile`), the pieces done noted in `.part.have` so a break
resumes, the whole hashed on a worker and renamed. It is never on the heap
and never copied into the media store (performance.md 8.9). Progress comes
from the pieces as they land (`MediaFetch.events`).

**Trust.** A record says where bytes are, never what they are. On Android a
version learned only from an archive (no feed named its digest) is offered
for installing only when `apkSameSigner` confirms the APK is this app, signed
with the key the running app carries; Android checks the same again. A
desktop build has no such signature, so a desktop learns versions from the
feed alone and takes a server's copy of the digest the feed named.

**Updates only over Reticulum** (Settings in the Updates page, Android;
`update.reticulumOnly`, core `PreferencesService.updateReticulumOnly`). The
check never reads the feed, only the servers' records; the download never
falls back to the web; the device's own release and firmware mirrors keep
serving what they hold but stop reading xprs.dev. Every version then comes
from an archive, so every APK passes `apkSameSigner` before it is offered.
On a desktop the switch takes only versions X1WATT signed (4.1). A server keeps
reading the feed whatever this says. Turning on "only from F-Droid" turns
it off, and the other way round.

### 5.3 Over HTTPS

The URL in the feed, via DownloadManager. In normal operation only the servers
use this; it is the fallback for a device whose version no server holds, or
that has internet but no mesh.

### 5.4 The `xprs` command in Termux (2026-12-28)

The command for Termux is a file of the release like the others,
`xprs-<version>-termux-arm64.deb` (`termux.yml`, called by `release.yml`), so
it is served, signed, mirrored and passed on with them. The program updates
itself (core `XprsSelfUpdate`); on a desktop it comes with the app and is
updated with it.

1. **Look.** Once a day at most, beside the login (when the shell is open, or
   5 s after the start, so a version that cannot log in is replaced too): a
   Reticulum link to xprs.chat and `/api/xprs/history` of the publisher's
   `t:file`. Both channels count: every numbered release is taken.
2. **Believe.** Only a description that verifies against the pinned key
   (`appReleaseDescription`, the servers' own check), of a version above this
   one. A rebuild by hand between releases (`1.17.33-4`) counts as the release
   it rebuilds.
3. **Fetch.** `/api/xprs/file` in parts of 128 KB into `update.deb.part`,
   which the next try goes on from; kept only with the signed digest.
4. **Install** with `dpkg` after the session, digest checked again, and say
   so. A package that cannot be installed is dropped until the next look.

`xprs --update` does it now, `xprs --auto-update off` stops it.

---

## 6. Automatic updates, and installing

### 6.1 What runs on its own

`UpdateService.start()` (called once at boot, `lib/main.dart`):

1. restores a verified download that is waiting to be installed
   (`update.ready.*` in preferences: path, version, size), deleting it once that
   version runs;
2. re-attaches to a DownloadManager job left running by an earlier process;
3. restores what the last answered check found (`update.known`: the stable,
   beta and F-Droid releases in the feed's own schema), so the page, the menu
   dot and the automatic download still know a newer version after a restart.
   When one is known and not on disk yet, the download starts a minute after
   start-up instead of at the next check;
4. arms ONE one-shot timer for the next check: a minute after start-up when a
   check is due, otherwise at `lastCheck + 1 h` (`update.lastCheck`). A check
   that reached no source retries after 30 minutes. Coming back to the
   foreground re-arms it 5 s out when a check is overdue;
5. on Android, also listens to the foreground service's native heartbeat
   (`CoreHost.keepAlive`, every 2 s, 10-30 s when saving battery), which keeps
   coming while Dart timers are throttled with the app in the background: a
   beat starts the round when `updateRoundDue` says so (a check due, and no
   attempt in the last 30 minutes). The timer alone used to sleep through
   whole afternoons on a phone in a pocket.

Each round (`runAutomatic`): read the feed, and when the selected channel has a
newer version, `download(release, auto: true)`. Once the artifact is verified
(size + sha256, on a worker isolate), ONE notification: "XPRS <version> is ready
to install" (once per version, `update.lastNotifiedVersion`), source
`host:updates`. Its tap opens the Updates page on Android (`xprs://open?wapp=host:updates`),
on the desktop toast and on the in-app card alike (`openNotificationTarget`,
`hostNotificationPages` in `lib/wapp/wapp_open.dart`). The launcher shows a dot
on the menu and on Updates while a newer version is known, and a banner while one
is ready (`UpdateService.notice`).

An automatic download:

- is not repeated when the same version is already downloaded and verified;
- re-attaches to an interrupted DownloadManager job instead of restarting it
  (the DownloadManager resumes it by itself);
- does not use mobile data unless "Download over mobile data" is on: the
  Reticulum lane is skipped on a metered network, and the DownloadManager job is
  enqueued with `setAllowedOverMetered(false)`, so it waits for Wi-Fi. The
  Bluetooth lane is always allowed. A download the person starts from the page
  may always use mobile data, and replaces a job held back for Wi-Fi.

While a job waits, its counters are read once a minute with the screen off
(every 3 s while someone looks); while it runs, every 30 s screen off, every
second on screen.

### 6.2 Who gets automatic updates

`defaultAutoUpdate` (`update_models.dart`), until the person flips the switch
(`update.auto`):

| install | default |
|---|---|
| desktop | on |
| Android, installed by an F-Droid client | off; "Updates only from F-Droid" is on |
| Android, installed by anything that names itself (the system package installer after a download from xprs.dev, a browser, the app's own updater) | on |
| Android, no installer on record (`adb install`) | the `AUTO_UPDATE_CHECK` define |

**The F-Droid situation.** F-Droid asked (fdroiddata !48456, 2026-10-15) that
the APK it ships not announce versions from anywhere else: a reviewer installed
the F-Droid-built APK with `adb` and saw our notice. The recipe template
(`fdroid/com.xprs.app.yml`) therefore passes `--dart-define=AUTO_UPDATE_CHECK=false`,
and because F-Droid reproduces the APK the release pipeline builds from that same
template (`release.yml`), every Android release carries it, including the one
downloaded from xprs.dev. Until this change the define switched the check off
for every install, so no released Android build ever looked for an update by
itself.

The define is still passed and still honoured, but it now decides only the
installer-less case (the reviewer's `adb` install). An F-Droid client install is
off by the installer rule; an install from xprs.dev is on. If F-Droid objects to
the installer rule, the alternatives are a different APK for xprs.dev (breaks
"F-Droid ships our APK", `f-droid.md` §5) or reading the define as "off unless
the user turns it on". Do not drop the define from the recipe.

### 6.3 Installing

`UpdateNative.apply` hands the APK to the system package installer through a
FileProvider URI. It needs `REQUEST_INSTALL_PACKAGES`, and on API ≥ O the app
must be allowed to install unknown apps — `canInstall()` reports it and
`openInstallSettings()` takes the user there. Installing is always the
person's tap: Android asks for confirmation anyway. The download stays on record
after Install, so a cancelled installer can be retried; it is deleted when the
new version first starts.

The artifact is verified before the installer ever sees it: size and sha256
against the feed, hashed in chunks off the UI isolate — on every lane, the
desktop HTTPS one included.

**"Updates only from F-Droid" does none of this.** The switch (Android, in
Updates; on by default when an F-Droid client installed the app) replaces both
channels with the version F-Droid's index publishes
(`https://f-droid.org/api/v1/packages/com.xprs.app`), refuses every download
and install, and turns the action into "Update in F-Droid", which opens the
F-Droid client on XPRS (`UpdateBridge.openFdroid`). No automatic check runs in
that mode: the F-Droid client notifies about updates itself. F-Droid ships the
same signed APK as the release (reproducible build, `docs/f-droid.md`), so the
switch can be flipped either way at any time.

`--dart-define=SELF_UPDATE=false` still compiles the whole path out: every
check, download and install short-circuits, the Updates panel hides itself, and
the build refuses to act as a mirror. Official builds, F-Droid's included, keep
it on.

### 6.4 The page

Drawer → Updates: the running version, one status line (up to date · checked
2 hours ago / downloading 45% / ready to install), one button (Check now /
Download / Install / Update in F-Droid), the new version's notes, and four
switches: Automatic updates, Download over mobile data (Android), Beta
versions, Updates only from F-Droid (Android). The channel folder addresses
moved out of it; they stay in Settings.

### 6.5 Not done

- The check runs only while the process is alive (the foreground service keeps
  it alive on most phones). A WorkManager job would also wake a killed app.

---

## 7. The versionCode trap

`versionCode` is the build number x 10 plus an ABI digit, the `+N` in
`pubspec.yaml` (`android/app/build.gradle.kts`; F-Droid's recipe derives the
same numbers), so one release ships three:

| artifact | versionCode for build 400385 |
|---|---|
| `-android-armeabi-v7a.apk` | 4003851 |
| `-android-arm64-v8a.apk` | 4003852 |
| `-android-x86_64.apk` | 4003853 |

N carries a base of 400,000 so the codes stay above the two earlier schemes:
Flutter's digit x 1,000 + N up to v1.2.16, and digit x 1,000,000 + N in
v1.2.17.

**Nothing compares versionCode when deciding what is newer.** It only decides
whether Android will install what was offered, and Android refuses anything not
strictly greater. So a device carrying a hand-passed build number far above the
commit count will **detect every future release and install none of them**,
with no in-app symptom: the download succeeds and the installer declines. `adb
install -d` does not rescue it: the downgrade flag applies only to debuggable
builds. Such a device has to be uninstalled and reinstalled once.

Android also refuses an update signed by another key. Every release until
v1.2.16 carried a different throwaway debug key (the keystore secrets were never
set), so none could update another; from v1.2.17 on, all carry the XPRS release
key.

Do not hand large build numbers to `launch-android.sh` on a phone you intend to
keep updating.

---

## 8. Driving and checking it by API

No screenshots required. Over `adb forward tcp:3499 tcp:3456`:

| | |
|---|---|
| `GET /api/update/status` | the whole read-only picture: version, buildNumber, betaEnabled, `autoUpdate`, `overMetered`, `lastCheck`, `nextCheck`, `readyVersion`, `notice`, feedBase, stable/beta/selected, `updateAvailable`, progress, `source`, canInstall, error |
| `POST /api/update/check` | run a check now (has a side effect; status does not) |
| `POST /api/update/auto` | run one automatic round now (check, then download in the background); 409 when automatic updates are off |
| `POST /api/update/config` | `{"betaEnabled":true}`, `{"feedBase":"…"}` — aim a device at a staging feed; `{"autoUpdate":true}`, `{"overMetered":true}`, `{"fdroidOnly":false}` |
| `POST /api/update/download` | fetch the selected release |
| `POST /api/update/install` | apply it |
| `GET /api/update/mirror` | what this station holds and seeds |
| `POST /api/update/mirror/config` | `{"enabled":true}` — be a mirror |
| `GET /api/xprs/files` | the `cmd:file` server, the fetch, and the bulk spool (with `have` = bytes on disk = the resume offset) |
| `POST /api/xprs/hold` | `{"path":…,"sha256":…}` — offer one file by digest |
| `POST /api/xprs/file` | `{"from":"X3ARK","sha256":…}` — ask for one and wait |

`source` is `xprs`, `reticulum` or `https` — that is how you prove the bytes did
not come off the web.

---

## 9. What is validated, and what is not

**Validated on hardware (2026-08-26):**

- the feed live at xprs.dev with sha256 per artifact;
- a phone detecting a newer beta — `updateAvailable: true`;
- the mirror pulling both channels (10 artifacts, 456 MB), verifying every
  digest, and seeding them;
- `cmd:file` answered `202` and the whole 56 MB APK crossing to a phone with no
  internet, sha-verified, over five resumed sessions;
- nothing bonded at any point.

**Also validated (2026-08-27), with TANK2 offline and only Bluetooth:**

Chat crosses all three conversation kinds to a phone with no internet.

| kind | direction | result |
|---|---|---|
| Local chat (`#LOCAL`) | TANK2 → C61 | arrived in **27 s**, `bearer: ble`, signed |
| Local chat (`#LOCAL`) | C61 → TANK2 | arrived, `bearer: ble` |
| Global chat (`#GLOBAL`) | C61 → TANK2 | arrived over BLE |
| 1:1 DM (LXMF) | both ways | arrived; the reverse took ~10 min (see below) |

**Why a DM to an offline phone takes minutes.** C61 held a path to TANK2's LXMF
destination `via tcp:use.inertia.chat:4242`, **18 hops**, refreshed 3 seconds
ago — an internet route to a phone with no internet, while `ble5` sat in the
interface list one hop away. That is the stale-pin signature
`reticulum-connections.md` describes: *a `via` naming a medium the peer cannot
be on*. Public hubs keep re-announcing the dead route, so it always looks fresh.

The recovery works and is already wired: a failed delivery calls `pathFailed`,
which drops the route and re-asks —

```
path 0f0871bc via tcp:rns.wisco.network:4242 (12 hops) dropped after failure: lxmf delivery
retry 2 delivered to 0f0871bc over a direct link
```

— but it must fail on each stale hub route in turn before the Bluetooth peer in
the same room wins. **Nothing is broken; the ordering is what costs the
minutes.** Local chat does not suffer this because an XPRS packet is aired on
every bearer rather than routed.

One diagnostic trap worth recording: LXMF-delivered messages land in the chat
store, **not** in the XPRS archive, so `/api/xprs/history` shows nothing and
`/api/rns/inbox` is empty once the wapp has drained it. The conversation list is
the place to look.

**Not yet validated:**

- the in-app **install** of an update that arrived over the mesh (the bench
  phones carry hand-built versionCodes; see §7);
- a second phone fetching from a mirror that is itself a phone, over Reticulum
  rather than Bluetooth;
- the mirror surviving a multi-day soak and its 5+5 retention actually pruning.

**Known limits:**

- Two phones can lose sight of each other for tens of minutes even in the same
  room (`mesh.md` §14.5) — a continuously-advertising ESP32 does not have this
  problem, a five-seconds-a-minute phone does.
- The ESP32 does not participate: it goes deaf during an MSP session, and
  GATT-based file transfer there is deliberately out of scope.
- `XPRS.md` §37's status table still says `cmd:file` is "specified, not
  implemented". It is implemented; that file is byte-identical to the spec repo
  and the correction belongs there.
