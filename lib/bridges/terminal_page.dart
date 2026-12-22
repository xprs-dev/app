// Bridges > SSH and Telnet: the terminal doors of this device, and this
// person's terminal access here and at other archives (docs/plan-ssh.md).
//
// A screen only: what it shows is XprsTerminal.state() (core), and every
// switch and field forwards one act. It redraws on its revision.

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

  final _sshPort = TextEditingController();
  final _telnetPort = TextEditingController();
  final _allow = TextEditingController();
  List<String> _hosts = const [];
  int _busy = 0;

  @override
  void initState() {
    super.initState();
    final st = _t.state();
    _sshPort.text = '${(st['ssh'] as Map)['port']}';
    _telnetPort.text = '${(st['telnet'] as Map)['port']}';
    _allow.text = (st['allow'] as List).join(', ');
    _t.revision.addListener(_redraw);
    (widget.addresses ?? XprsTerminal.localAddresses)().then((l) {
      if (mounted) setState(() => _hosts = l);
    });
  }

  @override
  void dispose() {
    _t.revision.removeListener(_redraw);
    _sshPort.dispose();
    _telnetPort.dispose();
    _allow.dispose();
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  void _say(String text) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(text)));

  Future<void> _act(Map<String, dynamic> b, {String? done}) async {
    setState(() => _busy++);
    final why = await _t.act(b);
    if (!mounted) return;
    setState(() => _busy--);
    if (why != null) {
      _say(why);
    } else if (done != null) {
      _say(done);
    }
  }

  void _copy(String text) {
    Clipboard.setData(ClipboardData(text: text));
    _say(tr('bridges.copied'));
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

  Widget _copyRow(String label, String value, {bool mono = false}) => ListTile(
        dense: true,
        title: Text(label),
        subtitle: SelectableText(value,
            style: mono ? const TextStyle(fontFamily: 'monospace') : null),
        trailing: IconButton(
          icon: const Icon(Icons.copy, size: 18),
          tooltip: tr('bridges.copy'),
          onPressed: () => _copy(value),
        ),
      );

  Widget _field(TextEditingController c, String label,
          {String? help,
          TextInputType? keyboard,
          required void Function(String) save}) =>
      Padding(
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

  Widget _door(String id, Map m, TextEditingController port,
      String Function(String host, int port) command) {
    final on = m['on'] == true;
    final open = m['open'] as int;
    final error = '${m['error'] ?? ''}';
    return _section(tr('bridges.terminal.$id'), [
      SwitchListTile(
        title: Text(tr('bridges.terminal.$id.allow')),
        subtitle: Text(tr('bridges.terminal.$id.help')),
        value: on,
        onChanged: (v) => _act({'action': 'terminal.$id', 'on': v}),
      ),
      _field(port, tr('bridges.terminal.port'),
          keyboard: TextInputType.number,
          save: (v) => _act({'action': 'terminal.$id', 'port': v},
              done: tr('bridges.terminal.saved'))),
      if (on && error.isNotEmpty)
        ListTile(
          dense: true,
          leading: Icon(Icons.error_outline,
              color: Theme.of(context).colorScheme.error),
          title: Text(tr('bridges.terminal.not_open')),
          subtitle: Text(error),
        ),
      if (open > 0)
        for (final h in _hosts)
          _copyRow(tr('bridges.terminal.connect'), command(h, open),
              mono: true),
      if (open > 0 && '${m['fingerprint'] ?? ''}'.isNotEmpty)
        _copyRow(tr('bridges.terminal.fingerprint'), '${m['fingerprint']}',
            mono: true),
    ]);
  }

  Future<void> _setUp({String archive = ''}) async {
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => TerminalAccessPage(service: _t, archive: archive)));
    if (ok == true && mounted) _say(tr('bridges.terminal.access.done'));
  }

  Future<void> _remove(String archive) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('bridges.terminal.access.remove')),
        content: Text(tr(
            'bridges.terminal.access.remove.body', {'archive': archive})),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('common.cancel'))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('bridges.remove'))),
        ],
      ),
    );
    if (ok == true) await _act({'action': 'terminal.forget', 'archive': archive});
  }

  List<Widget> _access(Map st) {
    final me = '${st['callsign']}';
    final list = (st['access'] as List).cast<Map>();
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: Text(tr('bridges.terminal.access.help'),
            style: Theme.of(context).textTheme.bodySmall),
      ),
      for (final a in list) ...[
        ListTile(
          leading: const Icon(Icons.key_outlined),
          title: Text(a['archive'] == st['device']
              ? '${a['archive']} (${tr('bridges.terminal.this_device')})'
              : '${a['archive']}'),
          subtitle: Text([
            tr('bridges.terminal.password'),
            if ((a['keys'] as int? ?? 0) > 0)
              trn('bridges.terminal.access.keys', a['keys'] as int),
            if (a['telnet'] == true) 'Telnet',
          ].join(' · ')),
          trailing: PopupMenuButton<String>(
            onSelected: (v) => switch (v) {
              'edit' => _setUp(archive: '${a['archive']}'),
              'lift' => _act(
                  {'action': 'terminal.lift', 'archive': '${a['archive']}'},
                  done: tr('bridges.terminal.access.lifted')),
              _ => _remove('${a['archive']}'),
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                  value: 'edit',
                  child: Text(tr('bridges.terminal.access.change'))),
              PopupMenuItem(
                  value: 'lift',
                  child: Text(tr('bridges.terminal.access.lift'))),
              PopupMenuItem(value: 'remove', child: Text(tr('bridges.remove'))),
            ],
          ),
        ),
        if ('${a['host'] ?? ''}'.isNotEmpty && (a['ssh_port'] as int? ?? 0) > 0)
          _copyRow(tr('bridges.terminal.connect'),
              sshCommand(me, '${a['host']}', a['ssh_port'] as int),
              mono: true),
        if (a['archive'] != st['device'] &&
            '${a['fingerprint'] ?? ''}'.isNotEmpty)
          _copyRow(tr('bridges.terminal.fingerprint'), '${a['fingerprint']}',
              mono: true),
      ],
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            icon: const Icon(Icons.add),
            label: Text(tr('bridges.terminal.access.add')),
            onPressed: me.isEmpty ? null : _setUp,
          ),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final st = _t.state();
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('bridges.net.terminal')),
        // Another archive may take a while to answer.
        bottom: _busy > 0
            ? const PreferredSize(
                preferredSize: Size.fromHeight(4),
                child: LinearProgressIndicator())
            : null,
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 6),
        children: [
          _door('ssh', st['ssh'] as Map, _sshPort,
              (h, p) => sshCommand('${st['callsign']}', h, p)),
          _door('telnet', st['telnet'] as Map, _telnetPort, telnetCommand),
          _section(tr('bridges.terminal.allow'), [
            _field(_allow, tr('bridges.terminal.allow.field'),
                help: tr('bridges.terminal.allow.help'),
                save: (v) => _act({'action': 'terminal.allow', 'callsigns': v},
                    done: tr('bridges.terminal.saved'))),
          ]),
          _section(tr('bridges.terminal.access'), _access(st)),
        ],
      ),
    );
  }
}

