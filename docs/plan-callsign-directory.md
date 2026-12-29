# Plan: the callsign directory (one callsign, one key)

Status: built 2026-12-21 in the Dart core, the app (step 8 included: the
Profile screen offers the longer label of the same key, validated on the
desktop) and the ESP32 firmware (`xprs_auth/xlease.c`, validated on the
C3 under QEMU: an impostor identity and signed packet refused, unsigned
kept, the lease kept across a restart). A station does not read hub1's
keys file; hub1 is a constant (Still open 1).

## The rules (owner's decisions, 2026-12-21)

1. **One `X1` callsign has exactly one key, and one key has exactly one `X1`
   callsign.** Someone who wants two `X1` callsigns runs two accounts with
   two keys. The same applies to `X2`, `X3`, `X4` and `X6`. Each has its own
   key, so each callsign has one key and each key one callsign.
2. **An issued callsign (`CT1ABC`, anything not starting with `X`) rides on
   an `X1` key.** It is bound by that account's identity packet (6.4.2), so a
   packet under `CT1ABC` shows which `X1` account it comes from. A key may
   bind its `X1` plus issued callsigns, never a second `X1`.
3. **A callsign stays with its key for a year after the last packet the key
   signed under it.** While the year runs, a packet signed by another key
   under that callsign is refused by every archive.
4. **Signing is optional, and unsigned packets are accepted.** A person on a
   radio often cannot sign. An unsigned or unverified packet is kept, served
   and shown as unverified, as today. The directory only judges a signature:
   a packet signed by the wrong key for its callsign is refused. Nothing is
   refused for having no signature.
5. **hub1.xprs.dev is the primary source.** Its directory is the reference
   for the whole platform. When hub1 names a holder, that holder wins over
   any other archive and over what a station heard itself.
   **Since 2026-12-29** hub1 can be replaced: it names three archives, and the
   oldest of them stands in while it is gone
   ([plan-three-archives.md](plan-three-archives.md) §6).
6. **Phones ask hub1 for the callsigns they deal with**, and keep the answers
   in a compressed zx store. They download the whole list only on Wi-Fi, and
   use mobile data only when it is needed: sending to somebody, or naming the
   people in a group being read.

7. **No clash from the first start.** When the app generates a new key and
   the internet is there, it asks hub1 whether the callsign is already held,
   and generates another if so. Nothing about the directory is built into
   the app.
8. **The directory holds the whole account, not only the key.** Under each
   callsign it keeps:
   - the npub;
   - the other identities the account states: Telegram, e-mail, issued
     callsigns, other networks (6.3.3);
   - the decoration (nickname, picture, description);
   - the preferred archives (the `t:mailbox hold:` declaration).

   The account sends all of it to the directory. The archives it selected
   keep it in step with each other and with hub1, so the record has
   redundancy. **Everything linked to an account is public.** Linking an
   e-mail address or a Telegram name is publishing it, and anybody who
   queries the directory gets it, archives included.
9. **The directory knows when each callsign was last heard.** Once a week
   each archive goes through what it holds and updates the last time it
   heard from each callsign. That is exact enough for a one-year lease.

This plan covers the shared Flutter core, which both the Android app and the
Linux server run. The ESP32 firmware comes later.

## What exists today (checked in core `origin/main` and on n5)

The rule exists, but only for callsigns that a radio authority issued.
XPRS.md 6.4.2 says so explicitly: "None of this applies to X1 to X5".

| piece | where | state |
|---|---|---|
| lease: first key heard holds the callsign, a year after its last activity, by this station's own clock | `XprsPeople.claimLicence`, `leaseHolder`, table `leases` in `people.zx` | works, issued callsigns only |
| impostor refused: identity not bound, its packets do not verify | `XprsIngest._bindIdentityKey`, `xprsAlternateKeys`, `pubkeyForCallsign` | issued only |
| the year restarts on each verified packet | `xprsVerifiedAs` -> `licenceActive` | issued only: `_heard` returns early for `X1` to `X5` |
| testimony between archives: `XKEY1 <call> <npub> <first> <last>` lines in the XDIR1 directory | `XprsDirectory.keyLine`, announcer `holders`, consumer `onHolders` | issued only, at most 512 lines |
| agreement: majority of the archives read, median first hearing | `XprsPeople.witness`, `agreedHolder` | issued only; no archive counts more than another |
| identities pulled from named and always-on archives every 30 min (12.9.6) | `XprsCatchup` names pull | all callsigns; a replay proves no seniority |
| a key nobody has heard is asked of the archives | `XprsFetch.requestKey` (2026-12-20) | all callsigns; hub1 is not asked first |
| a packet signed by another key than the one held for its callsign is dropped from the spool | `XprsArchive` flush | all callsigns |
| knowing whether the link is metered | `RnsService.onMeteredNetwork` | exists, used by the social keep |

