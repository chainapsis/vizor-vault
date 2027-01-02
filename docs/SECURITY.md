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
| Offline validation | Vault checks each partially created Zcash transaction (PCZT) or HWKS request against the selected account, network and supported transaction rules. | The wallet must check live chain state, including height, accepted Merkle roots and whether inputs remain unspent. |
| Pool policy | Vault rejects valued external Sapling recipients, nonempty Sapling bundles with no positive input or a net inflow, and net inflows to Orchard. | The wallet must build a supported transaction. The user must check that the proposed movement between pools is intentional. |
| Post-quantum ownership | After approval and seed unlock, Vault derives the keys for all post-quantum inputs and outputs claimed as its own. It checks their commitments before signing any member. | Review reflects the request’s ownership claims. The user must verify external destinations, since an address alone cannot establish the recipient’s identity. |
| Payment approval | Review makes each external recipient, amount and fee available from the parsed payments. A summary may abbreviate an address or group recipients. | Open the details to compare full addresses and amounts with the intended payment and check the fee before approval. |
| Air gap | QR codes are the only product data channel. Vault treats scanned data as untrusted. | The user must keep the device offline and protect its screen. App permissions cannot establish device isolation. |
| Secret handling | Seeds and spending keys stay out of Dart. Each layer must clear its owned mutable secret buffers. | Protect the device and backup. Flutter handles transient credentials, BIP39 passphrases and recovery words. Erasure of every runtime copy cannot be guaranteed. |
| Signature release | Locking Vault ends local access to the response. Vault cannot recall a signature already copied from the QR. | The wallet must verify device authorizations, generate the remaining transaction proofs, broadcast and track confirmations. A signature alone guarantees neither acceptance nor settlement. |

## Wallet custody and authorization

Outside signing, a credential attempt starts a five-minute (300,000 ms) deadline on submission. Foreground input and retries without a grant are untimed before submission. Setup PIN entry starts the timer on confirmation. A verified credential change keeps its deadline through Set and Confirm. Account export and Testnet activation inherit the credential deadline for rendering or staging and commit. Settings policy reads and biometric work are timed. A passphrase-account attempt also has five minutes from submission. Setup save has its own five-minute deadline.

Signing has a separate five-minute window from approval through authorization, signing and the first successful response metadata handoff. Credential retries do not restart it. A lock, cancellation or invalidation can end access earlier. Internal cleanup, cancellation retries and lock drains have separate two-minute (120,000 ms) budgets.

- A store holds up to five encrypted vault slots. Argon2id derives slot keys from a PIN or password. ChaCha20-Poly1305 protects each slot and separately seals the slot ciphertexts under a random store root protected by Android Keystore or iOS Keychain. Slots contain recovery entropy, name and avatar. An unlocked selection holds slot and activity keys in Rust memory.
- One Argon2id call uses 65,536 KiB, three iterations and one lane (`crates/vizor-vault-store/src/multi_wallet/mod.rs`).
- Signing, account QR export, Testnet activation, credential changes and vault removal require fresh credential authorization. Credential checks share a persistent attempt budget and backoff. When biometrics are enrolled, unlock, credential change and removal require them. Signing, account export and Testnet activation follow the vault’s signing policy. Biometric settings changes use a separate flow with fresh credential proof.
- On-device custody faults fail closed; never auto-delete or suggest reinstalling to repair custody.

### Flutter credential entry

Flutter handles transient PIN and password input during credential entry. Each `verify` or `commit` submission consumes a step token. The client disposes the payload and clears the token bytes after encoding. Clear editors on revocation, backgrounding or completion and never log or persist their contents. The following sections cover restore, backup and passphrase-account input.

### Flutter recovery-word entry

During restore, Flutter collects [24 word indices](../app/lib/features/setup/state/recovery_input_draft.dart) in a transient draft for submission to native code. The draft wipes its indices on transfer or retirement. Never assemble a whole-phrase string, log the words, copy them to the clipboard or persist them.

