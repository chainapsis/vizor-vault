# Vizor Vault agent instructions

## Project and scope

- Present the app as **Vizor Vault**. Vault is the internal project name and design-system prefix. Packages, crates and symbols use the `vault` technical namespace. Use `com.keplr.vizor.vault` for the iOS bundle and Android application and native namespace. Keep the matching JNI, Keychain and MethodChannel names aligned. This app identity starts with its own storage and has no migration. Follow DESIGN.md. Preserve the QR wire and protocol hash tags that Vizor produces today. Do not keep earlier captures, provenance records or other history evidence; regenerate fixtures from the current code instead.
- This project is a separate offline Zcash signer. Vizor is the online wallet app. Product communication uses QR only.
- Ordinary single-transaction signing and basic creation/restoration, backup/phrase access, pairing, address verification, response and safe cancellation/recovery are the baseline. Ordered batches, Private migration and linked TEX work must preserve that baseline. Ordered PCZT batches validate dependencies and use one review and fresh approval per scanned round; Vault does not schedule, prove or broadcast. Preserve the current QR transport and resource caps in [docs/QR_TRANSPORT.md](docs/QR_TRANSPORT.md#bounds).
- Flutter is the shared app framework. Android, iOS and iPadOS are product targets.
- Optimize security and privacy for each platform. Keystone is a reference for interoperability, transaction review, and QR reliability, not a blueprint for smartphone custody, authentication, privacy controls, or distribution.
- Technical defaults are proposals, distinct from confirmed product requirements. Refine them using implementation evidence. Explain any reduction in assurance or expansion of supported scope before changing that contract.
- Read `README.md`, `docs/ARCHITECTURE.md`, `docs/QR_TRANSPORT.md` and the relevant section of `docs/SECURITY.md` before changing code. Product decisions, proposed defaults, and verified capabilities are different states. Software results do not establish hardware-backed custody, physical device support, reproducible release builds, or a completed audit.
- A discussion, review, or agreed concept does not authorize implementation.
- All repository documentation, code, symbols, and commit messages use English.
- Commit messages and code comments, including doc comments, must describe the concrete change, behavior, or rationale. Do not include internal goal or milestone labels.
- Keep `README.md` limited to the project introduction, layout, build and document links. Put working rules in `AGENTS.md` and product or technical specifications under `docs/`, using the explicit `.gitignore` allowlist. Goals, execution plans, review reports and research notes stay local. Versioned documents must not link to ignored local notes or depend on them for their meaning.

## Ownership and delivery

- A change that adds a reusable UI component or settles a visual rule updates `DESIGN.md` in the same change.
- `develop` is the integration branch. Do in-progress work on a feature branch. Commit, push, publishing, installation, deployment, or actual funds are performed only when the agreed delivery includes them.
- Never place real recovery phrases, seeds, spending keys, personal UFVKs, Android production signing keys, iOS distribution private keys, or real-device provisioning assets in this repository or tool output. Fixtures use clearly marked synthetic keys with no real funds.
- Do not write persistent agent memory unless the user explicitly requests it.
- Delegate independent review lanes when useful. Keep changes to shared files under one owner. Review findings are input; the primary agent verifies and owns the final result.

## Signer boundaries

- QR auto-close is one native-authoritative app-wide preference, OFF by default. Preserve captured Untimed/Timed policy across retained responses and dependent continuation; changing Settings affects new exchanges only. Enabling and disabling need no authentication prompt; preserve exact native commit/readback and lifecycle fencing. No seed read is justified for this setting. Preserve finite protected-action and non-QR budgets. Follow [the lifetime contract](docs/QR_TRANSPORT.md#qr-presentation-lifetime).
- Treat the online host and every QR payload as untrusted. Derive the review model from the parsed transaction and verified ownership, never from a host-supplied summary.
- Show and sign the same immutable request. Validate input ownership, output commitments, change ownership, amount, fee, network, account, and supported transaction policy before approval.
- Never expose a generic blind-sign/hash-sign escape hatch. An unsupported transaction must fail closed.
- Use a distinct signer/vendor identity for this project. Reuse compatible public PCZT, CBOR, and UR standards; define a versioned extension only where their semantics are insufficient. Standard message types are not device identities. Do not impersonate Keystone.
- Bind a response to its request and verify signatures against the host's original PCZT. Request IDs/checksums alone do not authenticate a transaction or a peer.
- Bound QR reassembly, decoded bytes, actions, allocation, and parsing time. Derive caps from fixtures and measured device limits; do not invent compatibility claims.
- No wallet sync, RPC, proof generation, finalization, or broadcast in the offline signer app. No telemetry, remote crash upload, WebView, deep-link import, share/clipboard export, Bluetooth, NFC, or runtime USB transport.
- This product is unshipped. Implement only the current contract; do not add backward compatibility, migration, legacy-state handling or fallback paths for prior custody or protocol designs. Preserve a compatibility path only when there is evidence that its contract was deployed.

## Key custody and release

- Build one production `com.keplr.vizor.vault` app without a network build flag. One fixed canonical Mainnet custody record supplies both networks through explicit native ZIP32 derivation. The product stays on Mainnet. Isolated E2E builds can activate Testnet for public fixtures through the exact native derivation intent without OS authentication. Later cached test activations use the verified context. Empty wallets cannot switch. Preserve Mainnet bytes, keys and paths; do not query, adopt or migrate old Testnet namespaces. Network selection/epochs remain native authority and QR bytes never select them. Hidden wallets retain identity across switching and end on actual background/lock. Account QR disclosure uses the selected viewing context after explicit button acknowledgement, without a vault credential, protected read, or OS authentication. Confirmed whole-wallet removal resets empty selection to Mainnet only after exact cleanup; failures remain blocked.
- Follow the common protection floor and prioritized platform choices in `docs/SECURITY.md`. Android automatically prefers measured StrongBox, otherwise separately measured TEE, with no user profile choice; keep the selected profile and exact persistent-key checks. Software, unverifiable protection and Android 11 or earlier are unsupported. iOS uses device-only WhenUnlocked Keychain without a device-passcode ACL; each root query uses a fresh never-evaluated LAContext with interactionNotAllowed=true solely to prohibit UI; additional Secure Enclave wrapping needs evidence of a concrete benefit. These are design proposals pending device tests, not interchangeable assurances or hardware Zcash signing.
- Seed/key material may exist in native memory during authorized signing. Minimize copies and lifetime; zeroize owned buffers. Do not promise perfect deletion against a compromised OS.
- Keep secrets out of Dart state, logs, exceptions, analytics, crash reports, clipboard, snapshots, fixtures, cloud backups, and device transfer. Validate Android backup exclusions and iOS Keychain/backup/migration behavior separately. Dedicated recovery-word UI must be included in the secret-handling review.
- Treat UFVKs, addresses, memos, PCZT/QR payloads, signatures, and correlatable session hashes as private wallet data. Do not put them in production logs, diagnostics, uploads, or unneeded persistent state. Account export requires an explicit viewing-key reveal action.
- Kotlin/native on Android passes secret bytes through JNI/direct native ABI to Rust. Swift/native on iOS uses a direct C ABI. Do not route plaintext seeds through MethodChannel, Dart strings/typed lists, or Dart FRB serialization. Dart receives opaque handles and non-secret review/results only. Both bridges must address the same native request/session owner.
- Each vault uses a native six-digit PIN or password. Unlock, deletion, credential changes, signing and phrase viewing require the vault's exact credential under the durable shared attempt budget. Signing and phrase viewing additionally require a one-use intent-bound Rust read grant. Optional biometrics run after the first factor on the same native operation, with an enrollment-bound per-vault key or item. Confirmed biometric invalidation retires the second factor so the first factor still works. Require fresh first-factor authorization before re-enrollment. Follow [the security contract](docs/SECURITY.md#wallet-custody-and-authorization).
- Keep Android custody wrapping keys measured StrongBox/TEE with user authentication disabled. iOS Root64 uses WhenUnlockedThisDeviceOnly without an authentication ACL and with a fresh never-evaluated, noninteractive query-only LAContext. Device credentials and biometrics cannot release the custody root or replace the vault credential. Do not migrate old key policies.
- Recover an invalidated or missing custody root from the recovery phrase on an offline signer. Do not suggest reinstalling or deleting the vault as an automatic repair.
- The release APK must omit network and Bluetooth permissions. Inspect the final merged manifest/binary; source manifests alone are insufficient evidence. iOS has no equivalent general INTERNET permission switch; inspect dependencies, entitlements, binaries, and runtime network behavior separately.
- App network permissions do not prove device air gap. Device radio state and OS integrity are separate operating assumptions.
- QR-only applies to product data exchanged between Vizor and the offline signer. Compare verified distribution lanes separately for Android and iOS before fixing one. Never silently reconnect a seed-bearing device. Do not add ADB, a network updater, or package-over-QR without revisiting the distribution contract.
- Platform artifact authenticity, pinned release identity, dependency verification, reproducible builds, and signing-key operations are distinct controls. Verify Android APK certificates and iOS signing/provisioning identities separately. A valid platform signature alone does not identify the official first install or prove a safe build.

## Verification

Rust-specific implementation rules are in [crates/AGENTS.md](crates/AGENTS.md).

Match validation cost to the boundary changed. Display-only UI, copy, layout and
design work uses the affected unit/widget/JVM tests plus analysis; it does not
require frame-by-frame capture, a full catalog, an independent re-review or hash
receipts by default. Changes to signing, custody, authentication or QR transport
run the native compile preflight and then the full host, iOS native and signing
UI gates once on the integrated source before they reach `develop`.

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
  - weakens an ownership check or a pool-policy refusal (statuses 27, 28
    and 29);
  - removes a QR or resource bound, or raises one without measured evidence;
  - leaves a secret buffer without zeroizing ownership on an exit path;
  - adds a migration, legacy-state or fallback path;
  - adds a dependency without a stated reason.
- Do not report items under "Not a vulnerability" in SECURITY.md unless the
  change makes them worse.
- Write review comments in English.
