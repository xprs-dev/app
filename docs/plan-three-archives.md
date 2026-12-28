# Plan: three archives, an index that survives n5, and who takes the bytes

Status: decided by the owner on 2026-12-29, nothing built yet. What the code
does today is said in each section. `XPRS.md` is not changed by this plan: the
passages that would have to change are proposed at the end and wait for the yes
of the owner.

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
7. **Archives never take the binary data of a torrent.** The person names the
   devices that do, and the owner of each device has agreed to that person.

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

Today: two besides the device; an X6 names only the device that holds it.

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

Today: the archives of a person ask each other for news every 10 to 60 minutes
(XPRS.md 12.9.9). Nothing notices when a copy is missing.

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

Today: `X3N5K5` is a constant in the code (`xprs_primary.dart`) with no
successor. XPRS.md 6.4.2 says a network that cannot reach it goes on by the
majority of the archives a reader chose.

Open: which three n5 nominates. They must be always plugged and reachable, and
step 1 of the work shows which are.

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

Today: every archive that indexes fetches the list of files of every torrent
announced and builds a word index of them (`torrent_words.zx`), and a search
asks up to four archives. Both go.

## 8. Who takes the binary data

A torrent may weigh hundreds of gigabytes. Archives keep its index and never
its files. The files live on the device of the person, and on the devices the
person names for it.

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

Today: "Keep all files" exists for a person on their own device, and a server
can be configured to keep a collection. Nothing lets one person allow another.

## 9. Steps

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
8. Devices that take the data of a person.

## 10. How it is proven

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
| 10,000 X6 | time of a search, size of the directory and traffic per day measured |

Then on real devices: a desktop, TANK2 and machines on other networks.

## 11. Proposed changes to XPRS.md (not made)

The specification stays as it is until the owner agrees to each of these.

| section | says today | proposed |
|---|---|---|
| 12.8.3, step zero | a station leans on at least two archives besides the device, three places in all | at least three besides the device, four places in all; the same for an `X6` |
| 6.4.2, primary directory | one primary; without it the majority of the archives a reader chose | the primary names three archives with its own `t:mailbox`; the one it heard first stands in after three hours, named by two of the three, until the primary is heard again; the signed list is handed on by any archive |
| 12.9.9 | the archives of a person ask each other; nothing is sent unasked | what one of them takes is handed to the others at once, and they compare count and fingerprint per week |
| 12.9.2 | an archive reads the list of files of every collection announced and notes the holder against each file | only the archives the `X6` names keep its list; the others keep its record |
| 10.11 | `hold:` of an `X6` names the device that holds it | it names the device and its three archives, as for an `X1` |
| 10.11 | a link to a collection is `https://xprs.dev/in/x6…` | an address stands alone, `X6` and the whole key, with no domain and no secret |
| 13.0.5 | the answer about archives carries each announcement and its observation | and the key and the Reticulum identity each states, so that it can be reached |
| 11.2, `cmd:put` | the sender brings the bytes | for a collection the receiver fetches them itself, from everybody who has them; accepted only from a callsign its owner allowed, up to a size |

No new key is needed beyond `archive:`, decided on 2026-12-28.
