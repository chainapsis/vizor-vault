# Vizor Vault

Offline Zcash signer (Android/iOS: Flutter, Kotlin/Swift, Rust) communicating with Vizor Wallet via QR only.

## Core invariants

- **Fail closed**: Treat host and QR payloads as untrusted; review from parsed transactions and verified ownership; sign the exact immutable request; never blind-sign.
- **Secrets**: Zeroize owned secret buffers on every exit; never route plaintext seeds through Dart/MethodChannel or leak UFVKs, addresses, memos, payloads, or signatures to logs/storage.
- **Bounds & custody**: Never raise resource bounds without measured device evidence; never auto-delete or suggest reinstalling a vault to repair custody; lock order is `Gate -> Viewing -> Session -> Draft`.
- **Policy**: Pre-release ([current-contract](docs/SECURITY.md#current-contract)), UI invariants in [docs/DESIGN.md](docs/DESIGN.md), English Conventional Commits, never rebase/force-push a published review branch.

## Verification

Run `bash scripts/verify.sh host` as the everyday gate. Signing, custody, auth, and QR changes require native compile preflight plus host, iOS native, and signing-UI gates; report which layer was actually checked. Review severity follows [SECURITY.md](SECURITY.md) (Critical/High = P0, Moderate = P1).
