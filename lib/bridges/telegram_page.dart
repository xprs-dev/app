// Telegram: the person's own Telegram account on this device
// (docs/plan-telegram.md, step 1).
//
// A screen only: what it shows is XprsBridges.state()['telegram'] (core,
// XprsTelegram), and every button forwards one act to XprsBridges. It
// redraws on XprsTelegram.revision. The session is never in what it is
// handed, so none can be shown.

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:xprs_core/src/services/bridges/telegram/xprs_telegram.dart';
import 'package:xprs_core/src/services/bridges/xprs_bridges.dart';

import '../services/i18n/core_i18n.dart';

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

  /// The groups shown in Chat, out of all of them; opens the list to
  /// choose them.
  Widget _groupsRow(Map m) {
    final chats = (m['chats'] as List?) ?? const [];
    final shown = chats.where((c) => c is Map && c['shown'] == true).length;
    return ListTile(
      dense: true,
      title: Text(tr('bridges.tg.groups.inchat')),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        Text(
            tr('bridges.tg.groups.count',
                {'n': shown, 'total': m['groups'] ?? chats.length}),
            style: Theme.of(context).textTheme.bodyLarge),
        const Icon(Icons.chevron_right),
      ]),
      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => TelegramGroupsPage(
              service: widget.service, telegram: widget.telegram))),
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

  List<Widget> _body(Map m) {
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
        final user = m['username'] == null ? '' : '@${m['username']}';
        return [
          ListTile(
            leading: const Icon(Icons.check_circle_outline),
            title: Text('${m['name'] ?? ''}'),
            subtitle: Text(user),
          ),
          _row(tr('bridges.tg.contacts'), '${m['contacts'] ?? 0}'),
          _groupsRow(m),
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
            SwitchListTile(
              title: Text('${c['name']}',
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: c['topics'] == true
                  ? Text(tr('bridges.tg.groups.topics'))
                  : null,
              value: c['shown'] == true,
              onChanged: (v) => _show('${c['call']}', v),
            ),
        ],
      ),
    );
  }
}
