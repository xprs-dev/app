# Performance

How XPRS burns CPU and memory, what we fixed, how to measure it, and what is
still on the table. Written after a day that started with the app frozen solid
for hours on a phone and ended with it idling at 8% of a core.

Everything here is measured, not assumed. Where a number appears, the method
that produced it is given, because **the wrong method produces confident
nonsense** — see [Measurement discipline](#measurement-discipline).

---

## 1. The architecture, in CPU terms

XPRS runs a full Reticulum node, a NOSTR relay/engine, a BLE mesh and a WASM
wapp runtime inside a Flutter app. Almost all of that used to sit on the **UI
isolate**. It doesn't any more:

| Isolate | Owns | Spawned by |
|---|---|---|
| `main` | UI, wapp engines, LXMF/files/relay subsystems, all the zx stores except the NOSTR feed | Flutter |
| `rns-transport` | RnsTransport: announce validation, dedup, path table, transit forwarding, rebroadcast, passive governor | `RnsTransportClient.spawn` (`rns_transport_engine.dart`) |
| `rns-crypto` | Every hot Curve25519 op (verify / sign / derive / ECDH / keygen), keypair cache, bounded queue | `_CryptoWorker` (`rns_crypto.dart`) — one per isolate that uses RnsCrypto, so there are normally two |
| `rns-files` | File links: their encryption, pieces and hashes, serving, whole-file fetches (§8.58) | `FilePlane.spawn` (`file_plane_io.dart`) |
| `rns-direct` | Direct lanes (WebRTC: DTLS and SCTP in Dart); started with the first lane, ended a minute after the last | `DirectLanes` (`direct_lanes_io.dart`), by `rns-files` |
| `nostr-engine` | Public-relay firehose: WS receive, decode, verify, `nostr_feed.zx`, like/reply tallies | `NostrClient.spawn` (`nostr_engine.dart`) |
| `i2p` (opt-in) | The I2P node | `i2p_worker.dart` |

Two things follow from this and are easy to forget:

1. **Main-isolate metrics can look perfectly clean while a worker burns a
   core.** The task monitor only measures main. A worker at 100% shows up as
   *zero* stalls and *zero* task CPU. This actually happened — see §3.2.
2. **Radios stay on the root isolate.** BLE5 and WiFi-Direct are plugin
   (MethodChannel) bound and cannot move; there is no
   `BackgroundIsolateBinaryMessenger` anywhere in the tree. Anything that needs
   them bridges raw bytes over ports. That is why the transport engine registers
   the owner's sockets/radios as *external* interfaces rather than owning them.

---

## 2. Telemetry — read this before profiling anything

All of it lands in the in-app log ring, served by `GET /api/log`. None of it
needs a debug build.

| Line | Source | Tells you |
|---|---|---|
| `perf: main isolate stalled ~Nms` | `main.dart` 500ms heartbeat | The UI event loop blocked for N ms. Steady state should be **zero**. |
| `perf: cpu tasks total …` | `TaskMonitorService.startCpuSummary` | Per-task **main-isolate** CPU, ranked, every 60s. |
| `perf: crypto-worker edVerify=… x25519Gen=… edSign=…` | `RnsCrypto.drainCryptoStats` | Curve25519 ops per minute **by type**. The composition is the diagnosis (see §3.4). |
| `perf: nostr-engine seen=… stored=… reactions=… profileLookups=…` | `NostrRelayHub.drainEventStats` | Relay firehose volume + how much database work it is provoking. |
| `perf: rns-transport announces/s=… paths=… passive=…` | `RnsService` | The announce flood the transport engine is chewing. |
| `perf: <task> tick took Nms` | `TaskMonitorService.reportSuccess` | Any monitored tick over 48ms. |
| `vmService` in `GET /api/status` | `main.dart` + `LogService.vmServiceUri` | The Dart VM service URI **with its auth token**. |

**Why `vmService` is pinned in `/api/status`:** when the app wedges, live isolate
stacks are the only way in, and the URI scrolls out of both logcat and the log
ring within minutes on a busy node — gone exactly when you need it. It is now
always one request away.

### Getting live isolate stacks / heaps

```sh
adb forward tcp:13456 tcp:3456
URI=$(curl -s http://127.0.0.1:13456/api/status | python3 -c "import json,sys;print(json.load(sys.stdin)['vmService'])")
PORT=${URI#http://127.0.0.1:}; PORT=${PORT%%/*}
TOKEN=$(echo "$URI" | sed "s|http://127.0.0.1:$PORT/||;s|/$||")
adb forward tcp:14990 tcp:$PORT
# then talk JSON-RPC to ws://127.0.0.1:14990/$TOKEN/ws :
#   getVM, getStack, getMemoryUsage, getAllocationProfile, pause/resume
```

`getStack` on a paused isolate is the poor-man's profiler and it found two of
the bugs below. **The CPU profiler (`getCpuSamples`) is compiled out of our
debug builds** and returns "Profiler is disabled"; `setFlag('profiler', true)`
reports success but still yields zero samples. Don't burn time on it.

**A profiled isolate showing 0 frames while its thread burns 100% CPU means it
is inside a native FFI call** (wasmtime; SQLite was one until the zx stores)
— the Dart profiler cannot see
those frames. That signature is itself the clue.

---

## 3. Fixed: what was actually wrong

### 3.1 The freeze (`rns_crypto.dart`)

The app hard-froze for hours: main thread pegged, one DartWorker at 100% whose
**TID rotated**, heap climbing, event loop dead.

Cause: `ed25519Verify` was doing `Isolate.run` **per verification**, serialized
through a cap-1 semaphore with an **unbounded waiter queue**. Per-verify isolate
spawn/teardown churned the main isolate (hence the rotating worker), and the
backlog held key/message copies alive (hence the heap → GC spiral).

Then, with verifies offloaded, live stacks caught main *inside* `ed25519Sign`'s
per-call keypair derivation, and then inside `x25519Generate` — the responder's
ephemeral keypair for **every inbound link request**.

Fix: **one persistent `rns-crypto` worker isolate** for all of it, keypair cache
by seed, bounded pending map. Inbound verifies shed under backlog (fail closed —
a forged signature can never pass); our own ops queue with backpressure.

> **Rule: never `Isolate.run` per item on a hot path.** The spawn/teardown cost
> lands on the caller and an unbounded backlog is a memory leak with extra steps.
> Use one long-lived worker + a bounded queue.

### 3.2 The pegged core with nothing to show for it (`nostr_engine.dart`)

A DartWorker sat at 100% while *every* counter said idle. Invisible to the Dart
profiler because it was inside native sqlite (before zx). Three causes, all **work redone
forever**:

- **`_syncMyFollows()` ran on every 400ms tick**: a database query for our kind-3
  contact list, then a re-parse of every `p` tag in it (contact lists routinely
  carry thousands). The dedup guard suppressed only the outbound *message* —
  never the work. Now gated on the stored event: the hub flags it dirty when a
  new kind-3 of ours actually lands.
- **Profile lookups cached only hits.** Every author whose kind-0 never arrives —
  most of a public firehose — was re-queried against the database on every tick,
  forever. Now misses are remembered too (5-min retry), and lookups per tick are
  bounded.
- **Reaction receipts were persisted for the entire kind-7 firehose** (a
  regression introduced the same day): one unbatched INSERT per inbound reaction,
  *ahead of the rate cap*, for rows nobody would ever read. Now persisted only
  for posts we actually track — exactly the ones the UI shows.

> **Rule: cache the miss, not just the hit.** A cache that only remembers
> successes re-does the failure forever, and failures are the common case on a
> public network.

### 3.3 The log ring held ~50MB (`log_service.dart`)

Allocation profiling found ~50MB of heap in ~2,200 giant strings. The 2,000-line
ring retained full announce dumps, and profile announces embed **base64 avatars**
— single lines ran tens of KB (UTF-16 for anything with an emoji). That standing
heap kept old-space GC churning: the residual ~1s stalls after the isolate
migration. Lines are now capped at 512 chars with an elided-byte marker.
Reclaimed ~300MB RES.

### 3.4 The idle-node CPU: a keypair we threw away (`rns_link.dart`)

Screen-off CPU sat at 17–44% of a core on an *idle* node. The crypto counters
gave it away by their **composition**:

```
perf: crypto-worker x25519Gen=37 edGen=37 x25519Shared=29 edSign=33 edVerify=16
                    ^^^^^^^^^^^^^^^^^^^^^ identical counts → paired → a full keypair mint
```

~37 link handshakes/minute — peers across the network querying this phone's
relay index, and the log showed most answered `relay: answered REQ -> 0
event(s)`. Each handshake cost **four Curve25519 scalar multiplications** in pure
Dart.

One of the four was pure waste: the per-link Ed25519 keypair's **private half is
never used**. The proof is signed with the *identity* key (`rns_link.dart`
`buildProof`); the ephemeral `_edPub` only ever goes onto the wire. We minted a
full keypair per link to produce a key we immediately discarded.

Fix: share one ephemeral Ed25519 public key across links, rotated every 10
minutes so it stays short-lived rather than a permanent cross-link identifier.
The **X25519 pair stays fresh per link** — it is the ECDH half and reusing it
would destroy forward secrecy.

**Screen-off CPU: 17–44% → 8% of a core.**

### 3.5 Smaller, still real

- **Image cache**: Flutter's default is 100MB / 1000 images — desktop-sized. The
  launcher's carousel feeds it full-resolution network photos. Capped to 32MB /
  100 on Android+iOS (`main.dart`).
- **Wapp SVG icons were re-read from disk on every build** (a platform-channel
  round trip per tile, per frame — 700ms build frames while dragging the app
  sheet). Cached and prewarmed after the scan.
- **discoF subscription leak**: the NOSTR discovery fetch created a subscription
  every 3s and never unsubscribed. The filter set grew forever and every inbound
  event paid an O(subs) match. TTL-reaped at 30s.

---

## 4. Measurement discipline

**This section exists because ignoring it produced a confidently wrong
conclusion.** Mid-investigation, a 45-second A/B "showed" the background chat
wapp cost 78% of a core. Proper 5-minute windows: chat running **17%**, chat
stopped **18%**. Chat costs essentially nothing. The 45s windows had landed on
bursts.

Rules:

1. **App CPU is bursty. Use ≥5-minute windows for any CPU claim.** Anything
   shorter is noise. Announce floods, DHT replication and relay queries arrive in
   clumps.
2. **Measure screen-OFF for battery claims,** and *verify* the screen is actually
   off — the human may have woken the phone:
   ```sh
   adb shell dumpsys power | grep -o "mWakefulness=[A-Za-z]*"   # want: Asleep
   ```
   Screen-on adds ~5% raster + GPU purely from the carousel animating. That is
   not a bug; it is a screen being on.
3. **Read process CPU and per-thread CPU in ONE device-side command.** Iterating
   `/proc/$PID/task/*` over adb takes long enough that the process window and the
   thread windows no longer line up, and the totals stop reconciling.
   ```sh
   adb shell "P1=\$(awk '{print \$14+\$15}' /proc/$PID/stat)
     for t in /proc/$PID/task/*; do echo \"A \$(basename \$t) \$(cat \$t/comm) \$(awk '{print \$14+\$15}' \$t/stat)\"; done
     sleep 300
     P2=\$(awk '{print \$14+\$15}' /proc/$PID/stat)
     for t in /proc/$PID/task/*; do echo \"B \$(basename \$t) \$(cat \$t/comm) \$(awk '{print \$14+\$15}' \$t/stat)\"; done
     echo \"PROC \$P1 \$P2\""
   ```
   Ticks are 100/s; `delta*100/(seconds*100)` = % of one core.
4. **A/B by turning things off.** `POST /api/wapp/stop {"wapp":"chat"}` is the
   cleanest lever the app has. Just do it over long windows.
5. **Thread names matter.** `.xprs.aurora` is the platform/main thread,
   `1.raster` is Flutter's rasteriser, `DartWorker` are isolate threads (the VM
   pool reuses them, so a name does not identify an isolate), `mali-*` is the GPU
   driver.

### 4.1 Measure a CLEAN process, or measure nothing

Every one of these produced a wrong number that I believed for a while.

6. **`force-stop` before you measure. Stopping the wapps is not enough.** Background
   services keep running, and worse, the debug API leaves wreckage behind:
   after a few `POST /api/wapp/stop` + `/start` cycles, a `DartWorker` sat at
   **~105% of a core and stayed there with every wapp stopped**. Only a full
   `am force-stop` cleared it. So a measurement taken after A/B-ing wapps through
   the API is measuring the leak, not the app.
   ```sh
   adb shell am force-stop com.xprs.app
   adb shell pidof com.xprs.app        # must print nothing
   adb shell am start -n com.xprs.app/.MainActivity
   ```
7. **Never quote CPU from a `--profile` build.** It has the VM service, an
   unoptimised-ish AOT, and observatory overhead. A profile build read **106%**
   where the release build on the same code, same phone, same window read **5.8%**.
   Profile builds are for *finding* a hot isolate, never for *quantifying* one.
8. **Let it settle.** Boot is a storm — announce flood, NOSTR history replay,
   database backfill, wapp seeding. Give it **5 minutes after launch** before the
   measurement window starts, or the number is the startup cost, not the idle cost.
9. **A wapp's tick time is NOT its cost.** The task monitor reports
   `wapp.bg.messages=103ms(0.2%)` — that is only what the tick burned on the main
   isolate. The work a wapp *provokes* through the HAL (a relay fetch, a profile
   subscription, a database write) lands in **other isolates** and is invisible in
   that line. A wapp can read 0.2% and still be the reason a `DartWorker` is
   pegged. Attribute by bisecting with `force-stop`, not by reading the tick.
10. **A pegged isolate with ZERO Dart frames is inside native code.** `getStack`
    across every isolate returning nothing, while a `DartWorker` burns a core, is
    the fingerprint of **FFI — wasmtime (SQLite too, before zx)**. The Dart profiler cannot see it.
    Do not conclude "the profiler shows nothing, so nothing is wrong".

### 4.1.1 The wapp-page CPU leak — mostly fixed, not fully (2026-07-12)

Opening and closing ONE wapp page took an idle phone from 8% of a core to 50%,
permanently, screen off. Every user who opens a wapp hit it.

**Cause: a wapp's NOSTR subscriptions outlived its engine.** The engine is
disposed and recreated on every page open/close (the page takes the engine over,
then hands it back). `WappEngine.dispose()` reclaimed subprocesses and file
handles but not subscriptions, so each cycle left one live in the hub forever —
still re-querying relays, still paying a **secp256k1 Schnorr verify per event**.
Chat made it acute by subscribing to bare group names as tags (`t:NEWS`), i.e.
the public relays' `#news` firehose.

**How it was found** — the method matters more than the bug:

1. Process at 109%, one `DartWorker` at ~104%, `getStack` empty on every isolate.
   The empty-stack fingerprint says *native/FFI*, which pointed at sqlite. **That
   was a red herring.**
2. **Pause each isolate in turn and watch the process CPU.** Pausing
   `nostr-engine` dropped it 109% → 6%. Nothing else mattered. This is the single
   most useful trick in this file: it names the culprit in one minute, without a
   profiler.
   ```python
   rpc('pause', {'isolateId': iso['id']}); measure(); rpc('resume', …)
   ```
3. `getCpuSamples` on *that* isolate (profile build, `setFlag profiler=true`):
   all of it in `_BigIntImpl._binaryGcd` / `modPow` — signature verification, not
   sqlite.

Measured on C61, release, screen off (verified), 7-minute windows:

| | idle | after one page open/close |
|---|---|---|
| before | 8.1% | **50.1%** (persistent) |
| after `dispose()` closes the subs | 6.0% | 25.3%, decaying to 17.6% |

**Still open.** The subscription leak was the main mechanism but not the whole of
it: a page cycle still leaves CPU elevated. Remaining suspects: other per-engine
host resources `dispose()` does not reclaim, and the re-query burst each resumed
subscription pays on start.

### 4.2 The battery-drain patterns to look for

The two real drains found so far were both **a cheap call in a hot loop**, not an
expensive algorithm:

- **A HAL call that does more than it says.** `hal_nostr_profile` reads a cache
  *and subscribes to the peer's kind-0*. Calling it every tick for every peer
  whose name was missing asked the host to re-fetch a profile that was never
  coming, ~40×/minute, forever — all of it landing in the NOSTR engine isolate.
  Fixed by throttling to once a minute. **A cosmetic value never deserves a hot
  loop.**
- **Polling on a timer nobody chose.** Feed/relay polls default to seconds because
  that is what feels responsive while developing. On a phone in a pocket, the
  screen is off and nobody is reading the feed: a poll interval is a battery
  setting, not a freshness setting. See §6.5.

Rule of thumb before adding any periodic work: *what does this cost per hour with
the screen off, and who is awake to see the result?*

**A storage cadence is not a UI cadence.** `XprsArchive` flushes to its store
every 20 s and fires `core.archive` from the flush — right for the disk, and
it was the only way the Social wapp learned that its own post existed, so a
person waited up to twenty seconds to see their own words. What a screen needs
is the packet, and the core already publishes that on `xprs.<type>` the moment
it has it. Keep the flush where it is; take the UI out of its path.

**And the same rule for the receive funnel: no preference read per packet.**
Deciding what to archive used to read `xprs.archive` (and, on the internet
lane, the always-on flag) as each packet arrived. `XprsIngest` now holds an
immutable `XprsArchivePolicy` snapshot, refreshed by the handful of writers
that can change it (`reloadPolicy()`), and the funnel reads fields off it. The
follow tier is a `Set<String>` of callsigns pushed in by `RnsService` for the
same reason — a lookup, never a key derivation. A preference read, a bech32
encode and a callsign derivation are all "cheap", and all three were about to
happen on every frame this device hears.

---

## 5. Build & device traps (each of these cost real time)

- **A platform difference can turn a budget off, silently.** (SQLite days;
  the zx stores count logical bytes now, the lesson stands.) `PRAGMA
  page_count` returns an **INTEGER on desktop sqlite and a STRING on Android**.
  Three callers here read it as `.values.first as num`, caught the cast failure
  and returned **0**: the Archive screen said "0 B" over 156,000 packets — the
  visible half — and the gossip table's byte budget compared 0 against its cap,
  so it never evicted anything on phones, the devices with least room. Read
  both shapes through `lib/services/db_bytes.dart`, and keep the distinction it
  makes: **null is "would not say", never "empty"**. A cap that can never be
  exceeded is a cap that does nothing, and nothing logs it. Whenever a number
  drives eviction, print it once on a real device before believing the budget
  runs.
- **`adb uninstall` WIPES app data.** The identity survives (`identity-backup.json`
  in shared storage → "Restore <callsign>" card on next launch), **wapp data does
  not**. Do not reach for uninstall to resolve an install conflict.
- **The CI/release build is signed with the release key.** A debug APK cannot
  update it (`INSTALL_FAILED_UPDATE_INCOMPATIBLE`). Build a **release-signed**
  APK instead and it updates in place, data intact.
- **versionCode**: debug builds are `278` (from `pubspec.yaml`), the CI release is
  `21541+` → `INSTALL_FAILED_VERSION_DOWNGRADE`. Pass
  `--build-number=NNNNN` (higher than installed).
- **Profile builds are now release-signed** (`android/app/build.gradle.kts`), so
  they update an installed release in place *and* carry the Dart VM service at
  release-grade AOT speed. **This is the build to profile with** — debug numbers
  are distorted by JIT (~45MB of extra heap in `Instructions`/`Code`/`ICData`
  alone).
- **`cd android` inside a shell persists across commands.** `build/` then resolves
  to `android/build/` and the APK looks "missing" while Flutter cheerfully reports
  it built.
- **`adb monkey` injects a random tap** after launching. Use
  `am start -n com.xprs.app/.MainActivity`.

---

## 6. Open ideas, roughly by value

### 6.1 Native crypto (the big one)

The remaining ~90 crypto ops/min (x25519Gen + x25519Shared + edSign + edVerify)
are *inherent* to answering link handshakes — with **pure-Dart curve math**, tens
of ms each. `cryptography_flutter` swaps in platform BoringSSL/Conscrypt behind
the identical `cryptography` API: same algorithms, same wire bytes, typically
10–100× faster. It would collapse essentially all remaining crypto CPU and make
the whole shed/budget apparatus mostly unnecessary.

Against it: it adds a native dependency, and the package header states the design
principle "*All pure Dart, no native binaries*" (chosen for portability —
desktop, web, and wire-compat confidence). This is an **architecture decision, not
a patch** — hence flagged here rather than taken.

If adopted: keep the pure-Dart path as the fallback (`cryptography` already does
this), and verify wire compatibility against the Python reference before shipping.

### 6.2 The handshake tax — SOLVED by connectionless probes (NPD)

*This section was an open question. It now has an answer, kept here because the
reasoning generalises.*

We were answering strangers' relay queries — 98 times out of 98 with **zero
events** — and paying a full Curve25519 link handshake for each.

The fix is not to refuse the queries (peers legitimately fetch our posts and
profile that way). It is to answer them **without a link**, and to answer "I have
nothing" with **silence**:

**NPD — NOSTR Probe Datagram** (`reticulum-dart/lib/src/util/npd.dart`): a
connectionless PLAIN Reticulum packet carrying a query encrypted to the target's
**NOSTR npub**.

The insight that makes it free:

| | key material | can the ECDH be cached? |
|---|---|---|
| Reticulum link | **ephemeral** per link | **No** — 2 scalar mults + a signature, *every query, forever* |
| NPD | **long-term** (our nsec × their npub) | **Yes** — one secp256k1 mult per peer, *ever* |

After first contact with a peer, an exchange is symmetric AES only: **zero
asymmetric crypto**. And a node holding nothing sends **no packet at all**.

Design points worth keeping in mind:

- **Silence is the signal.** A reply *implies* the peer has data. Honest cost: a
  dropped packet is indistinguishable from "nothing" — acceptable because these
  queries re-run on the feed's refresh cycle, so a lost probe costs freshness,
  never correctness.
- **The cleartext header is deliberate** (`magic/ver/type/senderPub/replyDest/nonce`):
  traffic stays classifiable on the wire while its *contents* stay encrypted.
- **Encrypt-then-MAC, over the header too.** AES-CBC is malleable, and the header
  carries `replyDest` — without a MAC over it, an attacker could aim our reply at
  a victim and turn every probe into an amplification vector.
- **A nonce is mandatory**: the transport dedups by packet hash, so two identical
  probes would otherwise be silently dropped. The reply *echoes* it, which is how
  an answer finds its waiting query with no per-peer state.
- **Capability-negotiated** (`RelayCap.probe` in the relay announcement) so old
  nodes keep getting links and interop is preserved with no timeout guessing.
  **Leaves advertise it too** — a leaf still answers queries about its own posts,
  and is the node that can least afford handshakes.
- **NOT for private mail.** Static-key ECDH has no forward secrecy (the same
  property NIP-04 DMs already have). Fine for queries about *public* NOSTR data;
  that is exactly why LXMF is out of scope.

Also fixed alongside: `RelayNode._accept` / `_acceptDhtLink` did **no link-id
dedup** and ran *ahead* of the transport's packet dedup, so one peer's single
LINKREQUEST arriving on N interfaces bought **N full handshakes**. Duplicates now
re-send a cached proof (re-calling `buildProof` would sign again).

Measured, two devices, release-grade AOT:

```
perf: npd silent=6 answered=1 replay=2 badmac=0 ratelimited=0
```

`silent` = real inbound queries answered with no link, no handshake, no packet.
On the node whose peer supports probes, link handshakes fell to `x25519Gen=3`/min
and relay REQs served over links dropped to 1.

**Multi-hop through a reference `rnsd` hub: PROVEN.** This was the one assumption
the design rested on that could not be checked by reading our own code — the
intermediaries are Python RNS, not us. Tested with C61 on home Wi-Fi
(`192.168.178.0/24`) and TANK2 on a phone hotspot (`172.20.10.0/24`), mutually
unreachable at IP level, so every packet between them had to traverse a public
hub:

```
C61   RNS: npd tx req to 33603ff5 via tcp:use.inertia.chat:4242 hops=2
TANK2 RNS: npd rx req  from eebc6d47 via tcp:use.inertia.chat:4242 hops=1   <- arrived, MAC ok
C61   RNS: npd rx have from 1b4e5d36 via tcp:use.inertia.chat:4242 hops=1   <- reply came home
C61   RNS: npd answer from 33603ff5
perf: npd silent=1 answered=1 replay=0 badmac=0 ratelimited=0
```

Reference RNS forwards PLAIN by `transport_id` + destination table without
regard to dest type, and does not mangle the payload (`badmac=0` end to end). The
connectionless-SINGLE fallback is **not needed**.

**Still open:** the benefit on the *responder* side only fully arrives as the
network updates — old peers keep opening links until they carry `RelayCap.probe`.

### 6.2.1 The bug this test uncovered: a stale "fastest medium" pin

The multi-hop test could not even start, because C61 could not reach TANK2 by
**any** transport — link, LXMF, or PLAIN. Not a PLAIN problem: a routing bug.

`RnsTransport._identityFastVia` pins an identity to the fastest interface it has
been heard on, so a co-located peer is reached over the LAN even when that one
destination's (lossy, broadcast) LAN announce was missed. The pin was
**permanent**. When a peer *leaves* the LAN, every hub-heard announce was still
rewritten back to `via: lan, hops: 1, nextHop: null` — aiming all its traffic at
a network it had left.

It could not self-heal, because the path-preference rule refuses to replace a
faster-ranked (LAN) entry with a slower-ranked (hub) one: the dead path outranked
the live one **forever**, and the peer stayed unreachable until the app restarted.

Two things kept it invisible:
- the rewrite refreshes `updatedMs`, so the dead path looks *fresh* (`ageMs` of a
  few seconds) — this is what fooled the first diagnosis;
- `existing.via == via`, so it never logs a path transition.

`/api/rns/route` is what exposed it: `via: lan, hops: 1` for a peer on a
different subnet is a contradiction — the phones could not even ICMP each other.
**A `via` that names a medium the peer cannot possibly be on is the signature of
a stale pin.** This is almost certainly the same bug as the original "TANK2 shows
zero devices until the app is killed" report; restart-clears-it is its fingerprint.

Fixed in `rns_transport.dart`: the pin is now **evidence, not a fact** — it
carries a last-heard-on-that-interface timestamp (12-min TTL, comfortably beyond
the 5-min worst-case announce cadence) and a miss counter (4 announces heard on a
slower medium with none on the pinned one). On expiry the paths it pinned are
**actively demoted** (`_demoteIdentityPaths`) — dropping the pin alone is not
enough, precisely because of the rank rule above. A false demote is cheap (traffic
takes the hub: slower, but *working*); a false pin is a black hole. It errs toward
demoting.

Locked by `reticulum-dart/test/path_pin_staleness_test.dart`, which fails on the
pre-fix code and passes after — including the case that must NOT regress: a peer
still on the LAN keeps its fast path despite interleaved hub announces.

> Note on the device evidence: the deploy restarted both phones, which *also*
> clears the pin, so the live LXMF-now-succeeds result does not by itself isolate
> the fix from the restart. The unit test is what discriminates. The remaining
> device check is the self-heal *without* a restart: form the pin on a shared LAN,
> move one phone to another network, confirm it recovers within the TTL/miss
> window.

### 6.3 Cheap wins not yet taken

- ~~**Pause UI-only timers when the app is not visible.**~~ Taken: the status
  bar and the carousel are lifecycle-gated now (`LauncherVisibility`), and every
  `BackgroundService` coalesces its ticks to the power tier (§8.11).
- **`nostr-engine` pushes a relays snapshot every 400ms tick** whether or not it
  changed. Send on change.
- **`RnsService` still owns the LXMF / files / relay / DHT subsystems and ~10
  zx stores on main.** After the transport migration the main isolate idles,
  so there is *no measured reason* to move them — recorded here so nobody
  "optimises" it on instinct. Revisit only if a measurement says so.

### 6.4 Explicitly NOT worth doing (measured)

- **Moving background wapp WASM engines to a worker isolate.** The background
  chat wapp's tick costs **0.2–0.3% of main**. Doing this means routing ~114
  main-isolate singleton touchpoints through port bridges *inside the messaging
  path* — a real risk of dropped messages — to reclaim a third of a percent. The
  WASM runtime (`wasm_run`/wasmtime) is synchronous and runs on the calling
  isolate, and the HAL is soaked in `RnsService.instance` (61 references),
  `ProfileService`, `BleService`. Several HAL calls are *synchronously* answered
  from main state (`hal_rns_available`, `nostr_subscribe`, `event_recv`) and have
  no cheap port equivalent. **Don't revive this without new data.**

---

### 6.5 Poll intervals are battery settings, not freshness settings

Every poll interval in this app was originally chosen by how it *felt at a
desk with the app open*. That is the wrong question. The phone spends its life in
a pocket with the screen off and nobody reading the feed, and a poll that runs
"just in case" runs ~8,640 times a day.

What was actually there:

| Poll | Was | Now |
|---|---|---|
| NOSTR discovery-feed fetch (`nostr_relay_hub`) | **every 3 s** | 10 min |
| Reticulum NOSTR relay re-query (`nostr_rns_client`) | every 30 s | 10 min |
| Hero/novelties drain (local buffer, no network) | every 20 s | 1 min |

