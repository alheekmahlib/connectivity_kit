## 0.5.0

Fix: the app no longer reports "no internet" while the internet is working, and
the offline queue no longer loses, duplicates or gives up on tasks.

Connection:

- `offline` now needs `offlineConfirmations` (default `2`) consecutive failed
  probes, retried after `failureRetryInterval` (default `3s`). Previously one
  failed probe showed `offline` for up to `recheckInterval`.
- The probe falls back to other hosts and ports (`fallbackProbeTargets`), so a
  network that blocks `1.1.1.1:53` is no longer "offline". A custom `probeHost`
  is still probed alone by default.
- The status is rechecked when the app resumes, and probing pauses in the
  background. New `checkNow()` on the service and the controller.
- An interface loss during a running probe is no longer overridden by that
  probe's stale success; a probe slower than `recheckInterval` no longer
  cancels itself forever.
- `init()` no longer throws when the platform check fails (it retries), and
  repeated calls await the same initialization.
- `other`, `bluetooth` and `satellite` interfaces count as connected; a VPN over
  mobile data is `cellular`, not `wifi`.
- `connectionStream` seeds every listener and no longer duplicates events after
  a quick re-subscription.
- Passing a `reachabilityProbe` now enables it without `enableReachability`.

Queue:

- Network failures do not use up attempts (`isNetworkFailure` on
  `QueueTaskRetrying`, `TaskOfflineException`,
  `TaskQueueOptions.isNetworkError`).
- A handler that outlives `taskTimeout` is not run a second time alongside
  itself, and its late success counts. New `registerTaskHandler` passes the
  whole task, so `task.id` can be an idempotency key.
- Stored tasks survive `dispose()` before `init()`, `enqueue()` during `init()`,
  a failed load, and a single corrupt record.
- `GetStorageQueueStore.save` completes after the disk write and reports its
  errors; saves never overlap.
- `TaskQueueController` follows the start of draining and manual removals (new
  `TaskQueueService.changes` stream).

Behavior changes to check when upgrading:

- `enqueue` throws `ArgumentError` for payloads JSON cannot encode, and handlers
  receive the decoded copy: a `List<String>` arrives as `List<dynamic>`, as it
  already did after a restart.
- A new task with a `groupId` also replaces a **failed** task of that group, and
  `retryTask` drops a failed task superseded by a newer pending one.
- On Windows, Linux and non-sandboxed macOS the queue file moved from the shared
  Documents folder to the app's support directory. An existing file is copied
  once and left in place.
- New direct dependency: `path_provider` (already used by `get_storage`).

## 0.4.1

Fix: `init()` no longer blocks on the initial reachability probe.

- With `enableReachability: true`, `init()` used to await the TCP probe
  (up to `reachabilityTimeout`, default `5s`), freezing the caller — app
  startup stayed on the native splash for the full timeout on networks that
  filter the probe host (e.g. `1.1.1.1`) while fully online, and on
  connected-but-dead Wi-Fi. `init()` now returns right after the fast
  platform connectivity check and broadcasts the interface status
  immediately; the probe runs in the background and the status flips to
  `offline` via the usual debounce when the probe fails.
- Behavior note: the first status broadcast is now the optimistic interface
  status (`wifi`/`cellular`) and may be refined to `offline` a moment later,
  instead of staying `offline` (the pre-broadcast default) until the probe
  completes.

## 0.4.0

Fix: late subscribers to `connectionStream` no longer starve until the next
network transition, and a transient reachability failure no longer sticks as
`offline` forever.

- `connectionStream` now seeds every new listener with the current status
  immediately on subscription (then changes only, as before). Consumers that
  subscribe after `init()` completes — e.g. providers built with the first UI
  frame after `runApp()` — previously missed the initial status forever: the
  broadcast stream had no replay and unchanged statuses are suppressed, so a
  UI "offline" banner could stay amber for the whole session on a stable
  network.
- New `ConnectionOptions.recheckInterval` (default `30s`, active only with
  `enableReachability: true`): periodically re-probes real internet access
  against the last known interface status, recovering from a transient probe
  failure without waiting for an OS interface change. `Duration.zero` or less
  disables the periodic recheck.

