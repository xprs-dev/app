# Working in this repo

## Architecture — read before writing code

`docs/architecture.md` governs. Two rules break most often, so they are also
machine-checked by `tool/arch_guard.dart` (pre-commit + CI):

- **Transports are CORE.** BLE5, Reticulum, LXMF, retries, custody and
  store-and-forward live in `lib/`. A wapp hands the core a payload and is
  called back when one arrives; it never decides how bytes travel. If a wapp
  needs a new `hal_*` to make a transport decision, the design is wrong.
- **Nothing blocking on the UI isolate.** No `*Sync` I/O, no `sleep`, no heavy
  crypto/database work in a widget or a service the UI awaits. Platform channels
  (`MethodChannel`, `Ble5Bus`) are main-isolate ONLY.

Run `dart tool/arch_guard.dart` before committing (or `./tool/install-hooks.sh`
once). It fails only on NEW violations; `docs/architecture.md` §5 explains the
baseline. New code never uses the `// arch-ignore:` escape or a re-baseline:
a violation is fixed (rule 4 below).

Transport specifics: `docs/ble5.md` (how bytes leave the device, every byte
budget on the path) and `docs/store-and-forward.md` (delivery to absent peers).

## MUST: architecture.md and performance.md, before AND after writing code

These are standing rules for every session in the xprs tree, every time:

1. **Before** planning or writing any code, read `docs/architecture.md` (in full, including
   "Before and after writing code" at its top) and `docs/performance.md` §8 (at least §8.5
   and §8.31). In the plan, name the architecture.md §3 layer of every piece
   (core, wapp, screen) and how it learns of changes (which event it listens
   to). Do not start coding before this read, even for a small fix.
2. **While** writing: no `Timer.periodic` / `Stream.periodic` under a minute
   (also when the interval is passed by a name), no sleep in a loop, no
   one-shot timer re-arming itself while there is nothing pending. Wait for
   the event that says it happened, with a one-shot deadline; if the event
   does not exist, add it in the layer that knows (architecture.md §3,
   "Change arrives as an event"). The host never compares a wapp's name;
   the wapp declares what it needs.
   Nothing a screen shows waits for a network: it gets what the device
   keeps first, and the network adds to it after. A client of another
   network runs on a worker of its own, and a test with a fake network that
   never answers proves the screen is not waiting (performance.md 8.45).
3. **After** writing, before committing: run the guard
   (`xbuild $HOME/flutter/bin/dart tool/arch_guard.dart`) and
   `test/arch_guard_test.dart` in the app; both must pass with no new
   violation. Then re-read the diff against architecture.md's checklist: the
   guard matches spellings, and a shape it misses is still a violation (widen
   the rule and add its sample to `test/arch_guard_test.dart` the same day).
4. A violation is fixed, never `arch-ignore`d and never baselined, even when
   it is outside the current task. When a baselined line is fixed, shrink the
   baseline (`--baseline`) and check the diff only removes lines.

## MUST: a message left with a station always gets through

Writing to somebody who is away, a station nearby keeping it, and that person
getting it on arrival (with the receipt back to the writer) over Bluetooth
alone is the use case XPRS is valued for (spec/USECASES.md 10). Chat messages
must never stop doing this. The rules and why each exists are
`docs/store-and-forward.md` section 5.5; do not re-implement any of them
another way. A change to the core's custody, mailbox, publisher or BLE code,
or to the firmware's index release, runs `tool/bench_left_with_a_station.py`
on every phone and board on the bench before it is released.

## Sibling repositories

This is the application. Four things it works with live next to it, and the
paths below assume they are checked out as siblings of this directory:

