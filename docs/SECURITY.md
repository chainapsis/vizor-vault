# Vizor Vault Security Contract

Normative security baseline for Vizor Vault. Implementation details live in `crates/vizor-vault-store`, `crates/vizor-vault-core`, `crates/vizor-vault-mobile`, `app/android`, `app/ios`, and their tests; this file states the invariants those layers must uphold.

## Current contract

Vizor Vault has not been released to production. Do not add backward-compatibility shims, data migrations, or legacy wire fallbacks for pre-release builds or dev storage; break cleanly and regenerate synthetic fixtures.

## Threat model and evidence

Vault trusts the mobile OS, boot chain, OS CSPRNG, its own code/review UI, and initial install path. Vault does not trust Vizor Wallet, the online host, any scanned QR payload, or a physical holder who lacks the vault credential.

Evidence must be classified by the layer actually exercised (Rust unit/integration, Android JVM/E2E, iOS Simulator/device, physical-device capture). A lower-layer check never substitutes for OS custody or physical-device evidence.

## What Vault guarantees and what remains with the wallet or user

| Boundary | Vizor Vault guarantees | Wallet or user responsibility |
| --- | --- | --- |
| Offline validation | Vault checks each partially created Zcash transaction (PCZT) against the selected account, network and supported transaction rules. | The wallet must check live chain state, including height, accepted Merkle roots and whether inputs remain unspent. |
| Pool policy | Vault rejects external Sapling recipients, new Sapling funding and net inflows to Orchard. | The wallet must build a supported transaction. The user must check that the proposed movement between pools is intentional. |
| Post-quantum ownership | After approval, once the seed is unlocked and before producing signatures, Vault re-derives every Quantum-Safe input and every Quantum-Safe output claimed as its own from the selected account seed and refuses to sign on any mismatch. | Before approval, the review reflects the request's claimed Quantum-Safe ownership. The user must verify external destinations, as an address alone cannot establish the recipient's identity. |
| Payment approval | Vault shows each external recipient, the exact amount and the fee from the parsed payment. It signs only the approved round. | The user must compare each recipient and amount with the intended payment and decide whether the fee is acceptable. |
| Air gap | QR codes are the only product data channel. Vault treats scanned data as untrusted. | The user must keep the device offline and protect its screen. App permissions cannot establish device isolation. |
| Secret handling | Seeds and spending keys stay out of Dart. Each layer clears the mutable secret buffers it owns. | The user must protect the device and backup. Flutter handles transient input and recovery words. Erasure of every runtime copy cannot be guaranteed. |
| Signature release | Locking Vault ends local access to the response. Vault cannot recall a signature already copied from the QR. | The wallet must generate proofs, broadcast and track confirmations. A signature alone guarantees neither acceptance nor settlement. |

## Wallet custody and authorization

Credential and passphrase-account attempts have a five-minute (300,000 ms) limit from submission. Foreground input and retry delays before verification are untimed. Setup PIN entry starts the timer on confirmation. A verified credential change keeps its deadline through Set and Confirm. Account reveal and Testnet activation share the submitted credential deadline through rendering or staging and commit. Settings policy reads and biometric work remain timed. Signing approval retains its original post-Approve window. An earlier lock, cancellation or invalidation still ends access. Internal cleanup, cancellation retries and lock drains retain their separate two-minute (120,000 ms) budgets.

- Each vault is encrypted at rest under a vault-scoped root key derived with Argon2id plus OS keystore/Keychain binding.
- One Argon2id call uses 65,536 KiB, three iterations and one lane (`crates/vizor-vault-store/src/multi_wallet/mod.rs`).
- All sensitive actions (signing, credential/biometric change, Testnet enablement, vault removal) require fresh credential authorization and any enrolled biometric policy check, sharing a single persistent attempt budget and lockout backoff.
- On-device custody faults fail closed; never auto-delete or suggest reinstalling to repair custody.

### Flutter credential entry

Bounded exception: transient PIN/password input may cross into Flutter only while the active operation holds a live native credential step; input is fenced during verification, never logged or retained, and cleared on revoke/background/completion.

