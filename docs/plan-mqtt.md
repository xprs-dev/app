# Plan: XPRS through Meshtastic's MQTT gateways

Status: investigation, 2026-12-14. Nothing built yet.

## The goal

A person walks down a street with no internet. Their XPRS device (a T-Deck,
or a phone over Bluetooth to a P1-Pro) sends a message. A stock Meshtastic
node that somebody else runs, with an MQTT uplink, hears it and puts it on
Meshtastic's broker. An XPRS listener on the broker (a Linux server, or a
phone on Wi-Fi and mains) takes it off, checks it and hands it to Reticulum,
and it reaches its recipient on another continent.

There are thousands of such gateways (3,666 seen on the EU broker in one
minute, below), run by other people. Our own stations cannot give an XPRS
user that reach. Those gateways can, if our packet is shaped the way they
upload.

**XPRS to XPRS over the internet is not what this adds.** A station of ours
with internet already carries XPRS over Reticulum (architecture.md §4,
XPRS.md 12.12). This adds an uplink where the only internet in radio range
is somebody else's Meshtastic node.

## What a stock gateway uploads (firmware `src/mqtt/MQTT.cpp`, master, read 2026-12-14)

`MQTT::onSend` decides, in this order:

1. A packet that came from MQTT (`via_mqtt`) never goes back up.
2. Some channel must have `uplink_enabled`.
3. A packet the gateway could decode, from another node, without the "OK to
   MQTT" bit (`Data.bitfield` bit 0), is dropped. The exception is a broker
   on a private IP address. Our bridge already sets and honours this bit
   (`mt_mesh.c`).
4. On the default server, `RANGE_TEST_APP` and `DETECTION_SENSOR_APP` are
   dropped. Nothing else is filtered in the firmware.
5. The channel needs `uplink_enabled`. PKI packets skip this check.
6. With `encryption_enabled` off, which is the default, only a packet the
   gateway **decoded** is uploaded. A packet it could not decode, PKI DMs to
   other nodes included, is never uploaded.

The header comment says it outright: a packet on a channel the gateway has no
key for cannot be forwarded to the cloud, because there is no channel name to
put in the topic.

**What this means for us.** Our XPRS frames today ride channel `XPRS` (hash
0x09) on private port 0x158 (lora.md §8). No stock gateway has that channel,
so **none of them uploads a single XPRS frame today**. A frame a default
gateway uploads must be on its primary channel, LongFast with the default
key, decodable, with the OK-to-MQTT bit set.

## What the public broker passes on

From Meshtastic's announcement (effective 2024-07-15) and its docs, for
channels on the default key:

- **A port allow-list**, applied "at the network level": NodeInfo, Text,
  Text compressed, Position, Telemetry, MapReport, Routing. Our private port
  0x158 is not on it.
- **A zero-hop policy for downlink.** A packet from the broker goes only to
  the downlinking gateway's direct neighbours.
- **Position precision limited** to 10-16 bits.

Private brokers, and channels with their own keys, have none of these
limits.

**So the only form that both a default gateway uploads and the public broker
passes on is a text message on LongFast.** To keep it off every screen, it is
a text message **addressed to one node** (a DM on the channel key). Stock
nodes relay it like any DM, and no Meshtastic app shows it: the recipient is
not them. In the one-minute sample below, the broker did pass a decoded
unicast text packet.

## Measured: the public broker's EU feed (2026-12-14, `msh/EU_868/#`, 60 s, read-only, public login)

| | |
|---|---|
| messages | about 12,000-12,800 a minute |
| volume | 125-138 MB an hour (about 3 GB a day) |
| gateways seen | 3,042-3,666 |
| `2/e/LongFast` | about half of all messages |
| unique packets in `2/e/` | 2,202 a minute, each arriving **4.9 times** (once per gateway that heard it) |
| unicast | about 14% |

A listener for one region therefore downloads about 60-70 MB an hour just to
see LongFast, around 1.5 GB a day. The broker cannot filter by destination:
topics carry the channel and the gateway, not the `to`. But `to` is in clear
in every envelope, so a listener throws away 99.9% of packets without
decrypting them.

