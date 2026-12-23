# 2026-12-22 App Review: "no bus stops" on iPad Air (1.3 build 10)

## Report
Rejected under 2.1(a) (review dated 2026-12-23): "presented with no bus stops in the app, even when the
location is set to New York". iPad Air 11-inch (M4), iPadOS 27.3. Earlier rejections said "no buses".

## Investigation (no code changed)
Release build of the current branch on fresh iPad Air 11-inch (M4) simulators, iPadOS 27.3, portrait:

| Location | Result |
| --- | --- |
| Allowed, Times Square | Stops and arrival counts shown |
| Permission denied, Times Square | **Blank stop list, no message** |
| Allowed, Apple Park | **Blank stop list**; no alert seen (ATT prompt was up) |
| Then moved to Times Square while running | Stops appear |

- The stop import (13,465 stops) and the feed download succeeded in all three runs.
- `ContentView.updateStopsAndTrainsNearby()` fills the list only when `viewModel.location` is set.
  `didFailWithError` only logs and sets it to `nil`. No view shows that state. "Can't determine your
  current location" appears only after tapping Refresh.
- Outside NYC, the only explanation is a one-time alert; the list itself stays blank.
- Most likely cause: the app had no usable NYC location on the review device. Not confirmed; the
  review message doesn't say whether permission was given or how the location was set.
- Not tested: a physical device, tapping through the real permission prompts, approximate location.

## Recommendation
1. Without a location, or outside NYC, show stops around a default Manhattan location, with a
   visible notice, and an Open Settings button when permission is denied.
2. Let the user choose a location in NYC (search or map).
3. Handle `locationManagerDidChangeAuthorization`, and don't clear a good location on a temporary error.
4. Ask for tracking permission after the location prompt is answered.
5. Reply to App Review with a screen recording from a real iPad and ask for a screenshot.

## Decision and implementation (committed)
The user decided that only the current location matters: no default location and no place picker
(recommendations 1 and 2 are dropped, except for the messages).
- `ContentView.nearbyContent`: explains an empty list in place: "Location Access Is Off" with Open
  Settings, "Finding Your Location…", "Loading bus stops…", or "No Bus Stops Nearby" (NYC only).
  The existing one-time "no nearby bus stops" alert is kept. The "Can't determine your current
  location" alert (on Refresh) offers Open Settings when access is denied.
- `ViewModel`: publishes `locationAuthorization`. Granting restarts updates; denial clears the
  location. A temporary location error no longer clears the last location.
- The location prompt is requested when the scene becomes active, not in `LocationHelper.init`.
- `startAdsIfReady`: tracking permission is requested only after the location prompt is answered.

Verified (Release, iPad Air 11-inch (M4) simulators, iPadOS 27.3, portrait): stops shown when allowed;
the right message when denied, outside NYC, and unanswered; with the location prompt unanswered there
is no tracking prompt; granting access while running showed the stops, then the tracking prompt.
Build 10 also received a location after a grant while running, so a stuck update after "Allow" was
not reproduced.
Not verified: a physical iPad, tapping the prompts and Open Settings, and iPhone.

## Committed (2026-12-23)
The user checked the changes in the simulator and asked for a commit. The other uncommitted doc edits
were left out. Next: the user tests through TestFlight, which needs a new build number (still 10).
