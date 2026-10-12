# Offline Signer Mobile Foundation Contract

G2.1 provides a synthetic Android/iOS review prototype. It connects Flutter to the G1 validator through one native Rust session owner and probes platform primitives. It has no vault, recovery flow, seed access, authorization or signing operation. Full G2 custody acceptance and G3 camera/Vizor integration remain separate requirements. [QR_TRANSPORT.md](QR_TRANSPORT.md) describes the subsequent synthetic camera-review software milestone; it does not add custody or signing.

## Components and build profile

| Component | Implemented responsibility |
| --- | --- |
| `app/lib/ui/` | Flutter screen, controller, visible review, lifecycle discard and late-result rejection |
| `app/lib/data/` | Bounded non-secret native service and immutable presentation model |
| `crates/seal-mobile/` | Testnet-only G1 request validation, one immutable pending session, C ABI and Android JNI |
| `app/android/` | Kotlin bridge, disposable Keystore probe, foreground gate and screen/backup configuration |
| `app/ios/` | Swift bridge, disposable Keychain probe, foreground gate and native snapshot cover |

Flutter 3.47.2 is pinned in `.fvmrc`; Rust 1.95.0 is pinned in `rust-toolchain.toml`. Use `fvm flutter` and `fvm dart`. The small app uses Flutter `ChangeNotifier` and platform channels without third-party runtime Dart packages. It does not inherit Vizor's form-factor build contract.

The current prototype package/bundle identifier is `com.chainapsis.seal` on both platforms; it does not establish a final product name. Seal was tentative, and `vizor-offline` is a proposed development label. This build profile supports arm64 Android, arm64 iOS and arm64 iOS Simulator on an Apple Silicon macOS host. Android min SDK is 30; actual `KeyInfo.securityLevel` inspection requires API 31, so API 30 is explicitly unverified for custody capability. The native build script defaults to NDK 28.2.13676358 and accepts an explicit `ANDROID_NDK_HOME`. SDK/NDK/Xcode availability is a build prerequisite, not a device-support claim.

Android's local release configuration uses the development debug certificate for prototype inspection. iOS release verification uses `--no-codesign`. Neither artifact establishes the official first-install identity, distribution method, reproducibility or a production signing-key process.

## Native boundary

The Flutter channel is `com.chainapsis.seal/native`. It exposes exactly `nativeCall` (raw UTF-8 JSON typed bytes) and `probeCapabilities` (no arguments). Secret bytes must never cross this channel. The current account/request/review data contain no spending seed but remain private wallet data outside synthetic fixtures.

`nativeCall` accepts these exact JSON shapes, rejecting unknown fields and operations:

```json
{"op":"open","account":"<hex AccountExport CBOR>","request":"<hex SigningRequest CBOR>"}
{"op":"review","handle":"<64 lowercase hex characters>"}
{"op":"cancel","handle":"<64 lowercase hex characters>"}
{"op":"reset"}
```

Open/review return `ok`, `handle`, the G1-derived `review`, `reviewHash`, `requestDigest` and `effectHash`. Cancel/reset return only `{"ok":true}`. Failures return `{"ok":false,"error":"<stable code>"}` without input or cryptographic error details. The parser is capped at 256 KiB, including JSON and hex expansion; Rust/native output is capped at 256 KiB and Dart accepts at most 128 KiB. G1's independent CBOR/PCZT limits still apply. These are prototype caps pending device measurements.

The C ABI contains only `seal_mobile_call` and `seal_mobile_free`, with a pointer/length owned-response structure in `crates/seal-mobile/include/seal_mobile.h`. Swift copies the bounded result before freeing it exactly once. Android's JNI symbol dispatches directly through the same Rust owner. Each app links one `seal-mobile` image; no separately linked handle registry exists. Rust catches unwinding panics at the FFI boundary and zeroizes owned working/output buffers where explicitly implemented. This does not promise perfect memory erasure or protection from a compromised process/OS.

The selected mobile graph excludes the proving host, database, network client and `test-authorization` feature. The mobile API provides no authorization constructor, generic signing/hash-signing method, seed/recovery interface or bypass. G1's synthetic signing test capability is unavailable through this app.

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

The host lane tests Rust sessions/FFI, calls the real host-built C ABI with frozen fixtures, checks each mobile dependency graph independently, and runs Flutter formatting/analyzer/controller/widget checks. Android builds a development-signed release APK, runs native classifier tests and inspects packaged permissions, architectures, backup resources and certificate. The `ios` build lane builds Simulator Debug and unsigned device Release, then inspects identity, file-sharing flags, arm64 architecture and Rust symbol definitions across every bundled Mach-O image. The separate `ios-tests` lane runs Swift classifier/lifecycle unit tests through `RunnerTests` on an explicitly selected simulator; the `ios` build lane alone does not run them. `all` includes the test lane and requires the same explicit simulator destination. These lanes never install on a physical device.

Flutter widget tests cover complete review rendering at 390×844 with 1.6 text scale, memo bytes, deadline latency, cancellation/background and late-result races. The home capture uses the test renderer; optional `SEAL_TEST_FONT_DIR` may point to the pinned SDK's `bin/cache/artifacts/material_fonts` for visual inspection. This capture is not camera, biometric, OS snapshot or native-screen evidence.

Logs, artifact hashes, execution records, goals and independent reviews are local ignored evidence. Versioned fixtures, source and checks define the repeatable contract. Passing G2.1 leaves full G2 seed custody, native recovery UI, real authentication, backup/transfer and verified offline distribution mandatory. G3 retains physical QR exchange, separate Vizor integration and test-chain acceptance.