The server runs the same `MeshService` (`server/lib/station.dart`), so there
is already one implementation for both. n5 (hub1, `X3N5K5`) publishes a
64 kB directory. Its journal for 19 to 21 December has 191 callsign-to-key
bindings and no callsign with two keys.

### Why `X1WATT` is not protected today

A derived callsign only proves that its characters are a prefix of the key.
Section 3 of the spec says a 4-character one is forged in about a million
tries, minutes on a laptop. Any key whose encoding starts with `watt` passes
the arithmetic check for `X1WATT`, and four holes follow:

1. **A new or restarted station takes whichever key it hears first.** The
   callsign-to-key table is held only in memory; after a restart the people
   record returns the holder touched most recently.
2. **A colliding identity is filed as a second holder** in `people.zx`,
   replayed by the names pull, and passed on to other archives.
3. **Search (typing an npub) and announces replace the key** held for a
   callsign.
4. **No testimony for `X1`** between archives, and none from hub1 in
   particular.

Two more gaps come from the new rules:

- Nothing stops one key from using two lengths of its own callsign (`X1QP`
  and `X1QPZ`).
- No archive is treated as primary.

Honest collisions also happen. At 4 characters, two people share a callsign
by chance once there are about 1,300 users (section 3 table). The second one
needs a way out (step 7).

## The plan

All of it is core (keys, the people store, the receive door, the archive) by
architecture.md section 3, except the warning on the Profile screen
(step 7). No new wire words:

- `XKEY1` already exists;
- the keys file reuses the `XGRP1 file:` shape of 12.9.7;
- the lookup is the existing `cmd:history kind:identity only:<call>`.

### 1. Spec (spec repo)

- **6.4.2** becomes "one callsign, one key":
  - The lease covers every callsign held by a key: `X1` to `X4`, `X6` and
    issued callsigns. A derived callsign must still pass the arithmetic
    check, which is now the minimum and no longer enough on its own.
  - A key holds one callsign of each of its own kinds. A key that already
    holds `X1QPZR` cannot also hold `X1QP`.
  - Issued callsigns are bound by an `X1` key, as now. `X5` stays out: a
    group has a founding, not a key.
- **6.4.2, the primary directory:** hub1, named by the key of `X3N5K5`, not
  by its DNS name, is the reference. Its testimony wins over the majority
  rule and over what a station heard itself. The majority and median rules
  stay for callsigns hub1 says nothing about, or when hub1 cannot be
  reached.
- **6.1:** state plainly that unsigned packets are valid and accepted. The
  directory judges only a signature that is present.
- **12.9:** the directory names a keys file, `XKEY1 file:<ref>`, as it names
  the groups index. Inline `XKEY1` lines are still read for older archives.
- **12.9.6:** an identity whose key does not hold its callsign is not stored
  and not served. An answer from hub1 is taken as the holder, an exception to
  "a replay proves nothing", because hub1 serves only holders.
- **Section 31** (implementation status) updated.

### 2. The lease covers every keyed callsign (core `XprsPeople`)

- `claimLicence` becomes `claimCallsign(npub, callsign)` for every type
  except `X5`. A derived callsign that fails the arithmetic check is refused
  outright.
- **One callsign per key:** a second label of the same kind for a key that
  already holds a live one is refused. The single exception is the move in
  step 7, which gives up the old label.
- `claim(...)` and `note(...)` file a key as holding a callsign only when the
  lease names that key, or when nobody holds the callsign. This closes hole 2.
