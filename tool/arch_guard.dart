// Architecture guard — the rules in docs/architecture.md, machine-checked.
//
// Reviews do not catch these. A feature built in the wrong layer works, and a
// blocking call on the UI isolate is invisible until the device is busy. Both
// mistakes have been made here more than once, months apart, by people who knew
// the rule. So the rule is checked instead of remembered.
//
//   dart tool/arch_guard.dart              check; exit 1 on a NEW violation
//   dart tool/arch_guard.dart --list       every violation, baseline included
//   dart tool/arch_guard.dart --baseline   re-record the baseline (deliberate)
//
// Baseline, not zero-tolerance: what already exists is recorded in
// tool/arch_baseline.txt and does not fail the build; anything new does. A
// guard that fails on day one gets disabled on day two.
//
// No dependencies, on purpose — one file, plain Dart, so it keeps working.
import 'dart:io';

/// One thing we refuse to let back into the codebase.
class Rule {
  const Rule({
    required this.id,
    required this.why,
    required this.appliesTo,
    required this.pattern,
    this.exempt = const [],
    this.exemptAt = const [],
    this.message,
    this.window = 1,
    this.namedDuration = false,
    this.inLoop = false,
  });

  /// Stable id — appears in the baseline, in `// arch-ignore:` and in docs.
  final String id;

  /// Why this rule exists. Printed with every violation, because a rule whose
  /// reason is unknown is a rule someone will delete.
  final String why;

  /// Path globs (simple `**`/`*` matching) this rule looks at.
  final List<String> appliesTo;

  /// What a violation looks like (compiled on use — `const` cannot hold a
  /// RegExp, and keeping the rule table const is what makes it readable).
  final String pattern;

  /// Paths inside [appliesTo] that are allowed to match.
  final List<String> exempt;

  /// Single lines allowed to match, as (path glob, the trimmed line): for one
  /// exception in a file too big to exempt whole, where an exempt file would
  /// also forgive the next violation added to it. Each carries its reason in
  /// a comment where it is listed.
  final List<(String, String)> exemptAt;

  /// Extra guidance for this specific hit.
  final String? message;

  /// How many lines the pattern is matched across. A call split over lines
  /// (`Timer.periodic(\n  const Duration(...)`) escapes a one-line regex, and
  /// that is how several sub-minute timers got past the first version of this
  /// guard. With a window > 1 the lines are joined with a space, and a hit
  /// counts only if it STARTS on the current line, so it is reported once.
  final int window;

  /// [pattern] captures, as group 1, the NAME a duration is passed by
  /// (`Timer.periodic(_every, ...)`), and the hit counts only when that name
  /// is defined in the same file as a sub-minute `Duration(...)`. A literal is
  /// caught by the call-site pattern; a name used to walk straight past it
  /// (the status bar's 5 s `_every`, the web file system's 500 ms
  /// `_scanEvery`). A definition the interval-constant rule already reports
  /// is not reported a second time at the call.
  final bool namedDuration;

  /// The hit counts only inside a loop body: one of the blocks around it, up
  /// to the function it is in, is a `while`, `for` or `do`. A sleep in a loop
  /// is a poll written without a Timer (mesh_custody waited for a session by
  /// sleeping 200 ms and re-reading its state).
  ///
  /// Read by block structure, not by distance: a `catch` block ends the walk
  /// (a retry after a failure is not a poll), and so does the function or
  /// closure the sleep is in (a closure handed out from inside a loop is not
  /// that loop's body), and so does a loop over items (`for (x in xs)`), which
  /// spaces out its sends and waits for nothing. The first version looked
  /// for a loop header within 12
  /// lines above, which reported a pause after a sibling `for` over clients
  /// and missed a sleep 13 lines into its loop.
  final bool inLoop;
}

/// One violation in one file: the 0-based line and the rule.
typedef Hit = ({int line, String rule});

final _loopHead = RegExp(r'^(?:await\s+)?(?:while|for)\b|^do$');
// A loop over items (`for (final x in xs)`, `for (i = 0; i < xs.length; ...)`)
// that pauses between them is pacing, not a poll: it waits for nothing.
final _itemLoop = RegExp(
    r'^(?:await\s+)?for\s*\(\s*(?:(?:final|var|const)\s+)?[\w<>?, ]*?\b\w+\s+in\s'
    r'|^for\s*\([^;]*;[^;]*\.length\b');
final _goOn = RegExp(r'^(?:if\b|else\b|try$|finally$|switch\b)|:$');
final _strings = RegExp(r'''r?'(?:[^'\\]|\\.)*'|r?"(?:[^"\\]|\\.)*"''');

/// Whether line [i] (0-based) sits in the body of a loop of its own function
/// (see [Rule.inLoop]): walks the enclosing blocks outward from the start of
/// the line, ignoring strings and line comments.
bool _inLoop(List<String> lines, int i) {
  String clean(String l) {
    final noStr = l.replaceAll(_strings, "''");
    final c = noStr.indexOf('//');
    return c < 0 ? noStr : noStr.substring(0, c);
  }

  var depth = 0; // braces closed between here and the start
  var row = i;
  var col = 0; // scan the text BEFORE this column of [row]
  var text = clean(lines[row]);
  while (true) {
    col--;
    while (col < 0) {
      row--;
      if (row < 0) return false;
      text = clean(lines[row]);
      col = text.length - 1;
    }
    final ch = text[col];
    if (ch == '}') {
      depth++;
    } else if (ch == '{') {
      if (depth > 0) {
        depth--;
        continue;
      }
      // An enclosing block opens here: what statement owns it?
      final head = _headBefore(lines, row, col, clean).trim();
      if (_itemLoop.hasMatch(head)) return false;
      if (_loopHead.hasMatch(head)) return true;
      if (!_goOn.hasMatch(head)) return false; // function, closure, catch...
    }
  }
}

