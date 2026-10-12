# Offline Signer Security and Operations Baseline

Naming: the product name is undecided. Seal was a tentative working title; `vizor-offline` is a proposed development label. Existing `seal-*` identifiers are technical PoC names.

This document defines design and verification requirements alongside the Rust reference and [synthetic mobile prototype](G2_MOBILE.md). Shared native recovery and one-use signing primitives exist, but the app has no persistent vault, native recovery UI or protected signing authorization yet. There is no physical-device custody evidence or completed security audit.

## Assets and trust assumptions

The protected assets are the spending seed and keys, the recipient, amount, and fee the user approves, and ownership of receiving addresses. The online Vizor app, the computer, QR input, and transport summaries may be malicious or modified. The threat model also includes resource exhaustion through malicious QR input.

The supported mobile OS and boot chain, the native authentication UI, the offline signer's executable code and review UI, entropy used during seed generation, and the initial installation trust path are trusted foundations. The offline signer does not promise a trustworthy display or seed confidentiality after compromise of the general-purpose OS. A separate device and offline communication do not eliminate supply-chain trust.

A UFVK is not data for public internet distribution. It does not grant spending authority, but it exposes transaction-viewing capability, so the account QR must be shared only with the Vizor instance the user intends to pair.

## Platform design principle and protection floor

**Optimize for the native Android and iOS security models.** Keystone is a benchmark for PCZT interoperability, complete transaction review, and reliable QR transport. Its secure elements, PIN flow, firmware distribution, or dedicated-device operating assumptions are not requirements for the offline signer. Public protocol reuse and product identity are separate decisions.

The proposed common floor is an outcome rather than a particular chip: device-bound, platform-enforced protection at rest; authentication enforced on each secret-access operation after review; one immutable request per authorization; plaintext confined to a short native/Rust lifetime; exclusion from cloud backup and device transfer; and a defined invalidation/recovery path. Each supported platform profile must substantiate those outcomes on named devices and OS builds. Neither platform provides a hardware-trusted display of the Zcash transaction.

The priorities below are design recommendations, not verified device capabilities or settings that can be switched after authentication fails. G2 selects and records a profile before creating a vault, including its protection claim, authentication choices, limitations, supported devices, and failure/recovery behavior. A device that cannot meet the floor is unsupported for seed creation or custody. There is no automatic weaker/software fallback.

| Area | Android recommendation | iOS recommendation | Limit or tradeoff to validate |
| --- | --- | --- | --- |
| At-rest custody | Prefer a measured StrongBox AES-GCM wrapping key. Evaluate hardware-backed TEE as a separately named profile | Prefer an authenticated, device-only Keychain item; do not add a second Secure Enclave wrapper without a concrete benefit | Hardware boundaries differ. Plaintext Zcash keys still reach native/Rust memory |
| Per-request authentication | Auth-per-use key and `BiometricPrompt.CryptoObject`, with supported strong-biometric/device-credential policy | Protected Keychain retrieval with a fresh `LAContext`; prefer `.userPresence`, evaluate `.biometryCurrentSet` separately | Passcode access improves recoverability but permits someone knowing that passcode; biometric-set restrictions increase invalidation risk |
| Recovery-word input | Dedicated native word input; exclude IME, autofill, and content capture | Dedicated native word input; exclude keyboard extensions, autofill, and clipboard | Accessibility and a compromised OS remain exposure paths |
| Sensitive display | `FLAG_SECURE`, overlay/touch defenses, and background cover | Background snapshot cover and supported recording/mirroring detection | iOS screenshot notification is after capture; do not claim screenshot prevention or equivalent platform guarantees |
| Backup and migration | No-backup blob storage plus manifest/extraction exclusions | Device-only Keychain class, nonsynchronizing items, and audited app-file exclusions | Actual backup, transfer, invalidation, update, and reinstall behavior needs device evidence |
| Offline enforcement | Inspect final APK permissions, dependencies, and runtime behavior | Inspect effective entitlements, dependencies, and runtime behavior | Neither app controls all OS/radio activity; iOS has no general INTERNET permission switch |
| Installation and maintenance | Compare verified pre-seed installation and offline APK sideload lanes | Compare pre-seed store installation and eligible signed-app lanes with their launch/expiry rules | Custody support does not establish viable offline distribution or maintenance |

