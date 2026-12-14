# LXMF: talking with Sideband, NomadNet and MeshChat users

Status 2026-12-14: **plan, step 1 started.** Owner decision (2026-12-14):
XPRS talks to people on LXMF the way it talks to Meshtastic and MeshCore
people, through the identities a person holds on several networks; the
archivers become LXMF propagation nodes; pictures and files cross as LXMF
attachments; the ESP32 boards get basic LXMF; the portal follows.

This replaces, for messages that come from LXMF people, the 2026-09-04 rule
"the chat wapp accepts XPRS messages only". The chat wapp still receives XPRS
messages only: the **core** translates (architecture.md §3, rule 1), so the
wapp sees a `t:message` from `LX3F9A01C2` exactly as it sees one from
`MTA1B2C3D4`.

## 1. Who is who

| | written as | stored |
|---|---|---|
| a person on LXMF (Sideband, NomadNet, MeshChat) | `LX` + the first 4 bytes of their LXMF delivery address, 8 uppercase hex digits (`LX3F9A01C2`) | the **full** delivery address (16 bytes) and the public key (64 bytes) from their announce, plus the name it carries, in `XprsPeople` under the keyless record `LX…` (identity kind `lxmf`, XPRS.md 6.3.3) |
| an XPRS install | its callsign | its own LXMF delivery address, announced (with the callsign as the name) so any LXMF client can write to it, and `lx:` in its beacon |
| an XPRS person who also uses Sideband | their callsign | a signed `t:identity idtype:lxmf data:<32 hex>`: the `LX…` record is taken over by the key that claims it (architecture.md "A person is a key"), so messages from that Sideband address show under the callsign |

- `LX…` is a **name for people**, like `MT…`: two letters and eight digits,
  matched whole, never signed, issued by nobody (XPRS.md 3.2). It is never
  the address a message is sent to. A reply to `LX3F9A01C2` is sent to the
  full 16-byte address held for it, encrypted to the key held for it.
- Four bytes can collide. A second announce whose address starts with the
  same four bytes but differs is kept as its own identity; `LX…` then names
  the one heard most recently, and the person page lists both. With a few
  thousand LXMF users in the world this is rare; it is counted
  (`lxmfShortClash`).
- An address heard only as a sender (no announce yet) has no key: the
  message is shown, and a reply waits for the key (a path request; the
  answer carries it), as `MeshCourier` already waits for keys.

## 2. The pieces, by layer (architecture.md §3)

| piece | layer | learns of change by |
|---|---|---|
| LXMF envelope, propagation node protocol, stamps | reticulum-dart (`lxmf/`) | packets and link requests (no timers but one-shot deadlines) |
| propagation node on archivers: storage, limits, peering | core (`services/reticulum/`, gated like the archiver role) | `uplinkUps`, announces heard, the archiver switch |
| `LX…` people: full address and key kept, name from announces | core (`XprsPeople`) | announces (`RnsService` announce handler) |
| translation both ways: LXMF text <-> `t:message`, receipts, replies, reactions | core (receive door `PacketGateway`; `XprsSend.post` for out) | the LXMF inbox; `hal_xprs_post` |
| attachments: image, files, voice <-> media archive | core (`MediaFetch`, media archive) | `MediaFetch.events` |
| chat rows from `LX…`, the LXMF tag on people | wapp (chat), screen (people) | `xprs.message`, `core.people` |
| board: single-packet LXMF, own delivery address, fetch from a node | firmware (`common/xprs_lxmf`, on `xprs_rns`) | packets, link requests |
| portal: `LX…` people, chats, attachments | portal page JS over the station API | the API's existing events |

## 3. The propagation node (step 1)

An LXMF propagation node is a mailbox for **sealed** messages: a client that
cannot reach the recipient uploads the message, still encrypted to the
recipient, to the node it chose; the recipient connects to its node and
downloads what is held for it; nodes copy what the other lacks between
themselves. The node sees only whom a message is for. That is XPRS.md 12's
archiver holding mail for somebody away, and our rule that archivers are dumb
storage, so **every archiver is also a propagation node** (same gate:
mains power and Wi-Fi or Ethernet, `CapacityProfile.unlimited`, the archiver
switch on).

Wire, as the reference implementation (LXMF 1.3.2, RNS 1.x) speaks it:

- **Announce** on `lxmf.propagation`, app data msgpack
  `[false, now_s, enabled, transfer_limit_kb, sync_limit_kb,
  [cost, flex, peering_cost], {0xFE: "xprs", 0x00: version, 0x01: name},
  [cost, flex, peering_cost]]`. Without it Sideband ignores the node (ours
  announced no app data until now, so no LXMF client ever listed it).
- **Upload from a client**: over a link to the propagation destination, a
  packet or a Resource holding msgpack `[time, [message+stamp, ...]]`. Each
  entry is the LXMF message as sent to the recipient (destination hash,
  then the encrypted body) followed by a 32-byte stamp. The node keeps
  entries whose stamp is good for its cost, keyed by the transient id
  (SHA-256 of the entry without the stamp), and proves the packet.
