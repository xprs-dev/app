# Plan: Bridges, my own identity on each network

Status: plan, 2026-12-14. Nothing built yet.

## The goal

A person on XPRS also lives on Meshtastic, MeshCore and LXMF (Sideband,
NomadNet, MeshChat), and the people they know there know them by ONE
identity: a node number, a key, a name. That identity has to be theirs:
generated on their own XPRS device, kept with their profile, and the same
whichever bridge happens to carry them. Changing identity because a different bridge
heard you first is exactly what must never happen.

Today it is the opposite. A bridge presents a callsign on Meshtastic and
MeshCore with a key DERIVED from the callsign (firmware docs/lora.md §8 and
§9, XPRS.md 9.11.5): every bridge can compute it, which is how every bridge
can open a direct message to it and translate it, and which also means
anybody can. The person owns nothing.

Two parts:

- **Bridges, the page** (sections 1 to 3): where I hold my identities on each
  network, generate them, link the other nodes and addresses I run, and set
  the profile each network shows.
- **Carrying what a bridge cannot read** (sections 4 to 8): a direct message
  to my own identity is sealed to my key. A bridge does not open it. It hands
  it on as mail for me, the archivers hold and route it as they hold and route
  every message for somebody away, and my device opens it. Exactly how XPRS
  mail already works (archiver.md: "A sealed body protects the content. The
  envelope stays readable").

Bridges touches no radio setting, no LoRa channel, no station: those stay in
the Devices wapp.

## 1. My identities

The model is Meshtastic's own: installing the Meshtastic app on a phone makes
a private key on that phone, and that key encrypts what the phone sends out
through whatever gateway carries it. XPRS does the same.

- **Made on this device, automatically.** When a profile is made, and on the
  first start of a version with Bridges for profiles made before, the device
  generates its identity on each network that has a bridge: a Meshtastic node
  number and X25519 key pair, a MeshCore Ed25519 key pair. LXMF already has
  one (this install's Reticulum identity, docs/lxmf.md 1).
- **The private key stays on this device.** It is kept in the profile's
  encrypted storage on this device, used here to seal what is sent and open
  what arrives, and never given to anything else: not to a bridge, a
  station, or any LoRa equipment, which is somebody else's machine that may
  be passed by chance. No private key is ever shown or exported.
- **Renew, or bring an existing one.** Each identity can be renewed (a new
  key; the people who know me there see a new contact, so the page warns),
  or replaced by an identity the person already uses elsewhere, imported INTO
  this device, so they keep their contacts. Nothing goes the other way.
- **Each device its own, for now.** How profiles and these keys are kept in
  step across a person's devices is later work, not part of this plan.

| network | my identity | generated as |
|---|---|---|
| Meshtastic | a node number (`!a1b2c3d4`, written `MTA1B2C3D4`) and an X25519 key pair | a random node number (off 0..3 and the broadcast address) and a fresh key |
| MeshCore | an Ed25519 key pair; its address is the key (`MC` + its first four bytes) | a fresh key |
| LXMF | this install's Reticulum identity; the LXMF address follows from it | already made at install |

A radio I run with stock Meshtastic or MeshCore keeps its own identity; I
link it as one of my other nodes (section 2, part 2), and it never holds a
key of this device.

## 2. The Bridges page

The drawer (the three-line icon, top left) gets "Bridges", next to the
Archiver; it opens a full-size page with one card per network. Each network
page has the same parts:

1. **My identity**: node number or address, public key, the name shown
   there, and when this device made it. Renew (warns that the people who
   know me there will see a new contact) and Import an identity I already
   use; for LXMF, a QR code of the address for a Sideband user to scan. No
   private key is ever shown.
2. **My other nodes there**: nodes or addresses I run that are not my main
   identity (an older radio, a second Sideband), stated as mine (XPRS.md
   6.3.3, `idtype:meshtastic` / `meshcore` / `lxmf`), each with how far the
   statement travels (`scope:`).
3. **My profile there**: the name, from my XPRS profile by default, in each
   network's shape (Meshtastic long name `nick CALLSIGN` and short name;
   MeshCore advert name; LXMF display name); a switch "Use my XPRS profile
   name", and a field when it is off. The callsign always stays in the name:
   it is how other XPRS installs and bridges recognise me.
4. **How it is carried** (with part two): which bridges carried me lately
   and messages held for me. Until then the page says plainly that bridges
   still carry XPRS messages under the callsign's derived identity.

The profile editor keeps its generic "Other identities" list for the kinds
that are not a network here (e-mail, licences, Bluetooth, WLAN) and links to
Bridges for the three networks. Both edit the same list.

## 3. One implementation, the app and the server

Everything is core (`xprs_core`, plain Dart), which the app and the Linux
server both run (architecture.md §2a). The core holds the identities, opens
and seals the frames, publishes the statements and the adverts; each host
only shows it:

- the app: Flutter pages under `lib/bridges/`;
- the server, which has no screen: the owner's admin API every station
  already serves (`/api/admin`, `web_chat_api.dart`), `GET` with a `bridges`
  part and `POST {"action":"bridges.*"}`, for an owner of the station who administers it, and a Bridges section on the station's
  web admin page (one page everywhere, the logic in the page's JavaScript).

| piece | layer | learns of change by |
|---|---|---|
| keys: generate, renew, import INTO the device, keep; never exported | core `services/bridges/bridge_identities.dart` and `xprs_bridges.dart` (`bridges.zx`), in the profile's encrypted storage (the store secret, plan-encrypted-storage.md), never in preferences | the profile |
| the crypto of each network: Meshtastic DM (X25519, SHA-256, AES-CCM), MeshCore DM (Ed25519 to X25519, AES-128-ECB, HMAC), MeshCore advert signing, Reticulum identity file | core `services/bridges/` (`mt_crypto.dart`, `mc_crypto.dart`), checked byte for byte against the firmware's host-test vectors (`common/xprs_loracrypto`, `xprs_meshtastic`, `xprs_meshcore`) | nothing: pure functions |
| `XprsBridges`: state per network, the settings, the statements to publish | core `services/bridges/xprs_bridges.dart` | profile changes; mail opened (section 6) |
| the pages | app `lib/bridges/` | `XprsBridges.revision`, an `Observable<int>` |
| the same for the server | core admin API + the portal page | the owner's proven session |

Heavy crypto (a key exchange per message opened) runs off the UI isolate on
the existing crypto worker (performance.md §8.1), never per frame on main.

## 4. Who is MTA1B2C3D4: telling the network

A bridge, an archiver and my correspondents need to know that a node is mine
and what its public key is. That is a signed statement of mine, which
archivers already pass between themselves (`kind:identity`, archiver.md
"Between archivers"), so any archiver can answer it:

```
t:identity f:X1QZ3N ts:... idtype:meshtastic data:MTA1B2C3D4 sig:...
t:identity f:X1QZ3N ts:... idtype:mtkey data:<64 hex, the X25519 public key> sig:...
t:identity f:X1QZ3N ts:... idtype:meshcore data:MC5F0E1A22 sig:...
t:identity f:X1QZ3N ts:... idtype:mckey data:<64 hex, the Ed25519 public key> sig:...
```

`mtkey` and `mckey` are new KIND VALUES, which XPRS.md 6.3.3 allows ("each is
one line in this table, never a new key"); no new wire word. The names a
network shows (Meshtastic long and short name) come from the statement's
author's `nick:` and callsign, as today.

**MeshCore signs its adverts**, and a bridge does not hold my key. My device
therefore signs my advert itself (`mc_advert_build`'s format, its
timestamp inside the signature) and publishes it as a small file of mine,
`t:file tag:mcadvert`; a bridge fetches my newest one through
`XprsFileCatalog` (the newest by tag, archiver.md) and airs it unchanged. My
device signs a new one a day and whenever the name changes. **Meshtastic's
NodeInfo is not signed**: a bridge builds it from my statements, as it builds
one for a callsign today.

A bridge does not announce a node it hears on its own air within the hour:
that node is my own radio speaking for itself.

## 5. A message to my own identity: in through any bridge

```
Meshtastic user --DM sealed to MTA1B2C3D4--> P1 (a bridge)
P1: the node is stated by an XPRS person; it cannot open it, and does not try
P1 --mail d:MTA1B2C3D4, the frame by reference--> its archivers
archivers: MTA1B2C3D4 is X1QZ3N's; hold it for X1QZ3N, forward it toward
           where X1QZ3N was seen (the mailbox and the forwarder, unchanged)
X1QZ3N's device: catch-up brings it; opens it with my key; the chat shows a
           message from the Meshtastic user
```

- **Which DMs a bridge carries.** Only those to a node some XPRS person
  stated (section 4), never every DM between Meshtastic users. The bridge
  keeps the set of stated nodes it learned (bounded, newest first, from the
  identities it already admits); a node not in it is relayed on the air as
  today and nothing more.
- **What it hands on.** The frame exactly as heard (header and ciphertext)
  plus the sender's public key, which the recipient needs to open it and
  which only the bridge heard (the sender's NodeInfo). About 290 bytes: more
  than one packet, so it travels the way a small file in a message travels
  (architecture.md "How a file is shared in chat"): the bridge keeps the
  bytes, content-addressed, and sends

  ```
  t:message f:MT0C39F654 d:MTA1B2C3D4 ts:... file:<ref> size:290 name:<frame kind> zmid:<the Meshtastic packet id> via:X3P1
  ```

  unsigned (9.11.5), `zmid:` so that two bridges hearing one transmission
  compose one packet. `name:` says the file is a sealed frame of that
  network (one fixed name per network; the spec work of section 8 settles
  the exact form, with no new key). The bytes reach the archivers by the
  existing file lane, so the message does not depend on the bridge staying
  up.
- **The archivers** resolve `d:MT…` to the callsign that stated it (the
  people table, `XprsPeople`) and treat it as that callsign's mail: held,
  forwarded, released on a verified receipt, evicted by class (archiver.md).
  They never open it: they hold no key.
- **My device** knows `MTA1B2C3D4` as its own (like the `X3` mesh alias),
  fetches the frame, opens it, and hands the words to the receive door
  (`PacketGateway`) as a `t:message f:MT0C39F654`, so the chat wapp shows it
  as it shows any translated message today. A frame that does not open (not
  my key after all) is dropped and counted.
- **Duplicates.** The same DM heard by my own radio and by two bridges is one
  message: the Meshtastic packet id (`zmid:`) collapses them.

MeshCore is the same, with two differences:

- a MeshCore DM names its recipient by the FIRST BYTE of the key only, so a
  bridge hands on a DM whose byte matches any stated MeshCore node it knows,
  and each candidate's device tries it (the MAC says at once whether it is
  theirs; a mismatch is dropped silently);
- the sender's key is not in the frame either: the bridge adds the one from
  the advert it heard.

## 6. A message from my own identity: out through a bridge near them

My device seals the frame itself (my key, their key from their NodeInfo or
advert, which bridges now pass on as an unsigned `t:identity` of that node,
`idtype:mtkey`/`mckey`), and sends it as mail to the node:

```
t:message f:X1QZ3N d:MT0C39F654 ts:... file:<ref> name:<frame kind> sig:...
```

A bridge airs it only where that node is (9.11.5, "Only where the node is":
it heard the node on its own air), byte for byte, without reading it. A
bridge that never heard the node leaves it, as today.

## 7. Acknowledgements

Both networks acknowledge a direct message, and the acknowledgement is
computed by the recipient: Meshtastic's Routing ack comes from the
destination; MeshCore's checksum is over the message's plain text and the
author's key (`mc_ack_checksum`). A bridge cannot make either. My device
makes it when it opens the message and sends it back the way of section 6.

So the sender sees the delivery tick late, when I fetched it, not when a
bridge heard it, and their app may first show the message as not delivered
after its own retries. That is honest (nobody had read it yet) and it is
the price of the bridge not reading. To measure on the bench: what each
app shows meanwhile.

## 8. What changes where

| where | change |
|---|---|
| spec (`XPRS.md`) | 9.11.5: a bridge carries what it cannot read, as mail for the node's stated owner; keys of nodes cross as unsigned `t:identity` (`mtkey`, `mckey`); the frame's `name:`; 6.3.3: `mtkey`, `mckey`; 3.2: a node may be owned, not derived |
| core (app and server) | sections 1 to 7: keys, crypto, `XprsBridges`, statements and the signed advert, archivers resolving `d:MT…`/`d:MC…`, my device opening and sealing frames and making acks, the receive door |
| core, the Meshtastic MQTT listener | it hears what Meshtastic gateways upload; if they upload sealed DMs (to measure on the broker), it carries them as a bridge does, so a server is a bridge too |
| firmware (`mt_mesh.c`, `mc_mesh.c`) | the bridge half only: the set of stated nodes, wrapping a DM to one of them as mail with the sender's key, airing a sealed frame handed to it, NodeInfo from statements, the fetched MeshCore advert, staying quiet for a node heard on its own air |
| app | the Bridges pages; the profile editor's link |
| portal | the Bridges section of the admin page |

Callsign-derived identities keep working exactly as today for everybody who
does not choose their own.

## 9. Order and checks

Every core step is tested with the plain Dart test runner (no Flutter), so
the server gets it in the same commit as the app.

**Part one, now: the Bridges panel.**

1. Core: `BridgeKeys` (generate on this device, keep in the profile's
   encrypted storage, renew, import into this device); `XprsBridges` (state
   per network, the names from the profile with an override, a revision to
   listen to). Meshtastic node numbers and MeshCore `MC` names checked
   against the firmware's host-test vectors.
2. Core: the owner's admin API (`/api/admin`), the `bridges` state and
   `bridges.*` acts, so the server has the same.
3. App: the drawer entry, the Bridges page and the three network pages,
   "my other nodes" on the profile's existing identity list, the profile
   editor's link. Widget tests; the architecture guard clean.
4. LXMF name: the name the LXMF delivery announce carries comes from
   `XprsBridges` (`nick CALLSIGN` by default, or the override), agreed with
   the LXMF session, which owns that announce.
5. Desktop check: the Linux build with a realistic profile, every card and
   button clicked, screenshots.

**Part two, later: carrying what a bridge cannot read** (sections 4 to 8).
The spec text first; then the statements (`mtkey`, `mckey`, the signed
MeshCore advert), archivers resolving `d:MT…`/`d:MC…`, my device opening and
sealing frames and making acks, tested on the core's three-station bench;
then the firmware bridges; then a bench with real Meshtastic and MeshCore
apps and `bench_left_with_a_station.py`.

**Later still:**

- **One station airs, not every one in earshot.** When two LoRa stations
  near each other could both put my sealed message on the air, only one
  should: the others would spend the shared channel on a copy. The stations
  elect which one airs for whom (to be designed; the same question as
  9.11.5's "two gateways, one packet", but decided before airing rather than
  collapsed after).
- **My devices in step.** How a person's devices share a profile and these
  keys.

Coordination: the LXMF session owns docs/lxmf.md and the LXMF code; the
meshtastic session is told before any firmware step; the chat session
before the receive-door change.
