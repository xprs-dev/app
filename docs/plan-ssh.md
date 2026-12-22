# Plan: the SSH bridge, xprs.chat in a terminal

> Status: planned (2026-12-22). Decisions taken: the archive keeps the real
> key, locked; an 8-digit PIN; failed guesses lock the account for hours, not
> until the phone says so.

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
- **An 8-digit PIN** unlocks the key. Digits only, so it is typed the same way
  everywhere.
- **Failed guesses lock for hours.** After 20 failures in a row the account
  refuses PINs for 6 hours, then counts again. The phone may lift the lock
  sooner with a signed command. Nobody can lock somebody else out for good.
- **No new wire words.** Enrolment is a private-use `z` command (like
  `cmd:zstore`, firmware `docs/station-api.md`) with a sealed body, as
  XPRS.md 11.10 already seals `nsec:` and `pass:`. Nothing about terminal
  access is aired, stated or deposited.

## A. Enrolment (once, from the phone)

1. The app, under Settings, "Terminal access", offers xprs.chat (any archive
   that serves the terminal says so in the `serve:` list of its observation, a
   value, not a key).
2. The person chooses the PIN twice, and may paste or scan SSH public keys.
3. The phone wraps the nsec with the profile scheme already in the core
   (plan-encrypted-storage.md, `profile/key_derivation.dart`):
   `Argon2id(PIN, salt, t=3, m=64 MiB)` gives the key that seals the nsec
   with AES-256-GCM. It sends the sealed blob, the salt and the SSH keys to
   the archive in one sealed `z` command, signed by the person.
4. The archive adds its outer lock: AES-256-GCM under a server secret (the
   pepper) kept in a root-only file outside every store. It keeps the result
   per callsign in its own store, never served, never handed to another
   archive.
5. Changing the PIN, adding a key or ending terminal access is the same
   command again, from the phone.

**A person with no XPRS yet:** `ssh new@xprs.chat` makes a key on the server
and asks for a PIN. The app later takes the key over ("Take my key to this
phone": the PIN-sealed nsec as a QR code, opened on the phone with the PIN).

## B. A session

1. **Login.** The SSH user name is the callsign. A known SSH key lets the
   person in with no prompt; otherwise the terminal asks for the PIN.
2. **Unlock.** The first act that needs the key (or the PIN at login) opens
   it: pepper, then the PIN, into the memory of that session only. A wrong
   PIN is a GCM failure, with no oracle and constant time.
3. **Acting as the person.** The session gets its own `LocalSigner`
   (`services/nostr/nostr_signer.dart`) and the core signs, seals and opens
   for that session exactly as for a phone profile.
4. **End.** Logout, a dropped connection or 30 idle minutes wipe the key
   from memory. Nothing unlocked is written to disk, logs included.

## C. Guessing

| | Rule |
|---|---|
| Rate, per callsign | one try every 2 s for the first 5 failures, then one a minute |
| Lock | 20 failures in a row: no PIN accepted for 6 hours, then the count restarts |
| Many addresses at once | the count is per callsign, so spreading guesses gains nothing |
| SSH | the listener itself also limits attempts per address |

At most about 80 guesses a day per account: half of 100,000,000 PINs is
over a thousand years. A stolen disk or backup holds only blobs locked by the
pepper, useless even for `00000000`.

**The honest limit.** Whoever holds root on the running server can read a
PIN at login, or take the pepper and try PINs offline; Argon2id makes each
try cost about a third of a second on one core, so many machines take days
to months, not centuries. The enrolment screen says it plainly: "xprs.chat
can act as you while you are logged in." The phone stays the place the key
belongs, and ends terminal access at any time.

## D. Where each piece goes (architecture.md 3)

| Piece | Layer | Notes |
|---|---|---|
| SSH listener | core, `services/station/` | bytes between machines; a station feature, so every host may serve it, the server first |
| Locked keys, the PIN gate, the rate and the lock | core, beside `ProfileKeyring` | keys; the lock ends on a one-shot deadline, never a clock that polls |
| Many people signing at once | core | the largest piece: the core has one active profile today. `XprsBots` already signs for many keys at once and is the model |
| The enrolment `z` command | core, `XprsStationApi` | the same gate as the other `z` commands, but open to any signer for their own entry |
| The terminal host | server, a third host for wapp screens | draws the UI declarations (fields, lists, feeds, buttons) as text; the wapps do not change |
| The Terminal access screen | app, `lib/ui/` | a core surface, like Settings |

## E. Order of work

1. Many identities at once in the core, with tests: two sessions signing and
   opening direct messages side by side.
2. The locked-key store, the PIN gate and the lock, with tests for the rate,
   the 6-hour lock and a wrong PIN.
3. The enrolment command and the app screen; validated from a phone against
   n5.
4. The SSH listener on n5 (port 22 forwarded on the router), login by key
   and by PIN.
5. The terminal host: Chat first, then the blog, groups, files and Bots.
6. `ssh new@xprs.chat` and taking the key over to a phone.

## Open questions

- The SSH server: a Dart implementation inside the core, or OpenSSH with its
  own configuration handing each session to the core over a local socket.
  OpenSSH wants a system user per login name, so the callsign as user name
  favours the first. To measure before step 4.
- How the terminal host draws a map, pictures and files (links to the
  station page are the likely answer).
