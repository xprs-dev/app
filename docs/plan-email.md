# Plan: e-mail into XPRS through a gateway

> Status: plan, 2026-12-21, decisions by the owner the same day. Nothing
> built yet. Replaces `plan-mail-bridge.md` (2026-08, NOSTR-keyed, written
> before archives and the callsign directory).
> First gateway: the n5 server, `X3N5K5`, receiving for `xprs.chat`.

## 1. The idea in one paragraph

An e-mail server is a gateway from another network (XPRS.md 3.2, 9.11.5),
exactly as a LoRa gateway is for Meshtastic. Mail to `<callsign>@xprs.chat`
arrives at the gateway, which writes it as an ordinary XPRS message from the
e-mail sender, unsigned, `via:` the gateway, sealed so only the recipient can
read it, and hands it to the archives of the recipient like any other mail. From
there nothing is new: the archives hold it, the devices of the person fetch it,
receipts end custody.

## 2. Decisions (owner, 2026-12-21)

1. **Who may receive and send:** everyone registered in the callsign
   directory. Who may send through which gateway is defined later, with the
   gateway protocol; until then every directory callsign may.
2. **Privacy:** the whole `.eml` is encrypted to the public key of the recipient.
   Only the holder of the private key can open it, whatever happens to the
   archives that keep it.
3. **Identity:** the packet is the words of the e-mail sender; `via:` names the
   gateway that received it (`X3N5K5` now, any server later), so a reader
   always sees where it entered XPRS. The gateway never signs it as its own.

## 3. Today (measured 2026-12-21)

- DNS: `xprs.chat MX 10 mail.xprs.chat`, `mail.xprs.chat A 178.202.105.29`
  (n5), SPF `v=spf1 mx -all`. Nothing listens on n5 port 25 and the
  FRITZ!Box does not forward it: mail for xprs.chat currently goes nowhere.
- Outbound port 25 from n5 is open (Gmail answers), but the address is a
  Vodafone home pool with reverse DNS `ip-178-202-105-029.um47.pools...`:
  large providers will file mail from it as spam or refuse it (section 8).
- No SMTP code exists in any repository.
- Already in place and reused: the directory and keys file on hub1
  (callsign to key), `XprsSend`, custody, `XprsMailbox` deposit to the
  recipient `t:mailbox hold:` archives, `q:mail`, the media store and the
  file lanes.

## 4. The packet

```
t:message f:EM1A2B3C4D d:X1ABCD ts:2026-12-21_16:04 zmid:<from Message-ID>
  k:<one-time public key> x:<sealed: sender address, subject, first lines>
  file:<sha256>.<ext> size:<bytes> via:X3N5K5
```

- **`f:EM` + 8 hex digits**, the first four bytes of SHA-256 of the sender
  address in lower case. A new pair of letters for a new network, as 3.2
  allows ("a further one takes two more letters and nothing else changes").
  Every gateway maps one address to the same callsign with no table, so two
  gateways that receive the same mail compose the same packet.
- **Unsigned**, `via:` last (9.11.5, 3.2). A reader shows it as an e-mail
  relayed by the gateway in `via:`, never as established.
- **`zmid:`** from the mail `Message-ID`, and `ts:` from its `Date:` to the
  minute: two gateways (a second MX later) give one identifier (section 5),
  and the receiver keeps one.
- **No scope**: e-mail is internet traffic already, and a direct message to
  a callsign travels.
- **Sealed with a one-time key.** The gateway makes a fresh key pair per
  mail, seals `x:` with ECDH(one-time private, recipient public) exactly as
  6.2, and puts the one-time public key in `k:`. 6.2 already says the
  recipient takes the sender key "from `k:` where the packet carries one".
  Nobody but the recipient can open it, the gateway included once it has
  forgotten the one-time key (it does, at once).
- **The whole mail as a file**: the raw `.eml` sealed under the same key
  (AES-256-CBC, IV first, as 6.2), stored in the media store by the hash of
  the SEALED bytes, referenced in `file:`. Archives and holders keep and
  serve bytes they cannot read. A mail whose text fits the message is still
  sent with its file, so attachments and headers are never lost.
