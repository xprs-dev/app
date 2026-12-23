// Bridges > SSH (docs/plan-ssh.md). Two things, apart from each other:
//
//   Your account   the person (X1) logs in from any computer: one switch and
//                  one password. Where the locked key goes is the core's
//                  business (XprsTerminal.sync: the archives they named)
//   This device    the machine (X3) takes logins itself: one switch, the
//                  rest under Advanced
//
// A screen only: what it shows is XprsTerminal.state() (core), and every
// switch and field forwards one act. It redraws on its revision.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xprs_core/src/services/bridges/terminal/xprs_terminal.dart';
import 'package:xprs_core/src/services/terminal/terminal_keys.dart';

import '../services/i18n/core_i18n.dart';

/// The command that reaches a door: what a person types on their computer.
String sshCommand(String call, String host, int port) =>
    'ssh ${port == 22 ? '' : '-p $port '}${call.toLowerCase()}@$host';
String telnetCommand(String host, int port) => 'telnet $host $port';

class TerminalBridgePage extends StatefulWidget {
  const TerminalBridgePage({super.key, this.service, this.addresses});
  final XprsTerminal? service;

  /// Where this device is on the local network; injectable for tests.
  final Future<List<String>> Function()? addresses;

  @override
  State<TerminalBridgePage> createState() => _TerminalBridgePageState();
}

class _TerminalBridgePageState extends State<TerminalBridgePage> {
  XprsTerminal get _t => widget.service ?? XprsTerminal.instance;

  final _password = TextEditingController();
  final _sshPort = TextEditingController();
  final _telnetPort = TextEditingController();
  final _allow = TextEditingController();
  List<String> _hosts = const [];
  int _busy = 0;

  /// The password is being typed: switched on, or changed.
  bool _typing = false, _shown = false;
  String? _fault;

  @override
  void initState() {
    super.initState();
    final st = _t.state();
    _sshPort.text = '${(st['ssh'] as Map)['port']}';
    _telnetPort.text = '${(st['telnet'] as Map)['port']}';
    _allow.text = (st['allow'] as List).join(', ');
    _t.revision.addListener(_redraw);
    unawaited(_t.sync());
    (widget.addresses ?? XprsTerminal.localAddresses)().then((l) {
      if (mounted) setState(() => _hosts = l);
    });
  }

