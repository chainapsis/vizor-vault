# Offline Signer Product Acceptance

This specification defines observable acceptance requirements for the Android/iOS offline signer. It does not schedule work, start a goal or establish support for real funds. The product name is undecided. [SECURITY.md](SECURITY.md) defines the threat assumptions and platform candidates; [COMPANION_INTEGRATION.md](COMPANION_INTEGRATION.md) defines private Vizor storage and testing.

## Current capability and evidence

| Capability | Current state | Evidence boundary |
| --- | --- | --- |
| Independent PCZT validation, review, signatures and host verification | Synthetic Rust reference implemented | Frozen vectors and host tests; no mobile authorization |
| Bounded QR input and immutable mobile review | Android/iOS software implemented | Native/session/widget tests, raster-to-ABI checks, builds; no physical camera acceptance |
| Native capability inspection | Disposable probes implemented | Candidate primitives, not a vault or supported-device claim |
| Vault, native recovery and operation-bound authorization | Missing | No persistent spending seed or production authorization route |
| Mobile signing response and response QR | Missing | The mobile graph excludes test authorization |
| Real account pairing and Vizor companion flow | Missing | Existing online synthetic host does not count as Vizor |
| Supported-device, offline distribution and update continuity | Unverified | Development APK and unsigned iOS artifact are build evidence only |

Acceptance is recorded separately for Android and iOS. Shared code or a pass on one platform does not complete the other platform. Reports identify the exact source revision, build/profile, device model, OS/security patch, commands and observed result. Software-only evidence must be labeled accordingly.

## Supported transaction and trust contract

The first product slice retains the reference testnet ordinary-send policy, account 0 and Ironwood/version constraints. Network activation and upstream protocol compatibility must be checked before selecting a live test chain or expanding policy. Mainnet, more accounts, other pools and additional product flows require explicit support criteria. There is no blind signing, hash signing, protocol downgrade or automatic weaker custody fallback.

The same native owner must bind account, exact request bytes, immutable review, expiry, authenticated secret access and one-use signing. The production authorization transition must be narrow, bound to an actual platform key/item access operation and unavailable through a generic Dart callback or arbitrary request constructor. The default mobile graph must continue to exclude `test-authorization`, database, networking, proving and broadcast dependencies.

## Platform custody and authentication

| Boundary | Required acceptance |
| --- | --- |
| Android profile | On each named device/OS build, the actual AES wrapping key reports the selected TEE or StrongBox level and the configured authentication is hardware-enforced. Auth-per-use decryption uses the authenticated cryptographic operation. StrongBox is this project's preferred candidate, not a universal Android recommendation or an assumed feature of the user's Samsung phone |
| iOS profile | Evidence names the exact Keychain accessibility class and access-control flags. The preferred candidate is `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly` with `.userPresence`; `.biometryCurrentSet` is a separately documented enrollment-bound profile with its own invalidation/recovery tradeoff. Protected retrieval uses a fresh, nonreused authentication context for the reviewed request. Physical tests establish prompt/reuse behavior, reboot, passcode/enrollment changes or removal, update, uninstall/reinstall, backup/transfer and invalidation |
| Native secret boundary | Seed/recovery material never enters Dart, MethodChannel, logs, exceptions, clipboard or persistent UI state. Kotlin/JNI and Swift/C ABI ownership and copy lifetimes are reviewed; owned buffers are cleared on success, error, timeout and cancellation |
| Unsupported protection | Software/unknown Android protection or an unverified platform profile cannot create a custody vault. An authentication failure does not silently change the configured profile |

Requested Android settings or hardware feature flags alone do not prove a key's properties. See [Android Keystore](https://developer.android.com/privacy-and-security/keystore) and [authentication-bound cryptographic operations](https://developer.android.com/identity/sign-in/biometric-auth). The iOS fresh-context rule is project policy built on [protected Keychain retrieval](https://developer.apple.com/documentation/localauthentication/accessing-keychain-items-with-face-id-or-touch-id), not a promise of a platform transaction display or Secure Enclave Zcash signing.

## Vault and recovery

Seed generation uses native CSPRNG entropy. Creation, phrase display/confirmation, phrase restoration and secret viewing have dedicated native UI and lifecycle controls. Backup confirmation precedes routine signing. Vault data and account/network metadata are atomically bound, with defined corruption, missing-key and invalidation behavior.

