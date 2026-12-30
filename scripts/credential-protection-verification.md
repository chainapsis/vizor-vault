# Credential Protection Verification (Manual Device Matrix)

Automated Rust, JVM, and Flutter tests cannot prove OS-level screen-capture shielding, keyboard isolation, or hardware Keystore/Keychain behavior. Execute this manual observation matrix on physical Android and iOS devices before production release.

## Prerequisites

- Build from clean integrated source and pass `bash scripts/verify.sh host` plus platform lanes.
- Verify the [credential boundary](../docs/ARCHITECTURE.md#operation-scoped-credential-boundary) and [global privacy host](../docs/ARCHITECTURE.md#one-global-privacy-host).

## Physical-device observation matrix

| # | Flow | Required physical-device observation |
| --- | --- | --- |
| 1 | Launch and background cover | Check the centered mark and cover tile (88 pt on iOS or 88 dp on Android, 20-unit corners). Check the Android system splash separately. App-switcher snapshots must conceal secrets and review details. |
| 2 | PIN / password set, confirm, entry & reveal | Start from active `needCredential` step; submit once via `verify`/`commit` under [operation wire](../docs/ARCHITECTURE.md#exact-operation-wire). Stale tokens rejected; no per-key secret channel calls; revoke clears text/semantics. |
| 3 | Recovery-word display and backup quiz | Check display under a live shielded session and revocation on detected capture. Verify iOS screenshot handling after capture. |
| 4 | Biometrics and attempt budget | Check the enrolled factor for unlock and removal and the signing policy for approval. Verify that the shared credential backoff survives restart. |
| 5 | Signing and QR presentation | Check concealment on background, [eligible display retention](../docs/QR_TRANSPORT.md#qr-presentation-lifetime) before auto-lock and revocation on lock. Verify that release builds exclude test custody and E2E actors. |

Report which layer was actually exercised; do not substitute simulator or unit-test passes for physical-device evidence (see [AGENTS.md](../AGENTS.md#verification)).
