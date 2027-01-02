# xprs (iwi/) reusable components

Shared, Flutter-free components moved to the `core` sibling repo
(`xprs-dev/core`, package `xprs_core`); its own `docs/reusable.md` lists them.
Check there first; code that both the app and the server need belongs there.

**Packets:** build with `XprsPacket.of({...})`, read with `XprsPacket.parse`
(core `docs/reusable.md`); never glue or split a wire here. Wapps get
`"packet"` (`toJson()`) on every row and hand the JSON form back to
`hal_xprs_send`; `tool/arch_guard.dart` (`one-packet-codec`) refuses the rest.

Catalog of reusable libraries inside the xprs Flutter launcher (`iwi/`).
Each entry should describe what the component does, where it lives, and the
non-obvious constraints a future caller needs to know.

> The wider xprs repo has its own `../docs/reusable.md` covering the
> parent app's components. This file is scoped to `iwi/lib/` only.

> **Prefer the wapp layer to the core engine.** Updating a wapp is cheap — it
> ships as a small `.wapp` through the Wapp Store with no reinstall. Updating the
> core engine means a **whole new APK** the user must download and install (a signed
> Android update, versionCode bump, slow rollout). So new functionality belongs in a
> **wapp** unless it genuinely cannot: a new transport, a HAL primitive, or a
> cross-cutting host service that many wapps share. The services catalogued below
> exist precisely so a wapp can reuse them instead of forcing a change into the
> engine — reach for one of these (or add a *generic* one) before growing the core.
> App-specific logic (APRS/Chat conventions, social rules) never goes in `lib/`; it
> lives in the wapp's C + GeoUI. When in doubt, the change goes in the wapp.

---

## Storage

### ProfileStorage — filesystem abstraction

**Files:**
- `lib/services/profile_storage.dart` — `ProfileStorage` (abstract),
  `StorageEntry`, `FilesystemProfileStorage`, `ScopedProfileStorage`
- `lib/services/storage_paths.dart` — helpers that hand back ready-to-use
  storages: `xprsRootStorage()`, `installedAppsStorage()`,
  `wappsDataStorage(prefs)`, `wappDataStorageFor(prefs, wappId)`,
  `wappPackageStorage(absPath)`