`kNostrPollInterval` (reticulum-dart, `nostr_relay_hub.dart`) is the one knob.

Two things make the slow interval free of any UX cost, and both are the point:

1. **The `wss` relays PUSH.** A live subscription delivers a post the moment a
   connected relay has it. The polls above are only for the transports that
   *cannot* push (a Reticulum relay is request/response) and for the discovery
   query. Slowing them delays nothing that a relay would have pushed anyway.
2. **Every poll fires once immediately, then settles into the interval.** A cold
   start fills the feed at once; the interval only governs how often we go *back*.
   Get this wrong (timer-only, no immediate call) and a 10-minute interval means
   a blank hero for 10 minutes on first launch.

The general rule, before adding any periodic work: **what does this cost per hour
with the screen off, and who is awake to see the result?** And before that one:
**is there an event that already says when it happened?** There nearly always
is, and then there is no interval to choose (§8.31).

---

## 7. Current numbers (C61, release-grade AOT, busy public hub + BLE peer)

| | frozen (before) | now |
|---|---|---|
| main-isolate stalls | wedged solid | **0** |
| main thread CPU | ~100% pegged | ~0–7% |
| screen-off process CPU | — | **8% of one core** |
| RES | 890MB, climbing | ~250–300MB, flat |
| `/api/log` during load | dead | alive |

Regressions to watch for, in one command:

```sh
curl -s http://127.0.0.1:3456/api/log?n=800 | grep -aoE 'perf: [^"]*' | tail -20
```

If `main isolate stalled` reappears, or `crypto-worker` shows a paired
`xGen`/`edGen` count again, or `nostr-engine profileLookups` climbs — something
regressed to a pattern documented above.

---

## 8. Adding new work without regressing any of this

Everything above was paid for once. This section is how to not pay for it again.
It is the design half of the file: §1–7 say what went wrong, §8 says how to add a
new subsystem, background task, or wapp so it never joins that list.

### 8.1 New CPU work goes off the UI isolate — decide it up front, not after a freeze

The freeze in §3.1 and the pegged core in §3.2 were both **work on the wrong
isolate that nobody chose to put there** — it landed on `main` because that is the
default and moving it later is surgery. The isolate table in §1 is the shape to
extend, not the shape to fight.

The decision rule, before writing the work:

- **Touches a Flutter plugin / MethodChannel (BLE, WiFi-Direct, path_provider,
  shared_preferences, audio)?** It **must** stay on the root/main isolate — there
  is no `BackgroundIsolateBinaryMessenger` in this tree (§1.2). Bridge raw bytes to
  a worker if the *processing* is heavy, exactly as `RnsTransport` registers the
  owner's sockets/radios as *external* interfaces and the worker only ever sends
  `['tx', label, bytes]` back to main for the actual I/O.
- **Pure CPU (crypto, parsing, large store scans, compression), no plugins?** It belongs on a
  worker isolate. Two idioms already exist — copy one, don't invent a third:
  - **One-shot heavy call inside an existing tick:** `BackgroundService.runOffThread(fn)`
    (= `Isolate.run`) in `services/background_service.dart`. For a *single* offload,
    not a hot path.
  - **A stream of items on a hot path:** a **long-lived worker + bounded queue**.
    This is the §3.1 rule made concrete: never `Isolate.run` per item — the
    spawn/teardown cost lands on the caller and an unbounded backlog is a memory
    leak with extra steps.

> **The worker boilerplate (one shape for all of them).** `ReceivePort` in the
> owner → `Isolate.spawn(entrypoint, port.sendPort, debugName: 'my-worker')` →
> the entrypoint's **first** message back is its own `inbox.sendPort` (the
> handshake) → the owner stores that as its command port and completes a `ready`
> Completer → all later traffic is tagged `List`s, request/response correlated by an
> incrementing int id + `Map<int, Completer>` → register `iso.addOnExitListener` so
> a crash fails the backlog and allows a lazy respawn. Reference implementations:
> `rns_crypto.dart` `_CryptoWorker` (request/response pool with `_shedCap`/`_hardCap`
> back-pressure), `rns_transport_engine.dart` `RnsTransportClient.spawn` (long-lived
> engine + external-interface radio bridge), `nostr_engine.dart` `NostrClient.spawn`.
> All three live in the sibling `reticulum-dart` package.

> **Rule: a worker at 100% is invisible to the main-isolate metrics (§1.1).** When
> you add a worker, add its telemetry line to `TaskMonitorService.startCpuSummary`
> the same day — a `perf: my-worker …/min` counter whose *composition* is a
> diagnosis (the §3.4 win came entirely from reading paired counts). A worker with
> no counter is a core you cannot see burning.

> **Do not move work to an isolate on instinct.** §6.4 is a worked *rejection*:
> moving the background wapp engine off main would route ~114 singleton touchpoints
> through port bridges inside the messaging path to reclaim 0.2%. And §6.3 records
> that `RnsService` keeps ~10 stores on a *now-idle* main isolate with **no
> measured reason** to move them. Off-isolate is for measured hot CPU, not for tidiness.

### 8.2 Continuous work must survive a suspended phone — the Android background stack

A Dart `Timer` is throttled to near-nothing once Android backgrounds the app, and
the process itself can be killed. Anything that must keep running with the screen
off — a relay answering queries, a download, an APRS-IS mailbox — cannot rely on
Dart timers or on the Activity being alive. The stack that already solves this:

- **A foreground service holds the process up.** `BgService.kt` is a `START_STICKY`
  foreground service (persistent notification on channel `aurora_service`,
  `NOTIF_ID=7001`, `FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE` — the old
  `aurora_bg` channel was deleted because its badge setting was sticky). It
  acquires a `PARTIAL_WAKE_LOCK` (`aurora:bg`), a WifiLock (`aurora:wifi`) and a
  multicast lock, so an asleep device keeps CPU cycles, stays reachable for
  inbound connections, and still hears Reticulum's LAN broadcast discovery.
  **The first two are now tier-dependent (§8.11); the multicast lock is not —
  dropping it makes the phone deaf to its neighbours.** Don't add a second
  foreground service for a new task — hold the existing one.
- **A native heartbeat drives Dart, because Dart timers can't drive themselves.**
  `BgService` posts a `Handler` runnable every `tickMs` (2 s active, 10 s on
  battery, 30 s low — §8.11) that calls `onTick` over the
  `com.xprs.app/bg_service` MethodChannel. Dart side:
  `AndroidForegroundService._onCall` → `BackgroundWappManager.tickAllFromNative()`
  → every `BackgroundService.tickNow()`. **This is why `BackgroundService` has both
  a Dart `Timer.periodic` and a `tickNow()`:** the timer runs foreground, the native
  heartbeat runs background. New periodic work that must survive suspension has to
  ride `onTick`/`tickNow` — a bare `Timer.periodic` you add yourself will silently
  stop in a pocket.
- **The service is ref-counted, not owned.** `AndroidForegroundService` keeps a
  `Set<String>` of holders (`'ble'`, `'mesh'`, `'player'`, …); `hold(reason)`
  / `release(reason)` bring the native service up and down. A new always-on
  subsystem takes its own `hold('myThing')` and releases it when idle — it does not
  start or stop the service directly.
- **Headless from boot.** `BootReceiver` (gated on the `flutter.autoStartOnBoot`
  pref, kept in sync by `syncBootAutostart()`) → `BgService.startFromBoot` →
  `XprsApplication.ensureFlutterEngine()` runs Dart `main()` with **no Activity**.
  One cached engine (`ENGINE_ID = "aurora_engine"`) is reused by the Activity when
  the UI opens (`MainActivity.provideFlutterEngine`, `shouldDestroyEngineWithHost() =
  false`) so opening the app never spawns a second isolate / second BLE stack.
  `NativeBridgeRegistry.attach` binds each native bridge exactly once per engine.

> **Rule: background-survivable work rides the native heartbeat, never a Dart timer.**
> If it must run screen-off, it is a `BackgroundService` (so `tickNow()` reaches it)
> or it holds the foreground service and is driven off `onTick`. A `Timer.periodic`
> is a foreground-only convenience.

> **Rule: cost-per-hour-screen-off is the metric that matters (§4.2, §6.5).** A poll
> interval is a battery setting, not a freshness setting: "every 3 s" runs ~8,640×/day
> in a pocket where nobody is looking. Fire once immediately, then settle into a slow
> interval; let `wss` push handle freshness for anything that *can* push. Before adding
> any periodic work, answer: what does this cost per hour with the screen off, and who
> is awake to see the result?

### 8.3 Reuse the `BackgroundService` template — don't hand-roll a loop

Every recurring task should be a subclass of `BackgroundService`
(`lib/services/background_service.dart`). You get, for free, the four things a
raw `Timer.periodic` does not have and §3–4 proves you need:

1. **`tickNow()`** — so the Android native heartbeat keeps it alive screen-off (§8.2).
2. **TaskMonitor registration** — it appears in `perf: cpu tasks total`, ranked,
   every 60 s, and any tick over 48 ms logs `perf: <task> tick took Nms`. Invisible
   work is unmeasurable work.
3. **The governor** — `TaskMonitorService` tracks a per-task EMA of
   `lastDuration/interval` and auto-pauses a non-critical task that overruns
   `overrunThreshold=0.8` for `overrunWindow=3` consecutive ticks, firing your
   `onPause`/`onResume`. Set `priority: TaskPriority.critical` only for work that
   genuinely must never be paused (it then can't be governed — justify it).
4. **`_runTick()` skips the body while paused but keeps the loop alive** — so a
   paused task resumes cleanly instead of dying.

Recipe: subclass, set `id` / `serviceName` / `priority` / `interval`, implement
`onStart` / `onTick` / `onStop` (and `onPause` / `onResume` if it owns its own
loops or an isolate), then `.start()`. For pure CPU inside the tick, offload with
`runOffThread` (§8.1). Register a one-shot init step through
`BootOrchestrator.instance.register(... mode: BootStart.parallel | sequential)` in
`main.dart` rather than calling it inline — sequential entries run alone in order
(use it only for true ordering constraints like profile-unlock-before-headless-boot);
parallel entries run concurrently with failures isolated. `I2pBackgroundService`
(`lib/services/i2p/i2p_worker.dart`) is the in-repo example of a `BackgroundService`
that also owns a worker isolate — copy its `onPause`/`onResume` stop/restart shape.

### 8.4 Wapps are *called on an interval*, they don't run services — the event-bus pattern

A wapp is WASM sandboxed behind the HAL; it **cannot** register a native callback,
open a socket, or hardcode itself into `BgService`. The host owns the schedule and
the events; the wapp is polled. This is deliberate — it is what lets a wapp run
identically foreground, headless, and from boot without the wapp knowing which.

Two mechanisms, both already built:

- **Cadence is the wapp's to declare, the host's to drive.** A wapp exports
  `module_tick_interval_ms` (default 5000 ms if omitted; `wapp_engine.dart`), read
  **once** at start. The host wraps the wapp in a `_WappBackgroundService` whose
  `interval` is that value, and calls the wasm `module_tick` export each tick —
  foreground via the Dart timer, background via `tickAllFromNative()` →
  `tickNow()`. A headless wapp runs purely through `onTick(): engine.tick(); _drain();`
  with **no UI page**; all `ui.*` outbox messages are ignored in that path, while
  `notify` (forced `scope: both`), `social.note`, `hero.*`, geochat/activity
  archival still happen. So a wapp's periodic work goes in `module_tick`, sized to
  its declared interval — and per §4.2, that interval is a battery setting.

- **Host events reach a wapp as `system.*` topics it subscribes to — the preferred
  pattern for "call me when X happens".** A wapp cannot subscribe to a Dart
  `EventBus` directly (it's WASM). Instead `HostEventBridge` (installed as a boot
  task) subscribes to the host `EventBus` and **republishes** each `AppEvent` onto
  the `WappEventBroker` as a JSON `system.*` topic: `system.app.started`,
  `system.wapp.loaded`, `system.wapp.unloaded`, `system.wapp.crashed`,
  `system.error`. The wapp calls `hal_event_subscribe("system.app.started")`, and on
  its next `module_tick` drains the event from its private broker queue
  (`hal_event_available` / `hal_event_recv`). The broker also fires a
  `WappEventBridgeEvent` on the host `EventBus` so Dart observers can watch the same
  traffic, and it fans wapp↔wapp `publish` out to every subscribed engine's queue
  (cap 1024, drops oldest).

> **Why this shape, not a service the wapp installs.** A wapp lives and dies with
> its engine (which the page open/close cycle disposes and recreates — see the §4.1.1
> subscription-leak that this same isolation caused and forced us to fix in
> `WappEngine.dispose()`). Letting a wapp hold a native service or a live host
> subscription would leak exactly like that, per open/close, forever. Polling on a
> host-owned tick + draining a bounded broker queue means a dead engine leaks
> nothing: the host stops ticking it and the queue is discarded. **Extending
> host→wapp signalling = add a new `system.*` topic in `HostEventBridge`, never a new
> callback into the wapp.**

To make a new wapp run on a schedule in the background: it opts into autostart
(`PreferencesService.setWappAutostart`, some ship autostart-by-default via
`_defaultAutostartWappIds`), which `syncBootAutostart()` reflects into the native
`flutter.autoStartOnBoot` flag; `BackgroundWappManager.startAutostart()` (the single
idempotent entry `PermissionGate.startGatedServices()` calls) then starts a headless
engine for it at boot. The wapp declares its cadence via `module_tick_interval_ms`,
does its work in `module_tick`, and reacts to host events by subscribing to
`system.*`. At no point does it touch the native service.

### 8.5 The one-line checklist for any new periodic/background subsystem

- Plugin-bound? → stays on main, bridge bytes to a worker if processing is heavy.
- Pure heavy CPU? → long-lived worker + bounded queue (never `Isolate.run` per item),
  and add a `perf:` counter for it the same day.
- Uses a library, or a class of reticulum-dart, on bytes of a file or a stream?
  → those run on their CALLER's isolate unless they say otherwise (§8.43,
  §8.58). Name the isolate before the first line, and read `perf: main isolate
  busy` during the busiest minute of the feature before calling it done.
- Must survive screen-off? → `BackgroundService` (rides `tickNow` off the native
  heartbeat) or hold the existing foreground service; never a bare `Timer.periodic`.
- Recurring? → subclass `BackgroundService` for TaskMonitor + governor, don't hand-roll.
- It's a wapp? → cadence via `module_tick_interval_ms`, work in `module_tick`, host
  events via `system.*` topics — the host calls it, it installs nothing.
- Waiting for something (bytes, a post, a session, a peer)? → listen to the event
  that says it happened, with a one-shot deadline; never re-check on a clock or
  sleep in a loop (§8.31). No event yet? → add it in the layer that knows.
- Poll interval chosen? → justify it as cost-per-hour-screen-off, fire-once-then-settle.
- Network transfer? → resumable by checkpoint + hash, close idle links, sweep liveness
  on a tick — assume it breaks mid-flight (§8.6).

### 8.6 Never trust the network — resilient transfers and connection hygiene

The network is not a resource you *have*; it is one you *keep re-earning*. A phone
walks between cells, a hub drops you, a peer's socket dies mid-transfer, a Wi-Fi
network vanishes when the screen locks. Any code that assumes a connection stays up
for the length of an operation is a bug that only shows up in the field — never at
your desk on a stable LAN. Design for the connection dying at the worst moment,
because it will.

**Downloads and transfers must be resumable — never restart from zero.**

- **Content-address everything and checkpoint at a fine grain.** A break must cost
  the *chunk* in flight, not the whole file. Reticulum file transfer already works
  this way: `sha256`-addressed, per-segment, with the adaptive window reset per
  segment (see the rock-solid-transfer work) — a dropped link resumes at the last
  completed segment, and the final hash is the integrity proof. New transfer code
  follows the same shape: sized chunks, persisted "have" set, verify-by-hash on
  completion. **Keep what was already downloaded**; re-fetch only the gap.
- **A partial file is state to preserve, not garbage to delete.** On failure, hold the
  bytes and the have-set so the next attempt continues. Deleting a half-download on
  the first error throws away exactly the work the retry needs.
- **Retry with backoff, and treat a stalled transfer as a failure.** A socket that
  stops delivering bytes but never closes ("half-open") is the common real-world
  case — a WiFi-Direct fetch that hangs ~90s while the sender reports done, or a
  BitTorrent peer behind symmetric CGNAT. Bound every read with a stall timeout, tear
  the connection down, and resume from the checkpoint over whatever path is now up.

**Cut connections you are not using — an idle link is not free.**

- **Answer without holding a link where you can.** The §6.2 NPD work is the model:
  strangers' relay queries are answered with a *connectionless* probe and "I have
  nothing" is answered with *silence* — no link opened, nothing to keep alive or tear
  down. Prefer connectionless request/response over a standing connection whenever the
  exchange is short.
- **Close on idle.** A link kept open "in case" costs keepalives, holds crypto/session
  state, and — worse — becomes a **stale path** the transport will keep routing at
  (§6.2.1: a pin to a medium the peer already left made it unreachable by *every*
  transport until restart). When a transfer finishes or a peer goes quiet, close the
  link and drop the path; do not let a dead connection outrank a live one.
- **Every long-lived connection needs a liveness check on a periodic tick.** Ride the
  existing tick (`BackgroundService.onTick` / the native heartbeat, §8.2) to sweep open
  connections: is this link still delivering? last activity within the window? path
  still valid? Cut anything that fails — a periodic "prove you're alive or I close you"
  is cheaper than discovering a black-holed link mid-transfer. This is the same
  TTL+miss-counter discipline that fixed the stale pin: treat reachability as
  *evidence with an expiry*, not a fact.

> **Rule: assume the transfer will break and the peer will vanish.** Resumable by
> checkpoint, integrity-checked by hash, idle links closed, liveness swept on a tick.
> Code that only works while the network stays up doesn't work.

### 8.7 The three shapes that put a phone into swap (2026-08-26)

An OOM on the C61 came down to three faults, none of which is an expensive
algorithm and all of which read as free at the call site. They are now
machine-checked — see §8.8.

**A page fetched to be counted.** The catch-up poller asked

```dart
XprsArchive.instance.query(types: ['message'], limit: 1000).length
```

`query()` builds a Map per row with thirteen entries **including the whole
wire**, so this materialised up to a thousand of them to learn one integer —
once a minute, on the main isolate, forever, on the device whose archive is the
largest on the network. `.length` is what made it invisible: the expensive part
is the call it is attached to. `XprsArchive.countOf()` asks SQL for the number.

> **The general form**: any `.length` / `.isEmpty` on the result of a query, a
> directory walk or a network listing. If the answer is a number, ask for the
> number.

**A question re-asked after the answer stopped changing.** The same count ran
every sweep for the life of the process, though it fed a FIRST-RUN decision —
once the archive holds a conversation it never stops holding one. Latch
one-shot state and stop paying for it. A poll that cannot change its own answer
is pure heat.

**A guard that logs every occurrence of something that happens in a loop.** The
NOSTR engine's `runZonedGuarded` sent one port message to main per error. The
comment above it correctly names the error as expected and survivable — but
dart:io produces it in a tight loop: **800 identical lines spanning 56 ms, about
14,000 a second, sustained**. Each one was an allocation on main, a port
message, and a row in the log ring.

Two lessons, and the second is the one that generalises:

- An error that repeats is **one fact**, however often it repeats. Coalesce in
  the handler: same message inside N seconds → count it, report once.
- **A ring bounded in ROWS is not bounded in cost.** It still pays an
  allocation and a timestamp per line, and — worse — a component in an error
  loop pushes every other line out, so the one buffer that could explain the
  fault is full of the fault. `LogService.add` now collapses consecutive
  duplicates into a counted row.

