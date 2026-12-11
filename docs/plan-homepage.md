# Plan: Homepage, and one profile on every device

Status: **plan, 2026-12-11.** Nothing below is built yet. Decisions taken with
the owner the same day are in section 8.

## 1. What it is

`xprs.dev/x1watt` opens X1WATT's **Homepage**: their home text, status,
blog, forum, chat, files, the people they follow and the people they
recommend. It is served by whichever of their devices is on (phone or
desktop), over Reticulum, with no server in between; when none is, a
read-only copy comes from their archivers.

Every person is their own station. Their data lives on their phone and
desktop. Archivers keep copies of what they publish and never hold the
original; boards (ESP32) are repeaters and archivers only and get nothing
new.

The Homepage is on by default and shows only what the person already
publishes.

## 2. What is reused, unchanged

| Piece | Exists as |
|---|---|
| A browser reaching a device by callsign over Reticulum | `xprs.dev/in/<call>`, the short links `xprs.dev/<name>` (`xprsWebLink`), `rns.js`, the gateways |
| A phone answering the whole visitor API over Reticulum | `StationHost.serve` (the `hostStation` switch) |
| One web page for every station | the portal's `chat_page.html` (rooms, feed, blog, forum, alerts, gallery, music, library) |
| Status | `t:status`, the Social wapp |
| Blog posts, forum topics and comments | `t:blog` (XPRS.md 18, 18.5) |
| Forum categories and chat rooms | hosted rooms of kind forum and chat, shareable (plan-forum) |
| A message to the person | their mailbox, `/api/xprs/send` |
| Files | collections and torrents; the Homepage lists, it does not hold |
| Name, picture, about | the identity / NOSTR profile (XPRS.md 6.3.2) |
| Who they follow | the NOSTR contact list (public already), and the followed stations |
| Copies while they are away | their archivers, `cmd:history` (12.6) |
| Theme, banner, logo | the `page_*` settings (`/api/admin`) |

## 3. The Homepage

