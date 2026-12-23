# Plan: the SSH bridge, xprs.chat in a terminal

> Status: login, shell, both doors, enrolment and the Bridges page are built
> and checked live (2026-12-22); reading and writing in rooms comes next. Decisions taken: the archive keeps the real
> key, locked; a password of 8 to 64 characters; failed guesses lock the account for hours, not
> until the phone says so; our own SSH server in the core; Telnet beside it;
> a Linux-like shell; every host has the doors (Android too), off until the
> owner opens them in Bridges.

## The goal

`ssh X1ABCD@xprs.chat` opens XPRS in a terminal: chat, the blog, groups,
files and bots, step by step, as on the phone. Wapps already take any kind of
input, so a terminal host can draw them as the app and the web page do. The
person never types an nsec.

## Decisions

- **The archive keeps the real key, locked.** Signing, direct messages, group
  reading keys and private files work as on the phone, because it is the same
  key. A key of its own for the terminal, vouched for by the person, was
  weighed and left for later: direct messages sealed to the main key would be
  closed to it, and every group would have to share its reading key with it.
- **A password** unlocks the key: 8 to 64 printable ASCII characters, taken
  exactly as typed (user, 2026-12-22; it was an 8-digit password for a day, and
  those still work). The login looks like any other SSH login: the client asks
  in its own words, a wrong one is answered after 2 s with the usual
  "Permission denied, please try again.", and only a wait or a lock adds a line
  of ours.
- **Failed guesses lock for hours.** After 20 failures in a row the account
  refuses passwords for 6 hours, then counts again. The phone may lift the lock
  sooner with a signed command. Nobody can lock somebody else out for good.
- **Our own SSH server, in the core.** No OpenSSH and no system accounts:
  the callsign is the login name and the core answers every step (D2). No
  Dart SSH server exists to reuse (dartssh2 is a client only).
- **Telnet too**, on port 23, for old terminals and quick looks. It is
  plain text, so it is limited (D3): what is public needs no login, and a
  password over Telnet is taken only from people who switched that on.
- **No new wire words.** Enrolment is a call of the station API
  (`POST /api/terminal`, spec/API-HTTP.md) over a visit: the encrypted
  Reticulum link on which the archive proved its callsign and the person
  theirs. A sealed key does not fit one packet, and it is refused on plain
  HTTP. Nothing about terminal access is aired, stated or deposited.

## A. Your account: one switch, one password (rebuilt 2026-12-23)

The first version asked which archive, the password twice, SSH keys and
Telnet. The person knows none of that and needs none of it (user,
2026-12-23): they turn on "Log in over SSH", choose a password, and the page
shows `ssh x1abcd@xprs.chat`.

1. The app wraps the nsec with the profile scheme already in the core:
   `Argon2id(password, salt, t=3, m=64 MiB)` gives the key that seals the nsec
   with AES-256-GCM, worked out off the main isolate. The sealed key waits in
   the encrypted profile storage (`terminal/access.json`), so an archive that
   is away gets it later without the password being asked again.
2. `XprsTerminal.sync` hands it to **the archives the person named**. An
   archive the app adopted by itself is a volunteer, nobody chose it, and it
   never gets a key, locked or not. When none is named, or none of the named
   ones offers terminals, it goes to the one behind xprs.chat. An archive that
   is only away is waited for, never replaced.
3. It runs when a way out comes up, the list of archives changes, or an archive
   it waits for is heard. An archive taken off the list deletes its copy.
   Turning the switch off deletes all of them; the page names the ones that
   have not confirmed yet.
4. The archive checks its owner list and takes the public key it knows for
   that callsign, never one from the request. It adds its outer lock:
   AES-256-GCM under a server secret (the pepper) in an owner-only file outside
   every store. The result is never served and never handed to another archive.
5. With it comes a **grant**: the signature of the person over their callsign,
   the callsign of the archive and the time (section E).
6. A profile restored on another device asks the archives whether they hold its
   access, so the switch never says off while a copy exists.

