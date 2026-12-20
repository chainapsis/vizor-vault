# QR Transport Contract

Normative QR scan, presentation, and resource-bound invariants. Implementation and capacity models live in `crates/vault-protocol`, `crates/vault-mobile`, `app/android`, `app/ios`, and `scripts/signing_capacity/`.

## Accepted request intake

Camera scan feeds UR parts directly into native Rust reassembly. Non-canonical, oversized, or cross-session fragments fail closed without leaking payload contents to Dart.

## Native scan presentation handoff

Native scan controllers hand off only verified opaque handles and structured review DTOs to Flutter; raw QR bytes never cross into retained Dart state.

## QR presentation lifetime

Presented QR codes (account export and signed responses) are bound to the active session epoch and cleared immediately on lock, background, wallet switch, or cancellation.

## Plain receive-address scan

Scanning a plain receive address performs read-only ownership verification against the active viewing context and never opens a signing session.

## Bounds

All UR part counts, fragment sizes, PCZT payload limits, and compact-view bounds are defined in `crates/vault-protocol` and `crates/vault-core/src/spend/shape.rs`. Never raise or remove a bound without measured device evidence.

### Wallet request send profiles

Wallet request profiles and capacity envelopes are validated by `cargo test --locked -p vault-test-host --test round_capacity` and `scripts/signing_capacity/test_capacity.py`.

## Native signed-response QR conversion

Signed responses are encoded into bounded animated UR frames in native/Rust using the response schedule metadata verified by `scripts/check-mobile-abi.py` and the signing-UI gate.
