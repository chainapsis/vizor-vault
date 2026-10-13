# Offline Signer Product Acceptance

This specification defines observable acceptance requirements for the Android/iOS offline signer. It does not schedule work, start a goal or establish support for real funds. The product name is undecided. [SECURITY.md](SECURITY.md) defines the threat assumptions and platform candidates; [COMPANION_INTEGRATION.md](COMPANION_INTEGRATION.md) defines private Vizor storage and testing.

## Current capability and evidence

| Capability | Current state | Evidence boundary |
| --- | --- | --- |
| Independent PCZT validation, review, signatures and host verification | Synthetic Rust reference implemented | Frozen vectors and host tests; no mobile authorization |
| Bounded QR input and immutable mobile review | Android/iOS software implemented | Native/session/widget tests, raster-to-ABI checks, builds; no physical camera acceptance |
| Native capability inspection | Disposable probes implemented | Candidate primitives, not a vault or supported-device claim |
| Shared direct-native one-use signing | Implemented for the ordinary reference profile | Host C ABI, native platform coordinators and app approval/signing; lifecycle/race tests and independent original-PCZT verification with synthetic custody |
| Shared Flutter product foundation | Preparation, protection, storage-aware Home/Security/Settings, recovery launch and account reveal connected | Host/widget checks and narrow/large-text captures; actual Android/iOS app recovery/account lanes use synthetic custody |
| Vault and native recovery | Native create/restore/confirmation connected to Flutter | Both platform protected-store/coordinator, native recovery and actual app cancellation/restoration/confirmation tests. Protected phrase viewing, full fault/retirement flows and physical custody remain outstanding |
| Operation-bound platform authorization | Native coordinators and deliberate app approval connected | Fresh synthetic protected retrieval/signing in both actual app lanes; actual OS authentication and physical acceptance outstanding |
| Account QR reveal | Explicit warning, protected export and bounded transient display connected | Exact-owner/lifecycle tests and actual Android/iOS app reveal/denial/hide; independent account QR pixel decoding is Android-only. No physical capture or camera acceptance |
| Protected account scan ownership | Native transfer, camera/review owners and shared Flutter presentation connected on both platforms | Native and widget tests plus actual Android/iOS app review/discard/replacement with synthetic custody and injected UR input, exact original review/bindings and installed-artifact checks. Sensor acquisition, request camera pixel decoding and physical acceptance remain outstanding |
| Mobile signing response and response QR | Native exact-lease conversion, platform buffer transfer and strict Flutter display connected | Native ownership/erasure/deadline/cleanup tests, actual Flutter response screenshots independently decoded to fresh canonical CBOR and original-PCZT signatures/effects on both platforms. Synthetic custody only; the mobile graph excludes test authorization |
| Real account pairing and Vizor companion flow | Missing | Existing online synthetic host does not count as Vizor |
| Private companion source reproduction | Guarded local materializer implemented | Synthetic Git safety tests; no real pairing manifest, patch series, integration runner or assembled checkout |
| Complete app signing E2E | Ordinary software vertical verified with synthetic custody | Both actual app lanes drive restoration, review, deliberate approval, fresh synthetic authentication, native signing, response QR and cleanup/handoff. Broader fault/profile/restart/rotation/private-companion acceptance remains incomplete |
| Android emulator and iOS simulator signing acceptance | Ordinary synthetic software flow verified on both | Fresh app/test/installed-artifact evidence and independent response-pixel verification; real OS custody, camera sensor exchange and physical signing acceptance remain unverified |
| Security and privacy audit closure | Missing | Existing boundary checks are inputs to an audit; no complete audit with finding remediation and retest has passed |
| Supported-device, offline distribution and update continuity | Unverified | Development APK and unsigned iOS artifact are build evidence only |

Acceptance is recorded separately for Android and iOS. Shared code or a pass on one platform does not complete the other platform. Reports identify the exact source revision, build/profile, device model, OS/security patch, commands and observed result. Software-only evidence must be labeled accordingly.

## Supported transaction and trust contract

The first product slice retains the reference testnet ordinary-send policy, account 0 and Ironwood/version constraints. Network activation and upstream protocol compatibility must be checked before selecting a live test chain or expanding policy. Mainnet, more accounts, other pools and additional product flows require explicit support criteria. There is no blind signing, hash signing, protocol downgrade or automatic weaker custody fallback.