/// The text of the statement head in front of the `{` at [row]/[col]: back to
/// the previous `;`, `{` or `}` outside parentheses.
String _headBefore(List<String> lines, int row, int col,
    String Function(String) clean) {
  var parens = 0;
  var r = row;
  var c = col;
  var text = clean(lines[r]);
  final out = <String>[];
  while (true) {
    c--;
    while (c < 0) {
      r--;
      if (r < 0 || row - r > 8) return out.reversed.join();
      text = clean(lines[r]);
      c = text.length - 1;
      out.add(' ');
    }
    final ch = text[c];
    if (ch == ')') parens++;
    if (ch == '(') parens--;
    if (parens == 0 && (ch == ';' || ch == '{' || ch == '}')) {
      return out.reversed.join();
    }
    out.add(ch);
  }
}

/// A sub-minute `Duration(...)` given to [name] in [lines] (by `name =`),
/// as its 0-based line, or null.
int? _subMinuteDefinition(List<String> lines, String name) {
  final def = RegExp('\\b${RegExp.escape(name)}\\s*=\\s*(?:const\\s+)?'
      'Duration\\(\\s*(milliseconds|seconds)\\s*:\\s*(\\d+)\\s*\\)');
  for (var i = 0; i < lines.length; i++) {
    final m = def.firstMatch(lines[i]);
    if (m == null) continue;
    final v = int.parse(m.group(2)!);
    final ms = m.group(1) == 'seconds' ? v * 1000 : v;
    return ms < 60000 ? i : null;
  }
  return null;
}

/// What [rs] find in one file's [lines], [globRel] being the path the rules'
/// globs are matched against. The whole check, minus the file system: the
/// guard runs it on every file and test/arch_guard_test.dart on samples.
List<Hit> checkLines(String globRel, List<String> lines, List<Rule> rs) {
  final out = <Hit>[];
  Rule? intervalRule;
  for (final r in rs) {
    if (r.id == 'no-sub-minute-interval-constant') intervalRule = r;
  }
  for (final r in rs) {
    if (!_matchesAny(globRel, r.appliesTo)) continue;
    if (_matchesAny(globRel, r.exempt)) continue;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line.trimLeft().startsWith('//') ||
          line.trimLeft().startsWith('*') ||
          line.trimLeft().startsWith('/*')) {
        continue; // a rule name inside prose is not a violation
      }
      RegExpMatch? m;
      if (r.window <= 1) {
        m = _re(r.pattern).firstMatch(line);
        if (m == null) continue;
      } else {
        final end = (i + r.window) < lines.length ? i + r.window : lines.length;
        final joined = lines.sublist(i, end).join(' ');
        m = _re(r.pattern).firstMatch(joined);
        if (m == null || m.start >= line.length) continue;
      }
      if (r.namedDuration) {
        final name = (m.group(1) ?? '').split('.').last;
        if (name.isEmpty) continue;
        final at = _subMinuteDefinition(lines, name);
        if (at == null) continue;
        final ir = intervalRule;
        if (ir != null &&
            _matchesAny(globRel, ir.appliesTo) &&
            !_matchesAny(globRel, ir.exempt) &&
            _re(ir.pattern).hasMatch(lines[at])) {
          continue; // reported where it is defined
        }
      }
      if (r.inLoop && !_inLoop(lines, i)) continue;
      if (r.exemptAt.any((e) =>
          _matchesAny(globRel, [e.$1]) && line.trim() == e.$2)) {
        continue;
      }
      if (_ignored(lines, i, r.id)) continue;
      out.add((line: i, rule: r.id));
    }
  }
  return out;
}

// ── the web build ───────────────────────────────────────────────────────────
const webBuildRule = Rule(
  id: 'no-native-import-outside-io-file',
  why: 'lib/ also compiles with dart2js (flutter build web). dart:ffi is '
      'a hard compile error there; '
      'dart:io and dart:isolate compile and then throw on every call. Put '
      'the native half in a *_io.dart behind a conditional export '
      '(lib/platform/fs.dart and core\'s storage/store_db_host.dart are the '
      'pattern) and reach files through `fs`, databases through openStoreDb '
      '(docs/web.md).',
  appliesTo: ['lib/**'],
  exempt: ['lib/**/*_io.dart'],
  // An unconditional import: the URI and its show/hide/as on ONE line ending
  // in `;`. A conditional one continues on the next line with `if (...)`, so
  // it does not end here and is not matched.
  pattern: r'''^\s*import\s+'(dart:io|dart:ffi|dart:isolate)'(\s+(show|hide|as)\s+[^;]*)?;''',
);

/// The stores are zx stores (docs/architecture.md, storage): no SQLite.
const noSqliteRule = Rule(
  id: 'no-sqlite',
  why: 'Every database is a zx store, opened through the core\'s '
      'storage/store_db.dart (openStoreDb; reticulum-dart: openDb). SQLite '
      'and SQLCipher were removed: a native library per platform, another '
      'engine for the web build, and keys of their own. A new table goes in '
      'a zx store.',
  appliesTo: ['lib/**', 'test/**', 'tool/**', 'integration_test/**'],
  pattern: r'''^\s*(import|export)\s+'package:(sqlite3|sqlcipher_flutter_libs|sqlite3_flutter_libs|encrypted_archive)/''',
);

/// File bytes are worked in their own isolate (performance.md 8.58).
const fileBytesOffMainRule = Rule(
  id: 'file-bytes-off-main',
  why: 'Hashing, decrypting and sealing the bytes of a file, and a direct '
      'lane (DTLS and SCTP in Dart), ran on the isolate that draws: 150 ms '
      'at a time, eighty times a minute during a download (performance.md '
      '8.58). They belong to the file plane, the rns-files isolate '
      '(reticulum-dart file_plane.dart).',
  appliesTo: ['lib/**'],
  exempt: [
    'lib/src/services/files/file_transfer.dart',
    'lib/src/services/files/file_node.dart',
    'lib/src/services/reticulum/direct_lanes_io.dart',
    // Messages: small, and theirs is a link, not a file.
    'lib/src/services/reticulum/lxmf/lxmf_router.dart',
    'lib/src/services/reticulum/nomad_node.dart',
    'lib/src/services/reticulum/rns_request.dart',
    'lib/src/services/social/relay_node.dart',
    'lib/src/services/reticulum/rns_resource.dart',
    'lib/src/services/reticulum/rns_resource_receiver.dart',
  ],
  pattern: r'\b(RnsResourceSender|RnsResourceReceiver|FileServeSession|'
      r'PieceFetchSession|RTCPeerConnection)\(',
  message: 'Ask through FileTransferNode with its plane set (RnsService).',
);

