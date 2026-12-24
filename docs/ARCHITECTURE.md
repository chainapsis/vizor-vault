# Vizor Vault Architecture

Boundary contracts between Flutter UI, Android/iOS native hosts, and Rust crates (`vault-protocol`, `vault-core`, `vault-store`, `vault-mobile`). Implementation details live in source and tests.

## Responsibility boundaries

- **Vizor Wallet (untrusted online host)**: syncs chain state, builds PCZTs, generates proofs, and broadcasts signed transactions.
- **Vizor Vault (offline signer)**: owns custody, parses and validates requests, renders authoritative reviews, and signs approved immutable requests via QR only.
- **Rust (`vault-protocol`, `vault-core`, `vault-store`, `vault-mobile`)**: owns wire codecs, transaction validation, review derivation, secret custody, session/auto-lock state, and C/JNI ABI.
- **Native hosts (`app/android`, `app/ios`)**: own OS keystore/Keychain root protection, biometrics, camera/QR framing, privacy cover, and direct native ABI calls to Rust.
- **Flutter (`app/lib`)**: renders UI from opaque native handles and verified review DTOs; never holds seeds/spending keys or recomputes admission/signing authority.

### File size and ownership

Place new responsibilities in separate files by ownership boundary. When modifying an already large file, either extract a cohesive subsystem or justify in review why the change belongs to the existing owner.

## Coordination ownership

### Native owner relays

Rust owns the phase of the one round currently active for signing. In `crates/vault-mobile/src/round_api/mod.rs`, `ActiveRoundPhase` tracks preparation, review, approval, authorization and signing. A published request has separate retirement and terminal cancellation tokens.

For credential, settings, setup, switch and reveal operations, `RustOwnerRelay.kt` and `RustOwnerRelay.swift` drain notifications by reading the matching Rust ticket again. Native hosts perform OS work and report the claimed revision. Rust supplies the retry delay and decides when cleanup has released the owner. A terminal acknowledgement must wait for release, including when a reveal is closed before its first read. A confirmed storage or cleanup fault blocks further custody use even if cancellation follows.

### Operation-scoped credential boundary

Every sensitive action opens a native operation-scoped credential ticket. Flutter submits credentials once per step via `verify` or `commit`; no per-key secret channel calls are allowed. Stale tokens are rejected and retries require a fresh token.

### Exact operation wire

`packet_schema.rs` generates fixed JNI framing for Rust and `VaultNativePackets.kt`, with C header layout checks and cross-language vectors in `packet-sentinels.json`. Run `python3 scripts/check-dependency-pins.py` to verify dependency pins.
Native admission and refusal codes are owned by Rust (`vault_native_status.dart` generated from Rust, checked by `scripts/check-native-status-table.py` and `scripts/check-native-refusal-names.py`):

| Group | Codes |
| --- | --- |
| Shared admission/storage | `vault_native_status`, `vault_busy`, `vault_inactive`, `vault_cancelled`, `vault_denied`, `vault_expired`, `vault_unavailable`, `vault_storage`, `vault_custody_missing`, `vault_custody_corrupt`, `vault_network_mismatch`, `invalid_argument`, `invalid_vault_inventory`, `vault_native`, `vault_already_exists`, `vault_missing`, `vault_corrupt`, `vault_not_empty`, `vault_wallet_full` |
| Presentation | `vault_phrase_interrupted`, `vault_screen_capture_active`, `vault_screenshot_taken`, `vault_recovery_screenshot_exposure`, `vault_recovery_interrupted` |
| Biometric policy | All exact entries of `biometricPolicyChangeCodes` in `biometric_policy_change.dart` |
| Signing | `vault_invalid_input`, `vault_binding_mismatch`, `vault_signing_failed`, `vault_camera_permission`, `vault_resource_limit`, `vault_unsupported_request`, `vault_unsupported_version`, `vault_round_continuation_unavailable`, `vault_unsupported_address`, `vault_external_sapling_recipient`, `vault_orchard_inflow`, `vault_sapling_new_funds`, `vault_one_time_address_verification_disabled`, `vault_consensus_branch_expiry`, `vault_expiry_out_of_range`, `vault_multiple_external_recipients`, `unsupported_request`, `unsupported_version`, `one_time_address_verification_disabled` |

### Network switch reservation order

