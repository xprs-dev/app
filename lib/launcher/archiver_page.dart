// The Archiver: what this device keeps and serves for the network, and which
// archivers it relies on itself (XPRS.md section 12). A core function of the
// app, so a page of the app rather than a wapp; it replaced the Archive wapp.
//
// Four tabs:
//   Overview          the one switch, what the archiver gave (active for, data
//                     served, people served, requests), then the details
//   Settings          every setting of the archiver this device runs: messages,
//                     files, serving others, and its parts one by one. Not the
//                     `dial:` address (13.0.2): a server operator's setting,
//                     reached through the remote API, never a person's
//   People            who may use this archiver: open to anybody or only to
//                     the people let in, who uses it now, and who was put out
//                     (XprsArchiverAccess decides at every door)
//   Backup            the archivers this station hands its words and mail to,
//                     each with what was last heard of it, and the others heard
//
// Every number comes from the core (xprsArchiveStatusJson, NodeRoleApi,
// xprsKnownArchivers, xprsArchiversHeard) and the daily log (ArchiverStats);
// every change goes through one writer (applyArchiverSettings) shared with
// the remote API, so the page and `/api/xprs/archiver` cannot drift apart.
//
// Reads are cheap counts and run when the page opens, after each change, on
// pull-to-refresh, and once a minute while the page is in front.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:xprs_core/src/services/social/node_role_api.dart';
import 'package:xprs_core/src/geo/xprs_country.dart';
import 'package:xprs_core/src/services/people/people_book.dart';
import 'package:xprs_core/src/services/xprs/xprs_shared_position.dart';
import 'package:xprs_core/src/services/xprs/xprs_distance.dart' show xprsDistanceText, xprsMetres;
import 'package:xprs_core/src/services/xprs/xprs_archiver_access.dart';
import 'package:xprs_core/src/services/xprs/xprs_archivers_known.dart';
import 'package:xprs_core/src/services/xprs/xprs_conditions.dart';
import 'package:xprs_core/src/services/xprs/xprs_names.dart';
import 'package:xprs_core/src/profile/device_identity.dart';

import '../services/i18n/core_i18n.dart';
import '../services/i18n/format.dart';
import '../services/notification_service.dart';
import '../services/preferences_service.dart';
import '../services/xprs/archiver_settings.dart';
import '../services/xprs/archiver_stats.dart';
import '../services/xprs/xprs_archive.dart';
import 'package:xprs_core/src/services/xprs/xprs_triplicate.dart';
import '../services/xprs/xprs_history_server.dart';
import '../services/xprs/xprs_station_policy.dart';
import '../util/time_ago.dart';
import 'archiver_charts.dart';
import 'device_identity_card.dart';
import 'hardware_page.dart';

class ArchiverPage extends StatefulWidget {
  const ArchiverPage({super.key});

  /// The notification source a cleanup result is raised under; a tap on it
  /// opens this page (wapp_open.dart hostNotificationPages).
  static const String target = 'host:archiver';

  @override
  State<ArchiverPage> createState() => _ArchiverPageState();
}

class _ArchiverPageState extends State<ArchiverPage> {
  Map<String, dynamic> _arch = const {};
  Map<String, dynamic> _files = const {};
  Map<String, dynamic> _dir = const {};
  Timer? _tick;
  final _search = TextEditingController();
  List<Map<String, Object>> _found = const [];
  List<ArchiverDay> _days = const [];
  List<XprsKnownArchiver> _known = const [];

  /// This device's freshest sighting of each archiver, by callsign.
  Map<String, XprsArchiverHeard> _heard = const {};
  int _cared = 0;

  /// Who declared this archiver or is served through its page, and a name
  /// for each person the People tab lists.
  List<String> _users = const [];
  Map<String, String> _nicks = const {};
  final _person = TextEditingController();

  /// Each archiver's country (from its `pos:`), this station's own, and the
  /// Backup tab's filter: null shows all, '' the ones with no country known.
  Map<String, XprsCountry?> _countries = const {};

  /// Metres from this station to each archiver whose place is known, and
  /// whether the distance is rough (its `acc:` a real part of it).
  Map<String, ({int m, int errM})> _metres = const {};
  XprsCountry? _ownCountry;
  String? _countryFilter;
  bool _countryPicked = false;
  List<Map<String, Object>> _personFound = const [];

  PreferencesService? get _prefs => PreferencesService.instanceSync;

  @override
  void initState() {
    super.initState();
    // Today's row is current when the page opens, not up to an hour old.
    ArchiverStats.instance.sample();
    _refresh();
    // Foreground-only, once a minute: the counts move slowly and nobody is
    // looking once the page is closed (docs/performance.md 6.5).
    _tick = Timer.periodic(const Duration(minutes: 1), (_) => _refresh());
    // The lists change when the owner changes them: told, not asked.
    XprsArchiverAccess.instance.revision.addListener(_refresh);
  }

  @override
  void dispose() {
    _tick?.cancel();
    XprsArchiverAccess.instance.revision.removeListener(_refresh);
    _search.dispose();
    _person.dispose();
    super.dispose();
  }

  Map<String, dynamic> _decode(String s) {
    try {
      final v = jsonDecode(s);
      return v is Map<String, dynamic> ? v : const {};
    } catch (_) {
      return const {};
    }
  }