- **Seeding once after the update**, so nobody becomes first claimant by
  accident on update day. For every callsign `people.zx` already holds as
  derived or signed, the lease goes to the key heard earliest. hub1 seeds
  first and becomes the reference the others correct themselves against.
- **Last heard: a weekly pass, not a check per packet** (rule 9). Once a
  week each archive asks its spool, on the archive thread, for the newest
  time it heard each callsign:
  `SELECT fromc, MAX(heard) ... GROUP BY fromc`, over the `(fromc, ...)`
  index.
  - What counts: packets signed by the holder, and unsigned packets under
    the callsign. Packets signed by another key are never in the spool, so
    they never count.
  - Each live lease takes the newer of the time it has and the time the
    spool gives, and the leases are written in one batch.
  - When: the week is counted from a mark saved in the KV, and checked on
    the archive's existing daily pass. No new timer.
  - Cost: nothing is added to the hot path. The per-packet hook for issued
    callsigns (`xprsVerifiedAs`) can then go too, leaving one way of
    updating the time instead of two.

### 3. hub1 counts first (core `XprsPeople`, constants)

- A core constant: `kPrimaryDirectory`, the npub of `X3N5K5` (hub1). It is
  recognised by key wherever its testimony arrives from (its keys file, its
  answers). Adding hub2 later is one more entry in the list.
- `leaseHolder` asks, in order:
  1. hub1 testimony that is still live;
  2. otherwise, the agreed holder or what this station heard itself, as
     today.
- **On hub1 itself** the rule is its own hearing, then the majority of the
  others for callsigns it never heard. hub1 never defers to anyone, so the
  reference cannot be argued away.

### 4. One answer to "which key holds this callsign" (core `RnsService`)

- `pubkeyForCallsign`: the lease holder first, for every type, as issued
  callsigns already work. `_callPub` is only a cache of that answer.
- `recordCallsignPubkey` (announce, Search, identity) never replaces the key
  of a held callsign with another one. Each attempt is counted
  (`keyConflicts`) and logged once a minute.
- `xprsAlternateKeys` returns the holder for every callsign.

### 5. The door: refuse the wrong key, keep the unsigned (core `XprsIngest`, `XprsArchive`, history server)

- **An identity from a key that does not hold its callsign** is not bound
  and not filed in the spool, and `impostorClaims` counts it.
- **Any other packet signed by a key that does not hold its callsign** does
  not verify and is dropped. That is the behaviour today; it becomes correct
  for `X1` because the resolver now answers with the holder.
- **Unsigned packets, and signed ones whose key is not yet known**, are kept,
  served and shown as unverified. They are checked once the key arrives,
  which is the existing key wait.
- **The names pull and the history server** never serve an identity from a
  key that does not hold its callsign.
- **`/api/xprs/archiver`** (the bench status, the same on every host)
  reports:
  - `leases`, `leasesTaken`, `leasesRefused`, `impostorClaims`,
    `keyConflicts`;
  - `fromPrimary`, the holders taken from hub1;
  - the keys file size and digest.

### 6. Exchanging the directory (core `XprsDirectory`, `XprsFetch`, `MeshService`)

**Every public archive writes a keys file.**
- It lists only what that archive heard itself: one `XKEY1` line per live
  lease, sorted by callsign, times to the day. The digest changes only when
  a holder changes or a day passes.
- The directory names it as `XKEY1 file:<ref>`, and it is rebuilt with the
  directory (on change and hourly, as now).
- Size: about 120 bytes a line, so about 180 kB for hub1 today. The cap is
  50,000 lines.

**Archives and servers read the keys files** of hub1, their named archives
and the always-on archives of the names pull.
- A file is fetched by digest, only when its digest changed, through the
  path the groups index already uses (`_fetchListing`).
- The trigger is a new directory announcement. No new timer.

**Phones ask hub1 for every callsign they deal with.** The trigger is
always an event:
- a packet from a callsign whose holder is not cached;
- writing to someone;
- opening a group, for its members;
- a signed packet that fails to verify under the cached key: the holder may
  have changed after a year of silence.

The ask is the key fetch of 2026-12-20 (`XprsFetch.requestKey`) with hub1
put first. Answers are kept as hub1 testimony.
- **On mobile data** (`RnsService.onMeteredNetwork`), only the asks a person
  is waiting on go out (writing to them, a group on screen). The rest wait
  for Wi-Fi.
