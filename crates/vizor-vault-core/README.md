# Vizor Vault Core

`vizor-vault-core` provides account-bound Zcash transaction validation, review
and offline signing for Vizor Vault. Its Rust library name is `vizor_vault_core`.

The caller supplies the account context and transaction data. Applications
are responsible for key custody, displaying the review and obtaining approval.
The library does not sync a wallet, generate proofs or broadcast transactions.

The matching QR transport and message codecs are in
[`vizor-vault-protocol`](https://crates.io/crates/vizor-vault-protocol).