  @override
  void dispose() {
    _t.revision.removeListener(_redraw);
    for (final c in [_password, _sshPort, _telnetPort, _allow]) {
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

  void _switchMe(bool on) {
    if (on) return setState(() => _typing = true);
    _stopTyping();
    unawaited(_act({'action': 'terminal.me', 'on': false}));
  }

  void _stopTyping() => setState(() {
        _typing = _shown = false;
        _fault = null;
        _password.clear();
      });

  Future<void> _savePassword() async {
    if (_busy > 0) return;
    if (!TerminalKeys.passwordShaped(_password.text)) {
      return setState(() => _fault = tr('bridges.terminal.password.help'));
    }
    final ok = await _act({
      'action': 'terminal.me',
      'on': true,
      'password': _password.text,
    });
    if (ok && mounted) _stopTyping();
  }

  Widget _passwordForm() => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          TextField(
            controller: _password,
            autofocus: true,
            enabled: _busy == 0,
            obscureText: !_shown,
            keyboardType: TextInputType.visiblePassword,
            autocorrect: false,
            enableSuggestions: false,
            inputFormatters: [
              LengthLimitingTextInputFormatter(TerminalKeys.passwordMax)
            ],
            decoration: InputDecoration(
              labelText: tr('bridges.terminal.password.new'),
              helperText: tr('bridges.terminal.password.help'),
              helperMaxLines: 3,
              errorText: _fault,
              errorMaxLines: 3,
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                icon: Icon(_shown ? Icons.visibility_off : Icons.visibility),
                onPressed: () => setState(() => _shown = !_shown),
              ),
            ),
            onChanged: (_) {
              if (_fault != null) setState(() => _fault = null);
            },
            onSubmitted: (_) => _savePassword(),
          ),
          const SizedBox(height: 8),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            TextButton(
                onPressed: _busy > 0 ? null : _stopTyping,
                child: Text(tr('common.cancel'))),
            const SizedBox(width: 8),
            FilledButton(
                onPressed: _busy > 0 ? null : _savePassword,
                child: Text(tr('common.save'))),
          ]),
        ]),
      );

  List<Widget> _account(Map st) {
    final me = st['me'] as Map;
    final call = '${st['callsign']}';
    final on = me['on'] == true;
    final has = (me['archives'] as List).join(', ');
    final waiting = (me['waiting'] as List).join(', ');
    return [
      _header(Icons.person_outline, tr('bridges.terminal.me'), call),
      SwitchListTile(
        title: Text(tr('bridges.terminal.me.allow')),
        subtitle: Text(tr('bridges.terminal.me.help', {'callsign': call})),
        value: on || _typing,
        onChanged: call.isEmpty || _busy > 0 ? null : _switchMe,
      ),
      if (_typing)
        _passwordForm()
      else if (on) ...[
        if (me['ready'] == true) ...[
          _command(tr('bridges.terminal.me.connect'),
              [sshCommand(call, '${me['host']}', 22)]),
          _note(tr('bridges.terminal.me.kept', {'archive': has}),
              icon: Icons.lock_outline),
        ] else if (me['working'] == true)
          _note(tr('bridges.terminal.me.working'), icon: Icons.sync)
        else if (waiting.isNotEmpty)
          _note(tr('bridges.terminal.me.waiting', {'archive': waiting}),
              icon: Icons.schedule)
        else
          _note(tr('bridges.terminal.me.refused'),
              icon: Icons.error_outline, bad: true),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed:
                  _busy > 0 ? null : () => setState(() => _typing = true),
              child: Text(tr('bridges.terminal.password.change')),
            ),
          ),
        ),
      ] else if (has.isNotEmpty)
        _note(tr('bridges.terminal.me.remove', {'archive': has}),
            icon: Icons.schedule),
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
    final ssh = st['ssh'] as Map, telnet = st['telnet'] as Map;
    final device = '${st['device']}', call = '${st['callsign']}';
    final open = ssh['open'] as int, telnetOpen = telnet['open'] as int;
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
      if (open > 0 && (st['me'] as Map)['on'] != true)
        _note(tr('bridges.terminal.device.password'), icon: Icons.info_outline)
      else if (open > 0 && _hosts.isNotEmpty)
        _command(tr('bridges.terminal.me.connect'),
            [for (final h in _hosts) sshCommand(call, h, open)]),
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
          SwitchListTile(
            title: Text(tr('bridges.terminal.telnet.allow')),
            subtitle: Text(tr('bridges.terminal.telnet.help')),
            value: telnet['on'] == true,
            onChanged: _busy > 0
                ? null
                : (v) => _act({'action': 'terminal.telnet', 'on': v}),
          ),
          if (telnet['on'] == true)
            _field(_telnetPort, tr('bridges.terminal.telnet.port'),
                keyboard: TextInputType.number,
                act: (v) => {'action': 'terminal.telnet', 'port': v}),
          if (error(telnet).isNotEmpty)
            _note('${tr('bridges.terminal.not_open')}: ${error(telnet)}',
                icon: Icons.error_outline, bad: true),
          if (telnetOpen > 0 && _hosts.isNotEmpty)
            _command(tr('bridges.terminal.me.connect'),
                [for (final h in _hosts) telnetCommand(h, telnetOpen)]),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final st = _t.state();
    final me = st['me'] as Map;
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('bridges.net.terminal')),
        actions: [
          if (me['ready'] == true)
            PopupMenuButton<void>(
              itemBuilder: (_) => [
                PopupMenuItem(
                  onTap: () => _act({'action': 'terminal.lift'},
                      done: tr('bridges.terminal.lifted')),
                  child: Text(tr('bridges.terminal.lift')),
                ),
              ],
            ),
        ],
        // An archive may take a while to answer.
        bottom: _busy > 0 || (me['working'] == true && me['on'] == true)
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
