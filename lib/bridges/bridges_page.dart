// Bridges: who this device is on each network XPRS bridges to, and the
// profile it shows there (docs/plan-bridges.md 2).
//
// A screen only: everything it shows is XprsBridges.state() (core), the same
// answer the server's admin API gives, and every button forwards one intent
// to XprsBridges. It redraws on XprsBridges.revision. No private key is ever
// in what it is handed, so none can be shown.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:xprs_core/src/services/bridges/bridge_identities.dart'
    show BridgeNetwork;
import 'package:xprs_core/src/services/bridges/email/xprs_email_bridge.dart';
import 'package:xprs_core/src/services/bridges/telegram/xprs_telegram.dart';
import 'package:xprs_core/src/services/bridges/terminal/xprs_terminal.dart';
import 'package:xprs_core/src/services/bridges/xprs_bridges.dart';

import '../services/i18n/core_i18n.dart';
import 'email_page.dart';
import 'telegram_page.dart';
import 'terminal_page.dart';

String _netTitle(String n) => tr('bridges.net.$n');

IconData _netIcon(String n) => switch (n) {
      BridgeNetwork.meshtastic => Icons.cell_tower,
      BridgeNetwork.meshcore => Icons.hub_outlined,
      _ => Icons.forum_outlined,
    };

/// Redraws its child whenever the bridges change.
mixin _FollowsBridges<T extends StatefulWidget> on State<T> {
  XprsBridges get bridges;

  @override
  void initState() {
    super.initState();
    bridges.revision.addListener(_redraw);
    XprsTelegram.instance.revision.addListener(_redraw);
    XprsEmailBridge.instance.revision.addListener(_redraw);
    XprsTerminal.instance.revision.addListener(_redraw);
    bridges.ensureIdentities();
  }

  @override
  void dispose() {
    bridges.revision.removeListener(_redraw);
    XprsTelegram.instance.revision.removeListener(_redraw);
    XprsEmailBridge.instance.revision.removeListener(_redraw);
    XprsTerminal.instance.revision.removeListener(_redraw);
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }
}

class BridgesPage extends StatefulWidget {
  const BridgesPage({super.key, this.service});
  final XprsBridges? service;

  @override
  State<BridgesPage> createState() => _BridgesPageState();
}

