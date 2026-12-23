// Deleting a profile from this device (2026-12-07; asked for in #GLOBAL).
//
// A screen (architecture.md §3): it asks, and the core's
// ProfileService.deleteForever does the deleting. The rule it keeps: there is
// always a profile left. The only one is REPLACED: the new one is made first
// (the usual welcome page), then the old one goes. The launcher follows the
// change through ProfileService's own notifiers; nothing here waits on a clock.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'iwi_profile.dart';
import 'profile_restart.dart';
import 'profile_service.dart';
import 'welcome_page.dart';
import '../services/i18n/core_i18n.dart';

/// Ask, then delete [p]. Returns true when it was deleted.
Future<bool> deleteProfileFlow(BuildContext context, IwiProfile p) async {
  // Held before anything is pushed: making a profile rebuilds the launcher
  // under a new key, and the context of the page that asked goes with it.
  final navigator = Navigator.of(context);
  final service = ProfileService.instance;

  if (service.profiles.length < 2) {
    final make = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('profile.delete.only.title')),
        content: Text(tr('profile.delete.only.body')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('common.cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('profile.delete.only.make')),
          ),
        ],
      ),
    );
    if (make != true) return false;
    await navigator.push(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => WelcomePage(
        canCancel: true,
        onComplete: () {
          if (navigator.canPop()) navigator.pop();
        },
      ),
    ));
    // Backed out of the welcome page: nothing changes.
    if (service.profiles.length < 2) return false;
  }

  if (!navigator.mounted) return false;
  final sure = await showDialog<bool>(
    context: navigator.context,
    builder: (_) => _ConfirmDelete(profile: p),
  );
  if (sure != true) {
    // The one made above to replace it stays, and is opened.
    await restartIntoNextProfile(navigator);
    return false;
  }
  await service.deleteForever(p.id);
  await restartIntoNextProfile(navigator);
  return true;
}

class _ConfirmDelete extends StatefulWidget {
  final IwiProfile profile;
  const _ConfirmDelete({required this.profile});

  @override
  State<_ConfirmDelete> createState() => _ConfirmDeleteState();
}

class _ConfirmDeleteState extends State<_ConfirmDelete> {
  final _typed = TextEditingController();
  bool _copied = false;

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  bool get _matches =>
      _typed.text.trim().toUpperCase() ==
      widget.profile.wireCallsign.toUpperCase();

  @override
  Widget build(BuildContext context) {
    final p = widget.profile;
    final cs = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(tr('profile.delete.title', {'callsign': p.wireCallsign})),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(tr('profile.delete.body')),
            const SizedBox(height: 12),
            if (p.nsec.isNotEmpty)
              OutlinedButton.icon(
                icon: Icon(_copied ? Icons.check : Icons.key_outlined,
                    size: 18),
                label: Text(tr(_copied
                    ? 'profile.delete.copied'
                    : 'profile.nsec.copy')),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: p.nsec));
                  if (mounted) setState(() => _copied = true);
                },
              ),
            const SizedBox(height: 12),
            Text(tr('profile.delete.type', {'callsign': p.wireCallsign}),
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            TextField(
              controller: _typed,
              autocorrect: false,
              textCapitalization: TextCapitalization.characters,
              decoration: InputDecoration(hintText: p.wireCallsign),
              onChanged: (_) => setState(() {}),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(tr('common.cancel')),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
              backgroundColor: cs.error, foregroundColor: cs.onError),
          onPressed: _matches ? () => Navigator.pop(context, true) : null,
          child: Text(tr('profile.delete.confirm')),
        ),
      ],
    );
  }
}
