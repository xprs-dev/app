// Bridges > SSH > Set password (docs/plan-ssh.md): choose the password that
// logs in at xprs.chat. Five words are proposed, drawn at random; the person
// may type one of their own instead. It is visible while it is chosen: it has
// to be written down, and it is shown nowhere afterwards.
//
// A screen only: what may be chosen is TerminalPasswords' rule, asked with
// [fault], and [save] hands the password to the core.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xprs_core/src/services/terminal/login_words.dart';
import 'package:xprs_core/src/services/terminal/terminal_passwords.dart';

import '../services/i18n/core_i18n.dart';

/// True when a password was set.
Future<bool> chooseLoginPassword(
  BuildContext context, {
  required PasswordFault? Function(String password) fault,
  required Future<String?> Function(String password) save,
}) async =>
    await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _LoginPassword(fault: fault, save: save)) ??
    false;

class _LoginPassword extends StatefulWidget {
  const _LoginPassword({required this.fault, required this.save});
  final PasswordFault? Function(String password) fault;
  final Future<String?> Function(String password) save;

  @override
  State<_LoginPassword> createState() => _LoginPasswordState();
}

class _LoginPasswordState extends State<_LoginPassword> {
  final _text = TextEditingController(text: LoginWords.draw());
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final why = widget.fault(_text.text);
    if (why != null) {
      return setState(() => _error = tr('bridges.terminal.pw.${why.name}'));
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final no = await widget.save(_text.text);
    if (!mounted) return;
    if (no == null) return Navigator.of(context).pop(true);
    setState(() {
      _busy = false;
      _error = tr('bridges.terminal.pw.$no');
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return AlertDialog(
      scrollable: true,
      title: Text(tr('bridges.terminal.pw.set')),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(tr('bridges.terminal.pw.help')),
            const SizedBox(height: 16),
            TextField(
              controller: _text,
              enabled: !_busy,
              minLines: 1,
              maxLines: 3,
              autocorrect: false,
              enableSuggestions: false,
              textCapitalization: TextCapitalization.none,
              // One line of text, shown on several where it is long.
              inputFormatters: [
                FilteringTextInputFormatter.deny(RegExp(r'[\r\n]'))
              ],
              style: t.textTheme.titleMedium?.copyWith(fontFamily: 'monospace'),
              decoration: InputDecoration(
                labelText: tr('bridges.terminal.pw'),
                helperText: tr('bridges.terminal.pw.rule'),
                helperMaxLines: 6,
                errorText: _error,
                errorMaxLines: 3,
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (_) => _save(),
            ),
            const SizedBox(height: 8),
            Wrap(spacing: 8, children: [
              TextButton.icon(
                onPressed: _busy
                    ? null
                    : () => setState(() {
                          _text.text = LoginWords.draw();
                          _error = null;
                        }),
                icon: const Icon(Icons.refresh),
                label: Text(tr('bridges.terminal.pw.other')),
              ),
              TextButton.icon(
                onPressed: _busy
                    ? null
                    : () =>
                        Clipboard.setData(ClipboardData(text: _text.text)),
                icon: const Icon(Icons.copy),
                label: Text(tr('common.copy')),
              ),
            ]),
            if (_busy) const LinearProgressIndicator(),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(false),
            child: Text(tr('common.cancel'))),
        FilledButton(
            onPressed: _busy ? null : _save, child: Text(tr('common.save'))),
      ],
    );
  }
}
