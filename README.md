# Vizor Offline Wallet PoC

A current-only, unreleased offline Zcash signing app for Android and iOS,
connected to the online Vizor wallet through QR codes. The interface is
**Vizor Vault**; Haze is the internal codename. The final product name remains
undecided. Rust crates and the Dart package use the `vault` technical namespace. Existing
custody and protocol identities are unchanged.

Repository: [chainapsis/vizor-offline-wallet-poc](https://github.com/chainapsis/vizor-offline-wallet-poc) (private).

## Current status

The repository contains a Rust transaction-review/signing core, bounded CBOR/UR
transport, a Flutter app and native Android/iOS custody and presentation
components. The online companion lives in a separate private repository.
Custody uses only current device-passcode version-3 records bound to one network;
the app has no compatibility or migration path for earlier protected-item formats.

Recorded host and Android/iOS software checkpoints cover ordinary signing and
basic wallet flows with synthetic custody and injected decoded camera input.
The historical core interface checkpoint `6870da697bb248009ca7c1bfc84e49a4cad3575e`
passed analysis, 502 Flutter tests and both ordinary/basic app lanes. These
results apply to their recorded revisions and substitutes, not every later
feature branch. Expanded signing flows retain separate acceptance criteria.

Mainnet account connection was human-confirmed using an iPhone 12 mini on
iOS 27.0.1 and a Samsung SM-A536N on Android 15. That does not establish Android
signer custody or complete signing, recovery, installation/update or
supported-device acceptance. Physical camera exchange, OS key-access
authentication, security/privacy closure and verified distribution retain
separate gates. This remains a software PoC, not a completed MVP claim.

## Documentation

- [Architecture and QR contract](docs/ARCHITECTURE.md): companion/signer responsibilities, validation boundaries, and proposed modules.
- [Security and key lifecycle](docs/SECURITY.md): trust assumptions, custody, backup, recovery, installation, and updates.
- [Post-MVP custody features](docs/DEFERRED_CUSTODY.md): ephemeral passphrase-wallet input and native ownership on the isolated feature branch, plus physical-dice mixing and native creation controls. Their software and physical acceptance remain separate from the MVP.
- [G1 reference contract](docs/G1_REFERENCE.md): pinned compatibility baseline, supported software profile, assurance matrix, transport, and native boundary.
- [G2 mobile contract](docs/G2_MOBILE.md): implemented native session, platform probes, review UI, build checks and remaining custody requirements.
- [QR transport](docs/QR_TRANSPORT.md): synthetic camera review, bounded native scan sessions and online-only QR display.
- [Private companion integration](docs/COMPANION_INTEGRATION.md): complete private source/history, direct development and paired-revision verification.
- [Product acceptance](docs/PRODUCT_ACCEPTANCE.md): per-platform custody, signing, UX, distribution and physical release requirements.
- [Product UX](docs/PRODUCT_UX.md): proposed whole-app functionality, screen flows, transaction review and standards boundaries.
- [Design contract](DESIGN.md): shared visual language, typography, themes and review hierarchy.
- [Clickable wireframes](design/wireframes/README.md): local, synthetic mobile interaction prototype using Vizor color roles.
- [AGENTS.md](AGENTS.md): instructions for agents working in this repository.
- [Agent build and verification workflows](docs/AGENT_WORKFLOWS.md): network selection, commands and validation boundaries.