### Flutter recovery-word display

Vault displays newly generated words only during creation, before setup finishes. Saved vaults have no route to display those words. Quiz option semantics expose option numbers instead of the words. Secret fields disable Flutter autofill, selection UI and clipboard export. Android sets `FLAG_SECURE` on the app window. iOS uses a secure-field shield alongside capture and lifecycle handling.

Only an active, authorized, capture-protected display session may deliver the ordered list of 24 backup words or the choices for a quiz round to Flutter. Flutter clears its references on disposal. Whole-phrase strings, seeds and spending keys never cross this boundary.

### Flutter passphrase-account entry

An open passphrase account locks at the earlier of the configured Auto-lock delay and 15 seconds from the first external focus loss or background event. A zero delay allows no grace period. A safe foreground return before expiry cancels it. Internal biometric and camera permission prompts alone do not start it. No foreground idle timer applies. Expiry locks the session and discards the passphrase account. Unsafe device state and explicit lock still take precedence.

An unsubmitted BIP39 passphrase draft can survive transient focus loss (`inactive`) behind the privacy cover with reveal reset and the keyboard disconnected. Actual backgrounding (`hidden`, `paused`, `detached`), base vault lock, capture revocation, cancellation and disposal retire the fields. Submission clears the editors and transfers the two entries for native comparison. Rust applies NFKD normalization without trimming or case folding. It keeps the normalized passphrase in `HiddenAuthorization` while the account is pending or active and until outstanding claims drain on close. It does not persist the passphrase. Recovering it requires the original 24 words and the matching passphrase.

## Native ownership, lifecycle and secret memory

- Rust (`vizor-vault-mobile`, `vizor-vault-store`, `vizor-vault-core`) owns key derivation, session state and custody cleanup. Rust, native hosts and Flutter must each zeroize their own mutable secret buffers on every exit path, including early return, error and cancellation. Immutable strings and framework copies cannot be reliably erased.
- Acquire nested owners strictly in `Gate -> Viewing -> Session -> Draft` order. Validate, sign, and destroy detached payloads outside owner locks.
- Sticky cleanup faults remain active through retirement escalation and fail closed.

## One custody record and derived networks

Each vault derives Mainnet and Testnet identities from the same recovery material. Close any open passphrase account before switching networks. Switching to Testnet requires a fresh, intent-bound credential proof for the selected vault. Switching back to Mainnet does not require that proof.

## Review, signing and QR presentation

- Flutter decodes shape and bounds and never recomputes admission, topology, flags or signing authority; for display only, it derives presentation-only aggregate getters (`shieldedValueIncreaseZat` in `SpendReview` and `NativeSigningRoundReview`, clamping net decrease to zero, and `internalOutputZat` in `NativeSigningRoundReview`) by folding the verified Rust pool balances or member values.
- Approval binds the immutable request and Rust-derived review. Post-quantum ownership remains provisional at review. After authorization Rust revalidates the members and review, then verifies the claimed keys before signing. A mismatch stops the round.

### QR presentation and protected actions

