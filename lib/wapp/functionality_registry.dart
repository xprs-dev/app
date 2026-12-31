/*
 * FunctionalityRegistry — map of functionalityId → providers.
 *
 * The launcher rebuilds this whenever it scans for wapps. Providers
 * are WappManifest entries whose manifest.json declared one or more
 * functionality IDs under `provides.functionalities`, plus a
 * synthetic "XPRS Core" entry for the HAL capabilities built
 * into the runtime itself.
 *
 * Each functionality carries an optional [FunctionalityDef] with
 * endpoint signatures (params, return types) so alternative
 * providers know exactly what contract they must implement.
 */

import '../launcher/launcher.dart' show WappManifest;
import '../services/i18n/core_i18n.dart';
import '../connections/hal/connection_functionalities.dart';

// The API definition data classes (ParamDef/ReturnDef/EndpointDef/
// FunctionalityDef) live in functionality_def.dart so lib/connections/ can
// build transport [FunctionalityDef]s without importing this registry. They
// are re-exported here so existing importers keep compiling unchanged.
export 'functionality_def.dart';
import 'functionality_def.dart';

// ── Registry ────────────────────────────────────────────────────────

class FunctionalityRegistry {
  FunctionalityRegistry._();
  static final FunctionalityRegistry instance = FunctionalityRegistry._();

  final Map<String, List<WappManifest>> _providers = {};

  /// API definitions keyed by functionality ID. Populated from core
  /// definitions and from wapp manifests that use the rich object
  /// format in `provides.functionalities`.
  final Map<String, FunctionalityDef> _defs = {};

  /// Every wapp manifest seen in the last launcher scan (not including
  /// the synthetic core entry). Read by [WappFileAssociations] so file
  /// handlers don't need a second scan of the wapp folders.
  final List<WappManifest> _allManifests = [];

  /// Manifests of all currently-installed wapps from the latest scan.
  List<WappManifest> get allManifests => List.unmodifiable(_allManifests);

  void clear() {
    _providers.clear();
    _defs.clear();
    _allManifests.clear();
  }

  void registerCore() {
    for (final entry in coreFunctionalities.entries) {
      (_providers[entry.key] ??= []).add(_coreManifest);
      _defs[entry.key] = entry.value;
    }
  }

  void register(WappManifest manifest) {
    _allManifests.add(manifest);
    for (final id in manifest.providedFunctionalities) {
      if (id.isEmpty) continue;
      (_providers[id] ??= []).add(manifest);
    }
    // Merge any rich definitions the manifest carries.
    for (final def in manifest.functionalityDefs) {
      if (def.id.isEmpty) continue;
      // Wapp definitions don't overwrite core — they supplement.
      _defs.putIfAbsent(def.id, () => def);
    }
  }

  List<WappManifest> providersFor(String functionalityId) {
    return List.unmodifiable(_providers[functionalityId] ?? const []);
  }

  /// The definition, with its one-line title in the person's language.
  ///
  /// The table below is the API contract: endpoint, parameter and return
  /// documentation that mirrors the C header and is exported as JSON for
  /// wapp authors, so it stays English like the header. Only the
  /// functionality's TITLE is read by a person browsing the registry, and
  /// that is resolved here, at read time, so a language switch applies and
  /// a scan that ran before the tables loaded does not freeze the key into
  /// the table. A wapp's own definition carries whatever its manifest said.
  FunctionalityDef? defFor(String functionalityId) {
    final def = _defs[functionalityId];
    if (def == null) return null;
    final key = 'functionalities.$functionalityId';
    final title = tr(key);
    if (title == key) return def; // not one of ours, or no table yet
    return FunctionalityDef(def.id, title, def.endpoints);
  }

  Set<String> get allFunctionalityIds => _providers.keys.toSet();

  Map<String, List<String>> toJson() => {
        for (final entry in _providers.entries)
          entry.key: [for (final p in entry.value) p.id],
      };

  static final WappManifest _coreManifest = WappManifest(
    id: 'xprs.core',
    name: 'core',
    title: 'XPRS Core',
    description: 'Built-in HAL capabilities provided by the XPRS runtime.',
    kind: 'system',
    dirPath: '',
    providedFunctionalities: coreFunctionalities.keys.toList(),
  );

  // ── Core HAL API definitions ──────────────────────────────────────

