# Plan: Torrents in the command line

> Status, 2026-12-30: accepted by the owner. All five steps of section 7 are built. Tried
> on Linux with several computers on one line, on a phone (ARM 64, from its shell, not
> from Termux itself), and on a private station; what is still to be proven stands at
> each step. Step 5, one list in the window and in the terminal, is section 9. How it works now: [torrents.md](torrents.md)
> section 20.

The order of the owner (2026-12-29): the Torrents wapp becomes a command line that
is reached from `xprs` and from `xprs-server`. It runs locally: nothing is
downloaded on a server somebody is logged in to. The person chooses a folder on
their disk, and the torrents are kept there.

## 1. What works today

Tested with the program people download (1.17.34, Linux), generated files
(273 MB), and several separate home folders as separate computers.

| Asked | Result |
|---|---|
| find a torrent by words | works, 7 s. One shared a minute ago was found at the second try |
| look at what is in it | works, 23 s the first time, 8 s after that |
| download one folder of it | works, into the folder given with `--to` |
| stop with Ctrl+C, or a kill, and go on | works, all files identical |
| looking at a torrent downloaded all of it into the current folder | fault since 1.17.34, repaired |
| `get` when everything is here ended with an error, so `--keep` could not be started later | fault, repaired; another computer then got all 273 MB from the one that keeps |
| a torrent that has changed: `get` did not notice | fault, repaired |
| a file that was renamed in the torrent, or is in it twice | open: it is on the disk once, under the first name |
| a list of what is on this computer, pause, remove, updates, copies, people | does not exist |
| go on after the terminal is closed | does not exist |
| two commands at the same time | both open the same store and both are a station of their own; nothing broke in the test, nothing prevents it either |
| Torrents in the terminal of `xprs.chat` | does not exist |
| Torrents in `xprs-server` | only `collection`, which edits a list file |

## 2. How it is used

```
$ xprs torrents
Where should torrents be kept?
Folder [/home/ana/XPRS/Torrents]:
torrents> find field day
  1  Field day 2026   1.2 GB  214 files
  2  Field day songs   88 MB   12 files
torrents> get 1
Loading Field day 2026.
torrents> ls
  1  Boat trip         94 MB  whole, shared
  2  Lighthouse walk  273 MB  paused at 41%
  3  Field day 2026   1.2 GB  12%  6.1 MB/s
torrents> cd 3
Field day 2026> ls
  1  Films/           1.1 GB  4%
  2  Photos/           96 MB  whole
  3  Route.txt         101 B  whole
Field day 2026> keep on
A whole copy stays here and follows every change.
```

One line for each thing, the newest at the bottom, a number opens it. Everything
fits the 46 columns of a phone. The commands work in this folder only; no command
is added to the terminal as a whole.

| In the folder | |
|---|---|
| `ls`, `cd 2`, `cd ADDRESS` | the torrents here; into one; into one that is not here, to look at it without downloading |
| `find WORDS`, `find photo.jpg` | torrents and files, or who has this picture |
| `get 2`, `get ADDRESS`, `get Films` | download; the prompt is free at once |
| `pause`, `resume` | one, or all |
| `keep on`, `keep off` | a whole copy with every change, or only what was fetched |
| `updates notify`, `updates on` | tell about new files, or download them |
| `open FILE`, `play FILE` | with the program of this computer, films also while they load |
| `remove` | off the list; asks whether the files go too |
| `share FOLDER`, `add FILE`, `refresh` | a torrent of your own |
| `address`, `copies` | what to give to others; who has it and how much |
| `people`, `invite CALLSIGN`, `private on` | who may see a torrent of yours |
| `host 10 GB`, `allow CALLSIGN 5 GB` | what this computer gives to others |
| `folder`, `folder DIR` | where torrents are kept; another place, moving what is there after a yes |

For scripts every command works in one line: `xprs torrents pause 2`. `xprs find`,
`files`, `get` and `share` stay as they are.

## 3. Where it runs

| Started | Where Torrents runs | Files |
|---|---|---|
| `xprs torrents` (Linux, Termux) | on this computer, no login | the chosen folder |
| `xprs x1abcd`, then `cd torrents` | on this computer. The station gives the screen back to the program until `cd ..` | the chosen folder |
| `xprs-server torrents` at the machine itself | on that machine, as the user who typed it, beside the service and never in it | the folder chosen there |
| `ssh xprs.chat`, then `cd torrents` | the station searches and lists. `get` downloads nothing and shows the line to type at home | none |

**The station never has a hand on the computer.** At login `xprs` says that it
brings its own Torrents. The station can then ask for one thing: show them now. It
does not learn which torrents there are, where the folder is or what is typed, and
it cannot start a download. What the station writes meanwhile is shown on the way
back.

## 4. The folder

- Asked once, before the first download. Enter takes `~/XPRS/Torrents`, where the
  desktop program puts them; in Termux the shared storage of the phone, when Termux
  may use it.
- `<folder>/<torrent>/<path>`, ordinary files. `--to DIR` puts one download
  somewhere else, as today.
- **A file that lies there already with the right hash is taken, not fetched
  again.** Needed because the desktop program uses the same folder; without it the
  second program writes `name (2)`.
- The folder looks like the torrent: a file renamed there is renamed here, and one
  that is in it twice is here twice.
- A disk that is missing or full pauses the downloads and says so. No other place is
  used instead.

## 5. One program has the torrents

