# XPRS architecture

This is the governing document. Where another document, a comment or a habit
disagrees with it, this document takes precedence.

It exists because two mistakes recur:

1. **Transport logic placed in a wapp.** Store-and-forward was first built
   inside `apps/chat/main.c` as `bh_arm`, `bh_pump` and `best_hope_wire`. It
   functioned, but every other wapp had no offline delivery, and the wapp
   required HAL endpoints added solely so that it could estimate reachability.
2. **Work placed on the UI isolate.** Reticulum crypto and transport formerly
   ran on the main isolate and the application froze under load. They were moved
   out (see [performance.md](performance.md)); calling a service directly
   remains the shortest available patch, so the pressure to move them back is
   continuous.

Neither is visible in review, because the feature works in both cases. Both are
now checked mechanically: see section 5.

### Before and after writing code

This applies to every change in the app, the core, reticulum-dart and the
wapps, whoever writes it (a person or an AI session).

**Before** writing a plan or a line of code: read this document and
[performance.md](performance.md) §8 (at least §8.5 and §8.31), and say where
each piece goes by §3 (core, wapp or screen). Then answer for each piece:

- Does it wait for something (bytes, a post, a session, a peer, a change)?
  Then it listens to the event that says so, with a one-shot deadline, and
  if no such event exists it is added in the layer that knows (§3,
  "Change arrives as an event"). No `Timer.periodic` under a minute, no
  `Stream.periodic`, no sleep in a loop.
- Does the host need to treat one wapp differently? Then the wapp declares
  it (manifest key, UI declaration) and every wapp gets the capability; the
  host never compares a wapp's name.
- Does it count, scan or read a whole file? COUNT, keyed lookup, LIMIT,
  streaming (performance.md §8.7, §8.9). A statement that reads a whole table
  fails its test (`ScanGuard`, performance.md §8.50); bytes into the media
  store go through its worker (`putBytesAsync`, `beginHostedAsync`).
- Does it run on the UI isolate? Nothing blocking, nothing heavy (§2).
- Does it find, keep or reach something? Then it works with n5 switched off
  and, among the stations of one place, with no internet (§1a). An answer that
  only one machine can give is a client and a server, whatever it is called.

**After** writing it, before committing:

1. `dart tool/arch_guard.dart` must say `clean` with the known count not
   higher than before. A new violation is fixed, never annotated with
   `arch-ignore` and never baselined (§5, "Exceptions").
2. `test/arch_guard_test.dart` must pass (it runs the guard over the tree).
3. Re-read the diff against the list above. The guard matches spellings; a
   shape it does not know yet is still a violation, and the rule is widened
   the same day (§5, "A clean guard is a floor").
4. Shrink the baseline when a baselined line was fixed
   (`dart tool/arch_guard.dart --baseline`, then check the diff only removes
   lines).

---

## 1. Layers

```
  +--------------------------------------------------------------+
  | wapps (.wapp, WASM)        chat, social, files, torrents      |
  |   presentation and domain rules for one application           |
  |   calls hal_* only; owns no radio, no key, no store           |
  +----------------^---------------------------+-----------------+
                   | events in                 | hal_* calls out
  +----------------+---------------------------v-----------------+
  | core (../core, package xprs_core; lib/ until moved)           |
  |   identity and keys   profiles, nsec, signing, encryption     |
  |   transports          Reticulum, BLE5, LAN, WiFi-Direct, I2P  |
  |   delivery            LXMF, MeshCourier, custody, retries     |
  |   storage             zx stores, media archive, folders, spool|
  +--------------------------------------------------------------+
```

A wapp is an event-driven consumer. It hands the core a message and is called
back when one arrives. It is not told which radio carried the message, whether
another station held it, or how many delivery attempts were made.

### Allocation of responsibility

| Question | Owner | Location |
|---|---|---|
| Should this message go over BLE, Reticulum, or both? | core | `lib/services/` |
| Is the recipient reachable? | core; a wapp does not ask | `RnsService`, `MeshService` |
| Who carries a message for an absent peer? | core | `MeshCourier`, `MeshStore` |
| What does a message mean (a like, a room post, a moderation rule)? | wapp | `apps/<name>/` |
| How is a conversation rendered? | wapp | `apps/<name>/` |
| Which key signs or encrypts? | core; a wapp requests, never holds | `hal_identity_sign`, `hal_encrypt` |

### Test for misplacement

> If a wapp requires a new `hal_*` endpoint in order to make a transport
> decision, the logic is on the wrong side of the boundary.

`hal_encrypt` is correct usage: the wapp asks the core to act with a key the
wapp does not hold. `hal_lxmf_pending` and `hal_rns_has_path` were added so that
a wapp could decide whether to transmit a redundant copy, which is the case that
prompted this document. They remain only as read-only diagnostics.

---

## 1a. There is no server (owner, 2026-12-29)

XPRS is off-grid first. Every device is an archive, any of them may disappear,
and the network goes on. The habit of building a client that asks one machine
comes back with every feature about finding something: the torrent search of
2026-12-28 asked n5, passed its tests, and was the wrong system. These rules
stand above every design in this document:

1. **What matters is in three archives besides the device of the person**, for
   an `X1` and for an `X6` alike, and the three check that each has it. The
   device keeps everything too.
2. **Large archives share who is who and who keeps whom**: callsign, key, and
   the archives responsible for it. Not what those archives keep.
3. **n5 (`X3N5K5`) is the canonical index of callsigns, not the place everybody
   asks.** Its signed list is handed on by any archive. It names three archives
   of its own, as everybody does; when it is gone the oldest of them stands in
   until it is back.
4. **A question goes to the archives responsible for its subject**, found in
   the directory, never to a fixed machine and never to whoever happened to be
   heard.
5. **The index of the files of an `X6` is a zx database at its three
   archives.** Its binary data is on devices the person named and whose owners
   agreed, never at archives as such.
6. **Following is hosting.** Whoever follows an `X1`, an `X5`, an `X6` or any
   other callsign keeps what it publishes, gives it to others, and is listed
   for that at its archives. Interest is what keeps something alive here, not a
   machine. Archives say which devices host what.
7. **A feature about finding, keeping or reaching is finished when its test
   passes with n5 switched off.**

Built on 2026-12-29: `XprsCanonical` (who is asked for callsigns when hub1 is
gone), `XprsTriplicate` (the copies of a person, handed on and compared),
`TorrentDirectory` and `TorrentFinder` (whom to ask about files), `XprsHosting` and
`XprsKeepFor` (who has the data). Nobody writes the callsign of n5 into a list of
archives to ask. [plan-three-archives.md](plan-three-archives.md) says how each works,
what was measured and what is open; [archiver.md](archiver.md) is the map of the
role.

---

## 2. Isolates

Measured layout and rationale: [performance.md](performance.md).

| Isolate | Permitted | Not permitted |
|---|---|---|
| main / UI | widgets, `setState`, wapp page engines, MethodChannel calls | crypto over large buffers, store scans, file hashing, blocking I/O, unbounded loops |
| rns-crypto | Reticulum sign, verify, encrypt | UI, platform channels |
| rns-transport | packet routing, links, resources | UI, platform channels |
| rns-files | file links and their encryption, pieces, hashes, serving; starts `rns-direct` for direct lanes | UI, platform channels, deciding what may be served |
| wapp background engines | `module_tick` for background wapps | anything requiring a UI |

Two rules are absolute.

**Platform channels are main-isolate only.** This covers `Ble5Bus`,
`MethodChannel` and plugin calls. A background isolate calling them fails
silently or throws. `MeshCourier` therefore transmits from the main isolate, and
its heavy work is encryption over payloads of about 200 bytes.

**Nothing blocking runs on the UI isolate.** No `*Sync` file I/O, no `sleep`, no
unbounded loop in a widget or in a service the UI awaits. Work that can exceed a
few milliseconds belongs in an isolate or a `compute` call.

---

## 2a. The core is its own repository (2026-11-04)

The core is not "whatever is under `lib/services`". It is the sibling
repository `xprs-dev/core` (Dart package `xprs_core`), plain Dart with no
Flutter, and it is what both editions run: this app (phones and desktops) and
the server edition (Linux, no screen). A rule follows from that, and the guard
enforces it:

> **The core never imports the app.** Not `lib/wapp`, not `lib/launcher`, not
> `lib/ui`, not a Flutter plugin. When it needs something only the host
> program can provide, it asks `CoreHost`.

`CoreHost` (`core/lib/src/platform/core_host.dart`) is the whole list of what
the core needs from its host, each with a default right for a program that has
none of it (a test, the server):

| seam | the app's answer | default |
|---|---|---|
| `keepAlive` | Android foreground service: `hold`/`release`, native tick (`ticks`); desktop and server: `HeartbeatKeepAlive`, a 2 s Dart tick | none, never ticks. Heartbeat-only work (the catch-up poll) arms on `ticks`, never on the OS name |
| `anyoneLooking` | the app is resumed (`appInFront`), whatever page is open | no |
| `hasView` | `PlatformDispatcher.views` | no |
| `notify` | `NotificationService.show` | dropped |
| `openPreferences` | shared_preferences | in memory |
| `secureStore` | flutter_secure_storage | none |
| `assets` | the Flutter asset bundle | none |
| `appSupportDir` | path_provider | home directory |
| `hasAllFilesAccess` | Android all-files permission | yes |
| `mediaArchive` | the shared media store | none |
| `battery`, `pushPowerTier` | battery_plus; the tier to the native service | on mains |
| `radio` | Ble5Bus + BleService (`AdvertRadio`) | no radio |
| `newBle5RnsRadio`, `newGattRnsRadio` | the BLE radios Reticulum runs over | none |
| `openFile`, `openFolder` | the system viewer, the file manager | nothing |
| `locationFix` | the GPS fix for a peer who asks | none |
| `usbSerial` | Android's USB host (`UsbSerialHost`) | none (Linux opens ttys itself) |
| `perfSources` | the host's own `perf:` counters (the flasher) | empty |

The app wires them once at boot (`lib/boot/core_host_app.dart`, with the
adapters beside it in `lib/boot/`), and its tests in
`test/flutter_test_config.dart`. Lifecycle reaches the core the same way: the
app observes Flutter and calls `PowerState.setForeground`, the core does not
observe Flutter.

**Screens forward intent; the core decides.** A like is
`RnsService.react(...)`: the lanes and their order are the core's. The chat's
presence dot is `RnsService.inReach(...)`: the verdict is the core's. A
notification is raised by topic (`core:nostr`) and the host routes it to the
wapp that shows it (`routeCoreNotification`). The guard's
`no-core-calls-from-screen` and `no-app-logic-in-core` refuse the old shapes. Three plain-Dart stand-ins replace what the
core used to borrow from Flutter: `Observable<T>` for `ValueNotifier` (a screen
watches one through `.listenable`, `lib/util/observable_listenable.dart`),
`offThread()` for `compute`, and `util/compat.dart` for `kIsWeb`/`setEquals`.

**Adding a seam is the exception, and it is small.** Name the one thing the
core needs (a function, or an interface of the calls it really makes), give it
a headless default, wire the app's answer in `core_host_app.dart`. Never pass
the core a Flutter type, and never import the app from it to save the trouble:
that is how the media store ended up defined in a widget file and three core
services imported the widget to reach their storage.

**Moving code into the core** keeps the app's directory layout under
`core/lib/src/` so relative imports hold, and leaves a one-line export shim at
the old `lib/` path, so nothing else in the app has to change at once.
`tool/arch_guard.dart` scans `../core/lib/src` with the app's own rules,
globbed as `lib/`, so moved code is held to the same standard it was. The
tests of moved code move with it and run under `dart test`.

What is still in the app's `lib/services` and belongs in the core is listed in
`core/docs/audit-2026-11-04.md` §4, with what holds each file back.

---

## 3. Placing a new feature

Evaluate in order:

1. Does it move bytes between devices? Core, without exception. This covers
   transports, retries, custody, encryption in transit and addressing.
2. Does it require a key, the profile, or the databases? Core, exposed to wapps
   through a single narrow `hal_*` verb.
3. Is it about what a message means to one application? Wapp.
4. Is it a screen? Wapp, or `lib/ui/` for a core surface such as Settings, the
   launcher or the profile.

And for anything that is core by 1 or 2: it goes in `../core`, not in
`lib/services` (§2a). Code that only the app can run (a plugin, a channel) is
the app's answer to a `CoreHost` seam, not part of the core.

A core service does not know that any particular wapp exists. A special case for
chat in `lib/` indicates the wrong shape: the core should provide a generic
capability that the wapp uses. `MeshCourier` therefore carries payloads, not
chat messages.

The same holds in the host: the launcher and the wapp page never compare a
wapp's name. A wapp that needs different treatment declares it, in its
manifest (`"launcher": false`, `"layout": "editor"`, `"kind": "system"`) or in
its UI declarations (a feed's `reactions`, `edit`, `votes`; a screen's
`"tail": false`), and the host reads the declaration. `docs/reusable.md`,
"What a wapp declares instead of the host naming it", lists them.

### Saying anything goes through one door (2026-11-30)

A wapp never composes a packet that says something. Words, replies, likes,
corrections and withdrawals go through `hal_xprs_post` to `XprsSend.post`,
which composes them the same way for every room kind; a room kind supplies
only its address. A reply is `r:` and a like a `t:reaction` (XPRS.md 7.4,
7.5) -- never words in the text. A copy per room kind is how one kind went
without: the open group aired its likes as the words `"+like:<id>"`, and
every other reader drew them as messages. Nothing reads a reply or a like
out of the words either: what arrives says it in its fields, or it is words.
`docs/reusable.md`, "Saying anything".

### Change arrives as an event (2026-11-27)

A screen or a service that needs to know when something happened listens to
whoever knows it; it does not ask again on a clock. The sources that exist:

| What happened | Listen to |
|---|---|
| a file's bytes arrived, or moved on any lane | `MediaFetch.instance.events` (`ready`, `fetching`) |
| an internet uplink came up | `RnsService.instance.uplinkUps` |
| a new relay peer was heard | `RnsService.instance.relayPeerFound` |
| the follow list changed | `RnsService.instance.followChanges` |
| NOSTR state changed (a post, a reaction) | `RnsService.instance.addNostrListener` |
| a profile changed | `RnsService.instance.addProfileListener` |
| a dialled Bluetooth session came up or closed | `MeshSession.settled` |
| the Activity archive changed (in a wapp page) | `_activityRev` (a `ValueNotifier`) |
| the launcher is on screen | `LauncherVisibility.instance.visible` |

