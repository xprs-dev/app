import 'dart:convert';

/*
 * hal_permissions — which HAL surface a wapp is allowed to reach.
 *
 * Until this file existed, a wapp claimed a route by IMPORTING ITS SYMBOL.
 * `WappEngine._bindImports` offers every HAL import to every module and
 * swallows the failure when the module does not declare one:
 *
 *     for (final imp in allImports) {
 *       try { builder.addImports([imp]); } catch (_) { }
 *     }
 *
 * So the wasm's own import table was the access-control list, written by
 * whoever compiled the wasm. Any wapp that added `hal_lxmf_recv` received
 * every private message on the device -- `_lxmfInbox` has no recipient test --
 * and could raise its own notifications for them. That one is gone outright:
 * a permission is the wrong answer to a door that should not exist, and the
 * core delivers a message on the event bus instead. `hal_ble_scan_read` hands
 * out raw radio frames, with `from` and `rssi`, which is a transport opinion a
 * wapp is not supposed to have at all (docs/architecture.md §1) -- that one is
 * a copy taken after the receive door, so it is gated rather than removed.
 *
 * That is tolerable while every wapp in the tree is ours. It stops being
 * tolerable the moment somebody else's wapp can be installed, and designing
 * for that is the reason to do this before there are many of them rather than
 * after.
 *
 * ── The rule ─────────────────────────────────────────────────────────────
 * Anything that touches a communication path is GATED. A wapp reaches it only
 * if its `manifest.json` names the permission, which makes the claim explicit,
 * reviewable before install, and visible in one file rather than implied by a
 * symbol table nobody reads.
 *
 * Ungated, and deliberately so: the content APIs and the event bus. A wapp
 * hands the core CONTENT (`hal_xprs_send`) and is handed content back
 * (`hal_event_*`, `hal_msg_*`). Neither names a radio, so neither is a
 * transport. That pair is the whole intended surface, and a wapp built to it
 * needs no permission at all.
 */

/// A capability a wapp must declare in `manifest.json` to be granted.
class HalPermission {
  /// Read and write Reticulum datagrams directly.
  static const rnsRaw = 'transport.rns.raw';

  /// Open arbitrary TCP sockets (the APRS-IS uplink is the only user).
  static const socket = 'transport.socket';

  /// Send and receive NOSTR events and relay DMs.
  static const nostr = 'transport.nostr';

  /// The whole heard-traffic spool and the live monitor ring.
  static const spool = 'archive.read';

  /// Talk to a board over USB serial and write its flash.
  static const flash = 'device.flash';

  /// Set the radios plugged into this device and read what they hear.
  static const radio = 'device.radio';

  /// What the owner wrote down about people (PeopleBook): nicknames, notes,
  /// tags, the places they think people are. Private to this phone, so a
  /// wapp that shows those names says so.
  static const people = 'people.read';

  /// Make and run bots (XPRS.md 3.3): a callsign of its own that the wapp
  /// speaks as. A wapp reaches only the bots it made.
  static const bots = 'bots.run';

  /// Make, follow and keep collections (docs/plan-collections.md): what
  /// the wapp makes is signed with the person's key and served from this
  /// device, and what it keeps takes this device's disk.
  static const collections = 'collections.share';

  /// The person's e-mail: opening a mail or an attachment a gateway kept
  /// for them, with their key.
  static const email = 'email.read';

  static const all = [
    rnsRaw, socket, nostr, spool, flash, radio, people, bots, collections, email
  ];
}

