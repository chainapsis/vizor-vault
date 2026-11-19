# Offline Signer Security and Operations Baseline

Naming: the user-facing product name is Vizor Vault and the internal name is Vault. Seal was a tentative working title; the current Dart package, native crates and symbols use the `vault` technical namespace; Vault-prefixed design components share that namespace. A display-label change does not change the Android application ID, iOS bundle identifier, custody identities or QR wire format. Namespace changes require their own build, linkage and application verification.

This document defines design and verification requirements alongside the Rust reference and [synthetic mobile prototype](G2_MOBILE.md). Native recovery, one-use signing and platform protected-store/coordinator components exist. Ordinary, multiple-recipient and independent-batch software lanes have synthetic-custody evidence at their recorded revisions; actual QR pixels and retained PCZT material are independently verified. The earlier bounded PoC source review and separate partial-range private-companion scan do not establish repository-wide audit closure. Runtime, final-artifact, release, distribution and physical acceptance remain outstanding.

## Current multi-wallet authentication boundary

The [multi-wallet storage contract](MULTI_WALLET_STORAGE.md) supersedes historical
single-record OS-authentication policies below. No wallet action requests OS
credential UI through BiometricPrompt, CryptoObject or a device-passcode
Keychain ACL. iOS Keychain queries use a fresh, never-evaluated LAContext with
`interactionNotAllowed = true` solely to prohibit credential UI.
Prepare has a separate, advisory-only screen-lock configuration check:
Android `KeyguardManager.isDeviceSecure` and iOS
`LAContext.canEvaluatePolicy(.deviceOwnerAuthentication)` (never `evaluatePolicy`).
Only `passcodeNotSet` means not set on iOS; other unavailable results stay unknown.
This public check is not custody authentication, key protection or setup admission.
Connection advice uses existing Android settings only; there is no new network or
Bluetooth permission and no iOS network monitor or radio reader.
The Android Root64 envelope remains hardware-backed StrongBox/TEE but requires
no user authentication. iOS uses nonsynchronizing
`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, with no requirement that the user
has set a phone passcode. Neither platform signs Zcash transactions inside that
hardware boundary. Device-bound storage and application passcode verification
are distinct controls; this intentionally removes hardware-enforced per-use
phone-credential authentication.

After each deliberate review approval, and for recovery-word viewing, a native
six-digit keypad verifies the exact selected wallet. Rust requires a durably
reserved shared-budget attempt, exact selection/session binding and a one-use
intent-bound read grant before returning any secret material. Another wallet's
PIN cannot authorize the selected action. No secret or PIN crosses Dart. Changes
of network, hidden-passphrase context, QR visibility preference and account QR
have no OS prompt. Deletion and passcode changes re-enter the selected wallet PIN.

An occupied store exposes only the native passcode keypad at entry. It cannot
start wallet setup or disclose capacity through an unauthenticated add action.
Adding another wallet requires an already opened wallet and the Settings action
at the trusted Flutter controller boundary; that action locks the selection
before setup. An empty store retains the ordinary Welcome create/restore flow.
No keypad callback or Flutter entry result offers a
second setup route. This UI admission boundary does not change authentication,
storage formats or the shared attempt budget.

Native setup survives mere inactive presentation, including Control Center;
actual background, phone lock or capture still conceals/discards according to the
existing security lifecycle. Existing ACL/auth-required keys are not migrated.
Hardware enforcement, power-loss durability and real-device behavior require
separate current acceptance. See [Apple's Keychain classes](https://support.apple.com/guide/security/keychain-data-protection-secb0694df1a/web)
and [Android's independent authentication flag](https://developer.android.com/reference/android/security/keystore/KeyGenParameterSpec.Builder#setUserAuthenticationRequired(boolean)).

### Accepted wallet-entry limitations

If every stored wallet passcode is forgotten, the app offers no route to create,
restore or delete a wallet. Reinstalling is the remaining app-reset route; funds
still require the recovery words on a prepared signer. Starting empty after
reinstallation is a source-derived expectation, not a verified physical-device
result. With app files removed, iOS `IOSMultiWalletFileStore.classify` in
`app/ios/Runner/MultiWallet.swift` classifies a surviving root without
`wallets.bin` as `rootOnly`, and `observation()` reports empty. Android
`inspectInventory` in `MultiWalletStore.kt` retires unused remnants when the
root record and occupied document are absent, then reports empty. This does not
claim that uninstall erases Keychain/Keystore material or make reinstall an
automatic repair for a storage failure.

Adding starts only from an opened wallet's Settings action. That action opens
Welcome without retiring the selection; Back returns to the same Settings.
Welcome Create/Restore first reads public capacity. Only then does native
atomically transfer the exact Rust selected-wallet action into a keyless,
post-lock, one-use setup ticket. Both native recovery entry paths must claim it
before showing words in an occupied store; locked inventory alone grants no
setup authority. Rust occupied kind-6 reservation also consumes that same ticket.
Active passphrase context support is preserved; pending/closing context cannot
issue authority. No setup token crosses Dart and no persisted format changes.

Pending setup has no new wall-clock expiry. Explicit flow exit, actual
background/phone lock, selection replacement and process death revoke it.
Cancellation after native recovery begins also revokes it and requires numeric
entry before adding again. The existing finite native action/drain deadlines
and shared attempt budget remain unchanged. Only an exactly acknowledged
charged duplicate-PIN result returns authority to that same admitted flow.

Anyone who knows one wallet passcode can still use Settings to fill remaining
slots and infer prior occupancy from how many additions succeed. They can remove
their own added wallets. Capacity is checked at Welcome Create/Restore (not the
Settings row), rechecked under the native owner before transfer, and checked
again at final add. Early full refusal preserves the opened source and returns
to Settings; a late refusal after locking returns to numeric entry. Stored
wallets and the authenticated document are never replaced to admit setup.

## Same-scan native camera image

A scan may retain at most one bounded, inert preview image in native RAM while
its exact neutral admission transfers to the selected route. This image grants
no input or key authority and is not called hidden. No image, texture token or
new presentation identity crosses Dart, storage, logs or accessibility. Its native
lease binds the logical id, admission/view/generation, native epoch, viewing and
storage root, and one selected handle. Source input still reaches actual CLOSED
before the original one-use stop and rendered-hidden adoption. The existing
selection delivery acknowledgement stays before the selected route commits.
An exact selected native first-presented frame retires a multipart image; ready
review/address content instead needs the matching rendered-content absence
receipt before its actions are enabled. A stale frame, receipt or cleanup cannot
act on a successor. Terminal and lost-reply cleanup join image concealment,
detachment and pending image/video work before hidden receipts or root release.
The image stays under the native privacy cover and is discarded on lifecycle,
capture, error or cancellation. Allocation bounds apply before copying, including
temporary images; the existing finite camera-start budget is not renewed.
See [QR transport](QR_TRANSPORT.md#native-scan-presentation-handoff). Synthetic
raster tests do not establish actual device presentation or optical continuity.

## Optional QR auto-close boundary

QR wall-clock closing is OFF by default; exact native owners and privacy/cleanup
barriers remain mandatory. The app-wide setting and storage/authentication
commit rules are in [QR presentation lifetime](QR_TRANSPORT.md#qr-presentation-lifetime).
Existing exchanges/continuations never change policy when the setting changes.
Untimed review/display retains no seed or spending key. Protected reads,
authentication and signing still have a finite 120s action cap. Recovery and
passphrase input, authentication-retry-ready state and successful phrase display
have no app timer; their explicit protected actions and cleanup budgets remain
finite. Account QR remains a
viewing-only disclosure after explicit button acknowledgement, with no wallet
PIN or fresh OS authentication. Turning the
setting OFF uses the same exact native preference commit boundary as enabling.
Neither direction requests authentication or reads custody material.

## Experimental one-time address verification

One-time address verification is an explicit Vault Settings opt-in and defaults
to OFF. Its non-secret preference uses native presentation storage; it grants no
custody access. Missing, unreadable or unfinished preference state cannot enable
the native policy. A durable pending marker precedes a value change and is removed only
after native policy publication. Once that marker is durable, an interrupted
change returns OFF on the next launch; a write failure before that point keeps
the previous acknowledged durable preference and reports a setting error. A successful final unlink with uncertain directory durability is
reported as committed, with a possible conservative OFF after power loss.
The account QR is independent of this preference and carries no capability
field. No feature words participate in account identity or paired contexts.
Changing the preference requires no reconnect. The Vault decides whether to accept each
request. With the setting OFF, native validation rejects one-time address
metadata before review, authentication or signing, including requests from an
already paired Companion. Unknown request formats are also rejected before
review. Enabling preserves the same
transaction, receiver, nullifier, change and signature checks; it does not enable
blind signing or one-time-note voting. Standard signing and voting remain
available independently. Account identity, request binding and wire versions
remain unchanged. The unconfirmed derivation-domain reservation prevents a
formal release claim; physical acceptance is reported separately.

## Explicit wallet removal authorization

Opening removal instructions or its native confirmation does not authorize deletion.
The native flow re-enters the currently selected wallet's six-digit passcode,
with the shared durable attempt budget and fresh OS protected-root access.
Another slot's valid passcode cannot remove the selected slot. The mutation
binds wallet ID, slot generation and document generation, and preserves every
other slot byte. The root key is not deleted when one wallet is removed.

Native confirmation, exact writer/ACK ownership, foreground and cleanup fences
remain authoritative. Cancellation before commit removes nothing; a durable
commit must drain to its truthful terminal receipt. Lost or uncertain writes
never claim cancellation. Dart accepts only the exact removed receipt and
shows the same close-and-reopen screen regardless of remaining occupancy.
It neither enumerates slots nor infers successful removal from an empty hint.
No locked/forgotten slot can be deleted without first opening and re-entering
its own passcode. Physical authentication, durability and deletion assurance
remain separately unverified.

The detailed current protected-root, encrypted-slot and retry contract is
[MULTI_WALLET_STORAGE.md](MULTI_WALLET_STORAGE.md). Historical single-seed record
layouts and creation journals described below are not read, migrated or used
as fallback by this unreleased multi-wallet format.

## Assets and trust assumptions

The protected assets are the spending seed and keys, the recipient, amount, and fee the user approves, and ownership of receiving addresses. The online Vizor app, the computer, QR input, and transport summaries may be malicious or modified. The threat model also includes resource exhaustion through malicious QR input.

The supported mobile OS and boot chain, the native authentication UI, the offline signer's executable code and review UI, entropy used during seed generation, and the initial installation trust path are trusted foundations. The offline signer does not promise a trustworthy display or seed confidentiality after compromise of the general-purpose OS. A separate device and offline communication do not eliminate supply-chain trust.

A UFVK is not data for public internet distribution. It does not grant spending authority, but it exposes transaction-viewing capability, so the account QR must be shared only with the Vizor instance the user intends to pair.

## Platform design principle and protection floor

**Optimize for the native Android and iOS security models.** Keystone is a benchmark for PCZT interoperability, complete transaction review, and reliable QR transport. Its secure elements, PIN flow, firmware distribution, or dedicated-device operating assumptions are not requirements for the offline signer. Public protocol reuse and product identity are separate decisions.

The proposed common floor is an outcome rather than a particular chip: device-bound, platform-enforced protection at rest; passcode authentication enforced on each secret-access intent; one immutable request or ordered bundle per signing authorization; plaintext confined to a short native/Rust lifetime; exclusion from cloud backup and device transfer; and a defined invalidation/recovery path. Each supported platform profile must substantiate those outcomes on named devices and OS builds. Neither platform provides a hardware-trusted display of the Zcash transaction.

The priorities below are design recommendations, not verified device capabilities or settings that can be switched after authentication fails. G2 selects and records a profile before creating a vault, including its protection claim, authentication choices, limitations, supported devices, and failure/recovery behavior. A device that cannot meet the floor is unsupported for seed creation or custody. There is no automatic weaker/software fallback.

| Area | Android recommendation | iOS recommendation | Limit or tradeoff to validate |
| --- | --- | --- | --- |
| At-rest custody | Automatically use a measured StrongBox AES-GCM wrapping key, otherwise a separately measured TEE key; retain the actual selected profile | Prefer a device-only WhenUnlocked Keychain item; do not add a second Secure Enclave wrapper without a concrete benefit | Hardware boundaries differ. Plaintext Zcash keys still reach native/Rust memory |
| Per-intent authentication | Native selected-wallet passcode, durably charged shared attempt and one-use Rust read grant; hardware wrapping key requires no OS authentication | Same selected-wallet passcode/read-grant boundary; device-only WhenUnlocked Keychain without an ACL | Per-use phone-credential enforcement is intentionally absent; compromised native/OS code is outside this assurance |
| Recovery-word input | Native system-keyboard entry with no personalized learning, suggestions, autofill or content capture | Native system-keyboard entry with an app-wide third-party-keyboard block and correction, spell checking, smart punctuation, OS autocomplete, autofill and state restoration disabled; optional local BIP39 dictionary suggestions | The system keyboard, accessibility services and a compromised OS remain exposure paths |
| Sensitive display | `FLAG_SECURE`, overlay/touch defenses, and background cover | Background snapshot cover and supported recording/mirroring detection | iOS screenshot notification is after capture; do not claim screenshot prevention or equivalent platform guarantees |
| Backup and migration | No-backup blob storage plus manifest/extraction exclusions | Device-only Keychain class, nonsynchronizing items, and audited app-file exclusions | Actual backup, transfer, invalidation, update, and reinstall behavior needs device evidence |
| Offline enforcement | Inspect final APK permissions, dependencies, and runtime behavior | Inspect effective entitlements, dependencies, and runtime behavior | Neither app controls all OS/radio activity; iOS has no general INTERNET permission switch |
| Installation and maintenance | Compare verified pre-seed installation and offline APK sideload lanes | Compare pre-seed store installation and eligible signed-app lanes with their launch/expiry rules | Custody support does not establish viable offline distribution or maintenance |

## Platform custody candidates and approval

Flutter is the confirmed shared application and UI layer for Android and iOS. It is not a secret-custody boundary. The spending seed, recovery phrase, decrypted key material, and platform cryptographic objects must not enter Dart state, a Dart method channel, or Flutter serialization. Each platform uses a bounded native custody adapter—Kotlin with Android Keystore on Android, and Swift with device-only Keychain on iOS—and passes only an opaque operation handle, nonsecret review data, and final status to Flutter.

No device support claim is confirmed yet. The recommendations above prioritize the investigation; G2 must measure the exact devices and OS versions before selecting a supported custody profile.

### Historical single-record Android profile

Android setup automatically prefers measured StrongBox. If StrongBox is absent or fails its profile checks, a separately measured TEE profile is an approved default; no user profile choice is required. StrongBox has a stronger isolation boundary than TEE, so the selected profile remains explicitly recorded and displayed rather than presented as equivalent protection. Both profiles must satisfy the actual key and hardware-enforced authentication floor described below. Software-backed, unknown or unverifiable protection and Android 11 or earlier remain unsupported for persistent seed custody. Runtime measurements do not establish physical device acceptance. See [Android Keystore](https://developer.android.com/privacy-and-security/keystore).

One candidate design encrypts the seed with AES-GCM using a non-exportable hardware-backed AES key. AAD binds the vault schema, account, and fixed Mainnet custody domain, and every encryption uses a fresh IV. The ciphertext, IV, and tag are stored atomically in the app-specific `noBackupFilesDir`. The implementation must inspect the generated key's actual security level and hardware-enforced authentication properties instead of relying only on a feature flag. The automatic setup policy selects available measured StrongBox first, then available measured TEE. It never substitutes an unmeasured or software key, changes an existing record’s profile, or retries a failed persistent-key operation under another profile. The actual persistent key must still match its recorded profile at creation and every read.

Every transaction binds its fresh seed decryption to an auth-per-use cryptographic operation authorized only with the phone’s PIN, pattern or password. Use the authenticated `Cipher` through `BiometricPrompt.CryptoObject`, rather than treating a successful login callback as permission to use an unprotected key. Check the exact API/OS combination: authenticator combinations differ on older Android versions. Transaction review performs no protected read: it uses the viewing-only identity installed by the distinct cold-entry protected read. Biometric authentication and an app PIN do not replace device-credential key-access enforcement. See [Android authentication and auth-per-use keys](https://developer.android.com/identity/sign-in/biometric-auth).

Android Keystore and StrongBox do not perform Zcash signing. The decrypted seed and derived keys appear in native/Rust memory during signing.

The Android encrypted-store component verifies the selected StrongBox or TEE level on the actual persistent key at creation and every read, including AES-256/GCM/no-padding, generated/nonexportable origin, exact authentication types, hardware enforcement and auth-per-use validity. It requires the same Cipher object prepared for the operation; a boolean authentication result is insufficient. A native coordinator binds the framework BiometricPrompt to that Cipher. Flutter launches native recovery controls through a bounded channel. The isolated emulator lanes exercise native components and the Flutter setup handoff with synthetic custody; they do not establish real Keystore authentication.

The ciphertext record is exactly 119 bytes: domain marker, version, selected profile, 12-byte IV and 96-byte AES-GCM ciphertext/tag protecting the 80-byte native record. AAD binds the domain, version, selected profile, package and fixed Mainnet/account-0 custody profile. Android durably publishes a `PREPARED` owned-creation journal before generating the wrapping key. After exact CryptoObject authentication, native confirmation and network validation, the foreground lifetime commit atomically replaces it with an `AUTHORIZED` journal containing a random transaction ID, exact profile and fixed Mainnet custody domain, the encrypted record and its SHA-256 digest, and the exact 16-byte expectation marker. No plaintext or seed is journaled. Startup reconciliation runs only while the process storage owner and creation lock exclude another app writer. Its ownership boundary is the app-private, current-UID directory plus that exclusive writer and the journal's random 256-bit transaction name; it does not defend against a hostile concurrent same-UID filesystem writer. Kotlin descriptor inspection closes before the native publisher independently reopens and validates the same basename, so this is not a held-descriptor or inode-CAS rename guarantee.

Before a fixed creation journal exists, startup and creation retry may reap only exact lowercase `.creation-<64-hex-transaction>.prepare.tmp` files under the reserved owner and creation lock. This pre-key temporary never authorizes a wrapping-key operation. The complete bounded candidate set (at most 256 directory entries and 64 creation temporaries) is inspected before deletion: app-owned private regular single-link files, no-follow descriptor inspection, no larger than one journal, with the same named inode rechecked before unlink. Initial journal files are created with restrictive permissions before the first write. A fixed journal, malformed or unexpected creation name, unsafe metadata, links, oversized files or a changed inode prevent this orphan cleanup. It does not inspect or mutate a wrapping key, ciphertext or expectation; existing custody classification stays unchanged. Removal still refuses every creation artifact until native reconciliation has completed.

Within that boundary, `PREPARED` can remove only a strict private, current-UID, single-link `.creation-<exact transaction>.update.tmp` no larger than one journal before rolling back its exact key; blob or marker temporaries are impossible in this state and block unchanged. `AUTHORIZED` is the durable source for the exact ciphertext and marker. If the fixed target is absent, reconciliation may discard a strict private, current-UID, single-link blob or marker temporary no larger than its target at the exact transaction name, then recreate it from the journal. This includes a short write and a full-size mismatched unfinished write; direct publication has no such repair authority. Unsafe metadata, links, oversized files, unexpected names, fixed-target mismatches, malformed journals and unrecognized orphan custody are preserved and fail closed. Startup may resume only after current key-policy, journal digest, fixed blob and marker checks. `vault.expected` remains the unique commit point, and a matching stale journal is deleted last.

Temporary ciphertext and expectation files are forced to storage and atomically published with Android API 30's `renameat2(RENAME_NOREPLACE)`, followed by directory sync and readback. The fixed target enum permits only `vault.bin`, `vault.expected` and the initial `vault.creation.pending`; it validates the target-specific source prefix and exact size. The publisher rejects symlink sources, incorrect size, foreign ownership, multiple links and group/other permissions, and preserves every existing target, including a dangling symlink. An unavailable primitive fails closed. Android's [app SELinux policy prohibits hard links](https://android.googlesource.com/platform/system/sepolicy/+/fa3eb773ce45c9c1a38a579f31799ffc00b85952/private/app_neverallows.te); the host JVM hard-link adapter is test-only and cannot be selected by a default production constructor. Initial directory setup syncs the parent before any wrapping key can be generated. Failures after authorization preserve the key for bounded reconciliation; failed or unconfirmed rollback surfaces a storage fault. Existing key-only, blob-only and corrupt states are never regenerated or overwritten automatically. JVM tests use Java AES and synthetic native adapters for these storage/policy paths. A separate isolated emulator component lane exercises the actual JNI publisher; neither lane establishes hardware authentication or Android power-loss durability.


The Android coordinator uses a serial worker for preparation, decryption and signing, and a shared admission generation for generic Rust and camera dispatch. Custody admission permanently invalidates the preceding camera ownership without resetting the immutable review about to be signed. Each authentication callback must identify the same operation, current foreground ticket and exact Cipher. Cold entry and shared signing may bridge the framework credential Activity transition only after Dart acknowledges the exact native operation and one-use transition token. That token is one-use, retains its original deadline through cleanup and grants no key-access or signing authority. Native-only creation, signing and phrase intents instead match their own exact credential ticket and busy phase. A matched Android ticket covers at most one pause and one stop in order; duplicate, unrelated, destroyed or expired transitions retire it. Completed-END cannot remove the original result deadline or authorize another transition. Hidden content remains covered, and any result waits for the current foreground owner. User departure, detachment, expiry or explicit revocation retires the intent; a later resume cannot revive it. A prompt being open or the UI saying authorizing is insufficient. Actual framework and device lifecycle ordering remains a physical validation gate.

Signing requests retain their exact native buffer and operation ownership through transient inactivity behind the privacy cover. Actual background, explicit discard and captured-policy expiry remain terminal. Account-export display keeps its separate native concealment and lease rules and opens no authentication prompt. Terminal paths erase owned buffers and retire the exact draft/lease; signing also retires its prompt. Only explicit OS authentication cancellation before signing can return to the same immutable review, after the native authorizing lease has been consumed and worker/credential cleanup has drained. Reapproval creates a fresh one-use lease and prompt without extending the original review deadline. Other cancellation causes cannot grant that retry. Known absence statuses confirm terminal retirement, while unknown/internal/transport results latch a custody fault without global reset. Other operation types retain their separately defined reset/admission rules. Failed cleanup blocks further custody and surfaces a storage fault. Cleanup and answer erasure run after an already-running native worker, rather than racing its borrowed secret arrays. JVM tests exercise these callback/worker orderings with synthetic adapters; framework authentication and OEM lifecycle behavior still require emulator/device measurement.

The native Android recovery editor owns bounded mutable dictionary-index, prefix and answer buffers. It never assembles a recovery-phrase String or exports a phrase to Flutter. Creation, restoration, confirmation editing and dice entry have no app deadline or countdown. Actual final Protect/restore submission creates one platform work ticket capped at 300 seconds. Rust separately starts a fresh subordinate 300-second confirming bound when the pending draft is admitted to confirmation; that native bound cannot extend the original platform authority, and unchanged base-install, credential-handoff and cleanup limits may end work sooner. The recovery surface does not acquire or restore a screen-on flag, so phone auto-lock remains authoritative. Rejected admission leaves draft cancellation with the editor and cannot cancel an existing signing/export operation. Once admission succeeds, cancellation waits for the coordinator's terminal native/worker cleanup result; pending cleanup blocks replacement custody, and uncertain cleanup remains a storage fault before another draft can be created.

The Android recovery modal is mounted over the existing Activity and consumes background touches and Back. It accepts direct system-keyboard input only in the native secret boundary, sets no-personalized-learning and no-suggestions input policy, and excludes autofill and content capture. Each entered word is validated against the BIP39 dictionary and the completed phrase must pass its checksum. Recovery words never cross Dart or a MethodChannel, and the view hierarchy does not restore secret input. Secure-window and obscured-touch policies belong to the Activity. Cancellation hides words immediately but retains modal ownership through asynchronous cleanup. Android app-owned accessibility nodes and events must not publish recovery words, typed prefixes, contextual dictionary suggestions or passphrase contents on any supported OS version. Keep nonsecret ordinal labels and controls available. API 34+ sensitive-view metadata is additional filtering, not attestation of a service declaring itself an accessibility tool. This deliberately prevents TalkBack from reading actual words or contextual suggestions; blind users may be unable to independently back up, verify or restore through this UI. The system keyboard, OS speech and a compromised OS remain outside this app-owned semantic protection. iOS VoiceOver word-reading behavior is separate and is not removed by this Android policy. The test-only component package restores a public fixture through the controls, compares explicit account export, obtains a fresh JNI signature, verifies the original PCZT independently, and checks delivered-buffer erasure and cleanup-fault admission. Its synthetic AES key/authentication prompt is excluded from the production APK and proves no Keystore or framework authentication guarantee.

### Historical single-record iOS profile

The iOS profile stores the seed as a nonsynchronizing Keychain item using `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly` with `.devicePasscode`. It does not permit Face ID or Touch ID. The historical single-record `ios-keychain-device-passcode` contract admitted one canonical Mainnet version-3 record; the current root/slot contract is defined in MULTI_WALLET_STORAGE.md. Its complete protected payload is validated before explicit native derivation for the selected transaction network. Version-1 and version-2 protected items are outside the unreleased product contract and are not queried, moved, deleted, migrated or surfaced as warnings. Noncanonical custody domains fail validation; request NetworkId checks remain independent of the fixed custody domain. See [Keychain accessibility and access control](https://developer.apple.com/documentation/security/restricting-keychain-item-accessibility).

Authorize the actual `SecItemCopyMatching` retrieval after review with a fresh `LAContext`, no intentional authentication reuse window, and immediate context invalidation on completion or cancellation. A standalone `evaluatePolicy` success followed by unprotected item access is insufficient. Apple's example demonstrates protected item retrieval, but its optional authentication reuse is not the offline signer's transaction policy. Verify prompt/reuse behavior, passcode and enrollment changes, reboot, update, backup/transfer, uninstall/reinstall, and offline relaunch on supported devices. See [Accessing Keychain items with Face ID or Touch ID](https://developer.apple.com/documentation/localauthentication/accessing-keychain-items-with-face-id-or-touch-id).

Keychain data protection already uses Secure Enclave-backed protection. An additional Secure Enclave-generated P-256 wrapping component is deferred unless it mitigates a specific attack beyond the selected Keychain policy and justifies added failure/recovery complexity. It cannot import an arbitrary Zcash seed or perform Orchard/Ironwood signing. Document the exact operation and plaintext boundary before adding it; never market Zcash signing as Secure Enclave-resident. See [Keychain data protection](https://support.apple.com/guide/security/keychain-data-protection-secb0694df1a/web) and [Secure Enclave keys](https://developer.apple.com/documentation/security/protecting-keys-with-the-secure-enclave).

LocalAuthentication verifies the user; it does not approve transaction contents in hardware. As on Android, the software boundary must bind the displayed review and the signature to the same immutable request, and one authentication result must not authorize a different or later request.

Both native signing coordinators require the originating request's monotonic deadline; authentication cannot renew it. The trusted caller captures the deadline before request intake and propagates it unchanged. Before protected retrieval, the fixed native begin result must have a nonzero token on success or a zero token for a documented failure. A known rejected handle cannot reset another current review. Unknown/malformed begin results have no confirmed exact lease and block further custody with a storage fault, without a broad-reset fallback. Tests distinguish those admission failures from retirement of an already accepted lease. The shared approval route now propagates this deadline through the same native owner. Software evidence does not establish real OS authentication.

The native iOS store implements one fixed Generic Password identity in the default app access group, with the passcode-set device-only class, `.devicePasscode`, nonsynchronizing storage and the data-protection Keychain. Creation uses only `SecItemAdd`, with a noninteractive context: an existing item is never updated, pre-deleted or automatically repaired. Each protected read creates a fresh context with zero requested reuse and a purpose-specific reason. Its single `SecItemCopyMatching` requests both attributes and data. Every identity, retrieval and inventory query fixes `kSecAttrSynchronizable=false`, excluding synchronizable items from matching. An absent synchronizable attribute in the returned dictionary relies on that query constraint; CFBoolean false and CFNumber exact zero are accepted, while true, nonzero and malformed values are rejected. Before any purpose primitive, the remaining returned attributes must match the fixed service/account, passcode-set device-only accessibility, policy marker and access-control object type, and contain the exact bounded record as CFData. The CFData is borrowed directly; it is not copied into a Swift seed array or `Data`. Public APIs do not inspect the opaque ACL flags: the distinct creation policy and marker establish the intended contract, while actual enforcement still needs device evidence. OS-managed CFData cannot be promised to zeroize. The adapter exposes no plaintext getter or generic authenticated callback.

Generic Rust dispatch and native custody admission share a lock and generation, invalidating both queued commands and queued results from before custody starts. Confirmation and protected retrieval run outside this lock; the exact foreground ticket and authoritative final Protect/restore platform deadline gate the synchronous noninteractive item addition. Recovery input has no draft deadline. The platform action deadline is capped at 300 seconds and uses a monotonic clock that includes sleep, independently of UI timers. Rust's separate maximum-300-second confirming clock starts only at pending-to-confirming admission and cannot extend the platform ticket. Background invalidates the authentication context before Rust reset. Only the interval while the exact protected Keychain copy is blocking can preserve intent through temporary scene inactivity; results wait for an active scene, and another interruption after the copy returns cancels them. The OS does not identify an inactivity cause to this code. Prompt/lifecycle behavior still needs device measurements.

An explicit viewing-key export or completed signing response retains its exact Rust allocation inside the coordinator. Signing readiness exposes no raw CBOR; conversion exclusively moves that buffer to its serial worker, then clears it before QR-matrix publication. Presenters borrow retained display allocations without a production `Data` copy or caller-owned close operation. Discard, background and expiry invalidate retained handles and release the one-use signing lease. Accepted signing retirement verifies only exact-lease abort, without global reset; exports and drafts retain their separately guarded reset rules. The terminal cleanup result reaches its acknowledgement; duplicate callbacks in one inactive interval cannot trigger an independent reset. Cleanup remains busy while a running worker finishes, and owned answer erasure is queued behind that worker. Failed cleanup latches a storage fault and prohibits replacement custody. Successful cleanup is not acknowledged before native ownership and borrowed buffers have been retired.

The native iOS recovery modal accepts direct system-keyboard input while the app-wide keyboard policy blocks third-party keyboards. Correction, spell checking, smart punctuation, OS autocomplete, autofill and state restoration are disabled; local BIP39 dictionary suggestions and a unique-prefix completion remain inside the native editor. The secure iOS text-input configuration suppresses dictation; a native-only drawing shows the active prefix and dim completion. Only Return, Space or an explicit suggestion accepts a word. The numbered grid reads individual native indices on demand and creates no second phrase buffer; its editable restore review performs no protected read or draft derivation before the existing Restore wallet action. Each entered word is validated against the BIP39 dictionary and the completed phrase must pass its checksum. Words remain inside native custody and never cross Dart or a MethodChannel. Native word and confirmation buffers are erased on terminal paths. A black shield starts visible, and the modal creates a draft only after a safe, active presentation. It rechecks capture, foreground and attached window/scene immediately before exposing content. iOS 17 and later observe [scene capture traits](https://developer.apple.com/documentation/uikit/uitraitcollection/scenecapturestate); iOS 15–16 observe the attached scene's [screen capture state](https://developer.apple.com/documentation/uikit/uiscreen/iscaptured) and its change notification. Unknown or captured state, screenshot notification, inactivity and unexpected disappearance terminate the session. Words and accessibility content are hidden before dismissal transitions and remain hidden through asynchronous cleanup. A cancelled transition cannot resume the secret editor or permanently retain admission. These signals do not prevent screenshots or establish capture detection latency; physical recording/mirroring measurements remain required. Trusted accessibility services can read individual words, and OS compromise remains outside the protection claim.

After all 24 restored words are entered, the native editor exposes each numbered word for individual correction. Editing preserves the other 23 indices and stays untimed while foreground and current; a replacement must remain in the BIP39 dictionary. Confirmation cannot begin while a word is being edited. Cancel, lifecycle retirement and terminal cleanup erase the edit position and owned word buffers. No phrase or edit buffer crosses into Flutter.

Both native recovery presenters reserve custody admission, invalidate preceding camera/generic ownership and bind any fallback reset to the current Rust admission generation. An explicitly rejected native draft begin cannot reset an existing owner. A stale editor may abort only its exact draft; without current reset ownership it reports a terminal storage fault and preserves a replacement. Revisiting words retains the exact untimed draft and challenge; it does not create or refresh a work ticket. Flutter launches native recovery through its engine-scoped presenter. Simulator tests use a test-target-only synthetic Keychain adapter with actual UIKit controls and native recovery/signing, rather than claiming OS authentication. Test adapter construction, capture overrides and race hooks are excluded from Release. The separate iOS whole-app lane verifies ordinary signing with synthetic custody and actual response pixels; physical custody acceptance remains unverified.

### Shared native-memory boundary

The decrypted seed and derived keys appear in native/Rust memory during signing on both platforms. The implementation must zeroize buffers it owns, minimize copies and lifetimes, and clean up on errors and cancellation. It cannot promise complete deletion of every runtime, FFI, or OS copy, or deletion against a compromised OS.

The native adapter passes borrowed secret bytes or an opaque native session directly across the narrow Rust ABI. Android must define JNI lifetime and copy behavior; iOS must define Swift and C-ABI ownership, copy, and destruction rules. Secrets must not take a Kotlin-to-Dart-to-Rust or Swift-to-Dart-to-Rust route. Recovery-phrase entry and display, JNI or Swift/C FFI, UI snapshots, and exceptions are all part of the secret-data flow.

Locking, backgrounding, timeout, and cancellation must clear secrets and pending approval state in the mobile implementation. Seed generation and signing use a trusted native OS CSPRNG. The host and QR payload cannot choose seed entropy or cryptographic signing randomness. A host-supplied request ID is only a transport binding and is not that entropy or an authorization mechanism. Deterministic synthetic seeds and RNGs exist only in tests and the test host. Seed creation, recovery, and recovery-phrase viewing are secret-access operations and require their own approval and cleanup paths.

Recovery phrases are entered and displayed in platform-native UI and never cross Dart. Android direct typing disables personalized learning and suggestions and excludes autofill and content capture. iOS direct typing uses the system keyboard while an app-wide policy blocks third-party keyboards; correction, spell checking, smart punctuation, OS autocomplete, autofill and state restoration are disabled. Local BIP39 dictionary suggestions are optional: a complete valid word can be accepted with the system keyboard's Space, Next or Return action. Both platforms retain native BIP39 dictionary and checksum validation, clipboard blocking, protected screenshot and recent-task behavior, and available overlay or UI-redressing defenses. The documentation must state what accessibility services, the system keyboard, screen capture, and the OS can still expose. Android controls such as `FLAG_SECURE` are not evidence of equivalent iOS behavior. These controls do not guarantee confidentiality after OS compromise and do not justify routing secrets through Dart.

Recovery and passphrase fields request password-input semantics to suppress standard keyboard dictation. iOS uses [secure text entry](https://developer.apple.com/documentation/uikit/uitextinputtraits/issecuretextentry), with a native-only drawing of the active recovery prefix and its uncommitted unique completion; accepted words and local BIP39 suggestions stay native and visible. It ignores dictation-result callbacks as a secondary insertion guard. Android retains password/visible-password input types and requests the LatinIME/Gboard `noMicrophoneKey` private option. [Private IME options](https://developer.android.com/reference/android/view/inputmethod/EditorInfo#privateImeOptions) are implementation-specific hints, not enforcement against arbitrary keyboards. Rejecting recognized text cannot undo prior audio processing; OS voice/accessibility services and a compromised keyboard or OS remain outside this protection claim.

On Android, combine secure-window policy with obscured-touch rejection and supported overlay suppression; `FLAG_SECURE` alone is not an overlay defense. On iOS, cover sensitive UI before the background snapshot and respond to supported recording/mirroring state. An ordinary screenshot notification arrives after capture. Do not use undocumented secure-text-field tricks as a protection guarantee. Apply display privacy to account export and transaction review as well as recovery words. See [Android tapjacking defenses](https://developer.android.com/privacy-and-security/risks/tapjacking), [iOS background snapshots](https://developer.apple.com/documentation/uikit/preparing-your-ui-to-run-in-the-background), and [iOS screenshot notification](https://developer.apple.com/documentation/uikit/uiapplication/userdidtakescreenshotnotification).

## Bootstrap inventory

The native `vaultInventory` query provides only a fixed state and, for a locked record, its known protection-profile identifier. It does not retrieve a spending secret, initialize a vault, generate/delete a key, reset a session, repair storage or launch authentication. Lifecycle/admission changes discard queued inventory results. The shared app's inventory service cannot authorize custody or signing.

An iOS noninteractive attributes query can still encounter the protected item's authentication policy. `errSecInteractionNotAllowed` (`IOS-K03`) is only an exact-custody candidate requiring protected validation; it does not establish healthy metadata, policy or viewing readiness. A cold candidate can enter the existing cold unlock. `vaultInspect` performs the single protected attributes-and-data read and viewing installation described below; it does not authenticate a preliminary attributes query. Its fresh zero-reuse context, original 120-second lifetime and counted storage owner bound the read. The strict returned metadata, record, expectation and selected policy are checked, owned plaintext is cleared and borrowed CFData released, then the storage root closes before viewing readiness is committed. Temporary exact OS-prompt inactivity waits for foreground delivery; actual background cancels a pending install and drains the worker. No storage lock spans the prompt. Diagnostics expose fixed codes only, and normal Unlock vault retry screens omit them.

Navigation uses the current process viewing owner; Dart keeps no inventory-authentication cache. Passive observations occur at cold entry, after a protected-storage operation, on actual foreground return and at an explicit retry. Closing a keyless scan or unused consent screen does not inspect storage. Temporary busy/inactive observations preserve the current surface and last verified public snapshot and retry only at a real cleanup or lifecycle event; unknown cleanup and concrete storage failures remain blocking. A validated iOS Ready context may tolerate passive K03 only for the same custody generation and expectation that passed the combined protected read. Concrete missing, mismatched, unsupported or provider-fault observations must still fail closed. Background revokes private operations and conceals content without discarding an otherwise valid process viewing context or scheduling another entry authentication. Returning from account, phrase, address or signing pages therefore performs no extra protected read. Each new secret-access intent retains its own protected retrieval and validation.

Native recovery launch accepts empty or stored-but-locked inventory and rechecks foreground/admission state before presentation. Only the trusted Flutter controller restricts addition to the opened-wallet Settings action, which locks before setup; native launch does not independently enforce that prior-open requirement. Flutter supplies only a version, mode and exact platform profile. Native storage enforces that profile without fallback; a runtime probe never grants key access. A completion status does not become a vault until fresh inventory observes the matching locked profile. The running Flutter controller also retains the first established profile: a later empty or differently protected inventory blocks setup and key-access routes until an exact matching public observation returns. This in-memory guard supplements the durable native expectation; it is not persistent custody attestation. Failed observations or terminal cleanup faults block setup. Android creation success is delivered only after the serial worker closes its prepared resources and retires the cleanup count; immediate post-creation inventory must observe an idle coordinator. Cancellation during that drain waits without aborting an already consumed draft, and dispatch/cleanup failure reports a sticky storage fault. Recovery remains native through cleanup/dismissal; neither its token nor any phrase/confirmation buffer enters Flutter. App-level physical acceptance stays pending after both runtime setup and emulator/simulator tests.

| State | Meaning before protected retrieval |
| --- | --- |
| `empty` | Both the installation expectation and exact native custody are absent; no inspection failure was converted to absence |
| `locked` | The valid installation expectation, public storage structure and key metadata match the exact creation profile; payload integrity and authentication remain untested |
| `missing` | A valid installation expectation remains but all corresponding custody components are absent |
| `inconsistent` | Custody exists without an expectation, a paired component is absent, or the stored profile, key policy or public Keychain metadata does not match |
| `corrupt` | The expectation, bounded file structure/header, required file attributes or provider decode result fails validation |
| `unavailable` | The platform could not complete inspection without interaction, or the provider failed |

A durable native `vault.expected` file records that this installation completed current custody creation. The unreleased product accepts only the single canonical platform contract: Android bound-storage envelope version 2 or iOS device-passcode identity version 3, both protecting canonical plaintext payload version 1. On iOS, the historical `vault-v1` directory name and the expectation codec's internal format byte `2` are unchanged storage identifiers for the current identity; they do not denote legacy protected items and must not be renamed or re-encoded. The expectation contains no seed, address, account identifier or wallet-derived hash. Inventory reads it without creating directories or files. A corrupt or unreadable current expectation fails closed before custody inspection. A provider failure still overrides an otherwise missing current record; errors are never treated as absence. Current custody without its matching expectation is inconsistent. Noncurrent platform identities are not queried, moved, deleted, migrated or surfaced as warnings. A generic missing or corrupt current observation never authorizes repair or network conversion. Only the exact owned-creation transaction described below may finish interrupted publication before fresh inventory.

Android stores it alongside the encrypted record under `noBackupFilesDir/vault-v1`. The directory and file must be app-owned and private; the fixed-size regular file must have one link and is opened without following symlinks or blocking on special files. After durable blob publication, an exclusive new-file write persists the expectation and syncs both file and directory, then revalidates it. A partial write remains corrupt. The process-wide creation lock also covers inventory and this publication. Failure after blob publication preserves both wrapping key and ciphertext; it never rolls them back to an apparently empty installation.

iOS keeps the expectation under Application Support `vault-v1`, with [complete file protection](https://developer.apple.com/documentation/foundation/fileprotectiontype/complete) and [backup exclusion](https://developer.apple.com/documentation/foundation/urlresourcevalues/isexcludedfrombackup) set and verified on both directory and file. Before `SecItemAdd`, iOS durably publishes an 80-byte `vault.creation.pending` journal with a domain, version, fixed custody domain/profile, random nonzero transaction ID, state and checksum; it contains no key material. Native confirmation advances `PREPARED` to `AUTHORIZED` durably before adding the canonical protected item. After `SecItemAdd` succeeds, a protected, excluded same-directory `.creation-marker-<UUID>.tmp` file is synced and published with `renamex_np(RENAME_EXCL)`, followed by directory sync and readback validation. The exact journal is deleted last. The shared storage lock serializes noninteractive inventory and creation across native queues. Protected Keychain retrieval never holds that lock through authentication. Failed or uncertain expectation publication preserves the Keychain item and any published expectation. Creation succeeds only after the complete storage sequence succeeds; cleanup uncertainty remains a process-sticky custody fault.

On startup, iOS reserves the process storage owner/use and shared storage lock before reconciling that journal. `PREPARED` rolls back only with no marker and no known current Keychain identity. `AUTHORIZED` with no current item/marker retires only its journal; with exactly the canonical Mainnet bound version-3 identity and no marker it may finish marker publication, and with the exact created marker and identity it may delete the completed journal. Mismatched current markers, corrupt fixed journals and ambiguous current states stay preserved and blocked. An interaction-required query is only evidence of item presence here: fresh normal inventory and authenticated protected retrieval still enforce all original policy and payload checks. K03 never becomes a verified locked observation or signing authority.

Before fixed-journal publication, exact private `.creation-<nonzero-64-hex-transaction>.prepare.tmp` files may be retired even when empty, short or corrupt; a fixed matching `PREPARED` journal similarly permits retiring its incomplete authorize temporary before the swap. Complete transitions and post-swap residue require the exact decoded transaction, fixed Mainnet custody domain, state and protection attributes. Creation-marker temporaries may be retired only with the exact canonical Mainnet `AUTHORIZED` journal and an absent or exact created marker. Candidate sets are bounded and validated before mutation; no-follow current-UID/private/single-link/size and named-inode checks preserve unsafe or foreign current files. The verified protected private parent permits retirement of a pre-protection temporary cut, not promotion of that temporary into durable custody. A markerless current Keychain item without this exact journal is never claimed or deleted automatically. These are exclusive-app-writer recovery rules, not protection from a hostile same-UID writer or measured physical power-loss durability.

The current Simulator reports no protection attribute after the system setter, so the production file store refuses creation there. Debug-only component/app test constructors explicitly substitute per-inode protection observations; they still call the system setter and retain actual file/permission/link/codec, backup-exclusion, sync and no-replace operations. A separate production-constructor test requires refusal when the actual protection attribute is missing. Release excludes this protocol, initializer and adapters; no nil-value fallback exists. Simulator success does not establish complete-file-protection enforcement.

Both protected stores require a valid matching expectation before authentication and recheck it on successful authentication before native secret use. This is installation safety metadata, not hardware/ACL attestation, account identity, rollback protection or proof of erasure. Removing all app data can remove the expectation too; it cannot distinguish that from a fresh installation. On iOS, an item that survives app removal while the expectation disappears is inconsistent. The user may explicitly retire that fixed current item through the same native final confirmation and device-passcode authentication. Removal rechecks marker and creation-journal absence, deletes only the known current Keychain identity, and independently verifies absence before returning empty. It never reconstructs a marker or silently claims the item; other malformed or uncertain states stay blocked. Actual uninstall, backup/transfer, locked-file behavior and update continuity require separate physical-device acceptance. No deletion API is introduced here. A future explicit retirement must first remove and verify absence of custody, then remove the expectation last and verify absence; it must never clear the expectation to make a damaged vault appear empty.

Android inspects the existing fixed blob through a no-follow, nonblocking descriptor. It requires a regular 119-byte file owned by the app, one link and no group/other permissions, then reads only the 11-byte public header. It compares the selected profile with actual key metadata without initializing a Cipher. Ciphertext/tag integrity and correspondence with the wrapping key remain unknown until authenticated AES-GCM retrieval. See [KeyInfo](https://developer.android.com/reference/android/security/keystore/KeyInfo).

Passive inventory reads metadata only and never establishes seed integrity or signing authority. Android checks the exact stored key policy and bounded ciphertext/expectation metadata; iOS uses a noninteractive attributes query and validates its device-passcode policy marker, fixed identity, public access-control type and accessibility. Public APIs do not attest the internal ACL flags. The marker records the creation contract, not hardware or ACL attestation. An interaction-required result is not authority to show Home. The process viewing owner must also be Ready for the same custody generation. A supported stored vault with no cold attempt returns the fixed `vault_authentication_required` error. Initial Dart loading may dispatch `vaultInspect` once. Cancellation, denial or expiry requires an explicit Unlock vault retry; resume and host recreation do not schedule another automatic protected read. A stale context after a custody fault is not a fresh-cold fallback. Missing or mismatched current metadata fails closed. Earlier protected-item versions have no bootstrap, inspection, warning, migration or removal route.

## One custody record and derived networks

The app starts Mainnet on every cold process. Full selected-wallet Lock clears viewing caches and selection authority while preserving the current process network choice. The device-protected root and selected encrypted slot supply both transaction networks through their standard ZIP32 coin types. Root/slot validation precedes native derivation; a request cannot choose custody decoding, retag a payload or select a different key namespace. Earlier single-record and Testnet-build identities are not inspected, migrated or adopted by the unreleased current format. New slots use the explicit current process network; an empty store cannot switch or pre-authorize Testnet.

Cold-process entry installs Mainnet viewing data only. After a same-process Lock, entry derives the explicit current process network. The first uncached switch to the other network reads the same protected root and selected slot with one device-credential authentication, validates generation and source identity, derives the target context and erases owned seed/spending buffers. Two bounded base viewing slots may remain in process memory. Cached network switches use no protected read; UFVKs are never persisted or exposed to Dart. Account QR disclosure uses only a bound selected viewing snapshot and cannot borrow hidden spending authorization. Its native lease checks account, network, generation, activation epoch, exact presentation owner and original lifetime.

A passphrase wallet remains the same hidden wallet across networks. Opening it authenticates once and derives hidden views for already-authorized networks. First Testnet entry also derives the active hidden target during that same read. The existing native passphrase session is retained for fresh approved signing, while no seed/spending key is cached. Actual background/lock or explicit close drains claims and drops both hidden views and the passphrase. Authentication-related inactivity does not itself close the session.

Successful activation publishes only after target readiness and exact owner/worker/render barriers, advances the activation epoch and invalidates old request/presentation authority. Failed or cancelled staging preserves prior selection and still-valid response deadlines. A true shared-custody fault invalidates both network caches and remains blocked. Successful whole-wallet removal confirms key/file absence and first resource closure before clearing all caches and resetting the empty selection to Mainnet with a new epoch. Cancelled/failed/unconfirmed removal never resets selection or permits setup. Signing remains freshly authenticated and revalidates the selected network/account/request digest; recovery-word viewing remains separately authenticated. Software evidence does not establish physical custody, OS enforcement, optical exchange or update safety.

## Process viewing identity and fresh signing

Cold entry uses one actual protected read, not an attributes-only authentication or a preliminary login. Native `begin -> prepare -> erase/release -> commit` installs a viewing-only identity after native-owned seeds, entropy buffers, protected plaintext and temporary private derivation keys have been cleared and any borrowed OS-managed CFData released. This does not promise that the OS zeroizes its internal CFData copies. Creation and restoration use their already-owned final material through the same sequence and do not prompt again. The native process owner holds no storage root and exposes no generic getter, serializer or QR export to Dart.

One coherent derivation supplies the base viewing identity, the paired Orchard-plus-P2PKH account, and the separate TEX context. These forms are not interchangeable. Kind 9 carries only the paired account under one commitment; it has no separate Sapling viewing context. Standalone kind 1 remains Orchard-only and kind 6 remains the separate TEX extension. Full fresh-identity comparisons include network/account, the applicable Orchard and transparent public keys, paired commitments, seed fingerprint and TEX context. Matching only an account commitment is insufficient. Any Sapling spend or output, including zero-value and dummy outputs, is rejected before review, so no Sapling ownership or change key is retained for transaction classification.

An exact pending-install token and generation fence cancellation and late completion. Background retires an in-flight install but may preserve an identity already Ready. Request handles, approval leases, responses and displays retain their separate revocation rules. Actual custody replacement/removal or a confirmed fault invalidates viewing readiness; cancelling a removal preview does not. Viewing and session owners use only short `ViewingOwner -> SessionOwner` publication fences. Expensive validation and signing occur outside both locks, and stale generations cannot publish a review, consume an approval or publish a response.

Custody mutex poison is process-sticky and never recovered for admission,
approval, signing or publication. Explicit terminal cleanup alone may recover
poisoned contents to detach and erase every volatile draft, viewing identity
and hidden authorization. It acquires Viewing then Session, releases both
locks before dropping detached payloads, and drops draft material separately.
Worker destructors may recover the viewing lock only to finish drain accounting
after releasing their own payloads. In-flight claims erase their owned material
on final drop; cleanup still reports Internal rather than a successful safe-to-
resume state. No production path clears poison. A poisoned process requires
restart and fresh custody checks; this does not alter persistent custody.


Review and address verification consume the current viewing context without protected bytes. After Slide to sign, native code consumes the exact approval, performs one fresh credential-bound protected read, compares the entire fresh identity and generation, and revalidates every original PCZT and immutable binding before signing once. An ordered bundle is all-or-nothing and binds order and membership to its digest. All secret material is cleared before a response becomes visible. Missing/stale viewing context returns a fixed failure; it never triggers a lazy protected read.

Account QR reveal requires fresh acknowledgement through the reveal button, then reconstructs the unchanged account envelope from a bound native viewing-only claim without a wallet PIN, protected retrieval, or OS authentication. Recovery-word viewing remains a separate native protected intent. Software auth counters and simulator/emulator results do not prove physical OS-prompt enforcement or support for a phone model.

An explicitly opened passphrase wallet retains one zeroizing normalized
passphrase owner and a coherent viewing identity in native process memory.
Opening has a separate device-credential protected read; native code retires the
retrieved material before publishing the selected context. No spending seed is
cached for review. Each later signing approval performs its own fresh protected read, verifies
the retained base identity and exact selected authority, then retires the
temporary spending material before publication. Account-QR consent instead
claims only the selected viewing identity; it never clones the passphrase or
spending authorization. The base record and stored account commitment remain unchanged.

Native secure text fields pass bounded mutable UTF-8 directly to Rust; Flutter
receives only opaque correlation IDs, fixed context kinds and terminal results.
Owned input buffers are cleared on rejection and completion. Platform text and
keyboard frameworks remain trusted and may make copies that the application
cannot promise to erase. There is no clipboard export, persistent verifier,
hidden-account registry, saved passphrase or last-selected marker. Actual
background entry or lock retires the hidden context and drains its workers,
then leaves only the retained base viewing identity. The exact owned credential
sheet's temporary inactivity is distinct from background entry. Cancellation
and closure retain their native token until pending work is drained; an expired
opening status alone is not proof that cleanup completed. See
[the passphrase-wallet contract](DEFERRED_CUSTODY.md).

## Protected custody faults and recovery guidance

Public inventory and protected-record validation have distinct authority. Only the exact native `vault_custody_missing` and `vault_custody_corrupt` codes become a typed Flutter custody fault. Android emits them at protected store preparation, matching expectation rechecks, authenticated decryption and central record validation. iOS emits them at expectation rechecks, protected item absence/decode/shape checks and central `vault_custody_validate`. Both platforms validate the complete authenticated 80-byte record before installing a viewing context, exporting an account, showing a phrase or signing. Scan/review/address primitives use the already installed viewing identity and never retrieve that record themselves. Generic purpose-specific native status `1`, malformed output, rejected QR data and draft/creation failures remain operation failures; they do not prove stored-key corruption.

The app retains a confirmed custody fault for its running controller and blocks setup, account/phrase viewing, scans and signing. A later public `locked` inventory cannot validate protected bytes or clear that fault. Public observation failures can instead be inspected again and recover when the exact established profile is observed. No fault path deletes, overwrites, repairs or silently replaces custody. The retained fault is process-scoped, not a persistent identity or anti-rollback claim; reopening the app does not repair corrupt protected data.

Fault routing follows exact private cleanup. Flutter first removes private display data, waits for the required native retirement/dismissal and rendered-hidden acknowledgement, then presents storage status or guidance. Duplicate closes share cleanup; Back intent is preserved when it joins a failure-triggered account close. A typed terminal reply can arrive before or after that cleanup and still block its last operation. A new protected operation or route invalidates retired replies; opening public guidance does not. Cleanup uncertainty takes precedence in the explanation without discarding a separately confirmed custody fault. Private operations stay blocked, while public recovery guidance becomes available after the cleanup attempt settles.

Guidance distinguishes ordinary device/storage failure from possible recovery-word exposure. Ordinary failure keeps the existing backup and describes same-phrase restoration on another prepared offline signer. Possible exposure requires a fresh wallet with different words and a verified move before old custody is retired. If the old signer cannot authorize the move, its wallet first needs restoration on a separately prepared recovery signer. Words are entered only in native recovery UI, never in Vizor or a QR. The guide preserves the originating fault explanation, survives background/resume and returns to the originating storage status or Security section. It has no key access, deletion, migration, network or retirement authority. Verified native deletion and physical recovery acceptance remain separate requirements.

Occupied startup enters the native wallet passcode flow and OS-protected root access before Home. The resulting selected slot key and process viewing identity do not replace fresh OS authorization for signing or phrase viewing. Home, Settings reads, review, receiving-address verification and consented account QR disclosure use only the selected viewing/presentation authority. Actual background or explicit Lock retires it; fullscreen native presentation alone is not actual scene background. No biometric alternative is added. OS credential enforcement, reuse/invalidation and physical privacy still require named-device evidence.

### Deliberate local custody removal

Removal requires a distinct native final intent and never runs automatically after a storage fault. Android reserves the same process gate that excludes recovery, protected work, keyless sessions, private presentations and pending camera permission. Its serial preflight holds the verified existing directory and valid expectation identity through native confirmation. Cancel or background before confirmation changes no custody bytes; a committed attempt continues through lifecycle destruction while rejecting replacement work. Ciphertext/owned temporary removal and exact Keystore absence precede marker-last removal, final absence, actual modal detach and terminal receipt. No seed or protected read is needed. Unknown cleanup keeps custody blocked.

The Android process cache retains only an immutable status for an exact opaque id, plus any unverified native file resource after failure. Replaying that status does not consume it or affect a newer attempt. The iOS noninteractive fixed-item deletion and marker-last primitive retains exact directory and marker descriptors from read-only preparation through commitment, rejects replacement before touching Keychain and preserves a replacement marker after a partial deletion failure. Its custody coordinator captures an exact process-gate child before native begin or protected dispatch, retains it through display and drain, and blocks shared custody before reporting ambiguous native ownership. Bridge dispatch/observations, recovery preflight, private presentations, OS permission requests and detached camera shutdown share that gate. Borrowed presentation roots outlive coordinator cleanup; actual camera-stop children can outlive hidden ACK. The UIKit final-intent flow holds the exclusive reservation and original read-only prepared directory/marker through confirmation. Preconfirm cancellation or verified presentation unavailability changes no custody. Committed serial mutation survives lifecycle interruption; the flow alone owns descriptor close and retains the exact resource on close uncertainty. Actual dismissal and terminal callback drain precede release. The immutable process receipt supports exact replay without retaining an old controller or engine. Shared Flutter clears established custody and semantic faults only after an exact successful native removal receipt and a newly started empty inventory observation. Cancellation, absent attempts and malformed replies cannot authorize clearing. An ambiguous result retains the same opaque id for reconciliation; an observation interrupted by background is discarded and repeated after resume. Only the verified empty proof advances the old private-operation generations. Cleanup uncertainty is never cleared by this path; both parent and child cleanup gates are checked again after the observation. Software absence tests do not establish physical erasure, power-loss durability or Keychain/Keystore lifecycle guarantees on a supported device.

## Wallet-data privacy

iOS removal support details retain only the first failed phase of the exact
attempt and, when available, a raw Keychain OSStatus or native status number.
The phase is a fixed enum; payloads, attributes, addresses, seeds and provider
messages are excluded. This process-local diagnostic is shown only in the
support disclosure. It does not change authentication, ACLs, deletion policy,
cleanup barriers or the evidence required to report a wallet removed.

UFVKs, addresses, memos, PCZT/QR payloads, signatures, and correlatable request/review hashes are private wallet data even when they contain no spending secret. Do not include them in production logs, exception messages, diagnostics, analytics, remote crash reports, or OS state-restoration archives. Keep transient request data within the bounded session; any persistent account/vault metadata needs an explicit purpose, protection, and deletion rule. Debug fixtures and diagnostic artifacts contain synthetic accounts only.

Voting context openings, padding and blinding follow the same private-wallet-data
rule. Directly owned context fields, partial decode owners, parser scratch,
canonical encoding/digest buffers and retained request payloads have scoped
clearing, including rejection and cancellation. Explicit payload ownership
transfer requires caller cleanup. Upstream PCZT/role/SDK allocations lack a
complete erasure API; freeing them or guarding a final serialization does not
prove overwrite of earlier or nested copies. This is a disclosed native-memory
privacy limit, not a promise of complete heap or stack erasure. These fields
are excluded from Dart review and never become a new spending-key authority.


The encrypted selected slot retains setup origin/local `YYYY-MM` and an optional restored-wallet start choice. The setup month is not the original restored wallet's birthday. Rust resolves only the selected base/Mainnet slot into optional account key 22, using the same network, activation, viewing generation and retirement fences as its one-use viewing disclosure. No protected record or seed read is added. Hidden contexts never inherit the base month/height; Testnet omits the key. Metadata lookup failure is not stored unknown, and Dart reuses month text only when its selected session/network and preview height match the actual QR receipt. Birthday data is private wallet data: no production logs, diagnostics, analytics, or unprotected preference copies.

Account QR export requires an explicit reveal action explaining that the intended Vizor receives viewing capability and that the offline signer cannot revoke a copied UFVK. Show the minimum account data needed for compatibility; do not add stable device identifiers or remote attestation services by default. Camera frames and QR decoding stay on-device, with no runtime model download or cloud decoder. Audit the final Flutter, Rust, and native dependency graphs for telemetry and networking; an SDK's platform name alone is neither evidence of network use nor an exemption from inspection.

The shared account-reveal flow implements this warning and explicit reveal-button acknowledgement before a native viewing-only lease. It does not request a wallet PIN or OS authentication. It reconstructs the canonical Orchard-plus-transparent UFVK from the selected process identity, recomputes its bound commitment and checks the exact network/activation epoch, viewing generation, intent and original deadline before publication. It reads no seed or protected record and borrows no hidden-wallet spending authorization. An unavailable or stale viewing identity refuses disclosure without a prompt or fallback. No UFVK is persisted or delivered to Dart. Native conversion discards the temporary UFVK/CBOR export before delivering bounded QR matrices to Flutter. Matrices remain private viewing data. The original 120-second monotonic deadline includes native viewing export and rendering and is rechecked immediately before display publication. Native expiry/background/capture controls cover the display and retain its owner until Flutter removes the QR, observes a hidden frame and acknowledges the same opaque id. Failed cleanup blocks custody; a stale completion or cancellation cannot affect a replacement. Dart erases mutable owned payload/module copies, never writes into borrowed read-only engine buffers and does not promise erasure of codec copies or garbage-collected strings. Software raster decoding and synthetic-custody app tests do not establish real OS authentication or physical capture protection. iOS screenshot notifications remain post-capture.

One shared incoming native-channel handler parses versioned purpose/id revocations. Account and review-scan consumers subscribe separately and match their current exact operation. Service construction cannot overwrite another consumer's handler, and a delayed account revocation cannot hide a replacement account QR. Review-scan revoke and hidden ACK are distinct calls on both platforms: the native owner rejects pre-revocation ACK, retains terminal cleanup until the matching ACK and blocks replacement through that interval. The shared scan service does not serialize cancellation behind a protected start. Its UI/controller must still prove late-result suppression and hidden rendering before ACK; a mocked late service reply is not authentication or navigation evidence.

## Backup and recovery

The implemented native recovery profile uses 256 bits from the OS CSPRNG, English BIP39 with 24 words and an empty BIP39 passphrase. It derives a 64-byte seed internally, native-selected-network ZIP-32 account 0 and a standard Orchard+transparent UFVK. Setup and cold entry derive Mainnet only; Testnet derives explicitly after the first-entry protected read. This is an implementation default for the initial software profile, not supported-device acceptance. The exact dependency is `bip39` 2.2.2 with `default-features = false` and only its `zeroize` and `alloc` features. `alloc` resolves `unicode-normalization` 0.1.26 and `tinyvec` 1.13.3 with its `alloc` feature for standard Unicode NFKD; it does not enable `bip39`'s `std`, `rand`, or additional language lists. Words are still restored as 24 bounded dictionary indices without a phrase string. A bounded native-only NFKD passphrase owner supports the explicit memory-only hidden-wallet session. Opening it uses the exact native passphrase intent without OS authentication, immediately discards the base seed after deriving viewing contexts, and leaves no passphrase or derived-key disk record. Signing and recovery-word access require their own fresh selected-wallet passcode grants. See the [pinned API and source](https://docs.rs/bip39/2.2.2/bip39/).

[Ephemeral passphrase-derived wallets](DEFERRED_CUSTODY.md) retain the base
empty-passphrase recovery profile. Their non-persistence and retirement
requirements are separate from supported-device and physical acceptance.

Creation, restoration, backup confirmation and dice entry keep one random opaque native draft token without an app input deadline or countdown. Neither typing nor display activity creates or refreshes a work budget. The actual final Protect/restore action creates one authoritative platform ticket capped at 300 seconds. Rust starts its separate fresh maximum-300-second confirming clock only at pending-to-confirming admission, for ordinary, restored and dice drafts alike; this subordinate bound cannot extend the platform ticket, and narrower existing install/handoff/cleanup limits remain authoritative. Three distinct randomly selected word positions must be checked in Rust before the native UI reports backup success. The exact Rust draft owns a maximum of three verification attempts; mismatch attempts one and two retain it and replace the three positions with randomly selected positions disjoint from the immediately preceding set. A third mismatch erases its entropy and retires that exact owner. A correct third attempt succeeds. Check and final transfer compare all three answers with fixed work and no per-position result. Re-observing already-matched answers is idempotent without replenishing the budget, including after a correct third attempt; different complete answers invalidate the earlier proof and use only the remaining budget. Malformed/stale calls cannot alter a replacement. Show words again clears UI answers/success and returns through the same editor and Rust check with the current challenge positions. No protected-work clock starts during checking. Only a verified creation/dice draft can enter final Save, which independently rechecks answers and transfers material once; changed or unchecked answers cannot publish custody. Check statuses 24 (retry) and 25 (exhausted) are distinct from cancellation. A known exhausted native token is cleared before platform close, so its later cleanup cannot fall back to resetting a replacement. Backgrounding, lock/capture retirement, reset and exact cancellation clear input and discard pending or in-flight drafts; late confirmation cannot replace a newer draft. Recovery requests keep-awake on native word and wallet-start surfaces, including wallet start returned to from PIN entry, and releases the request when recovery completes or terminates. The signing request retains its separate original 120-second deadline. Native platform coordinators must also reject stale/background results before persistence or UI delivery.

The canonical plaintext vault record is exactly 80 bytes: an 8-byte domain marker, 2-byte version, 1-byte network identifier, 4-byte account index, 1-byte confirmed-backup flag, 32-byte entropy and 32-byte derived account commitment. Length, version, profile, confirmation and rederived commitment are checked on every load. This semantic binding does not provide encryption or authentication: Android authenticated encryption or protected iOS Keychain storage must protect the entire record. It must never be written as plaintext or passed to Dart. The current ABI can produce this record only after creation confirmation or checksum-valid restore completion. Native storage components protect it in Android ciphertext or iOS Keychain and dedicated native screens manage recovery words. Flutter handles recovery launch/status, fresh public inventory, deliberately revealed account QR, ordinary transaction approval/response and receive-address presentation. Protected phrase viewing is connected on both platforms through a separate one-use owner and native 24-word grid UI. Broader fault/retirement flows and physical custody remain outstanding.

Owned entropy, seed, index and payload buffers use zeroization. The pinned BIP39 mnemonic also zeroizes on destruction. Upstream spending-key types, runtime copies, OS-managed buffers and a compromised process remain outside a perfect-erasure guarantee. The public synthetic BIP39 fixture is distinct from the original raw-seed reference; no recovery or signing path treats entropy as that old raw seed.

The pinned zeroize 1.9.1 implementation relies on volatile writes for owned-memory
erasure, not its removed internal optimization barrier; see
[upstream PR 1535](https://github.com/RustCrypto/utils/pull/1535).
The owned-secret erasure regression must also run in the optimized release
profile. It checks initialized owned storage and move/allocation invariants,
not the erasure of compiler registers, OS copies, or freed memory.

iOS recovery and passphrase fields retain secure entry, no learning/correction,
no restoration and the app's third-party-keyboard exclusion. Their
[one-time-code content type](https://developer.apple.com/documentation/uikit/uitextcontenttype/onetimecode)
suppresses Password AutoFill classification but opts into code completion:
recent system-recognized verification codes may still appear as suggestions.
This is a residual keyboard-UI risk, not evidence of phrase synchronization or
storage. Recovery-word acceptance still rejects non-dictionary input; a
passphrase has no dictionary filter, so selecting a code changes its derivation
input. No documented content-type setting here
establishes both an absent Passwords strip and absent code suggestions on all
iOS versions. Actual device behavior remains a separate check.

The direct-native review primitive returns an opaque scan handle and borrows the process viewing identity described above; it accepts no protected-record bytes. Each bounded request retains its own immutable validation and generation binding. The native process identity outlives individual requests until custody invalidation or process exit, without persisting or exporting the cache. Owned spending material and temporary canonical UFVK strings are cleared before installation commits. The dependency's viewing-key and temporary decoded UFVK structures lack a complete zeroization contract; dropping them does not prove overwrite. Treat residual viewing-data memory as an audit constraint. Sensor-backed scanning and OS enforcement remain unverified.

The receive-address flow uses a separate one-use owner reserved before camera capture. Bounded, network-independent recognition freezes only a canonical candidate of at most 512 bytes; larger valid inputs receive guidance without truncation. Source-frame release and acknowledged capture shutdown precede verification against the current process viewing identity, with no protected read; Dart cannot select the camera purpose or replace the candidate. Verification uses the paired Orchard and transparent viewing account, preserves unsupported receiver coverage, treats a bounded transparent miss as inconclusive and rechecks the exact owner and viewing generation after derivation outside the mutex. Only a completely supported owned receiving address is whole-address verified. Native owners clear owned original-address copies after worker drain. Every terminal path confirms exact-handle retirement; malformed pre-admission inputs alone do not retire the owner. Unknown cancellation latches a custody fault. The presentation remains private until exact revoke, rendered hiding and a separate native ACK. The original deadline bounds scan through result, and background/capture/disposal suppress late output. Owned-buffer cleanup does not promise overwrite of immutable strings or framework/OS copies. Address verification cannot authorize spending or authenticate Vizor or a QR source. Current-source software tests and physical acceptance must be reported separately.

Android and iOS scan adapters keep the exact adopted handle through keyless native work and main-thread delivery, transfer it to the matching camera/review owner, and cancel only that handle on failure. Unknown delivery outcomes and unconfirmed exact cancellation block further custody rather than resetting an unrelated owner. Original monotonic phase limits and native privacy covers remain in force. Viewing-only review has no credential-transition exception; protected CFData borrowing or Cipher use occurs only in the separate cold-entry, first Testnet-entry, hidden-wallet opening, approved signing or recovery-word intent. Successful coordinator transfer releases its storage admission without resetting the adopted request owner.

iOS NativeBridge binds scans to exact native ids and camera view/handle/generation tickets. Scan and review are keyless; background, capture and expiry revoke them. Synchronous cover notification precedes camera shutdown, exact cancellation and the typed Flutter privacy event. A separate exact-id hidden-frame ACK is accepted only after revocation and joins terminal cleanup; early or stale calls cannot release a current presentation. Idle coordinator reset is suppressed for external scan/camera ownership. Unknown cleanup latches a fault and keeps the cover. Synthetic native channel/codec and parser tests exercise this composition alongside coordinator/C-ABI races. Actual hidden rendering, camera acquisition, framework authentication and per-device privacy remain separate evidence layers.

The offline signer provides a process for writing the recovery phrase on paper and confirming the backup. Cloud backup, device transfer, seed QR export, clipboard, share sheet, and automatic digital backup are excluded from the product flow.

On Android, `allowBackup=false`, legacy backup rules, data-extraction rules, and no-backup storage must be verified against the actual target SDK and supported OEM devices.

On iOS, G2 must verify the selected Keychain accessibility and access-control policy, backup and device-migration behavior, app update behavior, uninstall and reinstall semantics, and offline relaunch. `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly` is a candidate protection class, not evidence that every required lifecycle behavior is already proven. The offline signer must not assume that deleting the app reliably deletes every Keychain item, or that reinstalling the app safely restores access, without current platform and physical-device evidence.

App deletion, factory reset, secure-credential changes or removal, key invalidation, and authenticated-blob corruption may require the recovery phrase, depending on the verified platform lifecycle. The offline signer must not imply that copying ciphertext or a Keychain record to another device is a recovery method. The user restores the phrase on a newly prepared offline signer device, which establishes fresh platform custody. Completing the initial backup is not evidence of production readiness until the real recovery path has been verified on each supported platform.

## Offline app and offline device

The Android release APK removes unnecessary permissions and SDK integrations, including `INTERNET`, network-state, Wi-Fi, Bluetooth, NFC, and location access. It uses only the camera permission; wallet authentication is the native application PIN. Verification must inspect the final merged manifest, APK, and dependency graph.

The iOS build removes unneeded capabilities, background modes, URL handlers, networking code, and third-party SDKs. G2 must inspect the signed app's effective entitlements, embedded provisioning profile, linked frameworks, and runtime behavior. The design does not assume that iOS offers an entitlement equivalent to Android's absence of the `INTERNET` permission.

`scripts/inspect-ios-artifact.py` separately checks the unsigned release/AOT bundle. It requires the production executable/identity and camera purpose, rejects a Face ID purpose, requires no microphone/photo purposes, explicit file-sharing/document-opening exclusions, and no URL handlers, background modes, ATS overrides or document declarations. The exact Runner, App and Flutter image/linkage inventory must match the reviewed baseline; test custody/fixtures and duplicate Rust definitions are rejected. The checker records bundle and observed-source hashes and publishes a fresh report atomically after all checks pass. A stale success cannot survive failed collection.

Unsigned status requires the exact codesign diagnostic and absence of a top-level signature container/provisioning profile. Nested App/Flutter signature containers are inventory, not proof of authenticity. The current artifact gate passes at `aed1d2f0d027758a2595f4b1b0be3e07c1a50f3b`; its application sources are the previously verified `86d0eab` graph. Observed checkout hashes do not independently prove compile-source correspondence or reproducibility. System/Flutter linkage includes network-capable APIs, so this static result does not establish runtime isolation, signed entitlements, provisioning or distribution acceptance.

Runtime network observations must identify the exact artifact, process or app
UID, device boot, scenario, observation source and time window. The Android
test-emulator tool `scripts/capture-android-uid-network.py` reads cumulative
BPF app-UID counters without changing device or application state. It accepts
only task-owned test packages, rejects shared or changed UID/APK identities,
and retains only the selected UID counters and the complete dump's digest.
An absent UID is unavailable, not zero traffic. Compared snapshots must have
the same artifact, boot, UID and collector source, ordered nonoverlapping
windows and monotonic counters. Even a zero observed delta does not detect
attempted or blocked calls, prove physical radio isolation or establish trust
in the OS. This host test tooling does not add ADB or USB product transport.

On both platforms, nonessential components are not exposed, and the offline signer does not provide arbitrary deep-link, browser, share, or file-import paths. These restrictions define the app boundary. They do not block communication by the OS or other apps.

The device completes OS updates before seed generation, then operates as a dedicated signer with cellular service, Wi-Fi, Bluetooth, and NFC disabled where applicable. Airplane mode alone is not evidence that every radio is off. The offline signer does not promise that an ordinary app can enforce a permanently offline device.

G2 selects supported devices and defines and physically verifies the lock-screen, bootloader or secure-boot state, OS, and security-patch policies. Root or jailbreak detection is not an integrity proof, and bypassable heuristics must not be marketed as a guarantee.

Before making a supported-device claim, G2 must publish the tested model and OS build, required boot state and security-patch floor, patch-age or retirement policy, and the critical-advisory process for stopping signing and preparing a patched replacement device. Select those criteria from actual device support and threat evidence; this draft does not invent a universal safe offline lifetime. An offline app cannot discover a newly published advisory without an external operational process.

### Dedicated-device OS profiles

Stock Android/Samsung, a supported Pixel running GrapheneOS, and iOS require separate physical evidence. A [currently supported GrapheneOS Pixel](https://grapheneos.org/faq#supported-devices) is an additional candidate. Record the exact model, OS/build and patch levels, remaining complete firmware support, bootloader state and verified-boot identity. Compare the full GrapheneOS boot-key hash with the [official installation reference](https://grapheneos.org/install/web#verifying-installation). Optional local Auditor pairing is pre-seed device-integrity evidence; it does not replace native custody or add runtime attestation to the app.

Test the production-signed release/AOT artifact with Network permission denied and the selected USB-C, auto-reboot, memory-tagging and dynamic-code-loading controls recorded. [GrapheneOS protections](https://grapheneos.org/features) require actual Flutter, JNI/Rust, camera, recovery, authentication, signing and QR compatibility checks. A blocked protection profile remains unsupported until resolved; do not silently weaken the controls or substitute a debug/JIT build. Apply the same measured StrongBox/TEE floor and fresh selected-wallet passcode authorization.

Application lock, device screen lock and reboot/Before First Unlock are distinct observations. Screen relocking does not establish removal of all decrypted OS state; see [Apple Data Protection classes](https://support.apple.com/guide/security/data-protection-classes-secb010e978a/web). Verify intentional reboot, protected-record unavailability before first unlock and fresh reviewed authorization after unlocking. Owned-buffer cleanup does not establish deletion of OS-managed memory.

Application and OS updates need separate verified maintenance procedures. [GrapheneOS recovery sideload](https://grapheneos.org/faq#how-do-i-update-without-connecting-the-device-to-the-internet) introduces a USB/recovery boundary to measure; it is not QR product transport or accepted update continuity. Backup/transfer exclusion and replacement-device recovery remain required. Device generations, OS floors, passcode policy and retirement intervals derive from measured capabilities and firmware support rather than an article's suggested setup.

## Platform installation and updates

The first trust anchor, platform signing identity, artifact verification, dependency verification, reproducible builds, and signing-key operations are separate controls. A valid platform signature alone does not identify the official first install or prove a safe build.

G2 chooses the distribution lane independently of custody. Compare the platform-native options below before freezing tools or artifacts. Initial installation/launch verification may use connectivity **before seed creation**; maintenance must preserve the agreed offline custody model. A lane that requires reconnecting a seed-bearing device is unsupported under the current model, not an implicit exception. Custody hardware quality does not resolve distribution or expiry constraints.

| Candidate lane | Initial trust and tooling to evaluate | Offline maintenance question |
| --- | --- | --- |
| Android verified APK sideload | Independently pinned publisher identity, APK verifier, selected removable media, Package Installer | Can the specific device preserve vault/key continuity through verified offline updates? |
| Android official store before seed creation | Authentic publisher listing and platform store distribution | Is there a verified offline update path with the same package/signing identity, or is replacement-device recovery required? |
| iOS official store before seed creation | Authentic publisher listing and Apple distribution | Can initial activation, relaunch, and subsequent supported maintenance meet the offline model? |
| iOS eligible development/Ad Hoc lane | Registered device, profile/certificate, installer, launch-verification requirements | What happens without connectivity, after reboot, and at profile/certificate expiry? A temporary testing lane is not automatically a product lane |

The decision record for each selected lane includes eligibility, initial trust anchor, verifier/tool identity, required connectivity/media/host tools, signing/provisioning expiry, update and downgrade behavior, vault preservation, recovery, and the condition making the lane unsupported. A detached release manifest is required for a selected sideload design that relies on it, not imposed on every store or iOS route.

For direct sideload, one proposed trust-anchor path includes the offline signer's platform-signing and release-manifest public-key fingerprints in a previously trusted Vizor release and compares them with a separate official channel. This inherits trust from Vizor distribution; it is not independent hardware evidence. G2 must verify the actual channels, verifier, and key ceremony. No such Vizor release or tool exists in this bootstrap.

Before implementing that sideload lane, freeze the release-metadata manifest's canonical schema, detached-signature algorithm/key identity, artifact identity, version/protocol semantics, verifier identity, Vizor fingerprint location, and separate official channel. Provide repeatable commands and success/failure fixtures, including substitution of the verifier or first key through the same untrusted download source. This external signed artifact is not AndroidManifest.xml or an iOS provisioning profile.

### Android APK lifecycle

The Android sideload candidate is **pinned release identity -> APK and manifest verification on an online PC -> removable storage -> Android Package Installer -> media removal -> offline seed generation**. G2 checks whether the actual phone supports the selected media and installer. QR-only applies to product data exchanged between Vizor and the offline signer; package installation is a separately specified input. This candidate excludes connecting the seed-bearing device directly to an online PC or enabling ADB; it is not a universal hardware-wallet ceremony or a claim that every Android device supports the route.

The PC checks APK signature validity, an independently confirmed certificate fingerprint, the artifact hash, package name, and version. The release manifest records the APK hash and size, signer identity, version, protocol range, and source revision, and is signed by the separate pinned release-manifest key. A public key or hash first obtained from the same download page does not establish the identity of the official distribution.

Android updates retain the same package and certificate and use an increasing `versionCode`. Project policy increments `versionCode` for every release; Android's general update rule permits the same or a higher `versionCode`. Physical-device testing must confirm that a valid update preserves the vault and Keystore key and remains usable after reauthentication. The normal procedure rejects a different certificate, a lower version, or an invalid manifest or hash. The offline signer does not claim hardware anti-rollback after uninstalling the app and reinstalling an older release.

### iOS application lifecycle

iOS provisioning, installation, update, profile or certificate expiry, offline relaunch, backup or device transfer, and uninstall or reinstall semantics require a separate G2 procedure and physical-device evidence. Ad Hoc distribution requires registered devices and a provisioning profile. This draft does not promise that iOS can use the Android removable-media and Package Installer route, or that a provisioning choice permits permanently offline maintenance.

Apple documents PPQ launch verification for affected development/Ad Hoc profiles, a temporary seven-day offline profile, and an extended-validity request process for longer offline environments. These are constraints on those lanes, not proof that every iOS distribution class needs periodic connectivity. G2 must verify the exact profile/team conditions and offline launch lifetime; do not promise a durable signer based on a short-lived development installation. See [Provisioning profile updates](https://developer.apple.com/help/account/provisioning-profiles/provisioning-profile-updates/).

G2 must choose and document the intended iOS distribution class and its eligibility, device-registration requirements, signing and provisioning identities, validity periods, installation tool and trust path, update continuity, behavior after profile or certificate expiry, and recovery behavior. Until those measurements exist, the offline signer must not claim parity between Android and iOS installation or update guarantees.

### Release compromise and platform maintenance

An offline signer cannot independently establish the latest release, current time, or revocation state. The first implementation does not add an automatic updater, release-metadata QR, or application package transfer over QR. Signing-identity rotation and recovery remain unverified until each platform's lifecycle is selected and tested. Production identities are separate from development and test identities.

If a platform signing identity or publisher/build pipeline is compromised, malicious code can arrive through an apparently valid release and exfiltrate the decrypted seed through QR after approval. Required controls include offline or HSM-backed signing operations where the selected platform permits them, dependency pinning and verification, independent reproducible builds, release review, and a distribution-stop procedure. A reproducible build does not prove that the source is safe and does not replace platform signing.

Loss or compromise of a signing identity, or suspicion of a malicious release, requires a distribution halt and a process for establishing trust in a new identity. Instructions shown only by the compromised app cannot establish trust in a new key. If a malicious app may have accessed the seed, restoring the same recovery phrase on a new device does not contain the compromise. Same-phrase recovery after an ordinary device fault and new-seed migration after possible key exposure are distinct procedures.

After possible seed exposure, a fresh seed and an asset transfer are required to move assets outside that seed's authority. A separately authorized temporary restoration of the old phrase is only a migration mechanism; it does not restore secrecy, and every account derived from the exposed seed remains compromised. Any action involving real funds requires separate user instruction.

Application updates and OS security updates have separate lifecycles. Under a baseline where a device does not return online after seed generation, each platform needs a verified process for recovery onto a newly patched offline device. The operating cost of that process requires product validation with target users.

## Verification reporting

The separate Standard private-companion scan `a0ad48e5-1847-45c3-9fa8-d61b579df4c2`
completed at immutable revision `f121ee994cae48473f4a3a1382cd56b085d86b2d`.
Its sealed report covers a partial source range. It found medium
`expanded-camera-lifecycle-privacy` and low `transient-close-lease-race`.
Remediation commits `108c98f9` and `48b9991b` preserve concealment, exact camera
retirement and coalesced native close; 69 focused and adjacent Flutter cases
pass in each desktop and mobile lane. This records bounded remediation evidence,
not complete companion, runtime, final-artifact, release or physical audit closure.

Reports distinguish core tests, mock or host QR tests, Flutter builds, Android builds, iOS builds, Android Keystore security levels, iOS Keychain and LocalAuthentication behavior, real camera QR behavior, Vizor test-chain broadcast, platform-specific offline updates, and independent build comparison. Mock cryptography, a simulator or emulator, a source manifest or entitlement file, or one successful example cannot be promoted into evidence for another layer. The offline signer makes no production-readiness or real-funds claim before an independent security review and a separate delivery agreement.

## Android numeric accessibility events

Passcode and dice keys suppress app-generated click, input-focus and selection
events, including unchecked dispatch: removing an event's text alone leaves
its source node identifying the pressed key. Static key labels and accessibility
exploration focus remain available to TalkBack; separate polite count feedback
reports entered digits or roll count without their values. This reduces passive
activation transcripts, especially on API 30–33. It is not a trusted input path.
An enabled service can still query or invoke exposed nodes, and during TalkBack
exploration it can observe accessibility-focus events. API 34+ sensitive-data
filtering still admits services that declare themselves accessibility tools.
Screen observers, spoken output and a compromised OS remain residual risks;
the app neither detects nor blocks accessibility services. The native keys retain
the existing [Android sensitive-data marking](https://developer.android.com/reference/android/view/View#setAccessibilityDataSensitive(int)).

Input focus from a hardware keyboard or D-pad is distinct from accessibility
exploration focus. Blocking `TYPE_VIEW_FOCUSED` also removes the app-generated
key-specific input-focus announcement. Static key nodes remain labelled and
accessibility-focus navigation remains available, but this does not establish
TalkBack keyboard/D-pad speech parity. Verify that combination separately;
silently restoring digit-source activation events would undo the transcript
protection. A different navigation announcement policy needs an explicit
privacy/accessibility decision.


## Referenced external design principles

Only the following principles were referenced; no external implementation or
user-facing copy was incorporated.

- **Interrupted-write recovery before normal use.** KeystoneHQ/
  `keystone3-firmware` 3.2.0, commit `3690bf1f`,
  [`src/main.c:83–86`](https://github.com/KeystoneHQ/keystone3-firmware/blob/3690bf1f/src/main.c#L83-L86)
  and [`src/managers/account_manager.c:755–799`](https://github.com/KeystoneHQ/keystone3-firmware/blob/3690bf1f/src/managers/account_manager.c#L755-L799).
  Vault uses this principle only to inspect and retire app-owned abandoned
  `.wallet-<UUID>.tmp` files under its existing writer lock. It does not adopt
  Keystone's account wipe, secure-element journal or passcode policy. Committed
  records are excluded, uncertain inspection fails closed, and unlinking does
  not establish flash-level erasure.
- **Value-free production failure output.** KeystoneHQ/
  `keystone3-firmware` 3.2.0, commit `3690bf1f`,
  [`src/main.c:130–138`](https://github.com/KeystoneHQ/keystone3-firmware/blob/3690bf1f/src/main.c#L130-L138).
  Vault independently implements fixed public-key panic text and suppresses
  value-bearing Flutter framework/root-isolate error reporting in release mode.
  Only the output constraint was adopted, not the firmware's UART substitution
  technique. Debug reporting remains available; this does not cover all upstream
  native crash machinery, OS-managed buffers or a compromised process.


### Referenced wallet-start design and accepted limits

- Meaning only from [ZIP 316, viewing-key birthday height](https://zips.z.cash/zip-0316#viewing-key-birthday-height-metadata)
  and [zcash/zips PR #1402](https://github.com/zcash/zips/pull/1402): the first
  scan block is a hint the consumer may move earlier. No external code, prose,
  or UFVK 0xC0 encoding is copied. Our slot uses a big-endian u32 and the
  versionless account map uses informational CBOR key 22, outside identity/hash.
  Rust adds key 22 only for the selected wallet's active base viewing identity.
  Selection publishes that binding; a base-matched network switch re-derives it
  and copies the switched identity into the selected binding. A legacy viewing
  install for another identity is rejected with `BindingMismatch` before it can
  replace that base identity. This rejection is the reachable isolation boundary
  today. The export's absent/mismatched-binding check omits the height as a
  defensive invariant; current selection and network paths do not produce a
  mismatched selected binding.
- [ZIP 205](https://zips.z.cash/zip-0205#sapling-deployment) supplies Mainnet's
  Sapling floor 419200; [the official Sapling date](https://z.cash/upgrade/sapling/)
  and [ZIP 252](https://zips.z.cash/zip-0252) /
  [official NU5 date](https://z.cash/upgrade/nu5/) independently anchor the table.
  The generator uses pinned public sparse header times, strict UTC month-start
  minus seven days, and no extrapolation after monthly entry 2026-10 (3493200).
  Height is `max(419200, last header strictly before UTC month-start minus seven days)`, so both 2018-10 and 2018-11 resolve to 419200, the earliest accepted height.
  Earlier private-query transparent history remains a consumer
  limitation, not something this table discovers.
- A wrong future creation clock can still place a capped creation month after
  the real first receipt. The cap limits extrapolation; it does not attest the
  original date or independently establish a live chain tip. A too-late direct
  height can miss funds. The consumer still asks for confirmation or an earlier
  value. Stored/displayed months are not silently rewritten by the cap.
- Old readers accept zero-tail slots but cannot open a slot that contains the
  new explicit start kind/value. Other old-format slots under distinct PINs
  remain readable; mixed-document rewrites on an old app are not verified.
  There is no downgrade build or migration in this unit. Preserve recovery words
  rather than treating QR-decoder compatibility as storage compatibility.
