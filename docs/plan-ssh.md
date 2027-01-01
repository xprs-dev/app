# Plan: the SSH bridge, xprs.chat in a terminal

> Status: login, new identities, the shell and the Bridges page are built
> (rebuilt 2026-12-23), and wapps run in it as text, Chat first.

## The goal

`ssh xprs.chat` opens XPRS in a terminal: chat, the blog, groups, files and
bots, step by step, as on the phone. It should be as easy to take part as it is
to type that line.

## Decisions

- **You log in with your private key.** `ssh x1abcd@xprs.chat`, and the password
  is the nsec. The same key signs, as on the phone. There is no password of its
  own, nothing to set up in the app, and no copy of anybody's key on any
  machine (user, 2026-12-23; the two passwords below came later).

  For two days an archive kept the key locked under a password that the phone
  set. That is gone, and a station deletes what it still had (`TerminalDoors`).
- **A password of your own, if you want one** (user, 2026-12-25). Pasting the
  nsec at each login is a lot of effort. Somebody who is logged in types
  `password set`, and this station then keeps their key, locked under that
  password. Section A2 says how. The nsec still logs in, always.
- **The same password from the app** (user, 2026-12-25). The person sets it on
  their phone, and a server where they never were lets them in with it. The
  locked key is an XPRS file, kept by archives like any other, that only the
  servers the person allows can begin to open. Section A3.
- **Without a callsign you are new, and get an identity.** `ssh xprs.chat` draws
  one, shows its key once, says how to come back, and lets you in as that.
- **The key in the clear is in memory only**, while a session of that person is
  open: in no store, no log and no other station. What a station keeps for a
  password (A2) is locked. The server service keeps its memory off the
  disk (`MemorySwapMax=0`, `LimitCORE=0`).
- **Our own SSH server, in the core.** No OpenSSH and no system accounts: the core
  answers every step (D2).
- **No Telnet.** It is not encrypted, and what is typed at the login is the key
  itself. It was built while a login was a password, and is removed.

## A. Logging in

| Typed | What happens |
|---|---|
| `ssh x1abcd@xprs.chat` | the client asks for the password: the nsec |
| `ssh xprs.chat`, or any name that is no callsign | a new identity (B) |

- An SSH client without a user name sends the name of the account on that
  computer (`brito`, `root`), so "no name" cannot be told from a name. A name is
  somebody when it has the shape of an `X1` callsign or is an issued one the
  directory knows (`TerminalKeys.isCallsign`); everything else is a newcomer.
- The key says who it is. The name typed is kept when it belongs to that key (a
  longer label, an issued callsign), else the callsign the key derives is taken.
- **A callsign is short, so a key can be searched for that derives somebody
  else's.** One whose callsign the directory gives to another key is refused.
- Anything that is no nsec is tried as a password they chose here (A2). What
  opens nothing is refused after 2 s, with one line that says what to type. A key
  has 256 bits and cannot be guessed; guesses at a password are counted (A2).
- The key goes when the line does: logout, a dropped connection, or 30 minutes
  with nothing typed.

## A2. A password of your own

| Typed | What happens |
|---|---|
| `password set` | asks for the password twice, hidden, and locks the key under it |
| `password` | says whether there is one |
| `password remove` | deletes the locked key; the nsec is needed again |
| `ssh x1abcd@xprs.chat`, then the password | opens the key for that session |

**The rule.** 8 to 64 characters that every keyboard has, with an uppercase
letter, a number and a special character; or four different words or more, 20
characters in all, which need none of these. Refused as well: the words everybody
tries (`Password1!`), the callsign inside it, fewer than five different
characters.

**How the key is locked** (core `TerminalPasswords`):

1. The password is repeated a random number of times, so that the text is longer
   than 50 characters: the fewest times that reach it, or up to five more. How
   many times is written nowhere.
2. That text seals the key as NIP-49 does: scrypt (2^16, 64 MB) and
   XChaCha20-Poly1305 (reticulum-dart `Nip49`).
3. The sealed key is locked again (AES-256-GCM) under a secret of the station,
   `terminal/passwords.pepper`, that is in no store. The store alone,
   `terminal/passwords.zx`, opens nothing.

At login the station tries each possible number of repeats: six slow keys, about
two seconds. Whoever holds both files has to do the same for every
password they guess.

