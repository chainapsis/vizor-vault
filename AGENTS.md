# Vizor Vault

Offline Zcash signer (Android/iOS: Flutter, Kotlin/Swift, Rust) communicating with Vizor Wallet via QR only.

## Core invariants

- **Fail closed**: Treat host and QR payloads as untrusted; review from parsed transactions and verified ownership; sign the exact immutable request; never blind-sign.
- **Secrets**: Zeroize owned secret buffers on every exit; never route plaintext seeds through Dart/MethodChannel or leak UFVKs, addresses, memos, payloads, or signatures to logs/storage.
- **Bounds & custody**: Never raise resource bounds without measured device evidence; never auto-delete or suggest reinstalling a vault to repair custody; lock order is `Gate -> Viewing -> Session -> Draft`.
- **Policy**: Pre-release ([current-contract](docs/SECURITY.md#current-contract)), English Conventional Commits, never rebase/force-push a published review branch.

- **Private surfaces**: Never expose sensitive text through accessibility, screen readers, autofill, selection or clipboard. VoiceOver and TalkBack announce quiz option numbers only.
- **Capture**: Enforce Android FLAG_SECURE and the iOS secure-field shield app-wide. Cover unsafe capture and recording immediately and handle screenshot exposure even when OS blanking fails.
- **Bonsai**: Identify the exported own receive address only at index 0 during review. Treat later indices as unverified claims until signing proves them with `prove_own_keys`. Disclose every payment.

## Verification

Run `bash scripts/verify.sh host` as the everyday gate. Signing, custody, auth, and QR changes require native compile preflight plus host, iOS native, and signing-UI gates; report which layer was actually checked. Review severity follows [SECURITY.md](SECURITY.md) (Critical/High = P0, Moderate = P1).
