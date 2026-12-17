# Vizor Vault agent instructions

Vizor Vault is an offline Zcash signer for Android and iOS (iPhone), using
Flutter, Kotlin/Swift and Rust. It exchanges product data with Vizor Wallet
through QR only. Run `bash scripts/verify.sh host` as the everyday gate.

## Judgment and invariants

- Treat the host and every QR payload as untrusted. Build reviews from parsed
  transactions and verified ownership, and sign the same immutable request.
  Unsupported input fails closed; no blind-sign/hash-sign escape hatch.
- Preserve QR/resource bounds. Do not raise or remove one without measured
  device evidence.
- Preserve the [current-contract policy](docs/SECURITY.md#current-contract)
  and distinguish it from deployed compatibility requirements.
- Minimize secret copies and lifetime; zeroize every owned secret buffer on
  every exit. Check the actual owner's cleanup, not just reference disposal.
- UFVKs, addresses, memos, PCZT/QR payloads, signatures and request hashes are
  private wallet data; keep them out of logs, errors and unneeded storage.
- QR is the only product channel: no sync, RPC, proof generation, broadcast,
  telemetry, remote crash upload, WebView, deep-link import, share/clipboard
  export, Bluetooth, NFC or runtime USB transport.
- Never commit real recovery phrases, seeds, keys or signing/provisioning assets.
  Fixtures use explicitly public synthetic inputs.
- Technical defaults are proposals. Explain any reduction in assurance or
  expansion of supported scope before changing a contract. Keystone informs
  interoperability, review and QR reliability, not smartphone custody,
  authentication, privacy or distribution.
- Do not suggest reinstalling or deleting a vault as automatic repair for
  missing or invalidated custody. Use the recovery process on a prepared
  offline signer.
- State each documented rule once and link its owner. Keep repository text
  to agent entry points and technical contracts; plans, reports and research
  stay local. Repository text and commits are English without internal
  goal/milestone labels.
- Update DESIGN.md with shared token/component changes. Screen-specific
  behavior belongs in code and tests.

## Read before changing a boundary

- Put new responsibilities in separate files by [ownership boundary](docs/ARCHITECTURE.md#file-size-and-ownership).
  When changing a large file, explain in review why additions belong to its
  existing owner or which subsystem was extracted.
- Custody, authentication and private wallet data: matching sections of
  [docs/SECURITY.md](docs/SECURITY.md).
- QR transport/lifetimes: [docs/QR_TRANSPORT.md](docs/QR_TRANSPORT.md);
  wire format: [PROTOCOL.md](crates/vault-protocol/PROTOCOL.md).
- Shared design tokens, components and motion: [DESIGN.md](DESIGN.md).
- Rust: [crates/AGENTS.md](crates/AGENTS.md).
- Evidence and acceptance: [security evidence policy](docs/SECURITY.md#threat-model-and-evidence).
  Report which layer was actually checked.

## Secret transport

- Keep secrets out of retained Dart state, logs, exceptions, analytics, crash reports, clipboard, snapshots, fixtures, cloud backups, and device transfer. Only the bounded [credential-entry](docs/SECURITY.md#flutter-credential-entry), [recovery-word input](docs/SECURITY.md#flutter-recovery-word-entry), [recovery-word display and backup quiz](docs/SECURITY.md#flutter-recovery-word-display), and [extra-word entry](docs/SECURITY.md#flutter-extra-word-entry) exceptions may cross into transient Flutter UI. Validate Android backup exclusions and iOS Keychain/backup/migration behavior separately.

- Kotlin/native on Android passes secret bytes through JNI/direct native ABI to Rust. Swift/native on iOS uses a direct C ABI. Do not route plaintext seeds through MethodChannel, Dart strings/typed lists, or Dart FRB serialization. Outside those explicit exceptions, Dart receives opaque handles and non-secret review/results only. Both bridges must address the same native request/session owner.

## Verification

Match cost to the changed boundary. UI/copy/layout changes use affected
Flutter/JVM tests and analysis. Signing, custody, authentication and QR changes
run native compile preflight and the full host, iOS native and eight-case signing
UI gates once on integrated source before develop. A missing, skipped or unbuilt
target is not a pass. Preserve and classify the first runtime failure before
retrying. When copy, steps or routes change, update affected expectations in
app/test, native unit/UI tests and scripts in the same change.
Documentation-only work uses link, scope and diff checks. Link to a file and
name its symbol or section. `python3 scripts/check-doc-links.py` rejects links
to line numbers in tracked Markdown.

## Delivery

Use a feature branch; commit/push/publish/install/deploy only within the agreed
delivery. PR titles use type(scope): subject. UI PRs include design, before and
after captures for each changed screen; capture records stay on their capture
branches, outside develop.

- After publishing a branch for review, do not rebase, amend or force-push it without the owner's explicit request. Catch up by merging `develop` into the feature branch.

## Code Review Rules

- Use the threat model/severity policy in [SECURITY.md](SECURITY.md):
  Critical/High are P0 and Moderate is P1.
- Also P1 without a shown exploit: weakened credential, biometric, shared
  attempt-budget, read-grant, at-rest protection, ownership or
  [pool-policy](crates/vault-protocol/PROTOCOL.md#pool-policy) checks
  (statuses 27–29); removed/unmeasured-raised bounds; a secret buffer without
  zeroizing ownership on an exit; violation of the current-contract policy;
  a dependency without a stated reason.
- Skip “Not a vulnerability” items in SECURITY.md unless the change worsens them.
- Write review comments in English. Answer and resolve every thread, then
  request `@codex review`. An introduced P1 blocks merge; route pre-existing
  findings to their owner before fixing them.
