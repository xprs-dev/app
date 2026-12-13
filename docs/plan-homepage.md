# Plan: Homepage

Status: **plan, 2026-12-11.** Nothing below is built yet. Decisions taken with
the owner the same day are in section 8. Read first: `spec/XPRS.md` 3, 3.1,
11.9, 12 (and 12.3, 12.6, 12.9.2), `docs/archiver.md`, `docs/architecture.md`
"The device and its people".

## 1. What it is

`xprs.dev/x1watt` opens X1WATT's **Homepage**: their home text, status,
blog, forum, chat, files, the people they follow and the people they
recommend. On by default.

Two names, never confused (XPRS.md 3, 12; archiver.md):

- **`X1` is the person: an identity, nothing else.** It signs what the
  person writes (posts, statuses, messages, the home text). It hosts
  nothing, keeps nothing and serves nothing.
- **`X3` is the archiver: a device's station**, owned by the person's `X1`
  (`owner:`, 11.9). It keeps the person's words (the "mine" tier), hosts their
  rooms, holds their files, and answers visitors. A phone or a desktop has
  one `X3`; the person's `X1` uses the `X3` on the same device by default,
  plus the archivers they chose (12.3).

So a Homepage is **what an archiver keeps of one `X1`, shown by that
archiver**. The person's own `X3`s keep the most (everything they wrote,
their rooms, their files); any other archiver they chose keeps their
publications. Whichever answers shows the page. Boards (ESP32) are
archivers like any other and keep publications; they get no change.

## 2. What is reused, unchanged

| Piece | Exists as |
|---|---|
| A browser reaching an `X3` over Reticulum | `xprs.dev/in/<call>`, short links `xprs.dev/<name>` (`xprsWebLink`), `rns.js`, the gateways |
| An `X3` on a phone answering the visitor API over Reticulum | `StationHost.serve` (the `hostStation` switch) |
| One web page for every station | the portal's `chat_page.html` |
| One person's words from an archiver | `/api/xprs/history` (`cmd:history only:<X1>`, 12.6) |
| Which `X3`s belong to a person | the `owner:` of each `X3` (11.9), `XprsOwnedStations` |
| Where else a person's words are kept | their `hold:` / `mail:` declarations, the directory (12.9), gossip |
| Status | `t:status`, the Social wapp |
| Blog, forum topics and comments | `t:blog` (18, 18.5) |
| Forum categories, chat rooms | rooms hosted by an `X3` (10.10.1, plan-forum) |
| The same room on two `X3`s | room sharing and mirroring (`XprsGroupMirror`, `/api/rooms` share/mirror) |
| Files | held by the `X3` that has them; found through the holder index (12.9.2, plan-collections §2d) |
| A message to the person | `d:<X1>`, mail held for the bare callsign, discharged to any device (3.1.4) |
| Name, picture, about | the identity / NOSTR profile (6.3.2) |
| Who they follow | the NOSTR contact list and the followed stations |
| Theme, banner, logo | the `page_*` settings (`/api/admin`) |

## 3. The Homepage

**Finding it (the `/in/` shell and `rns.js`).** A person's name resolves to
the `X3`s that keep their things, in this order:

1. the `X3`s the person owns (their devices), freshest first;
2. the archivers the person declared (`hold:`, `mail:`);
3. any archiver the directory names for them (12.9).

The shell opens the first that answers and passes the person's `X1` to the
page. Nothing new on the wire: the visit is the visit to an `X3` that
exists today.

**Person mode (the one page, its JS).** Opened for an `X1`, the page leads
with the profile and shows the sections the person turned on, each read from
that archiver with the existing API: statuses and posts by `only:<X1>`, the
rooms the `X3` hosts or mirrors, the files the index lists for the person's
`X3`s. An archiver that is not the person's own shows what it keeps (their
publications) and says which archiver it is and how fresh. Data, not prose.

**The home text is a signed post** by the `X1`: `t:blog title:home`,
Markdown, replaced by the next post of the same title (18.1), kept by every
archiver the person uses like any post. Its first lines say the layout (the
page reads them, the wire does not care):

```
sections: home, status, blog, forum, chat, files, following, recommends
recommend: X1ABCD, X3PTZM, X5CLUB
```

A larger site (full HTML) is the later phase of torrents-as-websites.md: a
collection that carries `index.html`.

**Following** is everyone the person follows. **Recommends** is the people
and places they pick by hand ("visit this"): a card each, name and picture,
linking to its own `xprs.dev/<call>`. The ring of trust is visitors hopping
from page to page.

