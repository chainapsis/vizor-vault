# Session Lifecycle Contract

Exercises `cases.json` through `../session_contract.rs` against production Rust session, auto-lock, privacy-cover, and private-work registry owners (`cargo test -p vizor-vault-mobile --test session_contract`). Ignored cases require a held-authorization public ABI seam and are covered by crate-private tests in `src/viewing_api/session/tests.rs`. See [docs/SECURITY.md](../../../../docs/SECURITY.md).
