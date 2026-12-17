# Security Policy

See the [product overview](README.md) and [offline requirements](docs/SECURITY.md#offline-app-and-offline-device).

## Supported versions

Security fixes go to the `develop` branch only. See the
[current contract and release status](docs/SECURITY.md#current-contract).

## Reporting a vulnerability

This repository is private. Report a suspected vulnerability privately to the
maintainers, not in an issue, pull request or review comment. Include the
affected commit, steps to reproduce and the impact you expect.

Reproduce with the synthetic fixtures in this repository. Never send a real
recovery phrase, seed or key.

## Threat model

Vault trusts the supported mobile OS and boot chain, its own code and review
screens, the OS random number generator and the path by which the app was
first installed. An issue that needs one of these to be compromised first is
outside this model.

Vault does not trust Vizor, the device Vizor runs on, or any QR code it scans.
It also does not trust a person who holds the phone but not the vault's PIN or
password, even when the phone itself is unlocked. A vulnerability is something
an attacker can cause by controlling one of these, for example by showing Vault
a crafted signing request or by getting around Vault's own authentication.

## Severity

### Critical

- Disclosure of the recovery phrase, seed or a spending key outside Vault's
  native custody code, for example to the Flutter layer, logs, storage, an
  export or a QR code.
  Individual words displayed only within the conditions of the
  [display-word exception](docs/SECURITY.md#flutter-recovery-word-display)
  for recovery-word display and backup quiz are exempt from this item.
  Transient extra-word input and recovery-word input have separate bounded
  [extra-word](docs/SECURITY.md#flutter-extra-word-entry) and
  [recovery-input](docs/SECURITY.md#flutter-recovery-word-entry) exceptions.
  No exception permits a whole-phrase string, seed, spending key or
  disclosure outside its conditions, including logs, storage, export or QR.
- A signature over a transaction other than the one the user reviewed and
  approved, including a different recipient, amount, fee, network or account.

### High

- Signing without the selected vault's PIN or password and the biometric check
  required by its native signing policy, showing the recovery phrase without
  the credential and any enrolled biometric check, or bypassing the shared
  attempt limit.
- Enabling Testnet without the selected vault's fresh signing-equivalent
  authorization, as defined by the [network selection contract](docs/SECURITY.md#one-custody-record-and-derived-networks).
- Signing a request that Vault must refuse, including one it cannot fully
  verify or one that bypasses review and approval. The
  [pool policy](crates/vault-protocol/PROTOCOL.md#pool-policy) rejects external
  Sapling recipients, new Sapling funding and net inflow to Orchard. The
  [Quantum-Safe signing rules](docs/SECURITY.md#experimental-post-quantum-transparent-signing)
  require Vault to prove ownership of each post-quantum input and each
  output claimed for the selected account before signing. Signing an
  [external Ironwood payment](docs/SECURITY.md#ironwood-payments-from-quantum-safe-coins)
  under a shielding approval, or a Quantum-Safe payment to more than
  [one external recipient](docs/SECURITY.md#one-external-recipient-per-quantum-safe-payment)
  on any path, also violates this policy.
- Any channel other than QR: network, Bluetooth, NFC, USB, deep links, sharing
  or the clipboard.
- Test-only custody or test code reachable in a release build. The authorized
  production Testnet selector follows the network selection contract above;
  synthetic custody and E2E actors remain excluded from release builds.

### Moderate

- Disclosure of private wallet data, such as viewing keys, addresses, memos,
  transaction contents or signatures, through logs, crash reports, backups,
  screenshots or storage. This includes the precomputed Quantum-Safe receive
  address, which the open vault can [display on request](#quantum-safe-signing-and-receive).
- Disclosure of the Sapling proof-generation key outside the approved signing
  response that needs it.

### Low

- A crafted QR code that crashes Vault or blocks it until restart, without
  disclosing anything.

### Not a vulnerability

- Attacks that need a compromised OS, keyboard or accessibility service.
- Physical access to an unlocked phone, limited to what Vault shows or does
  without asking for a vault credential. Getting around Vault's own PIN or
  password, biometric check or attempt limit stays High.
- The review appears on the phone's ordinary screen. No hardware-trusted
  display exists on either platform.
- Copies of secrets inside dependencies, the OS or the hardware. Vault erases
  only the buffers it owns.
- Transient copies that Vizor's QR encoding and decoding leave in freed memory,
  including those inside the UR library. Vizor already holds the same PCZTs,
  signatures and Sapling proof keys to prove and broadcast.
- iOS reports a screenshot only after it is taken.
- App permissions and Airplane Mode do not prove that the phone is offline.
- Viewing access that the user grants deliberately by showing the account QR
  or a Sapling signing response.

## Quantum-Safe signing and receive

See the policies for [Quantum-Safe signing](docs/SECURITY.md#experimental-post-quantum-transparent-signing)
and [receive address disclosure](docs/SECURITY.md#quantum-safe-receive-address).

## More detail

The full security baseline, including custody, storage, QR bounds and platform
choices, is in [docs/SECURITY.md](docs/SECURITY.md). Contributors and reviewers
also follow the Code Review Rules in [AGENTS.md](AGENTS.md).
