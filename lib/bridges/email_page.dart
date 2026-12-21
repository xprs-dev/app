// Bridges > E-mail: this person on e-mail (docs/plan-email.md).
//
// A screen only: what it shows is XprsBridges.state()['email'] (core
// XprsEmailBridge), and every switch and field forwards one act. It redraws
// on the bridge revision. Opening it asks the domain again, once.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xprs_core/src/services/bridges/email/xprs_email_bridge.dart';
import 'package:xprs_core/src/services/bridges/xprs_bridges.dart';

import '../services/i18n/core_i18n.dart';

class EmailBridgePage extends StatefulWidget {
  const EmailBridgePage({super.key, this.service, this.email});
  final XprsBridges? service;
  final XprsEmailBridge? email;

  @override
  State<EmailBridgePage> createState() => _EmailBridgePageState();
}

class _EmailBridgePageState extends State<EmailBridgePage> {
  XprsBridges get _bridges => widget.service ?? XprsBridges.instance;
  XprsEmailBridge get _email => widget.email ?? XprsEmailBridge.instance;

  final _domain = TextEditingController();
  final _gateway = TextEditingController();
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _email.revision.addListener(_redraw);
    _act({'action': 'email.check'}, quiet: true);
  }

  @override
  void dispose() {
    _email.revision.removeListener(_redraw);
    _domain.dispose();
    _gateway.dispose();
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  Future<void> _act(Map<String, dynamic> b, {bool quiet = false}) async {
    final why = await _bridges.act(b);
    if (!mounted || quiet || why == null || why.isEmpty) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(why)));
  }

  String _date(Object? ms) {
    if (ms is! int || ms <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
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

  Widget _status(bool ok, String text) => ListTile(
        dense: true,
        leading: Icon(ok ? Icons.check_circle : Icons.cancel,
            color: ok ? Colors.green : Theme.of(context).colorScheme.error),
        title: Text(text),
      );

  @override
  Widget build(BuildContext context) {
    final m = _email.state();
    final st = (m['status'] as Map?) ?? const {};
    if (!_loaded) {
      _domain.text = '${m['domain'] ?? ''}';
      _gateway.text = m['gateway_chosen'] == true ? '${m['gateway'] ?? ''}' : '';
      _loaded = true;
    }
    final on = m['enabled'] == true;
    final address = '${m['address'] ?? ''}';
    final sends = '${st['sends'] ?? ''}';
    final checking = m['checking'] == true;
    return Scaffold(
      appBar: AppBar(title: Text(tr('bridges.net.email'))),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 6),
        children: [
          _section(tr('bridges.net.email'), [
            SwitchListTile(
              title: Text(tr('bridges.net.email')),
              subtitle: Text(tr('bridges.email.on.help')),
              value: on,
              onChanged: (v) => _act({'action': 'email.enable', 'on': v}),
            ),
            if (address.isNotEmpty)
              ListTile(
                dense: true,
                title: Text(tr('bridges.email.address')),
                subtitle: SelectableText(address),
                trailing: IconButton(
                  icon: const Icon(Icons.copy, size: 18),
                  tooltip: tr('bridges.copy'),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: address));
                    ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(tr('bridges.copied'))));
                  },
                ),
              ),
            SwitchListTile(
              title: Text(tr('bridges.email.receive')),
              value: m['receive'] == true,
              onChanged: on
                  ? (v) => _act({'action': 'email.receive', 'on': v})
                  : null,
            ),
            SwitchListTile(
              title: Text(tr('bridges.email.send')),
              value: m['send'] == true,
              onChanged:
                  on ? (v) => _act({'action': 'email.send', 'on': v}) : null,
            ),
          ]),
          _section(tr('bridges.email.server'), [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: TextField(
                controller: _domain,
                enabled: on,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  labelText: tr('bridges.email.domain'),
                  helperText: tr('bridges.email.domain.help'),
                  helperMaxLines: 3,
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.check),
                    tooltip: tr('common.save'),
                    onPressed: () =>
                        _act({'action': 'email.domain', 'domain': _domain.text}),
                  ),
                ),
                onSubmitted: (v) =>
                    _act({'action': 'email.domain', 'domain': v}),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: TextField(
                controller: _gateway,
                enabled: on,
                textCapitalization: TextCapitalization.characters,
                decoration: InputDecoration(
                  labelText: tr('bridges.email.gateway'),
                  // Empty: the one the domain names, shown in place.
                  floatingLabelBehavior: FloatingLabelBehavior.always,
                  hintText: '${st['gateway'] ?? m['gateway'] ?? ''}',
                  helperText: tr('bridges.email.gateway.help'),
                  helperMaxLines: 3,
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.check),
                    tooltip: tr('common.save'),
                    onPressed: () => _act(
                        {'action': 'email.gateway', 'gateway': _gateway.text}),
                  ),
                ),
                onSubmitted: (v) =>
                    _act({'action': 'email.gateway', 'gateway': v}),
              ),
            ),
          ]),
          _section(tr('bridges.email.status'), [
            _status(st['reachable'] == true,
                tr(st['reachable'] == true
                    ? 'bridges.email.reachable'
                    : 'bridges.email.unreachable')),
            if (st['reachable'] == true) ...[
              _status(st['receives'] == true,
                  tr(st['receives'] == true
                      ? 'bridges.email.receives'
                      : 'bridges.email.not_receives')),
              _status(sends == 'on' || sends == 'mock',
                  tr('bridges.email.sends.${sends == 'on' || sends == 'mock' ? sends : 'off'}')),
            ],
            if ('${st['error'] ?? ''}'.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                child: Text('${st['error']}',
                    style: TextStyle(
                        color: Theme.of(context).colorScheme.error)),
              ),
            ListTile(
              dense: true,
              title: Text(tr('bridges.email.checked')),
              subtitle: Text(_date(st['checked'])),
              trailing: checking
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : TextButton(
                      onPressed:
                          on ? () => _act({'action': 'email.check'}) : null,
                      child: Text(tr('bridges.email.check')),
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(tr('bridges.email.server_note'),
                  style: Theme.of(context).textTheme.bodySmall),
            ),
          ]),
        ],
      ),
    );
  }
}