- **On Wi-Fi** a phone also downloads hub1's whole keys file when its digest
  changes, if it is under 2 MB. A phone on the bench then knows every holder
  hub1 knows.

**The cache** is the existing `people.zx` (zx, compressed): the `leases` and
`witness` tables, hub1 being one witness.
- `_witnessCalls` rises from 2,048 callsigns to 50,000.
- An entry stays while hub1 says the lease is live.

### 6.1 The whole account in the directory (core `XprsPublisher`, `XprsArchive`, `XprsCatchup`)

**What exists.**
- The account already signs everything that belongs in its record, as
  separate packets:
  - its key binding (`t:identity k:`);
  - one statement per kind of other identity, each with the scope its owner
    chose (`idtype:` `data:` `scope:`, 6.3.3, `publishIdentities`):
    Telegram, e-mail, issued callsigns;
  - the decoration (6.3.2);
  - the preferred archives (`t:mailbox hold:`, handed to each named
    archive).
- These packets go to the archives the account chose
  (`depositArchivers`). The names pull copies `kind:identity` between
  named and always-on archives.

**The gaps.**
1. **hub1 gets the record only if the person chose hub1 as an archive.**
2. **Only the named archives get the preferred archives.** Nobody else
   learns where to find the person.
3. **A person's archives sync each other's mail only** (12.9.9 `about:`),
   not the record.
4. **The record can be evicted.** It sits in the spool on the strangers'
   shelf, under the size and age caps.

**The plan.**
- **The account deposits its whole record with hub1 as well as with its
  chosen archives:** key binding, statements, decoration, preferred
  archives. It does so on change, and the key binding at most once a day so
  the year keeps restarting. These are the same signed packets as today,
  with one more destination.
- **Archives keep the record on a shelf of its own.**
  - What is kept: the newest packet of each kind per callsign, and only
    from the key that holds the callsign.
  - For how long: a year after the last activity, like the lease, never
    evicted as a stranger's message.
  - Counted apart in the bench status.
- **The selected archives keep the record in step.** The 12.9.9 partner ask
  also asks `kind:identity about:<person>`, so the archives the person
  named hold the same record. Through the names pull, hub1 gets every
  record and every archive can get hub1's.
- **Everything in the record is public and served to anybody who asks**
  (rule 8): the key, every linked identity (e-mail, Telegram, issued
  callsigns, other networks), the decoration and the preferred archives.
  - In the directory, a statement is served whatever `scope:` it carries.
    Spec 6.3.3 says so.
  - The Profile screen says it plainly where an identity is linked: "Linked
    accounts are public: anyone can look them up."
- **A phone asking hub1** for a callsign gets the key and the record in the
  same answer, so it learns where that person keeps their mail and their
  other accounts.
- **The keys file stays small** (callsign and key only). The full record
  travels through the identity pull, never inside the keys file.

### 7. No clash from the first start (core onboarding)

Nothing about the directory is built into the app.

**When a key is generated and the internet is there, hub1 is asked whether
its callsign is held.**
- The ask is the existing `cmd:history kind:identity only:<call>`. An
  answer naming another key means taken; silence or no identity means free.
- If taken, another key is generated and asked about. With 10,000 users
  that happens about 1 time in 100.
- The answer comes within a few seconds, while the person types a name on
  the onboarding screen, so it adds no visible wait.
- The same check applies to a pasted `nsec`: the screen says when its
  callsign is held by another key, before the profile is made.

**Without the internet** the key is kept as generated. The check runs at the
first connection, and a clash found then is handled by step 8.

### 8. The person refused (core, then one screen)

- The core notices when the callsign of the active profile is held by
  another key, either named by hub1 or refused by an archive
  (`XprsSelf.callsignContested`, on `CoreState.profile`). It checks on start
  and whenever new testimony arrives.
- **The way out:** a longer label of the same key (`X1QPZR` to `X1QPZR8`,
  3.0.1). The Profile screen says "Another key holds X1QPZR. Use X1QPZR8
  instead." One tap moves the account: the old label is given up, and the
  key still has one `X1`. The key, the profile folder and
  `IwiProfile.callsign` do not change; only the wire callsign does.
