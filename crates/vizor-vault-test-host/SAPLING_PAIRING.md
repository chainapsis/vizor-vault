# Scoped Sapling Pairing Contract

Synthetic host contract for Sapling pairing tests in `crates/vizor-vault-test-host` (not part of production app builds).

## Producer and consumer boundary

- `vizor-vault-test-host` builds synthetic public-key Sapling PCZT requests and verifies Vault's signed responses and scoped Sapling proof-generation keys.
- Production `vizor-vault-core` and `vizor-vault-mobile` never depend on `vizor-vault-test-host` (enforced by `scripts/check-signer-boundary.py` and `scripts/check-mobile-boundary.py`).

## Wallet reproduction and recovery

- Rehearsal and reproduction use only public synthetic vectors; never use real recovery phrases or seeds.
- Any persisted recovery record for Sapling pairing must stay independent of the untrusted online host and be verified before product adoption.
- Executable coverage lives in `cargo test --locked -p vizor-vault-test-host` and `crates/vizor-vault-mobile/tests/`.
