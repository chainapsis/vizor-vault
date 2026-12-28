# Credential Protection Verification (Manual Device Matrix)

Automated Rust, JVM, and Flutter tests cannot prove OS-level screen-capture shielding, keyboard isolation, or hardware Keystore/Keychain behavior. Execute this manual observation matrix on physical Android and iOS devices before production release.

## Prerequisites

- Build from clean integrated source and pass `bash scripts/verify.sh host` plus platform lanes.
- Verify the [credential boundary](../docs/ARCHITECTURE.md#operation-scoped-credential-boundary) and [global privacy host](../docs/ARCHITECTURE.md#one-global-privacy-host).

## Physical-device observation matrix

| # | Flow | Required physical-device observation |
| --- | --- | --- |
| 1 | Launch & background privacy cover | Launch surface matches privacy cover (88pt tile, 20pt corners); app-switcher snapshot shows cover only, never secrets or review details. |
| 2 | PIN / password set, confirm, entry & reveal | Start from active `needCredential` step; submit once via `verify`/`commit` under [operation wire](../docs/ARCHITECTURE.md#exact-operation-wire). Stale tokens rejected; no per-key secret channel calls; revoke clears text/semantics. |
| 3 | Recovery-word display & backup quiz | Individual words only under active capture-shielded session; screenshot/recording immediately revokes display. |
| 4 | Biometric & shared attempt budget | Failed attempts persist across restarts and enforce lockout backoff across all sensitive actions. |
| 5 | Signing & QR presentation | Backgrounding/locking immediately drops active review and QR frames; release builds exclude all test custody and E2E actors. |

Report which layer was actually exercised; do not substitute simulator or unit-test passes for physical-device evidence (see [AGENTS.md](../AGENTS.md#verification)).
