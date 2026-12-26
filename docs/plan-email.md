# Plan: e-mail into XPRS through a gateway

> Status: phase 1 (receiving, the Linux server) built 2026-12-21; decisions
> by the owner the same day. Replaces `plan-mail-bridge.md` (2026-08,
> NOSTR-keyed, written before archives and the callsign directory).
> First gateway: the n5 server, `X3N5K5`, receiving for `xprs.chat`.
> No administration of e-mail yet: it comes later, in stages.

## 1. The idea in one paragraph

An e-mail server is a gateway from another network (XPRS.md 3.2, 9.11.5),
exactly as a LoRa gateway is for Meshtastic. Mail to `<callsign>@xprs.chat`
arrives at the gateway, which writes it as an ordinary XPRS message from the
e-mail writer, unsigned, `via:` the gateway, sealed so only the recipient
can read it, and keeps it. **It sends it to nobody.** The devices of the
person ask the gateway what is new, get the notices, and decide what to
download: the mail, and each attachment or none (owner, 2026-12-23;
architecture.md 4, "E-mail is asked for, never sent out", which governs).

## 2. Decisions (owner, 2026-12-21)

1. **Who may receive and send:** everyone registered in the callsign
   directory. Who may send through which gateway is defined later, with the
   gateway protocol.
2. **The writer is their address**, readable: `f:alice@example.org`, not a
   code. The `@` tells it apart from every callsign.
3. **The server is a dumb station.** It reads the headers it routes and
   warns by, cuts the mail at its MIME parts, seals, and hands on. It never
   turns HTML into text and never cuts quoted replies: the client does what
   it wants with the mail.
4. **Sealed like any private message** (XPRS.md 6.2), the gateway key
   standing in for the writer; the recipient opens it with the key of the
   station in `via:`.
5. **Small plain text is words**; anything else is the sealed mail as a
   file.
6. **Attachments apart**: each is its own sealed file, named in the mail,
   so a person reads the text first and fetches a file only when they want
   it, and a file sent again in a conversation is kept once.
7. **A mail up to 1 MB is opened as it arrives** (owner, 2026-12-23), so the
   list shows its first words and reading one never starts with a button.
   Larger ones, and attachments, wait for a tap; a picture in an open mail is
   shown in it. Nothing is fetched unasked where a shared radio is the only
   way (`MediaFetch.decide`).

8. **The client pulls, the server never pushes** (owner, 2026-12-23). One
   callsign may be on several devices, and the server cannot know which one
   will read: pushing a thousand mails would be thousands of deliveries
   nobody asked for. So no custody, no airing, no forwarding and no
   receipts for mail that came in. The device asks, gets a notice of each
   mail, and chooses: the `.eml` now, the attachments later or never.

## 3. The packets

Always ONE packet, never parts (owner, 2026-12-21). Coming in: words,
when a plain text mail fits one sealed packet (about 75 characters):

```
t:message f:alice@example.org d:X1ABCD ts:2026-12-21_16:04:00 zmid:em1a2b3c4d5e6f7a8b x:<sealed subject + words> via:X3N5K5
```

Anything else: the packet says a new e-mail arrived, with the subject and
the attachment list as far as they fit, and names the mail file, which the
client downloads on request, like each attachment:

```
t:message f:alice@example.org d:X1ABCD ts:... zmid:... file:<sha>.eml size:<bytes> x:<sealed subject + attachment list> via:X3N5K5
```

- `ts:` is the `Date:` of the mail, to the minute, and `zmid:` comes from
  its `Message-ID`: two gateways that receive one mail write one packet
  (9.11.5).
- The `.eml` is the mail sealed with the same key as `x:` (IV first, then
  AES-256-CBC). Each attachment in it is replaced by an RFC 2046
  `message/external-body` part, `access-type=x-xprs-file`, with `file=`,
  `size=`, `sha256=` (of the content) and `name=`, then the original content
  headers, so the client puts the part back as it came.
- An attachment is sealed under SHA-256(shared key || SHA-256(content)),
  IV the first 16 bytes of SHA-256 of that key: the same file to the same
  person is the same bytes and the same `file:`.
- The files are kept before the packets are handed on, so no packet names
  bytes nobody holds.
- The `file:` value is `<sha>.<ext>` (XPRS.md 7.7), not the `file:` token
  (the first build wrote `file:file:...`; readers take both,
  `emailFileRef`).

### Going out (2026-12-22): the same route reversed

A person writing to an address never sends the mail in a packet. The
device writes it as an EML (From: their address, the text, the files they
put in it as attachments), and the same cut and seal as above runs on a
worker with the gateway key in place of the recipient: the mail and each
attachment become sealed files, kept in the device own archive (its X3
serves files by hash). What leaves is one signed packet:

```
t:message f:X1ABCD d:alice@example.org ts:... relay:X3N5K5 file:<sha>.eml size:<bytes> x:<sealed subject + attachment list> sig:...
```

- No `zmid:`: the mail is named by its file.
- Held for the gateway like any mail while it is out of reach
  (XprsMailbox); "Sent." means the device has the mail and the packet
  will reach the gateway.
- The gateway checks the signature and that `x:` opens with its key
  against the writer key, fetches the `.eml` and the attachments from the
  writer through the one file door (`MediaFetch.want`, writer first),
  opens them, checks each against its content hash, puts the mail back
  together as it was written (`emailJoinPlan`, streamed, on a worker),
  takes it only when From is the writer own address at its domain, and
  sends it out (or delivers it inside XPRS for its own domain).
- A mail the gateway does not send (sending off, not its domain) is not
  written at all (`XprsEmailBridge.maySendTo`).

## 4. Where each piece is

| piece | layer | learns of change by |
|---|---|---|
| addresses (`xprsEmailAddress`, the `@` rule) | core `station/email/email_address.dart` | pure |
| MIME reading: headers, encoded words, transfer encodings, dates | core `station/email/email_mime.dart` | pure |
| packets, keys, stubs | core `station/email/email_gateway.dart` | pure |
| cutting and sealing, streamed from disk | core `station/email/email_split_io.dart`, on a worker once per mail | called per mail |
| the SMTP conversation | core `station/email/smtp_session.dart` | pure state machine |
| the listener: sockets, STARTTLS, limits, spool, store, hand-on | core `station/email/email_listener_io.dart` (`XprsEmailGateway`) | socket events; one 5 min idle deadline per connection |
| an address is another network | core `xprsNetworkOf` (`email`); `bareCallsign` keeps it whole (reticulum-dart) | pure |
| the gateway forwards what it translated (its own name in `via:` is the start, not a loop) | core `XprsForwarder` | existing carry path |
| settings `email_domains`, `email_port` | server `ServerConfig`, started in `bin/xprs_server.dart` | read at start |

## 5. Cost

- A mail is written to a spool file as it arrives; the split and the seal
  read and write files line by line on a worker; the store takes each
  sealed file in pieces (`MediaArchive.beginHosted`). Memory held is a line
  and a header block whatever the size of the mail.
- Limits: 10 MB a mail, 50 recipients, 8 connections, 3 from one address.
- One `perf: email` line per mail (bytes, ms, words or files).

## 6. Abuse

- Unknown recipients refused at RCPT (550): no bounce is generated. Each
  question about a recipient counts (120 an hour an address), or the replies
  give the directory away.
- Only the domains in `email_domains`; nothing is relayed for a stranger.
- **Who a mail may say it is from.** Exactly one `From:`. Never this domain:
  its people write through XPRS, signed. SPF, and DMARC with DKIM when the
  domain asks for proof (`email_policy.dart`, `email_dkim_io.dart`); no DNS
  answer is "later" (451), never "yes".
- **Limits** (`email_limits.dart`), kept across restarts, checked before
  anything is fetched:

  | what | at most |
  |---|---|
  | a callsign, out | 20 an hour, 60 a day, 25 new people a day, 10 an hour to one person |
  | a new callsign (3 days), out | 10 an hour, 20 a day, 6 new people a day |
  | all new callsigns together, out | 100 a day |
  | everybody together, out | 500 a day |
  | one sender, in | 60 a day, 10 different callsigns a day, 20 an hour to one |
  | one domain, in | 600 a day, 60 a day to one callsign |
  | one callsign, in | 200 a day |
  | one mail | 10 MB, 10 recipients |

  A callsign costs nothing to make, so the pool for new ones is the limit
  that counts. Over a limit, the writer gets a "Not delivered" mail.
- **What leaves** has its headers written by the gateway (`email_outmail.dart`):
  the writer cannot add a `From:`, `Reply-To:` or `Bcc:`. Line breaks are made
  whole on the way out and required on the way in (SMTP smuggling), and
  nothing said before STARTTLS counts after it.
- The gateway connects to public addresses only, whatever an MX record says,
  and gives a relay its password only over TLS with a certificate that checks.
- **One reading of a header.** The sender checked at the door is the one the
  packet names; a header block with a line that is no field is refused, so no
  second reader finds another `From:` in it.
- **Nobody holds up anybody.** One mail at a time per writer and per domain;
  a file is waited for two minutes and taken later if it arrives; a silent
  mail server is left after three; a connection that pours in lines is not
  read faster than it is worked on. What a mail says of its size is not
  believed: files and the whole are measured.
