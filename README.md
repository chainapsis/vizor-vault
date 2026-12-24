# Vizor Vault

Vizor Vault is an offline Zcash signer for Android and iOS. It keeps the
recovery phrase and spending keys on a phone that stays offline and signs
transactions that the Vizor wallet app prepares. The two apps exchange data
only through QR codes: Vizor builds, proves and broadcasts transactions, and
Vault reviews and signs them.

See the [current contract and release status](docs/SECURITY.md#current-contract).

## Documentation

- [Integration guide](book/src/introduction.md): connect another wallet to Vault,
  with a tested example. Run `mdbook serve book` with mdBook 0.5 and Python 3.
  The HTML site in `book/book/html` includes per-chapter Markdown,
  `llms.txt` and `llms-full.txt` with expanded code samples.
- [Vault simulator](crates/vault-simulator/README.md) for cross-repository tests.
- [Security policy](SECURITY.md): reporting, threat model and severity.
- [Architecture](docs/ARCHITECTURE.md): responsibilities of Vault and Vizor,
  validation boundaries and modules, including [Bonsai signing in vault-core](crates/vault-core/src/bonsai/mod.rs).
- [Security baseline](docs/SECURITY.md): trust assumptions, custody, backup,
  recovery, installation and updates.
- [QR transport](docs/QR_TRANSPORT.md): scan sessions, bounds and QR display.
- [Wallet feature parity](docs/WALLET_PARITY.md): which Vizor Wallet features
  work for Vault accounts and the planned work for the rest.
- [Agent instructions](AGENTS.md): rules for agents and reviewers working in
  this repository.
