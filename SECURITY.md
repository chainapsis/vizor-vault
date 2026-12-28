# Security Policy

Report suspected security vulnerabilities privately to [support@vizor.cash](mailto:support@vizor.cash) with `[security]` in the subject line, including the commit, synthetic reproduction steps, and expected impact. Never send real recovery phrases, seeds, or keys. Security fixes target `develop` ([current contract](docs/SECURITY.md#current-contract)).

## Threat model

Vault trusts the mobile OS, boot chain, OS CSPRNG, its own code/review UI, and initial install path. Vault does not trust Vizor Wallet, the online host, any scanned QR code, or a physical holder lacking the vault credential.

## Severity

- **Critical (P0)**: Secret disclosure (phrase/seed/spending key) outside native custody and bounded [Flutter exceptions](docs/SECURITY.md#flutter-credential-entry); signing a transaction different from the reviewed and approved one.
- **High (P0)**: Bypassing credential/biometric/attempt-budget checks, Testnet authorization, or mandatory refusals (pool policy statuses 27–29, PQ ownership / ZIP-333 index-0 receive-export / `prove_own_keys` rules, or full review disclosure of every external recipient); any non-QR channel; test custody reachable in release builds.
- **Moderate (P1)**: Disclosure of private wallet data (UFVKs, addresses, memos, PCZTs, signatures, precomputed Quantum-Safe receive address) or Sapling proof-generation keys outside an approved signing response.
- **Low**: Crafted QR DoS/crash without disclosure.
- **Not a vulnerability**: Compromised OS/keyboard/accessibility service, unlocked-phone access within unauthenticated UI, non-hardware-trusted display, copies inside OS/third-party deps, post-hoc iOS screenshot notice, Airplane Mode non-proof, or deliberate QR display.

Full security baseline: [docs/SECURITY.md](docs/SECURITY.md).
