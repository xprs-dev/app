# Archives

**Archives are the pillars of XPRS.** They keep communication store-and-forward
in a truly decentralized way: a message reaches somebody who was away, a post is
read by somebody who was not listening, a group is found by somebody who never
heard it announced, and a file is fetched after its author switched off. Each of
those is kept by an archive and by nothing else. No archive is required, any
station can be one, each is chosen by the stations that use it, and everything
it holds is signed by somebody else. The network survives losing any of them
and trusts none of them.

`spec/XPRS.md` section 12 is normative. This file is the map: what the role is,
the rules every implementation must keep, where each part lives in the code, and
what is still missing. (Older code comments cite "36.x"; that is section 12
before the spec was renumbered, and 36.N is 12.N.)

## The rule that comes before every feature

> **Anything a person looks for that this device did not hear itself is asked
> of the archives.**

Search, a stranger's posts, a group's history, where to reach a callsign, who
holds a file: each of these goes to the archives the station chose plus the
always-on archives it knows. The answer follows `code:404 m:try` redirects and
the XDIR directory, and what comes back is kept. The heard table (stations in
earshot in the last hour) is the *neighbourhood*. It is never the answer to a
question about the network. Building a finder on what one device heard is the
mistake this file exists to prevent (spec 12, 12.9.6).

> **An answer only one machine can give is not an answer of the network.**
> Whatever is asked of the archives must still be answered with n5 switched
> off (architecture.md §1a).

**Decided on 2026-12-29, not built yet:** three archives besides the device
instead of two, copies that are compared, stand-ins for n5, the file index of
an `X6` at its own archives only, and devices that agree to take the data of a
person. Each part below says what is decided and what the code does today.
[plan-three-archives.md](plan-three-archives.md) has the steps, the tests and
the proposed changes to the specification, which still says two.

## What an archive is (spec 12)

- **One role, every device (12, 12.0).** A pocket phone keeps its operator's own
  words and those of the callsigns they follow, and announces nothing. A powered
  station keeps everything it hears and announces `serve:archive`. An always-on
  internet machine does the same with bigger budgets. `serve:archive` is the only
  word for it, and the role behaves identically on every bearer.
- **The archive is the station, not the person.** A phone or a desktop holds
  two names: the person's `X1` and the device's own `X3` (`DeviceIdentity`).
  The archive answers, announces `serve:archive`, offers mailboxes and is
  named in `hold:` as the `X3`, signed with the device key. Asks to the old
  `X1` are still served for stations that chose it before the move. A
  headless server's profile already is its `X3`. Details in
  `docs/architecture.md`, "The device and its people".
- **Three settings, named for people:** **mine** (always kept), **people I
  follow** (kept while followed), and **public archive** (strangers' packets,
  under a byte cap and a maximum age). Only the third announces `serve:archive`.
  **Always on** is a further promise that can only be made on top of the third.
  **Following is hosting (2026-12-29, not built):** what is kept of the people,
  groups and torrents one follows is also given to others, and the device is
  listed as a host at the archives of each, unless it is followed privately.
  *Today* it is kept and given to nobody, except the files of a torrent.
- **Three archives hold a person's words, and the device as well (2026-12-29).**
  The device's own `X3` always keeps everything its `X1`s say: it is the
  backup, and the source. It does not count toward the three, because a phone
  is often off. The same holds for an `X6`, which takes the three of the `X1`
  that made it. *Today:* two archives besides the device
  (`XprsArchiverChoice.kAutoTarget`), and an `X6` names only the device that
  holds it. How they are picked stays the same: archives the
  operator named count; automatic picks fill the rest
  (`XprsArchiverChoice.fill`, each minute in `MeshService._reconsiderArchiver`),
  from the archives heard and the ones known from their announcements that
  this device can address: internet before radio, room, how reliably it was
  there (heard in how many of the week's 28 six-hour slots,
  `XprsArchiverChoice.seenSlots`, kept in `xprs.archiverSeen`; before any
  measurement an always-on look, `xprsLooksAlwaysOn`), what keeps it going
  (13.0.4), then `bw:`, Reticulum hops and distance from where the device
  last was. A pick younger than an hour gives way to a clearly better one
  (`kSettle`, times in `xprs.archiverAdoptedAtMs`): a fresh device learns
  the conditions minutes after its first picks. A pick is kept; one out of
  reach for a week while another of the
  list is in reach is replaced (`kReplaceAfter`, last reach kept in
  `xprs.archiverReachMs`). One the operator named is never replaced. The
  `t:mailbox hold:` names them all, the device's `X3` first.