Acceptance includes creation, restart/reboot, authenticated access, denial/cancellation, background/timeout, invalidated keys, passcode removal, app update, uninstall/reinstall and restoration on a newly prepared offline device. Deliberate vault reset and device retirement require explicit user intent, defined deletion of app-owned custody material and a tested recovery path. Keychain survival after app deletion must be observed rather than assumed away. Cloud backup and cross-device transfer must not restore custody. The recovery phrase restores the same account and receiving-address ownership. An ordinary key fault and possible seed exposure have distinct recovery procedures; the latter requires fresh-seed migration rather than a claim that same-phrase recovery restores secrecy. Automatic vault deletion/reinstallation is not a repair path.

Recovery UI acceptance must demonstrate controls against third-party keyboards/IME or keyboard extensions, autofill, clipboard and content capture wherever supported. Verify Android secure-window, obscured-touch/overlay defenses, background snapshots, and supported iOS recording/mirroring handling and snapshot cover on physical devices. Apply appropriate privacy controls to account export and review too. Record residual accessibility and OS-compromise limits accurately. Android screen protections must not become an equivalent iOS screenshot-prevention claim; an iOS screenshot notification occurs after capture.

## Signing, pairing and user experience

The user must deliberately approve/sign the exact visible immutable review before native authentication and protected seed access. Merely displaying a review and automatically opening an authentication prompt does not count as transaction approval. OS authentication controls key access; it does not establish approval of the transaction contents. Cancellation before or during approval consumes no authorization.

Successful signing consumes that approved native request once, accesses the protected seed, rechecks account/request/review/effects and emits a bounded protocol response. Cancellation, backgrounding, expired sessions, late authentication, request substitution, wrong seed or stale handle cannot authorize a later request. Secret state is cleared before response display. A QR display failure must not cause silent re-signing or persistent response leakage.

The companion verifies the response against the original PCZT and exact required signature set. Valid signatures, unchanged transaction effects and final transaction construction must be demonstrated independently of transport hashes. The signer does not prove, finalize, submit or claim on-chain confirmation.

Real account QR export derives from the local vault and requires explicit UFVK disclosure. Birthday selection is defined by the companion contract. Receiving-address verification derives ownership locally for the exact scanned address, including rotation. The review presents complete recipient, amount, fee, change classification and memo with safe handling for control/bidirectional/non-text content. Unsupported actions fail before approval. Large text, screen readers, permission denial, camera failure, cancellation and recovery have understandable paths without hiding security decisions.

## Installation, updates and maintenance

Each platform must select and substantiate an installation/update lane before claiming durable custody support. iOS distribution feasibility is investigated early rather than deferred until the app is feature-complete.

- Android acceptance pins package/certificate/version and the first-install trust path for the selected lane; pre-seed store installation and verified sideload remain candidates. If sideload is selected, implement and verify the detached release manifest, independently established verifier identity and trust anchor, offline-media transfer, and substitution/wrong-key/hash/rollback rejection. In-place updates preserve the vault and key; key loss has a tested recovery path.
- iOS acceptance identifies the actual distribution class, team/profile eligibility, trust and activation requirements, expiry, relaunch and update behavior. Apple's [development/Ad Hoc PPQ and offline-profile rules](https://developer.apple.com/help/account/provisioning-profiles/provisioning-profile-updates) are lane-specific; a seven-day offline development profile is not a general iOS lifetime. Store distribution avoiding that PPQ rule does not establish an offline maintenance path.
- No maintenance flow silently reconnects a seed-bearing device. OS security updates, app updates, signing-identity rotation, device retirement and compromised-release response have separate operating rules.
- Dependency and final-artifact inspection, independently compared builds, release signing and recovery drills are distinct evidence. A valid platform signature or reproducible build alone is insufficient.

## Physical integration and release acceptance

On each proposed supported platform, use release builds and synthetic test keys to demonstrate verified installation, offline preparation, creation/restoration and backup confirmation, real account pairing, rotating receiving-address verification, request camera scan, complete review, native authentication, signing and response scan into the privately assembled Vizor. Vizor verifies, proves, finalizes and submits to the named test chain. An independent node/query path observes the exact transaction ID and mined confirmation.

Measure ordinary and maximum supported request **and response** frame sets, scan latency/reliability in both directions, lighting/display/camera geometry and interrupted/malformed/reordered input. Verify bounded failure behavior in the signer and Vizor response scanner. Repeat after an in-place app update and replacement-device recovery. Record exact paired revisions and limits without exposing real wallet data. Software vectors and simulator tests cannot substitute for these measurements.

Before any real-funds claim, complete an independent security review, resolve or explicitly accept findings, exercise release and incident procedures, and run a limited supported-device pilot. Both-platform MVP acceptance requires both platform lanes; test-chain success alone does not establish safety for real funds.
