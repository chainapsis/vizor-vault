# Vizor Vault agent instructions

Offline Zcash signer for Android and iOS (Flutter, Kotlin/Swift, Rust). Exchanges data with Vizor Wallet via QR only. Run `bash scripts/verify.sh host` as the everyday gate.

## Irreducible judgment

- **Untrusted inputs, fail closed**: Treat host and every QR payload as untrusted. Review from parsed transactions and verified ownership; sign the exact immutable request. Never add a blind-sign or hash-sign escape hatch.
- **Resource bounds**: Never raise or remove a QR/resource bound without measured device evidence.
- **Secret lifetime**: Minimize secret copies; zeroize every owned secret buffer on every exit (check the actual owner's cleanup, not just reference disposal). Keep UFVKs, addresses, memos, PCZT/QR payloads, signatures and request hashes out of logs, errors and unneeded storage.
- **Secret transport**: Kotlin uses JNI/direct native ABI to Rust; Swift uses a direct C ABI. Never route plaintext seeds through MethodChannel, Dart strings/typed lists, or Dart FRB serialization. Only the bounded [credential-entry](docs/SECURITY.md#flutter-credential-entry), [recovery-word input](docs/SECURITY.md#flutter-recovery-word-entry), [recovery-word display](docs/SECURITY.md#flutter-recovery-word-display), and [extra-word entry](docs/SECURITY.md#flutter-extra-word-entry) exceptions may cross into transient Flutter UI.
- **No destructive auto-repair**: Never suggest reinstalling or deleting a vault to repair missing or invalidated custody; use recovery on a prepared offline signer.
- **Contract discipline**: Preserve [current-contract](docs/SECURITY.md#current-contract). Explain any reduction in assurance or scope expansion before changing a contract. Keystone informs interoperability and QR reliability, not smartphone custody or auth.
- **Scope**: Keep repo docs to concise contracts; plans and reports stay local. Commits use English Conventional Commits without internal labels.

## Boundary references

- Custody, auth & privacy: [docs/SECURITY.md](docs/SECURITY.md)
- Boundaries & coordination: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
- QR transport: [docs/QR_TRANSPORT.md](docs/QR_TRANSPORT.md) · Wire format: [PROTOCOL.md](crates/vault-protocol/PROTOCOL.md)
- Shared design tokens & components: [DESIGN.md](DESIGN.md) · Rust rules: [crates/AGENTS.md](crates/AGENTS.md)

## Verification

Match cost to the changed boundary. Signing, custody, auth and QR changes run native compile preflight and the full host, iOS native and eight-case signing UI gates on integrated source before `develop`. A missing, skipped or unbuilt target is not a pass. Preserve and classify the first runtime failure before retrying.

## Delivery & review

- After publishing a branch for review, never rebase, amend or force-push without explicit owner request; merge `develop` instead.
- Severity follows [SECURITY.md](SECURITY.md) (Critical/High = P0, Moderate = P1). Also P1 without exploit: weakened auth/budget/ownership/pool-policy (statuses 27–29) checks, unmeasured bound increases, non-zeroizing secret exits, current-contract violations, or unjustified dependencies.
- Skip "Not a vulnerability" items in [SECURITY.md](SECURITY.md) unless worsened. Answer and resolve every review thread in English before requesting `@codex review`.