- **The copies are checked (2026-12-29).** An archive that takes something of a
  person hands it to the other archives that person named, notes whether it
  arrived, and compares with them, per week, how many records each holds and
  one fingerprint over them; what is missing is asked for. Only the archives
  the person named take part. *Today:* they ask each other for news (12.9.9,
  below) and nothing notices a missing copy.
- **One archive of each person takes the copy (12.8.3 step 1).** What a
  person says to a person (`XprsMailbox.worthCarrying`: the message, its
  receipt, a like, a picture's description, a group act) goes at once,
  delivered or not (`depositCopies`), to the first archive the writer chose
  that is in reach and takes it, AND the first the recipient declared
  (`holdersOf`). None of the writer's in reach: the copy waits at all of
  them (`flushWaiting`, at most 3 days), the first back takes it and the
  rest drop it. None of the recipient's in reach: left to our archive,
  which forwards to them (12.8.1).
- **A person's archives keep each other in step (12.9.9).** Each archive
  reads from the declarations naming it who else holds the same people
  (`XprsArchive.coHeld`, `partners`), and `XprsCatchup` asks those partners
  like any archive (`cmd:history kind:message`, its window, pages and
  cadence: 10 to 60 minutes). The history server ADDS to its answer the
  words and mail of every person who named both the asker and itself
  (`sharedWith`, `query(about:)`, counted `coHeldServed`); the asker keeps
  them because those people declared it (13.12). Nothing goes to an archive
  the person did not name or dropped. `test/xprs_holder_sync_test.dart`. On
  mobile data the copies of a message already delivered wait for Wi-Fi
  (`metered`; the device's `X3` holds it, `CapacityGovernor.netKind` sends
  them). An ask (`cmd:history`, `cmd:file`) is copied only when nothing
  answered it in 30 s (`depositIfUnanswered`). With nothing answered and
  none of the recipient's archives known, ONE more copy goes to the best
  archive in reach (`XprsArchiverChoice.ranked`). "Only with the archives I
  chose" leaves the recipient's archives and that spare out. Over Bluetooth
  every station met carries our own mail, once each (`MeshStore.mayMule`,
  store-and-forward.md 5.5 rule 8). `XprsCopyLedger` is the one record of
  who has a copy, so no lane hands the same packet to a station twice.
  Counters: `depositTheirs`, `depositExtra`, `depositWaiting` in the
  mailbox status, `archiverChoice` (adopted, dropped, replaced, kept) in
  the mesh status.
- **Chosen on both ends (12.3).** The publisher picks where it pushes, the reader
  picks whom it asks, and the two lists need not overlap. Zero archives is a
  valid and private setup. A station with none SHOULD adopt one it can reach and
  keep it (12.8.3, step zero).
- **It holds the signed packet exactly as written (12.1, 12.2).** There is no
  envelope and no summary. An archive can refuse, lose or decline; it cannot
  alter, retarget or resurrect. A reader verifies against the author's key, never
  the archive's.

| What it does | Spec |
|---|---|
| Keeps a spool and answers `cmd:history` (by author, type, region, time, `only:`) | 12.5, 12.6, 11.2 |
| Keeps the publications of the stations that chose it | 12.3, 12.4, 12.12.2 |
| Holds mail for absent stations and delivers it when they are heard or reachable | 12.7, 12.8–12.8.3 |
| Forwards held mail toward gateways that recently saw the recipient | 12.8.1, 12.12 |
| Publishes a directory of who keeps what (XDIR1) and redirects a miss | 12.9 |
| Gossips reachability with other archives (declared / visit history / live) | 12.9.4, 12.9.5 |
| Lets people, stations and groups be found by name | 12.9.6 |
| Seeds files and indexes who holds them | 12.9.2, 12.11.1 |
| Evicts by class (spool, then custody mail, then declared mail), then by age | 12.11, 10.9.3 |

**Publication or mail: `d:` decides.** Without `d:`, a packet is a publication
and is served to anybody. With `d:`, it is mail: held for that one station and
never offered to a third party. `ping`/`pong` are neither. A sealed body (`x:`)
protects the content. The envelope (`f:`, `d:`, `ts:`) stays readable, so
**choosing your archive is what protects the pattern** of who writes to whom.

## Between archives (spec 12.9)

**Never on another archive's authority, but a replay you asked for is not an
import.** An archive does not take a peer's store because the peer kept it.
It does ask peers `cmd:history` all the time, for the meeting after an absence,
neighbours' community posts, observations, mailbox declarations and identities.
That is allowed because all three of these hold:

- the asker chose the question;
- every record is an original that verifies on its author's key;
- every record passes the asker's own admission, as if it had been heard on the
  air.

What crosses between archives:

| What | The question it answers |
|---|---|
| `t:service serve:archive count: file:<ref>.xdir [dial:] [room:]` | who offers what, how deep, how to dial it, whether it takes newcomers |
| the XDIR1 file (`call ts` per line) | which callsigns this archive keeps, and when each was last heard |
| `t:observation hears:` | who is at a gateway's ear now |
| `t:mailbox hold:` | who chose whom to hold their mail |
| `t:identity` (bulk, `kind:identity`) | who is called what: people, stations, groups |
| `t:file f:<holder> file: size: [tag:collection]` | who holds which file or collection: handed on at once (12.9.8), pulled with `kind:file` as the repair, so asking any archive finds the holders another one heard |

**The directory every large archive has (2026-12-29).** For each `X1` to `X6`:
its key, its name, and which archives are responsible for it, as the original
packets their owners signed. For an `X6` this is all: its files and their
hashes stay with its three archives. Always-plugged archives look for each
other, stay in contact with several, and pass these records on, so that any of
them can say whom to ask. *Today:* the records do cross (the table above), but
a new device could reach one archive of twelve, and n5 reached the archive with
901,000 records 9 times and failed 332 times in a day. An archive is named
without what is needed to call it.

**The canonical index, and its stand-ins (2026-12-29).** n5 (`X3N5K5`) says
which key holds which callsign (spec 6.4.2). It is an index others copy, not a
machine everybody needs:

- its list is a file named in an announcement it signed, so any archive that
  has it hands it on unchanged and nobody has to trust that archive;
- it names three archives with its own declaration, as every `X1` and `X6`
  does. They are its stand-ins;
- when two of the three have not heard it for three hours, they name the oldest
  of them, which is the one n5 heard first by its own signed list. That one
  records new callsigns and answers as n5 would, may not take a callsign from a
  key n5 named, and names three of its own, so the chain never ends;
- when n5 is back it reads what was recorded meanwhile, announces itself, and
  the stand-in steps back.

*Today:* the key of n5 is a constant (`xprs_primary.dart`) and nobody follows
it.

**Advertising an archive (13.0.5).** What it offers rides `t:service`
(`serve:`, `count:`, `room:`, `size:` = free space still offered, stepped
down to 1/2/5 x 10^n); what keeps it going rides its own `t:observation`
(`source:`, `backup:`, `uplink:`, `plan:`, `uptime:`, `lifetime:`, `bw:` =
measured internet speed). Two packets because one would pass 250 bytes. The
service goes out when the directory or the offer changes and every hour
regardless; older than three hours is stale. Every station keeps the newest
`t:service` of each station (`kXprsCoreFollowedKinds`, so the catch-up asks
its archives `kind:service` with a watermark) and the newest observation of
each archive (`xprsIsArchiverObservation`); a `kind:service` answer carries
each archive's observation right after its announcement. `xprsKnownArchivers`
reads the cache in choosing order (`xprsCompareArchivers`), the Archives we
use tab lists it, and `XprsArchiverChoice` ranks offers by it.

**Gossip** is reachability only. It has three layers, consulted in order:

- **L1, declared:** the station's own `hold:` list.
- **L2, visit history:** the last 100 archives that heard the station on the
  radio. Only radio evidence is admitted, and it never expires.
- **L3, live sightings:** at most 8 per station, kept for 24 hours.

**Bulk gossip is the history replay; there is no gossip packet.** Small stations
keep only what they need to know and ask an always-on archive on a miss.

**Always-on archives** are what the network leans on across the internet:
addressable, deep, budgeted, **concurrent**, complete and awake (12.9.4). On the
internet, public traffic is pushed to them and pulled from them; broadcasts do
not cross shared transports (12.12.2). The radio carries one replay at a time,
but an always-on archive answers many askers at once on directed lanes.

## Attachments of public messages: one upload, the archives copy (2026-12-16)

A picture in Global took minutes to show, or never did: the only copy was on
the sender's phone, on mobile data behind a hub, and every reader asked that
phone. A phone is the worst source a file can have (metered, on battery,
asleep, reconnecting); archives are mostly on Wi-Fi or a cable and on mains.
So the attachment of a public message lives with the sender's archives, and
the phone sends it once.

**Who is who.** `X1` is a person's identity; it only signs. `X3` is a device's
archive (architecture.md, "The device and its people"): a phone is an `X3`
too, carrying one or more `X1`s. A file is held by an `X3`, never by an `X1`.
Every `X1` has chosen archives: the phone fills the places besides its own
`X3` (two today, three decided) with archives it can reach (12.8.3, step zero), so "a person without
archives" exists only while
all of them are down. The chosen list, in order, is what the person's
`t:mailbox hold:` declares, best first.

**What it covers.** The `file:` of a message nobody addressed (no `d:`), in a
room whose reach includes the internet (Global, an open group). A 1:1 or a
closed group's file never goes to an archive: it travels from the sender's
`X3` to the reader, as before, under its audience (11.2). Local and Regional
stay on the air they were said on (9.11). A collection is not an attachment:
its files stay with the people holding them and with the devices that agreed to
take them, and its own archives index them ("Who takes the binary data",
below).

**The procedure.**

1. **The sender's phone uploads once.** The message goes to every chosen
   archive, as every publication does. The bytes go to ONE of them: the
   first in the list that is reachable on a good link. A 1 GB file is sent once, not once per
   archive. Until that upload is done the phone's own `X3` is the holder.
2. **The archive says it is receiving.** While the upload runs, the
   receiving archive answers a `cmd:file` for that hash with `code:202`
   (accepted, in progress, with how much it has), and its `t:file f:<X3>
   file: size:` goes to the others once the file is whole (12.9.8). An upload
   in progress is not a "no": nobody asks the phone again because the bytes
   have not all arrived.
3. **The other archives copy from each other.** An archive holding the
   message but not its file asks the sender's other chosen archives first,
   in the sender's order: one that holds it serves it, one that is receiving
   it answers 202 and is asked again when its `t:file` comes. Only when none
   of them has it and none is receiving it does ONE archive ask the sender's
   `X3`, and the rest copy from that archive.
4. **Each archive copies what its own policy allows.** An archive on a
   metered link or a daily data budget refuses large files (up to about 50 MB
   is the reasonable default; more only on an unmetered link); one short of
   disk evicts attachments as its storage rules say (12.11). Refusing is
   allowed and said out loud (`429`, `m:try` naming a peer, 12.11). The rule
   is the direction: copy from another archive whenever one has it; the
   phone is the last source.
5. **A reader asks the sender's archives, best first.** A chat that needs an
   attachment asks the sender's chosen archives in the sender's order, at
   most three at a time; a miss answers `404 m:try` naming who else holds it.
   The sender's `X3` is asked only when none of them has it and none is
   receiving it. While an upload is in progress the reader shows it as
   uploading, with how far it is, not as "Looking for a peer".
6. **All of the person's archives down.** Then the phone's `X3` is the only
   holder, and readers ask it directly, as before. When an archive is back,
   step 1 runs.

No new wire words: `t:file` (who holds), `cmd:file` with `202` (receiving),
`404 m:try` (who else) and `429` (refused) already exist. All of it is the
core's (architecture.md §3: who holds and who carries bytes is a transport
decision); Chat sends a message with a file and is called back when it
arrives. A file a bridge brought (Telegram) keeps its own path: its network
holds it, and a missing one is fetched again on a tap (`MediaFetch.fromConnector`).