On Android, switch reservation precedes the OS root borrow; on iOS, `VaultStore.swift` reserves `storageGate.reserveOwner()` and binds the base cache before starting `protectedRelay.beginSwitch`. Specifically, Android (`AndroidWalletSession.kt`) begins the credential work ticket and calls `relay.admitBound` before reserving `ScopeKind.NETWORK`, whereas iOS (`VaultStore.swift`) reserves `storageGate.reserveOwner()` first, binds the current base cache via `vault_network_bind_current` on its worker queue, and then begins the credential work ticket and calls `protectedRelay.beginSwitch`.

### One global privacy host

A single native privacy host arbitrates the privacy cover, screenshot/capture detection, and Ready-protocol release across Flutter and native secret screens.

### Recovery-word display boundary

Recovery-word display runs under an authorized native session with capture shielding; words are delivered individually on demand and revoked immediately on lock, background, or screenshot.

### Backup quiz boundary

Setup delivers individual backup words under a generation and revision bound to the live draft. Rust verifies quiz answers. No post-setup word export exists in the mobile ABI, JNI or platform channels.

### Signing cleanup notice

Cancelling, locking, or completing a signing round immediately retires native signing state and notifies Flutter to drop transient review views.

## Validation and signing

`vault-core` validates PCZTs and signing rounds against the selected account and network, enforces pool policy and PQ ownership rules, derives immutable review structures, and signs only the exact approved request digest. Post-quantum account export obeys the single-key restriction (`ACCOUNT_QR_PQ_KEYS = 1`, index 0 only); `MAX_PQ_KEYS = 10` remains the protocol decoder bound.

## QR messages

Vault exchanges three typed Protobuf messages in binary QR frames (account, signing request, signing response) defined in [PROTOCOL.md](../crates/vault-protocol/PROTOCOL.md). Vault includes the [account name (key 21)](../crates/vault-protocol/PROTOCOL.md#account) in every account QR.

## Auto-lock lifecycle

Rust owns auto-lock deadlines, hidden-context closure, managed Lock, and retirement epochs (verified by `crates/vault-mobile/tests/session_contract/`). Native hosts supply OS lifecycle/presence facts and execute the returned Lock/close effects.

## Vault keyboard and PIN keypad preferences

Vault keyboard (`vaultKeyboardRead` / `vaultKeyboardWrite`) and PIN keypad shuffle (`pinShuffleRead` / `pinShuffleWrite` / `pinShuffleSetupRead` / `pinShuffleSetupComplete`) are non-secret, app-wide presentation preferences routed over `com.keplr.vizor.vault/app_appearance`. They control only the credential-entry input surface and never alter custody, attempt budgets, or validation semantics, and store no wallet, credential, or secret data.

## App language

Flutter messages live in `app/lib/l10n/` (`app_en.arb` is the template; Korean is edited in `source/app_ko.arb` and built by `scripts/generate-korean-arb.py`) and are read through `l10n` in `app/lib/core/l10n/vault_l10n.dart`. The copy modules in `app/lib/core/copy/` choose a message from typed state. The language follows the device's own order of preference until someone picks one (`appLanguageRead` / `appLanguageWrite` over `com.keplr.vizor.vault/app_appearance`); an unsupported device language, and Traditional Chinese, show English. A change rebuilds the tree in place, so the open flow, focus and typed input stay and native is not asked to unlock or cancel.

The biometric prompt and the iOS capture notice are drawn natively from `Localizable.xcstrings` and `res/values*/strings.xml` in the same stored language. The operating system alone chooses the language of its permission dialogs and of its own words around a biometric prompt. `scripts/check-localization.py` compares the catalogs, native copy and locale declarations, and rejects display text written into Dart. Test cases for resolving a language are shared by the three implementations in `fixtures/app/language-resolution.json`.

## App appearance

Appearance supports `system`, `light`, and `dark` modes across Flutter (`ThemeMode`) and native hosts (`overrideUserInterfaceStyle` on iOS, `AppAppearance` on Android) via `com.keplr.vizor.vault/app_appearance` (`appAppearanceRead`, `appAppearanceWrite`, `bootstrapPublicState`), gated by Rust appearance tickets (`vault_appearance_begin` / `vault_appearance_finish`). iOS draws its launch screen in the system appearance, so the first window reads the stored theme before its first frame, waits at most `launchReadBudget`, and otherwise starts in `system` until the channel read. Native hosts persist only non-secret presentation preferences (`Application Support/vault-presentation-v1/` on iOS with `FileProtectionType.complete` and backup exclusion; app-private `SharedPreferences("vizor_app_appearance")` on Android excluded from backup and device transfer), preserving zero secret or wallet-identity persistence outside native custody.

## Private work cleanup registry

Native operations register private-work tickets in Rust so managed Lock and retirement epochs can drain active work and retain sticky cleanup faults until exact acknowledgement.
