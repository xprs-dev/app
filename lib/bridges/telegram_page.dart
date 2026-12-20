// Telegram: the person's own Telegram account on this device
// (docs/plan-telegram.md, step 1).
//
// A screen only: what it shows is XprsBridges.state()['telegram'] (core,
// XprsTelegram), and every button forwards one act to XprsBridges. It
// redraws on XprsTelegram.revision. The session is never in what it is
// handed, so none can be shown.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:xprs_core/src/services/bridges/telegram/xprs_telegram.dart';
import 'package:xprs_core/src/services/bridges/xprs_bridges.dart';

import '../profile/station_avatar.dart';
import '../services/i18n/core_i18n.dart';
import 'package:xprs_core/src/services/i18n/format.dart' show trBytes;

class TelegramBridgePage extends StatefulWidget {
  const TelegramBridgePage({super.key, this.service, this.telegram});
  final XprsBridges? service;
  final XprsTelegram? telegram;

  @override
  State<TelegramBridgePage> createState() => _TelegramBridgePageState();
}

class _TelegramBridgePageState extends State<TelegramBridgePage> {
  XprsBridges get _bridges => widget.service ?? XprsBridges.instance;
  XprsTelegram get _tg => widget.telegram ?? XprsTelegram.instance;

  final _phone = TextEditingController();
  final _code = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  bool _byPhone = false;

  @override
  void initState() {
    super.initState();
    _tg.revision.addListener(_redraw);
  }

