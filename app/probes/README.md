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
