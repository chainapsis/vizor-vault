# Vizor Vault agent instructions

## Project and scope

- Present the app as **Vizor Vault**. Vault is the internal project name and design-system prefix. Packages, crates and symbols use the `vault` technical namespace. Use `com.keplr.vizor.vault` for the iOS bundle and Android application and native namespace. Keep the matching JNI, Keychain and MethodChannel names aligned. This app identity starts with its own storage and has no migration. Follow DESIGN.md. Preserve the QR wire and protocol hash tags that Vizor produces today. Do not keep earlier captures, provenance records or other history evidence; regenerate fixtures from the current code instead.
- This project is a separate offline Zcash signer. Vizor is the online wallet app. Product communication uses QR only.
- Ordinary single-transaction signing and basic creation/restoration, backup/phrase access, pairing, address verification, response and safe cancellation/recovery are the baseline. Ordered batches, Private migration and linked TEX work must preserve that baseline. Ordered PCZT batches validate dependencies and use one review and fresh approval per scanned round; Vault does not schedule, prove or broadcast. Preserve the current QR transport and resource caps in [docs/QR_TRANSPORT.md](docs/QR_TRANSPORT.md#bounds).
- Flutter is the shared app framework. Android, iOS and iPadOS are product targets.
- Limit native code to the six [native responsibilities](docs/ARCHITECTURE.md#native-responsibilities); if a change needs neither an OS API nor secret handling, implement it in Flutter, and report production native additions/deletions/net per platform in every native-changing PR.
- Optimize security and privacy for each platform. Keystone is a reference for interoperability, transaction review, and QR reliability, not a blueprint for smartphone custody, authentication, privacy controls, or distribution.
- Technical defaults are proposals, distinct from confirmed product requirements. Refine them using implementation evidence. Explain any reduction in assurance or expansion of supported scope before changing that contract.
- Before changing code, read the contract for the boundary you change: `docs/ARCHITECTURE.md` for structure, `docs/QR_TRANSPORT.md` for QR transport, the relevant section of `docs/SECURITY.md` for custody, authentication or private wallet data, and `DESIGN.md` for UI. Read all three `docs/` contracts before changing signing, custody, authentication or QR transport. Product decisions, proposed defaults, and verified capabilities are different states. Software results do not establish hardware-backed custody, physical device support, reproducible release builds, or a completed audit.
- A discussion, review, or agreed concept does not authorize implementation.
- All repository documentation, code, symbols, and commit messages use English.
- Commit messages and code comments, including doc comments, must describe the concrete change, behavior, or rationale. Do not include internal goal or milestone labels.
- Keep versioned documents minimal agent guidance: entry points, authoritative constraints and verification commands. State each rule once and link its owning document. Rust navigation and test placement belong in [crates/AGENTS.md](crates/AGENTS.md). Human-facing documentation comes later; do not scaffold mdBook now.
- Keep `README.md` to the introduction, layout, build and document links. Working rules belong in `AGENTS.md`; technical contracts use the `docs/` allowlist. Goals, plans, reports and research stay local, and versioned documents must not depend on them.

## Ownership and delivery

- A change that adds or changes a design token or a shared UI component updates `DESIGN.md` in the same change. Screen-specific layout, spacing, copy and state rules stay in code and tests; do not add them to `DESIGN.md`.
- `develop` is the integration branch. Do in-progress work on a feature branch. Commit, push, publishing, installation, deployment, or actual funds are performed only when the agreed delivery includes them.
- After publishing a branch for review, do not rebase, amend or force-push it without the owner's explicit request. Catch up by merging `develop` into the feature branch.
- PR titles use `type(scope): subject` with the work-lane scope. UI PRs include design-reference, before and after captures of each changed screen.
- Keep `pr-captures/` records only on `rowan/vault-pr<N>-captures-*` branches, never on `develop`.
  Add them there with `git add -f pr-captures/...`.
- Never place real recovery phrases, seeds, spending keys, personal UFVKs, Android production signing keys, iOS distribution private keys, or real-device provisioning assets in this repository or tool output. Fixtures use clearly marked synthetic keys with no real funds.
- Do not write persistent agent memory unless the user explicitly requests it.
- Delegate independent review lanes when useful. Keep changes to shared files under one owner. Review findings are input; the primary agent verifies and owns the final result.

## Signer boundaries

- QR auto-close is one native-authoritative app-wide preference, OFF by default; follow [QR presentation lifetime](docs/QR_TRANSPORT.md#qr-presentation-lifetime).
- Treat the online host and every QR payload as untrusted. Derive the review model from the parsed transaction and verified ownership, never from a host-supplied summary.
- Show and sign the same immutable request. Validate input ownership, output commitments, change ownership, amount, fee, network, account, and supported transaction policy before approval.
- Never expose a generic blind-sign/hash-sign escape hatch. An unsupported transaction must fail closed.
- Use a distinct signer/vendor identity for this project. Reuse compatible public PCZT, CBOR, and UR standards; define a versioned extension only where their semantics are insufficient. Standard message types are not device identities. Do not impersonate Keystone.
- Bind a response to its request and verify signatures against the host's original PCZT. Request IDs/checksums alone do not authenticate a transaction or a peer.
- Bound QR reassembly, decoded bytes, actions, allocation, and parsing time. Derive caps from fixtures and measured device limits; do not invent compatibility claims.
- No wallet sync, RPC, proof generation, finalization, or broadcast in the offline signer app. No telemetry, remote crash upload, WebView, deep-link import, share/clipboard export, Bluetooth, NFC, or runtime USB transport.
- This product is unshipped. Implement only the current contract; do not add backward compatibility, migration, legacy-state handling or fallback paths for prior custody or protocol designs. Preserve a compatibility path only when there is evidence that its contract was deployed.

## Key custody and release

- Build one production `com.keplr.vizor.vault` app without a network build flag. Testnet exists only in isolated E2E builds; follow [one custody record and derived networks](docs/SECURITY.md#one-custody-record-and-derived-networks).
- Follow the [platform protection floor](docs/SECURITY.md#platform-design-principle-and-protection-floor) and its current-only root policies. Device credentials and biometrics never release the custody root. Software checks do not establish physical hardware protection.
- Seed/key material may exist in native memory during authorized signing. Minimize copies and lifetime; zeroize owned buffers. Do not promise perfect deletion against a compromised OS.
- Keep secrets out of logs, exceptions, analytics, crash reports, clipboard, snapshots, fixtures, cloud backups, and device transfer. Dart may hold only transient PIN/app-password input and individual display words for the recovery-word display and backup quiz under the [Flutter credential-entry](docs/SECURITY.md#flutter-credential-entry) and [recovery-word display](docs/SECURITY.md#flutter-recovery-word-display) exceptions, including their lifecycle, undo-history and residual-memory limits. Validate Android backup exclusions and iOS Keychain/backup/migration behavior separately. Dedicated recovery-word UI must be included in the secret-handling review.
- Treat UFVKs, addresses, memos, PCZT/QR payloads, signatures, and correlatable session hashes as private wallet data. Do not put them in production logs, diagnostics, uploads, or unneeded persistent state. Account export requires an explicit viewing-key reveal action.
- Kotlin/native on Android passes secret bytes through JNI/direct native ABI to Rust. Swift/native on iOS uses a direct C ABI. Do not route plaintext seeds through MethodChannel, Dart strings/typed lists, or Dart FRB serialization. Only bounded whole PIN/app-password submissions may use the [dedicated credential channel](docs/SECURITY.md#flutter-credential-entry), and individual display words reach Dart only for the [recovery-word display and backup quiz](docs/SECURITY.md#flutter-recovery-word-display); Dart otherwise receives opaque public handles and non-secret review/results. Both platform bridges and the credential channel must address the same native request/session owner.
- Each vault uses its native six-digit PIN or password under the durable shared attempt budget. Unlock, phrase viewing, credential changes and deletion retain any enrolled biometric second factor; signing and account-QR reveal follow the native per-vault authorization policy. Signing and phrase viewing also require a one-use intent-bound Rust read grant, while account reveal grants no protected read; follow [custody and authorization](docs/SECURITY.md#wallet-custody-and-authorization).
- Setup biometric enrollment follows the confirmed vault credential. Open-vault Settings toggles have only the explicit [Settings biometric authorization](docs/SECURITY.md#settings-biometric-authorization) exception; signing, account QR, phrase viewing, credential changes, deletion and direct signing-policy changes keep their fresh-credential requirements.
- Recover an invalidated or missing custody root from the recovery phrase on an offline signer. Do not suggest reinstalling or deleting the vault as an automatic repair.
- Follow [offline app/device](docs/SECURITY.md#offline-app-and-offline-device) and [installation/update](docs/SECURITY.md#platform-installation-and-updates) requirements. Inspect final platform artifacts separately; permissions do not prove air gap. Never silently reconnect a seed-bearing device or add ADB, a network updater or package-over-QR without revisiting the distribution contract.

## Verification

Rust-specific implementation rules are in [crates/AGENTS.md](crates/AGENTS.md).

When copy, steps or routes change, search the old text and step counts across
`app/test`, `app/ios/RunnerTests`, `app/ios/RunnerAppUITests`,
`app/android/app/src/{test,nativeE2eTest,testE2e,e2e}` and `scripts/`.
Update affected expectations in the same change.

Match validation cost to the boundary changed. Display-only UI, copy, layout and
design work uses the affected unit/widget/JVM tests plus analysis; it does not
require frame-by-frame capture, a full catalog, an independent re-review or hash
receipts by default. Changes to signing, custody, authentication or QR transport
run the native compile preflight and then the full host, iOS native and signing
UI gates once on the integrated source before they reach `develop`.

Everyday checks, taken from the `host` lane of `scripts/verify.sh`:

```sh
# Flutter, from app/
fvm flutter pub get --enforce-lockfile
fvm dart format --output=none --set-exit-if-changed lib test
fvm flutter analyze --no-pub
fvm flutter test --no-pub test/<affected>_test.dart
# Rust, from the repository root
cargo fmt --all -- --check
cargo test --locked -p vault-core
cargo test --locked -p vault-store --features test-authorization
cargo test --locked -p vault-mobile
cargo clippy --locked -p vault-mobile --all-targets -- -D warnings
```

`bash scripts/verify.sh <lane>` runs a full lane: `host` (includes the checks
above), `android`, `ios`, `ios-tests` (needs `VAULT_IOS_TEST_DESTINATION`) or
`signing-ui` (below).

Before a cross-platform native UI runtime gate, collect the iOS `RunnerTests`
and `RunnerAppUITests` build results and the Android E2E app and AndroidTest
build results. Every required target must compile; a missing, skipped or
unbuilt target is not a pass. Once runtime begins, preserve and classify the
first actual failure before any retry.

The mandatory signing UI boundary is a separate six-case gate: Android and iOS
ordinary, ordered-batch, and voting completion. A build, the signed Simulator
`RunnerTests` suite, a catalog entry, a wrapper test, or a missing/skipped test
does not satisfy it. Run it with `VAULT_SIGNING_UI_CONFIG=<run-config.json>
VAULT_SIGNING_UI_RECEIPTS=<new-output-directory> bash scripts/verify.sh
signing-ui`; this command executes the fixed adapters before evaluating their
fresh receipts. A documented command is not evidence of a successful run.

## Code Review Rules

- Judge security impact with the threat model and severity levels in
  [SECURITY.md](SECURITY.md). Report Critical and High findings as P0 and
  Moderate findings as P1.
- Also report as P1, even when no exploit is shown, a change that:
  - weakens a vault credential, biometric enrollment, attempt-budget, read-grant or at-rest protection check;
  - weakens an ownership check or a
    [pool-policy refusal](crates/vault-protocol/PROTOCOL.md#pool-policy)
    (statuses 27, 28 and 29);
  - removes a QR or resource bound, or raises one without measured evidence;
  - leaves a secret buffer without zeroizing ownership on an exit path;
  - adds a migration, legacy-state or fallback path;
  - adds a dependency without a stated reason.
- Do not report items under "Not a vulnerability" in SECURITY.md unless the
  change makes them worse.
- Write review comments in English.
- Answer and resolve every review thread, then request `@codex review` again. Explain false positives with code evidence. A P1 caused by the change blocks merge; route pre-existing findings to their owner before fixing them.