| | |
|---|---|
| `../reticulum-dart` | the library: Reticulum, NOSTR, LXMF, DHT, files, and `XprsCrypto`. A **path dependency** in `pubspec.yaml`, so it must be a sibling or the build fails. Plain Dart; its Flutter BLE half is `packages/reticulum_ble` |
| `../core` | the XPRS core (`xprs-dev/core`, package `xprs_core`): identity, transports, delivery, storage, the receive door — plain Dart that the app and the server both run. Also a **path dependency**. `lib/services/**` here is mostly export shims into it. **Core code goes there, not in `lib/`.** It reaches this app only through `CoreHost` seams, wired in `lib/boot/core_host_app.dart` (docs/architecture.md §2a; `../core/CLAUDE.md`). `tool/arch_guard.dart` scans it with this repo's rules |
| `../apps` | wapp source (`xprs-dev/apps`); `assets/wapps/*.wapp` here are built copies |
| Station firmware (ESP32, nRF52840) | `xprs-dev/firmware` (was `xprs-esp32`), formerly `esp32/` in this repo. `docs/ble5.md` and `docs/lan.md` describe transports with an end in each, so they are kept here AND there and must not drift |

The protocol specification is `../spec/XPRS.md` (the `xprs-dev/spec` repo,
checked out as a sibling) -- it is the ONE canonical copy; the app keeps no copy
of its own. `tool/xprs_corpus.py` regenerates `test/xprs_corpus.json` from it,
and the codec test checks against that corpus -- the whole value of the check is
that it tests against the specification document rather than against another
implementation. Edit the spec in `../spec`, then re-run the tool if a worked
packet changed.

## Running the Linux desktop app

**Automated GUI testing runs invisibly. Only put it on the user's screen when
the user has to look at it themselves.**

Driving the app with `xdotool` on the user's own display steals focus and types
into whatever they are doing. Use a private X server instead:

```sh
Xvfb :99 -screen 0 1400x900x24 &                            # once
DISPLAY=:99 ./build/linux/x64/release/bundle/xprs &        # the app
DISPLAY=:99 xdotool search --class radio.xprs.app      # find its window
DISPLAY=:99 xdotool mousemove --window <id> X Y click 1      # drive it
import -display :99 -window root shot.png                    # screenshot
```

Show it on the real display (`DISPLAY=:0`, no prefix) only when the user needs
to confirm something by eye, or asks to see it.

(`Xephyr :2 -screen 1400x900 -ac` is the middle ground: a nested server in a
window they can minimise. Xvfb is the default; Xephyr only if they want to peek
without giving up their focus.)

## Building

```sh
~/bin/android-build-locked flutter build linux --release     # desktop bundle
~/bin/android-build-locked ./launch-android.sh -- --build-number=<N>
```

Every heavy build goes through `~/bin/android-build-locked` (16GB machine; two
concurrent builds freeze it). Launch the **built bundle** directly rather than
`flutter run` — `flutter run` holds the build lock until the app quits, so a
queued APK build waits on it.

**Every APK is signed with the XPRS release key. Never uninstall to get past
a signature mismatch.** The key exists: `~/.secrets/xprs/xprs-release.jks`
(passwords in `xprs-release-keystore.secrets.txt` beside it) and the repo's
`ANDROID_KEYSTORE_*` / `ANDROID_KEY_*` secrets, used by `release.yml` and
`build-android.yml` alike (`docs/f-droid.md` §5, certificate SHA-256
`2a4b4625…f7ec2d2`). A local build signs with it through
`android/key.properties`. `INSTALL_FAILED_UPDATE_INCOMPATIBLE` means an APK was
built WITHOUT that key: fix the build (or re-sign it with `apksigner` and the
keystore), never `adb uninstall`, which wipes the person's profile, chats and
keys on the phone. Check before installing:
`python3 tool/apk_cert.py x.apk` must print `2a4b4625…` (keytool reads only
v1 JAR signatures and prints nothing for these APKs).

Android installs need a versionCode above the installed one (`adb shell
dumpsys package com.xprs.app | grep versionCode`), and other sessions may be
installing to the same phone. A split APK's versionCode is `--build-number` x
10 plus an ABI digit (arm64: N x 10 + 2; `android/app/build.gradle.kts`), so N
has to beat about a tenth of the installed code. A large N keeps the phone
off the release track (releases use the commit count; `releases.md` §6).