### 9. Tests (core, `dart test`)

- **`xprs_callsign_lease_test.dart`**:
  - a derived callsign is leased;
  - a colliding key is refused (real 2-character collisions, about 1,000
    key pairs generated in the test);
  - one key cannot hold two `X1` labels, except through the move;
  - the weekly pass moves each holder to the newest time the spool heard it
    (signed by the holder or unsigned), never to a time from another key;
    it runs once a week from the saved mark; the callsign is free after a
    year of silence;
  - the seed takes the earliest hearing;
  - Search and announces cannot replace a held key;
  - an unsigned packet under a held callsign is kept.
- **`xprs_primary_directory_test.dart`**: hub1 testimony beats a majority of
  other archives and the station's own hearing; on hub1 itself, its own
  hearing stands.
- **`xprs_directory_keys_file_test.dart`**: compose and parse the file; the
  digest is stable within a day; it is fetched only on a new digest, and the
  whole file only when not metered.
- **`xprs_impostor_sim_test.dart`**, on the three-station bench of
  `xprs_mail_relay_sim_test`:
  - a hub1 stand-in has heard the real holder;
  - an impostor reaches a fresh archive first, and that archive takes the
    holder from hub1, refuses the impostor's identity and signed message,
    keeps its unsigned message, and serves only the real key in a names
    pull;
  - a metered phone asks hub1 only when it writes.
- **`xprs_account_record_test.dart`**:
  - the record (binding, statements, decoration, preferred archives) is
    deposited with hub1 and the chosen archives;
  - it is kept on its own shelf for a year and not evicted;
  - the partner ask brings a missing statement from another of the
    person's archives;
  - every linked identity (e-mail, Telegram) and the preferred archives are
    served to a stranger who asks, whatever scope the statement carries;
  - a statement signed by a non-holder is not kept.
- **`xprs_free_callsign_test.dart`**: with a hub1 stand-in that answers
  "taken" for the first keys, generation keeps going until hub1 says free;
  with no answer the key is kept; an imported `nsec` whose callsign is held
  is flagged before the profile is made.
- **Existing suites** must still pass:
  - the issued-callsign and directory tests;
  - the core full suite;
  - in the app: arch_guard, arch_guard_test, and the mail relay and reach
    anywhere sims.

### 10. Live check on n5 and desktops, after the tests pass

- Install the server on hub1 (pre-approved). `/api/xprs/archiver` should show
  the leases seeded and the keys file published.
- A test desktop with a 3-character callsign, and a second desktop holding a
  key that collides with it (about 32,000 tries). The impostor sends hub1 an
  identity, a signed message and an unsigned one, each addressed `d:` to the
  test profile, never in a public room. Expected:
  - the hub1 journal and counters show the refusal of the signed ones;
  - the unsigned one arrives marked unverified;
  - a names pull from hub1 returns only the real key;
  - a fresh third desktop learns the holder from hub1's keys file;
  - the impostor desktop shows the step 8 warning, screenshotted;
  - a new desktop profile made while hub1 is reachable never gets a
    callsign the directory holds;
  - the record of the test profile (a stated Telegram identity and e-mail,
    its preferred archives) is on hub1 and on its chosen archive, and a
    stranger desktop that asks hub1 gets all of it;
  - after the weekly pass (run once by hand on the test archive), the
    holder shows the last time it was heard.

### 11. Docs

- architecture.md: one paragraph under "A person is a key".
- archiver.md: the table of pieces.
- callsign.md.
- core `docs/reusable.md`: `claimCallsign`, the keys file, the primary
  directory.

## Still open

1. **hub1 by a constant in the core, or by a signed list on xprs.dev** (like
   `moderators.json`)? A constant is simpler and cannot be served wrong. A
   list lets hub2 be added without a release. The plan uses the constant
   now; the list can come later. **Answered 2026-12-29:** neither alone. The
   constant names the key of hub1, and hub1 itself names, signed, the three
   that follow it.
2. **The move to a longer label (step 8).** It is the only way out for an
   honest collision that keeps one key and one `X1`. With the check at
   generation it is needed only by people who installed before it, or who
   made their key offline. The alternative is making a new account.
