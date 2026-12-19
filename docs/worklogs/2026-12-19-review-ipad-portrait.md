# 2026-12-19 App Review again: "no buses" on iPad Air (iPadOS 27.3)

## Report
The 1.3 (8) submission was rejected with the same bug: "the app shows no buses, even when the
location is set to New York". Review device: iPad Air 11-inch (M4), iPadOS 27.3. The user saw in
TestFlight that in iPad portrait the bus stop list is not the first thing on screen.

## Analysis (no code changed)
- This matches the finding in `2026-12-16-review-no-buses.md`: in iPad portrait the three-column
  `NavigationSplitView` opens with the sidebar hidden, showing only the content column ("Select a
  Bus Stop") and the detail column. `columnVisibility = .all` is a preference; in portrait the system
  doesn't honor it for three columns, so the reviewer never sees a stop list or any arrivals.
- `preferredCompactColumn` doesn't help: full-screen iPad portrait is regular width.

## Advice given
1. Recommended: change to a two-column split view. The sidebar keeps the stop list; the detail
   column holds a `NavigationStack` with `BusesAtStopView`, which pushes `BusTripUpdateView`. Two
   columns fit side by side in portrait with `.balanced` and `.all`.
2. Quick fallback that keeps three columns: give the "Select a Bus Stop" placeholder a "Show Bus
   Stops" button that sets `columnVisibility = .all`, and select the nearest stop automatically on
   iPad once the stops load, so arrivals show even if the sidebar is hidden.
3. App Review notes: say how to open the stop list on iPad and suggest a location.

## Two-column layout implemented (not committed)
- `ContentView`: the `NavigationSplitView` has two columns: the sidebar (stop list, unchanged) and a
  detail column holding a `NavigationStack(path: $busPath)`. Its root is `BusesAtStopView` for the
  selected stop, or the "Select a Bus Stop" placeholder. A bus pushes `BusTripUpdateView` through
  `navigationDestination(for: MTABus.self)`. If the trip is gone from the live data, that screen
  shows "Trip Not Available". `selectedBus` is replaced by `busPath`. The path is cleared when the
  selected stop changes and wherever `selectedBus` used to be set to `nil`.
- `BusesAtStopView`: removed the `selectedBus` binding. The list's `NavigationLink(value:)` now
  pushes onto the detail stack.
- Verified: the simulator build succeeded. On the iPad Air 11-inch (M4) simulator, iPadOS 27.3,
  portrait, at 40.7506, -73.9935, the stop list with arrival counts was on screen at launch, beside the
  placeholder (with the ATT prompt still up).
- Not verified (I can't tap in the simulator): tapping a stop and then a bus, the back button,
  landscape, and the iPhone flow (stop → buses → trip).

## Committed; advice on showing the sidebar again on activation
- Committed the two-column layout as 1938fde. The user's other uncommitted doc edits were left out.
- The user hid the sidebar, left the app, and reopened it, and the sidebar was still hidden. When the
  app only goes to the background, `@State columnVisibility` keeps `.detailOnly`. `.all` is set
  only when the view is first created.
- Advice: set `columnVisibility = .all` in the `scenePhase` handler when the old phase is
  `.background` and the new one is `.active`. Then a cold launch and a return from the background
  both show the sidebar. Control Center, notifications, and the app switcher peek (which only pass
  through `.inactive`) leave the layout as the user set it.

## Show the sidebar again after the background (committed)
- The user set `columnVisibility = .all` when the scene enters `.background`, rather than on
  `.background` → `.active` as I had suggested. They found that it worked better. Then the sidebar is
  already in place when the app comes back, with no visible animation, and the app switcher snapshot
  matches. Brief `.inactive` interruptions still leave the layout alone.
- Review: correct. I made two small changes: `oldPhase` went back to `_` (it was unused) and I added a
  comment explaining why the value is set on `.background`. The simulator build succeeded.