**Guessing at the door** (`GuessGate`): five tries two seconds apart, then one a
minute, and after twenty wrong in a row every password for that callsign is
refused for six hours. Ten wrong passwords from one address in an hour stop
that address for the hour. The count is kept with the locked key, so a restart
forgets nothing. The nsec logs in whatever the count says: nobody is locked
out of their own account by somebody else guessing.

**Nothing says who has a password.** A wrong password and a callsign that never
set one get the same words after the same work.

**Kept on this station only.** Never served, aired or handed to another station.
A password set at a terminal is for that station; one set in the app is for the
stations chosen there (A3). Whichever was set later counts.

**What it does not change.** The station sees the password and the key in memory
at login, as it sees the nsec today. The password protects what lies on its
disk, not against the station itself.

## A3. The password set in the app

    phone    locks the key under the password (A2, steps 1 and 2)
             puts it in a box for each station allowed, publishes the file
    archives keep the file and its description, as of any file
    server   somebody logs in as X1ABCD: finds the newest file, opens its own
             box, keeps what is in it as its own password entry (A2, step 3)

**The file** (core `LoginFile`): `login.json`, described by a signed
`t:file tag:login name:login.json` without `d:`. No new word on the wire: it is
found with `cmd:history kind:file only:<callsign>` and fetched with `cmd:file`
(`XprsFileCatalog`).

**Two locks.** Anybody can have a copy of a public file, for ever, and a private
key cannot be changed. So the password is not all that protects it: the locked key
lies in one box for each station, sealed with AES-256-GCM under a key that only
that station and the person can compute (ECDH of the two keys, HKDF). Who is
neither cannot try a single password. A new password does not call old copies
back, but they stay in their boxes.

**Which stations.** xprs.chat (`X3N5K5`) by default, and up to seven more by their
callsign. The person opens their own boxes, so a station is added or taken away
without the password. One that was taken away sees the newer file without a box
and forgets the key. *Remove* publishes a file with no box at all.

**The password.** The app proposes five words drawn from 2048 simple English ones
(55 bits), and refuses its own rule only below 12 characters. An estimate for
somebody who holds the key of the station and the file, with a hundred strong
graphics cards (7126 scrypt a second each at 2^14, a published hashcat figure;
a quarter of that at 2^16; six repeats to try): a password people think of
(about 28 bits) falls within an hour or two, five random words hold for
thousands of years.

**Finding it** (core `TerminalLogins`):

- A description that passes by (deposited, handed on, heard) is fetched then,
  while the phone is most likely there. The phone also hands it to each allowed
  station directly.
- At a login the archives are asked, beside the first try of the password: at most
  once in ten minutes for a callsign, or after one minute when they had nothing.
  After a wrong password the station waits for that search, 15 seconds at most,
  and tries again when it brought something newer. A callsign with a password and
  one without go the same way, so the time a refusal takes tells nothing.
- The phone says it again with its daily decoration, and as soon as the internet is
  back when it was away.

**What a stranger can send** is bounded: 8 KB a file, eight stations, a cost of
2^14 to 2^16 only (a key that asks for 2^20 would take a gigabyte of the server),
a date ahead of the clock counts as now, and a file whose key is not the one
that signed its description is dropped.

**What stays.** An allowed station sees the key while the person is logged in, as
with the nsec. Whoever takes over such a station has its key, and then only the
password protects the file.

## B. A new identity

`XprsNewIdentity` (core `services/people/`) is the one component that draws an
identity; the welcome page of the app uses it too.

1. The terminal greets like a bulletin board: the name in large letters, where one
   is, who is here (`TermWelcome`, 40 columns, a phone held upright). Only Enter
   asks for an identity.
2. It draws a key and asks the directory whether its callsign is free: the
   leases this station holds, then hub1. Taken, it draws again, six times at
   most (a clash is one in a million). A callsign it gave out stays reserved for
   30 minutes, so two people at once never get the same.
3. The terminal shows the callsign, the nsec, that it is shown only this once,
   and the line to type to come back.
4. Enter says it is saved. The key goes off the screen and the scrollback, the
   signed `t:identity` enters the directory like any other, and the shell opens.
   Somebody who leaves before that has taken no callsign.

**Against programs that scan the internet:** an identity is drawn only for a real
terminal (a program that sends a command gets one line and goodbye), at most 10
an hour from one address (one /64 for IPv6) and 200 an hour in all.

Only a server open to everybody takes newcomers. A phone or a desktop lets in its
owner and the callsigns they list, with their own key.

## C. In the app

Bridges, SSH, the first entry:

