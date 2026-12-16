# 2026-12-16 App Review: "no buses are shown"

## Report
App Review (iPad Air 11-inch M3, iPadOS 27.2.1) couldn't see any bus arrivals with the location set in New York.

## Investigation (no code changed)
- The API key setup is fine. `MTABusTimeAPIKey` comes from `Config/Secrets.xcconfig`, which is the base configuration for both Debug and Release.
- Live feeds work at night. At 05:10 EST all three feeds (`tripUpdates`, `vehiclePositions`, `alerts`) returned HTTP 200. `tripUpdates` was about 1 MB. A night-time review alone doesn't explain an empty app.
- Likely causes:
  1. The sidebar row (`BusStopRowView`) shows only the name, stop ID, and distance. Nothing shows that buses exist until the user taps a stop. Many nearby stops have no arrivals within `maxComing` (30 min), so the nearest stop often shows "No Buses". On iPad the content column is empty until a stop is selected.
  2. Feed failures are silent. `downloadFromMTAInfo()` appends `true` for every wrapper, even when the download threw and an empty `MTAFeedWrapper()` was used. So `getAllDataAsync()` always returns true, and the "Can't access MTA feed" alert never appears.
  3. Nothing downloads again when the scene becomes active. Predictions downloaded at launch age out of the `isValid` window if the app sits in the background, until the user taps Refresh, which is only enabled after 60 s.

## Recommendation
- Show the number of upcoming buses (and the next arrival time) in each sidebar row, using the `busesByStop` that `updateStopsAndTrainsNearby()` already computes. Dim stops that have no buses.
- Report feed failures correctly, refresh on becoming active when the data is stale, and add App Review notes (tap a stop; suggested location; fewer routes run overnight).

## Plan written
`docs/plans/review-no-buses.md` describes three changes, one commit each:
1. Report feed failures. Success is judged by the trip updates feed. Keep the last good data
   instead of calling `resetData()` before downloading. Set `lastSuccessfulFeedDownload` only on
   success. Show an alert with Try Again at launch too. Distinguish "Can't Load Live Data" from
   "No Buses" in `BusesAtStopView`. This also makes the Siri "Can't reach the MTA bus feed"
   dialog reachable.
2. Download again in the scene's `.active` branch when the last good download is older than 60 s.
   At launch this joins the download already running.
3. Add `StopArrivalSummary` (non-canceled count and next arrival) to `BusStopRowView` for nearby
   stops and favorites. Dim the stops without buses. Redraw rows on the 10 s timer. Add a
   "Select a Bus Stop" placeholder for the empty iPad middle column.

It also includes App Review notes and a manual test checklist for each change.

## Change 1 implemented: report feed failures (not committed)
- `ViewModel.downloadFromMTAInfo()` collects each feed's result (`nil` on a throw or when the
  request can't be built). Success requires a non-empty trip updates feed. On failure every property
  keeps its last good data. On success the trip updates are replaced, and the vehicles and alerts are
  replaced only if their feeds arrived. `resetData()` is removed.
- `getAllDataAsync()` is now the only place that sets `feedAvailable` (`private(set)`). It sets
  `lastSuccessfulFeedDownload` (renamed from `lastFeedDownload`) only on success, so
  `ensureFreshFeed(maxAge:)` retries after a failure. The Siri "Can't reach the MTA bus feed"
  dialog is now reachable.
- `ContentView`: the `feedAvailable` handler uses the value it receives. `true` updates the stops;
  `false` shows "Can't load live bus data" with Try Again and OK, including at launch.
  `downloadAllData()` no longer sets the alert itself. I kept `onReceive` instead of `onChange` as
  the plan said, because `onChange` wouldn't fire for a success after another success (true → true).
- `BusesAtStopView`: added `feedAvailable` and `maxComing`. It shows "Can't Load Live Data" or
  "No buses are expected in the next N minutes…".
- Verified: the simulator build succeeded. In the iPad Air 11-inch simulator, with a 40,000-character
  key, all three feeds failed and the log said "No trip updates; keeping the data from the last good
  download". The ATT prompt covered the screen, so I didn't see the alert itself.
- Findings: the MTA server ignores the key (`key=invalid` returned 1,653 trips at 5:19 AM).
  **In iPad portrait the sidebar is collapsed at launch**, so the screen shows no stop list at all.
  This is a likely cause of the rejection. I added it to change 3 in the plan (show all columns at launch).

## Change 1 committed; change 2 implemented (not committed)
- Committed change 1 as e08a8d1 on `2026`. The user's other uncommitted doc edits were left out.
- Change 2 (`ContentView`): `refreshIfStale()` runs in the scene's `.active` branch after
  `syncFavorites()`. It calls `downloadAllData()` when `lastSuccessfulFeedDownload` is missing or
  older than `refreshThreshold` (60 s), unless a manual refresh is showing progress.
  `downloadAllData()` now sets `refreshable = false`, so the countdown restarts on any download.
  At launch, `getAllDataAsync()` joins the download `ViewModel.init` started.
- Verified: the build succeeded, and a cold launch made one download. Not verified: returning from
  the background. The ATT prompt from the first launch was never answered, so the scene stayed
  `.inactive`, and no download followed after 20 s or after 70 s. This is consistent with the code,
  but it doesn't test it. `simctl privacy` has no tracking service, and this Mac has no Simulator.app
  window to tap in, so the check is left for the user in Xcode.
- The user checked it in Xcode. After more than a minute in the background, reopening the app logged
  "It took 0.243161 sec to finish all feed downloads". Reopening it while the countdown was still
  running didn't download.

## Change 2 committed; change 3 implemented (not committed)
- Committed change 2 as 55e8c49.
- `BusStopRowView`: added a nested `ArrivalSummary` (count, minutes to the next bus) and an
  `arrivals` line under the stop name. It shows a tinted bus icon with "5 buses · 5 min" or
  "1 bus · now"; when there are none, it shows "No buses" and dims the row. With `nil`, it shows
  nothing. The row is one accessibility element, read as "5 buses, next in 5 minutes". The type is
  nested to avoid adding a file to the project.
- `ContentView.arrivalSummary(at:)` returns `nil` unless the feed is available and has loaded once.
  It counts buses that are not canceled and whose time is still ahead. This differs slightly from the
  plan: buses up to 1 minute past are left out, so the count and the "next" time agree. A `now`
  state updated by the 10 s timer redraws the rows. It is used for nearby rows and favorite rows.
- iPad: the content column shows "Select a Bus Stop" when nothing is selected.
  `NavigationSplitView(columnVisibility:)` starts at `.all`.
- Verified on the iPhone 18 Pro simulator at 40.7506, -73.9935 at 05:39: the rows showed counts
  ("5 buses · 5 min", "1 bus · 19 min"), and two stops were dimmed with "No buses".
- Not verified: iPad portrait still showed the sidebar collapsed. The placeholder was visible. But
  the unanswered ATT prompt kept the scene inactive. Setting `.all` again in `.task` made no
  difference, so I removed that.
- The user reviewed it ("looks very good") and asked for a commit. Next they will test with
  TestFlight. Still to check there: whether the stop list is visible at launch in iPad portrait.