When the event a feature needs does not exist, it is added in the layer that
holds the knowledge (a nullable callback or a broadcast stream, wired by the
owner), as `FileTransferNode.onFetchProgress`, `XprsInlineAsm.onBytes` and
`MeshBulkSpool.onInboundBytes` were. A timer remains for two things only: a
one-shot deadline ("give up after a minute") and a minute-or-slower pass over
what changes only by time passing, run while somebody is looking.
performance.md §8.31 has the shapes and what each replaced.

---

## 4. Transports

See [ble5.md](ble5.md) for transmission budgets and
[store-and-forward.md](store-and-forward.md) for delivery to absent stations.

- Reticulum is the primary transport on every platform. LXMF is the message
  layer.
- BLE5 connectionless advertising is the off-grid broadcast plane: small frames,
  one-to-many, no pairing.
- GATT and MSP form the bulk and custody plane: a transient link for payloads
  too large for an advertisement, and for transferring parked mail to its
  recipient.
- Store-and-forward is a core service, `MeshCourier`, armed by the core on every
  direct send. Arrivals are returned through the ordinary LXMF inbox.

### Which lane carries what — get this right first

The lanes are not interchangeable, and confusing them costs days. Established
the hard way (2026-08-26), and the answer is short:

| lane | carries | limit |
|---|---|---|
| **BLE5 extended advertising** | **XPRS packets only**, subtype `0x58` | 250 B, one packet per advert, never fragmented |
| **GATT + MSP** | file bytes and parked mail | ~10 kB/s, offset resume, sha-verified |
| **Reticulum** | the internet path: LXMF, folders, DHT | not a radio lane |
| **Reticulum datagram** | one connectionless packet to one destination, no link — the packet-lane file (XPRS.md §7.7.6) and anything else sent many times and verified whole | 383 B plaintext, 250 B XPRS wire; forwarded by every transport node on the path |
| **Direct lane** (WebRTC, 2026-12-27) | whatever Reticulum carries between two devices that met through a hub, files first; the hub only introduces them | 16 KiB packets; own isolate; the hub again when it closes; off with Settings > Network > Direct connections |
| **Reticulum station lane** | one raw XPRS wire in one packet to an ESP32 station's `xprs/wapp` destination, and its answers to ours: the only addressed form a station speaks (it has no LXMF) | 250 B wire; `RnsService.wireToStation`, counted in `/api/rns/status` `stationLane` |

**BLE5 carries XPRS. Reticulum is the internet path.** Pushing a Reticulum
resource through the advert channel does not work and cannot be made to work: a
resource is sized to a link MTU and the advert channel carries 250-byte packets
on a 5-second-a-minute transmit window. A whole day went into "fixing" MTU
negotiation, advert TTLs and path-request throttles before the premise was
questioned.

**How a file moves between two stations** is specified — XPRS.md §25.2.2 — and
it uses two of the three lanes at once:

```
->  t:command cmd:file file:<ref> [off:]   (advert channel: XPRS)
<-  t:result  code:202
    FILE_OFFER / ACCEPT / CHUNK / WIN_ACK / DONE / OK   (bulk lane: MSP)
<-  t:result  code:200                     (advert channel again)
```

The XPRS packets open and close it; MSP carries the bytes; the `200` is aired
only after the receiver has hashed what it holds. The same two packets bracket
the transfer whatever the bearer — only the middle block changes, which is why
the specification leaves it out.

**Test for a transport question**: name the lane before writing code. If the
answer is "bytes between two stations in radio range", it is MSP with an XPRS
bracket, and both halves already exist — see `docs/mesh.md` §14.

**How a small file crosses a public hub** (2026-09-08) is the second way, and
it uses the packet grammar itself, because the shared hubs pass directed
packets and drop the bulk link. XPRS.md §7.7.6 chunks the raw bytes into
ordinary `t:file ... off: b:` packets, one fixed chunk length per transfer:

```
->  t:file off:0 b:…   t:file off:96 b:…   …      (datagrams, paced 80 ms, unsigned)
    [silence ~10 s at the receiver]
<-  t:command cmd:file file:<ref> have:<bitfield>   (§8.1's map: bit k = chunk k)
->  the chunks the map lacks, again as datagrams; t:result 202 / 200 / 404
```

Three core pieces, none of them a wapp's: `XprsInlineSender` (split, store —
the sender self-hosts what it sent — pace, re-send the gaps),
`XprsInlineAsm` (assemble, learn the grid, report after silence, hand the
verified whole to the media archive), and `XprsBearer.send(datagram: true)`
through `publishWire`, which on Reticulum is `RnsService.sendDatagramTo`: one
LXMF wapp datagram, unsigned, encrypted under one ephemeral key per peer, one
connectionless packet on the path's interface. No link, no retry ladder, no
courier, no chat row, not archived. A chunk costs no curve operation; that
sentence is the whole difference between 38 minutes and 26 seconds for the same
file ([performance.md](performance.md) §8.13).

**The receive door is the same door.** A chunk enters through `PacketGateway`
like every packet, is fed to the assembler in `XprsIngest`, and is filed
nowhere: three hundred of them per meme are not history.

### The station as a Reticulum transport node

Reticulum forwards by announce-taught paths keyed on the destination hash, not
by address: a station that only ever dialled out is a full transport node for
everything attached to it (XPRS.md §12.12.3). The core takes that role on the
same capacity gate that makes a node an archive — mains power plus Wi-Fi or
Ethernet, `CapacityProfile.unlimited` — in `RnsService._applyHubRole`:

| | leaf (default) | promoted |
|---|---|---|
| rebroadcast | `edgeBridge`: BLE-heard announces up to the hubs, nothing back down | `edgeQuiet`: everything onward, never onto an edge bearer |
| path requests | answered for our own destinations only | answered for every destination held, from the stored announce (`RnsTransport._answerPathRequestForOthers`) |
| forwarding | for links we bridge | for anything addressed through us |
| LAN | UDP discovery + unicast data | plus a TCP hub on :4242 for standard Reticulum clients |

Four rules hold in both roles and each one is a measured defect:
`RnsInterface.uplink` — an announce from one shared hub is never re-aired to
another; a relayed announce is unicast to LAN peers and dropped with none
(`RnsLanInterface.planTx`); our own frame coming back is dropped at the
interface and, failing that, at the transport (`selfEchoDropped`) — a path
whose next hop is ourselves once routed a peer on another network into
nothing; and `announce()` collapses requests inside 30 s, because a hub
answers a burst with hours of silence. `/api/rns/status` reports `hubRole`,
`pathAnswers`, `selfEcho`, `lanSelfDropped`, `lanNobodyDropped` and
`datagrams{sent,noPath,tooBig,opened}` so the role can be read off a device
rather than asserted.

### Reaching an ESP32 station over Reticulum (2026-10-15)

A station has no LXMF. On Reticulum it has one destination, `xprs/wapp`, and
reads single packets addressed to it, each a raw wire encrypted to its
identity. Every directed wire the core sent a station went as LXMF to a
delivery destination nothing listens on, and its answers, addressed to our
`xprs/wapp`, were received by nothing. The publisher now sends a wire for a
station on the station lane first, and `_onInbound` opens packets for our own
`xprs/wapp` through the same door as every internet packet.

What made it work across a public hub was not the lane but finding each
other, because a public hub passes almost no announces between its clients:
it rations them per destination, and a destination that announces every
wire is muted within a minute. So nobody is learned from announces there.
Each side says where to write to it in its beacon's `lx:`, and the other side
asks the hub for that path; the answer carries the key. A station's `lx:` is
its `xprs/wapp` destination; a phone's is its LXMF one, and the station
derives the phone's `xprs/wapp` destination from the same key. That pairing
is Reticulum's, so `RnsService` wires the beacon hooks itself: they lived in
the BLE service, and a desktop, which has no Bluetooth, read `lx:` and did
nothing with it.

Two transport rules fell out of the same measurement, both in
`rns_transport.dart`: between two relayed paths fewer hops win before the
first hop's medium (a phone on the LAN answered a path request first with
its own stale four-hop route, and the LAN rank kept it over the hub's two
hops), and only a peer heard directly pins its identity to a medium (a
relayed announce arriving on the LAN pinned a station behind a hub as a LAN
host, and every later path of it became a one-hop LAN path to nowhere).

### Who is on the mesh, decided once (2026-09-09)

"Is this an XPRS device" was answered in three places by three rules: the live
graph asked whether a node announced any service that was not LXMF, the
persisted counter asked the same thing minus one word, and the Mesh header
bucketed whatever was on the canvas by the first two characters of a label.
None required a CALLSIGN, so a Reticulum destination that merely announced on
one of our service hashes was counted as a device and listed as a person with a
Follow button that could never work. The screen said 715 XPRS devices on a
network of six.

`lib/services/xprs/xprs_presence.dart` is the one rule, and it is pure: facts
in, `XprsDevice?` out, `null` for anything that is not one of ours.
**A device is XPRS when we can name it with a callsign we are entitled to
believe** — heard as an XPRS wire (evidence by construction: only a parsed
packet with `f:` reaches `XprsMonitor`), paired in a beacon, verified against
the key that announced it, or derived from that key. Services are a property of
a device already identified; they never identify one. Callsign decides class:
`X1` a person, `X2` a bot, `X3` a station, `X4` equipment, `X5` an address and not a
device at all.

`RnsService.xprsPresence()` applies it to live state, merging announces with
both halves of the monitor — including the stations heard only over Reticulum,
which the graph had never shown because it walked the air-heard table alone.
Every surface reads that: the snapshot's per-node `class`/`mobility`/
`meta.bearers`/`meta.reachable`, its `counts`, the watchdog, and the row written
to `ObservedStore`. The widget renders and derives nothing.

Two lessons worth keeping:

- **One column cannot answer two questions.** `xprs` in the observed store was
  read both by a person ("how many of my devices") and by the DHT warm start
  ("every peer running our software, named or not"). Splitting it into `xprs`
  and `svc_xprs` is what let the person-facing count fall to the truth without
  shrinking the warm start.
- **A verdict that can only go up is not a verdict.** That column was merged
  with `MAX(old, new)`, so no node could ever stop being counted. The count
  could not have fallen even after the rule was fixed.

**Who counts, and on which network (2026-12-31).** The counter every screen
reads (`XprsActivity`, core) said "463 stations in the last 24 h" on a phone
whose archive held 184 authors for that day: the other 280 were addresses a
Reticulum announce still named, silent for one to twenty-eight days, and 17
of the 184 were torrents. Whoever the gateways bring in (Meshtastic, MeshCore,
APRS, Telegram) was left out altogether. The rule now, in one place:

| question | answer | where |
|---|---|---|
| who is active | whoever said something dated in the last 24 h, as the archive holds it, or whose own packet is heard now. An announce alone is nobody, and neither is an identity announcement (`t:identity`): an install sends one every thirty minutes by itself | `XprsActivity.compute`, `XprsArchive.activeSince` (table `said`), `XprsMonitor.saidMs` |
| on which network | the callsign says it (3.2), or the gateway did (`znet:`), kept per author at flush | `XprsActivity.who`, `XprsArchive.activeSince` (table `carried`) |
| what they are | person, station, bot, device. A torrent and a group are addresses | `XprsActivity.who` |
| who is in reach | everybody on XPRS, and on a network that is on the air. One reached through an account, or where every word is a letter, is not counted, has no pill and is not drawn (found by search only) | `XprsNetworkRules.inReach`, a line per network |
| the same person twice | a node whose person is active on XPRS is that person | `XprsActivity.personOf` |

The wapp is handed the network and the kind of every row and the totals
(`hal_station_read {"get":"active"}`: `reach`, `nets`, `kinds`), draws a pill
for each network the core names and compares none by name; a new network is a
line in `xprs_networks.dart` and appears by itself. The launcher card says how
many are in reach and, when there is more than one network, how many on each.
The graph (`RnsService.graphSnapshot`) draws and counts the same people: a
named device only when the census counts it, and whoever is on a radio
network beside the radio lanes.

**The graph draws the way to each node (2027-01-01).** Every node had a line
from the centre, also a Meshtastic node that a LoRa station two hops away
heard, so the picture said nothing about the mesh. By layer:

| piece | layer | how it learns |
|---|---|---|
| who each node hangs from: heard here and on which bearers (`meta.links`), through which station (`relayer`), by which gateways (`meta.relayers`), or unknown (`meta.path`) | core, `RnsService.graphSnapshot` | the monitor (`XprsStation.direct`, `lastVia`) and the archive (`XprsArchive.broughtBy`, table `brought`, written at flush) |
| a line per bearer side by side, a line to each gateway, clusters that fold behind a count, one group for the nodes with no known way | screen, `wapp_graph_scene.dart` (pure, tested) | the snapshot the wapp already hands over; no new timer |

A cluster of up to twelve behind a station is drawn open; a larger one is one
orb with its count until tapped, so two thousand nodes behind a gateway are
two orbs and the lines between them. What two gateways have in common stays
visible between the two, and folds into one orb when it is more than twelve.
The Mesh wapp is not touched, and nothing new is on the wire.

The identity line was added on 2027-01-01. The same phone still said 190 on
XPRS for a day: 146 of them had sent nothing but their identity announcement,
which every running install repeats every thirty minutes (XPRS.md 18.1), 53
of them naming the n5 server as their archive. That packet says a program
runs somewhere. The archive keeps, per author, the time of the newest packet
that is not one (`said`, beside `newest`, which the directory still reads),
and the monitor the same for who is heard now.
Both keep the time the packet was composed, not the time it arrived: after a
start the catch-up replays days of a room at once, and stamped on arrival
every author in it was heard now (67 became 136 for ten minutes, the same
day).

### E-mail is asked for, never sent out (2026-12-23)

**The e-mail server sends nothing to any device.** It keeps the notice of
each mail, the mail and its attachments. A device of the person asks what is
new, and then decides what to download. This is the opposite of a chat
message, on purpose:

