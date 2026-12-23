import 'dart:async';

import 'package:xprs_core/src/platform/os.dart' as platform;
import '../profile/profile_keyring.dart';
import '../profile/profile_encryption.dart';
import '../profile/profile_service.dart';
import '../services/log_service.dart';
import '../connections/bluetooth/ble_service.dart';
import '../services/reticulum/rns_autostart.dart';
import 'xprs/xprs_identity_adopt.dart';
import '../wapp/background_wapp_manager.dart';
import '../wapp/bot_runner.dart';
import 'android_permissions_service.dart';
import 'permission_state.dart';
import 'preferences_service.dart';
import 'share_app_service.dart';

/// The gate between "the app has booted" and "the app may touch anything the
/// user has not consented to yet".
///
/// On Android, the OS throws its own permission dialog the moment you touch a
/// guarded API — BLE scan/advertise, GPS, a foreground-service notification.
/// The boot orchestrator runs BEFORE runApp(), so services started there fired
/// those dialogs at a user who had been told nothing, *before our own
/// permissions intro had even rendered*. Creating a profile then started the
/// same services and produced a second wave of prompts, this time after the
/// callsign screen. Both are the same bug: a service reaching for a permission
/// on its own schedule instead of ours.
///
/// So every service that can trigger a system prompt starts HERE, and only
/// once [ready] is true: after the intro, whatever the person granted there.
/// A refused permission no longer keeps the whole app down (it used to: one
/// "deny" left no Reticulum, no wapps and the intro shown forever). Each
/// service reads PermissionState and leaves out what it was not allowed.
///
/// Non-Android platforms have no runtime prompts, so the gate is always open.
class PermissionGate {
  PermissionGate._();

  static bool _started = false;

  /// True when it is safe to start the services: always on desktop, and on
  /// Android once the person has been through the intro -- whatever they
  /// granted there. Each service then takes only what it was allowed
  /// (PermissionState). Everything granted also counts, for an install that
  /// predates the stored flag.
  static Future<bool> get ready async {
    if (platform.platformName() != 'android') return true;
    final prefs = await PreferencesService.instance();
    if (prefs.onboardingComplete) return true;
    return AndroidPermissionsService.instance.allGranted();
  }

  /// Start everything that can raise an Android permission dialog. Idempotent —
  /// boot calls it when permissions are already granted (the returning user),
  /// and the intro screen calls it on completion (the new user). Whichever
  /// comes first wins; the second call is a no-op.
  static Future<void> startGatedServices() async {
    if (_started) return;
    // Encrypted profile that has not been unlocked yet: the gated services
    // would immediately open profile databases and throw. Device-key
    // profiles (the default) unlock silently right here — UI and headless
    // boot alike. Only a password-locked profile stays stopped; the unlock
    // page calls this again after the user types the password.
    final active = ProfileService.instance.activeProfile;
    if (active != null &&
        ProfileKeyring.instance.isEncryptedProfile(active.id) &&
        !ProfileKeyring.instance.isUnlocked(active.id)) {
      final silent = await ProfileEncryption.canUnlockSilently(active.id) &&
          await ProfileEncryption.tryUnlockCached(active.id);
      if (!silent) {
        LogService.instance.add(
            'permissions: profile ${active.id} locked — gated services wait');
        return;
      }
    }
    // Nothing starts before there is a profile. On a fresh device this runs
    // from the permission intro, or at boot, which come before the first
    // profile is made.
    //
    // The stores and the Reticulum identity belong to a profile and are
    // opened once (architecture.md, "Changing profile is a restart"). Started
    // here without one, they opened in the `_no_profile` folder and stayed
    // there for the whole first session: a new person's first picture could
    // not be sent, and their address changed at the next start. And wapps
    // started against a profile that does not exist turned into a crash loop
    // on a device where the wasm engine is unusable, before setup could be
    // finished.
    //
    // NOT latched: the seed gate (launcher_app.dart) calls this again as soon
    // as the first profile is there.
    if (active == null) {
      LogService.instance
          .add('permissions: no profile yet, services wait for setup to finish');
      return;
    }
    // What the person allowed decides what starts: no Bluetooth means no
    // radio (BleService and Reticulum's BLE side wait for the grant), while
    // the internet hubs, the stores and the wapps start regardless.
    await PermissionState.instance.refresh();
    final missing = PermissionState.instance.missing.value;
    LogService.instance.add(missing.isEmpty
        ? 'permissions: granted — starting gated services'
        : 'permissions: starting services without ${missing.join(", ")}');

    // THE CORE STARTS ITS OWN RADIO.
    //
    // This used to happen as a side effect of the chat wapp calling
    // hal_ble_scan_start, and the note further down said so outright:
    // "Bluetooth only exists because the chat wapp starts it". When the raw
    // BLE HAL was deleted — a wapp has no business reading a radio — that took
    // the only starter with it, and the whole mesh silently never came up:
    // RNS reported `node up mode=ble5`, the advert bus carried its traffic,
    // and MeshService.start was never reached because nothing had called
    // BleService._ensure. Measured on the bench: no beacon, no digipeat, no
    // bridge, and `mesh.running:false` with no error anywhere.
    //
    // Ref-counted and idempotent, so this coexists with every other BLE user;
    // the core simply holds the first reference for the life of the process,
    // which is what owning the transport means.
    unawaited(BleService.instance.startScan());

    // Reticulum: brings up the BLE5 interface (scan + advertise).
    startRnsAutostart();

    // And keep the air in step with this station's name: an operator setting
    // their licensed callsign (XPRS.md 6.4.1) has to re-air its signed
    // identity and rebuild the mesh table under the new name.
    xprsBindWireCallsign();

    // Background wapps: Chat scans/advertises over BLE, reads GPS, and runs
    // under a foreground-service notification.
    _started = true;
    unawaited(BackgroundWappManager.instance.startAutostart());
    // Bots that run a script of their own, one engine each.
    unawaited(BotRunner.instance.start());
    // This phone as a station, when its owner switched that on.
    unawaited(ShareAppService.instance.hostBoot());
  }
}
