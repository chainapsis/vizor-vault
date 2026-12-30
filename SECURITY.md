# Security Policy

Report suspected security vulnerabilities privately to [support@vizor.cash](mailto:support@vizor.cash) with `[security]` in the subject line, including the commit, synthetic reproduction steps, and expected impact. Never send real recovery phrases, seeds, or keys. Security fixes target `develop` ([current contract](docs/SECURITY.md#current-contract)).

## Threat model

Vault trusts the mobile OS, boot chain, OS CSPRNG, its own code/review UI, and initial install path. Vault does not trust Vizor Wallet, the online host, any scanned QR code, or a physical holder lacking the vault credential.

## Severity

- **Critical (P0)**: Disclosure of the 24-word secret passphrase, a BIP39 passphrase, a seed or a spending key outside its authorized boundary, or signing a transaction different from the approved one. See the [Flutter exceptions](docs/SECURITY.md#flutter-credential-entry).
- **High (P0)**: Bypassing credential, biometric policy, attempt-budget or Testnet authorization checks, mandatory [pool refusals](crates/vizor-vault-protocol/PROTOCOL.md#pool-policy) (27–29), post-quantum ownership proof before signing, index-0 receive export or disclosure of each external recipient. Also includes non-QR wallet exchange or test custody reachable in release builds.
- **Moderate (P1)**: Unauthorized disclosure of private wallet data (UFVKs, addresses including the prepared post-quantum address, memos, PCZTs or signatures), or release of Sapling proof-generation keys outside an approved signing response.
- **Low**: Crafted QR DoS/crash without disclosure.
- **Not a vulnerability**: Compromised OS/keyboard/accessibility service, unlocked-phone access within unauthenticated UI, non-hardware-trusted display, copies inside OS/third-party deps, post-hoc iOS screenshot notice, Airplane Mode non-proof, or deliberate QR display.

Full security baseline: [docs/SECURITY.md](docs/SECURITY.md).