**How it was found, which is the reusable part.** `perf:` counters looked clean
(§7's command showed only ordinary wapp ticks). The fault was visible only in
the raw log:

```sh
curl -s 'http://127.0.0.1:3456/api/log?n=800' \
  | python3 -c "import sys,json,collections,re; \
      L=json.load(sys.stdin)['lines']; \
      c=collections.Counter(re.sub(r'^\S+\s+','',l)[:60] for l in L); \
      print(len(L)); [print(n,m) for m,n in c.most_common(5)]"
```

**If one message is most of the log, that is the bug** — count the lines before
reading them. Measured on the C61 across the fix: PSS 295 MB → 230 MB, swap
**106 MB → 0.6 MB**, and a log with history in it again.

> Caveat kept deliberately: the after-figures came from a six-minute-old
> process and the before-figures from one up for hours, so the swap number is
> the trustworthy half of that comparison. A soak settles the rest.

### 8.8 The guard runs these rules for you

`tool/arch_guard.dart` grew a **cost** section, so the shapes above fail a
commit instead of being remembered:

| rule | what it refuses |
|---|---|
| `no-page-fetch-to-count` | `.query(…).length` / `.isEmpty` — counting by materialising rows |
| `no-sub-minute-poll` | `Timer.periodic` or `Stream.periodic` under a minute — §6.5's battery setting, matched across three lines since 2026-11-04 (the formatter splits the call, and the one-line version missed it), and since 2026-11-27 also when the interval is passed by a name defined in the same file (§8.31) |
| `no-sleep-loop-poll` | `await Future.delayed(...)` inside a `while` / `for` / `do`: a poll written without a timer (§8.31) |
| `no-sub-minute-interval-constant` | an interval under a minute held in a named constant (`_rvReannounceEvery`, `_tick`) and handed to a timer elsewhere — core layers only |
| `no-content-in-log` | a person's words (`contentString`, `.content`) in the log ring (§8.10, and `/api/log` is served) |
| `no-store-work-in-ui-layer` | raw SQL in `lib/ui`, `lib/launcher`, `lib/wapp/geoui` (modules named `*_db`/`*_store`/`*_archive` are exempt — they own the store) |
| `no-whole-file-read` | `readAsBytes()` / `readAsBytesSync()` — the whole file on the heap (§8.9) |
| `no-scan-for-one-row` | looping a `recent()` page to find one key — the store has an index (`byMid`) |
| `no-unbounded-select` | `SELECT` with no `LIMIT` outside a `*_db`/`*_store`/`*_archive` owner |

`no-store-work-in-ui-layer` covers all of `lib/wapp/**` since 2026-08-31: the
11,330-line `wapp_page.dart` sat outside the old `lib/wapp/geoui/` glob, which
is exactly where a dead ranking cache and a per-build 300-row `SELECT` survived
unseen.

`no-whole-file-read` baselined **18** existing calls when it was added. That is
the point of the baseline, not a failure of it: each is now a recorded decision
rather than something nobody has looked at. Two are worth someone's time —
`disk_folder.dart:219` serves a whole file to a whole-file fetcher, and
`rns_service.dart:9804/9983` read a disk file straight into `putBytes`.

`test/arch_guard_test.dart` tests the guard itself and runs it over the tree,
so the app's test suite fails on a new violation too, not only the hook and CI.

Same contract as the architecture rules: baseline in `tool/arch_baseline.txt`
so only NEW violations fail, `// arch-ignore: <rule-id> <reason>` for a
deliberate exception, and `./tool/install-hooks.sh` puts it on pre-commit.
Verified by re-introducing the exact line that caused this OOM: the guard fails
the commit and prints why.

**When you find the next one of these, add the rule the same day.** A lesson in
a document is a lesson someone has to have read; a lesson in the guard is one
they cannot skip. The rules that pay are the ones matching a shape that *reads
as free* — those are precisely the ones review does not catch.

### 8.9 A file is not a photo: four places that read one whole (2026-08-26)

Moving a 56 MB app update between two phones found the same shape four times in
code that was correct for the thing it was written for — a chat attachment.

| where | what it did | why it was fine before |
|---|---|---|
| `MeshBulkSpool.readAt` | cached the WHOLE archive entry in `_cacheBytes` to serve one window | a photo is 200 kB |
| `MeshBulkSpool.verify` | `sha256.convert(f.readAsBytesSync())` | same |
| `MeshBulkSpool.completeInbound` | read the finished file into memory, then wrote it into the database as a BLOB | same |
| `UpdateNative.verifyFile` | `sha256.convert(await f.readAsBytes())` on the downloaded APK | it was never true; this one shipped |

Four times 56 MB, on the phone with 3.8 GB of RAM, on the path whose whole
purpose is a large file.

**The rule: a size that is fine for the median case is not a design.** Ask what
the biggest legitimate input is, and if the answer is "a file the user chose" or
"whatever we ship", the code has to stream. All four now do — chunked at 64 KiB,
and the receiver renames the finished `.part` into place rather than copying it
through memory into a database.

**The corollary that bit hardest**: `MediaArchive` stores content in its
**database** (zx pieces of 256 KiB now, a SQLite BLOB then). That is a fine store for thumbnails and a bad one for artifacts, and
"content-addressed store" reads like it will do for both. A large file gets a
path and a rename; only small content gets a row.

### 8.10 A log line per parcel is a log ring that only logs itself

`BLEQueue` wrote one line per parcel, per receipt, per send. During the 56 MB
transfer the transfer's own progress lines were gone from a 500-line window
within minutes, leaving `Received parcel 1 for IE` repeated to the horizon. The
one buffer that could explain the transfer was full of the transfer.

This is §8.7's third shape again — *a ring bounded in ROWS is not bounded in
cost* — and it is worth restating because it did not arrive as an error loop
this time. It arrived as ordinary, reasonable, per-event logging on a path that
became hot. **Any per-event log line is a bet that the event is rare.**

The fix is the same one the `perf:` lines already use next door: count, and say
what the counters did once a minute, and only when they did something.

```
perf: ble-queue parcels=812/40 receipts=3/12 msgs=2/1 retransmit=0 timeout=0
```

What keeps a line of its own is what somebody can act on: a message dropped
after its retries, a peer muted, a parse failure. Per-message narration lives
behind a flag for when you are chasing one transfer.

**How to spot it before it costs an afternoon**: the §8.7 recipe — count the log
lines before reading them. If one message is most of the window, that is the
bug, whether or not anything is failing.

### 8.11 The power tier: what the phone is allowed to cost right now (2026-08-31)

The always-on half of this app was proven and the battery half was a set of
constants — all of them sized for the screen being on, all of them still paid
for at 3 a.m.: a 2 s native heartbeat, a standing `PARTIAL_WAKE_LOCK`, a
`WIFI_MODE_FULL_HIGH_PERF` WifiLock, one BLE scan mode, a GPS stream at best
accuracy with no distance filter, and a hub-retry loop every 30 s forever.

`lib/services/power_state.dart` publishes ONE tier, and everything else keys off
it:

| tier | when | heartbeat | wake lock | WifiLock | BLE scan | `BackgroundService` ticks |
|---|---|---|---|---|---|---|
| `active` | screen on / foreground | 2 s | standing | `FULL_HIGH_PERF` | BALANCED | declared |
| `idle` | background, on charger | 2 s | standing | `FULL_HIGH_PERF` | BALANCED | declared |
| `battery` | background, discharging | 10 s | 3 s per tick | `FULL` | LOW_POWER | ×5 |
| `low` | background, under 20% | 30 s | 3 s per tick | `FULL` | LOW_POWER | ×10 |

Inputs: `battery_plus` (charging + level), the lifecycle observer, and a NATIVE
screen broadcast (`BgService.screenReceiver` → `power.screen`) — a headless
engine gets no lifecycle events at all, so the broadcast is the only screen
signal it ever sees.

Four rules this design is bounded by, none of them negotiable:

1. **The scan changes MODE, never state.** Suspending the scan during a GATT
   link once measured 10-of-10 delivered down to 0-of-10 (docs/ble5.md §4).
   LOW_POWER looks for ~0.5 s every 5 s instead of ~2 s of every 3; the misses
   are what store-and-forward and the courier re-transmits already absorb
   (docs/mesh.md §2).
2. **Tier changes are rare on purpose.** Android throttles an app to roughly
   five scan starts per thirty seconds, and a scan-mode change restarts the
   scan. `PowerState.minDwell` holds a demotion for 60 s so battery-percent
   noise cannot spend that budget. The promotion back to `active` is immediate
   — somebody is waiting for it.
3. **Delivery in flight is exempt.** `holdActive(reason)` pins the device at
   `active` cost: a GATT link up, a mesh dial in progress. A loop that must
   keep its cadence in every tier declares `tierThrottled: false` (or a
   `critical` priority) — courier pumps, custody re-airs, transfer schedulers.
4. **The radio never waits for the heartbeat — the wapp drain does.** A scan
   result or socket data wakes the process on its own, so nothing is *missed*
   by a slower tick: the frame is ingested and stored when it lands. What the
   tick drives is `_WappBackgroundService.onTick` → `engine.tick()` + `_drain()`,
   which is where a headless wapp turns a received message into a notification.
   So the honest figure is: **a background message can surface up to one tick
   late — ~10 s in `battery`, ~30 s in `low`** (`active`/`idle` are unchanged at
   2 s). That is the deliberate trade, and it is the first thing to shorten if
   it reads as slow in the hand; it is not a dropped or missed message.

Also fixed while in `Ble5.kt`, the open defect docs/ble5.md §9.4 recorded: a
scan whose registration fails (`SCAN_FAILED_APPLICATION_REGISTRATION_FAILED`
after a Bluetooth restart) was retried every 60 s forever, with nothing
anywhere saying so — a phone whose scan the controller was refusing looked
exactly like a phone in an empty room. The retry now backs off (60 s, 2 min,
4 min … capped at 15), the watchdog performs it instead of waiting for Dart to
ask again, and `radioStatus()` reports `scanDead`, `scanFailures` and
`scanLastFailCode`.

**Measurement status, honestly:** the code changes are in and the app builds;
the before/after numbers are NOT taken. No device was attached when this was
written. The protocol to close it out — and the shape the next entry here
should have — is §4's: `am force-stop`, relaunch, 5-min settle, release build,
screen-off verified with `dumpsys power | grep mWakefulness`, then the §4.3
per-thread sampler over ≥5-minute windows and an overnight
`dumpsys batterystats` soak (wakelock hold time, BLE scan time, WiFi lock time,
CPU ms), on C61 and TANK, before and after. Delivery is the gate, not the CPU
number: BLE message 10-of-10 both directions screen-off in the `battery` tier,
LAN reachability while asleep, hub round trip ≤ 5 s. Baseline to beat: 8% of
one core screen-off, 0 main-isolate stalls, ~250-300 MB RES.

### 8.12 A day on closed groups: five lessons that generalise (2026-09-06)

Making "C61 invites a phone on cellular into a closed group" work took a full
day and touched nothing that looked like the bug. What it cost, so it is not
paid again.

**Measure at the right point, or the fix lands in the wrong layer.** The first
symptom was "Hotwav never receives its invitation". I spent an hour inside
announce handling, LXMF-dest learning and the transport's fast-path pin — all
real, none of it the cause. The cause was one `continue` in
`_sendToMembers`: a group act fanned out to *existing members only*, and an
invitee is `invited`, so the one station the packet was for was never a
target. On a shared LAN this was invisible (the broadcast copy arrived by
accident); on cellular it was total. The lesson is the one §4 already states
for CPU: **read the send verdict of the packet in question, not the state of
the network around it.** `moderate wire — …reticulum:refused` right after
`create()` is the self-grant/accept (no target but me); the line for the
grant you sent comes later. I took the last line and chased a ghost.

**A door that is checked in a wapp is a door that is not checked.** The chat
wapp gated "may I post here" on the roster the core reported. Every other
caller — the HTTP API, any other wapp — aired freely, which is how a
non-member's post reached a member's archive during the test. Membership is
now decided once, in the core, at both doors: `WappDelivery` refuses a
non-member's group post before any wapp sees it, `XprsPublisher.mayAir`
refuses to air one, and `hal_xprs_send` returns `-2` so the wapp can *say* it.
The wapp's own check and the HAL it needed are gone. Same rule as
docs/architecture.md rule 1, and the same reason: a decision that exists in
one wapp exists nowhere.

**Three things the store does behind your back, each a false negative.**
- The archive keeps rows in a pending queue and flushes every **20 s**.
  `/api/xprs/history` is a SQL read, so a message that arrived 10 s ago is
  "not there". Two "delivery failures" in this work were this. A grant sent
  seconds after `create()` also found nothing to bundle for the same reason;
  `flush()` is public and cheap on an act somebody just tapped.
- The internet lane archived a `t:moderate` and never fed it to the live
  roster (`XprsGroups.offer` was called on the radio lane only). The roster
  moved *after a restart*, from the archive replay — the restart-fixes-it
  fingerprint §6.2.1 already warned about. Both lanes now call the same
  funnel.
- The §26.4 tie-break ("same `ts`, smaller id stands") sorted a self-grant
  and its own acceptance at random, dropping the acceptance about half the
  time. A rule written for contradicting acts by one signer was being applied
  to a causally-ordered pair by two. It failed silently and only sometimes —
  the worst kind.

**Cache the read of the thing that does not change.** `hal_xprs_group_roster`
called `XprsGroupKeys.mine()` — a full `SELECT` and a list build — to answer
"do we hold *this* group's key", on every roster change while a room was open.
§8.7's shape exactly; now one indexed row. It reads as free at the call site,
which is why the guard, not review, has to catch these.

**The tools lied, and each lie cost more than the bug.**
- `grep` here is `ugrep`, and it silently returns *nothing* for
  `rns_service.dart` (11k lines, valid UTF-8 — it classifies it as binary).
  Definitions "did not exist", call sites did. `grep -a`. An hour.
- `pgrep -f`/`pkill -f bundle/xprs` match the shell issuing them. "Desktop
  running" was my own command line; the desktop was down. `pidof xprs`.
- The log ring on a busy node scrolls in seconds; a verdict captured a minute
  later is a different packet's. Dump `n=60` *immediately* after the act.
- `xprs_archive_test` "monitor untouched" had been failing on `main` for two
  days (0c57aee made the internet lane a listed sighting on purpose). A red
  suite you did not cause still has to be understood before you trust green.

> **Rule: when a packet does not arrive, the first question is "what did the
> sender's publisher say about *that* packet", the second is "did the receiver's
> funnel call the same hooks it calls on the radio lane", and only then the
> network.** Every hour spent in the transport this day was spent before
> asking those two.

### 8.13 A file over the packet lane: what the C61 taught (2026-09-08)

The same 4.9 kB PNG, C61 on Wi-Fi to a phone on cellular through public
Reticulum hubs: **38 minutes in the morning, 26 seconds by noon, 11 seconds
after the last fix; 20 kB in 43 seconds.** Nothing about the network changed.
Every minute of the difference was found by a counter, not by reading code,
and each lesson below reads as free at the call site.

**The chunks were never the slow part.** The first version sent each chunk as
an ordinary directed wire: twice (a chat copy and a wapp copy), each copy
opening a fresh Reticulum link (10 s timeout, then 8 s broadcast fallback), the
awaited one serialising the loop, and the chat copy leaving behind a retry
ladder entry (serial pump, 12 s per rung — the 25-minute tail), a courier
custody parking re-signed as a 282 B `t:message`, a chat row, two archive rows
and two relay-mailbox entries. `lxmf: stored message for relay (140 held)` was
the number that said so. **A datagram is the right shape for something sent
many times and verified as a whole** (§8.6's connectionless rule again): one
packet, no bookkeeping, and the receiver says what it lacks.

**Count the curve operations per packet, then multiply by the slow phone.**
`perf: crypto-worker` showed an idle worker — six verifies a minute — and yet
`sign 1.5–8 s, encrypt 1.4–10 s` per chunk once the timing was put in the log
line. Pure-Dart Ed25519 and X25519 on the C61 are not "tens of ms" (§6.1's
figure is from a faster phone); three of them per 250-byte packet, serialised,
is seconds. The fix is arithmetic, not a faster library: **zero curve
operations per chunk.** The LXMF envelope is unsigned (the file authenticates
itself by its hash; the receiver's `acceptUnverified` rule already existed for
self-authenticating wapp datagrams), and `RnsIdentity.encryptor()` keeps one
ephemeral key and derived secret per peer for ten minutes with a fresh IV per
packet, so both ends pay one ECDH per transfer and `decrypt` caches the derived
key by ephemeral public key. `pack 0 ms, encrypt 0–1 ms` afterwards.

> **Rule: a per-packet asymmetric operation is a per-packet cost you cannot
> buy back with a queue.** Before sending N of anything, count the signs,
> ECDHs and keygens per item and ask whether the item needs them or whether
> the stream does.

**A signature is bytes as well as CPU.** `publishWire` signed every wire whose
`f:` was ours. A chunk is cut to fill 250 bytes exactly; sixty characters of
`sig:` made it 315, 436 inside LXMF, past the 383-byte single-packet ceiling —
and `reticulum:refused` for all fifty-two. The spec had said "no per-chunk
signature" all along. `kRnsEncryptedMdu` now exists so a sender can refuse
what the codec would happily pack.

**A failed link handshake is not evidence about the route.** Every control
reply whose link timed out dropped the peer's path, four times in two minutes,
and the retry ladder did the same on every rung for a hundred stale messages.
Between the drops the datagrams flowed; during them, `noPath: 233`. A ladder
rung never drops a path now (`deliver(dropPathOnFailure: false)`), and the
`pathFailed` hook drops one at most once a minute per peer. §8.6 says treat
reachability as evidence with an expiry; it does not say one failure is a
verdict.

**The fan-out sent everything twice.** A preferred bearer answering `queued`
(a datagram, or an LXMF handed to store-and-forward) is not `sent`, and the
loop then tried every bearer again, including the one it had just used: 542
datagrams for 271 chunks. Nobody noticed for as long as the double was a
double link handshake, because that path was slow for other reasons.

**The promoted phone heard itself 19 211 times in forty minutes.** A
transport node re-airs announces onto its LAN; the LAN interface's loopback
filter deliberately let self-sourced announces through; each copy was parsed
twice, shipped across the isolate, and thrown away — and one of them taught a
path to a peer on another network whose next hop was the phone itself. The
counter that made it visible (`selfEcho`) was added the same hour as the
guard that made it harmless; the interface fix (`lanSelfDropped`, a ring of
sent-frame digests, relayed announces unicast-only) came the next morning and
took the number to zero.

**The tools, again** (§8.12's list, extended): the log ring's default 200
lines roll over in *seconds* under hub chatter — `?n=2000`, dumped within
five seconds of the act; a phone that is dozing ignores `monkey`, `am start -n`
wakes it; `pgrep`/`kill` by a pattern that matches `bash -c source …snapshot`
kills the shell issuing it; and "not complete after 488 s" from a run the next
install killed halfway is not a result. What made the difference was
`GET /api/xprs/inline` (sender and assembler counters, in-flight transfers) and
`datagrams{sent,noPath,tooBig,opened}` in `/api/rns/status`: with those two,
every one of the faults above was a five-minute read.

> **Rule: instrument the new lane before the first field run, not after the
> first failure.** Counters at the send verdict, the wire, and the receive
> door, plus one timing figure per stage — the §8.12 rule ("what did the
> sender's publisher say about *that* packet") is only answerable if the
> counters exist.

### 8.14 Sharing a picture: the four costs, and where each one is paid (2026-09-08)

**A preview is worth its CPU only off the UI isolate.** A 12 MP JPEG decoded
with `package:image` is hundreds of milliseconds of pure Dart, which is ten
dropped frames if it runs where the widget tree runs. It goes through
`BackgroundService.runOffThread`, and the bound is stated rather than hoped
for: no source above 20 MB, longest side stepped 512 → 384 → 256 → 192 and
quality 60 → 45 → 30 → 20 until the encode is under 24 kB, and null (no
preview, original only) when nothing fits or the format does not decode — HEIC
does not. `dart:ui` would be far faster and cannot be used: it is PNG-only and
main-isolate-only.

**A preview is worth its bytes because of what it replaces.** 24 kB crosses a
public hub over the packet lane in about a minute; the 3 MB original crosses it
never. The alternative was not a slower picture, it was a grey box.

**Automatic fetching is bounded by the BEARER, not by the file.** Packet-lane
sized on sight; anything larger only where a LAN peer or a Reticulum path can
carry it, and inside the operator's ceiling; on BLE, LoRa or any shared radio,
never without a tap. This is §8.11's power tier applied to somebody else's
airtime: one 10 MB transfer over a channel everybody shares is minutes during
which nobody else's packet gets through.

**Attaching reads the whole file, once, at 16 MB.** The store keeps content as
a database blob, so `hal_media_put_file` and the Flutter picker both have to
hold the bytes to insert them — the §8.9 rule bent, deliberately, for one
deliberate user action, and refused with a message above the cap. The real fix
is a path column in `MediaArchive` so large content is referenced on disk and
streamed; until that exists, a folder is where a large file is shared from.

**Progress is an event, not a clock.** `core.media` coalesces, and the
thumbnail reads `MediaFetch.progress` when told to. It used to run two 1 Hz
timers per visible attachment and give up on a 60-second clock of its own,
which reported "no holder" while the bytes were arriving — §8.10's rule for
logs is the same rule for polls.

### 8.15 A signature checked once per packet, not once per reader (2026-09-11)

The C61 stalled its UI isolate for 0.3 to 2 s every fifteen seconds or so,
with PSS near 170 MB and 50 MB in swap. `xprsVerify` is a secp256k1 Schnorr
check in pure Dart on the calling isolate, and one packet met it more than
once: in the archive, in the ingest, in the delivery to wapps (which verifies
whether or not any wapp subscribed), and again for every copy that came in
over another bearer or relayed. A station asking to be claimed (XPRS.md 11.9)
added a fifth, re-verifying the same key binding every thirty seconds.

Two memos, both keyed on what the verdict actually depends on:

- `xprsVerify` remembers the verdict for (digest, signature, key), 512
  entries. A copy of a packet already checked costs a SHA-256.
- `XprsIngest._bindIdentity` remembers a (callsign, key) pair it has already
  verified and bound, and does not check it again.

And the one curve operation a wapp still needs on the UI isolate, the ECDH
behind `hal_encrypt`, is worked out on a worker when the station's key is
first heard (`XprsCrypto.primeShared`), so the seal itself is AES.

Measured after, on the C61 (release, screen asleep, a 5-minute window after
a 5-minute settle): stalls of 0.3 to 0.7 s where they were 1.2 to 2.1 s,
the Firmwares wapp at 0.0 to 0.4% of main. Not closed: 19 stalls in the
window, and the process at 70% of a core, most of it the rns-crypto worker
minting about 1500 X25519 keys a minute, the same count as before this work.
That composition (keygens with no matching edGen) is the next thing to read.

> **Rule: a verdict about bytes that do not change is computed once.** Count
> the readers of a packet before adding another check to it.

### 8.16 A platform channel is not slow because it is a channel; it is slow per trip (2026-09-13)

The USB flasher (`lib/services/flash/`) drives an ESP ROM loader one command
at a time: write a frame, read its answer, ~1,500 times for a 1.5 MB image.
On Linux the port is a `dart:ffi` fd on a worker isolate and it flew (31 s).
On the phone the same protocol took **210 s**, and the fix I reached for was
the wrong one twice over.

**The wrong fix, and why it was wrong.** The port is a `MethodChannel`, so
the first instinct was "the channel is the bottleneck, move the session onto
a worker isolate with `BackgroundIsolateBinaryMessenger`." It is exactly the
move §1.2 and §8.1 forbid: a channel belongs to the main isolate, a worker
holding one starves the radio bridges of their one owner, and the incoming
side still lands on main. It also read as *sanctioned* because I edited
 architecture.md in the same commit to carve an exception, which is the
document losing its authority to the code it is supposed to govern. Both were
reverted; the guard now refuses `BackgroundIsolateBinaryMessenger` in `lib/`.

**What was actually slow.** Not the channel crossing: a single `invokeMethod`
is well under a millisecond. It was **the number of crossings, each queued
behind the UI isolate's own work.** A 1 KB block cost four round trips
(write, read, write, read) and every one waited its turn behind whatever the
main isolate was doing that frame, and this app's main isolate stalls 0.3 to
2 s under load (§8.15). 1,500 blocks × 4 trips × "however long until main is
free" is the 210 s. The channel was innocent; the trip *count* on a busy
isolate was the cost.

**The fix inside the rule.** Fewer trips, same isolate. `SerialPort.transactMany`
hands the bridge a run of sixteen frames and the Kotlin side writes each and
reads its one answer on its own executor, returning all sixteen in one
crossing, about 100 trips for the image instead of 6,000, and the protocol stays
in Dart. Each block is still checked by its own answer and a missing or bad
one is resent once. **Phone write: 210 s to 30 s, 0 retries.**

> **Rule: before moving work off the main isolate to escape a channel, count
> the crossings, not the crossing cost.** A chatty protocol behind a channel
> is slow because each of its N trips waits behind the UI isolate, and the
> answer is to make N small (batch the trips), not to move the channel,
> which §1.2 does not allow anyway. The same arithmetic as §8.13's "count the
> curve operations per packet": the per-item cost is fine, the per-item count
> is the bug.

> **Rule: a fix that needs a governing-doc exception written in its own commit
> is the wrong fix.** architecture.md and performance.md are the record of
> regressions that already shipped; editing one to admit the change under
> review is not following the rule, it is deleting it quietly. When a rule
> blocks the obvious fix, the fix is wrong or incomplete: find the one the
> rule allows. If a genuine exception is warranted it is its own change, argued
> on its own, not a rider.

Two smaller shapes from the same work, both already in §8 as rules and worth
naming again because they recurred in a NEW subsystem written by someone who
had read §8:

- **A background refresh must not overwrite a foreground verdict.** `scan()`
  (devices + catalogue, fired by a USB attach event at any moment) wrote the
  same `phase`/`message`/`error` the probe and write report through, so a
  cable being plugged in erased "written and verified" mid-read. State that a
  user is reading and state that a background sweep updates are two different
  fields; a sweep carries its own (`scanning`, `catalogNote`) and touches
  neither of the others.
- **A wapp re-deriving the whole state per field is §8.4 again.** The Firmwares
  wapp drew each screen by scanning the 8 KB `hal_flash_state` JSON once per
   field, per screen, per `core.flash` event, 60 to 200 ms on the phone, on
  the isolate the Android session already awaits on. Parse the event once into
  structs, draw from those. A wapp's cost is what it does *per event*, and an
  event on a hot topic is a hot loop.

### 8.17 A face costs airtime: the budgets of a profile picture (2026-10-06)

Profile pictures (XPRS.md 6.3.2) are bytes every station would like and nobody
asked for, on channels other people share, so each cost is bounded where it is
paid:

- **Size.** At most 8 KiB, so the packet lane carries it (a few dozen
  250-byte packets) and it crosses a public hub. Made once, on a worker.
- **Saying it.** The decoration is aired on a change and once a day, never with
  the 30-minute key binding, and in its own advert slot so it never displaces
  the binding.
- **Fetching it.** Known stations when learned; strangers only while on screen,
  10 per 10 minutes, 2 in flight, one ask per picture, a miss remembered for six
  hours. Counters on `/api/status`, no log line per picture.
- **Showing it.** Decoded at the size drawn, the archive read once per picture,
  never a full-size decode on the UI isolate (8.9, 8.14). The old path decoded
  whatever was picked, at full size, on the UI isolate, and read it with a
  synchronous file check; it is gone.

### 8.18 A debug list that keeps everything the internet says (2026-10-07)

The C61 was killed under memory pressure overnight. Restarted, it stood at
355 MB PSS with 105 MB already in swap after ten hours, the second largest
process on a phone that also runs a 750 MB mining app. `/api/rns/status` gave
it away in one field: **`inbox: 60091`**.

`RnsService._inbox` was a plain list that every validated announce was
appended to, for `/api/rns/inbox`, a diagnostic. A public hub relays about two
announces a second, most of them from nodes that are not ours and carry no
text, so it grew by roughly 2.5 MB an hour of Dart heap for the life of the
process, and nothing ever read it except the endpoint. Each one also wrote a
`RNS: rx from ... via ...` line: 170 of the 2000 lines in the log ring, which
then covered 77 seconds.

- **A list that only a diagnostic reads is still a list.** It is now a ring
  of 64. The test is the same as 8.7's: ask what bounds it, and if the answer
  is "the network", it is unbounded.
- **Count, do not log.** `announcesHeard` and `wappLxmfIn` on
  `/api/rns/status` replace two per-event lines (8.10). The one announce still
  logged is the one that teaches something: a callsign learned for the first
  time.
- **The census after the fix found two more of the same.** With the announce
  line gone the ring still covered two and a half minutes: the transport's
  `rebroadcast <dest> -> <iface>` (one line per announce per interface) and
  BLE's queued/dropped pair while no GATT link was up, which alternated, so
  `LogService`'s duplicate folding never caught it. Both are counters now
  (`announcesRebroadcast` on `/api/rns/status`; `sentToGatt`, `queuedForGatt`,
  `droppedForGatt` in the GATT status), with one line when a wait starts and
  one when its queue first overflows.

How it was found, which is the reusable part: `dumpsys meminfo` to see that
the process was large, the 8.7 log census to see what the station was busy
with, then every count on `/api/status` and `/api/rns/status`, looking for the
one that grows with uptime instead of with the network's size.

### 8.19 The empty room, and seven leaks around the tier (2026-11-06)

An audit for the Android battery complaints found the tier of 8.11 reached
three dials and leaked around the rest. Fixed in one pass, all modes:

| what | where | was | now |
|---|---|---|---|
| shared-folder re-advertise | `disk_folder_manager.dart` | every 60 s sync published the folder AND every file to the DHT, changed or not: a lookup plus STOREs, each a link handshake, hundreds a minute for twenty files | only when the sync found a change, or once after start; the 30-min `republishAll` is the refresh |
| `mesh-dial` hold | `mesh_transfer_scheduler.dart` | the "no dialable peers" return came before the 110 s abort, so a dial to the last peer in range (which then left) pinned `active` forever | the abort runs on that path too |
| Dart fallback tick | `ble_service_io.dart` | skipped only if the native tick was under 6 s old, so on battery (10 s tick) the whole body ran every 6-8 s anyway | skipped while the native tick is under 3x its tier period |
| `radioStatus()` | same | a channel round trip every tick for a diagnostics map | once a minute |
| per-tick wake lock | `BgService.kt` | 3 s flat, 30% of wall time at a 10 s tick | released when Dart answers the tick, 1.5 s cap |
| `active` re-acquire | same | guarded on `isHeld`, so a timed tick lock still held meant NO standing lock in `active` | unconditional `acquire()`, which cancels the pending timed release |
| headless screen state | same | `power.screen` sent before Dart's handler existed on a boot start; Dart's default is "screen on" = `active` all night | re-sent on the first answered tick |
| legacy scan | `Ble5.kt` | hard-coded BALANCED whatever the tier | follows `setScanMode` like the extended scan |
| advert window | same | a presence refresh (every 30 s) reopened the 5 s window: duty 5 in 30, not 5 in 60 | only traffic (`prio`) reopens it |
| rotation | same | every 1.2 s forever, `setAdvertisingData` while nothing was on air | 5 s while the window is closed, back to 1.2 s when it opens |
| silent-scan restart | same | every 2 min in an empty room | 2, 4, 8, 16 min; reset by the first frame |
| path requests | `rns_transport.dart` | an edge-bridge leaf answered for any path it held, hub A's to hub B's askers | only for destinations heard on an edge bearer (XPRS.md 12.12.3) |
| engine stats post | `rns_transport_engine.dart` | every 2 s | every 10 s |
| stall probe | `main.dart` | 2 wake-ups/s for the life of every build | debug and profile builds only |
| three battery readers | `mesh_service.dart`, `wifi_direct_coordinator.dart`, `capacity_governor.dart` | each its own `battery_plus` subscription; MeshService's percentage refreshed only on a charge event, so `dialBudgetLow()` never fired | `PowerState.isPowered` / `batteryLevel` / `powered`; plugged-in includes `connectedNotCharging` everywhere |

**The empty room.** New: `PowerState.alone`, true when no XPRS radio has been
heard for five minutes (the scan's last marker frame or a discovered presence
advert, reported by the BLE tick through `noteAir`). Alone: both scans
LOW_POWER, the connectable presence advert `ADVERTISE_MODE_LOW_POWER` (about
one a second instead of ten, still connectable, `setPresenceMode`), the beacon
every 3 min (docs/mesh.md 7's idle band). Company: the first frame heard
promotes on the next tick with no dwell, because after five silent minutes the
scan-start budget is there. Nothing is switched off; the digipeater, the
scan and the advert all keep running — an empty room is simply listened to
more slowly.

**Measurement status:** as 8.11's, still owed. The protocol there stands.

### 8.20 Two profiles: a station when plugged in, a messenger on battery (2026-11-06)

8.11's tier changes what the phone COSTS; it never changed what the phone
IS. On battery it stayed a full Reticulum node: four public hubs held open
(a busy hub streams two announces a second, so the radio never idled), the
DHT republish every half hour, folder auto-sync, profile retries, the
edge-bridge transport role. That is a station's day, paid by a phone in a
pocket.

`PowerState.profile` (`PowerProfile.station` / `normal`) is the switch, and
the charger throws it: plugged in (charging, full, connected-not-charging, or
no battery at all) is a station, discharging is normal. The preference
`power.profile` (`auto` / `station` / `normal`, `/api` key `powerProfile`)
overrides the charger either way; a desktop is a station.

| | station | normal |
|---|---|---|
| public hubs | all configured, topped up every 5 min (`rns_autostart`) | none held; `applyPowerProfile(normal)` releases them |
| DHT republish, auto-sync, profile retries | armed (`_armStationTimers`) | not armed |
| Bluetooth, LAN bearers, the node, the identity | up | up, unchanged |
| BLE presence, scan, digipeater, XPRS beacon | on | on (8.19's empty-room cadence applies) |
| hub role, archive volunteering | by `CapacityGovernor` (plugged + Wi-Fi) | off |

What a normal-profile phone does NOT yet have is the way back to the
internet: the line-protocol client to its archive (XPRS.md 13.0.2, `dial:`),
and the on-request session that brings a hub up to serve a file and drops it
again. Until those land, a phone on battery reaches the internet only when
plugged in. That is deliberate — the alternative was the day described above —
and it is the next piece of work.

### 8.21 The line lane: a phone reaches its archive on one socket (2026-11-06)

8.20 left a normal-profile phone with no way to the internet. This is the
way: XPRS.md 13.4's one port, used from the client side. An archive that
is a public archive announces `dial:` (its host, port 4242 unless said) and
`room:` on its observation beacons (`xprsComposeObservation`); a station
that hears one — on the LAN, or replayed by any archive — keeps it
(`XprsStation.dial`, persisted as `xprs.archiverDials`) and, if that archive
is among the ones it chose (`xprsArchivers`), dials it: `MeshService
._dialArchivers`, every minute, at most two sockets (`XprsLineLane`).

On the socket everything is an ordinary packet, one per line. Up: the phone
sends `q:mail only:ME` (9.12.3) and lets the catch-up run. The archive side
(`XprsTcp`) registers the peer once a signed line of its VERIFIES against
the key held for it (`XprsLinePeers`), answers `q:mail` with `s:mail mail:N`
on the socket, serves `cmd:history` inline (and marks it answered, so the
paced replay the funnel would also start does not send the page twice), and
DELIVERS: `XprsMailbox.reachable` is true for a line peer, `sendTo` tries
the socket first, a registration sweeps held mail at once, and mail that
arrives for a connected peer (`onCarry`) is swept at once too. The
publisher has a `line` bearer, tried first for any directed wire whose
`d:` is on a socket, either direction. `q:mail` is also answered over the
other lanes (the history server; the internet lane now hands `t:request`
to it).

What it costs the phone: one idle TCP socket with a four-minute kernel
keepalive. 12.9.5 is in too: a public archive's catch-up asks its peers
`kind:message,mailbox`, its load is `XprsArchive.caredFor()` (distinct
declarers naming it), and past `roomStations` (500 by default) it
announces `room:no`. The on-request hub session is 8.22. Set up by hand today: on the archive,
`POST /api/xprs/archiver {"dial":"host[:port]"}` (it must be a public
archive); on a phone that cannot yet hear the announcement,
`{"dials":{"X3ARC1":"host"}}` plus `X3ARC1` in `archivers`.

### 8.22 A hub on request: RnsSession (2026-11-06)

The last piece of 8.20. A normal-profile phone holds no hub, and three
things still need one: serving a file a far station asked for (the fetcher
opens a Reticulum link to us, so we must be announced through a hub),
fetching one from a far holder, and a directed wire that no socket or radio
took. `RnsSession.request(reason, hold:)` (`lib/services/reticulum/
rns_session.dart`) brings ONE hub up (`connectAnyHub`, the first in the list
that answers) and keeps it while any reason holds it; five minutes after the
last one lets go, or fifteen for a transfer, `releaseHubs` drops it, unless
a fetch is still waiting for bytes, which extends a minute at a time. In
the station profile every request is a no-op.

Callers ask at the moment they know and never check first: `XprsFileServer`
at its `202`, `XprsFileFetch` when it starts the internet middle, the
publisher's Reticulum bearer for any directed wire that reached it. The
bench asks with `POST /api/rns/session {"hold": 10, "reason": "bench"}` and
reads `GET /api/rns/session`.

What a session costs: one TCP connect, one announce (the hub's grace is
respected by the paced cadence: `connectUplink` announces on the new
interface, as it always did), the hub's announce flood for the duration,
then silence again. Against the day of 8.20 that is minutes an hour at
most, and only when something was asked for.

### 8.23 The second audit: where the normal profile was still defeated (2026-11-06)

A second pass over 8.19–8.22, done against the code as shipped in 1.4.0
rather than against its own notes, with the native layer, every Dart timer,
the library's idle work and the messaging paths traced separately. The
profile of 8.20 was real and defeated in practice by paths the first audit
had not looked at. Each item below says what was found and what changed;
the before/after soak of 8.11 is still the only number that counts.

**Sessions.** `_ReticulumBearer.send` asked `RnsSession` for a hub on EVERY
directed wire. The catch-up asks every known archive — the named ones plus
up to 32 X2 and 32 X3 stations learned from announces — at least every ten
minutes, and the hears report runs every five, so the "hub on request" was
a hub always up with a reconnect every ten minutes on top. Now only a
`t:message` or `t:receipt` opens a session. Everything else rides a hub
that is up anyway or a path the local bearers hold, and is `refused`
otherwise: a catch-up ask is asked again on its cadence, a deposit waits
for the next socket or session (`XprsPublisher.flushDeferredDeposits`),
presence is never kept.

**A wire reported sent into nothing.** A directed wire to a station this
node could not name fell through to `wappBroadcast` and answered `sent`,
so the publisher filed it as carried by `rns` and stopped: the hubs do not
cross-forward announces, so nobody received it. `refused` now, which is
what lets custody and the deposit keep carrying it.

**The boot race.** `PowerState.profile` defaulted to `station` and was
corrected only inside `PowerState.start()`, which runs after `runApp`; the
Reticulum autostart fires four seconds into boot and read the default. On
a slow boot (shared folders to index) the phone dialled every public hub,
and `applyPowerProfile` was a no-op while the node was still starting, so
nothing released them. A phone now starts as `normal` until its charger is
read, `BatteryState.unknown` is not "plugged in" on a phone, and
`ensureRnsAutostart` releases hubs it dialled under a profile that changed
meanwhile (a session's hub is left alone).

**The zombie hub.** A node that booted on battery runs in `ble5` mode.
`_onUplinkDown` returned on that mode before dropping the client and the
silence watchdog was armed only for `tcpclient`, so a session hub whose
socket died stayed in `_clients`, `connectUplink` answered true on the
stale key, and no session could bring a hub up again until a restart. A
dead uplink is dropped in any mode; the watchdog is armed per uplink and
cancels itself while none is held.

**The line lane never completed a first contact.** The archive puts a
station on its socket only once a signed line verifies against a key it
already holds (`XprsTcp`), and the line bearer refused every undirected
wire, so a phone that met its archive only through the socket never
handed over its `t:identity` or its `t:mailbox`: `q:mail` was answered and
nothing was ever delivered to it. `MeshService._onLineUp` now sends the
signed identity, then the declaration, then `q:mail`; the line bearer
carries those two undirected types to every dialled archive (as `queued`,
so the radios still air them); the archive asks `q:identity` once per
connection on a signed line it cannot verify; `q:mail` is marked answered
before the funnel so the asker does not get it twice. Deposits try the
socket first — they went straight to LXMF, which on a battery phone was a
path request on the radio, a failed delivery and a retry ladder, every
five minutes.

**Unplugging did not demote the node.** `applyPowerProfile(normal)` only
released hubs; the transport id and the edge bridge set as a station
stayed, so an unplugged phone re-aired every BLE announce onto the LAN,
answered path requests for others and grew its path table, with no hub to
bridge anything onto. The normal profile sheds the role, the station
profile restores the BLE edge bridge, and a node started on battery never
takes it (`_shedTransportRole` / `_restoreTransportRole`).

**Announces over the advert cap dialled a GATT link.** The relay role rides
the chat announce and puts it past the 248 B advert cap, and
`Ble5ChunkedRnsRadio.unicast` sent an over-cap announce down the GATT
route like traffic: queued for a link, with `_maybeAutoPair` dialling the
last-seen peer for it. A GATT connection every five minutes in company,
for a packet whose fragments were going on the air anyway. Fragments only
now; a link that exists is used, none is dialled for presence.

**Two scan watchdogs.** `ble5_bus.dart` restarted a silent scan after
150 s on a 60 s timer, which in an empty room pre-empted `Ble5.kt`'s own
2/4/8/16-minute backoff (8.19) every three minutes for the life of the
process. Thirty minutes now: the net under a native watchdog that died.

**Clocks that ignored the room.** The Reticulum BLE beacon (60 s, three
signed announces) now follows `PowerState.alone` to three minutes; the LAN
beacon (90 s) goes to three minutes in the normal profile; the wide
six-announce cycle stretches from five to fifteen minutes on a phone with
no hub, where it reaches only the room the beacons already tell. The
engine's stats post goes to the main isolate on change or once a minute,
not every 10 s whatever happened.

**The multicast lock.** `BgService` held the WiFi multicast lock for the
life of the service, in every tier, and `MainActivity` a second one for
the life of the Activity (the whole night, in the background). The lock
turns the WiFi chip's broadcast filter off, so every ARP, mDNS and SSDP
frame on a home LAN woke the SoC — the one wake source left after the
standing wake lock went. Released in the battery and low tiers: the device
still sends its LAN beacon (broadcast transmit needs no lock) and still
receives unicast, so a neighbour that heard it reaches it; it stops
overhearing the others' broadcasts until the screen or the charger comes
back. The Activity holds one only when the service is not running, and
only while in front.

**Two more clocks.** Mail (autostarted) called `hal_relay_dm_fetch` every
60 s, which with no hub was a path request on the radio — a `prio` frame
that opened the BLE transmit window every minute — and a 12 s timeout per
relay; it is answered "not now" until a hub exists. The disk-folder walk
(an isolate per folder, every file stat'ed, every 60 s) runs on a phone on
battery only while the screen is on.

What the second audit found and left alone, for the record: the Dart 2 s
fallback tick on Android (returns early under the native heartbeat; on
battery it fires only when something else woke the CPU); the presence
advert at BALANCED whenever a neighbour is in range (that is the modest
station the owner asked for); GATT links at `CONNECTION_PRIORITY_HIGH` for
their lifetime (dropped after 25 s idle); the `nostr` engine's own timers
(off unless NOSTR is enabled). The first contact is now under test on a
real socket (`test/xprs_tcp_line_test.dart`: asked for its key, not
registered, then registered and delivered to once the key is held). Still
owed: the soak of 8.11.

### 8.24 Read, don't only grep: what the 2026-11-04 audit found

The guard reported clean, and a read of the code against this file and
architecture.md still found the shapes above, under spellings its regexes did
not know (`core/docs/audit-2026-11-04.md`). Fixed:

- **An answered link is not forever.** `LxmfRouter` kept every inbound link,
  with its session state, in `_in`/`_propIn` for the life of the process, and
  anyone can open one. A closed link now goes at once; each accept sweeps links
  idle for 10 minutes and evicts the least recently used past 256 (§8.6, §8.18;
  `lxmf_inbound_bound_test`).
- **A piece is not the file.** Serving media read the whole stored BLOB, up to
  16 MB, for every `GET_RANGE` and `GET_HAVE` a peer sent, because
  `MediaFileSource` was not a `RangedFileSource` and `RnsService`'s
  `_LiveFileSource` wrapper hid the ranged one behind it. `MediaArchive` now
  answers `sizeOf` from its size column and `readRange` from the 256 KiB
  pieces the range covers (§8.9; `media_ranged_read_test`).
- **`_lxmfInbox` kept every message's words** with nothing reading them (the
  verb that drained it is gone): bounded to 64 like `_inbox` (§8.18).
- **A message's words went to the log** on receipt: now who and how long.

Left open, deliberately, with the reason recorded here so the next reader does
not "fix" them blind:

- `XprsArchive.flush` verifies signatures in its loop on the main isolate. Most
  calls are memo hits (delivery verified the packet first, §8.15), so the cost
  that remains is the one §8.15 already names: one curve operation per NEW
  packet on main. The fix is to verify once, off main, at the receive door,
  which is a change to `PacketGateway`, not to the flush.
- Whole files read into a BLOB (`rns_service` serving a disk file through
  `putBytes`, `MeshBulkSpool`'s fallback): the fix is §8.9's "a large file gets
  a path and a rename", a storage change rather than a one-line one. Both stay
  in the guard's baseline.

> **Rule: a clean guard is a floor, not a verdict.** When a review reads code
> against these documents and finds a shape the guard missed, widen the rule
> the same day (§8.8), with the spelling that got past it in the rule's `why`.

### 8.25 The third audit: one stall that was always there, and seven that were new (2026-11-22)

**The stall that was always there.** `XprsArchive` wrote everything heard in
twenty seconds in ONE transaction on the main isolate: forty to a hundred
packets, each an upsert against four indexes plus two lookups. Measured:
0.4 to 1.8 s for sixty rows on a Raspberry Pi 4. On the C61 the log went
silent for 2 to 5 s at :10, :30 and :50 of every minute, a menu tapped in
that window did not open, and Android raised "XPRS isn't responding" (the
main thread's stack was inside `libapp.so`: since the platform and UI threads
were merged, a busy main isolate IS an unresponsive app). No `perf:` line
showed it, because a frame is only timed when one is asked for.

> **How it was found, which is the reusable part:** the gaps in the log.
> A station on a busy channel logs several lines a second; list every
> silence longer than two seconds and look at the clock. Silences on a
> fixed second of the minute are a timer.

The write now goes in slices (`flushInSlices`), the event loop given a turn
between, the slice sized by what the last one cost (every slice is a commit,
and a commit is a generation: "Stores on zx"). `flush()` stays whole for a
caller that needs it written now. `tool/flush_time.dart <archive.zx>`
measures it on a real file.

Most of the phone's seconds were not the rows. The write also CHECKS each
packet's signature, and for the bulk of what a station hears (strangers'
observations and identities) that is the first check anybody makes: tens of
milliseconds of pure-Dart secp256k1 each. Those checks now go to the crypto
worker before each slice (`xprsWarmVerdict`, `RnsCrypto.xprsVerify`, counted
as `xprsVerify=` on the `perf: crypto-worker` line); the write then looks
the verdicts up. What the worker sheds is checked inline as before. The rows
themselves are still written on the main isolate, a few milliseconds each.

**Seven that two days of new work added**, found by reading the diff
against this section:

| Where | The shape | Now |
|---|---|---|
| `XprsGroupDeposit.tick` | every minute for ever: a select per known group and a key read per group and archive, to learn that nothing was due | after a look that finds nothing, an hour; a new act resets it |
| `XprsBridge.hearsOn` | a map of everything the monitor knows of a station, built for every packet heard on the LAN | kept thirty seconds |
| `XprsArchive` kept answers | up to 24 answers of up to 1000 rows each, wires included | 12 answers, none over 250 rows |
| `XprsNames.find` with an npub | bech32, callsign arithmetic and `recordCallsignPubkey` (which clears the name memo) on every keystroke | once per key |
| `rnsIfaceKind` | the interface label parsed twice per announce and per datagram | kept per label |
| firmware `xi_census_locked` | every message the store holds read under the index lock each time a segment goes | at open only; the author set is maintained as records are added and carried |
| message Info page | two store reads each time the page built | once per opening of a message |
| firmware `xprsindex_left_take` | the index lock taken after every heard packet to learn there was nothing | read without the lock first |

The rule these share is 8.7's second one. **Each was written as "ask, and
see whether there is something to do", and none had asked what the answer
costs on the ten thousand occasions when it is no.**

## Profiling native memory on a stock device (recipe)

The Dart VM service and Android's native heap profiler both work on a **profile
build**, which is what to reach for when `dumpsys meminfo` says Native Heap is
growing but the Dart heap is not. Neither needs root. `simpleperf` needs none
either when the app says `<profileable android:shell="true"/>` (TANK2, Android 14,
§8.70); without that line a stock phone refuses it.

```sh
flutter build apk --profile --target-platform android-arm --build-number=<high>
adb install -r build/app/outputs/flutter-apk/app-profile.apk
adb logcat -d | grep "Dart VM service"        # -> http://127.0.0.1:PORT/TOKEN=/
adb forward tcp:PORT tcp:PORT

# Dart side: heap AND external (malloc-backed typed data), per isolate.
curl -s http://127.0.0.1:PORT/TOKEN=/getVM
curl -s "http://127.0.0.1:PORT/TOKEN=/getMemoryUsage?isolateId=isolates/<id>"

# Native side: who malloc'd what, allocations minus frees.
adb shell "cat <<'EOF' | perfetto --txt -c - -o /data/misc/perfetto-traces/heap.pb
buffers { size_kb: 32768 }
data_sources { config { name: \"android.heapprofd\"
  heapprofd_config { sampling_interval_bytes: 4096 pid: <PID>
    continuous_dump_config { dump_phase_ms: 10000 dump_interval_ms: 20000 } } } }
duration_ms: 45000
EOF"
adb pull /data/misc/perfetto-traces/heap.pb
pip install perfetto   # then query heap_profile_allocation (count>0 = alloc,
                       # negative size rows = frees; net = sum(size))
```

Isolates spawned with `Isolate.spawn` share one heap, so `getMemoryUsage`
reports the same numbers for main/rns-crypto/rns-transport/nostr-engine — that
is the isolate GROUP, not a bug. Two `rns-crypto` entries are also expected:
the main isolate and the transport isolate each own a worker.

**Symbols.** Release/profile native libs are stripped, so heapprofd resolves
only `malloc`/`realloc` leaves; attribute by MAPPING (which `.so`) instead, or
build with symbols kept if a specific call stack is needed.

### What the device tools could NOT do (2026-08-07)

Save the next person the hours: on this stock tablet `simpleperf` is refused by
SELinux (the app did not say it may be recorded, §8.70); **heapprofd sees only ~200 KB net while the process gains 8 MB**, so it
misses whatever this is; `getCpuSamples` returns zero samples even when the app
is launched with `--ez enable-dart-profiling true`; and
`setTraceClassAllocation` never fires for `_Map`, which is VM-internal.

What DID work is `getAllocationProfile` **diffed over time** — that is how the
runaway was pinned to the Dart heap and to ~330k {Map + index + 2 Lists +
String} units per 90 s. For the retaining path, reproduce on the Linux desktop
build and take a DevTools heap-snapshot diff; the device is the wrong place to
ask that question.

## Stores on zx: what a write and a read cost (2026-11-09)

The stores are zx files (architecture.md, storage). What that changes:

- **A commit is a generation**: a few KB appended and a few ms, whatever its
  size. A store written per packet batches: `XprsArchive`'s 20 s flush,
  `XprsGossip`'s write buffer (50 rows / 10 s), reticulum's `ServeStats`
  (30 s), `MeshStore` methods in one transaction each. A KV write does not
  join an SQL transaction: group KV writes with `kv.batch`.
- **The file grows until compacted**: append-only, so a delete frees nothing
  until `maybeCompact` (fold or vacuum once the file is past twice its live
  size and 16 MiB over). Caps count logical bytes (`counts` table, wire
  lengths), never the file size; the UI's "disk used" is the file size.
- **Cold queries are JIT-compiled once** in debug runs and the test VM: the
  first line a station answered took ~230 ms on the Pi under the test runner,
  the next ones 12-17 ms. Release builds are AOT. Never time a store from its
  first call.
- **Indexes are what make it fast**: zx keeps partial indexes for uniqueness
  only, does not flatten FROM subqueries, and a prefix LIKE is a range only
  when written as one (`>= ? AND < ?`). Write the hot query against an index
  and check it with EXPLAIN QUERY PLAN.

### 8.26 The second of every minute (2026-11-23)

Found the way 8.25 says to look: `perf: frame 2141ms`, `1926ms`, `2178ms`,
`2008ms`, `2203ms` at :23 of five consecutive minutes on the C61, and every
wapp tick reporting the same 2025 ms once (all queued behind one thing).
The mesh's minute sweep asked the store for the held mail of EVERY station
it keeps mail for, one query per station, and only then asked whether that
station is in reach. A phone on a busy bench keeps mail for hundreds of
strangers and nearly none is in reach.

> **The general form:** a cheap test and an expensive read, in the wrong
> order. Filter by what is in memory before reading what is on disk.

The sweep now reads rows only for stations in reach, and logs
`perf: mesh sweep took Nms (step=Nms ...)` when the minute costs 250 ms or
more, so the next one names itself. Not yet re-measured on a phone.

### 8.27 What the minute's timing line named, and a stall that is a wait (2026-11-23)

Re-measured on the C61 with 1.14.0-beta.3: the held-mail step of the minute
sweep is 74 ms (it was the two-second frame of 8.26). The same line named the
next one on its first run: `perf: mesh sweep took 1598ms (held=74ms
groupDeposit=1523ms)`, three minutes after start. `XprsGroupDeposit` asked
"may this station vouch for it" of EVERY known group before asking whether
any of them was due, and that question replays a roster (a signature check
per act) the first time it is asked. It now tests what is due first (key
reads, in memory), asks the costly question only of a due group
(`vouches`), and gives the event loop a turn between groups.

**Still open: 2.0 to 2.3 s every twenty seconds.** Found with a probe worth
keeping: ask the phone's remote API for one log line in a loop and print
every answer slower than 0.4 s with its second of the minute (the API is
served by the main isolate, so a slow answer IS a stall, frames or no
frames). It answers in 40 ms, except once every twenty seconds: 2.3 s, then
0.8 s. The only twenty-second timer is the archive's `flushInSlices`.

> **A correction, kept because the mistake is easy to repeat.** `top -H`
> at one sample a second never showed the main thread above 40 % across a
> stall, and this section first said the thread was WAITING (a lock, the
> disk). Sampled twice a second it is at 96 to 100 % for the whole two
> seconds. A one-second average of a thread that works two seconds in
> twenty, read off a phone, is not evidence of idleness: sample at least
> four times faster than the thing you are looking for.

1.14.0-beta.4 carries the timing line, and it named the step:
`perf: archive flush took 1916ms (rows=24 write=1878ms)`, against
`rows=48 write=85ms` for another slice on the same phone. So the cost is
in particular rows, not in rows as such, and not in the wait for the writer
lock (`begin` never appears). Also seen: `tidy=429ms` (collapsing
identities) and `prune=291ms`. Replaying 354 real packets from a station
into a fresh archive on a Pi (`core/tool/flush_real.dart`) writes them in
5 ms once their signatures are known and in 3 s when they are not, so a
first signature check is the suspect, yet the crypto worker reports only
1 to 20 `xprsVerify` a minute. The next build splits `write` into
`[sig= gone= row= worst=<type>:ms]`; read that before changing anything.

### 8.28 The archive writes on its own thread (2026-11-23)

8.25 to 8.27 made the periodic write cheaper, then sliced it, then moved
its signature checks to the crypto worker, and a slice still took 1.9 s on
the C61. The write itself had never left the isolate that draws, and it
should not have been there: it is pure work on a file, no plugin, no
platform channel, exactly what 8.1 sends to a worker.

Now `XprsArchive` hands what it admitted to a long-lived isolate every
twenty seconds (`xprs_archive_writer_io.dart`; the web, which has no
isolates, keeps the inline path). That isolate opens the same `.zx` file
and runs the archive's own `flush` and `_prune` code against it: zx lets
one isolate write while another reads, and the reader sees each commit on
its next statement, so the 146 reads of the archive did not change. What
crosses is data: the wires, and the authors' keys looked up here. What
comes back is what the main isolate makes true on its side in a few map
updates: verdicts, rows stored and filed for the hooks, the room caches to
drop or patch, the held-message counts, names changed.

Three things this needed that are worth knowing before the next such move:

- **Counters two isolates write must be additions.** The `counts` table was
  written as the number each side remembered; with two writers the last one
  wins and the other's rows vanish from the count. `_saveCounts` now adds
  what moved and reads the table back.
- **The lock is held for one slice, and the curve work is outside it.** The
  thread checks a slice's signatures (32 rows) before its transaction
  begins, so the file lock is never held for crypto, and this isolate's
  occasional writes (a mailbox declaration, a group forgotten) wait for at
  most one short commit.
- **A caller that reads straight after writing awaits `flushNow()`**, and a
  lookup of something just heard asks `pendingWire()` instead of forcing a
  write. A synchronous `flush()` on the main isolate is left for closing
  the archive only.

`perf: archive-writer batches= rows= ms= slowest=` once a minute shows its
cost. Measured on the Pi 4 with 354 real signed packets admitted fifty at a
time (`core/tool/flush_real.dart`, which meters the event loop with a 2 ms
timer):

| | longest pause of the main isolate | pauses of 30 ms or more |
|---|---|---|
| inline, in slices (before) | 362 ms | over thirty |
| writer thread | 22 ms | none |

A phone is several times slower than the Pi, which is how 362 ms here was
1.9 s on the C61. One thing the meter also showed: all 354 admitted in ONE
turn of the event loop paused it 520 ms even with the thread, so a caller
that replays a backlog should admit it in steps, as the radios do.

**What beta.5 still did, and why it looked unchanged on the phone.** The
writer thread ran (`perf: archive-writer batches=3 rows=78 ms=3453
slowest=2053`), yet the C61 still froze for 1.9 s every twenty seconds. The
main isolate still WROTE the archive file in six places: each heard
`t:mailbox` (`recordMailboxDecl`), a visitor's page request
(`touchServed`), a shelf change (`retier`), a group forgotten, a moderated
purge, a visitor noted. zx makes a second writer wait for the file lock,
and the wait is a `sleep()`: the isolate that draws slept out the thread's
transaction. On a busy bench a declaration arrives every few seconds, so
every batch found one waiting.

> **Moving the writer is not enough: every write of that file has to move.**
> A reader never waits in zx; a writer always may. Grep the class for
> `execute(` and `transaction(` before calling such a move done.

They are now queued operations sent with the next batch (`_op`, `_runOp`)
and run on the thread after its rows. `recordMailboxDecl` answers "does it
name us" from the packet alone and leaves the signature check to the
thread, which also took a curve operation per heard declaration off the
main isolate (a forged one is admitted to the spool and dropped there, as
every forged packet is).

### 8.29 Name the culprit before fixing it (2026-11-23)

1.14.0-beta.6 still froze the C61 for 1.9 s every twenty seconds. Three
fixes had gone to the archive because the evidence was log silences and one
sentence in 8.27 ("the only twenty-second timer is the archive's flush")
that nobody had checked. Two observations that should have stopped that:

- **The stalls kept the same seconds of the minute (:09, :29, :49) across
  four app restarts.** A timer started by the app gets a new phase at every
  start. A fixed phase means something outside the app, or code aligned to
  the clock.
- **The history server called `archive.flush()` synchronously for every
  request.** A grep for `XprsArchive.instance.flush(` missed it, because it
  went through a local variable named `archive`. On the Pi's server it is
  3.5 s per request; it is now `flushBeforeRead()`, which hands the rows to
  the writer thread and returns. The phone answers only a few such requests
  a minute, though, so it was not the phone's stall.

The instrument now in both the app and the server:
`core/lib/src/platform/stall_watch.dart`, a zone on the top level that times
every callback the isolate runs (timers, awaits, stream events, platform
messages, frames) and logs `perf: main isolate held Nms by ...` for any that
holds it 250 ms or more. In a release build an anonymous closure prints no
name, so a timer is named by where it was created (a stack trace taken
then; AOT traces are symbolic in an unobfuscated build). It needs no root,
no VM service and no symbols, which is everything a release on a phone
does not have.

> **Before fixing a stall, have the build name it.** If the log cannot
> say which function held the isolate, add that first and ship it.

**What the watch named, the first hour it ran (1.14.0-beta.7 on the C61):**
`perf: main isolate held 1863ms by timer from RnsService.start
(rns_service.dart:4999)`, every twenty seconds, 1.8 to 2.1 s each time. Not
the archive at all: the observed-node cache. Every twenty seconds it wrote
every Reticulum node heard since the last write (a phone on the public
network hears hundreds) in one transaction, then counted the whole table
five times for a status number. Both now run on the store's own thread
(`core/lib/src/storage/store_worker.dart`, the archive writer's shape made
reusable); the reads stay on the main isolate. Three earlier fixes went to
the archive because the culprit was guessed instead of named.

**The server's own seconds (the stall watch, its first hour on the Pi):**
`server isolate held 2000 to 10267ms by callback from XprsLan.start` and
`... RnsTcpServerInterface._onClient`, each ending in "history for X —
nothing held in that window (404)". `XprsArchive.query(only: X)` filtered
with `fromc=? OR toc=? OR (an observation naming X)`, which no index serves,
so every history request walked a week of the spool, mostly to answer
nothing. It is now one indexed lookup per half, merged in code.

**The talk-only ask, the same way:** `perf: inline history for X1WATT took
2571ms (query=2534ms)`: no `only:`, just `type IN (identity, moderate,
message, reaction)` over a spool that is mostly observations, so an ask
that found nothing walked the whole window. Measured with zx on 100,000
rows: 1,201 ms without an index by type, 18 ms with `idx_pk_type(type,
pts)`, one range per type merged in code (an `IN` list is not split by
the planner).

> **A new index on a big store is built once in the file's life, never at
> every start, and never on the isolate that draws.** The archive looks it
> up at `init` (one row of `zx_schema`); when it is missing, the writer
> thread builds it as a queued operation (2 s for 100,000 rows) and the
> main isolate holds more incoming rows meanwhile instead of dropping them.
> Until it exists the old query runs. Without a writer thread (web, tests)
> the store is small and it is built inline.

### 8.30 An index that exists is not an index that is used (2026-11-26)

Three days after 8.29 built `idx_pk_type`, the Pi's server (a 315,000-row,
278 MB archive) still froze for 3 to 12 s whenever a page opened, and a map
read over Reticulum waited 12 to 23 s behind it. The stall watch named
history requests again. Run against a copy of the live file
(`core/tool/history_time.dart`), the page's own asks cost, on their first
ask: the station's files 3.4 s, its forty blog rows 6 s, warnings 11 s,
talk 17 s. `core/tool/plan_probe.dart` printed why:

```
WHERE toc IN (?) AND type = ?   plan: idx_pk_to (toc=?) + TEMP B-TREE   5165 ms
... INDEXED BY idx_pk_type      plan: idx_pk_type (type=?)                 3 ms
WHERE fromc = ? AND type IN (?) plan: idx_pk_from (fromc=?)             3578 ms
```

zx's planner takes the first index an equality fits. `toc = ''` is most of
a spool and a station's own `fromc` is its 44,000 beacons, so both walked
nearly everything, with the right index sitting in the file. The archive
now names it (`INDEXED BY idx_pk_type`) for every undirected ask of a few
types. The same asks: 3 to 8 ms, 0.23 s at the worst on their first ask
(everything readable, ten types).

**The next day, installed, other stations' asks still held it 2 to 4 s.**
The first fix read a callsign's rows of a type on the type index when the
type was rare (under 5,000 rows) and on the callsign's otherwise. Counting
the file by type said why that was a guess: 189,000 of its 315,000 rows are
`command` (the history asks themselves, kept), 44,000 by the station and
54,000 addressed to it. `service` has 5,594 rows, just over the line, so
`only:<station> kind:service` walked the 54,000 addressed to it to find
none (`core/tool/station_asks_time.dart`). No threshold is right: walking
the type costs a small author as much as walking the callsign costs a busy
one. The question is "this callsign, this type", so that is the index:
`idx_pk_ft(fromc, type, pts)` and `idx_pk_tt(toc, type, pts)`, built once
by the writer thread (12 s and 2.6 MB each on that file). One author, one
callsign (`only:`) and the station's own rows are now one range per type,
named, 1 to 40 ms whatever the callsign holds.

> **Count the table before choosing between two indexes.** A heuristic on
> row counts is a statement about the data; `SELECT type, COUNT(*) ... GROUP
> BY type` on the real file takes seconds and replaces the guess.

That left one, and the slow-ask line, which now says what was asked
(`kind:`, `only:`), named it within ten minutes of the install:
`kind:identity,observation only:X`, sent by every phone for every callsign
it looks up, 2.3 to 5 s each. "The sightings held of X" read every
observation in the window for X in its wire (`instr(wire, ?)`): 100,000
rows. No index on `packets` can answer it, because who an observation hears
is a list inside the row. So the list is a table: `heard_by(callc, byc, pts,
id)`, one line per callsign heard (360,000 for that file, 11 MB), filled
once by the writer thread, written with every observation after, and pruned
once a start of the lines whose packet is gone. The ask is a range of it and
one row by id each: 4 to 50 ms. It is also exact now, where `instr` answered
for any callsign that began with the one asked.

> **A question about what is INSIDE a column needs a table of its own.**
> A scan that is "confined to one type and a window" is still every row of
> the commonest type.

Two more, found on the way:

- **A count for a status screen read 31 MB every twenty seconds.** The
  observed-node store (8.29) recounted its table with every flush; three of
  the five counts read every row. Off the main isolate, so no stall, but
  1.5 MB/s of reads that pushed the archive out of the page cache on a
  machine short of memory. Counted now only after rows were written, and at
  most every five minutes.
- **The probe broke what it measured.** A spy that wrapped
  `XMLHttpRequest.prototype.send` called `addEventListener`, which the
  page's Reticulum request object (xprs.dev `in/shell.js`, `RnsXHR`) does
  not have: every map read after it threw, and "the map is blank when
  zoomed in" was reproduced for an hour by the instrument. Hook
  `XprsRns.api`, which is a plain function, or count in
  `setRequestHeader`.

On the page's side (xprs.dev `in/shell.js`): calls over a link go one at a
time, which a small board needs, and a map tile waited behind every poll.
Ranged reads of a file now have a line of their own, so two calls at most
are in flight, the second only for a station that shares a file to read by
range. Measured from a browser through the Pi's gateway, the old server
still behind it: zoom 10 settles in 5 s and zoom 12 in 3 s; the first view
after opening took 56 s, all of it the history asks above.

### 8.31 Events, not timers: what replacing eleven polls taught (2026-11-27)

The arch-baseline work removed eleven polls from the app and the core. None
was needed: in every case something already knew when the thing being polled
for had happened, and the poll was asking it again on a clock. Four of them
had never been reported, because the guard only knew one way to write a poll.

**The replacement, by what the poll was waiting for:**

| The poll was waiting for | It now listens to | Was |
|---|---|---|
| a post to land before opening it | `_activityRev` (a `ValueNotifier`) and `RnsService.addNostrListener`, via `_openWhenFound` | 400 / 600 ms |
| a file's bytes to arrive | `MediaFetch.instance.events` (`ready`: the archive's `onPut`) | 1 s |
| a download's progress bar to move | `MediaFetch.events` (`fetching`): every lane calls `MediaFetch.noteBytes`, coalesced to one event per file per 250 ms | 1 s |
| a holder of a file to become reachable | `RnsService.uplinkUps` and `relayPeerFound`; re-ask on those, not every 20 s | 20 s |
| a dialled Bluetooth session to come up | `MeshSession.settled` (a `Completer`) and the custody's new-session stream | 200 ms sleep loop |
| peers to answer a feed backfill | `FeedBackfill`: a 3 min cadence while the feed or a group is open, plus `uplinkUps` / `relayPeerFound` until the first answer, both paced by `BackfillPace` (8.69) | 15 s |
| the web file tree to change | the `MemoryFileSystem`'s own `opHandle`, debounced to one commit per burst | 500 ms |
| the launcher's numbers to change | uplink, relay peer, follow and NOSTR events; a 1 min pass for what changes only by ageing | 5 s |
| the hero to rotate | one-shot, armed by each page change while the launcher is on screen | 6 s periodic |

**The shapes, so the next one is written right the first time:**

1. **Waiting for something to land: listen to its arrival, with a one-shot
   deadline.** Check once, subscribe, cancel on arrival or at the deadline, and
   cancel on dispose. `_openWhenFound` in `wapp_page.dart` is the template.
2. **A progress bar: the lane says when bytes move.** A screen may read
   `MediaFetch.progress` as often as it redraws (it is local state), but it
   redraws when told to, not every second. A new lane calls
   `MediaFetch.instance.noteBytes(sha)` where its bytes land; the coalescing
   (250 ms per file) is in one place.
3. **"Maybe somebody has it now": retry on reachability, not on a clock.** A
   holder appears when an uplink comes up or a relay peer is heard; both are
   streams on `RnsService`. Retrying every 20 s finds nobody new 4,320 times a
   day.
4. **Things that change only by time passing (a node ageing out of reach):
   a minute-or-slower pass, and only while somebody is looking** (gate it on
   `LauncherVisibility`, the lifecycle, or the screen being open). Events cover
   everything else.
5. **Write-behind: the store tells you it changed.** Hook the store's own
   change callback (`opHandle`, `onPut`) and debounce one commit per burst;
   keep a slow sweep only for what cannot report (bytes through an open
   handle) and flush on `pagehide` / lifecycle pause.
6. **A sleep in a loop is a poll.** `while (...) { await Future.delayed(...) }`
   is `Timer.periodic` without the word; await a `Completer`, a stream's
   `first`, or a listener with `.timeout(...)`.
7. **A one-shot timer that re-arms itself is a poll** unless it stops when
   there is nothing left to do. `StationVisits._closeIdle` (re-arms only while
   a visit is open) and `MeshCourier._keyGraceUp` (only while a message waits
   for a key) are fine; re-arming unconditionally is not.
8. **An interval kept in a name is still an interval.** `_every`,
   `_scanEvery`, `_advanceEvery`: the guard resolves names now, so a
   sub-minute value anywhere in the file is reported at the call.
9. **A screen-only animation is still a timer.** The hero carousel costs the
   same as before (one advance per 6 s on screen); what changed is that it is
   armed by the page change and stops when the launcher is hidden. Before
   adding one, ask whether the motion is worth a wake-up per period while the
   screen is on.

**Where a missing event belongs: the layer that knows.** When the thing that
would say "it happened" did not exist, it was added where the knowledge is,
not polled from above: `FileTransferNode.onFetchProgress` (reticulum-dart),
`XprsInlineAsm.onBytes` and `MeshBulkSpool.onInboundBytes` (core),
`MeshSession.settled` (core). Each is a nullable callback or a `Completer`,
costs nothing when nobody listens, and is wired once by the owner
(`MeshService`).

**What the guard learned** (§8.8): `no-sub-minute-poll` now also matches
`Stream.periodic` and an interval passed by name whose sub-minute definition
is in the same file; `no-sleep-loop-poll` matches `await Future.delayed(...)`
inside a `while` / `for` / `do`. `test/arch_guard_test.dart` runs every rule on
a sample of what it was written for, each poll shape above (and the
non-polls next to them), and the whole tree against the baseline, so the app's
test suite fails on a new violation and on a baseline entry that has been
fixed but not removed.

reticulum-dart is under the poll rules too (2026-11-28; `pollRules` in the
guard, checked in the app, the core and the library). Its seven polls went the
same way, and an eighth that the interval-constant rule found once it covered
the library (the NOSTR engine's tick, its interval passed through a second
name):

| The poll | Now |
|---|---|
| the firehose watchdog, every 30 s | a silence deadline (`StallWatch`, 60 s) pushed back by each new event, started with the REQ, stopped when it closes |
| profile batches for held authors, every 10 s | one batch 10 s after an author is queued, again only while one is still to ask or a one-shot REQ to reap |
| the edition check, every 30 s | one timer at the next edition (`_armEdition`); the host's heartbeat still calls `backgroundTick` |
| the held-post sweep, every 15 s | one timer at the oldest hold's expiry (`FirehoseFilter.nextRipeAtMs`), 15 s for posts the size cap pushed out |
| a whole-file fetch's stall tick, every 4 s | a handshake deadline, then a `StallWatch` that only counts a window with no new bytes |
| a piece peer's re-request, every 4 s, also while bytes flowed | a `StallWatch` per request, pushed back by each packet |
| the NOSTR engine's drain, every 400 ms with relay traffic, 5 s without | one pass 400 ms after `NostrRelayHub.onActivity` (a frame, a buffered event, a relay status) or a stored event; another only while a capped drain left work; the relay health line on a minute pass |
| the transport isolate's path and stats sweep, every 10 s | `RnsTransport.onPathChanged` marks a path; one post 250 ms after the first change of a burst, at most one per 2 s under a flood (a flat 10 s made repointed paths later than the old sweep: measured on the three-station bench); stats with it and on a once-a-minute pass |

`StallWatch` (reticulum-dart `lib/src/util/stall_watch.dart`) is the shape
for anything in flight that must notice silence: `start` with the request,
`progress` on each arrival (a flag, no timer work), `stop` when it settles.

**The sleep loops written `Future<void>.delayed` (2026-11-28).** The
sleep-loop rule matched `Future.delayed` only, and only with a written
duration, and it decided "in a loop" by a loop header within 12 lines above.
Most loops here are spelled `Future<void>.delayed(name)`, so none of them was
seen. Of 46 such calls, 25 sat in a loop; reading each one found eleven polls:

| The poll | Now |
|---|---|
| six "request a path, then look again every 150–600 ms" waits: the LXMF send self-heal (3 s), the rendezvous join (12 s), `RnsLink.ensurePath` (file, relay, Nomad and request links), the LXMF router twice (12 s), Wi-Fi Direct waiting for the path to leave Bluetooth (8 s) | `RnsTransportClient.awaitPath(dest, within, until:)`, completed by the engine's path post. Same budgets |
| the rendezvous lookup: a path request every 600 ms for 40 s (66 per window) | one request per 8 s (the owner's re-announce interval) left unanswered, woken by `awaitPath(until: appData)` |
| a new hub connection waiting for its first announce (every 200 ms) | a `Completer` completed by the announce handler, failed when the node goes down |
| Bluetooth switching on (every 150 ms, 3 s) | `CentralManager.stateChanged` (a broadcast stream on every platform) |
| a pull-to-refresh waiting for the feed to re-subscribe (every 100 ms, 5 s) | a `Completer` completed by the subscribe |
| the piece swarm's scheduler (every 20 ms, 50 ms with every peer busy, for a whole download) | re-plans when a piece request settles |
| a LAN sweep send on a full socket buffer (500 ms) | `RawSocketEvent.write` (writeEventsEnabled), at most 500 ms |
| the packet-lane sender's 2 s retry, slept inside its drain | a one-shot that re-queues the refused chunks; other peers' chunks go on meanwhile |

The rule now matches any `Future.delayed` / `Future<T>.delayed` (named or
written, not `Duration.zero`, not minutes or more) and reads block structure:
it reports a sleep when a block around it, within its own function, is a
`while`, a `do` or a condition `for`. A `catch` (a retry after a failure), a
closure, and a loop over items (`for (x in xs)`, a `for` over `.length`:
pacing between sends) end the walk. Waits with no event to listen to are
listed in the rule's `exempt` and `exemptAt` with their reasons: ACME's
polling (the protocol has no push), a tty's EAGAIN and drain while flashing,
i2p's per-round collection windows, Android DownloadManager progress, and the
archive's 40 ms between write slices.

### 8.32 The biggest legitimate input is the user's card (2026-12-02)

A collection made from a folder was tested with a few hundred files. Its
owner made one from a 400 GB memory card of about 8 million files and saw
nothing for two minutes: the folder was listed on the isolate that draws
(every path in memory) and each file measured there before the first word
of progress. Nobody had asked "what is the biggest legitimate input" (the
checklist in architecture.md). The rework (`collection_job_io.dart`, plan-
collections §2c) and what each step cost on the Pi with 10,000 files:

| | before | after |
|---|---|---|
| first progress | after the whole folder was listed | 0.25 s |
| stat and directory reads | asynchronous, one I/O round trip each | synchronous, on the job's worker |
| comparing with what is listed | the whole catalog in a map | one `IN (...)` query per 500 files |
| hashing a small file | 1.8 ms (a fresh 1 MiB buffer each) | 0.04 ms (one buffer) |
| writing 5000 rows | one statement a row | 50 to 100 rows a statement, 5x less |
| a version | per 200 files | per 5000 files or 30 s |
| serving | one held-file record per file | a keyed lookup when asked |

Two things worth knowing:

- **Measure compiled.** `dart run` showed pauses of 500 ms on the main
  isolate that were the JIT compiling new code; compiled ahead of time, as
  a phone runs it, the longest pause was 27 ms. A JIT number can send you
  after the wrong culprit (8.29).
- **Counters first.** `perf: collection-job` (looked, read, lookMs, hashMs,
  ackMs, indexMs) named both slow steps in one run; add them before
  guessing.

### 8.33 A collection on battery, and a carrier handed the same copy all night (2026-12-08)

A Hotwav making a collection from a folder lost 12% of its battery an hour,
1.6 cores busy on average with the screen off. Three costs, none of them a
copy of the files (a folder collection lists hashes, nothing else):

- **Dart's SHA-256 over every byte.** The phone has SHA-256 in its crypto
  instructions; Dart does not use them. `CoreHost.hashFiles` now hands a
  group of files (at most 64 or 256 MiB) to the platform: on Android
  `FileHashBridge.kt` (MessageDigest, BoringSSL), one background-priority
  thread. The job worker asks the main isolate per group, so a channel trip
  is paid per group, not per file; without the seam the worker hashes in
  Dart as before.
- **No limit on battery.** A job reads `batteryBytes` (256 MiB) on battery
  between charges, then waits for the charger (`waits: charger` on the
  job, saved, so a restart waits too) and goes on from where it was when
  `PowerState.powered` turns true. The decision is taken when the worker
  asks for the next group, so the group in flight is not hashed and is read
  first after charging.
- **A signed version every 30 s.** Each version is signed, counted, served
  again and may be announced. A batch is now 20,000 files or 10 minutes.

Not a collection cost but found beside it: our own mail routed through a
neighbour stayed in transit after the hand-over (custodyTransferred keeps
it for the next carrier) and the routed branch of `MeshStore.pendingFor`
never asked the copy ledger, so the same six messages went to that
neighbour about 100 times each in five minutes. The routed branch now asks
`mayMule` like the mule branch: once per station.

### 8.34 A profile, not a guess: what made 1.16.18 sluggish (2026-12-09)

The owner's Hotwav on 1.16.18 had its main isolate busy 71 to 82% of every
minute; on Android that is also the thread that draws and takes input
(Flutter 3.47 merges them), so the UI crawled. The stall watch named the
roots (`XprsLan.start` 150 ms per datagram, `CoreState.changed` timers, the
crypto worker's continuations, the Bluetooth event channel) but not what ran
inside them. Guessing from there is how 8.29 lost three fixes, so a profile
build on TANK2 (n5 debug key, `--profile`) was sampled through the VM
service for 90 s, on the same LAN:

| share of the main isolate | what | fixed by |
|---|---|---|
| 47% | `CoreState._flushNow` → `WappEventBroker.publish` → the XPRS wapp's `module_handle_event`, redrawing the 200-row traffic ring (and re-parsing each row's wire with the codec's regular expressions) at every `core.monitor` change, up to 4 times a second, **in its headless engine too, where nobody sees it** | the XPRS and Mesh wapps subscribe only when `hal_ui_attached()`; `core.monitor` is published at most once a second (`CoreState.monitorWindow`); a sighting's JSON is made once (`XprsMonitor._sightingJson`) |
| 16% | `MeshStore` statements, each its own zx commit (LZ4, AES, a new generation of `mesh.zx`), several per heard packet (`recordReceivedAm`, `noteReleased`, `txAdvance`, `purgeAm`); every commit also dropped the read cache, so the next read decrypted the catalog again | bookkeeping writes gather into one transaction committed 200 ms after the first (`MeshStore._gather`, `commitNow`); custody taken (`offer`, `reArm`) and our own queue (`txPut`) still commit before returning; `pendingCount` is kept until the next write instead of a COUNT per beacon and per offer |
| 3.8% | signing on the main isolate: every `q:identity` re-signed every binding, and the Reticulum statement was signed at every airing and thrown away | `q:identity` answered once a minute at most (the answer is aired: one airing answers everybody); the statement is signed only when due |
| 1.5% | `WappDelivery` checking each new packet's signature with pure-Dart secp256k1 | checked on the crypto worker first (`xprsWarmVerdict`), delivered when the verdict is known (`WappDelivery.verifyOffThread`, set at mesh start) |

And one fault the Hotwav's log showed by itself, counting lines (8.7):
`Mesh: a copy of c:… -> X1EPZ2 to carry (kept for the next one)` 66 times
in 100 s. `MeshStore.pendingFor` called a row "ours" by the active callsign
only, the hand-over by every name the device holds, so mail written under
another of our names went to the next hop without asking the copy ledger
and stayed in transit for the next session. Every relayed or carried row
now asks the ledger (`MeshStore.handedTo`) before it is offered again.

A second profile with those fixes (TANK2, 150 s from a cold start, so the
stall watch's start-up stack recording is in it) halved the samples, from
240 to 112 a second, and named the next three:

| share | what | fixed by |
|---|---|---|
| 11.7% | `MeshCustodyDelegate.onAirFrame` parking every overheard frame: an indexed read of `received_ams`, a COUNT of the store, a commit | an overheard frame joins the gathered commit (`offer(durable: false)`: nobody was told we hold it); `received_ams` is a set in memory, read once at `init`; `pendingCount` is at most a second old |
| 3.6% | `RnsService._queueLxmfRetry` → `MeshStore.txPut`, a commit per LXMF send | gathered: the retry queue is a second chance, the message's own copy is kept by its sender's store, and a receipt lost to a kill is answered again when the copy returns (`MeshCourier._reacknowledge`) |
| 3.2% | `XprsFileIndex.offer` checking each file announcement's signature here | `XprsFileIndex.warm`: worked out on the crypto worker, then offered again |

> **When the stall watch names only a root, take a profile.** A profile
> build installs over an n5 test build with `adb install -r`; its VM
> service address is in logcat; `setFlag('profiler','true')`, clear, wait,
> `getCpuSamples`, then attribute each sample to the outermost frame of our
> own and to the callers of the hot leaves (`vm_service` 15, offline from
> the pub cache, a page of Dart). The device need not be the slow one: the
> shares had the same shape, only smaller.
>
> **A headless engine must not draw.** `hal_ui_attached()` has existed
> since the first background wapp; a wapp that subscribes to a core topic
> for its screen subscribes only when it has one.

### 8.35 The next profile: lookups that normalised on every call (2026-12-09)

A third TANK2 profile (120 s, steady state, 1.16.18 plus 8.34) still had the
main isolate about 12% busy. Attributing every sample to our outermost
frame (`stacks*.tsv`, a page of Python over the profiler's stack dump):

| share | what | fixed by |
|---|---|---|
| 11% | `RnsService.lxmfDestForCallsign` scanning up to 4,096 observed nodes and normalising two names of each (`bareCallsign`, `trim`, `toUpperCase`) on every call; `xprsSiblingsInEarshot` calls it once per station in earshot, per packet | each node keeps `bareCall` / `bareLxmf`, made when the name is set; the scan compares strings. The next profile showed the miss path doing the same over the on-disk directory (7%): `_lxmfByName`, rebuilt only when the directory changes |
| 2.8% | `LogService.add` trimming the 2,000-row ring by one row per line once full: every line moved the whole ring | the ring grows to twice its size and drops half at once; readers still see the newest 2,000 |
| 12.4% | `MeshStore.commitNow`: with steady traffic every 200 ms window held a write, so the store committed five times a second | the window is 2 s (`MeshStore.commitWindow`); custody taken still commits before returning |
| 5–6% | `XprsGossip.notePointers` upserting every row of a directory read again and re-sorting the 50,000-row table for its cap | only pointers that moved are written (`_ptrLast`, per archive); the cap is enforced only when rows were added and the count passes it |

And one fault CI found: `MeshStore.pendingCount` (8.34) answered a count up
to a second old after any write, so a receipt that released a split
message's parts still reported them pending. Only a write that adds rows
(an overheard frame parked) may leave the old count standing now.

> **A lookup that normalises its table's keys on every call is a scan in
> disguise.** Normalise when the key is written, keep the normal form beside
> it, and compare.

### 8.36 Scrolling the chat: what ran on every redraw (2026-12-09)

The owner's Hotwav on 1.16.19 still scrolled the Chat wapp's room list and
messages with visible stutter. Its log said each LAN packet held the main
isolate 60 to 115 ms in `PacketGateway.receive`, and nothing said where.
The desktop, with a 100 MB archive and the same LAN replayed through it
(an `LD_PRELOAD` shim keeps it off the real network), spent about 10 ms per
packet: the cost depends on what that phone holds, so it is measured there
first, and the lines that will name it ship in the next beta:

| line | what it says |
|---|---|
| `perf: rx <stage>Ms= N= Max=` | the receive door's stages per minute: `session` (MSP), `parse`, `heard`, `post`, `wapps`, `netHeard`, `netWapps`; any stage of 100 ms or more is also said at once with the packet's type, sender and bearer (`RxCost`, at most once a minute) |
| `perf: meshStore commit/sweep/compact/pendingFor` | the custody store's own time |
| `perf: wapps <wapp>.event/tick/db/history` | each wapp's wakes, its clock, its own store and its archive asks (`WappCost`), totals of 20 ms or more a minute |

Two guesses the measurement disproved, and were dropped: a room column on
the archive (the wapps' standing `hal_xprs_history` asks take 1 to 6 ms on a
100,000-row spool, `core/tool/wapp_asks_time.dart`), and re-reading the
archive after each writer batch (the next read waits for no lock).

What was fixed without waiting, because it was wrong at any size:

| where | the shape | now |
|---|---|---|
| `MeshStore` | `autoCompact` rewrote `mesh.zx` inside a commit on the isolate that draws | compaction off at open; the ten-minute sweep calls `maybeCompact` after its own work |
| `MeshStore.sweep` | read every received id back after ageing a few | removes the aged ids from the set it keeps |
| `MeshStore.buildHaveBloom` | built for every session | kept ten minutes, dropped when an id is recorded or aged |
| `MeshStore.pendingFor` | read every held wire and looked up a route per row | wires read only for rows that go; routes memoised per call; `handedTo` asked first |
| `XprsMonitor.heardRecently` | a scan of every station per call, per room row | an index by base callsign, rebuilt when the table changes |
| room list (`rooms_field.dart`) | every row built on every redraw of the page; `_below` walked the list up to 8 times per row; two `RegExp`s compiled per row | `ListView.builder`; children by parent indexed once per list; patterns static |
| message list (`chat_view_field.dart`) | opened at an estimated bottom, then up to 8 jumps a frame each, laying out every bubble on the way; `MediaRef.findAll` and the media fetch ask at every bubble build | `reverse: true`, offset 0 is the foot; refs found once per text; fetch asked once a minute per message |
| avatars (`station_avatar.dart`) | a picture not held read the media store at every redraw | a miss is remembered 20 s, forgotten when `MediaFetch.events` says the file landed |
| older messages | a room showed its newest 50 and nothing further back | scrolling near the oldest asks `<field>_older` with that message; Chat answers with the 50 before it (`room_older`, keyset on `ts, seq`) |

> **A list redraws more often than anybody scrolls it.** Every receipt,
> reaction and message in any room rebuilt every row of the room list.
> Build only what is on screen, and keep per-row answers (names, presence,
> patterns, pictures) where the next redraw finds them.

### 8.37 Carrying for others: the same copy 455 times, and nothing a person wrote (2026-12-09)

1.16.20 made the owner's Hotwav scroll worse, not better. Its per-minute
lines (8.36) named the cause at once: the main isolate busy 61 to 77% of
every minute, `perf: meshStore pendingFor` 22 to 26 s of it (80 to 106
calls, the slowest 727 ms), the receive door's `session` stage another 22
to 27 s. Custody, not drawing. The log and TANK2's held store (`GET
/api/xprs/held`) said what custody was doing:

- **The same copy, again and again.** The Hotwav handed one message to
  TANK2 455 times in five minutes; TANK2 handed two to the Hotwav 113 times
  each in three. The store files a row under the person (`X1WATT`) while
  its packet names their device (`d:X36XK2`); `custodyTransferred`
  compared `d:` with the peer's name only, called the peer "a carrier",
  kept the row and noted the ledger, and the direct read (`target = peer`)
  never asked the ledger, so the next batch offered it again at once.
- **Nothing a person wrote.** TANK2 held 485 rows for others and 867 of
  its own handed to the Hotwav. Not one was a message: 572 file asks, 307
  history asks (`cmd:history kind:identity,… only:…`, mostly strangers'),
  198 file pieces (`off:`), 166 answers (`code:404`, `202`), 35 requests.
  Every addressed packet `XprsMailbox.worthKeeping` let through was parked
  as mail and handed to every phone met.
- **On the isolate that draws.** Each batch, and each scheduler tick for
  each peer in reach, read the store and parsed each candidate's wire
  (`_mayMule`), on main.

| where | was | now |
|---|---|---|
| what is carried | every addressed packet but presence | `XprsMailbox.worthCarrying`: what a person said (message, receipt, like, file description, group act, alert). Asks, answers, requests, mailbox declarations, file pieces: our own to a station in reach is a `live` row (column `live`), handed to that station alone and swept after `MeshStore.liveFor` (2 min); a stranger's is not parked, and offered in a session it is answered "duplicate" |
| what is already held | kept | `_purgeRoutine` on the store's isolate at start drops held rows that are not mail, 100 a commit |
| delivered | `d:` equal to the peer's name | the row's `target` (filed for this peer) or `d:` (`MeshPendingMsg.target`) |
| offered twice | the direct read ignored the ledger | every candidate asks `handedTo` (the ledger), and a session never offers one key twice (`MeshSession._sentKeys`) |
| the batch read | `pendingFor` on main, a wire parsed per row | `pendingForOffThread`: SQL on the store's own isolate (`startStoreWorker`, `_MeshStoreTarget`), the ledger lookups on main; `_mayMule` parses nothing (what a row is was decided when it was stored) |
| the scheduler | `pendingFor(peer, max: 1)` per dialable peer per tick and per sighting | `peersWithPending(peers)`, one call to the store's isolate, its answer kept in `_hasFor`; a new name in it runs the tick again |
| `MeshSessionDelegate.custodyBatchFor` | synchronous | a `Future` |
| `XprsForwarder.maybeForward` (mail for a third party off Reticulum or the LAN) | forwarded anything addressed to a station: strangers' history asks went on toward every gateway that reported their archives, 86 a minute, each held again for relay | the same `worthCarrying` rule; `notMail` counts what it refused |
| a copy re-offered in a session | a duplicate only by its id, so an id-less copy from a peer on the old version went through the receive door 123 times a minute | refused by the key it wears (its content hash when it has no id) |

> **A store that carries for others decides what it carries when it takes
> it.** Re-deciding at every hand-over means parsing every row at every
> session; deciding once is a column.
>
> **"Worth keeping" for an archive is not "worth carrying" over a shared
> radio.** An archive answers later on request; a carrier spends airtime
> and a battery handing over things nobody is waiting for.

### 8.38 Bridging LAN and Bluetooth like an iGate: what crossed, and what was worth it (2026-12-10)

Three minutes of the home LAN recorded on n5 beside the Hotwav's log
(401326): 2,434 datagrams, 240 distinct packets, not one message, mail or
post. 72% were stations' catch-up asks (`cmd:history`) and their answers.
The Hotwav carried 269 packets LAN -> Bluetooth and 83 back:

| what crossed | count | verdict |
|---|---|---|
| history asks, 37 for LAN stations, 46 for far ones | 83 | not for anybody on the other side |
| answers to them, 28 for LAN stations | 36 | the same |
| Bluetooth -> LAN copies of packets first heard on the LAN | 56 of 83 | a loop through a board's bridge |
| identities (replays of keys from weeks ago), announcements | 18 | now and then, not every time |
| events, files addressed to a person, mail notices | 23 | worth it |

`XprsBridge.worthBridging` is the APRS iGate's rule, per lane:

- **One copy per lane.** A packet heard on a lane is remembered there, so
  it is never carried back onto a lane that had it (9.2). Counted
  `heardThere`.
- **What a person said and every sensor report always cross**
  (`XprsBridgeKind.said`: `XprsMailbox.worthCarrying` plus observations and
  positions), whoever heard them already and whatever the clock says. Many
  stations have Bluetooth and LoRa and no LAN at all, and this is what they
  carry (the owner, 2026-12-10).
- **Station talk goes to its addressee.** Asks, answers, requests, file
  pieces and pings (`XprsBridgeKind.machine`) do not cross when the
  addressee was heard first-hand on the lane they came from
  (`recipientHadIt`), and cross only toward an addressee heard on the other
  lane, first-hand or through relays (`reachesOn`: a station behind a
  Bluetooth-only board with LoRa is on Bluetooth), never toward nobody
  (`notForThere`).
- **Announcements rate-limited per station and type** (identity, service,
  mailbox): toward Bluetooth every 30 min, toward the LAN every 10
  (`beaconTooSoon`).
- **Old replays of those do not cross**: `ts:` over 10 min old is a history
  answer, not live (`stale`).
- Nothing machine-only is offered to archives.

The firmware has the same rule in `common/xprs_bearer/xb_worth.c`
(`xw_worth`, asked by `bridge_out` for Bluetooth, the LAN and ESP-NOW; LoRa
keeps `lr_worth` and the QoS gate).

The log line names the type (`XPRS: bridged <id> t:<type> lan -> ble`), so
the next capture reads off the log. Each phone also sends every LAN packet
to the limited and the subnet broadcast and unicast to each peer; the
listener drops the repeats with one hash (`PacketGateway._seenAgain`), so
that was left as it is.

> **A bridge decides what the far side is missing, not what it could
> receive.** A copy for a station that already heard it, or for nobody
> there, is airtime on the narrow lane and a parse on every listener.

Measured after the change (TANK2, 1.16.21, same LAN, 2026-12-10): 16
packets a minute bridged, where the Hotwav had carried 115 a minute
before, and TANK2's main isolate at 7 to 10%.

### 8.39 A server on a Raspberry Pi, a release held up by one test in 1,960, and a network that was slower than its cable (2026-12-10)

One day's work on the home bench, from the owner's beta through to the
Pi, the server release and its install. None of it was a new algorithm. Each
item cost an hour because the obvious reading of a number was wrong. The
rules are at the end of each item.

#### A cgroup's memory figure counts the disk cache

The Pi's `xprs-server` unit showed `MemoryCurrent` = 1,073 MB, its whole
`MemoryMax=1G`, twenty minutes after boot, and `memory.events` counted
`max 1519`, then 3,092. That looked like a leak at its limit. It was not:
`memory.stat` split it into `anon` 237 to 440 MB (the program) and `file`
757 to 800 MB (the zx stores' pages in the page cache, charged to the unit
that read them). At the limit the kernel drops cache pages, and `max`
counts that reclaim; `oom_kill` stayed 0.

> **Read `anon` vs `file` before calling it a leak.**
> `cat /sys/fs/cgroup/system.slice/xprs-server.service/memory.stat`.
> `anon` growing hour after hour is a leak; `file` at the cap is a
> station that reads its stores. `memory.events` `oom_kill` is the only
> line that says the program died of it.

#### Writes per hour are a cost on a server too

The Pi wrote 0.49 GB to its SSD in its first 14 minutes up
(`/sys/block/sda/stat` field 7 × 512), about 1.3 GB an hour. The server
wrote 251 MB of that (`/proc/<pid>/io` `write_bytes`), and journald
another 79 MB, for about 90,000 log lines an hour. It also *read* 4.9 GB
in those 15 minutes (`rchar`), mostly its stores. The same 1.1.2 on n5 logs 8,000
lines in 10 minutes. The top lines, in 10 minutes on the Pi:

| lines | what |
|---|---|
| 3,405 | `RNS/engine: link request to … via lan: not forwarded (for us: false)` |
| 1,731 | `lxmf: … sent as one packet (local path — no link, unacknowledged)` |
| 903 | `lxmf: stored message for relay to … (… held)` |
| 831 | `one packet to …, unacknowledged` |
| 549 | `message … verified, delivering` |

Each is a routine event logged once per occurrence. On an SSD behind a
USB bridge, a gigabyte of writes an hour is a lot of work for a station
that has nobody looking at it, and the 1 GB journal cap
(`50-xprs-server.conf`) turns over every 11 hours, so the log of the
morning a fault happened is gone by the evening.

> **A routine event is a counter, said once a minute, not a log line**
> (8.7, `perf:` lines). Log what changed state (a link up, a peer
> learned, a refusal with its reason), never each packet that went its
> usual way. Before adding a line, ask how many an hour a busy station
> writes. Over a few hundred, it is a counter.
>
> **Measure a server's writes, not only its CPU.** `/proc/<pid>/io`
> `write_bytes` per process; `/sys/block/<dev>/stat` for the disk.

#### The updater cannot finish on a slow link

`xprs-server update` on the Pi held a TLS connection to GitHub for five
minutes while `xprs-server.new` stayed at 0 bytes. `Updater._get`
(server `lib/update/updater.dart`) collects the whole 25 MB binary in
memory (`res.listen(out.addAll)`) under a single 10-minute timeout for
the whole body, and writes it only at the end. On that link (21 KB/s,
measured with `curl -w %{speed_download}`) 25 MB takes about 20 minutes,
so every try would end in a timeout with nothing kept. The six-hourly timer would
have retried from zero forever. Installed by hand instead: downloaded on
n5, `sha256sum -c`, copied with `rsync --partial --append-verify` in a
retry loop (scp stalled when the link dropped), `install`, restart, the
old binary kept as `.prev`.

> **A download a station does by itself streams to disk, with a stall
> timeout, not a total one, and resumes with `Range:`** (8.6, "never trust
> the network"). The `.sha256` check stays at the end. Still to do in the
> server's updater: write as it arrives, fail when no byte came for a
> minute, continue from the size of `.new` on the next run.

#### A wired station is not a fast one: measure the path first

The Pi's `eth0` said `1000 full`, no errors. Yet a LAN copy from n5 ran at
30 KB/s, ping lost 10 to 30%, and the round trip was 15 to 140 ms
(n5 to the router: 0.5 ms). The FRITZ!Box's device list
(`fb.py data page=netDev`) showed the Pi's parent: a Wi-Fi extender at
`.146`, wired to the Pi, with a poor Wi-Fi link to the router (the owner
confirmed). The Shellys and an ESP sit behind it too. Turning off
Energy-Efficient Ethernet (`ethtool --set-eee eth0 eee off`), a known Pi
4 issue, changed nothing, and was turned back on.

This explains the slow SSH, the "connection reset" during key exchange
and the updater's stall, and it would explain any XPRS timing measured
against that station. It does not explain the Pi's daily freezes: during
a freeze the Pi's *own* journal stops, which no network fault does.

> **Before timing anything against a station, `ping -c 20` it and the
> router.** Loss or a round trip over a few ms on a LAN is a link problem;
> no software change will show up through it. A speed sample with
> `curl -w '%{speed_download}'` takes ten seconds. The router knows each
> device's parent: a device "on the LAN" may be one Wi-Fi hop away.

#### A machine that freezes cannot tell its own disk

The Pi hung after 47 h: ping answered, SSH reset, and the journal ended
with routine lines and not one kernel line (`journalctl -k` holds none
at all on that install). Nothing local survives a freeze that stops
writes. What now records it, off the machine:

- **netconsole** to n5: `/etc/modprobe.d/netconsole.conf` and
  `modules-load.d`, and `kernel.printk = 7 4 1 7`
  (`/etc/sysctl.d/90-pi-watch-printk.conf`). The default console level
  (3) sends errors only, so a `<4>` warning or a blocked-task report
  never left. With `hung_task_timeout_secs` 120, a stalled USB disk says
  which task waited, before everything stops.
- **A health line a minute** (`pi-health.service`, UDP to n5):
  `MemAvailable`, `Dirty`/`Writeback`, `/proc/pressure/io` and
  `memory`, the server's `anon`, `sda/inflight`, temperature and
  `vcgencmd get_throttled`.
- n5 keeps both in `~/pi-watch/` (user unit `pi-watch.service`).

> **For a machine that dies, the evidence goes somewhere else as it
> happens.** The last health line before the gap says whether memory,
> I/O or the disk queue was climbing, and the last kernel line says what
> the kernel saw.

#### One test in 1,960 held the release: tearDown deleted a folder a worker was writing

The app's `test` run had failed since v1.16.21: `1959 passed, 1 failed`,
`mesh_store_test: FileSystemException: Deletion failed … Directory not
empty`. Since 8.37 `MeshStore.init` starts the store's own isolate
asynchronously (`_startWorker`: open the file, then purge). A test's
`tearDown` called `close()` and deleted the folder while that isolate was
still opening or purging in it. The worker could also come up after
`close()` and run the purge for a store that no longer existed, or for
the next test's store.

- core 8cffa4e: a starting worker belongs to the `init` that started it
  (`_workerGen`). If the store was closed or opened again meanwhile, it is
  closed on arrival and runs nothing.
- app d64d781d: the three tests that delete a store's folder first
  `await MeshStore.instance.whenWorkerUp()`.

The chat session found the same shape in core's `collection_shelf` test
(core 6c7e894): the members' door answered before a just-made collection
was served, and a refresh after the archive was deleted threw. It failed
4 runs in 12 locally.

> **Whatever starts asynchronously exposes a future for "up"
> (`whenWorkerUp`), and what it starts belongs to one generation.**
> `close()` bumps the generation; a late arrival checks it and stops.
> Tests that delete a folder await the owner's "up" first. A door that
> answers for components still starting waits for them, or says "not yet".
>
> **A flaky test is a release blocker, so fix it the day it shows.** The
> two kept app main red from the v1.16.21 release commit on, and core main
> red across four commits (89bd569, 662fb7d, 7a9b36c, 8cffa4e). Every "is CI
> green?" check in between said nothing until both were fixed.

#### Two writers, one temporary file

Server 1.2.0's first start on the Pi logged `IdentityBackup: backup
failed: PathNotFoundException: Cannot rename … identity-backup.json.tmp`.
Two `backupAll` calls ran at once at start-up, sharing the `.tmp` path:
the first renamed it, so the second found nothing. Core 3f749f6 chains
the calls (`_writing`), one write at a time.

> **Atomic tmp + rename is atomic for one writer.** A singleton that
> writes a file from several async callers serialises them (a future
> chain) or gives each write its own temporary name.

#### Checklist, both editions

| before you | check |
|---|---|
| call a server's memory a leak | `memory.stat` `anon` over hours; `file` is cache |
| add a log line | how many an hour on a busy station; over a few hundred, a per-minute counter |
| ship a server feature that writes | `/proc/<pid>/io` `write_bytes` per hour, before and after |
| download anything on a station | stream to disk, stall timeout, resume with `Range:`, hash at the end |
| time XPRS against a station | `ping` it and the router; loss or more than a few ms means fix the link first |
| debug a machine that freezes | netconsole and a health line to another machine, set up before the next freeze |
| start something asynchronously in `init` | a "whenUp" future, and a generation that `close()` invalidates |
| write a file from several callers | one writer at a time, or a temporary name per write |
| tag a release | the full test run green on the exact core pinned in `.core-commit` |

### 8.40 A wapp engine that was never freed: the Mesh page empty after a day (2026-12-11)

The owner's Hotwav (1.17.1, up 17 h) opened Mesh to an empty map and "No
stations heard yet", with 2048 Reticulum paths and stations heard all
around. Nothing was wrong with the stations: the Mesh wapp never ran. Its
engine failed to load, and so did Chat's background engine, every few
seconds:

    BackgroundWapp: failed to start mesh: mmap failed to reserve
    0x200000000 bytes ... Out of memory (os error 12)

RSS was 870 MB, but the process's virtual size was 518 GB, at the limit of
arm64 Android's 39-bit address space (512 GB). Every wasm instance reserves
8 GiB of address space for its memory, and wasm_run kept every instance's
store in a global map that only `WasmRunModuleId.dispose()` emptied, which
nothing called. A page opened and closed kept two (the page's engine, and
the background engine stopped and started around it); about 62 of them
filled the space. Restarting the app was the only cure.

It leaked on the Dart side too, on every platform: each host function an
engine gives its wapp (about 200 closures over the `WappEngine`) went into
wasm_run's static reference maps and was never removed, so every closed
engine stayed reachable with its outbox and buffers. A desktop has the
address space to never fail; it only grew.

`WasmInstance.dispose` was upstream's empty `// TODO`. It now forgets the
module's references and drops its store (wasm_run README.xprs.md 3);
`WappEngine.dispose` calls it, a failed build frees what it made, a failed
background start disposes its engine, and the on-device compiler frees its
instance after each run. `test/wapp_engine_dispose_test.dart` makes and
disposes forty real Mesh engines: with the stub empty the process grew
328 GB (8 GiB each), with the fix it stays flat.

> **RSS is not the only memory.** A runtime that reserves address space
> (wasmtime, a JIT, a large `mmap`) can run out of it with plenty of RAM
> free. `VmSize` in `/proc/<pid>/status` says so in one line; read it when
> an allocation fails "out of memory" on a phone that is not short of RAM.

### 8.41 A beta that froze its first half minute (2026-12-13)

The owner's phone on 1.17.9 took no touch for about thirty seconds after
start: no drawer, no button. TANK2 (profile build, n5 key, cold starts,
`getCpuSamples` with each sample put in its second since launch) showed the
same shape, smaller. What held the main isolate, and where it went:

| share / cost | what | now |
|---|---|---|
| 17–19% of the first minute | the stall watch taking `StackTrace.current` for every callback registered in the first two minutes (`recordAtStart`), and for every one-shot timer always (some are made per packet in `RnsService._onInbound`) | no recording at start; a one-shot timer's place only while recording; while recording one registration in 16 (`recordEvery`). A slow unnamed callback still turns recording on |
| 17% of the first 30 s | every closed group's `t:moderate` acts checked again on main at start (`XprsGroups.hydrateSliced`), pure-Dart secp256k1, sliced but still on main | each batch of 64 checked on the crypto worker first (`xprsWarmVerdict`), the replay's check a lookup |
| 45–55% of four seconds, as the launcher appears | the same for every stored identity (`XprsIngest.rebindFromArchiveSliced`) | the same batching |
| 17% of the first 30 s, at 60% in its seconds | each own torrent's announcement signed five times on main at start (`_announceNow`), again 3 s later when the archives were learned (`force`), and once per 100-thumbnail batch while previews were made | the signatures on a worker in one go (`offThread`), the device's two records signed once for ten minutes, a forced repeat within two minutes dropped, thumbnails written without a version and the job's end telling once |
| ~1.7 s at start | `ObservedStore` reads on main before its worker was up: the first-seen map of every node ever heard (16,555), the named peers, the warm-start peers, the counts | all four on the store's worker, once it is up (`_soon`) |
| 9.5% steady | `RnsService._ensureRequests` hashing our own destination for every inbound packet; `_classifyAnnounce` hashing nine service destinations per announce | kept per identity |
| 5–6 s behind a spinner | the launcher waiting for its wapp scan, each of its ~40 awaits queued behind the rest of start | the last scan's list (manifests and icons, per profile) drawn at once, the scan replacing it |

Measured, same phone, same LAN, by screenshots: the launcher at 5.4–6 s
after the tap instead of 10–11 s; the drawer pulled up as the launcher
appears answers in 0.2–0.5 s of app time (it was about 1 s), and in 0.1–0.2 s
from 9 s on. Each cost in the table is gone from the next profile. (Shares
between two profiles' seconds are not compared: each window starts where the
profiler was switched on, a different moment of the start each time.)

> **Sliced is not off the main isolate.** Each slice gives the event loop
> back, but the work is still on the thread that draws, and Android takes
> input there too. A bulk replay of signed records at start warms the
> verdicts on the crypto worker first; the slicing stays for what the
> worker sheds.
>
> **Profile seconds, not totals.** A whole-run share hid that a few
> seconds were at 75% exactly when the launcher appears; putting each
> sample in its second since launch named them.

### 8.42 Fifty Telegram messages in one turn, and the commits under them (2026-12-15)

The owner reported the UI hanging for seconds after the Telegram bridge
arrived. A profile build on TANK2 with the owner's account, sampled through
the VM service (8.34), named it at once. The Telegram client itself
(decrypting, inflating, parsing) was 0.0% of the main isolate at start and
at rest; ahead of time it costs about 100 ms for a whole start on n5. (Under
`dart run` the JIT took 67 s to inflate one 53 KB answer with
`package:archive`: measure the code the phone runs, AOT, before blaming a
library.)

What froze the phone was switching a group on. Its 50 history messages went
to the receive door in one synchronous loop, about 115 ms each:

| share of the main isolate while 3 groups loaded | what | fixed by |
|---|---|---|
| 38.6% | `XprsTelegram._fetchHistory`, one turn for 50 messages | one message per turn (`await Future<void>.delayed(Duration.zero)`), also on the first link |
| 15.5% of it | `MeshCourier._acknowledge` signing a receipt for each Telegram message, which the publisher then drops | no XPRS receipt for a chat reached through an account on this device (`XprsAccount`): the account marks it read |
| most of the rest | Chat's writes per row: each `hal_db` write a zx commit, and LZ4 cleared its 256 KiB table for every block | zx: positions offset per block instead of clearing (a 4 KiB page 170 µs → 22 µs, output unchanged); an UPDATE that leaves a row as it was counts and writes nothing (Chat's `SET closed=0` on an open room was a commit per message) |

And at rest, unrelated to Telegram, 8.4% was `MeshCourier._reacknowledge`
signing a new receipt for every repeated copy: a catch-up replays an hour of
messages and the courier remembered 256. It remembers 1,024 now and sends
the receipt it already signed (XPRS.md 9.3, "the same receipt"). The read
receipt (`s:read`, Chat's `hal_xprs_read`) was the same waste a second time:
signed for every Telegram message a person opened, then held at the door. It
is not composed for such a chat at all now (`XprsReceipt.composeRead`).

> **A loop that hands items to the receive door gives the isolate back
> between items.** Each item reaches the courier, the archive and a wapp
> engine; fifty of them in one turn is a frozen screen, however cheap one
> looked on the desktop.
>
> **Longest stretch, not share.** The sampler's samples are timestamped and
> taken only while the isolate runs, so the longest run of them is the
> longest time nothing could draw: that is the number the person feels.
>
> **A background engine belongs to one profile.** Switching profiles left
> every background wapp running on the previous profile's stores, so what
> arrived next was filed there: a new profile's first Telegram rooms showed
> up in the old profile's Chat. `BackgroundWappManager` restarts its engines
> on `activeProfileNotifier`. And a row offered while no engine listens keeps
> its `history` and `own` marks for the courier's second offer.

### 8.43 Telegram files: what downloading costs and where it runs (2026-12-15)

Files from Telegram are kept in one zx archive (`telegram/Telegram.zx`,
reusable.md "The Telegram archive"). The first build ran it with the
archive's writer already on a worker and measured it on TANK2 while
Memetics' 18.5 MB of pictures and videos came in:

| what | where | measured |
|---|---|---|
| SHA-256 + SHA-1, cutting into 256 KiB pieces, the SQL | `tg-archive` worker (`StoreWorker`) | 5.4 s for 10 files, 18.5 MB; nothing on the main isolate |
| AES-IGE decrypt + SHA-256 check of each 512 KiB part | **main isolate**, inside mtproto-dart's `MtSession._onPacket` | `main isolate held 254 ms` / `260 ms by _onPacket`, once per part |

A quarter of a second per part on the isolate that draws, 43 times in a
minute for those files. Fixed by `MtSession.openOffThread`: packets from
32 KiB up go to the `tg-crypto` worker, smaller ones (every chat message)
are still opened in place, all in arrival order. Measured again on the same
download: `tgCrypto parts=43 bytes=18.6 MB workerMs=8369` (about 195 ms per
part, now off the main isolate) and no `held … _onPacket` line left. The
minute holding both the app's start and the download was 34% busy (a start
minute alone measured 36% the same day); the minutes after it 14 to 21%,
as before Telegram files existed.

Kept as they were, and why:

- **One file at a time, one part in flight to the writer.** Memory stays
  at one part (512 KiB) per stage whatever the file's size; the cost is that
  a history burst waits behind a big file. The automatic limit (20 MB by
  default, Bridges → Telegram) bounds that wait.
- **The reader on the main isolate** opens the archive read-only with 1 MiB
  caches and answers keyed lookups (`tokenOfTelegram`, `sizeOf`, `metaOf`)
  and a bubble's pieces. A video's poster and playback read the whole file
  with `archive.get`, as every `media.zx` video does; a ranged reader for
  big videos is the next step, for both stores at once.
- **Rows batched**: message rows commit once per 2 s burst or per 200
  messages, files once per 8 MiB of pieces.

> **A library's hot path is the host's main isolate unless the library
> says otherwise.** mtproto-dart is pure Dart with no isolates, so all of
> its work ran where its caller was. The fix keeps it that way: a pure
> function and a hook, filled by the host's worker.

### 8.44 Commits on the isolate that draws, and the index they wrote (2026-12-17)

The owner felt the UI go sluggish again after the Telegram work, most of all
when opening a chat group. Read off their phone (X1WATT, 1.17.20, log over
the remote API) and two TANK2 profiles (1.17.21 profile build, 8.34):

- **At rest** the main isolate was 17 to 20% busy, with stretches of 280 to
  440 ms every 10 s from the transfer scheduler's tick, up to 384 ms from the
  beacon timer and 808 ms from the minute sweep.
- **Opening a Telegram group** was not the bridge: its history came from the
  archive, one message per turn (8.42), and Telegram was 0.0 to 2.3% of the
  samples. One frame of 120 ms on the phone.
- **The longest stretches on TANK2** while five conversations were opened:
  207 ms `XprsOutbox.noteKept`, 201 ms `XprsFileAcl.bind` (from
  `XprsIngest._noteFile`, for every message with a file), 191 ms
  `XprsGossip.notePointers`, 129 to 187 ms `xprsKnownArchivers` answering a
  visitor's request. zx was about 9% of all samples.

Three of those four were one zx commit each. A KV write outside a batch is
a commit, a commit is a generation, and every generation wrote the store's
index; once an index passes 64 KB it went out LZMA2-compressed, at every
commit, whatever the store's own compression. On n5 a store of 8,000
single-put commits took 23 ms for the commit that wrote its 180 KB index;
a phone is about ten times slower.

| where | was | now |
|---|---|---|
| zx `_GenWriter.writeIndex` | the index of a store past 64 KB LZMA2-compressed at every commit | a `fast` store (every KV tree and SQL store here) writes its index with LZ4 like its pages: 8 ms where it was 23 on n5; compaction rewrites it anyway (zx 66d8c46) |
| `XprsFileAcl` | a commit per file binding | written behind (`KvWriteBehind`, reusable.md): one commit per two seconds of bursts, reads see what is pending |
| `XprsOutbox` | a commit per sent row and per "kept at" note | the same, both stores |
| `xprsKnownArchivers` | the whole list rebuilt from the archive for every caller, a request from a visitor included | kept a minute, dropped when an announcement is filed (`xprsArchiverNews`) or the archive reopens; `xprsArchiverMetered` kept a minute per callsign |
| scheduler tick, beacon | a stall watch line naming only the timer | `PerfLaps`: one line naming the steps when the whole took 100 ms or more |

Telegram itself, from the same reading:

- Link previews came as `[attachment]`: mtproto-dart called every media that
  was not a photo or a document `other`. It names them now, a link preview
  adds no words (the link is in the text), and a place, a contact, a poll
  and a die are said in words (mtproto-dart b4b2da3).
- A photo whose download failed once stayed `[photo]` for good: the failure
  was kept for the life of the process, and the archived placeholder was
  said again by the "said before" path before anything could replace it. A
  failure now waits ten minutes, and a copy said with words for its file or
  media (`XprsTelegram.saidStale`) is replaced by the better one
  (`asReplacing`), also when the conversation is opened again.
- A history fetch read the archive once per message for what it had said;
  it reads the conversation once (`saidOf`).

> **Count the commits of a callback, not its queries.** A keyed read is
> microseconds; a write that is its own commit is a generation with its
> index, pages and seal. Anything written once per event is written behind
> or joins a batch (`MeshStore._gather`, `KvWriteBehind`).
>
> **A library's defaults are paid by its busiest caller.** zx chose LZMA2
> for a big index to keep an archive small; the phone paid it at every
> commit of every store.

The first profile after these changes (TANK2, 180 s, Chat and ten
conversations opened) had none of the four left, and named one more: a
1157 ms and a 342 ms stretch, `XprsLineClient._onData` handing a whole
catch-up page from the archive socket to the receive door in one turn,
and `MeshCourier._reacknowledge` signing a new receipt for every repeated
copy it had not signed before (pure-Dart secp256k1, about 100 ms each).
The socket now hands one line per turn and pauses while lines wait; a
receipt never signed before is signed on the crypto worker
(`XprsReceipt.composeOffThread`, `RnsCrypto.xprsSign`, reticulum-dart
9d2a8c2, core 0396955).

| TANK2, 180 s, same steps | stretches over 100 ms | longest | main isolate busy |
|---|---|---|---|
| 1.17.21 (before) | 12 | 207 ms | about 12% |
| core 6b684c4 | 6 | 1157 ms (the receipts above) | about 12% |
| core 0396955 | 1 | 239 ms (signing our identity and mailbox once when the archive socket comes up) | about 10% |

### 8.45 Telegram rooms that took two minutes to open, and tests that did not see it (2026-12-20)

The owner reported that opening a Telegram group (Hotshots) showed nothing
for one to two minutes, and that the tests promised after 8.42 to 8.44 had
caught none of it. Read in the code, not guessed:

| what made Chat wait | where | now |
|---|---|---|
| opening a room handed over nothing until the account was online: `_wantHistory` answered false with no `TgAccount` | `XprsTelegram` | cache first: the archive's packets go to Chat at once with no account, no network, Telegram switched off included; Telegram is asked for what is newer after, when on and connected, and a room opened before that is asked for once it is |
| getting online fetched contacts, the 100 recent chats, every picture and every shown group's topics, at every start | `_online` | once a day; peers, pictures and topic titles are kept and read at start, off the isolate that draws (`offThread` for the peers' JSON, one bounded query each for pictures and topics) |
| a message in a group split into topics waited for the topic titles from Telegram | `_onMessage` | goes now: a topic's address needs no title; the folder is named when the titles come |
| a message with a picture waited for its download, behind every file queued before it | `_onMessage`, `_fileQueue` | goes now with words for its file; the copy carrying the file replaces it (`asReplacing`) |
| the MTProto client (socket, AES-IGE, inflating, parsing, catching up hours of updates of every group) on the main isolate | mtproto-dart, called from `XprsTelegram` | on the `tg-link` worker (`TelegramLink`, reusable.md); only messages of chats Chat shows cross, peers when changed, the session at most every 30 s as strings. The `tg-crypto` worker of 8.43 is gone with it |
| the session (every peer the account knows) JSON-encoded and committed 2 s after each update | `_saveLater` | encoded on the worker; the small part (keys, update position) every 30 s, the peers only when one changed, under a key of their own |
| switching on, or a start, awaited the connection | `_resume` | the connection runs in the background; a switch returns at once |

A switch turns Telegram off without logging out (Bridges and Bridges >
Telegram, `telegram.enable`): nothing talks to Telegram, the session stays,
and the rooms the device holds still open.

Found on the desktop with no network, after the tests passed: a refused
connection was an error, so the page showed the sign-in buttons and a raw
socket message, as if the person had logged out; and the group preview
(`peek`) asked Telegram only and showed nothing. Now a saved session that
cannot connect is `offline` (the account page, "Not connected", the kept
name), it connects again when an internet uplink comes up or a Telegram room
is opened (`RnsService.uplinkUps`, 8.31 shape 3, no timer), and the preview
reads the archive while Telegram is off or not connected. Seeding that
desktop found a third: a message that arrived before the archive had opened
(the catch-up right after connecting can) went to Chat but was never kept,
so the room was empty the next time with no network. Every message now waits
for the opening, a local file, as messages with a file already did; the test
"messages arriving while the archive opens are kept for offline" loses all
four without it.

The desktop's stall watch then named a 270 ms hold when a room was opened
cold: `saidOf`, the archive read for the replay, ran on the isolate that
draws, and the first open of the archive there paid zx's default key
stretching (scrypt N=2^15, 32 MiB), which `ZxArchive.create` wrote into the
file when the collection was made; the opener's `scryptLog2N: 1` does not
change a file that exists, and a compaction keeps it. Two fixes: the replay
and the preview read on the archive's worker (`said`, `kept`), and a new
archive is made with `kdf=10` (its password is a random 256-bit key; first
read 270 -> 9 ms, worker open 630 -> 110 ms, AOT on n5). An archive made
before is moved to the cheap key by zx itself: a store opened with a lower
`scryptLog2N` than its file has is compacted at the handle's first look,
every block sealed again under the new key (zx `zxRekeyBlock`, nothing
decompressed), and the Telegram archive's worker takes that first look as it
opens. Measured on such an archive (AOT, n5): the first run migrates on the
worker (400 ms), and from then on the first read on the isolate that draws
is 25 ms instead of 270, and the worker opens in 28 ms instead of 630.

**Why the tests had not seen it.** Every guard rule matches a spelling,
and none of these was a spelling: an `await` on the network before Chat
was handed anything is ordinary code. What catches them now:

- `core/test/telegram_cache_first_test.dart` drives the bridge with a link
  that connects and never answers (a phone with no network): the first kept
  message must reach Chat within 100 ms of opening, with no call to
  Telegram before it; switched off, the room still opens and no link is
  made, and stays off after a restart; a message with a picture is in Chat
  while its download never finishes; 200 live messages and 2,000 peers
  arriving never hold the isolate 60 ms (`MainBudget`; 14 ms measured under
  the JIT on the Pi). The test found two faults before any phone did: a
  message with a file looped forever when the archive failed to open, and
  switching on waited for the connection.
- The guard's `telegram-client-off-main`: the client's types only in
  `telegram_engine.dart`, which only the worker entry imports.
- `tool/bench_main_isolate.py <serial> [minutes]` on a phone: fails on a
  hold of 100 ms or more or a minute over 25% busy, from the stall watch's
  own lines. Run it before releasing Telegram, receive-door or Chat changes.

> **Ask what the screen waits for, not only what runs on the isolate.** A
> room that shows nothing for two minutes has nothing heavy on the main
> isolate at all: it is waiting for the network in a place that should
> never have waited. The test for it is a fake network that never answers.

### 8.46 A store that never compacted, and a compaction that took 600 MB (2026-12-23)

The home server was killed by its 1 GB limit, seconds after "XPRS archive:
compacted", and the owner's phone had one core busy with `xprs_outbox.zx` at 3.2
GB. Three faults, each found by measuring a copy of the files
(`stats()` gives size, size after the last compaction, and commits):

| fault | measured | now |
|---|---|---|
| zx looked whether to compact only after an SQL statement. A store written through its KV API (`KvWriteBehind`: outbox, file rules) was never looked at | 85,544 commits, 1.6 GB, for under 1 MB of data | every commit counts, whoever made it (`_Open._committed`); the look follows in a turn of its own |
| merging and rewriting the archive used zx's desktop defaults: 128 MiB of changed pages (four times that once decoded), 32 MiB for each index, a worker for each core | +609 MB for 10 s | `openStoreDb` gives every store 8 MiB, 4 MiB and one worker: +253 MB, the same time |
| every question from another station sent the waiting rows to be written at once | a commit a second, 270 KB each: 500 MB an hour for 5,000 rows, so the file doubled and was rewritten every two hours | at least 5 s between two such batches (`XprsArchive.handGapMs`), the first at once |

Three things to keep:

- **A limit in raw bytes is not a limit in memory.** A page being changed is
  about four times its size on the heap.
- **Look at the heap before setting limits.** The snapshot after the merge showed
  39 MB in use while the process held 240: the rest was buffers not yet
  collected, and no setting of ours changes that part.
- **When a file grows, count its commits.** Bytes per commit times commits per
  hour is the growth; the rows were not the problem.
- **A note is worth a commit only if somebody reads it.** The outbox noted every
  copy handed to an archive; 4,215 of 4,289 notes were about station talk nobody
  can open, and the clean-up dropped the lowest hashes, not the oldest, so they
  were written again without end.
- **A compaction runs on the thread that commits.** A store that can be large and
  is written on the main isolate (`profile.zx`) opens with `autoCompact: false`.

### 8.47 A core busy for hours: pictures compressed again at every compaction (2026-12-23)

The owner's Hotwav had one Dart worker at 100% for 7 h 42 min, almost without
system calls. `simpleperf` gave offsets into `libapp.so`. The released code was
compiled again at its tag with the same Flutter and
`--extra-gen-snapshot-options=--save-debugging-info=<file>`; the code section has
the same size and layout, so `nm` on the unstripped result named them:
`ContextMap`, `ZcmPredictor`, `OrderModel`, `Mixer`. That is zcm, zx's strongest
compressor. No sealing, no retries.

`ZxDbStoreOptions` alone means `compression: 'max'`; only `ZxSqlDb.open` without
options, and `openStoreDb`, mean `'fast'`. The Telegram archive passed options
(for its signer) and so coded every new picture and video with zcm at each
compaction: 4 MB took 9.1 s and 39 s of CPU on n5, against 11 ms with `'fast'`,
and got no smaller. A run cut short by Android starts again.

> **Passing `ZxDbStoreOptions` means naming the compression.** Media is already
> compressed; a store on a phone is `'fast'`.
>
> **Offsets are enough.** Build the tag again with the symbols saved before
> guessing from strings and file sizes: three plausible suspects were wrong.

### 8.48 What it cost, minute by minute, on the device (2026-12-23)

The two entries above took a day, because the phone could only say "a DartWorker
is at 100%". Since 1.17.29 it says which one, doing what, since when:

- `UsageRecord` (core `platform/usage_record_io.dart`) writes one row a minute to
  `usage/usage.jsonl` (and `.1`, 1 MiB each, about three days) and
  `GET /api/usage?n=`: CPU of the process and of its four busiest threads, work in
  hand and finished, private memory, swap, disk traffic, battery, tier, holds.
- Every half hour, when memory grew by 100 MB, or when a thread stayed above 70%
  for 3 minutes, a second row says what the memory is (`dart`, `native`, `java`,
  `graphics`, ...) and how large the twelve largest stores are and how much they
  grew. With a busy thread, the last `perf:` lines go with it, and the log says
  `perf: thread DartWorker/123 busy for 3 min; in hand: tg-archive drain 184s`.
- `WorkInHand` is where the names come from. **Whoever hands work to another
  isolate says so**: `StoreWorker`, the archive writer, `offThread` (the function's
  name, or `debugLabel`), collection jobs. A new worker does the same.
- A busy thread with `nothing said` is code nobody announced: take `simpleperf`
  offsets and name them with `tool/release_symbols.sh <tag> <offset>...`, which
  compiles the tag again with its symbols (about ten minutes).

The record holds no messages and no people, and is not sent anywhere.

On Android the Dart heap has no name of its own and is counted as `unnamed`;
`native` is the C library's heap. `cpu` is of one core: 100 is one core busy.

### 8.49 The first mail of a run read every stored file (2026-12-23)

Sending a two-line e-mail held the main isolate for 0.77 s on TANK2 and made
the owner's Hotwav stop answering, once per run: the first hosted write of a
run sweeps the pieces of an upload a crash cut off, and the sweep was
`DELETE FROM media_part WHERE sha256 LIKE 'up:%'`. `LIKE` reads every row,
and a row of `media_part` is a 256 KiB piece of somebody's picture: 1.2 s and
500 MB for a 200 MB store on n5, on the isolate that asked. The worker that
writes and seals the mail was innocent; the cost was in the three lines that
keep its result.

- **A key range, never LIKE, on a table of blobs**: `sha256 >= 'up:' AND
  sha256 < 'up;'` takes 4 ms on the same store (8.7: keyed lookup, never a
  scan).
- **"The first time in a run" is a case of its own.** The second send was
  fast, so a test that sends twice and times the second sees nothing. The
  stall watch named the hold in one send after a fresh start.
- **The biggest legitimate input is the owner's store** (8.32): TANK2 holds
  a few test pictures, the Hotwav years of media.

### 8.50 Three checks that fail by themselves (2026-12-23)

8.49 was the same kind of fault as 8.37 and 8.7: work that reads as free
where it is written and is paid for on the owner's phone. A rule in this file
did not stop it (the slow statement was old code a new path began to call),
and the spelling guard cannot know that one statement reads a table. So three
things now fail without anybody remembering anything:

**1. A statement that reads a whole table fails its test.** zx says when a
statement read a table to its end with no key narrowing it (`ZxScanWatch`).
Where assertions are on (every test, every debug run, never a release),
reticulum-dart's `ScanGuard` (started by the store openers) prints the
statement and throws outside it, so the test fails even when the store
swallows its own exceptions, as the sweep of 8.49 did. The check is on the
shape, not the size: three rows are enough, so it fails on the day the
statement is written. The 82 statements the four suites made on the day it
was added are listed as known (`core/lib/src/storage/scan_known.dart`,
`ScanGuard.known`): found, not judged right. That list only gets shorter. A
new one is given a key, a key range, an index or a LIMIT.

**2. The media store works on its own thread.** `MediaStoreWorker` (core)
gives each media store a worker on the same file; `putBytesAsync`,
`putHostedAsync`, `getAsync` and `beginHostedAsync` hand it the hashing, the
sealing of pieces and the commit, and say "the file is here" on the asking
isolate when it is done. Mail (both ways), a fetch through a visit, the page's
upload door, attaching in a wapp, link cards, kept media, torrents, Blossom
and the remote API go through it. Still on the asking isolate, because the
code around them is synchronous: the packet-lane and inline-sender stores,
the group index, directory and keys files, shared folders, deposits, the
bulk spool, a group picture, two reads from disk in `rns_service`, the i2p
store and the two `hal_media_put` verbs (a wapp is answered in the call).
They are the next to move, and a guard rule follows when none is left.

**3. The stall gate.** `tool/stall_gate.py run <adb serial> --steps
tool/stall_gate/<device>.json` stops the app, starts it, opens every wapp,
runs the device's taps (TANK2: a mail to its own address) and fails on a
`held` of 100 ms or more (the stall watch reports from 100 ms now, it was
250), a frame of 250 ms or more, or 30 skipped frames. It records the
commits of the app, the core and reticulum-dart; `release.sh` asks
`stall_gate.py check` and refuses a release with no pass since `lib/` or
`assets/` last changed in any of them (`--stall-gate-waived` on the owner's
word only). The phone should hold a profile of real size; one made for that
is still owed.


### 8.51 Opening a room read the whole room (2026-12-23)

The owner waited half a second to two seconds for a chat to open. A phone
with small rooms (TANK2) did not show it: 70 to 240 ms from the tap to the
frame. The cost grew with what the room held, and each room is a zx file of
its own with no size cap. Timed outside the app on room files of four sizes
(`ORDER BY ts DESC, seq DESC LIMIT 50` with an index on `ts` alone, the
hearts of every message, the receipts owed):

| rows in the room | one open, before | after |
|---|---|---|
| 500 | 2 ms | under 1 ms |
| 5,000 | 31 ms | under 1 ms |
| 50,000 | 282 ms | under 1 ms |
| 200,000 | 1,137 ms | under 1 ms |

All of it on the isolate that draws, inside the tap.

| what | the shape | now |
|---|---|---|
| the newest 50 | sorted by `(ts, seq)` with an index on `ts` only: zx read every row and sorted them in a temporary tree | index `messages_ts_seq(ts, seq)`; the old `messages_ts` is dropped, because while it exists the planner takes it for a `ts` range and sorts again |
| their hearts | a join of `reactions` with a sub-select of the newest 50, planned as a scan | `mid IN (the fifty drawn)`, on the reactions key |
| receipts owed (1:1) | `dir='in' AND read_sent=0 ORDER BY ts`: a scan | index `messages_owed(read_sent)`, named in the statement (`INDEXED BY`), no ORDER BY |
| older pages, a jump up the history | keyset with OR: a scan of 0.5 to 60 ms | a `ts` range read a few rows wide, the ties stepped over in the wapp |
| the newest date | `max(ts)`: a scan | `ORDER BY ts DESC LIMIT 1` |
| the schema | eleven `CREATE ... IF NOT EXISTS` / `ALTER` per file per engine start | one read of `meta.schema`; the statements run once per file per schema number |
| the launcher count (`unread_publish`) | one to three reads per unread room, at every open and every message kept (added 2026-12-22 with the mute rule) | one read of the unread rooms with their switch and parent; a parent is asked once per pass |

An open is 9 to 14 statements now, whatever the room holds.

And three changes in the host, none with a timer:

- **The tap draws first.** A room whose newest messages the host holds is
  drawn in the tap's own frame; the wapp is told right after that frame. A
  room it holds nothing of is asked at once, as before, so no empty frame.
- **Rooms on screen are read ahead** (`"warm": true` on the rooms group,
  `rooms_warm` to the wapp): the newest 30 of each row the list has built,
  one room per idle turn of the scheduler (`scheduleTask`, `Priority.idle`:
  no frame due, no animation running), each room once per visit, 24 rooms at
  most, only while the list is what is shown. The headless engine has no
  list, so it never does this. Nothing is opened or marked read.
- **A slow open names itself**: `perf: room open Nms to the frame, Nms
  with the wapp (wapp Nms, db Nms in N statements, held N, drawn N)` when
  the tap to the frame that drew the room took 100 ms or more, or the whole
  open with the wapp's answer 250 ms.

**And an empty room asked the archive from the beginning, at every start**
(found by the stall gate on TANK2 the same evening: `perf: archive query
took 383ms (rows=0 limit=60 ... since=false ... room=local)`, 806 ms on a
cold start). Chat refills Local, Regional and Global from the device's own
archive at start (`xroom_backfill`); the room is not a key of the archive
(the scope is tested on each row's wire), so with no date the core read
every message sent to nobody, looking for sixty of a room that has none. A
room with messages asked from its newest; an empty one had no date at all.
It asks from a date now: thirty days back the first time, afterwards from
its last answered ask less a week (a message left with a station arrives
days late under its own date), kept per room in the wapp's key-value store
(`xfill.<room>`), and never from a date ahead of the clock. That bounded
the read and did not cure it: TANK2 held enough public traffic of the last
week that the same ask still took 405 and 648 ms.

**The cure: the room is a key of the archive** (core `XprsArchive`,
`room_of(id, room, type, pts)` with `idx_room_of(room, type, pts)`). Every
talk row sent to nobody is listed under its room when it is filed; an old
archive is listed once by the writer thread, a page at a time on
`(toc, type, pts)`, and the index is made last, so its presence says the
list is whole (the `heard_by` pattern). A room ask with nothing else
narrowing it reads the list on its index and each packet by its key; any
other ask is answered as before. Lines age out by key range per room and
type, and a line whose packet went another way is taken out when an ask
meets it. No statement of it reads a whole table (the scan guard runs in
its test, `core/test/xprs_archive_room_list_test.dart`).

The test that holds it: Chat's native suite records every statement of an
open, an older page and a jump, asks zx for the plan of each
(`EXPLAIN QUERY PLAN`) and fails on a bare `SCAN messages` or a temporary
tree; it also bounds the number of statements.

> **A statement is judged by its plan on the biggest store, never by its
> time on the bench.** `ORDER BY a, b` needs an index on `(a, b)`; an index
> on `a` alone reads everything. An index the planner prefers wrongly is
> removed, not worked around.

### 8.52 Mesh: a statement per station at every pass (2026-12-24)

The stall gate failed on one thing, opening Mesh on TANK2: `module_init`
472 to 1,139 ms, then the thread that draws held 200 to 800 ms every five
seconds for as long as the page stayed open (`perf: main isolate held ... by
timer from _WappPageState._loadWapp`). `perf: wapps` named it:
`mesh.dbN=4861 mesh.dbMs=1528` in one minute, `mesh.tickMax=244`.

The wapps' shared station store (`apps/sdk/wapp_stations.c`, Mesh and
Check-in) compared what the core says with its table a row at a time:
`wst_heard` for everybody in earshot (up to 600) and `wst_active_sync` for
everybody active today (up to 5,000) each read the station's row to learn
that nothing had changed, and wrote each change in a commit of its own. Each
start also ran two schema probes, a `CREATE TABLE IF NOT EXISTS` and
`UPDATE places SET last = act`, a rewrite of every row.

| | before | after |
|---|---|---|
| a pass over 400 active stations with nothing new | 400 statements | 0 |
| a start with 400 stations kept, and its first pass | over 400, and every row rewritten | 37 |

- The values the passes compare (reach, heard time, activity time, whether
  the row exists) are kept in memory by callsign: read once in pages of 200
  by key, kept in step by the one reader and the one writer of a row,
  dropped when the forget DELETE runs.
- A start on a table already in today's shape is one read.
- What a pass changes is one commit (`wst_batch`).

> **A row read to learn that nothing changed is still a statement.** When a
> pass compares many rows with what somebody else says, keep the compared
> values beside the pass and ask the store only for what differs. Count it
> in a test (`wst_db_calls`, apps `mesh/tests/native/test_mesh.c`).

### 8.53 Chat: every group looked after at every groups change (2026-12-24)

The owner reported about 30 s to open a bridged Telegram group of 21 folders
(Embaixada). `tool/bench_main_isolate.py` on TANK2, a member of the same
group, while seven of its folders were opened in turn:

| TANK2, 3 min, same steps | holds of 100 ms or more | longest | busy per minute | Chat statements in the busiest minute | Chat event time in it |
|---|---|---|---|---|---|
| Chat 0.10.107 | 47 | 622 ms (`CoreState._flushNow`) | 38, 46, 26% | 78,947 | 18.2 s |
| Chat 0.10.108 | 6 | 154 ms (a frame, opening a room) | 23, 24, 20% | 3,841 | 1.9 s |

`core.groups` is announced with the whole list at every change to any group:
an identity heard again, a witness counted, a member let in. Chat's
`xgroups_refresh` answered each announcement by ensuring, titling and
bumping the room of every group it is in, nine statements a group, changed
or not: 198 for 22 groups, several times a second while the group's traffic
came in, in the page's engine and the background one.

- Chat keeps, per group, one number for what the core said of it and the
  title its room got (`g_gsig`, memory only). A group said the same way
  again costs nothing; a renamed folder costs its own room (14 statements).
- The limit is a test: `a_groups_change_looks_after_only_the_groups_that_changed`
  (apps `chat/tests/native/test_room.c`).

Found on the same phone and in the same rig: a folder room made while
another room was open announced every old message kept of it as new
(`group_refill` rows are "said before" now, whichever room is on screen).

> **A topic that carries "something changed" is answered per thing that
> changed.** The announcement has no detail, so the listener keeps what it
> last acted on and compares; work per item on every announcement is a
> multiplication waiting for a bigger list.

### 8.54 The question a partner archive asks, walked at every ask (2026-12-26)

Two archives that hold the same person's mail ask each other for it with
their ordinary catch-up (XPRS.md 12.9.9), and the answer adds what that
person said or was sent: `XprsArchive.query(about:)`. As `fromc IN (...) OR
toc IN (...)` it used no index and walked every message of the window: 505 to
563 ms for one row on TANK2, on the isolate that draws. It had been rare,
because the catch-up itself was starved by the groups (`docs/archiver.md`,
"How a station asks"); with that fixed the question came up to once a minute.

For up to 60 pairs of person and type it is now an index range each
(`idx_pk_ft`, `idx_pk_tt`), merged newest first; for more it stays one walk.
`core/test/xprs_archive_about_test.dart` holds both to the same rows.

> **Unblocking a queue raises the rate of everything behind it.** After a
> fix that makes something run again, read the `perf:` lines of the device
> before calling it done: the next slow thing was hidden by the first.

### 8.55 Four things found while looking for a kill (2026-12-26)

The server on n5 was killed for memory at 00:14:10, having grown to its 1 GB
within seconds. The cause was not found; reading every silence of three days
in its log found these instead.

| What | Before | Cause and fix |
|---|---|---|
| Archive asked for five or more ids at once (`id IN (...)`) | 5 to 9 s, the main isolate busy | zx counted each value of a list as a tenth of the table, so five looked dearer than reading all 1.7 million rows. A list on a unique key is as many rows as it is long (zx `_matchIndex`, `test/in_list_plan_test.dart`) |
| A stranger's text of megabytes, read as a packet | 26 s for 1 MB, never done for 2.3 MB | `XprsPacket.parse` tested what follows every ` via:` and ` sig:` to the end. The trailer is found once, from the end; and a door that takes a packet refuses more than `XprsPacket.maxReadBytes` (8 KB), over a Reticulum link as over HTTP |
| A store of 147 KB on 468 MB of disk | 44,169 commits kept | zx looked at the size every 32 commits of one run, and this store makes fewer. The first commit after opening looks too |
| A station with maps of its own asked others for one | 12 to 19 s after each start | its folders were listed after the hubs answered. `XprsSharedFolder.list()` needs no network and comes first |

> **A limit on one door is no limit.** TCP and HTTP had refused long texts for
> weeks; the same words came in by a link. When a door gets a limit, look for
> the other doors to the same function, and make the function itself bear
> what a stranger can send.

> **A file kept in order "every N writes" is not kept in order when a run
> makes fewer than N.** Count from the file, or look once at the start.

### 8.56 A receipt held an internet hub open for five minutes (2026-12-26)

TANK2, told it is on battery, screen off, five minutes each: 23% of one core
and 1,155 Wi-Fi packets a minute with the hub closed, 57% and 6,765 with it
open. And it was open all the time: the phone's receipts for what it was sent
each opened it for five minutes (8.23 counted a receipt as mail worth a hub),
also when the writer was on the same LAN. `XprsHubAsk` (core) decides now:

| Our own packet, on battery | Hub |
|---|---|
| a receipt | never. Left with an archive of ours over the open socket (`XprsMailbox.depositCopies`), else in the kept LXMF queue |
| a message to somebody heard on Bluetooth or the LAN | only when no receipt of theirs came in 30 s |
| any other message | at once, as before |

One bot made it worse. A bot's list of messages it was handed lived in memory,
so after each restart of its station the copies still held elsewhere were
answered again: one question got four answers on four days, each a set of
eight parts to confirm. The list is in the bot's archive now (`heard`,
`XprsBots.readHeard`), and such a copy gets the receipt that ends it.

> **An answer to a machine is not worth what a message is worth.** Before a
> packet may switch something on, ask who is waiting for it, and until when.

### 8.57 Nobody looking, with somebody reading (2026-12-27)

A mail reached an open Emails page after five to fifteen minutes. The mail ask
has a pace of 2 minutes while somebody looks and 15 while nobody does, and the
app answered `CoreHost.anyoneLooking` with `LauncherVisibility`: true only while
the start screen is the top page. Inside any wapp the whole catch-up (mail,
rooms, groups) ran at the pace of a dark screen. The answer is now the
lifecycle (`appInFront`). `LauncherVisibility` stays what it is for: timers that
draw the start screen.

On battery this has a price while a wapp is open: a phone with no socket to an
archive asks for a hub once a minute (8.54, somebody is looking). With the
screen off, and after a start with no screen, nothing changes.

> **A seam is wired to what its words ask, not to the nearest boolean.** The
> core asks "is anybody looking at a screen"; the launcher answered "at me".

### 8.58 A download worked on the isolate that draws (2026-12-28)

The torrents of 2026-12-27 were finished and tested by what arrived: right
bytes, resumed after a kill, two sources at once. The main isolate was busy 55
to 60% of the time during a download on TANK2, it was written down as
"improve later", and the next feature (direct lanes) was built on the same
path. The owner had to say it: the app is slow again, for the reason this
file is about.

`perf: main isolate busy` during a 200 MB download over a hub, on a desktop,
named the shape: 12.6 s a minute in 81 callbacks, so about 150 ms each, one
per piece of a MiB. In `RnsResourceReceiver`, called from the socket's own
callback: AES-CBC, an HMAC and three SHA-256 over the piece, and each hash
over `[...data, ...random]`, a list of eight bytes per byte made to be hashed
once. The sender did the same in the other direction.

Link code is a library class, pure Dart, without an isolate, so it ran where
its caller was: §8.43's lesson, two weeks old, for the same kind of work.

| what | was | now |
|---|---|---|
| file links, their encryption, piece hashes, serving, whole-file fetches | main isolate | `rns-files` isolate (reticulum-dart `file_plane.dart`); it sends to and learns paths from `rns-transport` directly (`RnsTransportClient.attach`) |
| `FileTransferNode` on the host | did the work | decides and hands over: a packet of a file link goes to the plane, a finished and checked piece comes back (`TransferableTypedData`, not copied twice) |
| what we serve | read, sealed and hashed on main | main says whether it may be served and reads it (quota and stores are there), the plane seals it |
| direct lanes | wired on main first | `rns-direct`, talking to `rns-files`; main never sees a packet of one |
| hashing a piece | `[...a, ...b]` | `RnsCrypto.fullHashOf([a, b])`, nothing built |
| HDLC framing of a hub's stream | a call per byte | runs between special bytes copied whole |

Same two desktops, same hub, 200 MB:

| | main isolate, downloader | main isolate, sharer | speed |
|---|---|---|---|
| before | 27%, 81 holds of ~150 ms a minute | 26% | 1.4 MB/s |
| now | 6% | 3% | 2.0 MB/s |

On TANK2, 60 to 100 MB from a desktop:

| | main isolate | `rns-files` | speed |
|---|---|---|---|
| before | 55 to 60% (about 23% without a download) | | 0.2 to 0.6 MB/s |
| plane, through the LAN relay of a server | 33 to 35% | 0.9 s of work a MiB | 0.25 to 0.4 MB/s |
| plus a direct lane and `aes_cbc.dart` | 19 to 22%: as without a download | 0.27 s a MiB | 0.5 MB/s |
| a film played while it loads (74 MB) | 20% | 0.21 s a MiB | 1.2 to 1.5 MB/s |
| 1 GB, two pieces at a time | 17 to 19% | 0.18 s a MiB | 1.2 to 2.7 MB/s |

`aes_cbc.dart` (reticulum-dart) is AES-256-CBC over whole blocks: 11 ms a MiB
where pointycastle's block cipher took 66 on n5.

`perf: rns-files busy= in= pieces= served=` once a minute shows the work
where it is now. The guard refuses the classes that carry file bytes
(`file-bytes-off-main`) outside the plane.

What is left on main during a download: the hub's TCP socket and its framing.
It belongs in `rns-transport` ("Stage B" in `rns_transport_engine.dart`).

> **A feature is not done when its result is right. It is done when its
> busiest minute has been read.** Run the feature at its heaviest and look at
> `perf: main isolate busy` and `held` before the report, not after a
> complaint; a number over 10% that the feature caused is a defect of the
> feature, with the same rank as a wrong byte.
>
> **Do not build on a path known to be on the wrong isolate.** "Improve
> later" for a cost on the main isolate means every next feature adds to it.

### 8.59 One engine inside another's call stops the app for good (2026-12-28)

TANK2 stood still on a link to a torrent while a page of the Torrents wapp was
open: no thread at work, the main thread waiting. A module's host call
published an event, the broker woke another engine at once, and the WASM
runtime, which holds a lock during a call, waited for itself. The guard
(`WappEngine._inModule`) counted per engine, which covers only a module that
hears itself. It counts all engines of the isolate now, and an event published
inside any call is delivered when that call has returned.
`test/wapp_engine_nested_test.dart` never returns without it.

> **A stall with no thread running is a lock, not a load.** `top -H` on the
> process tells the two apart in a second.

### 8.60 Status copied its feed at every opening (2026-12-28)

Opening Status held the isolate that draws 328 ms the first time after a start
and 185 to 227 ms at each of six openings right after, with nothing new, on
TANK2. The page showed what it had kept at once; what followed was the fault.
The feed has a store of its own (`ActivityArchive`), and posts that came while
the page was closed reached the packet archive only. So each opening read the
newest 120 posts and 120 likes there, and the wapp took them apart and handed
them back one by one, each written in a commit of its own.

Reading was the small part (9 ms on average, 36 at most). Writing 120 likes
that are held already took 52 to 72 ms on n5 as single commits and about 2 ms
as one, and grew the file by nearly a megabyte, each time.

| what | was | now |
|---|---|---|
| a post while the page is closed | in the packet archive only | in the feed too, handed on by the background engine as it comes |
| opening | the newest 240 rows, read, sent and written | what was filed since the wapp last read (`hal_xprs_history` `after`, `XprsArchive.filedSince`, by rowid): nothing, most times |
| writing | on the isolate that draws, a commit each | a `StoreWorker` ("feed-store"), one commit for all that came in one turn, nothing for what is held |
| the page reads again | after each row handed to it | when the store says a read answers differently (`ActivityArchive.written`) |
| the store opened and read | inside the first frame | before it, each in a turn of its own |
| news from the archives | at the next turn of the catch-up | asked when the page opens (`XprsCatchup.askTalk`), within the floor of each archive |

On TANK2, seven openings, the first right after a start: 328 ms and then 185 to
227 ms each before; no hold of 100 ms at any of them now (113 ms at the first
one until the store was opened before the frame). In two runs of the stall gate
Status holds nothing. What the gate still names there: the clock of Mesh (120
to 203 ms), the directory of a station with 3,000 callsigns (232 ms), and one
long `t:result` on the way in (187 ms).

The cards themselves were next (2026-12-29): a screenful built and laid out in
one frame held 101 ms, 109 with the command that tells the wapp the filter.
`ActivityFeed` now shows 4 cards in the first frame, 8 in the second and the
rest in the third, also after a change of tab, and tells the wapp after the
last. `test/activity_feed_grows_test.dart` holds that.

`core/test/feed_store_thread_test.dart` fails when something held is written
again, `apps/social/tests/native` when six openings with nothing new hand the
host anything.

> **A page that fills itself from another store at every opening is a copy
> waiting to be made at the wrong moment.** Whoever learns of the thing keeps
> the page's store current as it happens; opening reads.
>
> **A reader keeps its place.** "The newest hundred again" is the same work
> each time and still misses what lies under them; "what was filed after N" is
> nothing when nothing came.

### 8.61 Three archives that compare, and what the stall gate named (2026-12-29)

Two archives that keep the same person compare what they hold (XPRS.md 12.9.9).
Measured on 320,000 records before anything was installed
(`core/tool/scratch`, compiled as the server is):

| | first version | now |
|---|---|---|
| 400 people, eight weeks | 2.6 s, nobody else served meanwhile | 2.8 s, nobody waits longer than 31 ms |
| 400 people, sixty weeks | not measured | 3.5 s, longest 28 ms |

Cutting the work into weeks did not help: one week of a person who says a lot
was still 3 s. Three things did: the order of the index (oldest first; newest
first took 256 ms where 15 were enough), two hundred records a page with a turn
of the event loop after each, and reading each record once, not at every
comparison.

The stall gate on TANK2 found ten holds of 100 ms and more in the first build.
Each had the same shape: several pieces of work that are cheap alone, done in
one turn.

| hold | what | now |
|---|---|---|
| 374 ms, 206 ms | the directory of a station with 3,002 callsigns, written in one transaction | 50 lines a transaction, a turn after each (`XprsDirectoryConsumer._keepPointers`) |
| 123 ms | what was learned about people, 200 rows at once | 40 rows (`XprsPeople._flushSliced`); `flush()` still takes everything, for closing |
| 130 to 203 ms | the clock of Mesh: archive, list, map, graph and connections | one of them a tick, a tick every two seconds; the graph is not built before it is shown, and who is present is worked out once for it, not three times |
| 182 ms | the XPRS page at start: stations, packets, what is carried | one of them a tick |
| 1,427 ms | the look for updates: forty signatures checked one after another | on the crypto worker first (`XprsFileCatalog.warm`), a lookup after |
| 100 to 256 ms | opening any wapp: each of the 270 functions of the host offered to the runtime one by one, most of them only to be refused | only what the module declares (`WappEngine._declaredImports`) |
| 108 ms | a line to an archive comes up: three signatures, the catch-up, everything that waited | step by step, signed on the crypto thread (`MeshService._onLineUp`) |
| 187 ms | an ask of the device, signed on the thread that draws | `XprsPublisher.publishAsk` |
| 167 and 132 ms | up to 300 cards of other archives, given by one archive: read, looked up and received in one go (found the next day, a phone that was offline for hours) | in slices of 8 ms (`MeshService.takeCards`) |
| 3 s at every start, 28 groups | the founding of each closed group, its signature checked where it is offered: 100 to 180 ms each, one after another, a frame waited 2.9 s | the crypto worker first, as the acts already did (`XprsGroups.hydrateSliced`) |
| 407 ms at every start | the signatures of the firmware list | the same (`FirmwareMirrorService.tick`) |

The gate had not seen the start: it read the log once, at its end, and the ring
of 2,000 lines held two minutes on a phone catching up; and the watch writes 20
lines a minute, which the first small holds used up. Since 2027-01-01 it reads the
log every 5 s and counts the start as well, and the watch says when it left some
out. What that named at the start is in 8.69.

An anonymous closure has no name in a release. A build from a branch of its own
with `recordEvery: 2, recordAtStart: 25 minutes` in `lib/main.dart` named the
places in one run of the gate.

> **One piece of work a turn.** When a clock, a connection or an answer sets off
> several things, each gets a turn of its own. Order is kept, and nobody waits
> for the sum.
>
> **What failed to open is not remembered.** A list looked at a moment before it
> arrived stayed "not there" until the app was started again, because the pool
> kept the failed opening (`CollectionBookPool`).

### 8.62 A quarter of the CPU was encryption nobody needed (2026-12-27)

TANK2, told it is on battery, hub closed, screen off: a third of a core, and a
quarter of that was curve arithmetic. A counter in `RnsCrypto` that keeps the
caller of each key operation said where from, over ten minutes: 1,584 key
pairs, 1,170 key exchanges, 832 signatures.

| Who asked for it | What it was | Now |
|---|---|---|
| the shared file directory (DHT), a third | 253 links from other nodes, each a full handshake before the first byte is read; 473 links of our own to publish and look up | on battery this node takes no part (`DhtNode.takesPart`): a caller is refused before the handshake, a record of ours stays here and goes out when the charger is in, a lookup with nobody looking asks only the holders the archives named (`asksAround`) |
| the LXMF retry ladder, a fifth | a small message to somebody on the LAN goes as one packet; the recipient proves it with a signature, as Reticulum does, and we did not listen, so it went seven times | `LxmfRouter.onProved` ends the ladder; a caller with another lane to try waits for the proof (`proofWithin`) |
| the first sends | each packet for one station left twice, as LXMF and as a wapp datagram, because over a hub one of them often fails | with no hub in the path one copy, sent again until it is proved |
| mail held for others | letters of two weeks ago, again every ten minutes | five tries, then every two hours; at once when the reader was away and is back (`XprsMonitor.onBack`) |

Two callers must still get in while the directory rests, on the same address as
its links: who was told by a probe that we have their answer, and who was told
`202` for a file and comes for its piece list. A link request does not say who
it is from, so `FileTransferNode.expectCallers` opens the door for a while.
`/api/rns/status`: `dhtResting`, `datagrams.proved`, `datagrams.retriesProved`.

> **"Nothing acknowledges this" is worth checking against the receiver.** Our
> own receiver had sent the proof since it learned to talk to other LXMF
> programs; the sender still said there was none, and paid seven times.

> **Refuse before the handshake, not after.** `keepsForOthers` refused to store
> a record, on a link that had already cost its keys.

### 8.63 A hub that stopped reading filled the memory of the server (2026-12-30)

n5 was killed three times in a day at its limit of 1 GB, with xprs.chat gone
each time. The memory watcher counted one kind of object that grew by 1,300 a
minute; its class number, looked up in the symbols of the program, was
`_DelayedData`: bytes given to a `Socket` and not taken yet. `ss -tnoi` named
the peer: a public hub that had taken nothing for 200 minutes and went on
sending to us. `Socket.add` never refuses and never says how much waits. TCP
keepalive does not see it, because the other end answers every probe.

`RnsSocketWriter` (reticulum-dart, `rns_socket_writer_io.dart`) now stands
between the TCP interfaces and their sockets, for the hubs we dial and for the
clients of our own hub: it counts what waits, and a peer that takes nothing for
90 s while bytes wait is dropped, as if its connection had closed. No timer: it
looks when something is written. On n5 the same hub stopped again six minutes
after the start and was dropped with 250 KB waiting.

> **A write that cannot fail is a queue without a limit.** Whatever is written
> to a peer goes through something that knows how much is waiting.

> **Name the object before the theory.** Class number, symbol, socket: three
> look-ups. Three guesses from the log (replicas, held mail, the archive) were
> all wrong.

### 8.64 A request wakes a phone, and a transfer keeps it awake (2026-12-31)

8.21 and 8.22 gave a phone on battery one idle socket and a hub on request, and a torrent
used neither: its download opened links to a phone that had no hub. The archives had the
socket the whole time. `XprsKnock` sends the ask down it (plan-wake-a-holder.md).

What it costs a phone in a pocket: per request two lines on an open socket, one signature
check and one answer. The hub comes up only after a yes. An archive lets 60 requests an hour
through to one device, whoever sends them.

**While something is given the processor is held** (`PowerState.holdActive('giving')`): one
deadline, two minutes after the last byte, moved along by the bytes and not by a clock. On a
phone on battery the tick lock of 8.11 lasts 1.5 s of 10, and a hub that came up between two
of them was gone after 30 s, with 15 minutes asked for.

> **Asking for a connection is not the same as being awake to use it.** Whoever holds a hub on
> battery for something that is moving also says that something is moving.

A sweep asked for while another ran was dropped (`XprsMailbox.sweepHeld`), so a message for
somebody on the socket waited for the pass of the next minute, 16 to 76 s. It is
remembered and done right after.

### 8.65 A login stood the whole server still (2026-12-31)

Somebody with much mail logged in on xprs.chat three times, and each time the
server answered nobody for 5.0, 2.7 and 2.1 s. The login looks for their mail:
three searches, on the main isolate. Two things were wrong.

- **The wrong index.** `toc = ? AND type IN (message)` went over
  `idx_pk_to(toc, pts)`, which holds every command and answer addressed to them
  too. (toc, type, pts) had been in the file for weeks and was used for one
  station's commands and for what is sent to nobody, not for this. The same
  shape was the dearest search of that day on n5: 32 slow ones, 14.6 s.
- **The wrong isolate.** The archive writes on its own thread (8.28) and read
  everything on the main one. `XprsArchive.queryLater` reads on a thread of its
  own (a `StoreWorker`, started by the first ask) for whoever can wait for the
  answer; the login does.

A copy of the archive of n5 (2 GB), the search for messages to that person:

| | the search | everybody else waited |
|---|---|---|
| before | 2,325 ms | 2,325 ms |
| the right index | 64 ms | 65 ms |
| and on its own thread | 66 ms | 3 ms |

`perf: archive-reader asks= ms= slowest=` once a minute shows its cost. History
answers for other stations still read on the main isolate; the list of known
archives no longer does (8.66).

> **New code that reads the archive and can await uses `queryLater`.** `query`
> is for a caller that must have the rows before it returns.

> **An index that exists is not an index that is used.** After adding one, look
> for every other question of the same shape.

### 8.66 One question answered twice, and signed on the main isolate (2026-12-31)

n5 still paused for up to a second, 44 times in half an hour. The guess was the
search behind the history answers. `perf record` on the running server (the
function names taken from the snapshot at the end of the program) said something
else. Of the time the history server took on the main isolate:

| share | what | now |
|---|---|---|
| 47% | signing the result codes, pure Dart curve arithmetic | `xprsSignAway`, on the crypto worker, where the host runs threads |
| 20% | `lxmfDestForCallsign`, for the second answer | not asked for by an answer that is not made |
| 18% | the searches | as before |

- **Every ask on a socket was answered twice.** `XprsTcp` marked it as answered
  after it had handed it to the funnel, so the paced replay worked out, signed
  and sent the same page as well. It is marked first now (`answersInline`), as
  `q:mail` already was. The socket's answer took over what only the other one
  carried: the keys of the page (`_keysFirst`) and who else to ask (`_triesFor`).
- **One pause of a second fell in the list of known archives**, 500 announcements and
  two reads for each archive, on the main isolate beside a busy disk.
  `MeshService` goes on with the list it has while `xprsKnownArchiversLater`
  reads the new one on the archive's reading thread. Only the first list after a
  start is read where it is needed.

Checked with 104 asks on a copy of the archive of n5, the code before beside the
code after: the same records in the same order.

The main isolate of n5 over a minute, two recordings before and two after
(samples at 199 a second):

| | before | after |
|---|---|---|
| all its work | 2,181 and 2,214 | 1,538 and 1,689 |
| the history server | 482 and 518 | 235 and 316 |
| signing | 169 and 156 | 16 and 0 |
| `lxmfDestForCallsign` | 332 and 289 | 99 and 125 |

**The number of pauses did not clearly fall**: 2, 13 and 18 in three stretches of
12 minutes before, 17 after. In a pause of 1,045 ms the main isolate was on the
processor for 47 samples of 207, in one of 637 ms for 21 of 126. The rest it
waited, reading the archive; for what (the disk, a lock) is not measured yet.

> **A pause is named by a profile taken while it happens**, not by the last line
> in the log before it.

### 8.67 "Almost unusable" on a slow phone: what a week of betas cost (2026-12-31)

Reported for 1.17.35 on a Snapdragon 430. Measured on TANK2 (faster), charging,
on Wi-Fi, by thread from `/proc/<pid>/task/*/stat`, which counts what no log line
names. Mesh page open 166% of a core, start page 64%, screen off 53%.

| What | Found by | Now |
|---|---|---|
| **Route questions of others.** A transport node asked on for each unknown destination on every interface, under a new mark, and remembered 512 for the pause. Three nodes of one home on the same hubs asked each other in circles: the Pi sent about 9,000 packets in 20 s, TANK2 took in 13,600 Wi-Fi packets a minute with its screen off and sent 15,000 | a profile: 35% of the main isolate in `_NativeSocket.multiplex`; then a listener on UDP 42671 | reticulum-dart `_discoverFor`: the mark stays the asker's, a hub's question goes to no other hub and not onto the LAN, a client is asked only when it passes on for others, 4,096 remembered. TANK2 sends 8,900; what comes in falls when the hubs run it |
| **Copies for an archive that is off**, a link attempt about once a second, each send for itself | 447 of 650 `no direct link` lines for one address | `LxmfAway`: failures belong to the address, one attempt at a time, pauses to 15 min; copies wait for `lxmfBack` |
| **An animation that shows nothing.** Every map kept `AnimationController.repeat()` running: 60 pictures a second, 43% of a core on the raster thread | raster thread busy with a still page | it repeats while there is something to pulse; a new live station breathes three times |
| **A page nobody sees.** An open wapp page ticked with the screen off, Mesh with a median of 197 ms each second | `tick took` lines after the screen went off | no tick while Android has the app in the background; Mesh draws what the network moves every 5 s |
| **The heartbeat ticked everybody** each 2 s: Check-in, which asks for 3 min, 30 times a minute | `checkin.tickN=30` | `BackgroundService` keeps to the declared interval |
| **Work for others on battery**: files of followed torrents, comparing and finding archives | read in the code, not measured | waits for the charger |

The battery repairs of 8.56 and 8.62 were in none of these betas: they reached
main after 1.17.35 was cut.

> **Count packets, not only CPU.** `/proc/net/dev` and `/proc/net/snmp` twice, a
> minute apart, show in one look what no `perf:` line said for a week. An idle
> phone that takes in 200 packets a second is a fault, whoever sends them.

> **A cap on what is remembered is a limit on the protection it gives.** When more
> comes than fits, the pause it stands for is gone, just when it is needed.

> **`repeat()` is a clock at 60 Hz.** It runs whether anything listens or not.

### 8.68 Every message six times, and a client nobody could find (2027-01-01)

Found with four programs at one station, while testing something else. Both were in the
hub part of `rns_transport.dart`, so every phone behind a station paid for them.

- **A confirmation had no way back through a station.** A single packet is confirmed by a
  proof that names only the hash of the packet. A station that passed the packet on did not
  remember where it came from, so the proof ended there and the sender repeated the message
  after 2, 8, 18, 38 and 98 s. hub1 received 2,332 repeats in
  half an hour, 382 messages five times each; that they have this cause is to be
  confirmed once the stations between run the repair. Now the station keeps the way back (`_proofBack`, as the reverse table of
  Reticulum), and a node sends its proof where the packet came from, not to all its
  clients. Bench: 33 to 57 repeats for each program before, none after.
- **A client that came back lost most of its announces.** It says all it has at once, and
  the flood limit takes one unknown announce in three seconds. Since 2026-12-31 a station
  does not ask its clients for what it does not know, so such an address could not be found
  until the next announce. Announces of a client at the other end of a connection have a
  limit of their own now, and a station asks the one client whose identity gives the
  address (`_clientMay`), nobody else.

> **Count repeats as well as packets.** `duplicate envelope` in the log of the receiver is
> the number; a healthy lane has none.

### 8.69 Questions nobody answered, asked by every wapp (2027-01-01)

The stall gate refused 1.17.37 with holds of 108 to 436 ms on TANK2. A build with
timers inside the named callbacks ran the gate once. The thread was computing, not
waiting for a processor (0 to 3 ms of waiting in every hold).

| What held the thread | Measured | Now |
|---|---|---|
| **The recovery of old posts.** Every wapp page started it, also the Player. Each relay peer heard started another round to twelve archives, one each five seconds, and no round brought a post. The key for each new archive was computed on the thread that draws | 15 to 85 ms an archive, several in one turn | only a page that shows the feed, or a group that is opened, starts it; `BackfillPace` is shared by the app and waits longer after each empty round; the key is computed once on the crypto worker (`RnsCrypto.xprsPrime`) |
| **The paced answer to `cmd:history`** read the archive where it was asked. Only the answers on a socket had been looked at before | 436 ms, 290 of them reading | `XprsArchive.askLater`, the same steps for both doors (`XprsHistoryServer._pageSteps`) |
| **Who shares an archive with us**, a statement per person, read again every five minutes by whichever packet came next | 472 ms in the middle of receiving a message | `XprsArchive.warmCoHeld`, in slices of 8 ms; packets use the list as it was |
| **Asks signed here**: the mirror of groups, and a key asked for from each author of a group at once | 1,679 ms in 49 signatures, 422 ms in 17, over four minutes | `XprsPublisher.publishAsk` |
| **Opening a visit to an archive**, signed here | 139 ms for two | `StationVisitor.signAway` |
| **Check-in, opened**: the newest 200 events read again at each opening and for each list, and its housekeeping before the first picture | 458 ms, 229 of them reading | the archive keeps the answer to "the newest of some types, to anybody" as it does for a room (`XprsArchive._rooms`); the housekeeping waits for the event after the first picture |
| **The minute of the mesh**, fifteen steps in one turn; the heartbeat, every wapp in one turn | 134 ms, 114 ms | a turn for each |

With the start counted, the same phone named these in one run (times of a build that
records every callback, so somewhat high):

| At the start | Measured | Now |
|---|---|---|
| **The start of the mesh**, all stores and everything wired in one turn | 927 ms | a store a turn. A packet that arrives meanwhile waits at the door and is handed on in its order once everybody who receives is there (`PacketGateway.hold`, `release`; at most 30 s) |
| **What the device says by itself**, signed here: identity, archives, decoration, beacons | 20 to 90 ms each, up to five in a turn | `xprsComposeAway`: the composers run as they are with the room of a signature held free, and the signatures are made on the crypto thread |
| **Who named this archive**: in slices, but the list they come from was one statement | 150 to 359 ms | read by the archive's reading thread |
| **The list of known archives**, the first one and each after an announcement | 94 to 219 ms | read there too; an older answer goes on meanwhile |
| **Identities and acts of moderators** read back at each start | 158 ms, 203 ms | `queryLater` |
| **Their signatures**: 64 handed to the crypto worker at once, which refuses when 64 wait, and the refused were checked here | 16 to 65 ms each | sixteen at a time |
| **The newest 200 of a followed type**, read when its wapp was first opened | 274 ms | read ahead on the reading thread (`XprsArchive.warmNewest`) |
| **The launcher's first picture** built two rows of icons below its edge | part of 478 ms | built once the sheet is lifted |
| **Opening a wapp**: load and start in one turn, its first event inside the frame | 403 ms frame | a turn each |

A second list, from a profile build of which every sample was kept with its time, so
that each stop in the log could be laid over what ran inside it:

| What held the thread | Measured | Now |
|---|---|---|
| **The status answer** of the remote API, which the gate itself asks for: who shares this archive, read for the first time, and two whole tables of the custody store counted | 558 to 640 ms | `partners()` answers nobody until `coHeldReady`, which the start does on the reading thread; `MeshStore.countsLater` counts on the thread of the store |
| **Chat, the first message after a start**: the history of Local, Regional and Global, one after another | 177 to 337 ms | read ahead while the stores open (`warmNewest(room:)`); "since a date" is answered from the kept rows when they reach back to it (`_reachingTo`). Packets wait for it at the door |
| **Check-in, the sample of visits**: a commit for each statement, and after each commit the next read began with nothing in memory | 421 to 473 ms | one transaction |
| **Chat, opened**: thirty statements that prepare its index, at each opening, with nothing to prepare | 80 of 130 ms | a mark in the index, one keyed read (`INDEX_SCHEMA`) |
| **The names of groups**, a search for each, every time the list is drawn | 118 ms | read on the reading thread; `core.groups` says when a name is there |
| **A file asked for by another device** opened the archive of Telegram to say no | 114 ms | the sizes are read once on its worker (`TelegramArchive.sizeOf`) |
| **The files of a publisher**: the newest one held, before asking | 137 ms | `XprsArchive.newestPtsLater` |
| **A fetched file**, hashed and stored here | 116 ms | `putBytesAsync` |
| **Keys worked out again at each start**: the device, a radio, the profile | 20 to 40 ms each | `offThread`, `xprsPrimeProfilePub` |
| **The first picture of the launcher**: where somebody is was asked with their whole profile, and the profile asked whether we ever wrote to each other, a walk over all our own messages, for each card | 384 of 495 ms | looked up by the other person (`idx_pk_tt`), and for a picture fetched ahead read on the reading thread (`XprsArchive.hasExchangedLater`) |
| **The first packets off the internet**: may this person leave mail here, answered from every declaration they ever made | 250 of 337 ms | who stands is kept as the reading thread found it (`XprsArchive.hasActiveDecl`); whoever declared something since is looked up |
| **A visit to an archive**: two signatures of its proof | 80 ms | `stationProofWarm` |
| **A page opens while the one before goes back to the background**: two starts in one turn | 103 ms | a turn each |
| **A state change reached Chat with all others of that moment**, and looking after the groups wrote every row again, changed or not, a commit each | 250 and 279 ms | one topic a turn (`CoreState._nextDue`); Chat looks first and writes what differs, with one read for 32 groups (`room_rows`); a name that has not arrived yet does not replace the one a room has |
| **The decoration handed to the archives**: for each, when hub1 was last heard and whether that archive is on mobile data, read anew | 76 of 116 ms | read before the first packet is let in and renewed on the reading thread (`MeshService._warmAnnounced`); `xprsWarmMetered` on the reading thread |
| **A receipt, and a station saying it keeps a message**: the signature checked where the packet is taken in | 110 ms for one | waits at the door for the crypto thread, as an identity does, in the order of its author (`PacketGateway._afterKey`) |
| **The list of packets** (XPRS page), redrawn while it is open: the end of the message was looked for from its front at each of some thousand pieces | 142 ms | the end is known (`end_of` in `apps/xprs/main.c`); each row is sorted into its sections once |
| **One packet taken in**: no single fault, eight small jobs in one turn, each with its own read or write | 103 to 208 ms | the next five rows |
| what it says of a file: a commit each, most of them saying again what stood there | the largest share | written together half a second later, a repeat not at all (`MediaRefIndex.flush`) |
| who else has that file, read twice for each record | second | once, and not again for ten minutes (`XprsFileIndex`) |
| whether a packet of our own is held already | third | `XprsArchive.holdsLater`, on the reading thread |
| a message for several wapps: all of them in the turn of the packet | 102 ms | a turn for each, one timer after the other (`WappEventBroker.ownTurns`) |
| how much mail of others is held, counted for each overheard frame | 4 percent | counted again only near the limit (`MeshStore._full`); decorations, `hears:` and asks wait for their signature check at the door |
| **A wapp took all that waited for it in one call**: several messages of one moment in Chat | 150 and 164 ms | after 8 ms its queue says empty, the rest comes in the next turn (`WappEngine._sliceOver`) |
| **A picture looked at** wrote down when, a commit each, and the next read began with nothing in memory | 70 of 250 ms | written together two seconds later (`MediaArchive.touch`) |
| **Each letter typed** in a field saved all settings of the wapp | 117 ms | half a second after the last letter (`WappEngine.kvSetSoon`); several keys set in one call are saved once |
| **The names in Chat**, read while its first picture is drawn | a third of that picture | `XprsProfiles.nickSeen`, as the pictures of a list |
| **The counters of the archive**, read again after each batch of the writing thread | 60 ms | they come with its answer (`XprsArchive._apply`) |
| **An act of a group sent on**: the identity and the acts of the group read here | part of 186 ms | `askLater` |
| **The list of Mesh**: who can be browsed, asked at every comparison of the sort | 41 of 116 ms | once for each |
| **Opening a wapp said again that its folder exists**: a commit of the profile each time | 103 ms | only when it is new (`EncryptedProfileStorage.createDirectory`) |
| **The callsigns of another archive**, fifty statements a turn | 114 ms | one statement for fifty (`XprsGossip.notePointers`) |
| **The lists of groups known already** written again at each start | part of the start | only what differs (`XprsGroupIndex.noteSource`) |
| **The status answer again**: everything else it says, in the turn in which the counts arrived | 137 ms | a turn for each part, and a slow one names itself (`_part`) |
| **Chat, the first event**: the three public rooms read back in one call | 188 and 218 ms | a room a turn: Chat publishes an event to itself for the next (`CHAT_MORE`) |
| **For whom mail is held**: every held message read whole, at each status and each look of Mesh | 77 and 99 ms | read with the counts on the thread of the store (`MeshStore.heldSeen`) |
| **Loading a wapp**: a hundred functions of the host linked in one turn | 107 ms | slices of 8 ms (`WappEngine.load`) |
| **Chat read a room again that had been read ahead**: the clean-up of the start deleted something in it, and the whole answer was thrown away | 148 ms | a kept answer loses the rows that went, nothing else (`XprsArchive._dropRooms`) |
| **Every declaration somebody ever made** was read to say who keeps their mail | 117 ms for one packet | the newest 32 without an end are kept (`XprsArchive._trimDecls`) |
| **The people of a list**: name and picture of each read while it was drawn | 24 of 104 ms | `XprsProfiles.pictureSeen`: read on the reading thread, the list is told once |
| **A beacon**: how much mail waits, counted over the whole custody store | 122 ms | the number the thread of the store counted last, and what came since (`MeshStore.pendingCount`); what is decided by it asks `owesMail` |
| **Somebody proves whom they visit** (`/xprs/prove`): a signature and our own identity looked up, in one turn | 105 ms | signed on the crypto thread (`signAsStationAway`), the identity looked up every ten minutes |
| **The wapps of the background, compiled at once on all cores** while Chat read its rooms | 141 ms, 85 of them running: the rest waited for a processor | one core, one module after the other (`WappEngine.load(background: true)`); a page that is opened still gets them all |
| **The video decoder, compiled at every start** on all eight cores for two seconds, in case somebody plays a video | 16 s of processor time; 845 of 1,691 samples of a stop of 224 ms | by the first video that is shown (`WappModuleCache`) |
| **Social, as it starts in the background**: the newest forty statuses, read there | 108 to 228 ms at each of four starts | read ahead on the reading thread; a wapp of the background starts when that is done (`MeshService.readAhead`, at most 5 s); a question for forty is answered from two hundred kept |
| **The conversations of a wapp, opened**: eight statements that prepare what is prepared | 10 to 20 ms a wapp | the store says so (`user_version`) |
| **What came late**, in an answer to another archive: walked and parsed here | 120 ms | `XprsArchive.cameLateLater`, on the reading thread |
| **Social, the first event after a start**: three pieces of the archive in one call, two thousand rows each | 202 ms | a piece a turn (`SOCIAL_MORE`), five hundred rows each |
| **Check-in, as it starts in the background**: twenty statements that prepare its database, a round of visits, three hundred events read for the kinds of place | 109 to 146 ms at each of four starts | a mark in the database; the rest a step a turn (`CI_MORE`) |
| **The custody store aged out** what is old, here, a step a turn | 100 ms for one step | found and deleted on the thread of the store (`MeshStore._sweepAway`) |
| **A page of history**: the corrections of a group and the key of each signer, read here | 120 ms | read like the page, on the reading thread (`_ReadFixes`, `_Page.keys`) |
| **The settings of a wapp**, saved in the turn of the event that changed them | 65 of 127 ms | a turn of their own (`WappEventBroker.later`) |
| **The first copies for the archives**, before it was known whether hub1 is there: read and its signature checked here | 115 and 120 ms | they wait for the answer of the other threads (`XprsCanonical.knowing`) |
| **The look for a world map**, at the first start after an update: the list of known archives read here, while the other thread had it nearly done | 426 ms | who can wait for the list does, and all wait for one reading (`xprsKnownArchiversLater`) |

Three other explanations for these stops were measured and were wrong: cleaning up memory
(10 to 20 ms each), waiting for the lock of a file (37 ms, once in a run), reading the
flash (0). The recorder of Dart did not name these three; `simpleperf` did, in a build that says
`<profileable android:shell="true"/>`, with the names from `--split-debug-info`.

> **Many statements, one transaction.** The work of each was small. The commit of each,
> and the empty memory after it, was the cost.

> **Preparing what is prepared already is work.** `IF NOT EXISTS` and a refused `ALTER`
> take the lock of the file all the same. A store says which version it has.

> **Two timers due together are one turn.** Dart runs all that are due one after the
> other and lets nothing in between. What should give way starts the next timer when it
> is done.

> **A slice is as long as its longest statement.** `warmCoHeld` gave way every 8 ms,
> after a statement of 350.

> **Who starts it is a question of its own.** Each round was cheap to read in review
> and correct. That a music player asked twelve archives for old posts was not in
> the code of the round, but in the page that started it.

> **A run with the screen off measures nothing.** One run of the gate went through
> with a dark screen: no frame is drawn and no key arrives. The gate wakes the phone
> now and fails when it is asleep at the end.

### 8.70 Looking for stops: what two days of it taught (2027-01-02)

8.69 lists what was found. This is how it was found, and what cost time. The work is not
finished: on the last build measured, one start of five was without a stop.

**Which tool sees what.** Each was right about its part and silent about the rest.

| Tool | Says | Does not say |
|---|---|---|
| the stall watch (`main isolate held`) | that it happened, how long, the root of the turn | what ran inside; `(dynamic) => Null` is any `await` |
| `perf:` lines of a part | which part, when the part was given a name before | anything nobody thought of |
| a profile build, the samples of Dart | our functions, with callers | the system, other threads, and some stops altogether |
| `/proc/<pid>/task/<pid>/schedstat`, read every 10 ms | whether the thread ran or waited for a processor | why |
| `simpleperf` on a release build | everything on every thread, the system included | the names, without the symbols of that build |

**The order that works.**

1. Did the thread run, or wait for a processor? A stop of 141 ms had 85 ms of work in it.
   The rest was other threads, and no repair of the function named in the log would have
   helped.
2. Record the release build with `simpleperf`: `<profileable android:shell="true"/>` in the
   manifest, `--split-debug-info` in the build, `-e task-clock -g --clockid realtime`, so that
   the samples have the time of the log. Names of `libapp.so` come from the symbols file.
3. Cut the samples at the stops (the log says the end and the length) and read whole
   chains of callers. The function with most samples was `aesCbcEncode` each time: it says
   that a store was read, not who read it. One sample in ten carries the whole chain, and
   that one names the caller.
4. Count what the other threads did in the same stretch. That is how the compiler of the
   wapps was seen: 570 of 898 samples.

> **Work moved off the thread that draws still needs a processor.** With eight things moved
> to other threads and all started in the same second, the thread that draws waited for its
> turn. Move it, and also spread it: one after the other, when nobody waits for it.

> **A start is not one measurement.** The same build gave no stop, one, and three in
> consecutive starts. One good run proves nothing and one bad run does not say a repair
> failed. Five starts, each stop counted, before and after.

> **Count a stop once.** The watch writes a line for the turn and one for what ran in it, with
> the same time. Fifteen lines were about eight stops.

> **Number the guesses, and measure each before repairing it.** Cleaning up memory, the lock
> of a file and the flash were all plausible, and all wrong. Each took one run to refute. A
> repair built on any of them would have changed code for nothing.

> **Just under the limit is not repaired.** Three stops of 100 to 103 ms are three pieces of
> work nobody has cut yet. On a slower phone they are twice as long.

> **The number that is shown and the number that decides are two questions.** How much mail
> waits may be a second old in a beacon. "Is anything owed?" may not be answered "no" from an
> old number: a message would stay where it is. `pendingCount` and `owesMail` are two
> functions for that reason.

> **An answer from another thread is older than it looks.** What was written since it was asked
> for is not in it, and a newer count made here must not be replaced by it. Whoever keeps such
> an answer compares what changed meanwhile.

> **The tool has to see the start.** The gate read a ring of 2,000 lines once at the end and never
> saw the first minute, where nearly all of this was. A check that passes is asked first what
> it cannot see.

**What is missing:**

- Two long stops have no cause yet: 474 ms a minute after a start (build 402111) and 785 ms half
  a minute into one (402113). Each came once in five starts and never while it was recorded.
- The gate starts the app once. It should start it five times and fail on any of them.
- All of this is from one phone, TANK2. The slow phone of 8.67 was not measured again.
- Nothing compares the recordings by itself. The scripts that cut the samples at the stops are not in
  `tool/` yet; until they are, the next person writes them again.
- The start has no plan. Each service starts when its turn comes up in the code. What is not needed
  for the first picture has no common place to wait.
- Battery and memory with these changes were not measured: answers that are kept take memory, and more
  threads are not less work.