/// One packet codec, in the core (the owner's rule, 2026-12-08): a packet is
/// built and read ONLY by XprsPacket (`of`/`parse`/`encode`/`toJson`).
const onePacketCodecRule = Rule(
  id: 'one-packet-codec',
  why: 'Packets are built and parsed in one place, the core\'s XprsPacket '
      '(lib/src/services/xprs/xprs_packet.dart). When m:, sig: and via: '
      'changed order on 2026-12-08, every wire glued by hand (\'t:command '
      'f:\$me ...\', \' m:\$text\') and every hand split (indexOf(\' m:\')) '
      'had to be found across the core, the app, the wapps and the page; '
      'some were not, and broke. Build with XprsPacket.of({...}).encode(), '
      'read with XprsPacket.parse(w)?[key].',
  appliesTo: ['lib/**'],
  exempt: ['lib/services/xprs/xprs_packet.dart'],
  pattern: r"""(?:\b(?:indexOf|lastIndexOf|split|contains|startsWith|endsWith|substring)\(\s*' (?:m|sig|via):'|' (?:m|sig|via):\$|['"]t:[a-z]+ [a-z0-9]+:|StringBuffer\(\s*'t:|'\s+[a-z][a-z0-9]{0,15}:\$\{?\w)""",
  message: 'XprsPacket.of({\'t\': ..., ...}).encode() to build; '
      'XprsPacket.parse(wire)?[key] to read.',
);

/// Every map is the hosted world map: no tile server, anywhere.
const noTileServerRule = Rule(
  id: 'no-tile-server',
  why: 'XPRS works off the grid: a map drawn from a website is a map that is '
      'not there. Every map is the hosted world map an archiver shares, found '
      'over Reticulum by the device\'s own station (services/hosted_map_io.dart, '
      'kHostedTiles), as the web chat page\'s map. The app drew '
      'tile.openstreetmap.org (and the Maps wapp Esri) until 2026-12-05, two '
      'weeks after the page had moved to the hosted map only.',
  appliesTo: ['lib/**', '*/screens/*.json', '*/*.c'],
  pattern: r'''https?://[^'"\s]*(?:\{z\}|//tiles?\.|\btile\.|arcgisonline)''',
  message: 'Draw the hosted map (kHostedTiles); never name a tile server.',
);

/// zx is used through its public libraries only, and stores through the
/// opener.
const noZxInternalsRule = Rule(
  id: 'no-zx-internals',
  why: 'package:zx/src/ is zx\'s inside, free to change between zx versions; '
      'use package:zx/zxdb.dart (the stores reach it through '
      'storage/store_db.dart, which also applies the profile\'s secret).',
  appliesTo: ['lib/**', 'test/**'],
  pattern: r'''^\s*(import|export)\s+'package:zx/src/''',
);

/// The poll rules, checked in this repo, the core and reticulum-dart alike:
/// a timer in the library wakes the phone exactly as one in the app does.
const pollRules = <Rule>[
  Rule(
    id: 'no-sub-minute-poll',
    why: 'A poll interval is a battery setting, not a freshness setting: the '
        'phone spends its life with the screen off and nobody reading. A '
        'sub-minute Timer.periodic runs 1,440+ times a day for a result no one '
        'is awake to see. Justify it as cost-per-hour-screen-off, and fire '
        'once immediately then settle (docs/performance.md 6.5, 8.5).',
    appliesTo: ['lib/**'],
    // Across 3 lines: `Timer.periodic(\n  const Duration(seconds: 5),` is
    // the formatter's own output and slipped past the one-line version.
    window: 3,
    pattern: r'(?:Timer|Stream)\.periodic\(\s*(?:const\s+)?Duration\('
        r'\s*(?:milliseconds|seconds)\s*:',
    message: _pollFix,
  ),
  Rule(
    id: 'no-sub-minute-poll',
    why: 'The same poll with its interval passed by name: '
        '`Timer.periodic(_every, ...)` where `_every = Duration(seconds: 5)` '
        'sits higher up the file. The call-site pattern never saw a literal, '
        'so the launcher status bar (5 s), the hero carousel (6 s) and the web '
        "file system's write-behind (500 ms) ran for months unreported "
        '(docs/performance.md 6.5, 8.5).',
    appliesTo: ['lib/**'],
    window: 3,
    namedDuration: true,
    pattern: r'(?:Timer|Stream)\.periodic\(\s*([A-Za-z_][\w.]*)\s*[,)]',
    message: _pollFix,
  ),
  Rule(
    id: 'no-sleep-loop-poll',
    why: 'A loop that sleeps and looks again is a Timer.periodic written by '
        'hand, and the poll rules never see it: mesh_custody waited for a '
        'Bluetooth session by sleeping 200 ms and re-reading its state, up '
        'to 60 times a wait. Await the thing that says it happened (a '
        'Completer, a stream, a listener) with a timeout '
        '(docs/performance.md 6.5, 8.5).',
    appliesTo: ['lib/**'],
    // Sleeps in a loop that wait on something with no event to listen to,
    // each read (2026-11-28, docs/performance.md 8.31):
    exempt: [
      // ACME (RFC 8555 7.5.1): the CA has no push; the client polls the
      // order and authorization, bounded at 40 tries.
      'lib/connections/internet/public_name/acme_io.dart',
      // A non-blocking tty: EAGAIN on write and TIOCOUTQ while draining have
      // no Dart event; only while a board is being flashed, bounded.
      'lib/services/flash/serial/serial_linux_io.dart',
      // FINDPROV rounds over lossy i2p tunnels: each 8 s is a collection
      // window for every provider that answers, re-sent only if none did.
      'lib/services/i2p/i2p_node.dart',
      // Android DownloadManager reports progress only when asked; an event
      // needs a native broadcast receiver. Only while a download runs: every
      // 5 s for a mirror; 1 s on screen and 30 s off it for the update bar.
      'lib/services/update_mirror_service.dart',
      'lib/services/update_service.dart',
    ],
    exemptAt: [
      // The archive writes its backlog in slices and leaves the isolate
      // 40 ms between them so a frame can render (performance.md 8.26); it
      // waits for nothing, and stops when the backlog is empty.
      (
        'lib/services/xprs/xprs_archive.dart',
        'await Future<void>.delayed(const Duration(milliseconds: 40));',
      ),
    ],
    inLoop: true,
    // Any `Future.delayed` / `Future<T>.delayed`, with the duration written
    // or named: `Future<void>.delayed(pollInterval)` is how most of them were
    // spelled, and the first version matched neither. A yield
    // (`Duration.zero`) and a sleep of a minute or more are not polls here.
    pattern: r'await\s+Future(?:<[^>]*>)?\.delayed\('
        r'(?!\s*Duration\.zero)'
        r'(?!\s*(?:const\s+)?Duration\(\s*(?:minutes|hours|days)\s*:)',
    message: 'await future.timeout(...) on the event instead; a bounded retry '
        'with backoff belongs in the core, behind the lane that retries.',
  ),
  Rule(
    id: 'no-sub-minute-interval-constant',
    why: 'The same battery rule as no-sub-minute-poll, for an interval kept '
        'in a named constant and handed to Timer.periodic elsewhere. The '
        'Circles rendezvous re-announced every 8 s (signing three announces '
        'per tick) through `_rvReannounceEvery`, invisible to the call-site '
        'rule (docs/performance.md 6.5, audit 2026-11-04). Core layers only: '
        'a launcher animation that runs while its widget is on screen is not '
        'a poll.',
    appliesTo: [
      'lib/services/**',
      'lib/connections/**',
      'lib/profile/**',
      // reticulum-dart, scanned with its own root (its lib/src/services).
      'lib/src/services/**',
    ],
    pattern: r'''\b(?:static\s+)?(?:const|final)\s+(?:Duration\s+)?_?\w*'''
        r'''(?:[Ee]very|[Ii]nterval|[Tt]ick|[Pp]oll|[Pp]eriod|[Cc]adence)\w*'''
        r'''\s*=\s*(?:const\s+)?Duration\(\s*(?:milliseconds\s*:\s*\d+|'''
        r'''seconds\s*:\s*[1-5]?\d)\s*\)''',
    message: 'Ride the native heartbeat (BackgroundService), fire once then '
        'settle, or justify the cost per hour with the screen off.',
  ),
];

