/*
 * This app's answers to CoreHost (package:xprs_core): the few things the core
 * needs from the program it runs in, backed here by Flutter and Android.
 * The server edition wires its own; tests keep the defaults (see
 * test/flutter_test_config.dart for the ones the app's tests rely on).
 */
import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:xprs_core/src/platform/core_host.dart';
import 'package:xprs_core/src/platform/heartbeat_keep_alive.dart';
import 'package:xprs_core/src/platform/os.dart' as platform;
import 'package:xprs_core/src/services/notifications/notification.dart';

import '../services/android_permissions_service.dart';
import '../services/permission_state.dart';
import '../services/reticulum/rns_service.dart';
import '../connections/bluetooth/ble_service.dart';
import '../services/notification_service.dart';
import '../profile/station_avatar.dart' show stationPictureOf;
import 'package:xprs_core/src/services/people/people_book.dart';
import 'package:xprs_core/src/services/storage/activity_archive.dart';
import 'package:xprs_core/src/services/xprs/xprs_monitor.dart';
import 'package:xprs_core/src/services/xprs/xprs_presence.dart' show xprsNetworkOf;
import 'package:xprs_core/src/services/xprs/xprs_profiles.dart';
import '../wapp/android_foreground_service.dart';
import '../wapp/geoui/widgets/media_view.dart' show sharedMediaArchive;
import '../connections/bluetooth/ble_rns_radio.dart';
import '../services/files/file_hash.dart';
import '../services/files/open_path.dart';
import '../services/flash/flash_service.dart';
import '../services/hosted_map_io.dart';
import '../services/flash/serial/serial_android.dart';
import '../services/radio/usb_radio_android.dart';
import '../services/location_service.dart';
import '../services/reticulum/rns_session.dart';
import 'core_stores_app.dart';
import 'play_app.dart';
import 'power_app.dart';
import 'radio_app.dart';
import '../services/update_service.dart';

/// Which wapp shows a notification the core raised about a topic. The core
/// says what a notification is about (`core:nostr`); which wapp handles that
/// here is this app's decision, not the core's (architecture.md §3).
const Map<String, String> coreNotificationWapps = {
  'core:nostr': 'social',
  'core:radio': 'devices',
};

/// Which page of the app shows a core notification, for a topic handled by
/// the app itself rather than a wapp: the archiver is a core function with
/// its own page (lib/launcher/archiver_page.dart), registered as a host page
/// at boot (wapp_open.dart hostNotificationPages).
const Map<String, String> coreNotificationHostPages = {
  'core:archiver': 'host:archiver',
};

/// [n] with a core topic replaced by the host page or the
/// `wapp:<the wapp that handles it>` that shows it.
XprsNotification routeCoreNotification(XprsNotification n) {
  final page = coreNotificationHostPages[n.source];
  if (page != null) return n.withSource(page);
  final wapp = coreNotificationWapps[n.source];
  return wapp == null ? n : n.withSource('wapp:$wapp');
}

/// Called once at boot, before any core service starts.
void wireCoreHost() {
  // The feeds are written on a thread of their own (performance.md 8.60).
  ActivityArchive.offThread = true;
  // Android's foreground service ticks from native code. A desktop has no
  // such service, so it gets the same 2 s tick from a Dart timer (nothing
  // throttles one there); without it the core's heartbeat-driven work, the
  // catch-up poll above all (XPRS.md 12.10.1), ran once per launch. A browser
  // tab is throttled in the background and keeps no heartbeat.
  CoreHost.keepAlive = platform.isAndroid || platform.isWeb
      ? AndroidForegroundService.instance
      : HeartbeatKeepAlive(
          every: const Duration(seconds: 2),
          holds: AndroidForegroundService.instance);
  CoreHost.anyoneLooking = appInFront;
  CoreHost.followsBeta = () => UpdateService.instance.followsBeta;
  CoreHost.mediaArchive = sharedMediaArchive;
  // A phone on battery holds no public hub; the core asks for one when a
  // transfer or a directed wire needs the shared transport (RnsSession).
  CoreHost.requestHub = (reason, hold) =>
      RnsSession.instance.request(reason, hold: hold);
  CoreHost.notify = (n) => NotificationService.instance.show(routeCoreNotification(n));
  // A notification of somebody's words names them as a bubble does (the
  // owner's nickname, then their own, then another network's name) and
  // shows their picture. A chat on another network by its name alone; one
  // of ours with the callsign beside it, as the chat list shows it.
  NotificationService.senderOf = (c) {
    final n = PeopleBook.instance.nickFor(c) ??
        XprsProfiles.instance.nickFor(c) ??
        XprsMonitor.instance.foreignNickOf(c);
    final name = n == null || n.isEmpty
        ? null
        : xprsNetworkOf(c) != null
            ? n
            : '$n ($c)';
    return (name: name, picture: stationPictureOf(c));
  };
  CoreHost.openPreferences = SharedPreferencesStore.open;
  CoreHost.secureStore = const FlutterSecureStore(FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  ));
  CoreHost.assets = const BundleAssets();
  CoreHost.appSupportDir = () async {
    try {
      return (await getApplicationSupportDirectory()).path;
    } catch (_) {
      return null;
    }
  };
  CoreHost.hasView = () => PlatformDispatcher.instance.views.isNotEmpty;
  // The app edition: a desktop says linux/windows/macos on its device's
  // observation (XPRS.md 15.5 kind:), not server.
  CoreHost.edition = 'app';
  CoreHost.hasAllFilesAccess =
      AndroidPermissionsService.instance.hasAllFilesAccess;
  CoreHost.battery = BatteryPlusSource();
  CoreHost.pushPowerTier = pushPowerTierToNative;
  observeLifecycleForPower();
  // Bluetooth only once the person allowed it (PermissionState); a grant
  // later in the run brings the radio and Reticulum's BLE side up at once.
  CoreHost.radioAllowed = () => PermissionState.instance.bluetooth.value;
  PermissionState.instance.bluetooth.addListener(() {
    if (!PermissionState.instance.bluetooth.value) return;
    unawaited(BleService.instance.radioGranted());
    unawaited(RnsService.instance.radioGranted());
  });
  CoreHost.radio = const AppAdvertRadio();
  CoreHost.newBle5RnsRadio = Ble5ChunkedRnsRadio.new;
  CoreHost.newGattRnsRadio = BleServiceRnsRadio.new;
  CoreHost.openFile = openFileWithSystem;
  CoreHost.play = playMedia;
  CoreHost.openFolder = openFolderOnDisk;
  // A collection's files are hashed by Android, in the phone's crypto
  // instructions (FileHashBridge.kt); elsewhere the core hashes them.
  if (platform.isAndroid) CoreHost.hashFiles = hashFilesOnPlatform;
  CoreHost.locationFix = LocationService.instance.fixForPeer;
  CoreHost.perfSources['flash'] = FlashService.instance.drainStats;
  // The map's tiles: kept, drawn, read from an archiver (hosted_map_io.dart).
  CoreHost.perfSources['map-tiles'] = HostedMap.instance.drainStats;
  CoreHost.usbSerial = const AndroidUsbSerialHost();
  if (platform.isAndroid) CoreHost.usbRadio = AndroidUsbRadioHost();
}
