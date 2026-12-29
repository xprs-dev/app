# Plan: three archives, an index that survives n5, and who takes the bytes

Status: decided by the owner on 2026-12-29 and built the same night. Each section
ends with what was built and what is still open. `XPRS.md` was changed with the
agreement of the owner (section 12).

## 1. Why

Torrent search was built on 2026-12-28 so that everybody asked n5. It passed
its tests and it was wrong: a client and a server. The owner: "We are
off-grid, a decentralized platform." Measured on the same night, from the log
of n5 (so whoever does not use n5 is missing from it):

| what | measured |
|---|---|
| X1 whose declaration of archives was seen | 42: 32 name one archive only, 41 name n5 |
| X6 whose declaration was seen | 2, each naming one device |
| copies of a message compared between the archives of a person | nowhere in the code |
| direct links from n5 to the archive X36XK2 (901,000 records) | 9 worked, 332 failed |
| archives a new device could reach, of 12 | 1, n5 |

Some of the 32 may be visitors of the page of n5, which names itself alone.

## 2. The rules

1. **No server.** Every device is an archive and off-grid is the normal case.
   Nothing may depend on one machine, n5 included. A feature about finding,
   keeping or reaching is finished when it works with n5 switched off.
2. **X1 and X6 work the same way.** Each is a key with a callsign, and each has
   **three archives, besides the device of the person**. The device keeps
   everything too, always, as the backup and mostly as the source: four places
   in all. The three are always-plugged stations by preference.
3. **What one archive of a person is given, the other two have as well, and
   that is checked**, not assumed.
4. **Every large archive knows who is who and who keeps whom**: callsign, key,
   and the archives responsible for it, for X1 to X6. Never the files of an X6
   and never their hashes.
5. **n5 is the canonical index, and it can be replaced.** It nominates three
   archives. When it is gone, the oldest of them stands in, until n5 is back.
6. **The file index of an X6 is a zx**, a database, not XPRS messages. Its
   three archives keep it and answer questions about it.
7. **Archives never take the binary data of a torrent.** It is with the people
   who follow it, and on devices the person named whose owners agreed.
8. **Following is hosting.** Whoever follows a callsign, of any kind, keeps what
   it publishes and gives it to others, and the archives list them as one of
   the places to get it. The three archives are the promise that something is
   findable; the followers are what makes it strong. The archives have one
   mission here: to say which devices host what.

## 3. Three archives for every X1 and every X6

- The device picks three besides itself: the ones the person named count, the
  rest are filled automatically (`XprsArchiverChoice.kAutoTarget`, 2 today).
  Reliable before fast, always plugged before a phone, not all three behind
  the same uplink where that can be known.
- One that is out of reach for a week is replaced, as today, and the two that
  remain bring the new one up to date.
- An X6 takes the three of the X1 that made it. Its owner may choose others.
  The declaration is signed by the key of the X6, names the device first and
  then the three, exactly as the declaration of an X1 does.
- The web page of a station names the station and two more it recommends, not
  itself alone.
- A new device with no archive of its own uses the ones it can reach, also on
  the LAN or over Bluetooth. Nothing in this needs the internet.

**Built.** `XprsArchiverChoice` (three; before anything else it prefers archives
that answered a visit, and one that has not answered for a day gives its place to
one that does), the declaration of an `X6` (`XprsServedCollection.archivesOf`), and
the page of a station, which offers three (`MeshService.threeArchives`). Open:
choosing other archives for one torrent has no screen.

## 4. The copies are checked

1. **At once.** The archive that takes a message, a post or a record of a
   person hands it to the other archives that person named, and notes for each
   whether it arrived. One that was away gets it when it is reached again.
2. **Regularly.** The archives of one person compare, per week, how many
   records they hold and one fingerprint over their identifiers. Where they
   differ, the missing records are asked for by the ask that exists
   (`cmd:history`). The first comparison after an absence covers the absence.
3. **Between them alone.** Only archives the newest signed declaration of the
   person names take part. How often two people write to each other is told to
   nobody else.
4. **Shown.** A person can see for their own things: 3 of 3 archives, or which
   one is behind.

The same comparison serves an X6, over the versions of its zx.

**Built.** `XprsTriplicate`, over the station interface `/api/xprs/copies`: what
is new is offered to the other archives after 15 seconds, by its identifiers
first, so what they have costs nothing more; once a day, and when one is back,
two archives compare per person and week. An archive no link reaches still gets
what is new by packet. The Archive page of the app shows the state of each. An
ESP32 station does not compare; it keeps to the asks of 12.9.9.

## 5. The directory every large archive has

One record per callsign: the key binding, the name, and the declaration of its
archives, each the original packet signed by its owner. For an X6 that is the
whole of it. A list of its files is not in it, and nobody but its three
archives fetches one.