SSH keys and the Telnet permission stay in the API (`ssh_keys`, `telnet`); a
new password leaves them as they are.

**A person with no XPRS yet:** `ssh new@xprs.chat` makes a key on the server
and asks for a password. The app later takes the key over ("Take my key to this
phone": the password-sealed nsec as a QR code, opened on the phone with the password).

## B. A session

1. **Login.** The SSH user name is the callsign. A known SSH key lets the
   person in with no prompt; otherwise the terminal asks for the password.
2. **Unlock.** The first act that needs the key (or the password at login) opens
   it: pepper, then the password, into the memory of that session only. A wrong
   password is a GCM failure, with no oracle and constant time.
3. **Acting as the person.** The session gets its own `LocalSigner`
   (`services/nostr/nostr_signer.dart`) and the core signs, seals and opens
   for that session exactly as for a phone profile.
4. **End.** The key a password opened lives as long as the connection, whether
   or not a shell was opened. Logout, a dropped connection or 30 minutes with
   nothing typed wipe it from memory (what a client sends by itself to keep a
   line open does not count). Nothing unlocked is written to disk, logs included.

## C. Guessing

| | Rule |
|---|---|
| Rate, per callsign | one try every 2 s for the first 5 failures, then one a minute |
| Lock | 20 failures in a row: no password accepted for 6 hours, then the count restarts |
| Many addresses at once | the count is per callsign, so spreading guesses gains nothing |
| SSH | the listener itself also limits attempts per address |

At most about 80 guesses a day per account: half of the 100,000,000 passwords
of 8 random digits is over a thousand years. A common word is found in days,
so the words people choose are the weak point, not the rate. A stolen disk or backup holds only blobs locked by the
pepper, useless even for `00000000`.

**The honest limit.** Whoever holds root on the running server can read a
password at login, or take the pepper and try passwords offline; Argon2id makes each
try cost about a third of a second on one core, so 8 digits last days to
months against many machines, a long password practically for ever. The enrolment screen says it plainly: "xprs.chat
can act as you while you are logged in." The phone stays the place the key
belongs, and ends terminal access at any time.

## E. Logging in at one server, the key at another (2026-12-23)

`ssh x1abcd@xprs.chat` works wherever the archives of X1ABCD are. The server
takes the archive the person noted there; without a note it asks the archives
that callsign declared, and xprs.chat. Then it carries the session (core
`terminal_relay.dart`). Measured 2026-12-23: 0.8 s to the prompt, about 90 ms a
key; the first contact with an archive after a start may take 40 s.

| Step | Who | What |
|---|---|---|
| `at` | the app to xprs.chat, beforehand | the grants of the archives that have the key: where to send this person, no key. The page shows the command only once this is there |
| `has` | server to each declared archive, four at most | the archive shows its grant; the server checks the signature and takes the newest |
| `login` | server to that one archive | the password, over the encrypted link to the proven archive; guesses are counted there |
| `shell`, `type`, `read`, `end` | both | text both ways. A `read` waits at the archive until there is something to show, so nothing is polled |

- **The key never reaches the server in the middle.** The archive opens it, runs
  the shell and closes it. Handing the key over on a right password was
  rejected: whoever learned a password could then take the key for ever.
- **No grant, no password.** The declared list also holds volunteers. Without
  the grant one of them could answer "I have this account" and be given the
  password of the person.
- **Only servers carry logins**, at most 16 at once. A phone or a desktop lets in
  its owner and the callsigns they list.
- A session belongs to the station that opened it, and ends 60 s after nobody
  asked for it.
- The server in the middle sees the password and the text, as any server
  one logs in to does.

## D. Where each piece goes (architecture.md 3)

| Piece | Layer | Notes |
|---|---|---|
| SSH and Telnet servers | core, `services/station/ssh/`, `telnet/` | bytes between machines; a station feature, so every host may serve it, the server first. Each connection waits on its socket, never on a clock |
| Locked keys, the password gate, the rate and the lock | core, beside `ProfileKeyring` | keys; the lock ends on a one-shot deadline, never a clock that polls |
| Many people signing at once | core | the largest piece: the core has one active profile today. `XprsBots` already signs for many keys at once and is the model |
| Enrolment, both ends, and the settings | core, `XprsTerminal` | `POST /api/terminal` on the archive, a visit on the phone |
| The terminal host | server, a third host for wapp screens | draws the UI declarations (fields, lists, feeds, buttons) as text; the wapps do not change |
| The page | app, `lib/bridges/terminal_page.dart` | a core surface, in Bridges |

## D2. The SSH server

Written in the core (`services/station/ssh/`), only what a terminal needs,
on the crypto the core already carries for Reticulum:

| Part | What it does |
|---|---|
| Transport | version line, binary packets, `curve25519-sha256` key exchange, `ssh-ed25519` host key, `chacha20-poly1305@openssh.com` and `aes256-gcm@openssh.com`, rekey after 1 GB or an hour |
| Login | `publickey` (`ssh-ed25519`, `rsa-sha2-256`, `ecdsa-sha2-nistp256`) against the keys the phone enrolled; `password` for the password, so every client asks in its own usual words (`x1watt@xprs.chat's password:`) |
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
  connection.

## D3. Telnet

Port 23, the core again (`services/station/telnet/`), the same terminal host
behind it. Option negotiation covers what a terminal needs: `NAWS` (window
size), `ECHO` (off while a password is typed), `SUPPRESS-GO-AHEAD`, `TERMINAL-TYPE`.

- **Without login:** nothing yet. Public rooms and blogs without a login come
  with the folders that hold them.
- **Login by password only for people who allowed it**, on the phone, under
  Terminal access ("Allow Telnet", off by default). Anybody between the
  terminal and xprs.chat can read a password typed over Telnet and then log in by
  SSH as that person; the switch says so.
- **The banner says it on every connection:** Telnet is not encrypted, anybody
  on the way can read the password, use SSH for anything private.
- The same rate and lock as SSH (C): the count is per callsign, whichever
  door the guess came through.

## D4. The shell (built 2026-12-22)

The terminal is a Linux-like shell: every feature is a folder.

- `cd chat`, `cd ..`, `cd /`, `cd -`; `ls`, `ls -l`, `ls -a`, `ls *radio*`
  (`*`, `?`, `[abc]`, `[!x]`; a pattern filters the names it matched);
  `pwd`, `whoami`, `history`, `clear`, `help`, `exit`.
- Tab completes commands and names (folders only after `cd`, names with
  spaces escaped); twice shows the choices. Up and down walk the history;
  Ctrl-A, Ctrl-E, Ctrl-U, Ctrl-K, Ctrl-W, Ctrl-C, Ctrl-L, Ctrl-D as in bash.
- The prompt: `x1watt@x3n5k5:/chat$ ` (the person, the archive X3, the
  folder).
- `/chat` lists the closed groups the person belongs to, by nick, and each
  group its folders. More folders (blog, bots, people, files) and the
  commands inside them (read, say) come with the terminal host (step 5).
- Core: `TermLine` (the editor), `TermShell` (words, paths, patterns,
  commands), `XprsTermTree` (the folders), `TerminalDoor` (keys, owner list,
  shell), `TerminalDoors` (the ports).

## D5. Every host, and who opens the doors

The doors are core (`services/station/ssh/`, `services/terminal/`), so a
phone, a desktop and a server run the same code: each is an archive.

| | SSH | Telnet | opened by |
|---|---|---|---|
| Android, desktop | 2222 | 2323 | the owner, in Bridges > SSH, "This device": one switch; the ports, other callsigns and Telnet under Advanced |
| Linux server | 2222 | closed | the config (`ssh_port`, `telnet_port`, 0 closes a door) |

A phone may not open ports under 1024, and a server usually has its own
OpenSSH on 22, so the doors listen on 2222 and 2323 and the router maps
the public 22 and 23 to them. The allow list is empty by default: on a server
that means everybody who has access there, on a phone or a desktop only its
owner.

## D5. A second step at login (proposed 2026-12-22, not built)

**Why.** A password works for whoever learns it. The user wants a login where
what was seen or leaked once does not open the account again, and proposed a
challenge: remember a complement (+3), be asked 5, 10, 20, answer 8, 13, 23.

**What the complement alone gives.** The strength is the number of possible
secrets, not the number of questions: with -9 to +9 there are 18, the right
one answers every question, and 18 tries find it. One login seen by somebody
(10, 13) gives it away. So it cannot replace the password.

**Two kinds of second step, chosen in "Set up access":**

| | Code from the app | Secret word and complement |
|---|---|---|
| The person | reads 6 digits in the XPRS app (or any authenticator: RFC 6238) | remembers a word and a complement, needs no device |
| The question | `Code:` | a random digit under each letter A to Z; type the digits under the letters of the word, each plus the complement, last digit only |
| Blind guess | 1 in 1,000,000 | 1 in 100,000 with 5 letters |
| The same answer again | refused | wrong, the digits are new |
| One login watched on the screen, question and answer | nothing learned | about 2,300 of 226 million secrets are left with 5 random letters; a dictionary word is practically known |
| Two logins watched | nothing learned | known |

Example, word `RADIO`, complement +3: the digits under R A D I O are 8 4 7 5 2,
the answer is `17085`.

**How it works.**

- **Order.** Password first, with the prompt of the client as now. When it is
  right the server answers "partial success" (RFC 4252 5.1) and asks the second
  step by `keyboard-interactive` (RFC 4256), which every SSH client shows.
  Telnet asks the same after `Password:`. Without a second step nothing
  changes.
- **Where the secret is.** Inside the box the password seals, beside the nsec:
  the archive can check a second step only after the right password, and a
  stolen disk gives neither.
- **What the shell gets.** The key opens for the session only after both.
- **Guessing.** Somebody who reached the second step has the password: 5 wrong
  answers in a row lock the account for 6 hours and the app says that the
  password may be known. A right password alone no longer clears the count.
- **An SSH key** goes on logging in by itself; `unlock` asks both steps.
- **Lost phone or forgotten word.** Set up access again from the app; ten
  one-time codes to write down, shown once.

**By section 3 of architecture.md:** the rules and checks are core (pure, in
`services/terminal/`), the partial success and the questions are core
(`SshConnection`, `TermLine`), the choice and the code are the app page. The
code of the app changes every 30 s and is redrawn by a one-shot at its end, only
while it is on screen.

## E. Order of work

1. Done: the locked-key store, the password gate and the lock.
2. Done: the SSH server (D2), checked with OpenSSH 10.5. PuTTY, Termius and
   ConnectBot are still to be tried.
3. Done: the shell (D4) with `/chat` (groups and their folders).
4. Done: enrolment here and at another archive, the Bridges page, Telnet.
   Checked live on n5 with the desktop app and the stock clients.
5. Reading and writing in a room (`read`, `say`), signed by the person; the
   signer is in place (TerminalKeys), posting for somebody who is not the
   profile of the machine is not.
6. Receiving for people who are logged in: direct messages opened with their
   key, new messages shown as they come.
7. The other folders: blog, bots, people, files; public ones without login.
8. Done for xprs.chat (2026-12-22): the router maps the public 22 to 2222 over
   IPv4, and `ssh_public_port: 22` makes the app say so. Never open 22 over
   IPv6: it cannot be mapped there and would reach the OpenSSH of the machine.
9. `ssh new@xprs.chat` and taking the key over to a phone.

## Open questions

- How the terminal host draws a map, pictures and files (links to the
  station page are the likely answer).
- A post-quantum key exchange (`mlkem768x25519-sha256`): OpenSSH 10 warns its
  user when a server has none. It needs ML-KEM in plain Dart.