- **Your account** (X1): the command to type; the password (set, change, remove)
  and the stations it works at; that the private key works too, and a button
  that copies it.
- **This device** (X3): one switch, off by default; port, other callsigns and the
  host key under Advanced.

## D. Where each piece goes (architecture.md 3)

| Piece | Layer |
|---|---|
| SSH server, listener, limits | core, `services/station/ssh/`, `services/terminal/` |
| Keys of open sessions, the fourth signer of the publisher | core, `TerminalKeys` |
| A password of their own: the rule, the locked key, the count of guesses (keys and a store, architecture.md 3 rule 2) | core, `TerminalPasswords`; the container in reticulum-dart, `Nip49` |
| The file of a password set in the app, and publishing it | core, `LoginFile`, `LoginWords`, `XprsLogin` |
| Finding such a file at a login | core, `TerminalLogins` |
| Drawing an identity | core, `XprsNewIdentity` |
| The door and the shell | core, `TerminalDoor`, `TermShell`, `XprsHome` |
| A wapp's screens as text | core, `lib/src/services/wapps/text/` |
| What a person may read and say | core, `XprsPerson` |
| Running the module for a person | server, `lib/wapps/` (`WasmHost`, `PersonWapp`, `ServerWapps`) |
| Settings | core, `XprsTerminal`; a server from its config (`ssh_port`, `ssh_public_port`) |
| The page | app, `lib/bridges/terminal_page.dart` |

A phone may not open ports under 1024, and a server usually has its own OpenSSH
on 22, so the door listens on 2222 and the router maps the public 22 to it.

## D2. The SSH server

Written in the core (`services/station/ssh/`), only what a terminal needs,
on the crypto the core already carries for Reticulum:

| Part | What it does |
|---|---|
| Transport | version line, binary packets, `curve25519-sha256` key exchange, `ssh-ed25519` host key, `chacha20-poly1305@openssh.com` and `aes256-gcm@openssh.com`, rekey after 1 GB or an hour |
| Login | `password`, where the person pastes their nsec; a newcomer is let in at once (`none`), so the client asks nothing. `publickey` is written and tested, not offered: nothing enrols keys |
| Session | one `session` channel per connection: `pty-req`, `window-change`, `shell`, `exec` for single commands; flow control by window |
| Refused | port forwarding, agent forwarding, X11, `subsystem` (no SFTP at first) |

- **The host key** is an Ed25519 key of the archive, kept like the `X3` key.
  Its fingerprint is shown on the station page and in the app before the
  first login, and published as an `SSHFP` record for the name the names
  keeper holds (`<callsign>.xprs.dev`), so `VerifyHostKeyDNS` works.
- **Tested against real clients**: OpenSSH, PuTTY, Termius and the Android
  ConnectBot, plus a conformance run with OpenSSH in `-vvv` for every
  cipher listed.
- **The parsing runs per connection with bounded buffers**; a packet over
  35,000 bytes or a stalled handshake (30 s, one-shot deadline) closes the
  connection. Section G has every limit of the door.

## D4. The shell, and wapps as text

A Linux-like shell (`TermShell`, `TermLine`): folders, `ls -l`, patterns, Tab,
history. Folder names are taken in any case and as far as they are typed
(`cd glo`). Names with spaces are shown in quotes, and Tab writes them so. The rooms
by range are called `global`, `regional` and `local` here, easy to type (user,
2026-12-26). What is in it (`XprsHome`):

- **one folder per wapp**, the same `.wapp` the app installs. The host names none:
  a server offers the packages in its `wapps` folder (`ServerWapps`) and no others.
  They are loaded and unloaded while it runs (user, 2026-12-26): an owner of the
  station with `set /settings/wapps/games off`, its administrator with `xprs-server
  wapps unload games` or `wapps load FILE.wapp`. Unloaded is a file named
  `.wapp.off`. The program brings a few along and puts them there once
  (`supply`): one that was deleted stays away, one that is off stays off;
- **`/settings`**: `set name NewName`, `set about ...`, `cat key`, and `cat nsec` for
  the private key, to save it. A look at the folder does not show it. `password` says
  whether one is set. A new person finds both in the first menu, and who leaves the
  first visit without having looked at the key or set a password is told once (user,
  2026-12-27): many try it out once, like the account and want to keep it.

**A wapp's command works in its own folder, nowhere else** (user, 2026-12-26). Typed
somewhere else, the person is told which folder it works in and nothing is done. No
command for the whole terminal is added without the user agreeing to it first.

