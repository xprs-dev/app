# Plan: a request for a torrent wakes the device that has it

Status: agreed with the owner on 2026-12-31. Nothing is built. Step 1 (section 7) is a
measurement; its first half is done (section 9), and the rest depends on the second.

## 1. Why

A torrent shared from a phone on battery could be looked into by everybody and
downloaded by nobody. `xprs torrents` showed the list at once, because an archive
keeps it, and then said "finding sources" for a quarter of an hour. The owner: nobody
should have to keep the app open or guess when somebody wants a file. Whoever wants a
torrent has to reach the station that has it, the `X3`, and that station
has to come up and give it, if that is permitted.

Measured on 2026-12-31, between a computer, the station X3N5K5 and the phone X36XK2 on
battery:

| what | measured |
|---|---|
| the phone at the hub | about every 10 minutes, mostly for 28 to 40 s |
| file links from the station to the phone after 22:13 | none opened |
| the socket of the phone to its archive (performance.md 8.21) | open, and used by the station |
| `cmd:file` of the station on that socket | answered within the same second when the phone answered: `202`, or `429` (23 times) |
| `cmd:file` of the torrent download to the phone | never sent |

## 2. What is missing

The way was designed in performance.md 8.21 and 8.22: a phone on battery keeps one idle
socket to its archive, and a `cmd:file` it accepts brings a hub up. Torrents do not use it.

1. `TorrentDownloads` opens Reticulum links to the holder and never sends it a
   `cmd:file`. A phone without a hub cannot be reached by a link.
2. The `t:mailbox` declaration is signed by the `X1` only. Nobody can learn which archives
   have the socket of an `X3`, so a request for it is left with stations that cannot
   deliver it.
3. The limits for requests (6 an hour for a known station, 2 for a stranger, 12 in all)
   count files. A torrent has many.
4. The phone leaves the hub after about 30 s, although an accepted request asks for 15
   minutes. The cause is not known.
5. The downloader says "finding sources" when the holder is known and asleep.
6. An archive does not pass on the request of a stranger to a third station: it carries what a
   person said, and requests only of its own (performance.md 8.37). A test on 2026-12-31 ended there.
7. What an archive does pass on to a station on its socket waited 16 to 76 s, for the sweep of
   the minute. `onCarry` asks for a sweep at once, and `XprsMailbox.sweepHeld` returns without
   doing anything while another one runs. Read in the code by the session "battery save", not
   tested.

## 3. How a holder is woken

1. **The `X3` says where to knock**: a signed `t:mailbox f:X3... hold:` with its archives.
2. **The downloader knocks**: a signed `cmd:file` for the first file it wants, addressed to the
   holder, given to the archives the holder declared, and to the holder itself on every
   lane that reaches it (LAN, Bluetooth).
3. **An archive with the socket of the holder passes it on at once**, without storing it and
   also for a stranger, within the limit of section 5. One without the socket keeps it and hands it over at the
   next contact, as XPRS.md 11.4 allows for a request that only reads.
4. **The holder decides** (sections 4 and 5). Yes: `202`, a hub, and it stays reachable until
   the transfer is over. No: `403`. Its owner is asked: the downloader is told so.
5. **The downloader opens its links** when the `202` is there, not before.

An archive carries the request and never the files (architecture.md 4). Every archive of the
holder can do it. No new XPRS word is planned; how "the owner is being asked" is said
with the words there are is settled before that step is built.

## 4. When a device gives (owner, 2026-12-31)

| device | gives |
|---|---|
| on power and Wi-Fi or a cable | always, without a question |
| on battery and mobile data | as its owner set it: always, never, ask me |
| on battery and Wi-Fi | the same three choices |
| on power and mobile data | the same three choices |

The owner accepted these values to start with: battery and mobile data **ask me**, battery and Wi-Fi
**always**, power and mobile data **ask me**. The setting that exists for giving on
mobile data (off or on) is taken over, so that a choice made before is kept.

**Ask me** shows a notification: who, which torrent, how large, and what the device runs on.
Its buttons are "Allow this download" and "Refuse".

- Allowed is one person and one torrent, until that download is finished, over
  interruptions and restarts.
- Nobody answers: nothing is given. When the device is on power and Wi-Fi it is given without
  asking.
- Several requests for one torrent are one notification.
- A private torrent goes to the people let in, whatever is set.

## 5. Limits

- One knock is for a torrent, not for a file. It has its own limit for each person and
  for the device, so that nobody keeps a phone awake with knocks.
- A knock costs a signature check and an answer. The hub comes up only after a yes.
- A refused person is not asked about again for that torrent for a day.

## 6. What the downloader sees

"Waking the device", "Waiting for the owner to allow it", "Refused by the owner", "Not
reachable, last heard 01:24". The same words in the wapp and in the terminal.

## 7. Steps

1. **Measure whether data on the socket wakes a phone in deep sleep.** A phone on battery, screen
   off for more than an hour, a knock at times that are not those of its own wake-ups, the
   answer timed. Beside it: why the hub goes after 30 s, and the battery used in a night.
   If the socket does not wake it, the answer comes at the next wake-up, about 10 minutes, and
   the plan is discussed again before anything is built. No push service of a company.
2. The declaration of the `X3`, and the knock in the core for every download, not for
   torrents alone.
3. The phone stays reachable until the transfer is over.
4. The setting, the notification and the words of section 6.

## 8. Finished when

- a phone asleep on battery gives a whole torrent to a device in another network, with
  nobody touching the phone;
- the same with X3N5K5 switched off, through another archive of the phone;
- each line of section 4 is seen on a real phone, with allow, refuse and no answer;
- a private torrent is refused to a stranger and wakes nothing but the check;
- the battery used in a night without requests is not more than before.

## 9. Measured so far (2026-12-31)

TANK2, build 4019622, told it is on battery, screen off, Android forced into deep Doze, XPRS exempt
from battery optimisation as on every phone that said yes at the start. A test key wrote to it
from outside through X3N5K5, so that only the line socket could carry it.

| what | measured |
|---|---|
| packets that reached the app | 4 of 4, about a second after the station sent them |
| from the knock to the sending by the station | 24, 34, 38 and 76 s, and 16 s before the phone was put to sleep (section 2, point 7) |
| the hub, asked for by hand | still there after more than 5 minutes |
| the processor | never suspended: 100% running time, held by the USB cable and by the wake lock of Termux |

So Doze does not close the socket and does not hold packets back. Whether a packet wakes a
**suspended** processor is not known: that needs a phone without a cable and without another
program that keeps it awake. It is also the likely reason why the hub of X36XK2 goes after 30 s, and
if so, a transfer has to hold a wake lock. A receipt left the phone 34 to 83 s after the station had sent the
message; the answer to a request does not wait like that, but has not been timed here.
