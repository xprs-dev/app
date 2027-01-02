# Torrents over Reticulum

A torrent client where **the unit of sharing is a folder, not a file**, the
tracker is the **Archive mesh** ([NOSTR.md](NOSTR.md)), the swarm is
**Reticulum**, and the "info hash" is a **public key** instead of a digest of the
contents.

Nothing here is a new network. The pieces already exist: mutable folders
(`lib/services/folders/`, [folders.md](folders.md)), the content-addressed file
layer and DHT (`lib/services/files/`), the Archive role and provider records
(NOSTR.md). The **Torrents wapp** (`apps/torrents`) is the torrent-client
face on top of them.

> **State as of 2026-07-15 (wapp v0.5.8).** The swarm, the `ntorrent1…` link, the
> **piece engine** (§8 step 2), the **listing** (§12, `data/meta.json` + artwork),
> the **on-disk download library** (§13), **search / browse by category** (§14)
> and the **favicon-style per-torrent icon** (§15) are **built and on-device
> validated**. **2026-08-30:** the piece engine is now what every
> content-addressed fetch actually runs — until then nothing called it. §16 is
> the path as it executes today, measured. The still-unbuilt piece is the **database-backed folder source**
> (§2). §9 tracks what is proven versus pending in detail. New here since the
> first draft: **§12–§15**, and in particular the folder/file structure that
> carries a torrent's metadata.

---

## 1. The one difference from BitTorrent

| BitTorrent | XPRS torrents |
|---|---|
| Info hash = SHA-1 of the metadata | **Folder id = an npub** (secp256k1 public key) |
| Changing a file changes the info hash → a new torrent | The npub **never changes**; the contents change under it |
| `.torrent` file / magnet link, distributed out of band | The **signed op-log** is fetched from the swarm itself |
| Tracker / DHT keyed by content | **Archives** keyed by the folder npub *and* by each file's sha256 |
| Anyone with the info hash can seed; nobody can update | Anyone with the npub can **read and seed**; only the **nsec holder** (and admins they signed in) can **publish an update** |

**The folder hash is not a hash of the folder.** It is the folder's public key.
The author holds the nsec; the npub is the address other people use to find the
folder *from that publisher*. That is what makes a torrent **updatable**: the
publisher adds a file, signs one more op, republishes — and every seeder and
downloader converges on the new state under the same address. No new magnet
link, no re-sharing, no dead torrent.

The **files** inside are still content-addressed exactly like BitTorrent: sha256
per file, verified on arrival, fetchable from anyone. Mutability lives in the
directory; immutability lives in the bytes. That split is the whole design.

```
   npub1folder…        ← the "info hash"; stable forever, key-derived
        │
        │  signed op-log (kind 1064 ops + kind 30564 keyset)
        ▼
   name → sha256 + size + metadata          ← the "torrent file", rebuildable
        │
        ├── file a → sha256 aaaa…  ← immutable, content-addressed
        ├── file b → sha256 bbbb…
        └── file c → sha256 cccc…
```

---

## 2. Where the bytes live: disk-backed vs database-backed

Two backends for the same folder abstraction. A torrent is one or the other, set
at creation time, and both look identical on the wire.

### Disk-backed — "share this directory"

The user picks a directory. The wapp scans it, hashes each file, and builds the
op-log from what it finds. The bytes stay where they are; the wapp owns no copy.
A rescan diffs the directory against the reduced state and emits add/rm ops for
what moved. This is `disk_folder.dart` / `disk_folder_manager.dart` today.

Right for: a media library, a photo directory, anything the user already
organises with a file manager and wants to keep organising that way.

### Database-backed — one zx store per shared folder

The folder has no directory. Its contents live in a zx store owned by the
Torrents wapp, **one database per shared folder**:

```
<profile>/torrents/<folderId>.zx
```

One file per folder is a deliberate performance decision, not tidiness. A single
shared database would put every torrent's blobs, every op, and every piece
bitmap in one write path, one page cache and one lock — and a
100 k-file archive would tax a 12-file folder. Separating them means: a torrent
is one file you can move, back up, delete or hand to another device wholesale;
a corrupt torrent cannot take the others with it; the page cache of the folder
you are actively downloading is not evicted by the one that is merely seeding;
and unpinning is `rm one.zx`, not a delete sweep.

Schema (per folder DB):

| Table | Holds |
|---|---|
| `meta` | folderId, share type, name, description, our role (owner / pinned / partial), created, last verified |
| `events` | the signed op-log: kind 1064 ops + kind 30564 keysets, raw, verifiable |
| `entries` | reduced state: `name → (sha256, size, ext, mtime, metadata)` — a materialised view of `events`, rebuildable at any time |
| `blobs` | `sha256 → bytes` (or `sha256 → external path`, for a disk-backed folder that pins only some files) |
| `pieces` | per-file piece bitmap: which 64 KiB chunks of a partially-downloaded file we hold, so a resume costs nothing |
| `peers` | providers last seen for this folder, with their node profile — a warm start that skips the first DHT resolve |

Right for: content that has no natural place in the filesystem (a feed of small
files, a message archive, a set of thousands of blobs), an Android device where
the SAF makes real directories painful, and any folder the user *pinned* rather
than authored.

**Blobs are shared where possible.** A file the device already holds in the
media archive (`media.zx`) or another folder is referenced by sha256 rather
than copied — a torrent DB stores the bytes only when it is the only holder on
this device.

---

## 3. Creating a torrent

1. **Generate the key.** `create` mints a secp256k1 keypair. The npub is the
   folder id and the shareable address; the nsec goes into the keystore
   (`folder_keystore.dart`) and **never leaves the device** — never into the DB
   that gets shared, never into a backup someone else can host. Copying the key
   file to another machine is handing over write authority, not "seeding".
2. **Choose the backend** — a directory on disk, or a new per-folder zx store.
3. **Hash the contents.** sha256 per file, on a background isolate. Big files are
   hashed in 64 KiB pieces and the piece hashes are kept, so a later
   partial/parallel download can verify a chunk without holding the whole file.
4. **Sign the op-log.** One `addFile` op per entry — `{name, x: sha256, ext,
   size}` — signed with the folder nsec, appended to `events`.
5. **Announce.** Publish a provider record under the **folder npub** *and* one
   under **each file sha256**, to the DHT and to the Archives we know
   (`publishKey`). Those two keys are what the tracker answers on: *who has this
   folder* and *who has this file*.
6. **Share the `ntorrent1…`.** Chat message, QR, copy button. It is the magnet
   link: the folder key plus a few swarm hints and the author, bech32-encoded
   under its own `ntorrent` prefix so any parser — the chat wapp, the OS, another
   client — knows on sight that this is a torrent folder and not a person. See
   §11. A bare `npub1…` is still accepted, it is just slower to cold-start.

**Updating** is step 4 and 5 again: add an op, republish. Every seeder that has
`autosync` on pulls the new op, fetches the new bytes, and starts seeding them.
The torrent never dies and never forks.

---

## 4. Downloading a torrent

The client is the ordinary torrent loop, with Reticulum in place of TCP and
Archives in place of a tracker.

1. **Resolve the folder.** Ask the **best Archive** (`bestArchiver()`, scored by
   interest match, capacity, hops, freshness) for the folder npub. It answers
   with a **list of holders**, and per holder — this is the part a bare peer list
   would be useless without — the node profile from NOSTR.md §"What an Archive
   actually answers": last-heard and its provenance (heard directly vs learned
   from another Archive), power source and uplink, capacity class, radios and
   listening schedule, coverage region.
2. **Pull the op-log**, reduce it, and show the user the file list *before*
   downloading a byte. This is the `.torrent` — except it was fetched from the
   swarm and it is signed, so a hostile holder cannot alter the listing.
3. **Rank the swarm.** The rule is the one from NOSTR.md and the user would call
   it fair: **an awake machine on mains and WiFi first; a battery phone on
   cellular last, and only if nothing else has it.** An Archive that volunteered
   is *supposed* to be the one that gets called — that is the reward for
   volunteering.