### Flutter recovery-word entry

During restore, Flutter collects [24 word indices](../app/lib/features/setup/state/recovery_input_draft.dart) in a transient draft for submission to native code. The draft wipes its indices on transfer or retirement. Never assemble a whole-phrase string, log the words, copy them to the clipboard or persist them.

### Flutter recovery-word display

Vault displays newly generated recovery words only during creation, before setup finishes. No saved wallet has a recovery-word display route. VoiceOver and TalkBack announce only option numbers for the quiz. Secret fields disable autofill and clipboard actions. Android sets FLAG_SECURE on the app window. iOS uses a secure-field shield in addition to capture and lifecycle handling.

Only an active, authorized, capture-protected display session may deliver the ordered list of 24 backup words or the choices for a quiz round to Flutter. Flutter clears its references on disposal. Whole-phrase strings, seeds and spending keys never cross this boundary.

### Flutter passphrase-account entry

An open passphrase account locks at the earlier of the configured Auto-lock delay and 15 seconds from the first external focus loss or background event. A zero delay allows no grace period. A safe foreground return before expiry cancels it. Internal biometric and camera permission prompts alone do not start it. No foreground idle timer applies. Expiry locks the session and discards the passphrase account. Unsafe device state and explicit lock still take precedence.

An unsubmitted BIP39 passphrase draft survives only transient focus loss (`inactive`) concealed behind the privacy cover with reveal reset and the keyboard disconnected. Actual backgrounding (`hidden`, `paused`, `detached`), base wallet lock, capture revocation, cancellation, and disposal immediately retire and zeroize the fields. Submission clears the editors and transfers the bytes once to native code.

## Native ownership, lifecycle and secret memory

- Rust (`vizor-vault-mobile`, `vizor-vault-store`, `vizor-vault-core`) owns key derivation, session state and custody cleanup. Rust, native hosts and Flutter must each zeroize their own mutable secret buffers on every exit path, including early return, error and cancellation. Immutable strings and framework copies cannot be reliably erased.
- Acquire nested owners strictly in `Gate -> Viewing -> Session -> Draft` order. Validate, sign, and destroy detached payloads outside owner locks.
- Sticky cleanup faults remain active through retirement escalation and fail closed.

## One custody record and derived networks

One custody record derives both Mainnet and Testnet accounts deterministically. Enabling Testnet requires fresh signing-equivalent authorization for the selected vault.

## Review, signing and QR presentation

- Flutter decodes shape and bounds and never recomputes admission, topology, flags or signing authority; for display only, it derives presentation-only aggregate getters (`shieldedValueIncreaseZat` in `SpendReview` and `NativeSigningRoundReview`, clamping net decrease to zero, and `internalOutputZat` in `NativeSigningRoundReview`) by folding the verified Rust pool balances or member values.
- The user must review and approve the exact immutable parsed request that Rust signs. Unsupported or partially verified requests fail closed.

### QR presentation and protected actions

