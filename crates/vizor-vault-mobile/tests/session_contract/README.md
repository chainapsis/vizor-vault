# Session Lifecycle Contract

Exercises `cases.json` through [the integration adapter](../session_contract.rs) against production Rust session, auto-lock, privacy-cover, and private-work registry owners (`cargo test -p vizor-vault-mobile --test session_contract`). Three cases are ignored because the public ABI cannot hold an authorization claim during the drain. [Crate-private tests](../../src/viewing_api/session/tests.rs) exercise that boundary. See [docs/SECURITY.md](../../../../docs/SECURITY.md).