- **Spreading.** Large always-plugged archives look for each other, from the
  announcements each already sends (13.0.5), stay in contact with several at a
  time, and pass records on as they come (12.9.8) with the regular ask as the
  repair (12.9.5, 12.9.6).
- **Reaching each other.** An archive that is asked for others gives the whole
  card of each: its announcement, its observation, its key and the Reticulum
  identity it states. A name without those is a name nobody can call.
- **Answering.** Any of them answers "who is X1ABC" and "where is X6ABC kept".
  Small stations keep only what they need and ask.

**Built, and what was wrong** (measured 2026-12-29 from a device that had just been
set up):

| fault | measured | repair |
|---|---|---|
| a name without an address | of 12 archives known by name, 11 had no key and no address: nobody could call them. Given the address, a link came up in 1 to 5 seconds | an answer about archives carries the key and the Reticulum identity of each |
| an archive that does not answer as one | 3 of 12 announced `serve:archive` and answered every visit with "not here", because the switch for their page was off | who announces an archive answers questions to the archive; the switch is for the page and the rooms |
| the same dead route again | after a link without an answer the next try took the same path, for hours, through a hub that carries no links | the path is dropped and asked for again |
| being heard taken for being reachable | 6 of 12 are 5 to 16 hops away through public hubs; packets arrive there, links mostly do not | archives are chosen by whether they answered a visit |
| one bad packet | a packet nobody could read ended the `xprs` command | it is counted and dropped |

## 6. n5 gone

**Reading never stops.** The list of n5 (who holds which callsign) is a file
named in an announcement n5 signed. Whoever has read it keeps it and hands it
on unchanged, so any archive can give it and nobody has to trust that archive:
the signature is of n5. Today a device takes it from n5 alone.

**The nomination.** n5 names its three archives as everybody does, with its own
signed declaration. Those three are its stand-ins. No special mechanism.

**The oldest stands in.** Oldest is the one n5 heard first, a date that is in
the signed list of n5 itself, so everybody computes the same order and nobody
has to win a vote. How long a station says it has been running is not used:
anybody can say anything.

**When.** An announcement older than three hours is stale (13.0.5). When two of
the three have not heard n5 for that long, they name the oldest that is there,
signed. A single device that cannot reach n5 decides nothing: it asks the next
one on the list, because the fault may be its own connection. When only one of
the three is left, that one stands in.

**What a stand-in may do.** Record new callsigns and new declarations, and
answer as n5 would. It may not take a callsign from a key the list of n5 names.
It names three archives of its own at once, the other two and one more, so that
the chain never ends with it. When it disappears, the next oldest follows.

**When n5 is back.** It first reads what was recorded meanwhile, then announces
itself, and the stand-in steps back. What the stand-in recorded stays. Where two
keys claimed one callsign during a split, the one heard first keeps it.

**No internet at all.** The archives of a village or a ship answer from the
list they have. A callsign made there is kept as provisional and is settled
when the first of the four is reached, by the same rule: heard first, stays.

**Built.** `XprsCanonical`: whoever wants to know who holds a callsign asks its
`archives`. No vote is sent: the declaration of n5 and its keys file give everybody
the same order, and the two archives that must agree are asked for the newest
announcement of n5 they hold. The list of n5 is read from any archive that has it.
n5 names its three by itself, as every station does: the ones that answered it.

## 7. Search

1. **The names** of people, groups and torrents come from the directory on the
   device or the nearest archive. This works without internet.
2. **The files.** The directory says which archives keep which X6. The device
   works out the fewest archives that cover them and asks each once, over a
   direct link. An archive searches the zx indexes it is responsible for: by
   words, by hash, by what the files carry as text, by similar bytes and by
   similar picture, which a zx database answers by itself.
3. **The answers** appear as they come. Archives that were not reached are
   shown as not reached; a search that asked 4 of 11 says so.

An archive may keep one combined index over the X6 it is responsible for, so
that a search does not open thousands of files. It keeps none of others.

**Built.** `XprsCollectionIndexer` keeps the lists of the torrents that name its
archive and forgets the others; `TorrentDirectory` and `torrentCover` say whom to
ask; `TorrentFinder` asks, and names the archives that did not answer. Found by
words, by the hash of a file, and by what a picture looks like (from the small
pictures a list carries): "Find similar pictures" on the page of a file, and `xprs
find photo.jpg`. Open: files that are alike in their bytes and are no pictures.

## 8. Who takes the binary data

A torrent may weigh hundreds of gigabytes. Archives keep its index and never
its files. The files live on the device of the person, on those of everybody who
follows the torrent (§9), and on the devices the person names for it. This
section is about the last: a whole copy somebody has agreed to keep.

- **Both sides agree.** The owner of a device (an `X3`) allows one callsign,
  with a limit: "X1ABC may use up to 200 GB". Nothing is allowed by default.
  The person then says which of their torrents that device keeps.