**`ls` says what each thing is**, one a line: name, type, value. Blue goes in, green
does something (an action of the wapp, run by its name), white can be changed with
`set`, dim cannot, yellow has news; an unset value reads `(empty)`. Colors are the
shell's (`paint`, `rich`, `bad`, `good`, `tell`), so every wapp has them, and
everything fits 40 columns (`wrap`; `TermLine` edits a line over several rows).

**One wapp, two screens.** `WappText` (core `lib/src/services/wapps/text/`) is the CLI
column of `apps/wapps.md` 6: it reads the wapp's declared screens, takes the
messages it sends to them (`ui.rooms.set`, `ui.convo.msg`, `ui.prompt`, ...) and
sends back the commands a phone screen sends (`rooms_open`, `rooms_send`).
Conversations are folders, options are files, an action is `do <name>`, a prompt is
asked on the line.

**In a room you just write** (user, 2026-12-23): Enter says it, what others say
appears by itself, `ls` lists the messages (`ls -100`, `ls *radio*`), the prompt is
`global> `. A line is a command when it begins with `/` (an unknown one is never
posted) or is `ls`, `cd ..` or `like 13:23:59` in exactly that form.

**The commands are the wapp's own** (user, 2026-12-23): `like`, `reply`, `edit` are
declared by Chat (`screens/terminal.ui.json`), run by Chat (`chat/cli.c`) and
completed with Tab by Chat, over the header every wapp can use
(`apps/sdk/wapp_cli.h`, `apps/wapps.md` 6.1). A message is named by when it was
said: `like 13:23:59` today, `like 2026-12-21 13:23:59` another day. The terminal
decides nothing: rooms, replies,
corrections and moderation are the module's, unchanged and byte for byte the one
the app ships (`person_wapp_test.dart` checks that).

**Whose wapp it is.** On a server many people use one at the same time, so each
session has its own instance (`PersonWapp`) and every question it asks is answered
for that person (`XprsPerson`):

- what they say is composed by `XprsSend.post(as:)`, signed with their key and
  handed to the station's visitor door (`/api/xprs/send`, in the process), which
  checks it like any visitor's;
- they read the rooms this station shows visitors, open and public groups, groups
  they are in, and their own mail, wherever it is kept (D5);
- **the database of the wapp is in memory** and goes at logout: it holds private
  words that were opened. Their mail is read back from the copies on the disk of the
  station (D5) at the next login, and a conversation when they go into it;
- it does not subscribe to `xprs.message`: mail for the owner of the station would
  count as delivered when only a stranger is listening;
- words from others are printed without control characters (`TermShell.safe`).

**One message a minute** per person, over all their sessions and logins
(`XprsPerson.pace`), corrections included. In exchange a public room set to
"asked" takes what is said in the terminal; one set to "nobody" does not.