- **No new wire words.** `k:`, `x:`, `file:`, `zmid:` and `via:` exist; `EM`
  is a value in 3.2 list. Spec changes: the `EM` row in 3.2, one sentence in
  9.11.5 (a gateway may seal a direct message to its recipient with a
  one-time key in `k:`), one in 7.7.7 (the file of such a message is sealed
  under the same key; its extension is settled in that text).

## 5. Where each piece goes (architecture.md section 3)

| piece | layer | learns of change by |
|---|---|---|
| SMTP listener: EHLO, STARTTLS (StationReach certificate), MAIL, RCPT, DATA, QUIT | core `services/station/email/smtp_listener_io.dart` | socket events; one 5 min idle deadline per connection (RFC 5321) |
| recipient check at RCPT: a directory callsign with a known key | core, keyed lookup (`RnsService.pubkeyForCallsign`, `XprsPeople`) | called per RCPT |
| intake: headers, SPF/DKIM/DMARC verdicts, the summary, sealing, the packet | core `services/station/email/email_intake.dart`, pure; MIME and sealing of big mails on a worker | called once per accepted mail |
| handing it on | the receive door `PacketGateway.receiveInternet(bearer:'email')`, then custody and `XprsMailbox` | existing |
| deposit of carried gateway mail to the recipient holders | core `XprsMailbox.armDeposit`: today it skips anything with `via:`; it learns to deposit mail whose `via:` is our own archive name | existing deposit path |
| settings | server: `email:` block in `config.yaml` (domain, port, size cap), passed to core | read at start |
| reading it | app/wapp: Chat shows sender, subject, text; opens the decrypted `.eml` | `xprs.message` as today |

Server rule 1 holds: no XPRS logic in the server, it only passes settings,
as for every station feature (architecture.md "A server and a phone are the
same archive").

## 6. Memory and cost (n5 has a 1 GB cap and must stay far below it)

- DATA is streamed to a spool file, never held whole; at most 64 KiB of a
  connection on the heap.
- Caps: 10 MB per mail (config), 4 connections at once, a per-IP rate.
- Sealing streams the spool file through AES on a worker isolate; the media
  store takes it in 256 KiB pieces.
- One `perf: email` line per mail: bytes, milliseconds, verdict.
- Target: under 20 MB extra at peak, near zero idle. Measured with
  `~/memlog` before and after.

## 7. Abuse

- Unknown recipients refused at RCPT (550): no bounce is ever generated, so
  the gateway cannot be used to spam third parties.
- DMARC `p=reject` failures refused; other SPF/DKIM results go in the sealed
  summary for the reader.
- Not an open relay: only `@xprs.chat` accepted, nothing forwarded out.
- Per recipient quota on the archive side follows the existing mail shelf
  rules.

## 8. Sending (after receiving works)

Every directory callsign may send. The shape that follows from section 4:
a reply goes `t:message f:X1ABCD d:EM1A2B3C4D x:...` to the gateway that
carried the original, which knows the address it hashed (it keeps
`EM` -> address for mail it received, the one table it needs). A first mail
to a new address needs the address itself: that is the gateway protocol to
define later. Deliverability is the real obstacle: n5 is on a home IP.
Options to decide then: an SMTP relay service, a small VPS as the sending
gateway, or a business line with its own reverse DNS; plus DKIM and DMARC
for xprs.chat.

## 9. Setup on n5

1. FRITZ!Box: forward TCP 25 to n5 (`~/.config/fritzbox`), then check from
   outside that Vodafone passes inbound 25.
2. `mail.xprs.chat` added to the names StationReach gets a certificate for.
3. `email:` block on in `/etc/xprs-server/config.yaml`, install
   (`xprs-server-update`).

## 10. Phases and tests

1. **Receive.** Spec text (section 4), core listener and intake with unit
   tests (an SMTP conversation fed to the listener; sealed packet opens with
   the recipient key only), the deposit change with a simulation in the
   `xprs_mail_relay_sim_test` pattern, server config, n5 setup. Live check:
   a mail from an outside account to `X1WATT@xprs.chat`, shown in the
   desktop app, screenshots.
2. **Read.** Chat shows the sender address, subject and text, and opens the
   decrypted `.eml` with its attachments.
3. **Send.** Section 8, after the gateway protocol and the deliverability
   choice.