- **The device fetches by itself**, as anybody fetches a torrent: in pieces,
  from everybody who has them, directly where there is a way, going on after a
  break, and only on the connection and power its owner allows. The person does
  not upload to it and may close their own device meanwhile, once others have
  the pieces.
- **It is a source at once** for the pieces it has, and says so as any holder
  does.
- **The person sees the copies:** this device whole, the station at home whole,
  another 62%. A torrent with one whole copy says so plainly.
- **Ending it.** The owner of the device may stop at any time and the person may
  withdraw. The space is freed then. The only whole copy left is never freed
  without saying so first.
- **Private torrents** can be kept this way too. The owner of the device can
  then read the files; the screen says so before it is agreed.
- **Pictures and other attachments of messages are not torrents.** They keep
  their own rule and their small limits (archiver.md, "Attachments of public
  messages").

**Built.** `XprsKeepFor`, `cmd:put` with `tag:collection`; in the app under
Torrents, "Sharing" (whom this device keeps torrents for) and "Copies" (which
devices have a torrent, and "Keep on another device"). Open: a private torrent
cannot be kept this way yet.

## 9. Following is hosting

The owner, 2026-12-29: "If you follow something, you should be willing to then
host and share that data yourself." People interested in something make it
stronger, and without that a torrent is only a copy in a few named places.

| who follows | keeps and gives |
|---|---|
| an `X1` | their public posts and the pictures in them |
| an `X6` | its index (the zx) whole, and the files up to the limit of the device |
| an `X5`, public | its messages and its members, to everybody |
| an `X5`, private | the same, sealed as it is, to its members alone |
| an `X2`, `X3`, `X4` | what the bot, the station or the sensor publishes |

- **Listed.** The device tells the archives of the followed callsign that it
  hosts it, and says it again once a day; not confirmed for a week, it leaves
  the list, and with an unfollow at once. The archives name the hosts to whoever
  asks, those they heard lately first. For a torrent the announcement of a
  holder exists (12.9.2). For the others the specification has the form as well:
  hosting is a line in the directory a station keeps (10.9.1).
- **Nobody has to be trusted.** All of it is signed by its author, so a follower
  can keep it and give it and cannot change it.
- **Small devices count.** Nobody needs the whole. A device takes, up to its
  limit, the pieces the fewest others have, so that many small followers hold a
  large torrent several times over between them.
- **Within what the owner of the device allows:** a limit on space with a modest
  default, no giving on mobile data unless allowed, less on battery. Following
  a torrent of 500 GB never fills a phone.
- **Extra to the three archives, never instead of them.** Followers come and go.
  When the author and the three archives are all away, a follower next door
  still has it. That is the case that matters off-grid.
- **Never mail.** What is addressed to a person is not published, and a follower
  does not get it.
- **Private torrents.** A kept copy is given to nobody, because only the device
  of the owner knows who may have it. For members to host for members, each needs
  that list signed by the key of the torrent. The specification allows it (10.11);
  not built.
- **Fetching once is not following.** `xprs get` gives while it runs and is not
  listed.

**What this gives away.** A host is listed in public, and the `X3` of a device
leads to its owner. So a person can follow something **privately** (decided
2026-12-29, XPRS.md 16.2): then the device keeps it for them alone, gives it to
nobody and is on no list. The screen says which it is.

**Built.** `XprsHosting`: whoever is followed is served by name to anybody, and the
device tells their archives, once a day and a minute after a change. Followers of
a torrent take its rarest files (`torrentHostPick`), 2 GB on a phone and 10 GB on
a computer unless set otherwise, on Wi-Fi or a cable only. "Follow privately" is
on the profile of a person and on a torrent. A public group is served to whoever
asks, as before.

## 10. Steps

Each on a branch, each finished only with n5 off.

1. **Links between archives.** Measure why they fail (no key known, no path, a
   link with no proof) and repair it. The rest depends on this.
2. The card of an archive, and archives staying in contact.
3. The list of n5 handed on by others; the nomination; the stand-in.
4. Three archives for X1 and X6, also from the web page.
5. The copies handed on at once and compared.
6. The index of an X6 at its three archives only; the word index of everything
   removed.
7. Search in two steps, in the app, in `xprs find` and on a station.
8. Following is hosting: the listing at the archives, the pieces the fewest
   have, the limits, following privately.
9. Devices that take the data of a person.

## 11. How it is proven

An isolated network of five archives, one of them in the place of n5, and
devices of people that do not know each other. Every row passes with n5
running and again with n5 switched off.

| test | passes when |
|---|---|
| a message handed to one archive | the three have it, the sender did nothing more |
| one archive away for a day, or emptied | brought up to date by the other two; three again |
| a record damaged or left out on purpose in one copy | the comparison finds it and it is fetched |
| a new device that never met n5 | finds a person and a torrent, each with the right key |
| n5 off for more than three hours | the oldest nominated stands in, everywhere the same one |
| the stand-in off as well | the next oldest |
| n5 back | takes over; what was recorded meanwhile is still there |
| the network cut in two, one callsign claimed in both halves | one holder after they meet, the one heard first |
| a forged callsign | refused everywhere, also by the stand-in |
| search by word, by hash, by similar picture | finds a file whose X6 is at archives the device did not know |
| archives not responsible for that X6 | have its record in the directory and none of its hashes |
| no internet, a LAN alone | people and torrents of the place are found |
| a device that allowed a person 1 GB | takes that much and no more, from that person and from nobody else |
| the device of the person closed after others have the pieces | the kept copy is complete and gives |
| a new follower of an X1 and of an X6 | listed as a host at their three archives, and gives |
| the author and the three archives off, one follower on | the posts and the torrent are still found and read from the follower |
| twenty followers with room for a tenth each, the source off | the torrent is whole between them |
| an unfollow, or a follower gone for a week | off the list |
| a private follow | on no list, gives nothing |
| a follower that changed something | refused, taken from another |
| a stranger asking a member of a private group | gets nothing |
| a follower on mobile data | gives nothing unless its owner allowed it |
| 10,000 X6 | time of a search, size of the directory and traffic per day measured |

Then on real devices: a desktop, TANK2 and machines on other networks.

**What was measured** (2026-12-29, `portal/test/interop_three_archives.py`: seven
stations on a network of their own, with the hours shortened to minutes):

| | |
|---|---|
| a new station | visits every archive in reach from the announcements alone |
| left with one archive | at all three after 4 to 9 s |
| one archive away | the others have all; back, it has them after 31 to 53 s |
| one archive emptied | filled again by the others after 17 to 162 s |
| the files of a torrent | at its own archives only |
| two who follow somebody, a private device and an archive | have the words after 40 to 282 s; listed as hosts 40 s after the words were said, in the run where both were tested |
| every archive off | the follower still gives them |
| the index off | the same station stands in everywhere after 195 s, of which 180 are the waiting time |
| somebody new while it is off | known elsewhere |
| the index back | it is the index again after 95 s, and knows who joined meanwhile |

What the runs found, and what follows from it:

- **An archive for everybody hosts too, and says it over a link**
  (`POST /api/xprs/hosts`). Said with a second `t:service` it would have hidden
  its own card.
- **The declaration of the index is asked for once a day**, and once more before
  anybody stands in. A station with an old one chose another stand-in than
  everybody else.
- **Not known is not somebody else's.** An archive that had lost its records
  threw away the list of a torrent because nothing said whose it was. It keeps it
  now and asks.
- **Whoever followed a torrent before 1.17.34 gets its list at the first start**,
  because without a list nothing can be given.
- **A file a device has from elsewhere counts as held**, in every torrent that
  lists it.

## 12. The changes to XPRS.md

The owner agreed to all of them on 2026-12-29; they are made.

| section | said before | says now |
|---|---|---|
| 12.8.3, step zero | a station leans on at least two archives besides the device, three places in all | at least three besides the device, four places in all; the same for an `X6` |
| 6.4.2, primary directory | one primary; without it the majority of the archives a reader chose | the primary names three archives with its own `t:mailbox`; the one it heard first stands in after three hours, named by two of the three, until the primary is heard again; the signed list is handed on by any archive |
| 12.9.9 | the archives of a person ask each other; nothing is sent unasked | what one of them takes is handed to the others at once, and they compare count and fingerprint per week |
| 12.9.2 | an archive reads the list of files of every collection announced and notes the holder against each file | only the archives the `X6` names keep its list; the others keep its record |
| 10.11 | `hold:` of an `X6` names the device that holds it | it names the device and its three archives, as for an `X1` |
| 10.11 | a link to a collection is `https://xprs.dev/in/x6…` | an address stands alone, `X6` and the whole key, with no domain and no secret |
| 13.0.5 | the answer about archives carries each announcement and its observation | and the key and the Reticulum identity each states, so that it can be reached |
| 11.2, `cmd:put` | the sender brings the bytes | for a collection the receiver fetches them itself, from everybody who has them; accepted only from a callsign its owner allowed, up to a size |

| 16.2 and 12 | the follow list never leaves the device; a pocket phone announces nothing | following is hosting: the device is listed as a host at the archives of what it follows, unless the person follows privately |
| 12.9.2 | a holder of a collection announces it | whoever hosts any callsign it follows is listed at the archives of that callsign, in the form of 10.9.1 |
| 10.11, private | a kept private copy is given to nobody | members may give to members, checked against a list signed by the `X6` |

No new key is needed beyond `archive:`, decided on 2026-12-28.