**"Best first"** is read off each archive's own `t:observation` (13.0.5):
one saying `uplink:cellular` or `plan:limited` is on a metered link (a
phone on mobile data, often the person's own `X3`, which the list names
first) and is asked last, with the person's device; the others keep the
person's order (`xprsArchiversByLink`).

**Where it lives (core):**

| piece | does |
|---|---|
| `XprsPublisher._placeFile`, `xprsUploadOrder` | the sender: the bytes of its own publication's file (up to `archiverFileMax`, 256 KB) to one archive, reachable and unmetered first, the next one only if that one did not take it |
| `RnsService` deposit gate | an archive takes a file deposit from a station whose `t:mailbox hold:` names it (`XprsArchive.hasActiveDecl`), as from a followed author |
| `XprsAttachmentCopy` | an archive named in the sender's list copies a public attachment it saw (from `XprsIngest._noteFile`): the person's other archives first; the first of the list then asks the person's device, each later one waits `turn` per place before doing the same, so it finds the copy at the first; `mayKeep` is the policy (hosting on, `meteredMax` 50 MB on a metered link, `unmeteredMax`, the host ceiling) |
| `XprsFileFetch` `lastResort` | a holder kept for last: asked when every other holder refused, or when none said `202` within `lastResortGrace`; a `m:try` naming it waits too |
| `MediaFetch.senderArchivers`, `_runFromArchivers` | the reader: a public file of a sender with declared archives is asked of up to three of them (packet lane to the first, bulk and internet lanes), the sender and metered archives as the last resort; the packet and internet lanes ask the sender only after the grace |
| `XprsFileAcl.bindFromMessage` | a file said to Global or to an open group is public; any other `d:` is a 1:1 or a closed group's |
| `MediaFetch.ownArchivers` | a reader that never heard the sender's `t:mailbox` asks its own archives first; they hold it or answer `m:try` |
| `MeshService` `onFileShared` | no inline push of a public file (Global, open group): its members pull it from the archives |

