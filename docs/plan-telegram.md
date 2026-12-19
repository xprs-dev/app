# Plan: Telegram, my own account and bridged closed groups

Status: plan, 2026-12-15. Built so far: `xprs-dev/mtproto-dart` (transport,
session key, MTProto 2.0 session, login with code and two-step password,
updates with catch-up), checked live against Telegram's servers with a real
account. Nothing in core or the app yet.

Read first: `architecture.md`, `performance.md` section 8, `plan-bridges.md`,
`archiver.md`, XPRS.md 3.3 (bots), 6.3.3 (stated identities), 9.11.5
(gateways from another network) and 10 (closed groups).

## The goal

A person on XPRS who is also on Telegram uses ONE account there, their own,
from their own device: direct messages with their Telegram contacts appear in
XPRS, and their words in a bridged group appear on Telegram as theirs. A
closed XPRS group and a Telegram group can be one conversation: what is
written on either side is read on both, the folders match, and who belongs
matches. A bot on an always-on station does only what no person's own account
can: it posts for XPRS members who have no Telegram account, and it carries
Telegram into XPRS.

## Decisions

- **Telegram people are `TG` + their Telegram user id** when seen from XPRS,
  like `MT` (Meshtastic) and `MC` (MeshCore). XPRS.md 3.2 and 7.3 gain the
  prefix (no group name may look like it).
- **Open groups are never bridged.** An open group is a hashtag, open to
  everybody; a Telegram group is closed. Only closed groups (`X5`, XPRS.md
  10) pair with Telegram groups.
- **Ownership is XPRS.md 10 as written.** The admin holds the group's key
  (10.1, succession 10.6); moderators are appointed by the admin and accept
  (`accept:mod`); a moderator may grant membership, revoke and hide; only the
  admin appoints and lists folders (`role:sub`, 10.2, 10.3). Nothing new.
- **A person with a linked Telegram account posts as themselves.** Their own
  device posts their XPRS words to Telegram with their own session. The bot
  never speaks for them.
- **The bot posts only for members with no Telegram account**, as
  "Nick (X1ABCD): text".