  static final coreFunctionalities = <String, FunctionalityDef>{
    'hal.log': FunctionalityDef('hal.log', 'Logging', [
      EndpointDef('hal_log', 'Write a log message', [
        ParamDef('level', 'int', '0=debug, 1=info, 2=warn, 3=error'),
        ParamDef('msg', 'string', 'Message text'),
      ], ReturnDef('void')),
    ]),
    'hal.time': FunctionalityDef('hal.time', 'Time functions', [
      EndpointDef('hal_time_ms', 'Monotonic ms since host start', [],
          ReturnDef('uint64', 'Milliseconds')),
      EndpointDef('hal_time_epoch', 'Unix epoch seconds (0 if no RTC)', [],
          ReturnDef('uint64', 'Seconds')),
    ]),
    'hal.yield': FunctionalityDef('hal.yield', 'Cooperative multitasking', [
      EndpointDef('hal_yield', 'Yield to other tasks (ESP32)', [],
          ReturnDef('void')),
    ]),
    'hal.platform':
        FunctionalityDef('hal.platform', 'Platform identification', [
      EndpointDef('hal_platform', 'Get platform name', [
        ParamDef('buf', 'buffer', 'Output buffer'),
      ], ReturnDef('uint32', 'Bytes written. Values: esp32, android, linux-desktop, linux-cli')),
    ]),
    'hal.heap': FunctionalityDef('hal.heap', 'Heap status', [
      EndpointDef('hal_heap_free', 'Free heap bytes available to module', [],
          ReturnDef('uint32', 'Bytes')),
    ]),
    'hal.kv': FunctionalityDef(
        'hal.kv', 'Key-value storage (scoped per module)', [
      EndpointDef('hal_kv_get', 'Read a value by key', [
        ParamDef('key', 'string', 'Key to look up'),
      ], ReturnDef('bytes', 'Value bytes, 0 length if not found')),
      EndpointDef('hal_kv_set', 'Write a key-value pair', [
        ParamDef('key', 'string'),
        ParamDef('value', 'bytes'),
      ], ReturnDef('int', '0 on success, -1 on error')),
      EndpointDef('hal_kv_delete', 'Delete a key', [
        ParamDef('key', 'string'),
      ], ReturnDef('int', '0 on success, -1 if not found')),
      EndpointDef('hal_kv_list', 'List keys by prefix', [
        ParamDef('prefix', 'string', 'Key prefix to match'),
      ], ReturnDef('uint32', 'Count of matching keys; null-separated in buffer')),
      EndpointDef('hal_kv_exists', 'Check if a key exists', [
        ParamDef('key', 'string'),
      ], ReturnDef('int', '1 if exists, 0 if not')),
      EndpointDef('hal_kv_size', 'Get value size without reading', [
        ParamDef('key', 'string'),
      ], ReturnDef('uint32', 'Size in bytes, 0 if not found')),
    ]),
    'hal.i18n': FunctionalityDef('hal.i18n', 'Internationalization', [
      EndpointDef('hal_i18n_get', 'Look up translation key against lang/*.json', [
        ParamDef('key', 'string', 'Translation key'),
      ], ReturnDef('string', 'Translated text, empty if missing')),
    ]),
    'hal.file':
        FunctionalityDef('hal.file', 'File I/O (scoped per module)', [
      EndpointDef('hal_file_open', 'Open a file', [
        ParamDef('path', 'string', 'Relative path'),
        ParamDef('mode', 'int', '0=read, 1=write, 2=append'),
      ], ReturnDef('int', 'Handle (>=0) or -1 on error')),
      EndpointDef('hal_file_read', 'Read from an open file', [
        ParamDef('handle', 'int'),
      ], ReturnDef('int', 'Bytes read, 0 on EOF, -1 on error')),
      EndpointDef('hal_file_write', 'Write to an open file', [
        ParamDef('handle', 'int'),
        ParamDef('data', 'bytes'),
      ], ReturnDef('int', 'Bytes written or -1 on error')),
      EndpointDef('hal_file_close', 'Close a file handle', [
        ParamDef('handle', 'int'),
      ], ReturnDef('void')),
    ]),
    'hal.socket': FunctionalityDef(
        'hal.socket', 'Raw TCP sockets (async, host network)', [
      EndpointDef('hal_socket_open', 'Open a TCP connection', [
        ParamDef('host', 'string'),
        ParamDef('port', 'int'),
      ], ReturnDef('int', 'Handle (>=0) or -1 on error')),
      EndpointDef('hal_socket_status', 'Connection state', [
        ParamDef('handle', 'int'),
      ], ReturnDef('int', '0=connecting, 1=open, 2=closed/error')),
      EndpointDef('hal_socket_send', 'Queue bytes to send', [
        ParamDef('handle', 'int'),
        ParamDef('data', 'bytes'),
      ], ReturnDef('int', 'Bytes accepted or -1 on error')),
      EndpointDef('hal_socket_recv', 'Drain received bytes', [
        ParamDef('handle', 'int'),
      ], ReturnDef('int', 'Bytes read (0 if none yet)')),
      EndpointDef('hal_socket_close', 'Close the connection', [
        ParamDef('handle', 'int'),
      ], ReturnDef('void')),
    ]),
    'hal.db': FunctionalityDef(
        'hal.db', 'SQL databases (zx stores, scoped per module)', [
      EndpointDef('hal_db_open', 'Open/create a database under the wapp data dir (stored as <path>.zx; encrypted in an encrypted profile)', [
        ParamDef('path', 'string', 'Relative path (no leading / or ..)'),
      ], ReturnDef('int', 'Handle (>=0) or -1 on error')),
      EndpointDef('hal_db_exec', 'Run a non-SELECT statement (SQL, run by zx)', [
        ParamDef('handle', 'int'),
        ParamDef('sql', 'string'),
        ParamDef('params', 'string', 'Optional JSON array bound to ? placeholders'),
      ], ReturnDef('int', '0 on success, -1 on error')),
      EndpointDef('hal_db_query', 'Run a SELECT; rows as a JSON array', [
        ParamDef('handle', 'int'),
        ParamDef('sql', 'string'),
        ParamDef('params', 'string', 'Optional JSON array bound to ? placeholders'),
      ], ReturnDef('int', 'Bytes written, -1 on error, -2 if buffer too small')),
      EndpointDef('hal_db_error', 'Read the last error for a handle', [
        ParamDef('handle', 'int'),
      ], ReturnDef('uint32', 'Bytes written')),
      EndpointDef('hal_db_close', 'Close a database handle', [
        ParamDef('handle', 'int'),
      ], ReturnDef('void')),
    ]),
    'hal.crypto': FunctionalityDef(
        'hal.crypto', 'Generic crypto with caller-supplied keys', [
      EndpointDef('hal_crypto_keygen', 'Generate a secp256k1 keypair', [],
          ReturnDef('uint32', 'Bytes written: JSON {priv,pub} hex')),
      EndpointDef('hal_crypto_sign', 'Sign a message (SHA-256 then BIP-340)', [
        ParamDef('priv', 'string', 'Private key hex'),
        ParamDef('msg', 'bytes'),
      ], ReturnDef('uint32', 'Bytes written: signature hex, 0 on error')),
      EndpointDef('hal_crypto_verify', 'Verify a signature', [
        ParamDef('pub', 'string', 'x-only public key hex'),
        ParamDef('sig', 'string', 'Signature hex'),
        ParamDef('msg', 'bytes'),
      ], ReturnDef('int', '1 if valid, 0 otherwise')),
      EndpointDef('hal_crypto_random', 'Fill a buffer with random bytes', [
        ParamDef('len', 'int'),
      ], ReturnDef('uint32', 'Bytes written')),
      EndpointDef('hal_crypto_aes_encrypt', 'AES-256-CBC encrypt (IV prepended)', [
        ParamDef('key', 'bytes', '32 bytes'),
        ParamDef('data', 'bytes'),
      ], ReturnDef('uint32', 'Bytes written, 0 on error')),
      EndpointDef('hal_crypto_aes_decrypt', 'AES-256-CBC decrypt (IV||ciphertext)', [
        ParamDef('key', 'bytes', '32 bytes'),
        ParamDef('data', 'bytes'),
      ], ReturnDef('uint32', 'Bytes written, 0 on error')),
    ]),
    'hal.rns': FunctionalityDef(
        'hal.rns', 'Reticulum peer-to-peer datagrams (scoped per wapp)', [
      EndpointDef('hal_rns_identity', 'This device RNS destination hex', [],
          ReturnDef('uint32', 'Bytes written, 0 if node down')),
      EndpointDef('hal_rns_broadcast', 'Broadcast a datagram to peers running this wapp', [
        ParamDef('payload', 'bytes'),
      ], ReturnDef('int', '1 if queued, -1 on error')),
      EndpointDef('hal_rns_available', 'Size of next inbound datagram', [],
          ReturnDef('uint32', '0 if none')),
      EndpointDef('hal_rns_recv',
          'Read next inbound datagram (JSON {from,payload,ts,via}); via is the '
          'bearer it arrived on: ble/lan/espnow/lora/wifi/vhf/uhf/hf, or rns '
          'when it came over the internet', [],
          ReturnDef('uint32', 'Bytes written, 0 if none')),
      EndpointDef('hal_rns_status', 'Node status JSON (up,mode,paths,observed,…)', [],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
      EndpointDef('hal_rns_hubs', 'Configured bootstrap hubs [{endpoint,connected}]', [],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
      EndpointDef(
          'hal_rns_nodes',
          'Observed network graph {nodes,edges,counts} (filtered). Each node '
          'carries the core\'s verdict: class (user|station|device|empty), '
          'mobility (fixed|movable), meta.bearers (every lane that reaches it, '
          'rns included), meta.reachable and meta.evidence. `counts` is '
          '{users,stations,devices}:{seen,reachable} plus hubs and unnamed. A '
          'Reticulum destination with no XPRS callsign is not a device: with '
          'xprsOnly it is absent, and it never carries a class',
          [
            ParamDef('filter', 'string',
                'JSON {service,xprsOnly,search,role,localOnly} (empty = none); '
                'role is alwayson|archive|normal and buckets a node by what it '
                'serves; xprsOnly keeps only devices we can name'),
          ],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
    ]),
    'hal.node': FunctionalityDef('hal.node',
        'The directory role: what this device answers for, and at whose invitation', [
      EndpointDef('hal_node_status',
          'Directory status JSON (volunteer,serving,pointers,authors,syncPeers,hardware\u2026)', [],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
      EndpointDef('hal_node_peers',
          'Directories and leaves this device knows, as people-widget sections', [],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
      EndpointDef('hal_node_set_pref',
          'Set a node tunable "key=value" (volunteer=off|auto|always, topics=csv)', [
        ParamDef('kv', 'string', 'key=value'),
      ], ReturnDef('int', '0 ok, -1 unknown key/bad value')),
      EndpointDef('hal_node_maint',
          'Previewed maintenance rows — each says exactly what it would remove', [],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
      EndpointDef('hal_node_sweep',
          'Run a previewed sweep by row id ("sweep:old7d", "provider:<pub>")', [
        ParamDef('id', 'string', 'the id of the row the user tapped'),
      ], ReturnDef('int', 'pointers removed, -1 on error')),
    ]),
    'hal.archive': FunctionalityDef('hal.archive',
        'The archive: storage volunteered for other people, and what is on it', [
      EndpointDef('hal_archive_status',
          'Archiver status JSON (quotaGb,usedBytes,items,followed,topics,from*\u2026)', [],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
      EndpointDef('hal_archive_items',
          'Where the space went: totals by tier, biggest depositors, and previewed cleanups', [],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
      EndpointDef('hal_archive_drop',
          'Run a previewed cleanup, or evict one depositor ("sweep:*" / "origin:<pub>")', [
        ParamDef('id', 'string', 'the id of the row the user tapped'),
      ], ReturnDef('int', 'files removed, -1 on error')),
      EndpointDef('hal_archive_set_pref',
          'Set an archiver tunable "key=value" (quotaGb, followed, topics, fromLan, fromBluetooth, fromRadio, fromWifiDirect, mirrorSmall)', [
        ParamDef('kv', 'string', 'key=value'),
      ], ReturnDef('int', '0 ok, -1 unknown key/bad value')),
    ]),
    'hal.xprs': FunctionalityDef('hal.xprs',
        'What this device has heard on the air: XPRS stations and packets, '
        'read-only \u2014 a wapp says things through hal_xprs_post, where it '
        'supplies words and the core chooses every transport. Nothing '
        'here steers delivery. Internet traffic is not in the diagnostics: '
        'the bearer is recorded where a packet arrives and only radio/local '
        'bearers are collected, so there is nothing to filter out later.', [
      EndpointDef(
          'hal_xprs_stations',
          'Stations heard over the air, as people-widget sections '
          '[{title,items:[{id,title,subtitle,tags,kind}]}]; kind is '
          'user, station or device (XPRS \u00a73)',
          [],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
      EndpointDef(
          'hal_station_read',
          'What another station offers through its visitor API, as the last '
          'visit learned it; answers at once and core.station says when to '
          'read again. Request {call, get:"offers"|"folders"|"items"|"ways"|"forget", '
          'room?, folder?, offset?}. Every answer carries state '
          '(loading|ready|failed), busy and why?. offers: {serve, tabs, known, '
          'rooms:[{call,name,about,kind,private,role,can_post,members}]}; '
          'folders: {folders:[{id,title,count,cover}]}; items: {total, offset, '
          'items:[{id,caption,name,size,from,ts,likes,liked,preview,file}]}, '
          'preview/file/cover being media tokens for hal_media_fetch; '
          'get:"active" (no call): who was active in the last 24 h, on '
          'which network, and who is heard now, the numbers the launcher '
          'shows: {online, reach, day, nets:[{id,name,n,reach}], kinds:{user,'
          'station,bot,device}, offset, rows:[{call,ts,net,kind?,online?}]}, '
          '200 rows a page, newest first; reach is how many a message can '
          'get to (XPRS and the networks on the air), day everybody listed; '
          'get:"ways" (a diagnostic, nothing to decide from): {self, busy, '
          'routes:[{sure, hops:[{from,to,bearer,reach,know:heard|asked|said|'
          'guess,age_s?,rssi?}]}]}',
          [ParamDef('request', 'string', 'the JSON request')],
          ReturnDef('int', 'Bytes written, 0 on a bad request, negated required size if too small')),
      EndpointDef(
          'hal_xprs_station',
          'One station heard this hour, flat: {call,kind,bearer,bearers,rssi,'
          'lastMs,agoMs,lastDirectMs,packets,peers?,mail?,uptime?,lifetime?,'
          'fw?,count?,serve?,hears?,sig?,readings?,npub?,pos?,acc?}; npub is the '
          'station key the core holds for it, to seal to with hal_encrypt; '
          'pos/acc where it says it is (its beacon, coarsened by its owner)',
          [ParamDef('call', 'string', 'its callsign')],
          ReturnDef('int', 'Bytes written, 0 when not heard, negated required size if too small')),
      EndpointDef(
          'hal_xprs_position',
          'This station\'s position as its owner shares it (Settings > '
          'Privacy), coarsened to their radius: {pos,acc} (XPRS \u00a715.1)',
          [],
          ReturnDef('int', 'Bytes written, 0 when no position is shared, negated required size if too small')),
      EndpointDef(
          'hal_xprs_kind',
          'What an address names, by the core\'s one rule: user, station, '
          'device, foreign (another network, XPRS \u00a73.2), closed (an X5 '
          'group) or open (an open group\'s name, \u00a77.3)',
          [ParamDef('addr', 'string', 'a callsign or a group name')],
          ReturnDef('int', 'Bytes written, 0 for an empty address, negated required size if too small')),
      EndpointDef(
          'hal_xprs_follow',
          'Follow (on=1) or stop following (on=0) a station by callsign '
          '(XPRS \u00a712): its packets are kept, and fetched from the chosen '
          'archivers while it is out of earshot. The core decides how.',
          [
            ParamDef('call', 'string', 'its callsign'),
            ParamDef('on', 'int', '1 follow, 0 stop'),
          ],
          ReturnDef('int', '0 ok, -1 empty, malformed or a group')),
      EndpointDef(
          'hal_xprs_follow_kind',
          'Follow (on=1) or stop following (on=0) a packet TYPE by its t: '
          'word: its undirected publications are kept from anyone, heard here '
          'or replayed by the chosen archivers (cmd:history kind:<type> '
          'since:<newest held>), one row per packet; read them with '
          'hal_xprs_history. Per wapp. The core decides how.',
          [
            ParamDef('kind', 'string', 'the packet type, e.g. event'),
            ParamDef('on', 'int', '1 follow, 0 stop'),
          ],
          ReturnDef('int', '0 ok, -1 not a packet type')),
      EndpointDef(
          'hal_xprs_followed',
          'The stations followed by callsign, a JSON array of bare callsigns',
          [],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
      EndpointDef(
          'hal_xprs_discover',
          'Ask what is in local reach to identify itself now (XPRS \u00a78 '
          'q:identity), rather than at its next beacon. Where to ask is the '
          'core\'s; the answers are ordinary packets and show up in '
          'hal_xprs_stations. Throttled to one sweep per 30 s.',
          [],
          ReturnDef('int', '1 asked, 0 not now (no LAN, or asked recently)')),
      EndpointDef(
          'hal_xprs_traffic',
          'Recent XPRS packets, oldest first '
          '[{ts,bearer,rssi,from,to,type,id,mine,wire}] \u2014 includes packets '
          'addressed to other stations',
          [],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
      EndpointDef(
          'hal_xprs_history',
          'The persistent spool of heard packets (XPRS \u00a724 serve:archive), '
          'newest first. Query JSON {since,until,only,types,to,from,kind,limit} '
          '\u2014 since/until are XPRS timestamps, only matches sender or '
          'addressee, from is exactly one author, kind (user, device) every '
          'author of that kind, '
          'types is a list of packet types to keep, to is a list of '
          'destinations to keep ("" = undirected) \u2014 returns '
          '[{ts,bearer,rssi,from,to,type,id,mine,own,sig,heard,wire}]',
          [
            ParamDef('query', 'string', 'JSON filter, "{}" for the latest'),
          ],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
      EndpointDef(
          'hal_xprs_groups',
          'The closed groups (XPRS \u00a726) this station knows, with OUR '
          'standing in each \u2014 '
          '[{call,nick,role,admin,members,candidates,verified,parent}]. '
          '`role` is one of admin/mod/member/invited/none; only member, mod '
          'and admin may post (\u00a726.3.1: a grant confers nothing until '
          'accepted). `parent` names the group that lists this one as a '
          'subgroup (\u00a710.2), absent for a root',
          [],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
      EndpointDef(
          'hal_xprs_group_create',
          'Found a closed group (XPRS \u00a710.1) and announce it. The core '
          'signs the founding with the profile key, naming the chosen '
          'archivers as its witnesses; this person is its admin. Writes the '
          'group\'s X5 callsign into out',
          [
            ParamDef('nick', 'string', 'Readable name for the group, may be empty'),
          ],
          ReturnDef('int', 'Bytes written, -1 when no group could be minted')),
      EndpointDef(
          'hal_xprs_names',
          'Who is there by name: people, stations and groups known by a '
          'verified t:identity, heard here or replayed by the archivers '
          '(XPRS \u00a712.9.4). [{call,nick,kind,ts}], newest first; '
          '`core.names` says when to read again',
          [
            ParamDef('query', 'string',
                'JSON {"q": text, "kind": "group"|"user"|"station"|"", '
                '"limit": n, "ask": true to ask the archivers now}'),
          ],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
      EndpointDef(
          'hal_xprs_group_invite',
          'Offer membership of a closed group to one station (XPRS \u00a726.3, '
          'a grant with role member). Signed by the core as the admin, with '
          'the profile key (\u00a710.6). Not a member until they accept (\u00a726.3.1)',
          [
            ParamDef('group', 'string', 'The group, "X5..." or "#X5..."'),
            ParamDef('call', 'string',
                'The callsign to invite, or several separated by commas'),
          ],
          ReturnDef('int', '0 offered, -1 refused (not the admin)')),
      EndpointDef(
          'hal_xprs_group_remove',
          'Take a member\'s place in a closed group away (XPRS \u00a726.3, a '
          'revoke). Signed by the core as the admin, with the profile key '
          '(\u00a710.6). Needs no acceptance (\u00a726.3.1)',
          [
            ParamDef('group', 'string', 'The group, "X5..." or "#X5..."'),
            ParamDef('call', 'string', 'The callsign to remove'),
          ],
          ReturnDef('int', '0 removed, -1 refused (not the admin)')),
      EndpointDef(
          'hal_xprs_group_private',
          'Make a closed group private (sealed with a reading key; members '
          'read) or public (anyone reads; members post), XPRS \u00a710.7.1. '
          'Only the admin',
          [
            ParamDef('group', 'string', 'The group, "X5..." or "#X5..."'),
            ParamDef('on', 'int', '1 private, 0 public'),
          ],
          ReturnDef('int', '0 done, -1 refused (not the admin)')),
      EndpointDef(
          'hal_xprs_group_appoint',
          'Make a member a moderator (an offer they accept, staying a member '
          'meanwhile) or take the role back (at once), XPRS \u00a710.3. Only '
          'the admin appoints',
          [
            ParamDef('group', 'string', 'The group, "X5..." or "#X5..."'),
            ParamDef('call', 'string', 'The member'),
            ParamDef('on', 'int', '1 appoint, 0 take the role back'),
          ],
          ReturnDef('int', '0 done, -1 refused (not the admin)')),
      EndpointDef(
          'hal_xprs_group_leave',
          'Leave a closed group (XPRS \u00a726.3.1, leave:group), signed with '
          'this station\'s own key: the member\'s own decision, on the record',
          [
            ParamDef('group', 'string', 'The group, "X5..." or "#X5..."'),
          ],
          ReturnDef('int', '0 left, -1 refused (not a member)')),
      EndpointDef(
          'hal_xprs_group_folder',
          'Make a folder inside a closed group: a subgroup (XPRS \u00a710.2) '
          'with its own key and roster, listed by the parent with role:sub. '
          'Only the parent\'s admin can list it. Writes the folder\'s X5 '
          'callsign into out; nobody is offered a place in it until invited',
          [
            ParamDef('parent', 'string', 'The parent group, "X5..." or "#X5..."'),
            ParamDef('nick', 'string', 'Readable name for the folder, may be empty'),
          ],
          ReturnDef('int',
              'Bytes written, -1 when refused (not the admin, or too deep)')),
      EndpointDef(
          'hal_xprs_group_rank',
          'Public groups ranked across the groups indexes of this '
          'station\'s archivers (XPRS \u00a712.9.7): by activity, members or '
          'growth. Open groups rank by activity only. Asking also reads an '
          'index an archiver named since; its answer arrives as core.groups',
          [
            ParamDef('by', 'string', 'active, members or growing'),
            ParamDef('out', 'buffer', 'JSON {sources, rows:[{g, name, open, '
                'members, posts, posters, joins}]}'),
          ],
          ReturnDef('int', 'Bytes written; negative: the size needed')),
      EndpointDef(
          'hal_xprs_group_closed',
          'Close a group or a folder to new posts, or open it again: '
          'state:closed / state:open under t:moderate (XPRS \u00a710.4.2). '
          'Its admin and its moderators can, and still post while it is closed',
          [
            ParamDef('group', 'string', 'The group, "X5..." or "#X5..."'),
            ParamDef('on', 'int', '1 closes it, 0 opens it'),
          ],
          ReturnDef('int', '0 announced, -1 refused')),
      EndpointDef(
          'hal_xprs_group_rename',
          'Rename a closed group or a folder: the nick: of its own '
          't:identity (XPRS \u00a76.3.2, \u00a710.1), signed with the group '
          'key, so only its admin can',
          [
            ParamDef('group', 'string', 'The group, "X5..." or "#X5..."'),
            ParamDef('nick', 'string', 'The new name'),
          ],
          ReturnDef('int', '0 announced, -1 refused')),
      EndpointDef(
          'hal_xprs_group_picture',
          'Set a closed group\'s picture: its own t:identity with file: '
          '(XPRS \u00a76.3.2, \u00a710.1), signed by its admin with their own '
          'key, so only its admin can. The token is a picture the host\'s picker made; '
          'empty takes the picture back',
          [
            ParamDef('group', 'string', 'The group, "X5..." or "#X5..."'),
            ParamDef('token', 'string', 'file:<sha>.<ext>, or empty'),
          ],
          ReturnDef('int', '0 announced, -1 refused')),
      EndpointDef(
          'hal_xprs_group_accept',
          'Accept the membership of a closed group this station was offered '
          '(XPRS \u00a726.3.1). Signed by the core with the profile key; the '
          'core finds the offer, the caller names only the group',
          [
            ParamDef('group', 'string', 'The group, "X5..." or "#X5..."'),
          ],
          ReturnDef('int', '0 joined, -1 refused (no offer for this station)')),
      EndpointDef(
          'hal_xprs_group_handover',
          'The admin hands a closed group to another person (XPRS \u00a710.6): '
          'a handover naming the newest link, signed with the profile key. '
          'It is theirs once they accept with hal_xprs_group_accept',
          [
            ParamDef('group', 'string', 'The group, "X5..." or "#X5..."'),
            ParamDef('call', 'string', 'The next admin'),
          ],
          ReturnDef('int', '0 offered, -1 refused (not the admin)')),
      EndpointDef(
          'hal_xprs_post',
          'Say anything: words, a status (kind:"status"), a reply, a like or '
          'repost, a correction or a withdrawal, to a person, a group or everybody in reach. The core '
          'composes, seals, signs, splits and airs it, the same way for every '
          'room kind (XprsSend.post)',
          [
            ParamDef('json', 'string',
                '{to | scope, kind, text, r, react, edit, withdraw, want, hide, pass}'),
          ],
          ReturnDef('int',
              '1 sealed, 2 plain, 3 plain to another network, 4 held for the '
              'key, -1 no key, -2 not a member, -3 cannot be sealed, 0 malformed')),
      EndpointDef(
          'hal_xprs_send',
          'Air one packet named in its JSON form (XPRS.md 4.10): the core '
          'builds the wire, signs it as this station, splits and airs it, '
          'and writes its section 5 identifier back',
          [
            ParamDef('json', 'string', 'the packet as a JSON object'),
            ParamDef('id_out', 'buffer', 'its identifier'),
          ],
          ReturnDef('int', '0 queued, -1 invalid, -2 not a member')),
      EndpointDef('hal_xprs_set_pref',
          'Set a spool tunable "key=value" (archive, archiveMaxMb, '
          'archiveMaxDays, serveHistory)', [
        ParamDef('kv', 'string', 'key=value'),
      ], ReturnDef('int', '0 ok, -1 unknown key/bad value')),
    ]),
    'hal.collections': FunctionalityDef(
        'hal.collections', 'Make, follow and keep collections', [
      EndpointDef(
          'hal_collections',
          'The collections on this device (docs/plan-collections.md): own '
          '(made here from a folder, signed with the person\'s key and '
          'served from here), kept copies and follows. JSON request: '
          '{"op":"list"} writes [{id,role,name,holder,prefix,version,files,'
          'news,mode,check}]; {"op":"caps"} writes {write}; create (req, '
          'name, folder), add (req, id, from, at), browse (req, id, '
          'prefix), describe (req, id, path) and search (req, id, q) answer '
          'later: core.collections says {"ready":req} and {"op":"result",'
          '"req"} writes it once. follow (id, holder, prefix, mode = '
          'notify|wifi|any), keep (id, holder), unfollow, ask, clear and '
          'mode (id, prefix) and forget (id) return 0; the list changes on '
          'core.collections. open (req, id, path) hands a file of an own or '
          'kept collection to the system; a followed one\'s file opens with '
          'hal_media_fetch and hal_media_open. Needs the collections.share '
          'permission.',
          [
            ParamDef('req', 'string', 'the JSON request'),
            ParamDef('out', 'buffer', 'the list, caps or a result'),
          ],
          ReturnDef('int',
              'bytes written, 0 queued, -1 malformed, -3 not ready, or the negated size needed')),
    ]),
    'hal.email': FunctionalityDef(
        'hal.email', 'The person\'s e-mail (docs/plan-email.md)', [
      EndpointDef(
          'hal_email',
          'Mail arrives as messages on xprs.message with network "email" '
          'and, when it did not fit one packet, a file: naming the mail. '
          'JSON request: {"op":"state"} writes the e-mail bridge state '
          '(address, enabled, receive, send, may_send, domain, gateway); '
          'open (file, gateway, size) and attachment (file, sha256, name, '
          'gateway, size) return 0 and are done by the core, which says '
          'core.email when they move; mail (file) and attachment_state '
          '(file) write {state, mail|path}. Sending is hal_xprs_post to the '
          'address; sending writes where the mails handed over stand '
          '{writing, waiting, near, sent} (core.email says it changed) and '
          'unsent the ones that will not go, each with why. Needs the '
          'email.read permission.',
          [
            ParamDef('req', 'string', 'the JSON request'),
            ParamDef('out', 'buffer', 'the answer'),
          ],
          ReturnDef('int',
              'bytes written, 0 queued, -1 malformed, or the negated size needed')),
    ]),
    'hal.bots': FunctionalityDef(
        'hal.bots', 'Create and run X2 bots (XPRS \u00a73.3)', [
      EndpointDef(
          'hal_bots',
          'The bots this wapp made (XPRS \u00a73.3): X2 callsigns whose keys '
          'the core holds. JSON request: {"op":"list"} writes '
          '[{call,nick,about,on,allow,talk,reach,perHour}]; create (nick), '
          'update (call and any of nick, about, on, allow and talk = '
          'owner|all|callsigns, reach = global|regional|local, perHour) '
          'and remove (call) return 0 and the list changes on core.bots. '
          'What is addressed to a running bot arrives on xprs.bot, gated by '
          '\u00a711.4. Needs the bots.run permission.',
          [
            ParamDef('req', 'string', 'the JSON request'),
            ParamDef('out', 'buffer', 'the list, for op list'),
          ],
          ReturnDef('int',
              'bytes written, 0 queued, -1 malformed, -2 not this wapp\'s bot')),
      EndpointDef(
          'hal_bot_say',
          'Air one packet (its JSON form) as a running bot of this wapp: f: names the '
          'bot, the core signs with its key and delivers. A t:result is '
          'remembered and said again if its command is repeated.',
          [ParamDef('json', 'string', 'the packet as a JSON object, unsigned')],
          ReturnDef('int',
              '0 queued, -1 does not parse, -2 not a running bot of this '
              'wapp, -3 not a bot\'s to say')),
    ]),
    'hal.flash': FunctionalityDef('hal.flash',
        'Flash a board plugged in over USB with a published firmware. The '
        'serial port, the ROM loader, the catalogue and the files are the '
        'core\'s; a wapp asks with five verbs, watches `core.flash`, and '
        'reads everything back with hal_flash_state. Gated by the '
        'device.flash permission.', [
      EndpointDef('hal_flash_scan',
          'List the USB serial devices and refresh the catalogue when stale',
          [], ReturnDef('int', '1 started, 0 unsupported here')),
      EndpointDef('hal_flash_probe',
          'Put the board on a device into its loader and read chip, flash '
          'size and the firmware it runs; the fitting boards follow in state',
          [ParamDef('device', 'string', 'a device id from state')],
          ReturnDef('int', '1 started, 0 busy or unknown device')),
      EndpointDef('hal_flash_fetch', 'Download a board\'s parts',
          [ParamDef('board', 'string', 'a board id from the catalogue')],
          ReturnDef('int', '1 started, 0 busy or unknown board')),
      EndpointDef('hal_flash_write',
          'Write a downloaded board to a device, verified by MD5; wipe=1 '
          'erases the NVS and OTA data partitions first', [
        ParamDef('device', 'string', 'device id'),
        ParamDef('board', 'string', 'board id'),
        ParamDef('wipe', 'int', '1 to wipe the settings'),
      ], ReturnDef('int', '1 started, 0 busy or not downloaded')),
      EndpointDef('hal_flash_setup',
          'Set up the board on a device over its console with XPRS.md '
          '11.10 setup keys (nick, zone, ap, ssid, pass, wifi, nsec), '
          'optionally claiming it and installing a firmware first; it '
          'restarts with them', [
        ParamDef('device', 'string', 'device id'),
        ParamDef('json', 'string',
            '{"set":{...},"claim":bool,"install":"<board>","wipe":bool}'),
      ], ReturnDef('int', '1 started, 0 busy or refused (state.error says why)')),
      EndpointDef('hal_flash_cancel', 'Stop the running session', [],
          ReturnDef('int', '1')),
      EndpointDef(
          'hal_flash_state',
          'Flat JSON: {phase,busy,message,error,supported,devices[],'
          'boards[],device{...,chip,flashBytes,runs,suggested,likely},'
          'board,part,partIndex,partCount,done,total}',
          [],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
    ]),
    'hal.radio': FunctionalityDef('hal.radio',
        'A software radio on USB (HackRF, RTL-SDR). The core reads it, '
        'understands the APRS and XPRS packets on its frequency and hands '
        'them on like anything heard; a wapp sets it, watches `core.radio` '
        'and reads hal_radio_state. Listening only. Gated by the '
        'device.radio permission.', [
      EndpointDef('hal_radio_scan', 'Look again what is plugged in', [],
          ReturnDef('int', '1 started, 0 unsupported here')),
      EndpointDef(
          'hal_radio_state',
          'JSON: {supported,radios[{call,name,model,plugged,on,listening,'
          'error,freq,gain,level,floor,frames,sent,silent,simulated,'
          'switches[{id,protocol,name,about,on}],'
          'protocols[{id,name,about,carrier,on}],traffic[{n,at,dir,from,'
          'kind,carrier,took,words,through,level,raw}]}],places[{freq,name}]}',
          [],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
      EndpointDef('hal_radio_set',
          'Set one radio: {"radio":"X4ABCD","on":bool,"freq":"144.800",'
          '"gain":0-100,"nick","protocol":"aprs","listen":bool,'
          '"messages":bool,"positions":bool,"forget":true}',
          [ParamDef('json', 'string', 'what to change')],
          ReturnDef('int', 'Length of the refusal written, 0 when taken')),
    ]),
    'hal.fwup': FunctionalityDef('hal.fwup',
        'Update a station\'s firmware over the air, as its owner: from this '
        'phone over Bluetooth, or through one of the owner\'s stations that '
        'carries it (XPRS LoRa for a station out of reach). The image, the '
        'signing and the transfer are the core\'s; a wapp names the station '
        'and the road, watches `core.fwup` and reads hal_fwup_state. Gated '
        'by the device.flash permission.', [
      EndpointDef('hal_fwup_start',
          'Start a transfer: {"target","board","ver","channel":"stable|beta",'
          '"via":"ble|carrier","carrier","bearer":"lora|ble","lease":bool,'
          '"resume":bool}',
          [ParamDef('json', 'string', 'the request')],
          ReturnDef('int', '1 started, 0 busy or not JSON (state.error says why)')),
      EndpointDef('hal_fwup_cancel',
          'Stop: the phone stops sending, or the carrier is asked to stop', [],
          ReturnDef('int', '1')),
      EndpointDef('hal_fwup_state',
          'Flat JSON: {phase,busy,via,target,message,error,fetchDone,'
          'fetchTotal,send{phase,done,total,missing,code,message,...},'
          'carry{phase,done,total,missing,air,budget,end,code,message,...}}',
          [],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
    ]),
    'hal.mesh': FunctionalityDef(
        'hal.mesh', 'BLE street-mesh registry (neighbors, routes, node status)', [
      EndpointDef('hal_mesh_status',
          'Mesh node status JSON (callsign,advertising,neighbors,routes,revision,\u2026)', [],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
      EndpointDef('hal_mesh_devices',
          'Devices in reach as people-widget sections [{title,items:[\u2026]}]', [],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
      EndpointDef('hal_mesh_scf_status',
          'Custody store + bulk spool counters JSON', [],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
      EndpointDef('hal_mesh_transfers',
          'Bulk transfers JSON [{sha,name,target,size,have,state,active}]', [],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
      EndpointDef('hal_mesh_set_pref',
          'Set a mesh tunable "key=value" (msgQuotaMb, bulkQuotaMb)', [
        ParamDef('kv', 'string', 'key=value'),
      ], ReturnDef('int', '0 ok, -1 unknown key/bad value')),
      EndpointDef(
          'hal_mesh_carry',
          'Browse a nearby station\'s custody store and take chosen messages. '
              'Kick-off-and-poll: {"op":"browse","station":C} starts a dial, '
              '{"op":"status"} polls, {"op":"pull","station":C,"ids":[...]} '
              'takes custody, {"op":"reset"} clears. Returns {state,station,'
              'pulled,entries:[{id,target,len,age,urg}]} — envelopes only, '
              'never content.',
          [ParamDef('cmd', 'string', 'JSON command')],
          ReturnDef('int', 'Bytes written, negated required size if too small')),
    ]),
    'hal.relay': FunctionalityDef('hal.relay',
        'NOSTR-relay store-and-forward DM backup (kind-4 over Reticulum)', [
      EndpointDef('hal_relay_reachable',
          'Up to 3 reachable relay identity hashes (JSON array)', [],
          ReturnDef('uint32', 'Bytes written, 0 if none/too small')),
      EndpointDef('hal_relay_dm_send',
          'Publish a kind-4 NIP-04 DM to relays (signed by the profile key)', [
        ParamDef('npub', 'string', 'recipient pubkey (base64url)'),
        ParamDef('text', 'string', 'plaintext'),
        ParamDef('relays', 'string', 'JSON array of relay hashes'),
        ParamDef('mid', 'string', 'dedup message id'),
      ], ReturnDef('int', '1 if queued, -1 on error')),
      EndpointDef('hal_relay_for',
          'Rendezvous relay set for a pubkey (sender and receiver derive the same set)', [
        ParamDef('pubkey', 'string', 'x-only pubkey, hex or base64url'),
      ], ReturnDef('int', 'Bytes written, negated required size if too small')),
      EndpointDef('hal_relay_dm_fetch',
          'Trigger an async fetch of DMs addressed to us from the given relays', [
        ParamDef('since', 'uint32', 'created_at lower bound (unix seconds)'),
        ParamDef('relays', 'string', 'JSON array of relay hashes'),
      ], ReturnDef('int', '1 if queued')),
      EndpointDef('hal_relay_dm_recv',
          'Pop next fetched DM JSON {id,from,ts,text,mid}', [],
          ReturnDef('uint32', 'Bytes written, 0 if none')),
      EndpointDef('hal_relay_dm_drop',
          'Recipient-authorized delete of received DMs from relays', [
        ParamDef('ids', 'string', 'JSON array of event ids'),
        ParamDef('relays', 'string', 'JSON array of relay hashes'),
      ], ReturnDef('int', '1 if queued')),
      EndpointDef('hal_relay_identity_publish',
          'Publish our callsign→npub+dests identity (kind-30078) to relays', [
        ParamDef('callsign', 'string', 'our callsign'),
        ParamDef('deliv', 'string', 'our RNS delivery dest (hex)'),
        ParamDef('prop', 'string', 'our RNS propagation dest (hex)'),
        ParamDef('relays', 'string', 'JSON array of relay hashes'),
      ], ReturnDef('int', '1 if queued, -1 on error')),
      EndpointDef('hal_relay_resolve',
          'Trigger an async callsign→npub resolve by querying relays; a target '
          'containing @ is an email address resolved via NIP-05 instead', [
        ParamDef('callsign', 'string', 'callsign or email address to resolve'),
        ParamDef('relays', 'string', 'JSON array of relay hashes'),
      ], ReturnDef('int', '1 if queued, -1 on error')),
      EndpointDef('hal_relay_resolve_recv',
          'Pop next resolution JSON {callsign,npub,deliv,prop}; email results '
          'carry the address in callsign plus kind0_match', [],
          ReturnDef('uint32', 'Bytes written, 0 if none')),
    ]),
    'hal.nostr': FunctionalityDef('hal.nostr',
        'Transport-abstract NOSTR client (wss:// internet + rns:// Reticulum + local device)', [
      EndpointDef('hal_nostr_relays',
          'Relay list + live status JSON [{uri,scheme,status}]', [],
          ReturnDef('uint32', 'Bytes written, negated required size if too small')),
      EndpointDef('hal_nostr_relay_add', 'Add a relay by URI (wss://, rns://, local)', [
        ParamDef('uri', 'string', 'relay URI'),
      ], ReturnDef('int', '1 added, 0 rejected/duplicate')),
      EndpointDef('hal_nostr_relay_remove', 'Remove a relay by URI', [
        ParamDef('uri', 'string', 'relay URI'),
      ], ReturnDef('int', '1 removed, 0 not found')),
      EndpointDef('hal_nostr_subscribe',
          'Open a subscription from a NIP-01 filter (JSON); writes the subId', [
        ParamDef('filter', 'string', 'NIP-01 filter JSON (object or array)'),
      ], ReturnDef('uint32', 'subId bytes written, 0 on error')),
      EndpointDef('hal_nostr_event_recv',
          'Pop next buffered event JSON for a subscription; 0 when drained', [
        ParamDef('sub', 'string', 'subId from hal_nostr_subscribe'),
      ], ReturnDef('uint32', 'Bytes written, 0 if none')),
      EndpointDef('hal_nostr_unsubscribe', 'Close a subscription', [
        ParamDef('sub', 'string', 'subId'),
      ], ReturnDef('int', '1')),
      EndpointDef('hal_nostr_post',
          'Sign (with the profile key, host-side) + publish an event', [
        ParamDef('kind', 'int', 'event kind (1=note)'),
        ParamDef('content', 'string', 'event content'),
        ParamDef('tags', 'string', 'JSON array of tag arrays'),
      ], ReturnDef('int', '0 (event appears on the next feed drain)')),
      EndpointDef('hal_nostr_follows', 'Followed pubkeys (hex) JSON array', [],
          ReturnDef('uint32', 'Bytes written, negated required size if too small')),
      EndpointDef('hal_nostr_wot',
          'Web-of-trust author set (follows + followers + follows-of-follows) JSON array',
          [], ReturnDef('uint32', 'Bytes written, negated required size if too small')),
      EndpointDef('hal_nostr_discovery',
          'Start/return the POPULAR feed subId (only posts with >2 reactions — cannot show fresh posts, they have no likes yet)',
          [], ReturnDef('uint32', 'subId bytes written, 0 if unavailable')),
      EndpointDef('hal_nostr_firehose',
          'Start/return the LIVE firehose subId: kind-1 as the relays push it, spam-filtered by the host (the feed of strangers, for discovering people to follow)',
          [], ReturnDef('uint32', 'subId bytes written, 0 if unavailable')),
      EndpointDef('hal_nostr_stats', 'Engagement JSON {likes,replies,mine} for a post id', [
        ParamDef('id', 'string', 'event id (hex)'),
      ], ReturnDef('uint32', 'Bytes written, 0 if none')),
      EndpointDef('hal_nostr_profile',
          'Author profile JSON {name,pic,about,nip05,npub} (kind-0); triggers a fetch if unknown', [
        ParamDef('pubkey', 'string', 'author pubkey (hex)'),
      ], ReturnDef('uint32', 'Bytes written, 0 if none')),
      EndpointDef('hal_nostr_track',
          'Track post ids (JSON array) so the host counts their reactions/replies', [
        ParamDef('ids', 'string', 'JSON array of event ids'),
      ], ReturnDef('int', '1')),
      EndpointDef('hal_nostr_react', 'Like a post (publish a kind-7 + reaction)', [
        ParamDef('id', 'string', 'event id to react to'),
      ], ReturnDef('int', '1')),
      EndpointDef('hal_nostr_reply', 'Reply to a post (publish a kind-1 tagged e=parent)', [
        ParamDef('parent', 'string', 'parent event id'),
        ParamDef('text', 'string', 'reply text'),
      ], ReturnDef('int', '1 queued, -1 error')),
      EndpointDef('hal_nostr_replies', 'Stored replies to a post: JSON [{id,pubkey,content,ts}]', [
        ParamDef('id', 'string', 'parent event id'),
      ], ReturnDef('uint32', 'Bytes written, negated required size if too small')),
      EndpointDef('hal_nostr_follow', 'Follow a pubkey (hex or npub)', [
        ParamDef('key', 'string', 'pubkey hex or npub'),
      ], ReturnDef('int', '1')),
      EndpointDef('hal_nostr_unfollow', 'Unfollow a pubkey', [
        ParamDef('key', 'string', 'pubkey hex or npub'),
      ], ReturnDef('int', '1')),
      EndpointDef('hal_nostr_self', 'Our own x-only pubkey (hex)', [],
          ReturnDef('uint32', 'Bytes written, 0 if none')),
      EndpointDef('hal_nostr_dm_send',
          'Encrypt (NIP-04) + sign + publish a kind-4 DM', [
        ParamDef('recipient', 'string', 'recipient pubkey (hex)'),
        ParamDef('text', 'string', 'plaintext'),
      ], ReturnDef('int', '1 queued, -1 error')),
      EndpointDef('hal_nostr_dm_decrypt',
          'Decrypt a kind-4 content from a sender (profile key)', [
        ParamDef('sender', 'string', 'sender pubkey (hex)'),
        ParamDef('content', 'string', 'encrypted content'),
      ], ReturnDef('uint32', 'plaintext bytes written, 0 if not ours')),
    ]),
    'hal.contacts': FunctionalityDef(
        'hal.contacts', 'Known people (reusable contact picker source)', [
      EndpointDef('hal_contacts_query', 'List known contacts (APRS-seen + follows)', [
        ParamDef('query', 'string', 'Filter over npub/callsign/nick (empty = all)'),
      ], ReturnDef('int', 'Bytes of JSON [{npub,callsign,nick}], -1 error, -2 too small')),
    ]),
    // hal.http / hal.lora / hal.ble — the transport HAL — are defined in
    // lib/connections/, the single home for connection code, and spread in
    // here so the registry still advertises them as core functionalities.
    ...connectionFunctionalities,
    'hal.process': FunctionalityDef(
        'hal.process', 'Host subprocess execution (async polling)', [
      EndpointDef('hal_process_exec', 'Spawn a host process', [
        ParamDef('argv', 'string', 'JSON array: [binary, arg1, ...]'),
        ParamDef('cwd', 'string', 'Working directory (empty = inherit)'),
      ], ReturnDef('int', 'Handle (>=1) or -1 on error')),
      EndpointDef('hal_process_poll', 'Check if a process has exited', [
        ParamDef('handle', 'int'),
      ], ReturnDef('int', '0=running, 1=exited, -1=unknown handle')),
      EndpointDef('hal_process_exit_code', 'Read the exit code', [
        ParamDef('handle', 'int'),
      ], ReturnDef('int', 'Exit code, or -1 if still running/unknown')),
      EndpointDef('hal_process_read_stdout', 'Drain buffered stdout', [
        ParamDef('handle', 'int'),
      ], ReturnDef('int', 'Bytes written to buffer')),
      EndpointDef('hal_process_read_stderr', 'Drain buffered stderr', [
        ParamDef('handle', 'int'),
      ], ReturnDef('int', 'Bytes written to buffer')),
      EndpointDef('hal_process_free', 'Release a process handle (kills if running)', [
        ParamDef('handle', 'int'),
      ], ReturnDef('void')),
    ]),
    'hal.msg': FunctionalityDef(
        'hal.msg', 'Inter-wapp messaging (host ↔ module JSON)', [
      EndpointDef('hal_msg_send', 'Send a JSON message to the host', [
        ParamDef('json', 'string', 'JSON-encoded message'),
      ], ReturnDef('void')),
      EndpointDef('hal_msg_available', 'Bytes in next pending message', [],
          ReturnDef('uint32', '0 if none')),
      EndpointDef('hal_msg_recv', 'Receive next pending message', [],
          ReturnDef('string', 'JSON message bytes')),
    ]),
    'hal.event': FunctionalityDef(
        'hal.event', 'Event pub/sub between modules', [
      EndpointDef('hal_event_subscribe', 'Subscribe to a topic', [
        ParamDef('topic', 'string'),
      ], ReturnDef('int', '0 on success, -1 on error')),
      EndpointDef('hal_event_unsubscribe', 'Unsubscribe from a topic', [
        ParamDef('topic', 'string'),
      ], ReturnDef('int', '0 on success, -1 if not subscribed')),
      EndpointDef('hal_event_publish', 'Publish data to a topic', [
        ParamDef('topic', 'string'),
        ParamDef('data', 'bytes'),
      ], ReturnDef('int', 'Number of subscribers notified')),
      EndpointDef('hal_event_available', 'Size of next pending event', [],
          ReturnDef('uint32', '0 if none')),
      EndpointDef('hal_event_recv', 'Receive next event', [],
          ReturnDef('bytes', 'Topic + data bytes')),
    ]),
    'hal.lib': FunctionalityDef('hal.lib', 'Cross-module library calls', [
      EndpointDef('hal_lib_call', 'Call a function in another module', [
        ParamDef('lib_id', 'string', 'Target module ID'),
        ParamDef('fn_name', 'string', 'Function name'),
        ParamDef('args', 'string', 'JSON arguments'),
      ], ReturnDef('string',
          'JSON result. Errors: -1=lib not found, -2=fn not found, -3=buffer too small, -4=internal')),
    ]),
    'hal.sensor': FunctionalityDef(
        'hal.sensor', 'Hardware sensors (returns INT32_MIN if N/A)', [
      EndpointDef('hal_sensor_temperature', 'Temperature', [],
          ReturnDef('int', 'Centidegrees C (2500 = 25.00°C)')),
      EndpointDef('hal_sensor_humidity', 'Humidity', [],
          ReturnDef('int', 'Centipercent (6500 = 65.00%)')),
      EndpointDef('hal_sensor_battery', 'Battery voltage', [],
          ReturnDef('int', 'Millivolts (3700 = 3.7V)')),
      EndpointDef('hal_sensor_gps_lat', 'GPS latitude', [],
          ReturnDef('int', 'Latitude × 1e7')),
      EndpointDef('hal_sensor_gps_lon', 'GPS longitude', [],
          ReturnDef('int', 'Longitude × 1e7')),
    ]),
    'hal.display': FunctionalityDef('hal.display', 'Display/screen output', [
      EndpointDef('hal_display_width', 'Screen width', [],
          ReturnDef('uint32', 'Pixels, 0 if no display')),
      EndpointDef('hal_display_height', 'Screen height', [],
          ReturnDef('uint32', 'Pixels, 0 if no display')),
      EndpointDef('hal_display_clear', 'Clear the display', [],
          ReturnDef('void')),
      EndpointDef('hal_display_text', 'Draw text', [
        ParamDef('x', 'int'),
        ParamDef('y', 'int'),
        ParamDef('color', 'int', '0=black, 1=white'),
        ParamDef('text', 'string'),
      ], ReturnDef('void')),
      EndpointDef('hal_display_pixel', 'Draw a pixel', [
        ParamDef('x', 'int'),
        ParamDef('y', 'int'),
        ParamDef('color', 'int'),
      ], ReturnDef('void')),
      EndpointDef('hal_display_rect', 'Draw a filled rectangle', [
        ParamDef('x', 'int'),
        ParamDef('y', 'int'),
        ParamDef('w', 'int'),
        ParamDef('h', 'int'),
        ParamDef('color', 'int'),
      ], ReturnDef('void')),
      EndpointDef('hal_display_flush', 'Flush buffer to physical display', [],
          ReturnDef('void')),
    ]),
    'hal.video': FunctionalityDef(
        'hal.video', 'Codec-free A/V sink (push decoded frames/PCM)', [
      EndpointDef('hal_video_config', 'Announce video geometry', [
        ParamDef('width', 'int'),
        ParamDef('height', 'int'),
        ParamDef('pixfmt', 'int', '0=RGBA8888'),
      ], ReturnDef('void')),
      EndpointDef('hal_video_frame', 'Submit one decoded RGBA frame', [
        ParamDef('data', 'ptr'),
        ParamDef('len', 'uint32'),
        ParamDef('width', 'int'),
        ParamDef('height', 'int'),
        ParamDef('pixfmt', 'int'),
        ParamDef('pts_ms', 'int'),
      ], ReturnDef('void')),
      EndpointDef('hal_audio_pcm', 'Submit one block of decoded PCM', [
        ParamDef('data', 'ptr'),
        ParamDef('len', 'uint32'),
        ParamDef('sample_rate', 'int'),
        ParamDef('channels', 'int'),
        ParamDef('sampfmt', 'int', '0=s16, 1=f32'),
        ParamDef('pts_ms', 'int'),
      ], ReturnDef('void')),
      EndpointDef('hal_video_end', 'Signal end of stream', [],
          ReturnDef('void')),
    ]),
    'hal.gpio':
        FunctionalityDef('hal.gpio', 'GPIO pins (ESP32 only)', [
      EndpointDef('hal_gpio_mode', 'Set pin mode', [
        ParamDef('pin', 'int'),
        ParamDef('mode', 'int', '0=input, 1=output, 2=input_pullup'),
      ], ReturnDef('void')),
      EndpointDef('hal_gpio_read', 'Read pin value', [
        ParamDef('pin', 'int'),
      ], ReturnDef('int', '0 or 1')),
      EndpointDef('hal_gpio_write', 'Write pin value', [
        ParamDef('pin', 'int'),
        ParamDef('value', 'int', '0 or 1'),
      ], ReturnDef('void')),
    ]),
  };
}