- **Download by the recipient**: the client identifies on the link, then
  request `/get` with `[null, null]` lists the transient ids held for its
  delivery address; `[wants, haves, limit_kb]` returns the wanted entries
  (without the stamp) up to the limit and deletes the ones it already has.
- **Stamp** (anti-spam proof of work): valid when
  `SHA-256(transient_id + stamp) <= 2^(256 - cost)` for an integer cost.
  We announce integer costs only, so the fractional table of RNS 1.x is not
  needed to check ours. Our default cost is 16 (about 65 000 hashes, well
  under a second on a phone), flexibility 0.
- **Peering** (step 3): `/offer` with `[peering_key, [transient ids]]`, the
  answer `true`, `false` or the wanted ids, then the entries as a Resource
  `[time, [entries]]`. The peering key is a stamp over
  `our identity hash + their identity hash` at the peering cost.

Our storage: one zx store, `lxmf_prop.zx` (architecture.md "Storage"),
apart from the XPRS archive and never served in a history answer. Kept 30
days, at most 256 KB per message, a byte cap (default 256 MB on a server,
64 MB on a phone that is an archiver), oldest first out, `maybeCompact`.
Counters on `/api/rns/status` `lxmfProp`: stored, served, refused by stamp,
by size, by cap, uploads, downloads, peers.

The cooperative mailbox `reticulum-dart` ran on the same destination
(`_ctxSyncReq` .. `_ctxSyncAck`, held in memory) is replaced by the standard
protocol: XPRS phones fetch their own mail the standard way too (one
implementation, no private protocol beside the standard one).

## 4. Talking (step 2)

- **In:** an LXMF message whose content is not an XPRS wire becomes
  `t:message f:LX… d:<our callsign>` in the receive door, unsigned, with
  `via:` naming us, `zmid:` the LXMF message hash (so a copy fetched from a
  node and one delivered directly are one row), the title kept if it is
  not empty, reactions (field 0x40) as `t:reaction`, replies (0x30) as `r:`.
  Longer than one XPRS packet: kept whole on this device and handed to the
  wapp as one message (the 250-byte limit is the air's; this message never
  airs).
- **Out:** `XprsSend.post` to `d:LX…` sends an LXMF message (title empty,
  content the words, fields for a reply, a reaction, an attachment) to the
  full address, direct first, then through the recipient's propagation node
  when one is known, else ours. A per-recipient stamp is made when the
  recipient's announce asks for one (its stamp cost), on a worker isolate.
  The LXMF delivery proof becomes the XPRS receipt the chat shows.
- **Sealed and plain:** LXMF is end-to-end encrypted between the two
  devices, so a 1:1 with an `LX…` person is shown as private. A message
  translated by somebody else's gateway (a board, a server) is not, and is
  shown as plain (XPRS.md 9.11.5).

## 5. Attachments (step 4)

Fields 0x06 (image), 0x05 (files) and 0x07 (audio) are stored in the media
archive on arrival and shown as XPRS file references (`file:`, `size:`,
`name:`); a picture sent to an `LX…` person travels inside the LXMF message
(up to the 256 KB a node accepts), so the person needs no XPRS file fetch.

## 6. Boards (step 5 and 7)

Basic LXMF only (owner, 2026-12-14), on `common/xprs_rns`:

- B1, every board with an uplink: `d:LX…` from a radio user goes out as one
  encrypted LXMF packet when it fits (about 300 bytes of text); the answer
  comes back the same way and is aired as `t:message f:LX…`. The key comes
  from a path request to the hub. A longer message is left with an archiver,
  which sends it.
- B2, boards with PSRAM where the slot allows: their own `lxmf.delivery`
  address, announced with the callsign as name, single packets and small
  link deliveries.
- B3: fetch mail for that address from a propagation node with `/get`.
- No propagation node and no peering on a board. Measured per board before
  merging; a board where it does not fit leaves it off.

Bridging between networks stays as it is: Meshtastic and MeshCore people
reach LXMF people through two gateways (`MT…` -> XPRS -> `LX…`), under
XPRS.md 9.11.5 (`via:` names who translated, never signed, nothing goes back).

## 7. Portal (step 6)

The page is a client of the station API and keeps its XPRS key: it sends
`t:message d:LX…` like any message and the station translates. `LX…` people
appear in people and search with an LXMF tag and the announced name.
Attachments arrive as station files. A sealed message to an `LX…` person
cannot cross a station that translates; the page says so before sending it
plain. A station that is a propagation node shows it on its archiver card
(name, held, peers), as data.


## Status (2026-12-14)

- Step 1, the propagation node: done in code. reticulum-dart a1ff861/ef686a9,
  core 6d4ee2f. An archiver runs it (on and off with the capacity change),
  keeps mail in `lxmf_prop.zx`, announces stamped app data named for its X3,
  and reports `lxmfProp` on `/api/rns/status`.