Not in a terminal yet: founding, joining and running groups, private groups (their
reading key is kept on the member's device), files, hidden text.

## D5. E-mail, and the archives of the person (2026-12-26)

**Their archives come first.** At login the station looks up what they declared
(hub1 first), visits each of those archives as them, and adds what it finds to
what it holds itself. Nobody waits: the shell is there at once, and a line says how
many messages came from which archive. While they are here the archives are asked again
every 2 minutes, the pace of a phone somebody is looking at, and when the inbox is opened.
What they say, like, correct or set goes to
the same archives (architecture.md, "Whoever is logged in on a station uses their
own archives").

**The Emails wapp** is the one of the app, with its own commands (`emails/terminal.h`):

| Typed in `/emails` | What it does |
|---|---|
| `ls`, `ls inbox` | folders with what is unread; the mails of one |
| `read`, `read 13:23:59` | the next one not read; that one |
| `reply`, `write name@example.org`, `forward 13:23:59 name@example.org` | asks for the subject, takes the text line by line (a dot ends it), shows it, sends after `y` |
| `send 13:23:59` | sends a draft, or one that did not go |
| `attachment 1` | shows a text file; others open in the app |
| `delete`, `move`, `spam`, `unread`, `folder`, `find`, `check`, `address` | |

- Markdown is shown as written, and sent as written: whoever reads the mail in the
  app or a mail program sees it formatted.
- A mail that is left halfway stays in Drafts until the logout.
- Text that is not sealed yet is in memory only (`/dev/shm` while it is written).
  Once sealed, a mail goes out whether or not the person stays.
- Between logins the station keeps which mails were read, moved or deleted, by
  identifier, locked with the person's key (`PersonKv`): no subject, no address.
- One message a minute, and the limits of the e-mail server, as for everybody.
- The address and the way out are those of the first archive they declared that is an
  e-mail server (`email` in its `/api/services`), else of this station or its default.
- An identity made in the terminal writes only inside the domain for its first 3 days
  (user, 2026-12-26): whoever makes identities to mail strangers is not let out.

Not there yet: attaching and downloading files, and the same folders and read marks
on the phone.

**Their messages are copied to the disk here** (user, 2026-12-27): there is room for
millions. What an archive gives a person is filed in the archive of this station
exactly as it was signed, sealed or in the open (`XprsPersonArchives.keep`), so the next
login reads the disk and asks each archive only for what came since. The first time
the whole mail is copied, page by page, behind the login. What somebody reads in
`/users` is copied the same way. Two things never are: files and other binary data, which
would fill the disk, and what is said in a room that its own station shows only to its
members, because here others would see it. Opened private words are in memory only.

## D6. Notifications (2026-12-27)

The bell of the app, for a terminal. Asked for by the user: a summary at the login of
up to 10 lines, and a folder where `ls` shows what happened.

| Where | What |
|---|---|
| end of the login | `New since your last visit`, at most 10 lines, one line each; with nothing new the last three things |
| `/notifications` | `ls` the newest 20 (`ls -50`, `ls *anna*`), new ones with `*`; `cat 3` one of them whole and the folder to go on in |
| `/chat` | `2 new` beside who wrote while the person was away, until the conversation is opened |

What is in it: private messages, e-mail, likes, answers, mentions (`@CALLSIGN`), and in
the games who passed them on a board. What a game writes to another player is a private
message already. Several messages of one person are one line, and so are the likes of one post.

- **Noted as it is heard** (`XprsNotices`, core `services/people/`): one keyed lookup for a
  packet that points at another one, and only for callsigns that use this terminal. A
  login searches nothing. The signature is checked; a like taken back, or words
  withdrawn, go. The newest 60 of 30 days are kept.
- **What was seen** is kept by identifier, locked with the key of the person. New is what
  was not shown before, not what is younger than the last visit: a message that reached
  its archive days late is new when it comes. What did not fit in the 10 lines stays new.
- **Context is said**: in the global chat, in a group, in a post; `cat` says when a private
  message was signed but not sealed. A closed group is named, never quoted.
- Measured on 320,000 packets: login 134 ms, a thousand packets heard 130 ms
  (`tool/scratch/notices_time.dart`).

Not there yet: likes and answers to public posts that reached neither this station nor an
archive of the person, and what was read on the phone still counts as new here.

## E. Order of work

1. Done: the SSH server and the shell.
2. Done: login with the nsec, new identities (2026-12-23).
3. Done: wapps as text, Chat first; reading, writing, settings (2026-12-23).
4. Next: more wapps, each by the host calls it needs; the same terminal on a
   desktop and on the server itself, without SSH; a phone's own wapps through its
   own engine (today its door shows only the settings).

## F. The `xprs` command (2026-12-27)

`xprs x1watt@xprs.chat` is `ssh x1watt@xprs.chat` in a program of our own: the
same door, the same port, the same screens. It exists so that a session can
later carry more than a terminal (a file, music played on the speakers of the
person), which `ssh` cannot do. Everything is pure Dart, no library of the
operating system.

| Typed | What happens |
|---|---|
| `xprs x1watt@xprs.chat` | the account X1WATT at that station |
| `xprs x1watt` | the same at the meeting point, `xprs.chat`, over Reticulum |
| `xprs x1watt@x3abcd` | a station by its callsign, wherever it is, over Reticulum |
| `xprs xprs.chat` | the identity in use on this computer; with none, or after a no, a newcomer (B) |
| `xprs x1watt@host -p 2222`, `host:2222` | another port |

**Decisions (user, 2026-12-27):**

- It stays an SSH connection to the same address as `ssh`: `xprs.chat` is the
  meeting point for both. Streams (music, files) ride the same connection as
  further channels beside the terminal.
- Login: an identity kept on this computer first (the profile of the desktop
  program), nothing typed; with none, and a callsign named, exactly as `ssh`:
  the nsec, or the password set for SSH (A2).
- `xprs x1watt` without a station is to go over Reticulum to the meeting
  point, with SSH as the other way; either can stand in for the other.
- Music comes from the archives of the person, or from what was downloaded or
  added on the computer; a wapp does that, and it is not started yet.
- Order: Linux first; the terminal over SSH, then over Reticulum, then a
  stream with a file, then music, then Windows and macOS.

**Where each piece goes (architecture.md 3):**

| Piece | Where |
|---|---|
| The SSH packet under AES-GCM, key derivation: shared by both halves | core, `SshPackets`, `SshKeys` (`station/ssh/ssh_packets.dart`) |
| The client half: key exchange, login, one session channel | core, `SshClient` (`ssh_client.dart`), pure: bytes in through `feed`, out through `send` |
| Its socket, and any other line that carries it | core, `SshClientIo`, `SshLine` |
| The way over Reticulum: into the network at a hub, a link to the station, its channel | core, `XprsRnsLine` (`terminal/client/xprs_rns_line_io.dart`) |
| The door over Reticulum | core, `TerminalRns` (`terminal/terminal_rns.dart`), opened by `TerminalDoors` with the port |
| Limits and deadlines of every way in | core, `DoorSeats` (`terminal/door_connection.dart`) |
| Bytes in order over a link | reticulum-dart, `RnsChannel` (RNS Channel and Buffer) |
| What was typed, the stations whose key was accepted, the identities of this computer | core, `XprsTarget`, `XprsCommandLine`, `KnownStations`, `LocalIdentities` (`terminal/client/xprs_command.dart`) |
| The keyboard, the screen, the questions | core, `XprsCommand` (`xprs_command_io.dart`) |
| The program | app, `bin/xprs_cli.dart`, built by `tool/build_cli.sh` into the desktop bundle as `lib/xprs-cli` |
| In Termux on Android | app, `tool/build_termux.sh`; installed with `curl -fsSL https://xprs.dev/termux/install.sh \| sh` (website repository, `termux/`) |
| Its updates | core, `XprsSelfUpdate` (`terminal/client/xprs_self_update_io.dart`), over a link of `XprsRnsLink`; [updates.md](updates.md) 5.4 |
| `xprs` in a terminal reaching it | app, `linux/runner/main.cc`: a launch with any word that is not a link is handed over before the window starts |

- **The key of the station** is asked about once ("Is this the station you
  meant?") and kept in `known_stations` in the data folder of the desktop
  program; a key that changed is refused and nothing is sent.
- **Nothing typed at the password question is shown, kept or logged.**
- **The identity of this computer (step 2).** The station signs what a person
  writes with their key, held in memory while they are connected (A), so a
  login that only proved the key would give a session that cannot write. The
  program therefore reads the key of the profile of the desktop program
  (`profiles.json`, `keycache-<profile>.json` in the data folder) and sends it
  as the login, exactly as when the nsec is typed; every station takes it
  today. Rules:
  - a callsign named picks the profile of that name; none named picks the
    profile in use in the desktop program;
  - the first time at each station it asks ("Log in as X1WATT with the
    identity kept on this computer? Its private key is sent to ..."); the yes
    is kept beside the key of the station in `known_stations`, as the callsign
    only. A no logs in as before (password question, or a newcomer). A station
    whose key changed is asked about again;
  - the key is read after the station proved its own key
    (`SshClientAsk.login`), is never shown and never written by this program;
  - a profile locked with a password of its own has no key file: the login is
    asked as with `ssh`;
  - `xprs new@xprs.chat` is a newcomer whatever this computer holds.
  A login in which the key never leaves the computer needs the station to ask
  the computer for each signature over the connection: not built.
- **The keyboard is read in one place** for the whole run; questions and the
  session take the keys in turn. Ctrl-C, Ctrl-Z and Ctrl-\ go to the station
  as keys. Enter then `~.` closes a connection that hangs. A hang-up or a kill
  leaves in order, so the terminal reads keys its own way again.
- **Waits are events:** the shell being open and the end of the connection
  are futures of the client; the size of the terminal comes with the signal
  that says it changed.
- **The person is told what is going on (2026-12-28).** While the station has
  the word (connecting, a password being checked) one line counts the
  seconds; a one-shot second, armed only during such a wait. A station silent
  for 60 s after that is given up with the reason and the other way to try.
  Ctrl-C leaves at any moment, and a station that closes while somebody types
  is heard at once: the question is not awaited by the packets that follow.
- **Login time.** A connection has three minutes to log in (`DoorSeats`):
  fetching a password from another program on a phone takes more than one.
  The time a station spends checking a password is not counted (G).

**Over Reticulum (step 3).** The same SSH connection, its bytes on the channel
of a Reticulum link instead of a socket: login, station key, limits and later
streams exist once.

- **In.** The program is a leaf node of its own: it connects to the `/rns` of a
  hub (the way browsers take, port 443) and opens a link to the station's
  `xprs/wapp` destination. It starts no core and touches no radio or LAN.
- **The door.** A request for `/xprs/terminal` on that link is answered `true`,
  and both sides write SSH to stream 0 of the link's channel; `closed` or
  `full` otherwise. No new destination, so nothing more is announced.
- **Which way.** No station named: Reticulum, then SSH. An address: SSH, then
  Reticulum. A callsign (`X3ABCD`): Reticulum only. A port typed: SSH only.
  `--rns` and `--ssh` allow one. A change of way is said on a line.
- **Who answers.** The hub's own station is known by the hub's certificate and
  the SSH key accepted before (one entry for both ways). A station named by
  its callsign first proves it (`/xprs/prove`), before a login is sent.
- **Limits.** Reticulum does not say where somebody is, so all who come that
  way count as one place: 24 seats of the 64, and one count of wrong
  passwords and new identities. Somebody trying passwords over Reticulum can
  so delay the password logins of others there; a login with the key never
  waits.
- **The way back.** A hub sends a quiet client (a browser, this program) only
  what belongs to its links, by a table of where each link came from. It kept
  the last 512 noted, and on n5 a login that waited 6 s for its password check
  was pushed out by the links passing by, so the answer went nowhere. It now
  keeps 4,096 in the order of last use, either way (`RnsTransport`,
  `link_way_back_test.dart`).
- **The end.** A link without any packet for five minutes is closed with its
  session (the client says it is there every two minutes).
- `XPRS_HUB=wss://example.org/rns` names another hub for callsigns.

**Done (step 1):** the terminal over SSH on Linux. Tests: core
`ssh_client_test.dart` (our client against our server: password, newcomer,
refusals, a station key refused, 3 MB across the window, new keys exchanged in
the middle), `xprs_command_test.dart`; the server tests with OpenSSH still pass
on the shared packet code. **Done (step 2):** the login with the identity of
this computer, checked against the live station with the kept test person
(asked once, then nothing asked; a no gives the newcomer page). **Done (step
3), not on a public station yet:** two private stations, a hub and one that
only dials it; core `terminal_rns_test.dart`, reticulum-dart
`rns_channel_test.dart`, and 40 kB both ways with Python Reticulum
(`tool/interop_python/channel_echo.*`). **Not yet:** streams, Windows (a window program has no console there:
a console program beside it), macOS (no build of the app exists).

## G. Attacks on the door (2027-01-01)

Asked for by the owner after a night at the live door: a program that logged in
as `root`, was let in as a newcomer and then sent one command after another over
the same connection for hours, and programs that connected, said nothing and
kept their seat for three minutes. The door has 64 seats, so a few addresses
could have filled it, and nothing slowed anybody down. All of it is core
(`DoorSeats`, `DoorPenalties`, `SshConnection`), the same for the port and for
Reticulum, with no clock of its own: every limit is a count at the moment
somebody comes, or a one-shot deadline.

**How far a connection has come** (`DoorStage`), and how long it may take:

| Step | Until | Time |
|---|---|---|
| handshake | the station has shown its key | 30 s |
| login | the key or the password was right; a newcomer has opened a terminal | 3 min from the start |
| newcomer | Enter at the welcome: an identity is made | 10 min from the start |
| inside | logged in, or the new key is on the screen | 30 min without a key pressed, as before |

- **The time a person needs is never the time of the handshake.** On a first
  connection the client shows the key of the station and asks whether to go on,
  and until the answer it sends nothing. The first version counted that as
  silence: whoever read the question for more than 30 s was cut off before the
  password was asked (proven on the live door after the owner could not log in),
  and the door went back to the old program the same morning. It had been tested
  with attacks and with clients that accept every key at once. The bench now has
  people as well (`people.py`: slow at each question, with slips, with several
  windows, from an ordinary address), and it runs before any change of the door
  is installed.
- **Login worked, and the screen stayed blank** (owner, the same day, and not a
  fault of the limits: the old program did it too). Their device loses packets
  over 1480 bytes and nobody reports it. Everything in a login is small; the
  first screen filled a packet of 1500 and was sent again and again. The door now
  writes pieces of at most 1200 bytes (`DoorListener.pieces`), each a packet of
  its own. On a Linux server `net.ipv4.tcp_mtu_probing=1` does the same for every
  other port after about 3 s; n5 has it since. An account with little on its
  screen never shows this, so it is tested on a link that loses such packets.
- While the station checks a password, or looks for one set in the app, no
  deadline ends the connection: that wait is ours.
- From the moment a new key is shown, the person counts as inside. Nothing cuts
  them off while they save it.

**Seats.** 64 in all and 8 for one place, as before. New: at most 32 of them, and
4 of one place, for connections that are not inside yet. When one more comes,
the oldest of those leaves ("The station is busy"): first one that has not
exchanged keys, then one that has not logged in, then one at the welcome, never
one whose password is being checked. So silent connections keep nobody out, and
**somebody who is inside is never sent away to make room.**

**How many may come.** 30 new connections a minute from one place. From
everywhere 40 at once and then 10 a second: a key exchange costs the station
about 4 ms on the thread that does everything else, so 10 a second are 4% of
it, and the 230 a second that would take all of it are never reached. Who is
over the limit gets a closed connection and nothing else; nothing is computed
for them.

**A place that misbehaves is held back** (`DoorPenalties`, as OpenSSH does since
9.8). Each offence adds seconds; from 15 s on, that place is not let in until
the time has run out. Who is held back again within an hour pays double each
time, up to 10 minutes.

| What | Seconds |
|---|---|
| a wrong key or password | 2 |
| more than 10 tries on one connection | 15 |
| connected and said nothing for 30 s | 10 |
| did not log in within 3 min | 5 |
| broke the protocol (a packet that makes no sense, too much sent, a second key exchange) | 15 |
| sent a command as a newcomer (the second one also ends the connection) | 10 |
| over 30 connections a minute | 5 each |

- **Who has their private key gets in all the same** (owner, 2027-01-01): the key
  is the person, and nobody is shut out of their own account because somebody
  beside them misbehaves. A place that is held back keeps a narrow way: one
  connection at a time, one in 2 seconds, 90 seconds to log in, four tries. Only
  something that looks like an nsec is checked there. A password is not looked
  at, so guessing costs the station nothing and does not count against the
  callsign; a newcomer is told when new accounts can be made again. Trying there
  adds nothing to the time of the place, and all such places together have a
  limit of their own (10 at once, then 2 a second). A program that hammers from
  the same address competes for that one way, so a person may need several tries.
- Three wrong passwords are 6 seconds and hold nobody back. The count of wrong
  passwords for a callsign and for an address (A2, `GuessGate`) is unchanged, and
  the nsec still logs in whatever that count says.
- A place is one IPv4 address or the /64 of an IPv6 one. **Reticulum and the
  machine itself are held back for nothing** (`shared`): everybody who comes
  that way is one place, and one of them must not shut out the others. They
  keep their limits on seats.
- A household behind one router is one place too. Good logins add nothing; the
  offences of one program there hold the others back, for 10 minutes at most.
- Nothing is kept on disk, and a place is forgotten an hour after its time ran
  out. 20,000 places at most.

**One connection, before it is inside:**

- one key exchange, and 64 KB in all (a login is a few kilobytes);
- a key share that was not asked for ends it: each costs a key exchange;
- keys that an agent offers to a door that takes none are not tries (20 of
  them), so somebody with many keys still reaches the password question;
- a newcomer has one session at a time. A second one beside the terminal (some
  clients ask for it, to list files) is refused, and the terminal stays. A
  program that gets the line "open a terminal here" and sends the next command
  is disconnected;
- a session without a terminal (`pty-req`) is a program: no identity is made.

Inside: at most 10 new key exchanges a minute and 64 sessions over the life of
a connection.

**What the log says.** One line for each place when it begins to be held back,
with the reason (30 such lines in ten minutes at most), and one line a minute
with how many connections were refused and why. Never a name, a password or
what was typed.

**What this does not stop.**

- A free key for everybody is the purpose of this door. An attacker with eight
  addresses who takes one and logs in properly can still take the 64 seats for as
  long as they keep typing. The idle limit and the 8 seats of a place are what
  bounds it.
- A flood that fills the line of the house cannot be stopped by the door.
- Ten new connections a second is also the limit for people while such a flood
  lasts: some of them are refused then and try again.

Tests: core `door_seats_test.dart` (penalties, seats, who leaves, deadlines, one
connection before the login), `terminal_door_test.dart` (the loop of commands
with the real OpenSSH client, twelve keys before the password),
`ssh_client_test.dart` (key exchanges in a loop).
