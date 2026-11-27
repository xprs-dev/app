import 'dart:async';

import 'package:flutter/material.dart';

/// A text setting with no Save button: what is typed is kept.
///
/// [onSave] gets the trimmed text once typing pauses ([pause]), when the
/// field loses focus, on Enter, and when the field goes away with a change
/// still unwritten. It is only called when the text differs from what was
/// last saved, and never while [validate] returns a reason (shown under the
/// field instead).
///
/// [whileTyping] false waits for focus loss, Enter or leaving: for a value
/// whose save has a side effect a half-typed one must not cause (a folder
/// that gets created).
class AutoSaveField extends StatefulWidget {
  final String initial;
  final FutureOr<void> Function(String value) onSave;
  final String? Function(String value)? validate;
  final bool whileTyping;
  final Duration pause;
  final InputDecoration decoration;
  final TextStyle? style;
  final TextInputType? keyboardType;
  final bool autocorrect;

  const AutoSaveField({
    super.key,
    required this.initial,
    required this.onSave,
    this.validate,
    this.whileTyping = true,
    this.pause = const Duration(milliseconds: 1000),
    this.decoration = const InputDecoration(),
    this.style,
    this.keyboardType,
    this.autocorrect = true,
  });

  @override
  State<AutoSaveField> createState() => _AutoSaveFieldState();
}

class _AutoSaveFieldState extends State<AutoSaveField> {
  late final TextEditingController _c =
      TextEditingController(text: widget.initial);
  final FocusNode _focus = FocusNode();
  late String _saved = widget.initial.trim();
  Timer? _pauseDue;
  String? _error;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _save();
    });
  }

  @override
  void didUpdateWidget(AutoSaveField old) {
    super.didUpdateWidget(old);
    // The value changed elsewhere (a reset): show it unless being edited.
    if (widget.initial != old.initial && !_focus.hasFocus) {
      _c.text = widget.initial;
      _saved = widget.initial.trim();
    }
  }

  void _changed(String v) {
    final why = widget.validate?.call(v.trim());
    if (why != _error) setState(() => _error = why);
    _pauseDue?.cancel();
    if (widget.whileTyping) _pauseDue = Timer(widget.pause, _save);
  }

  void _save() {
    _pauseDue?.cancel();
    _pauseDue = null;
    final v = _c.text.trim();
    if (v == _saved) return;
    final why = widget.validate?.call(v);
    if (why != null) {
      if (!_closing && mounted && why != _error) setState(() => _error = why);
      return;
    }
    _saved = v;
    widget.onSave(v);
  }

  @override
  void dispose() {
    _closing = true;
    _save();
    _focus.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
        controller: _c,
        focusNode: _focus,
        style: widget.style,
        keyboardType: widget.keyboardType,
        autocorrect: widget.autocorrect,
        decoration: widget.decoration.copyWith(errorText: _error),
        onChanged: _changed,
        onSubmitted: (_) => _save(),
      );
}
