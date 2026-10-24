# Polish 2 scan layout and feedback report

Date: 2026-10-24
Base: `b5bb3b93ba94217dd6be3cdfd577de42c2f8c48e`
Branch: `rowan/polish2-scan-layout-feedback`

## Result

- SM25-01/02/03: the neutral unified scanner and selected request scanner now use one `SharedScanPresentation`. The app bar, square camera, reserved four-line message slot, progress track, and fixed Cancel dock keep the same geometry while scan ownership changes.
- The shared camera surface always paints a black backing before the supplied camera widget, preventing a transient transparent/white preview.
- The scan viewport owns one live-region label and excludes the visual progress indicator's internal semantics. A zero visual progress value no longer creates a bare accessibility `0`/`0%` node.
- SM25-06: an unsupported unified QR now shows the exact inline message `This QR isn't a request or address from your wallet app.` while the scanner remains active. Repeated unsupported events deduplicate; the message clears on valid candidate adoption and on exit.
- The native `CLOSED` plus rendered-hidden handoff, selected-owner acknowledgement, lifetime/deadline handling, authentication, and wire contracts were not changed.

## Verification

- `fvm flutter analyze` — passed with no issues.
- Focused Flutter suite — 134 passed, 3 capture-only tests skipped as configured:
  - `test/shared_scan_layout_test.dart`
  - `test/unified_scan_controller_test.dart`
  - `test/shared_request_screen_test.dart`
  - `test/flutter_polish_followup_capture_test.dart`
  - `test/polish_followup_artifact_capture_test.dart`
- Shared-layout matrix passed at 375x812 light/dark with 1x text and 320x740 light/dark with 2x text. It asserts identical camera, message-slot, and progress-track rectangles from neutral to selected state, no layout exception, a black camera backing, and no bare zero semantics.
- Synthetic captures and metadata are in `artifacts/polish2-scan-layout/`. The captures make no native-camera or physical-device claim. At 320x740 with 200% text, the lower status/progress content remains reachable through the scrollable body instead of overflowing.

## Scope boundaries

- No native code, device/simulator run, E2E selector, Companion, D27, `task_components.dart`, or `slide_to_approve.dart` change.
- No push or main-branch mutation.
