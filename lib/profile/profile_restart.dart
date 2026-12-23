// Changing profile restarts XPRS (2026-12-23).
//
// The core opens a profile's stores and its Reticulum identity once, when it
// comes up. A change under it left them all on the old profile while
// everything was signed as the new one: a picture attached to a mail was
// looked for in the wrong store, and the network was told the new callsign is
// at the old profile's address. So ProfileService only writes the choice down
// (ProfileService.nextProfileId), and every flow that can change the profile
// ends here, once it is done with what else it asks.
//
// A screen (architecture.md §3): it says what happens and calls the restart.
import 'dart:async';

import 'package:flutter/material.dart';

import '../boot/app_exit.dart';
import '../services/i18n/core_i18n.dart';
import 'profile_service.dart';

/// The restart itself; a test replaces it.
@visibleForTesting
Future<void> Function() restartForProfile = restartApp;

/// Restart into the profile chosen, when one was. Nothing to do (and false)
/// when the profile in use stays.
///
/// [ask]: the person may have unsaved work open (the editor), so they are
/// asked first; without the restart the next start opens the chosen profile.
Future<bool> restartIntoNextProfile(NavigatorState navigator,
    {bool ask = false}) async {
  final service = ProfileService.instance;
  final id = service.nextProfileId;
  if (id == null || !navigator.mounted) return false;
  final next = service.profiles.where((p) => p.id == id).firstOrNull;
  if (next == null) return false;
  final who = {'name': next.displayName};
  if (ask) {
    final ok = await showDialog<bool>(
      context: navigator.context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('profile.restart.title', who)),
        content: Text(tr('profile.restart.body')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('profile.restart.later')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('profile.restart.now')),
          ),
        ],
      ),
    );
    if (ok != true || !navigator.mounted) return false;
  }
  unawaited(showDialog<void>(
    context: navigator.context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(
          children: [
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 3),
            ),
            const SizedBox(width: 20),
            Expanded(child: Text(tr('profile.restart.running', who))),
          ],
        ),
      ),
    ),
  ));
  // Drawn before the process goes, so the person sees why it does.
  await WidgetsBinding.instance.endOfFrame;
  // A profile just made is in the identity backup before the process goes:
  // the write that saving it started is not waited for there.
  try {
    await service
        .backUpIdentities()
        .timeout(const Duration(seconds: 5), onTimeout: () {});
  } catch (_) {}
  await restartForProfile();
  return true;
}
