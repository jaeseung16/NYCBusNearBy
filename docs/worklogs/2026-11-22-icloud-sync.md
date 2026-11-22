# 2026-11-22: iCloud sync Step 2, sync favorites through iCloud

Following `docs/plans/icloud-sync.md`, Step 2.

## Step 1 check
- Step 1 is done: commit c40eb7c ("feat: Move favorites to an App Group") has both entitlements,
  the App Group store with the move from `.standard`, and `loadSyncedIds()`/`saveSyncedIds(_:)`.
  The 2026-11-17 worklog records the passing migration test.

## Code
- `Model/FavoriteStopsStore.swift`: `makeEncoder()` and `makeDecoder()` (`.iso8601`,
  `.sortedKeys`), used by `load()`, `save(_:)`, and the iCloud sync.
- `Model/FavoritesCloudSync.swift` (new, `@MainActor final class`):
  - `start(onExternalChange:)` observes `didChangeExternallyNotification` on the main queue. The
    closure takes the reason (`Int`) and changed keys (`[String]`) out of the notification, then
    calls `MainActor.assumeIsolated`. Then it calls `synchronize()`, which logs an error when it
    returns `false` (no entitlement, for example in an unsigned CLI build).
  - Reasons: server and initial-sync changes merge; account change clears the synced IDs, then
    merges; quota violation logs an error.
  - `merge(local:)` follows the plan's five merge rules and logs the kept count and the IDs removed
    remotely, added remotely, and uploaded. Cloud values that don't decode, or whose ID doesn't
    match the key, are logged and skipped, never deleted.
  - `upload(old:new:)` compares only IDs, nicknames, and order, so a snapshot refresh writes nothing.
  - `accountChanged()` clears `favoriteSyncedIds`.
- `ViewModel.swift`:
  - `favoritesSync` (lazy, uses `favoritesStore`).
  - `init` starts the sync and merges right after loading the local favorites.
  - `FavoritesChangeOrigin` (`.local`, `.cloud`). `updateFavorites(origin:_:)` uploads only
    local changes; `favoritesDidChange()` (App Shortcut parameters) runs for both.
  - `mergeFavoritesFromCloud()` merges, then calls `refreshFavoriteSnapshots()` to recompute
    `missingFavoriteIds` and fix the snapshots of favorites added on another device.
  - `syncFavorites()`: `synchronize()`, then merge.
- `ContentView.swift`: calls `viewModel.syncFavorites()` when the scene becomes active.
- `project.pbxproj`: added `FavoritesCloudSync.swift` to the `Model` group and the Sources phase.
- `CLAUDE.md`: a "Favorites" paragraph under Architecture.
- `docs/plans/icloud-sync.md`: status set to Step 2 code written.

## Verification
- Simulator CLI build (`CODE_SIGNING_ALLOWED=NO`) succeeds with no warnings in the changed files.
- Not yet done (needs a signed build and an iCloud account): the Xcode run on a simulator signed in
  to iCloud (`synchronize` succeeds and the first merge uploads the existing favorites), and the
  device tests in the plan's Testing table. Then the commit "feat: Sync favorites through iCloud".

## Forcing an iCloud sync in Xcode 27
- The user reported that Simulator is now Device Hub and has no Features > Trigger iCloud Sync menu
  item. `xcrun simctl icloud_sync <device>` still exists in Xcode 27.2 (checked with
  `xcrun simctl help`). Replaced the menu reference in the plan's Testing section with
  `xcrun simctl icloud_sync booted`. Foregrounding the app also syncs, because `ContentView` calls
  `syncFavorites()` when the scene becomes active.

## `simctl icloud_sync` fails with BRCloudDocsErrorDomain 153
- The simulator log (iPhone 18 Pro) shows `bird`, the iCloud Drive daemon, returning error 153
  because "iCloud Drive not supported". `simctl icloud_sync` triggers only iCloud Drive; key-value
  storage runs in `syncdefaultsd`, so the command doesn't apply. Replaced it in the plan: bring the
  app to the foreground instead.
- The same log shows KVS working: the app logged no `synchronize` failure, and `syncdefaultsd`
  fetched and sent `com.apple.KeyValueService` changes (`reason=manual`) at launch and on foreground.
  The first merge had nothing to do (0 favorites on this simulator). The "Manatee is not available"
  errors are for Apple's end-to-end encrypted zones, not the app's store.

## Simulator test and commit
- Simulator 1 (2 favorites): first merge `kept=2, uploaded=[]` (already in iCloud from an earlier
  run), then a server change (reason 0) for `favorite.402082` and another merge. So the device
  receives KVS updates for the app's store.
- Simulator 2 (0 favorites): only its own launch merge. Nothing arrived from simulator 1. KVS sync
  between two simulators is unreliable, so this isn't conclusive; the user chose to test on devices
  through TestFlight (Step 3).
- Plan status: Step 2 implemented.
- Committed "feat: Sync favorites through iCloud" (code, project, CLAUDE.md, the plan, and this
  worklog). Unrelated doc changes in the working tree were left out.