**Finding the person (the `/in/` shell, page JS).** A person's name resolves
to their installs from their signed beacons (each install's `lx:`); the
shell opens the freshest one that answers. A device's `X3` stays a station
address as today; a person's `X1` opens their Homepage.

**Person mode (the one page, its JS).** The same page, opened on a person's
install, leads with the profile and shows the sections the person turned
on. Defaults with nothing set up: name and picture, home text, latest
statuses, blog, Message, Following. Data, not prose (no explanatory text).

**The home text is a signed post.** `t:blog title:home`, Markdown, replaced
by the next post of the same title (18.1). Signed, so a copy from an
archiver is provably theirs, and kept by the archivers like any post. What
it carries besides the text, in its first lines (the page reads them, the
wire does not care):

```
sections: home, status, blog, forum, chat, files, following, recommends
recommend: X1ABCD, X3PTZM, X5CLUB
```

So the whole Homepage (text, layout, recommendations) is one signed record
that every device and every archiver already knows how to keep and serve.
A larger site (full HTML) is the later phase of torrents-as-websites.md: a
collection that carries `index.html`.

**Following** is everyone the person follows. **Recommends** is the people
and places they pick by hand ("visit this"): each one a card with name and
picture, linking to its own `xprs.dev/<call>`. Visitors hop from page to
page: the ring of trust.

**Offline.** When no install answers, the page asks the person's archivers
for `cmd:history only:<X1> kind:status,blog` and shows it read-only, with
its date. No change to archivers: they hold signed packets.

**On by default.** `hostStation` defaults to on. A visitor sees only what
the person already publishes. The visitor API on a phone is rate-limited per
link, and a phone on battery answers but never serves files bigger than the
packet lane (MediaFetch.decide's rule).

## 4. One profile on every device (the core part)

A profile running on two devices is one person, so what that person writes
must be on both. Small things always, files only where the person says.

| Kind | Synced | How |
|---|---|---|
| statuses, blog posts, forum topics and replies, reactions, edits, withdrawals | always | each install asks for `cmd:history only:<own X1>` |
| messages, mail, chats (sent and received) | always | the same ask, plus the mailbox (12.7) on every install |
| the Homepage (home post, sections, recommendations) | always | it is a `t:blog`: the same ask |
| hosted rooms (forum categories, chat rooms) | always | the room is mirrored between the person's devices (below) |
| settings that belong to the person: archivers, followed stations, followed kinds | always | below |
| files and collections | only where chosen | a per-device switch per collection; others list it and fetch on demand |

**Where it comes from.** Every install keeps its own copy; there is no
master device. Each install asks its own other installs (already treated as
the same operator, never metered: `XprsCatchup._operatorTrusted`) and the
person's archivers for its own `X1`'s packets since the newest it holds:
`XprsCatchup` gains the person's own callsign as a followed target, on the
same gate and paging as every other. What is written while two devices are
apart arrives when either reaches the other or an archiver.

**One archiver list for the person.** The archivers are the person's, not
the device's: every install uses the same list, so everything the person
writes lands in the same places, and any install finds it there.

**Settings that follow the person** (the archiver list, followed stations
and kinds) travel as one small sealed file: encrypted to the person's own
key, announced to themselves with `t:file d:<own X1>`, kept by their
archivers. The newest wins. Existing words only.

**Hosted rooms on several devices.** A room is keyed to its `X5` keypair,
which today only the device that made it holds. The person's other devices
get the room key sealed to the person's own key (the same sealed file), and
mirror the room with `XprsGroupMirror` as two stations already do; holding
the key, each can host it with full authority. Whichever device is on serves
the forum and the chat.

**Files.** A collection belongs to the device that holds it. The person's
other devices list it (the holder index already says who holds what) and
fetch a file when it is opened. A per-collection switch "keep on this
device too" makes a device hold a full copy. Default: off.

## 5. Where each piece goes (architecture.md §3)

| Piece | Layer |
|---|---|
| Resolving a person to a live install | `/in/` shell, `rns.js` |
| Person mode, sections, home post, following, recommends, offline copy | portal page JS, the one page, copies regenerated together |
| The editor | a **Homepage** wapp (below) |
| Own-profile catch-up, one archiver list, the sealed settings file, rooms across own devices, per-collection keep switch | core (bytes between devices, keys) |
| `hostStation` on by default, rate limit per link | core (`StationHost`, preferences) |

No new wire words. No firmware change.

**The Homepage wapp** (phones and desktop alike): write the home text with a
preview; turn sections on and off and order them; pick recommendations;
"Open my page" and share its link; the "answer visitors" switch. It links to
Social for status, Administration for forum categories and rooms, and
Collections / Torrents for files: it does not copy them.

## 6. Phases

Each phase is validated on two machines (the Linux desktop on the Pi and the
n5) and the owner's phone before the next.

1. **Reach a person.** `xprs.dev/x1watt` opens the person's install in
   person mode with the default content; `hostStation` on by default.
2. **Own profile everywhere: posts and messages.** Own-`X1` catch-up from
   own devices and archivers; one archiver list. Test: a status and a blog
   post written on the desktop appear on the phone, and the reverse, with
   only an archiver between them.
3. **Offline copy** from the archivers, phone and desktop off.
4. **Homepage wapp:** home post, sections, recommendations.
5. **Settings and rooms follow the person:** the sealed settings file, rooms
   mirrored between own devices; the Forum and Chat sections served by
   whichever device is on.
6. **Files:** listed from every device, per-collection keep switch.
7. **Later:** full HTML sites from a collection, themes.

## 7. Risks

- **A phone serving strangers.** Rate limits per link and the battery rule
  above; the counters (`answered`, `refused`) on `/api/rns/status`.
- **Two devices writing at once.** Packets are signed and identified (XPRS.md
  5): both copies are kept and nothing merges by hand. Settings: newest
  wins. A room: the mirror's record rules.
- **Room keys on more devices.** Sealed to the person's own key only; a
  device the person removes keeps what it had, as with any key backup.
- **Privacy.** On by default shows only what is already public; private
  rooms stay private (their `visibility`), followed-only data never shows.

## 8. Decisions (2026-12-11, the owner)

- The name is **Homepage**.
- On by default.
- A profile on several devices is one profile: everything small (posts,
  forums, statuses, messages, mail, chats) is on every device; files only
  where the person chooses. Every device uses the same archivers.
- Following lists everyone the person follows; **Recommends** is a separate,
  hand-picked list ("visit this").