**Checked on hardware (2026-12-16):** a picture posted to an open group
from the desktop and from a phone reached n5 once each, within a second of
Send (`RnsService` host log `stored <sha> (<size>B)`). The same run found the
three rows above it: an open group's file had been private to its sender,
pushed as packets to every member, and asked only of the sender.

**Not yet (2026-12-16):** an archive still receiving a file does not
answer `202` for it, and a reader shows "Looking for a peer" rather than
"uploading" meanwhile (steps 2 and 5). A file over 256 KB is not pushed by
the phone: the first archive of the list pulls it from the person's device
(step 3), which is the one upload; a 1 GB file therefore goes once, but
with no progress shown to the others.

A station hands archives the files of its own publications only. A
publication it relays or deposits for a visitor carries its file reference,
not its bytes. (Measured 2026-12-16: a phone on 1.17.14 sent n5 back files
n5 had just served it, its 57 KB directory among them, about every ten
minutes: 628 uploads in six days, on mobile data.)

## How a station asks (spec 12.10–12.10.2)

- Each archive gets its **own watermark**, which advances on `200` or `404`. A
  `206` asks for the continuation at once, and `429` and silence do not advance
  it.
- Each archive gets its **own interval**:
  - halve it when the archive had something new;
  - double it when it had nothing, or answered `429`;
  - leave it alone on silence.
  - The ceiling grows the longer the archive stays quiet. The floor is 10
    minutes for an ordinary archive and 15 seconds for an always-on one.