Rust holds the raw shielded-only account body or a rendered post-quantum account packet for one read. The ordinary payload limit is 1,536 bytes and the quantum account limit is 96 KiB. The protocol separately limits an account body to 2,048 bytes. Flutter accepts a [display packet](QR_TRANSPORT.md#account-and-receive-address-display-packets) of at most 96 KiB for either account option or receive addresses. The authorization deadline governs handoff. [Display lifetime](QR_TRANSPORT.md#qr-presentation-lifetime) also depends on session and lifecycle events.

### Account profile and disclosure

The [account QR](../crates/vizor-vault-protocol/PROTOCOL.md#account) (kind 1) discloses the unified full viewing key (UFVK), network, ZIP 32 seed fingerprint, account commitment and account name. Both export modes always include AccountExport field 25 (`shielded_pq_keys`), which contains the 36-byte Bonsai Lite public key, a 32-byte private viewing trapdoor secret and a 64-byte binding signature. Vault verifies the signature from transparent child 0/0 before using the switched viewing key. **My address** uses the switched key. PCZT output review recognizes both viewing keys. HWKS displays external recipients without claiming ownership. Input authorization remains bound to the spending key for the selected pool and request type. Turning on **Post-quantum transparent** also includes one public key (`ACCOUNT_QR_PQ_KEYS = 1`, index 0) and its binding signature. For the base account, Vault uses a valid whole-grapheme prefix of the stored name within 64 UTF-8 bytes when available. Otherwise, and for passphrase accounts, Vault derives a device-local label. Treat both exports as private wallet data. Spending keys and seeds never leave native custody.

The vault ID shown under the vault name encodes the first four bytes of the selected account’s ZIP 32 seed fingerprint in order as uppercase hex (`XXXX XXXX`). The same seed gives the same ID across networks and after recovery. Another BIP39 passphrase can change it, but short IDs can collide. The first byte selects the fallback avatar when there is no saved avatar. Use these cues only for recognition. The display lookup returns the short ID, avatar and name without the rest of the fingerprint.

### Receive address verification

The shielded receive address comes from the viewing identity. On Mainnet and Testnet alike, Rust derives it from the switched key only and shows no address when that key is missing. It never falls back to the canonical UFVK key. Rust prepares the index-0 post-quantum address from the seed while constructing that identity. Opening **My address** requires an open vault and no fresh credential prompt. Flutter receives both addresses and QR matrices together. Its shielded prefix check validates display format only. Native verification determines ownership when checking a scanned address, and names which of the two keys owns a shielded receiver.

Vault checks both parts of a hybrid receiver against the switched viewing key. It confirms external receiving indices 0 through 255 only. Higher indices are inconclusive because the companion wallet may not scan them. HWKS rejects internal and out-of-window hybrid receivers of this account as payment destinations. Upstream must finalize the key-derivation domain constants before Mainnet deployment.

### Scoped Sapling signing responses

An approved response with Sapling signatures contains one or two scoped proof-generation keys. Responses without Sapling signatures must omit these keys. A response containing them is ineligible for background retention.

### Post-quantum transparent signing

Review checks the transaction structure and records claimed post-quantum ownership. After approval and seed unlock, `prove_own_keys` verifies all claimed key commitments before any member signs. A failed ownership check maps to `PqTransparentNotOwned` (33).

### Post-quantum receive address

Treat the prepared post-quantum address as private wallet data. It remains available in the viewing identity and is included in the receive display packet even when the shielded address is selected. Keep it out of logs, backups and persistent storage.

### Ironwood payments from post-quantum coins

An external Ironwood payment funded by post-quantum coins must never be signed under a shielding-only approval. Review must disclose the external recipient and amount.

### External recipients in post-quantum payments

A version 7 post-quantum payment may pay multiple external recipients within output and review limits. Review discloses each external output’s recipient and amount. Vault can also validate an ordered batch. The [recorded Wallet version](WALLET_PARITY.md) builds one payment or one linked TEX pair for Vault. Account export includes only index 0 when requested. The ownership proof covers all claimed own keys, including higher indices.

### Linked Bonsai payment to TEX

Linked Bonsai-to-TEX rounds must verify the linked intermediate transaction and disclose both members and total fee under a single approval.

## Wallet-data privacy

UFVKs, addresses, memos, PCZT/QR payloads, signatures, request hashes, and derived account names are private wallet data. Keep them out of logs, crash reports, analytics, clipboard, cloud backups, and device transfers.

### Auto-lock and background privacy

The native privacy cover conceals sensitive UI on loss of foreground. An explicit lock or unsafe device state can revoke access immediately. For a base account, backgrounding starts the configured Auto-lock delay (0, 30 or 60 seconds). A safe return before expiry can preserve the session and [eligible signing displays](QR_TRANSPORT.md#qr-presentation-lifetime).

### Transient inactivity

Transient focus loss alone does not start the base account’s background timer. [Passphrase accounts](#flutter-passphrase-account-entry) have a grace period capped at 15 seconds. Rust evaluates wake events against current presence and deadlines on the sleep-inclusive clock. There is no foreground idle timer.

### iOS screenshot shield

iOS shields sensitive views against app-switcher snapshots and reports screenshots after capture; active recovery display revokes immediately on capture detection.

### App appearance and presentation preferences

App-wide presentation preferences store the theme (`system`, `light`, `dark`), PIN keypad shuffle, its one-time setup marker and the in-app Vault keyboard choice. On iOS these two-byte records live under `Application Support/vault-presentation-v1/` (`app-theme.v1`, `pin-shuffle.v1`, `pin-shuffle-setup.v1`, `vault-keyboard.v1`) with `FileProtectionType.complete`, `0700`/`0600` permissions and backup exclusion. Android uses app-private `SharedPreferences("vizor_app_appearance")` excluded from cloud backup and device transfer (`allowBackup="false"`, `backup_rules.xml`, `data_extraction_rules.xml`). Keep credentials, vault identity, names, viewing keys and session state out of these preferences.

### Local security activity

Base vault activity is sealed for local storage. Passphrase-account activity stays in memory with the open context. Each row records event kind, local calendar day and count. Repeats of the newest event kind on the same day increase its count. The log holds up to 20 rows and normally expires rows older than 90 days. Keep addresses, amounts, keys and payloads out of it.

### Passphrase account privacy

Keep the passphrase account control neutral on the base and locked surfaces. Review any presentation differences for disclosure of an open passphrase account.

### Connection warning

Vault may warn when OS radio/network indicators are active, while treating Airplane Mode and app permissions as non-proof of offline isolation.

## Offline app and offline device

Vault supports NU9 Key Switch and shielded payment requests for Mainnet and Testnet identities. Mainnet deployment waits for NU9 activation. HWKS v16 carries no network, so the selected account determines the ZIP 32 coin type and recipient network. The signing round must match that account and network. Regtest is available only for raw HWKS.

HWKS payments must have one shielded recipient and no transparent or PQ transparent inputs or outputs. Vault rejects change memos. For HWKS v16 hybrid payments, Vault derives the change address and checks the reconstructed transaction sighash using the supplied note keys and payload hashes. This does not verify that the wallet made those keys recoverable by the receiver. Sender OVK recovery of hybrid change (kind 4) allows the wallet to detect and read the note. Spending it also requires the companion wallet library to index its tree position and nullifier.

For v7 PCZT, [branch validation](../crates/vizor-vault-core/src/consensus_branch.rs) requires an activation height for the exact branch and an expiry at or above that height. Without a published NU9 height, Vault refuses NU9 PCZT. For HWKS, [offline preparation](../crates/vizor-vault-store/src/native_vault.rs) requires the NU9 branch and expiry strictly above the local NU9 activation height, using the NU8 height while NU9 is unpublished. This floor cannot establish live chain height. Both paths reject zero and heights of 500,000,000 or more as out of range.

After approval, [Key Switch authorization](../crates/vizor-vault-core/src/shielded_pq/authorize.rs) synthesizes the witness and generates a Hinoki authorization proof on the device. The wallet verifies it against the complete transaction. Independent Hinoki review and verification of erasure of witness advice containing `sk` and prover working memory on every exit remain separate security work.

QR is the sole product data channel. No network sync, RPC, proving beyond the Key Switch authorization proof, broadcast, telemetry, remote crash upload, WebView, deep-link import, share/clipboard export, Bluetooth, NFC, or runtime USB transport is permitted. Production builds exclude test custody and E2E actors.
