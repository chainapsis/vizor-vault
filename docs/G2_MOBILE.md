# Offline Signer Mobile Foundation Contract

The Android/iOS app currently provides synthetic review and platform probes through one Rust session owner. The shared core implements native BIP39 generation/restoration/confirmation and a direct-native one-use signing boundary, exercised with public synthetic vault material through the actual host C ABI and independent host verification. Both platforms implement native protected-store/authentication coordinator components and dedicated recovery controls. Isolated native component lanes exercise those controls with synthetic custody and verify fresh responses independently. Shared app custody/signing/response flows are not connected yet. Full custody, whole-app E2E and physical/private-Vizor integration remain outstanding. [QR_TRANSPORT.md](QR_TRANSPORT.md) defines the camera-review transport.

## Components and build profile

| Component | Implemented responsibility |
| --- | --- |
| `app/lib/ui/` | Flutter screen, controller, visible review, lifecycle discard and late-result rejection |
| `app/lib/data/` | Bounded non-secret native service and immutable presentation model |
| `crates/seal-mobile/` | Testnet-only validation, one immutable request owner, separate JSON and privileged direct-native C/JNI operations |
| `app/android/` | Kotlin bridge, disposable Keystore probe, foreground gate and screen/backup configuration |
| `app/ios/` | Swift bridge, disposable Keychain probe, foreground gate and native snapshot cover |

Flutter 3.47.2 is pinned in `.fvmrc`; Rust 1.95.0 is pinned in `rust-toolchain.toml`. Use `fvm flutter` and `fvm dart`. The small app uses Flutter `ChangeNotifier` and platform channels without third-party runtime Dart packages. It does not inherit Vizor's form-factor build contract.

The current prototype package/bundle identifier is `com.chainapsis.seal` on both platforms; it does not establish a final product name. Seal was tentative, and `vizor-offline` is a proposed development label. This build profile supports arm64 Android, arm64 iOS and arm64 iOS Simulator on an Apple Silicon macOS host. Android min SDK is 30; actual `KeyInfo.securityLevel` inspection requires API 31, so API 30 is explicitly unverified for custody capability. The native build script defaults to NDK 28.2.13676358 and accepts an explicit `ANDROID_NDK_HOME`. SDK/NDK/Xcode availability is a build prerequisite, not a device-support claim.

Android's local release configuration uses the development debug certificate for prototype inspection. iOS release verification uses `--no-codesign`. Neither artifact establishes the official first-install identity, distribution method, reproducibility or a production signing-key process.

## Native boundary

The Flutter channel is `com.chainapsis.seal/native`. It exposes `nativeCall` (raw UTF-8 JSON typed bytes), `probeCapabilities` and `vaultInventory` (both take no arguments). Secret bytes must never cross this channel. The current account/request/review data contain no spending seed but remain private wallet data outside synthetic fixtures.

