# Plan: Make bus arrivals visible (App Review "no buses are shown")

Status: **Change 1 done** (e08a8d1, 2026-12-16). **Change 2 done** (checked in Xcode by the user). **Change 3 done** (2026-12-16). Next: TestFlight, then App Review notes.
Background: `docs/worklogs/2026-12-16-review-no-buses.md`.

## Goal

A first-time user, such as an App Reviewer on an iPad with a simulated New York location, should
be able to tell right away whether buses are coming, and where. When the app can't get live data, it
should say so instead of showing an empty screen.

Three changes:

| # | Change | Main files |
|---|--------|------------|
| 1 | Report feed failures correctly, and keep the last good data | `ViewModel.swift`, `ContentView.swift`, `BusesAtStopView.swift` |
| 2 | Download again when the app becomes active and the data is old | `ContentView.swift` |
| 3 | Show the upcoming-bus count and next arrival in each stop row | `BusStopRowView.swift`, `ContentView.swift` |

**Order.** Changes 1 and 2 come first because change 3 depends on them. The row needs to know
whether the live data has loaded: without that, "No buses" and "couldn't load" look the same.
Change 2 uses the success time from change 1.

Each change is one commit. Build after each one with the command in `CLAUDE.md`.

---

## Change 1: Report feed failures

### Problems in the current code

- `downloadFromMTAInfo()` runs `success.append(true)` for **every** wrapper, including the empty
  `MTAFeedWrapper()` it uses when a download throws. So `getAllDataAsync()` always returns `true`.
  - The "Can't access MTA feed" alert in `ContentView` never appears.
  - The `NextBusesAtStopIntent` check (`guard viewModel.feedAvailable`) never fails, so Siri says
    "No buses are expected…" instead of "Can't reach the MTA bus feed."
- `feedDownloader.download(from:)` returns `nil` when it can't build the request (for example, an
  empty key). That `nil` is also turned into an empty wrapper and counted as a success.
- `getAllDataAsync()` calls `resetData()` **before** downloading. A failed refresh wipes data that
  was good a minute ago.
- At launch, `feedAvailable` is set from the first download, but `ContentView` only reacts to
  `true`. A failure at launch shows nothing.
- `lastFeedDownload` is set even when the download failed, so `ensureFreshFeed(maxAge:)` won't
  retry for 60 seconds after a failure.

### Changes

**`ViewModel.downloadFromMTAInfo()`**
- Make the task group's element type `(BusFeedURL, MTAFeedWrapper?)`. Return `nil` when the download
  throws or returns `nil`, and log which feed failed and why. The log already exists; add the feed
  name to it.
- Collect the results into local variables (`alerts`, `tripUpdatesByTripId`, `vehiclesByStopId`),
  not into the properties.
- Decide success from the **trip updates feed only**, because arrivals come from it:
  - `tripUpdates` missing, or downloaded but empty → failure. Keep the current properties as they
    are, and return `false`. (An empty but well-formed feed is what a rejected key or a server
    problem can look like.)
  - `tripUpdates` OK → replace `tripUpdatesByTripId`, and replace `vehiclesByStopId` and `alerts`
    with whatever downloaded. If `vehiclePositions` or `alerts` failed, keep their old values and
    log a warning. The app works without them: there is no stop status, or no alert banner.
  - Recompute `alertedRouteIds` after the replacement.
- Return a `Bool` (trip updates OK) instead of `[Bool]`.

**`ViewModel.getAllDataAsync()`**
- Remove the `resetData()` call. Keep the method, because nothing else calls it, or delete it if it
  is still unused after this change.
- Return the `Bool` from `downloadFromMTAInfo()`. Set `lastFeedDownload` **only on success**.
  Rename it to `lastSuccessfulFeedDownload` so the meaning is clear, and update
  `ensureFreshFeed(maxAge:)`.
- Set `feedAvailable` here, in one place, instead of in `init`, `ensureFreshFeed`, and the
  callers. `ContentView.downloadAllData()` then reads `viewModel.feedAvailable`.

**`ContentView`**
- `.onReceive(viewModel.$feedAvailable)`: `@Published` sends the value before it is stored, so
  switch to `.onChange(of: viewModel.feedAvailable)`, as was done for `favoriteStops`.
  `true` → `updateStopsAndTrainsNearby()`. `false` → `presentAlertFeedUnavailable = true`.
