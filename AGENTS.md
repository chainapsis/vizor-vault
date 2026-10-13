# Vizor Offline Wallet PoC agent instructions

## Project and scope

- Seal is a tentative working title, not a confirmed product name. `vizor-offline` is a proposed neutral development label; the signet-ring concept is confirmed. Do not infer naming approval from the concept. Existing `seal-*`, `seal_*`, package/bundle/channel identifiers and frozen fixture/schema strings remain technical PoC identifiers. A naming discussion or prose correction does not authorize changing those identifiers or G1 vectors.

- This project is a separate offline Zcash signer. Vizor is the online companion. Product communication uses QR only.
- Flutter is the confirmed shared app framework. Android and iOS are product targets. Android-first validation is a sequencing proposal, not an Android-only product scope.
- Optimize security and privacy for each platform. Keystone is a reference for interoperability, transaction review, and QR reliability, not a blueprint for smartphone custody, authentication, privacy controls, or distribution.
- Read `README.md`, `docs/ARCHITECTURE.md`, and the relevant security section before changing code. Local goal/review notes may exist but are ignored and must not be assumed present in a fresh checkout. Product decisions, proposed defaults, and verified capabilities are different states.
- The repository contains Rust core/protocol/host components, storage-aware Flutter/native vault setup, protected account QR reveal, a real-vault scan/review route and a separate synthetic review prototype. Shared-app transaction approval/signing and companion import remain unconnected. The real-vault route has controller/widget evidence and isolated Android/iOS app lanes with test-only synthetic custody and injected decoded UR frames. The iOS app lane retains the actual camera authorization API; Android pre-grants permission. Camera acquisition/pixel decoding and OS key-access authentication remain unverified. Reverify the relevant tests before reporting conformance. Software results do not establish hardware-backed custody, physical device support, reproducible release builds, or a completed audit. Read `docs/G2_MOBILE.md` and `docs/QR_TRANSPORT.md` before changing the app/native or QR boundary.
- A discussion, review, or agreed concept does not authorize implementation. The bootstrap delivery includes repository initialization, goal definition, the private `chainapsis/vizor-offline-wallet-poc` repository, and the user-requested initial documentation commit and push. Later Rust/mobile/QR implementation milestones were explicitly requested. Follow the active authorized milestone; do not infer physical-device installation or a new implementation goal from historical bootstrap scope.
- Do not start a goal merely because a goal prompt exists. Use the runtime goal tool only when the user requests goal execution.
- Communicate in Korean. All repository documentation, code, symbols, and commit messages use English.
- Commit messages and code comments, including doc comments, must describe the concrete change, behavior, or rationale. Do not include internal goal labels such as G1, G2, or G2.1.
- Version only product and technical specifications under `docs/`; add new specifications to the explicit `.gitignore` allowlist. Goals, execution plans, review reports, and research notes stay local. Versioned documents must not link to ignored local notes or depend on them for their meaning.

## Ownership and delivery

- Work in `/Users/rowan/keplr-workspace/vizor-offline-wallet-poc`. The GitHub remote is `chainapsis/vizor-offline-wallet-poc`; the final product name is undecided. Do not use `.omx/` for persistence.
- `/Users/rowan/keplr-workspace/vizor-wallet` is a separate repository. It is read-only unless an implementation goal explicitly includes Vizor integration.
- Never modify, commit to, reset, merge into, fast-forward, or push Vizor's local or remote `main`. Any authorized integration uses a separate `rowan/` branch/worktree and preserves unrelated work.
- Keep Vizor-side integration changes local by default. Never push those changes to a public repository or remote branch, or expose them through a public PR or publicly shared patch/artifact. A feature branch or draft PR in a public repository is still public. Private remote delivery requires explicit user authorization and verification of the destination visibility; do not change repository visibility or access settings.
- Read `docs/COMPANION_INTEGRATION.md` before authorized Vizor integration. The durable source is a patch series with paired-revision manifest in this private PoC; the assembled Vizor uses a standalone local checkout with no network remote. The materializer exists, but no pairing manifest, patch series, integration runner or assembled checkout exists yet. Do not infer permission to create a private mirror or to modify Vizor main.
- Read `docs/PRODUCT_ACCEPTANCE.md` before making supported-device or product-readiness claims. Keep implementation sequencing in ignored local plans; a planning request does not start the next implementation goal.
- The Vizor-main prohibition applies to `vizor-wallet`, not this PoC. For this repository, `main` is the integration branch for completed, verified milestones. Preserve in-progress work on a `rowan/` branch; commit/push still follows the agreed delivery scope.
- Use `rowan/` for new branches by default. Commit, push, remote repository creation, publishing, installation, deployment, or actual funds are performed only when the agreed delivery includes them.
- Never place real recovery phrases, seeds, spending keys, personal UFVKs, Android production signing keys, iOS distribution private keys, or real-device provisioning assets in this repository or tool output. Fixtures use clearly marked synthetic keys with no real funds.
- Do not write persistent agent memory unless the user explicitly requests it.
- Delegate independent review lanes when useful. Keep changes to shared files under one owner. Review findings are input; the primary agent verifies and owns the final result.

## Signer boundaries

