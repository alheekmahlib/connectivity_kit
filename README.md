# connectivity_kit

Lightweight internet connection monitoring and offline task queuing for Flutter
apps, built on top of
[`connectivity_plus`](https://pub.dev/packages/connectivity_plus) with a ready
GetX controller. Share one implementation across all your apps instead of
copy-pasting connectivity files into every project.

## Features

- **Single `ConnectivityStatus` stream** — `wifi` (Wi-Fi / Ethernet / VPN /
  other), `cellular` (mobile data / satellite, including a VPN over them), or
  `offline`; only actual changes are emitted.
- **Disconnect debouncing** — transient network flaps are ignored for a
  configurable duration (default 3s).
- **Optional reachability probing** — `connectivity_plus` only reports the
  network *interface*; a device behind a captive portal still shows as
  "connected". When enabled, the service verifies real internet access with a
  direct TCP probe. Several targets are tried and `offline` needs consecutive
  failures, so one blocked host or one dropped probe is not an outage.
- **Rechecks on resume** — probing pauses in the background and the status is
  refreshed as soon as the app returns to the foreground.
- **Offline task queue** — enqueue anything that needs the internet (sending a
  note, syncing, …). Tasks persist across app restarts and execute
  automatically in strict FIFO order once connectivity returns — retries,
  backoff, and failure states included, with no user intervention.
- **GetX integration** — `ConnectionController` exposes reactive
  `connectionStatus`, `isOnline`, and `isCellular`; `TaskQueueController`
  exposes reactive queue stats (`pendingCount`, `failedCount`, `isDraining`).
- **UI-agnostic core** — the services are framework-free apart from Flutter
  logging; show your own snackbars/banners in the consuming app.

## Installation

Add the git dependency to your app's `pubspec.yaml`:

```yaml
dependencies:
  connectivity_kit:
    git:
      url: https://github.com/alheekmahlib/connectivity_kit.git
      ref: v0.5.0
```

To upgrade, bump the `ref` to a newer tag and run `flutter pub get`.

### Platform permissions

With `enableReachability: true` the app itself opens sockets. Without these
permissions every probe fails and the status is always `offline`:

- **Android** — Flutter adds `INTERNET` to debug and profile builds only. Add it
  to `android/app/src/main/AndroidManifest.xml` for release builds:

  ```xml
  <uses-permission android:name="android.permission.INTERNET"/>
  ```

- **macOS (sandboxed)** — add this to both `.entitlements` files:

  ```xml
  <key>com.apple.security.network.client</key>
  <true/>
  ```

## Usage: connection monitoring

Initialize once (e.g. in `main`) before first use:

```dart
final service = ConnectionService(
  options: const ConnectionOptions(enableReachability: true),
);
await service.init();

Get.put(service, permanent: true);
Get.put(ConnectionController(), permanent: true);
```

React to the status in your UI:

```dart
Obx(() {
  final controller = ConnectionController.instance;
  return controller.isOnline
      ? const MainView()
      : const NoInternetView();
});

// Or match on the exact status:
switch (controller.connectionStatus.value) {
  case ConnectivityStatus.wifi: // Wi-Fi / Ethernet / VPN / other
  case ConnectivityStatus.cellular: // mobile data / satellite
  case ConnectivityStatus.offline:
}
```

Without GetX, listen to the service stream directly:

```dart
final service = Get.find<ConnectionService>(); // or hold your own instance
service.connectionStream.listen((status) {
  debugPrint('Connection changed: $status');
});
```

Every new listener receives the **current status immediately** on
subscription (a seed), then only actual changes — so consumers created after
`init()` (e.g. providers built with the first UI frame) never miss the
initial status.

Check on demand, e.g. from a "Retry" button or before opening a screen that
needs the internet:

```dart
final online = await service.checkNow(); // or ConnectionController.checkNow()
```

### Connection options

All options have sensible defaults and live in `ConnectionOptions`:

| Option | Default | Description |
| --- | --- | --- |
| `disconnectDebounce` | `3s` | How long a disconnect must persist before `offline` is emitted. |
| `enableReachability` | `false` | Verify real internet access (TCP probe) before reporting online. |
| `reachabilityTimeout` | `5s` | Timeout for the reachability probe. |
| `probeHost` / `probePort` | `1.1.1.1` / `53` | First probe target (direct TCP, no HTTP overhead). |
| `fallbackProbeTargets` | Cloudflare and Google, ports 53 and 443 | Tried when the first target fails or is slow; one success is enough. The defaults apply only to the default `probeHost`/`probePort` — a custom host is probed alone unless you pass a list. |
| `offlineConfirmations` | `2` | Consecutive failed probes before `offline` is reported. |
| `failureRetryInterval` | `3s` | Delay before re-probing after a failure; doubles up to `recheckInterval` once offline. |
| `recheckInterval` | `30s` | Periodic re-probe while online, and the cap for retries while offline. `Duration.zero` disables both. |

Notes:

- With reachability on, the first status after `init()` is the optimistic
  interface status; a real outage is reported after the confirmations plus
  `disconnectDebounce`.
- Passing a `reachabilityProbe` turns reachability on, whatever
  `enableReachability` says.
- With `enableReachability: true` on the **web**, the probe is a no-op and the
  interface status is trusted (direct sockets are unavailable in browsers).
- Showing user-facing messages (snackbars, banners) is intentionally left to
  the consuming app — subscribe to `connectionStream` or observe
  `connectionStatus`.

## Usage: offline task queue

The queue turns "send this when the internet is back" into a one-liner. Tasks
are serializable data (a `type` + JSON `payload`) executed by handlers you
register, so they survive app restarts.

Set it up after the connection service, **registering handlers before
`init()`**:

```dart
final queue = TaskQueueService(connectionService: service);
queue.registerHandler('send_note', (payload) async {
  await api.post('/notes', body: payload); // your network call
});
await queue.init();
Get.put(queue, permanent: true);
Get.put(TaskQueueController(), permanent: true);
```

Enqueue work from anywhere — online it executes immediately (in FIFO order),
offline it waits:

```dart
await queue.enqueue(
  type: 'send_note',
  payload: {'title': '…', 'body': '…'},
  groupId: 'note_42', // optional: replaces an older pending or failed task
                      // with the same key (latest-wins)
);
```

The payload must be JSON-encodable: `enqueue` throws an `ArgumentError` for
values such as `DateTime`, and stores a copy as JSON would return it.

### Duplicate delivery

Delivery is **at least once**: if the app is killed after the server accepted a
task but before the queue recorded it, the task runs again. When a duplicate is
harmful, register with `registerTaskHandler` and send `task.id` as an
idempotency key — it stays the same across retries and restarts:

```dart
queue.registerTaskHandler('send_note', (task) async {
  await api.post('/notes', body: task.payload, idempotencyKey: task.id);
});
```

Observe progress in the UI:

```dart
Obx(() {
  final controller = TaskQueueController.instance;
  return Badge(
    label: Text('${controller.pendingCount.value}'),
    child: const Icon(Icons.schedule),
  );
});
```

Or react to lifecycle events (for snackbars, local DB updates, etc.):

```dart
queue.events.listen((event) {
  switch (event) {
    case QueueTaskSucceeded():
      debugPrint('sent: ${event.task.id}');
    case QueueTaskRetrying(attempt: var n, error: var e):
      debugPrint('attempt $n failed: $e');
    case QueueTaskFailedPermanently(error: var e):
      debugPrint('gave up: $e');
    case QueueTaskEnqueued() || QueueDrained():
      break;
  }
});
```

Failed tasks stay stored with their `lastError`; retry them individually
(`queue.retryTask(id)` / `controller.retryTask(id)`) or drop them
(`clearFailed()`).

### Queue options

Defaults live in `TaskQueueOptions`:

| Option | Default | Description |
| --- | --- | --- |
| `maxAttempts` | `3` | Attempts before a task is marked `failed` permanently. |
| `initialRetryDelay` | `5s` | Delay before the first retry; doubles each attempt. |
| `retryDelayFactor` | `2` | Backoff multiplier between retries. |
| `maxRetryDelay` | `60s` | Backoff cap. |
| `taskTimeout` | `30s` | Per-execution timeout (counts as a failed attempt) — keeps a hung task from blocking the serial queue. |
| `isNetworkError` | — | Classify your own errors as network failures, e.g. Dio's `connectionError`. |

Behavior notes:

- Execution is **strictly serial FIFO**; a task that failed with attempts left
  keeps its position but is skipped until its retry time, so it never blocks
  the tasks behind it.
- **Losing the network does not use up attempts.** After a failure the queue asks
  `ConnectionService.checkNow()`; if there is no connection the task waits for
  it to return, however long that takes. This is most accurate with
  `enableReachability: true`. A handler can also throw `TaskOfflineException`.
- Dart cannot cancel a running handler, so one that passes `taskTimeout` keeps
  running. Its task (and any task with the same `groupId`) is not started again
  until it finishes or twice the timeout passes; a late success counts as
  success. Set a shorter timeout on the request itself.
- An unregistered task type is treated as a retryable failure — registering
  handlers slightly after `init()` is safe within the attempt budget.
- On **web**, persistence uses `get_storage` (localStorage); very large
  queues could hit storage limits.

### Storage & privacy

The default `GetStorageQueueStore` persists the queue as versioned JSON
under a single key inside a dedicated `get_storage` container
(`connectivity_kit`), isolated from the host app's own GetStorage container.
On Windows, Linux and non-sandboxed macOS the file lives in the app's support
directory; elsewhere it uses the `get_storage` default.
It is **not encrypted** on most platforms — for sensitive
payloads, implement `QueueStore` yourself (wrapping e.g.
`flutter_secure_storage` or an encrypted database) and inject it:

```dart
final queue = TaskQueueService(
  connectionService: service,
  store: MySecureQueueStore(),
);
```

## Testing your app

The connectivity source, the reachability probe, and the queue store are all
injectable, so you can drive fake states in widget/unit tests without platform
channels:

```dart
final service = ConnectionService(
  connectivitySource: FakeConnectivitySource(), // implements ConnectivitySource
  reachabilityProbe: FakeReachabilityProbe(),   // implements ReachabilityProbe
);

final queue = TaskQueueService(
  connectionService: service,
  store: MemoryQueueStore(),                    // or your own QueueStore
);
```

See `test/helpers/fakes.dart` for ready-made fakes.

## Platforms

Android, iOS, macOS, Windows, Linux, and web (reachability probe is a no-op on
web; queue persistence uses localStorage).

## License

MIT — see [LICENSE](LICENSE).