4. **Fetch in parallel, from many peers at once.** Per file: resolve the sha256
   (a separate DHT key, so a file present in several folders is served by all of
   their seeders), then split it into 64 KiB pieces and **request different
   pieces from different providers concurrently**, over independent RNS links —
   rarest-first across the swarm, with the per-peer request window sized by that
   peer's capacity class and measured throughput, not a fixed constant. A slow
   LoRa holder is given the tail; a fibre Archive is given the bulk. Pieces are
   verified against the piece hash on arrival and written into `pieces` +
   `blobs`, so a peer that stalls or lies is dropped and its outstanding pieces
   re-issued elsewhere. A dead provider is demoted in the DHT (`demoteProvider`)
   so the next caller does not repeat our mistake.
5. **Verify and complete.** Whole-file sha256 must match the op-log entry, or the
   file is discarded and refetched.
6. **Seed.** A completed download is republished as a provider record — for the
   folder and for each file we now hold. Downloading *is* joining the swarm; the
   default is on, and a device that only leeches is a setting the user had to
   change on purpose.

`partial_store.dart` already carries the resume machinery; the piece bitmap in
the per-folder DB is where it lands.

---

## 5. Pinning

**Pinning is the Archive decision, made per folder, by a user who saw a torrent
they care about.**

Pin a folder and the device: downloads everything under it, keeps it against
eviction (retention tier 0 — a pinned folder is never evicted for a stranger's
junk), follows the op-log so an update is fetched automatically, and — the
point — **reports itself to the Archives as a holder**, for the folder key and
for every file sha256 in it, republished every 30 min against the 45-min record
TTL.

That report is what makes pinning worth anything to anyone but the pinner: a
folder with five pins has five entries in every Archive's who-has map, and the
publisher's phone stops being the single point of failure it was the day the
folder was created. **A pin is a vote that the thing should survive.**

Pinning obeys the quotas that already exist:

- **Storage** — `HostQuota` / the Archive's disk ceiling. A pin that would blow
  the ceiling is refused loudly, not silently trimmed.
- **Bandwidth** — `ServeQuota`, identity-aware. My devices and people I follow
  are unmetered; strangers share a daily byte budget; a phone on cellular serves
  strangers **nothing** by default. Over budget, a node does not go dark: it
  answers *"not me, try one of these"* and hands back the other providers.
  Seeding is generosity, not a tax.

Unpin = drop the provider records, delete `<folderId>.zx` (or forget the
disk path). One file, one delete.

---

## 6. What the Archives answer

Two questions, two keys, one mechanism — the existing DHT + provider-record
layer, which stores **pointers only, never content**.

| Question | Key | Answer |
|---|---|---|
| *Who has this folder?* | the folder **npub** (32 bytes) | signed provider records + node profiles |
| *Who has this file?* | the file **sha256** (first 16 bytes) | the same, across every folder containing it |

A `ProviderRecord` is ~176 B, Ed25519-signed by the provider, TTL 45 min,
republished at 30 — so a seeder that goes away leaves the tracker by itself, with
nobody to garbage-collect it and nobody to bribe to stay in. Archives sync their
maps with each other (fast, wired, spares the phones), and they anchor the DHT.
An Archive that dies costs the swarm a directory, not an archive.

**An Archive never sends file bytes.** It says *these N devices have it*, and it
says enough about each of them that the client can choose well.

---

## 7. The wapp

`apps/torrents`, id `tools.xprs.torrents`. Like every wapp, the code lives in
the `xprs-dev/apps` repo; aurora is the engine (see the HAL rule: no
torrent-specific logic in `lib/` — it belongs in the wapp's C + GeoUI, on top of
generic host HALs).

| Screen | Shows |
|---|---|
| **Torrents** | ONE navigable list (no Downloaded/Mine tabs) over the download-folder tree (§13): the organizing subfolders, then the torrents filed at that level. Each row: its icon (§15), name (the listing title, else the folder name), category, our state (mine · pinned · following), files, size. An **All / Mine** filter and **New folder**. Tap a torrent → its Info screen; tap a folder → go in; the app-bar back arrow goes up |
| **Info** (per torrent) | the listing hero (§12) — banner, cover, category + tags, description, a horizontal gallery — then a compact file browser with a **Browse** to the full-screen file view. **Move to folder** files it under a subfolder; **Edit listing** (owner) edits the metadata. The app-bar title is the torrent's own name |
| **Search** | a full panel: text search over title / description / tags, **browse by category** (only non-empty categories), a **sort** toggle (seeders · recently updated · size). Tap a category to list it, a result to open it. Backed by the generic `hal_folder_search` |
| **Add** (＋) | Open a link (paste an `ntorrent1…`) · Share a folder (turn a disk directory into a torrent) |
| **Settings** | the **download folder** (where downloads land as real files; §13) + change it; pin-what-I-download; rescan interval; what this device is holding |

HAL, all generic (the HAL rule — no torrent logic in `lib/`): `hal.folder_*`
(`create/list/edit/browse/stats/remove/opendir/add_disk/rescan/download/autosync/
owned/subs`), plus the ones added for the work above —
`folder_media` (listing artwork as media tokens), `folder_search`,
`folder_download_root` / `folder_set_download_root`, `folder_library`,
`folder_mkdir`, `folder_move`, `folder_set_media`, `folder_meta_get/set`. Still
missing and still generic: a **swarm/peer-status** read so the wapp can render
who is serving us, and the **database-backed folder source** alongside the disk
one.

---

## 8. Build order

1. **Database-backed folder source** — the per-folder zx store, `FolderSource`
   interface with disk and DB implementations behind it. Everything else already
   works against the folder abstraction.
2. **The piece engine** — the actual torrent, and the only genuinely new
   networking. Four parts, and the first three are what separate a swarm from a
   download queue:
   - **Signed piece hashes.** The `addFile` op carries a merkle root (or the
     piece-hash list) over the file's 64 KiB pieces, signed by the folder key.
     Without it a piece from a stranger is only verifiable *after* the whole file
     lands — one hostile holder wastes the entire transfer. With it, every piece
     is verifiable in isolation, which is what makes fetching from strangers in
     parallel safe at all.
   - **Partial holders seed.** The provider record advertises a **piece bitfield**
     ("folder npub, file sha, pieces 0–412 of 900"), not just whole files. A
     leecher uploads what it already has, exactly like BitTorrent. Without this a
     50-peer swarm has one uploader — the publisher — and the design's whole
     redundancy claim is false while the download is in flight, which is the only
     time it matters.
   - **Endgame mode.** For the last few outstanding pieces, request each from
     *every* peer that has it and cancel on first arrival. Otherwise a download
     sits at 98 % behind one slow LoRa holder.
   - Then the ordinary loop: multi-provider concurrent requests, rarest-first,
     per-peer window sized by capacity + measured throughput, verify per piece,
     drop and re-issue from a liar, `demoteProvider` a dead one.
3. **Swarm view** — expose the resolved holders + their profiles to the wapp; the
   Archive already returns them, nothing renders them.
4. **Pin as a first-class state** — the report loop, the quota checks, the
   retention pin.
5. **The wapp UI** — the five screens above.
6. **Live validation on different networks.** Same-LAN is a false positive: the
   RNS "via lan" shortcut is not the path a real swarm takes. Phone on cellular,
   desktop on wired, ≥3 seeders, one of them killed mid-download to prove the
   client re-issues its pieces elsewhere.

## 9. Honest state of the ground it stands on

### Device-validated, two phones, two networks (2026-07-14)

The test that matters, because same-LAN takes the RNS "via lan" shortcut and is a
false positive. **C61 on home WiFi (`192.168.178.0/24`), TANK2 on a phone hotspot
(`172.20.10.0/28`)** — mutually unreachable at IP level, so every packet crossed a
public hub.

1. **C61 published**: a directory of 3 files (incl. a subfolder) became a torrent —
   sha256 per file, signed op-log, key minted. Its hashes matched the ones computed
   on the host, byte for byte.
