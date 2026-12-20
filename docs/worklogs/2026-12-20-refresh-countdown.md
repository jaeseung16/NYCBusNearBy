# 2026-12-20 Refresh countdown stuck at 0:00

## Report
The Refresh countdown sometimes stayed at `0:00` and the Refresh button never came back.

## Cause
The countdown is drawn by the system (`ProgressView(timerInterval:countsDown:)`), but the switch to
the button happened only in `.onReceive(timer)`, a 10 s timer. So the button appeared 0–10 s after
`0:00` at best, and never if the timer stopped delivering. Not reproduced in the iPhone 18 Pro
simulator (cold launch, and a background/return during the countdown).

## Fix (not committed)
- `.task(id: lastRefresh)` now sleeps until `lastRefresh + 60 s` and then sets `refreshable = true`.
  Each download sets `lastRefresh`, which cancels the task and starts a new one; a cancelled sleep
  returns without enabling Refresh. This no longer depends on the 10 s timer, so the switch happens
  when the countdown ends and cannot be lost if the timer stops delivering.
- The 10 s timer stays for `now` (the stop rows' arrival summaries).
- Verified: the iOS simulator build succeeded. Not verified at runtime.