`vaultInventory` returns only `{version:1,state:<enum>,profile?:<known profile>}`. States are `empty`, `locked`, `inconsistent`, `corrupt` and `unavailable`; only `locked` includes its exact profile. Android inspects the fixed ciphertext file header/metadata and actual key policy under the creation lock, without initializing vault storage, creating a key or decrypting a payload. iOS queries only non-encrypted Keychain attributes using a fresh noninteractive context, validates its fixed policy marker and public access-control/accessibility metadata, and never requests item data or skips authenticated items. Stable key/blob mismatches are inconsistent; inspection/authentication/provider failures cannot become empty. Native lifecycle/admission changes invalidate queued results. The strict Dart parser rejects unknown versions, states, profiles and extra fields. Inventory does not establish payload integrity, actual userPresence enforcement, physical support or authorization to sign. See [SECURITY.md](SECURITY.md#bootstrap-inventory).

`nativeCall` accepts these exact JSON shapes, rejecting unknown fields and operations:

```json
{"op":"open","account":"<hex AccountExport CBOR>","request":"<hex SigningRequest CBOR>"}
{"op":"review","handle":"<64 lowercase hex characters>"}
{"op":"cancel","handle":"<64 lowercase hex characters>"}
{"op":"reset"}
```

Open/review return `ok`, `handle`, the G1-derived `review`, `reviewHash`, `requestDigest` and `effectHash`. Cancel/reset return only `{"ok":true}`. Failures return `{"ok":false,"error":"<stable code>"}` without input or cryptographic error details. The parser is capped at 256 KiB, including JSON and hex expansion; Rust/native output is capped at 256 KiB and Dart accepts at most 128 KiB. G1's independent CBOR/PCZT limits still apply. These are prototype caps pending device measurements.

The JSON C ABI uses `seal_mobile_call` and `seal_mobile_free`, with a pointer/length owned-response structure in `crates/seal-mobile/include/seal_mobile.h`. Swift copies the bounded result before freeing it exactly once. Android's JNI dispatches through the same Rust owner. The separate fixed-layout direct-native interface below is never a Flutter channel operation. Each app links one `seal-mobile` image; no separately linked handle registry exists. Rust catches unwinding panics at the FFI boundary and zeroizes owned working/output buffers where explicitly implemented. This does not promise perfect memory erasure or protection from a compromised process/OS.

The selected mobile graph excludes the proving host, database, network client and `test-authorization` feature. Only `seal-mobile` enables the privileged `seal-core/native-vault` feature; the independently selected core has no authorization feature. Its consuming `VaultMaterial` completion requires a confirmed canonical vault record; the raw-seed operation completion is crate-private. There is no public generic authorization constructor or signing/hash-signing command. The synthetic test-authorization capability remains unavailable through the app.

## Direct native ordinary-signing boundary

This interface implements shared signing mechanics, not platform authentication. Trusted Kotlin/Swift custody adapters must call it only after deliberate approval and actual protected retrieval; the native coordinators implement that composition, but the shared app does not expose it yet. Rust cannot verify an OS authentication result from plaintext bytes. A native process/OS compromise is outside this enforcement boundary.

- `seal_native_begin` accepts a fixed 128-byte binding: the native review's handle, request digest, review hash and effect hash. It consumes the owned validated request, derives expected bindings internally and creates a random nonzero 32-byte lease. A wrong handle preserves the current review; a matched request with a binding mismatch is discarded and requires rescan. No lease is returned over JSON or Dart.
- `seal_native_status` checks the exact current lease and original deadline. `seal_native_abort` accepts only cancellation, denied or unavailable terminal reasons; there is no successful-authentication reason.
- `seal_native_finish` accepts the exact lease and exactly 80 bytes of canonical vault material through C/JNI only. Raw seeds are rejected. The Rust-owned plaintext copy is zeroized immediately after consuming/revalidating/signing the request. Success returns bounded canonical `SigningResponse` CBOR with a numeric status, using the existing explicit-free ownership contract. Failures return an empty buffer and stable numeric status.

The owner transitions Reviewing -> Authorizing -> Signing -> Responded. The initial scan/open timestamp remains authoritative throughout; approval never renews it. Signing releases the owner mutex so reset/cancel/background can invalidate a pending result. Publication rechecks the exact lease and deadline; late output is discarded without touching a newer operation. A current wrong-account or signing/packaging failure is terminal. Responded stores the original handle/deadline and a zeroizing native lease, preventing a lost display result from silently signing again. Exact native abort, JSON cancel or reset discards it. The native lease cannot finish again. The response itself is not persisted by the owner.

Android JNI accepts only exact-length binding/token arrays, bounds protected bytes before copying, clears Rust-owned copies, and aborts an identified lease on later JNI/panic/packaging failure. Kotlin clears owned plaintext arrays in its encrypted-store component. Swift similarly gates callbacks and borrows protected CFData directly. Its direct-native response handle retains the original Rust allocation until coordinator-controlled discard, background or expiry; it does not make a production `Data` copy. Original deadlines gate persistence and delivery even without a UI timer. Cancellation acknowledgement waits for serial worker cleanup and a verified global reset, and failure blocks replacement custody. Native recovery UI, app composition and real key-access authentication evidence remain required before enabling signing in Flutter.

The host ABI test restores and confirms the public BIP39 fixture through the native vault ABI, then produces a fresh response. `seal-test-host verify-vault-response artifacts/mobile-response.cbor` independently verifies it against that fixture's exact original proven PCZT, required signature set, proof/extraction rules and unchanged transaction effects. `verify-mobile-response` remains a separate verifier for the original raw-seed reference fixture. The iOS test lane exports a fresh actual Swift/native response from its XCTest result and runs the same independent verifier through `scripts/verify-ios-native-vault.py`. Its synthetic Keychain adapter is test-only: this verifies native composition, not OS authentication, whole-app QR E2E, physical custody or chain confirmation.

## Direct native recovery boundary

`seal_vault_create`, `restore`, `words`, `challenge`, `confirm` and `abort` manage one native recovery draft. The direct C/JNI API carries bounded secret dictionary indices and the confirmed 80-byte plaintext record only between native callers and Rust. `seal_vault_validate` validates a protected record without disclosing its UFVK; `seal_vault_export` requires an explicit viewing-key reveal action after protected retrieval. Neither is a Flutter channel command. See [SECURITY.md](SECURITY.md) for the exact BIP39 profile and record semantics.

Drafts exclude scans and requests. Confirmation derives outside the draft mutex, then rechecks the exact in-flight token and original 300-second deadline before releasing material. Cancellation/reset can proceed during derivation and suppress late output without invalidating a replacement. Both platform storage components gate persistence on the current foreground operation. Native recovery modals own custom word controls and draft cancellation through terminal cleanup. Fallback reset requires the current admission generation; a rejected begin cannot reset an existing draft, and stale cleanup preserves a replacement. iOS starts shielded, checks capture before draft creation and immediately before display, and hides content before unexpected disappearance. Unsafe capture, inactivity and cancelled transitions are terminal. Shared app composition remains outstanding; these components do not enable Flutter app custody.

## Review and lifecycle

Open runs `validate_signing_request` against the decoded account and request under G1's testnet NU6.3 policy. Host-provided summaries are not accepted. The Rust owner stores one immutable `ValidatedRequest`, a CSPRNG-generated 32-byte handle, and a monotonic opening time. Duplicate opens fail. Cancel/reset discard it; expired and stale handles fail. Native operations expire at 120 seconds without extending on review. An expired owner is discarded on the next native operation; Flutter also schedules discard before awaiting open so bridge/validation latency does not extend visible lifetime.

The controller rejects late async results using a generation counter and cancels the exact stale handle, which cannot discard a newer request. Platform lifecycle gates close before native reset and reject background calls. iOS additionally rejects callbacks from an older active generation. Background/inactive transitions immediately hide and discard the Flutter review. Process restart starts with an empty owner and no persisted request.

The screen can load only the frozen synthetic account/request assets and display native-derived network/pool, full recipient address, integer amount/fee/change, full change address, memo, expiry height and all three bindings. Text memos escape C0/C1 and Unicode bidi controls, and exact 512-byte memo hex is expandable. Addresses and hashes remain untruncated and wrap left-to-right. There is no clipboard/share export. Signing, vault creation and recovery are visibly unavailable. A successful review is neither a user approval nor an authentication result.

## Platform probes and privacy

Every probe response includes `physicalValidation:false`. `available` describes local primitive observations only; it cannot unlock custody or signing. `unsupported` describes a known unmet prototype requirement, while incomplete/failed measurements remain `unverified`. Profiles are independent; neither platform silently selects a weaker profile after failure.

| Platform | Prototype observations and controls | Mandatory remaining evidence |
| --- | --- | --- |
| Android | Disposable auth-required AES keys; separate StrongBox/TEE generation and actual `KeyInfo.securityLevel` plus secure-hardware authentication check; alias cleanup; `FLAG_SECURE`, overlay/touch protection; cloud/device-transfer exclusions; final APK permission inspection | Named model/OS/patch, real operation-bound authentication and key invalidation, custody/restore, screenshot/OEM/backup/transfer behavior, offline install/update continuity |
| iOS | LocalAuthentication policy availability; disposable synthetic Keychain item using `WhenPasscodeSetThisDeviceOnly` plus `userPresence`; cleanup and native-buffer overwrite; simulator always unverified; native snapshot cover; file sharing disabled | Physical protected-item read and prompt behavior, reuse/invalidation/passcode changes, custody/restore, screenshots/backup/migration, signed provisioning/expiration/offline update continuity |

Android API flags follow [KeyInfo](https://developer.android.com/reference/android/security/keystore/KeyInfo) and [authentication parameters](https://developer.android.com/reference/android/security/keystore/KeyGenParameterSpec.Builder#setUserAuthenticationParameters(int,int)); they do not prove that a later vault operation enforces the same policy. Backup exclusions use both pre-Android-12 and [Android 12+ extraction rules](https://developer.android.com/identity/data/autobackup), because `allowBackup` alone does not establish device-transfer exclusion across OEMs.

The iOS candidate uses Apple's [device-only passcode accessibility](https://developer.apple.com/documentation/security/ksecattraccessiblewhenpasscodesetthisdeviceonly) and [user-presence access control](https://developer.apple.com/documentation/security/secaccesscontrolcreateflags/userpresence). G2.1 does not read/decrypt a protected seed or prove a user-presence prompt. iOS provides no Android-style general INTERNET-permission switch. System/Flutter frameworks contain networking APIs; dependency/binary inspection cannot establish runtime network isolation or the device's radio state.

There is no app telemetry, remote crash service, WebView, deep-link import, transport plugin, wallet sync, RPC, proof generation, finalization or broadcast. Camera and QR composition are not implemented in G2.1. App privacy settings do not establish a physical air gap or an uncompromised OS.

## Verification contract

From the repository root:

```bash
bash scripts/verify-g2.sh host
bash scripts/verify-g2.sh android
bash scripts/verify-g2.sh ios
SEAL_IOS_TEST_DESTINATION='platform=iOS Simulator,id=<simulator UDID>' bash scripts/verify-g2.sh ios-tests
bash scripts/verify-g1.sh
```

The host lane tests Rust sessions/direct-native ownership/FFI, calls the real host-built C ABI with frozen review and BIP39 vault fixtures, including native restore/confirmation and canonical-record signing, independently verifies its produced response in the online host, checks each mobile dependency graph, and runs Flutter formatting/analyzer/controller/widget checks. Android checks the Android-specific Rust/JNI code, builds a development-signed release APK, runs native classifier tests and inspects packaged permissions, architectures, backup resources and certificate. The `ios` build lane builds Simulator Debug and unsigned device Release, then inspects identity, file-sharing flags, arm64 architecture and Rust symbol definitions across every bundled Mach-O image. The separate `ios-tests` lane runs Swift classifier/lifecycle and native-vault component tests through `RunnerTests` on an explicitly selected simulator; the `ios` build lane alone does not run them. `all` includes the test lane and requires the same explicit simulator destination. These lanes never install on a physical device. They do not constitute complete app signing E2E.

Flutter widget tests cover typed capability gating, product preparation/shell, complete review rendering, memo bytes, deadline latency, cancellation/background and late-result races. Deterministic captures use bundled application/icon fonts and include 320px width at 200% text scale. These captures are not camera, biometric, OS snapshot or native-screen evidence.

The optional Android native recovery component lane is run with `python3 scripts/verify-android-recovery.py --serial emulator-<port> --avd <owned-avd-name>`. It refuses physical devices, verifies the selected emulator/AVD and airplane-mode state, and installs only the isolated `.e2e` application and test package. Its release-engine build uses test-source-only synthetic custody/authentication and public account/request assets. It exercises actual native recovery controls, atomic no-replace JNI storage, explicit viewing-key export, one-use native signing, response erasure and cleanup-fault gating. The host independently verifies its fresh response against the exact original PCZT. Production Release inspection rejects the test components/assets. This is a native component lane; it establishes neither whole Flutter app E2E nor real OS authentication, camera exchange, physical air gap or offline distribution.

The iOS `ios-tests` lane additionally presents actual UIKit recovery controls, restores and confirms the public BIP39 fixture, persists through a test-target-only synthetic Keychain, explicitly exports the account and signs the original request through the direct C ABI. The lane exports both that response and the coordinator-only response from XCTest attachments and independently verifies each against the original PCZT. Public-fixture screenshots document the native surface. Separate tests cover unsafe initial capture, a capture change during initial render, accepted-custody cancellation and cancelled disappearance. Release inspection rejects test custody and capture-override symbols. These component tests do not establish whole-app navigation, actual capture signals, OS authentication or physical custody.

Logs, artifact hashes, execution records, goals and independent reviews are local ignored evidence. Versioned fixtures, source and checks define the repeatable contract. Passing G2.1 leaves full G2 app composition, real authentication, backup/transfer and verified offline distribution mandatory. G3 retains physical QR exchange, separate Vizor integration and test-chain acceptance.