Protected QR presentation sessions are bounded by payload size and lifetime. The ordinary payload limit is 1,536 bytes and the quantum account limit is 96 KiB. The first bounds the raw shielded-only account export. The second bounds the rendered [display packet](QR_TRANSPORT.md#account-and-receive-address-display-packets), which has the same cap for both account types and receive addresses.

### Account profile and disclosure

The [account QR](../crates/vizor-vault-protocol/PROTOCOL.md#account) (kind 1) discloses the unified full viewing key (UFVK), derivation metadata, account commitment and account name. Choosing Quantum-Safe export also includes one PQ public key (`ACCOUNT_QR_PQ_KEYS = 1`, index 0) and its binding signature. Treat both exports as private wallet data. Spending keys and seeds never leave native custody.

The vault ID under the vault name is the first four bytes of the selected account's ZIP 32 seed fingerprint, in order, as uppercase hex (`XXXX XXXX`). It stays the same across Mainnet and Testnet and after recovery, and changes with the BIP39 passphrase. The fallback avatar follows the first of those bytes, and a saved avatar takes precedence over it. Both help a person recognize a vault. They are never an authorization or equality check, and the lookup that shows them returns no other part of the fingerprint.

### Receive address verification

Vault derives and displays receive addresses from verified native viewing keys only; address-prefix inference is never used for trust decisions.

### Scoped Sapling signing responses

Sapling proof-generation keys are disclosed only inside an approved signing response that explicitly requires Sapling proving, and never outside that response.

### Post-quantum transparent signing

After approval, once the seed is unlocked and before producing signatures, post-quantum (Quantum-Safe / Bonsai) signing requires Vault to cryptographically prove ownership of every post-quantum input and every output claimed for the selected account. Review before approval reflects the request's claimed ownership.

### Quantum-Safe receive address

The precomputed Quantum-Safe receive address is private wallet data; it is displayed only on explicit user request while the vault is open and kept out of logs, backups, and unrequested storage.

### Ironwood payments from Quantum-Safe coins

An external Ironwood payment funded by Quantum-Safe coins must never be signed under a shielding-only approval; review must disclose the external recipient and amount.

### External recipients in Quantum-Safe payments

A version 7 Quantum-Safe payment may pay multiple external recipients within the existing output and review limits. Each external output is disclosed with its recipient and amount. This is distinct from several independent payments in one signing round: Vault validates and reviews an ordered batch when a request supplies one, while the recorded Wallet's Vault send builds one payment or one linked TEX pair and never independent payment members. Only index 0 is exported for receive verification. Higher-index own-key claims require proof at signing.

### Linked Bonsai payment to TEX

Linked Bonsai-to-TEX rounds must verify the linked intermediate transaction and disclose both members and total fee under a single approval.

## Wallet-data privacy

UFVKs, addresses, memos, PCZT/QR payloads, signatures, request hashes, and derived account names are private wallet data. Keep them out of logs, crash reports, analytics, clipboard, cloud backups, and device transfers.

### Auto-lock and background privacy

Backgrounding, screen lock, or inactivity locks/hides the active context and raises the native privacy cover before sensitive UI can be snapshotted.

### Transient inactivity

Inactivity deadlines are owned by Rust session state; stale timer callbacks are rejected by generation/epoch fencing.

### iOS screenshot shield

iOS shields sensitive views against app-switcher snapshots and reports screenshots after capture; active recovery display revokes immediately on capture detection.

### App appearance and presentation preferences

Vault persists only app-wide, non-secret presentation preferences: in-app theme (`system`, `light`, or `dark`), PIN keypad shuffle (including its one-time setup marker), and the in-app Vault keyboard preference. On iOS these 2-byte records live under `Application Support/vault-presentation-v1/` (`app-theme.v1`, `pin-shuffle.v1`, `pin-shuffle-setup.v1`, `vault-keyboard.v1`) with `FileProtectionType.complete`, `0700`/`0600` permissions, and `isExcludedFromBackup = true`; on Android they live in app-private `SharedPreferences("vizor_app_appearance")`, excluded from cloud backup and device transfer (`allowBackup="false"`, `backup_rules.xml`, `data_extraction_rules.xml`). No secret material, credential, wallet identifier, vault name, viewing key, session state, or hidden-vault indicator is ever stored in presentation preferences.

### Local security activity

Security activity logs record only non-sensitive event types and timestamps—never addresses, amounts, keys, or payloads.

### Accepted hidden-vault presentation differences

Hidden vaults must not leak their existence on the locked/base surface; any accepted presentation difference between base and hidden vaults is explicitly reviewed against plausible deniability.

### Connection warning

Vault may warn when OS radio/network indicators are active, while treating Airplane Mode and app permissions as non-proof of offline isolation.

## Offline app and offline device

QR is the sole product data channel. No network sync, RPC, proving, broadcast, telemetry, remote crash upload, WebView, deep-link import, share/clipboard export, Bluetooth, NFC, or runtime USB transport is permitted. Production builds exclude test custody and E2E actors.
