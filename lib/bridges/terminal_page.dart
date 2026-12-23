// Bridges > SSH (docs/plan-ssh.md). Two things, apart from each other:
//
//   Your account   how the person (X1) logs in from any computer: the command,
//                  and that the password is their private key. Nothing to set up
//   This device    the machine (X3) takes logins itself: one switch, the
//                  rest under Advanced
//
// A screen only: what it shows is XprsTerminal.state() (core), and the switch
// and the fields forward one act. It redraws on its revision.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xprs_core/src/services/bridges/terminal/xprs_terminal.dart';
import 'package:xprs_core/src/profile/profile_service.dart';

import '../services/i18n/core_i18n.dart';

class TerminalBridgePage extends StatefulWidget {
  const TerminalBridgePage(
      {super.key, this.service, this.addresses, this.nsec});
  final XprsTerminal? service;

  /// Where this device is on the local network; injectable for tests.
  final Future<List<String>> Function()? addresses;

  /// The key of the person; injectable for tests.
  final String Function()? nsec;

  @override
  State<TerminalBridgePage> createState() => _TerminalBridgePageState();
}

class _TerminalBridgePageState extends State<TerminalBridgePage> {
  XprsTerminal get _t => widget.service ?? XprsTerminal.instance;

  final _sshPort = TextEditingController();
  final _allow = TextEditingController();
  List<String> _hosts = const [];
  int _busy = 0;

  @override
  void initState() {
    super.initState();
    final st = _t.state();
    _sshPort.text = '${(st['ssh'] as Map)['port']}';
    _allow.text = (st['allow'] as List).join(', ');
    _t.revision.addListener(_redraw);
    (widget.addresses ?? XprsTerminal.localAddresses)().then((l) {
      if (mounted) setState(() => _hosts = l);
    });
  }

  @override
  void dispose() {
    _t.revision.removeListener(_redraw);
    for (final c in [_sshPort, _allow]) {
      c.dispose();
    }
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  void _say(String text) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(text)));

  Future<bool> _act(Map<String, dynamic> b, {String? done}) async {
    setState(() => _busy++);
    final why = await _t.act(b);
    if (!mounted) return why == null;
    setState(() => _busy--);
    if (why != null) {
      _say(why);
    } else if (done != null) {
      _say(done);
    }
    return why == null;
  }

  void _copy(String text) {
    Clipboard.setData(ClipboardData(text: text));
    _say(tr('bridges.copied'));
  }

  // ---- the parts ----

  Widget _header(IconData icon, String title, String call) {
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Row(children: [
        Icon(icon, size: 20, color: t.colorScheme.primary),
        const SizedBox(width: 10),
        Text(title,
            style: t.textTheme.titleMedium
                ?.copyWith(color: t.colorScheme.primary)),
        const Spacer(),
        Text(call, style: t.textTheme.labelLarge),
      ]),
    );
  }

  /// What to type on a computer, the one thing to take from this page.
  Widget _command(String label, List<String> values) {
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: t.textTheme.bodySmall),
        for (final value in values)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Material(
              color: t.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(10),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => _copy(value),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  child: Row(children: [
                    Expanded(
                        child: Text(value,
                            style: t.textTheme.bodyMedium
                                ?.copyWith(fontFamily: 'monospace'))),
                    const SizedBox(width: 8),
                    Icon(Icons.copy,
                        size: 18, semanticLabel: tr('bridges.copy')),
                  ]),
                ),
              ),
            ),
          ),
      ]),
    );
  }

  Widget _note(String text, {IconData? icon, bool bad = false}) {
    final t = Theme.of(context);
    final color = bad ? t.colorScheme.error : t.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (icon != null) ...[
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
        ],
        Expanded(
            child: Text(text,
                style: t.textTheme.bodySmall?.copyWith(color: color))),
      ]),
    );
  }

  // ---- the person ----

  void _copyKey(String nsec) {
    Clipboard.setData(ClipboardData(text: nsec));
    _say(tr('bridges.terminal.me.copied'));
  }

  List<Widget> _account(Map st) {
    final call = '${st['callsign']}';
    final nsec = (widget.nsec ??
        () => ProfileService.instance.activeProfile?.nsec ?? '')();
    return [
      _header(Icons.person_outline, tr('bridges.terminal.me'), call),
      const SizedBox(height: 8),
      _command(tr('bridges.terminal.me.connect'),
          [XprsTerminal.sshCommand(call, '${st['host']}', 22)]),
      _note(tr('bridges.terminal.me.key'), icon: Icons.key_outlined),
      // A locked profile has no key to give.
      if (nsec.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => _copyKey(nsec),
              child: Text(tr('bridges.terminal.me.copy')),
            ),
          ),
        ),
    ];
  }

  // ---- the machine ----

  Widget _field(TextEditingController c, String label,
          {String? help,
          TextInputType? keyboard,
          required Map<String, dynamic> Function(String) act}) {
    void save(String v) =>
        unawaited(_act(act(v), done: tr('bridges.terminal.saved')));
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: TextField(
        controller: c,
        keyboardType: keyboard,
        decoration: InputDecoration(
          labelText: label,
          helperText: help,
          helperMaxLines: 3,
          border: const OutlineInputBorder(),
          suffixIcon: IconButton(
            icon: const Icon(Icons.check),
            tooltip: tr('common.save'),
            onPressed: () => save(c.text),
          ),
        ),
        onSubmitted: save,
      ),
    );
  }

  List<Widget> _machine(Map st) {
    final ssh = st['ssh'] as Map;
    final device = '${st['device']}', call = '${st['callsign']}';
    final open = ssh['open'] as int;
    String error(Map m) => m['on'] == true ? '${m['error'] ?? ''}' : '';
    return [
      _header(Icons.devices, tr('bridges.terminal.device'), device),
      SwitchListTile(
        title: Text(tr('bridges.terminal.device.allow')),
        subtitle:
            Text(tr('bridges.terminal.device.help', {'device': device})),
        value: ssh['on'] == true,
        onChanged: _busy > 0
            ? null
            : (v) => _act({'action': 'terminal.ssh', 'on': v}),
      ),
      if (error(ssh).isNotEmpty)
        _note('${tr('bridges.terminal.not_open')}: ${error(ssh)}',
            icon: Icons.error_outline, bad: true),
      if (open > 0 && _hosts.isNotEmpty)
        _command(tr('bridges.terminal.me.connect'),
            [for (final h in _hosts) XprsTerminal.sshCommand(call, h, open)]),
      ExpansionTile(
        title: Text(tr('bridges.terminal.advanced')),
        shape: const Border(),
        children: [
          _field(_allow, tr('bridges.terminal.allow'),
              help: tr('bridges.terminal.allow.help'),
              act: (v) => {'action': 'terminal.allow', 'callsigns': v}),
          _field(_sshPort, tr('bridges.terminal.port'),
              keyboard: TextInputType.number,
              act: (v) => {'action': 'terminal.ssh', 'port': v}),
          if (open > 0 && '${ssh['fingerprint'] ?? ''}'.isNotEmpty)
            _command(tr('bridges.terminal.fingerprint'),
                ['${ssh['fingerprint']}']),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final st = _t.state();
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('bridges.net.terminal')),
        bottom: _busy > 0
            ? const PreferredSize(
                preferredSize: Size.fromHeight(4),
                child: LinearProgressIndicator())
            : null,
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              ..._account(st),
              const Divider(height: 33),
              ..._machine(st),
            ],
          ),
        ),
      ),
    );
  }
}