class _BridgesPageState extends State<BridgesPage>
    with _FollowsBridges<BridgesPage> {
  @override
  XprsBridges get bridges => widget.service ?? XprsBridges.instance;

  void _open(String network) => Navigator.of(context).push(
      MaterialPageRoute<void>(
          builder: (_) =>
              BridgeNetworkPage(network: network, service: widget.service)));

  @override
  Widget build(BuildContext context) {
    final st = bridges.state();
    return Scaffold(
      appBar: AppBar(title: Text(tr('bridges.title'))),
      body: st['available'] != true
          ? Center(
              child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(tr('bridges.unavailable'),
                  textAlign: TextAlign.center),
            ))
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.terminal),
                    title: Text(_netTitle('terminal')),
                    subtitle: Text(_terminalSummary(
                        (st['terminal'] as Map?) ?? const {})),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                            builder: (_) => const TerminalBridgePage())),
                  ),
                ),
                // Of the networks below, not of SSH, where the key is typed.
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 16, 4, 12),
                  child: Text(tr('bridges.intro'),
                      style: Theme.of(context).textTheme.bodyMedium),
                ),
                for (final n in BridgeNetwork.all)
                  Card(
                    child: ListTile(
                      leading: Icon(_netIcon(n)),
                      title: Text(_netTitle(n)),
                      subtitle: Text(_summary(n, st[n] as Map)),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _open(n),
                    ),
                  ),
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.send_outlined),
                    title: Text(_netTitle('telegram')),
                    subtitle: Text(_telegramSummary(
                        (st['telegram'] as Map?) ?? const {})),
                    trailing: _telegramSwitch(
                        (st['telegram'] as Map?) ?? const {}),
                    onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                            builder: (_) => TelegramBridgePage(
                                service: widget.service))),
                  ),
                ),
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.alternate_email),
                    title: Text(_netTitle('email')),
                    subtitle: Text(_emailSummary(
                        (st['email'] as Map?) ?? const {})),
                    trailing: Switch(
                      value: ((st['email'] as Map?) ?? const {})['enabled'] ==
                          true,
                      onChanged: (on) =>
                          bridges.act({'action': 'email.enable', 'on': on}),
                    ),
                    onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                            builder: (_) =>
                                EmailBridgePage(service: widget.service))),
                  ),
                ),
              ],
            ),
    );
  }

  /// Telegram on or off without logging out, once an account is linked.
  Widget _telegramSwitch(Map m) => m['linked'] == true
      ? Switch(
          value: m['enabled'] != false,
          onChanged: (on) =>
              bridges.act({'action': 'telegram.enable', 'on': on}),
        )
      : const Icon(Icons.chevron_right);

  String _telegramSummary(Map m) => m['linked'] == true &&
          m['enabled'] == false
      ? tr('bridges.tg.off')
      : m['status'] == 'offline'
      ? tr('bridges.tg.offline')
      : m['status'] == 'online'
      ? [
          '${m['name'] ?? ''}',
          if (m['username'] != null) '@${m['username']}',
        ].join(' · ')
      : tr('bridges.tg.not_linked');

  String _terminalSummary(Map m) => '${m['callsign'] ?? ''}'.isEmpty
      ? tr('bridges.terminal.off')
      : XprsTerminal.sshCommand('${m['callsign']}', '${m['host']}', 22);

  String _emailSummary(Map m) {
    if (m['enabled'] != true) return tr('bridges.email.off');
    final st = (m['status'] as Map?) ?? const {};
    final addr = '${m['address'] ?? ''}';
    if (st['checked'] is int && st['reachable'] != true) {
      return '$addr · ${tr('bridges.email.unreachable')}';
    }
    return addr;
  }

  String _summary(String n, Map m) {
    final id = switch (n) {
      BridgeNetwork.meshtastic => m['node'],
      BridgeNetwork.meshcore => m['id'],
      _ => m['address'],
    };
    final name = n == BridgeNetwork.meshtastic ? m['long_name'] : m['name'];
    return [
      if (name != null) '$name',
      if (id != null) '$id',
    ].join(' · ');
  }
}

/// One network's page: this device's identity, the name shown there, and
/// the person's other nodes.
class BridgeNetworkPage extends StatefulWidget {
  const BridgeNetworkPage({super.key, required this.network, this.service});
  final String network;
  final XprsBridges? service;

  @override
  State<BridgeNetworkPage> createState() => _BridgeNetworkPageState();
}