The broker deduplicates nothing. Every gateway publishes its own copy, and
subscribers dedupe by packet id. XPRS already does this twice over: the
Meshtastic id we air is derived from the XPRS packet's hash, and XPRS drops
any packet whose id it has seen (XPRS.md 5).

## The design

### 1. The MQTT copy (firmware: T-Deck, Heltec, P1-Pro)

When a station holds a packet that is allowed on the internet and has no
internet path, it airs **one extra Meshtastic frame**:

| field | value |
|---|---|
| channel | LongFast, default key (the primary channel every stock node and gateway has) |
| port | `TEXT_MESSAGE_APP` (1): the XPRS wire is UTF-8 text with no binary framing (XPRS.md 2) |
| `to` | the **XPRS inbox node**: one node number derived like our callsign nodes, from `sha256("XPRS/mqtt")` |
| `from`, `id` | as for every XPRS frame: the sender's node, and the id derived from the packet hash, so every copy of one packet is one packet to every filter |
| bitfield | OK to MQTT |
| `want_ack` | no (nobody would answer it) |
| `hop_limit` | 2 (a gateway within two relays) |
| payload | the XPRS wire, at most 233 bytes. A longer wire is not sent this way: no fragments on a text port |

**When.** All four must hold:

- The packet's scope allows the internet: a direct message, the Global room,
  a command or result, a receipt. **Never the Regional or Local room**,
  never beacons or presence (XPRS.md 9.11; this is the same rule that
  already marks our Regional broadcasts "not OK to MQTT").
- The station has heard no XPRS path to the internet recently (no station
  with an uplink in `hears`), so the normal route would only wait.
- It is our own words, or a person's who handed it over on Bluetooth or the
  LAN. Not other stations' traffic heard on LoRa.
- There is budget left (below).

**How much.** One copy per packet, aired once, no retry of its own. The
sender's XPRS courier already repeats on silence, and a receipt stops it. A
cap of six MQTT copies an hour per station, charged to the same duty ledger
as everything else on LoRa.

### 2. The listener (core: the server edition first, then phones)

A new bearer in `../core`, because it moves bytes between devices
(architecture.md §3, rule 1):

- An MQTT 3.1.1 client subscribed to `msh/<region>/2/e/LongFast/+`, one
  region per configured entry. Reading is the protocol's own socket; its one
  timer is MQTT's keepalive, at 60 s or more. No polling.
- For each envelope: drop it unless `to` is the XPRS inbox node (clear
  header, no decryption). Decrypt the rest with the default key, take the
  text as an XPRS wire, and hand it to `PacketGateway` like every other
  bearer (`one-receive-door`).
