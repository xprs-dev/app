# Plan: torrents that several people build, with the files in a ZX archive

> Status, 2027-01-01: accepted by the owner with the three proposals of section 10.
> All six steps are built ([torrents.md](torrents.md) sections 24 and 25) and tried with
> programs of their own on a closed network; not yet on phones, and not released. What
> differs from the text below: who may send is everybody or nobody, without the middle
> choice "chosen people"; what the owner adds from a folder is not listed in the history;
> text inside files is not read for the search; a change says by hash, not by likeness, that
> a picture is there already. Builds on
> `core/docs/plan-collections.md` (sections 2b and 2c),
> [torrents.md](torrents.md), [plan-three-archives.md](plan-three-archives.md) and
> XPRS.md 10.11.

The wish of the owner (2027-01-01): a torrent is no longer maintained by one person
alone. The administrator names people who may add files and folders, anybody may send
files that are then accepted or refused, as in Arca, and ZX carries the metadata, the
cooperation and, when the person chooses so, the files themselves.

## 1. What is there today

Read in the code on 2027-01-01. Nothing in this section was tried on devices for this plan.

| Part | Today |
|---|---|
| The list of a torrent | always a ZX archive, signed by the key of the torrent: names, sizes, hashes, descriptions, tags, thumbnails, versions |
| The files | stay in the folder they came from, listed by hash |
| Moderators | can be appointed and must accept; they can accept or refuse what was sent, nothing else |
| Sending a file | "Send a file", one file at a time, three a day for each person |
| Who writes | only the device with the key of the torrent |

What is wrong or missing in it:

1. **An accepted file goes into the list.** It is packed into the same ZX that every
   follower downloads in full. One accepted film of 1 GB makes the list 1 GB for
   everybody. This has to be repaired before cooperation is encouraged.
2. **It is read whole into memory** on the device of the owner. Not possible for large
   files on a phone.
3. **Everything waits for the device of the owner**, and the sender has to be in reach
   when it accepts. Whether something sent while the owner was away arrives later has
   no test.
4. **No folders, no reasons, no answer.** The sender is not told what became of it.
5. **The queues of moderators do not agree.** What one has decided stays in the list of
   the others.
6. **Moderators cannot add, rename, move, describe or remove** anything themselves.
7. **Private torrents have no moderators.**

## 2. Who may do what

| | Owner | Moderator | Contributor | Anybody |
|---|---|---|---|---|
| Read and download (public torrent) | yes | yes | yes | yes |
| Send files and folders for approval | | | | when the owner allows it |
| Add files and folders directly | yes | yes | yes | no |
| Describe, rename, move, remove | yes | yes | only what they added | no |
| Accept and refuse | yes | yes | no | no |
| Name contributors, stop a sender | yes | yes | no | no |
| Name moderators, public or private, hand on, delete | yes | no | no | no |

- One setting for each torrent, **Who may send files**: nobody, chosen people, everybody.
- Nobody gets a role without accepting it (XPRS.md 10.3.1).
- The roles are part of the signed list, so every device can check by itself whether a
  change counts.

## 3. One kind of change for everything

Adding a folder, sending a file for approval, correcting a title, removing something:
all of it is one thing, a **change**. It is a small ZX archive, signed by the person who
made it:

- what is added: path, size, hash, piece list, title, description, tags, thumbnail;
- what is removed, moved or described anew, with the hash it had before;
- a few words on why.

It never holds the files, only what is known about them. A folder of 5,000 photos is one
change and one decision, not 5,000 messages.

| Made by | What happens |
|---|---|
| owner, moderator, contributor | counts at once |
| anybody else | waits until a moderator or the owner accepts it, whole or in part, or refuses it with a reason |

**On the wire, with the words that exist:** the change is announced by the same `t:file`
to the `X6` that sends a file today, `file:` naming the change, and `tag:collection`
saying what it is. Accepting is `t:moderate r:<change> add:file`, refusing is
`hide:message`, roles are `grant:` and `revoke:`. Accepting only a part is a change of
the moderator that names the first one in `r:`. XPRS.md 10.11 gets the explanation, not a
new word.

## 4. The device of the owner may sleep

This is the most important decision of the plan. ZX archives grow at their end: if two
people write the same file, there are two different files. So the signed list keeps one
writer, the key of the torrent. But nobody has to wait for it:

1. A change goes to the **three archives of the torrent**. They keep it beside the list:
   it is small, and it is index, not files.
2. Whoever opens the torrent gets the signed list **and the changes that count and are
   not in it yet**. Their device checks each signature and role and shows one torrent.