- **Who is who comes from the profile's stated identities, served by the
  archives.** A profile states its Telegram account like any other network
  (6.3.3, `idtype:` + `data:` + `scope:`); archives keep and hand on
  `kind:identity` (12.9). The bridge asks them, as every "who is this"
  question is asked (archiver.md, "The rule that comes before every
  feature"). No mapping table of its own.
- **Telegram people are carried, not signed.** Nobody holds their keys or
  their accounts, so the bridge carries their words unsigned from their
  `TG…` (9.11.5), `via:` the bridge `X2`, `zmid:` the Telegram message id.
  The signer is the Telegram server and the bridge vouches for it: XPRS shows
  these lines as "from Telegram" (auth `carried:telegram`), trusted as such.
  Words written on XPRS stay signed by their `X1` as always. When a profile
  states its Telegram account (`idtype:`, see above), the `TG…` lines show
  under that `X1`; the mapping only goes that way, a `TG…` never speaks for
  an `X1`. No keys are generated for Telegram people.
- **The bot must sit in the Telegram group.** As a member or an admin it can
  post; outside the group there is no bridge, and the only thing left is a
  person relaying their own words with their own Telegram account (A).
- **The bot reaches Telegram over MTProto** (`mtproto-dart`), not the Bot
  API: one outgoing TCP connection to fixed data-centre addresses (no DNS,
  no inbound port, works behind NAT and on a hotspot), pushes on that
  connection, exact catch-up after an outage (Bot API updates expire after a
  day), and the same library as a person's own account. Talking to another
  network is a transport, so the connection is core's (architecture.md 3);
  the script keeps the meaning.
- **Leaving goes both ways.** Somebody who leaves or is removed on one side
  is removed from the other by the bot, where it is allowed to.
- **Private keys stay on the device.** A person's Telegram session key never
  leaves their device; the bot's `X2` key is held by the machine that runs it
  (3.3); the bridge never holds a group's key.

## A. My own Telegram account (on my device)

A Bridges network beside Meshtastic, MeshCore and LXMF (`plan-bridges.md`):

- **Log in** on the Telegram page: phone number, the code Telegram sends to
  the Telegram app or by SMS, the two-step password if the account has one
  (SRP, run off the UI isolate). The session shows in Telegram's Devices list
  and can be ended there or from the page (Renew = log out and in again).
- **Linking:** logging in publishes the signed Telegram identity statement
  (private by default, the person chooses its scope) and sends the bridge
  bot one message from the Telegram account carrying a token signed by the
  person's `X1`. Both sides are proven by their owner; nobody types a code.
- **Direct messages:** Telegram contacts become people (People book match by
  phone or username). A conversation with them carries "via Telegram, not
  end-to-end": ordinary Telegram chats are readable by Telegram.
- **Live, never polled:** Telegram pushes; one connection with a ping a
  minute while listening; a gap or a reconnect is filled by
  `updates.getDifference` (`UpdateKeeper`, done).

- **Groups only when chosen (2026-12-15):** persons and bots always come to
  Chat; a group comes only once the person chooses it (Bridges > Telegram >
  Groups in Chat, a switch per group, searchable), opens it from Chat's
  search, or writes to it. Switched off, its room leaves Chat. The choice is
  kept in `telegram.zx` (kv `shown`).
- **History:** opening a conversation brings its last 50 messages, filed
  where they were said without ringing; our own messages from here are not
  shown twice (kv `sent.<chat>/<msg>`).
- **Topics:** in a forum group each message reads `Topic › Author: text`; a
  reply goes into the topic of the message it answers, a new message into
  General.

Package work left: peers with access hashes, contacts, dialogs, history,
sending, files (upload in 512 KB parts, download, other data centres), a
second data centre's authorization, the session in a zx store of the
profile.

## B. The bridge is an XPRS bot

- **Its own `X2` key, held by the machine that runs it** (3.3), made and
  managed in the Bots wapp like any bot.
- **Its behaviour is a script** (C over `apps/sdk/bot.h`), compiled by the
  bundled compiler: pairing, translating, folders, membership.
- **Administration is the station rules:** up to four owners (11.9) and an
  allow-list of who may command it (11.4) for basic work (`/pair`,
  `/unpair`, `/status`).
- **It runs on the Linux server** (hub1.xprs.dev, n5). Today bots run only in
  the app (`app/lib/wapp/bot_runner.dart`, `wapp_engine.dart`); a bot host
  moves into core: the WASM engine over `wasm_run` (its native library built
  for the server too), the bot verbs of `bot.h`, and the runner's build /
  start / usage. The app keeps only the Bots wapp's screens.

### Extending the bot SDK

The bridge is the first real bot, so `bot.h` grows here, each piece generic:

| Extension | Why the bridge needs it | Any bot |
|---|---|---|
| `bridge_send(net, chat, text, ...)` and `on_bridge(event)`: one capability for another network, the network a value (`"telegram"`), the connection in core over `mtproto-dart` | messages, deletions, topics and membership on Telegram, pushed to the script | Matrix, mail, any later bridge |
| acting as one of the accounts the bot holds (sign, accept a grant) | not needed: Telegram people are carried (D) | any bot holding accounts in trust |
| `grant` / `revoke` as a moderator (`hide_post` exists) | membership kept the same | group helpers |
| a file in and out by hash | photos and documents | media bots |

## C. Pairing a closed group with a Telegram group

1. The XPRS group's **admin** appoints the bridge's `X2` as a moderator; the
   bridge accepts (10.3, 10.3.1).
2. A Telegram admin makes the Telegram bot an admin of the Telegram group
   (delete messages, ban, manage topics).
3. An owner or allowed person pairs the two with the bot.

For a **private** group the bridge, as a member, receives the reading key
(10.7.1) and can translate both ways. The pairing screen says plainly that
the group's words will also be on Telegram's servers.

## D. Messages

| | |
|---|---|
| XPRS member **with** linked Telegram writes | their device posts it as them on Telegram |
| XPRS member **without** Telegram writes | the bot posts "Nick (X1ABCD): text" |
| Somebody writes on Telegram | the bridge carries it unsigned from their `TG…` (9.11.5), `via:` the bridge, `zmid:` the Telegram message id, shown "from Telegram"; under their `X1` when that profile states the `TG…` |
| Somebody **with their own device logged into Telegram** writes there | that device may post it signed as them instead, with the `zmid:`, and the bridge does not carry it again |
| (either, in a private group) | sealed to the reading key |
| A Telegram message is deleted | the bridge `hide:`s it |
| An XPRS message is hidden or removed | the bot deletes it on Telegram |

Replies keep their thread (`r:` by the id map), reactions map to XPRS
reactions, edits to corrections, photos and files to XPRS files by hash.
**No echoes:** the XPRS packet of a person who posted to Telegram from their
device carries the Telegram message id in `zmid:`, so the bridge never
carries it back ("nothing goes back", 9.11.5). Telegram's limits: about 20
bot messages a minute per group, so a busy XPRS side is batched.

## E. Membership

- Somebody joins the Telegram group: the bridge grants XPRS membership to
  their `X1`. A generated account accepts through the bot; a claimed one
  accepts on its owner's device (by itself with "accept groups I joined on
  Telegram").
- Somebody leaves or is removed on Telegram: the bridge revokes them in the
  XPRS group. Somebody leaves or is revoked on XPRS: the bot removes them
  from the Telegram group, where allowed.

## F. Folders and topics

XPRS folders are subgroups (10.2); the Telegram counterpart a bot can manage
is a forum group's **topics** (a person's own chat folders are out of any
bot's reach).

- **A topic is a folder of the group's `X5`.** The first message in a new
  topic makes the bridge found a folder (`role:sub`, 10.2) named after the
  topic; the topic and folder pair is kept by the bridge. A message in the
  topic goes `d:` that folder; General stays the group itself.
- **A folder lives where its group lives.** It is kept with the archives
  the group chose (`hold:`), and members read it there. Nobody is invited
  folder by folder: whoever belongs to the group belongs to its folders
  (the core admits folder rows for any member or invited person of the
  parent, and Chat gives a folder room the role held above it).
- **Replies keep their place both ways.** A Telegram reply in a topic is an
  XPRS reply (`r:`) inside the folder; an XPRS reply in a folder is posted
  by the bot as a Telegram reply in that topic.
- Planned: an XPRS folder renamed or closed renames or closes the topic.

## G. Later

- Members without Telegram in private groups, and how the bot shows them
  (to be discussed).

## H. The Mini App (done for the map, 2026-12-17)

Karma (`X2KARMA`, @XPRSkarmabot) opens the station web chat page at
`hub1.xprs.dev/map/` inside Telegram. More Mini Apps follow, each at
`hub1.xprs.dev/<app>/`, sharing the same page code and the one
`telegramInitDataCheck()` in core.

- **Proof of the Telegram person:** the page holds Telegram initData. Its
  Ed25519 third-party signature (Telegram production key, bot id in the
  data) proves the Telegram account; no bot token is needed to check it.
- **A generated identity first:** the page opens at once with a new
  identity of its own, so the map works with no phone.
- **My own identity from my phone:** the page asks the person (the `X1`
  their Telegram account states, kind `identity`, 12.9) for their key. The
  ask is a plain split message (6.6, 7.6) `d:<person> idtype:telegram`,
  signed once on the last part (9.1.1); its words are one 6.2 seal, from
  the generated key to the person, of initData without `hash=`. No new
  wire words.
- **The station holds the parts** of a plain message to one person until
  the set is whole and judges it as one packet (web chat API).
- **The phone always answers** with a sealed private message: the nsec, or a
  short reason (not sealed to this key, Telegram check failed, another
  account, too old, already used). Core `XprsKeyHandover.answerFor` decides;
  the general receive door skips the ask (`XprsKeyHandover.isAsk`).
- **The page** shows a status bar with Retry while it waits, and Accounts
  has "Get my identity from my phone". On the nsec it switches to the
  person and drops the generated identity. With the phone away it keeps
  the generated identity and says nothing more.

Code: core `xprs_key_handover.dart`, `web_chat_api.dart`; portal
`page/chat_page.html` (`tgKeyAsk`, `tgKeySend`, `tgKeyTake`, `tgBar`).
Tested live on a phone with 1.17.21.

## Order of work

1. My own account (A): direct messages on my device, the Bridges page.
2. Bots on the Linux server: the bot host into core.
3. The `bot.h` extensions, each with its test.
4. The bridge script: pairing, messages, membership.
5. Folders and topics.
6. Private groups and members without Telegram.
7. The Mini App (H): the map is done; more Mini Apps later.

## Open questions

None for the order of work above. To study before step 6: members without
Telegram in private groups.
