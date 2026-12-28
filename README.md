# Vizor Vault

Vizor Vault is an offline Zcash signer for Android and iOS. It keeps the
recovery phrase and spending keys on a phone that stays offline and signs
transactions that the Vizor wallet app prepares. The two apps exchange data
only through QR codes: Vizor builds, proves and broadcasts transactions, and
Vault reviews and signs them.

See the [current contract and release status](docs/SECURITY.md#current-contract).

## Documentation

- [Rust crate releases](.github/CRATE_RELEASE.md) for the protocol and signer libraries.
- [Vault simulator](crates/vizor-vault-simulator/README.md) for cross-repository tests.
- [Security policy](SECURITY.md): reporting, threat model and severity.
- [Architecture](docs/ARCHITECTURE.md): responsibilities of Vault and Vizor,
  validation boundaries and modules, including [Bonsai signing in vizor-vault-core](crates/vizor-vault-core/src/bonsai/mod.rs).
- [Security baseline](docs/SECURITY.md): trust assumptions, custody, backup,
  recovery, installation and updates.
- [QR transport](docs/QR_TRANSPORT.md): scan sessions, bounds and QR display.
- [Localization glossary](docs/GLOSSARY.md) for English, Korean and Simplified Chinese terminology.
- [Wallet feature parity](docs/WALLET_PARITY.md): which Vizor Wallet features
  work for Vault accounts and the planned work for the rest.
- [Agent instructions](AGENTS.md): rules for agents and reviewers working in
  this repository.