The product design also covers multiple recipients in one transaction, independent ordinary-transaction batches and linked TEX plans. These are separate later support profiles. They remain unavailable in the executable signer and companion until their bounded schemas, validation policy, native authorization and independent host verification pass. A clickable batch example does not expand the ordinary-send profile.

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

Independent batches require an immutable ordered manifest of exact transactions, per-item full review and signature sets, recomputed aggregate fees/debit, and cross-item rejection of duplicate or conflicting spends. One approved batch may authorize only that exact manifest through one fresh native key-access operation. A change, cancellation, background, timeout or failed item invalidates the entire authorization; no partial response is exported. The companion verifies the complete set before submission and reconciles each transaction's accepted, failed or unknown result. This does not establish atomic on-chain submission. Linked TEX adds local dependency/outpoint and temporary-address ownership checks and its distinct partial-submission recovery. A multiple-recipient transaction retains one transaction fee/expiry/change set and discloses every recipient; it must not be mislabeled as a signing batch.

## Functional app and end-to-end acceptance

The MVP is a working Android and iOS application. Design artifacts, disabled navigation, isolated primitives, component tests and successful builds cannot establish functional completion. The ordinary-send vertical must connect native creation/restoration and backup confirmation, real account export/pairing, request intake, complete immutable review, deliberate approval, protected seed access, one-use signing, response QR and independent verification against the host's original PCZT. The privately assembled Vizor must then prove, finalize, submit and reconcile the transaction. Each grouped profile must pass the same applicable path before it is offered in either app.

Automated app E2E must drive the application and its native adapters, rather than substituting a precomputed signing result or calling only the Rust reference. Record separate Android emulator and iOS simulator runs, exact source/build/test revisions, commands and retained results. Test-target-only secret/authentication adapters may make software behavior deterministic; they must be absent from production artifacts, labeled in evidence, and unable to enable custody in an unsupported release build. A simulator cannot prove hardware custody or real OS authentication.

Both platform lanes cover create and restore of the same synthetic account, backup confirmation, restart, account export, receiving-address rotation/verification, request QR intake, every disclosure, explicit approval, signing and response QR decode into the independent host verifier. They also cover wrong account/network/request/response, signature or effect substitution, duplicate use, malformed and maximum-sized input, camera/permission failure, approval or authentication denial, background/timeout, stale asynchronous completion, lost/corrupt/invalidated vault state and response-display failure. Recovery, security/settings routes, narrow layouts, large text and accessibility must remain usable. Test failures are repaired and rerun at the affected boundary; skipped or mocked platform guarantees remain visibly pending.

The final software report distinguishes core/protocol tests, native platform tests, Flutter component tests, app E2E, Android emulator, iOS simulator and private Vizor integration. No lane is renamed to imply a broader result. Physical installation, actual key-access enforcement and camera measurements retain the separate requirements below.

## Security and privacy audit closure

Audit the implemented MVP and its final Android/iOS artifacts, including the private companion integration. Cover untrusted request/response parsing and bounds; immutable review/signature binding; vault metadata integrity; direct JNI/C ABI lengths, ownership and secret cleanup; authentication and lifecycle races; replay and batch partial-result behavior; and supply-chain, release and recovery assumptions. Use adversarial vectors, property/fuzz tests and independent review where they provide evidence beyond normal success tests.

Privacy review traces secrets and wallet data through native recovery UI, keyboard/IME/extensions, autofill, clipboard/share paths, accessibility, capture/recording/mirroring, background snapshots, logs/exceptions/crash handling, persistent files, backup/transfer, account export and QR/camera lifetimes. Inspect effective Android permissions/backup configuration and iOS entitlements, linked frameworks and dependencies. Observe runtime network behavior on both platforms; a source permission or dependency scan alone does not establish the result.

Record findings with affected revisions, evidence, impact, remediation and focused retest. Findings that violate the signing, custody or privacy contract block acceptance until fixed; other residual risks need explicit acceptance with the claimed platform scope. Finish with an independent review and a reproducible acceptance report showing implemented features, executed tests, unresolved physical gates and remaining limitations. Audit completion means findings have been dispositioned and fixes verified, not merely that a scanner or review was run.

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