**What it is.** Every filesystem operation in xprs (iwi) goes through
`ProfileStorage`. No `dart:io` `File` / `Directory` calls anywhere else in
`lib/` — that rule is enforced by code review and the analyser will catch
slips because the storage call sites do not import `dart:io`. The pillar
exists so that the backing store can be swapped for an encrypted zx
store (encrypted profiles), a browser IndexedDB tree (web build), or a
plain filesystem (today's desktop) without touching call sites.

**API surface** (mirrors the parent repo's
`lib/services/profile_storage.dart` so a shared package can be extracted
later with a single import change):

- Async file ops: `readString`, `readBytes`, `writeString`, `writeBytes`,
  `appendString`, `exists`, `delete`, `copyFromExternal`, `copyToExternal`
- Async directory ops: `listDirectory`, `createDirectory`,
  `directoryExists`, `deleteDirectory`
- JSON convenience: `readJson`, `writeJson`
- **Sync variants for WASM HAL callbacks**: `readBytesSync`,
  `writeStringSync`, `writeBytesSync`, `existsSync`. These exist only
  because WASM imports run synchronously and Dart `Future`s cannot be
  awaited from inside them. `FilesystemProfileStorage` implements them
  with `dart:io` sync methods. **Non-sync backends** (encrypted zx store,
  browser IndexedDB) **must throw** `UnsupportedError` for these — and
  callers must fall back to a message-based async API in that case.

**Storage layout under the user home:**

```
~/.local/share/xprs/
  apps/<wapp-id>/    extracted .wapp packages (installed wapps)
  wapps/<wapp-id>/   per-wapp runtime data (kv.json, future hal_file_*)
```

The previous "iwi" codename left data under `~/.local/share/iwi/`. There
is no auto-migration; copy manually if needed.

**How wapps use it.**

- `WappEngine.setStorage(ProfileStorage)` — call before `load()`. The
  engine persists KV via the storage's sync variants from inside HAL
  callbacks.
- `wappPackageStorage(wappDir)` — wrap any wapp package directory
  (built-in `wapps/archive/<name>/` or installed) and use it to read
  `manifest.json`, `app.wasm`, `screens/*.ui.json`, and `media/*`.
- `wappDataStorageFor(prefs, wappName)` — per-wapp scoped storage for
  KV + future `hal_file_*` writes.

**Open question — `hal_file_*` (currently stubbed in `wapp_engine.dart`).**
The HAL declares synchronous `hal_file_open/read/write/close`. On
`FilesystemProfileStorage` this could be implemented with the sync
variants, but that locks `hal_file_*` to native filesystem backends. The
alternative is to redesign `hal_file_*` to be async with polling
(matching `hal_http_*`), which works on every backend but requires
updating `apps/hal/xprs_wasm_hal.h` and any wapp that touches files.
This decision is deferred until a real wapp needs file I/O on encrypted
or browser backends.

**Don't forget:**
- Use `ScopedProfileStorage(inner, 'subpath')` when a subsystem only
  needs a sub-tree — it auto-prefixes every operation and keeps call
  sites unaware of the absolute layout.
- For arbitrary external absolute paths (a user-typed source directory,
  for example) wrap the directory in a transient
  `FilesystemProfileStorage(absDir)` and use the basename as the
  relative path. Don't drop back to raw `File`.
- For tools like `unzip` that need a real on-disk path, use
  `storage.getAbsolutePath(rel)` to extract one — this works today
  because `installedAppsStorage()` is filesystem-backed. When an
  encrypted/IndexedDB backend lands the install flow will need to
  unzip into a temp dir then `copyFromExternal` each entry.

### A KV store written behind — `KvWriteBehind`

**File:** core `lib/src/storage/kv_write_behind.dart`.

For a zx KV store written once per event (a heard packet, a delivered
message): wrap it, and writes stay in memory until one commit two seconds
after the first of the burst. `getString` and `entries()` read through what
is not committed yet; a write of the value already held writes nothing;
call `flush()` in the owner's `close()`. Every commit is a generation on the
caller's isolate (performance.md 8.44), so this replaces each bare
`kv.putString` on a hot path. Only for bookkeeping a later event rebuilds
(file permissions, hand-over notes): custody still commits before returning.
Used by `XprsFileAcl` and `XprsOutbox`.

### Timing the steps of a callback — `PerfLaps`

**File:** core `lib/src/services/perf_laps.dart`.

When the stall watch names a timer or a callback but not what ran inside
it: `final laps = PerfLaps('Mesh/beacon');`, `laps.lap('step')` after each
step, `laps.done()` at the end (in a `finally` when there are early
returns). One `perf:` line only when the whole took 100 ms or more, naming
the steps of 20 ms or more. Used by the transfer scheduler tick and the
beacon; the minute sweep's own `lap()` is the same idea, older.

### Renaming a preference key — `PreferencesService._migrateArchiverKeys`

**File:** `lib/services/preferences_service.dart` (called right after
`SharedPreferences.getInstance()` in `load()`).

The pattern for a stored key whose name changes: a `{old: new}` map, walked
once at startup — copy the value if the new key is absent, then remove the
old key, preserving the type (`String` / `List<String>`). Written for the
indexer → archive rename (2026-11-06); add further pairs to the map rather
than a second migration method, and keep the pairs for a few releases so an
install skipping versions still carries its settings across.

---

## Events

### EventBus — host-side type-safe broadcast bus

**File:** `lib/services/event_bus.dart`

**What it is.** Singleton broadcast channel for `AppEvent` subclasses.
Type-safe — `EventBus().on<MyEvent>(handler)` only fires for that
concrete type. Dispatch uses `event.runtimeType` so subclass events
route correctly even when fired via the base type. API mirrors parent
xprs's `lib/util/event_bus.dart`.

**Built-in events:**
- `AppStartedEvent` — fired once after launcher startup completes
  (after `_scanArchive` finishes). Background services that should run
  post-init subscribe to this.
- `WappLoadedEvent { wappId, wappName }` — wapp finished
  `module_init`.
- `WappUnloadedEvent { wappId, wappName }` — wapp page disposed.
- `WappCrashedEvent { wappId, phase, error }` — `phase` is `'load'`,
  `'init'`, `'tick'`, or `'handle_event'`.
- `WappEventBridgeEvent { fromEngineId, topic, data }` — bridged from
  the cross-wapp `WappEventBroker` so host observers can watch wapp
  pub/sub traffic.
- `ErrorEvent { source, message, error }` — generic error channel.
  `NotificationService` subscribes to this and auto-surfaces each
  `ErrorEvent` as an error-level notification.
- `NotificationShownEvent { notification }` — fired by
  `NotificationService.show` after a notification has been dispatched
  to backends. Use this to build a history / debug UI.

**Usage:**
```dart
final sub = EventBus().on<WappLoadedEvent>((e) {
  print('${e.wappName} loaded');
});
// ...later
sub.cancel();
```

Add new event types as subclasses of `AppEvent` directly in
`event_bus.dart` — keep them in one place so the catalogue is easy to
scan.

### WappEventBroker — cross-wapp pub/sub on top of `hal_event_*`

**File:** `lib/services/wapp_event_broker.dart`

**What it is.** Singleton router that backs the WASM HAL event
imports (`hal_event_subscribe`, `hal_event_unsubscribe`,
`hal_event_publish`, `hal_event_available`, `hal_event_recv`). Each
`WappEngine` registers itself with a stable `engineId` on
construction and unregisters on dispose; the broker holds
`{engineId → (subscribed topics, pending event queue)}`.

**Wire-up:** `WappEngine` constructor calls
`WappEventBroker.instance.registerEngine(engineId)`; the HAL function
imports in the engine's load() call into the broker. Already wired —
nothing for callers to do.

**Delivery model:**
- `publish(fromEngineId, topic, data)` fans out to every engine
  subscribed to the exact topic string (including the publisher
  itself if it subscribed). Each delivery appends a `_PendingEvent`
  to the recipient's queue.
- Wapps drain their own queue from inside `module_tick` /
  `module_handle_event` by polling `hal_event_available()` and then
  calling `hal_event_recv(topic_buf, topic_len, data_buf, data_len)`.
- The host can observe every published event by subscribing to
  `WappEventBridgeEvent` on the host `EventBus`.

**Backpressure:** each engine queue is capped at
`maxQueuePerEngine = 1024` events. When full, the **oldest** event is
dropped. Wapps that need lossless delivery must drain on every tick.

**Topic strings are exact-match.** No wildcards or hierarchy yet —
add later only if a real wapp needs it. Convention: dot-separated
namespacing (`chat.message.received`, `transfer.completed`).

**Don't forget:**
- Multiple wapp instances of the same wapp will get unique
  `engineId`s — the broker treats them independently. There is no
  per-wapp-name routing.
- The broker is **process-local**. Cross-process or cross-host event
  routing (mesh, BLE) is out of scope.

### HostEventBridge — host events → wapp topics

**File:** `lib/services/host_event_bridge.dart`

**What it is.** Subscribes to key host `AppEvent`s on `EventBus` and
republishes each one on `WappEventBroker` under a stable `system.*`
topic name. This is what lets wapps react to host-level events
(app started, wapp loaded, task failed, error fired) through the
normal `hal_event_subscribe` / `hal_event_recv` path — without this
bridge, host and wapp event namespaces would be fully isolated.

**Installed as a boot task.** `main.dart` registers
`HostEventBridge.instance.install()` as a `BootStart.parallel` task
on `BootOrchestrator`; once `runAll()` finishes the bridge is live.
Uninstall is only for tests.

**Bridged topics and payloads** (payloads are JSON strings):

| Topic                  | Fires when                              | Payload                                                             |
|------------------------|-----------------------------------------|---------------------------------------------------------------------|
| `system.app.started`   | launcher finishes boot (AppStartedEvent)| `{}`                                                                |
| `system.wapp.loaded`   | wapp finished `module_init`             | `{"wappId":"...","wappName":"..."}`                                 |
| `system.wapp.unloaded` | wapp page disposed                      | `{"wappId":"...","wappName":"..."}`                                 |
| `system.wapp.crashed`  | wapp threw during load/init/tick/event  | `{"wappId":"...","phase":"...","error":"..."}`                      |
| `system.error`         | `ErrorEvent` fired on host bus          | `{"source":"...","message":"..."}`                                  |

A wapp that wants to react to any of these calls
`hal_event_subscribe("system.wapp.loaded")` (or similar) and drains
events from `module_handle_event` / `module_tick` via
`hal_event_recv`. The `fromEngineId` on the bridged
`WappEventBridgeEvent` is always the literal string `"host"`.

**Working end-to-end example.** The **Tester** wapp
(`apps/tester/`) has an **Events** screen with buttons that
exercise every part of the pipeline:

- *Local pub/sub* — Subscribe `test.hello`, Publish `test.hello`,
  Unsubscribe `test.hello`, Full echo (subscribe + publish in one
  click).
- *Host triggers* — Subscribe `system.wapp.loaded` /
  `system.wapp.unloaded` / `system.error`. Open another wapp from
  the launcher after subscribing and a notification card pops out
  of the Tester wapp as the event arrives.

The Tester wapp drains its event queue in both `module_tick` (every
500 ms) and `module_handle_event` (so an `event-echo` click
produces a notification within one command round-trip). Each
received event is emitted as a `{"type":"notify",...}` message and
the host routes it through `NotificationService` → `NotificationLayer`
→ the stacking overlay. This is the simplest template for any new
wapp that wants to consume events.

**HAL subtlety — `hal_event_recv` null-terminates both buffers.**
Before writing to each destination buffer the host reserves one byte
for a `\0` terminator so that C wapps can `strlen()` the topic. The
return value is bytes written to the **data** buffer, not counting
the terminator — matching the `hal_msg_recv` convention. If you
call this from a non-C wapp that tracks lengths explicitly, just
ignore the terminator byte.

**One-way.** Wapp events do **not** get republished on the host
`EventBus` by this bridge. That direction is already covered by
`WappEventBroker.publish` firing `WappEventBridgeEvent` on every
publish — host observers can subscribe to that directly.

**Don't forget:**
- Adding a new bridged event = add a `_bridge<T>(...)` call inside
  `install()` AND a row in the table above. Schema changes to the
  JSON payload are breaking — bump the topic (e.g.
  `system.wapp.loaded.v2`) if a field needs to be renamed or
  removed.

---

### Waiting for a path: `RnsTransportClient.awaitPath`

reticulum-dart `rns_transport_engine.dart`. `awaitPath(dest, within,
until: (e) => ...)` completes true as soon as the path mirror holds a path to
`dest` that satisfies `until` (any path when null), false after `within`. It
does not ask: call `requestPath` first. In core it is `RnsService._awaitPathFor`,
handed to every link-opening node as `awaitPathForDest` (FileTransferNode,
RelayNode, NomadNode, RnsRequestClient, LxmfRouter) and used by
`RnsLink.ensurePath(pathWait:)`. `RnsService.awaitPathOffBle` is the same for
"the path left Bluetooth". Never loop on `hasPath` with a sleep.

### Writing to a socket whose peer may stop reading: `RnsSocketWriter`

reticulum-dart `lib/src/services/reticulum/rns_socket_writer_io.dart`.
`RnsSocketWriter(socket, onStalled: ...)`: `add` instead of `Socket.add`,
`waiting` in bytes, `drained`, `stop`. `onStalled` comes once, in a turn of its
own, when the peer took nothing for `quiet` (90 s) while bytes wait; the owner
drops the connection. Nobody else may write to that socket. Both TCP interfaces
use it (performance.md 8.63).

### Noticing silence in something in flight: `StallWatch`

reticulum-dart `lib/src/util/stall_watch.dart`. `StallWatch(quiet, onStall)`:
`start()` with the request, `progress()` on each arrival (sets a flag, no
timer work), `stop()` when it settles. `onStall(n)` runs after each `quiet`
window with no progress, `n` counting silences in a row. Stopped, it arms
nothing. Used for a file fetch's stall recovery, a piece peer's re-requests
and the NOSTR firehose's silence watchdog (performance.md 8.31). Reach for it
instead of a `Timer.periodic` that checks "did anything move?".

## Notifications

### NotificationService — unified notification surface

**File:** `lib/services/notification_service.dart`

**What it is.** Singleton that every user-visible notification must
go through — from host services AND from wapps. Wraps multiple
`NotificationBackend` implementations and fans out each
`XPRSNotification` to the backends whose `handlesScope` matches.
Also subscribes to `ErrorEvent` on `EventBus` and auto-shows each
error as an error-level in-app notification.

**In-app display + backends shipped today:**
- In-app cards are drawn by `NotificationLayer` (in
  `notification_service.dart`), a **stacking overlay** installed via
  `MaterialApp.builder` (see `launcher/launcher_app.dart`) — *not* a
  `ScaffoldMessenger` snackbar. It subscribes to `NotificationShownEvent`
  on the EventBus and stacks up to 5 level-coloured cards top-right,
  auto-dismiss 3s (info/success) / 6s (error). It deliberately skips
  `scope == system` (those go only to the OS). There is **no**
  `InAppNotificationBackend` — an earlier snackbar/`rootMessengerKey`
  design was replaced by this overlay.
- `SystemTrayNotificationBackend` — handles `scope` `system`/`both`;
  delegates to `platform.showSystemNotification(...)`: `notify-send` on
  Linux (`--urgency=critical` for errors), `osascript` on macOS, and on
  Android a `MethodChannel` `com.xprs.app/bg_service` `notify` call
  → `BgBridge` → `NotificationManager`. Windows is not implemented yet;
  Web is a no-op.

See `docs/notifications.md` for the full developer guide.

**Read state, reusable pieces** (`docs/notifications.md`, "When a
notification is read"):
- `NotificationService.idOf(n)` — the one identity of a notification (bell
  row, card, Android shade entry, tap link). Never derive an id elsewhere.
- `openNotificationTarget(target, convo:, view:, notificationId:)`
  (`lib/wapp/wapp_open.dart`) — the one door for every notification tap;
  passing `notificationId` marks that notification read. A new tap surface
  calls this, it does not mark anything itself.
- `NotificationTargetView(source: 'host:<name>', child: …)` — wrap a host
  page's build in it and that page's notifications are read while it is
  shown. Use it for any new host page registered in `hostNotificationPages`.
- `NotificationService.markSeenById(id, source:)` — one notification is done
  with (opened, or no longer true). Wapps reach it with
  `{"type":"notify.resolve","tag":"…"}`.
- `NotificationService.markSeen(source, all: true)` — a service retires all
  of its own notifications (the updater, once nothing is left to install).

**Wapp wire protocol** (messages the wapp sends via `hal_msg_send`):

```
{"type":"notify",
 "level":"info|success|warning|error",
 "title":"...",
 "body":"...",
 "tag":"optional dedupe key",
 "scope":"app|system|both"}
```

`wapp_page.dart`'s `_drainOutbox` translates this into
`NotificationService.instance.show(XPRSNotification(...))` with
`source="wapp:<wappName>"`. The legacy `ui.toast` message shape is
also routed through the service so old wapps inherit system-tray
delivery + history for free.

**Host-side usage:**
```dart
NotificationService.instance.show(XPRSNotification(
  level: NotificationLevel.warning,
  title: 'Low memory',
  body: 'Pausing non-critical tasks',
  source: 'host:watchdog',
  scope: NotificationScope.both,
));
```

**Scope routing.** Each backend declares which scopes it handles
(`NotificationScope.app | system | both`). The service skips
backends whose `handlesScope` returns false. Default scope is `app`.

**History.** `NotificationService` keeps a rolling in-memory list capped
at 200. Persistence is a separate `NotificationStore` (writes
`notifications/history.jsonl` in the active profile, cap 300) that drives
the bell-badge `unreadCount` and the `NotificationsPage` notification
center. See `docs/notifications.md`.

**Don't forget:**
- `NotificationService.init()` must be called exactly once, before
  `runApp`. It is wired as a `BootStart.parallel` task in
  `main.dart`; don't duplicate.
- In-app display is NOT a backend — it is handled by
  `NotificationLayer` subscribing to `NotificationShownEvent` on
  `EventBus`. The layer is installed via `MaterialApp.builder` so it
  sits above the `Navigator` and its stacking overlay renders on
  top of every route.
- Backend exceptions are **swallowed** — one broken backend cannot
  starve the others. Failures do not fire another notification to
  avoid loops.
- Never call `ScaffoldMessenger.showSnackBar` directly from wapp
  code or from services; always go through `NotificationService` so
  the behaviour stays uniform.

### A people list inside an ordinary screen — `"inline": true`

**File:** `lib/wapp/wapp_page.dart` (screen switch), `geoui_renderer.dart`
(`_renderPeopleField`)

A screen with a `$type:"people"` field becomes a full-height list and drops
every other field and button on it. Mark the field `"inline": true` to keep
it among the screen's fields (Devices' "Reaches" on a station's page); taps
still arrive as `<field>_tap` with `<field>_id`.

### One wapp opening another on a view — `wapp.open`

**File:** `lib/wapp/wapp_page.dart` (handler), `lib/wapp/wapp_open.dart`

A wapp sends `{"type":"wapp.open","wapp":"<folder>","view":"<view>"}` and the
host opens that wapp through `openWappByFolder`, which hands the view to it as
`view.open` on start. Devices opens Check-in on one station this way
(`station:<call>`). Use it instead of a static `"open"` link whenever the view
depends on what the page is showing.

### A host notification that opens a page — `hostNotificationPages` / `openNotificationTarget`

**File:** `lib/wapp/wapp_open.dart`

A wapp notification's tap opens its wapp; a host service's notification can
open a page of its own. Register the page under the notification's source at
boot, then raise the notification with that source:

```dart
hostNotificationPages['host:updates'] = () => const UpdatePage(); // main.dart
NotificationService.instance.show(XprsNotification(
    source: 'host:updates', scope: NotificationScope.both, ...));
```

Every tap door (Android shade via `xprs://open?wapp=<source>`, the Linux toast,
the in-app card, the notifications page) calls `openNotificationTarget`, which
opens the registered page or else the wapp. No Kotlin change per page.

### A wapp button that opens a host settings page — `"open": "host:<name>"`

**Files:** `lib/wapp/geoui/geoui_renderer.dart` (`_renderAction`),
`lib/wapp/wapp_page.dart` (`_toolbarButton`), `lib/launcher/position_share_card.dart`
(`PositionSharePage`, target `host:position`)

A wapp that depends on a host setting links to it instead of describing where
it is. The action names a page from the same registry as above:

```json
{"$":"action","name":"share_location","label":"Share my location","open":"host:position"}
```

The host opens the page, and sends the action's own command when the person
comes back, so the wapp re-reads what changed. To offer another settings page
to wapps, give it a `static const target = 'host:<name>'` and register it in
`main.dart`. `PositionSharePage` is the pattern: the existing settings card on
a page of its own.

### Browsing another station from a wapp — `hal_station_read`

**Files:** `lib/wapp/wapp_engine.dart` (`halStationRead`), core
`services/station/` (`StationBrowse`, `StationRoutes`, `StationVisits`,
`StationVisit`; see `../core/docs/reusable.md`), `../apps/mesh/browse.c`

One HAL call reads what another station offers through its visitor API
(spec/API-HTTP.md), the same rooms, galleries, music and files its web page
shows, as this profile: `get:"list"` (the stations by scope and page),
`"offers"` (rooms), `"folders"`, `"items"`, `"ways"` (how a message gets
there, hop by hop). It answers at once from what the last visit learned and
`core.station` says when to read again; the wapp never names a bearer or a
transport. Files come back as media tokens, fetched by the ordinary media
door (`MediaFetch` knows which station listed them). `browse.c` in the Mesh
wapp is the pattern for a paged list and a drill-down built on it.

### Showing a route and showing files — `$type:"route"`, `$type:"media"`

**Files:** `lib/wapp/geoui/widgets/route_field.dart` (`RouteField`),
`lib/wapp/geoui/widgets/media_shelf_field.dart` (`MediaShelfField`)

Two GeoUI field types any wapp can use, set with `ui.field.set`:

- `route`: `{"routes":[{"sure":bool,"hops":[{"from","to","bearer","know":
  "heard|asked|said|guess","age_s","rssi"}]}]}`, drawn station, bearer,
  station. A `guess` hop is dashed and labelled; the widget decides nothing.
  On a people screen it is drawn above the list (`wapp_page.dart`).
- `media`: `{"layout":"grid|list","items":[{"token","preview","title",
  "subtitle"}]}`. A grid of pictures or a list of named files; every tile is
  a `MediaThumbnail`, so fetching, progress and the viewer are the shared ones.

### A letter read as a page — `$type:"letter"`

**Files:** `lib/wapp/geoui/widgets/letter_field.dart`,
`lib/util/letter_text.dart`. First user: `apps/emails`.

One field for something somebody wrote to somebody: subject, writer (picture,
name, address), time, words, pictures in place, quoted letters folded, files,
and the actions under it. The wapp sets one JSON value with `ui.field.set`
(the keys are at the top of the file) and hears its own commands back; a
tapped file sends the field's `open` command with `<field>_id`.

`letterBlocks(text)` is the reading of plain mail text on its own: lines cut
by a program joined (only where the next word would not have fitted), quotes
apart with the line naming their writer, rows of signs as one rule. Linear,
whatever a stranger sends. `LinkedText` is selectable plain text whose web
addresses open.

### Settings save as they are typed — `"apply"` on a field

**Files:** `lib/wapp/geoui/geoui_renderer.dart` (`_applyLater`, `_applyNow`),
`lib/launcher/position_share_card.dart` (`_fixedChanged`, `_saveFixed`)

No Save button. A GeoUI string, int/float, secret or icon field with
`"apply": "<command>"` sends that command 800 ms after the typing pauses, on
Enter, and when the screen closes with a change pending; bool and enum fields
apply at once, a slider when the thumb is let go. The wapp's handler then
must not toast "Saved", close the screen, or create a second item: a form
that creates (a Circles role or folder) remembers what it created on the
first save and edits it after (circles `g_role`, `g_edit`), and skips
silently while a required name is still empty. Wapps using it: torrents,
files, ai, circles; terminal's settings need no command (the host mirrors
every field into the wapp's KV). A host
settings field does the same with a `Timer` cancelled and restarted in
`onChanged`, flushed in `dispose`; an invalid value is pointed out and not
stored.

### Saying anything — `hal_xprs_post` / `XprsSend.post` (the one door)

Words, a reply, a like, a correction, a withdrawal — to a person, a closed
group (X5), an open group (its name) or everybody in reach (a scope): a wapp
hands `hal_xprs_post` a JSON object (`to` or `scope`, `text`, `r`, `react`,
`edit`, `withdraw`, `want`, `hide`/`pass`) and the core composes, seals,
signs, splits and airs it (`XprsSend.post`, `xprsPlainHead` for the shared
head). **Never compose a `t:message` or a `t:reaction` in a wapp, and never
write a reply or a like into the words** (`"+<id> text"`, `"+like:<id>"`):
until 2026-11-30 the chat wapp had one copy per room kind and the open group
had none, so its likes went on the air as words and every other reader drew
them as messages. The chat screen asks for both as actions —
`ChatViewField.onSend(text, parent)` and `onLike(mid, on)`, sent to the wapp
as `<field>_send` with `<field>_parent`, and `<field>_like` with `<field>_mid`
and `<field>_on`. What arrives carries its parent in the row's `r`. There is
no other door: `hal_xprs_message`, `hal_xprs_broadcast`, `hal_xprs_edit`,
`hal_xprs_withdraw` and `hal_xprs_redact` are gone, and nothing reads a
reply or a like out of the words.

### What a wapp declares instead of the host naming it

**Files:** `lib/wapp/wapp_page.dart`, `lib/wapp/hal_permissions.dart`
(`wappUsesEditorLayout`, `wappRunsInBackground`), `lib/launcher/wapp_manifest.dart` (`onLauncher`),
`../core/.../preferences_service.dart` (`wappKvDefaults`),
`../core/.../activity_archive.dart` (`ActivityArchive.feedOf`)

The host never branches on a wapp's name (arch guard
`no-wapp-special-case-in-host`); a wapp asks for the behaviour:

| Where | Declaration | Effect |
|---|---|---|
| rooms group (`$type:"rooms"`) | `"warm": true` | rooms whose rows are on screen are named to the wapp ahead of a tap (`<field>_warm`, one per idle turn, each once per visit); the wapp answers with their newest messages (performance.md 8.51) |
| feed field (`$type:"chat"`, name `activity`) | `"reactions": "wapp"` | a like is sent to the wapp (`activity_like`), not as the host's NOSTR reaction |
| | `"edit": true` | edit, withdraw and version history on own posts (XPRS.md 7.8) |
| | `"votes": false`, `"repost": false` | no vote or repost buttons (a wire without those packets) |
| people field | `"profiles": true` | names and pictures filled from known profiles; a tap opens the person's profile; rows default to a `<field>_unfollow` action |
| people row | `"tint": "red\|orange\|amber\|green\|teal\|blue\|purple\|pink\|grey"` with `icon` | the icon sits in a rounded tile of that colour: a file manager's kinds of file (Collections). An unknown tint keeps the plain icon |
| people row | `"switch": true\|false` | a real switch at the end of the row; a tap anywhere on the row sends the select action. For a setting that is on or off (the frequencies of a radio in Devices). Say the state in the subtitle, so that no row above appears or goes and moves the page |
| people row | `"chosen": true\|false` | a radio mark in front: one of a choice, exactly one row `true` |
| people row | `"chevron": true` | a trailing chevron: the row opens a level (a folder) |
| people row | `"menu": [{label, value}]` | a "⋯" menu of labelled actions; a choice fires `<value>` with `<field>_id` |
| people field | `"inline": true` | every row drawn in the page, titles included, with no scroll of its own; without it the list is capped at 460 px and scrolls inside the page (Devices' station settings) |
| people screen | `{"$":"group","$type":"selection","children":[actions]}` | rows are picked several at a time (a long press, or a tap on the row picture); while any are picked a bar with the count, Select all and these actions replaces the search box; an action is sent with `<field>_ids` (ids joined by commas). Emails clears its spam this way (`PeopleViewField.onSelect`, `_buildSelectionBar`) |
| any wapp | `ui.menu.set {items:[{label, icon, command, id, detail, checked, danger}` or `{divider:true}]}` | its own entries at the top of the options menu (the three lines), said again when they change: a mailbox lists its folders with unread counts there. A pick sends `command` with `menu_id` (`_wappMenu`) |
| string field | `"suggest_field": "<field>"` | while typing, the values the wapp put in that field (a list, by `ui.field.set`) are offered for what follows the last comma: Emails offers the addresses it knows on the To line |
| markdown field | `"source": true` | a Formatted / Markdown switch in the editor toolbar; the Markdown side is the app's code editor (`CodeEditorField`, highlighting Markdown). The value is the same Markdown either way |
| details field | `"empty": ""` | nothing at all while it has no rows; without `empty` the generic "Nothing to show" line |
| details item | `"md": true` | the value drawn as formatted text (XPRS.md 4.11, `XprsMdText`, links open in the browser): words somebody wrote, shown as readers see them (Homepage preview) |
| panel (`ui.screen.open`) | `ui.nav {back:true,title}` sent while it is open | the panel's one arrow and system back send `nav_back` (up a folder) instead of closing; the title follows. Cleared when the panel closes or another opens. Never add an "Up" action beside it |
| rooms field | (nothing to declare) | the host sends `rooms_left` with `rooms_convo` when the open room is closed (back on a phone, the room removed), as it sends `rooms_open` when one opens: a wapp keeps "the room on screen" right without guessing |
| screen | `"tail": false` | the screen keeps its place instead of following new output |
| string field | `"line": true` | above the text of a writing screen: one line with its name in front and a rule under it, no box (a letter's From, To, Subject) |
| string field | `"input": "email"` / `"url"` / `"number"` | an address typed exactly, or a number: the phone keyboard for it (`_renderStringField`) |
| manifest | `"font": "inter"` | the whole page in a typeface the app ships (Inter, SIL OFL, `assets/fonts/inter`), set on the theme's text styles and the default style (`wappFont`, `_inFont`): Emails reads like a mail service |
| people row | `"unread": true\|false` | mail rows: sender semibold while unread and regular once read, the subject a step lighter, the first words grey, time at the end of the title line |
| manifest | `"layout": "editor"` | the host draws its wapp-editor scaffold (App Creator) |
| manifest | `"launcher": false` | not a home-grid tile; still scanned, so its file handlers and functionalities register (Player, Store, Mail…) |
| manifest | `provides.intents: ["social"]` | opening it resets the status bar's "new posts" count |
| manifest | `"background": true` | runs headless with its page closed unless the person unticks "Run in background" (`wappRunsInBackground`; `BackgroundWappManager.refreshDeclared` fills `PreferencesService.declaredBackground`). Chat and Mail (a message lands and notifies with the page closed), Social (a reply or like is somebody talking to you), Devices (a fresh station asks to be claimed, a doorbell rings), Alerts (the warning of the place you walk into), Check-in (the time near stations in direct contact) |
| preferences | `wapp.kvDefaults` `{"<wapp>": {"<key>": "<value>"}}` | a deployment seeds the wapp's KV on first run |

Every wapp's feed opens through `ActivityArchive.feedOf` (page and headless
engine alike), every feed pages older posts and remembers its tab, and a
system wapp (`"kind": "system"`) is never removed at another wapp's request.

### `isBetaVersion` — a version's channel, read from its numbers

Versions are numbers only from 1.15.0 (`kNumbersOnlyFrom`): `X.Y.0` is
stable, `X.Y.Z` with Z above 0 is a beta; older releases keep their label
(releases.md section 4). `isBetaVersion(version)` in
`lib/services/update_models.dart` is the one copy: the feed, the update
folders, the mirror, sharing our own binary and `tool/publish_release.dart`
ask it. Anything that needs "is this a beta" (a badge, a filter, a tool)
calls it and never looks for a `-` itself.

`superseded(version:, newest:)` (same file) says a download is older than
the newest release known. The updater never installs one: a kept file is
dropped, and a running or Wi-Fi-waiting DownloadManager job is cancelled for
the newest. Anything that fetches or offers a version asks it first.

### Periodic work without a poll — the update scheduler

**Files:** `lib/services/update_models.dart` (`updateCheckDue`,
`updateNextCheckIn`), `lib/services/update_service.dart` (`_arm`,
`didChangeAppLifecycleState`)

Persist the last run's time, arm ONE one-shot `Timer` for
`last + interval` (never sooner than a floor), re-arm after each run, retry
sooner after a failure, and re-arm a few seconds out on resume when overdue.
The two helpers are pure and tested (`test/update_auto_test.dart`); reuse them
for any "every N hours while the app runs" job instead of a `Timer.periodic`.

---

## Widgets

### `GeneratedAvatar` / `generatedAvatarSvg` — the picture a callsign draws

**File:** `lib/wapp/geoui/widgets/generated_avatar.dart`

The one picture anything wears until it announces its own: a person (X1),
bot (X2), station (X3, an antenna), device (X4), group (X5, speech
balloons), collection (X6, a floppy with its name) or open room (`#name`, a
balloon with a hash), drawn from the callsign and the same on every install.
`personLook(call)` says whether an X1 is 'him', 'her' or 'animal' (70/10/20). Seed it with the callsign or room id, never the title. Code
under `lib/profile` reaches it through `StationAvatar` (the announced
picture, else this one), which the architecture guard allows.

### WidgetRegistry + WidgetBroker — provider-registration system

> **Since 2026-11-19** these are `FunctionalityRegistry` and
> `FunctionalityBroker` (`lib/wapp/`), and a provider may answer later.
> The current contract is in "One wapp serving another" below and in
> `apps/wapp-interfaces.md` 5; what follows is the original description.

**Files:**
- `lib/services/widget_registry.dart` — `WidgetRegistry` singleton,
  `{widgetId → [WappManifest]}`
- `lib/services/widget_broker.dart` — `WidgetBroker` singleton that
  routes `widget.request` / `widget.response` between caller and
  provider wapps

**What it is.** Android-intent-style resolution for wapp-to-wapp
widget calls. A wapp declares which widgets it can provide in its
`manifest.json` — one wapp can provide any number of widgets:

```json
"provides": {
  "widgets": ["text.greet", "text.shout"]
}
```

`LauncherPage._scanArchiveBody` rebuilds `WidgetRegistry` after
every scan. Widget IDs are free-form dot-separated strings
(`file.pick`, `image.gallery`, `text.greet`). Exact match only —
no wildcards today.

**Wire protocol — caller side (wapp → host):**

```
{"type":"widget.request",
 "widget":"<widget-id>",
 "req_id":"<opaque caller-chosen token>",
 "args":{...}}
```

**Wire protocol — host → provider (injected into provider's inbox):**

```
{"type":"widget.request",
 "widget":"<widget-id>",
 "req_id":"<opaque>",
 "reply_to":"<caller engineId>",
 "args":{...}}
```

**Wire protocol — provider → host:**

```
{"type":"widget.response",
 "req_id":"<matching caller token>",
 "result":{...}}         // on success
{"type":"widget.response",
 "req_id":"<matching caller token>",
 "error":"<message>"}     // on failure
```

**Wire protocol — host → caller (delivered to caller's inbox):**

Same shape as the provider response, plus `widget_provider: "<wapp id>"`
so the caller can tell which provider answered when preferences
change.

**Resolution rules.** When multiple wapps register for the same
widget ID, the broker picks one in this order:

1. `PreferencesService.getPreferredProvider(widgetId)` — if a
   stored preference exists AND that wapp is still installed, use
   it.
2. Otherwise, the first provider in registration order (scan order).

`PreferencesService.setPreferredProvider(widgetId, wappId)` stores
the preference; no settings UI yet (reserved for a later pass).

**Execution model — headless.** `WidgetBroker.handleRequest`
spins up a **fresh** `WappEngine` for the provider, loads the
provider's `app.wasm`, calls `module_init`, injects the request,
calls `module_handle_event`, scrapes the outbox for the matching
`widget.response`, and disposes the engine. The response is then
delivered to the caller via `WappEngine.lookup(callerEngineId)`
+ `sendMessage` + `handleEvent` — so the caller's
`module_handle_event` runs with the response in its inbox within
the same Dart microtask. Any outbox messages the caller emits in
response (e.g., a notification) drain on the caller's next tick
(≤ one tick interval of latency).

**No UI providers yet.** Providers that need to render UI (file
picker, gallery) cannot use the headless path — the WASM module
would have to emit `widget.response` without any user interaction.
A windowed-provider code path (route push + widget.response
interception) is planned for when a real UI widget lands; the
broker's `handleRequest` signature is stable so the switch will be
internal.

**Error handling.** Every failure mode in the broker produces a
`widget.response` with an `error` field so the caller always gets a
response and never hangs:

- Widget id not declared by any installed wapp
- Provider has no `app.wasm`
- Provider threw during load / init / handle_event
- Provider did not emit a matching `widget.response`

**Working end-to-end example.** The `widget_demo` wapp
(`apps/widget_demo/`) is a provider that declares both
`text.greet` and `text.shout` in a single manifest — the
canonical example of one wapp providing multiple widgets. The
**Tester** wapp's **Widgets** screen has Call buttons for each of
those widget IDs plus a "Call nonexistent widget" button that
exercises the error path. Each received response surfaces as an
in-app notification with the raw response JSON in the body.

**Don't forget:**
- Caller wapps MUST pick a unique `req_id` per request. The broker
  matches responses to requests by `req_id`. Collisions lose
  responses silently.
- The provider's `app.wasm` is re-loaded on every request. For a
  hot-path widget this is expensive — cache the engine across
  requests as a follow-up optimisation once we have a real
  workload.
- Adding a new widget id = add it to the provider's manifest +
  handle it in the provider's `module_handle_event`. Nothing else
  to register — the launcher scan picks it up on next boot.

---

## Tasks

### TaskMonitorService + MonitoredTask — process monitor

**Files:**
- `lib/models/monitored_task.dart` — `MonitoredTask`, `TaskStatus`,
  `TaskPriority`, `TaskType` enums, `TaskStateChangedEvent`
- `lib/services/task_monitor_service.dart` — `TaskMonitorService`
  singleton + `runMonitoredStartup` helper

**What it is.** Single registry of every background task in the
host. Solves the previous-implementation pain point of "threads
spawning everywhere with no visibility, no scheduling, no CPU
budget". Mirrors parent xprs's
`lib/services/task_monitor_service.dart` for future merge.

**Lifecycle:**
1. Owner constructs a `MonitoredTask` and calls
   `TaskMonitorService.instance.register(task)`.
2. Around each execution, owner calls `reportStart(id)`, then either
   `reportSuccess(id)` or `reportFailure(id, error)`. Wall-clock
   duration is added to `totalCpuMs` automatically.
3. Owner calls `unregister(id)` on disposal.

**Pause/resume.** `pause(id)` flips a non-critical task to
`TaskStatus.paused`; the periodic timer must check
`task.status == TaskStatus.paused` and skip its body. Critical tasks
refuse to pause. `pauseAllNonCritical()` / `resumeAll()` are the bulk
operations to hit on memory/thermal pressure.

**Wired today:**
- Every wapp's tick timer in `wapp_page.dart` registers a
  `wapp.<wappName>.<engineId>` task (`type=periodic`,
  `priority=normal`, `interval` from manifest), reports start/success/
  failure on every tick, and skips ticking when paused. Failures also
  fire `WappCrashedEvent` on `EventBus`.
- The launcher's `_scanArchive` is wrapped in `runMonitoredStartup`
  as `startup.launcher.scan` — example of the "template process
  method" pattern that every startup task should use.

**`runMonitoredStartup(id, name, init)` — the template.** Use this
helper for every one-shot startup step. It registers a
`startup.<id>` task, calls `reportStart`, runs `init`, records wall
time as `initWallMs`/`initCpuMs`, and reports success or failure.
Failures rethrow so the caller still sees them. Do **not** roll your
own try/catch around init steps — go through this helper so the
monitor sees every startup phase.

**Observing.** `TaskMonitorService.instance.tasks` returns the full
list. `stateChanges` is a `Stream<TaskStateChangedEvent>` for live UI
updates. `toJson()` produces a debug-API-friendly summary. Failures
also fire `ErrorEvent` on `EventBus`.

**Don't forget:**
- Always pair `register` with `unregister` — leaked tasks accumulate
  in the registry forever.
- `reportFailure` does **not** rethrow — the caller still has to
  decide what to do with the error.
- For `type=periodic` tasks, the `interval` field is metadata for
  the UI; the actual scheduling is done by whatever `Timer.periodic`
  the owner created. The monitor doesn't drive timers.

### PowerState — the one reader of power, screen and the room

**File:** `lib/services/power_state.dart` (singleton, started by `PowerGovernor`).

- `tier` (`ValueNotifier<PowerTier>`: active / idle / battery / low) — what
  the phone may cost right now; `holdActive(reason)` / `releaseActive` pin
  it while delivery is in flight. A hold MUST be released on every exit path
  (the scheduler's early return leaked one for weeks; performance.md 8.19).
- `isPowered`, `powered` (notifier), `batteryLevel` — plugged in means
  charging, full, connected-not-charging or no battery. **Never add another
  `battery_plus` subscription**: three services did, disagreed on
  "connected, not charging", and one never refreshed its percentage.
- `alone` (`ValueNotifier<bool>`), `noteAir(lastFrameMs, lastDiscoveredMs)`
  — no XPRS radio heard for 5 min. Radios read it to run cheaper in an empty
  room; anything periodic that exists to be heard by a neighbour (a beacon,
  a presence advert) should consult it before adding a timer of its own.
- `nativeTickMs` — the native heartbeat period for the tier, for any Dart
  fallback that must tell "the service is driving" from "it stopped".
- `profile` (`ValueNotifier<PowerProfile>`: station / normal), `profileMode`,
  `setProfileMode('auto'|'station'|'normal')` — what the device IS (8.20).
  Anything that only a plugged-in, always-on node should do (hold a public
  hub, publish to the DHT, forward for others, run a periodic pull) keys off
  this, not off `isPowered` directly, so the user's override is honoured.
  A phone STARTS as `normal` and is promoted by its charger; a service that
  reads the profile at boot and then does something slow must re-read it
  afterwards (`ensureRnsAutostart` does; performance.md 8.23).

### XprsLineLane / XprsLineClient / XprsLinePeers — one socket to an archive

**Files:** `lib/services/xprs/xprs_line.dart` (conditional export),
`xprs_line_io.dart`, `xprs_line_stub.dart` (web), `xprs_dial.dart` (pure
`dial:` parsing), `xprs_tcp.dart` (`XprsLinePeers`, the server's registry).

- `XprsDial.parse('host[:port]')` — the one place `dial:` is read.
- `XprsLineLane.instance.wantAll({callsign: dial})` keeps exactly that set
  of client sockets (backoff, long keepalive, re-dial on a changed address);
  `sendTo(call, wire)`, `connectedTo(call)`; `onClientUp` for the first ask.
- `XprsLinePeers.instance` — who is on a socket to US, registered only after
  a signed line verifies; `sendTo`, `isConnected`.
- Reuse the lane rather than opening sockets: any directed wire goes down a
  socket by itself through the publisher's `line` bearer when the `d:` is
  connected, so a feature that wants "send this to my archive now" just
  publishes. Received lines enter the funnel as the internet lane.
- The only undirected wires the bearer carries are `t:identity` and
  `t:mailbox` (to every dialled archive, as `queued` so the radios still
  air them): they are what gets a station onto the archive's socket.
  `MeshService._onLineUp` sends them, then `q:mail`. Do not add a third
  undirected type without a reason of that weight.
- `XprsPublisher.identityWire(call, npub)`, `ownIdentityWire()`,
  `mailboxWire(holdCsv)` build the signed wires; `XprsCatchup.mailboxHoldCsv()`
  is the one `hold:` list. The airing, the deposit and the handshake all go
  through these — never compose a `t:identity` or `t:mailbox` inline.
- `XprsPublisher.depositArchivers(wires, what:)` tries the socket, then a
  hub; with neither it keeps the copy (bounded, never presence) and
  `flushDeferredDeposits()` places it when a socket or a session arrives.
  A feature that has "something for my archive" deposits and forgets.

### RnsSession — a hub, on request, for a phone on battery

**File:** `lib/services/reticulum/rns_session.dart`.

`RnsSession.instance.request('reason', hold: Duration)` is idempotent and
cheap: it brings one hub up in the normal profile and holds it for the
duration, a no-op in the station profile. Any feature that needs the shared
transport for a while (a transfer, a Reticulum-only contact) asks at the
moment it knows and never checks `connectedHubs` first; the session's
release is automatic (8.22). Don't connect hubs from a feature directly.

Only MAIL is worth a hub (8.23): the publisher's Reticulum bearer opens a
session for a `t:message` or `t:receipt` and for nothing else. A periodic
ask (a catch-up, a report, a poll) must never request a session — with a
ten-minute cadence and a five-minute hold that is a hub always on. It
sends when a hub is up or a local path exists, and is `refused` otherwise;
design the caller to be asked again on its cadence, not retried at once.

---

### `exitApp()` — stop XPRS completely

`lib/boot/app_exit.dart` (conditional export: `app_exit_io.dart`, a no-op
`app_exit_web.dart`). Flushes the archive's in-memory rows, stops the
START_STICKY background service through
`AndroidForegroundService.shutdown()` (else Android restarts it), then ends
the process. The drawer's "Exit XPRS" calls it after a confirmation; anything
else that must end the app (a profile lock, an update that restarts) should
call it rather than `exit(0)` directly, so nothing received in the last
seconds is lost.

### `restartApp()` and `restartIntoNextProfile()` — start XPRS again

`restartApp()` (`lib/boot/app_exit.dart`) writes what the stores hold, ends
the process and opens the app again: `RestartActivity.kt` on Android, a small
shell that waits for this process on Linux and Windows. `canRestartApp` says
whether the system can. Use it for anything the core reads only when it comes
up.

A flow that calls `switchTo`, `saveAndActivate` or `deleteForever`, or opens
`WelcomePage`, ends with `restartIntoNextProfile(navigator)`
(`lib/profile/profile_restart.dart`); with `ask: true` where the person may
have unsaved work open. It does nothing when the profile in use stays.
`test/profile_restart_test.dart` finds a flow that forgets it. The reason is
in architecture.md, "Changing profile is a restart".

### `PermissionState` — may this feature use X? (Android permissions)

`lib/services/permission_state.dart`. Every Android permission is optional:
the person may refuse any of them at the intro or later in the system
settings, and XPRS runs with the rest. This is the one place a feature asks
what it was allowed: `bluetooth` and `nearbyWifi` (`Observable<bool>`,
synchronous, so the core's `CoreHost.radioAllowed` reads it), `missing` (the
refused intro-row keys) and `locationSwitch`. `refresh()` runs at boot, on
app resume (`watchResume()`) and after a grant; within one run only grants
happen (a revoke kills the process). `PermissionState.capabilities(missing,
sdk)` is the pure rule (Android 11 and older: Bluetooth also needs Location;
WiFi Direct needs Location before 13), unit-tested in
`test/services/permission_state_test.dart`.

A new feature behind a permission: read the matching observable, do nothing
while it is false (no call that fails on every tick, no plugin call that
raises the system dialog), and start on the change to true. A prompt comes
only from the intro, Settings > Permissions, or a tap on the feature itself.
`BleService.radioGranted()` / `RnsService.radioGranted()` show the pattern.

### `PermissionsPanel` / `PermissionsPage` — the permission rows

`lib/launcher/permissions_panel.dart`. The rows of `AndroidPermissionsService`
with live state, what each enables, what stops working without it
(`permissions.<key>.without`) and Grant (Open settings once Android stopped
asking). The first-run intro and Settings > Permissions both embed it; the
home screen's `_PermissionBanner` opens the page while Bluetooth is refused.

## Maps

- **`lib/wapp/geoui/tile_math.dart`** — pure slippy-map arithmetic:
  `worldPointOf` (a lat/lon as a 0..1 fraction of the world map, the one
  Mercator sum), `tileX`/`tileY`, `tilesForBox` (coarse first, capped), `viewBox` (the
  area a screen shows), `tileUrl`. Any "which tiles cover this" question.
  Also the view under a gesture: `MapView` (whole zoom + top-left world
  pixel + the scale tiles are drawn at), `viewPoint` (the world point under
  a screen position), `viewAt` (the view at any fractional zoom that keeps
  that point under a screen position) and `viewZoom`. Pinch, double tap,
  wheel and fling in `SlippyMap` are all `viewAt`; any other zoomable
  canvas over tiles should reuse it rather than redo the Mercator sums.
- **`HeroMapBackdrop` / `heroPlaceFor` (`lib/launcher/hero_map_backdrop.dart`)**
  — a still piece of the dark mesh map as a card background: the tiles
  covering a box of any size around a place (`tileImageProvider` with
  style `dark`, so cached on disk), an accent colour laid over them, and a
  pin when the place is the poster's own. `heroPlaceFor` picks the place: a
  callsign's stated position (`XprsDistance.heard` + `xprsPosCell`), this
  station's, or one picked from a seed. Reuse for any card or header that
  wants a map behind it without a live map widget.
- **`SlippyMap` (`lib/wapp/geoui/widgets/slippy_map.dart`)** — the wapp map
  widget in its own library (tiles, pins, clusters, circle, search, gestures);
  `wapp_maps.dart` only wires it to the page. Gestures: one `onScale*` recogniser
  for pan and pinch (never pan callbacks next to it: a pinch then reads as a
  drag of whichever finger moved last), a double tap on the tile layer only
  (so pins and buttons keep instant taps), and `_easeTo` to settle on a whole
  zoom. `slippyMapForTest` builds it bare for widget tests
  (`test/wapp_map_gestures_test.dart` drives a two-finger pinch).
  **Placing a circle** (`placeOnTap: true`): the map pans and zooms as
  every other map (one finger, two fingers, the wheel) and a tap puts the
  circle's centre there; the circle is never grabbed, moved or resized by a
  drag, so its size is the page's to fix (People: 5 km). With it:
  `controlsTop` (zoom and locate at the top right, clear of a bottom bar),
  `showCoords: false`.
  `MarkPlacePage` is the example; `test/mark_place_page_test.dart` drives
  every gesture.
  Markers are grouped as Leaflet.markercluster's map does, by
  `lib/wapp/geoui/map_cluster_index.dart` (pure Dart, supercluster's method):
  the groups of every zoom level built once per set of markers, each node
  with its children one level closer, so a pan never regroups and a zoom
  that crosses a level slides the markers out of their group (or into it).
  A group's tap eases to its expansion zoom, centred on it; markers no zoom
  parts (one point, deepest zoom) fan out on legs (`spiderOffsets`: a
  circle up to 8, a spiral beyond), and over `spiderMax` the wapp gets
  `onMarkersHere(ids)` to list them. Markers are the portal's: a group a
  see-through circle with a crisp rim whose area follows its count against
  the busiest in view (`clusterDiameter(n, top)`, `clusterCountText(n)`:
  1.2k, 35k), smaller ones on top, the rest dimmed while one is fanned out;
  a single marker a small dot with its label on a dark chip above;
  `kind: "archive"` a white dot ringed in the colour (`filled` filled in),
  counted with everybody else (its group ringed white inside). `bottomInset` keeps the buttons above a
  drawer; `filter`/`onFilter` is the segmented filter over the map
  (`ui.map.filter`; each segment at its own width and 15 pt, the bar moved
  sideways when it is wider than the screen, never shrunk to fit); a popup shows `tags` as chips and drops the
  coordinates for `coords: false`. `openId`/`openSeq` open a marker's popup (fanned
  first) — `ui.map.locate` with an `id`. A pin's `actions` are buttons in
  its popup (`onMarkerAction`); `test/wapp_map_markers_test.dart`,
  `test/map_cluster_index_test.dart`. Reuse the index for any map of many
  points (it has no Flutter in it).
- **The way to each node of the graph (`wapp_graph_scene.dart`)** — pure:
  `RnsGraphNode.links` (a line per bearer heard first-hand, `lineIfaces`),
  `waysIn` (every station a node hangs from), `pathUnknown`, and the
  synthesized anchors `RnsGraphNode.group` (`kUnknownPathId`, `shared:<a>|<b>`).
  `regroupByUplink` makes them, `visibleRnsNodes` opens clusters of up to
  `kOpenCluster` behind a station, `buildRnsScene` draws parallel lines with
  `EdgeStyle.offsetPx`. Reuse these for any view that shows who is reached
  through whom.
- **Map or graph behind one drawer (`wapp_drawer.dart`, `_drawerGraph`)** — a
  drawer screen that also holds a `$type:"graph"` group shows either view
  behind the same drawer; `extraControl` puts the switch button above the
  map's zoom control and the graph's recenter button, and `bottomInset`
  lifts both views' buttons (and the graph's bearer chips) over the drawer.
- **One place on a small map (`lib/wapp/geoui/widgets/place_map_field.dart`,
  `$type:"place"`)** — a still map of a few cached tiles with a pin and a
  label, a tap opening the place on a full `SlippyMap`. `PlaceMapField.parse`
  reads `{lat,lon,label?,zoom?}` or `"lat,lon"`; `worldPx` / `tilesFor` are
  the tile arithmetic of a fixed view (wraps the antimeridian). Use it for any
  record that happened somewhere instead of a "Show on map" button
  (`test/place_map_field_test.dart`).
- **The map with a drawer (`lib/wapp/wapp_drawer.dart`)** — a map screen with
  `"drawer": true` on its map group draws its `$type:"people"` screen (search
  box, chips, list) in a drawer over the map, the xprs.dev portal's layout:
  a bottom sheet of three heights on a phone (laid out at full height while
  it moves, at the height that shows once it settles, so the last row
  scrolls into view; Back folds it), a folding side panel on a wide screen.
  Below full a drag on the list moves the sheet (`_DrawerListPhysics` locks
  vertical scrolling), so a swipe up opens it to the whole screen; at full
  the list scrolls, a "Show the map" button brings it back to half, the map
  under it is kept but not painted. `"drawer-state": "half"` on the map
  group opens it there each time the page opens. `ui.drawer` moves it,
  `ui.map.locate` folds it. `_buildChipsField` there is the `$type:"chips"`
  field any list screen can carry. Mesh's Stations tab uses both.
- **Map framing in a wapp (`fit_box` in `apps/checkin/main.c`)** — a box
  of positions to a `ui.map.viewport` that fits it on a phone (about 340 px,
  latitude stretch allowed for). Frame "near me" first, "Show all" on demand.
- **`xprsCoarsePos` / `XprsSharedPosition` (core `xprs_shared_position.dart`)**
  — a position snapped to the centre of a fixed grid cell of the owner's
  radius, written with the decimals that size supports (XPRS.md 15.1) plus
  `acc:`. Use it for ANY position a station states about itself: a fixed cell
  leaks nothing more on the hundredth airing (a random offset would average
  out). A wapp gets the same value with `hal_xprs_position`.
- **`hal_xprs_follow_kind(kind, on)`** — a wapp that needs a packet type from
  anyone (check-in events, polls, offers) follows the TYPE: the core keeps it
  from every lane and asks archives for what is new, merged in one archive;
  the wapp reads `hal_xprs_history`. Never a wapp-side copy, never a wapp
  asking archives (docs/architecture.md, 2026-11-14).
- **`ui.map.locate` (wapp → host)** — switch to the map's screen and centre on
  one place: the "Show on map" of any list.
- **`ui.prompt` with `copy`** — a sheet with a Copy button: coordinates to
  paste into a navigation app, a file token, a link. `chips` add choices that
  come back as a `prompt` command (`prompt_id`, `prompt_value`). `confirm`
  and `cancel` name the two buttons when "OK" and "Cancel" are not what they
  mean (an invitation is "Join" / "Not now").
- **`ui.prompt` with `cycle`** — `{"label","values":[...],"next","back"}`:
  one value shown at a time with ↻ (next, wraps) and ↶ (back to the one
  shown before, a real history). The value on screen when the person
  confirms comes back as `prompt_cycle`. With `"more":true` the list has
  no end: near its end the host sends `prompt_more` (`prompt_id`), the wapp
  answers `{"type":"ui.prompt.cycle","id":<prompt id>,"values":[...]}` and the
  values are appended (never a loop). First used for a new group's X5
  callsign (`hal_xprs_group_candidates`, negative count = more, +
  `hal_xprs_group_create_as`).
- **`HostedMap` (`lib/services/hosted_map_io.dart`)** — the one source of
  map tiles: asks this phone's own station for its world map (`/api/services`
  `maps`; a station holding none borrows an archive's over Reticulum), reads
  the .pmtiles through the same visit a range at a time (`_VisitReadAt`),
  decodes on a long-lived worker, draws in the web map's black
  (`assets/maps/black.json`) and keeps PNGs on disk. Every range of the map
  it reads is kept on the device too (`_KeptReadAt`, `<map>/raw/`): turning,
  zooming or panning over an area read once asks the station nothing, and
  with nobody in reach the last map opens from those bytes (`_openKept`).
  Any other ranged file worth keeping off the grid can wrap its `ReadAt` the
  same way. `pickWorldMap` is the
  page's mapServedPick; `hostedSource` cuts a tile deeper than the map's
  detail from its ancestor. Any map uses it through `kHostedTiles` and
  `tileImageProvider`; no wapp names a tile server. A screen drawing tiles
  listens to `tilesChanged` (`HostedMap.opened`) and redraws when it rings:
  a tile that failed before the map could be read is asked again under a new
  key, and while anybody listens a failed open is retried on Reticulum's
  `uplinkUps`/`relayPeerFound`, at the latest after a minute.
- **The portal's station marker in Flutter (`SlippyMap._buildMarker`,
  `_Breathe`)** — chat_page.html `mapDotIcon` and `.mapdisc`: dot, your
  station (`filled`) white and ringed, live ring from `heard`, callsign beside
  from zoom 12. A new map of stations reuses `SlippyMap` markers rather than
  drawing its own.
- **`prefetchTiles` (`lib/wapp/geoui/tile_cache.dart`)** — draws and keeps an
  area's hosted tiles for off-grid use. Wapps reach it through
  `ui.map.prefetch`.

## Wapp building blocks (C, `../apps`)

- **`apps/alerts/util.c` / `util.h`** — strings, `YYYY-MM-DD_HH:MM:SS` time
  both ways, the little JSON the host speaks, one wire field (`al_field`) and
  the section 5 identifier (`al_id`, SHA-256 included), with no libc. The
  Check-in wapp builds the same file (`MODULE_SRCS := ... ../alerts/util.c`,
  `CFLAGS += -I../alerts`) instead of keeping a copy: reuse it the same way
  rather than copying it again.
- **`apps/checkin/tests/native/hal_mock.c`** — a mock HAL with a real
  zx store behind `hal_db_*` (`sdk/hal_db_zx.c`), an event queue, captures of
  `hal_xprs_send` / `hal_xprs_message` / `hal_media_fetch`, a station list and
  an archive answer, and a switchable callsign so one process plays both ends
  of an exchange. A start for any wapp test that needs storage and two sides.
- **`ChatViewField.nameOf` / `senderLabel(call)`** (`lib/wapp/geoui/widgets/
  chat_view_field.dart`) — the name a sender gave themselves, "Bea (X13SUZ)";
  set once by the wapp page from `XprsProfiles`. The rooms list uses it for
  its "CALL: text" previews.
- **`ChatViewField.distanceOf`** (same file) — how far a sender is ("38 km",
  "~9.0 km"), shown beside the name at the head of a run; set once by the
  wapp page to the core's `XprsDistance.textTo`, so every room and every
  sender that stated a position gets it, a Meshtastic node through a gateway
  included. A screen that wants a distance asks `XprsDistance`, never its own
  arithmetic.
- **`apps/hal/people_finder.h`** — the "find a callsign" picker every wapp
  includes (`pf_render`, `pf_pick`). A person's own name leads each row
  ("Bea (X13SUZ)") and a search matches it. `pf_hide_groups` drops X5 groups;
  `pf_people_only` keeps only people (`kind:user`), for a picker whose choice
  must sign something itself, such as an invitation to a closed group.
  Rows sort into three tabs, `People`, `Stations` and `Groups` (the screen's
  `tabs`), and besides who was heard, every tab has a "Found by name"
  section from `hal_xprs_names`: everybody known by a verified identity,
  which the core also asks its archives for. `pf_names_on = 0` for a picker
  that wants only who is in earshot; `pf_t_*` are the section words.
- **`hal_xprs_names` / `XprsNames.find` / `core.names`** — the one way to find
  a person, station or group by name. Never build a finder on
  `hal_xprs_stations` alone: that is who THIS device heard in the last hour,
  and the archives know everybody else (XPRS.md 12.9.4, 12.12.2).
- **`apps/checkin/ci.c`** — an operator command and its signed `t:result`
  as packets: build an ask, decide on an `xprs.command` row (signature verdict,
  `inRange`, freshness, rules), build a result whose optional fields go in
  order of worth while they still fit signed (`opt`). The pattern for any
  "ask a nearby station, get a signed answer" feature.

## App authoring

These components exist so the **App Creator** wapp
(`apps/app-creator/`) can let a user write, compile, and
install a new wapp without leaving xprs. They are deliberately
reusable: any future wapp that needs a syntax-highlighted editor, a
log surface, a compile pipeline, or a "write this into
`installedAppsStorage()` and rescan the launcher" step gets to drop
in the existing pieces instead of re-implementing them.

### CodeEditorField + LogViewField — GeoUI field types

**Files:**
- `lib/geoui/widgets/code_editor_field.dart`
- `lib/geoui/widgets/log_view_field.dart`
- `lib/widgets/syntax_highlight_controller.dart` (ported from the
  parent repo's `lib/widgets/syntax_highlight_controller.dart` — all
  languages the `highlighting` package supports are available,
  including `c`, `cpp`, `dart`, `javascript`)

**What they are.** Two new GeoUI field types wired into
`geoui_renderer.dart` at the `_renderFieldWidget` switch:

- `$type:"code"` → `CodeEditorField`: a monospaced `TextField` whose
  controller is a `SyntaxHighlightController`, wrapped in a dark
  container with a line-number gutter. The `language` attribute on
  the field block picks the highlight.js language id (`c`, `cpp`,
  `dart`, ...). `default` sets the initial source text.
- `$type:"log"` → `LogViewField`: a scrollable monospace list view
  backed by a `List<String>` stored in the GeoUI bindings map under
  the field name. Auto-scrolls to the bottom on each new line.

**Backed by a shared mutable list.** The list lives in the wapp
page's `_fieldValues` map under the field name. The host side
appends to it via `_drainOutbox` (`ui.log.append` handler) or
directly via the `_resolveLogBuffer(fieldName)` helper on
`_WappPageState`. The widget reads but does not mutate.

**Wapp → host protocol for log appends:**

```
{"type":"ui.log.append","field":"<field-name>","line":"..."}
```

The `field` key defaults to `output` if omitted, so most wapps can
just emit `{"type":"ui.log.append","line":"..."}` and rely on the
convention that the log group is called `output`.

**Seed defaults at load time, not at render time.** `_loadWapp`
walks every screen's block tree (`_seedFieldDefaults`) and writes
default values for every `field` descendant into `_fieldValues`
**before** the first build. `_renderCodeField` and `_renderLogField`
are therefore pure reads — they never call `widget.bindings.setValue`
from inside a `build` method (doing so would throw "setState during
build"). New field types that want defaults must either add them to
`_seedFieldDefaults` or rely on the existing string/num/bool /
`List<String>` paths.

**Don't forget:**
- `ui.log.append` lines render one per `List<String>` entry — pass
  the message pre-split, don't cram newlines in. `_logMultiline` in
  `wapp_page.dart` splits on `LineSplitter` for you if you have a
  multi-line blob.
- The log view's max height is hard-coded in
  `log_view_field.dart`. Bump it there if a log surface needs more
  screen real estate.

### WappCompilerService + CompilerBackend — the compile pipeline

**Files:** `lib/editor/wapp_compiler_service.dart`,
`lib/editor/wapp_compiler_backend_io.dart`

**What it is.** Thin singleton in front of a `CompilerBackend`
abstraction. A backend takes a source string + the calling wapp's
`pkg` and `workStorage`, produces a `CompileResult { ok, wasmBytes,
stdout, stderr, exitCode, durationMs, error }`. The service wraps
every call in a `MonitoredTask` (`compiler.compile`) so it appears
in the tasks wapp with wall-clock timing and success/fail counts.

**Backend:** `BundledCompilerBackend` on every native platform: the
app's bundled xcc (`assets/compiler/cc.wasm` + `usr.zip`, built by
`tool/build_compiler.sh`) on a worker isolate through `wasm_run`, with
`/usr`, `/work`, `/tmp`, `/hal` and `/sdk` mounted. Web gets a stub.

**Running any WASI command through `wasm_run`** (reuse this pattern, see
`BundledCompiler`): hand its bytes from `rootBundle` to a worker isolate
as `TransferableTypedData`; export its entry under another name than
`_start` (the builder runs `_start` itself, inside `build()`, before you
can listen); have it write its output to a file in a mounted folder
(captured stdio arrives only some time after the call returns); read the
exit code from the trap text (`exit status N`).

**Don't forget:**
- `CompileResult.failure` is the only error path — the service
  never throws. Callers check `result.ok` and surface
  `result.error` / `result.stderr`.
- The service caches nothing itself — callers are responsible for
  writing `result.wasmBytes` somewhere durable (the App Creator
  handler writes it to `<workStorage>/last_compiled.wasm`).
- `CompilerBackend.isAvailable` gates actual use; when the only
  backend is unavailable, the service returns a failure with a
  human-readable message. Don't silently fall back to a stub.

### WappInstallerService — install compiled wasm as a launcher wapp

**Files:** `lib/services/wapp_installer_service.dart`

**What it is.** Writes a new wapp directory under
`installedAppsStorage()` (`~/.local/share/xprs/apps/<folder>/`),
matching the on-disk layout the launcher's `_scanArchiveBody`
already knows how to read. Fires `WappLoadedEvent` on `EventBus`
so the launcher rescans without a restart.

**API:**

```dart
final result = await WappInstallerService.instance.installFromCompiled(
  id: 'user.xprs.my-first',
  name: 'My first wapp',
  description: 'A wapp I wrote inside xprs.',
  wasmBytes: compiledBytes,
  version: '1.0.0',          // default
  homeScreenJson: null,      // default: auto-generate a label screen
  overwrite: false,          // reject collisions unless explicit
);
```

Returns `InstallResult { ok, wappId, error }`. Collisions fail by
default — pass `overwrite: true` to replace an existing install.
Folder name is derived from the id's last dot-separated segment,
sanitised to `[A-Za-z0-9_-]`.

**Writes three files per install:**
- `manifest.json` — id, version, kind, description, tags, tick
  interval, `permissions: []` (sandboxed by default),
  `requires.hal: [log]`.
- `app.wasm` — the compiled bytes verbatim.
- `screens/home.ui.json` — caller-supplied or a default label
  screen that just says "Created with App Creator" so the wapp
  renders without errors when opened.

**Don't forget:**
- The installer does **not** validate the wasm. A broken
  `app.wasm` installs fine and fails at wapp-open time with the
  normal `WappEngine.load` error path. If that turns out to be
  painful, pre-validate by spinning up a throwaway `WappEngine` and
  calling `load`+`init` before the install (same trick the plan's
  "Run preview" follow-up will use).
- `WappLoadedEvent` is slightly overloaded — it originally fired
  when a wapp finished `module_init`, and the launcher subscribes
  to it for a different reason there. Using it for "rescan the
  launcher" works today but a dedicated `WappInstalledEvent` would
  be cleaner if we ever need to distinguish the two in the same
  handler.

### `_sendCommand` field forwarding — how actions reach compile/install

`wapp_page.dart` `_sendCommand(cmd)` now bundles a **scalar**
projection of `_fieldValues` under a `fields` key alongside the
command name:

```json
{"command":"compile","fields":{"source":"...","wapp_id":"...",...}}
```

Non-scalar entries (`List<String>` log buffers, etc.) are dropped
so log history isn't carried with every action click. Existing
wapps that only read `data['command']` ignore the extra `fields`
key harmlessly — backward-compatible.

Wapps that need the field values (App Creator is the first) parse
the nested object with the same C-side helpers `tester/main.c`
uses (`find_substr`, `extract_json_string_field`). The escaped
string values can be re-embedded verbatim into outgoing JSON
messages without un-escaping — host-side `jsonDecode` handles the
unescape on the other end. See `apps/app-creator/main.c`
for the reference implementation of a field extractor.

## Radio

### A three-valued capability probe — `Ble5Bus.supported()` / `supportKnown`

`reticulum-dart/lib/src/connections/bluetooth/ble5_bus.dart`,
`android/.../Ble5.kt` (`isSupportedOrUnknown`), re-asked by
`BleService._supportWatchdog` (`lib/connections/bluetooth/ble_service_io.dart`).

A permanent question ("does this chip do extended advertising?") asked of a
subsystem that is switched off gets a wrong answer, not no answer: Android
returns `false` to every LE capability call while the adapter is not ON. The
pattern is: native answers `true` / `false` / `null`, the Dart side caches only
a non-null answer and exposes `supportKnown`, and one existing heartbeat
re-asks while it is unknown, paced (a platform-channel round trip, 10 s) and
logged once. The same shape fits any plugin-backed capability that depends on
a radio or service being up at the moment it is asked: WiFi-Direct support,
the USB host, location providers. Do not add a timer for it — hang it on the
tick that already exists (`_onServiceTick` / `_dartTick`), as the scan and
GATT watchdogs do.

### Keep the best wish while waiting — `MeshService.start` / `_wishAdvertise`

`lib/services/mesh/mesh_service.dart`. A start that has to wait (here: for a
callsign) and is called several times meanwhile must remember the strongest
request, not the latest argument, and consume it once when it finally runs.
Capturing the argument in the retry timer, or a listener passing the current
state back in, both started the node weaker than the radio could do. Reuse the
shape anywhere a retry timer captures a boolean that another path may raise
before the timer fires.

### Once per off episode — `RadioEnvironment`

`lib/connections/bluetooth/radio_environment.dart`, driven by
`BleService._environmentWatchdog`. A system switch the app cannot flip
(Location Services, the Bluetooth adapter) is probed on a paced heartbeat and
the person is told once when it goes off, nothing while it stays off, and
again only after it has been seen on; an unanswered probe (null) changes
nothing, so a timeout mid-episode is not read as good news. Pure, no platform
code, three tests. Reuse it for any "tell them once" on a boolean the app
polls: a lost uplink, a full disk, a revoked permission. The message itself
goes through `NotificationService` with a `tag` per switch, scope `both`, so a
headless phone shows it in the tray.

## Languages

### `tr()` / `trn()` and `CoreI18n` — the core's translations in the wapps' shape

`lib/services/i18n/core_i18n.dart`, resolver `lib/services/i18n/i18n_context.dart`
(moved from `lib/wapp/`; a shim keeps the old import working), files under
`assets/lang/<code>/<area>.json`, checked by `tool/i18n_check.dart`, guarded by
`arch_guard`'s `no-raw-ui-string`. Plan and conventions: `docs/plan-i18n-core.md`.

- A screen reads `tr('area.subject')`; placeholders are `{name}` passed as a
  map; plurals are `trn('area.subject', n)` over a `.one`/`.other` pair.
- The language is the Settings choice, else the OS locale; the tables load
  once at boot and reload on `LocaleChangedEvent`; the root widget rebuilds
  once per change via `CoreI18n.instance.revision`.
- Adding a language is a folder under `assets/lang/` plus one line in
  `pubspec.yaml`; Settings lists the folders it finds. A language names
  itself (`settings_page.dart` `_languageName`), never translated.
- Converting a screen: every person-facing literal to a key whose first
  segment is the area file; English verbatim into `en/<area>.json`; the four
  translations with `_meta.reviewed: false` until a person reads them; then
  add the file to the `no-raw-ui-string` rule's `appliesTo` so it cannot
  regress. Rows named by a runtime key (`tr('permissions.${item.key}.title')`)
  are listed by the checker as dynamic, so keep their prefix stable.
- Logs stay English (diagnostics); notifications, dialogs, SnackBars and
  labels are translated at the call site.

### `trBytes()` / `trDecimal()` — one byte formatter, in the person's language

`lib/services/i18n/format.dart`. Replaced four private copies (settings, the
GeoUI gallery, the media view, the node-role API); those keep their names as
one-line delegates so callers did not change. Unit names (`Ko`, `Mo` in
French) and the decimal mark are `common.unit.*` and `common.decimal` keys.
Never for the wire: XPRS.md 4 fixes `.` on the air. Write any new size or
decimal shown to a person through these, not with `toStringAsFixed`.

### `trSchedule()` — wording a library's structured value in the app

`lib/services/i18n/schedule_text.dart`. reticulum-dart's `describeSchedule()`
builds English and stays (it is the library's, and it feeds logs); the app
words the same public `DutyTerm`/`WindowTerm` values from `hardware.json`
keys. The pattern for any library that returns a sentence: read its
structured value, keep the library free of the app's languages.

## Identity

### `XprsSelf` — which of the operator's names a packet goes out under

`lib/services/xprs/xprs_self.dart`. An operator holds the X1 their key
derives (the profile's base and folder, never changes) plus up to four issued
callsigns, one per jurisdiction (`IwiProfile.licenceCallsigns`), one of which
is active (`licenceCallsign`, kept as the name for "the one on the air").
Ask `XprsSelf`, never compare against `wireCallsign` by hand:

- `isMine(call)` — one of our names (signing, receipts, "addressed to us").
- `forPeer(peer)` — the `f:` for a 1:1: the callsign that conversation keeps,
  else the active one. A conversation keeps an issued callsign it began
  under; one addressed to the X1 follows the active.
- `noteInbound` / `noteOutbound` — called at ingest delivery and at send.

Storage is per profile (`PreferencesService.xprsConversationCallsigns`),
bounded at 256 peers, least recently used first; the rule is tested with an
injected profile (`test/xprs_self_test.dart`). Wapps never see any of this.

### `CallsignInputFormatter` — a callsign field an Android keyboard can type into

`lib/profile/callsign_input.dart`. Never rewrite text the keyboard is still
composing, and never change case in a formatter: that made the profile's
callsign field untypeable on Android. Pair it with
`keyboardType: TextInputType.visiblePassword`, `autocorrect: false`,
`enableSuggestions: false`, `textCapitalization: characters`, and normalise
with `xprsNormaliseCallsign` when the value is used.
`test/callsign_input_test.dart` drives a field with composing updates.

### `PeopleBook` — what the owner calls somebody, and where they think they are

Core `services/people/people_book.dart` (app shim `lib/people/`). The
owner's private notes on other people,
the way a phone's contact list is: a nickname, a note, up to eight tags and a
probable place (a point and a radius in km), kept in `people_book.zx` in the
profile's wapps data folder and never aired, stated or served. Every person
gets an X1 from a key generated here (`NostrKeyGenerator`, as a profile's),
so somebody who never runs XPRS (a Meshtastic node, a neighbour heard on a
repeater) has a handle; the IDs they are met under (callsigns, `MT…`,
`MC…`) are attached, and attaching one another record holds merges the two.

- `nickFor(anyId)` — two map lookups, cheap enough per bubble. The chat's
  `ChatViewField.nameOf` asks it first, then the name the sender signed.
- `people(tag:, query:)`, `tags()` — filtering and the tag suggestions.
- `create(knownAs:)`, `save`, `attach`, `merge`, `remove`.
- `revision` (an `Observable`; `.listenable` in a widget) — redraw names
  when it moves; never re-read on a clock. Wapps hear `core.people`.
- Wapps: `hal_people_get(id)`, `hal_people_find(tag, query)` with
  `"permissions": ["people.read"]` in the manifest; `PeopleBook.forWapp` is
  what they get (never the key).

Screens: `PersonPage.open(context, anyId)` (any name tapped anywhere),
`PeoplePage.open(context)` (the list, from the side menu behind the top-left icon, next to Settings), and
`MarkPlacePage.open(...)`, the app's `SlippyMap` with `placeOnTap`: a
normal map, a fixed 5 km circle (`MarkPlacePage.radiusKm`) put by a tap,
opened already marked at the likeliest place at zoom 12, kept on back with
no Save; not a map of its own.
core `test/people_book_test.dart`, `test/person_page_test.dart`, `test/hal_permissions_test.dart`.

### `XprsBridges` — who this device is on Meshtastic, MeshCore and LXMF

Core `services/bridges/` (docs/plan-bridges.md), screens in the app's
`lib/bridges/bridges_page.dart` (drawer: Bridges). One implementation for
the app and the server:

- `BridgeIdentities.newMeshtastic` / `newMeshcore` — a random node number
  (never 0–3 or the broadcast) with an X25519 pair, an Ed25519 pair;
  `importMeshtastic(node, base64Key)` brings an existing one INTO the device;
  `parseNodeNum` takes `!a1b2c3d4`, `MTA1B2C3D4`, hex or decimal.
- `BridgeNames` — the firmware bridges' name rules: `meshtasticLong` (39
  bytes), `meshtasticShort` (last 4 of the callsign), `meshcore` (19 of
  nick, 31 bytes), `lxmf`; a chosen name keeps the callsign once at the end;
  `cutBytes` never splits a UTF-8 character.
- `XprsBridges.instance` — keeps them in `bridges.zx` in the profile's own
  folder (`activeProfileRoot()`), created at `start()` and on a profile
  switch; `state()` is the public halves only (the same JSON the page and
  `/api/admin` `bridges` read); `renew`, `importMeshtastic`,
  `setCustomName`, `addOtherNode` / `removeOtherNode` / `setScope` (the
  profile's stated identities, XPRS.md 6.3.3); `act({"action":"bridges.*"})`
  for hosts with no screen; `revision` to redraw. It sets
  `RnsService.lxmfDisplayName` and calls `lxmfNameChanged()` once per real
  change of the LXMF name.
- Private keys never leave: nothing returns them, and the admin API answers
  only an owner of the station who administers it.
core `test/bridges_test.dart`, app `test/bridges_page_test.dart`.

## Routing

### A file from the best holders first — `XprsFileFetch.fetch(lastResort:)`, `xprsArchiversByLink`

Anything that fetches a file and has a source it would rather not use
(the sender's phone, a metered archive) passes it as `lastResort`: it is
asked only when every other holder refused, or none said `202` within
`XprsFileFetch.lastResortGrace`, and a `m:try` naming it waits too. The
order of a person's archives is `xprsArchiversByLink(holdersFor(call))`:
those whose `t:observation` says `uplink:cellular` or `plan:limited` go
last. Used by the chat reader (`MediaFetch._runFromArchivers`) and by the
archives copying each other (`XprsAttachmentCopy`); archiver.md,
"Attachments of public messages".

```dart
XprsFileFetch.instance.fetch(
  archiver: archivers.first, shaHex: sha, selfCallsign: me, ext: ext,
  lastResort: [...metered, senderCallsign]);
for (final c in archivers.skip(1)) {
  XprsFileFetch.instance.fetch(archiver: c, shaHex: sha, selfCallsign: me);
}
```

### Injected sends — `XprsMailbox`, `XprsForwarder` (and the simulation that runs them)

A core routine that decides WHERE a packet goes must not reach for
`RnsService` or a bearer itself: it takes its sends and its evidence as
function fields with device defaults, so the whole decision runs in
`test/support/mail_relay_sim.dart` against a virtual air.

```dart
class XprsForwarder {
  Future<bool> Function(String call, String wire)? sendTo;  // the lane
  bool Function(String call)? canDeliver;                   // the evidence
  List<String> Function(String call)? holdersOf;
  List<GossipSighting> Function(String call)? sightingsOf;
  Future<bool> _send(String g, String w) => (sendTo ?? _deviceLane)(g, w);
  void debugReset();                       // forgets state AND the seams
}
```

`XprsMailbox` (`sendTo`, `reachable`, `held`, `holdersOf`, `publish`; now in
`../core`) is the original; `XprsForwarder` (`lib/services/xprs/xprs_forwarder.dart`) follows
it, and `mesh_service.dart` is the one place both are wired to the device.
Reuse this shape for anything whose failure only shows between machines (a
fetch that follows `m:try`, a deposit, a release): test it on the bench first,
and keep `debugReset()` clearing the seams so one test's lane never leaks into
the next.

### `GossipSighting.live` — the two layers, told apart on the read

`XprsGossip.whereIs(call)` returns L3 rows (`live: true`, inside the 24 h TTL,
applied on the read) before L2 visits (`live: false`). A router sends to EVERY
live gateway and to only the freshest visit, and only when nothing is live;
anything else that routes by gossip should read the flag rather than re-derive
it from timestamps.

### `xprsComposeObservation` + `XprsHearsReporter` — one reachability claim, and when to say it

`lib/services/xprs/xprs_observation.dart`. The composer builds this station's
`t:observation` for one radio (`link:`, `hears:` cut to a budget with `peers:`
the true count, `mail:`, `lx:`, uptime, `serve:`, signed, signature room
reserved before the fit). `MeshService._observation` wraps it with the
device's values; the LAN beacon and the archive deposit are the same packet
against different budgets. The BLE beacon still has its own builder because
its placeholders are sized to the advert ceiling — fold it in when touching
it. The reporter is a pure "is a report due" (new station at our ear → now;
else on a period; never under a minute), reusable for any claim that should
go out on change-or-period without a timer per station.

### `XprsFetch` — ask the archives for one station's words, following the answers

`lib/services/xprs/xprs_fetch.dart`. `requestStation(call)` opens one fetch
per callsign (ten-minute throttle, skipped in earshot), asks the archive that
answered last time, then the chosen ones, follows a `404 m:try` one hop,
continues a `206` a few pages, and closes. Three things to reuse rather than
rewrite:

- **"what you asked for, you keep"**: `XprsIngest.askedFor` is a predicate the
  funnel consults at admission; a row it claims goes on the followed shelf.
  Any other on-demand ask (a device's readings, a group's log) can plug the
  same predicate instead of inventing a shelf.
- **the poller/fetch handshake**: `XprsCatchup.busyWith(archiver)` and
  `externalBusy` keep two askers on one station from superseding each other's
  replay at the responder.
- **one-shot wakes, never a poll** (`_wake`): a fetch schedules one Timer per
  ask (its grace) and nothing while nothing is open — the shape the
  `no-sub-minute-poll` guard rule wants for any user-triggered exchange.

`requestKey(call)` is the same walk for a station's `t:identity`
(`cmd:history kind:identity`, XPRS.md 12.12.1): one page, not skipped in
earshot, keyed apart from the message fetch so both can be open. Anything that
needs ONE kind of record about a station from the archives (a mailbox
declaration, a service announcement) is a new `kind` on `_request`, not a new
fetcher.

### `XprsKeyWait` — words that wait in the core for something to arrive

`../core/lib/src/services/xprs/xprs_key_wait.dart`. A direct message that
cannot be sealed yet (no key) is kept in the profile's encrypted store under
a HELD id of the §5 shape, the key is looked for (seam `ask`), and on
`keyLearned` it is sealed and sent (seam `seal`), the wapp hearing
`xprs.status.tx` with `newId` so its bubble moves. `release(id)` takes it
back without airing anything (reached through `hal_xprs_withdraw`). Reuse the
shape for any send that is blocked on a fact the core will learn later: hold
under a provisional id, report the real one when it goes, persist, bound,
expire, and let the person take it back.

### `MessageInfoPage` + `MessageInfoBus` — a message's Info, as a page

`lib/wapp/geoui/widgets/message_info_page.dart`. Opens at once from the
bubble's map and fills in when the wapp answers `ui.convo.info` (the host's
`_drainOutbox` publishes it on `MessageInfoBus`). Sections: privacy, the
words and their versions (`EditHistoryList`), who and when, the route (the
relays in `via:` as a chain), signature and sealing, delivery, the raw wire.
Any view that shows a message (`ChatViewField` does) opens it with
`MessageInfoPage.open(context, m, ...)`; a wapp that sends no details still
gets the page from the bubble alone. The wapp side is `info_publish` in
`apps/chat/main.c`: its stored row and versions, plus the core's archived
packet by id (`hal_xprs_history {"id":...}`).

### A conversation's notifications switch — the row's `muted` flag

A wapp that lets a person silence a conversation states it as `"muted"` on
its `ui.convo.upsert` row. `ConversationStore.upsert` takes it, and the
existing gates do the rest in both engines: `mayNotifyFor` drops the
`notify`, `totalUnread` leaves the room out of the app badge, and its own
row still shows its count. `RoomsField(onToggleNotify:)` draws the switch,
in the row menu and as the open room's header bell (`_notifyButton`), and
the page sends `<field>_notify` with `<field>_convo`. Chat keeps the choice
in `rooms.notify`, where NULL means "as the room it belongs to"
(`room_notifies` in `apps/chat/room.c`: a folder follows its group, a folded
Telegram group the XPRS group, and a room of its own is on everywhere but
`#GLOBAL`). `room_notifies` is the one answer for the notice, the launcher
count and the row; ask it, never the column. A muted row's count is drawn
with `ChatPalette.quietBadge`. Any other wapp gets the same switch by
stating the flag and answering the command.

### "Mark all as read" on a row's menu

`RoomsField(onMarkRead:)` adds the entry and hands back the room and the ids
of the folders below it. The page sends `<field>_markread` with
`<field>_convo`, and marks what the bell and the shade hold about those rooms
as seen (`NotificationService.markSeen(source, convo:)`). The wapp owns the
counts: Chat's `room_mark_read` (room.c) zeroes the room and what belongs to
it (folders, a room folded into it), reading only rooms that hold unread, and
restates each row. A wapp that ignores the command loses nothing.

### A conversation on the bell: one row — `StoredNotification.rowIdOf`

A notification that names a conversation (`convo`) is kept on the bell under
the conversation, not per message: newest words, `count` since it was read,
`last` (the identity of the newest, which a system-shade tap carries). Any
wapp gets this by sending `convo` with its `notify`; nothing is chat's own.

## Archive admission

- **`XprsIngest._isRoomTalk(p, bearer)`** -- "is this a room's conversation,
  heard within its scope": undirected message or reaction, and
  `xprsReachAdmits(xprsScopeReach(p), xprsBearerReach(bearer))`. The same
  test `XprsArchive._reachOf` applies on read; anything that decides whether
  a row belongs to Local/Regional/Global should call one of these two rather
  than parse `scope:` itself (the firmware's `xprs_scope_reach_wire` and the
  web page's `scopeRoom` are the same rule in C and JS).
- **`XprsArchive.query(room:)`** -- one chat room by the scope before `m:`,
  reached from the web chat as `room=` and from a wapp as
  `hal_xprs_history {"scope": ...}`. Ask a room at a time; never ask for the
  newest N of everything and sieve.

## Drawing in the order things were said

- **`_placeOf(messages, row)` in `conversation_store.dart`** -- where a bubble
  that states its `ts` goes: after the last row said no later than it, never
  past a row that states no time. The web chat's `render()` does the same with
  `data-ts`, and the Chat wapp opens a room `ORDER BY ts, seq`. Any list that
  can receive rows out of order (an archive replays newest first) should place
  by the sender's time this way rather than append.
- **The same rule for a list's summary line**: any "latest" preview over
  sender-time ordering follows the newest said, not the newest arrived. The
  Chat wapp's `room_admit` lets a live arrival set the room's `last_line` only
  when nothing newer is held.
- **Late words: marks and a jump** -- a live arrival said before the newest
  message held is counted and rung like any other, and its room keeps a mark
  on it (`marks` table, `room_marks_emit` -> `ui.convo.marks`). Any wapp that
  draws with `ChatViewField` gets the rest by sending that message:
  `ChatViewField.marks` shows an up-arrow button over the list that jumps to
  the oldest unseen mark, `onAround` asks the wapp for the rows down to one it
  does not hold (chat: `rooms_around`, `room_around`), `onMarksSeen` reports a
  marked bubble once it has been on screen (`rooms_seen`), and `takeJump`
  lands on one message (`ui.convo.jump`, from a notification whose `view` is
  `msg:<mid>`). `_scrollToMid` is the bounded scroll-to-a-lazily-built-item
  loop to reuse for any "jump to message" (replies, search hits, mentions).

## Folders the format can find (XPRS.md 7.7.2, 7.7.3)

- **`lib/services/xprs/xprs_folder.dart`** -- `xprsListingBuild/Parse` (the
  XFL1 listing, deterministic), `xprsDescribeMember` and `xprsDescribeFolder`
  (the signed `t:file` packets), `xprsFileRefOf`/`xprsFileShaOf` (both forms
  of a reference), `xprsBytesOf` (a byte `qty`), and `XprsFolderPublisher`,
  which stores, holds, airs and deposits with every effect injected. Anything
  that publishes a set of files for others to find by a person's key goes
  through it; the firmware folder is the first user
  (`POST /api/xprs/folder/publish`).
- **`xprsFmtTs`** in `xprs_vocab.dart` (now in `../core`): the inverse of `xprsParseTs`.
  `XprsCatchup._ts` and `XprsFetch` predate it and could use it.
- **`RnsService.addFileSource`** -- serve a `DiskFolderSource` (or any
  `FileSource`) over the `xprs/files` link lane without restarting the node.
- **`FirmwareMirrorService`** (core `services/firmware/firmware_mirror.dart`,
  shim at `lib/services/firmware_mirror_service.dart`; started on every host,
  app and server, by `startFirmwareMirror()`)
  -- the shape for "keep a published set of files and offer them":
  `FirmwareFeed.parse` believes a document only through signatures, the
  service's fetch, download, hash, hold, air and deposit are seams, and the
  images are served through `RnsService.addFileSource(DiskFolderSource)`.
  It re-airs a signed original through `XprsPublisher.relayedBy`, so its own
  name rides in `via:` and a listener can name it as a holder.
  The next mirrored set (wapps, maps tiles) should reuse it or
  `AppReleaseMirror` below.
- **`AppReleaseMirror` / `AppReleaseFinder`** (core
  `services/updates/app_release_mirror.dart`, shim
  `lib/services/update_mirror_service.dart`; every server, always-on archive
  and opted-in device, `startAppReleaseMirror()`) -- a web feed mirrored to
  disk (streamed, sha-checked, newest N per channel kept), served by digest,
  and announced as signed `t:file ... tag:<word>` records left with the
  archives; the finder asks archives `kind:file only:<them>` and fetches from
  the holders. Every effect is a seam (`test/app_release_mirror_test.dart`).
- **`XprsRnsLink`** (core `terminal/client/xprs_rns_line_io.dart`) -- a proven
  Reticulum link to a station for a program without the core running: with
  `StationVisit(link.call, stationLinkCarrier(link.link))` it has the whole
  station API, files in parts included. `XprsSelfUpdate` and the terminal line
  of the `xprs` command are on it.
- **Publisher-signed files** (core `app_release_signed.dart`:
  `appReleaseSignedAssets`, `appReleaseDescription`; signer: the firmware repository's
  `tools/scripts/sign_app_releases.py` beside `publish_folder.py`) -- one signed `t:file tag:update` per published file,
  verified against the pinned key, relayed unchanged; any holder's bytes are
  then checked against the digest it names. The firmware folder is the same
  shape (`FirmwareFeed.parse`). Reuse it for anything the project publishes
  that stations pass among themselves.
- **`RnsService.fetchContentAddressedToFile(sha, path, size:)`** (core) --
  a large file by digest straight to disk, pieces from several holders,
  resumable (`<path>.part` + `.part.have`), hashed off-thread. Built on
  `fetchByPiecesToFile` (core `folders/piece_hashes.dart`) and
  `FileTransferNode.fetchFilePiecesTo` (reticulum-dart). Use it for anything
  over a few MB instead of `folderFetchBytes`/`fetchContentAddressed`, which
  return the whole file on the heap.

- **`XprsHistoryServer.freelyServed`** -- a host-supplied predicate over a
  digest that lifts the 31.2 stranger budget for `cmd:file` on files held for
  everyone (the firmware mirror sets it in `startFirmwareMirror()`). Reuse it for any
  other public, content-addressed set a device offers on purpose, instead of
  a second budget or a special-cased command.

## Talking to a station over its USB cable

### `claimOverConsole` — a line-oriented session on a booting station's console

**File:** `lib/services/flash/station_console.dart`

Written against `SerialPort` alone, so it runs on whichever isolate holds the
port (the flash worker on Linux, the main isolate on Android). It waits for
the firmware's banner (`XPRS station <call>`), sends `cfg` lines a few bytes
at a time (an older image reads its console a character per UI tick and the
USB-JTAG ring drops a line written in one go), matches each answer the way
`xcfg_console` prints it, retries a line the board refused, and reopens a port
that vanished on the reset. Its text buffer is bounded at 8 KB because it is
scanned per read.

### Android's USB bridge reads all the time, as Linux does

**File:** `android/app/src/main/kotlin/com/xprs/app/UsbSerial.kt`

Every open port has its own reader (`startReader`) draining the IN endpoint
into a bounded 64 KB buffer (`Rx`); `read`, `readFrame` and `flush` take
from that buffer. A running XPRS board logs to the same port: with nobody
reading, its send buffer filled, its console stalled, and `cfg` lines were
refused. Anything new that reads a cable on Android reads `Rx`, never
`bulkTransfer` on the IN endpoint itself.

### `thingPictureProvider` — a picture by URL, kept on disk

**File:** `lib/wapp/geoui/thing_image.dart` (`_io` / `_web`)

An `ImageProvider` for an https picture (a board's photo from the firmware
catalogue), cached under the app's support folder by the URL's sha256,
read back streamed and capped at 4 MB. `thingImage` in `avatar_image.dart`
uses it; the tile cache serves only hosted map tiles.

Anything else the core needs to tell a station over the cable it already
holds (WiFi for a board no radio can reach yet, a pinned key) should be one
more `_ask` here, not a second console reader. `FakeConsole` in
`test/flash_console_claim_test.dart` answers like the firmware and is the
fixture to reuse.

### `readStationOverConsole` and `setUpOverConsole` — who is on the cable, and its settings

**File:** `lib/services/flash/station_console.dart` (core)

The same `_Console`, two more sessions. `readStationOverConsole` reads a
booting board's banner and `cfg get` of its owner, name, WiFi network, time
zone and hotspot into a `ConsoleStation` (never the key or WiFi password).
`setUpOverConsole` writes a `ConsoleSetup`: settings in XPRS.md 11.10's
setup words (`nick`, `zone`, `ap`, `ssid`, `pass`, `wifi`, `nsec`) mapped
to `cfg` lines and read back as saved; `ConsoleSetup.problem()` refuses a
value before anything is written. `FlashService.setUpDevice` and
`writeBoard(settings:)` run them where the port lives, then restart the
board and read it again. A wapp reaches them through `hal_flash_setup`.
Anything else a station should be told over the cable belongs in
`ConsoleSetup`, in 11.10's words, not in a new verb.

### A list whose sections fold (`collapsed` on a people section)

**File:** `lib/wapp/geoui/widgets/people_view_field.dart`

In the `"layout": "headers"` people list, a section that carries
`"collapsed": true|false` gets a tappable header with its count and a
chevron. The tap answers at once and the host sends `<field>_fold` with
`<field>_id` = the section title; the wapp keeps the choice and says
`collapsed` again on its next push (Devices keeps it in its key-value
store, `fold.<title>`). Use it for any list that can grow past a screen
(hundreds of stations, equipment, contacts).

### The owner's station API: `XprsStationApi`, `zd:` items, `xprsNetKind`

**Files:** `lib/src/services/xprs/xprs_station_api.dart`,
`xprs_station_facts.dart` (core); the contract is firmware
`docs/station-api.md`.

An owner's `cmd:zcaps`, `cmd:znet`, `cmd:zstore`, `cmd:zrestart`, answered
by a phone, a desktop or a server the way a board answers them, with the
`cmd:zdiag` gate (owner, signed, direct, within 300 s). Anything more an
owner should be able to ask a station is one more `z` command here, its
data in `zd:` items, never a new key in XPRS.md.

- `xprsZdItem(name, parts)` / `xprsZdParse(v)`: `name=part/part,...`
  with `%XX` for what would break the list. Any private data list on the
  wire can use it. The wapp side is `dv_zd_next` / `dv_zd_part`
  (apps `devices/wire.c`).
- `XprsStationApi.pages(head, items)`: a list of items as `t:result`
  pages that each fit a packet with its signature (`206`, last `200`).
- `xprsNetKind(iface)`: an interface name on any system as `hotspot`,
  `wifi`, `cable`, `usb`, `vpn`, `cell`, `other`, or null for virtual ones.
  The app's `shareInterfaceRank` is built on it; never keep a second
  name list.
- `xprsNetAddressItems()`, `xprsVolumeItems(name, path)`,
  `xprsWifiItems()`: every address with its prefix, a filesystem's total
  and free (`df`), the WiFi joined. Nothing on the web.
- `XprsArchive.shares()` (rows and bytes by shelf, from the counters) and
  `clearStrangers()` (other people's undirected rows only).

### A prompt that opens a link (`open` on `ui.prompt`)

**File:** `lib/wapp/wapp_page.dart` `_showWappPrompt`

Beside `copy` and `qr`, `"open": "<http(s) url>"` adds an Open button that
hands the link to the system browser (`openExternalLink`). Devices uses all
three for a station's web page at one of its addresses; use it wherever a
wapp shows a link somebody may want to follow, copy or scan.

## The app's half of the core (lib/boot/)

The core (`../core`) asks this app for platform things only through
`CoreHost`; these are the answers. Reuse them; add a new answer here, never a
Flutter import in the core.

- **`lib/boot/core_host_app.dart` `wireCoreHost()`** — the one place every
  seam is wired, at boot before any core service starts.
  `routeCoreNotification()` maps a core topic (`core:nostr`) to the wapp that
  shows it; extend `coreNotificationWapps` rather than naming a wapp in core.
- **`lib/boot/core_stores_app.dart`** — `SharedPreferencesStore`
  (KeyValueStore), `FlutterSecureStore` (SecureStore), `BundleAssets`
  (AssetSource). Tests get the first and last through
  `test/flutter_test_config.dart`.
- **`lib/boot/power_app.dart`** — `BatteryPlusSource`, the tier push to the
  native service, and the lifecycle observer that feeds `PowerState`.
- **`lib/boot/radio_app.dart`** — `AppAdvertRadio` (Ble5Bus + BleService).
- **`lib/util/observable_listenable.dart`** — `observable.listenable`: a core
  `Observable` as a Flutter `ValueListenable` for `ValueListenableBuilder`
  (one cached adapter per value, so builders see a stable object).
- **`lib/wapp/wapp_notes.dart` `publishWappNote()`** — a wapp's `social.note`,
  for the page and the headless engine alike; the page asks for the preview
  thumbnail.
- **`lib/services/i18n/flutter_locales.dart`** — CoreI18n's language as
  Flutter `Locale`s for MaterialApp.

## Browser interop that compiles under dart2js AND dart2wasm

- **`third_party/wasm_run/lib/src/web/js_helpers.dart`** — `dart:js_interop`
  helpers used by wasm_run's browser half: `jsifyMixed` (Dart lists/maps/
  primitives/typed data to JS, JS values passed through, other Dart objects
  boxed), `dartifyJson` (JSON-like JS to Dart, numbers to `int` when integral,
  a `BigInt` kept as the JS value), `jsNumberToDart`, `jsBigInt`, `jsString`
  (works on primitives such as a BigInt), `objectAssign`, `objectKeys`,
  `jsIsArray`. Reuse these patterns (or lift the file) for any new web-only
  code instead of `dart:html` / `dart:js_util` / `package:js`, which dart2wasm
  cannot compile. Key a conditional import on `dart.library.js_interop`, not
  `dart.library.html` (false under dart2wasm), and put any
  `if (dart.library.io)` first.
- **`third_party/wasm_run/lib/src/wasm_bindings/_wasm_js_web.dart`** —
  extension-type bindings of the WebAssembly JS API
  (`WebAssembly.Module/Instance/Memory/Table/Global`, `compile`,
  `instantiate`).

- **This phone as a station** (Mesh wapp, core `StationHost`/`StationShare`):
  the wapp reads `hal_station_read {"get":"host"}`, flips
  `hal_xprs_set_pref("hostStation=…")` and asks the host to pick and share
  with the message `station.share {kind, pick?}` (`_handleStationShare` in
  wapp_page.dart: `pick:"folder"` opens `FileFolderPicker` in folder mode and
  `_filesIn` lists that kind's files under it, the album named after the
  folder; otherwise the system file picker and a name; then `StationShare.add`).
  Reuse the message from any wapp that wants "share this folder". Station
  moderators: `station.manage {action: appoint|dismiss, member}`
  (station_rooms.dart, the admin API), read back in `{"get":"host"}`.

## One writer for a setting the API and a page both change

`applyArchiverSettings(Map data, {legacy})` (`lib/services/xprs/
archiver_settings.dart`) is the only place the archive's preferences are
written; the Archive page and `POST /api/xprs/archiver` both call it with the
keys they change. Copy the shape for any setting with side effects (a service
to restart, a policy snapshot to reload): a page and an API that each did the
writes themselves drifted apart within weeks.

## Retiring a bundled wapp whose job moved into the app

`_retireWapp(name)` (`lib/launcher/seeding.dart`) removes an installed copy,
its data and its autostart, keeps a user-modified copy, and leaves the name in
the offered sets so seeding never reinstalls it. Register a one-line wrapper
as a sequential boot task (see `retireArchiverWapp` in `lib/main.dart`).
Removing the `.wapp` from `assets/wapps/` alone only stops new installs.

## The black-and-white theme (`lib/launcher/app_theme.dart`)

`xprsTheme()` is the app's only ThemeData and `xprsMonochrome` its scheme,
written by hand (no seed, so no lavender tints): white accent, grey
containers, red only for errors. Painters and charts take their inks from
`Theme.of(context).colorScheme`, never from their own greys.

## Charts without a library (`lib/launcher/archiver_charts.dart`)

`BarChart`, `LineChart`, `Sparkline` and `SplitBar`: CustomPainter charts in
theme inks, one series each, with touch-to-read values. Reuse them for any
small stats panel before adding a chart dependency.

## A daily log of live counters (`lib/services/xprs/archiver_stats.dart`)

`foldArchiverReading` turns in-memory counters (which reset at every launch)
into one persisted row per day: deltas within a process, a reset counted
whole, snapshots overwritten, at most N rows. Copy the pattern for any other
"last 14 days" view; sample hourly, never per event.

## Who visits a station's page (core `station/station_visitors.dart`)

`StationVisitors` counts visits at the visitor door (`WebChatApi.onPeer`,
`onProven`): a visit is a peer's first request after 30 min of silence, named
when the visitor proves their key, owners and `self` not counted; 14 days,
the 300 most recent named visitors, saved a minute after a change in the
station's settings store, told on `core.visitors`. A wapp reads it with
`hal_station_read {"get":"visitors"}` (names from PeopleBook / profiles).
Reuse it for any "who came, how often" figure about this station rather than
counting in a wapp. The Homepage wapp draws it as a `stats` strip (a wide
tile with a 14-day `spark`) over a people list.

**Is this station somebody's?** `GET /api/admin` answers `owners` (the
existing `WebChatApi.stationOwners`, XPRS.md 11.9) beside `admin`. Ask
"is X1… running this station" with both (xprs.dev `shell.js` `runBy`), never
`admin` alone: a phone has owners from its first start and an administrator
only once somebody claims it on the page.

**What the visited station does not hold, read where it is** (xprs.dev
`shell.js` `elsewhere()`): a file's 404 `try` names its holders; a torrent's
`history?room=<X6>` 404 is asked again at the devices `groups?g=<X6>` names
(its key's `t:mailbox hold:`), and those holders serve its files and
thumbnails for the rest of the visit. Files are taken only when their bytes
hash to the reference. Extend this function for the next "held elsewhere"
read instead of adding a fetch in the page.

**A wapp screen behind a title-bar icon:** a screen with `"menu": true,
"appbar": true` gets its own icon left of the ☰ and opens full screen
(Homepage's Edit, `wapp_page.dart` `_appBarPanelButtons`). Use it instead of
a second tab for an editor the owner opens now and then.

## A pinned app card on the home hero (`lib/services/hero/archiver_hero_source.dart`)

`ArchiverHeroCard.card()` is inserted at the hero's second slot after
ranking (HeroFeedService.refresh) instead of joining the ranked pool; the
tap is routed by `sourceId` in `launcher_page._openHeroItem`.

## Formatted text and tappable links (XPRS.md 4.11)

- **`lib/util/xprs_md.dart`**: the ONE Dart reader for the Flutter app
  (Android, desktop). `parseXprsMd(text)` -> blocks of styled spans
  (bold/italic/strike/code, `url`, `ref`+`image`, `mention`), `xprsMdToHtml`,
  `xprsMdHasMarkup` (keep a plain `Text` for plain words), `xprsMdToWire` /
  `xprsMdFromWire` for a composer. Never write another Markdown regex in
  Dart; cases in `test/xprs_md_cases.json`. (The web portal's JavaScript has
  its own reader in `portal/page/xprs_md.js` and stays independent.)
- **`XprsMdText`** (`lib/wapp/geoui/widgets/xprs_md_text.dart`): draws those
  spans as one `Text.rich` (shrink-wraps in a bubble, `maxLines` for a card
  preview); links tap through `onLink` or **`openExternalLink(url)`**
  (http/https only, system browser via url_launcher). Used by the chat bubble
  (`_bodyText`), the cards' description (forum posts) and the release notes
  on the Updates page.

## Picking the station callsign (`changeStationCallsign`, device_identity_card.dart)

`changeStationCallsign(context)` is the whole flow: a dialog with a fresh X3
candidate, "another one" (autorenew), "back" (undo through the ones shown) and
Save, then an offer to exit so every connection uses it. `DeviceIdentityCard`
(Settings > This device) and the Archive page's station row both call it.
Reuse it wherever the station's name is shown with an edit action.

## One XPRS post, one row (`ActivityArchive.isXprsMid`)

An XPRS post is one (author, ts) (XPRS.md 7.6) but can arrive under several
6-hex identifiers (as sent, rebuilt from parts, heard again). Anything that
lists posts matches on author + time for XPRS ids (`ActivityArchive.isXprsMid`)
and on the id alone for NOSTR (64 hex). The archive merges old copies on open
(`_mergeXprsCopies`); the feed buffer in wapp_page.dart skips a twin and lets
a withdrawal of any copy withdraw the post shown.

## Finding a wapp by what it provides (`lib/editor/edit_provider.dart`)

`provider(functionality)` returns the first installed wapp whose manifest lists
the functionality under `provides.functionalities`, from the launcher's scan
(`FunctionalityRegistry`), so it reads no disk. Use it whenever host code needs
"a wapp that can do X": never compare a wapp id or folder (architecture.md,
`no-wapp-special-case-in-host`). `wapp.edit` (the AI add-on) is the first.

## One wapp serving another (`lib/wapp/functionality_broker.dart`)

A wapp that needs something another wapp can do sends `widget.request` and
gets a `widget.response`, whenever the provider is ready
(`apps/wapp-interfaces.md` 5). Use this before adding a `hal_*` for anything
a wapp could provide: the AI (`ai.chat`, C helper `apps/sdk/wapp_ai.h`) is
the first service built on it. The broker opens the provider headless with
its own storage, id and permissions, names the caller, enforces the
functionality's `timeout_ms`, and is woken by the engine's outbox hook, so
nothing polls. Host code that wants the same service calls
`FunctionalityBroker.instance.handleRequest` with an engine to answer to.
`test/functionality_broker_test.dart` shows how to test a provider/caller
pair with no wasm (`WappEngine.debugEmit`, `debugInbox`).

## Waking a wapp when its request is answered (`WappEngine._httpStart`)

`hal_http_request2` hands the wapp `{"type":"http.done","id":N}` and calls
`handleEvent` when the response is in, the same way the event broker wakes a
subscriber. Any new asynchronous hal verb should do the same instead of letting
the wapp poll from `module_tick`.


## Per-room permissions on the rail (`ui.rooms.set`)

`RoomsField` (`lib/wapp/geoui/widgets/rooms_field.dart`) offers an action on a
room only where the wapp's rail entry says this station may do it, and hands
the room's id back as a command; the wapp still judges the act. `nest: true`
offers "New folder" on the row menu and in the open room's header
(`onNewRoom` → `rooms_new`, chat's `folder_ask`). The rail is restated whole on
every change, so a flag there cannot go stale the way a row upsert's can. A
new per-room action (pin, rename, ...) should be one more flag on the same
entry, read through a helper like `_nests(id)`.

## Is this wapp part of the app? (`isBundledWapp`, `lib/launcher/seeding.dart`)

`isBundledWapp(name)` says whether the app ships `assets/wapps/<name>.wapp`.
Use it wherever host code must treat a person's own wapps (installed from a
file, passed on by someone) differently from the app's: the wapp page offers
Uninstall only for the former (`_uninstallThisWapp`). It answers true when it
cannot tell, so nothing destructive is offered by mistake.

## A composer that counts down to a size limit

`lib/wapp/geoui/widgets/compose_counter.dart`: `composeRoomLeft(max, text,
extra)` is the room left in UTF-8 bytes (what a packet holds) for the text plus
any attachment tokens sent with it, and `ComposeCounter(left)` draws it, amber
in the last 20 and red past zero. The Status feed's post and reply composers
use it, with the limit from the wapp's field (`"max"` on the `activity` field
in `apps/social/screens/home.ui.json`); past zero they refuse to send. Another
limited composer should take a `"max"` from its field the same way and reuse
these two.

The post Edit dialog (`_editActivityPost` in `wapp_page.dart`) reuses
`ComposeCounter` too, measuring with `XprsPublisher.statusRoom(text, editOf:)`
since the correction carries `edit:`; any dialog that edits limited text should
count the same way, with a fixed width so it does not jump as the text shrinks.

## Casting a `_fieldValues` list for a widget — `_castList`

`_castList(name)` in `wapp_page.dart` turns a wapp's field list into the typed
rows a feed takes, memoised by the list's identity, length and first/last row.
Use it rather than casting in `build`; lists that the host mutates in place
(append, clear) still refresh.

## Walking a tree of rooms on a phone (`rooms_field.dart`, `wapp_page.dart`)

`roomsKids(rows, id)`, `roomsPath(rows, id)` and `roomsLeaf(name)` read the
rooms layout's rows (`ui.rooms.set`, each naming its `parent`) as a tree: the
folders directly under a group, the path from the root down to a room, and a
folder's own name out of its "Group › Folder" title. `roomAvatar(id, name,
size)` is the one drawing of a room's face (a group's picture, else its
initials). Together they are how the host's ONE bar is the navigation on a
phone (`_roomsCrumbs`, `_roomsUp`, `_roomsBarActions`): the path is the title,
its steps are buttons, and back goes up a level read off the tree. Any other
nested list a wapp shows on a phone should use these rather than drawing a
second header under the bar. `test/rooms_phone_nav_test.dart` is the contract.

## A conversation that is a folder of another (`XprsNames.folderOf`, `in`)

A bridge whose network nests conversations (a Telegram group split into
topics) registers `XprsNames.folderOf['<network>']`: an address to the
conversation it is a folder of, or null. `WappDelivery.deliverMessage` asks
`XprsNames.parentOf(call)` and puts the answer on the delivered event as
`in`; Chat keeps it on the room's row (`rooms.parent`, `room_set_parent`)
and the rail names it as `parent`, so the host's tree (above) draws the
folder under its group with no host code. Any other network with threads
or sub-channels uses the same hook: give each its own address that starts
with its parent's, never a prefix in the words.

A conversation with folders reads, on the list, as its newest folder does:
its row's `subtitle` and rail `seen` are the folder's, and it says its own
line and time apart as `ownLine` / `ownTs` (Chat: `kids_ts`/`kids_line`,
lifted by `lift_parent`), which the host shows on its "General" row
inside (`ConversationItem.ownLine`). A folder's picture is any picture the
core names for its address (`XprsProfiles.localPictures`); Telegram topics
get their emoji or a drawn disc (`telegramTopicIcon`, core).

## A conversation that cannot be sealed (`sealable`)

A wapp states `"sealable":false` on a room's row (`ui.convo.upsert`) where
no message can be sealed (Chat: a chat on another network, through a
bridge). The host then offers no lock in the composer
(`ConversationItem.sealable`); Chat also leaves out the clear-text mark on
those bubbles, which would say nothing the network's tag does not.

## A room this station cannot write in (`nopost`, `ChatViewField.closedNote`)

A wapp that owns its conversations states `"nopost":true` on a room's row
(`ui.convo.upsert`) when this station may read it but not write there; the
rooms layout then shows a note where the message box was
(`ChatViewField.closedNote`). Chat uses it for a group closed to new posts
(XPRS.md 10.4.2; the core's `XprsGroups.mayPostNow` / `postStands` are the
rule, `hal_xprs_group_closed` the act). Use the same flag for any read-only
room rather than refusing the send after the person has typed.

## Counting distinct things across stations (`XprsSketch`, core `xprs_group_index.dart`)

A 64-register HyperLogLog: `add(item)`, `merge(other)` (register-wise max),
`estimate()`, and a 64-character text form. Two stations that each saw part
of something, with overlap, combine their sketches and count each thing once:
neither a sum nor an average. XPRS.md 12.9.7 fixes the hash and the encoding,
so the ESP32 and any other implementation produce the same sketch. Use it for
any "how many distinct X, network-wide" question (posts, people, devices)
before inventing a protocol to exchange lists. `XprsGroupRanking` is the
example of merging several stations' views.

`xprsGroupRankRows(by)` (core `xprs_group_rank_rows.dart`) is that ranking
as rows to show (names, folders as `Group › Folder`, private groups left
out). The app's `hal_xprs_group_rank` and the web chat's
`GET /api/xprs/groups` both answer with it: a third consumer calls it too.

Where a group's posts are: `XprsGroupRanking.holdersOf(group)` (this
station first when it lists the group, for a link or the web page) and
`othersHolding(group)` (the other archives only, a lookup per index read,
cheap enough for every sweep). `XprsCatchup` asks a followed group's holders
beside the chosen archives, so opening a public group from the ranking
fetches it from whoever counted it. Anything that needs "who keeps group X"
reads these, never its own list.

## Settings topics

`IwiSettingsPage` (`lib/launcher/settings_page.dart`) is a short menu of topics
(`_menu`), and `IwiSettingsPage(topic: SettingsTopic.x)` is one topic's page
(`_topicBody`), built from the same state and section methods (`_secLang`,
`_secHosting`, ...). A new setting goes into the section of its topic; a new
topic is one `SettingsTopic` value, one `_entry` on the menu and one case in
`_topicTitle` and `_topicBody`. A page that is already its own screen (Groups,
Hardware, Permissions) is an `_entry` straight to it. Each topic page loads only
what it shows (the wapp-data walk for Storage, hosted usage for Network).
`CoverageCard` (`lib/launcher/coverage_card.dart`) is the Coverage switch, kept
beside location sharing so both read the same location, GPS or typed.

### Archive page building blocks — `_section` / `_switch` / `_choice` / `_tiles`

`lib/launcher/archiver_page.dart`. Everything this device stores or serves for
others is set on the Archive page, never in Settings: a new control is one
`_switch(title, help, value, onChanged)` or `_choice<T>(title, value, options,
onChanged)` inside a `_section(context, title, [...], help:)`; pass `null`
as `onChanged` to grey a row out. Every write goes through
`applyArchiverSettings` (below), including the hosting switches: the page has
three tabs since 2026-11-26 and no group writes preferences on its own any
more. `_switchCard` is the shape for a page's one master switch (a tinted
card, the status of its parts as one line under the title), and `_facts`
turns what XprsMonitor and the Reticulum relay directory know of a station
into "Heard 3 min ago over the local network / up 2d · 1.2k records · Grid ·
Wi-Fi", the line to reuse wherever another archive is listed.

A widget test that opens the page must touch `NodeRoleApi.instance.serveRings`
in `setUpAll` first: its minute timer otherwise starts inside the test's fake
clock and is reported as pending (`test/settings_topics_test.dart`).

### Recipe steps that never change — `tool/fdroid_deps.sh`

F-Droid's `checkupdates` copies the last build block to each new version, so
anything that differs between versions must live in the repository, not in
the recipe. `tool/fdroid_deps.sh` is the pattern: the recipe says only
`sh tool/fdroid_deps.sh`, and the script (versioned with the release) decides
which `deps/` submodules exist and where they go, and checks each gitlink
against its `.*-commit` pin file. A new source dependency is a submodule, a
pin file, one `place` line there and one `link` entry in `release.sh`; no
fdroiddata change. Do the same for any future per-version build logic.

## Found on the phone, 2026-11-22

- `roomsBarOffers(rows, at, open:, canFolder:)` (`lib/wapp/geoui/widgets/rooms_field.dart`):
  what a room's menu offers, read from what the wapp states on its rail entry
  (`page`, `share`, `nest`). A new menu item for a room is a word on the rail
  entry plus a line here, never a test on the room's id in the host.
- A form row with a picker and a text field: stack them on a phone and give
  the field `errorMaxLines` (`other_identities_editor.dart`); side by side the
  error is cut off.
- `remoteApiAdmits` / `newRemoteApiKey` / `remoteApiUrls`
  (`lib/services/remote_api_access.dart`): the rule for a local service that
  its owner may open to the LAN (private address, a key, never a browser).
  Reuse it for any other listener that should be reachable from the network
  only on request.
- `messageKeptRows(...)` (`message_info_page.dart`): the Info page's "Where it
  is kept" rows from the outbox's record, the reader's mailboxes and the
  relays. `ChatViewField.onRepeat` -> `<field>_repeat`: the wapp sends the
  stored packet again through `hal_xprs_send`, no new call into the core.

## Release changelog from the commits

`tool/changelog_auto.sh <previous-tag> [core-pin] [rd-pin] [wapps-pin]`:
the commit subjects since the last release across the app and the three
pinned siblings, newest first, without docs/test/tool-only commits, capped
at 80 words and 500 characters. `release.sh` always uses it; `release.yml`
publishes it as the release text (the update centre's "What's new"). Since
the subject IS the changelog, write commit subjects for the person using
the app.

## Asking a wapp's functionality from host code

`FunctionalityBroker.instance.ask(id, args, caller: 'name')`
(`lib/wapp/functionality_broker.dart`): a host screen or service asks a
functionality a wapp provides and gets the provider's `result` back as a
Future (a `FunctionalityError` for every failure). Same provider choice,
time limit and log line as a wapp's `widget.request`. The chat box's link
cards are the first user (`lib/wapp/link_cards.dart`).

## Link cards in a composer

`LinkCards` (`lib/wapp/link_cards.dart`): `firstUrl(text)` finds the link a
sentence carries (without its trailing punctuation), `cardFor(url)` asks the
`link.card` provider once per address, and `withCard(text, card)` writes the
title and summary as a plain line after the words, cut to fit. `ChatViewField` shows it above the
box (`_cardPreview`) and sends it. Any other composer (posts, forum) reuses
the three calls.

## A wapp bounding an HTTP answer

A `Range: bytes=0-N` header on `hal_http_request2` caps the answer at N+1
bytes whatever the server does (`WappEngine._rangeCap`, `HttpTransport.request
maxBytes`). Any wapp reading an address it did not vet sends one.

## Wapp UI bridges (2026-11-24)

- **`CallsignPickerPage`** (`lib/profile/callsign_picker.dart`): THE screen
  for choosing a callsign by letters, for every kind. Pass a
  `CallsignKeySource`: `IsolateCallsignSource(prefix)` searches on a worker
  isolate (`callsign_search_io.dart`, web stub behind `callsign_search.dart`)
  and returns the key with the callsign, reporting every 250 ms so the page
  needs no timer. For a group the caller hands the chosen key to
  `XprsGroupKeys.offer(kp)` (core), which keeps it in its pool and returns
  the callsign; never search with `candidates()`, which mints on the
  caller's isolate. Users: the welcome page (X1), `ui.callsign.pick` from a wapp
  (Firmwares, X3), and the `search: "X5"` button of a prompt's `cycle`
  (Chat's new group). Do not write another search; add a source if a new
  kind keeps its keys somewhere else.
- **`ui.callsign.pick`** {field, prefix, length, current} (`wapp_page.dart`
  `_pickCallsign`): a wapp opens that screen; the answer is the command
  `<field>_picked` with `<field>_call`, plus the secret `<field>_nsec` unless
  the kind keeps its key in the core (X5).
- **An image field takes a web URL** (`_imageForPicture`): `https://` goes
  through `bannerImage`, decoded bounded like every network picture.

## A setting on by default, said once (`launcher/position_share_card.dart`)

- `sharePositionByDefault()`: a default that changes for people who never
  chose (`PreferencesService.positionShareChosen`, i.e. the key is absent) is
  written once and announced with a notification whose `source` is the page
  that holds the switch (`hostNotificationPages`). Reuse the three steps for
  any default turned on later: never-chosen test, write, notice that opens it.
- The code field in `PositionShareCard` (text field, copy and new-code icons
  in `suffixIcon`, saved when the typing pauses): the shape for any secret a
  person shares by hand.

## Fetching a release artifact by its sha256 (`lib/services/artifact_fetch.dart`)

`ArtifactFetch.overMesh` / `overReticulum` / `overWeb` move one feed asset
(`ReleaseAsset`: name, url, size, sha256) into a folder the caller names, each
lane checking the sha256 before it answers. Try them in that order: a station
in earshot (BLE bulk lane, straight to disk), an always-on archive or this
device's own mirror over Reticulum, then the feed's URL. The caller keeps its
own progress state; the lanes only move and verify bytes. Users: the updater
(`UpdateService._downloadOverMesh` / `_downloadOverReticulum`) and Share's
installers (`ShareLibrary.add`). Anything else that needs "a release binary,
offline if possible" (a wapp bundle, a firmware image named in a feed) should
call these rather than grow a fourth lane. `UpdateNative.download` and
`writeBytes` take a `dir:` for the same reason.

## A switch that outlives its page (`ShareAppService.setPortal` / `restore`)

A service a person leaves on (the Share web portal) keeps its state in one
preference, flips it with `setPortal(on)`, and re-reads it with `restore()`
from two places: the page's `initState`, and `hostBoot()` (called by
`PermissionGate.startGatedServices`, which also runs on the headless boot
engine). The native side it needs lives in `NativeBridgeRegistry`, never in
`MainActivity`, or the service comes back at boot without its channel.
The page shows the switch first, as a `SwitchListTile` bound to the service's
`ValueNotifier<bool>`.

## Which network a visitor can reach us on (`shareInterfaceRank`)

`lib/services/share_app_types.dart`: ranks an interface name from Android,
Linux, macOS or Windows (hotspot, Wi-Fi, wired, other) and drops cellular,
tunnels, VPNs and virtual bridges. Use it for any "scan this QR from the
device next to you" address.

## A spec key's words as a settings dropdown (`HardwarePage._choice`)

`HardwarePage._choice` (`lib/launcher/hardware_page.dart`) shows one XPRS key
as a dropdown of its words, each labelled by the string `<prefix><word>`, and
stores the word itself. The word lists live beside the composer that airs
them (`kXprsSourceChoices` etc. in core `xprs_conditions.dart`), so the
settings and the wire cannot drift. Reuse it for any setting that is an XPRS
enum (`site:`, `room:`).

## Byte sizes and rates on the wire — `xprsStepBytes` / `xprsStepRate` / `xprsParseBytes`

`core/lib/src/services/xprs/xprs_conditions.dart`. A quantity a station
announces and others cache (`size:`, `bw:`, XPRS.md 13.0.5) is rounded DOWN
to 1, 2 or 5 times a power of ten in decimal units (`50GB`, `2MB/s`), so it
never overstates and does not change on every megabyte. Show it to a person
as the same string: `trBytes` is binary and would turn `50GB` into "46.6 GB".

## The archives this station knows — `xprsKnownArchivers()`

`core/lib/src/services/xprs/xprs_archivers_known.dart`. The cached
announcements (`t:service` plus the archive's own observation) read
together, best first by `xprsCompareArchivers`. `XprsKnownArchiver.from` is
pure for tests. It reads the store (one query plus one per archive), so a
loop that runs every minute keeps a copy and re-reads it every ten minutes
(`MeshService._knownArchivers`); a page reads it on refresh.

## Wait for something to land, without polling

`_openWhenFound<T>(lookup, open, listen:, unlisten:, giveUp:)` in
`lib/wapp/wapp_page.dart`: checks once, then re-checks on each change a
listener source reports (`_activityRev.addListener`,
`RnsService.addNostrListener`), with a one-shot deadline; pending waits are
cancelled on dispose. Use it instead of a `Timer.periodic` that retries a
lookup (`no-sub-minute-poll`). Lift it to a shared helper when a second page
needs it.

## Show a download without polling

`MediaThumbnail` and `GalleryMediaTile` (`lib/wapp/geoui/widgets/media_view.dart`)
and the people avatar listen to the core's `MediaFetch.instance.events` for
their sha (see core `docs/reusable.md`, "A file's fetch, moving"), re-ask on
`RnsService.uplinkUps` / `relayPeerFound` while no holder has answered, and
give up on a one-shot `Timer` deadline. Copy that shape for any new download UI.

## A field that refuses a character says so (`CallsignAlphabetFormatter`)

`lib/profile/callsign_picker.dart`. Wraps `FilteringTextInputFormatter.allow`
and calls `onRefused("B, O")` with the characters it just dropped (`""` when
none), so the field can show an `errorText` instead of a key that silently
does nothing. Copy the shape for any filtered field.

## A settings page with no Save button (`ProfileEditPage`)

`lib/profile/profile_edit_page.dart`: a choice (tap, toggle, radio) calls
`_persist()` at once; a text field's `onChanged` arms a one-shot 1.2 s timer
(one write per typing burst); `dispose` sets `_closing` and writes what is
pending. `_persist` compares a JSON signature with the last write, so an
unchanged page writes nothing, and chains writes so two never overlap.

## Host settings without Save: `AutoSaveField` and the App Creator

`lib/launcher/auto_save_field.dart`: a text setting kept once typing pauses,
on Enter, on focus loss and on dispose; `validate` blocks a bad value with
the reason under the field; `whileTyping: false` for a value whose save has a
side effect (the data folder, which gets created). Settings' update folders,
data folder and Reticulum servers use it. The App Creator installs 2 s after
any edit (`_editorEdited` / `_editorAutoSave` in `lib/editor/wapp_editor.dart`),
quietly, and not while the UI JSON fails to parse.

## Bots (XPRS.md 3.3)

- `hal_bots` and `hal_bot_say` in `lib/wapp/wapp_engine.dart` (permission
  `bots.run`, `lib/wapp/hal_permissions.dart`): a wapp creates and runs
  `X2` bots through the core's `XprsBots`, and reaches only the bots it
  created (`runner` is its app id). A wapp that should speak under a
  callsign of its own uses these two verbs; do not add a signing verb.
- `geoUiResolveIcon('smart_toy')`: the icon for a program (a bot).
- The Bots wapp ships in `assets/wapps/bots.wapp`, built from `../apps/bots`.


## The web page's files from the phone (2026-11-29)

`ShareAppService.chatLibs` + `_lib`: the map's libraries the portal
page loads, bundled plain in `assets/web_chat/lib/` (F-Droid refuses
archives in the tree), read and gzipped off-thread on the first ask, served
at `/lib/<name>`, through the core's `StationWebServer(lib:)`, which the
server uses too (2026-11-29: the phone's own HTTP handler is gone). Add
any further file the page needs here, never a CDN address in the page.

## A position for a screen: `LocationService.quickPosition`

`lib/services/location_service_io.dart` (stub on the web). A screen the user
just opened, or a button they just tapped, that wants to start "where I am":
the fix the app already holds, else the one the OS holds (younger than
`maxAge`, 30 min by default), else a fresh one within `timeLimit` (10 s). It
may ask for permission (the user is looking), and gives null on a desktop
with no GPS, when location is off or refused, or nothing came in time: the
screen starts without it rather than waiting. Never `currentPosition()` for
this: it has no time limit, and a GPS that cannot see the sky keeps the
screen on the world map. `fixForPeer` is the headless one (never prompts).

`fixForPeer(olderOk: true)` (2026-12-24) is what the shared position asks
(`CoreHost.locationFix`): when no fresh fix comes within the time limit, the
newest one the OS holds, with `ageMs` saying how old. Take it wherever a
place a few hours old beats none; never for an answer about now (`q:pos`
keeps the default).

## This device on a wapp's own map (2026-12-24)

`hal_station_read {"get":"host"}` carries `place`, `place_pos`, `place_half`,
`place_acc`, `place_ts` (core `XprsSharedPosition.shownToOwner()`): where
the device says it is, as everyone reads it, or why it is nowhere (`off`,
`none`). The station table (`wapp_stations`) never holds the own callsign,
so a map that should show its owner draws that marker itself: Mesh's
`draw_me` and its "host:place" row (apps `mesh/browse.c`). A button that
sends the person to the switch is a screen action with
`"open": "host:position"`.

## Scripted bots, title-bar icons, score cards (2026-11-29)

- `BotRunner` (`lib/wapp/bot_runner.dart`): one headless engine per module,
  each with its own data folder, started and stopped by a list's state,
  ticked by one `BackgroundService`, with the cost of each call counted
  outside the module. Copy it for any "a person's own program runs here"
  feature; `botHalImports(wasm)` reads a module's `hal` imports without
  instantiating it.
- `WappPage._titleBarActions(screen)`: a `header-actions` group with
  `"appbar": true` in the title bar, honouring `__hidden`.
- `StatsGridField` tiles take `icon` and `color`: use them for any figure
  that should read as a score card.

## Screens: plain and columns groups, wide tiles (2026-11-29)

- A group with `"style": "plain"` (`GeoUiRenderer._renderGroup`): a heading
  and its fields, no card. Use it for any settings screen; hide fields with
  `__hidden` and an enum's `apply`.
- A group with `"style": "columns"`: side by side from 900 px, stacked on a
  phone. An editor beside what it is tried with (Bots' Script screen).
- Stats tiles: `wide: true` takes the row; a short last row is shared by its
  tiles, so no window size leaves a hole.
- `CodeEditorField` (capped box) does not wrap: one row per line, every row
  numbered; `test/code_editor_field_test.dart` guards it.
- `BotRunner._ownTurn()`: before driving a WASM engine from code a host call
  can reach, wait for a turn of your own.

## Insert examples in a code field; a line that is sent (2026-11-29)

- `CodeEditorField(snippets: …)` (wapp: `<field>__snippets`): an Insert
  button and a sheet of examples by group; `_insert` puts one in at the
  cursor on its own lines, indented like its neighbours, opening an empty
  `{ }`, with a `top` part after the last `#include` once. Any editor that
  should teach its language by example (App Creator, the wapp editor) can
  hand it a list.
- `_CodePreview`: a few lines coloured by `SyntaxHighlightController`,
  read-only, for code shown outside an editor.
- A string field with `"submit": "<command>"`: Enter or a send icon fires the
  command. Use it for any one-line query or test whose answer shows under it.
- apps `bots/tools/snippets.py`: examples kept as JSON, turned into a C
  string for the wapp and into a whole C file the tests compile (gcc and the
  phone's compiler). Reuse the pattern for any shipped code example.


## Firmware over the air and nRF52 on a cable (2026-12-05)

The engine binds `hal_fwup_*` to the core's `XprsFwUpdate` (the transfer,
signing, the image from the publisher's folder); `ble_service_io.dart` tells
it whether the station link it dialled is up (`XprsFwUpdate.linkUp`). Android
offers the app for Adafruit (0x239A) and Seeed (0x2886) USB devices
(`device_filter.xml`, `UsbSerial.kt`), which the core's flash service writes
by the nRF52 bootloader's serial DFU (`core/.../flash/nrf52_dfu.dart`).

## One composer and one message text for chat and Status (2026-12-06)

- **`ComposeDraft`** (`lib/wapp/geoui/widgets/compose_draft.dart`): the words, the staged
  attachments and the link's card of a message being written. `typed()` on each change,
  `attach(pick)`, `finish(words, fits:)` for what is sent (the card in the largest form
  that fits), `clear()`. `ComposeAttachments` and `ComposeLinkCard` draw it. The chat
  composer, the Status feed and its thread page all use it; a new composer uses it too
  instead of keeping its own `_pending` and card timer.
- **`ComposeRoom`** / `feedRoomLeft`: room left for a post. A feed field declaring
  `"max": "packet"` measures each post on its real packet with the core's
  `XprsPublisher.statusRoom` (a file takes its real share); `"max": <n>` counts bytes.
- **`XprsMdText`** draws every message body: links, formatting (XPRS.md 4.11), tappable
  `@CALL` (`onMention`), NOSTR references (`noteName`, `onNoteMention`), and More/Less
  (`collapseAfter`). Do not write another linkifier.

## Mentions and group names in chat (XPRS.md 7.5.2, 7.5.3; 2026-12-07)

- **`xprsMdIsGroupName(name)`**, **`xprsMdUpcaseRefs(text)`**, **`xprsMdTypingRef(before)`**
  (`lib/util/xprs_md.dart`): what `#NAME` is (the core's `xprsIsOpenGroupName`, a letter in it,
  no trailing `-`/`_`), what a composer sends (`@x1abc` / `#lisboa` uppercase when they read as a
  callsign or a group, everything else as typed), and the `@` / `#` word before the cursor. The
  web page has the same three in `portal/page/xprs_md.js`; both read `test/xprs_md_cases.json`.
- **`XprsMdSpan.group`** and **`XprsMdText.onGroup`**: a `#GROUP` span and its tap, beside
  `mention` / `onMention`.
- **`ChatViewField.onMention` / `onGroup` / `onSuggest` / `onMuteMentions`** and
  **`ChatRefsBus`** (`lib/wapp/geoui/widgets/chat_refs.dart`): any wapp's chat view gets tappable
  mentions and group names, completions for the word being typed (the wapp answers
  `<field>_suggest` with `ui.chat.suggest {q, items:[{value,label}]}`), and a per-sender
  "Mute mentions" in the message menu (`<field>_mutementions`, stated back as
  `ui.chat.mutes {calls}`). The host keeps no list of its own.
- **Meshtastic mentions (2026-12-14)**: `xprsMdMeshMention(token)` turns `@!92550b8c` (a node
  id) into the callsign `MT92550B8C` and passes a default short name (`@7811`, holding a digit)
  as written; `xprsMdIsMeshShortName`. Only the conversation knows whose short name it is, so
  **`XprsMdText.mentionWho(token)`** returns `(call, name)` or null: `ChatViewField._mentionWho`
  answers from its writers (`_meshShort`, rebuilt with `_byMid`) and `ChatViewField.nameOf`. A
  short name nobody matches is drawn as words. The web page does the same in `refWords` /
  `meshShortCall` and `mdCall`; the case `meshtastic mentions` in `test/xprs_md_cases.json` binds
  both readers.

## "How long ago", in the person's language: `timeAgo` (2026-12-07)

`lib/util/time_ago.dart`. "just now", "19 minutes ago", "yesterday", then a
short date, from `common.ago.*` and `common.month.*` in every language once
the tables are loaded (English words before that). Use it for any "when"
under a row instead of writing another formatter; it was found English-only
inside Portuguese lines on the Location, Updates and Archive pages.

## Drawn pictures on or off: `DrawnPictures` (2026-12-07)

`lib/wapp/geoui/widgets/generated_avatar.dart`. An InheritedWidget a page
wraps around its body; `GeneratedAvatar` reads it and, when off, draws a
plain circle instead (initials for rooms, an outline for people). The wapp
page sets it from `ui.pictures` (`wapp_page.dart`), so any wapp can ask for
it; a screen of the app's own can wrap itself the same way.

## Deleting a profile: `ProfileService.deleteForever` + `deleteProfileFlow`

Core `profile_service.dart`: refuses the last profile, locks its key, clears
its device keys, removes its folder now or (when in use) at the next start
through the `purge` list in `profiles.json`. App `lib/profile/profile_delete.dart`:
the dialogs (a replacement first when it is the only one; copy the nsec;
type the callsign to confirm). Call the flow from anywhere a profile is shown.

## Per-minute cost counters: `RxCost`, `WappCost`, `CoreHost.perfSources` (2026-12-09)

A stage that may hold the isolate that draws gets a counter before a fix.
The shape: accumulate microseconds, count and worst per name; register a
`drain()` in `CoreHost.perfSources['<name>']` the first time; the task
monitor says `perf: <name> k=v` once a minute and the drain clears. Core:
`services/receive/rx_cost.dart` (`lap(stage, since, what)` returns the new
mark, so stages chain; a stage over 100 ms is also said at once, rate
limited). App: `lib/wapp/wapp_cost.dart` (`WappCost.add(appId, what, us)`,
only totals of 20 ms or more are said). `MeshStore._costLap` is the same
in a class of its own. Reuse one of these; do not add a fourth shape.

## Long lists that redraw often (2026-12-09)

A list a page rebuilds on every event (chat rooms, messages) is a
`ListView.builder`; a message list is `reverse: true` so it opens at the
foot and older pages join at the far end (`ChatViewField`, the
`onOlder` declaration: a wapp answers `<field>_older` with
`ui.convo.msg` rows). Per-row answers that cost something are kept between
builds: a static `RegExp`, an index made once per list (`_below` in
`rooms_field.dart`), a remembered miss forgotten by its event
(`station_avatar.dart`, `MediaFetch.events`).

### `localImage(path)` — a picture kept on this device (2026-12-13)

`lib/wapp/geoui/local_image.dart` (conditional export: `_io` reads the file,
the web build has none): a bounded `ResizeImage(FileImage)` for a JPEG/PNG at
an absolute path, null otherwise. A people row's `picture` may be such a path
as well as an http(s) URL; the Torrents wapp sets it to a thumbnail the core
took out of the torrent's catalog. Use it for any local picture a wapp row
names, never `Image.file` in a widget.

## Writing and reading formatted text: `$type:"markdown"` (2026-12-13)

`lib/wapp/geoui/widgets/markdown_editor_field.dart`. Any wapp that lets a
person write more than a line of formatted text (posts, forum topics, notes)
declares this field; do not build another editor or another reader.

- **Writing** is super_editor (WYSIWYG): a toolbar of exactly the forms
  XPRS.md 4.11 reads (text style, bold, italic, strikethrough, code, link,
  lists, quote, divider, picture, undo/redo), a title line (`title_field`),
  and a count of the wire bytes left (`limit`, with `title_heading` when the
  title travels as the first `# ` line). `apply` names an action sent once
  typing pauses (keep a draft). A screen whose top level holds one is a
  writing screen: the editor fills the height, the actions after it are the
  bottom bar. On a phone the toolbar is ONE row (text style, bold, italic,
  link, bullets, quote, picture, undo); strikethrough, code, numbered list,
  divider, redo and the Markdown view are under More at its end. Never a
  second row: three rows took a fifth of the screen from the text
  (2026-12-23). A string field above the text with `"line": true` is drawn
  as one line of a letter's head ("To  name@..."), no box.
- **Reading** with `"readonly": true` is `MarkdownArticle`: `XprsMdText`
  (the one 4.11 reader) with `imageFor`, which draws `![words](<ref>)` as the
  picture (`XprsMdPicture`: from the media archive, else the fetching
  thumbnail) and a rule as a full-width line. `meta_field` is a line under
  the title.
- **Markdown in/out:** `xprsMdToDocument` (super_editor's reader, newlines
  inside a paragraph kept as line breaks, wire separators accepted) and
  `xprsMdFromDocument` (4.11 only: `_italic_`, `~~struck~~`, marks never
  across a line or around spaces, only http/https links). `xprsMdWireBytes`
  is what a text costs on the wire. Tested in `test/markdown_editor_xprs_test.dart`.
- **Pictures** come from the host's `pickImage` (the renderer's callback,
  `_attachImageOnly`: picked, kept content-addressed, advertised) and go in
  as `![picture](<ref>)`, the ref without `file:` (4.11).
- `wappGroupsOursFirst` (`lib/wapp/wapp_groups_order.dart`): the order
  `hal_xprs_groups` lists groups in (administered, in or invited, followed,
  the rest), so a wapp that keeps a few dozen never cuts the person's own.
  The HAL also trims what does not fit instead of answering nothing.

## Chats of another network the person holds an account on (2026-12-15)

Telegram (core `services/bridges/telegram/`, the package `mtproto-dart`) is
the first; the next network of the same kind reuses these, it does not copy
them:

- **An address per chat** that `xprsNetworkOf` names (`TG<id>`, `TG<id>G`,
  `TG<id>H`: `telegram_ids.dart`). One regex in `xprs_callsign.dart` and
  `xprs_presence.dart`; everything else (Chat's room kind, never sealed, not
  an open group) follows from `foreign:<network>`.
- **In**: build `t:message f:<chat> d:<us> ts: zmid: m: via:<our X3>`,
  unsigned (XPRS.md 9.11.5), and hand it to
  `PacketGateway.receiveInternet(..., bearer: '<network>')`. Text to `m:` and
  back with `XprsLxmfBridge.wordsOf` / `textOf` (7.6 "Lines"), which are
  `xprsWireLines` / `xprsTypedLines` (core `xprs_file_lift.dart`). What goes
  through `XprsSend.post` is converted there; a newline never goes in `m:`.
- **The account is an `XprsAccount`** (core `bridges/xprs_account.dart`), joined with
  `XprsRouter.instance.joinAccount`; the core asks it through `accountOf(address)`.
- **Out**: its `send(packet, id, text:, replyTo:)`; the copy is filed as ours and the tick is
  `XprsOutbox.noteReceipt(id, state: 'ack')` once the network has it.
  `XprsPublisher.publishWire` drops any other wire addressed there.
- **Names and pictures**: `XprsProfiles.localNames` / `localPictures` /
  `dropLocal` (never signed, never stored); the finder:
  its `find(query, limit)`.
- **The page**: state and acts through `XprsBridges.state()['<network>']` and
  `XprsBridges.act({'action': '<network>.…'})`, like `TelegramBridgePage`.
- **History when a conversation opens**: Chat already cues it with
  `hal_xprs_history` naming the address; `XprsFetch.requestStation` hands a
  foreign address to its `history(call)`.
  Mark each fetched message `WappDelivery.instance.asHistory(id)` before the
  receive door: it reaches the wapp with `history: true` and Chat files it
  as a replay (no ring, no unread).
- **Which conversations come here at all**:
  its `station(call, heard)`, `{call, kind, name,
  carried}`, answers `hal_xprs_station`; Chat drops a room whose answer says
  `carried: false`, at start and on `core.names`, so the bridge calls
  `CoreState.instance.changed(CoreState.names)` when its choice changes.
  Answer null when it cannot know yet (no store open): nobody drops a room
  on a guess. Telegram's chosen groups (`setShown`, kv `shown`) are the
  first; the Bridges list of switches is `TelegramGroupsPage`.
- **A notification names its sender**: a wapp's `notify` carries `from`
  (the address); `NotificationService.senderOf` (wired in
  `core_host_app.dart`: people book, profile name, another network's name)
  puts the name where the address was and adds the picture
  (`stationPictureOf`), which Android shows as the large icon. Any wapp that
  notifies about somebody's words sets `from`; nothing else to do.

## Handing many items to the receive door: one per turn (2026-12-15)

A loop that gives the core many packets at once (a bridge's history, a
backfill, an import) puts `await Future<void>.delayed(Duration.zero)` after
each item, and checks it is still wanted (the account or page it served may
be gone). Each item reaches the courier, the archive and a wapp engine on
the isolate that draws; fifty in one turn froze a phone for seconds
(performance.md 8.42). `XprsTelegram._fetchHistory` is the example.

## Where the main isolate's time goes: `tool/vm_samples` (2026-12-15)

A profile build, `adb forward` to its VM service, then
`dart run bin/vm_samples.dart ws://127.0.0.1:<port>/<token>/ws <seconds>`
in `tool/vm_samples` (its own package: `dart pub get` there first). It
prints each component's share, the callers of the hot functions, and the
longest stretches the isolate never let go, with what filled them: the time
nothing could draw. Edit the component list at the top of its report for
the question at hand. performance.md 8.34 and 8.42 were found with it.

## Files held elsewhere on this device: `MediaArchive.holders` (2026-12-15)

reticulum-dart `MediaHolder` (`sizeOf(key)`, `readRange(key, off, len)`,
`metaOf(key)`: screens decide "it is here" from `getMeta`, so a holder
must describe its files too;
keys are the store's 43-char base64url SHA-256). Anything that keeps files
by hash in its own store registers itself in `MediaArchive.holders`; the
media store's `has`, `sizeOf`, `get` and `readRange` ask the holders when
`media.zx` misses, so a chat bubble, a thumbnail or the viewer opens the
file from there with no copy. First holder: the Telegram archive. Remove the
holder when its store closes.

## The Telegram archive: one zx file, a private collection (2026-12-15)

core `bridges/telegram/telegram_archive_io.dart`, at
`<profile>/telegram/Telegram.zx` (never in `collections/`: the shelf
sweeps archives it did not make there; own signing key in the bridge's KV,
profile store secret). Chats (`tg_chats`), people (`tg_people`), messages
(`tg_messages`, file named by SHA-256), files once by SHA-256 (`media`, with
SHA-1, and 256 KiB `media_part` pieces of a numbered blob), Telegram file
id → hash (`tg_file_ids`), the collection descriptor `.collection.json`, its
catalog `xprs_refs` and `zx_meta`. `keep(source:)` streams a file in piece by
piece (hashing as it goes), dedups before (Telegram id) and after (hash);
`noteMessage` batches rows into one commit per burst. The pattern for any
other bridge that brings files in: one writer on a `StoreWorker`
(`storage/store_worker.dart`, here `tg-archive`: hashing, cutting and SQL),
a read-only reader on the caller's isolate registered as a `MediaHolder`,
and `MediaArchive.holderPut(sha, size, ext)` when a file is kept, so bubbles
waiting on `MediaFetch` "ready" draw it.

A file over the automatic limit is said with its message as `size:` and
`name:` alone (no `file:`): the message carries it and does not name it.
Each message row also keeps its identifier (`mid`) and the packet it was
said as (`wire`); `saidOf(chat, topic)` reads a conversation back newest
first, and the bridge says those packets again when Chat opens it, before
asking Telegram: the same bytes, the same identifier, one row.

## The file of a message (`XprsFileServer.fileOfMessage`, `MediaFetch.wantOfMessage`)

One door for every file, also for one a message carries before anybody
can name it (a bridge's message whose network still holds the file):

- the index keeps what such a message said (`media_undescribed`: size,
  name), and `MediaFetch.attachmentOf(msgId)` reads it with the file once a
  `t:file r:<msg>` (XPRS.md 7.7.7) described it;
- `XprsFileServer.addMessageResolver` is where a connector says "I brought
  this message and can get its file" (the Telegram archive is the first);
- `MediaFetch.wantOfMessage(msgId, userTapped:)` asks it on a tap only,
  reports bytes under the message's identifier (`progress`, `events`) and
  answers the file; the connector then says the `t:file r:` companion
  through the receive door, so the file is described as any other;
- the bubble draws it with `MessageAttachment(mid:)` (app `media_view.dart`).

A file missing on this device is asked of the connector that brought its
message too (`MediaFetch._askConnector`, inside the door's lanes): a file
deleted from a bridge's archive comes back from its network when wanted.

## Clearing a bridge's archive (`TelegramArchive.storage`, `.clear`)

Figures and deletes run on the archive's worker: `storage(bigBytes:)` counts
(no queue behind file writes), `clear(filesOver:, files:, messages:,
everything:, groups:)` deletes page by page and compacts (`maybeCompact(force:
true)`, which seals a signed store again). The screen is
`TelegramStoragePage`; a message keeps its words when its file goes.
`XprsTelegram.forgetGroups` takes groups out of Chat by switching them off
(Chat's `foreign_prune` drops a room no longer carried) and forgets their
packets (`XprsArchive.forgetGroup`). A message said before is said again from
its stored packet (`TelegramArchive.wireOf`), never rebuilt.

A packet that describes a file is noted (audience, size, name) the same way
on every lane (`XprsIngest._noteFile`): the internet lane skipped it before.

## `DigestSink` — the end of a chunked hash (core `util/digest_sink.dart`)

`crypto.sha256.startChunkedConversion(DigestSink())`, feed pieces, close,
read `.value`. Replaced three private copies (disk_folder, mesh_bulk_spool,
esp_rom_loader); use it for any streamed hash.

## `TgAccount.downloadTo(file, onPart)` (mtproto-dart)

Streams a Telegram file in 512 KiB parts to a callback (return false to
stop); refreshes an expired file reference once. Never whole in memory.

## `MtSession.openOffThread` — big MTProto packets opened on a worker (mtproto-dart + core)

mtproto-dart stays free of isolates: `MtSession.openBody(cipher, key, iv,
checkKey, msgKey)` is pure (AES-IGE plus the msg_key check), and a host
sets `MtSession.openOffThread` to run it elsewhere for packets from
`offThreadFrom` (32 KiB) up; packets still reach the session in the order
they came. The core's answer is `TelegramOpenWorker.install()` (a
`StoreWorker` named `tg-crypto`, `perf: tgCrypto`). Any other library doing
heavy pure work per message takes the same shape: a pure static function
plus a nullable async hook the host fills.

## Chat: a file token said as a word (`apps/chat/room.c` `preview_words`)

A one-line preview (the conversation list, a folder's line) says
`📷 Photo` / `🎬 Video` / `🎤 Audio` / `📎 File` for a `file:<ref>` token,
by its extension (`file_word`), in the wapp's language. Use it for any line
that shows a message body outside its bubble.


## A picture in a chat bubble

`chatPictureBox(aspect, maxW:)` (`lib/wapp/geoui/widgets/media_view.dart`)
is the box a picture gets in a bubble, Telegram's way: the bubble width for
an ordinary picture with its shape kept, at most 1.15 x the width in height
(a tall one narrows, not under 150), at least 100 tall (a wide one), cut to
the box past those limits. `MediaThumbnail(wholePicture: true)` uses it and
learns the shape from the decode that draws it (`_learnAspect`, an
ImageStream listener, cached per file). Any other surface that shows a
picture in a message reuses both.

**The original, not the preview (2026-12-23).** A large picture travels as
a small preview the message carries, with a `t:file r:` naming the original
(XPRS.md 7.7.7). `MediaThumbnail(wholePicture: true)` draws the original as
soon as this device holds it (`_resolveOriginal`, `_shown`), asks for it
through `MediaFetch.want` without a tap (the core decides whether a lane may
carry it), and marks a preview whose original is still away with its size or
progress (`_originalMark`). It is told, never asks again: `MediaFetch.events`
under the preview's hash when the original is named
(`MediaFetch.noteDescribed`), under the original's as bytes move. The viewer
(`MediaViewerItem`) asks for the original on arriving at the page. Any
surface that shows a message's picture gets this by using the thumbnail.

**Save to this device.** The viewer's bar has Save (`_save`): the original
when held, else the file opened, written untouched by the core's
`RnsService.saveArchivedFile` (Pictures/XPRS or Download/XPRS on Android,
Downloads/XPRS elsewhere). Every surface that opens `MediaViewerPage` has it
(chat, mail, listings); do not add a second save button elsewhere.

**Several files in one send.** `ComposeDraft.attach` stages every token one
picker visit answers (`_attachFileToChat` uses `openFiles`), and
`ComposeDraft.finishEach` gives one message per file, the words with the
first: a message carries one `file:` (7.7.7), so each file keeps its own
`size:`, `name:`, preview and description. A composer that sends files uses
`finishEach`; `finish` stays for a post kept to one packet.

## Swiping through the pictures of a list — `MediaGallery` (2026-12-17)

`lib/wapp/geoui/widgets/media_gallery.dart`. A list that shows media puts
`MediaGallery(source: ..., child: list)` above itself; `MediaViewerPage.open`
finds the nearest one and opens the viewer at the tapped item, swiping left
for the next and right for the previous (arrow keys and edge buttons on a
desktop, "3 of 17" in the bar, double tap to zoom, no page change while
zoomed). Pictures and videos only (`mediaInGallery`); audio and documents
open alone. Without a gallery above it the viewer shows the one item.

- `ListMediaGallerySource(items, onOlder)`: a fixed list (a listing's
  shelf). Or pass the list directly: `MediaViewerPage.open(c, ref, items:)`.
- `LazyMediaGallerySource(compute, onOlder:)`: a list that changes often (a
  conversation). Call `invalidate()` when it changes: free while no viewer
  is open; an open viewer is told after the frame, never inside a build.
- `wantOlder()` is asked when the viewer stands on the first item; answer by
  changing the items. The item on screen stays on screen.
- `MediaViewerItem(mediaRef:, active:)` is one page: zoom, the original's
  button, progress. A file not held is fetched only on the page on screen
  (landing on it is the tap); a video plays only there.

`ChatViewField` provides it for its messages, so every chat surface (Chat,
bridged groups, the map's chat, rooms, conversations) swipes with no change
of its own. `media_shelf_field.dart` provides it for a listing's shelf.

## A founded group in a test (`test/support/founded_group.dart`, 2026-12-17)

A closed group has no key (XPRS.md 10.1): a person founds it and its admin is
whoever the chain of handovers names (10.6), witnessed by its chosen
archives. Tests never mint a group key or sign `f:<X5> d:<X5>` any more.

- `TestPerson('X1ADMN')`: a callsign with a key; `pub`, `npub`, `d`, and
  `sign(wire)` for any packet that person says.
- `TestGroup.found(admin, {nick, hold, nowMs, ours, keys})`: the founding,
  offered to `XprsGroups`; `call` is the derived X5. `nowMs` dates the
  founding (before the acts the test offers); `ours` makes this station the
  witness and the admin's key its own (for the read key and the host verbs).
- `group.act('grant:X1RD89', ts)`: an admin act, signed by the admin, `f:`
  the admin's callsign.

The same file lives in `../core/test/support/` (imports through
`package:xprs_core/src/...`). Keep the two in step.

## What a group says it also is (`XprsGroupOps.stateIdentity`, `XprsGroups.statingGroup`, 2026-12-19)

A group states another identity of itself the way a person does (XPRS.md
6.3.3 applied to 10.1): the admin signs `t:identity f:<X5> k:<admin npub>
idtype:<kind> data:<values>`, checked against the chain like any group
identity, and filed in `XprsPeople` under the group's callsign (a group has
no key, so the callsign is the holder).

- `XprsGroupOps.stateIdentity(group, idtype, values)`: say it, as the admin.
  Empty `values` withdraws the kind.
- `XprsPublisher.composeIdentityStatement(..., key:)`: the same composer as
  a person's statement; `key` adds the `k:` a group's packet needs.
- `XprsPeople.instance.valuesOf(<X5>, kind)`: what a group stated (not
  `saidByCall`, which looks a callsign up as a person or keyless record).
- `XprsGroups.instance.statingGroup(kind, value)`: which group states a
  value; with several, the one founded first, so every station names the
  same group. The first user is the Telegram group of an X5 (`telegram`,
  `TG<id>H`; `XprsIdType.normalise` takes group and topic addresses).
- The host's group rows (`hal_xprs_groups`) carry it as `telegram`.

## Chat: a room page with details and links (`apps/chat/main.c`)

- `copy_prompt(title, value)`: a value with a Copy button (a `ui.prompt`
  with `copy`); a members-screen row whose id is `copy:<value>` opens it.
- A row id `open:<conversation>` opens that conversation and closes the
  screen (a topic, the mapped group). `go:` stays a member (talk to them, or
  the admin's member menu).
- `tg_kind(id, num, ncap, topic, tcap)`: which kind of Telegram address an
  id is (person, basic group, supergroup, topic) and its numbers, the C twin
  of core `telegram_ids.dart`.
- `room_kids_list(parent)` (`room.c`): the folders filed under a room.
- Tapping a room's name in the bar opens its page wherever the wapp offers
  one (`roomsBarOffers(...).contains('members')`, both layouts): a host
  rule for every wapp, not Chat's.

## A bot in closed groups, and a bot as a gateway (2026-12-19)

- **Who wrote carried words, and who vouched.** A delivered row of an unsigned
  packet from another network (`f:TG…`, `MT…`) with a `via:` carries
  `carried` (the network: `telegram`) and `person` (the XPRS callsign whose
  key states that address, 6.3.3, else empty). One rule,
  `WappDelivery.personOf(foreign)`, also behind `XprsTelegram.statedCallOf`.
  One way only: an X1 is never shown as its Telegram account. Chat draws the
  row as that person with `auth:"carried:<network>"`, and the bubble says
  "from Telegram" (trusted), never "unverified".

- `sdk/bot.h`: `group_found`, `group_state`, `group_add`, `group_stating`
  (one request each through `hal_bot_group`, kinds as values of `op`,
  answered by core `xprsBotGroup`). `group_stating` before `group_found`
  keeps one X5 per outside identity everywhere (the oldest founding).
- `carry_post` / `carry_name`: another network's words and names into a
  group as a gateway (9.11.5), through `hal_bot_say` with `f:` a foreign
  callsign; the core adds `via:`, keeps it unsigned and asks the group door
  (`XprsBots.say(gateway:)`, `WappDelivery.groupAuthorMayPost(gateway:)`).
- `bridge_groups`: `watch_groups` with the owner's posts too, for a bridge;
  `watch_groups` never hands a bot words it carried in itself.
- `XprsGroupOps.create/stateIdentity/grant(as: XprsGroupOps.signer(d, call))`:
  any group act signed by somebody this station runs, not only the profile.
- Karma's `bots/karma/bridge.h` is the worked example (a Telegram group to
  an X5 and back), tested in server `test/karma_test.dart`.

## Topics as folders, and replies across a gateway (2026-12-19)

- **A folder lives where its group lives.** `XprsGroupOps.createFolder`
  founds the folder with `holdOf(parent)` and lists it `role:sub`. Nobody is
  invited folder by folder: `XprsGroups.witnessPairs` and `concernsUs` treat
  a folder under a group the person is in (`_underOurs`, up the `parents()`
  tree) as theirs, so the catch-up asks the group archivers for it and the
  door keeps its messages. Bot op `folder` (`group_folder` in `sdk/bot.h`).
- **Which copy a carried reply answers.** `xprsCarriedIdOf(group, zmid)`
  (core `xprs_carried.dart`): the section 5 id of the copy held of another
  network's message, scanning `XprsArchive.unwritten` first (write-behind
  rows are not in `query()` yet). `XprsBots._carry` turns an `r:<chat>-<msg>`
  into that id or drops it, so a gateway packet only ever names XPRS ids.
- **The other way.** Bot op `held` (`group_held`): the fields of one packet
  of a group the bot administers, by id, so a gateway reads the `zmid:` it
  must answer on the other network. Karma keeps its own posts in `posted`.
- Karma's `bridge_topic` / `bridge_post` are the worked example (Telegram
  topics as folders, `message_thread_id`, `reply_to_message_id`).

### A folder belongs to its group, kept with its group's archives

Nobody is let into a folder one by one. Reuse these instead of a grant:

- **Core `XprsGroups`.** `keptWith(group)`: the group's `hold:`, else the
  nearest ancestor's (a folder listed before its founding is held).
  `foldersUnder(roots)`: every folder below, any depth. `keeps(group)`: an
  archive keeping the group serves its folders. `inFolderOf(group, call,
  {invited})`: somebody of a group above. `_underOurs` / `_folderMember`:
  the same question for this station's reads and for who may post.
  `parents()` is memoised on a revision (`_rev`), so call it freely.
- **Founding.** A packet carrying `idtype:` is never the founding
  (`xprsIsFounding`): a statement signed in the founding second derives the
  same callsign and used to replace it (lost nick and hold).
- **Rows read back.** `WappDelivery.carriedFields(p)` gives `person` and
  `carried` for a live packet and for a `hal_xprs_history` row alike.
- **Chat.** `xgroup_holder_above` / `xgroup_may_post` (a folder inherits the
  role above it), `xgroup_folder_of_invited` (read like the group), and
  `group_refill(id)`: a group room made or opened takes in what the core
  holds through `on_core_packet`, the heard-packet path.

## A protocol client on a worker of its own (`TelegramLink`, 2026-12-20)

`core/lib/src/services/bridges/telegram/`: the pattern for any client of
another network whose library is pure Dart and would otherwise run where
its caller is (performance.md 8.45).

- **An interface of the calls really made** (`telegram_link.dart`): every
  call asynchronous, events on one stream (`TgLinkMessage`, `TgLinkPeers`,
  `TgLinkState`, `TgLinkLoginToken`, `TgLinkGone`). The bridge holds only
  this, never the library's client.
- **One engine file makes the client** (`telegram_engine.dart`) and runs on
  the worker; it drops what nobody shows before anything crosses, sends
  peers only when they changed, and the session at most every 30 s, as JSON
  strings (a string crosses as one copy; a map is walked on the sender).
- **The worker entry** (`telegram_worker_io.dart`, 8.1 shape): numbered
  calls, `['ev', e]` events, a download as `TransferableTypedData` pieces
  with an ack each (one piece in flight), an exit listener that fails what
  was in flight and says `TgLinkGone`. `telegram_worker_web.dart` answers
  null where there are no sockets.
- **A fake for tests** that records calls and answers only when told
  (`FakeLink` in `core/test/telegram_cache_first_test.dart`): the shape for
  "the device first, the network after" tests.
- **The guard**: `telegram-client-off-main` refuses the client's types
  outside the engine and the engine's import outside the worker entry.

## How long a test held its isolate (`MainBudget`, core `test/support/main_budget.dart`)

A 1 ms timer; the longest gap between its turns is the longest time nothing
else could run. `MainBudget.start()`, the work, `await stop()`, then
`expect(r.longestMs, lessThan(n), reason: '$r')`. Warm the code once
before measuring (the JIT's first compile is not what a phone pays). On a
phone the same question is `tool/bench_main_isolate.py` over the stall
watch's lines.

- **`{"type":"host.leave"}`** (WappPage `_leavePage`) -- the host tells a
  wapp its page was left, after which what the page showed counts as seen.
  A wapp that keeps its own unread (the chat's rooms) clears it there and
  answers with its `unread` count; nothing else of the answer is drawn. Use
  it for any per-visit state (marks, highlights) instead of waiting for
  each item to be reported seen (docs/notifications.md "When a notification
  is read").

## E-mail pieces (core `station/email/`, 2026-12-21)

- `xprsEmailAddress` / `xprsEmailFromHeader` (`email_address.dart`): an
  address as a packet carries it, from any header form. The `@` is the test
  that a `f:`/`d:` is e-mail (`xprsNetworkOf` says `email`).
- `MimeHeaders`, `MimeValue`, `mimeDecodeWords`, `mimeDecodeBody`,
  `mimeCharsetDecode`, `emailParseDate` (`email_mime.dart`): reading a mail
  or any MIME entity, pure.
- `SmtpSession` (`smtp_session.dart`): an SMTP server conversation with no
  socket, testable line by line; a future sending gateway reuses its limits.
- `email_split_io.dart`: `_lines` (a file as lines with their breaks, never
  more than 64 KiB held), `_Cbc` (AES-256-CBC fed in pieces of any length),
  `_HashedFile` (a file written with its SHA-256 and size, flushed every
  MB). Lift them to `util/` the day a second user appears.
- `emailSealedParts` (`email_gateway.dart`): words sealed into ONE packet,
  unsigned, or null when they do not fit (mail is never split, owner
  2026-12-21); `emailNotice` shortens what it says until it fits. Both take
  `close` (`EmailClose`) to finish the packet another way: mail going out
  is `f:` the writer, `relay:` the gateway, signed.
- `emailPrepareFile(asFile:, close:)`: the same cut and seal for mail going
  out, the gateway key in place of the recipient (`xprs_email_out_io.dart`).
- `emailComposeFrames` (`email_writer.dart`): a mail in frames with the
  attachment bodies streamed between them; `emailCompose` is the in-memory
  form for tests. `EmailBase64Encoder` / `emailBase64Lines` /
  `emailBase64Text` (`email_gateway.dart`): base64 in 76-character lines,
  fed in pieces. Any MIME writer uses these.
- `emailJoinPlan` (`email_gateway.dart`): a cut mail put back together,
  the attachment content streamed in by the caller (the gateway, on a
  worker, decrypting and hashing as it writes).
- `emailCbcOpen` (`email_gateway.dart`): AES-256-CBC opened from a stream
  of pieces, padding checked on the last block. The one implementation;
  the reader and the gateway use it.
- `emailFileRef`: a packet `file:` value (`<sha>.<ext>`, XPRS.md 7.7) or a
  `file:` token, as a `MediaRef`.
- `emailRead` / `emailTextOfHtml` (`email_read.dart`): a mail read into
  headers, text, HTML and the attachment references; readable text from
  HTML. Pure.
- `XprsEmailReader` (core `bridges/email/`): a sealed file fetched through
  `MediaFetch`, copied out of the media store in pieces, opened on a worker.
  `XprsEmailReader.fetchToFile` (the one file door, then out of the store
  to a work file) and `copyOut` (the store to a file, a piece at a time,
  yielding between pieces) are public: the gateway and the sender use them.
- `XprsEmailSender` (core `bridges/email/`): a network a person writes to
  through an `XprsAccount` whose heavy half runs on a worker
  (`xprs_email_out.dart`, `_io` / `_web`) and whose files are kept before
  the packet naming them leaves. The shape for any "send it as files"
  bridge.
- `hal_email` (app `wapp_engine.dart`, permission `email.read`): the
  bridge state, open a mail, open an attachment; told on `core.email`.
- People list row keys `time`, `detail` and `unread`
  (`people_view_field.dart`): an inbox row (date at the end of the title
  line, a second line of words, bold with a dot when unread). Any wapp
  listing things read or not uses them.
- Emails wapp (`apps/emails/main.c`): `db_query` with a growing buffer and
  `next_obj` to walk result rows, `when` (a date as a list shows it, with
  `hal_time_utc_offset`), `size_text`. Copy them before writing new ones.
- `XprsCatchup.askMail` / `emailBox` (core `xprs/xprs_catchup.dart`): asks
  the gateway for new e-mail now (`hal_email` `check` from a wapp). E-mail
  is pulled, never pushed: `xprsIsEmailNotice` is the one test, and nothing
  may carry, air or acknowledge such a packet (architecture.md 4).

## Drawing an identity (`XprsNewIdentity`, core `services/people/`, 2026-12-23)

The one way to get a key for a person: `make()` draws one whose callsign nobody
in the directory holds (`verdict` says `taken` or `unknown` when none was free or
the directory could not be asked), reserves it for 30 minutes, and `claim()`
enters its signed `t:identity` in the directory. `make(first:)` starts with a
preview already on screen. Used by the welcome page and the SSH door; bots should
follow.

## The terminal pieces (core `services/terminal/`, `services/station/ssh/`, 2026-12-22)

- **`SshConnection`** (pure, bytes in by `feed`, out by `send`) and
  **`SshServer`** (the socket): a server-side SSH any host can open; the
  decisions are an `SshDoor` (keyAllowed, password, session). `SshWriter` /
  `SshReader` are the SSH wire types for anything else that speaks SSH.
- **`TermLine`**: a line editor (history, Tab, the usual control keys)
  over bytes and ANSI; reuse for Telnet, a serial console, any text door.
- **`TermShell`**: a Linux-like shell over any `TermTree` (`list(path)`),
  with sh-style words, globs (`TermShell.pattern`), `ls` columns
  (`TermLine.columns`) and extra commands by name. A new section is a
  `TermTree` branch, not a new shell.
- **`DoorConnection` / `DoorListener`**: any TCP text door (a port, one pure
  connection per client, limits per address, a login deadline, an idle
  deadline that counts typing only). `SshConnection` is the one there is.
- **`TextSession`**: a terminal whatever carried it; `TermLine.askSecret`
  asks for a password from inside a command, unseen and out of the history.
- **`TerminalDoor`**: who comes in (an nsec, or a newcomer) and the shell;
  `TerminalDoors.apply` opens it on the chosen port.
- **`TerminalKeys`**: the keys of the people logged in right now, in memory only.
- **`XprsTerminal`** (core `bridges/terminal/`): settings, page state and acts.
- **`SshServer.secretFile(path)`**: a 32-byte secret made on first use,
  owner-only before the secret is in it.

## A file only one person can open (`core/tool/sealed_file.py`, 2026-12-22)

`seal <npub> <file> <out>` and `open <in> <out>` (asks for the nsec, unseen).
Python and the openssl command only, so a backup opens on a computer with no
XPRS. Any script that leaves something private on a disk or sends it uses it.

## Update check on a virtual phone (`tool/update_check.sh`, `tool/update_check_ui.py`, 2026-12-22)

After every release: `gh workflow run update-check.yml -f to=X.Y.Z -f from="<last beta> <last stable>"`.
On Android 11 and 14 it checks the release key and the feed, installs the
published files over the older releases, and updates through the Updates page
with a real profile. `update_check_ui.py` taps by the words on the screen
(`find`, `tap`, `swipe`): reuse it for any check of the app on an emulator.

## The identity backup (`IdentityBackup`, `ProfileService.backUpIdentities`, core `profile/`, 2026-12-23)

The file that survives a reinstall. To write it, call
`ProfileService.instance.backUpIdentities()`, never `backupAll` directly: the
service knows the passphrase and which profiles were deleted for good.

- A write keeps every identity already in the file, on this device or not.
  Only `deleteForever` takes one out (`forgotten` in `profiles.json`).
- A file the passphrase does not open is copied to
  `identity-backup-old-<hash>.json` first; `readBackup` looks there too.
- Tests point it elsewhere with `debugDir` and `debugShared`.

## A strong passphrase (`strongPassword`, core `util/`; `PassphraseField`, app `profile/`, 2026-12-23)

The rule for a password that guards a private key somebody could guess at
without limit (12 characters, uppercase, number, special), and the field that
applies it. Asked when one is chosen, never when one is typed to open something.

## A wapp as text (`WappText`, core `wapp/text/`, 2026-12-23)

The screens of any wapp in a terminal: give it a `TextWapp` (screens, `send`,
`onMessage`) and a `TermShell`. One wapp for phone and terminal; never write a
second program for a feature a wapp has. `TextWappOffer` is how a host lists what
it has.

- **Folders of a wapp's own** (`"folders": true`, `cli.ls`, 2026-12-24): anything a
  person can go through step by step (stations by distance, one station, those it
  hears). `apps/mesh/cli.c` is the example, apps/wapps.md 6.1 the rules.
- **Acts from every folder** (`"anywhere": true`, 2026-12-24): `message CALLSIGN hello`, `post`,
  `open` and `node` work wherever the person is and leave them there; `help` lists them in
  every wapp. A command without `room` works everywhere already; the key is for those worth
  telling. `short` gives a second word (`msg`).
- **`stationReadGuest`** (core `station/station_guest.dart`): what somebody who does not
  own the station may read of the stations it knows. A new reader for guests goes there,
  never to `StationBrowse` directly.
- **`apps/sdk/wapp_cli.h`**: the commands of a wapp in a terminal, with Tab, and
  naming things by date and time (`cli_when`, `cli_moment_of`, `cli_day_start`).
- **`XprsPerson`** (core `people/xprs_persons.dart`): somebody using this station
  with their own key: `post`, `history`, `groups`, `hear`, `setProfile`, `mayRead`.
- **`XprsSend.post(as: XprsAuthor)`**: say something as somebody else than the owner.
- **`xprs_wapp_answers.dart`**: the answers to `hal_xprs_history`, `_groups`,
  `_group_roster`, `_group_moderation`, with who is asking; the app and the server
  both use them.
- **`WasmHost`** (server `lib/wapps/`): a module with memory, inbox, events, fuel
  and the common host calls; a bot and a person's wapp are two lists of calls on it.
- **`TermShell.safe`**: any text somebody else wrote, before it is printed.

## What the program costs: UsageRecord and WorkInHand

Core `platform/work_in_hand.dart`: `WorkInHand.run('name', () => future)` (or
`begin`/`end`) around anything handed to another isolate. `UsageRecord` writes it
with CPU per thread, memory and store sizes once a minute (`usage/usage.jsonl`,
`GET /api/usage`). `tool/release_symbols.sh <tag> <offset>...` names functions of a
release from `simpleperf` offsets. See performance.md 8.48.

## A module in a process of its own (`packages/wapp_host`)

Plain Dart, for the server and the `xprs` command (2026-12-29; in the server before).
`WappPackage.read` opens a `.wapp`, `HostedTextWapp` runs one for a text screen.
`module_process.dart`: `ModuleProcess.start(name)`, then a
`ModuleLink` (`open`, `send`, `event`, `run`, `close`; `lost` says it is gone). What
the module may ask is declared by shape (`'xprs_history': 'so>i'`) and answered in
one `Answer Function(name, args, blob)`; see `person_wapp.dart` and `bot_host.dart`.
`openTorrentsWapp(desk, packages)` is the Torrents wapp for whoever sits at the computer,
in `xprs torrents` and in `xprs-server torrents`.

## Two programs of one person, one list (`TorrentTwin`, 2026-12-30)

Core `collections/torrent_twin_io.dart`: two programs that each have torrents tell each
other what they have and hand on requests about what is not theirs, over anything that
carries JSON objects (`link(send)`, `said(m)`, `gone()`). The window and the keeper of the
`xprs` command use it over the socket of the keeper (`TorrentWindowLink`).
`halCollectionsRequest` asks it first, so a new request with an `id` or a `download_…`
with a `sha` works for both without further code; one that is only about this program goes
into `_always`. `TorrentDownloads.before`, `othersFirst` and `wholeThere` are how two
programs take turns with one file.
The server never waits for a module. `Restarts` says when something that keeps
failing is tried again. `watch/incidents.dart` notes what went wrong and what was
done; `watch/standstill.dart` watches the server itself.

## Storing and reading files without holding the screen (2026-12-23)

- `MediaArchive.putBytesAsync`, `putHostedAsync`, `getAsync` and
  `beginHostedAsync` (reticulum-dart; a `HostedUpload` with awaited `add`,
  `finish`, `abort`) do the work on the store's worker (core
  `MediaStoreWorker`, started with the openers in `ProfileService.load`) and
  inline where there is none. New code uses these, never `putBytes`,
  `putHosted`, `get` or `beginHosted`, from anything a screen waits for.
- `StoreWorker` (core `storage/store_worker.dart`) is the shape for any other
  store: named operations on a second handle of the same file.
- `xprsKnownArchiversLater` (core): `xprsKnownArchivers` read on the reading
  thread of the archive; the answer is kept for both.
- `XprsHistoryServer.serveInlineLater` (core): the whole answer to a
  `cmd:history` for a socket, its result codes signed on the crypto worker.
- `xprsComposeAway(() => [...])` (core, `xprs_sig.dart`): whatever a composer signs
  with `xprsSign`, signed on the crypto thread instead. The composer stays as it is
  and must be synchronous. For what the device says by itself.
- `XprsArchive.warmNewest(types, limit:)` (core): the newest of some types, read
  ahead on the reading thread for a caller that cannot wait.
- `MeshService.readAhead` (core): completes when what is read ahead at the start is
  there, at most 5 s after the first who waits. For what starts with the app and
  would otherwise read the archive itself.
- `XprsArchive.cameLateLater`, `correctionsInLater` (core): two questions of their
  own read on the reading thread; the operations of `_ArchiveReader` are the shape
  for the next.
- `MeshStore.pendingCount()` / `owesMail` (core): a number to show, and the
  decision. Never decide by the number.
- `XprsCanonical.knowing` (core): awaited before copies are handed to the archives.
- `WappEventBroker.later(job)` (core): work of the host in a turn of its own, in one
  row with the wapps that wait for theirs.
- `WappEngine.load(bytes, background: true)` (app): compiled on one core, after the
  others, for a wapp nobody waits for.
- A wapp with much to do takes a piece a call and publishes an event to itself for the
  next (`CHAT_MORE`, `SOCIAL_MORE`, `CI_MORE` in apps). The content must not be empty:
  the host does not hand on an event without one.
- `PacketGateway.hold()` / `release()` (core): packets wait at the door, in order,
  while whoever receives them is being set up.
- `XprsArchive.queryLater` (core): the packet archive read on a thread of its
  own. Whoever can await uses it, never `query` (performance.md 8.65).
- `XprsArchiveAsk` with `XprsArchive.ask` / `askLater` (core): one question to
  the archive as a value, with everything `query` knows (own rows, mail of a
  person, about whom), answered here or on the reading thread.
- `XprsProfiles.pictureSeen(call)` (core), `stationAvatarImage(call, later: true)`
  (app): the picture of somebody in a list. Null while the reading thread of the
  archive looks; `XprsProfiles.revision` ticks once for all who were asked about.
- `XprsArchive.hasExchangedLater(a, b)` (core): whether two callsigns ever wrote
  to each other, read on the reading thread of the archive; `hasExchanged` only
  where the answer is needed at once.
- `WappEventBroker.wakeAgain(engineId)` (core): a turn of its own for a wapp, in one
  chain with all others.
- `WappEngine.kvSetSoon` (app): a setting that changes with every letter.
- `XprsProfiles.nickSeen` / `pictureSeen` (core): name and picture for a list being
  drawn; `revision` ticks when they are read.
- `XprsArchive.holdsLater(id)` (core): is this packet held, answered by the reading
  thread; `wireById` only where the answer cannot wait.
- `xprsWarmMetered(calls)` (core): which archives are on mobile data, looked up on
  the reading thread before `xprsArchiverMetered` is asked for each.
- `stationProofWarm(proof)` (core): both signatures of a station's proof on the
  crypto thread, before `stationProofFault`.
- `XprsArchive.warmCoHeld` (core): the list of who shares an archive, read in
  slices of 8 ms. The shape for any list kept in memory and read again at times:
  whoever asks meanwhile gets the list as it was.
- `XprsArchive.coHeldReady` (core): awaited before `partners` or `sharedWith`
  by whoever can wait; who cannot gets nobody until the first reading is done.
- `XprsArchive.newestPtsLater(call, types:)` (core): the date of the newest row
  held of somebody, for the `since:` of a question, read off the main isolate.
- `XprsPeople.initLater` (core): the record of people read on another thread.
- `MeshStore.sweepSliced`, `countsLater`, `countsSeen` (core): the custody
  store cleaned in slices, and counted on its own thread.
- `xprsPrimeProfilePub` (core): the public key of the profile worked out once,
  on another thread, before the start needs it.
- A schema mark in the store of a wapp (`INDEX_SCHEMA`, `ROOM_SCHEMA` in
  `apps/chat/db.c`): one keyed read instead of every CREATE and ALTER.
- `XprsPublisher.publishAsk` (core): anything this device or person asks,
  signed on the crypto worker. Never `publishWire` with an unsigned ask.
- `RnsCrypto.xprsPrime` (reticulum-dart): the long-term secret with a peer,
  worked out on the crypto worker and kept, before something is sealed or
  opened with it.
- `ScanGuard` (reticulum-dart `util/scan_guard.dart`): tests fail on a
  statement that reads a whole table; `ScanGuard.keyOf` names a statement.
- `tool/stall_gate.py`: `run` on a bench phone, `check` in `release.sh`;
  a device's own taps go in `tool/stall_gate/<device>.json`.


### What one act cost a wapp

**File:** `lib/wapp/wapp_cost.dart`

`WappCost.total(appId, 'db')` gives (calls, microseconds) since the start,
never reset: read it before and after an act and subtract. The room open
line (`perf: room open`, performance.md 8.51) is made this way; use it for
any other act that should name its own cost.

### Work in the scheduler's idle turns

**File:** `lib/wapp/geoui/widgets/rooms_field.dart` (`_warmKick`)

`SchedulerBinding.instance.scheduleTask(fn, Priority.idle)` runs `fn` when
no frame is due and no animation runs. One item per turn, the turn asks for
the next, the chain ends with the queue: background reading for a screen
with no timer. Take the same shape for any other read-ahead.

## People logged in on a station: `XprsPersonArchives`, `XprsPersonCopies` (core, 2026-12-26)

Somebody uses a station that is not their device (terminal, page).

- `XprsPersonCopies.instance.said(wires)`: a signed packet of a person, or its parts,
  handed to every archive they declared (and to one archive of the recipient). Copies for
  an archive that is away wait on disk; `flush()` is called when a way is there. The
  visitor door calls it for everything it takes, so a new kind of packet needs nothing.
- `XprsPersonArchives(call, visitor)`: `known()` looks up what they declared, `read(...)`
  brings their mail both ways from each archive, `file(...)` a private file as them.
- `StationVisits.toAs(archive, who)`: a visit with the proof of somebody else than the
  owner of this station, over the same link.
- `XprsEmailAccount`, `XprsEmailReader.of`, `XprsEmailSender.sendAs`: e-mail for such a
  person.
- `PersonKv` (server): what a wapp keeps for a person, locked with their key.

## The terminal program in the desktop bundle (2026-12-27)

`bin/xprs_cli.dart` is the `xprs` command for a terminal (docs/plan-ssh.md F):
plain Dart over `XprsCommand` of the core, no Flutter. `tool/build_cli.sh
<bundle>` compiles it into a desktop bundle as `lib/xprs-cli`, and
`linux/runner/main.cc` hands a launch with any word that is not a link to it
before the window starts, so one `xprs` serves both. Another console tool
of the app goes the same way: a program in `bin/`, logic in the core, built
into the bundle by a script the release workflow calls.

`tool/build_termux.sh` builds the same program as a package for Termux
(Android, ARM 64): compiled for Android and put beside the small Dart runtime
Termux builds, both pinned to one Dart version. Its last step runs in a
Termux image (`TERMUX_RUN`), no phone needed. The package and its installer
are in the website repository, `termux/`. Another console tool for Termux
goes the same way.

## A terminal on a wapp page: `$type:"terminal"` (2026-12-27)

`lib/wapp/geoui/widgets/terminal_field.dart` `TerminalField` draws a core
`TermScreen` in a fixed-width font with one box under it that raises the keyboard
and hands every key over as typed (no key buttons: the keyboard has them). It is fed by a
`StationScreen` (`lib/wapp/station_screen.dart`, a `ChangeNotifier` over the
core's `StationTextClient`), which the page makes per `terminal` field and
disposes with itself. Another source of terminal text (a local shell, a
board's console) gives the widget its own `StationScreen`-shaped holder; the
widget decides nothing about where text comes from. Games is the first wapp
with it, and is seeded by default (`_kDefaultSeedNames`).
A screen whose only field is a `terminal` fills the page and shrinks with the
keyboard (`GeoUiScreenRenderer`); never size a field from where it stands on a
page that scrolls.

## A page of pictures and buttons: `SceneField`, `StationSceneField` (2027-01-01)

`lib/wapp/geoui/widgets/scene_field.dart` `SceneField` draws a page a wapp
describes in blocks (tiles, chips, meters, pictures, cards, a race, a year of
days, a table, choices, a number picker, a line to write): one column with the
choices under the thumb on a phone, words left and buttons right on a wide
window. A choice with a `key` answers to it on a keyboard, and no button shows
a number: that belongs to a terminal. It
knows nothing of games: a tutorial, a quiz or a setup guide is the same page.

`station_scene_field.dart` `StationSceneField` is that page for a wapp played
on the main station (`"$type": "terminal", "scenes": true`): it draws the
page a `StationScreen` holds (`scene`, `waiting`, `tap(line)`), keeps the last
one when the station is out of reach, and turns the back of the system into
the way back of the page with a `PopScope` of its own, so the wapp page needs
to know nothing. `tool/scratch/scene_shots_test.dart` draws pages kept as JSON
with the real widget, for a phone and a desktop.

`station_choice_field.dart` `StationChoiceField` is the list of stations such a
wapp may be played on (`"$type": "station", "for": "<terminal field>"`): the main
one, those the person added, add and remove. `StationScreen.playOn(call)` moves
the open screen; `StationTextClient.choose` / `forget` / `stationOf` /
`isStation` (core) keep the choice per wapp. Nothing is asked of a station for
the list.

## Software radio on USB (2026-12-30)

Core `lib/src/services/radio/`, all but the capture pure and usable alone:

- `FmReceiver(rate, signed)`: raw I/Q bytes in, 48 kHz of one narrow FM channel
  out. Any protocol on an FM channel starts here.
- `PacketModem(onFrame)`: 1200 baud AFSK to HDLC frames with the checksum
  checked; `PacketModem.modulate` makes the sound, for tests.
- `RadioCarrier`, `RadioLanguage` and their lists `kRadioCarriers`,
  `kRadioLanguages` (`radio_languages.dart`): where a new protocol is added.
- `Ax25Frame.parse` / `encode`, `AprsPacket.read` (messages, positions in all
  three forms, weather), `aprsRiding` (a symbol to a `type:` of XPRS.md 21.2).
- `RadioCapture.start(device, hz, gain, onEvent:)`: a radio on Linux on its own
  isolate; `listRadios()`, `radioChanges()`.
- `RadioService`: the `X4` of each radio, its settings, its state for a wapp, and `send`.
- `SimulatedAir`: two devices on one air without a transmitter, for a bench.

## Where a packet came from (2026-12-30)

`XprsOrigin.of(packet)` (core `services/xprs/xprs_origin.dart`): network, bearer and
frequency of words a gateway brought in, from `znet:` `link:` `freq:` or from the
callsign (XPRS.md 9.11.5). A new gateway writes them with `XprsOrigin.fields`. A wapp
reads `carried`, `carriedName`, `carriedLink`, `carriedFreq` of its row.
`xprsFreq(hz)` is the one way to write a frequency.

## Reaching a device that is asleep: `XprsKnock`, `XprsGiving` (core, 2026-12-31)

A phone on battery holds no hub; what reaches it is the socket to its archives.
`XprsKnock.instance.ask(holder, self:, ref:, namedBy:, later:)` sends one signed `cmd:file` to
the holder and to its archives and says what it answered (`KnockAnswer`); open the links after
`gives`. `leave(holder, wire)` does the second half for an ask that was sent already. The
archive passes it down the socket at once and never carries bytes.

`XprsGiving.instance.wants(who, sha, name:, bytes:, later:)` is the one place that decides
whether this device gives something to somebody far away now: true, false, or null while its
owner is asked. `coming()` keeps the device awake and on a hub while something moves.
The host shows `asks` / `changes` and calls `answer(key, yes:)`.

A notification can carry buttons: `XprsNotification(actions: {'yes': 'Allow'}, onAct: ...)`,
answered without opening the app on Android and on a Linux desktop.