const rules = <Rule>[
  // ── isolates ──────────────────────────────────────────────────────────────
  Rule(
    id: 'no-blocking-io-on-ui',
    why: 'The UI isolate must never block: a synchronous read or a sleep is a '
        'dropped frame at best and an ANR on a loaded phone. Use the async '
        'form, or move the work to an isolate (docs/performance.md).',
    appliesTo: ['lib/ui/**', 'lib/wapp/**', 'lib/launcher/**', 'lib/profile/**'],
    pattern: r'\b(readAsStringSync|readAsBytesSync|writeAsStringSync|'
        r'writeAsBytesSync|readAsLinesSync|sleep)\s*\(',
  ),
  // ── the receive path ──────────────────────────────────────────────────────
  Rule(
    id: 'one-receive-door',
    why: 'Every received packet enters through PacketGateway, whatever bearer '
        'carried it. Reaching past it to the funnel, the courier or the inbox '
        'is how four lanes came to deliver to a person without the core ever '
        'seeing the packet -- an XPRS 1:1 over Reticulum was archived and '
        'never delivered, and the chat wapp acknowledged messages it then '
        'dropped. Nothing errored in either case, which is why this is a rule '
        'and not a habit (docs/message-receive.md).',
    appliesTo: ['lib/**'],
    exempt: [
      // The door itself, and the two funnels it is the door for.
      'lib/services/receive/packet_gateway.dart',
      'lib/services/xprs/xprs_ingest.dart',
      'lib/services/mesh/mesh_courier.dart',
      // RnsService owns the LXMF inbox, which is the door for messages that
      // arrive already decoded rather than as a packet. Different layer, and
      // it is fenced by being named here rather than by being forgotten.
      'lib/services/reticulum/rns_service.dart',
    ],
    pattern: r'\b(XprsIngest\.(heard|reticulum)|MeshCourier\.instance\.ingest|'
        r'\.deliverXprs|injectLxmf)\s*\(',
    message: 'Call PacketGateway.instance.receive(bytes, bearer:, lane:) and '
        'let the core decide what the packet is.',
  ),
  Rule(
    id: 'no-platform-channel-off-main',
    why: 'Platform channels only exist on the main isolate. Called from a '
        'spawned isolate they fail silently, which looks like a radio problem '
        'and is not.',
    appliesTo: ['lib/**/*_isolate.dart', 'lib/services/isolates/**'],
    pattern: r'\b(MethodChannel|EventChannel|Ble5Bus\.instance)\b',
  ),
  Rule(
    id: 'no-platform-channel-off-main',
    why: 'BackgroundIsolateBinaryMessenger hands a worker isolate a platform '
        'channel, which is the rule above evaded rather than followed: the '
        'worker then stalls on the platform thread and the radio bridges '
        'lose their one owner (docs/performance.md 1.2, 8.1). Bridge bytes to '
        'main for the I/O instead. Added the day the USB flasher tried it.',
    appliesTo: ['lib/**'],
    pattern: r'\bBackgroundIsolateBinaryMessenger\b',
  ),
  Rule(
    id: 'telegram-client-off-main',
    why: 'The MTProto client (socket, AES-IGE, inflating and parsing every '
        'answer, catching up on missed updates) ran on the isolate that '
        'draws, and a busy account held the screen for minutes '
        '(performance.md 8.45). It is made in one file only, '
        'telegram_engine.dart, which runs on the tg-link worker; everything '
        'else talks to Telegram through a TelegramLink.',
    appliesTo: ['lib/**'],
    exempt: ['lib/services/bridges/telegram/telegram_engine.dart'],
    pattern: r'\b(TgClient|TgAccount|TgAuth|PeerCache)\b',
    message: 'Ask the TelegramLink (telegram_link.dart) instead.',
  ),
  Rule(
    id: 'telegram-client-off-main',
    why: 'telegram_engine.dart is the Telegram client, and it runs only on '
        'its worker: imported anywhere but the worker entry it would run on '
        'whatever isolate imported it (performance.md 8.45).',
    appliesTo: ['lib/**'],
    exempt: ['lib/services/bridges/telegram/telegram_worker_io.dart'],
    pattern: r'''import\s+['"][^'"]*telegram_engine\.dart['"]''',
  ),

  // ── layering: transports belong to the core ───────────────────────────────
  Rule(
    id: 'no-transport-in-wapp-layer',
    why: 'The wapp layer hands the core a payload and is called back. Reaching '
        'into a radio or the mesh internals from lib/wapp is how '
        'store-and-forward ended up inside the chat wapp '
        '(docs/architecture.md §1).',
    appliesTo: ['lib/wapp/**'],
    pattern: r'''import\s+['"][^'"]*(?:ble5_bus|ble_service_io|ble_gatt_|'''
        r'''ble_rns_radio|mesh_courier|mesh_store|mesh_session|mesh_custody|'''
        r'''rns_transport|rns_link|rns_packet)[^'"]*['"]''',
    message: 'Go through a service facade (RnsService, MeshService, '
        'BleService) instead.',
  ),
  Rule(
    id: 'no-app-logic-in-core',
    why: 'A core service must not know a wapp exists. Give the core a generic '
        'capability and let the wapp use it — otherwise every wapp needs its '
        'own special case in lib/. The first version of this rule matched only '
        "`id == 'tools.xprs.x'`, and the core went on writing straight into "
        "the Social wapp's database (wappDataStorageFor(prefs, 'social')) and "
        "carrying a Circles-only rendezvous (kRvWappTag = 'circles') unseen "
        '(audit 2026-11-04).',
    appliesTo: ['lib/services/**', 'lib/connections/**'],
    pattern: r'''\b(?:wappId|appId|id)\s*==\s*['"]tools\.xprs\.\w+['"]'''
        r'''|wappDataStorageFor\([^,]+,\s*['"]'''
        r'''|\b(?:_?wapp\w*|appId|wappId)\s*[!=]=\s*['"]'''
        r'''|\bk\w*Wapp\w*\s*=\s*['"]'''
        // A notification raised as one wapp's (`source: 'wapp:social'`):
        // the core says what it is about (`core:nostr`), the host routes it.
        r'''|\bsource:\s*['"]wapp:[a-z]''',
    message: 'Give the core a capability any wapp can use, and let the wapp '
        'name itself through the HAL.',
  ),
  Rule(
    id: 'core-imports-ui',
    why: 'The core sits UNDER the wapps and the screens (architecture.md §1). '
        'A core service that imports lib/wapp, lib/launcher, lib/ui or '
        'lib/editor cannot move to the shared core package, cannot run in the '
        'server edition, and drags the UI into every test of it. The media '
        'store was defined in a widget file (media_view.dart) and three core '
        'services imported it to reach their own storage (audit 2026-11-04).',
    appliesTo: [
      'lib/services/**', 'lib/connections/**', 'lib/profile/**',
      'lib/platform/**', 'lib/util/**', 'lib/models/**',
    ],
    exempt: [
      'lib/profile/*_page.dart', 'lib/profile/*avatar*.dart',
      'lib/profile/callsign_input.dart',
      // The app's own host services, filed under lib/services but never core:
      // opening a screen on a tap or a deep link, starting wapps at boot,
      // the loopback admin API and its wapp tools, the HAL glue. Each is the
      // app's answer to something, and none is meant to move to ../core.
      'lib/services/notification_service.dart',
      'lib/services/deep_link_service.dart',
      'lib/services/permission_gate.dart',
      'lib/services/remote_api_service_io.dart',
      'lib/services/share_app_service_io.dart',
      'lib/services/reticulum/rns_autostart.dart',
      'lib/connections/hal/**',
    ],
    pattern: r'''^\s*(?:import|export)\s+'(?:package:xprs/|(?:\.\./)+)'''
        r'''(?:wapp|launcher|ui|editor)/''',
    message: 'Move the thing the core needs down into the core, or give the '
        'core an interface the app implements (core/lib/src/platform/).',
  ),
  Rule(
    id: 'no-wapp-special-case-in-host',
    why: "The host renders whatever wapp it is given. A branch on one wapp's "
        "name (`_wappName == 'social'`) is that wapp's logic living in the "
        'host: wapp_page.dart carried about twenty for Social, including the '
        'choice of lane for a reaction (architecture.md §3, §4 "The host does '
        "not publish on a named wapp's behalf\").",
    appliesTo: ['lib/wapp/**', 'lib/launcher/**', 'lib/ui/**'],
    pattern: r'''\b(?:_?wappName|wappId|wapp\.name|entry\.name)\s*[!=]=\s*'''
        r'''['"](alerts|app-creator|archiver|atm|chat|circles|devices|files|firmwares|forum|install|mail|maps|mediapack|mesh|movies|mp4player|social|tasks|terminal|tester|things|torrents|wallet|xprs)['"]''',
    message: 'Give every wapp the capability (a manifest flag, a HAL verb, a '
        'field type) and let this wapp use it.',
  ),
  Rule(
    id: 'no-core-calls-from-screen',
    why: "A screen renders state and forwards the person's intent; it does "
        'not choose lanes, publish, fetch, follow or judge reachability. '
        'wapp_page.dart published NOSTR notes, chose "Reticulum FIRST, wss '
        'best-effort" for a reaction and decided whether a message "leaves '
        'now or waits" (architecture.md §3.1). None of that can run on the '
        'server edition, which has no screen.',
    appliesTo: [
      'lib/wapp/wapp_page.dart', 'lib/wapp/geoui/**', 'lib/launcher/**',
      'lib/ui/**',
    ],
    window: 2,
    pattern: r'''\b(?:RnsService|MeshService|MeshCourier|XprsPublisher|'''
        r'''XprsSend|XprsArchive|XprsCatchup|XprsFetch|MediaFetch)'''
        // Forwarding the person's intent (follow, connect, setPassive) or
        // reading a value is what a screen is for. These are the decisions
        // that are not: publishing, choosing a lane, judging reachability,
        // sending, and running a fetch loop.
        r'''\.instance\s*\.\s*(?:publish\w*|relayPublish|reachable\w*|'''
        r'''fetchFeedBackfill|send\w*|deposit\w*|air\w*|announce\w*|'''
        r'''buildSigned\w*)\b''',
    message: 'Send the intent to the wapp engine / a HAL verb; the core '
        'service decides how.',
  ),

  // ── the HAL surface ───────────────────────────────────────────────────────
  Rule(
    id: 'hal-budget',
    why: 'Every hal_* verb widens the wapp/core contract forever. If a wapp '
        'needs one to make a TRANSPORT decision, the logic is on the wrong '
        'side of the line — that is exactly how hal_lxmf_pending was born.',
    appliesTo: ['lib/wapp/functionality_registry.dart'],
    // The distinction is DECIDING vs LOOKING UP. "Is there a path", "how many
    // are pending", "should this be carried" are the core's calls to make.
    // Naming things — who is reachable, which relays exist, where an address
    // points — is a directory lookup, and a wapp is allowed to ask: hal_relay_
    // reachable was reviewed under this rule and kept, because the chat wapp
    // uses it to TELL peers where its DM backups live, not to steer delivery.
    // Widened 2026-11-04: Circles and Mail had grown their own delivery on
    // verbs this pattern never named (rns_send_to, rns_pull, rv_*, relay_*),
    // and Files schedules reachability discovery (lan_scan). The
    // hal_relay_reachable exemption above was granted for a use that no
    // longer exists; only the deprecated Mail called it.
    pattern: r"EndpointDef\('hal_\w*(has_path|_pending|_custody|_forward|"
        r"should_send|carrier|relay_decide|rns_send_to|rns_pull|"
        r"rns_broadcast|_rv_|rns_delivery_dest|rns_prop_dest|relay_for|"
        r"relay_dm_|relay_resolve|relay_reachable|lan_scan)\w*'",
    message: 'Read-only diagnostics are fine but must be documented as such; '
        'a wapp must not steer delivery.',
  ),

  // ── cost (docs/performance.md) ────────────────────────────────────────────
  // These are not style. Each one is a shape that has already put a phone into
  // swap or an isolate at 100%, and each one READS as free at the call site,
  // which is why review does not catch it.
  Rule(
    id: 'no-page-fetch-to-count',
    why: 'Counting by materialising rows. query()/select() build an object per '
        'row -- here, a Map of thirteen entries including the whole wire -- so '
        'asking one for .length allocates the page to throw it away. On a poll '
        'that is megabytes a minute on the main isolate, on the device with '
        'the biggest store. Use a COUNT (XprsArchive.countOf) '
        '(docs/performance.md 4.2, 8.7).',
    appliesTo: ['lib/**'],
    pattern: r'\.(query|select)\([^;]*\)\s*\.(length|isEmpty|isNotEmpty)\b',
    message: 'Ask the database for the number, not for the rows.',
  ),
  Rule(
    id: 'no-whole-file-read',
    why: 'readAsBytes() puts the ENTIRE file on the heap. Correct for a '
        'thumbnail, wrong for anything a user picked or anything we ship: an '
        'app update is 47-61 MB and the station serving it usually has the '
        'least RAM. This exact call was found in four places on the file-'
        'transfer path -- serving a window, verifying a digest, completing an '
        'inbound transfer, and checking a downloaded APK -- each correct for '
        'the photo it was written for. Stream it: openSync + readSync in 64 '
        'KiB chunks, or rename the file instead of copying it through memory '
        '(docs/performance.md 8.9).',
    appliesTo: ['lib/**'],
    // The size that is fine for the median case is not a design. If the biggest
    // legitimate input is "a file somebody chose", it has to stream.
    exempt: [
      'lib/platform/io_stub.dart',
    ],
    pattern: r'\.readAsBytes(Sync)?\(\s*\)',
    message: 'Stream it in chunks, or move the file instead of reading it.',
  ),
  ...pollRules,
  Rule(
    id: 'no-content-in-log',
    why: "The log ring is served by /api/log. A message's words in it are a "
        'privacy leak, and a line per message is the per-event logging that '
        'fills the ring with itself (docs/performance.md 8.10).',
    appliesTo: ['lib/**'],
    window: 2,
    pattern: r'''(?:LogService\.(?:instance\.)?add|debugPrint|\b_?log)\([^;]*'''
        r'''(?:contentString|\.content\b)(?!\.length)''',
    message: 'Count it in a perf: line; never log what a person wrote.',
  ),
  Rule(
    id: 'no-store-work-in-ui-layer',
    why: 'a zx store is pure CPU with no plugin behind it, so it belongs to a '
        'service or a worker, never to a widget or a wapp-engine tick. On the '
        'UI isolate it is a dropped frame; on a tick it is a dropped frame '
        'every tick (docs/performance.md 8.1).',
    appliesTo: ['lib/ui/**', 'lib/launcher/**', 'lib/wapp/**'],
    // A module whose NAME says it owns a store is where the statements
    // belong, wherever it happens to sit in the tree. The rule is about a
    // widget reaching for a store, not about a directory.
    exempt: [
      'lib/**/*_db.dart',
      'lib/**/*_store.dart',
      'lib/**/*_archive.dart',
    ],
    pattern: r'\.(select|execute)\(\s*[\x27"]\s*(SELECT|INSERT|UPDATE|DELETE)',
    message: 'Move the statement behind a service that owns the store.',
  ),
  Rule(
    id: 'no-scan-for-one-row',
    why: 'Fetching a whole recent() page and looping it to find one row by '
        'key is a 300-row table scan through Dart maps, per lookup, on the UI '
        'isolate. The archives keep a unique index for exactly this: use '
        'byMid() (or add the keyed lookup to the owner). Found twice in '
        'wapp_page.dart before this rule existed (docs/performance.md 4.2).',
    appliesTo: ['lib/**'],
    exempt: [
      'lib/**/*_db.dart',
      'lib/**/*_store.dart',
      'lib/**/*_archive.dart',
    ],
    pattern: r'\bin\s+\w+[?!]?\.recent\(',
    message: 'Looping recent() to find a key -- ask the store with byMid() '
        'or a keyed lookup instead.',
  ),
  Rule(
    id: 'no-unbounded-select',
    why: 'A SELECT with no LIMIT returns however many rows the biggest '
        'device has accumulated, materialised as Dart maps on whatever '
        'isolate ran it. The store owner may page deliberately; anyone else '
        'gets a bound or a COUNT. (Single-line literals only -- a multi-line '
        'query lives in a store owner, where this rule does not look.)',
    appliesTo: ['lib/**'],
    exempt: [
      'lib/**/*_db.dart',
      'lib/**/*_store.dart',
      'lib/**/*_archive.dart',
    ],
    pattern: r'\.select\(\s*[\x27"]\s*SELECT\b(?:(?!LIMIT)[^\x27"])*[\x27"]',
    message: 'Bound it: LIMIT, a COUNT, or a keyed lookup behind the owner.',
  ),
  // ── languages ─────────────────────────────────────────────────────────────
  Rule(
    id: 'no-raw-ui-string',
    why: 'The core reads its words from assets/lang/<code>/<area>.json '
        'through tr() (docs/plan-i18n-core.md). An English sentence typed '
        'straight into a Text(), a label or a tooltip in a converted screen '
        'is a word four languages never see, and nothing else notices. '
        'Directories join this list as their phase lands; a screen not yet '
        'converted is not here, so the rule never fails on old text.',
    appliesTo: [
      'lib/launcher/**',
      'lib/profile/welcome_page.dart',
      'lib/profile/unlock_page.dart',
      'lib/profile/vanity_callsign_page.dart',
      'lib/profile/profile_edit_page.dart',
      'lib/editor/wapp_editor.dart',
      'lib/wapp/wapp_page.dart',
      'lib/wapp/wapp_maps.dart',
      'lib/wapp/file_folder_picker.dart',
      'lib/wapp/wapp_graph.dart',
      'lib/wapp/geoui/**',
      'lib/wapp/native/**',
      'lib/wapp/coin/**',
    ],
    // A capitalised word followed by a space inside a quoted Text() or one
    // of the common text slots: a sentence, not an identifier or a callsign.
    // Single words (Text('OK')) and anything built from a variable pass.
    pattern: r'''(?:\bText\(\s*|\b(?:labelText|hintText|helperText|tooltip|title|label|semanticsLabel)\s*:\s*(?:const\s+)?(?:Text\(\s*)?)['"][A-Z][a-z]+[ ,.!?:;][^'"]*['"]''',
    message: 'Move the sentence to assets/lang/en/<area>.json and read it '
        'with tr(\'<area>.<subject>\'); dart tool/i18n_check.dart verifies '
        'the key.',
  ),
  webBuildRule,
  noSqliteRule,
  noZxInternalsRule,
  noTileServerRule,
  onePacketCodecRule,
  fileBytesOffMainRule,
];