- Give the alert a message and a retry button:
  "Can't load live bus data" / "Check your internet connection and try again." /
  Buttons: **Try Again** (calls `downloadAllDataByButton()`) and **OK**.
- Make sure only one alert appears per failure. The Refresh path currently sets
  `presentAlertFeedUnavailable` too; let the `onChange` above handle it for both paths.

**`BusesAtStopView`**
- Add `var feedAvailable: Bool` (from `viewModel.feedAvailable`, passed by `ContentView`). When the
  stop has no buses:
  - feed OK: keep "No Buses", but change the description to
    "No buses are expected in the next \(N) minutes." plus a hint to increase the time in Settings.
  - feed not OK: `ContentUnavailableView("Can't Load Live Data", systemImage: "wifi.exclamationmark", …)`.

### Check
- **A bad key doesn't cause a failure.** The server returned full data for `key=invalid` (checked
  2026-12-16). To force every download to fail, build with a key of about 40,000 characters. The
  server rejects the URL (HTTP 494), and in the simulator the requests fail with CFNetwork error 303:
  `MTA_BUS_TIME_API_KEY=$(head -c 40000 /dev/zero | tr '\0' 'x')`. Check that the alert appears at
  launch, after the ATT prompt, and that "Can't Load Live Data" shows for a selected stop.
- Run with the real key, turn off the Mac's network, and tap Refresh. The alert appears, and the
  arrivals already on screen stay.
- Siri / Shortcuts "Next buses at …" with the bad key says "Can't reach the MTA bus feed."

---

## Change 2: Download again when the app becomes active

### Problem
Feeds download at launch and when the user taps Refresh (enabled 60 s after the last refresh). If
the app is in the background for a while, the predictions age out of `isValid`
(`maxAgo`…`maxComing`) and stops show no buses, even though buses are running.

### Changes

**`ContentView`**
- Add `refreshIfStale()`:
  ```swift
  /// Downloads again when the last good download is older than `refreshThreshold`.
  private func refreshIfStale() {
      guard !showProgress else { return }
      if let last = viewModel.lastSuccessfulFeedDownload,
         last.distance(to: Date()) < refreshThreshold {
          return
      }
      downloadAllData()   // updates lastRefresh, resets the countdown ring
  }
  ```
  Also set `refreshable = false` in `downloadAllData()`, so the countdown restarts no matter
  which path started the download.
- Call it from the existing `.onChange(of: scenePhase, initial: true)` `.active` branch, after
  `viewModel.syncFavorites()`.
- **At launch:** `ViewModel.init` has already started a download, and `lastSuccessfulFeedDownload`
  is `nil`. `getAllDataAsync()` joins the download in progress (`feedDownloadTask`), so this
  doesn't download twice.
- **No location yet:** `downloadAllData()` only downloads when there is a location, and shows
  "Can't determine your current location" only when `showProgress` is set. Leave that as it is.
  The foreground refresh is silent, and the next location update recomputes the stops.
- Don't show the "Please wait..." overlay for this automatic refresh. The old data stays visible
  until the new data replaces it (change 1 keeps it).

### Check
- First answer the tracking (ATT) prompt. While it is on screen the scene stays `.inactive`, so
  `refreshIfStale()` doesn't run. `simctl privacy` can't grant tracking, so tap it in the simulator.
- Launch, go to the Home Screen, wait more than 60 seconds, then come back. The log shows a new
  download, and the countdown ring restarts.
- Come back within 60 seconds: there's no new download.
- Cold launch: there's one download, not two. Look for a single "It took … sec" log line.

---

## Change 3: Upcoming buses in each stop row

### Design
On the right side of `BusStopRowView`, under the stop ID and distance (or in place of the stop
ID, if the row gets too tall on iPhone; decide while building):

| State | Text | Style |
|-------|------|-------|
| Live data not loaded yet (`lastSuccessfulFeedDownload == nil`) | nothing | — |
| Feed unavailable | nothing (the alert and content column explain it) | — |
| 1 or more buses | `3 buses · 4 min` (next arrival, relative) | primary, `bus.fill` icon in accent color |
| 0 buses | `No buses` | secondary; the stop name is also secondary |

