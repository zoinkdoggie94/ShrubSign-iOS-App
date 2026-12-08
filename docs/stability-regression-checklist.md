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

## Beta tracking follow-up
- Complete delivery with no observable registration: expect “Installed” after 12–60 seconds (size dependent), with the estimate source retained in history details and diagnostics.
- Visible placeholder, mismatched build or incomplete observed system progress: retain unconfirmed outcome.
- Late registration within 90 seconds: upgrade the same history record to Installed.
- Bulk queue with no system verification: advance with an unconfirmed error after the late-check window, never count estimated results as verified success.
- Repeat SDK 26 patch signing and verify the executable load commands; executable URL must not be appended to the bundle path a second time.
- Cancel during ARM64e traversal: stop before signing or saving.

Implementation comparison: Ksign's current InstallPreviewView polls every millisecond and treats progress returning to zero as completion. ShrubSign retains bounded, slower polling and does not treat disappearing progress as verification. The fallback timing is a heuristic, not calibrated device benchmarking; post-transfer failures may remain indistinguishable from success when iOS withholds all signals.

Build 23: Repeat full delivery while subsequent HTTP activity continues; the estimate deadline must not move. Observe nonzero system progress followed by nil/zero; historical progress must not block the estimate. Active progress or conflicting evidence must end unconfirmed at 120 seconds. Late sendingPayload/installing callbacks must not reopen a resolved card.