/// Rules also checked in the reticulum-dart sibling (scanned with its own
/// lib/ as the root, so the same globs apply). The app cannot build for web
/// unless the library does, and the library's timers run on the same phone.
const siblingRules = <Rule>[
  ...pollRules,
  webBuildRule,
  noSqliteRule,
  noZxInternalsRule,
  fileBytesOffMainRule,
];

const wappRules = <Rule>[
  noTileServerRule,
  Rule(
    id: 'one-packet-codec-wapp',
    why: 'A wapp never reads or writes XPRS wire text (2026-12-08): the host '
        'hands every packet parsed, as the "packet" object (XPRS.md 4.10), '
        'and hal_xprs_send / hal_bot_say take that JSON form back; the core '
        'places t:, m:, sig:, via:, signs and airs. Hand-made wires and '
        'hand splits in alerts, devices, checkin, chat and the SDK all broke '
        'when m:, sig:, via: changed order.',
    appliesTo: ['*/*.c', '*/*.h'],
    pattern: r'''"t:[a-z]+ |" (?:m|sig|via|f|d|ts|r):"''',
    message: 'pkt_get(row, key, ...) to read; pkt_put / pkt_end and '
        'hal_xprs_send(json, n, id, sizeof id) to send (sdk/wapp_xprs.h).',
  ),
  Rule(
    id: 'no-transport-logic-in-wapps-repo',
    why: 'A wapp must not reimplement delivery: retries, custody, best-hope '
        'airing and reachability guessing are core concerns (MeshCourier). '
        'This exact code lived in apps/chat/main.c and had to be removed.',
    appliesTo: ['*/main.c', '*/*.c'],
    // The same logic came back under new names in Circles and Mail
    // (deliver_to_members / pull_from_members, relay polling): the verbs
    // that let a wapp address, pull or pick relays are matched too.
    pattern: r'\b(best_hope|bh_arm|bh_pump|store_and_forward|custody_|'
        r'hal_lxmf_pending|hal_rns_has_path|hal_rns_send_to|hal_rns_pull|'
        r'hal_rns_rv_\w+|hal_relay_(?:for|reachable|dm_send|dm_fetch|resolve)|'
        r'hal_lan_scan|deliver_to_members|pull_from_members)\w*\s*\(',
  ),
];