- Count only buses that are **not canceled** and whose `eventTime` passes `isValid`. The same
  filter as `getBuses(at:)`, minus the canceled ones. For "next", use the earliest of those whose
  time is still ahead.
- Show the next arrival time with `Text(next, style: .relative)`, so it updates itself without
  extra state. If that is too wordy ("4 min, 12 sec"), use a `TimelineView(.everyMinute)` with
  the same short format as `BusAtStopView.timeInterval(to:)`.
- Accessibility: `.accessibilityElement(children: .combine)` on the row, and a label like
  "3 buses, next in 4 minutes" / "No buses in the next 30 minutes".
- Sorting stays by distance. Dimming the stops without buses makes the ones with buses stand out
  without reordering the list. An option to hide or sort by buses can come later.

### Changes

**New `StopArrivalSummary`** (in `Model/`, or nested in `BusStopRowView`):
```swift
struct StopArrivalSummary: Equatable {
    let count: Int
    let next: Date?
}
```

**`BusStopRowView`**
- Add `var arrivals: StopArrivalSummary?` (default `nil`). `nil` means "unknown", which shows
  nothing. Draw the table above.

**`ContentView`**
- Add `arrivalSummary(at stop:) -> StopArrivalSummary?`. It returns `nil` unless
  `viewModel.feedAvailable && viewModel.lastSuccessfulFeedDownload != nil`. Otherwise it uses
  `getBuses(at:)`, leaves out the canceled buses, and takes the count and the earliest time. A stop
  missing from `busesByStop` is a count of 0. (`buses(at:)` leaves out stops without buses.)
- Pass it in `nearbyList` and in `favoriteRow` (the selectable branch only).
- **Keeping it current:** `getBuses(at:)` filters with `isValid` against `Date()` when it is
  called, but the rows only redraw when `busesByStop` changes. Add `@State private var now = Date()`,
  set it in the existing 10-second `.onReceive(timer)`, and read it in `arrivalSummary` so the
  rows redraw. This only refilters arrays that are already computed; it doesn't walk the feed
  again. (Change 2 covers the case where the app was in the background.)

**iPad: empty middle column.** When no stop is selected, the `content:` closure shows nothing,
which looks like the app is broken. **In portrait, the sidebar with the stop list is collapsed at
launch.** The simulator screenshot on 2026-12-16 (iPad Air 11-inch) shows only the sidebar button
and two empty columns. That may be exactly what the reviewer saw. Do both:
- Show the sidebar at launch with `NavigationSplitView(columnVisibility: $columnVisibility)` and
  `@State private var columnVisibility = NavigationSplitViewVisibility.all`. Check that it doesn't
  get in the way on iPhone or when an App Intent opens a stop.
- Add an `else` branch:
`ContentUnavailableView("Select a Bus Stop", systemImage: "bus", description: Text("Stops with upcoming buses show how many are coming."))`.

### Check
- In the simulator, set a custom location such as 40.7506, -73.9935 (34 St & 7 Av). Rows show
  counts, and the stops without buses are dimmed.
- The count matches the list in the content column for a few stops, including one with a
  canceled trip.
- Wait 1–2 minutes without refreshing: the "next" times count down, and buses that have passed
  drop out of the counts.
- Failing-download build (the long key above): rows show no count, and nothing says "No buses" falsely.
- iPad simulator (landscape and portrait): the middle column shows "Select a Bus Stop" before a
  stop is selected.
- VoiceOver reads the combined row label.
- Favorites list shows the same counts.

---

## After the code: App Review

- **App Review notes** (App Store Connect → App Review Information → Notes):
  > Bus arrival times come from the MTA's live feeds and only cover New York City. Please set the
  > device location to Midtown Manhattan (e.g., 40.7506, -73.9935). Each nearby stop in the list
  > shows how many buses are due in the next 30 minutes; tap a stop to see each bus and its arrival
  > time, then tap a bus to see its remaining stops. Fewer routes run overnight (about 1–5 AM New
  > York time).
- In the reply to the rejection in Resolution Center, mention the fixes: counts in the list,
  automatic refresh, and a clear message when live data can't be loaded.
- Bump the build number (the last one was Version 1.3 Build 7).

## Out of scope
- A periodic automatic refresh while the app stays in the foreground (Refresh button only, as now).
- Sorting or filtering stops by bus count.
- Changing the default `maxComing` (30 min) or `maxDistance`.