**On by default.** `hostStation` defaults to on. A visitor sees only what the
person already publishes and the rooms whose `visibility` admits them.
Visitor links are rate-limited, and a phone on battery serves no file larger
than the packet lane takes (`MediaFetch.decide`'s rule).

## 4. One person, several devices

Each device's `X3` is an archiver of the same `X1`. What the person writes on
one device must be kept by the `X3`s of all their devices, so whichever one
answers shows the same Homepage. Files stay where they are.

| What | Kept by every own `X3` | How |
|---|---|---|
| statuses, posts, forum topics and replies, reactions, edits, withdrawals | yes | the `X1` deposits each publication with its archivers (`depositArchivers`); every own `X3` is one of them |
| messages, mail, chats | yes | mail for the bare `X1` reaches any device (3.1.4); "getting it onto their other devices is their own software's business": each own `X3` asks the others `cmd:history only:<X1>` (our own devices are already unmetered, `XprsCatchup._operatorTrusted`) |
| the home text | yes | it is a post |
| rooms (forum categories, chats) | yes | the `X3` that made a room shares it with the person's other `X3`s, which mirror it (existing sharing) |
| files and collections | no | held by the `X3` that has them; the holder index finds them from anywhere. A per-collection "keep a copy here too" makes another own `X3` a holder. Default off |

**The same archivers on every device.** XPRS.md 12.3 makes the archiver list
a station's configuration, per station. The person wants their words always
in the same places, so the app keeps one list for the person and applies it
on each of their devices: their own `X3`s, plus the archivers they chose. It
is configuration copied between their own devices, not a protocol change:
it travels in the person's own signed `t:mailbox hold:` declaration,
which names the archivers anyway, with `since:` saying when the list was
chosen; the newest choice wins (phase 3).

## 5. Where each piece goes (architecture.md §3)

| Piece | Layer |
|---|---|
| Resolving a person to the `X3`s that keep them | `/in/` shell, `rns.js` |
| Person mode, sections, home post, following, recommends | portal page JS, the one page, copies regenerated together |
| The editor | a **Homepage** wapp |
| Own `X3`s as archivers of the `X1`, the cross-device ask, auto-sharing rooms with own `X3`s, the one archiver list, the per-collection keep switch | core (bytes between devices) |
| `hostStation` on by default, rate limit per visitor link | core (`StationHost`, preferences) |

No new wire words. No firmware change.

**The Homepage wapp** (phone and desktop): write the home text with a
preview; turn sections on and off and order them; pick recommendations;
"Open my page" and its link; the switch for answering visitors. It links to
Social (status), Administration (forum categories, rooms) and Collections /
Torrents (files): it does not copy them.

## 6. Phases

Each phase is validated on two machines (the Linux desktop on the Pi and the
n5) and the owner's phone before the next.

1. **Reach a person.** `xprs.dev/x1watt` resolves to an `X3` the person owns
   and opens it in person mode with the default sections; `hostStation` on by
   default.
   *Built 2026-12-11.* The gateway's `resolve` already maps an X1 to the
   install it announces from; the shell (`in/shell.js`, `PERSON`) takes the X3
   that answers there when its proof checks and `GET /api/admin` names the X1
   (`ownedBy`), and passes `XPRS_REMOTE.person`; the page opens the room
   `p:<X1>` (`personOf`, `personHome`, `personHtml`), also from `#p=<X1>`.
   No new API, no wire change. Tested on the mock (`test/shell_smoke.py`,
   "a person"). **Reached live the same day** (the C61 as X1HPNX, a fresh
   install, through n5's gateway: `xprs.dev/x1hpnx` opens on the person,
   served by the phone's X3EFGV). Four faults stood between, each with a test:
   - path requests were handed up once per 2 s for ALL destinations, so on
     the hubs a request for our own `xprs/wapp` was dropped (reticulum-dart
     `_pathAskedAt`, per destination);
   - a link request heard twice at once (the LAN and a hub) made two links
     under one id with other keys ("Token HMAC was invalid", ~370 an hour on
     n5): a copy now waits for the handshake under way (request server, DHT
     node, relay node);
   - the browser's link left before the gateway's path answer, with no next
     hop (HEADER_1), and the gateway dropped it: why a gateway reached only
     its own station. `RnsGatewayClient` now waits on `onPathChanged`;
   - a fresh install served before its profile existed, so the owner's claim
     had no key and `/api/admin` named nobody: `StationHost` claims again
     when the profile's wire callsign appears.
2. **Any archiver shows it.** With the person's devices off, the page opens
   on an archiver they chose, from what it keeps.
   *Built 2026-12-11.* The shell gives the person's own device 8 s
   (`MINE_FIRST_MS`), or less when it fails, then asks the gateway's own
   archiver for the person (`keptBy`): that archiver when it holds their
   statuses or posts, else the first archiver it names in `try` to prove
   itself (`race`). `try` is new in `GET /api/xprs/history?call=X`
   (API-HTTP.md): the 12.9 redirect a `cmd:history` miss names in `m:try`,
   from `XprsHistoryServer.tryFor` (declared holders, directories, gossip).
   The page shows which archiver and how fresh (`XPRS_REMOTE.kept`, the
   `.kept` line). Tested on the mock (`shell_smoke.py`, "devices are off").
   **Live:** the C61 (X1HPNX) chose X3N5K5 and posted a status; with its app
   stopped, `xprs.dev/x1hpnx` opened in 12 s on X3N5K5 with that status; with
   the app running, its own X3EFGV in 3 s. Not yet live: an archiver other
   than the gateway's own, named in `try`, needs the gateways' servers on
   core 6431cc3 (n5 updates with the next server release).
3. **Several devices.** Each own `X3` keeps the person's words: a status and
   a post written on the desktop are shown by the phone's `X3`, and the
   reverse; the one archiver list.
   *Built 2026-12-11 (core `XprsOwnDevices`).* The receive doors dropped
   every packet signed with our own callsign as an echo, so a status the
   desktop deposited with the phone's `X3` was thrown away. Now a packet
   under our callsign that the archive does not hold and that verifies
   against our key is another device's: kept on our own shelf. The one list
   rides the existing `t:mailbox hold:`, with this device's `X3` first and
   `since:` = when the person chose it (`xprs.archiversAt`): another device
   takes a later choice whole and merges an unchosen default; a device not
   named in a list it hears declares again. Deposits skip the device's own
   `X3`. Not a sealed file (§4): `hold:` is public anyway.
   **Live (2026-12-11, two Pi desktops, CI build of core f7e4072):** one
   test person (X19M02) on two desktops, each its own `X3` (X367D2, X3SMDY),
   on a LAN of their own. A status written on either was kept by the other
   (`ownDevices.kept` on `/api/xprs/archiver`) and a visitor to either
   station read both. Archivers chosen on A were taken by B (`listsTaken`),
   and an archiver removed on B was dropped by A. Not yet: phone and desktop
   together (the C61 runs another person).
   **Catch-up and mail (core 7f64553).** Each device learns the person's
   other `X3`s from their own signed declarations (each names its own `X3`
   first; `xprs.ownDeviceX3s`) and asks them, as the person, `cmd:history
   only:<X1>` with no kind, since its last answered ask (ten years back the
   first time). The other `X3` answers an ask addressed to it and signed by
   our key instead of dropping it as our echo; the history server serves
   the person's words and their mail both ways. Mail the person wrote on
   another device is kept too. Asked of the other devices only, so a person
   with one device asks nothing new.
   Still to do: the first meeting of two devices that share no lane (each
   finds the other's declaration only once one of them deposits it where
   the other reads).
4. **Homepage wapp:** home text, sections, recommendations.
   *Built 2026-12-11 (apps `homepage` 1.0.0, bundled).* One screen: the
   page's address and whether its home text is published, the switch for
   answering visitors (`hostStation`, `hal_station_read` host), Open my page
   (copy, QR, open in the browser), the home text with Publish, the sections
   as cards (show/hide, up/down), the recommended callsigns with their links,
   and links to Social, Mesh (rooms) and Collections. Preview draws the
   sections in the page's order, the home text formatted (`"md": true` on a
   details item, new). Everything is the one `t:blog title:home` post
   through `hal_xprs_send`; a draft is kept until it is published.
5. **Rooms on every own `X3`**: shared and mirrored, the Forum and Chat
   sections served by whichever is on.
6. **Files:** listed from the index; the per-collection keep switch.
   *Built 2026-12-13 (Homepage 1.7.2, Torrents 0.7.9), the person's own
   device.* Photos, Music and Documents are torrents (plan-collections):
   Add folder in Homepage makes one from a folder (`hal_collections`
   create), its subfolders as they are on disk, and the home post names
   them (`photos:`, `music:`, `documents:` X6 lines, read like
   `recommend:`). A tap opens the torrent in Torrents (`wapp.open`, view =
   its X6), which manages it. The page lists each space's torrents and
   browses one as its real tree (`torDraw`, back to the person's page).
   Served by another archiver (the person's device slow or away), the
   page still lists and browses them: that archiver answers the torrent's
   history 404, and the xprs.dev shell reads it from the devices the
   torrent's key declared as holding it (`groups?g=<X6>`), then its files
   and thumbnails from the same holders, files checked by hash
   (`in/shell.js` `elsewhere()`). No core or API change. Still to do: the
   keep switch (Torrents' own keep).
7. **Later:** full HTML sites from a collection, themes.

## 7. Risks

- **A phone answering strangers.** Rate limits per link, the battery rule,
  the counters (`answered`, `refused`) on `/api/rns/status`.
- **The archiver list per station (12.3).** Copying one list onto every own
  device is the app's choice; a person can still set a device apart.
- **Two devices writing at once.** Packets are signed and identified (5):
  both are kept. A room: the mirror's record rules. Settings: newest wins.
- **Privacy.** Only what is public by its own rules is shown: publications,
  rooms by `visibility`, files the index lists. The follow list is never
  served from the archive (12): Following is the person's own public list
  (NOSTR contacts), shown because they turned the section on.

## 8. Decisions (2026-12-11, the owner)

- The name is **Homepage**. On by default.
- `X1` is the identity; `X3` is the archiver that keeps and serves. By
  default the `X1` uses the `X3` on the same device.
- A person on several devices: everything small (posts, forums, statuses,
  messages, mail, chats) on every device's `X3`; files stay on the `X3` that
  holds them and are found through the index, with an opt-in copy.
- The same archivers for every device of a person.
- Following lists everyone the person follows; **Recommends** is a separate,
  hand-picked list.
