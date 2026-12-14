# Security Policy

Vizor Vault is an offline Zcash signer for Android and iOS. It keeps the
recovery phrase and spending keys on the phone and signs transactions that
the Vizor wallet app prepares. The two apps exchange data only
through QR codes. Vault never syncs, proves or broadcasts transactions.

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
  output claimed for the selected account before signing.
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

Quantum-Safe signing is available by default on Testnet. Mainnet support is
deferred to step 3. Enabling Testnet already requires fresh authorization,
and Vault verifies each request independently, so there is no separate
Quantum-Safe toggle. Every signature still requires transaction and ownership
verification, review and approval, the selected vault's credential and any
biometric check required by its signing policy. The shared attempt limit and
the separate [one-time address safeguards](docs/SECURITY.md#experimental-one-time-address-verification)
remain in force.

Vault precomputes the receive address for key 0 when it prepares the
selected Testnet account for viewing. Like ordinary receive, showing this
address needs no additional authorization during an open, active
[viewing session](docs/SECURITY.md#one-custody-record-and-derived-networks).
The user must tap the Quantum-Safe seal. Displaying the address requires
no new protected read and grants no signing authority. Read purpose 5 is
retired. Showing the account QR with Quantum storage keys still requires
[fresh purpose-6 authorization](docs/SECURITY.md#authorization-and-shared-attempt-budget).

Someone holding an unlocked phone while the vault is open can reveal and
copy the address. It stays the same for that account, so an observer can
link repeated disclosures and public payments to the same recipient. Only
the selected base or hidden vault can show its own address. Inactivity hides
the display immediately. Lock, expiry or a change of selection revokes
the current display.

## More detail

The full security baseline, including custody, storage, QR bounds and platform
choices, is in [docs/SECURITY.md](docs/SECURITY.md). Contributors and reviewers
also follow the Code Review Rules in [AGENTS.md](AGENTS.md).
