# Vizor Vault

Offline Zcash signer (Android/iOS: Flutter, Kotlin/Swift, Rust) communicating with Vizor Wallet via QR only.

## Core invariants

- **Fail closed**: Treat host and QR payloads as untrusted. Derive review from parsed transactions, distinguish claimed post-quantum ownership, and verify those claims against the unlocked seed after approval and before signing any member. Sign only the exact approved request.
- **Secrets**: Zeroize owned mutable secret buffers on every exit. Keep seeds and spending keys out of Dart and platform channels. Follow the [transient Flutter boundaries](docs/SECURITY.md#flutter-credential-entry) and keep private wallet data out of logs and unauthorized storage.
- **Bounds & custody**: Never raise resource bounds without measured device evidence; never auto-delete or suggest reinstalling a vault to repair custody; lock order is `Gate -> Viewing -> Session -> Draft`.
- **Policy**: Pre-release ([current-contract](docs/SECURITY.md#current-contract)), UI invariants in [docs/DESIGN.md](docs/DESIGN.md), English Conventional Commits, never rebase/force-push a published review branch.

## Verification

Run `bash scripts/verify.sh host` as the everyday gate. Signing, custody, auth, and QR changes require native compile preflight plus host, iOS native, and signing-UI gates; report which layer was actually checked. Review severity follows [SECURITY.md](SECURITY.md) (Critical/High = P0, Moderate = P1).
