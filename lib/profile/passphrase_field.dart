// Choosing the passphrase of the identity backup. The file holds private keys
// and lies where other apps can copy it, so whoever has it can guess without
// limit: only a strong passphrase is taken (strongPassword, core).
import 'package:flutter/material.dart';
import 'package:xprs_core/src/util/strong_password.dart';

import '../services/i18n/core_i18n.dart';

/// May [typed] be kept, where [before] is the one in use? One in use is not
/// refused for being typed again unchanged.
bool passphraseTaken(String typed, {String before = ''}) =>
    typed.isEmpty || typed == before || strongPassword(typed);

class PassphraseField extends StatefulWidget {
  const PassphraseField(
      {super.key,
      required this.controller,
      required this.hint,
      this.before = '',
      this.autofocus = false});
  final TextEditingController controller;
  final String hint, before;
  final bool autofocus;

  @override
  State<PassphraseField> createState() => _PassphraseFieldState();
}

class _PassphraseFieldState extends State<PassphraseField> {
  bool _shown = false;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: widget.controller,
        builder: (context, v, _) => TextField(
          controller: widget.controller,
          autofocus: widget.autofocus,
          obscureText: !_shown,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            hintText: widget.hint,
            helperText: passphraseTaken(v.text, before: widget.before)
                ? tr('profile.backup.passphrase.rule')
                : null,
            errorText: passphraseTaken(v.text, before: widget.before)
                ? null
                : tr('profile.backup.passphrase.rule'),
            helperMaxLines: 4,
            errorMaxLines: 4,
            border: const OutlineInputBorder(),
            suffixIcon: IconButton(
              icon: Icon(_shown ? Icons.visibility_off : Icons.visibility),
              onPressed: () => setState(() => _shown = !_shown),
            ),
          ),
        ),
      );
}