/// Set up or change this person's access to one archive: the password, their SSH
/// keys, and whether it may be typed over Telnet.
class TerminalAccessPage extends StatefulWidget {
  const TerminalAccessPage({super.key, required this.service, this.archive = ''});
  final XprsTerminal service;
  final String archive;

  @override
  State<TerminalAccessPage> createState() => _TerminalAccessPageState();
}

class _TerminalAccessPageState extends State<TerminalAccessPage> {
  late final _archive = TextEditingController(
      text: widget.archive.isEmpty
          ? '${widget.service.state()['device']}'
          : widget.archive);
  final _password = TextEditingController();
  final _again = TextEditingController();
  final _keys = TextEditingController();
  bool _telnet = false, _busy = false, _shown = false;
  String? _why;

  @override
  void dispose() {
    for (final c in [_archive, _password, _again, _keys]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_password.text != _again.text) {
      setState(() => _why = tr('bridges.terminal.password.differ'));
      return;
    }
    if (!TerminalKeys.passwordShaped(_password.text)) {
      setState(() => _why = tr('bridges.terminal.password.help'));
      return;
    }
    setState(() {
      _busy = true;
      _why = null;
    });
    final why = await widget.service.act({
      'action': 'terminal.enrol',
      'archive': _archive.text.trim(),
      'password': _password.text,
      'ssh_keys': _keys.text,
      'telnet': _telnet,
    });
    if (!mounted) return;
    if (why == null) return Navigator.of(context).pop(true);
    setState(() {
      _busy = false;
      _why = why;
    });
  }

  Widget _passwordField(TextEditingController c, String label) => Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: TextField(
          controller: c,
          enabled: !_busy,
          obscureText: !_shown,
          keyboardType: TextInputType.visiblePassword,
          autocorrect: false,
          enableSuggestions: false,
          maxLength: TerminalKeys.passwordMax,
          decoration: InputDecoration(
            labelText: label,
            helperText: c == _password
                ? tr('bridges.terminal.password.help')
                : null,
            helperMaxLines: 3,
            border: const OutlineInputBorder(),
            suffixIcon: IconButton(
              icon: Icon(_shown ? Icons.visibility_off : Icons.visibility),
              onPressed: () => setState(() => _shown = !_shown),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(tr('bridges.terminal.access.add'))),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
              controller: _archive,
              enabled: !_busy && widget.archive.isEmpty,
              textCapitalization: TextCapitalization.characters,
              decoration: InputDecoration(
                labelText: tr('bridges.terminal.access.archive'),
                helperText: tr('bridges.terminal.access.archive.help'),
                helperMaxLines: 3,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            _passwordField(_password, tr('bridges.terminal.password')),
            _passwordField(_again, tr('bridges.terminal.password.again')),
            TextField(
              controller: _keys,
              enabled: !_busy,
              minLines: 2,
              maxLines: 5,
              decoration: InputDecoration(
                labelText: tr('bridges.terminal.access.ssh_keys'),
                helperText: tr('bridges.terminal.access.ssh_keys.help'),
                helperMaxLines: 3,
                hintText: 'ssh-ed25519 AAAA...',
                border: const OutlineInputBorder(),
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('bridges.terminal.access.telnet')),
              subtitle: Text(tr('bridges.terminal.access.telnet.help')),
              value: _telnet,
              onChanged: _busy ? null : (v) => setState(() => _telnet = v),
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.info_outline, size: 18),
                const SizedBox(width: 8),
                Expanded(
                    child: Text(tr('bridges.terminal.access.trust'),
                        style: Theme.of(context).textTheme.bodySmall)),
              ],
            ),
            if (_why != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_why!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _busy ? null : _save,
              child: _busy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(tr('common.save')),
            ),
          ],
        ),
      );
}
