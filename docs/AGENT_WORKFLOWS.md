# Agent build and verification workflows

These operating instructions complement [AGENTS.md](../AGENTS.md). Command
availability does not authorize execution outside the active task or establish
a passing result.

## Runtime signing network

Build one production app without a network define or Cargo network feature.
Every cold process starts Mainnet and installs Mainnet viewing only. Exercise
Testnet through the actual Settings switch after the one wallet is ready. The
first Testnet entry authenticates once, cached switches never prompt, and setup
never prewarms Testnet. Keep the existing Mainnet custody identity/paths as the
sole record domain for both derived networks. No Testnet storage namespace,
second setup/removal, migration or fallback exists. See the
[mobile network contract](G2_MOBILE.md#runtime-signing-network).

Isolated harnesses may select public fixture files with
`VAULT_E2E_FIXTURE_NETWORK=mainnet|testnet`; this input must not select production
Dart/native policy or a package identity. A fixture selection is not evidence
that the app selected its network. Verify Settings activation in each app lane.
Physical custody, protected reads, update continuity and optical
exchange remain separate acceptance gates.

## Verification boundaries

- G1 Rust validation commands are `cargo test --locked -p vault-protocol`, `cargo test --locked -p vault-core`, and `cargo test --locked -p vault-test-host`. Run formatting and Clippy for changed crates. Command availability does not establish a passing result.
- Run `python3 scripts/check-signer-boundary.py` for the independently selected signer graph, `python3 scripts/inspect-dependency-pins.py` for dependency pins, and `python3 scripts/check-clean-source.py` for a source-only rebuild in a separate target directory. Audit the source boundary in addition to the graph. `bash scripts/verify-g2.sh host|android|ios|ios-tests|signing-ui` runs the separate G2.1 lanes; `all` runs them sequentially and includes the signing UI gate. `vault-mobile` must never enable `test-authorization`. `bash scripts/verify-qr.sh host|android|ios|ios-tests` adds the camera review/QR raster checks; the host raster decoder requires macOS Vision.
- Use `fvm flutter`, never bare `flutter`. Flutter 3.50.0 and Rust 1.97.1 are pinned. Do not copy Vizor-specific form-factor defines into this project unless it actually implements that build contract.
- Android JVM verification requires a JDK 21 `JAVA_HOME`: the Robolectric SDK 36
  sandbox cannot run on JDK 17. Gradle's committed unit-test configuration caps
  each worker at 2 GiB, runs one worker at a time and recycles it every ten test
  classes; it executes the tests instead of accepting cached test XML. No local
  Gradle init script is required. Input compilation remains Java 17 compatible.
- Private companion tooling checks are `python3 scripts/test-private-companion-source.py`, `python3 scripts/test-vizor-integration-verifier.py` and `python3 scripts/test-companion-validation-snapshot.py`; synthetic orchestration tests are separate from the actual direct-source Cargo lane.
- Rust changes require focused tests plus formatting/static checks for the affected crate. Use authoritative upstream APIs and pin the exact Zcash/PCZT dependency revisions.
- Timer-contract changes require injected-clock tests at the former boundaries; never wait for real 120/300/900-second intervals or suppress production guards. Report untimed interactive/display ownership separately from finite explicit-action and cleanup budgets, and keep QR/signing/base-install lifetimes unchanged unless they are explicitly in scope.
- Actual iOS Simulator `RunnerTests` must use Xcode ad-hoc signing (`CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-`) and verify that the resulting host/test signatures are valid ad-hoc signatures rather than linker-only signatures. Inspect actual entitlements separately; signing does not imply that any entitlement plist was injected or generated. Disabling signing can make `SecItemAdd` fail with `errSecMissingEntitlement` before attribute validation; do not skip or mock that validation to obtain a pass. The `ios-tests` lane requires an explicit Simulator destination and never requests provisioning updates. Unsigned Release artifact inspection remains a separate build gate. Check the command contract with `python3 scripts/test-verify-g2-ios-signing.py`.
- Host/simulator tests cannot prove hardware-backed custody, OS authentication, camera QR usability, update preservation, or an offline physical-device flow. Mark those as unverified until measured on a supported device for each platform.
- Device interaction has one owner. Use release builds for physical acceptance and `devicectl` for agreed iOS installation; it does not apply to Android. Installation requires an agreed test device and delivery scope. Do not enable debugging, reset a device, or interrupt a running user app without authorization.
- Report validation by layer: core, transport, Android build/device/distribution, iOS build/device/distribution, and Vizor integration. A pass in one layer or platform must not become an overall readiness claim.
- Before committing, inspect `git status --short` and staged diff. PR titles must not include `[codex]`, `[desktop]`, or `[mobile]`. Set an assignee to the user's account only when an issue/PR workflow is requested and the identity is known.

### Frozen signing-round dependency validation

The signing-round corpus, its capture lock, provenance, SHA256SUMS and protocol
publication pin remain historical evidence and must not be rewritten for a
current dependency update. The J3 lock check requires every captured package's
name/version/source/checksum in the current lock, except the closed table of
reviewed exact old-to-new tuple replacements and exact retirements in
[`signing-round-dependency-transition.json`](../crates/vault-core/tests/signing-round-dependency-transition.json).
Each side records its own name, version, source and checksum so that a reviewed
package rename is explicit. Every captured old tuple must match exactly once,
every replacement must exist exactly once, and transitioned package families
are closed. Each retirement records its full `old` tuple and a required
`retained` array. The thirteen empty arrays require the entire family to be
absent. The four shared-name retirements (hashbrown, hex-conservative, indexmap,
itertools) require the old tuple absent and the current same-name tuple set
equal to the five recorded pre-existing tuples. Each retained tuple must also
exist in the capture, with its exact source and checksum. A missing, added or
changed retained tuple, duplicate, replacement/retirement name collision, null
wildcard, absent replacement, retained old tuple, or unrelated captured-package
drift fails validation. Adding unrelated packages does not waive the captured
subset check.

This table is an explicit reviewed dependency transition, not a passing-test
receipt. Land the transition gate before the dependency pin in a separate
commit. Between those commits, the real inventory test is expected to reject
the stale old dependency family; exercise the table with focused synthetic
positive and negative locks instead of adding a fallback that accepts both
families. After the dependency commit, every mandatory G1 core test invocation
(`verify-g1.sh`) and G2 host invocation (`verify-g2.sh host`) actually executes
the unchanged corpus integrity and cryptographic replay tests in
`signing_round_verification`. Static attestations, prior results or a
current-whole-lock hash cannot substitute for that execution. Any further
transition requires its own source review and explicit gate update.

After a zeroize dependency transition, also run the owned-memory erasure test
with optimization enabled:
`cargo test --locked --release -p vault-core --features native-vault owned_secret_types_erase_in_place_and_moves_preserve_the_allocation`.
Keep its actual execution result with the integrated verification evidence.

### Proportional validation

Choose validation from the boundary changed, not from the size of the existing
test inventory.

- Display-only UI, copy, layout and design changes run the affected
  unit/widget/JVM tests and analysis. Validate the stated acceptance criteria on
  the changed surface. Do not add a 16 ms frame audit, full catalog recapture,
  independent re-review or artifact hash receipt unless the user subsequently
  explicitly requests that additional verification. The user's check on the
  target phone is sufficient physical acceptance for these visible changes.
- A candidate that changes signing, custody, authentication or QR transport
  runs the full host gate, iOS native gate and eight signing UI executions once
  on the integrated source immediately before `main`, rather than once per
  constituent commit. Do not repeat a completed source-bound gate for a later
  display-only follow-up whose boundary bytes are unchanged.
- Signing, custody and authentication changes retain the signing UI gate and
  the existing two-phone real Companion send acceptance. QR transport changes
  retain their applicable optical and physical acceptance. Host or Simulator
  evidence does not replace either requirement.
- Keep the cross-platform native UI compile preflight below and the existing
  accessibility semantic-identifier checks. Validation scoping does not
  authorize missing targets, text fallbacks or identifier rollback.
- Do not create a new verifier, harness, matrix or test seam merely to increase
  evidence for code without a reproduced defect. If a real failure exposes a
  test defect, establish its cause, make the smallest test-only repair and
  include that repair in the next planned execution; a separate independent
  review is unnecessary unless the repair changes a product boundary.
- The stop-on-first-runtime-failure rule applies to the expensive signing UI
  gate. Other scoped checks may collect their independent results; always
  preserve and classify every observed failure before retrying it.

### Native UI compile preflight

Before a coordinated Android and iOS native UI runtime gate, compile every
native test target that the gate will execute. Treat this as one preflight
batch: record each independent compile result even if another platform or
target fails, but do not launch any UI test until every required compile and
output check passes. A missing, skipped, undiscovered or unbuilt target is not
a pass. This compile batch is readiness evidence only; it is not a runtime
result and must not be counted as a passing test.

Inventory the targets from the current source instead of copying a dated list.
The current native UI inventory is:

- iOS `Runner.xcscheme` builds the `RunnerTests.xctest` target, and
  `RunnerAppE2E.xcscheme` builds `RunnerAppUITests.xctest`. Use separate fresh
  DerivedData paths and the existing `build-for-testing` settings for each
  scheme. Keep the explicit owned Simulator destination, ad-hoc signing
  (`CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-`), disabled parallel testing
  and any lane-specific fixture settings already required by the runtime
  adapter. Verify that each build emits its expected `.xctestrun`, app and
  hosted or UI-test bundle, including the existing strict signature checks.
- Android native E2E uses `-PvaultNativeE2e=true` with the existing
  `:app:assembleE2e` and `:app:assembleE2eAndroidTest` tasks. One Gradle
  invocation must produce both `app-e2e.apk` and
  `app-e2e-androidTest.apk`. Preserve the lane's pinned JDK, Gradle wrapper,
  isolated cache and existing artifact inspections.

Give every compile command its own log, exit status, source identity and output
inventory. Do not join independent commands with fail-fast shell control that
prevents the remaining compile results from being collected. After the whole
batch finishes, block runtime if any command failed or any expected target or
artifact is absent. Do not weaken selectors, assertions, signing checks or
artifact checks to obtain a compile pass.

Only after all compile preflights pass may the gate execute its existing
runtime manifest and selectors. The signing UI runtime stops on its first
actual failure, preserves its artifacts and classifies it before deciding
whether a new source or retry is justified. Other scoped runtime checks follow
the proportional rules above rather than inheriting this expensive-gate stop
policy.

This cross-platform preflight applies when preparing a coordinated native UI
runtime gate or candidate acceptance run. A separately authorized, bounded
platform-only read-only diagnostic stays within its assigned platform and does
not require an unrelated build on the other platform.

The current round-only iOS native evaluator requires every retained critical
selector and full per-suite test-count floors; a partial `RunnerTests` run
cannot satisfy it. Removed flat-intake tests and their raw flat-response
attachments are no longer current native requirements. Independent
original-PCZT signature verification remains mandatory in all eight signing-UI
executions below. Native reports separate lifecycle/PIN/storage and parser
coverage from that cryptographic whole-app evidence. Recovery uses the current
native controls plus the separate actual-store kept journeys; no generated-word
capture is required by the gate.

### Actual-store last-wallet removal regression

Keep the canonical empty-inventory regression at both levels. Android
`AndroidMultiWalletStoreTest.validZeroSlotDocumentReturnsTheCanonicalEmptyInventoryWithoutChangingStorage`
checks both observation entry points and unchanged root/document/key state.
The owned-emulator lane uses actual AndroidKeyStore key generation, KeyInfo,
wrapping, native Rust creation, backup confirmation and selected-wallet removal
PIN. Eight distinct app processes cover last removal, cold canonical Welcome,
ordinary public-phrase restoration, cold PIN-opened Home, removal again, ordinary
genuine creation and cold PIN-opened Home. Every phase compares the retained
opaque root record in the test sandbox; no plaintext root or words leave native
code. New wallet profiles must match that retained root's profile. The emulator
software-key admission (including the setup UI presentation) exists only in the
E2E source set; actual KeyInfo remains software and production rejects that key.
It exports metadata only and never captures a generated-word screen.

After the native compile preflight, run on the explicitly owned emulator:

```bash
python3 scripts/verify-android-last-wallet-removal.py \
  --resource-manifest <owned-resources.json> --resource-owner <owner> \
  --serial emulator-<port> --avd <owned-avd> --output <fresh-directory>
```

The host gate tests the witness validator. A wrong empty map, synthetic-store
witness or reused process cannot produce a passing receipt. This is additional
to the full native, actual-store signing and eight signing UI executions.

On the owned iOS Simulator, the kept lane executes
`RunnerAppUITests/AppFlowUITests/testSystemKeychainLastWalletRemovalStartsAtWelcome`
with real Security.framework, files, Rust, public restore words and native PIN.
After removal, a second process starts from the retained root/zero-slot document,
restores through Welcome, sets a PIN, locks and opens Home; a third process opens
the new slot through the actual PIN. No reset occurs after the initial process.
The receipt requires zero resumed Keychain additions/deletions, valid root
attributes, matching wallet/root profile and the complete observation history.

```bash
python3 scripts/verify-ios-last-wallet-removal.py \
  --destination 'platform=iOS Simulator,id=<owned-id>' \
  --resource-manifest <owned-resources.json> --resource-owner <owner> \
  --derived-data <fresh-derived-directory> --output <fresh-directory>
```

The frozen iOS profile ID `ios-keychain-device-passcode` denotes the retained
WhenUnlockedThisDeviceOnly root policy; no OS authentication is used. Simulator
file-protection attribute substitution does not establish physical Data
Protection. Neither lane establishes physical hardware custody or two-phone
acceptance. Both witness validators run in the host gate.

### Signing UI execution gate

`scripts/signing-ui-cases.json` is the closed six-slot manifest for Android and
iOS ordinary, ordered-batch, and voting completion. Voting requires both its
single- and multi-member UI invocations, so the six semantic cases contain
eight exact executions. The repository-owned Android and iOS adapters each
compile the app and test artifacts once, then run every exact invocation for
one semantic case. Each invocation must freshly create its normalized result
only after the existing original-PCZT verifier and terminal UI observation
succeed. The receipt records
the exact clean source, app/test artifacts, build and test exit statuses,
selected tests, test counts, visible `Done`/locked-Home equivalent, and verifier
receipts. On iOS, terminal completion also requires a fresh read-only native
`signingRounds.hasOwner == false` observation after final `Done` and visible
Home, recorded as `completion.nativeFinalHome`. Its witness is
`post-done-home`, its source is `NativeBridge.signingRounds.hasOwner`, and its
observation count is exactly one. Missing or retained-owner evidence fails;
legacy shared-spend or setup snapshots cannot substitute. An accepted-prefix
owner remains live only while continuing through `Scan next request` inside
the same flow; leaving with `Done` or `Close request` requires no owner.
The iOS signature records bind strict verification, proper ad-hoc/non-linker
signing and bundle hashes independently of entitlements. Each
`build.signatures.<bundle>.entitlements` explicitly records `present` with a
strict dictionary plist hash, or `absent` only after both file and stdout
extractions exit zero and stdout is empty. The absent record binds both
extraction logs and the empty stdout hash; no replacement plist is created.
Extraction failure, malformed data or contradictory observations fail.
The built artifact's full tree digest (including modes) must remain unchanged.
Simulator installation is compared separately by exact relative paths, types,
symlink targets and file-content hashes. All built/installed permission modes
and every mode difference are retained in manifests; they are not claimed to
match. Installed app, runner and XCTest bundle signatures are checked again
read-only. App/runner process executables must retain execution permission;
the readable loaded XCTest bundle is recorded separately. Privileged or
world-writable regular files/directories fail. Required installed-artifact
evidence is digest-bound to each invocation and its completion result.

```bash
VAULT_SIGNING_UI_CONFIG=<run-config.json> \
VAULT_SIGNING_UI_RECEIPTS=<receipt-directory> \
  bash scripts/verify-g2.sh signing-ui
```

The run configuration uses schema `vizor.signing-ui-run-config.v1` and contains
exactly six entries with `id`, a distinct fresh `adapterOutput`, and `arguments`.
Android arguments are `--resource-manifest`, `--resource-owner`, `--serial`,
and `--avd`; iOS arguments are `--destination`, `--resource-manifest`,
`--resource-owner`, and a distinct fresh `--derived-data` path. The explicit
owner binds the run to the manifest's existing owner without relabeling the
resource. Case IDs and outputs cannot be overridden, and nested commands are
rejected. `signing-ui` and `all` execute `run-all`; they do not
accept a directory of previously created receipts as proof. The evaluator then
requires exactly six receipts from that execution, bound to the current source
and manifest. A nonzero build/test command, build-only result, broad or wrong selector,
zero/missing test, skip, expected failure, stale source/build, absent terminal
observation, or absent original-PCZT verification fails. The historical signed
Simulator `RunnerTests` 450/450 result is a separate unit suite and supplies no
receipt here. An unimplemented manifest slot also fails before receipt review;
do not replace it with a nearby test or a catalog-only claim.

Both adapters consume the same task-owned resource manifest. The iOS `name`
must exactly match the live `simctl` device name for the UUID; the Android name
is the AVD name. Additional resource entries are allowed.

```json
{
  "owner": "01a13d5e-313d-7173-9125-976b5dfef950",
  "ios_simulator": {
    "id": "94F6E8C9-7773-4B3C-A13D-C8B827CEC540",
    "name": "vizor_advanced_01a13d5e"
  },
  "android_emulator": {
    "port": 5600,
    "name": "vizor_advanced_01a13d5e"
  }
}
```

The run configuration is a complete JSON object, not a command list. Replace
the placeholders with fresh paths and the exact owned resource values:

```json
{
  "schema": "vizor.signing-ui-run-config.v1",
  "cases": [
    {"id": "android-ordinary-completion", "adapterOutput": "<fresh>/android-ordinary", "arguments": ["--resource-manifest", "<resources.json>", "--resource-owner", "01a13d5e-313d-7173-9125-976b5dfef950", "--serial", "emulator-5600", "--avd", "vizor_advanced_01a13d5e"]},
    {"id": "android-batch-completion", "adapterOutput": "<fresh>/android-batch", "arguments": ["--resource-manifest", "<resources.json>", "--resource-owner", "01a13d5e-313d-7173-9125-976b5dfef950", "--serial", "emulator-5600", "--avd", "vizor_advanced_01a13d5e"]},
    {"id": "android-voting-completion", "adapterOutput": "<fresh>/android-voting", "arguments": ["--resource-manifest", "<resources.json>", "--resource-owner", "01a13d5e-313d-7173-9125-976b5dfef950", "--serial", "emulator-5600", "--avd", "vizor_advanced_01a13d5e"]},
    {"id": "ios-ordinary-completion", "adapterOutput": "<fresh>/ios-ordinary", "arguments": ["--destination", "platform=iOS Simulator,id=94F6E8C9-7773-4B3C-A13D-C8B827CEC540", "--resource-manifest", "<resources.json>", "--resource-owner", "01a13d5e-313d-7173-9125-976b5dfef950", "--derived-data", "<fresh>/derived-ios-ordinary"]},
    {"id": "ios-batch-completion", "adapterOutput": "<fresh>/ios-batch", "arguments": ["--destination", "platform=iOS Simulator,id=94F6E8C9-7773-4B3C-A13D-C8B827CEC540", "--resource-manifest", "<resources.json>", "--resource-owner", "01a13d5e-313d-7173-9125-976b5dfef950", "--derived-data", "<fresh>/derived-ios-batch"]},
    {"id": "ios-voting-completion", "adapterOutput": "<fresh>/ios-voting", "arguments": ["--destination", "platform=iOS Simulator,id=94F6E8C9-7773-4B3C-A13D-C8B827CEC540", "--resource-manifest", "<resources.json>", "--resource-owner", "01a13d5e-313d-7173-9125-976b5dfef950", "--derived-data", "<fresh>/derived-ios-voting"]}
  ]
}
```

### Companion production compilation evidence

The snapshot verifier requires `--production-context` from
`collect_production_context` in `scripts/verify-vizor-integration.py`. Reuse one
already-needed normal host check capture where possible:

```bash
cargo check --locked --offline --manifest-path rust/Cargo.toml --lib --message-format=json-render-diagnostics
```

Do not launch a second compile solely to duplicate evidence. The strict
integration caller owns its prelude and records the additional normal/build
tree and check receipts before the unchanged native catalog. Preserve raw
merged metadata, compiler JSON, separate stderr, stable output copies,
before/pending state and terminal failures; never reconstruct missing
before-context after execution. A working-tree capture does not replace strict
verification of the independent frozen assembly. See
[the production/test boundary](COMPANION_INTEGRATION.md).

## Reference command list

Select the signer independently from the host prover to avoid Cargo feature
unification. The reference workspace contains `vault-core`, `vault-protocol`,
`vault-test-host` and `vault-mobile`.

```bash
cargo test --locked -p vault-protocol
cargo test --locked -p vault-core
cargo test --locked -p vault-test-host
python3 scripts/check-signer-boundary.py
python3 scripts/inspect-dependency-pins.py
python3 scripts/check-clean-source.py
bash scripts/verify-g2.sh host
bash scripts/verify-g2.sh android
bash scripts/verify-g2.sh ios
bash scripts/verify-g2.sh signing-ui
bash scripts/verify-qr.sh host
```

On macOS, `bash scripts/verify-g1.sh` combines formatting, tests, Clippy, the independently selected signer dependency graph, dependency-pin inspection, a measured real proof, and a source-only rebuild with a fresh target directory. Local execution logs and measurement records are ignored artifacts; the fixture manifest and tests preserve the expected reference behavior. A successful software run does not establish mobile custody or chain acceptance.

The host CLI uses only synthetic fixtures; `generate` writes or overwrites its generated artifacts and manifest without removing unrelated destination files, while `reprove` measures proving without altering the frozen input.

## Native public entry and recovery observations

Two separate opt-in cases use the normal isolated `com.keplr.vizor.vault.e2e`
app. Both require an exact 40-character
`VAULT_EXPECTED_SOURCE_REVISION`, a fresh Root-owned public-fixture installation,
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
at large text. Synthetic authorization does not establish actual OS authentication,
physical custody, camera behavior or physical release performance. No native
privacy guard is bypassed to obtain footage.