- Treat the online host and every QR payload as untrusted. Derive the review model from the parsed transaction and verified ownership, never from a host-supplied summary.
- Show and sign the same immutable request. Validate input ownership, output commitments, change ownership, amount, fee, network, account, and supported transaction policy before approval.
- Never expose a generic blind-sign/hash-sign escape hatch. An unsupported transaction must fail closed.
- Use a distinct signer/vendor identity for this project. Reuse compatible public PCZT, CBOR, and UR standards; define a versioned extension only where their semantics are insufficient. Standard message types are not device identities. Do not impersonate Keystone.
- Bind a response to its request and verify signatures against the host's original PCZT. Request IDs/checksums alone do not authenticate a transaction or a peer.
- Bound QR reassembly, decoded bytes, actions, allocation, and parsing time. Derive caps from fixtures and measured device limits; do not invent compatibility claims.
- No wallet sync, RPC, proof generation, finalization, or broadcast in the offline signer app. No telemetry, remote crash upload, WebView, deep-link import, share/clipboard export, Bluetooth, NFC, or runtime USB transport in the proposed MVP.
- Do not add legacy protocol compatibility or fallback to unshipped surfaces. Preserve deployed contracts only when there is evidence of actual deployment.

## Key custody and release

- Follow the common protection floor and prioritized platform choices in `docs/SECURITY.md`. Android prefers measured StrongBox and evaluates TEE as a distinct profile; software or unverifiable protection is unsupported. iOS prefers device-only Keychain with authentication on item access; additional Secure Enclave wrapping needs evidence of a concrete benefit. These are design proposals pending device tests, not interchangeable assurances or hardware Zcash signing.
- Seed/key material may exist in native memory during authorized signing. Minimize copies and lifetime; zeroize owned buffers. Do not promise perfect deletion against a compromised OS.
- Keep secrets out of Dart state, logs, exceptions, analytics, crash reports, clipboard, snapshots, fixtures, cloud backups, and device transfer. Validate Android backup exclusions and iOS Keychain/backup/migration behavior separately. Dedicated recovery-word UI must be included in the secret-handling review.
- Treat UFVKs, addresses, memos, PCZT/QR payloads, signatures, and correlatable session hashes as private wallet data. Do not put them in production logs, diagnostics, uploads, or unneeded persistent state. Account export requires an explicit viewing-key reveal action.
- Kotlin/native on Android passes secret bytes through JNI/direct native ABI to Rust. Swift/native on iOS uses a direct C ABI. Do not route plaintext seeds through MethodChannel, Dart strings/typed lists, or Dart FRB serialization. Dart receives opaque handles and non-secret review/results only. Both bridges must address the same native request/session owner.
- Bind user authentication to each seed access/decryption operation using the selected platform access controls. A custom app PIN is not a substitute for verified native key-access enforcement. Validate Android and iOS authentication/reuse/invalidation behavior separately.
- Recover invalidated/missing keys from the recovery phrase on an offline signer. Do not suggest reinstalling or deleting the vault as an automatic repair.
- The release APK must omit network and Bluetooth permissions. Inspect the final merged manifest/binary; source manifests alone are insufficient evidence. iOS has no equivalent general INTERNET permission switch; inspect dependencies, entitlements, binaries, and runtime network behavior separately.
- App network permissions do not prove device air gap. Device radio state and OS integrity are separate operating assumptions.
- QR-only applies to product data exchanged between Vizor and the offline signer. Compare verified distribution lanes separately for Android and iOS before fixing one. Android removable-media APK installation is a candidate; iOS provisioning, launch verification, expiration, and update continuity need separate evidence. Never silently reconnect a seed-bearing device. Do not add ADB, a network updater, or package-over-QR without revisiting the distribution contract.
- Platform artifact authenticity, pinned release identity, dependency verification, reproducible builds, and signing-key operations are distinct controls. Verify Android APK certificates and iOS signing/provisioning identities separately. A valid platform signature alone does not identify the official first install or prove a safe build.

## Verification and commands

- G1 Rust validation commands are `cargo test --locked -p seal-protocol`, `cargo test --locked -p seal-core`, and `cargo test --locked -p seal-test-host`. Run formatting and Clippy for changed crates. Command availability does not establish a passing result.
- Run `python3 scripts/check-signer-boundary.py` for the independently selected signer graph, `python3 scripts/inspect-dependency-pins.py` for dependency pins, and `python3 scripts/check-clean-source.py` for a source-only rebuild in a separate target directory. Audit the source boundary in addition to the graph. `bash scripts/verify-g2.sh host|android|ios` runs the separate G2.1 lanes; `all` runs them sequentially. `seal-mobile` must never enable `test-authorization`. `bash scripts/verify-qr.sh host|android|ios|ios-tests` adds the camera review/QR raster checks; the host raster decoder requires macOS Vision.
- Use `fvm flutter`, never bare `flutter`. Flutter 3.47.2 and Rust 1.95.0 are pinned. Do not copy Vizor-specific form-factor defines into this project unless it actually implements that build contract.
- Rust changes require focused tests plus formatting/static checks for the affected crate. Use authoritative upstream APIs and pin the exact Zcash/PCZT dependency revisions.
- Host/simulator tests cannot prove hardware-backed custody, OS authentication, camera QR usability, update preservation, or an offline physical-device flow. Mark those as unverified until measured on a supported device for each platform.
- Device interaction has one owner. Use release builds for physical acceptance and `devicectl` for agreed iOS installation; it does not apply to Android. Installation requires an agreed test device and delivery scope. Do not enable debugging, reset a device, or interrupt a running user app without authorization.
- Report validation by layer: core, transport, Android build/device/distribution, iOS build/device/distribution, and Vizor integration. A pass in one layer or platform must not become an overall readiness claim.
- Before committing, inspect `git status --short` and staged diff. PR titles must not include `[codex]`, `[desktop]`, or `[mobile]`. Set an assignee to the user's account only when an issue/PR workflow is requested and the identity is known.