  void _refresh() {
    final prefs = _prefs;
    if (prefs == null || !mounted) return;
    final archive = XprsArchive.instance;
    final claim = xprsServeClaim(
          public: prefs.xprsPublicArchiver,
          spoolReady: archive.ready,
          files: prefs.archiveQuotaGb > 0,
        ) ??
        '';
    setState(() {
      _arch = xprsArchiveStatusJson(
        public: prefs.xprsPublicArchiver,
        alwaysOn: prefs.xprsAlwaysOn,
        alwaysOnStored: prefs.xprsAlwaysOnStored,
        keepFollowed: prefs.xprsKeepFollowed,
        keepChatter: prefs.xprsKeepChatter,
        quotaMb: prefs.xprsArchiveMaxMb,
        maxDays: prefs.xprsArchiveMaxDays,
        records: archive.countsByTier(),
        bytes: archive.spoolBytes,
        followedCallsigns: archive.followed.length,
        asksLastHour: XprsHistoryServer.instance.asksLastHour,
        answered: XprsHistoryServer.instance.answered,
        refused: XprsHistoryServer.instance.refused429,
        announced: claim,
        named: prefs.xprsNamedArchivers,
      );
      _files = _decode(NodeRoleApi.instance.archiveStatusJson());
      _dir = _decode(NodeRoleApi.instance.statusJson());
      _days = ArchiverStats.instance.days;
      _cared = archive.caredFor();
      _users = archive.caredForCalls(limit: 200);
      _nicks = _namesFor({
        ..._users,
        ...XprsArchiverAccess.instance.members,
        ...XprsArchiverAccess.instance.blocked,
      });
      _known = xprsKnownArchivers();
      final heard = <String, XprsArchiverHeard>{};
      for (final h in xprsArchiversHeard()) {
        final had = heard[h.callsign];
        if (had == null || h.lastMs > had.lastMs) heard[h.callsign] = h;
      }
      _heard = heard;
      final at = XprsSharedPosition.instance.own();
      _ownCountry = at == null ? null : xprsCountryAt(at.lat, at.lon);
      final knownCalls = {for (final k in _known) k.callsign};
      final posOf = <String, String?>{
        for (final c in heard.keys)
          if (!knownCalls.contains(c)) c: xprsPosOfStation(c),
      };
      _countries = {
        for (final k in _known) k.callsign: k.country,
        for (final e in posOf.entries) e.key: xprsCountryOfPos(e.value),
      };
      _metres = {
        if (at != null) ...{
          for (final k in _known)
            if (k.metresFrom(at) case final m?)
              k.callsign: (m: m, errM: k.accM),
          for (final e in posOf.entries)
            if (e.value != null)
              if (xprsParseLatLon(e.value!) case final p?)
                e.key: (m: xprsMetres(at, p), errM: 0),
        },
      };
      // Open on this station's own country when it has archivers there.
      if (!_countryPicked && _ownCountry != null &&
          _countries.values.any((c) => c?.code == _ownCountry!.code)) {
        _countryFilter = _ownCountry!.code;
      }
    });
  }

  Future<void> _apply(Map<String, dynamic> change) async {
    await applyArchiverSettings(change);
    ArchiverStats.instance.sample();
    _refresh();
  }

  void _filesPref(String kv) {
    NodeRoleApi.instance.archiveSetPref(kv);
    _refresh();
  }

  // ── small pieces ──────────────────────────────────────────────────────────

  static String _compact(Object? v) {
    final n = v is num ? v.toInt() : int.tryParse('$v') ?? 0;
    if (n >= 1000000000) return '${(n / 1e9).toStringAsFixed(1)}G';
    if (n >= 1000000) return '${(n / 1e6).toStringAsFixed(1)}M';
    if (n >= 10000) return '${(n / 1000).round()}k';
    return '$n';
  }

  /// Bytes up to petabytes: an always-on archiver's lifetime outgrows GB.
  static String _bytes(num b) {
    final v = b.toInt();
    const tb = 1 << 40, pb = 1 << 50;
    if (v >= pb) return tr('archiver.unit.pb', {'n': trDecimal(v / pb, 1)});
    if (v >= tb) return tr('archiver.unit.tb', {'n': trDecimal(v / tb, 1)});
    return trBytes(v);
  }

