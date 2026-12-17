# Vizor Vault

Vizor Vault is an offline Zcash signer for Android and iOS. It keeps the
recovery phrase and spending keys on a phone that stays offline and signs
transactions that the Vizor wallet app prepares. The two apps exchange data
only through QR codes: Vizor builds, proves and broadcasts transactions, and
Vault reviews and signs them.

See the [current contract and release status](docs/SECURITY.md#current-contract).

## Documentation

- [Security policy](SECURITY.md): reporting, threat model and severity.
- [Architecture](docs/ARCHITECTURE.md): responsibilities of Vault and Vizor,
  validation boundaries and modules, including [post-quantum signing in vault-core](crates/vault-core/src/pq/mod.rs).
- [Security baseline](docs/SECURITY.md): trust assumptions, custody, backup,
  recovery, installation and updates.
- [QR transport](docs/QR_TRANSPORT.md): scan sessions, bounds and QR display.
- [Agent instructions](AGENTS.md): rules for agents and reviewers working in
  this repository.