  @override
  void dispose() {
    _tg.revision.removeListener(_redraw);
    for (final c in [_phone, _code, _password]) {
      c.dispose();
    }
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  Future<void> _act(Map<String, dynamic> b) async {
    setState(() => _busy = true);
    final why = await _bridges.act(b);
    if (!mounted) return;
    setState(() => _busy = false);
    if (why != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(why)));
    }
  }

  Future<void> _logout() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('bridges.tg.logout.title')),
        content: Text(tr('bridges.tg.logout.body')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('common.cancel'))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('bridges.tg.logout'))),
        ],
      ),
    );
    if (ok == true) await _act({'action': 'telegram.logout'});
  }

  Widget _pad(Widget w) =>
      Padding(padding: const EdgeInsets.fromLTRB(16, 6, 16, 6), child: w);

  Widget _note(String text) => _pad(Text(text,
      style: Theme.of(context).textTheme.bodyMedium));

  Widget _field(TextEditingController c, String label,
          {bool secret = false, TextInputType? type, VoidCallback? done}) =>
      _pad(TextField(
        controller: c,
        obscureText: secret,
        keyboardType: type,
        autocorrect: false,
        decoration: InputDecoration(
            labelText: label, border: const OutlineInputBorder()),
        onSubmitted: done == null ? null : (_) => done(),
      ));

  Widget _button(String label, VoidCallback? onTap, {bool primary = true}) =>
      _pad(SizedBox(
        width: double.infinity,
        child: primary
            ? FilledButton(onPressed: _busy ? null : onTap, child: Text(label))
            : OutlinedButton(
                onPressed: _busy ? null : onTap, child: Text(label)),
      ));

  Widget _row(String label, String value) => ListTile(
        dense: true,
        title: Text(label),
        trailing: Text(value, style: Theme.of(context).textTheme.bodyLarge),
      );

  /// The longest file kept by itself as it arrives, and what the archive
  /// holds so far.
  Widget _filesRow(Map m) {
    const mb = 1024 * 1024;
    const all = 1 << 50;
    final now = (m['files_auto'] as int?) ?? 20 * mb;
    final choices = [0, 5 * mb, 20 * mb, 100 * mb, 1024 * mb, all];
    String label(int v) => v == 0
        ? tr('bridges.tg.files.off')
        : v >= all
            ? tr('bridges.tg.files.all')
            : tr('bridges.tg.files.upto', {'size': trBytes(v)});
    final n = m['archive_files'] as int?;
    return ListTile(
      title: Text(tr('bridges.tg.files')),
      subtitle: n == null
          ? null
          : Text(tr('bridges.tg.files.kept',
              {'n': n, 'size': trBytes((m['archive_bytes'] as int?) ?? 0)})),
      trailing: DropdownButton<int>(
        value: choices.contains(now) ? now : null,
        hint: Text(trBytes(now)),
        onChanged: _busy
            ? null
            : (v) => v == null
                ? null
                : _act({'action': 'telegram.files', 'bytes': v}),
        items: [
          for (final v in choices)
            DropdownMenuItem(value: v, child: Text(label(v))),
        ],
      ),
    );
  }

  /// The way to choose which groups appear in Chat: a card that reads as
  /// something to tap (a plain row with a count was missed), with how many
  /// are shown out of all of them.
  Widget _groupsRow(Map m) {
    final chats = (m['chats'] as List?) ?? const [];
    final shown = chats.where((c) => c is Map && c['shown'] == true).length;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Card(
        margin: EdgeInsets.zero,
        color: scheme.secondaryContainer,
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          leading: Icon(Icons.playlist_add_check,
              size: 32, color: scheme.onSecondaryContainer),
          title: Text(tr('bridges.tg.groups.choose'),
              style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: scheme.onSecondaryContainer)),
          subtitle: Text(
              tr('bridges.tg.groups.choose.sub',
                  {'n': shown, 'total': m['groups'] ?? chats.length}),
              style: TextStyle(color: scheme.onSecondaryContainer)),
          trailing:
              Icon(Icons.chevron_right, color: scheme.onSecondaryContainer),
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => TelegramGroupsPage(
                  service: widget.service, telegram: widget.telegram))),
        ),
      ),
    );
  }

  List<Widget> _signedOut(Map m) => [
        _note(tr('bridges.tg.intro')),
        if (!_byPhone) ...[
          _button(tr('bridges.tg.qr'), () => _act({'action': 'telegram.qr'})),
          _button(tr('bridges.tg.phone'), () => setState(() => _byPhone = true),
              primary: false),
        ],
        if (_byPhone) ...[
          _field(_phone, tr('bridges.tg.phone.label'),
              type: TextInputType.phone, done: _sendPhone),
          _button(tr('bridges.tg.phone.send'), _sendPhone),
          _button(tr('common.cancel'), () => setState(() => _byPhone = false),
              primary: false),
        ],
      ];

  void _sendPhone() =>
      _act({'action': 'telegram.phone', 'phone': _phone.text});

  void _sendCode() => _act({'action': 'telegram.code', 'code': _code.text});

  void _sendPassword() =>
      _act({'action': 'telegram.password', 'password': _password.text});

  Widget _cancel() => _button(
      tr('common.cancel'), () => _act({'action': 'telegram.cancel'}),
      primary: false);

  /// Telegram on or off without logging out (`telegram.enable`).
  Widget _enabledRow(Map m) => SwitchListTile(
        secondary: const Icon(Icons.power_settings_new),
        title: Text(tr('bridges.tg.enabled')),
        subtitle: Text(tr('bridges.tg.enabled.help')),
        value: m['enabled'] != false,
        onChanged: _busy
            ? null
            : (on) => _act({'action': 'telegram.enable', 'on': on}),
      );

  List<Widget> _body(Map m) {
    if (m['linked'] == true && m['enabled'] == false) {
      return [
        _enabledRow(m),
        _button(tr('bridges.tg.logout'), _logout, primary: false),
      ];
    }
    final linked = m['linked'] == true
        ? <Widget>[_enabledRow(m)]
        : const <Widget>[];
    return [...linked, ..._bodyOf(m)];
  }

  List<Widget> _bodyOf(Map m) {
    switch (m['status']) {
      case 'connecting':
        return [
          const Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: CircularProgressIndicator())),
          _note(tr('bridges.tg.connecting')),
        ];
      case 'qr':
        return [
          _note(tr('bridges.tg.qr.help')),
          Center(
            child: Container(
              color: Colors.white,
              padding: const EdgeInsets.all(12),
              child: QrImageView(data: '${m['qr'] ?? ''}', size: 220),
            ),
          ),
          _cancel(),
        ];
      case 'code':
        return [
          _note(tr(m['code_via'] == 'sms'
              ? 'bridges.tg.code.sms'
              : 'bridges.tg.code.app')),
          _field(_code, tr('bridges.tg.code.label'),
              type: TextInputType.number, done: _sendCode),
          _button(tr('bridges.tg.continue'), _sendCode),
          _cancel(),
        ];
      case 'password':
        final hint = '${m['hint'] ?? ''}';
        return [
          _note(tr('bridges.tg.password.help')),
          if (hint.isNotEmpty)
            _note('${tr('bridges.tg.password.hint')}: $hint'),
          _field(_password, tr('bridges.tg.password.label'),
              secret: true, done: _sendPassword),
          _button(tr('bridges.tg.continue'), _sendPassword),
          _cancel(),
        ];
      case 'online':
      case 'offline':
        final user = m['username'] == null ? '' : '@${m['username']}';
        return [
          ListTile(
            leading: Icon(m['status'] == 'offline'
                ? Icons.cloud_off_outlined
                : Icons.check_circle_outline),
            title: Text('${m['name'] ?? ''}'),
            subtitle: Text(user),
          ),
          if (m['status'] == 'offline') _note(tr('bridges.tg.offline.help')),
          _row(tr('bridges.tg.contacts'), '${m['contacts'] ?? 0}'),
          _groupsRow(m),
          _filesRow(m),
          ListTile(
            leading: const Icon(Icons.storage_outlined),
            title: Text(tr('bridges.tg.storage')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => TelegramStoragePage(
                    service: widget.service, telegram: widget.telegram))),
          ),
          _row(tr('bridges.tg.delivered'), '${m['delivered'] ?? 0}'),
          _row(tr('bridges.tg.sent'), '${m['sent'] ?? 0}'),
          if ((m['failed'] ?? 0) != 0)
            _row(tr('bridges.tg.failed'), '${m['failed']}'),
          _note(tr('bridges.tg.online.help')),
          _button(tr('bridges.tg.logout'), _logout, primary: false),
        ];
      default:
        return _signedOut(m);
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = (_bridges.state()['telegram'] as Map?) ?? const {};
    final err = m['error'];
    return Scaffold(
      appBar: AppBar(title: Text(tr('bridges.net.telegram'))),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          if (err != null)
            _pad(Text('$err',
                style: TextStyle(color: Theme.of(context).colorScheme.error))),
          ..._body(m),
          _pad(Row(children: [
            const Icon(Icons.lock_outline, size: 16),
            const SizedBox(width: 8),
            Expanded(
                child: Text(tr('bridges.tg.stays'),
                    style: Theme.of(context).textTheme.bodySmall)),
          ])),
        ],
      ),
    );
  }
}

