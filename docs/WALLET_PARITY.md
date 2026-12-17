# Vizor Wallet feature parity for Vault accounts

This page tracks which Vizor Wallet features work when the account is a Vizor
Vault account, compared with software, Keystone and Ledger accounts. The
transaction shapes that Vault itself reviews or refuses are owned by the
[support matrix](../fixtures/support-matrix/v1.json); this page tracks Wallet
features and the work that connects them to Vault. Update a row in the PR that
changes it.

Baseline: Wallet PR #92 branch (`rowan/wallet-base-1427-20261215`) and the
parity integration branches `rowan/wallet-vault-parity-1217` (Wallet) and
`rowan/vault-wallet-parity-1217` (Vault), as of 2026-12-17.

Status: **works**, **in progress** (open PR), **planned**, **on hold** (product
decision), **unknown** (not verified). Keystone and Ledger columns come from a
code survey, not from runs on devices.

| # | Feature | Software | Keystone | Ledger | Vault now | Vault plan | Notes |
|---|---|---|---|---|---|---|---|
| 1 | Shielded send (Orchard/Ironwood to UA, transparent, TEX) | works | works | works | works | — | Wallet #92 |
| 2 | Quantum-Safe balance to transparent or Quantum-Safe address | works | works | Testnet | works | — | Wallet #92 |
| 3 | Donation | works | works | works | in progress | PR1 | Wallet #122 |
| 4 | Sapling-funded send | works | works | unknown | in progress | PR2 | Wallet pads Sapling bundles with owned zero-value change; Vault keeps the owned-padding rule |
| 5 | Swap/Pay (ZEC spend) | works | works | works | planned | PR2 | Port routing from `rowan/companion-swap-pay-vault` |
| 6 | Gift Card, single | works | works | works | planned | PR2 | |
| 7 | Gift Card batch | works | works | works | planned | PR2 | Needs a Vault batch limit in Wallet Rust |
| 8 | Transparent shielding | works | works | works | planned | PR3 | Support-matrix rows ready |
| 9 | Quantum-Safe deposit (transparent to own Quantum-Safe) | works | works | Testnet | planned | PR3 | Vault already reviews it; Wallet funding source must change |
| 10 | Quantum-Safe withdraw (to own shielded or transparent) | works | works | Testnet | planned | PR3 | Wallet must send key origin and derivation path metadata |
| 11 | Shielded balance to Quantum-Safe address | works | works | Testnet | in progress | Feature 7 | Vault side merged (#709); Wallet side planned |
| 12 | Transparent balance to another wallet's Quantum-Safe address | works | works | unknown | in progress | PR3 | Vault reviews it as a payment and signs it (#712); Wallet refuses transparent funding for a Vault account |
| 13 | Ironwood migration, immediate | works | works | immediate only | planned | PR4 | Vault admits the migration shapes on the current round path |
| 14 | Ironwood migration, private | works | works | not supported | on hold | — | Product decision: not supported for Vault |
| 15 | Voting | works | works | works | planned | PR5 | Support-matrix rows ready |
| 16 | Quantum-Safe balance to TEX (Bonsai to TEX) | not supported | not supported | not supported | planned | PR6 | Vault reviews it since #677; no signer has a Wallet flow yet |
| 17 | Shielded memo | works | works | unknown | works | — | Vault display not checked on a device |
| 18 | Receive (UA, transparent, Quantum-Safe) | works | works | works | works | — | Rescan the account QR if Quantum-Safe keys run out |
| 19 | Viewing key export | works | works | works | partial | keep | Sapling excluded: its full DFVK carries proving authority |
| 20 | Wallet link export | works | works | works | not supported | on hold | Product decision |
| 21 | Multiple accounts | works | unknown | unknown | account index 0 only | on hold | Product decision |
| 22 | Quantum-Safe balance to another wallet's Ironwood UA | works | works | works | in progress | Wallet integration | Vault reviews and signs the payment. Wallet still blocks this destination for Vault accounts. |

## Support-matrix coverage

Every ordinary funding and recipient pair has a support-matrix row. Batch members
follow their ordinary rows and are not sampled separately.

## Not covered

No row has been verified end to end with both apps on devices. Ledger's Sapling,
TEX and memo support and multi-account support on Keystone and Ledger were not
checked.