### A build that vanishes was killed, not broken

`earlyoom` runs here with `--prefer=(java|dart|kotlinc?|aapt2|R8|gradle)`, so
when free RAM dips it shoots **the build** first. The symptom is not an OOM
message: it is "Gradle build daemon disappeared unexpectedly", a `flutter build`
that exits non-zero after ~20s, or a wrapper that hangs forever. Before hunting
a compile error, check whether anything is still running at all.

Ceilings are therefore deliberately low, and raising one makes builds *less*
reliable here, not more:

- `~/.gradle/gradle.properties` (machine-wide, NOT in the repo) — 1g heap,
  Kotlin in-process, 2 workers. This is where this machine's squeeze belongs,
  and it **overrides** the repo, so check it first when the numbers do not
  match what you expect.
- `android/gradle.properties` (in the repo) — a ceiling that must compile on
  EVERY machine, CI included. Do not put this laptop's numbers here: they were
  copied in once, and `:app:compileReleaseKotlin` then died on GitHub Actions
  with an `InvocationTargetException` — a Kotlin worker OOM that never prints
  "OutOfMemory". The machine-wide file already overrode it locally, so the
  repo copy bought this box nothing and broke the release build.
- `launch-android.sh` builds only the ABIs of the phones actually attached.
  `--split-per-abi` alone builds three, and two of those AOT compiles are the
  ones that push the machine over.

`tool/build-peak.sh <command>` reports peak build RSS when you need the number
rather than a guess.

**A timed-out build leaves its wrapper holding the flock**, and the next build
then blocks on "Another Android build is running". Kill the orphan by PID —
never `pkill -f`, which matches the wrapper's own command line and kills the
shell issuing it.

## Wapps

Wapp source lives in `../apps` (the `xprs-dev/apps` repo), not here;
`assets/wapps/*.wapp` are built copies. Ship chain:

```sh
cd ../apps/<name> && WASI_SDK_PATH=~/temp/wasi-sdk make          # -Werror
cd ../ && WASI_SDK_PATH=~/temp/wasi-sdk ./build-archive.sh <name>
cp binaries/<name>/<name>-<version>.wapp ../app/assets/wapps/<name>.wapp
```

Bump `manifest.json` version or installed copies never update.

`assets/wapps/` ships in the APK too, so it must hold no native executables
(`test/bundled_wapps_no_executables_test.dart` fails if it does). A wapp with
desktop-only binaries (mp4player's `bin/ffmpeg-*`) goes to `desktop/wapps/` in
full, with a copy minus `bin/` in `assets/wapps/`. Linux and Windows bundles
install `desktop/wapps/`, and seeding prefers it.

## The remote API is off by default

Every `/api/...` check (status, log, bearers, archive) needs Settings > Remote
control API turned on first, on each device, and again after `adb uninstall` or
a data wipe. It listens on 127.0.0.1 only unless its owner also switches on "Allow from the
local network" on the same page: then it answers private addresses that carry
the key shown there (`?key=` or `X-XPRS-Key`), and the page shows the whole
address with a copy button (`lib/services/remote_api_access.dart`). Without
that switch, reach a phone through `adb forward`. Headless desktop stations set
`"flutter.remoteApi.enabled": true` in `~/.local/share/xprs/shared_preferences.json`.
`docs/validation.md` has the details and what "off" looks like.

## Debugging a wapp

`hal_log` from a **foreground page engine does not reach LogService**, so it
never shows in `/api/log` — only background-engine logs do. A wapp's own
`$type:"log"` panel (e.g. Mail's Status screen) is the reliable window into
what the page engine is doing.

The host logs every user-triggered command as `wapp <name>: cmd <command>`,
which distinguishes "the UI never sent it" from "the wapp ignored it".