- One `X1` is on several devices. The server cannot know on which one the
  person will read, so a push is a copy to each of them, each time: a
  thousand mails would be two or three thousand deliveries nobody asked for.
- Only the device knows whether it wants the mail now, later, or never, and
  what its link costs.

| Step | Who decides | How |
|---|---|---|
| 1. A mail comes in | the server | notice and files kept, nothing aired, nothing handed to another station |
| 2. "Is there anything new?" | the device | `cmd:history only:x1abcd@xprs.chat kind:message since:<newest notice held>` to the gateway (`XprsCatchup`, `mailTarget`) |
| 3. The notices | the server answers that ask, and only that | who wrote, subject, size, attachment names; served only to the signed ask of the person |
| 4. The mail (`.eml`) | the device | `cmd:file`; up to 1 MB by itself, larger on a tap |
| 5. Each attachment | the person | `cmd:file`, when they open it, or never |

The device asks at start, when the internet comes up
(`XprsEmailBridge`), when a mail client is opened (`hal_email` `check`), and
at the followed pace between (2 minutes on screen, 15 with the screen off).

What must not come back, each of these existed once:

- custody, `deliverNow`, a minute sweep, a retry ladder or a forward to
  other archives for an e-mail notice (`xprsIsEmailNotice` is refused by
  `XprsMailbox.worthKeeping`, so no carrier takes one);
- a receipt for a notice: nothing is waiting for it;
- "it arrives late, so push it sooner". A mail that arrives late means the
  device asked late or the ask was lost. Fix the ask.

A notice is dated when the mail came in, not with the `Date:` of the mail:
"since" has to mean "since I last asked", and a mail can spend an hour on its
way to us. Mail going OUT is an ordinary message left with the gateway and
keeps the rules of custody. The gateway keeps its sealed notice and files too, so
a mail sent from one place is found from another (2026-12-26). The ask of step 2
brings both: what came in, and the letters the person wrote elsewhere, which a
device files under Sent without a notification (`XprsOwnDevices.letter`,
`MeshCourier.deliverOwnLetter`). The address at the other end of a letter is as
private as that of a notice: both are served to the signed ask of the person and
to nobody else (`XprsHistoryServer._isEmailRow`, 2026-12-27).

### Whoever is logged in on a station uses their own archives (2026-12-26)

An `X1` is an identity. It signs, and it names in its `t:mailbox hold:` the
archives (`X3`) that keep its words and its mail. It sends nothing and keeps
nothing: a station does. On the person's own device that station is the device.
Somebody who logs in elsewhere, in the terminal of a server or on its page, sits
at a station that may be none of theirs, and two questions decide every feature
there:

| Question | Answer | Where |
|---|---|---|
| Where is what they want to read? | in the archives they declared, and e-mail at the gateway of their address; this station is one more place, never the only one | `XprsPersonArchives` |
| Who keeps what they just did? | every archive they declared; for a private message also one archive the other person declared | `XprsPersonCopies`, at the visitor door (`WebChatApi.onSaid`) |

- **The station visits the archive as the person**: its own link, and the
  person's proof in the session, as a browser gives it. An ask signed as the
  `X1` (`cmd:history f:X1`) is answered to the address of the `X1`, which is
  the phone in their pocket.
- **Every signed packet taken from a visitor is copied**: messages, likes,
  statuses, corrections, group acts, names. Not what its scope keeps off the
  internet (XPRS.md 9.11). A copy whose archive is away waits on disk.
- **What an archive gives them is filed here too**, as it was signed
  (2026-12-27): messages are small and the next login reads the disk. Never
  files, and never the talk of a room its station shows to members only.
- **What this station does not know about a person is asked before it is
  used.** One statement holds name, picture and line: written from what one
  station had heard, a new name would have taken the picture away.
- **An identity made on a station names that station as its archive**, or it
  would have none.

The fault this describes: the terminal read only its own archive and handed
copies to nobody, so a person saw no mail of theirs on a second server, and
what they wrote there was missing on their phone.

### The archive in the middle (2026-09-08)

A message is not delivered by the sender trying harder. Two people who are
never awake at the same moment need a third station that is, and the core owns
every part of that: choosing it, leaving a copy with it, holding other
people's copies, delivering them, and ending the obligation.

**The wapp is not told any of this exists.** Chat sends a message and is called
back when one arrives; the deposit, the hold, the retry and the receipt fan-out
happen underneath it, for `t:message` and for everything else the core carries
on a person's behalf (docs/store-and-forward.md 5.1, XPRS.md 12.8.3). A wapp
that had to know which archive held its mail would be a wapp making a
transport decision, which is the rule this file exists to state.

The logic sits in `XprsMailbox` and `XprsArchiverChoice` with their sends
INJECTED, so the whole loop runs in a simulation against a virtual air
(`test/xprs_mail_relay_sim_test.dart`) — three stations, real funnel, real
store, no radio. That is how the dance was made to work before any of it
reached a device, and it is the pattern for anything whose failure only shows
up between machines.