- Only the gateway a mail was handed to can confirm it. A mail that will not
  go returns to the Outbox with the reason.
- A mail that arrives goes to the phone at once when it is in reach
  (`XprsMailbox.deliverNow`), not at the next minute.
- Logs and records of real mail hold no words, no subject and no recipient.

## 7. Setup on n5

1. FRITZ!Box: TCP 25 forwarded to n5 (done 2026-12-21).
2. `mail.xprs.chat` in `also_names`, so STARTTLS has a certificate for it.
3. `email_domains: [xprs.chat]` in `/etc/xprs-server/config.yaml`, install.

## 4a. Where the outgoing pieces are

| piece | layer | learns of change by |
|---|---|---|
| words to an address become a mail | core `XprsSend` (one branch) -> `XprsEmailSender` (`foreignSend['email']`) | called per message |
| writing the EML, cutting and sealing it | core `bridges/email/xprs_email_out_io.dart`, a worker per mail (`offThread`), attachments streamed in (`emailComposeFrames`, `EmailBase64Encoder`) | called per mail |
| keeping the files, sending the notice | core `XprsEmailSender`: store in pieces, then `publishWire` | the worker's answer |
| holding the notice while the gateway is away | core `XprsMailbox` (an e-mail address is held for its gateway) | reachability flush |
| fetching, opening, joining, writing out | core `station/email/email_listener_io.dart` (`takeOut`), workers for open and join | the notice arriving at the receive door |

### What the writer is told (2026-12-23)

A mail never leaves without its writer knowing where it stands. Send puts
it in the Outbox, on its way; it moves to Sent only when the gateway says
it is out, and the writer is told then.

| it says | meaning | from |
|---|---|---|
| Sending | being written and sealed (the worker) | `XprsEmailSender.standing()` `writing` |
| Sending: waiting for the e-mail server to collect it | handed over, the server is in reach | `waiting`, `near: true` |
| Waiting: the e-mail server is not in reach | handed over, sent when the server is reached | `waiting`, `near: false` |
| Message sent to ... (then in Sent) | the gateway's signed `s:ack` | `sent`, taken once |
| Not sent: why (stays in the Outbox, opens to be sent again) | refused, too large, never collected in 3 days | `unsent` |

The wapp asks `hal_email {"op":"sending"}` when `core.email` says something
changed and when it is opened; it never asks on a clock. A mail on its way
opens to be read, not written on.

Nothing of sending runs on the isolate that draws except handing the words
over and the store writes of the sealed pieces. The first hosted write of a
run once read every piece of every stored file there (a `LIKE` over
`media_part`): the Hotwav stopped answering on the first mail sent after a
start. It is a key range now (reticulum-dart `MediaArchive.beginHosted`);
performance.md 8.7 has the rule (a keyed lookup, never a scan).

### Sent mail (2026-12-26)

The gateway keeps the notice of a mail that went out beside those that came in: it is
sealed, signed by the writer and served to nobody else (`/api/xprs/mail` with
`both=1`, for a session that proved the callsign). The writer opens it, and the mail it
names, with their key and the key of the gateway, the same pair as for mail that came
in. The terminal shows it in Sent. The phone does not ask for it yet.

### Whose e-mail

`XprsEmailAccount` is the e-mail of one person: key, address, gateway. The person of a
device has one (`XprsEmailBridge`), and so has everybody logged in on a station
(`accountOf`). `XprsEmailReader.of` and `XprsEmailSender.sendAs` work for such an
account; what is opened for one person is never kept where another could ask for it.

## 8. Next stages

1. **Read**: built. The Emails wapp says what is in a mail and the host's
   `letter` field draws it (reusable.md): writer, words with the lines of
   mail programs joined, pictures, quoted text folded, files. An answer
   carries `In-Reply-To:` (the wapp hands the `message_id` as `r` of
   `hal_xprs_post`), goes to `Reply-To:` when the mail has one, and has the
   original below it. Still to come: web-formatted mail drawn as such (it is
   shown as text), attachments of a forwarded mail, Cc and several
   recipients, a warning for a writer who may not be who they say, mails of
   one conversation together.
2. **Send**: built 2026-12-22. `email_send: on` delivers over SMTP, with a
   queue on disk, straight to the mail server of the recipient or through
   `email_relay`. What it takes to be accepted, learned the same day:
   the text as text, never base64; a DKIM signature; and a domain that is on
   no blocklist. xprs.chat was on the Spamhaus DBL two days after it was
   registered, and Proton refused every mail naming it; the same mail from
   `x3n5k5.xprs.dev` was taken (`email_send_as`). Outlook, GMX, Yahoo and
   T-Online refuse the home address itself (Spamhaus PBL).
3. **Administration**, in stages.