- **`429` is the archive's authority** over the caller's pace. **One
  unanswered ask per archive**, and jitter every interval.
- **The one ask slot is shared by turns.** One ask is out at a time, so after
  a fetch of something followed (a group, a station, a kind) the conversation
  poll goes next, and after a conversation ask they do (12.10.1, "the poll
  comes first"). At start, and while somebody waits for a group they opened,
  the group goes first, and the conversation still gets one ask a minute.
  With the groups always first, a member of groups that many silent stations
  are said to hold asked for no public room in two days (TANK2, 2026-12-25).
  `/api/status` `mesh.catchup.askedAgoMs` empty for minutes is that fault.
- **The poll** covers the archives heard nearby *plus* the ones chosen and the
  always-on ones, never with `scope:local` toward the internet. Each ask is
  bounded to 7 days.
- **What came late is told too (2026-12-28).** An ask is "since my last ask"
  and was answered by the date of writing, so a message left with an archive
  hours after it was written was named to nobody who had asked meanwhile: 28
  of 312 public packets of a week on n5. The archive now lists what reaches it
  more than a minute after its `ts:` by when it came (`late`,
  `XprsArchive.cameLate`), and adds it to the first page of a conversation ask
  (`XprsHistoryServer._cameLate`, `lateServed` in its status): at most 24 an
  answer, the rest with the next. **By the date of writing alone** is still
  there: any ask with an `until:`, every answer over Bluetooth or LoRa, and a
  station set to it (`xprsCatchupWrittenOnly`, `POST /api/xprs/archiver
  {"writtenOnly": true}`) for a link that cannot take every message. The ESP32
  stations answer by the date of writing only.
- **What the poll names:** `kind:message,moderate,status,reaction`, and
  `mailbox,file` between archives. Statuses (16) and likes (7.5) are kept, asked for and served as the rooms
  are (`XprsIngest._isRoomTalk`, `XprsHistoryServer.roomTalk`). Until
  2026-12-25 they were in none of the three: TANK2 lacked 33 of the 34 its
  archive had, and the Status feed showed only what was said while its page
  was open. Likes were kept and served but not asked for until a day later,
  so one given while a phone was away never reached it. **A new kind of publication that a screen shows is added to all
  three.**
- **Deliberate fetches** reach further, each run once per archive with its own
  mark:
  - the statuses and likes of the last 30 days, once from each of three
    always-on archives (`posts@<archive>`, at most 25 pages), for marks set
    before they were asked for;
  - the first-run backfill: 30 days or 1000 messages;
  - the names fetch: a year of identities;
  - a person opening one callsign's or one group's history.

## The implementation

### Flutter / Dart core (`core/lib/src/services/xprs/`)

| File | Role |
|---|---|
| `xprs_archive.dart` | the zx store. Tables: `packets` (verbatim wire, keyed by the section 5 identifier; indexes on `pts`, `(fromc,pts)`, `(toc,pts)`), `mailbox_decl`, `names` (call, newest nick, ts, search key). `admit()` writes to RAM; a 20 s flush verifies and prunes. At most 4 identity rows per station. 500 MB / 365 days by default. |
| `xprs_ingest.dart` | the single admission point: policy, `scope:`, the mailbox-declaration rule for mail off the internet |
| `xprs_archive_policy.dart` | what is kept for whom: mine, followed, strangers |
| `xprs_history_server.dart` | answers `cmd:history`: `202`, originals newest first, `200`/`206`, `404 m:try`, `429` (`m:busy` when the radio slot is taken). Radio pages of 12, one every 1.5 s. Directed concurrent replays for an always-on archive. `serveInline` serves the socket lane, 50 a page. Prepends observers' identities to sighting pages. Holds back only an unshared hosted room.  A private station still serves the `t:file` descriptions of files it holds the bytes of (12.9.2). |
| `xprs_catchup.dart` | the asking side: per-archive marks and intervals, the backfill, followed stations and groups, the names pull (`kind:identity`), `askNames()` |
| `xprs_fetch.dart` | deliberate reads of one callsign: `only:` to the archive that answered last, then the chosen ones; follows `404 m:try` and `206`; `requestFiles` asks `kind:file only:<publisher>` and completes when done |
| `xprs_file_catalog.dart` | a publisher's files without the web: its verified `t:file` descriptions (held, else asked of the archives), the newest by `tag:`/name, the bytes by digest from the holders in order. One door for firmware, maps, app updates, wapps. Mirrors call `keep` so they can answer for what they hold |
| `xprs_names.dart` | `XprsNames.find`: Search's people / stations / groups from the names table, and pokes the pull (at most once a minute) |
| `xprs_directory.dart` | composes XDIR1 from what this station keeps, announces it, and consumes peers' directories into bounded pointers; names this archive's keys file (`XKEY1 file:`, who holds each callsign, XPRS.md 6.4.2) and reads hub1's and the chosen archives' (hub1's only when signed by X3N5K5, held back on mobile data) |
| `people/xprs_people.dart` (leases) | one key per callsign for a year after it was last heard, one X1 to X6 per key, hub1 first (`witnessPrimary`), a weekly last-heard pass (`heardAt`, from the archive's `newest` table); the history server withholds a binding whose `k:` is not the holder (`notHolderWithheld` on `/api/xprs/archiver`) |
| `xprs_gossip.dart` | L2/L3 tables, caps, per-signer quotas, the miss-path ask |
| `xprs_mailbox.dart`, `xprs_forwarder.dart` | holding mail, release on hearing or on a verified receipt, forwarding toward fresh sightings. A held ask (`cmd:history`, `cmd:file`) never gets a receipt, so `sweepHeld` hands it over once and drops it, and drops older copies of the same question from the same asker unsent (12.8.2) |
| `xprs_publisher.dart` (`depositArchivers`) | pushes every own publication to each chosen archive as a directed copy: socket first, else LXMF, else a bounded queue |
| `xprs_archiver_choice.dart` | which archives this station uses: the named ones, then automatic picks filling two places (three decided) besides the device `X3` (`fill`, `ranked`, `compare`) |
| `xprs_line_io.dart` | the `dial:` socket lane (13.0.2): at most two sockets; the archive delivers on it unasked |
| `xprs_observation.dart` | deposits this station's `hears:` observations and identity with its archives (12.1, 12.8.1) |

### Who takes the binary data (2026-12-29, not built)

No archive is asked to take the files of a torrent. Its **followers** host it,
each up to the limit of their device and together more than once over; the
archives list them ([plan-three-archives.md](plan-three-archives.md) §9).
Besides them a person may name devices for it, and that needs a yes on both
sides:

- the owner of a device (an `X3`) allows one callsign, up to a size; nothing is
  allowed by default;
- the person says which of their torrents that device keeps;
- the device fetches by itself, in pieces, from everybody who has them, on the
  connection and power its owner allows, and gives what it has at once;
- the person sees how many whole copies there are and where; the last whole one
  is never freed without saying so.

An archive may be such a device too, if its owner allowed that person. That is
a second decision and not part of being an archive.

### Who holds which file (12.9.2, `plan-collections.md` §2d)

**Decided 2026-12-29:** only the three archives an `X6` names keep the index of
its files (its zx: names, sizes, hashes, text, similarity) and answer questions
about them. The others know the `X6`, its key and those three. A search finds
the X6 in the directory first and then asks the fewest archives that cover
them. What follows is the code of today, where every archive that indexes
collects the list of every collection announced.

The archive is the index, people are the holders: like a tracker, it knows
who has a file and never keeps the file. Same code on the phone, the desktop
and the server (`XprsCollectionIndexer.instance.start()` in the app's
`hostBoot` and in the server's `station.dart`).

| File | Role |
|---|---|
| `xprs/xprs_holder_index.dart` | `file_holders.zx`: `holders`, `loose` (hash, holder, size, ext, partial/text flags, seen), `colls` (ref, name, files, bytes, indexed version), `coll_holders`, `members` (hash, collection, size, ext, flags). A collection's members are kept once whatever the number of its holders. Writes on a worker; bounded per holder; soft state, a holder not confirmed in 7 days leaves (`prune`). Answers `holdersOf`, `sizeOf`, `collection(ref)`, `offeredBy(holder)` |
| `collections/collection_index_io.dart` | `XprsCollectionIndexer`: every verified `t:file` (`XprsFileIndex.onRecord`, on every lane: heard, deposited, handed on, caught up) notes its holder; a `tag:collection` one has its catalog fetched (an index-only follow, checked against its id) and indexed version by version (`membersAt`). A holder not reached is asked again after 1, 5, 30 minutes, then every 2 hours while it is listed |
| `collections/collection_served_io.dart` | the holder's side: a collection is announced on each new version, again a day on (the lease), and at once to an archive the device starts leaning on (`MeshService.archiversChanged`) |
| `xprs/xprs_files.dart` | a miss answers `404 m:try <holders>` from the index; `q:have` adds `size:`; no holder known: `m:try` names up to 3 other archives (`triesFor`, `otherArchivers`: those handing records here, then the known ones), never the asker |
| `collections/collection_index_io.dart` (keepers) | a catalog whose holder is out of reach (a client of another hub) is read from the archives in the record's `via:`, nearest first, then the known ones (`keepersOf`); checked against its ref either way. The catalogs kept here are served by ref on the Reticulum files lane, as a holder serves its own: index data, never files |
| `reticulum/rns_service.dart` | `reachIdentity`: a holder known only by its stated `idtype:reticulum` hash is reached by a path request for its files destination (the answer carries the key), 15 s at most |
| `media/media_fetch.dart` | no holder known: asks up to 3 archives, who name the holders |

Read on any station: `GET /api/xprs/files` (`holder_index`), with `?sha256=`,
`?ref=`, `?holder=`.

### ESP32 station (`firmware/common/xprs_index/`)

Same role, no database. The app fills most of a 1.9 MB partition and the board
has no PSRAM, so the store is plain files.

- **Segments:** 320-byte records holding the packet verbatim, in `seg_*.bin` of
  4096 records, with an epoch letter so a client notices a wiped card.
- **Two derived, rebuildable indexes:**
  - `t/<code>.idx`: record numbers per type, for "the most recent N warnings";
  - `zone.idx`: per segment, the first index, the ts range and a type mask, for
    "what was sent last year".
  - Measured: 20 recent warnings in 28 ms, 50 records from a year-long range in
    123 ms.
- **The mail rule is enforced in the store, not by callers.** A query takes an
  `asker`, and a `d:` record goes only to its addressee. On GATT the asker
  declares itself, so this keeps a stranger's mail from a passer-by but does not
  prove who is asking.
- **Hard-won rules** (`docs/esp32.md`):
  - decide on the caller's thread and write from a task pinned to core 1;
  - drain in bursts;
  - one mutex around FatFs;
  - read the active segment through its writing handle, after an `fsync`.
- **Serves** `GET /api/xprs`, `GET /api/xprs/dir`, an `xprs_query` over GATT,
  and `cmd:history` on the radio.
- **Lacks:**
  - a `file:` on its announcement, because it cannot answer `cmd:file` on the
    radio, so the ask form carries the load;
  - a names table;
  - a forwarder that picks every live gateway (it picks one).

### Files over Reticulum (`reticulum-dart`, `lib/src/services/files/`)

Files are indexed by **pointer**, not content. A file is megabytes, and a signed
`ProviderRecord` (sha256, holder key, capacity class, TTL, signature) is about
176 B. The rule is "send whichever is smaller", which for a ≤250 B XPRS packet is
the packet itself.

- **A Kademlia DHT over Reticulum** (`dht/dht_core.dart`): 128-bit keys, XOR
  distance, replies capped to one link packet.
- **Records age out** unless the holder republishes them, so a holder that
  vanished heals out of the map by itself.
- **Leaves announce once; archives spread the records among themselves** with a
  pointer log (`dht/pointer_log.dart`, `pointer_sync.dart`):
  - removals travel alongside insertions;
  - a peer resumes at a position `(epoch, seq)`, not a time;
  - a peer answers RESET rather than return a partial answer;
  - every record is verified on merge.
- **A lying record costs one round trip.** The downloaded bytes are hashed and
  must match.

## Known gaps

0. **One machine in the middle** (2026-12-29, the first thing to repair). Of 42
   people whose declaration n5 saw, 32 name a single archive and 41 name n5.
   Links between archives mostly fail, the copies of a person are not compared,
   n5 has no stand-in, and every archive collects every file list.
   [plan-three-archives.md](plan-three-archives.md).
1. **XDIR is not used by Search** or by the deliberate reads. It is consumed
   only to build `m:try`. A found callsign's posts should be asked of the
   keepers the directory names (12.9.6).
2. **Replayed identities land in the heard table**, so a group found through an
   archive shows "On Reticulum, seen … ago" rather than "Found by name".
3. **`only:` does not search inside `hold:`, `via:` or `grant:`** yet (12.6).
4. **A station is not pointed at a peer with room** when this one says
   `room:no` (12.9.5).
5. **12.3's per-archive position in a publication log is not kept.** A lost
   deposit is recovered by the archive's catch-up and the readers' pull, which
   both deduplicate.
6. **The asking side sends more than one ask at a time to the same archive**
   from different modules (gossip, key lookups, catch-up). 12.10.2 says one. The
   responder tolerates two different questions per asker, but the client should
   coordinate.

## Where a person sets it

The **Archive** page, in the launcher's top-left menu
(`lib/launcher/archiver_page.dart`). It was the Archive wapp until
2026-11-18; the archive is a core function of every station, so it is a page
of the app, and a boot task removes the old wapp (`retireArchiverWapp`). Three
tabs (2026-11-26; there were five):

- **Overview:** THE switch, then what the archive gave: active for (since
  `xprs.archiverSince`), data served to requesters in total
  (`xprs.servedBytes`, records and files), people served, requests answered
  in 30 days, the 14-day requests chart. Below them the details: data served
  per day, requests and mail, storage, the mine/followed/strangers split,
  what is held, and the file index.
- **Our archive:** the callsign it answers under (the device's X3), messages
  (people I follow, limit, age), files (ONE limit for the file store, sources,
  Free space), serving others (only while charging, always on, `room:`), a link to Settings > Hardware, and **Advanced**: the three parts
  one by one. `dial:` (13.0.2) is not on the page: it is a public TCP
  address a server's operator states, set with `POST /api/xprs/archiver
  {"dial": ...}`, and a person's device never has one.
- **Archives we use:** the archives this station relies on (the one list
  behind the publication push and the mailbox declaration), each with when and
  how it was last heard, its uptime, records, power, internet and room; the
  other archives heard, with Add; search as a fallback; auto-select.

**One switch, three parts.** Being an archive is three things that used to
have five switches: keeping messages for others (`public`, `serve:archive`),
hosting files for others (the file store's quota, `serve:files`), and the
file-location index archives sync among themselves (`volunteer`, the
Reticulum responder and `PointerSyncService`; 12.9.2). None of them is
NOSTR-only, whatever older comments say. `{'archiver': bool}` sets all three;
`files` and `fileIndex` set one; `archiverOn` reads them. Switching the index
off keeps the charging choice (`hostCapacityGated`), which NodeRoleApi's
`volunteer=off` did not. The file store had two limits (`archiveQuotaGb` for
admission, `hostCeilingGb` for eviction); `filesGb` writes both.

**The numbers behind Overview** are the daily log (`ArchiverStats`, 60 rows):
`srv` is the bytes served that day, the delta of
`XprsHistoryServer.bytesServed` plus the file host's `bytesServedTotal`, both
process counters, and the same delta is added to the lifetime total.

Every change goes through `applyArchiverSettings`
(`lib/services/xprs/archiver_settings.dart`), the same function behind
`POST /api/xprs/archiver`.

## Being an archive

- **It is a decision, not a duty.** Disk, bandwidth and whom to carry for are
  the operator's. Refusing is always allowed, out loud (`429`, with `m:try`
  when it can name a peer).
- **You learn metadata.** Sealed contents stay sealed. Who talks to whom, and
  how often, does not. Say so plainly to anyone choosing you.
- **It is cheap at the edges.** A dongle with a microSD is a good archive for a
  village. Always-on archives are for machines with a real link and a real
  disk, and they are what makes the internet half of the network work.

## See also

- `spec/XPRS.md` §12 (normative), §9.12 (`hold:`), §11.2 (`cmd:history`),
  §13.0 (`count:`, `dial:`, `room:`), §10.9 (groups at archives), §30
  (airtime and budgets), §37 (what is implemented)
- `docs/store-and-forward.md`: delivery to absent peers
- `docs/folders.md`, `docs/NOSTR.md`: the file and relay layers on the pointer
  index
- `docs/esp32.md`: the firmware constraints
- `docs/agent-memory/gossip-and-always-on-archivers.md`: the vocabulary
  (gossip, always-on; "super" is retired)
