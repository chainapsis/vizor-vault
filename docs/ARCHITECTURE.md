# Vizor Vault Architecture

Boundary contracts between Flutter UI, Android/iOS native hosts, and Rust crates (`vizor-vault-protocol`, `vizor-vault-core`, `vizor-vault-store`, `vizor-vault-mobile`). Implementation details live in source and tests.

## Why this 3-layer architecture

Vault uses the same session, admission, retry and auto-lock rules on Android and iOS. `vizor-vault-mobile` makes those decisions so a late OS callback cannot restart a cancelled operation or unlock a retired session.

```text
Flutter (Dart)             Entry, backup, transaction review and approval
      |  requests and input       ^  prompts, handles and review data
      v                           |
Native (Swift/Kotlin)      Biometrics, key storage, camera and privacy cover
      |  OS events and results    ^  actions, deadlines and decisions
      v                           |
Rust (vizor-vault-mobile)  Sessions, admission, retries and auto-lock
      +-- vizor-vault-store     Encrypted custody and authorization
      +-- vizor-vault-core      Account checks, review and signing
      +-- vizor-vault-protocol  Message codecs and QR framing
```

- **Platform effects.** `RustOwnerRelay`, credential relays (`RustCredentialRelay.swift` and `NativeCredentialOperation.kt`), signing coordinators (`SigningRoundHandoff.swift` and `SharedSpendCoordinator.kt`), and `AndroidScanSession.kt` carry out Rust decisions and report results. Native code clears its mutable credential buffers. Seeds and spending keys stay out of Dart. Flutter handles [transient credentials, BIP39 passphrases and recovery words](SECURITY.md#flutter-credential-entry).
- **Reusable libraries.** Wallets can use the [protocol](../crates/vizor-vault-protocol) and [database-free core](../crates/vizor-vault-core) with their own custody and approval flows. Vault uses `vizor-vault-store` for encrypted records and native storage adapters for persistence. Of the Vault crates, the [browser WASM demo](../examples/wasm/Cargo.toml) uses only protocol at runtime. It uses core and store in tests.
- **One native contract.** Rust definitions in [`native_api.rs`](../crates/vizor-vault-mobile/src/native_api.rs) generate native wire constants and status tables for Kotlin, Swift and Dart. [`packet_schema.rs`](../crates/vizor-vault-mobile/src/native_api/packet_schema.rs) generates fixed JNI packet layouts for Rust and Kotlin and checks the C layouts. The [QR wire format](../crates/vizor-vault-protocol/PROTOCOL.md) is a separate contract.

## Responsibility boundaries

- **Vizor Wallet (untrusted online host)**: syncs chain state, builds PCZTs, generates proofs, and broadcasts signed transactions.
- **Vizor Vault (offline signer)**: owns custody, parses and validates requests, renders authoritative reviews, and signs approved immutable requests via QR only.
- **Rust (`vizor-vault-protocol`, `vizor-vault-core`, `vizor-vault-store`, `vizor-vault-mobile`)** owns wire codecs, QR framing and reassembly, transaction validation, review derivation, secret custody, session and auto-lock state, and the C/JNI ABI.
- **Native hosts (`app/android`, `app/ios`)** protect the store root with Android Keystore or iOS Keychain, operate biometrics and the camera, decode QR symbols, manage the privacy cover and call Rust directly.
- **Flutter (`app/lib`)** renders Rust-derived reviews and QR matrices. It also receives handles, scan progress, address results and transient secret input. Rust decides admission and signing authority.

### File size and ownership

Place new responsibilities in separate files by ownership boundary. When modifying an already large file, either extract a cohesive subsystem or justify in review why the change belongs to the existing owner.

## Coordination ownership

### Native owner relays

Rust owns the phase of the one round currently active for signing. In `crates/vizor-vault-mobile/src/round_api/mod.rs`, `ActiveRoundPhase` tracks preparation, review, approval, authorization and signing. A published request has separate retirement and terminal cancellation tokens.

For credential, settings, setup, switch and reveal operations, `RustOwnerRelay.kt` and `RustOwnerRelay.swift` drain notifications by reading the matching Rust ticket again. Native hosts perform OS work and report the claimed revision. Rust supplies the retry delay and decides when cleanup has released the owner. A terminal acknowledgement must wait for release, including when a reveal is closed before its first read. A confirmed storage or cleanup fault blocks further custody use even if cancellation follows.

### Operation-scoped credential boundary

For PIN and password prompts, Flutter submits a one-use token and credential bytes via `verify` or `commit`. Stale tokens are rejected and retries need a fresh token. Never send per-key secrets over the channel. [Recovery word entry](SECURITY.md#flutter-recovery-word-entry) and [passphrase-account entry](SECURITY.md#flutter-passphrase-account-entry) have separate payloads. Showing receive addresses uses the open viewing identity without a fresh credential prompt.

### Exact operation wire

`packet_schema.rs` generates fixed JNI framing for Rust and `VaultNativePackets.kt`, with C header layout checks and cross-language vectors in `packet-sentinels.json`. Run `python3 scripts/check-dependency-pins.py` to verify dependency pins.
The table lists strings accepted by Dart’s `credentialAdmissionCodes` in `credential_admission_failure.dart`. It combines Dart entries, biometric policy codes and `vaultCredentialAdmissionRefusalCodes` from the Rust-generated `vault_native_status.dart`. Check the native status tables with `python3 scripts/check-native-status-table.py --check` and refusal names with `python3 scripts/check-native-refusal-names.py`.

| Group | Codes |
| --- | --- |
| Shared admission/storage | `vault_native_status`, `vault_busy`, `vault_inactive`, `vault_cancelled`, `vault_denied`, `vault_expired`, `vault_unavailable`, `vault_storage`, `vault_custody_missing`, `vault_custody_corrupt`, `vault_network_mismatch`, `invalid_argument`, `invalid_vault_inventory`, `vault_native`, `vault_already_exists`, `vault_missing`, `vault_corrupt`, `vault_not_empty`, `vault_wallet_full` |
| Presentation | `vault_phrase_interrupted`, `vault_screen_capture_active`, `vault_screenshot_taken`, `vault_recovery_screenshot_exposure`, `vault_recovery_interrupted` |
| Biometric policy | All exact entries of `biometricPolicyChangeCodes` in `biometric_policy_change.dart` |
| Signing | `vault_invalid_input`, `vault_binding_mismatch`, `vault_signing_failed`, `vault_camera_permission`, `vault_resource_limit`, `vault_unsupported_request`, `vault_unsupported_version`, `vault_round_continuation_unavailable`, `vault_unsupported_address`, `vault_external_sapling_recipient`, `vault_orchard_inflow`, `vault_sapling_new_funds`, `vault_one_time_address_verification_disabled`, `vault_consensus_branch_expiry`, `vault_expiry_out_of_range`, `vault_unreviewable_memo`, `unsupported_request`, `unsupported_version`, `one_time_address_verification_disabled` |

### Network switch reservation order

On Android, switch reservation precedes the OS root borrow; on iOS, `VaultStore.swift` reserves `storageGate.reserveOwner()` and binds the base cache before starting `protectedRelay.beginSwitch`. Specifically, Android (`AndroidWalletSession.kt`) begins the credential work ticket and calls `relay.admitBound` before reserving `ScopeKind.NETWORK`, whereas iOS (`VaultStore.swift`) reserves `storageGate.reserveOwner()` first, binds the current base cache via `vault_network_bind_current` on its worker queue, and then begins the credential work ticket and calls `protectedRelay.beginSwitch`.

### One global privacy host

Each platform has one native privacy host for the Flutter UI, including credential entry, passphrase entry and recovery screens. It manages the cover and coordinates release with Rust through the Ready protocol. Android sets `FLAG_SECURE`. iOS uses a secure field as a capture shield and reports capture events.

### Recovery-word display boundary

During creation, Flutter receives an ordered [list of 24 words](../app/lib/core/native/word_display_contract.dart) under an authorized, capture-shielded native session. Lock, backgrounding and detected capture revoke display. Flutter drops its word references when the display ends. iOS screenshot notifications arrive after capture.

### Backup quiz boundary

Setup binds the backup display and quiz choices to the generation and revision of the live draft. Rust verifies quiz answers. No post-setup word export exists in the mobile ABI, JNI or platform channels.

### Signing cleanup notice

Signing completes into a response that Rust can redisplay. Hiding the response, cancelling a new scan and ending the entire round are separate operations. Lock fences access immediately. Cleanup waits for outstanding work, and Flutter releases transient views on revocation. See [QR presentation lifetime](QR_TRANSPORT.md#qr-presentation-lifetime).

## Validation and signing

Before approval, `vizor-vault-core` validates the PCZTs against the selected account, network and pool policy and derives the review, including claimed post-quantum ownership. `vizor-vault-store` checks the observed review binding on approval. With the seed unlocked, it revalidates the exact members and review and calls core to prove all claimed post-quantum keys before any member signs. The response carries the transaction signatures, round digest and aggregate review hash.

Vault exports at most one post-quantum key (`ACCOUNT_QR_PQ_KEYS = 1`, index 0 only). `MAX_PQ_KEYS = 10` is the protocol decoder bound. [Key verification](../crates/vizor-vault-protocol/PROTOCOL.md#quantum-safe-keys) is separate from decoding.

## QR messages

Vault exchanges three typed Protobuf messages in binary QR frames (account, signing request, signing response) defined in [PROTOCOL.md](../crates/vizor-vault-protocol/PROTOCOL.md). Receive addresses use plain text QR codes. Vault includes the [account name (key 21)](../crates/vizor-vault-protocol/PROTOCOL.md#account) in every account QR.

## Auto-lock lifecycle

Rust owns auto-lock deadlines, passphrase-account closure, managed Lock and retirement epochs. Native hosts supply OS lifecycle and presence facts and execute Lock and close effects. The [session contract tests](../crates/vizor-vault-mobile/tests/session_contract/) exercise the public ABI. Three held-authorization cases are ignored there and covered by crate-private tests.

## Vault keyboard and PIN keypad preferences

Vault keyboard (`vaultKeyboardRead` / `vaultKeyboardWrite`) and PIN keypad shuffle (`pinShuffleRead` / `pinShuffleWrite` / `pinShuffleSetupRead` / `pinShuffleSetupComplete`) are non-secret, app-wide presentation preferences routed over `com.keplr.vizor.vault/app_appearance`. They control only the credential-entry input surface and never alter custody, attempt budgets, or validation semantics, and store no wallet, credential, or secret data.

## App language

Flutter messages live in `app/lib/l10n/` (`app_en.arb` is the template; Korean is edited in `source/app_ko.arb` and built by `scripts/generate-korean-arb.py`) and are read through `l10n` in `app/lib/core/l10n/vault_l10n.dart`. The copy modules in `app/lib/core/copy/` choose a message from typed state. The language follows the device's own order of preference until someone picks one (`appLanguageRead` / `appLanguageWrite` over `com.keplr.vizor.vault/app_appearance`); an unsupported device language, and Traditional Chinese, show English. A change rebuilds the tree in place, so the open flow, focus and typed input stay and native is not asked to unlock or cancel.

The biometric prompt and the iOS capture notice are drawn natively from `Localizable.xcstrings` and `res/values*/strings.xml` in the same stored language. The operating system alone chooses the language of its permission dialogs and of its own words around a biometric prompt. `scripts/check-localization.py` compares the catalogs, native copy and locale declarations, and rejects display text written into Dart. Test cases for resolving a language are shared by the three implementations in `fixtures/app/language-resolution.json`.

## App appearance

Flutter and the native hosts support `system`, `light` and `dark` through `ThemeMode`, iOS `overrideUserInterfaceStyle` and Android `AppAppearance`. The `com.keplr.vizor.vault/app_appearance` methods `appAppearanceRead`, `appAppearanceWrite` and `bootstrapPublicState` use Rust appearance tickets (`vault_appearance_begin` / `vault_appearance_finish`). The iOS launch screen uses system appearance. The first window waits up to 50 ms (`launchReadBudget`) for the stored preference and falls back to `system` pending the channel read.

[App-wide presentation preferences](SECURITY.md#app-appearance-and-presentation-preferences) contain no wallet identity or secrets. Vault-specific names and avatars belong to encrypted custody.

## Private work cleanup registry

Native operations register private-work tickets in Rust so managed Lock and retirement epochs can drain active work and retain sticky cleanup faults until exact acknowledgement.