3. When the device of the owner is awake, it takes the changes into the list, signs a new
   version, and the archives drop what is in it.

So a moderator adds a folder in the evening and everybody sees it, while the phone of the
owner sleeps. Arca works like this, and it fits the rule that a person never has to be
online.

- **Two changes to the same file:** the earlier one counts. The later one, made for a
  file that is no longer there as it was, is not applied and is shown to the moderators.
- **Somebody loses a role:** the withdrawal names the time from which nothing of theirs
  counts (`since:`, as in groups), so a change with a false date does not help.
- **Everything can be taken back.** The history shows who added, who accepted and when;
  Undo is a change as well.
- **Limits:** 20,000 files and 10 MB for one change, 200 waiting for approval, 3 a day
  from one stranger. Suggested numbers, set after measuring.

## 5. Where the added files come from

Archives keep the list, never the files (rule of 2026-12-07). A file of a contributor
lies at first on one device only, and that one may go away. Therefore:

- The sender keeps offering the files while they wait. A moderator looks at names, sizes
  and thumbnails, and downloads a file only to look into it.
- Accepted files are fetched by the device of the owner (on Wi-Fi, in pieces, resumed
  after a break), by the followers as today, and by devices that were allowed to keep the
  torrent.
- **Until a second complete copy exists, the torrent says so:** "Only at X1ABCD so far".
  The sender is told when it is safe to delete theirs.
- A request wakes a sleeping phone, as built for torrents in 1.17.36.

## 6. ZX as the place for the files

**What ZX already does for every torrent.** Metadata, search, descriptions, versions of
the list, signatures and the cooperation of this plan live in the list, and the list is
always ZX. They work the same whether the files lie in a folder or in ZX. Nobody has to
pack their files to take part.

**What the choice adds.** When a torrent is made or downloaded, the person chooses:

| | In a ZX archive | In a folder |
|---|---|---|
| One thing to copy, back up, put on a stick | yes | no |
| Earlier contents of a file that was changed | kept, can be brought back | gone |
| The same content twice | stored once | stored twice |
| Names and folders changed by moderators | changes nothing on the disk | files are moved |
| Other programs open the files directly | no, XPRS opens them or takes them out | yes |
| Room needed when packing what is there already | a second time, until the person deletes the originals | none |
| Films, music, photos | get no smaller | the same |

**Two archives, not one.** The list stays a small ZX of its own that everybody gets. The
files lie in a second one, the **content archive**. Otherwise everybody would have to
download everything to see the list (fault 1 above), and nobody could take one film out
of a large torrent.

**How it travels.** As now: each file by its hash, in pieces, from everybody who has it,
read straight out of the content archive without unpacking. One person may keep ZX, the
next a folder, a third only half of it; they all give to each other. An older version of
XPRS notices no difference.

**As one file.** "Save as one file" writes a single `.zx` with the list and the files. It
can go over a stick, a cable or any other way, and opens on another device without any
network; each file is checked against the signed list. This is the torrent as something
one can hand over.

**What was sent in and accepted** is kept in a content archive by the device of the owner,
also when the own files stay in a folder. Files of others are never written among the
files of the person.

**Rules for it:**

- Originals are never deleted by XPRS. After packing it says how much could be freed.
- Before packing it checks the room. Too little: it says how much is missing.
- Removed files free their room only when the archive is written again, which needs room
  for a while. So a large torrent is stored in several archives (suggested: 2 GB each),
  written again one at a time. A damaged one does not take the others with it.
- Photos, films, music and packed files are stored as they are, not compressed again.
- Never the whole file in memory; packing runs on its own thread, pauses on battery and
  goes on after a restart, like the listing of a folder does today.

## 7. Finding things

- The list already has words, tags and thumbnails. A change brings them for its files,
  so what was added can be found as soon as it counts.
- **For moderators:** the screen of a change says when a file is already in the torrent,
  by hash, and when a picture looks like one that is.
- Text inside files (subtitles, documents) is read by the device that adds them, with a
  limit, and travels in the change. It was planned in December and belongs here.
- Comments and likes on single files are not part of this plan.

## 8. What the person sees

- **New torrent:** name, folder; then "Keep the files" (in a ZX archive, in the folder)
  and "Who may send files" (nobody, chosen people, everybody).
- **On a torrent:** "Add files" and "Add a folder" for those who may; "Send files" for
  everybody else, when allowed.
- **Requests**, with a number: who, how many files, how large, a few words, thumbnails.
  Accept, accept some of them, change the folder, refuse with a reason, stop this sender.