const baselinePath = 'tool/arch_baseline.txt';

/// What to do instead of a poll — the same advice for every shape of one.
const _pollFix = 'Listen for the change instead (a stream, a listener, a '
    'Completer; MediaFetch.events, RnsService.uplinkUps / relayPeerFound, a '
    'ValueNotifier) and keep a timer only as a one-shot deadline or a '
    'minute-or-slower ageing pass. If it must be this fast, say what it '
    'costs per hour with the screen off, and gate it on something being '
    'awake to read it (docs/performance.md 6.5, 8.5).';

/// Every violation in the tree (this repo, the core, reticulum-dart and the
/// wapps), as baseline keys, sorted, with a `path:line  code` for each.
/// Run from the app repo's root.
({List<String> keys, Map<String, String> detail}) scanTree() {
  final root = Directory.current;
  final found = <String>[];
  final detail = <String, String>{};

  // [dir] is scanned; [rel] is what the globs match against — for this repo
  // that is the path as written in the rules ("lib/ui/x.dart"), for the sibling
  // wapps repo it is the path inside that repo ("chat/main.c").
  //
  // [globAs], when set, is put in front of [rel] for glob matching only: the
  // core sibling mirrors the app's lib/ under lib/src/, so its files are
  // matched as "lib/services/x.dart" and the app's rules apply unchanged,
  // while the reported path stays the real one.
  void scan(Directory dir, List<Rule> rs, String prefix,
      {bool inner = false, String? globAs}) {
    if (!dir.existsSync()) return;
    final base = dir.path.endsWith('/') ? dir.path : '${dir.path}/';
    for (final f in dir.listSync(recursive: true).whereType<File>()) {
      var rel = f.path;
      if (inner) {
        rel = rel.startsWith(base) ? rel.substring(base.length) : rel;
      } else if (rel.startsWith('${root.path}/')) {
        rel = rel.substring(root.path.length + 1);
      } else if (rel.startsWith('./')) {
        rel = rel.substring(2);
      }
      if (rel.contains('/.') || rel.startsWith('.')) continue;
      // .json: a wapp's screens (a map group's tiles).
      if (!(rel.endsWith('.dart') || rel.endsWith('.c') || rel.endsWith('.json'))) continue;
      List<String> lines;
      try {
        lines = f.readAsLinesSync();
      } catch (_) {
        continue;
      }
      final globRel = globAs == null ? rel : '$globAs$rel';
      for (final h in checkLines(globRel, lines, rs)) {
        // Keyed on the offending LINE, not on file+rule: a baseline that
        // forgives a whole file also forgives the next violation added to
        // it, which is how a guard quietly stops guarding. Not keyed on the
        // line NUMBER either — those churn with every edit above them.
        var code = lines[h.line].trim();
        if (code.length > 120) code = '${code.substring(0, 117)}...';
        final key = '$prefix$rel :: ${h.rule} :: $code';
        found.add(key);
        detail[key] = '$prefix$rel:${h.line + 1}  $code';
      }
    }
  }

  scan(Directory('lib'), rules, '');
  scan(Directory('tool'), rules, '');
  final sibling = Directory('../reticulum-dart');
  if (sibling.existsSync()) {
    scan(sibling, siblingRules, '../reticulum-dart/', inner: true);
  }
  // The shared core (xprs-dev/core) is code that moved out of lib/: it keeps
  // every app rule, not just the web-build one.
  final core = Directory('../core/lib/src');
  if (core.existsSync()) {
    scan(core, rules, '../core/lib/src/', inner: true, globAs: 'lib/');
  }
  final wapps = Directory('../apps');
  if (wapps.existsSync()) scan(wapps, wappRules, '../apps/', inner: true);

  return (keys: found.toSet().toList()..sort(), detail: detail);
}

