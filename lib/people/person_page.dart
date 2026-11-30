// One person: what the network says of them, and what the owner of this
// phone writes down about them (people_book.dart). Opened from a name in any
// chat, from the People list, or for somebody new.

import 'package:flutter/material.dart';

import '../services/i18n/core_i18n.dart';
import 'package:xprs_core/src/services/xprs/xprs_distance.dart';
import 'package:xprs_core/src/services/xprs/xprs_shared_position.dart'
    show xprsPosStrip;

import '../services/xprs/xprs_monitor.dart';
import '../services/xprs/xprs_profiles.dart';
import '../wapp/geoui/widgets/generated_avatar.dart';
import '../wapp/geoui/widgets/place_map_field.dart';
import 'mark_place_page.dart';
import 'people_book.dart';

class PersonPage extends StatefulWidget {
  const PersonPage({super.key, this.anyId = '', this.book});

  /// The ID they were tapped under (a callsign, an MT node, or the X1 of a
  /// record); empty for somebody new.
  final String anyId;
  final PeopleBook? book;

  static Future<void> open(BuildContext context, String anyId) =>
      Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => PersonPage(anyId: anyId),
      ));

  @override
  State<PersonPage> createState() => _PersonPageState();
}

class _PersonPageState extends State<PersonPage> {
  late final PeopleBook _book = widget.book ?? PeopleBook.instance;
  Person? _p;
  final _nick = TextEditingController();
  final _note = TextEditingController();
  final _tag = TextEditingController();
  final _otherId = TextEditingController();
  final List<String> _tags = [];
  PersonPlace? _place;
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    _p = widget.anyId.isEmpty ? null : _book.of(widget.anyId);
    final p = _p;
    if (p != null) {
      _nick.text = p.nick;
      _note.text = p.note;
      _tags.addAll(p.tags);
      _place = p.place;
    }
    _nick.addListener(_changed);
    _note.addListener(_changed);
  }

  void _changed() => _dirty = true;

  @override
  void dispose() {
    _nick.dispose();
    _note.dispose();
    _tag.dispose();
    _otherId.dispose();
    super.dispose();
  }

  bool get _blank =>
      _nick.text.trim().isEmpty &&
      _note.text.trim().isEmpty &&
      _tags.isEmpty &&
      _place == null;

  /// Written when the page closes or a choice is made, not per keystroke.
  /// Somebody only looked at gets no record.
  void _save() {
    if (!_dirty) return;
    _dirty = false;
    var p = _p;
    if (p == null) {
      if (_blank) return;
      p = _p = _book.create(knownAs: widget.anyId);
      if (p == null) return;
    }
    p.nick = _nick.text;
    p.note = _note.text;
    p.tags
      ..clear()
      ..addAll(_tags);
    p.place = _place;
    _book.save(p);
  }

  /// The IDs to read live facts for: the one tapped and every one attached.
  List<String> get _ids {
    final out = <String>[];
    void add(String s) {
      final n = PeopleBook.norm(s);
      if (n.isNotEmpty && !out.contains(n)) out.add(n);
    }

    add(widget.anyId);
    for (final i in _p?.ids ?? const <String>[]) {
      add(i);
    }
    return out;
  }

  /// The freshest thing the network told us about any of their IDs.
  Map<String, dynamic>? get _heard {
    Map<String, dynamic>? best;
    for (final id in _ids) {
      final s = XprsMonitor.instance.stationJson(id);
      if (s == null) continue;
      if (best == null ||
          ((s['lastMs'] as num?) ?? 0) > ((best['lastMs'] as num?) ?? 0)) {
        best = s;
      }
    }
    return best;
  }

  String? get _theirName {
    for (final id in _ids) {
      final n = XprsProfiles.instance.nickFor(id);
      if (n != null && n.isNotEmpty) return n;
    }
    final n = _heard?['nick']?.toString();
    return (n == null || n.isEmpty) ? null : n;
  }

  ({double lat, double lon})? get _heardPos {
    final pos = _heard?['pos']?.toString() ?? '';
    final parts = pos.split(',');
    if (parts.length != 2) return null;
    final la = double.tryParse(parts[0]), lo = double.tryParse(parts[1]);
    return (la == null || lo == null) ? null : (lat: la, lon: lo);
  }

  String _ago(int ms) {
    final m = ms ~/ 60000;
    if (m < 1) return tr('people.heard.now');
    if (m < 60) return tr('people.heard.min', {'n': '$m'});
    return tr('people.heard.hours', {'n': '${m ~/ 60}'});
  }

  void _addTag(String raw) {
    final t = raw.trim();
    if (t.isEmpty) return;
    if (_tags.length >= PeopleBook.maxTags ||
        _tags.any((x) => x.toLowerCase() == t.toLowerCase())) {
      _tag.clear();
      return;
    }
    setState(() {
      _tags.add(t.length > PeopleBook.maxTagLength
          ? t.substring(0, PeopleBook.maxTagLength)
          : t);
      _tag.clear();
      _dirty = true;
    });
  }

  Future<void> _markPlace() async {
    final h = _heardPos;
    final got = await MarkPlacePage.open(
      context,
      title: tr('people.place.title'),
      place: _place,
      heardLat: h?.lat,
      heardLon: h?.lon,
    );
    if (got == null || !mounted) return;
    setState(() {
      _place = got;
      _dirty = true;
    });
    _save();
  }

  void _attach() {
    final id = _otherId.text.trim();
    if (id.isEmpty) return;
    _dirty = true;
    _save();
    var p = _p;
    // Somebody new with only an ID typed: the record is made for it.
    p ??= _p = _book.create(knownAs: widget.anyId);
    if (p == null) return;
    _book.attach(p, id);
    setState(() {
      _otherId.clear();
      _tags
        ..clear()
        ..addAll(p!.tags);
      _place = p.place;
      if (_nick.text.isEmpty) _nick.text = p.nick;
      if (_note.text != p.note) _note.text = p.note;
      _dirty = false;
    });
  }

  Future<void> _forget() async {
    final p = _p;
    if (p == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        content: Text(tr('people.forget.confirm')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: Text(tr('common.cancel'))),
          TextButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(tr('people.forget'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _dirty = false;
    _book.remove(p);
    Navigator.of(context).pop();
  }

  /// The readings a person's page names, in the order it shows them (XPRS.md
  /// 15.2, 15.3, 15.5); any other reading follows under its own word.
  static const _readingOrder = [
    'batt', 'volt', 'uptime', 'busy', 'txtime', 'type',
    'alt', 'spd', 'dir',
    'temp', 'hum', 'press', 'wind', 'wdir', 'rain1', 'rain24',
  ];

  /// What they said of themselves, from every ID attached: where they are,
  /// how far that is from here, and the latest of each reading (a Meshtastic
  /// node's battery through a gateway, a weather station's temperature, a
  /// phone's own beacon). Empty when nothing was said.
  List<Widget> _said(Map<String, dynamic>? heard) {
    if (heard == null) return const [];
    final cs = Theme.of(context).colorScheme;
    Widget row(String label, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 140,
                child: Text(label, style: TextStyle(color: cs.onSurfaceVariant)),
              ),
              Expanded(child: Text(value)),
            ],
          ),
        );
    final out = <Widget>[];
    String? far;
    for (final id in _ids) {
      far = XprsDistance.textTo(id);
      if (far != null) break;
    }
    if (far != null) out.add(row(tr('people.said.distance'), far));
    final pos = heard['pos']?.toString() ?? '';
    if (pos.isNotEmpty) {
      final acc = (heard['acc'] as num?)?.toInt() ?? 0;
      out.add(row(
          tr('people.said.position'),
          acc > 0
              ? tr('people.said.position_acc',
                  {'pos': xprsPosStrip(pos), 'acc': xprsDistanceText(acc)})
              : xprsPosStrip(pos)));
    }
    if (heard['uptime'] != null) {
      out.add(row(tr('people.said.uptime'), heard['uptime'].toString()));
    }
    final readings = Map<String, dynamic>.from(
        (heard['readings'] as Map?) ?? const <String, dynamic>{});
    final keys = [
      for (final k in _readingOrder)
        if (readings.containsKey(k)) k,
      for (final k in readings.keys)
        if (!_readingOrder.contains(k)) k,
    ];
    for (final k in keys) {
      final named = tr('people.said.$k');
      final label = named == 'people.said.$k' ? k : named;
      out.add(row(label, readings[k].toString()));
    }
    return out;
  }

  Widget _section(String title, List<Widget> children) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: TextStyle(
                  color: cs.primary, fontWeight: FontWeight.w600, fontSize: 13)),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final heard = _heard;
    final their = _theirName;
    final hp = _heardPos;
    final main = widget.anyId.isNotEmpty
        ? PeopleBook.norm(widget.anyId)
        : (_p?.mainId ?? '');
    final title = _nick.text.trim().isNotEmpty
        ? _nick.text.trim()
        : (their ?? (main.isEmpty ? tr('people.new') : main));
    final suggestions = [
      for (final t in _book.tags())
        if (!_tags.any((x) => x.toLowerCase() == t.toLowerCase())) t,
    ];
    final mono = TextStyle(fontFamily: 'monospace', color: cs.onSurfaceVariant);
    // Written as the page leaves, before it is torn down: the book's
    // revision redraws the chat behind it, which may not happen from
    // dispose().
    return PopScope(
      onPopInvokedWithResult: (_, _) => _save(),
      child: Scaffold(
      appBar: AppBar(
        title: Text(title, overflow: TextOverflow.ellipsis),
        actions: [
          if (_p != null)
            IconButton(
              tooltip: tr('people.forget'),
              icon: const Icon(Icons.delete_outline),
              onPressed: _forget,
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          Row(
            children: [
              GeneratedAvatar(seed: main.isNotEmpty ? main : (_p?.id ?? ""), size: 52),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (main.isNotEmpty) Text(main, style: mono),
                    if (their != null)
                      Text(tr('people.their_name', {'name': their}),
                          style: TextStyle(color: cs.onSurfaceVariant)),
                    if (heard != null)
                      Text(
                        tr('people.heard', {
                          'ago': _ago(((heard['agoMs'] as num?) ?? 0).toInt()),
                          'how': (heard['network'] ?? heard['bearer'] ?? '')
                              .toString(),
                        }),
                        style: TextStyle(color: cs.onSurfaceVariant),
                      )
                    else if (main.isNotEmpty)
                      Text(tr('people.heard.not_lately'),
                          style: TextStyle(color: cs.onSurfaceVariant)),
                  ],
                ),
              ),
            ],
          ),
          if (_said(heard) case final said when said.isNotEmpty)
            _section(tr('people.said'), said),
          _section(tr('people.yours'), [
            Text(tr('people.private'),
                style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12)),
            const SizedBox(height: 8),
            TextField(
              controller: _nick,
              maxLength: PeopleBook.maxNickLength,
              decoration: InputDecoration(labelText: tr('people.nickname')),
              onChanged: (_) => setState(() {}),
            ),
            TextField(
              controller: _note,
              minLines: 2,
              maxLines: 6,
              maxLength: PeopleBook.maxNoteLength,
              decoration: InputDecoration(labelText: tr('people.note')),
            ),
          ]),
          _section(tr('people.tags'), [
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final t in _tags)
                  InputChip(
                    label: Text(t),
                    onDeleted: () => setState(() {
                      _tags.remove(t);
                      _dirty = true;
                    }),
                  ),
              ],
            ),
            if (_tags.length < PeopleBook.maxTags) ...[
              TextField(
                controller: _tag,
                decoration: InputDecoration(
                  labelText: tr('people.tags.add'),
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.add),
                    onPressed: () => _addTag(_tag.text),
                  ),
                ),
                onSubmitted: _addTag,
              ),
              if (suggestions.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final t in suggestions.take(12))
                        ActionChip(label: Text(t), onPressed: () => _addTag(t)),
                    ],
                  ),
                ),
            ],
          ]),
          _section(tr('people.place'), [
            if (_place != null) ...[
              PlaceMapField(
                lat: _place!.lat,
                lon: _place!.lon,
                label: tr('people.place.about',
                    {'km': '${MarkPlacePage.radiusKm.round()} km'}),
                zoom: 12,
                height: 160,
                tileUrl: kDefaultTileUrl,
                tileStyle: 'dark',
              ),
              const SizedBox(height: 6),
            ] else if (hp != null)
              Text(tr('people.place.they_said'),
                  style: TextStyle(color: cs.onSurfaceVariant)),
            Row(
              children: [
                FilledButton.tonalIcon(
                  onPressed: _markPlace,
                  icon: const Icon(Icons.edit_location_alt_outlined),
                  label: Text(_place == null
                      ? tr('people.place.mark')
                      : tr('people.place.move')),
                ),
                if (_place != null) ...[
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () => setState(() {
                      _place = null;
                      _dirty = true;
                    }),
                    child: Text(tr('people.place.clear')),
                  ),
                ],
              ],
            ),
          ]),
          _section(tr('people.ids'), [
            for (final i in [
              if (_p != null) ..._p!.ids else if (main.isNotEmpty) main,
            ])
              Text(i, style: mono),
            if (_p != null)
              Text(tr('people.ids.ours', {'id': _p!.id}),
                  style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12)),
            TextField(
              controller: _otherId,
              textCapitalization: TextCapitalization.characters,
              decoration: InputDecoration(
                labelText: tr('people.ids.add'),
                helperText: tr('people.ids.add.help'),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.link),
                  onPressed: _attach,
                ),
              ),
              onSubmitted: (_) => _attach(),
            ),
          ]),
        ],
      ),
    ),
    );
  }
}