- **Sent by me:** waiting, accepted, refused and why, safe to delete.
- **People:** owner, moderators, contributors. **History:** who did what; Undo.
- In the terminal the same: `send`, `requests`, `accept 2`, `refuse 2`, `people`,
  `history`, `undo`, `pack`, `unpack`, `export`.

## 9. Where each piece goes, and the steps

| Piece | Layer |
|---|---|
| Changes, roles, putting list and changes together, signatures | core, collections; on a worker, never on the thread that draws |
| Content archive, packing, taking out, one file | core, as one more source of files beside the folder; ZX through its public interface |
| Keeping and handing out the changes | core, archive, on every host alike |
| Screens and words | Torrents wapp, through the `hal_collections` that exists |
| Explanation in XPRS.md 10.11 | spec, first |

Everything is told by events (`core.collections`); nothing asks on a clock.

Each step is released by itself and is finished when it worked on real devices, with n5
switched off, and the load on the phone was measured before and after.

1. **Repair and measure.** Accepted files no longer go into the list, and are fetched in
   pieces to the disk. What was sent while the owner was away arrives. Torrents that
   already have files in their list go on working. Measured on a phone and on the Pi:
   packing, reading out of ZX while a film plays, writing an archive again. The numbers
   decide the sizes in section 6.
2. **Changes and roles.** Owner, moderators and contributors add, describe, move and
   remove; the three archives keep the changes; everybody sees them while the owner
   sleeps; history and undo.
3. **Sending and approving.** Files and folders, Requests, reasons, answers, the note
   about a second copy.
4. **The content archive.** The choice when making and downloading, pack and unpack,
   several archives, earlier contents.
5. **One file.** Save and open without a network.
6. **Private torrents with moderators.** Roles and changes sealed, and handed out only at
   the door of the owner and of the members who may give. Last, because today only the
   device of the owner knows who may read.

**The test at the end:** four devices. One owns the torrent and sleeps, one moderates, one
contributes, one only reads and sends a folder. The reader sees everything that was added
and accepted, before the owner wakes and unchanged after. Then a moderator loses the role,
two people change the same file, and the sender disappears after the second copy.

**Old versions** of XPRS see what moderators added once the device of the owner has taken
it into the list. The archives (n5, the Pi) have to be updated before the app.

**Not in this plan:** circles, rewards, votes among moderators, several owners. What
happens when the owner never comes back is open: moderators can go on, but nobody can name
new ones unless the key was handed on (XPRS.md 10.6).

## 10. Decided (owner, 2027-01-01)

1. **Changes of moderators count at once**, before the device of the owner has seen
   them (section 4).
2. **ZX is preselected for a new torrent** when there is room for it, the folder
   otherwise, and the person always has the choice. For a phone with its own photos this
   means a second copy until the person deletes the originals.
3. **Nobody may send files to a new public torrent until the owner turns it on.** Until
   this is built everybody may.

## 11. Step 1: what was built and measured (2027-01-01)

Built: accepted files no longer go into the list and never whole into memory; what was sent
while the owner was away arrives; the lists of all moderators agree; the sender hears what
became of it; a file is sent from where it lies, without a copy. Tried with four programs on
one computer in a network of their own, not yet on phones. On the way two faults of stations
were found and repaired ([performance.md](performance.md) 8.68).

ZX as the place for the files, three films and 2,000 small files of generated data, stored
without compressing them:

| | n5 (films of 400 MB) | Raspberry Pi 4 (films of 150 MB) |
|---|---|---|
| packing | 17 to 24 MB/s | 4 to 7 MB/s |
| adding 2,000 small files at once | 1.4 s | 1.6 s |
| reading in order | 34 MB/s | 17 MB/s |
| a jump in a film, half of them under | 20 ms | 44 ms |
| removing one film | 0.1 s | 0.2 s |
| writing the archive again after that | 2.9 s | 4.2 s |
| most memory of the program | 273 MB | 285 MB |

What follows from it:

- **Reading is fast enough** to play a film and to give files to others.
- **Packing is slow on small devices:** 10 GB take 25 to 40 minutes on a Raspberry Pi, and a
  phone is not expected to be faster. So it runs in the background, with its progress, pauses
  on battery and goes on, and new files can be used from their folder meanwhile.
- **Writing an archive again is quick.** 2 GB for each archive stands: about half a minute
  on a Raspberry Pi.
- **Memory needs a limit before it runs on a phone.** 200 MB and more is too much there;
  files have to be added in smaller groups. To be measured on a phone in step 4.