/// Which of the account's groups appear in Chat: one switch each, found by
/// name. A screen only: the list is XprsTelegram's state, a switch forwards
/// `telegram.show`, and it redraws on XprsTelegram.revision.
class TelegramGroupsPage extends StatefulWidget {
  const TelegramGroupsPage({super.key, this.service, this.telegram});
  final XprsBridges? service;
  final XprsTelegram? telegram;

  @override
  State<TelegramGroupsPage> createState() => _TelegramGroupsPageState();
}

class _TelegramGroupsPageState extends State<TelegramGroupsPage> {
  XprsBridges get _bridges => widget.service ?? XprsBridges.instance;
  XprsTelegram get _tg => widget.telegram ?? XprsTelegram.instance;
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _tg.revision.addListener(_redraw);
  }

  @override
  void dispose() {
    _tg.revision.removeListener(_redraw);
    _search.dispose();
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  Future<void> _show(String call, bool on) async {
    final why =
        await _bridges.act({'action': 'telegram.show', 'call': call, 'on': on});
    if (!mounted || why == null) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(why)));
  }

  @override
  Widget build(BuildContext context) {
    final m = (_bridges.state()['telegram'] as Map?) ?? const {};
    final q = _search.text.trim().toLowerCase();
    final chats = [
      for (final c in (m['chats'] as List?) ?? const [])
        if (c is Map && (q.isEmpty || '${c['name']}'.toLowerCase().contains(q)))
          c
    ];
    return Scaffold(
      appBar: AppBar(title: Text(tr('bridges.tg.groups.inchat'))),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
            child: Text(tr('bridges.tg.groups.help'),
                style: Theme.of(context).textTheme.bodyMedium),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
            child: TextField(
              controller: _search,
              decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  labelText: tr('bridges.tg.groups.search'),
                  border: const OutlineInputBorder()),
              onChanged: (_) => setState(() {}),
            ),
          ),
          if (chats.isEmpty)
            Padding(
                padding: const EdgeInsets.all(16),
                child: Text(tr('bridges.tg.groups.none'))),
          for (final c in chats)
            ListTile(
              leading: StationAvatar(callsign: '${c['call']}', size: 44),
              title: Text('${c['name']}',
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: c['topics'] == true
                  ? Text(tr('bridges.tg.groups.topics'))
                  : null,
              trailing: Switch(
                value: c['shown'] == true,
                onChanged: (v) => _show('${c['call']}', v),
              ),
              // The group's latest words, to see what it is before
              // switching it on.
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => TelegramGroupPreviewPage(
                      call: '${c['call']}',
                      name: '${c['name']}',
                      service: widget.service,
                      telegram: widget.telegram))),
            ),
        ],
      ),
    );
  }
}

