# Plan: the people of the network in the terminal

Status: **built 2026-12-27.** Read first: `plan-homepage.md`, `archiver.md`,
`plan-ssh.md` D4.

    /users                     everybody with something to read, newest first
    /users/available           one of their archives is in reach now
    /users/cached              none is: what this station kept of them
    /users/x1abcd              one person, by callsign, also when not listed
      about                    who they are, their archives, their own page
      status/                  their updates; like and reply
      blog/                    a file for each post
      chats/ forum/            their public rooms: read and written
      files/                   photos, music and documents, the folders of their page
      people/                  whom they follow and recommend, each a folder

`/mesh/users` is the same folder (Mesh links to it).

## The rule it stands on

**A person never has to be there, and neither does their device.** An `X1` is an identity.
What it says is kept by the archives (`X3`) it declared: as many as the person wants, three
being only what we set by default. One of them in reach is enough to read somebody and to
write to them; the archives bring each other up to date when they meet, and the device of the
person catches up from them when it is back. Nothing here waits for a device, and no code
counts archives.

- Reading: `XprsPersonSpace` asks the declared archives in their order until one
  answers, the next beside a slow one, as the reader (their own proof), and joins that with
  what this station holds. Only what the person signed is shown, and only the sections they
  show on their own page.
- Writing: a like or an answer goes out as in Status and is handed to an archive of the
  person it is for. A line in a room is handed to one archive that keeps the room, and to
  the archives of the writer.

## Rooms are kept by every archive of their owner

A chat or a forum is hosted by the station it was made on. Until 2026-12-27 it was nowhere
else unless its owner shared it by hand, so it was gone with the phone. Now
(XPRS.md 10.10.1, `API-HTTP.md` `keep`):

| piece | does |
|---|---|
| `StationRoomKeep` (core) | the hosting station hands the list of the public rooms of a person to every archive the person declared: when it changed, else once a week; an archive that is away is tried again, less and less often |
| `WebChatApi._keepRooms` | the side of the archive: the signed `t:mailbox` of the person must name both stations, and the room's founding must name its host |
| `_keepers`, `mirrorPairs`, `roomServable` | all of them ask each other for what was said (`XprsGroupMirror`), not only the host |
| `onRoomSaid` | what is said at one is handed to one other at once |

A private room is not handed over, nor a public one whose owner switched sharing off.
A room made in the app gets this with the first release that carries this core.

A list of archives longer than one packet is said in several of the same `ts:`
(`XprsMailbox.pieces`, read as one by `holdersFor`). Before, a list of more than about fifteen was
not declared at all, the devices of a person cut the lists of each other at eight, and the record of a
group went to the first three.

## Files

`files/photos`, `files/music` and `files/documents` are the torrents (`X6`, `core/docs/plan-collections.md`)
the page of the person names in its `photos:`, `music:` and `documents:` lines. `ls` shows
folders and files with their size and description. `cat` shows a text (up to 256 KB); of any other
file it says what it is and gives the link that opens the folder in a browser.

- **The list** comes from a device the key of the torrent names as holding it. Files stay with
  the people who have them, so that device can be away: after three seconds the list an archive
  of the person keeps is shown (`kept=1`, `API-HTTP.md`), and it says that the device does not
  answer now.
- **The bytes** come from a holder, else from whoever an archive names for that file (`try`),
  and are shown only when they match their hash.
- **Private folders** are read as the reader: whom they are shared with sees them. An archive
  shows no list of a torrent that is private now, and a device that answers "not here" is
  believed before any kept list.
- Lists are held in memory only, 40,000 files in the whole process at most.

| piece | layer |
|---|---|
| `XprsCollectionIndexer.listing`, `XprsHistoryServer.keptCollection`, `kept=1` in `WebChatApi` | core, the archive |
| `XprsPersonSpace.files`, `bytes` | core, the reader |
| `XprsUsers`, `files/` | terminal |

## Where it lives

`core/lib/src/services/people/xprs_person_space.dart` (what there is),
`core/lib/src/services/terminal/xprs_users.dart` (folders, commands). It is a `TextWapp` written in
Dart: the text screen of every wapp draws it, so a room here works as a room of Chat.
`WappText` learned three things any wapp may use (`apps/wapps.md` 6.1): a row that is a
conversation, `cat` of a whole file, and a link to a folder of the terminal.

Tests: `core/test/users_test.dart` (one person, a phone and four archives, most of them
off), `server/test/person_wapp_test.dart` ("people as folders").

## Next

Comments under a blog post. Taking a file home from the terminal.
