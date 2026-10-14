# Haze native motion diagnostic

The separate entry point `lib/probes/motion_probe.dart` renders the **production** `VaultEntryTransition` around an inert public scene built with Haze components. It imports no app controller, vault, key-access, camera, native service or wallet fixture. `lib/main.dart` does not import the diagnostic. Web/release startup is rejected.

The root implementation session is the sole device/namespace/port owner. Do not launch this alongside its active tests or use it on a phone holding real keys. Use an isolated empty test simulator/emulator and task-owned app identity at the next agreed root-owned native execution boundary. The normal native host may still register its bridges; the diagnostic Dart entry calls none of them.

From `app/`, use FVM and the selected root-owned simulator/emulator. Record exact source/tree, target, build mode, appearance and OS text size. For an iOS simulator, use debug; Flutter does not support profile mode there. For a supported Android emulator profile lane, use profile where available. These observations do not establish physical release-device performance.

```sh
fvm flutter run --debug \
  -t lib/probes/motion_probe.dart \
  --dart-define=SEAL_CAPTURE_SOURCE_REVISION=<exact-head> \
  -d <root-owned-simulator-id>
```

Use **Run paper reveal** once for warm-up and repeat without touching **Continue**. Repeat in light/dark and at representative large text. Then enable **Reduce motion for diagnostic** and verify there is no mandatory reveal wait; the OS reduced-motion/accessibility setting remains respected. Interrupt one run to check the overlay and input release.

The console emits one `HAZE_MOTION_METRICS` JSON line after a 1,500ms drain for batched engine timings. Save this together with source and native capture provenance. The bounded collector correlates each post-frame observation's `PlatformDispatcher.frameData.frameNumber` with `FrameTiming.frameNumber`, the exact engine frame key shared by both APIs. The raw `currentSystemFrameTimeStamp` is the engine's presentation-target timestamp on iOS, while `FrameTiming.buildStart` records when UI-thread build work actually starts; neither timestamp is used as a correlation key. The raw timestamp is retained only to report the observed window duration, and `vsyncStart` is used separately for gap statistics. It reports sample count, median/p95/max build/raster/total-span durations, vsync gaps and build/raster budget overruns only when a measured display refresh rate exists. No timing samples means **missing-frame-evidence**; samples that do not cover every observed UI frame mean **partial-frame-evidence**. Missing frame numbers, retained-window overflow and late or incomplete batches must not become a zero-cost pass. The drain is a collection interval, not an engine acknowledgement. Inspect timing coverage and gaps before interpreting durations.

The post-frame observer traverses the public transition element subtree; its overhead is present. The public scene is representative, not the entire application. The probe never proves key persistence or native signing. Pair it with the source-bound real-app persisted-setup/reduced-motion/interruption tests. A report describes measured rendering on that runtime; it does not claim all devices are smooth.

## Scheduled native interruption

The excluded probe also provides **Schedule interruption run**. It publishes a
four-second start plan through the `motion-schedule` semantics value while the
app is idle. The schedule disables other diagnostic inputs, cancels before a
non-resumed lifecycle state, and cannot survive disposal or replace a newer run.
It does not alter the production reveal duration or any wallet lifetime.

The separate `MotionProbeUITests/testScheduledNativeInterruption` case uses the
same isolated native target and exact source-revision inputs as the existing
motion case. Root may select it at a native test boundary with:

```sh
-only-testing:RunnerAppUITests/MotionProbeUITests/testScheduledNativeInterruption
```

The case reads the plan before its deadline, performs no app query while the
reveal is running, aims an actual device Home press 200ms after the planned
start, waits for the owned app to background, and activates that same app.
The deliberate short wait coordinates the experiment; it is not a product wait
or an acknowledgement that the animation actually started on time.

Actual evidence comes from the first engine lifecycle callback: exact run
serial, non-resumed state, observed frames, the reveal element still present,
and monotonic elapsed time since actual run start below 760ms. A late press or
delayed start fails the case instead of being reported as an in-flight pass.
The XCTest separately attaches the Home command's issue/return times and requires
the first lifecycle event to follow issue within two seconds. An earlier
unrelated inactive event cannot satisfy the commanded-background experiment.
The first event is frozen; later hidden/paused events cannot overwrite it.
Publication waits for an actual resumed frame and records whether the reveal
is still present there. The case additionally requires complete engine-frame
correlation, then exercises a second reduced-motion run to verify recovered
public input. The ordinary measurement case still records partial/missing data
as diagnostic data and does not become a performance acceptance gate.