/// One group's latest messages, read from Telegram when the page opens and
/// kept nowhere, with the switch that shows the group in Chat. A screen
/// only: the words are XprsTelegram.peek, the switch forwards
/// `telegram.show`, and it redraws on XprsTelegram.revision.
class TelegramGroupPreviewPage extends StatefulWidget {
  const TelegramGroupPreviewPage(
      {super.key,
      required this.call,
      required this.name,
      this.group,
      this.service,
      this.telegram});
  final String call;
  final String name;

  /// For one topic of a group split into topics: the group's name. The
  /// page then shows that topic's messages only.
  final String? group;
  final XprsBridges? service;
  final XprsTelegram? telegram;

  @override
  State<TelegramGroupPreviewPage> createState() =>
      _TelegramGroupPreviewPageState();
}

class _TelegramGroupPreviewPageState extends State<TelegramGroupPreviewPage> {
  XprsBridges get _bridges => widget.service ?? XprsBridges.instance;
  XprsTelegram get _tg => widget.telegram ?? XprsTelegram.instance;
  late final Future<List<Map<String, Object>>> _words = _tg.peek(widget.call);

  /// A group split into topics lists them, as Telegram does; empty for any
  /// other chat and for a topic's own page.
  late final Future<List<Map<String, String>>> _topics = widget.group != null
      ? Future.value(const [])
      : _tg.topicsOf(widget.call);

  void _openTopic(Map<String, String> t) {
    Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => TelegramGroupPreviewPage(
            call: t['call']!,
            name: t['title']!,
            group: widget.name,
            service: widget.service,
            telegram: widget.telegram)));
  }

  Widget _topicList(List<Map<String, String>> topics) {
    final scheme = Theme.of(context).colorScheme;
    return ListView(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Text(tr('bridges.tg.topics'),
            style: Theme.of(context)
                .textTheme
                .titleSmall
                ?.copyWith(color: scheme.primary)),
      ),
      for (final t in topics)
        ListTile(
          // The topic's own icon, as Telegram shows it.
          leading: StationAvatar(callsign: t['call']!, size: 40),
          title: Text(t['title']!),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _openTopic(t),
        ),
    ]);
  }

  Widget _messages() {
    return FutureBuilder<List<Map<String, Object>>>(
      future: _words,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snap.hasError) {
          return Center(child: Text(tr('bridges.tg.preview.failed')));
        }
        final words = snap.data ?? const [];
        if (words.isEmpty) {
          return Center(child: Text(tr('bridges.tg.preview.empty')));
        }
        // Newest at the foot, where a conversation ends.
        return ListView.builder(
          reverse: true,
          padding: const EdgeInsets.symmetric(vertical: 8),
          itemCount: words.length,
          itemBuilder: (_, i) => _bubble(words[words.length - 1 - i]),
        );
      },
    );
  }

  @override
  void initState() {
    super.initState();
    _tg.revision.addListener(_redraw);
  }

  @override
  void dispose() {
    _tg.revision.removeListener(_redraw);
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  bool get _shown {
    final m = (_bridges.state()['telegram'] as Map?) ?? const {};
    for (final c in (m['chats'] as List?) ?? const []) {
      if (c is Map && c['call'] == widget.call) return c['shown'] == true;
    }
    return false;
  }

  Future<void> _show(bool on) async {
    final why = await _bridges
        .act({'action': 'telegram.show', 'call': widget.call, 'on': on});
    if (!mounted || why == null) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(why)));
  }

  static String _when(int ms) {
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final hm = '${two(t.hour)}:${two(t.minute)}';
    if (t.year == now.year && t.month == now.month && t.day == now.day) {
      return hm;
    }
    return '${two(t.day)}/${two(t.month)}/${t.year} $hm';
  }

  Widget _bubble(Map<String, Object> w) {
    final scheme = Theme.of(context).colorScheme;
    final mine = w['out'] == true;
    final who = mine ? tr('bridges.tg.preview.you') : '${w['from']}';
    final topic = w['topic'];
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.8),
        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        decoration: BoxDecoration(
          color: mine ? scheme.primaryContainer : scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!mine && who.isNotEmpty)
              Text(topic == null ? who : '$topic › $who',
                  style: TextStyle(
                      fontWeight: FontWeight.w600, color: scheme.primary)),
            Text('${w['text']}'),
            Align(
              alignment: Alignment.bottomRight,
              child: Text(_when(w['ts'] as int),
                  style: Theme.of(context).textTheme.bodySmall),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(children: [
          StationAvatar(callsign: widget.call, size: 36),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(widget.name,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                if (widget.group != null)
                  Text(widget.group!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall),
              ])),
        ]),
      ),
      body: Column(children: [
        // Shown or not is the group's: a topic's page only reads.
        if (widget.group == null) ...[
          SwitchListTile(
            title: Text(tr('bridges.tg.preview.show')),
            value: _shown,
            onChanged: _show,
          ),
          const Divider(height: 1),
        ],
        Expanded(
          child: FutureBuilder<List<Map<String, String>>>(
            future: _topics,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              final topics = snap.data ?? const [];
              return topics.isEmpty ? _messages() : _topicList(topics);
            },
          ),
        ),
      ]),
    );
  }
}