  /// "4 months" since [ms].
  static String _age(int ms) {
    final days =
        DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ms)).inDays;
    if (days < 1) return tr('archiver.age.today');
    if (days < 60) return tr('archiver.age.days', {'n': '$days'});
    if (days < 730) return tr('archiver.age.months', {'n': '${days ~/ 30}'});
    return tr('archiver.age.years', {'n': '${days ~/ 365}'});
  }

  static String _date(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.day}/${d.month}/${d.year}';
  }

  Widget _section(BuildContext context, String title, List<Widget> children,
      {String? help}) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: tt.titleSmall?.copyWith(
                  color: cs.primary, fontWeight: FontWeight.w600)),
          if (help != null) ...[
            const SizedBox(height: 4),
            Text(help,
                style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
          ],
          const SizedBox(height: 8),
          Card(
            elevation: 0,
            margin: EdgeInsets.zero,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: cs.outlineVariant.withAlpha(80)),
            ),
            color: cs.surfaceContainerLow,
            child: Column(children: children),
          ),
        ],
      ),
    );
  }

  Widget _tiles(BuildContext context, List<_Tile> tiles) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.all(12),
      child: LayoutBuilder(builder: (context, c) {
        final w = c.maxWidth >= 520 ? (c.maxWidth - 24) / 3 : (c.maxWidth - 12) / 2;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final t in tiles)
              SizedBox(
                width: w,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(t.label,
                        style: tt.labelMedium
                            ?.copyWith(color: cs.onSurfaceVariant)),
                    const SizedBox(height: 2),
                    Text(t.value,
                        style: tt.titleLarge
                            ?.copyWith(fontWeight: FontWeight.w600)),
                    if (t.hint.isNotEmpty)
                      Text(t.hint,
                          style: tt.bodySmall
                              ?.copyWith(color: cs.onSurfaceVariant)),
                  ],
                ),
              ),
          ],
        );
      }),
    );
  }

  Widget _switch(String title, String? help, bool value,
      ValueChanged<bool>? onChanged, {IconData? icon}) {
    final cs = Theme.of(context).colorScheme;
    return SwitchListTile(
      secondary: icon == null ? null : Icon(icon),
      title: Text(title),
      subtitle: help == null
          ? null
          : Text(help, style: TextStyle(color: cs.onSurfaceVariant)),
      value: value,
      onChanged: onChanged,
    );
  }

  Widget _choice<T>(String title, T value, List<(T, String)> options,
      ValueChanged<T>? onChanged, {IconData? icon}) {
    return ListTile(
      leading: icon == null ? null : Icon(icon),
      title: Text(title),
      trailing: DropdownButton<T>(
        value: options.any((o) => o.$1 == value) ? value : options.first.$1,
        onChanged: onChanged == null ? null : (v) => v == null ? null : onChanged(v),
        items: [
          for (final o in options)
            DropdownMenuItem<T>(value: o.$1, child: Text(o.$2)),
        ],
      ),
    );
  }

  static String _dayLabel(String d) {
    // yyyy-mm-dd -> d/m
    if (d.length != 10) return d;
    return '${int.parse(d.substring(8))}/${int.parse(d.substring(5, 7))}';
  }

  /// The last [n] calendar days, oldest first, a zero row for a day the app
  /// did not run (so the axis is time, not "days we have").
  List<ArchiverDay> _lastDays(int n) {
    final byDay = {for (final d in _days) d.d: d};
    final today = DateTime.now();
    return [
      for (var i = n - 1; i >= 0; i--)
        byDay[ArchiverStats.dayOf(today.subtract(Duration(days: i)))] ??
            ArchiverDay(ArchiverStats.dayOf(today.subtract(Duration(days: i)))),
    ];
  }

  Widget _plain(BuildContext context, String title, Widget child,
          {String? help}) =>
      _section(context, title, [
        // Full width even when the child is one short line of text.
        SizedBox(
          width: double.infinity,
          child: Padding(padding: const EdgeInsets.all(16), child: child),
        ),
      ], help: help);

  // ── overview ──────────────────────────────────────────────────────────────

  /// What is on, in a line: "Messages · Files · File index · Always on".
  String _status(PreferencesService p) => [
        if (p.xprsPublicArchiver) tr('archiver.status.messages'),
        if (p.archiveQuotaGb > 0) tr('archiver.status.files'),
        if (p.archiverVolunteer != 'off') tr('archiver.status.index'),
        if (p.xprsAlwaysOn) tr('archiver.status.always_on'),
        if (p.xprsPublicArchiver && !p.xprsRoom) tr('archiver.status.no_room'),
      ].join(' · ');

  /// THE switch, first on the page: the whole archiver on or off.
  Widget _switchCard(BuildContext context, PreferencesService p) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final on = archiverOn(p);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Material(
        color: on ? cs.primaryContainer : cs.surfaceContainerHigh,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        clipBehavior: Clip.antiAlias,
        child: SwitchListTile(
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          secondary: Icon(on ? Icons.inventory_2 : Icons.inventory_2_outlined,
              size: 32, color: on ? cs.onPrimaryContainer : cs.onSurfaceVariant),
          title: Text(tr('archiver.switch'),
              style: tt.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: on ? cs.onPrimaryContainer : cs.onSurface)),
          subtitle: Text(on ? _status(p) : tr('archiver.switch.off'),
              style: TextStyle(
                  color: on ? cs.onPrimaryContainer : cs.onSurfaceVariant)),
          value: on,
          onChanged: (v) => _apply({'archiver': v}),
        ),
      ),
    );
  }

  Widget _overviewTab(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final p = _prefs;
    if (p == null) return const SizedBox.shrink();
    final a = _arch;
    final f = _files;
    final d = _dir;
    final rec = a['records'] is Map ? a['records'] as Map : const {};
    final d14 = _lastDays(14);
    final d30 = _lastDays(30);
    // The same count as the chart below: asks answered plus mail handed over.
    final answered30 = d30.fold<int>(0, (s, d) => s + d.ans + d.mail);
    final mail30 = d30.fold<int>(0, (s, d) => s + d.mail);
    final served14 = d14.fold<int>(0, (s, d) => s + d.srv);
    final since = p.xprsArchiverSinceMs;
    final storage = [
      for (final d in d30)
        if (d.bytes > 0) ChartPoint(_dayLabel(d.d), d.bytes.toDouble()),
    ];

    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        _switchCard(context, p),

        // ── summary ──
        _section(context, tr('archiver.overview.title'), [
          _tiles(context, [
            _Tile(
                tr('archiver.head.active'),
                since == 0 ? tr('archiver.head.active.never') : _age(since),
                since == 0
                    ? ''
                    : tr('archiver.head.active.since', {'date': _date(since)})),
            _Tile(tr('archiver.head.served'), _bytes(p.xprsServedBytesTotal),
                tr('archiver.head.served.hint')),
            _Tile(tr('archiver.head.people'), _compact(_cared),
                tr('archiver.head.people.hint')),
            _Tile(tr('archiver.head.answered'), _compact(answered30),
                tr('archiver.head.answered.hint')),
          ]),
        ]),
        _plain(
          context,
          tr('archiver.impact.chart.answers'),
          BarChart(
            points: [
              for (final d in d14)
                ChartPoint(_dayLabel(d.d), (d.ans + d.mail).toDouble()),
            ],
            idle: tr('archiver.impact.chart.answers.idle',
                {'n': '${d14.fold<int>(0, (s, d) => s + d.ans + d.mail)}'}),
            format: (p) => tr('archiver.impact.chart.answers.point',
                {'day': p.label, 'n': '${p.value.round()}'}),
          ),
          help: tr('archiver.impact.chart.answers.help'),
        ),

        // ── details ──
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 28, 16, 0),
          child: Text(tr('archiver.details'),
              style: tt.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
        ),
        _plain(
          context,
          tr('archiver.chart.served'),
          BarChart(
            points: [
              for (final d in d14)
                ChartPoint(_dayLabel(d.d), d.srv.toDouble()),
            ],
            idle: tr('archiver.chart.served.idle', {'size': _bytes(served14)}),
            format: (p) => '${p.label}: ${_bytes(p.value)}',
          ),
        ),
        _section(context, tr('archiver.requests.title'), [
          _tiles(context, [
            _Tile(tr('archiver.tile.asks'), '${a['asksLastHour'] ?? 0}',
                tr('archiver.tile.asks.hint', {
                  'answered': '${a['answered'] ?? 0}',
                  'refused': '${a['refused'] ?? 0}',
                })),
            _Tile(tr('archiver.requests.mail'), _compact(mail30),
                tr('archiver.head.answered.hint')),
            _Tile(tr('archiver.requests.files'), '${f['reqAvgPerHour'] ?? 0}',
                tr('archiver.files.last_hour', {'n': '${f['reqLastHour'] ?? 0}'})),
            _Tile(tr('archiver.requests.bandwidth'), '${f['bwPerHourText'] ?? ''}',
                tr('archiver.files.last_hour', {'n': '${f['bwLastHourText'] ?? ''}'})),
          ]),
        ]),
        _plain(
          context,
          tr('archiver.impact.chart.storage'),
          storage.length < 2
              ? Text(tr('archiver.impact.collecting'),
                  style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant))
              : LineChart(
                  points: storage,
                  idle: tr('archiver.impact.chart.storage.idle',
                      {'size': _bytes(storage.last.value)}),
                  format: (p) => '${p.label}: ${_bytes(p.value)}',
                ),
        ),
        _plain(
          context,
          tr('archiver.impact.split'),
          SplitBar(parts: [
            (tr('archiver.tile.mine'), ((rec['own'] as num?) ?? 0).toDouble(),
                _compact(rec['own'])),
            (tr('archiver.tile.followed'),
                ((rec['followed'] as num?) ?? 0).toDouble(),
                _compact(rec['followed'])),
            (tr('archiver.tile.strangers'),
                ((rec['stranger'] as num?) ?? 0).toDouble(),
                _compact(rec['stranger'])),
          ]),
          help: tr('archiver.impact.split.help'),
        ),
        _section(context, tr('archiver.held.title'), [
          _tiles(context, [
            _Tile(tr('archiver.tile.disk'), '${a['bytesText'] ?? ''}',
                tr('archiver.tile.disk.hint', {'n': _compact(rec['total'])})),
            _Tile(tr('archiver.files.used'), '${f['usedText'] ?? ''}',
                tr('archiver.held.files', {'n': _compact(f['items'])})),
            _Tile(tr('archiver.files.served'), _compact(f['servedItems']), ''),
          ]),
        ]),
        _section(context, tr('archiver.index.title'), [
          _tiles(context, [
            _Tile(tr('archiver.dir.links'), _compact(d['pointers']), ''),
            _Tile(tr('archiver.dir.synced'), _compact(d['syncPeers']), ''),
            _Tile(tr('archiver.dir.queries'), '${d['queriesAvgPerHour'] ?? 0}',
                tr('archiver.files.last_hour', {'n': '${d['queriesLastHour'] ?? 0}'})),
          ]),
        ], help: tr('archiver.index.help')),
      ],
    );
  }

  // ── our archiver ──────────────────────────────────────────────────────────

  /// One limit for the file store, admitted and kept alike.
  static const List<int> _fileLimits = [1, 5, 10, 25, 50, 100, 200];

  Widget _settingsTab(BuildContext context) {
    final p = _prefs;
    if (p == null) return const SizedBox.shrink();
    final a = _arch;
    final f = _files;
    final public = p.xprsPublicArchiver;
    final files = p.archiveQuotaGb > 0;
    final index = p.archiverVolunteer != 'off';
    final name = XprsArchive.instance.archiverName;
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        _section(context, tr('archiver.archive.title'), [
          ListTile(
            leading: const Icon(Icons.router_outlined),
            title: Text(name.isEmpty ? '-' : name,
                style: const TextStyle(
                    fontFamily: 'monospace', fontWeight: FontWeight.w600)),
            // The archiver's name is the device's X3: pick another here, as
            // in Settings > This device.
            trailing: DeviceIdentity.instance.ready &&
                    !DeviceIdentity.instance.isProfileKey
                ? IconButton(
                    tooltip: tr('settings.device.change'),
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: () async {
                      if (await changeStationCallsign(context)) _refresh();
                    },
                  )
                : null,
          ),
        ], help: tr('archiver.archive.help')),
        _section(context, tr('archiver.set.messages'), [
          _switch(tr('archiver.keep.followed'), tr('archiver.keep.followed.help'),
              a['keepFollowed'] == true, (v) => _apply({'keepFollowed': v}),
              icon: Icons.people_outline),
          const Divider(height: 1),
          _choice<int>(
              tr('archiver.keep.quota'),
              (a['quotaMb'] as num?)?.toInt() ?? 500,
              const [(100, '100 MB'), (500, '500 MB'), (2000, '2 GB'), (10000, '10 GB')],
              (v) => _apply({'quotaMb': v}),
              icon: Icons.storage),
          const Divider(height: 1),
          _choice<int>(
              tr('archiver.keep.days'),
              (a['maxDays'] as num?)?.toInt() ?? 365,
              [
                (7, tr('archiver.days', {'n': '7'})),
                (30, tr('archiver.days', {'n': '30'})),
                (90, tr('archiver.days', {'n': '90'})),
                (365, tr('archiver.days', {'n': '365'})),
              ],
              (v) => _apply({'maxDays': v}),
              icon: Icons.schedule),
        ]),
        _section(context, tr('archiver.set.files'), [
          _choice<int>(tr('archiver.files.limit'), p.hostCeilingGb,
              [for (final g in _fileLimits) (g, '$g GB')],
              (v) => _apply({'filesGb': v}),
              icon: Icons.sd_storage_outlined),
          const Divider(height: 1),
          _switch(tr('archiver.files.followed'), null, f['followed'] == true,
              files ? (v) => _filesPref('followed=${v ? 1 : 0}') : null),
          const Divider(height: 1),
          _switch(tr('archiver.files.nearby'), null, f['fromNearby'] == true,
              files ? (v) => _filesPref('fromNearby=${v ? 1 : 0}') : null),
          const Divider(height: 1),
          _switch(tr('archiver.files.mirror'), null, f['mirrorSmall'] == true,
              files ? (v) => _filesPref('mirrorSmall=${v ? 1 : 0}') : null),
          const Divider(height: 1),
          ListTile(
            leading: Icon(Icons.delete_sweep_outlined,
                color: Theme.of(context).colorScheme.error),
            title: Text(tr('archiver.files.free')),
            subtitle: Text(tr('archiver.files.free.help',
                {'n': '${f['freeableText'] ?? ''}'})),
            onTap: _confirmFree,
          ),
        ], help: tr('archiver.files.help')),
        _section(context, tr('archiver.serve.title'), [
          _switch(tr('archiver.set.charging'), tr('archiver.set.charging.help'),
              p.hostCapacityGated, (v) => _apply({'onlyCharging': v}),
              icon: Icons.battery_charging_full),
          const Divider(height: 1),
          _switch(tr('archiver.serve.always_on'),
              tr(public ? 'archiver.serve.always_on.help' : 'archiver.serve.needs_public'),
              a['alwaysOn'] == true,
              public ? (v) => _apply({'alwaysOn': v}) : null,
              icon: Icons.bolt),
          const Divider(height: 1),
          _switch(tr('archiver.serve.room'), null,
              p.xprsRoom, public ? (v) => _apply({'room': v}) : null,
              icon: Icons.group_add_outlined),
        ]),
        _section(context, tr('archiver.set.hardware'), [
          ListTile(
            leading: const Icon(Icons.electrical_services),
            title: Text(tr('archiver.set.hardware.open')),
            subtitle: Text(tr('archiver.set.hardware.help')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              await Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => const HardwarePage()));
              _refresh();
            },
          ),
        ]),
        _section(context, tr('archiver.set.advanced'), [
          _switch(tr('archiver.part.messages'), tr('archiver.part.messages.help'),
              public, (v) => _apply({'public': v}),
              icon: Icons.public),
          const Divider(height: 1),
          _switch(tr('archiver.part.files'), tr('archiver.part.files.help'),
              files, (v) => _apply({'files': v}),
              icon: Icons.folder_shared_outlined),
          const Divider(height: 1),
          _switch(tr('archiver.part.index'), tr('archiver.part.index.help'),
              index, (v) => _apply({'fileIndex': v}),
              icon: Icons.hub_outlined),
        ], help: tr('archiver.set.advanced.help')),
      ],
    );
  }

  Future<void> _confirmFree() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('archiver.files.free.confirm')),
        content: Text(tr('archiver.files.free.confirm.body')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('common.cancel'))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('archiver.files.free'))),
        ],
      ),
    );
    if (ok != true) return;
    NodeRoleApi.instance.archiveSweep('sweep:all');
    _refresh();
  }

  // ── who may use it ────────────────────────────────────────────────────────

  /// A readable name for each callsign: the owner's own nickname first
  /// (PeopleBook), then what the person announced. Bounded: the lists are
  /// read once per refresh, at most [_namesMax] lookups.
  static const int _namesMax = 120;
  static Map<String, String> _namesFor(Set<String> calls) {
    final out = <String, String>{};
    var asked = 0;
    for (final c in calls) {
      final own = PeopleBook.instance.nickFor(c);
      if (own != null) {
        out[c] = own;
        continue;
      }
      if (asked++ >= _namesMax) continue;
      for (final r in XprsNames.find(query: c, limit: 4)) {
        if ('${r['call']}'.toUpperCase() == c && '${r['nick']}'.isNotEmpty) {
          out[c] = '${r['nick']}';
          break;
        }
      }
    }
    return out;
  }

  Widget _personTile(String call, {required String status, required Widget trailing}) {
    final cs = Theme.of(context).colorScheme;
    final nick = _nicks[call];
    return ListTile(
      leading: const Icon(Icons.person_outline),
      title: Text(nick ?? call,
          style: nick == null
              ? const TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.w600)
              : const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(nick == null ? status : '$call · $status',
          style: TextStyle(color: cs.onSurfaceVariant)),
      trailing: trailing,
    );
  }

  Future<void> _putOut(String call) async {
    var purge = true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(tr('archiver.access.block.confirm',
              {'name': _nicks[call] ?? call})),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(tr('archiver.access.block.body')),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: purge,
              onChanged: (v) => setD(() => purge = v ?? false),
              title: Text(tr('archiver.access.block.purge')),
            ),
          ]),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(tr('common.cancel'))),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(tr('archiver.access.block'))),
          ],
        ),
      ),
    );
    if (ok != true) return;
    await _apply({'block': call, 'purge': purge});
  }

  Widget _peopleTab(BuildContext context) {
    final access = XprsArchiverAccess.instance;
    final closed = access.closed;
    final members = access.members;
    final blocked = access.blocked;
    final self = XprsArchive.instance.archiverName.toUpperCase();
    final users = [
      for (final c in _users)
        if (!blocked.contains(c)) c,
    ];
    String statusOf(String c) => access.isMember(c)
        ? tr('archiver.access.status.allowed')
        : closed
            ? tr('archiver.access.status.waiting')
            : tr('archiver.access.status.open');
    Widget actions(String c) => Row(mainAxisSize: MainAxisSize.min, children: [
          if (!access.isMember(c))
            IconButton(
              tooltip: tr('archiver.access.allow'),
              icon: const Icon(Icons.check_circle_outline),
              onPressed: () => _apply({'allow': c}),
            ),
          IconButton(
            tooltip: tr('archiver.access.block'),
            icon: Icon(Icons.block, color: Theme.of(context).colorScheme.error),
            onPressed: () => _putOut(c),
          ),
        ]);
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        _section(context, tr('archiver.access.title'), [
          _switch(
              tr('archiver.access.closed'),
              tr(closed ? 'archiver.access.closed.on' : 'archiver.access.closed.off'),
              closed,
              (v) => _apply({'closed': v}),
              icon: closed ? Icons.lock_outline : Icons.lock_open),
        ], help: tr('archiver.access.help', {'name': self})),
        _section(context, tr('archiver.access.allowed', {'n': '${members.length}'}), [
          if (members.isEmpty)
            ListTile(title: Text(tr('archiver.access.allowed.none'))),
          for (var i = 0; i < members.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            _personTile(members[i],
                status: tr('archiver.access.status.allowed'),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(
                    tooltip: tr('archiver.access.remove'),
                    icon: const Icon(Icons.person_remove_outlined),
                    onPressed: () => _apply({'forget': members[i]}),
                  ),
                  IconButton(
                    tooltip: tr('archiver.access.block'),
                    icon: Icon(Icons.block,
                        color: Theme.of(context).colorScheme.error),
                    onPressed: () => _putOut(members[i]),
                  ),
                ])),
          ],
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              controller: _person,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.person_add_alt),
                hintText: tr('archiver.access.add'),
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              textCapitalization: TextCapitalization.characters,
              onChanged: (q) => setState(() {
                _personFound = q.trim().length < 2
                    ? const []
                    : XprsNames.find(query: q.trim(), kind: 'user', limit: 8);
              }),
              onSubmitted: (q) {
                // A key (npub) names its person: their callsign is
                // arithmetic on it (XprsNames.find).
                final byKey = q.trim().toLowerCase().startsWith('npub1')
                    ? XprsNames.find(query: q.trim(), kind: 'user', limit: 1)
                    : const <Map<String, Object>>[];
                final c = byKey.isNotEmpty
                    ? '${byKey.first['call']}'.toUpperCase()
                    : q.trim().toUpperCase();
                if (RegExp(r'^[A-Z0-9]{3,12}(-\d+)?$').hasMatch(c)) {
                  _apply({'allow': c});
                  _person.clear();
                  setState(() => _personFound = const []);
                }
              },
            ),
          ),
          for (final r in _personFound)
            if (!members.contains('${r['call']}'.toUpperCase()))
              ListTile(
                leading: const Icon(Icons.add_circle_outline),
                title: Text('${r['nick']}'.isEmpty ? '${r['call']}' : '${r['nick']}'),
                subtitle: '${r['nick']}'.isEmpty
                    ? null
                    : Text('${r['call']}',
                        style: const TextStyle(fontFamily: 'monospace')),
                onTap: () {
                  _apply({'allow': '${r['call']}'.toUpperCase()});
                  _person.clear();
                  setState(() => _personFound = const []);
                },
              ),
        ], help: tr('archiver.access.allowed.help')),
        _section(context, tr('archiver.access.users', {'n': '${users.length}'}), [
          if (users.isEmpty)
            ListTile(title: Text(tr('archiver.access.users.none'))),
          for (var i = 0; i < users.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            _personTile(users[i], status: statusOf(users[i]), trailing: actions(users[i])),
          ],
        ], help: tr('archiver.access.users.help')),
        _section(context, tr('archiver.access.blocked', {'n': '${blocked.length}'}), [
          if (blocked.isEmpty)
            ListTile(title: Text(tr('archiver.access.blocked.none'))),
          for (var i = 0; i < blocked.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            _personTile(blocked[i],
                status: tr('archiver.access.status.blocked'),
                trailing: TextButton(
                  onPressed: () => _apply({'forget': blocked[i]}),
                  child: Text(tr('archiver.access.unblock')),
                )),
          ],
        ], help: tr('archiver.access.blocked.help')),
      ],
    );
  }

  // ── archivers we use ──────────────────────────────────────────────────────

  static String _how(String bearer) => switch (bearer) {
        'rns' => tr('archiver.how.internet'),
        'lan' => tr('archiver.how.lan'),
        'ble5' || 'ble' => tr('archiver.how.bluetooth'),
        'lora' || 'espnow' => tr('archiver.how.radio'),
        _ => bearer,
      };

  /// What is known of one archiver, as up to three lines: when it was last
  /// heard (or announced, when only the cache knows it), what it offers, and
  /// what keeps it going (13.0.5). [k] is the archiver's own announcement
  /// from the cache; [h] is this device's freshest sighting of it.
  List<String> _facts(XprsArchiverHeard? h, XprsKnownArchiver? k) {
    final String when;
    if (h != null && h.lastMs > 0) {
      when = tr('archiver.used.heard', {
        'ago': timeAgo(DateTime.fromMillisecondsSinceEpoch(h.lastMs)),
        'how': _how(h.bearer),
      });
    } else if (k != null && k.announcedMs > 0) {
      when = tr(k.stale ? 'archiver.used.stale' : 'archiver.used.announced', {
        'ago': timeAgo(DateTime.fromMillisecondsSinceEpoch(k.announcedMs)),
      });
    } else {
      when = tr('archiver.used.not_heard');
    }
    final count = k?.count ?? h?.count;
    final offer = [
      if (k?.sizeBytes != null)
        tr('archiver.used.free', {'size': xprsStepBytes(k!.sizeBytes!)}),
      if (count != null) tr('archiver.used.records', {'n': _compact(count)}),
      if (k?.room == false || h?.room == false) tr('archiver.status.no_room'),
    ].join(' · ');
    final source = k?.source;
    final backup = k?.backup;
    final uplink = k?.uplink;
    final uptime = k?.uptime ?? h?.uptime;
    final keeps = [
      if (source != null)
        tr(source != 'grid'
            ? 'hardware.summary.outage.runs'
            : (backup != null && backup != 'none')
                ? 'hardware.summary.outage.backup'
                : 'hardware.summary.outage.stops'),
      if (uplink != null &&
          const {'wifi', 'lan', 'cellular', 'satellite', 'none'}.contains(uplink))
        tr('hardware.internet.$uplink'),
      if (k?.bwBytesPerS != null) xprsStepRate(k!.bwBytesPerS!)!,
      if (uptime != null) tr('archiver.used.uptime', {'t': uptime}),
    ].join(' · ');
    return [when, if (offer.isNotEmpty) offer, if (keeps.isNotEmpty) keeps];
  }

  String get _lang => CoreI18n.instance.resolved;

  /// "Portugal · " before what is known of an archiver, when its country is.
  String _countryLead(String call) {
    final c = _countries[call.toUpperCase()];
    final d = _metres[call.toUpperCase()];
    return [
      if (c != null) c.name(_lang),
      if (d != null) xprsDistanceText(d.m, errM: d.errM),
    ].map((t) => '$t · ').join();
  }

  /// Three dots: power, internet, storage (XprsKnownArchiver.marks), green
  /// when on, an empty ring when off or not stated.
  Widget _marks(XprsKnownArchiver? k) {
    final m = k?.marks;
    Widget dot(bool on, String key) => Tooltip(
          message: tr(key),
          child: Padding(
            padding: const EdgeInsets.only(left: 3),
            child: Icon(on ? Icons.circle : Icons.circle_outlined,
                size: 11,
                color: on
                    ? Colors.green
                    : Theme.of(context).colorScheme.outline),
          ),
        );
    return Row(mainAxisSize: MainAxisSize.min, children: [
      dot(m?.power ?? false, 'archiver.mark.power'),
      dot(m?.internet ?? false, 'archiver.mark.internet'),
      dot(m?.storage ?? false, 'archiver.mark.storage'),
    ]);
  }

  /// The country chips over the list of other archivers: All, each country
  /// with how many, then the ones whose place is not known.
  Widget _countryChips(List<String> calls) {
    final counts = <String, int>{};
    var unknown = 0;
    for (final c in calls) {
      final k = _countries[c]?.code;
      if (k == null) {
        unknown++;
      } else {
        counts[k] = (counts[k] ?? 0) + 1;
      }
    }
    final codes = counts.keys.toList()
      ..sort((a, b) {
        if (a == _ownCountry?.code) return -1;
        if (b == _ownCountry?.code) return 1;
        return xprsCountryOfCode(a)!.name(_lang)
            .compareTo(xprsCountryOfCode(b)!.name(_lang));
      });
    Widget chip(String? value, String label) => Padding(
          padding: const EdgeInsets.only(right: 8),
          child: ChoiceChip(
            label: Text(label),
            selected: _countryFilter == value,
            onSelected: (_) => setState(() {
              _countryPicked = true;
              _countryFilter = value;
            }),
          ),
        );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Row(children: [
        chip(null, tr('archiver.country.all', {'n': '${calls.length}'})),
        for (final k in codes)
          chip(k, '${xprsCountryOfCode(k)!.name(_lang)} (${counts[k]})'),
        if (unknown > 0)
          chip('', tr('archiver.country.unknown', {'n': '$unknown'})),
      ]),
    );
  }

  /// Whether [call] has everything of the person here, as of the last time this
  /// device compared its copy with it (XPRS.md 12.9.9).
  String? _copyState(String call) {
    final t = XprsTriplicate.instance;
    if (t == null) return null;
    final c = call.trim().toUpperCase();
    for (final a in t.of(XprsArchive.instance.selfCallsign)) {
      if (a.archive != c) continue;
      if (a.atMs == null) return tr('archiver.copy.unknown');
      return a.missing == 0
          ? tr('archiver.copy.same')
          : tr('archiver.copy.missing', {'n': '${a.missing}'});
    }
    return tr('archiver.copy.unknown');
  }

  Widget _archiverTile(String call, XprsArchiverHeard? h, XprsKnownArchiver? k,
      {required Widget trailing, required bool chosen}) {
    final cs = Theme.of(context).colorScheme;
    final facts = _facts(h, k);
    final lead = _countryLead(call);
    if (lead.isNotEmpty && facts.isNotEmpty) facts[0] = '$lead${facts[0]}';
    if (chosen) {
      if (_copyState(call) case final state?) facts.add(state);
    }
    return ListTile(
      leading: Icon(chosen ? Icons.cloud_done_outlined : Icons.cloud_outlined,
          color: chosen ? cs.primary : cs.onSurfaceVariant),
      title: Row(children: [
        Text(call,
            style: const TextStyle(
                fontFamily: 'monospace', fontWeight: FontWeight.w600)),
        const SizedBox(width: 8),
        _marks(k),
      ]),
      subtitle: Text(facts.join('\n'),
          style: TextStyle(color: cs.onSurfaceVariant)),
      isThreeLine: facts.length > 1,
      trailing: trailing,
    );
  }

  Widget _usedTab(BuildContext context) {
    final prefs = _prefs;
    final list = prefs?.xprsArchivers ?? const <String>[];
    final self = XprsArchive.instance.archiverName.toUpperCase();
    Future<void> setList(List<String> v) => _apply({'archivers': v});
    final known = {for (final k in _known) k.callsign: k};
    final heard = _heard;

    // Every other archiver this device knows of: from the cache of their
    // announcements (13.0.5) in the order a station chooses in, then any
    // heard that the cache does not hold yet, most records first.
    final excluded = {self, ...list};
    final ranked = [
      for (final k in _known)
        if (!excluded.contains(k.callsign)) k.callsign,
    ];
    ranked.addAll([
      for (final c in heard.keys)
        if (!excluded.contains(c) && !known.containsKey(c)) c,
    ]..sort((x, y) =>
        (heard[y]?.count ?? 0).compareTo(heard[x]?.count ?? 0)));

    // Closest first; the ones whose place is not known keep the order
    // above, after them.
    final order = {for (var i = 0; i < ranked.length; i++) ranked[i]: i};
    final all = [...ranked]..sort((x, y) {
        final a = _metres[x]?.m, b = _metres[y]?.m;
        if (a != null && b != null) return a.compareTo(b);
        if (a != null) return -1;
        if (b != null) return 1;
        return order[x]!.compareTo(order[y]!);
      });
    final shown = [
      for (final c in all)
        if (_countryFilter == null ||
            (_countries[c]?.code ?? '') == _countryFilter)
          c,
    ];
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        _section(context, tr('archiver.mine.title'), [
          _switch(tr('archiver.mine.auto'), tr('archiver.mine.auto.help'),
              prefs?.xprsArchiverAuto ?? true, (v) => _apply({'archiverAuto': v}),
              icon: Icons.auto_mode),
          const Divider(height: 1),
          _switch(tr('archiver.mine.only'), tr('archiver.mine.only.help'),
              prefs?.xprsOnlyChosenArchivers ?? false,
              (v) => _apply({'onlyChosen': v}),
              icon: Icons.shield_outlined),
          for (final c in list) ...[
            const Divider(height: 1),
            _archiverTile(c, heard[c.toUpperCase()], known[c.toUpperCase()],
                chosen: true,
                trailing: IconButton(
                  tooltip: tr('archiver.mine.remove'),
                  icon: const Icon(Icons.close),
                  onPressed: () => setList([...list]..remove(c)),
                )),
          ],
        ], help: tr('archiver.mine.help')),
        _section(context, tr('archiver.used.others'), [
          if (all.isNotEmpty) _countryChips(all),
          if (shown.isEmpty)
            ListTile(title: Text(tr('archiver.used.others.none'))),
          for (var i = 0; i < shown.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            _archiverTile(shown[i], heard[shown[i]], known[shown[i]],
                chosen: false,
                trailing: TextButton(
                  onPressed: () => setList([...list, shown[i]]),
                  child: Text(tr('archiver.used.add')),
                )),
          ],
        ]),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: TextField(
            controller: _search,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: tr('archiver.mine.search'),
              border: const OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: (q) => setState(() {
              _found = q.trim().length < 2
                  ? const []
                  : XprsNames.find(query: q.trim(), kind: 'station', limit: 20);
            }),
          ),
        ),
        for (final r in _found)
          if ('${r['call']}'.toUpperCase() != self &&
              !list.contains('${r['call']}'.toUpperCase()))
            ListTile(
              leading: const Icon(Icons.add_circle_outline),
              title: Text('${r['call']}',
                  style: const TextStyle(fontFamily: 'monospace')),
              subtitle: Text([
                if ('${r['nick'] ?? ''}'.isNotEmpty) '${r['nick']}',
                if (xprsCountryOfStation('${r['call']}') case final c?)
                  c.name(_lang),
              ].join(' · ')),
              onTap: () {
                setList([...list, '${r['call']}'.toUpperCase()]);
                _search.clear();
                setState(() => _found = const []);
              },
            ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => NotificationTargetView(
      source: ArchiverPage.target, child: _page(context));

  Widget _page(BuildContext context) {
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: Text(tr('launcher.drawer.archiver')),
          bottom: TabBar(
            tabs: [
              Tab(icon: const Icon(Icons.insights_outlined), text: tr('archiver.tab.overview')),
              Tab(icon: const Icon(Icons.tune), text: tr('archiver.tab.settings')),
              Tab(icon: const Icon(Icons.group_outlined), text: tr('archiver.tab.people')),
              Tab(icon: const Icon(Icons.cloud_upload_outlined), text: tr('archiver.tab.used')),
            ],
          ),
        ),
        body: RefreshIndicator(
          onRefresh: () async => _refresh(),
          child: TabBarView(children: [
            _overviewTab(context),
            _settingsTab(context),
            _peopleTab(context),
            _usedTab(context),
          ]),
        ),
      ),
    );
  }
}

class _Tile {
  const _Tile(this.label, this.value, this.hint);
  final String label;
  final String value;
  final String hint;
}
