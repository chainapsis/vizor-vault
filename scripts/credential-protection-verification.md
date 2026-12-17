# Credential protection runtime gate

Test Flutter credential entry and platform protection on the same integrated
revision. Record the revision and owned devices with each run. Preflight
alone cannot establish that the integrated path passes.

## Scope and prerequisites

Cover PIN/password entry, set and confirmation, method selection/switching,
checking, public waiting and lock-failure guidance. Exercise the shared forms
through setup, unlock, signing, account-QR authorization, phrase authorization,
account addition, credential change, removal, biometric removal and signing-policy
authorization. Recovery-word display/input, backup quiz
and extra-word entry belong to a separate gate.

Before runtime, record all of these against one integrated source SHA:

- Identify the native owner, Flutter route and client tests for each operation.
  Check the [credential protocol](../docs/ARCHITECTURE.md#operation-scoped-credential-boundary)
  and [global privacy host](../docs/ARCHITECTURE.md#one-global-privacy-host).
- Every affected target compiled: Flutter analysis/tests, iOS application,
  `RunnerTests`, `RunnerAppUITests`, Android E2E application and AndroidTest APK.
  Retain commands, exit codes, artifact hashes and target evidence. Missing or
  skipped targets block runtime.
- Native-owner and dedicated-client tests cover current-route binding, exact
  attempt accounting, interruption, original deadlines, duplicate/stale/wrong
  messages, transport failure and late completion. Exercise the real client
  with single-use tokens, retries, revocation, disposal, stale results and
  owned response-buffer cleanup.
- A fresh owned Simulator/AVD is explicitly assigned. Physical-device-only cases
  need a separately authorized owned test device; an unsupported host capability
  remains unverified. Do not substitute another person's device.

Use public fixtures through the existing real native operation. Do not inject an
authentication result, read grant, custody outcome or worker hold to make an
integrated test pass. Test-only observers may inspect values transiently but
persist only case IDs, booleans, counts and public metadata. Do not retain
credential values, word values, accessibility trees, exposed frames or private
exception details in artifacts or PRs.

## Capture-preflight integration

Use [capture-preflight.py](capture-preflight.py) from the integrated revision.
The [iOS](signing-ui-ios.py) and [Android](signing-ui-android.py) signing
adapters use the same resource ownership checks.

For each run, create a manifest containing `owner` and the assigned
`ios_simulator` (`id`, `name`) or `android_emulator` (`port`, `name`). Check the
current helper's schema before writing it. Use explicit identifiers and a new
output directory for every attempt:

```sh
python3 scripts/capture-preflight.py ios \
  --device "$CAPTURE_IOS_UUID" --appearance light \
  --resource-manifest "$CAPTURE_RESOURCES" --resource-owner "$CAPTURE_OWNER" \
  --app "$CAPTURE_E2E_APP" --output "$CAPTURE_NEW_IOS_OUTPUT"

python3 scripts/capture-preflight.py android \
  --device "$CAPTURE_ANDROID_SERIAL" --appearance light \
  --resource-manifest "$CAPTURE_RESOURCES" --resource-owner "$CAPTURE_OWNER" \
  --adb "$CAPTURE_ADB" --output "$CAPTURE_NEW_ANDROID_OUTPUT"
```

The variables above must resolve to the assigned resources; they are not default
device selectors. Repeat for dark appearance with distinct output paths.

iOS preflight sets and reads OS appearance, installs the requested E2E app,
rediscovers its application/data containers and runs a separate empty public
field probe. The probe must show an actual software keyboard with the expected
local frame above the safe-area floor. It does not test credential behavior.
Re-query containers after every installation. The helper's deployment floor is
iOS 15; a successful newer Simulator run does not prove iOS 15/16 execution.

Android preflight checks the exact owned emulator/AVD, completed boot, unlocked
current user, inactive keyguard, awake/on display and applied OS appearance.
Run it before building and again immediately before each instrumentation run
after installation. Existing signing adapters already place these checks at
their boundaries. Preflight failure
stops that case before input/capture. Preserve the first failure in its original
directory; repair the environment and use a new attempt directory.

## Execution order and evidence

Run one platform and one bounded case at a time. Start
with the smallest entry/revoke case, then cover the remaining routes. Associate
every observation with source SHA, installed artifact identity, device/runtime,
screen size/density, appearance, text scale, keyboard/provider/service versions,
observer class, action sequence and exact coverage limits.

| Order | Surface and action | Required observation and failure condition |
| --- | --- | --- |
| 1 | Cold launch, first credential frame and route replacement | Native protection precedes Flutter visibility/input. No old credential, transient private frame or stale successor appears. Start recording before launch; examine transitions, not only settled screenshots. |
| 2 | PIN set/confirm/entry; password set/confirm/entry and reveal toggle | Start from the current operation's `needCredential` step. Check delay and feedback, then submit once via `verify` or `commit` under the [operation contract](../docs/ARCHITECTURE.md#exact-operation-wire). Reject stale tokens and require a fresh token for retry. Verify set/confirm mismatch, keyboard Next/Done and reveal independently through the actual client. No per-key secret channel calls. Inputs remain fenced during checking; permitted unlock method switches clear old input/focus. Revoke removes secret text/semantics. |
| 3 | Background/foreground, app switcher, system/edge Back, window/engine replacement | Native cover/revocation occurs before visual/input reuse. Dart clears controllers, selection and undo state on retirement; no cached secret state revives. Accepted native work drains under its original owner/deadline. |
| 4 | Screenshot, screen recording and mirroring started before and during entry | Android retains window protection. iOS capture-state revocation/cover works on supported surfaces; ordinary screenshot notification is reactive and cannot retract an image. Any secret transition frame in recording, mirroring, switcher or cold start fails the gate. The iOS screenshot shield is undocumented: label ordinary iOS screenshots blocked only after the saved image is blank on that device/OS, and confirm entry then continues with the informational sheet. |
| 5 | Successful credential completion and Home handoff | Check that the initiating form clears input while checking. Wait for the operation's terminal result and verified selection before Home. With a privacy cover present, hold or mismatch `privacyReady` and verify that only the current safe frame can release the cover. |
| 6 | Public failure or guidance, including failure before listener readiness | Exercise late, duplicate and wrong-operation replies, disposal and engine replacement. Verify that `revoke` settles the original operation, stale replies cannot expose a successor and public guidance discloses no secret or private metadata. |
| 7 | Keyboard, autocomplete/learning, autofill and clipboard | Run the controlled matrix below on actual platform services. Settings/flags and synthetic text injection are not runtime observations of IME learning or provider participation. |
| 8 | Accessibility and usable public controls | Run both observer classes and UiAutomation on Android, supported iOS accessibility paths and manual assistive interaction where authorized. Distinguish absence of raw values from ability to complete the task. No generated per-key event may disclose PIN order. |
| 9 | Small phone, large text, light/dark, wide screens and iPad compatibility mode | Verify visible controls, keyboard avoidance, focus, scrolling and opaque cover bounds. For signing use verified `total_leaving_zat` public test amounts, including long amounts at 375pt/large text and the current internal-only/voting headings. No covered underlay receives input. |

Verify that public guidance cannot clear a native fault or grant protected
access. Exercise [privacy cover release](../docs/ARCHITECTURE.md#one-global-privacy-host)
independently of operation completion.

## Controlled platform observation matrix

| Area | Positive control and matched case | Record and limits |
| --- | --- | --- |
| Android accessibility | Confirm each live, bound non-tool AccessibilityService, `isAccessibilityTool` service and UiAutomation can see a public control before testing protected input. Keep services enabled when UiAutomation connects. | Per-surface raw-node/event/extra-data exposure booleans and observed counts. Empty logs, disconnected services or instrumentation-reset service settings are invalid controls. API-sensitive filtering must be distinguished from app-owned redaction. |
| PIN accessibility feedback | Static digit exploration may remain available. Enter a fixed public test sequence with the shipping feedback setting and inspect generated click/focus/selection events. | Counts/order-exposure boolean only. Disabling haptics is not evidence that accessibility events stopped. Public digit labels do not alone prove a submitted PIN was observed. |
| iOS accessibility | Exercise the supported Simulator observer paths; separately record actual VoiceOver/Voice Control task completion on authorized hardware when available. | Purpose-only semantics, focus and input behavior separately. Simulator evidence does not establish physical VoiceOver behavior. |
| IME learning | Use the same real keyboard/version and three actual keyboard-touch training entries per editable field, then query a fresh ordinary control field. Establish a working ordinary-field learning control first. | Candidate-exposure booleans and trial count. A failed positive control is inconclusive. No candidate observed is not a promise of no keyboard memory. Evaluate secure, revealed and method-switch states separately. |
| Autofill | A local probe must produce a real dataset and Save callback on an ordinary control; then focus/enter/submit through protected fields with the shipping host settings. | Provider-request/dataset/save/value-exposure booleans, field/node counts. `autofillHints: null` differs from an empty list. Host exclusion and field exclusion are separate controls. Local provider evidence does not establish Google/Samsung/iCloud behavior. |
| iOS keyboard/AutoFill | Test system keyboard, available authorized third-party keyboard, password suggestions and the separately identified one-time-code variant where applicable. | Actual offered/inserted/saved results. Mark unavailable third-party keyboard, physical AutoFill, handwriting or platform capability unverified. |
| Capture/recording | Verify the recorder is actually active and can capture a separate public control. Use ordinary OS-respecting screenshot/MediaProjection paths for Android security observations. | Frame/time counts, protected ROI judgment and transition coverage. Emulator console capture can bypass policy and is not FLAG_SECURE proof. Report sampled-only analysis explicitly. Physical cast and single-app projection are distinct cases. |
| Clipboard/context menu | Prove public-control copy/paste, then inspect protected selection, menus, copy, paste and post-route clipboard behavior. | Actual export/result booleans; a menu label alone is not an export. Do not record clipboard content or claim primary-clipboard memory erasure. |

## Required integration gates and disposition

After the focused cases pass, run the repository's required full host, iOS native
and eight-case signing UI gates once on the integrated source as specified in
[`AGENTS.md`](../AGENTS.md). The signing boundary includes Android and iOS
ordinary, ordered-batch, voting and PQ16 completion. Include
`android-pq16-completion` and `ios-pq16-completion` in the run configuration,
with the same platform arguments as ordinary and fresh output and derived-data
paths. Each PQ16 case reviews one synthetic testnet payment, approves it once,
captures all 209 displayed QR frames, and exits via Done to locked Home with
no response owner. The host verifies all 16 signatures against the original
PCZT. The core test `bonsai::preflight::tests::post_quantum_inputs_are_counted`
requires `InputCount` for 17 inputs before signing.

```sh
VAULT_SIGNING_UI_CONFIG="$CAPTURE_SIGNING_CONFIG" \
VAULT_SIGNING_UI_RECEIPTS="$CAPTURE_NEW_SIGNING_OUTPUT" \
  bash scripts/verify.sh signing-ui
```

Use fresh receipts from the fixed adapters. A command in a document, a build,
catalog capture or previous native-only run does not satisfy this gate. If source
or installed artifacts change, identify which proof was invalidated and repeat
the affected path and required integrated boundary.

Stop and classify the first failure before retrying. A protection regression,
exposed transition, stale-owner admission, lost native fault/attempt/lease, raw
secret diagnostics, invalid positive control or missing mandatory target keeps
the gate incomplete. Keep unavailable physical cases explicitly unverified;
never aggregate them into PASS. Mutable-buffer cleanup evidence does not promise
zeroization of immutable Dart/codec/engine/keyboard copies.

The final receipt lists passed, failed, invalid-control, not-run and unsupported
cases separately, exact source/artifacts, first-failure and retry linkage,
remaining physical cases and resource return. Stop/delete only the lane's own
temporary devices after native work and recorders drain. Keep the PR Draft;
runtime evidence does not authorize a merge or deployment.