/// What the Telegram bridge keeps on this device, and deleting it: files
/// over the large size, all files, messages or everything, chosen with check
/// boxes; every group taken out of Chat; every file not downloaded yet,
/// downloaded. A screen only: the figures are XprsTelegram.storage, each
/// button forwards one act, and it reads the figures again on
/// XprsTelegram.revision.
class TelegramStoragePage extends StatefulWidget {
  const TelegramStoragePage({super.key, this.service, this.telegram});
  final XprsBridges? service;
  final XprsTelegram? telegram;

  @override
  State<TelegramStoragePage> createState() => _TelegramStoragePageState();
}

class _TelegramStoragePageState extends State<TelegramStoragePage> {
  XprsBridges get _bridges => widget.service ?? XprsBridges.instance;
  XprsTelegram get _tg => widget.telegram ?? XprsTelegram.instance;

  Map<String, int>? _s;
  bool _reading = false, _again = false, _busy = false;
  bool _large = false, _files = false, _messages = false, _everything = false;

  @override
  void initState() {
    super.initState();
    _tg.revision.addListener(_read);
    _read();
  }

  @override
  void dispose() {
    _tg.revision.removeListener(_read);
    super.dispose();
  }

  /// The figures, read again when the bridge says something changed: one
  /// read at a time, and one more if it changed meanwhile.
  Future<void> _read() async {
    if (_reading) {
      _again = true;
      return;
    }
    _reading = true;
    do {
      _again = false;
      final s = await _tg.storage();
      if (!mounted) return;
      setState(() => _s = s);
    } while (_again);
    _reading = false;
  }