**A person has several archives, and they keep each other in step
(2026-12-19).** The device X3 plus two picked by reliability first (measured
hours seen in the week, then conditions). A sender leaves ONE copy with the
first of each side that takes it (XPRS.md 12.8.3), as a file goes to one
archive; the archives a person named then ask each other for that person's
mail on their ordinary catch-up (12.9.9: `XprsArchive.coHeld`/`partners`,
served by the history server's `about:` query). The declaration
(`t:mailbox hold:`) is handed to every named archive directly, because it is
both the admission ticket and the list of partners. All of it is core;
nothing above it knows.

**A key nobody has heard is asked of the archives (2026-12-20).** A sealed
message to somebody whose `t:identity` never reached this device waits in
`XprsKeyWait` while `XprsFetch.requestKey` asks `kind:identity` of the
archives that person declared, then ours, then the always-on archives the
names pull asks (`XprsCatchup.namesArchives`, XPRS.md 6.2 and 12.9.6). It
asked only our own two before, and those were other people's phones that
had never heard of the recipient. For X1 to X5 any archive will do: the
callsign derives from the key. The remote API's sealed send goes through
the same door (`XprsSend.message`, `holdForKey`) instead of refusing.

### Archives keep the index of a torrent, devices keep its bytes (2026-12-29)

Three different things were called "holding a torrent", and mixing them up put
work on machines that never agreed to it:

| what | who has it | why |
|---|---|---|
| that `X6ABC` exists, its key and its archives | every large archive | so anybody can find out whom to ask |
| the index of its files: names, sizes, hashes, text, similarity (a zx) | the three archives the `X6` names, and whoever follows it | so a question about its files has an answer while the owner sleeps |
| the files | the device of the person, everybody who follows the torrent up to the limit of their device, whoever downloaded them, and the devices the person named and whose owners allowed that callsign up to a size | a torrent may weigh hundreds of gigabytes; nobody is given that unasked |

The core decides all of it. A wapp says "share this", "keep it on my station at
home", and shows how many whole copies there are.

### A server and a phone are the same archive (2026-11-29)

The Linux server is not a second kind of station: it is the core's archive
with no screen. Everything a station does lives in `../core/lib/src/services/station/`
and every host runs the same pieces:

| piece | what it does |
|---|---|
| `stationWebChatApi` + `StationHost.run` | the visitor API, Administration's mesh settings applied, rooms shared with other stations kept in step |
| `StationHost.serve` | visitors answered over Reticulum links |
| `StationWebServer` | the page, its libraries, the API, files with `Range:`, the `/rns` gateway, HTTPS |
| `StationReach` | the direct way in: the station's name, the router (UPnP), a certificate, `dial:`/`url:` |
| `startFirmwareMirror` | the released board firmware kept, verified against the publisher's key and served by digest (`services/firmware/`), so a board updates from whatever station is near it or on the hubs |

A host passes only what is its own: where settings are kept, its ports and
config (the server), its installers at `/app` and the switches on its screens
(the app). A phone that is a public archive serves its page and runs
`StationReach` as a server does, on ports 8642/8443 the router maps from
80/443; on mobile data no port opens, and it stays reachable through the hubs.
A new station feature goes in `services/station/`, never in one host.

The firmware mirror shows why (2026-12-19). It lived in the app, so only
phones held board images; the servers, always on and on the hubs, kept the
signed descriptions but not the bytes. A C3 heard 0.7.14 from a phone on the
LAN, could not name that phone as a holder (it re-aired the description with
no `via:`), asked the publisher and an archive, and never updated. Moved to
the core and started by every host, the mirror re-airs through
`XprsPublisher.relayedBy` (its name in `via:`), the board asks the `via:`
stations first, and the same C3 took 0.7.15 from the n5 server in three
minutes with nobody touching it. What is still owed: archives that answer
"who holds this digest" for each other, so a board asks any archive and is
told the holder (the `m:try` hook; archivers index files, people hold them).

### Reaching a callsign from anywhere is routing, and routing is the core's (2026-10-25)

XPRS.md 12.12: a message handed to any archive reaches the callsign it names,
wherever that callsign last touched a radio; and 12.6: the words a station said
while you were away are in some archive, and which one is not your business.
Both are routing decisions, and both live under the wapp with nothing to show
for it: Chat sends a message and is called back when one arrives; Chat reads a
station's messages from the store and, if they are not there yet, they appear.

The pieces, each with its sends injected so it runs on the three-station bench
(`test/xprs_reach_anywhere_sim_test.dart`) before any radio:

- **Reporting who you hear** is a core duty of every station with a radio and
  an archive (`XprsHearsReporter`, `MeshService._reportHeard`): the signed
  observation deposited as an addressed copy, on change or on a period.
- **Forwarding held mail** goes to every gateway that reported the recipient
  (`XprsForwarder`), re-runs when gossip learns a new one, and never happens
  for a recipient this station can reach itself.
- **Fetching a station's words** (`XprsFetch`) is triggered by the one HAL the
  wapp already uses, `hal_xprs_history`: a query naming a station out of
  earshot is the cue. The wapp never learns an archive existed. The rows that
  answer are kept because they were asked for (`XprsIngest.askedFor`), the one
  exception to "silence is not consent", and it is the operator's own act that
  grants it.
- **Two askers, one gate.** `XprsCatchup` and `XprsFetch` wait for each other
  (`busyWith`, `externalBusy`): a second ask from the same requester supersedes
  the replay running for the first at the responder, which would cancel a page
  mid-air. Anything else that asks an archive joins the same gate.

The failure this guards against is the tempting one: a wapp that asks
archives itself when a conversation looks empty. It would have to choose
lanes, follow `m:try`, respect `429`, and keep a shelf — store-and-forward in
a wapp again.

### A wapp shows its own action at once (2026-09-10)

Posting a status took up to twenty seconds to appear. Nothing was slow: the
post was published immediately, and the FEED was waiting for the archive's
20-second flush, because the only way the wapp learned of its own post was to
re-read the spool when `core.archive` said the spool had grown. A storage
cadence had ended up in a screen's path.

The shape that fixes it is the one chat already had, and it is now the rule:

1. **The core hands back the §5 identifier synchronously.** Composing is
   synchronous; airing is not. `XprsPublisher.composeStatus` builds, signs and
   names the packet and returns; `airStatus` fans it out afterwards. The HAL
   verb (`hal_xprs_status`, like `hal_xprs_broadcast`) writes the id into the
   wapp's memory before anything is aired.
2. **The wapp draws its own row immediately, keyed on that id.**
3. **The copy that comes back collapses onto it.** Off the air or out of the
   spool, the id is the same, so the seen-ring (and the host's `mid` dedupe)
   make it a no-op. Never dedupe on text or time.

Two more things belong with it:

- **The host does not publish on a named wapp's behalf.** `wapp_page.dart`
  used to carry `if (_wappName == 'social') publishStatus(...)`, added when a
  post from the wapp vanished — a 6 KB buffer truncating the text, fixed in
  that same commit. The workaround outlived the bug and left the host knowing
  what one wapp was for. The wapp asks the core; the core owns the transports.
- **Being told beats asking, and the topics already exist.** `WappDelivery`
  publishes every accepted packet on `xprs.<type>`. A feed subscribes to
  `xprs.status` and appends one row; `core.archive` stays as the backfill for
  restarts and §6.6 parts. Nothing polls.

**And an engine that reacts to events must be drained when it writes.** The
broker calls `handleEvent()` directly, so a wapp woken by a core event
produces its outbox outside any tick — and an event-driven wapp declares no
tick at all. A page had always set `WappEngine.onOutbox`; the headless runner
drained only in `onTick`, so a background wapp's notification was written into
an outbox nobody would ever read. Both set the hook now.

### A command is the core's to deliver (2026-09-11)

The Firmwares wapp set a freshly flashed station up with `t:command`s, and
shipped with its own delivery: it kept each wire, re-sent it on a schedule of
its own, gave up after five minutes, and subscribed to `xprs.observation`, the
busiest topic on the air, to have something to count time by. Every beacon
anyone aired woke a headless engine on every phone. That is store-and-forward
in a wapp again, the first mistake this file names.

`XprsCommandCourier` is the core half. `hal_xprs_send` hands it any
`t:command` addressed to one station; it airs the wire once on the path
section 12.0 chooses, airs the same signed bytes again on every bearer at
30, 60, 100 and 160 s (the identifier is how a station knows a repeat, and
silence is evidence against the path that was chosen), stops at a final code
(a 202 keeps it going, because a repeat is what asks a station where it
stands), takes the answered copy off the advert rotation, and reports
`unanswered` or `unfinished` on `xprs.status.tx` when XPRS.md 11.4's window
closes. It runs on the native heartbeat, and only while a command is out.

The wapp now sends once, listens for `xprs.result` and `xprs.status.tx` only
while it has asked something and for `xprs.identity` only while a station is
changing its key, and an idle phone hands it nothing but the rare ask to be
claimed.

### A wapp reads a station through one verb, and a screen follows the state (2026-09-12)

The Firmwares wapp's Stats screen shows what XPRS.md 15.5 lets a station say
about itself: `uptime`, `lifetime`, `peers`, `mail`, `fw`, `hears`, what it
serves and how many records it holds. Every one of those facts was already
in `XprsMonitor`, learned from beacons and service announcements the core
hears whether or not any wapp is running. The wrong way to give a wapp those
facts is a subscription to `xprs.observation` and `xprs.service`, so that it
re-derives from the air what the core has already derived, on every beacon
from every station, for one screen somebody opens twice a month. The right
way is `hal_xprs_station(call)`: one station, one flat object, read when the
screen is drawn. `hal_xprs_stations` (plural) serves the room; this serves
one row of it without materialising the rest.

The station's policy (`q:policy`, 11.9) and its mail count (`q:mail`) are
asks, and their answers are observations, so the wapp does subscribe to
`xprs.observation`, but only between sending the ask and hearing the answer.
A subscription is a cost the whole phone pays for as long as it is held.

And a screen that offers Claim to a station that is already yours is a
screen lying about the state it shows. `<name>__hidden` is a host flag, set
by the wapp with `ui.field.set` like `__readonly`, and the renderer leaves
the field or button out. The wapp decides what applies; the host decides how
absence looks. Neither knows the other's reasons.

### A device is followed by callsign, and the core fetches it (2026-09-14)

An `X4` device (XPRS.md 11.7.1) has no radio and no person behind its key: a
controller airs its `t:identity` and `t:observation` and deposits copies with
its chosen archives. The Things wapp lists devices and shows their state, and
the tempting shape was a wapp that subscribed to `xprs.observation`, kept its
own copy, and asked archives itself when the device was out of range. That is
store-and-forward in a wapp again, and it would have had to choose lanes: on
the internet there is no broadcast to hear, only an archive that holds what
was deposited (12.12.2).

What ships instead is three core facts and one verb:

- **Following by callsign.** `hal_xprs_follow(call, on)` puts a station on
  `PreferencesService.xprsFollowedStations`; `RnsService.followStation`
  pushes it into `XprsArchive.followed` and `followedStations`. No NOSTR
  mirror, no DHT record: a device is followed for storage and fetch, not
  socially.
- **Its presence is kept.** `xprsAdmitTier(followedStation: true)` admits a
  followed device's observations on every lane, bounded to the newest
  `followedPresenceMax` per station. A person followed by key keeps the old
  rule; their beacons are still chatter.
- **The catch-up fetches it.** While the device is not `heardDirectly`,
  `XprsCatchup` asks the operator's chosen archives `cmd:history
  kind:identity,observation only:<device> since:<newest held>`, sharing the
  per-archive in-flight gate and floor with the conversation's ask. The
  replay enters through `PacketGateway` like any other and lands on the
  followed shelf.

The wapp reads `hal_xprs_station` (the monitor, now keeping `state`, `level`,
`target` and `volt`, newest composed value per key so a replay cannot put an
old reading over a new one) and `hal_xprs_history` with `from` and `kind`
(both on the `(fromc, pts)` index). It never learns which lane or which
archive carried anything. The device kind itself is `xprsKindOf`, the one
callsign rule, and the monitor hands it to the wapp as `kind` rather than
letting it test a prefix.

### A packet type is followed the same way (2026-11-14)

Check-in needs check-in events from stations nobody follows yet: the ones
announced in earshot and the ones announced while the phone was elsewhere.
The tempting shapes were the wapp keeping its own table of what it heard
(store in a wapp) and the wapp asking archives itself (a transport
decision). What ships is the device rule above, for a TYPE:

- **`hal_xprs_follow_kind(kind, on)`**, per wapp, on
  `PreferencesService.xprsFollowedKindsByWapp`; `XprsIngest.followKind` reloads
  the policy, whose `followedKinds` is the union.
- **Kept from anyone, on every lane.** `xprsAdmitTier(followedKind: true)`
  admits an undirected packet of a followed type to the strangers' shelf, under
  its quota; presence never. Heard here and replayed by an archive are the same
  row (the section 5 identifier), so the two sources MERGE: whatever either
  one has, the archive has.
- **The catch-up fetches it.** `XprsCatchup` treats `kind:<type>` as one more
  followed target: `cmd:history kind:<type> since:<newest held of it>` to the
  chosen archives, on the followed-device cadence, gate and paging.

The wapp reads `hal_xprs_history` and subscribes to `xprs.<type>` only to
redraw. Another wapp following polls, offers or warnings uses the same verb.

### Moderating rooms that belong to nobody (2026-11-27)

Regional and Global have no station and no group behind them, so XPRS.md 10
gives nobody authority there. These binaries take it from a published list:
the keys in `https://xprs.dev/moderators.json` may remove a message from
those rooms (XPRS.md 10.10.3). The tempting shapes were a key written into
the program, a wapp fetching the list itself, and the core deciding what a
removed message looks like on a screen. What ships, by §3:

| piece | layer | why |
|---|---|---|
| the list, read from xprs.dev and kept between reads | core (`XprsPublicModerators`, its sync) | the network and the settings store |
| is this act signed by a listed key, at its own date | core | keys and signature checks; bounded per minute (performance.md 8.15) |
| dropping the message from the archive, refusing late copies | core (`XprsArchive.purgePublic`) | storage |
| signing our own removal | core (`XprsPublicModOps`) | a wapp never holds a key |
| what a removal looks like, and when Delete is offered | wapp (Chat's `room_moderation_sync`, its `"mod":"remove"` row) | what a message means to one application (§1) |
| the same for a browser | the portal page's JavaScript, over the station API | one page for every station |

- **No new verb.** The Chat already asked the core three things about a
  closed group: what its moderators did, what a callsign's role is, and to
  sign an act. The host answers the same three for the group `*`.
- **Told, not asked.** `core.moderation` (`CoreState.moderation`) says a
  removal took effect or the list changed; the wapp reads the verdict again.
  The list itself is asked for at start and when an uplink comes up
  (`RnsService.uplinkUps`), never on a clock.
- **One rule, two engines.** The station API has a Dart engine (the core's
  `WebChatApi`) and a C one (the boards' `xwc.c`). The portal's conformance
  suite states the rule once and runs against both; it found, on its first
  run, that a removal naming a call for help hid it from history.
- **The wapp decides nothing about authority.** It shows Delete when the core
  says our key is listed, and the core still refuses an act from a key that
  is not.

### The device and its people (2026-11-14)

Every install holds two kinds of name, as an ESP32 station and its owner do
(XPRS.md 3, 11.9):

- **the device's `X3`**, one per install, made on first start by
  `DeviceIdentity` (core `lib/src/profile/device_identity.dart`) and shared by
  every profile on it. Its owners are those profiles' wire callsigns, active
  first, at most four;
- **the person's `X1`**, the profile, as before.

| signed by the `X3` (facts about the machine) | signed by the `X1` (the person) |
|---|---|
| its observation: `hears:`, `uptime:`, its place `pos:`/`acc:` | the presence beacon with `lx:` and `mail:` |
| its key binding (`t:identity f:X3…`), aired with the person's | identity, decoration, chat, DMs, posts, check-ins, mail |
| the answer to `q:policy` / `q:identity` addressed to it (`s:policy owner:`) | everything else addressed to the profile |

On the LAN both observations go out each interval; on Bluetooth they share
the one advert frame, the device's every fourth airing. Both are deposited
with the archives. A packet addressed to the `X3` is ours (mesh aliases), and
the profile records the device as its own station (`XprsOwnedStations`).

The `X3` is the archive (2026-11-18). A `cmd:history`, `cmd:file`,
`cmd:put` or `q:mail` addressed to it is served by the history server as
the `X3` and signed with the device key; the publisher signs any other wire
`f:<X3>` with that key too. Its observation carries the archive's fields
(`serve:`, `dial:`, `room:`, the `mail:` it holds for others) and the
install's `lx:`, and the person's beacon no longer claims them. The
directory (`t:service`, XDIR1), the `q:policy` answer, the mailbox a web
visitor is offered and the `hold:` an archive admits all use the `X3`
(`XprsArchive.archiverName`). Askers reach it at the install's one LXMF
address: a station name beaconed on an address already paired with a person
is kept as an alias (`RnsService._lxmfAlias`), and a station's own signed
wire arriving over LXMF teaches the same pairing to an internet-only peer.
Asks still naming the person's `X1` are served as before, for the stations
that chose it before the move; the person and the `X3` asking each other are
one station and never metered.

Still under the profile: the Reticulum transport identity itself, the
update mirror, and the archive and custody stores, which are per profile, so
a device with two profiles archives from the active one. A headless server
whose profile is already an `X3` is its own device and airs one observation,
as before.

### Changing profile is a restart (2026-12-23)

Everything a profile has on disk is opened once, when the core comes up: its
archive and custody stores, its media store, its Reticulum identity. A change
of profile used to flip the active id under the running services, and then
only the wapps, the callsign and the signing key followed. A mail with a
picture written after a change stayed in the Outbox (the core looked for the
picture in the old profile's store), and the new callsign was announced from
the old profile's Reticulum identity, so a server looked for that person at
an address that was not theirs (TANK2, 2026-12-22).

Re-opening each store and the node inside a running core was the other way,
and every new store would have had to remember to take part. So:

- **The core writes the choice down** (`ProfileService.nextProfileId`) when
  the host says it can restart (`changeNeedsRestart`: Android, Linux,
  Windows). Nothing changes in the running process: `activeProfile` stays,
  no notifier says otherwise, and a deleted profile answers until the end.
- **The app restarts** at the end of each flow that can change the profile
  (`restartIntoNextProfile`, `lib/profile/profile_restart.dart`): the
  switcher, adding or importing one, deleting the one in use. What stores
  hold in memory is written first. On Android `RestartActivity`, in a process
  of its own, ends the app and opens it again. Our Bluetooth is switched off
  before that (`radio.off`), as for Exit: a process that dies advertising can
  take Android's Bluetooth service down with it.
- **Making the first profile is not a change**, because nothing is open yet:
  no service starts before there is a profile
  (`PermissionGate.startGatedServices`). They used to, and a new person's
  whole first session ran in the `_no_profile` folder.
- The server has one profile, and a browser tab changes in place as before.

**An address is believed by who said it and when.** For a file, the address
in a station's newest signed beacon (`lx:`) comes first, whatever announce
came last, and an archive's replay of an older beacon does not undo it
(`RnsService.noteSignedLx`). A device that announces another person's name
has left the first one's record (`XprsPeople.leftAddress`), except what was
signed. And a file is asked of up to three addresses of its holder
(`identitiesForCallsign`), not of one: a person has several devices.

### One wapp for every machine, and a station its owners run from anywhere (2026-11-28)

Firmwares (boards and stations) and Things (`X4` equipment) were two wapps
listing the same room. They are one wapp now, **Devices**: the boards on a
USB cable, the stations heard or owned, and the equipment a controller
speaks for, in one list, each opening the page that fits it. Both halves
were kept whole (`apps/devices/stations.c`, `things.c`); a shell
(`main.c`) reads the wapp's one inbox and one event queue and hands each
command and event to its half, holds a subscription while either half wants
it, and draws the one list from the sections each half writes. The host
knows nothing of this: `migrateFirmwaresAndThingsToDevices` renames the
Firmwares install, carries what Things kept into the same key-value file
and retires Things, the way every earlier rename did.

**Who may change a station is the station's own list, and it is the same
list everywhere.** XPRS.md 11.9's `owner:` holds up to four callsigns, each
of whom may do everything; there is no second, weaker role. An ESP32 has
obeyed its owners since 11.9 was written. A phone, a desktop and a Linux
server did not: the device's `X3` answered `q:policy` and returned
`code:404` to every command. `XprsDeviceAdmin` (core) is that missing half:

- The profiles on the device own it whatever a command says (whoever holds
  the machine holds it). An owner's `cmd:set owner:` names the others, and
  they fill what is left of the four. That is how a phone left at home as a
  station is given to the account that will run it.
- `serve:` is the archive's switch (`archive` present or not). `use:` and
  `first:` are about bridging packets onto a radio, which this kind of
  station does not do: they change nothing and the result says what is.
- The gate is the firmware's, in the firmware's order: the signature
  verified, an unowned station claimed only on a local bearer and never
  relayed, then the replay rule (`ts:` later than the last accepted). A
  repeat of a command already answered gets the same answer again and is
  acted on once.
- Relaying is not carrying (XPRS.md 11.4, 2026-12-06). A command that came
  through other stations (`via:`) is checked and acted on like a direct one;
  the signature says who sent it and nothing acts on presence. Every answer
  to it names the reverse path as `relay:` (`xprsBackRelay` in the core,
  `xauth_back` in the firmware), so an owner reaches a station out of reach
  by naming the stations between in the command's `relay:` (9.2.2).

**Past the gate the lane does not matter.** An owner's command that arrived
over Reticulum is as good as one from the same room, on the phone as on the
ESP32 (whose firmware keeps one exception: a sealed command, a WiFi
password or a key, is taken on a local bearer only). The wapp does nothing
for this: it sends a command once through `hal_xprs_send`, the courier
delivers it on whatever path the core has ("A command is the core's to
deliver"), and a station that is yours stays in the wapp's list whether or
not it is in earshot. Remote administration is therefore not a feature of
the wapp; it is what owning a station already meant once every station
obeyed its owners.

A device administering itself (the Devices wapp on the phone that is the
station) addresses its own `X3`. There is no air between a phone and
itself, so `XprsCommandCourier.toSelf` hands the command to
`XprsDeviceAdmin` directly and the signed result reaches the wapp through
`WappDelivery` like a heard one. The wapp learns which station is the
device it runs on from `hal_identity_device`, a fact every wapp may read.

**Who may use a station's archive is its owner's list too (2026-12-10).**
`use:` and `first:` meant nothing on a phone, a desktop or a server, which
bridge nobody's packets. They now say who may use the archive: `use:listed`
closes it to the owners and the callsigns in `first:` (a family's or a club's
archive its members name as theirs), `use:all` opens it. The owner also puts
people out, open or closed; that list is never aired. One core rule,
`XprsArchiverAccess.admits`, is asked at every door that keeps or serves for
somebody else (the receive funnel, declarations and the load count, history
answers, `cmd:put`, the page's mailbox offer); the Archive page's People tab
and an owner's `cmd:set` only say who. Custody is not a door: a message left
with the station is carried whoever wrote it (store-and-forward.md 5.5).
A closed archive keeps its members' words on the protected shelf (never
evicted as a stranger's, `XprsArchiverAccess.protects`) and hands nothing
to other archives (XprsArchiverPush is off while closed). The member's own
side is one switch, "Only with the archives I chose"
(`xprsOnlyChosenArchivers`): no spare mail copy with an archive in reach.

**What a station gives, the station gives (2026-11-28).** The Check-in
wapp used to BE the check-in point: its copy on a phone answered
`cmd:checkin` as the person, so a server or a board could never be one and
an owner could not set one up from afar. A check-in point is now a station
setting (XPRS.md 11.9.1), set with the same owner's `cmd:set` and the same
gate as `serve:` and `room:`, and given by the station itself: the core's
`XprsCheckinPoint` on a phone, a desktop or a server, the firmware's
`xprs_checkin` on a board, both with the wapp's own `ci.c` rule and words.
The wapp is the chaser and the settings editor for any station the person
owns (Devices opens it on one with `wapp.open`). The test for the next
feature like it: if a station must keep doing it with no wapp running and
nobody holding it, it is the station's, not a wapp's.

### A person is a key; everything else is an identity under it (2026-11-21)

The one thing that identifies a person is their `npub`. The callsign their
key derives, the callsigns an authority issued them, the Reticulum identity
and LXMF address of each device, the fixed Bluetooth address of a board, a
node on another mesh, an e-mail address: all of these are identities that
accumulate under that key, in one place, `XprsPeople` (core
`lib/src/services/people/xprs_people.dart`, kept in `people.zx`).

- **Any "who is this" or "how do I reach this callsign" question is asked
  there.** A new map keyed by callsign is the thing this replaces: each of
  the old ones learned from one source, so a station that had an archive's
  messages in hand could not open a file link to it until one particular
  announce arrived (35 minutes, measured). `RnsService.identityForCallsign`
  is the first reader; `docs/plan-people.md` lists the tables still to move.
- **Every identity carries how it was learned**, weakest first: relayed,
  observed, noted, signed, derived. Evidence only rises. A reader asks for
  the minimum it needs.
- **Something heard that has no key** (a Meshtastic node a gateway wrote, an
  unsigned issued callsign) is a keyless record named by its own identity,
  taken over when a key claims it. Two keys may be SEEN with one callsign;
  only one HOLDS it (next section).
- **What a person tells others is a statement** (XPRS.md 6.3.3): one signed
  identity packet per kind, `idtype:` and `data:`. A linked account (e-mail,
  Telegram, another network) is public: stated global, deposited with hub1
  and the person's archives, served to anyone who asks any of them; only a board's radio address
  stays local. The kinds are values in a documented list, never keys: a new
  network is a new word, not a protocol change, and an unknown kind is kept
  as written. `XprsPublisher.publishIdentities` says ours;
  `XprsProfiles._apply` hands a verified one to `XprsPeople.stated`.
- **What this station only observed is never told on.**
  `XprsPeople.tellable(holder, reach:)` is the one answer to "may this be
  served to somebody at this reach": a statement by its scope, an
  observation never. A hardware address seen on the air is not in any page,
  directory or API answer.

### One callsign, one key: the directory (2026-12-21)

Every keyed callsign (issued, and `X1` to `X4`, `X6`) is held by one key for
a year after it was last heard; one `X1` per key; hub1 (`X3N5K5`,
`xprs_primary.dart`) is the canonical answer (XPRS.md 6.4.2). All of it is
core, the same on a phone and on the server:

| piece | where | learns of change by |
|---|---|---|
| the lease (claim, refuse, one per kind, a year) | `XprsPeople.claimCallsign`, `leaseHolder` | a verified `t:identity` (ingest, our own publish) |
| verifying under the holder, dropping another key's signed packet, keeping unsigned ones | `RnsService.pubkeyForCallsign` (holder first), the archive flush | each packet |
| last heard | `MeshService._leasesWeekly` → `XprsPeople.heardAt(XprsArchive.lastHeardByCallsign())` | the minute sweep, once a week |
| what this archive heard, for others | `MeshService._keysFileRef`, an `XKEY1 file:` keys file named on the directory | recomposed at most every 30 min when asked by the announcer |
| what hub1 and the chosen archives heard | `XprsDirectoryConsumer` → `witnessPrimary` / `witness` | a directory announcement; the keys file waits for Wi-Fi (`mayFetchKeys`) |
| a key asked for | `XprsFetch.requestKey`, hub1 first | a message waiting for a key |
| not handing on an impostor's binding | `XprsHistoryServer._notTheHolder` | each answer |
| the account record at hub1 | `XprsPublisher.depositArchivers` adds hub1 for our identity and mailbox packets | each publish |
| a random key whose callsign is taken | `XprsCallsignFree.check` (HTTPS history ask), the welcome page draws another | the preview being shown; the answer only adds to it |
| "held by another key" on the Profile screen | `XprsPeople.heldByAnother` | the screen being drawn |
| the way out: a longer label of the same key (`X1QPZR` to `X1QPZR8`) | `XprsPeople.longerLabel`, `XprsSelf.moveToLongerLabel`, `IwiProfile.label` | the screen being drawn; the move re-airs the binding through `ProfileService.wireCallsignNotifier` |
| the same leases on an ESP32 station | firmware `xprs_auth/xlease.c`, a text file under `/idx`, behind the station key table | an identity arriving (`identity_apply`) |

Nothing here runs on a timer of its own, and nothing a screen shows waits
for hub1.
- **A hardware address is taken as a station's own only after it has kept
  answering** for half an hour (`noteAddress`): a phone's Bluetooth address
  rotates and never gets there, so nothing guesses the kind from its bits.

### People I know: the owner's own notes, on this phone (2026-11-28)

A person tapped in a chat reads, to the owner of the phone, as `MT1A2B3C4D`
or `X1NRRD`. They want to write down who that is: a nickname, a note, tags
to filter by later, and where they think that person is (heard on a
repeater in the next village: a circle there, not a GPS fix).

That is the owner's memory, not a fact about the network. The store is the
core's (`services/people/people_book.dart`, beside `XprsPeople`: a key and a
database, §3 rule 2), the screens are the app's (`lib/people/`), and wapps
read it through one gated pair of verbs (`reusable.md` "PeopleBook"):

- **Never told on.** Nothing in the book is aired, stated (6.3.3),
  deposited or served by the station API. `XprsPeople` keeps what the
  network says about a person; the book keeps what the owner says.
- **Everybody has an X1.** A key is generated for each person, as for a
  profile, so a Meshtastic node or somebody who never runs XPRS has a
  handle. The IDs they are met under are attached; one that another record
  already holds merges the two, so a node noted down before its owner came
  to XPRS becomes the same person.
- **One map.** The place is marked on the app's `SlippyMap` with its
  coverage circle; the person page shows it with `PlaceMapField`.
- **Told, not asked.** `PeopleBook.revision` redraws the chat's names; the
  chat asks `nickFor` per bubble, which is two map lookups.

- **Wapps read, the app edits.** `hal_people_get(id)` and
  `hal_people_find(tag, query)`, gated by the `people.read` permission
  (`hal_permissions.dart`), never return the key behind our X1; `core.people`
  says something changed.

Still to come: Alerts, Check-in and Mesh using those verbs (names, tag
filters, probable places on the Mesh map).

### A cable is a lane too (2026-09-12)

The Firmwares wapp writes an image to a board on a USB cable. Everything
that touches the cable is the core's: the serial port (termios over
dart:ffi on Linux, the USB host API behind a Kotlin bridge on Android), the
ESP ROM loader (esptool's protocol without a stub: SLIP, the reset
sequences, chip magic, flash id, FLASH_BEGIN/DATA/END, the ROM's MD5), the
catalogue (`xprs.dev/firmware/docs/boards.json` and each board's
`prebuilt/manifest.json`) and the downloaded parts with their sha256. It
lives in `lib/services/flash/` and the wapp reaches it through five
fire-and-forget verbs (`hal_flash_scan/probe/fetch/write/cancel`) and one
read (`hal_flash_state`), watching `core.flash` like any other core topic.
The wapp never sees a byte of the image or of the wire.

Two rules shape the service. A Linux port blocks in `poll`, so a Linux
session is a worker isolate posting progress back; the Android port is a
platform channel, so its session stays on the main isolate (section 2) as a
chain of awaits with no work heavier than a 1 KB block's checksum. The
first phone run wrote 1.4 MB in 210 s because every block was four trips
through the main isolate and each trip waited behind that isolate's own
stalls; the answer within the rule is fewer trips, not another isolate:
`transactMany` hands the bridge a run of sixteen blocks and collects their
answers in one call, so an image is about a hundred trips. (An attempt to
move the session to a worker with `BackgroundIsolateBinaryMessenger` was
made and reverted the same evening; the guard now refuses it, and the
reasoning is performance.md 8.16.) And an image is never on the heap whole:
the loader asks the part for one block at a time and the MD5 grows as the
blocks go out (performance.md 8.9). A wipe is not an erase of
the chip: the partition table image names the NVS and OTA data partitions
and exactly those get 0xFF, so a board keeps its key, owner and WiFi unless
the person asked otherwise. OTA data is blanked on every write, wipe or not:
a station that updated itself over the air boots from its second slot, and
the image just written to the first would otherwise never run.

**The cable claims the board (2026-10-26).** XPRS.md 11.9 gives an unowned
station to the first signer who answers its `q:owner`, which left a window
in which anybody in earshot could take a board the person holding the cable
had just flashed. The cable is the stronger proof (whoever holds it can
reflash the board anyway, which is why 11.9 lets a reflash reclaim it), so
the flash session, still holding the port after the reboot, writes the
active profile as the owner on the station's console with the `cfg set
own1 <npub>` / `own1c <callsign>` lines every published image already reads,
and reads the answer back (`station_console.dart`). Nothing new in the
firmware and nothing on the air. The wapp is not told how: `core.flash`
carries a numbered `claim` (`station`, `owner`, `ok`, `why`) and the
Firmwares wapp lists the station as yours once per number. A board whose
console did not answer is reported, never failed: the image is written, and
the station still asks to be claimed over the air.

**The cable sets the board up, and says who is on it (2026-11-29).** A
board on the cable was only ever something to flash: the page could not say
which station it was, offered no way to name it, give it WiFi or a callsign
before it first started, and a board already running XPRS could only be
flashed again. The console the claim already used carries the rest, with
nothing new in the firmware:

- **Who is on the cable.** A probe that finds an XPRS image lets the board
  boot and reads its banner and `cfg get` for the owner and the settings a
  person sets (`readStationOverConsole`: name, WiFi network, time zone,
  hotspot; never the key or the WiFi password). `core.flash` carries it as
  `device.station` with `mine` decided against the active profile. The wapp
  identifies a native-USB board it has not seen once on its own (a probe
  restarts it, so a board behind a serial adapter, which may be anybody's
  project, waits for a tap) and keeps what it learned by the USB serial
  number, so the next visit names it without restarting it.
- **Settings in the protocol's words.** `hal_flash_setup(device, json)`
  takes XPRS.md 11.10's setup keys (`nick`, `zone`, `ap`, `ssid`, `pass`,
  `wifi`, `nsec`), `claim`, and optionally `install` and `wipe`. The core
  turns them into `cfg` lines (`ConsoleSetup`, refusing a value the console
  would refuse before writing anything), reads each one back as saved,
  restarts the board and reads who it came up as: a chosen callsign's key
  goes down the cable instead of being sealed over the air after the board
  is first heard. With `install`, the image, the claim and the settings are
  one session, so a new board's first start under its owner is already
  with its name, WiFi and callsign. The wapp never sees the console.

### A radio on USB is a device this machine speaks for (2026-12-30)

A software radio (HackRF, an RTL2832 stick) plugged into a computer hears a
frequency and cannot say anything. It is an `X4` (XPRS.md 11.7.1): the machine
holds its key, says who it is and what it listens to (`t:identity`,
`t:channel`), and is the gateway (`via:`) for what is heard on it. A real one listens: there is
no code that transmits on it, and the transmitting device of a HackRF is never
opened.

| piece | layer | why |
|---|---|---|
| samples to frames: the FM receiver, the 1200 baud modem, AX.25 | core, `services/radio/`, on a worker isolate of its own (`radio`) | two million samples a second; 2 to 4% of a core on n5 |
| reading the radio | core, `radio_capture_io.dart`: the V4L2 device Linux makes for it (`/dev/swradioN`) | nothing to install; a plug or unplug is an event of `/dev` |
| the same on a phone, which has no such driver | `UsbRadio.kt` says what is plugged in, asks the person and opens it; the core gets the number of the open file (`CoreHost.usbRadio`) and drives the radio on its worker (`usb_port_io.dart`, `usb_radio_io.dart`, `rtl_stick_io.dart`) | a platform channel would put four million bytes a second through the main isolate; the same code runs on Linux, where it can be tried |
| which protocols there are, in two layers: carriers (how bits travel) and languages (what a frame says) | core, `radio_languages.dart`, pure | several languages share a carrier on one frequency, and several carriers one channel |
| APRS to XPRS, what is let in and how often | core, `aprs_gateway.dart`, pure | XPRS.md 9.11.5; the rules of every gateway |
| the key, the settings, handing on | core, `RadioService`, wired in `MeshService` | a machine must go on listening with no wapp open |
| the page | Devices wapp (`radios.c`), `hal_radio_state`, `hal_radio_set`, `core.radio` | a screen |
| where words came from: network, bearer, frequency | core, `services/xprs/xprs_origin.dart`, the one reader of `znet:` `link:` `freq:` | provenance is the core's to know; the archive, a bridge and an answer need it as much as a screen |
| how that looks beside a message | Chat wapp, from the row (`carriedName`, `carriedFreq`) | what a message looks like |
| saying something on a frequency | core, the bearers `vhf` and `uhf` of `XprsPublisher` | the one fan-out: its licence rule, scope, budget and airtime stand before a radio as before any lane |
| words of others through this radio | core, `XprsRouter` ("Any network into any other", below) and the owner's `use` of the radio | one set of rules for every network |

- **One door.** A frame becomes a packet and enters through
  `PacketGateway.receive` as heard on `vhf`. XPRS off the air is then bridged
  like anything heard. A translated packet names this station in `via:`, so
  the bridge leaves it alone and the service puts it on the local network and
  on Bluetooth itself, once.
- **Only a frame or a level crosses the isolate**, never a sample.
- **A frame is offered to every language of its carrier, in order**, and the
  first that knows it takes it: XPRS and APRS both ride on AX.25, on the same
  frequency. One nobody knows is a line of the traffic all the same.
- **The next protocol is an entry in a list**: a carrier in `kRadioCarriers`
  (POCSAG, the pagers, was the second one, on the same FM sound), a language in
  `kRadioLanguages`, with the frequencies it is known on (`RadioFrequency`): they
  are the presets of the page. A preset listens for what is there and nothing else
  (`radioOffAt`). The page draws the switches, the usual frequencies and the
  traffic from what the core lists, so the wapp is not touched. A carrier that
  needs the band and not the sound is `wide`: it is given 192000 samples a second
  (`FmReceiver.band`) and measures the shift of its sender itself (the weather
  satellites). ADS-B, 1090 MHz, needs more than that and would be given the samples.
- **Before a language that carries other people's private messages is added**
  (pagers do), its default is off and it is asked what may be done with what is
  heard: listening to it is not allowed everywhere. Pagers are `asked: true`: on
  only on a preset somebody added or a switch somebody turned.
- **A call to one pager is private, what is sent to every pager is news** (owner, 31
  December). Nothing in a frame says which of the two it is: the number does, and each
  pager network has its own (`PagersOnAir`; those of DAPNET are from its software, and
  mean nothing on another frequency). News goes into the Regional chat, under the
  channel it was sent on. A call to a pager whose number the person here entered is a
  one-to-one message to them; a call to any other is a line of the traffic and no
  packet. Such a message leaves the station only on the signed ask of the person it is
  for, as the notice of an e-mail does (`xprsOnlyForWhoAsks`): it is not passed to
  neighbours, copied to archives or carried, and no receipt is owed. The network only
  speaks (`XprsNetworkRules.oneWay`), so an answer is refused with that reason.
- **Noise looks like a message.** Two minutes at a real antenna gave two pagers
  that did not exist (31 December): a sync word of 32 bits is found in noise every
  few minutes. A carrier whose frames have no checksum over the whole counts a
  message only when most of its batch checks (`Pocsag`).
- **An answer goes back in the language of the sender.** Each language may write
  a packet or decline (`RadioLanguage.write`); XPRS, which can say anything,
  is asked last. The traffic has a direction, and every line says `in` or `out`.
- **Weather pictures (2027-01-02).** METEOR-M satellites send a picture of the Earth
  below them on 137.9 MHz. By layer:

  | piece | where |
  |---|---|
  | samples to whole frames, errors corrected | `lrpt/lrpt_receiver.dart`, pure, on the worker of the radio |
  | frames to strips to pictures | `lrpt/lrpt_picture.dart`, pure, on a thread of its own (`radio_pictures.dart`), so that a picture is not lost when the radio stops |
  | the pictures of a pass kept, turned, deleted | `RadioService`, in the store of media like any picture; `XprsFileIndex.own` keeps them from being announced as held here |
  | shown, shared | the Devices wapp (a simulated one is not shared); sharing is a message in the Regional chat through `hal_xprs_post`, only when somebody asks for it |

  A whole frame is proof that the satellite is there, so its passes are learned from
  frames as others are from packets, each satellite by itself (it says who it is).
  Nothing is known of where it is: the pictures have no map, and the person turns one
  that stands on its head.
- **What to receive is chosen from templates (2027-01-02)**, in plain words and with one
  tap (`radio_templates.dart`, a list of the core): a template sets the frequencies, the
  protocols and what comes first, and starts the radio. Setting them by hand is behind
  "My own choice" and comes back as it was left. What was learned on a frequency, such as
  when a satellite passes, is kept while another template holds.
- **Its owner decides where a radio listens (2027-01-02)**: where most is said, in the
  order of a list, or on one frequency alone (`RadioShare`). A pass of a satellite comes
  first only where the owner said so (`ahead`), or by its place in the list. The page
  says where it listens and why (`RadioPlan.why`).
- **What a radio heard and sent is kept for 30 days** (`radio_history.dart`), private
  calls to pagers with their words too, and the pictures of the newest 30 passes. It is a
  store of the profile, encrypted with it, read by the page of the radio and by nothing
  else: a line of it is not a packet and never leaves the device.
- **The page offers what a radio can do.** `sends` is false for one without a way out:
  then nothing about sending is on its page.
- **Only a simulation sends.** Every radio has a switch for it on its page:
  the same `X4`, on a simulated air and not at its antenna.
  `simulated_air_io.dart` is a folder two devices share (`station/air` where XPRS
  keeps its files, `XPRS_RADIO_AIR`, or `radio-air` among the files a phone shows
  over its cable); a machine with no radio has a stand-in on it. A frame in it
  becomes tones, FM and noise, and passes the same receiver as one off an
  antenna.
- **A radio is plugged in, and the rest follows.** It is listed and a notification
  says so; nothing is asked until the person presses Start, and then Android asks
  once. One left listening goes on by itself when it is plugged in again. The
  protocols are chosen on its page (`{"protocol":, "listen":}` without a frequency):
  the core finds the frequency usual for the time zone (`radioUsual`) and goes there
  first. Plugging in is tried without a radio by making and removing the folder of
  the simulated air.
- **What was simulated stays on the station.** Its translated packets carry
  `zsim:1`, and `xprsStaysHere` is the one reader: such a packet is not passed on,
  not served to an ask, and not on the page of the station. A radio that
  simulates announces nothing.
- **Several frequencies on one radio** (four at most), each with its own switch
  per protocol. `radioTurns` (`fm_receiver.dart`) groups them: those within about
  1.2 MHz are heard at once, each by an `FmReceiver` of its own on the same
  samples; groups further apart cannot be. Then the radio stays where most is said,
  nine minutes without interruption, and looks at one quiet group for a minute;
  a look that finds somebody goes on (`radio_plan.dart`, pure, with the numbers).
  The service decides on the level event of the worker, every two seconds, and the
  worker only goes where it is told, after the end of a message. The first
  frequency is where the people here speak; an answer goes out where who is
  answered was heard (`_Radio.towards`), and the radio waits there for a minute.
- **The Doppler shift is measured, never calculated** (owner, 31 December). A first
  version worked out orbits from data off the internet and a place somebody typed;
  a radio on a roof has neither, and it was taken out the same day. The radio knows
  its base frequency and listens to both sides of it at once (`dopplerEars`; the
  wide part of the work is done once, `FmEar`). A frequency that falls from packet
  to packet is something that flies past; a steady one stands on the ground
  (`pass_watch.dart`). From the passes it heard it knows how long one lasts there
  and how often, stays on that frequency while one is on or due, and shows what it
  measured. Whether a frequency is a fixed station or a satellite is one switch of
  that frequency; tracking is automatic, and nobody types a shift.
- **A provenance is never a `tag:` and never words.** The first version (30
  December) marked APRS with a label and a prefix in the text, and the Chat
  compared the label. That was the wrong layer twice: a label is a topic a
  person chose, and a wapp that reads it decides what the core knows. It also
  lost the frequency.
- `dart compile exe core/tool/radio_bench.dart` says how weak a sender is still
  read and what it costs, and with `send` it is a handheld on the simulated air.

### Any network into any other (2026-12-30)

Every bridge had hooks of its own, and two networks met only where somebody had
written that pair. There is one contract now, `services/bridges/xprs_router.dart`,
and no pair is written anywhere:

- **A network describes itself** (`XprsNetworkRules`: is it licensed spectrum,
  does it prove who writes, how long and how many messages) and **says words when
  told to** (`XprsNetwork.say`). It knows nothing of the others. XPRS takes part
  like the rest (`XprsAsNetwork`), a radio language by `RadioLanguageDef.rules`.
- **The router decides, always in the same order**: is it a crossing, is the
  writer proven, who is that person, may they speak there, is there room. Every
  refusal is a sentence for a person. It compares no network by name.
- **Who a person is, is asked of the index** (`XprsIndex`): this station's own
  record while it is younger than a day, then hub1 or whoever stands in for it
  (`XprsCanonical`), and the kept answer when none is reached. The question is a
  packet, `cmd:history kind:identity idtype: data:` (XPRS.md 6.3.3). Its test
  passes with hub1 silent.
- **One account is one `X1`, proven from both sides**: the person states the
  account, and the account, speaking on its own network, named the person
  (`XprsPeople.named` / `ownerOf`, `XprsRouter.introduce`). Claims are never
  counted: the first version refused an account that several keys claimed, so
  anybody could shut a person out of their own with a few false statements
  (found by the owner, 30 December). Nothing private, no words in somebody's
  name and no conversation follows from a statement alone.
- **A name somebody could type proves nothing.** `XprsWords.proven` is true for a
  checked signature or for words that came through the account itself. What
  another gateway wrote is neither.
- **On licensed spectrum the author is within and the operator outside**: words of
  somebody else leave under the callsign of the operator who transmits, with the
  author named inside, as gateways of APRS write it. An answer to them is
  acknowledged in their name and goes back to where they wrote from.
- **Who may use a radio is its owner's to say** (`RadioUse`: nobody, the people of
  this device, chosen callsigns, everybody with an issued callsign).

- **A person has many identities, and the one that fits is found for them.** A
  Meshtastic node, a MeshCore key, a Telegram account, an issued callsign: all are
  identities of one `X1`. Words from a mesh to APRS go node, `X1`, issued callsign,
  APRS, and the answer the same way back; nobody types the `X1`. The author on the
  air is the person, under the callsign they hold. What the station looks at is
  which network an account is from and whose it is, never whether that network is
  allowed. `core/test/a_person_on_every_network_test.dart` plays the whole way with
  a simulated radio and fails when this is forgotten, as it was on 31 December.
- **The two halves of the link on a mesh.** The person states the node (Bridges,
  "My other nodes"). The node names the person: its name there holds their `X1` or
  issued callsign (`Max X1WATT`), or it sends that callsign to the station once.
  For the owner of a device, their own list is enough on that device
  (`XprsIndex.whoIs`, `nameThere`). Who cannot be reached or may not speak is told
  why, on their own network, once a day.
- **Nothing is copied from room to room.** Words cross when they name or answer
  somebody of another network who was heard here (`XprsNetwork.addressed`).
  `XprsRouter.overheard` looks at every packet of the receive door for that, for
  all networks alike; how one of them names people is its own business.
- **What a network is like is one line of one list** (`xprs_networks.dart`):
  licensed, proves its writers, private, can name an author, how much and how
  long. The name people read, the mark beside a message and what never goes on the
  air are read from it too.
- **The person's own account on a network is one contract**
  (`XprsAccount`, asked through `XprsRouter.accountOf`): send, like, open a
  conversation, find, name. It took the place of six hooks, each a map by network
  name (31 December). Telegram, LXMF and e-mail are accounts.
- **A mesh that boards speak needs no radio here** (`XprsNodesNetwork`:
  Meshtastic, MeshCore). Words of a third network are a signed message of this
  station to the node, `CT1ABC-7 (APRS): ...`; a board that hears the node says it
  there, as it says any direct message, so no board had to change. Off until the
  owner switches it on (Bridges), and meant for one station of a place.
- **A group a bot carries** (`XprsBots.onCarried`, `XprsBots.answer`): its bot was
  told by the network who writes, so a linked member with a licence reaches a
  radio from there. The answer goes into the group with its network named, and
  the bot, which may post there, answers for it. A person's own session on such a
  network never says words of others.
- **E-mail and LXMF are private**: every message there is between two people. A
  person writes there from their own account, and nothing of a room crosses.

### What an owner asks a station is an API, not the spec (2026-11-29)

A station's score cards were summaries with nothing behind them: tapping
"LAN" could not show the station's addresses, tapping its disk could not
set how much it keeps or clear it. Those are questions only an owner asks
and only the station can answer, and XPRS.md is not the place for them:
it leaves `cmd:` to the two stations (11) and reserves every `z` key and
word for private use. So they are an API of `z` commands with one data
key, written down outside the spec (firmware `docs/station-api.md`):
`cmd:zcaps` (what it answers), `cmd:znet` (every address on every
interface, IPv4 and IPv6, its WiFi, its ports, its public address and
names), `cmd:zstore` (each place it stores, total and free, its limit for
other people's messages, the split by whose they are; `zd:limit=<MB>` and
`zd:clear=others`) and `cmd:zrestart`. Answers are `zd:` items, paged as
`206`s and a `200` when they do not fit one packet.

- **Every station answers the same way.** A board in its firmware, next
  to `zdiag` (same gate, same pacing). A phone, a desktop or a server in
  the core's `XprsStationApi`, beside `XprsDeviceAdmin`, through the same
  history-server path, signed and kept for a repeat; what the machine
  says of itself comes through hooks (`xprs_station_facts`), and a server
  adds its ports, public name and restart (it exits non-zero, systemd
  starts it again). A phone cannot restart itself and says so (`501`).
- **The gate is `zdiag`'s, and time-boxed.** An owner, signed, never
  carried, within 300 s of the station's clock: a restart or a clear that
  sat in a mailbox overnight is refused, and commands are never left with
  an archive anyway (`XprsMailbox.worthKeeping`).
- **Never deleted** by a clear or a lower limit: the owners' own messages,
  what they follow, identities and mail held for somebody away.
- **Asked only while the page that shows it is open**, one ask at a time,
  the last answer shown with its age; an ask nobody answers is not
  repeated for five minutes (Devices `api_want`). Settings stay XPRS.md
  11.10's `cmd:set`; the API does not repeat them.

### Where a copy of your words goes is the core's business (2026-09-10)

XPRS.md 12: *"a station keeps its own publications and hands a COPY to the
archives its operator chose"*. That deposit is a CUSTODY decision — which
stations get a copy, over which lane — so it belongs in the core, happens for
every wapp, and no wapp is told: a wapp hands the core words and is done. The
Social wapp does not know its station has archives, and must not.

It was implemented in the status fan-out alone. Statuses have their own
`airStatus`; everything else airs through `publishWire`, which deposited
nothing — so what was deposited depended on which function happened to air the
packet rather than on what it was. A reaction on somebody's post is a
publication too. `XprsPublisher.depositArchivers` is now the one rule, called
from both, skipping anything with a `d:` (mail has its own custody path, 12.7)
and anything whose scope keeps it off the internet: the deposit rides
Reticulum, and a Local- or Regional-room message never does (XPRS.md 9.11).

**And an archive is replaced, never merely lost.** The offers a station
chooses from are built from what it HEARS on the air, so a station with no
local neighbours has an empty list by construction — and an empty list used to
drop the adoption. Measured on the bench (X1WATT on 5G, 2026-09-10): it
adopted the archive it could reach over the internet, dropped it minutes
later when that station aged out of its table, and its next post was deposited
nowhere. `XprsArchiverChoice.pick` now keeps the current archive when there
is nothing fresh to move to; silence past the forget window still loses it to
a live volunteer, which is the case the window was written for.

Two things make it checkable, which it was not:

- **Counters, reported.** `deposited` and `depositNoDest` on
  `/api/xprs/archiver`. A named archive whose destination this station has
  never learned is the failure that looks exactly like success from the inside
  — the send is fire-and-forget — so it is counted and said once a minute.
- **The send is injectable** (`depositTo`), like the mail loop's. Reaching into
  `RnsService` directly is what made the deposit untestable, and a rule nobody
  can test is a rule that quietly stops being true.

### Two archives, one admission rule (2026-09-09)

This app keeps two unrelated things and had called both "the archive": the
**packet spool** (`XprsArchive`, XPRS packets, capped in MB and days) and the
**file store** (`MediaArchive`/`ArchiverService`, other people's media, capped
in GB). They share no state, and the Archive wapp's "Enable" switch (now the Files tab of the Archive page) governed
the second while the station's archive role lived in three other preferences —
so a device announcing `serve:archive` showed the role as off.

The rule for the spool is now ONE pure function, `xprsAdmitTier` in
`lib/services/xprs/xprs_archive_policy.dart`, returning the shelf a packet
lands on (`Tier.self` / `followed` / `stranger`) or null for "not kept". Every
lane calls it — radio, Reticulum, our own transmissions — and nothing else
decides. Three consequences worth keeping:

- **The core owns the verdict, the wapp renders it.** The screen shows counts
  per tier and flips switches; it never works out what is kept. Same rule as
  everywhere else in this file.
- **The tier is stored on the row** (`packets.tier`), so eviction is SQL, and
  the byte cap is honestly the strangers' quota rather than a bound on
  everything.
- **The rooms are kept, and keeping is not serving (2026-10-25).** A private
  phone dropped a stranger's Local or Regional message at the door, showed it
  while it was live, and lost it on the next open; the poller then fetched it
  back from the T-Deck and the door dropped it again. 9.11.1 says the three
  scopes are three conversations and Chat refills them from this archive, so
  an undirected message or reaction heard within its scope's reach is kept on
  the strangers' shelf, under the quota and the age cap
  (`XprsArchivePolicy.followRooms`, the same switch as the room catch-up).
  Nothing about serving changes: no `serve:archive`, and a stranger's
  `cmd:history` is still answered from this station's own publications only.
  The room, not the shelf, is what the Chat asks for: `hal_xprs_history`
  takes `scope`, and the wapp refills one room at a time, or a bridged
  Meshtastic channel fills the window and Local looks empty.
- **Who is followed is pushed, never derived.** `RnsService` owns callsign↔key,
  so it computes the followed callsigns when the follow list changes and hands
  `XprsArchive.followed` a set. The receive funnel does one set lookup; the
  alternative — deriving a callsign from a key per packet — is a bech32 encode
  in the hottest path (performance.md 4.2).
- **A name has two proofs, and both are lookups.** A derived callsign is
  checked by arithmetic; one a radio authority issued has no arithmetic to
  check, so it is believed on the binding a verified `t:identity` gave us
  (`RnsService._callsignFor`, XPRS.md 3.0.1 and 6.4.2). Both answers are
  memoised on `'<pub>|<announced>'`, bounded and drop-first, for the reason
  above: this runs per node per graph build, and the fallback is itself a
  bech32 encode. See [callsign.md](callsign.md).
- **What this station is CALLED is one field read in one place.**
  `IwiProfile.wireCallsign` is the name that goes on the air;
  `IwiProfile.callsign` is the name the key derives, which is also the profile
  id and its folder on disk and therefore cannot move. Seventeen readers were
  asking the first question through the second one.

Always-on is a SETTING gated on being a public archive, not a rank: nothing
about it goes on the wire, and a peer infers it from `serve:archive` plus
`count:`, `uptime:` and addressability (`xprsLooksAlwaysOn`). The app used to
air `serve:archive,super`, a word XPRS.md 13's vocabulary does not contain.

**Renaming a setting is a migration, and the old value is the operator's
decision.** The C61 had been made the mesh's archive by hand; it came back
from the update private, because the migration read the two legacy *keep*
switches and not the always-on flag. Two rules came out of that:

- Every legacy key that could mean "yes" must be read before the new default
  applies. An explicit choice always outranks a platform default.
- Write the derived answer down **before** dropping the key it came from.
  `setXprsAlwaysOn` removes `xprs.superArchiver`, and the public getter still
  read it — so touching the second switch would have quietly undone the
  migration of the first. `test/preferences_migration_test.dart` states each
  installed shape as a case, because there is no other way to see this.

**And a refusal counter counts refusals, not everything that was not kept.** A
read receipt over Reticulum is in `kXprsNeverArchived` — nothing archives one
anywhere — and it was being counted and logged as traffic this station
REFUSED. A number that reads as a policy problem when the policy is working
costs more than it tells.

### How a file is shared in chat (2026-09-08)

A picture in a conversation is the case that touches every lane at once, so it
is the case where "the wapp asks, the core decides" has to be exact. What ships:

**One door in, one door out.** `MediaFetch.want(ref)` is the only way to ask
for bytes. The Flutter thumbnail, the wapp verb `hal_media_fetch`, the remote
API and the chat view all call it, and every one of them used to carry a
different, worse ladder of its own — the wapp verb scanned the LAN and the
torrent swarm with no Reticulum, no packet lane and no bulk lane at all. The
door checks the store first (a file obtained once is never fetched again), keeps
one in-flight request per hash, and reports through `core.media`.

**The lane is a pure function of size and reachability**, `MediaFetch.decide`,
and it is a test table rather than a comment:

| size | what reaches a holder | lane |
|---|---|---|
| ≤ 32 kB (or unknown) | anything, including a public hub | packet lane, `cmd:file … have:AA` |
| larger, within the operator's ceiling | a LAN peer or a Reticulum path | bulk lane, racing the internet ladder |
| larger, within the ceiling | nothing local | the internet ladder alone |
| larger | only BLE, LoRa or another shared radio | **wait for a tap** |

The last row is the rule that matters on a radio: ten megabytes on a shared
channel is not a download, it is an outage for everyone in earshot.

**The reference leaves the caption.** `xprsLiftFile` moves the token out of `m:`
into the `file:` field and adds `size:` and, if it fits, `name:` (XPRS.md
7.7.7). It runs BEFORE the packet is built, because a sealed 1:1 hides `m:`
inside `x:` and a lift done later would never see the token. A picture too big
for the packet lane goes out as a ~24 kB preview the message carries, plus a
companion `t:file r:<message id>` describing the original; the preview is made
with `package:image` on a worker isolate, never on the UI isolate.

**Every sender owes the same three things**, so they are three shared
functions rather than three copies: `xprsLiftOntoHead` writes the fields before
the body is built, `XprsSend.airFileCompanion` describes the original a preview
stands for, and `XprsSend.onFileShared` advertises the hash and pushes the
bytes where a lane exists. The remote API had its own version of all three and
each one was subtly wrong — a reference sealed inside `x:` where nobody could
read it, no companion, and a file shared without telling the network it
existed. `xprsBuildWithFile` is the fourth: it drops `name:` and rebuilds
rather than refuse a five-word message because the FILENAME did not fit.

**The wapp's whole surface is three things**: a token in the text it sends,
`hal_media_state` for what the core is doing about a reference, and
`hal_media_open` to hand a held file to the system viewer. It never receives
bytes, never names a bearer, and cannot ask for one. Attaching is capped at
16 MB at both doors, because attaching copies bytes into a database blob; above
that the answer is to share it from a folder, where the bulk lane streams off
disk.

---

### Building and editing a wapp on the device (2026-11-18, compiler bundled 2026-11-19)

**Building** needs nothing installed: the app bundles a C compiler and uses
it on every native platform (`lib/editor/wapp_compiler_backend_io.dart`), so
a phone and a desktop build the same bytes. It is xcc (`tyfkda/xcc`, MIT),
which writes WebAssembly itself, compiled to WASI: `assets/compiler/cc.wasm`
(about 350 KB) and `usr.zip` (its headers and C library, the XPRS headers
and the test runner, 92 KB), built reproducibly by `tool/build_compiler.sh`
at the commit in `.xcc-commit` with `tool/xcc/xcc.patch`, and rebuilt from
source by F-Droid (docs/f-droid.md). LLVM compiled to WASI, tried first as
an add-on, was 74 MB and took a phone to 1.8 GB and a native crash.

- It runs on one worker isolate, never the UI's (the runtime's call is
  synchronous), which keeps the module between builds and exits after five
  idle minutes. `usr.zip` is unpacked once per version into the temp folder.
- It sees only `/usr`, the build's `/work` and `/tmp`, and `/hal` and `/sdk`
  (wapps include `"../hal/xprs_wasm_hal.h"`, as laid out in the apps tree).
- Its entry is `xprs_run`, not `_start` (wasm_run runs a `_start` inside
  `build()`), and it writes its messages to `/tmp/cc.log` (captured stdio
  arrives only after the call returns).
- It has no optimiser. The published wapps are still built by their
  Makefiles; every one of them behaves the same built either way, test
  suites included. Two things a wapp keeps to build with both: string
  escapes are written as the UTF-8 character (xcc has no `\u`), and
  `WAPP_TEST` registers through constructors under xcc (`__XCC`), which has
  no linker sections.

**Editing** with help comes from an ordinary wapp, installed and passed on
like any other, found **by capability, never by name**
(`lib/editor/edit_provider.dart`): `wapp.edit`, a screen opened on the wapp
being edited; the page tells it which with
`{"type":"host.edit_target","dir":...}`, and the editor reads the files again
when it closes.

The first provider is the AI add-on (`apps/ai`, `tools.xprs.ai`). It
reaches the AI service through `hal_http_request2` (headers, byte body,
timeout), which is **answered, not polled**: the host delivers
`{"type":"http.done","id":N}` when the response is in, so the add-on declares
no clock (performance.md 8.4). It proposes whole files; nothing is written
before the person applies, and Undo restores them. Building stays in the
editor.

### One wapp serving another (2026-11-19)

A capability a wapp can provide is **not** a new `hal_*`: the wapp declares
it (`provides.functionalities`) and others ask through the broker
(`lib/wapp/functionality_broker.dart`, `apps/wapp-interfaces.md` 5). The
AI is the first: the AI add-on provides `ai.chat`, so any wapp, on screen or
in the background, uses the AI the person set up without holding its key or
knowing its service.

- The provider answers **when it can**. The broker keeps its headless
  engine (opened with the provider's own storage, id and permissions) until
  every request in flight is answered, then closes it; it is told of an
  answer by the engine's outbox hook, never by a clock (performance.md 8.4).
- The host names the caller to the provider (`caller`); a wapp cannot claim
  to be another.
- A request has a time limit (the functionality's `timeout_ms`, default
  30 s, at most 10 min), and every failure reaches the caller as a
  `widget.response` with an `error`.

### On a server a module has its own process (2026-12-23)

Wapps used in the terminal and bots are other people's programs. On 2026-12-23 a
public message woke a bot inside the chat module's own host call; the WebAssembly
runtime has one lock for all modules, and the whole server stood still for eleven
minutes, mail and Reticulum included, until somebody noticed.

- **No module runs in the server.** It runs in a process started for it
  (`xprs-server module-host`); its host calls are asked over a pipe and it waits for
  the answer. The server sends work and never waits, so nothing a module does can
  hold it.
- **Each is watched**: an answer owed for 20 s (a sign of life is asked every
  minute), a process that ended, one that grew past its limit. It is ended, noted
  and started again, later and later when it keeps failing; a person is back in the
  room they were in.
- **The server is watched too**, from a second isolate: 40 s without an answer and it
  is ended, so that systemd starts it.
- **Everything is on record** in `incidents.jsonl` with what was being done and the
  last host call; the last five are repeated in the log at each start.

### Storage: zx stores (2026-11-09)

Every database is a **zx store** (`*.zx`: zxdb, pure Dart, the same engine on
Linux, Android, the server and the dart2wasm web build). There is no SQLite
anywhere, and no native library to ship.

- **One opener.** The core's `storage/store_db.dart`: `openStoreDb(path)`
  gives a `ZxSqlDb` (SQL in the SQLite dialect, KV stores, a text index).
  Inside an encrypted profile the store is encrypted by zx with the store
  secret `HKDF(PMK, "xprs-zx-v1:" + relPath)`; a locked profile throws
  `ProfileLockedException`. reticulum-dart opens through its injectable
  `openDb`, which the core points at `openStoreDb`; an isolate without the
  keyring gets the secret first (`storeSecretFor`) and opens with
  `openStoreDbWithSecret`.
- **One store per owner** (`mesh.zx`, `xprs_archive.zx`, `media.zx`,
  `conversations.zx`, ...): one writer at a time per file, so separate files
  keep subsystems from waiting on each other's commits.
- **A commit is a generation** (KBs of file, ms of time): frequent writers
  batch (`transaction`, `kv.batch`, write-behind buffers) and big stores call
  `maybeCompact`. Byte caps count logical bytes, not file pages.
- **Large content in pieces.** Media bytes (`media_part`) and big files of an
  encrypted profile (`profile.zx`, KV `parts`) are 256 KiB pieces: ranged reads
  touch only their pieces, copies stream.
- **Wapps** get `hal.db` (`hal_db_*`): a zx store under their data dir.

[plan-encrypted-storage.md](plan-encrypted-storage.md) has the key scheme,
[performance.md](performance.md) the costs.

## 5. Enforcement

`tool/arch_guard.dart` checks the rules above on every push, via
`.github/workflows/arch.yml`, on every commit once the hook is installed, and
in the app's test suite: `test/arch_guard_test.dart` runs each rule on a
sample of the shape it was written for (and each poll shape on record, next
to look-alikes that are not polls), then scans the tree and fails on a
violation the baseline does not list and on a baseline entry that was fixed
but not removed. A rule added to the guard gets its sample in that test the
same day.

```sh
dart tool/arch_guard.dart            # check; exit 1 on a new violation
dart tool/arch_guard.dart --list     # all violations, including the baseline
dart tool/arch_guard.dart --baseline # re-record the baseline
./tool/install-hooks.sh              # install the pre-commit + pre-push hooks
```

The guard is a baseline checker. Violations recorded in
`tool/arch_baseline.txt` do not fail the build; new violations do. A guard that
fails on first use is disabled shortly afterwards, so the baseline exists to
keep it in service.

The baseline is keyed on the offending line rather than the file. Keying on the
file would also forgive the next violation added to that file, which was
observed during the guard's own self-test before release.

The baseline holds 156 entries (2026-11-04), and the guard reports them on
every run. The largest groups: `no-sub-minute-poll` and
`no-native-import-outside-io-file` (the native-only services and sockets, which
compile for web and throw when reached, [web.md](web.md)), then the deprecated
Circles and Mail wapps (`no-transport-logic-in-wapps-repo`, `hal-budget`) and
Social's host-rendered feed (`no-wapp-special-case-in-host`, the backfill in
`no-core-calls-from-screen`); `core/docs/audit-2026-11-04.md` §8 says what each
group needs. A new violation still fails the build immediately; the baseline is
what the rules found already in the tree when each was added, not a clean bill
of health.

**Re-baseline only what moved.** When code moves to `../core`, its baselined
lines reappear under `../core/lib/src/...`; that relocation is the one
legitimate re-baseline. Read the NEW list before running `--baseline`: an
addition that is not the same rule and line removed elsewhere is a violation,
and it is fixed. (During the move one was nearly baselined: an unconditional
`package:sqlite3/open.dart` in boot code, which broke the web build; SQLite
is gone since, see `no-sqlite`.)

**A clean guard is a floor.** The 2026-11-04 audit found by reading what the
rules, each matching one spelling, had let through. When a read finds a shape
the guard missed, widen the rule that day, with the spelling that got past it
in the rule's `why`.

### What the pre-push hook refuses, and why

`./tool/install-hooks.sh` also installs a **pre-push** hook, and it enforces
something the architecture rules cannot: that CI is compiling the same code you
compiled.

It refuses a push while anything under `lib/`, `test/` or `assets/` is
uncommitted, and warns (without refusing) when the `../reticulum-dart` sibling
has uncommitted work or sits ahead of its remote.

The reason is a failure that has happened repeatedly and always looks the same:
a commit names a symbol whose definition is still unstaged, `flutter test`
passes here because this machine has both halves, and the build is the first
thing to find out. The sibling is the sharper version — aurora depends on
reticulum-dart by path, so it resolves to your working tree locally and to
`xprs-dev/reticulum-dart@main` in CI, which means an uncommitted change there is
invisible to every local check at the same time as it is invisible to CI.

Both checks are pure git, so the hook costs milliseconds and says nothing at all
when the tree is clean. Skip it with `git push --no-verify` when you mean to.

Rules enforced:

| Rule | Detects |
|---|---|
| `no-blocking-io-on-ui` | `*Sync` file I/O and `sleep()` on the UI isolate |
| `one-receive-door` | anything but `PacketGateway` reaching the receive funnel, the courier or the inbox — every bearer enters through one door |
| `no-transport-in-wapp-layer` | `lib/wapp/**` reaching into radio or transport internals instead of a service facade |
| `no-app-logic-in-core` | `lib/services/**` and `lib/connections/**` naming a specific wapp: `id == 'tools.xprs.x'`, a wapp-name comparison, `wappDataStorageFor(prefs, '<wapp>')`, `k*Wapp* = '<name>'` |
| `no-transport-logic-in-wapps-repo` | wapp C source reimplementing custody, retry or reachability, by the old names or through the verbs that let a wapp address, pull or pick relays |
| `no-platform-channel-off-main` | `MethodChannel` or `Ble5Bus` in isolate entry points |
| `hal-budget` | a `hal_*` endpoint whose name describes a transport decision (reach, path, pending, custody, forward, `rns_send_to`, `rns_pull`, `rv_*`, `relay_*`, `lan_scan`) rather than a capability |
| `core-imports-ui` | a core-layer file (`lib/services`, `connections`, `profile`, `platform`, `util`, `models`, and `../core`) importing `lib/wapp`, `launcher`, `ui` or `editor` (§2a) |
| `no-wapp-special-case-in-host` | the host branching on one wapp's name (`_wappName == 'social'`) instead of offering every wapp the capability |
| `no-core-calls-from-screen` | a screen (`wapp_page.dart`, `geoui`, launcher, ui) calling a core singleton to publish, relay, fetch, follow, send or judge reachability |
| `no-sub-minute-poll` | `Timer.periodic` or `Stream.periodic` under a minute, with the interval written in the call or passed by a name defined in the same file ([performance.md](performance.md) 6.5, 8.31) |
| `no-sleep-loop-poll` | `await Future.delayed(...)` or `Future<T>.delayed(...)` in the body of a `while`, `do` or condition `for` of its own function: a poll without a timer. A retry in a `catch`, a closure, and pacing in a loop over items are not; waits with no event are listed in the rule with their reasons ([performance.md](performance.md) 8.31) |
| `no-sub-minute-interval-constant` | an interval under a minute held in a named constant in a core layer ([performance.md](performance.md) 6.5) |
| `no-content-in-log` | a person's words (`contentString`, `.content`) written to the log ring `/api/log` serves |
| `no-native-import-outside-io-file` | an unconditional `dart:io`, `dart:ffi` or `dart:isolate` import outside a `*_io.dart` file, in `lib/` and in the reticulum-dart sibling: the web build compiles `lib/` to WebAssembly (and a JavaScript fallback), where FFI is a compile error and the rest throw at runtime ([web.md](web.md)) |
| `no-sqlite` | an import of `package:sqlite3`, `sqlcipher_flutter_libs`, `sqlite3_flutter_libs` or `encrypted_archive`, here (`lib/`, `test/`, `tool/`, `integration_test/`), in the core and in reticulum-dart: every database is a zx store, opened through the core's `storage/store_db.dart` (`openStoreDb`; reticulum-dart's `openDb`) |
| `file-bytes-off-main` | the classes that hash, seal and open the bytes of a file, or run a direct lane (`RnsResourceSender`, `RnsResourceReceiver`, `FileServeSession`, `PieceFetchSession`, `RTCPeerConnection`), outside the file plane: they run on the `rns-files` isolate ([performance.md](performance.md) 8.58) |
| `telegram-client-off-main` | the Telegram client's types (`TgClient`, `TgAccount`, `TgAuth`, `PeerCache`) outside `telegram_engine.dart`, and that file imported anywhere but its worker entry: the client runs on the `tg-link` worker, the bridge talks to it through `TelegramLink` ([performance.md](performance.md) 8.45) |
| `no-zx-internals` | an import of `package:zx/src/...`: zx is used through `package:zx/zxdb.dart`, and the stores through the opener, which applies the profile's secret |

To add a rule, extend the table in `tool/arch_guard.dart`. It is a single Dart
file with no dependencies, which is deliberate.

### Exceptions

Two mechanisms exist, both leaving a record.

An inline annotation, which requires a stated reason:

```dart
// arch-ignore: no-blocking-io-on-ui reads a 40-byte flag at startup, before the first frame
```

Or re-recording the baseline with `--baseline`, with the reason given in the
commit message.

Neither is used for new code. A violation in code being written or changed is
fixed, even when it sits outside the task at hand; `arch-ignore` and a growing
baseline are what the guard was before it was enforced. The one legitimate
re-baseline is code that moved (the same rule and line under a new path), and
the commit says so.

Two checks stand beside the guard, for what a spelling cannot show
(performance.md §8.50): `ScanGuard` fails any test in which a statement read
a whole table, and `tool/stall_gate.py` fails a build that held the thread
that draws on a bench phone; `release.sh` refuses to release without its
pass.

Deleting a rule is not an accepted response to it firing. Each rule encodes a
defect that has already occurred.

---

## 6. Testing a wapp feature

A wapp touches nothing but the HAL (§1), so a wapp feature is fully testable
without a device: the HAL is the only surface it has, and the HAL can be mocked.
**Test chat features in the internal, on-machine test environment — do not reach
for a phone or a built bundle to prove a chat flow works.**

Because transports are the core's (§4), the mock HAL is where a network
connection is simulated: one instance's `hal_xprs_send` / `hal_xprs_message` /
`hal_xprs_broadcast` / `hal_xprs_read` becomes a delivery into another instance's
event queue, shaped exactly as the core shapes it. That is a stand-in core, not
a wapp shortcut — the wapp under test still decides nothing about how bytes
travel, and closed-group membership is still enforced at the core's door.

For chat this environment already exists:

- `apps/chat/tests/native/` — many instances of the real wapp
  (`main.c`/`room.c`/`db.c`/`thread.c`/`xprs.c`) in one process. `hal_mock.c`
  carries the mock HAL and NULL-default network hooks; `run.sh` drives one node,
  `run-sim.sh` (`sim.c`) drives a network of them.
- 1:1, closed-group and Local flows — delivery, read receipts, reactions with
  the sender's own echo, the membership door, emoji, and survival of a restart —
  run there in seconds, no build lock, no install.

A new chat feature ships with its scenario in that harness. A feature that
genuinely cannot be reached through the HAL is a sign the feature is in the
wrong layer (§3), not a reason to test it only on a device.

### A bot runs a script of its own (2026-11-29)

A bot (XPRS.md 3.3) answers either with the Bots wapp's command words or
with a script its owner wrote: C over `apps/sdk/bot.h`, Arduino style
(`setup`, `on_message`, `on_command`, `every_minute`, `on_stop`), compiled
on the device by the bundled compiler. By §3:

| piece | layer | why |
|---|---|---|
| the key, the signature, the gate (who may command, reach, budget), the bot's archive | core (`XprsBots`, `XprsBotArchive`) | keys and the receive door |
| compiling, one engine per bot living in its archive, counting what it costs | host (`lib/wapp/bot_runner.dart`) | a wapp cannot run another module |
| the editor, templates, Test, Describe it, approval, the figures | wapp (`apps/bots`) | screens |
| what the bot does | the script | the owner's |

- **Told, not asked.** A script hears its packets on `xprs.bot` through the
  broker; a build's result and list changes come on `core.bots`. Its clock
  is `every_minute`, on the shared BackgroundService heartbeat (one service,
  a minute), so it keeps time with the screen off; nothing else ticks.
- **No new reach.** A script gets `bots.run` and the ungated content verbs
  (web, its own database, the AI through the broker). No raw Reticulum, no
  sockets, no radio: what it says travels as the core decides.
- **Approved before it runs.** What a script uses (web, database, AI, the
  groups' posts) is read from its source and checked against its module's
  imports when it is built; Start asks the owner, and the runner starts
  nothing unapproved. A bot engine subscribes to `xprs.message` (what
  `watch_groups` reads) only when "groups" was approved
  (`WappEngine.maySubscribe`); hiding a post is the owner's own moderation
  (`hal_xprs_group_moderate`), signed as the owner's station.
- **Counted where the script cannot change it, and where it is always
  seen.** Messages (today and the week), the people who wrote, the last
  thirty messages, answers, time per run, errors, starts and builds are the
  runner's (`usage` in the bot's archive): it sees every packet for a scripted bot whether
  the Bots wapp is open or not. It says `{"usage": call}` on `core.bots`
  after counting, and the wapp draws; the wapp counts nothing itself.
  Each card on the bot's page opens a panel of its own (apps/bots
  `panels.c`), so the runner also keeps answers by day and the last thirty
  answers, every writer with how often and when (a thousand most recent),
  runs by duration, and the last twenty errors. The wapp is handed
  `BotUsage.view()`: the same figures with long lists cut (a hundred
  writers, counts for the rest), so the answer stays small however many
  people wrote.
- **A bot is one archive** (2026-11-30): `bots/bot_<CALLSIGN>.zx` in the
  profile, every bot beside the others (core `XprsBotArchive`). Everything
  about the bot is in it, so the file is the bot, to keep, synchronise or
  share: KV `xprs_bot` holds its `identity` (callsign, npub, nsec, nick,
  about, on, allow, talk, reach, perHour: `XprsBots` reads and writes its
  bots there), the owner's `draft`, the `source` last built, its `module`
  and what it `uses`, what its owner `approved`, its `usage` with its log,
  and `who` it answers; KV `files` holds every file the script writes,
  `kv.json` too (`ArchiveProfileStorage`); and every table the script made
  is there (`WappEngine.ownStore`). SQL naming `xprs_bot` is refused to the
  script (`refuseSql`), because zx SQL sees every KV store as a table and
  the bot's private key is in it. Removing a bot deletes its archive
  (`XprsBots.forget`). The Bots wapp keeps nothing per bot: the draft and
  "who" go through `hal_bots` `get` / `set`. Bots made before were one list
  (`xprs/bots.json`): each moves into its archive once, keys included.
- **A bot is its script.** No command words, fixed replies or AI answering
  beside it: a bot without a built script answers nobody.
- **An engine is started and stopped in a turn of its own** (`_ownTurn`).
  Its callers include wapps' host calls (`hal_bots` unscript, remove), and
  running one engine's module inside another's call blocks the main thread
  for good, as the core's person-to-bot hand-over did (`Timer.run` there).
- **Nothing written to a starting script is lost.** A packet for a scripted
  bot whose engine is not running yet (being built, started, or waiting for
  its owner's yes) is held, sixteen at most, and handed over as `bot.packet`
  (sdk/bot.h) once it runs.