2. **C61 pinned it** → provider record announced.
3. **TANK2 opened the `ntorrent1…` link cold** — never having seen the folder. It
   decoded to the right key, and the **signed op-log arrived over the mesh in ~36 s**:
   3 files, the folder name, and the owner npub (C61's).
4. **TANK2 pinned it** → all 3 files downloaded. Its content-addressed store holds
   bytes hashing to **exactly** the publisher's three sha256s.
5. **The swarm answered on both sides**: TANK2 sees C61 (2 hops, solar+satellite,
   LoRa radio); C61 sees TANK2 (2 hops, WiFi). Each holder arrives with its physical
   profile, which is the whole point of §6.

The publisher's phone is no longer the only copy — which is what a pin is for.

- **The wapp itself** (`apps/torrents`, id `tools.xprs.torrents`): **built**,
  and well past the original five screens — see §7 for the current UI (one
  navigable library list, the Info screen, Search, the download-folder setting).
  It autostarts in the background (aurora's `_defaultAutostartWappIds`), because a
  seeder that only serves while its page is open is not a seeder.
- **The piece engine (§8 step 2): built.** Signed piece hashes on the `addFile`
  op, a HAVE bitfield so partial holders seed, rarest-first with endgame, per-piece
  verify. At **parity with reference RNS 1.3.5** on this machine, both directions,
  45 MB sha-exact; LINK MTU discovery brought throughput to path-limited (RTT), not
  code-limited. Cross-network folder pull (C61↔TANK2) validated end to end.
- **The listing (§12), the on-disk download library (§13), search/browse (§14) and
  the per-torrent favicon-style icon (§15): built and on-device validated** (TANK2,
  v0.5.8).
- **`ntorrent1…`** (§11): **built and unit-tested** (`lib/services/folders/ntorrent.dart`,
  `test/ntorrent_test.dart`) — round-trip, hints, author, a bare npub still
  opening a folder, and a mangled link failing closed rather than resolving
  somewhere else.
- **The three new host HALs** — `folder_link`, `folder_swarm`, `folder_pin`:
  **built**. `folderSwarm` answers from a cached snapshot and refreshes the DHT
  resolve in the background (60s TTL, misses cached), ranked by the NOSTR.md
  rule: mains + a fat uplink first, a battery phone on cellular last.
- **The database-backed folder source (§2) is NOT built.** Today a torrent is
  disk-backed; the per-folder zx store is item 1 of the build order.
- Mutable folders, the op-log, the reducer, the capability boundaries: **built and
  tested**.
- The DHT, provider records, Archive selection, node profiles, quotas: **built**,
  and the DHT is live-validated across networks.
- File transfer over RNS: **at parity with reference RNS** both for a
  single-provider fetch and, now, the **piece engine's multi-provider path**.
- The device-to-device folder-byte path in [folders.md](folders.md) §6 is
  exercised by the cross-network torrent test above — a torrent between two phones
  on different networks lists AND transfers.

---

## 10. Parity with a normal client

Everything above describes a swarm. A *client* is what a user compares against
qBittorrent, and the difference is mostly this list. Items marked **engine** are
in §8 step 2 and are not optional — without them the swarm is a download queue
with extra steps.

### Swarm behaviour

| Item | Why it matters here |
|---|---|
| **Signed piece hashes** (engine) | verify a piece from a stranger without the whole file |
| **Partial holders seed** (engine) | a leecher uploads what it has; otherwise the publisher is the only source for the entire life of the download |
| **Endgame mode** (engine) | duplicate-request the last pieces, cancel on first arrival |
| **Choking / fairness** | the quotas answer *how much* we give strangers, never *which* stranger. A swarm of pure leechers is currently stable and useless. Rank requesters by what they served **us**, keep one **optimistic-unchoke** slot so a newcomer with nothing can still bootstrap. This is tit-for-tat, and it is the only thing that makes seeding rational rather than charitable |
| **Availability** | the minimum number of copies of the rarest piece across the swarm. Shown per torrent, because `0.7` means *this folder is dying and nobody has told you* |
| **PEX** | peers gossip their peer lists, so a swarm survives every Archive being unreachable |
| **LSD** | LAN broadcast peer discovery — the LAN bus already exists; a co-located peer should never need the mesh |
| **Web seed (BEP-19)** | **Blossom is already this.** A content-addressed HTTPS blob is a web seed; use it as the fallback tier when the swarm is cold, subject to the Reticulum-first rule (mesh first, internet only on timeout, switchable off) |
| **Private swarm** | a flag that suppresses PEX/DHT gossip: the folder is discoverable only through the Archives the owner named. Pairs with `private` share type |
| **Ban list** | drop a peer that serves bad pieces, persistently, per torrent |

### Client behaviour

| Item | Notes |
|---|---|
| **Pause / resume / stop / recheck** | force-recheck rehashes local data against the signed hashes and refetches what is wrong — bit-rot, a killed write, a half-flushed DB |
| **Queue** | max N active torrents, max N downloading, start order; the rest queued, not all thrashing one radio |
| **Selective download + priorities** | deselect a file, high/normal/low, and **sequential mode** so mp4player can play while the tail is still arriving |
| **Speed limits** | global and per-torrent, up and down, plus **alternative limits on a schedule**. Half of this exists in `ServeQuota` (daily byte budget, zero-on-cellular); it needs rate limits, not just totals |
| **Seed goals** | stop at ratio X, or after N days; otherwise seed forever. A pin overrides — a pinned folder seeds regardless of ratio, because the pin *is* the goal |
| **Stats** | up/down rate, ETA, ratio, total up/down, and a peer count that distinguishes **complete holders from partial** (a "seeder" that has 3 % is not a seeder) |
| **Storage** | incomplete-dir vs completed-dir, move storage, "delete torrent" vs "delete torrent **and** data", and a real disk-full path that pauses rather than corrupts |
| **Watch folder / auto-add** | drop an npub in a list (or a file in a directory) and it downloads |
| **Labels** | categories, filters, sort. Free, and the difference between 6 torrents and 600 |
| **Deep links** | `xprs://torrent/<npub>` (and a bare `npub1…`) handled as a magnet link from chat, QR, or the OS |
| **Creation params** | piece size, exclude patterns, follow-symlinks, file ordering |

### Deliberately absent

- **Port forwarding / NAT traversal / UPnP** — Reticulum's problem, already solved.
- **Protocol encryption / obfuscation** — every RNS link is encrypted; there is no
  plaintext mode to hide.
- **IP blocklists** — there are no IPs. A ban is by pubkey.
- **Trackers as infrastructure** — no announce URLs, nothing to seize, nothing to
  pay for. Archives self-nominate and expire on their own.

---

## 11. The link: `ntorrent1…`

The magnet link. A NIP-19-style TLV bech32 string with its own human-readable
prefix, so a link parser knows what it is holding **before** it knows anything
about the network.

```
ntorrent1qqsrq…               ← paste anywhere: chat, QR, a note, the clipboard
xprs://torrent/ntorrent1qqsrq…   ← the OS deep link
```

### Why not just the npub

A bare public key is 32 bytes and nothing else, and that costs three things:

- **No swarm hints.** A cold receiver would have to walk the DHT to find *anyone*
  holding the folder. The sharer already knows several holders — the link is the
  free place to say so. Every other NOSTR pointer solved exactly this:
  `nprofile` = npub + relay hints, `nevent` = id + hints, `naddr` = kind:pubkey:d
  + hints. Same problem, same shape.
- **Ambiguity.** `npub1…` means *a person* everywhere else in this app. Reusing it
  for a folder forces the chat wapp, the profile panel and the deep-link handler
  to guess what a key is for. A distinct prefix resolves that in the parser, not
  in the semantics.
- **No author.** The folder key is minted per folder — it is *not* the publisher's
  identity key. Without the author npub in the link, "published by X" cannot be
  shown, and X's kind-0 cannot be fetched, until after a full resolve.

### Encoding

HRP `ntorrent`, bech32, NIP-19 TLV body:

| T | V | |
|---|---|---|
| `0` special | 32-byte **folder pubkey** | required, exactly one |
| `1` hint | 16-byte **RNS destination hash** of a known provider or Archive | repeatable, 0..n |
| `2` author | 32-byte **npub of the publisher** | optional |
| `3` kind | uint32 | optional; reserved, so a later pointer variant needs no new HRP |

A cold client tries the `1` hints **before** the DHT walk, and falls back to the
walk when they are stale — which they will be, because a hint is a snapshot and
the swarm moves.

### What the link can and cannot do to you

Hints and the author are **unsigned**. That is fine, and it is the same trust
model as an `nprofile` relay hint: a hostile sharer can make you dial a peer that
turns out not to have the folder — costing one failed link — but they **cannot**
alter the listing, because the op-log is signed by the folder key, and the folder
key is TLV `0` of the very link they handed you. The worst case is a wasted
round-trip.

**The folder name is deliberately not in the link.** An unsigned name in a
shareable string is a phishing surface ("Ubuntu ISOs"), and the real, signed name
arrives with the op-log a second later. Until it does, the UI shows the truncated
key — never a name it cannot prove.

### Parsing rules

- `ntorrent1…` → folder pointer. Hints and author used as given.
- `npub1…` → still accepted as a folder pointer with **zero hints and no author**.
  It works; it is just the slow cold start. This keeps every link ever shared
  before this section valid.
- `xprs://torrent/<ntorrent|npub>` → the same, from the OS.
- An `ntorrent` with an unknown TLV type is **not** an error: unknown types are
  skipped, so the encoding can grow without breaking old clients.

---

## 12. The listing: metadata as files in `data/`

A bare torrent is a list of file names. You cannot tell a film from a game from a
book without downloading it, and there is nothing to look at. The **listing** is
what a torrent site would call the page: a title, a description, one category, a
few tags, and artwork. Two rules shape all of it, and they are the whole idea:

1. **The metadata lives INSIDE the folder, as ordinary files.** It is scanned,
   hashed, published and re-seeded exactly like the content, so a description can
   never be separated from the thing it describes.
2. **A human can write it** with a text editor and a file manager. Drop a
   `meta.json` and a `cover.jpg` into the folder, rescan, and the listing appears.
   That is what "it is just a folder" buys.

### The shape on disk

Everything the listing needs sits in a `data/` subdirectory. Fixed names, so a
client knows what a file is without being told:

```
<the shared folder>/
  data/
    meta.json         the authored listing (below)
    favicon.png       the icon — the row/list icon, and a website tab icon (§15)
    cover.jpg|png     poster / box art (portrait-ish)
    banner.jpg|png    wide header image
    trailer.webm      optional short clip
    media1.png        gallery, media1..media10, in order
    media2.jpg
    media3.webm       a gallery item may be a still or a short clip
  <the actual shared content, e.g. movie.bin>
```

**It must be `data/`, not `.data/`.** The scanner skips every path segment
starting with `.` — that is how the master key file `.folder.json` stays
unshared — so a dot-prefixed directory would never be published at all.

The client treats `data/` as chrome: it is hidden from the top of the file
browser (there is nothing there the viewer chose to download), while still
travelling with the torrent.

### `data/meta.json`

```json
{
  "title":   "Big Buck Bunny",                  // ≤ 50 chars
  "desc":    "A giant but gentle rabbit …",     // ≤ 200 chars
  "cat":     "film",                             // exactly one, from the fixed list
  "tags":    ["1080p", "animation", "open"],     // ≤ 10, free-form
  "adult":   false,                              // +18 is a FLAG, not a category
  "icon":    "favicon.png",                      // optional; = <link rel="icon">
  "cover":   "cover.jpg",                        // optional; names are relative to data/
  "banner":  "banner.jpg",                       // optional
  "trailer": "trailer.webm",                     // optional
  "gallery": ["media1.png", "media3.webm"]       // optional, ≤ 10, ordered
}
```

Model: `lib/services/folders/folder_meta.dart` (`FolderMeta`). Every field is
**untrusted input** — it comes from a stranger's folder — so `parse()` clamps
every limit and never throws, and every media reference is a bare file name
inside `data/` (no path, no `..`, no absolute path, no dot-leading): the security
boundary of the whole feature. Unknown keys are preserved on rewrite, so a newer
publisher's field is not destroyed by an older client.

**Categories** (`cat`, exactly one, mandatory), modelled on what torrent sites
actually list: `film` · `series` · `anime` · `documentary` · `music` ·
`audiobook` · `book` · `comic` · `manga` · `magazine` · `game` · `software` ·
`course` · `podcast` · `photo` · `dataset` · `other`. Anything else falls back to
`other`. **`+18` is a separate boolean (`adult`)**, not a category — an adult film
is still a film, and a content filter must work across every category rather than
hoping the publisher chose an `+18` bucket.

**Media caps.** Each media file (cover, banner, trailer, icon, each gallery item)
is capped at **30 MB**. `data/` is what a browsing client pulls *before* it
decides to download the torrent, so the artwork has to stay cheap.

### meta.json is the truth; the op-log is a mirror

`data/meta.json` is the authored source. On every rescan, `disk_folder_manager`'s
`_syncListing` reads it and, if the reduced state differs, emits **one signed
`setMeta` op** (title, desc, cat, tags, adult) into the op-log — the same op-log
that already carries `addFile`. A human edits JSON; the network sees signed
metadata. Two consequences:

- A stranger reading the `ntorrent1…` link sees the **title, category and tags
  without downloading a byte** — the op-log arrives before any content.
- The **artwork** (cover/banner/gallery/icon) is not mirrored into the op-log —
  it does not need to be. Each is a published file, resolved by its fixed name to
  its sha256 and fetched on demand (it is small). So even a torrent you have not
  downloaded shows its cover and icon: the host copies the disk bytes into the
  content-addressed archive on demand, or fetches them from the swarm, and hands
  the UI a media token (`file:<sha>.<ext>`). See `folderMediaTokens` /
  `folderIconToken` in `rns_service.dart`.

Rescanning an unchanged listing publishes nothing (the `setMeta` is emitted only
on a real difference; the timestamp is strictly-later to avoid a same-second tie).
Covered by `test/folder_listing_sync_test.dart` and `test/folder_meta_test.dart`.

---

## 13. The download library: real files, organized

Downloaded torrents are **real files on disk** under a **download folder** the
user picks (default `<external storage>/XPRS/Torrents`), indexed
content-addressed and served straight from those files — the same
`DiskFolderSource` that backs owned folders, with **no second copy** in the
archive. So a download is browsable in a file manager, survives an uninstall, and
an existing folder from a previous install is re-adopted by pointing the setting
at it.

- **Owned vs downloaded on disk.** An owned folder carries its master key in
  `.folder.json`. A downloaded folder is keyless: a `.torrent.json` sidecar
  records its `folderId` (no key — it is read-only here). `adoptRoot()` walks the
  download root and re-adopts both.
- **Materialize on pin.** Pinning a torrent creates its directory under the root
  and writes its files there as they arrive (`addDownloaded` /
  `writeDownloadedFile`). An un-pinned download stays archive-only until pinned.
- **Organizing subfolders.** Plain directories under the root group torrents. The
  Torrents screen navigates that tree: subfolders first, then the torrents filed
  at that level. "New folder" is `mkdir`; "Move to folder" is `mv` of a torrent's
  directory (keeping its identity). A torrent that lives outside the root still
  shows, ungrouped, at the top level, so nothing is ever hidden.
- **One list, two filters.** No Downloaded/Mine tabs — a single list with an
  **All / Mine** toggle (Mine = folders this device created).

Generic host HALs, no torrent logic in the engine: `folder_download_root` /
`folder_set_download_root`, `folder_library`, `folder_mkdir`, `folder_move`.
`DiskFolderManager` + `test/folder_library_test.dart`. The unbuilt
database-backed source (§2) would slot in beside this as a second `FolderSource`.

---

## 14. Search and browse

A torrent list is only useful if you can find things in it. The **Search** panel
(generic host `folder_search`) searches the listings this node knows — owned and
subscribed — by **title / description / tags**, optionally restricted to one
**category**, sorted by **seeders**, **recently updated**, or **size**. It also
returns the categories that actually have listings (with counts), so the category
browser hides empty buckets. Everything is resolvable from the op-log, so a
torrent that is only a listing (not downloaded) is fully searchable.

This is per-node today (what this device knows). Search ACROSS the network is the
next layer: the Archives already answer "who has this folder"; a category/keyword
query over their listing mirror is a natural extension and wants its own design.

---

## 15. The per-torrent icon (a favicon)

A torrent can carry a small square **icon**, shown next to it in the list. It is
deliberately shaped as a **web favicon**, so a torrent can one day be served as
its own website with no rework:

- `meta.json` `"icon"` names the file = `<link rel="icon" href="…">`; when absent
  the well-known `data/favicon.*` / `data/icon.*` is used = the `/favicon.ico`
  convention. `svg` and `ico` are accepted alongside the raster formats.
- Resolved to a media token even for a torrent not downloaded (the icon is a
  small published file); shown as the list row's avatar. Others keep a generated
  key-sigil.
- Setting it (Edit listing → Icon) writes `data/favicon.<ext>` and records it in
  the listing.

The plan for hosting torrents as their own websites — where this same file is the
browser-tab icon and `data/index.html` is the site root — is
[torrents-as-websites.md](torrents-as-websites.md). Not implemented; the icon was
designed to fit it.

---

## Related plans

- **[torrent-import.md](torrent-import.md)** — download an ordinary internet
  BitTorrent and convert it into an ntorrent re-shared on Reticulum (download-only;
  reuses `TorrentService` + `folderAddFromDisk`). Not built.
- **[torrents-as-websites.md](torrents-as-websites.md)** — serve a torrent folder
  as its own website (the favicon-style icon is the first built piece). Not built.

---

## 16. How a download runs today (2026-08-30)

Everything above describes what the engine *is*. This section is what happens,
in order, when a station wants bytes it knows only by sha256 — the update
service given a hash by the xprs.dev feed, a folder browse given one by a
signed entry. It is written from the code paths and from a bench run, and it
records the one fact the rest of the document did not: **until 2026-08-30 the
piece engine had no callers in either repository.** It was built and served
on both ends, and every by-sha fetch took the whole-file resource path from
one provider. That path is the one that stalled.

### 16.1 Publishing: what a holder advertises

`DiskFolderManager` (`lib/services/folders/disk_folder_manager.dart`) is the
one place a file on disk becomes a swarm member. On every sync of a hosted
directory it:

1. cuts each file into pieces — `pieceSizeForFile(size)`: 64 KiB under 4 MB,
   256 KiB under 64 MB, 1 MiB above — and hashes each piece
   (`pieceHashesOfFile`);
2. stores the packed list (`packPieceHashes`: 32 bytes per piece, nothing
   else) in the content archive as a blob of its own, and **advertises that
   blob's sha256 in the DHT** too, so a downloader can find the list;
3. writes the file into the folder's signed op-log with `ps` (piece size) and
   `ph` (the list's sha256) — `FileEntry.hasPieces`;
4. advertises the file: a DHT provider record keyed on the file's sha256,
   **carrying `manifestHash = ph`**. That last field is the 2026-08-30 change.
   The record used to be published without it, which is why a bare-sha fetcher
   could never reach step 16.3.

Records are best-effort (10 s each, `_advertise`) and republished by
`republishAll` on the ~30-minute TTL cycle, with the manifest hash. A record
is pruned from the resolver's local store when its holder fails to serve
(`demoteProvider`), so a holder that stalled once is not asked again until it
republishes.

An always-on archive is a holder like any other: `UpdateMirrorService` fetches
each release artifact from xprs.dev, verifies size and sha256 against the
feed, and drops the file into a hosted directory. From there it is step 1.

### 16.2 The one door: `fetchContentAddressed`

Every by-sha read in the app ends in
`RnsService.fetchContentAddressed(sha, {ext, fromCallsign, timeout, size})`
(`rns_service.dart`). In order:

1. **Local.** `CompositeFileSource.read` — the media archive and every hosted
   disk folder. A copy we hold is instant, and content-addressed means
   identical.
2. **Named sender.** If the caller named a station (`fromCallsign`), a direct
   fetch from it.
3. **The swarm — `dhtResolveFetch(sha, size:)`:**
   1. `dht.resolve(sha)` → the provider records, ourselves excluded;
   2. if **`size` is known** and **any record carries a `manifestHash`**:
      fetch the piece list (a few KB, whole-file, from the first holder that
      answers, 45 s); `unpackPieceHashes`; refuse it unless its length equals
      `pieceCountFor(size, pieceSizeForFile(size))` — the same deterministic
      rule the publisher used, so no piece size travels on the wire;
   3. `FileTransferNode.fetchFilePieces(...)`: up to four holders opened in
      parallel, `GET_HAVE` for each holder's bitfield, rarest-first
      assignment, one holder per piece until the endgame, every piece hashed
      against the signed list on arrival, a holder whose piece fails its hash
      dropped for the rest of the transfer, and the whole file hashed once
      more at the end;
   4. **unknown size, no list, or a swarm that could not finish** →
      `resolveAndFetch`, the whole-file resource path from one provider, which
      is what every fetch did before.
4. **Verify, archive, re-seed.** `_archiveAndReseed`: sha checked by the
   transfer, the bytes stored, and this station published as a provider —
   downloading is joining the swarm.

`size` is the whole reason the swarm is reachable by bare sha: the piece size
is a function of it. Callers that know it pass it — the updater from its feed
entry, a folder browse from the op-log entry. Callers that do not are exactly
as they were.

### 16.3 The update path, end to end

`UpdateService.download` tries three lanes, each bounded so a lane that will
not answer costs seconds, not the transfer's hour:

| lane | asked when | bound |
|---|---|---|
| mesh, `cmd:file` on the advert channel + bulk lane | our BLE radio is on **and** the station declared `link:ble` within 3 min | 30 s for a `202`, else the next station |
| Reticulum, by sha | a DHT probe (20 s) names at least one other holder, or our own mirror holds it | deadline sized to the artifact: 5 min floor, 20 kB/s above it |
| https, xprs.dev | always, last | the system download manager |

`GET /api/files/providers?sha=<64 hex>` answers the question the design turns
on — *who holds this?* — as `{mirror, providers}`, without starting a download.

### 16.4 Measured

Desktop (X16JK8, LAN, no Bluetooth) fetching a 35 MB artifact that only the
C61 phone held, same bench, same hour:

```
whole-file resource path:  seg 3/34, parts 1019/1021, stalled 5 min, timed out
piece swarm, one holder:   0 -> 100 % in ~4.9 min, ~120 kB/s, steady, sha verified
```

The whole-file stall is real and unexplained: the receiver re-requested the
two missing parts on every tick and the sender never answered. It is now the
fallback rather than the path, and it needs its own reproduction with logs on
both ends.

The flat five-minute deadline the updater used expired **seconds after** that
fetch completed; a 57 MB APK at the same rate would have been cut off at 85 %.
Hence the size-aware deadline in 16.3.

### 16.5 Still open, stated plainly

- **Throughput is one link's worth.** ~120 kB/s is a single holder;
  `maxPeers` is 4 and the per-peer window is fixed, not sized by capacity or
  measured throughput as §4 step 4 describes. It scales with holders, not yet
  with links.
- **Partial holders do not seed** during a transfer: `GET_HAVE` answers a
  bitfield, but nothing publishes a provider record for a file that is
  half-fetched. §8's second property is served on the wire and unused.
- **A record without a manifest hash** — every file advertised before
  2026-08-30, until its holder republishes — still takes the whole-file path.
- **The `resolveAndFetch` whole-file stall** (16.4) is unfixed.

## 17. Without the hub in the middle: direct lanes (2026-12-27)

A download between two devices behind home routers went byte for byte through
a public hub. Now the hub introduces them and steps aside:

1. The downloader opens its file link through the hub, as before, and pieces
   start to come.
2. For a file of 1 MiB or more, on a path of more than one hop, it offers a
   direct lane over that link: `0x08` + a signal of at most 431 bytes. The
   holder answers `0x88` + its own (empty: no). An older holder answers
   nothing, and nothing changes.
3. Both sides open a WebRTC data channel (ICE, DTLS, SCTP, all Dart, in the
   isolate `rns-direct`; file bytes themselves in `rns-files`, performance.md
   8.58). It is one more Reticulum interface, of the rank of
   a Wi-Fi Direct pipe (4), and the holder announces its files destination
   on it.
4. That announce makes the lane the path. Links already open to this holder
   finish the piece they are on and open again over the lane. Pieces go from
   the network to the disk as they always did; nothing collects in memory.
5. The lane closes after two minutes without traffic, or when a link on it
   goes silent; the path is forgotten and the hub is used again. A holder
   that could not be reached is offered a lane again after ten minutes.
   The file link stays open until its answer is here, also when the file is
   finished before (a small one on a fast way), so the next file has the lane.

What crosses the lane is what its two ends say themselves; announces of
others and path questions are dropped (`directLaneCarries`). It is trusted no
more than a hub: Reticulum encrypts and signs end to end.

Which address a router shows to the outside a device asks our own hub (STUN,
UDP 3478, `stun_server_io.dart` in the core, started by the server). No
company's server is asked. The two devices learn each other's IP address,
which is why there is a switch: Settings > Network > Direct connections.

Not covered: two devices behind routers that give every destination another
port (some mobile networks). They stay on the hub; there is no relay (TURN),
because that is what the hub already is.

A device with two networks at once (cable and Wi-Fi, Wi-Fi and mobile) uses
the one on which the check of the other side came in, and goes on checking
until one of its own checks is answered: until 2026-12-28 one such lane in three was tried
on the network that did not reach the other device (`file_plane_test.dart`
runs over all networks of the machine it is on).

## 18. Playing what is not here yet (2026-12-28)

**Play now** on a film or a song of a torrent plays it while it downloads.

- The core opens a small HTTP server on 127.0.0.1 (`torrent_play_io.dart`,
  its own isolate `torrent-play`), with a random secret in the address, and
  answers `Range:`. A range that is not here yet waits for its pieces.
- Where the player reads is where the download goes on: `PieceOrder.sequential`
  from there, moved with every jump. The end of a film is asked first when the
  player asks for it, so a file with its index at the end starts as well.
- The host shows it: `CoreHost.play` opens a page with the player of the
  system (Android `HwVideo.kt`), or hands the address to the system
  (desktop). The wapp only asks (`op: play`).

On Android the drawing surface is given to the player once the size of the
picture is known. Set before, the decoder kept the first surface (1 by 1)
when `setSize` replaced it, and a film had sound and no picture.

## 19. Finding a torrent quickly (2026-12-28)

`X6ABCD` alone took a device just started 170 to 300 seconds, or was not found
at all. Four causes, each measured:

| what happened | now |
|---|---|
| the sharer said "I have it" two seconds before there was a path to its archive; the second time, when there was one, was held back as "just said" | said again to an archive that could not be reached the first time (`XprsServedCollection.saidAlready`) |
| the question where it is left with no path too, and was put again 20 s later | put again the moment the archive can be reached (`peerLearned`) |
| the archive named the holder and nothing else. The key of the torrent and the address of the holder were asked for after that, behind other questions to the same archive; and `kind:identity only:X6…` was answered "not here" although it was | the archive sends the `t:identity` packets it keeps of the torrent and of its holders with the answer |
| the list was asked of one station after another, 15 s and more for each that did not answer | the next one is asked after 2 s of silence (12 s for the index of an archive) |

A device that has not chosen an archive asks hub1 (`X3N5K5`).

When the archive has no key to give, the holder is asked next: it has it.

A phone in the home network of a server could not reach the devices behind the
hub of that server at all, for as long as the server passed their announces on
over the LAN: the phone took each of them for a neighbour on the LAN and sent
there, with nobody to pass it on (`_maybeUpgradePath` in `rns_transport.dart`;
messages were lost the same way). Only a device heard directly is a neighbour.

And the address of a holder is asked for before those nobody waits for: a
phone always has a long line of such questions, one leaves every 0.6 s and 20
a minute, and the only source of a film was asked for 26 s after the tap
(`RnsTransport.requestPath(force:)`, set by `pathTo` and `awaitReachable`).

Two more, found with a phone:

- A phone asks as its device (`X3…`), and a sharer that knew the device only
  from its station announce refused its own answer: no address to write to. A
  device with messages of its own is written to at the address its key gives
  (`RnsService._writesByLxmf`).
- A key heard before is used at once (`catalogNow`). The callsign is made from
  it, but only from four of its characters: that a key fits a callsign does not
  prove that it is the one meant. Only the whole address does (§21).

### How much a device gives

What is offered as a torrent made on this device is not limited, on mains power
or battery, as long as serving is allowed at all (never on mobile data unless
the owner allows it): `ServeQuota.onPurpose`. The daily budgets (512 MB for
strangers, 1 GB in all, without limit on mains power) are for what a device
keeps for others and passes on by the way.

The isolate `rns-files` had made itself a second limit, the default one, so
from 2026-12-28 02:00 to 08:30 every device stopped after 512 MB until it was
started again. Only a torrent of 1 GB showed it. A node whose host decides gets
`ServeQuota.none()`.

## 20. In a terminal (2026-12-28, the wapp since 2026-12-29)

`xprs torrents` is the Torrents wapp in a terminal: no login, no program with a
window, and everything stays on this computer, in a folder the person chooses once.

```
torrents> find field day
torrents> get 1
torrents> ls
  1  Boat trip/    94 MB  whole, shared
  2  Field day/   1.2 GB  12%  6.1 MB/s
torrents> cd 2
```

`help` lists the commands. Each works in one line too, for scripts
(`xprs torrents pause 2`), and ends with an error when it did not work.

| | |
|---|---|
| to have | `find`, `get`, `pause`, `resume`, `open`, `play`, `keep`, `updates`, `remove`, `folder` |
| of your own | `share`, `add`, `refresh`, `address`, `copies` |
| who may see it | `share --private`, `private on`, `people`, `invite`, `uninvite` |
| for others | `host 10 GB`, `allow X1ABCD 5 GB`, `keep 2 on X3ABCD` |

The shorter ones from before stay:

```
xprs find WORDS             torrents and files with these words
xprs files ADDRESS          what is in it
xprs get ADDRESS            all of it, into a folder of its name here
xprs get ADDRESS Films      one folder of it, or one file
xprs get ADDRESS --to DIR   somewhere else
xprs get ADDRESS --keep     and go on sharing it
xprs share FOLDER           share a folder of this computer
xprs torrents stop          ends what runs in the background
xprs torrents start on      starts it with the computer
```

`xprs-server torrents` is the same at a machine that runs a station: the torrents of whoever
types it, in their own data folder, beside the service and never in it. Where `xprs` is
installed too, both have the same keeper and the same list.

ADDRESS is what the app copies (§21); the short name (`X6ABCD/FILMS`) is read too.

**One program has the torrents: the keeper** (`terminal/client/torrent_keeper_io.dart`).
The first command starts it, the others talk to it over a socket that only this person
can open (`<data dir>-command/keeper.sock`), so two commands never write one store. It
goes on after the terminal is closed until the downloads are whole, or as long as
something is kept or shared, and ends two minutes after nothing is left to do.
`XprsTorrentStation` is the station in it: it takes what it was asked for and nothing for
others, keeps no public rooms, holds no archive and passes nothing on. Its log is
`keeper.log` beside the socket.

**The network may go.** A hub that dropped is dialled again after some seconds, then after
twice as long each time, and every five minutes after that, while something is on its way,
kept or shared (`HubRedial.then`). Until 2026-12-30 only a command dialled: a download whose
network went for a minute stood still until somebody typed something.

**With the computer** (`TorrentStart`). `start on` writes a service of the person
(`~/.config/systemd/user/xprs-torrents.service`) and lets it run before they log in, where the
system allows that; in Termux a script of Termux:Boot. `start off` takes back what `start on`
did, and nothing that was so before.

**One list with the window (2026-12-30, Linux).** While the program with the window is open,
it is joined with the keeper over the same socket (`TorrentTwin`, `TorrentWindowLink`): each
shows the torrents of the other beside its own, and pause, go on, remove, look into, open
and invite work from either. Each keeps its own store and key, so a private torrent stays
with the program that was let in. A file both want is loaded by the window; the keeper
waits and takes it from the disk. When the window closes or is killed the keeper goes on
with its own, and `ls` says how many torrents of the window are not listed. The window
starts the keeper when the command has torrents.

**A file shown or played** (`TorrentPrograms`). The keeper has no screen, so it asks the
command at the terminal, which starts a program of the person. A film is played while it loads,
from an address on this computer that only that program is told. Kinds of files that start
something instead of showing it are not opened.

**A private torrent** is one that only the people let in may see. Their computer asks at the
door of whoever shares it (`CollectionDoor`), signed by its own key: `invite` therefore takes
the callsign of a person for their phone, and that of a computer for its `xprs`, which `allow`
and a refused `get` show. Its files come through that door too (`TorrentDownload.door`): in
order, from there alone, going on after a break. No archive is asked for them, nobody is told
that they are here, and this computer gives them to nobody. An address does not say that a
torrent is private, so its holder's door is asked when nobody gave the list openly for 6 s.

**Room for others.** `host` takes files of the torrents in the list for others, as the app does
(12.9.2); off unless asked for. `allow` lets somebody have torrents of theirs kept whole here
(`XprsKeepFor`); they ask with `keep 2 on X3ABCD`, or in the app. Either keeps the keeper
running.

**The folder** (`TorrentDownloads.root`, `place`, `moveAll`). A file that lies there
already with the right hash is taken, not loaded. A file renamed in the torrent is renamed
here, one that is in it twice is here under both names (a hard link, a copy where the disk
has none). `folder DIR` asks before it moves what is here. A chosen folder that is missing,
because a disk was taken out, is never made again: the downloads say so and wait.

**At a station.** `cd torrents` in a session of `xprs` opens the torrents of the person's own
computer; `cd ..` and `exit` lead back to the station. The program says at login which wapps
it shows itself (`XPRS_OWN`, an SSH environment variable), the station asks for one
(`xprs-own`, an SSH channel request) and hears when the person is back
(`SshSession.shown`, `SshClientAsk.own`). It learns nothing else, and what it writes meanwhile
is shown afterwards. With any other SSH client the station has the same wapp to look with
(`TorrentWindow`, `torrent_window_io.dart`): find, and into the public torrents whose list it
keeps. `get` there says what to type at home.

**On a phone** (TANK2, Android 14, ARM 64, the files of the Termux package started from
the shell of the phone, 2026-12-29): find, get, pause, resume, keep, remove and a move of
the folder in the middle of a download work, in both directions, every file identical.
194 MB came at 1.3 to 2.3 MB/s. Sharing one torrent takes 29% of one core there and 5% on
n5: nearly all of it is reading what the public hubs send. What that day showed to be wrong:

| what | now |
|---|---|
| a download that was stopped went on after 26 to 66 s, with its source online: the first question left before there was a network, and the path to the source stood in a line behind those asked for in advance, so its link was tried without one | the question waits for the network (`TorrentTracker.whenUp`), the path of a file somebody waits for is asked first (`FileTransferNode.requestPathNow`): 3 to 5 s |
| each small file of a folder asked the archives, and everybody who has gone | whoever gave the last file is asked first, the archives when that one has not answered after 2 s |
| 100% and a speed while the whole file was checked | checking |
| a keeper that could not open its socket ended without a word | the command says why |
| the keeper kept the public rooms like the app and handed them to whoever asked | it keeps none |

The wapp is a file as everywhere: `collections.wapp` beside the program, or a newer one in
`<data dir>-command/wapps`. It runs in a process of its own (`packages/wapp_host`). What is
left to do is in [plan-torrents-terminal.md](plan-torrents-terminal.md).

## 21. The address of a torrent (2026-12-28)

```
X6PS3S9NMR9PQFSMTGNSRMWFQTQAA2KP9XCVLFCWLPCYYV78GUVVHQ93Z8VS                 a torrent
X6PS3S9NMR9PQFSMTGNSRMWFQTQAA2KP9XCVLFCWLPCYYV78GUVVHQ93Z8VS/PHOTOS          a folder in it
X6PS3S9NMR9PQFSMTGNSRMWFQTQAA2KP9XCVLFCWLPCYYV78GUVVHQ93Z8VS/FILMS/BOAT-MP4  a file in it
X6PS3S9NMR9PQFSMTGNSRMWFQTQAA2KP9XCVLFCWLPCYYV78GUVVHQ93Z8VS-<64 hex>        one exact content
```

`X6` and the 58 characters that follow `npub1` in the npub of the torrent. It
says at a glance what it is, belongs to no domain and no protocol, and stands
in any text. It is never written as a link of a website (owner, 2026-12-28).
One place makes and reads it: `collection_ref.dart`, `torrentAddressOf` and
`parseTorrentRef`.

- **Why the whole key.** The short name (`X6PS3S`) holds four characters of it:
  one key in a million makes the same one, and a computer finds such a key in
  minutes. The short name is for reading, in a list or a headline.
- **What it proves.** Everything in a torrent is signed with its key: the list,
  its versions, who holds it. A device that follows an address takes no other
  key for it (`CollectionFollow.pinned`). When a second key goes by the same
  short name, the app and the command say so and ask for the address.
- **A mistyped one is none.** The last six characters are the check digits of
  the npub.
- **A folder or a file** is its place in the torrent, as it is now: the owner
  can change what is there. With the SHA-256 it is one content for ever, from
  whoever has it.
- **Nothing secret is in an address** (owner, 2026-12-28). Whoever asks for a
  private torrent signs the question with their own key, so its holder knows
  who it is and looks at the list. Not on it: nothing is given, and the owner
  sees the callsign under Access requests. Invitation links with a secret
  existed until this day and are gone; old ones open nothing.
- Small letters are the same address. An `nsec` is never part of one.

## 22. Finding torrents (2026-12-28)

> **Since 2026-12-29** an `X6` has three archives like an `X1`. They alone keep the
> zx index of its files; a search finds out from the directory every large archive
> has whom to ask, and asks those. Followers host the files, and devices the person
> named whose owners agreed. Found by words, by the hash of a file and by what a
> picture looks like. Where this section says that every archive collects the
> lists of all torrents, it describes what was replaced.
> [plan-three-archives.md](plan-three-archives.md).

An archive keeps the words of the names and paths of the public torrents whose
lists it reads (`torrent_search_io.dart`, `index/torrent_words.zx`, on a thread
of its own) and answers `GET /api/xprs/torrents?q=WORDS&n=30` with addresses.
The Torrents app ("Find torrents") and `xprs find` ask up to four archives and
their own index at once and show each answer as it comes. Every word has to be
there, the last one may be cut short; names of torrents come before files. A
private torrent is in no index.

## 23. What a test between real networks found (2026-12-28)

Five machines of GitHub (Virginia, Toronto, California) fetched a folder of 16
files, 257 MB, from a desktop at home. All of them had every file, identical,
after 172 to 216 seconds. The four that ran at the same time took 30 to 53% of
the bytes from each other, over direct lanes; the fifth came later, when the
others were gone, and had it all from home.

What these runs showed to be wrong:

| what | why it stayed hidden | now |
|---|---|---|
| a torrent announced while the hub was away was announced to nobody for a day | the announcement was written down as said | archives are asked whether they know it, and it is said again until one does |
| an archive that knew no holder named other archives, and they were taken for holders | at home the holder is known already | names count as holders only with the size beside them (XPRS.md 12.9.2); the others are asked once |
| `429 busy` was taken for "nobody has the key" | one torrent with few holders never asks enough | asked again after 2, 4, 8, 16 and 30 s |
| one address the system refuses ended the whole direct lane | a refused address needs a VPN, a firewall or a missing route | the socket is opened again at the same port, without that address |
| the answer to an offered lane was waited for 20 s, then nobody offered again for ten minutes | on a line that is not busy it takes a fraction of a second | 40 s, and once more after 30 s |
| a small file asked its holders one after another, each that had gone for a quarter of a minute | a fresh torrent has one holder | four are asked at once, the first to answer gives it |
| `xprs get` named itself a holder and left | one machine leaves few traces | only a device that stays (`share`, `--keep`, the app) says that it has a torrent |

With these repairs, except the last three, the same five machines, now in Washington,
Iowa, California and Virginia, were given the address of the folder as the app
copies it. All files arrived identical, in 195 to 410 seconds. Two of them had
205 and 222 of the 224 MB of the two large files directly from the desktop at
home. A third had 82 MB
directly from another machine. Two had everything over the hub: one behind a
router that gives every partner another port, one whose offer was not answered
in time (the last line above).

From a phone (TANK2, build 401845, on Wi-Fi at home) three machines fetched
61 MB. Two had it in 84 and 102 seconds, directly from the phone and from each
other. The third, behind a router that lets no direct lane through, had a third
of it after 280 seconds over the hub.

A private torrent is asked for at the door alone, also when its holder has
first to be found.

## 24. What people send to a torrent (2027-01-01)

Step 1 of [plan-torrents-together.md](plan-torrents-together.md).

```
torrents> send 2 ~/talk.mp4        offers a file to the torrent of somebody else
torrents> sent                     what became of it
torrents> requests 1               what was sent to a torrent of yours
torrents> accept 1 2               takes the second one
torrents> reject 1 1
```

- **Nothing is copied to send it.** The file is read from where it lies on the device of
  the sender , until the torrent has it or it is rejected.
- **An accepted file is a download like any other** (`accept`, `_take`): in pieces, to the
  disk, going on after a break and a restart. It arrives in a hidden folder, goes to
  `<torrents>/<name> (received)/` and is listed by reference. Before, it was read whole
  into memory and packed into the list that every follower downloads in full. A torrent
  with such files in its list goes on working. A name that is taken gets a number; a file
  that is in the torrent already is not fetched.
- **The owner may be away** (`TorrentLog`, `torrent_log.zx`). The archives a torrent names
  keep what was sent to it until it is decided, and hand it out with the answer to
  `cmd:history only:<X6>`: to the devices the torrent names and to its moderators, checked
  by the signature of the question. A sender is told what became of their own. Nobody else
  hears that something waits. 200 wait at most, three a day from one person.
- **The torrent says what it decided**, signed by its key, to its archives and to the
  sender, so the lists of all moderators agree.

Bench: `st/s6.sh` of the torrents session, four programs in a network of their own. A
sender offers 40 MB and a text while the owner is off; 4 s after the owner is back both
wait there, 8 s after the yes the file is in the torrent, and a new reader has it with the
same hash.

## 25. A torrent that several people build (2027-01-01)

Steps 2 to 5 of [plan-torrents-together.md](plan-torrents-together.md); XPRS.md 10.11 says
how it goes over the air. Everything here is the core's (`services/collections/`); the
Torrents wapp shows it.

```
torrents> moderator 2 X1ABCD       changes everything, decides, names contributors
torrents> contributor 2 X1ABCD     adds files, and changes what they added
torrents> sending on               everybody may send files; a new torrent starts closed
Field days> add ~/Evening          a file or a folder, as owner, moderator, contributor
Field days> move 3 to Videos/      delete 3, changes, undo 2
Field days> requests               accept 1, accept 1 files 2,3 to Videos, reject 1 REASON
Field days> people                 who works on it; stop X1ABCD takes nothing more from them
torrents> pack 2                   its files in ZX archives; unpack 2, cleanup 2
torrents> export 2 ~/Stick         the whole torrent as one file; import ~/Stick/talks.zx
```

**One change, one way.** Adding a folder, sending it for approval, renaming, describing and
taking back are all a `TorrentChange`: steps with the hash that was there before, in a small
zx archive, announced by a signed `t:file` with `tag:collection`. `changeTorrent` of the
shelf makes it, whoever the person is.

**The same code puts it in everywhere** (`TorrentFold`). The device with the key folds the
changes that count into the signed list; everybody else folds them into a working copy
(`TorrentChanges`, `<torrents>/.shown/`), which is what screens, searches and downloads
read through `TorrentChanges.shown(path)`. So no screen knows about changes, and what a
reader sees before the owner wakes is what the owner signs afterwards
(`torrent_fold_test.dart`, "the same changes come to the same list"). The working copy is
not signed and never leaves the device.

**Who counts** is decided by each device from the signed acts (`TorrentLog.roleAt`): the
role at the time of the change, checked against the key in the grant. A callsign is four
characters of a key, so a key that makes the same callsign is soon found; it is not taken.

**The archives keep the changes** beside the list and hand them out with who has a role to
everybody who asks (`kind:moderate`), and what waits only to the devices of the torrent and
its moderators. `freshen` asks when somebody opens a torrent, before a change is refused for
want of a role, and never on a clock.

**What a moderator renamed stays renamed.** The folder of the owner keeps its names; the
shelf remembers what each is called in the torrent (`collectionRename`), and the next look
at the folder goes by that.

**What the owner does in the folder is in the history** (2027-01-02, Torrents 0.13.2): one
entry for each look that changed something, however many versions it took, with the files
added, updated and removed (`TorrentFold.noteFolder`, written in the version that lists
them). What the owner does, there and in the app, is listed as "Owner" and not by callsign,
because a torrent does not publish who owns it. It can be undone while it only added files,
at most 2000 and not the first ones of the torrent: an earlier content and a file deleted
from the folder are not on the device any more. Folders synchronized before 0.13.2 have no
entries. Titles and descriptions written by the owner are not listed, on purpose
(2027-01-02).

**Files in ZX archives** (`TorrentVault`): named by their hash, 2 GB for each archive,
packed in groups of 64 MB with at most 48 MB for the library, paused on battery. Reading,
giving to others and playing go straight out of the archive. Originals are never deleted; a
file that was downloaded only to be packed is, after its hash was compared. The content a
file had before is kept until `cleanup`.

**As one file:** the same archive with the signed list in it (`list.zx`). Opening it checks
the signatures of the list as those of one from the network, and each file against it.

**A private torrent** (`torrent_private_io.dart`, step 6) has no archive that knows it. Its
people meet at the doors of the owner and of its moderators: over a link, signed, and only
who is on the list of members is answered. A member hears there who has which role and what
changed, gives what they changed, and reads the list and the files when the owner sleeps.
The members are in the signed list (`xprs_members`), so a moderator lets in exactly those the
owner let in. Nothing of it is kept or told on an open lane (`TorrentLog.secret`), and the
content of a change is not given by its hash either. Somebody who was let into one folder
only hears of no changes, which could name files of other folders. The price of having no
archive: while neither the owner nor a moderator is reachable, nothing new is seen.

**Between two real phones** (2027-01-02, one of them behind a repeater that lost 10 to 30
percent of its packets) four faults of the door showed that no bench on one machine had:
an address of an earlier installation was asked for ever (`StationWays`); a list whose first
reading broke off was never read again (`_listOwed`); "not here", which a private torrent
says to anybody asking in the open, ended the try (`CollectionDoor._wake`); and a path that
led nowhere was kept (`stationPathFailed`). A door nobody opened is tried again after 1, 2, 4
and 8 minutes. Measured then: the newest list after 5 s, a change of the owner seen after 6 s,
a file added by a moderator at the owner after 33 s.

**Removing a torrent kept in ZX** extracts first what lies nowhere else, or deletes it with
the archives when the person says so (`leaveArchives`).

**Two old faults of the terminal** showed with a folder of 120 files and more: looking up a
name walked the list again for each row, which used up what a module may compute, and then
the command waited for ever. Lookups go on from the last row now, and whoever waits is told
when a module breaks off (`module_child.dart`, `failed`).

**A fault of step 1 found on the way:** the clean-up at the start of the app deletes
archives in the torrents folder that nothing names, and the log of roles and of what was
sent was one of them. It was lost at every start.