- **Trust comes from XPRS, not from MQTT.** MQTT authenticates nothing (the
  envelope's own comment asks who sent it). Every XPRS packet is signed by
  its author, so a forged or altered one fails verification at the door, and
  a replay is a seen id.
- Bearer `mqtt`, class internet, for scope purposes. Counters on
  `/api/status`: envelopes seen, for the inbox, injected, bad signature,
  duplicate, and the gateway ids that carried them.

**Who runs it.**

- **Linux servers, by default, when they have an uplink.** Few people run
  one, and few are needed: one listener per region is enough, and every
  additional one adds only duplicates, which dedupe.
- **Phones, only on the archiver gate**: `CapacityProfile.unlimited`, mains
  plus Wi-Fi, the same gate that promotes a phone to a Reticulum transport
  node (architecture.md §4). Never on mobile data: 60-70 MB an hour is not a
  background task for a phone.
- An owner can turn it off, or pick regions.

**What a listener keeps (the owner, 2026-12-14).** Almost all of the feed
(125-138 MB an hour on EU) is other people's traffic, and a listener keeps
none of it:

- **Not stored, not logged, not forwarded:** every envelope that is not for
  the XPRS inbox is read off the socket and dropped. The only memory is the
  last 512 packet ids, for the duplicate filter. No archive of the feed.
- **XPRS packets** (to the inbox) go to the receive door and live by the
  ordinary XPRS rules from there.
- **Later, to help Meshtastic neighbours:** a packet addressed to a
  Meshtastic node that our stations hear on LoRa near us (an `MT…` node in
  the heard table at the lower reach, not anybody's node anywhere) may be
  kept, **for one day at most**, so a station near that node can air it.
  Nothing else from the feed is held, and nothing is kept past the day.

### 3. The way back

The broker route is one-way in practice.

- **The public broker's downlink is a broadcast.** Every gateway in the
  region with downlink enabled airs every packet on the channel, zero-hop.
  One reply to one walker would be aired by every downlinking gateway in the
  region. **We do not publish to the public broker.**
- **Replies and receipts come back the ordinary way:** when the device next
  meets an XPRS station with internet, through the archivers that hold its
  mail (store-and-forward.md 5). The sender's courier sees no receipt for a
  while, and that is the honest state of the route.
- A private broker that a community runs for itself can do better, with its
  own downlink rules. That is a later question.

### 4. What pure Meshtastic nodes and people see

| who | effect |
|---|---|
| a stock node in radio range | one DM-shaped frame to relay, at most six an hour per XPRS station, and only where XPRS has no internet of its own. Its user sees nothing |
| a stock gateway | one more decoded packet to upload, shaped exactly like a user's DM |
| the public broker | a handful of packets an hour against 2,200 unique a minute in the EU |
| community dashboards (MeshView, MeshMonitor, maps) | these decode default-key traffic, and may list the frames as text sent to the inbox node. A sealed XPRS DM shows only its header fields, the same as on the air |
| Meshtastic users on LongFast | nothing in their chat; it is not addressed to them |

The one real cost is the dashboard line. A **registered port number** would
remove it: Meshtastic assigns port numbers to projects that ask, and the
broker's allow-list is theirs to extend. With our own port there is no text
line anywhere, and no question about whose traffic it is. Asking the
Meshtastic project for one, and for its place on the allow-list, is the good
neighbour's route.

## Layers and rules (architecture.md)

| piece | layer | learns of change by |
|---|---|---|
| the MQTT copy, when and how much | firmware (`common/xprs_meshtastic`, the station's policy) | the packet arriving to be sent; `hears` for the uplink test |
| the MQTT client and its filter | core, a bearer (`../core`) | the socket's data events; MQTT keepalive only |
| verify, dedupe, route | core, the existing receive door | unchanged |
| the switch and region list | server config, the app's Settings | the owner's change |

No new XPRS wire words. The wire is unchanged; only its Meshtastic envelope
differs.

## Order of work

1. **Decide the port.** Decided 2026-12-14: text DMs to the inbox node
   first; asking Meshtastic for a registered port is weighed after the
   bench shows how it works.
2. **The listener on n5**, read-only on the public broker. It runs and
   counts with no firmware change, and is tested by feeding it recorded
   envelopes.
3. **The MQTT copy in the firmware**, with host tests for the frame, the
   scope gate, the uplink test and the budget.
4. **The bench without the public broker.** A stock Meshtastic node with
   Wi-Fi (a Heltec back on stock firmware) as the gateway, pointed at our
   own broker on n5. Then field T-Deck → stock gateway → our broker →
   listener → Reticulum → a phone elsewhere, with the receipt coming back
   the ordinary way.
5. **One packet over the public broker**, once the owner agrees.
6. **Phones as listeners**, on the archiver gate.
7. **Meshtastic neighbours**: keep, for one day, packets from the feed
   addressed to Meshtastic nodes our stations hear nearby, and air them
   there (see "What a listener keeps").

## Open questions

- How many of our real packets fit 233 bytes? Sealed DMs are the longest.
  Measure from the archive before step 3.
- Whether the broker's allow-list inspects anything beyond the port. A
  decoded unicast text did pass in the sample, but one packet is not a rule.
- The hop limit: two is a guess. A listener learns which gateways carried
  which station (the envelope's `gateway_id`, the packet's `rx_snr`), and
  could tell the station later.

## Sources

- Meshtastic firmware `src/mqtt/MQTT.cpp` and `MQTT.h`, protobufs `mqtt.proto` (master, 2026-12-14)
- https://meshtastic.org/docs/configuration/module/mqtt/
- https://meshtastic.org/docs/software/integrations/mqtt/
- https://x.com/TheMeshtastic/status/1811082966283735317 (the public server changes, 2024-07-15)
- https://www.notebookcheck.net/Enhancements-coming-soon-to-Meshtastic-s-public-server.862237.0.html
- https://iowamesh.net/blog/2025/03/28/ok-to-mqtt-why-we-need-it/