/// Every gated import, by the name the wasm imports it under, mapped to the
/// permission that unlocks it. An import absent from this map is ungated.
///
/// Keyed on the import NAME rather than the Dart symbol, because that is what
/// a wasm module actually asks for and what a reviewer reads in a manifest.
const Map<String, String> kGatedImports = {
  // NO RADIO ENTRY, because there is no radio import left to gate.
  //
  // `ble_scan_*` and `ble_advertise*` are deleted from the host. A permission
  // was the wrong answer to them: gated or not, they handed a wapp every frame
  // this radio heard — with the advertiser's address and its RSSI, for traffic
  // addressed to other people — and let it put arbitrary bytes on the air under
  // a subtype the core had to GUESS from their content. Through them a wapp ran
  // a second digipeater and aired frames under other stations' callsigns.
  //
  // NO LXMF ENTRY either. `lxmf_send`/`lxmf_send2` named one Reticulum
  // destination, which is a wapp choosing a transport — and choosing the one
  // that cannot reach a station standing in the same room.
  //
  // A wapp says what it wants said with hal_xprs_post. What it hears
  // arrives on the event bus. Neither is gated, because neither is a lane.

  // Reticulum, raw.
  'rns_available': HalPermission.rnsRaw,
  'rns_recv': HalPermission.rnsRaw,
  'rns_broadcast': HalPermission.rnsRaw,
  'rns_send_to': HalPermission.rnsRaw,
  'rns_pull': HalPermission.rnsRaw,

  // Arbitrary sockets.
  'socket_open': HalPermission.socket,
  'socket_send': HalPermission.socket,
  'socket_recv': HalPermission.socket,
  'socket_close': HalPermission.socket,
  'socket_status': HalPermission.socket,

  // NOSTR, including decrypted relay DMs.
  'nostr_event_recv': HalPermission.nostr,
  'nostr_subscribe': HalPermission.nostr,
  'nostr_unsubscribe': HalPermission.nostr,
  'nostr_post': HalPermission.nostr,
  'relay_dm_recv': HalPermission.nostr,
  'relay_dm_fetch': HalPermission.nostr,
  'relay_dm_send': HalPermission.nostr,

  // The spool and the live ring: everything this station ever heard.
  'xprs_history': HalPermission.spool,
  'xprs_traffic': HalPermission.spool,
  'xprs_stations': HalPermission.spool,
  'xprs_station': HalPermission.spool,
  'station_read': HalPermission.spool,
  // What this station follows by callsign decides what the spool keeps.
  'xprs_follow': HalPermission.spool,
  'xprs_follow_kind': HalPermission.spool,
  'xprs_followed': HalPermission.spool,

  // A software radio on USB: what it listens to and what it lets in.
  'radio_scan': HalPermission.radio,
  'radio_state': HalPermission.radio,
  'radio_set': HalPermission.radio,
  // USB flashing: a wapp that can rewrite a board's flash says so.
  'flash_scan': HalPermission.flash,
  'flash_probe': HalPermission.flash,
  'flash_fetch': HalPermission.flash,
  'fwup_start': HalPermission.flash,
  'fwup_cancel': HalPermission.flash,
  'fwup_state': HalPermission.flash,
  'flash_write': HalPermission.flash,
  'flash_cancel': HalPermission.flash,
  'flash_state': HalPermission.flash,

  // Bots: a second callsign to speak as.
  'bots': HalPermission.bots,
  'bot_say': HalPermission.bots,
  'bot_group': HalPermission.bots,

  // Collections: signed with the person's key, served and kept here.
  'collections': HalPermission.collections,

  // The owner's notes on people.
  'people_get': HalPermission.people,
  'people_find': HalPermission.people,

  // The person's e-mail, opened with their key.
  'email': HalPermission.email,
};

/// Whether [importName] may be bound for a wapp holding [granted].
///
/// Default is REFUSE for anything gated. A wapp that declares nothing gets
/// the content APIs and the event bus, which is the surface a well-behaved
/// wapp is supposed to be written against.
bool halImportAllowed(String importName, Set<String> granted) {
  final needs = kGatedImports[importName];
  if (needs == null) return true;
  return granted.contains(needs);
}

/// The permissions a wapp package declares, or an empty set.
///
/// Read from `manifest.json`'s `permissions` array. Anything unparseable is
/// an empty grant rather than a full one: a manifest that cannot be read is
/// not a manifest that consents.
/// `"conversations": "wapp"` in `manifest.json`: the wapp keeps its own
/// conversation history (through `hal_db_*`) and the host's conversation
/// stores are a render cache it repaints -- nothing is persisted host-side.
/// Absent or anything else: the host persists, as before.
bool wappOwnsConversations(String? manifestJson) {
  if (manifestJson == null || manifestJson.isEmpty) return false;
  try {
    final m = jsonDecode(manifestJson);
    return m is Map && m['conversations'] == 'wapp';
  } catch (_) {
    return false;
  }
}

/// `"background": true` in `manifest.json`: the wapp runs headless (its
/// `module_tick` and its events) with its page closed, unless the person
/// turned "Run in background" off. A messenger that must receive, a seeder,
/// Check-in counting the time near stations. Absent: only when asked.
bool wappRunsInBackground(String? manifestJson) {
  if (manifestJson == null || manifestJson.isEmpty) return false;
  try {
    final m = jsonDecode(manifestJson);
    return m is Map && m['background'] == true;
  } catch (_) {
    return false;
  }
}

/// `"layout": "editor"` in `manifest.json`: the wapp is a wapp editor and the
/// host draws its editor around it (Projects, then Code / UI / Translations /
/// Settings, and opening straight onto one wapp from its Edit action).
bool wappUsesEditorLayout(String? manifestJson) {
  if (manifestJson == null || manifestJson.isEmpty) return false;
  try {
    final m = jsonDecode(manifestJson);
    return m is Map && m['layout'] == 'editor';
  } catch (_) {
    return false;
  }
}

/// The typeface a wapp asks for in its manifest (`"font": "inter"`), as a
/// font family the app ships, or null for the system font. Only fonts in
/// the app's own assets can be named.
String? wappFont(String? manifestJson) {
  if (manifestJson == null || manifestJson.isEmpty) return null;
  try {
    final m = jsonDecode(manifestJson);
    if (m is! Map) return null;
    return const {'inter': 'Inter'}['${m['font'] ?? ''}'.toLowerCase()];
  } catch (_) {
    return null;
  }
}

Set<String> declaredPermissions(String? manifestJson) {
  if (manifestJson == null || manifestJson.isEmpty) return const {};
  try {
    final m = jsonDecode(manifestJson);
    if (m is! Map) return const {};
    final p = m['permissions'];
    if (p is! List) return const {};
    return p.whereType<String>().toSet();
  } catch (_) {
    return const {};
  }
}