## Platform custody candidates and approval

Flutter is the confirmed shared application and UI layer for Android and iOS. It is not a secret-custody boundary. The spending seed, recovery phrase, decrypted key material, and platform cryptographic objects must not enter Dart state, a Dart method channel, or Flutter serialization. Each platform uses a bounded native custody adapter—Kotlin with Android Keystore on Android, and Swift with Keychain and LocalAuthentication on iOS—and passes only an opaque operation handle, nonsecret review data, and final status to Flutter.

No device support claim is confirmed yet. The recommendations above prioritize the investigation; G2 must measure the exact devices and OS versions before selecting a supported custody profile.

### Android candidate

Prefer StrongBox where the actual key, hardware authentication, latency, and lifecycle meet the floor. Its stronger isolation has availability and performance costs; a TEE profile needs its own documented protection claim. StrongBox is an agent recommendation based on [Android Keystore](https://developer.android.com/privacy-and-security/keystore), not a user requirement or an assumed property of the Samsung phone. Software-backed or unverifiable protection is unsupported for persistent seed custody.

One candidate design encrypts the seed with AES-GCM using a non-exportable hardware-backed AES key. AAD binds the vault schema, account, and network, and every encryption uses a fresh IV. The ciphertext, IV, and tag are stored atomically in the app-specific `noBackupFilesDir`. The implementation must inspect the generated key's actual security level and hardware-enforced authentication properties instead of relying only on a feature flag. G2 decides whether StrongBox, a measured TEE-backed configuration, or neither meets the custody policy; there is no automatic fallback chain.

Every transaction binds seed decryption to an auth-per-use cryptographic operation authorized with a supported OS device-credential or strong-biometric policy. Use the authenticated `Cipher` through `BiometricPrompt.CryptoObject`, rather than treating a successful login callback as permission to use an unprotected key. Check the exact API/OS combination: authenticator combinations differ on older Android versions. The offline signer does not decrypt the seed before transaction review, accept weak face recognition as a strong biometric, or replace key-access enforcement with an app PIN. See [Android authentication and auth-per-use keys](https://developer.android.com/identity/sign-in/biometric-auth).

Android Keystore and StrongBox do not perform Zcash signing. The decrypted seed and derived keys appear in native/Rust memory during signing.

The Android encrypted-store component verifies the selected StrongBox or TEE level on the actual persistent key at creation and every read, including AES-256/GCM/no-padding, generated/nonexportable origin, exact authentication types, hardware enforcement and auth-per-use validity. It requires the same Cipher object prepared for the operation; a boolean authentication result is insufficient. A native coordinator binds the framework BiometricPrompt to that Cipher. Dedicated secret screens and Flutter custody actions are not connected yet.

The ciphertext record is exactly 119 bytes: domain marker, version, selected profile, 12-byte IV and 96-byte AES-GCM ciphertext/tag protecting the 80-byte native record. AAD binds the domain, version, selected profile, package and testnet/account-0 recovery profile. A temporary ciphertext file is forced to storage and atomically published by a same-directory hard link that cannot replace an existing vault, followed by directory sync. Initial directory setup syncs the parent before any wrapping key can be generated. Failures after publication preserve the key; failed or unconfirmed cleanup surfaces a storage fault. Existing key-only, blob-only and corrupt states are never regenerated or overwritten automatically. JVM tests use Java AES and synthetic native adapters for these storage/policy paths, not hardware authentication evidence.


The Android coordinator uses a serial worker for preparation, decryption and signing, and a shared admission generation for generic Rust and camera dispatch. Custody admission permanently invalidates the preceding camera ownership without resetting the immutable review about to be signed. Each authentication callback must identify the same operation, current foreground ticket and exact Cipher. Every Activity pause cancels custody; resuming cannot revive either a pending prompt or queued successful result. There is no lifecycle exemption inferred from a prompt being open.

Signing and explicit account-export display results retain their exact native buffer and operation ownership until discard, inactivity or timeout. These paths erase that owned buffer, cancel the prompt and release the exact draft/lease. An uncertain native abort requires a synchronously confirmed reset before ownership is considered released; failed cleanup blocks further custody and surfaces a storage fault. Cleanup and answer erasure run after an already-running native worker, rather than racing its borrowed secret arrays. JVM tests exercise these callback/worker orderings with synthetic adapters; framework authentication and OEM lifecycle behavior still require emulator/device measurement.

### iOS candidate

The preferred iOS design stores the seed as a nonsynchronizing Keychain item using `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly` with an access-control requirement. Start with `.userPresence`, which permits biometrics or device passcode. Evaluate `.biometryCurrentSet` as a stricter enrollment-bound profile: changing enrolled fingers or re-enrolling Face ID invalidates access, so recovery burden increases. Do not silently rewrite that policy to allow passcode after failure. See [Keychain accessibility and access control](https://developer.apple.com/documentation/security/restricting-keychain-item-accessibility) and [biometryCurrentSet](https://developer.apple.com/documentation/security/secaccesscontrolcreateflags/biometrycurrentset).

Authorize the actual `SecItemCopyMatching` retrieval after review with a fresh `LAContext`, no intentional authentication reuse window, and immediate context invalidation on completion or cancellation. A standalone `evaluatePolicy` success followed by unprotected item access is insufficient. Apple's example demonstrates protected item retrieval, but its optional authentication reuse is not the offline signer's transaction policy. Verify prompt/reuse behavior, passcode and enrollment changes, reboot, update, backup/transfer, uninstall/reinstall, and offline relaunch on supported devices. See [Accessing Keychain items with Face ID or Touch ID](https://developer.apple.com/documentation/localauthentication/accessing-keychain-items-with-face-id-or-touch-id).

Keychain data protection already uses Secure Enclave-backed protection. An additional Secure Enclave-generated P-256 wrapping component is deferred unless it mitigates a specific attack beyond the selected Keychain policy and justifies added failure/recovery complexity. It cannot import an arbitrary Zcash seed or perform Orchard/Ironwood signing. Document the exact operation and plaintext boundary before adding it; never market Zcash signing as Secure Enclave-resident. See [Keychain data protection](https://support.apple.com/guide/security/keychain-data-protection-secb0694df1a/web) and [Secure Enclave keys](https://developer.apple.com/documentation/security/protecting-keys-with-the-secure-enclave).

LocalAuthentication verifies the user; it does not approve transaction contents in hardware. As on Android, the software boundary must bind the displayed review and the signature to the same immutable request, and one authentication result must not authorize a different or later request.

The native iOS store implements one fixed Generic Password identity in the default app access group, with the passcode-set device-only class, `.userPresence`, nonsynchronizing storage and the data-protection Keychain. Creation uses only `SecItemAdd`, with a noninteractive context: an existing item is never updated, pre-deleted or automatically repaired. Each protected read creates a fresh context with zero requested reuse and a purpose-specific reason. Returned CFData is borrowed directly for native signing or explicit account export; it is not copied into a Swift seed array. OS-managed CFData cannot be promised to zeroize. The adapter exposes no plaintext getter or generic authenticated callback.

Generic Rust dispatch and native custody admission share a lock and generation, invalidating both queued commands and queued results from before custody starts. Confirmation and protected retrieval run outside this lock; the exact foreground ticket gates the synchronous noninteractive item addition. Background invalidates the authentication context before Rust reset. Only the interval while the exact protected Keychain copy is blocking can preserve intent through temporary scene inactivity; results wait for an active scene, and another interruption after the copy returns cancels them. The OS does not identify an inactivity cause to this code. Prompt/lifecycle behavior still needs device measurements. A completed signing response retains its one-use native lease and coordinator ownership until explicit discard, background, reset or expiry; cancellation also works after signing finishes.

The native iOS component is not connected to dedicated recovery screens or Flutter custody actions. Simulator tests use a test-target-only synthetic Keychain adapter with actual native recovery/signing, rather than claiming OS authentication. Test adapter construction and race hooks are excluded from Release. Whole-app E2E and physical custody acceptance remain separate requirements.

### Shared native-memory boundary

The decrypted seed and derived keys appear in native/Rust memory during signing on both platforms. The implementation must zeroize buffers it owns, minimize copies and lifetimes, and clean up on errors and cancellation. It cannot promise complete deletion of every runtime, FFI, or OS copy, or deletion against a compromised OS.

The native adapter passes borrowed secret bytes or an opaque native session directly across the narrow Rust ABI. Android must define JNI lifetime and copy behavior; iOS must define Swift and C-ABI ownership, copy, and destruction rules. Secrets must not take a Kotlin-to-Dart-to-Rust or Swift-to-Dart-to-Rust route. Recovery-phrase entry and display, JNI or Swift/C FFI, UI snapshots, and exceptions are all part of the secret-data flow.

Locking, backgrounding, timeout, and cancellation must clear secrets and pending approval state in the mobile implementation. Seed generation and signing use a trusted native OS CSPRNG. The host and QR payload cannot choose seed entropy or cryptographic signing randomness. A host-supplied request ID is only a transport binding and is not that entropy or an authorization mechanism. Deterministic synthetic seeds and RNGs exist only in tests and the test host. Seed creation, recovery, and recovery-phrase viewing are secret-access operations and require their own approval and cleanup paths.

Recovery phrases are entered and displayed in platform-native UI. The implementation must verify dedicated input that does not send words to a third-party keyboard or IME, autofill service, or personalization learning; clipboard blocking; protected screenshot and recent-task behavior; and overlay or UI-redressing defenses available on each platform. The documentation must state what accessibility services, keyboard extensions, screen capture, and the OS can still expose. Android controls such as `FLAG_SECURE` are not evidence of equivalent iOS behavior. These controls do not guarantee confidentiality after OS compromise and do not justify routing secrets through Dart.

On Android, combine secure-window policy with obscured-touch rejection and supported overlay suppression; `FLAG_SECURE` alone is not an overlay defense. On iOS, cover sensitive UI before the background snapshot and respond to supported recording/mirroring state. An ordinary screenshot notification arrives after capture. Do not use undocumented secure-text-field tricks as a protection guarantee. Apply display privacy to account export and transaction review as well as recovery words. See [Android tapjacking defenses](https://developer.android.com/privacy-and-security/risks/tapjacking), [iOS background snapshots](https://developer.apple.com/documentation/uikit/preparing-your-ui-to-run-in-the-background), and [iOS screenshot notification](https://developer.apple.com/documentation/uikit/uiapplication/userdidtakescreenshotnotification).

## Wallet-data privacy

UFVKs, addresses, memos, PCZT/QR payloads, signatures, and correlatable request/review hashes are private wallet data even when they contain no spending secret. Do not include them in production logs, exception messages, diagnostics, analytics, remote crash reports, or OS state-restoration archives. Keep transient request data within the bounded session; any persistent account/vault metadata needs an explicit purpose, protection, and deletion rule. Debug fixtures and diagnostic artifacts contain synthetic accounts only.

Account QR export requires an explicit reveal action explaining that the intended Vizor receives viewing capability and that the offline signer cannot revoke a copied UFVK. Show the minimum account data needed for compatibility; do not add stable device identifiers or remote attestation services by default. Camera frames and QR decoding stay on-device, with no runtime model download or cloud decoder. Audit the final Flutter, Rust, and native dependency graphs for telemetry and networking; an SDK's platform name alone is neither evidence of network use nor an exemption from inspection.

## Backup and recovery

The implemented native recovery profile uses 256 bits from the OS CSPRNG, English BIP39 with 24 words and an empty BIP39 passphrase. It derives a 64-byte seed internally, testnet ZIP-32 account 0 and an explicitly Orchard-only UFVK. This is an implementation default for the initial software profile, not supported-device acceptance. The exact dependency is `bip39` 2.2.2 with only its `zeroize` feature; words are restored as 24 bounded dictionary indices without a phrase string or Unicode normalization. See the [pinned API and source](https://docs.rs/bip39/2.2.2/bip39/).

Creation and restoration produce a native draft with a random opaque token and a 300-second monotonic deadline. Three distinct randomly selected word positions must be confirmed before vault material is released. A wrong answer consumes the draft. Reset, cancellation and expiry discard both pending and in-flight confirmation; late confirmation cannot replace a newer draft. The signing request has its separate original 120-second deadline. Native platform coordinators must also reject stale/background results before persistence or UI delivery.

The canonical plaintext vault record is exactly 80 bytes: an 8-byte domain marker, 2-byte version, 1-byte testnet identifier, 4-byte account index, 1-byte confirmed-backup flag, 32-byte entropy and 32-byte derived account commitment. Length, version, profile, confirmation and rederived commitment are checked on every load. This semantic binding does not provide encryption or authentication: Android authenticated encryption or protected iOS Keychain storage must protect the entire record. It must never be written as plaintext or passed to Dart. The current ABI can produce this record only after confirmation. Native storage components protect it in Android ciphertext or iOS Keychain; dedicated native screens and app composition remain outstanding.

Owned entropy, seed, index and payload buffers use zeroization. The pinned BIP39 mnemonic also zeroizes on destruction. Upstream spending-key types, runtime copies, OS-managed buffers and a compromised process remain outside a perfect-erasure guarantee. The public synthetic BIP39 fixture is distinct from the original raw-seed reference; no recovery or signing path treats entropy as that old raw seed.

The offline signer provides a process for writing the recovery phrase on paper and confirming the backup. Cloud backup, device transfer, seed QR export, clipboard, share sheet, and automatic digital backup are excluded from the product flow.

On Android, `allowBackup=false`, legacy backup rules, data-extraction rules, and no-backup storage must be verified against the actual target SDK and supported OEM devices.

On iOS, G2 must verify the selected Keychain accessibility and access-control policy, backup and device-migration behavior, app update behavior, uninstall and reinstall semantics, and offline relaunch. `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly` is a candidate protection class, not evidence that every required lifecycle behavior is already proven. The offline signer must not assume that deleting the app reliably deletes every Keychain item, or that reinstalling the app safely restores access, without current platform and physical-device evidence.

App deletion, factory reset, secure-credential changes or removal, key invalidation, and authenticated-blob corruption may require the recovery phrase, depending on the verified platform lifecycle. The offline signer must not imply that copying ciphertext or a Keychain record to another device is a recovery method. The user restores the phrase on a newly prepared offline signer device, which establishes fresh platform custody. Completing the initial backup is not evidence of production readiness until the real recovery path has been verified on each supported platform.

## Offline app and offline device

The Android release APK removes unnecessary permissions and SDK integrations, including `INTERNET`, network-state, Wi-Fi, Bluetooth, NFC, and location access. It uses only the camera and required native authentication. Verification must inspect the final merged manifest, APK, and dependency graph.

The iOS build removes unneeded capabilities, background modes, URL handlers, networking code, and third-party SDKs. G2 must inspect the signed app's effective entitlements, embedded provisioning profile, linked frameworks, and runtime behavior. The design does not assume that iOS offers an entitlement equivalent to Android's absence of the `INTERNET` permission.

On both platforms, nonessential components are not exposed, and the offline signer does not provide arbitrary deep-link, browser, share, or file-import paths. These restrictions define the app boundary. They do not block communication by the OS or other apps.

The device completes OS updates before seed generation, then operates as a dedicated signer with cellular service, Wi-Fi, Bluetooth, and NFC disabled where applicable. Airplane mode alone is not evidence that every radio is off. The offline signer does not promise that an ordinary app can enforce a permanently offline device.

G2 selects supported devices and defines and physically verifies the lock-screen, bootloader or secure-boot state, OS, and security-patch policies. Root or jailbreak detection is not an integrity proof, and bypassable heuristics must not be marketed as a guarantee.

Before making a supported-device claim, G2 must publish the tested model and OS build, required boot state and security-patch floor, patch-age or retirement policy, and the critical-advisory process for stopping signing and preparing a patched replacement device. Select those criteria from actual device support and threat evidence; this draft does not invent a universal safe offline lifetime. An offline app cannot discover a newly published advisory without an external operational process.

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

Reports distinguish core tests, mock or host QR tests, Flutter builds, Android builds, iOS builds, Android Keystore security levels, iOS Keychain and LocalAuthentication behavior, real camera QR behavior, Vizor test-chain broadcast, platform-specific offline updates, and independent build comparison. Mock cryptography, a simulator or emulator, a source manifest or entitlement file, or one successful example cannot be promoted into evidence for another layer. The offline signer makes no production-readiness or real-funds claim before an independent security review and a separate delivery agreement.