class _BridgeNetworkPageState extends State<BridgeNetworkPage>
    with _FollowsBridges<BridgeNetworkPage> {
  @override
  XprsBridges get bridges => widget.service ?? XprsBridges.instance;

  final _name = TextEditingController();
  final _other = TextEditingController();
  bool _nameLoaded = false;

  String get _net => widget.network;

  @override
  void dispose() {
    _name.dispose();
    _other.dispose();
    super.dispose();
  }

  void _say(String text) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(text)));

  void _copy(String text) {
    Clipboard.setData(ClipboardData(text: text));
    _say(tr('bridges.copied'));
  }

  Future<void> _renew() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('bridges.renew.title')),
        content: Text(tr('bridges.renew.body')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('common.cancel'))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('bridges.renew'))),
        ],
      ),
    );
    if (ok != true) return;
    final why = await bridges.renew(_net);
    if (mounted) _say(why ?? tr('bridges.renew.done'));
  }

  Future<void> _import() async {
    final node = TextEditingController();
    final key = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('bridges.import.title')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(tr('bridges.import.body')),
            const SizedBox(height: 12),
            TextField(
              controller: node,
              decoration: InputDecoration(
                  labelText: tr('bridges.import.node'),
                  hintText: '!a1b2c3d4',
                  border: const OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: key,
              obscureText: true,
              decoration: InputDecoration(
                  labelText: tr('bridges.import.key'),
                  border: const OutlineInputBorder()),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('common.cancel'))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('bridges.import'))),
        ],
      ),
    );
    final n = node.text, k = key.text;
    node.dispose();
    key.dispose();
    if (ok != true) return;
    final why = await bridges.importMeshtastic(n, k);
    if (mounted) _say(why ?? tr('bridges.import.done'));
  }

  Widget _row(String label, String? value, {bool copy = false}) {
    if (value == null || value.isEmpty) return const SizedBox.shrink();
    return ListTile(
      dense: true,
      title: Text(label),
      subtitle: SelectableText(value),
      trailing: copy
          ? IconButton(
              icon: const Icon(Icons.copy, size: 18),
              tooltip: tr('bridges.copy'),
              onPressed: () => _copy(value),
            )
          : null,
    );
  }

  Widget _section(String title, List<Widget> children) => Card(
        margin: const EdgeInsets.fromLTRB(12, 6, 12, 6),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                child: Text(title,
                    style: Theme.of(context).textTheme.titleSmall),
              ),
              ...children,
            ],
          ),
        ),
      );

  String _date(Object? ms) {
    if (ms is! int || ms <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  List<Widget> _identity(Map m) {
    switch (_net) {
      case BridgeNetwork.meshtastic:
        return [
          _row(tr('bridges.node'), '${m['node'] ?? ''}', copy: true),
          _row(tr('bridges.xprs_id'), '${m['id'] ?? ''}', copy: true),
          _row(tr('bridges.public_key'), '${m['public_key'] ?? ''}',
              copy: true),
          _row(
              m['imported'] == true
                  ? tr('bridges.imported_at')
                  : tr('bridges.made_at'),
              _date(m['made'])),
          _keyNote(),
          _buttons(canImport: true),
        ];
      case BridgeNetwork.meshcore:
        return [
          _row(tr('bridges.xprs_id'), '${m['id'] ?? ''}', copy: true),
          _row(tr('bridges.public_key'), '${m['public_key'] ?? ''}',
              copy: true),
          _row(tr('bridges.made_at'), _date(m['made'])),
          _keyNote(),
          _buttons(canImport: false),
        ];
      default:
        final addr = '${m['address'] ?? ''}';
        return [
          _row(tr('bridges.lxmf_address'), addr, copy: true),
          _row(tr('bridges.identity'), '${m['identity'] ?? ''}', copy: true),
          _row(tr('bridges.announced_at'), _date(m['announced'])),
          if (addr.isNotEmpty)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Container(
                  color: Colors.white,
                  padding: const EdgeInsets.all(8),
                  child: QrImageView(data: addr, size: 180),
                ),
              ),
            ),
          if (addr.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(tr('bridges.lxmf_qr'),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall),
            ),
        ];
    }
  }

  Widget _keyNote() => Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        child: Row(
          children: [
            const Icon(Icons.lock_outline, size: 16),
            const SizedBox(width: 8),
            Expanded(
              child: Text(tr('bridges.key_stays'),
                  style: Theme.of(context).textTheme.bodySmall),
            ),
          ],
        ),
      );

  Widget _buttons({required bool canImport}) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
        child: Wrap(
          spacing: 8,
          children: [
            OutlinedButton.icon(
              icon: const Icon(Icons.autorenew),
              label: Text(tr('bridges.renew')),
              onPressed: _renew,
            ),
            if (canImport)
              OutlinedButton.icon(
                icon: const Icon(Icons.download_outlined),
                label: Text(tr('bridges.import')),
                onPressed: _import,
              ),
          ],
        ),
      );

  List<Widget> _profile(Map m) {
    final custom = m['custom_name'] as String?;
    if (!_nameLoaded) {
      _name.text = custom ?? '';
      _nameLoaded = true;
    }
    final followsProfile = custom == null;
    // On LXMF, what the announce carries (the core keeps the callsign last).
    final shown = switch (_net) {
      BridgeNetwork.meshtastic => m['long_name'],
      BridgeNetwork.lxmf => m['announced_name'],
      _ => m['name'],
    };
    return [
      _row(tr('bridges.name_shown'), '${shown ?? ''}'),
      if (_net == BridgeNetwork.meshtastic)
        _row(tr('bridges.short_name'), '${m['short_name'] ?? ''}'),
      SwitchListTile(
        title: Text(tr('bridges.use_profile_name')),
        subtitle: Text(tr('bridges.use_profile_name.help')),
        value: followsProfile,
        onChanged: (on) {
          if (on) {
            _name.clear();
            bridges.setCustomName(_net, null);
          } else {
            // Start from the profile's nickname, or the callsign when the
            // profile has none, so the field is never empty.
            final st = bridges.state();
            final nick = '${st['nick'] ?? ''}'.trim();
            _name.text = nick.isNotEmpty ? nick : '${st['callsign'] ?? ''}';
            bridges.setCustomName(_net, _name.text);
          }
        },
      ),
      if (!followsProfile)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: TextField(
            controller: _name,
            decoration: InputDecoration(
              labelText: tr('bridges.chosen_name'),
              helperText: tr('bridges.chosen_name.help'),
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                icon: const Icon(Icons.check),
                tooltip: tr('common.save'),
                onPressed: () => bridges.setCustomName(_net, _name.text),
              ),
            ),
            onSubmitted: (v) => bridges.setCustomName(_net, v),
          ),
        ),
    ];
  }

  List<Widget> _others(Map m) {
    final kinds = XprsBridges.otherKinds[_net] ?? const [];
    final rows = <Widget>[];
    for (final s in (m['others'] as List? ?? const [])) {
      final kind = '${s['type']}';
      final scope = '${s['scope'] ?? 'global'}';
      for (final v in (s['data'] as List? ?? const [])) {
        rows.add(ListTile(
          dense: true,
          title: SelectableText('$v'),
          subtitle: Text(kinds.length > 1
              ? '${tr('bridges.kind.$kind')} · ${tr('bridges.scope.$scope')}'
              : tr('bridges.scope.$scope')),
          trailing: IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: tr('bridges.remove'),
            onPressed: () => bridges.removeOtherNode(kind, '$v'),
          ),
        ));
      }
      if (kinds.length == 1) {
        rows.add(Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
          child: DropdownButtonFormField<String>(
            initialValue: const ['local', 'regional', 'global'].contains(scope)
                ? scope
                : 'global',
            decoration: InputDecoration(
                labelText: tr('bridges.visibility'),
                border: const OutlineInputBorder(),
                isDense: true),
            items: [
              for (final sc in const ['local', 'regional', 'global'])
                DropdownMenuItem(
                    value: sc, child: Text(tr('bridges.scope.$sc'))),
            ],
            onChanged: (sc) {
              if (sc != null) bridges.setScope(kind, sc);
            },
          ),
        ));
      }
    }
    if (rows.isEmpty) {
      rows.add(Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        child: Text(tr('bridges.others.none'),
            style: Theme.of(context).textTheme.bodySmall),
      ));
    }
    if (XprsBridges.meshes.contains(_net)) {
      rows.add(Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        child: Text(tr('bridges.others.speak'),
            style: Theme.of(context).textTheme.bodySmall),
      ));
    }
    rows.add(Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: TextField(
        controller: _other,
        decoration: InputDecoration(
          labelText: tr('bridges.others.add'),
          hintText: tr('bridges.others.hint.$_net'),
          border: const OutlineInputBorder(),
          suffixIcon: IconButton(
            icon: const Icon(Icons.add),
            tooltip: tr('bridges.others.add'),
            onPressed: () => _addOther(kinds.first),
          ),
        ),
        onSubmitted: (_) => _addOther(kinds.first),
      ),
    ));
    return rows;
  }

  Future<void> _addOther(String kind) async {
    final v = _other.text.trim();
    if (v.isEmpty) return;
    final why = await bridges.addOtherNode(_net, kind, v);
    if (!mounted) return;
    if (why != null) {
      _say(why);
    } else {
      _other.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    final st = bridges.state();
    final m = (st[_net] as Map?) ?? const {};
    return Scaffold(
      appBar: AppBar(title: Text(_netTitle(_net))),
      body: st['available'] != true
          ? Center(child: Text(tr('bridges.unavailable')))
          : ListView(
              padding: const EdgeInsets.symmetric(vertical: 6),
              children: [
                _section(tr('bridges.this_device'), _identity(m)),
                _section(tr('bridges.profile'), _profile(m)),
                if (XprsBridges.meshes.contains(_net))
                  _section(tr('bridges.carry'), [
                    SwitchListTile(
                      title: Text(tr('bridges.carry.on')),
                      subtitle: Text(tr('bridges.carry.help.$_net')),
                      value: m['carry'] == true,
                      onChanged: (on) => bridges.act(
                          {'action': 'bridges.carry', 'network': _net, 'on': on}),
                    ),
                  ]),
                _section(tr('bridges.others'), _others(m)),
              ],
            ),
    );
  }
}
