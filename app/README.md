# Offline signer mobile app

Android/iOS QR-only signer using Flutter, the shared Rust validator and native Kotlin/Swift custody adapters. The implemented interface displays Vizor Vault. Preparation, measured protection-profile selection, Home/Security/Settings and the ordinary signing route are connected.

Native creation/restoration, backup confirmation, protected phrase viewing,
account export, address ownership and one-use signing are connected to the
product flow. Ownership and platform boundaries are specified in the
[architecture](../docs/ARCHITECTURE.md); custody and acceptance requirements
are in the [security contract](../docs/SECURITY.md#threat-model-and-evidence).

The UI follows the root `DESIGN.md` contract and bundles Geist, Geist Mono, Young Serif Medium and Material Symbols Rounded. Font sources and licence texts are in `assets/fonts/licenses/`.

Run checks from the repository root with `bash scripts/verify.sh host|android|ios`. Flutter is pinned through FVM in `app/.fvmrc`; Android and iOS builds invoke the shared native build script. Physical-device installation and production signing are separate work.

Android JVM tests include Robolectric SDK 36 and require JDK 21 or newer. Set
`JAVA_HOME` to that JDK. The Android lane checks this before building, and Gradle
supplies the test-worker module export. The app still compiles Java 17 bytecode.

To save Flutter review captures, run this from `app/` with an explicit output directory.

```sh
fvm flutter test --no-pub --dart-define=VAULT_CAPTURE_DIRECTORY="$PWD/artifacts/flutter-captures" test/visual_capture_test.dart
```

Without the define, the test writes no captures. It loads Flutter's bundled
Material Icons font and renders at 390 logical pixels and at 320 logical
pixels with 200% text scaling.
