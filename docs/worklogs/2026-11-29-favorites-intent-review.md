# 2026-11-29: Review: should App Intents open the app to the favorites?

Read `docs/plans/icloud-sync.md`, `docs/plans/app-intents.md`, `docs/plans/favorites.md`, and the
2026-11-10 and 2026-11-22 worklogs, then checked `AppIntents/`, `ViewModel.swift`, and `ContentView.swift`.

## Findings
- iCloud sync is done: Steps 1–3 are implemented and favorites synced between two TestFlight devices.
  Most cases in the plan's Testing table weren't reported one by one.
- Favorites already reach App Intents (favorites.md Step 4, commit 05c39ff): `OpenStopIntent` opens
  a stop, `NextBusesAtStopIntent` answers in the background, and `BusStopQuery.suggestedEntities()`
  returns the favorites.
- iCloud already feeds the intents. `favoritesDidChange()` runs for `.cloud` changes too, so it calls
  `updateAppShortcutParameters()` and a favorite added on the iPad shows up in the iPhone's Siri phrases.
- The gap: no intent opens the app to the favorites list. `ShowNearbyBusesIntent` opens whatever
  the sidebar showed last, because `showFavoritesOnly` is persisted.
- `docs/plans/app-intents.md` is out of date: its status says Phase 3 is waiting, F8 says there
  are no favorites, and Phase 4 still lists the App Group as future work.

## Recommendation (not implemented)
- Add `ShowFavoritesIntent` (`.foreground`, no parameters). It sets a request on the view model,
  and `ContentView` turns on `showFavoritesOnly` and clears the selection, following the
  `requestedStopId` pattern. That's 4 of the 10 App Shortcuts. About half a day.
- Make `ShowNearbyBusesIntent` turn the filter off, so that each of the two shortcuts always opens
  the same view.
- Update the status and findings in `app-intents.md`.

## Step 1: "Show Favorite Stops" intent
- `AppIntents/ShowFavoritesIntent.swift` (new): no parameters, `.foreground`. It sets
  `viewModel.requestedFavoritesOnly = true`.
- `ViewModel.requestedFavoritesOnly: Bool?` (`@Published`): the list an intent asked for (`true` for
  favorites, `false` for nearby), next to `requestedStopId`.
- `ContentView.showRequestedList()` runs on `.onChange(of: requestedFavoritesOnly, initial: true)`,
  so a cold launch works too. It clears `selectedBus`/`selectedStop` (on iPhone that pops back to the
  list), sets `showFavoritesOnly`, and resets the request. The existing `onChange(of: showFavoritesOnly)`
  ends edit mode when the filter is turned off.
- `NYCBusShortcuts`: "Show my favorites in …", "Show my favorite stops in …", "Show favorite bus stops
  in …". Short title "Favorite Stops", symbol `star.fill`. 4 of 10 App Shortcuts.
- `project.pbxproj`: added the file to the `AppIntents` group and the Sources phase.
- Verified: simulator CLI build succeeded, and `extract.actionsdata` contains `ShowFavoritesIntent`
  and its phrases. Not yet tested with Siri or Shortcuts on a device.

## Step 2: "Show Nearby Buses" turns the filter off
- `ShowNearbyBusesIntent` now has `@Dependency viewModel` and a `@MainActor perform()` that sets
  `requestedFavoritesOnly = false`. The same `showRequestedList()` turns off the filter and clears
  the selection, so this shortcut always opens the nearby list. That's the "pop back to the stop
  list" follow-up from Phase 2 of `app-intents.md`.
- Verified: simulator CLI build succeeded. Not yet tested on a device.

## Step 3: `docs/plans/app-intents.md` brought up to date
- Status: Phase 3 candidate 3 is done (2026-11-15), and "Show Favorite Stops" was added (2026-11-29).
- Findings F2, F3, F4, F8, and F9 are marked resolved, and F7 has the measured feed time.
- Phase 2: records that "Show Nearby Buses" now turns the filter off. The "pop back to the stop
  list" follow-up is marked done.
- Phase 3: new "Implemented" subsection listing the stop intents, the favorites shortcut, and the
  shortcut count (4 of 10).
- Phase 4: the favorites are already in the App Group. A Control can run `ShowFavoritesIntent`.
- Decisions: what's still open is candidates 1, 2, and 5.