## 0.3.0

BREAKING: the default queue store now persists via `get_storage` instead of
`shared_preferences`.

- `SharedPreferencesQueueStore` is replaced by `GetStorageQueueStore`
  (same versioned-JSON format under the same key, inside a dedicated
  `connectivity_kit` get_storage container isolated from the host app's own
  container).
- Queues persisted by ≤ 0.2.1 (in `shared_preferences`) are **not migrated**:
  pending tasks are dropped on the first launch after upgrading.
- Dependency change: `get_storage: ^2.1.1` replaces `shared_preferences`.

## 0.2.1

Fix: a failed disk-store creation no longer aborts `TaskQueueService.init()`.
On devices where the `shared_preferences` platform channel is unavailable
(e.g. some old Huawei devices during Impeller's Vulkan→OpenGLES fallback),
`getInstance()` throws inside `init()`, which — awaited in the host app's
`main()` — left the app hung on the splash screen forever.

- `init()` now falls back to a new in-memory `MemoryQueueStore` when creating
  `SharedPreferencesQueueStore` fails: the queue keeps working for the
  session; pending tasks simply don't survive restarts in that degraded case.
- `MemoryQueueStore` is public and injectable for session-only queues.
- `TaskQueueService.defaultStoreFactory` (`@visibleForTesting`) replaces the
  built-in store creation in tests.

## 0.2.0

Offline task queue: enqueue anything that needs the internet (sending notes,
syncing, …) and it executes automatically in the background once connectivity
returns — across app restarts, with no user intervention.

- `TaskQueueService`: persisted serial (strict FIFO) task queue driven by
  `ConnectionService`. Loads saved tasks on `init()` and drains them when
  online; enqueue while offline just waits.
- Tasks are serializable data (`QueuedTask`: type + JSON payload), executed by
  app-registered handlers (`registerHandler`) — survives app restarts.
- Bounded retries with exponential backoff (`5s → 10s → 20s`, capped at 60s),
  default 3 attempts, then the task is marked `failed` (persisted) and a
  `QueueTaskFailedPermanently` event is emitted. A per-task timeout
  (default 30s) keeps one hung task from blocking the queue.
- Optional `groupId` coalescing: a new task replaces an older pending task
  with the same key (latest-wins).
- Injectable `QueueStore` with a default `SharedPreferencesQueueStore`
  (versioned JSON under a single key). Swap in an encrypted store for
  sensitive payloads. New dependency: `shared_preferences`.
- `TaskQueueController`: GetX controller exposing reactive
  `pendingCount` / `failedCount` / `isDraining`, plus `retryTask` /
  `clearFailed` passthroughs.
- Queue events on a broadcast stream (`QueueTaskEnqueued`, `QueueTaskSucceeded`,
  `QueueTaskRetrying`, `QueueTaskFailedPermanently`, `QueueDrained`).
- Manual controls: `removeTask`, `retryTask`, `clearFailed`.
- Docs: README updated to the current `Connection*` class names and covers the
  queue; example app demonstrates sending notes offline.

## 0.1.1

Breaking rename to clarify the public API (old names removed).

- `InternetConnectionService` → `ConnectionService`,
  `InternetConnectionOptions` → `ConnectionOptions`,
  `InternetConnectionController` → `ConnectionController`.
- `ConnectivityStatus` values renamed to `wifi` / `cellular` / `offline`
  (previously `connected` / `phoneData` / `disconnected`).

## 0.1.0

Initial release.

- `ConnectivityStatus` (`wifi` / `cellular` / `offline`) with
  `isOnline` / `isCellular` helpers.
- `ConnectionService`: broadcast status stream, emits only on change,
  configurable disconnect debouncing, safe `dispose` before `init`,
  initial-state/stream race fix.
- Optional real reachability probing (`enableReachability`) via direct TCP
  probe with injectable `ReachabilityProbe`; no-op on web.
- `ConnectionController`: GetX controller with reactive
  `connectionStatus`, injectable service, clear error when the service is not
  registered.
- Injectable `ConnectivitySource` for testing without platform channels.
