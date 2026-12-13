# Stability regression checklist

Use a development device and a test app you own, signed and distributed through an authorized Apple distribution method. Do not publish a release until the applicable checks pass.

- [ ] Build for the minimum supported OS and latest supported iOS/iPadOS.
- [ ] Start an install and cancel the system prompt: no confirmed-success result.
- [ ] Observe a transfer that never produces a completion result: the status remains unconfirmed.
- [ ] Verify that no manual success-confirmation action exists in the installation screen.
- [ ] Start a new attempt after a timeout; verify an old watchdog cannot finish the new attempt.
- [ ] Verify an installer success event is labeled installer-reported or unconfirmed, not independent proof that the app opens.
- [ ] Close the installation sheet, relaunch, and check that unfinished history remains honest.
- [ ] Repeat with multiple apps; verify bulk summaries do not claim independent verification.
- [ ] Download with known and unknown content length; check phase labels and progress.
- [ ] Import an invalid archive; verify one failure message and no dangling background task.
- [ ] Refresh the same saved source from two views; check for duplicate requests, stale results, and UI consistency.
- [ ] Interrupt cache restoration, reopen the catalog, and check that restoration resumes without duplicating entries.
- [ ] Profile peak memory on an older iPad with a large authorized test catalog.
- [ ] Check Home on narrow iPhone and wide iPad layouts, with Dynamic Type and VoiceOver.
- [ ] Check device logs for concurrency warnings and crashes.

These are manual acceptance checks, not completed tests. Public APIs do not expose universal, independently verifiable installation progress or completion for other apps to an ordinary iOS app. A timeout, transfer completion, or a user statement is not independent system verification.

## Build 26 delivery estimate regression checks
- Full delivery with every iOS API unavailable: Installed at the size-based deadline, without foreground samples.
- Return after suspension past the deadline: complete immediately on resume.
- Partial transfer or failed response: no completion estimate.
- Explicit failure before the deadline: failed outcome; timer cannot overwrite it.
- Retry or close: old estimate task is cancelled and cannot affect the next attempt.
- Repeated HTTP activity after delivery: original deadline is unchanged.
- Close the popup: history retains byte counts, build and decision details.
- Fresh install, update and reinstall: direct registration checks remain available; none is required for the optimistic estimate.

The fallback intentionally ignores stale system evidence and may label an unreported failure Installed. Device calibration is outstanding.