Host widget checks inject lifecycle states and do not establish native OS
behavior. A successful selected native case would establish the recorded
inert-probe interruption and input-recovery slice, not actual persisted setup,
continuous no-replay observation, OS Reduce Motion propagation, assistive focus,
physical release performance or the complete application's lifecycle. Keep the
paired real-app and OS-setting evidence separate. The probe publishes only
public synthetic run/timing/lifecycle metadata; normal `main.dart` still imports
none of it.

## Native OS reduced motion

The report separates `diagnosticReduceMotionOverride`, the inherited
`mediaDisableAnimations` / `mediaAccessibleNavigation`, and the actual engine
`engineDisableAnimations` / `engineAccessibleNavigation` flags. A diagnostic
checkbox or a host-injected MediaQuery cannot establish native OS propagation.

At a separate native boundary, Root may enable Reduce Motion on its owned
simulator before launching the same source-bound isolated probe, retain an OS
setting readback, and select:

```sh
-only-testing:RunnerAppUITests/MotionProbeUITests/testNativeOSReducedMotion
```

This case never toggles the diagnostic checkbox. Both repeat runs must observe
the engine and inherited MediaQuery animation-disable flags enabled, the
diagnostic override disabled, no observed reveal, and recovered public input.
An expected environment value is not accepted in place of these observations.
Keep the ordinary/interruption cases in a separate OS Reduce Motion off lane;
their initial normal-motion assertions intentionally fail if it remains on.

The host test covers diagnostic-only, injected MediaQuery and simulated engine
flags separately. It proves report attribution and component behavior, not
native settings. A passing selected native case establishes propagation into
the production transition in this public probe; it still does not execute
actual persisted setup, native key access, assistive focus or physical release
performance. Restore Root's prior OS setting after its experiment.

## Actual-app public entry and recovery walkthroughs

Two separate opt-in cases use the normal isolated `com.chainapsis.seal.e2e`
app, not the inert motion probe. Both require an exact 40-character
`SEAL_EXPECTED_SOURCE_REVISION`, a fresh Root-owned public-fixture installation,
the ordinary profile and no two-app namespace. The normal signing verifier
still selects its original case; neither walkthrough replaces that lane.

```sh
-only-testing:RunnerAppUITests/AppFlowUITests/testPublicPersistedEntryDesign
-only-testing:RunnerAppUITests/AppFlowUITests/testPublicRecoveryDesign
```

Run them separately with distinct capture policies and fresh installations.
Both select setup intent and restore the known public mnemonic through native
backup/protection and the production persistence/inventory path. Neither
invokes native random phrase generation. Their source-revision attachment is
an expected identity, not an independent compiled-source attestation.

**Entry case.** `testPublicPersistedEntryDesign` observes locked Home after
restore, Settings/Back and actual background/resume. It never opens the native
phrase viewer. For normal-speed entry review, retain this selected case's
execution video with the Xcode test plan's automatic video capture set to
**On, and keep all**. [Apple's UI automation guide](https://developer.apple.com/videos/play/wwdc2025/344/)
documents retention and downloading the resulting video. Use only the fresh
synthetic target, preserve the compiled-source/result-bundle receipt and
confirm a video actually exists before claiming motion evidence. Review at
original speed; endpoint assertions do not establish continuous no-replay.
Native capture/privacy guards remain active: if recording conceals or cancels
setup, preserve that result and leave the visual capture unverified.

**Recovery case.** `testPublicRecoveryDesign` captures consent and all four
native public word pages, with separate entry and reachable-action views.
Disable automatic video for this selected case before execution. In its
separate `.xctestrun`, set `SystemAttachmentLifetime` to `keepNever` and
`UserAttachmentLifetime` to `keepAlways`, preserving only explicit attachments.
The installed `xcodebuild.xctestrun` manual documents that `keepNever` discards
automatic UI screenshots regardless of success or failure; it is an artifact
retention control, not a screen-capture prevention guarantee. If that capture
policy cannot be confirmed, leave this case unexecuted. It is
not a recordable continuation of the entry case. Every page's count and values
are checked against the public fixture before explicit screenshots are saved.
Unexpected values are not printed. On mismatch, the test backgrounds the app
to trigger concealment, verifies cancelled viewing after return where possible,
and only then reports a generic failure. If cleanup or the first background
attempt cannot be confirmed, it tries Home again and reports whether background
was observed. It does not save an explicit page image in either failure path.
The XCTest code cannot enforce the external runner's automatic capture policy.

At separate native boundaries, use light/ordinary text and dark/representative
accessibility text with actual OS readbacks. Review actual page contents and
scroll behavior: the screenshots do not prove every word fits simultaneously
at large text. Pair the OS-on entry lane with the source-attributed engine/media
probe. Synthetic authorization does not establish actual OS authentication,
physical custody, camera behavior or physical release performance. No native
privacy guard is bypassed to obtain footage.