- Checked against upstream: an RNS stamp passes `lxmfStampValid`, ours passes
  `RNS.Stamps.stamp_valid`, our app data passes `pn_announce_data_is_valid`,
  and `tool/lxmf_prop_interop.dart` (two upstream LXMF clients over rnsd:
  upload, identify, list, fetch, purge) passes.
- Stamping is opt-in per service (`rns.stampServices`, `/api/rns/stamps`,
  core 533db1a): off by default while F-Droid is on 1.16.0, whose nodes read
  a stamp as part of the name. The propagation announce is always stamped.
- Step 2, first part (core 72a9384, reticulum-dart e5e3ed8): `LX…` people
  with address, key and name kept; LXMF text in as `t:message f:LX…`, out
  from `d:LX…`; the delivery proof is the tick; delivery proofs sent as
  Reticulum does. Live check: server `tool/lxmf/chat_interop.sh` (upstream
  LXMF user -> isolated server) passes.
- Step 2, second part (core 9479326, 81bcfc4, 9ee0271; reticulum-dart
  8953ae8, 19bd3d6):
  - replies (0x30 <-> `r:`) and reactions (0x40, any emoji <-> `add:like`),
    matched through a bounded LXMF hash <-> XPRS id table, in memory;
  - a message stamp when the recipient's announce asks for one (its own
    isolate; costs past 24 go unstamped);
  - a station's page visitors write to `LX…` people: the words say who
    wrote ("X1ABC: …"), the reply is addressed back to that visitor (the
    last one per address, in memory);
  - single packets: LXMF's own form (no destination in front) to the people
    the bridge writes to, both forms read; XPRS installs keep the old form
    until 1.18 is out, then every send can use the standard one;
  - custody no longer parks mail for `LX…`;
  - the live check now goes both ways, with the LXMF user enforcing stamps.
- Somebody away (core 09c703e, reticulum-dart c2dfc14): when a direct send
  to an `LX…` person fails, the message is left once with the nearest
  propagation node heard (not ours), or on our own node when no other is
  heard; the direct ladder goes on. Live check: server
  `tool/lxmf/prop_away.sh` (upstream `lxmd` keeps it, the user fetches it).
  LXMF does not say which node a person uses; without peering (step 3) our
  own node reaches only people who chose it.
- Found on the way: links to Python RNS 1.6.2 destinations were dropped
  unanswered, because the announced link cost stayed on the transport
  isolate and our link requests went unstamped. Fixed in c2dfc14; it also
  affected direct LXMF delivery over a link and NomadNet pages.
- Fetching our own mail (core c18f3bc, reticulum-dart 1c8770c): from the
  three nearest nodes heard (not ours), when an uplink comes up and when a
  node is first heard; LXMF's `/get` (identify, list, fetch, purge). A
  message whose sender's key is unknown is held (64 senders x 8) and
  delivered once their announce verifies it, never shown unverified. Live
  check: server `tool/lxmf/prop_fetch.sh`.
- Step 2, left open on purpose: retiring the private 0x10-0x13 pull. It
  carries XPRS-to-XPRS mail (store-and-forward.md 5.5), so it changes only
  with `bench_left_with_a_station.py` on the bench, and stays served for
  installs before 1.18.
- Not yet on hub1: it arrives with the next server build. Then Sideband by
  hand: pick hub1 as propagation node, leave mail for an offline contact.

## 8. Order and checks

1. Propagation node on archivers (hub1 first): announce, upload, `/get`,
   stamp check, store. Check: Sideband lists hub1, leaves mail there for an
   offline Sideband user, who fetches it.
2. `LX…` people and translation both ways; making stamps; phones fetch their
   own mail with `/get`. Check: a two-way chat with Sideband.
3. Peering with other nodes, Python ones included.
4. Attachments.
5. Board B1.
6. Portal.
7. Boards B2/B3 where they fit.
8. Spec: `LX` in XPRS.md 3.2, the LXMF part of 9.11.5, `lxmf` in 6.3.3
   (already there).

Each step: unit tests against vectors from the reference implementation,
then a live check with Sideband or NomadNet; `bench_left_with_a_station.py`
before a release that touches custody or the mailbox.

The reference implementations (LXMF, RNS) are under the Reticulum License;
nothing of theirs is copied here, the behaviour is written from the wire.

### Announced name (2026-12-14)

An install announces its bare callsign as its LXMF display name, and installed
apps read that name as the callsign. Since core e07695e every reader takes the
callsign from the name's last word (`RnsService.lxmfCallOf`). Since core
028df8f the `lxmf.delivery` announce carries `RnsService.lxmfDisplayName`
("nick CALLSIGN", the Bridges page's setting, `XprsBridges.lxmfDisplayName()`),
always ending in the callsign (`lxmfNameWith`); the XPRS announce keeps the
bare callsign. Tried on the betas now, at the user's word (2026-12-14), not
held for a stable release.
`RnsService.lastAnnounceMs` says when the install last announced.