Today each command is a station of its own for as long as it runs. That becomes one
background program per person and computer, the **keeper**: the same executable, it
has the store, the network and the downloads. Commands and the folder view talk to
it over a socket in their data folder that only this person can open.

- Started by the first command that needs it.
- After the terminal is closed it goes on until the downloads are whole, then it
  ends. With a torrent that is kept or shared it stays until `xprs torrents stop`.
- `xprs torrents start on` starts it with the computer (systemd for the person, as
  the server installer does it). Off unless asked for.
- It takes 130 MB of memory (measured while sharing), the reason why it ends when
  nothing is left to do.
- While the desktop program runs, that program answers on the socket: one list on
  one computer, in the window and in the terminal (step 5).

## 6. Where each piece goes (architecture.md 3)

| Piece | Layer | Learns of changes from |
|---|---|---|
| Commands, lists, words: `apps/collections/terminal.h`, `screens/terminal.ui.json`, over the `hal_collections` it uses on a phone | wapp, Torrents 0.12 | `core.collections`, as on the phone |
| The requests of `hal_collections` (today `app/lib/wapp/hal_collections_io.dart`, which uses nothing but the core) | core; the app keeps a one-line export | |
| Keeper: socket, start, end, folder, one at a time | core, `terminal/client/` | `TorrentDownloads.changes`, the shelf |
| Local folder view: `TermShell` and `WappText` with no person behind them | core, `terminal/client/` | |
| The hand-over in a session: one word at login, one request of the station | core, `ssh_connection`, `ssh_client`, `XprsHome` | |
| Running the module: `WasmHost` and its child process, today in the server | a package of plain Dart that server and command share, beside the core | |
| `xprs torrents`, `xprs-server torrents` | app `bin/`, server `lib/cli/` | |

No new wire words, no new host call, no change to how torrents travel. The wapp is a
file as everywhere: a newer Torrents installed in the data folder is used, and it can
be taken out. No poll: the list is drawn again when a download says that it moved, at
most once a second.

Termux needs the library that runs modules, 9 MB for ARM 64, in its package.

## 7. Order of work

Each step is finished when it was used on real machines, not when its tests pass.

1. **Keeper and folder.** `xprs get`, `find`, `files`, `share` go through it; `get`
   goes on after the terminal is closed. Proof: two commands at once, a kill, a full
   disk, a folder moved, a file that is there already, a file renamed in the torrent.
2. **The wapp in the terminal.** `xprs torrents` with find, get, ls, cd, pause,
   resume, keep, remove, folder. Proof: two computers on different networks, and
   Termux on the bench phone. The phone is done, from its shell; two networks are not.
3. **In a session.** `cd torrents` at a station with `xprs`; looking only with `ssh`.
   Proof: on a private station, a file of 1 GB, and nothing of it on the disk of the
   station. Done on 2026-12-29.
4. **`xprs-server torrents`**, and the rest of the commands: own torrents, people,
   copies, hosting. Proof: a server without a screen that keeps a torrent and gives
   it on while n5 is off. Done on 2026-12-30 on a private station with four computers:
   the one that made the torrent was off, another one had all of it from the server.
5. **One list with the desktop program.** Proof: started in the terminal, seen in the
   window, paused there.

A step reaches people with a release, and `xprs.chat` with an installation on n5.
Both are asked for separately.

## 8. To be decided

| Question | Proposed |
|---|---|
| Do torrents go on after the terminal is closed? | Yes, until they are whole. Kept and shared ones until they are stopped |
| Does a torrent downloaded here give to others, as in the app? | Yes while the keeper runs, with the limit of the app (10 GB for torrents one follows). `host 0` ends it |
| May somebody with plain `ssh` search torrents on the station? | Yes, search and list, never download |

## 9. Step 5: one list in both (2026-12-30)

What stood in the way: the window keeps its list in the profile, encrypted with the key
of the person; the keeper keeps its own beside it, open. Both load into the same folder
and wrote the same `<file>.part`, with nothing that stopped them from doing so at once.

The first design let the window take over from the keeper and read its store as well. It
would have needed the keys, the file index and the door of the keeper inside a program with
a profile of its own. Built instead: **both run, each with its own store and key, and say
to each other what they have.** For the person it is the same.

| Piece | Layer | Learns of changes from |
|---|---|---|
| `TorrentTwin`: what the other one has, beside our own; a request about a torrent of the other one goes there | core, `collections/torrent_twin_io.dart` | `listChanges`, `jobChanges`, `TorrentDownloads.changes`, sent over the socket |
| `TorrentWindowLink`: the window joins the keeper, starts one when the command has torrents, joins a later one | core, `terminal/client/` | the socket appearing in the folder (a watch), its end |
| Turns: `before`, `othersFirst`, `wholeThere` | core, `torrent_downloads_io.dart` | what the other one says; the window claims a file before it loads it |
| Screens and the wapp | not touched | `core.collections`, as before |

- A torrent both have is shown once, as the window has it. A file both want is loaded by
  the window; the keeper stops, and takes it from the disk when it is whole. Pause, go on
  and remove act in both.
- Window closed or killed: the socket ends, the keeper goes on with what is its own, from
  the pieces on the disk. The torrents of the window are no longer listed; the terminal
  says how many there are, in one line.
- `window.lock` is held by an open window. A keeper that starts then waits up to 10 s for it
  before it loads anything.
- A private torrent of the terminal stays with the keeper, whose callsign was invited.
- `folder` chosen in the terminal counts for its torrents, not for those of the window.