/// The keys recorded in the baseline file.
Set<String> readBaseline() => File(baselinePath).existsSync()
    ? File(baselinePath)
        .readAsLinesSync()
        .where((l) => l.isNotEmpty && !l.startsWith('#'))
        .toSet()
    : <String>{};

void main(List<String> args) {
  final list = args.contains('--list');
  final rewrite = args.contains('--baseline');
  final tree = scanTree();
  final uniq = tree.keys;
  final detail = tree.detail;

  if (rewrite) {
    File(baselinePath).writeAsStringSync(
        '# Architecture-guard baseline — violations that predate the guard.\n'
        '# NEW violations fail the build; these do not. Shrink this file.\n'
        '# Regenerate deliberately: dart tool/arch_guard.dart --baseline\n'
        '${uniq.join('\n')}\n');
    stdout.writeln('baseline: ${uniq.length} entries -> $baselinePath');
    return;
  }

  final baseline = readBaseline();

  final fresh = uniq.where((k) => !baseline.contains(k)).toList();
  final byId = <String, Rule>{
    for (final r in [...rules, ...siblingRules, ...wappRules]) r.id: r,
  };

  if (list) {
    stdout.writeln('all violations (${uniq.length}, '
        '${baseline.length} baselined):');
    for (final k in uniq) {
      stdout.writeln('  ${baseline.contains(k) ? "base" : "NEW "} '
          '${detail[k] ?? k}');
    }
  }

  if (fresh.isEmpty) {
    stdout.writeln('arch_guard: clean '
        '(${uniq.length} known, ${baseline.length} baselined)');
    return;
  }

  stderr.writeln('\narch_guard: ${fresh.length} NEW violation'
      '${fresh.length == 1 ? "" : "s"} of docs/architecture.md\n');
  final seen = <String>{};
  for (final k in fresh) {
    final id = k.split(' :: ').length > 1 ? k.split(' :: ')[1] : k;
    stderr.writeln('  ${detail[k] ?? k}');
    if (seen.add(id)) {
      final r = byId[id];
      if (r != null) {
        stderr.writeln('      rule: $id');
        stderr.writeln('      why:  ${r.why}');
        if (r.message != null) stderr.writeln('      fix:  ${r.message}');
      }
    }
    stderr.writeln('');
  }
  stderr.writeln('If this is genuinely right, annotate the line:');
  stderr.writeln('    // arch-ignore: <rule-id> <the reason>');
  stderr.writeln('or re-baseline deliberately and say why in the commit '
      'message:');
  stderr.writeln('    dart tool/arch_guard.dart --baseline');
  exit(1);
}

final _reCache = <String, RegExp>{};
RegExp _re(String p) => _reCache.putIfAbsent(p, () => RegExp(p));

/// `// arch-ignore: <rule> <reason>` on the line or the one above it.
bool _ignored(List<String> lines, int i, String id) {
  bool hit(String s) =>
      s.contains('arch-ignore:') &&
      s.contains(id) &&
      s.trim().length > 'arch-ignore:'.length + id.length + 8; // needs a reason
  if (hit(lines[i])) return true;
  if (i > 0 && hit(lines[i - 1])) return true;
  return false;
}

bool _matchesAny(String path, List<String> globs) {
  for (final g in globs) {
    final re = RegExp('^${RegExp.escape(g).replaceAll(r'\*\*', '.*').replaceAll(r'\*', '[^/]*')}\$');
    if (re.hasMatch(path)) return true;
  }
  return false;
}