  Future<bool> _confirm(String text, String yes) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          content: Text(text),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(tr('common.cancel'))),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true), child: Text(yes)),
          ],
        ),
      ) ==
      true;

  Future<void> _act(Map<String, dynamic> b, String done) async {
    setState(() => _busy = true);
    final why = await _bridges.act(b);
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(why ?? done)));
    unawaited(_read());
  }

  Future<void> _delete() async {
    if (!await _confirm(tr('bridges.tg.storage.delete.confirm'),
        tr('bridges.tg.storage.delete'))) {
      return;
    }
    await _act({
      'action': 'telegram.clear',
      if (_large) 'files_over': XprsTelegram.largeFile,
      'files': _files,
      'messages': _messages,
      'everything': _everything,
    }, tr('bridges.tg.storage.deleted'));
    if (mounted) {
      setState(() => _large = _files = _messages = _everything = false);
    }
  }

  Future<void> _fetchAll(int n, int bytes) async {
    final args = {'n': n, 'size': trBytes(bytes)};
    if (!await _confirm(tr('bridges.tg.storage.fetch.confirm', args),
        tr('bridges.tg.storage.fetch'))) {
      return;
    }
    await _act({'action': 'telegram.fetch_all'},
        tr('bridges.tg.storage.fetch.started', args));
  }

  Future<void> _removeGroups() async {
    if (!await _confirm(tr('bridges.tg.storage.groups.confirm'),
        tr('bridges.tg.storage.groups'))) {
      return;
    }
    await _act({'action': 'telegram.groups.clear'},
        tr('bridges.tg.storage.groups.done'));
  }

  Widget _row(String label, String value) => ListTile(
        dense: true,
        title: Text(label),
        trailing: Text(value, style: Theme.of(context).textTheme.bodyLarge),
      );

  Widget _box(String label, bool value, ValueChanged<bool> on,
          {bool enabled = true}) =>
      CheckboxListTile(
        dense: true,
        title: Text(label),
        value: value,
        onChanged: enabled && !_busy ? (v) => setState(() => on(v ?? false)) : null,
      );

  @override
  Widget build(BuildContext context) {
    final s = _s;
    final large = trBytes(XprsTelegram.largeFile);
    String count(String n, String b) => tr('bridges.tg.storage.count',
        {'n': s?[n] ?? 0, 'size': trBytes(s?[b] ?? 0)});
    final missing = s?['missing'] ?? 0;
    final any = _large || _files || _messages || _everything;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('bridges.tg.storage')),
        // Deleting compacts the archive: on a large one, minutes.
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(4),
                child: LinearProgressIndicator())
            : null,
      ),
      body: s == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.symmetric(vertical: 8),
              children: [
                _row(tr('bridges.tg.storage.total'),
                    trBytes(s['file_bytes'] ?? 0)),
                _row(tr('bridges.tg.storage.messages'),
                    '${s['messages'] ?? 0}'),
                _row(tr('bridges.tg.storage.chats'), '${s['chats'] ?? 0}'),
                _row(tr('bridges.tg.storage.files'),
                    count('files', 'files_bytes')),
                _row(tr('bridges.tg.storage.large', {'size': large}),
                    count('big_files', 'big_bytes')),
                _row(tr('bridges.tg.storage.missing'),
                    count('missing', 'missing_bytes')),
                const Divider(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: Text(tr('bridges.tg.storage.delete'),
                      style: theme.textTheme.titleMedium),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                  child: Text(tr('bridges.tg.storage.delete.help'),
                      style: theme.textTheme.bodySmall),
                ),
                _box(tr('bridges.tg.storage.opt.large', {'size': large}),
                    _large || _files || _everything, (v) => _large = v,
                    enabled: !_files && !_everything),
                _box(tr('bridges.tg.storage.opt.files'), _files || _everything,
                    (v) => _files = v,
                    enabled: !_everything),
                _box(tr('bridges.tg.storage.opt.messages'),
                    _messages || _everything, (v) => _messages = v,
                    enabled: !_everything),
                _box(tr('bridges.tg.storage.opt.everything'), _everything,
                    (v) => _everything = v),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: FilledButton.icon(
                    icon: const Icon(Icons.delete_outline),
                    label: Text(tr('bridges.tg.storage.delete')),
                    style: FilledButton.styleFrom(
                        backgroundColor: theme.colorScheme.error,
                        foregroundColor: theme.colorScheme.onError),
                    onPressed: any && !_busy ? _delete : null,
                  ),
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.download_outlined),
                  title: Text(tr('bridges.tg.storage.fetch')),
                  subtitle: Text(tr('bridges.tg.storage.fetch.sub', {
                    'n': missing,
                    'size': trBytes(s['missing_bytes'] ?? 0),
                  })),
                  enabled: missing > 0 && !_busy,
                  onTap: () => _fetchAll(missing, s['missing_bytes'] ?? 0),
                ),
                ListTile(
                  leading: Icon(Icons.group_remove_outlined,
                      color: theme.colorScheme.error),
                  title: Text(tr('bridges.tg.storage.groups')),
                  subtitle: Text(tr('bridges.tg.storage.groups.sub')),
                  enabled: !_busy,
                  onTap: _removeGroups,
                ),
              ],
            ),
    );
  }
}
