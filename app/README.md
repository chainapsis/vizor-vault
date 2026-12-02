# Offline signer mobile app

Android/iOS QR-only signer using Flutter, the shared Rust validator and native Kotlin/Swift custody adapters. The implemented interface displays Vizor Vault. Preparation, measured protection-profile selection, Home/Security/Settings and the ordinary signing route are connected.

Native creation/restoration, backup confirmation, protected phrase viewing, account export, address ownership and one-use signing are connected to the product flow. Flutter exchanges opaque owners, non-secret review models and status; recovery words, credentials and seed material stay native. Runtime protection checks reject software or unknown Android custody and enforce the selected platform profile. A measured candidate does not establish a supported device, real OS authentication or physical acceptance. See [the mobile contract](../docs/G2_MOBILE.md) and [product acceptance](../docs/PRODUCT_ACCEPTANCE.md) for exact software evidence and the remaining platform gates.

The UI follows the root `DESIGN.md` contract and bundles Geist, Geist Mono, Young Serif Medium and Material Symbols Rounded. Font sources and licence texts are in `assets/fonts/licenses/`.

Run checks from the repository root with `bash scripts/verify.sh host|android|ios`. Flutter is pinned through FVM in `app/.fvmrc`; Android and iOS builds invoke the shared native build script. Physical-device installation and production signing are separate work.

Android JVM tests include Robolectric SDK 36 and require JDK 21. Set `JAVA_HOME`
to that JDK and pass `--add-exports=java.base/jdk.internal.access=ALL-UNNAMED`
to the test JVM, for example through `JAVA_TOOL_OPTIONS`, when running the
Android lane. The app still compiles Java 17 bytecode.

Generate the deterministic Flutter review captures from `app/` with `fvm flutter test --no-pub test/visual_capture_test.dart`. The test loads the Material Icons font from Flutter's bundled `fonts/MaterialIcons-Regular.otf` asset, so plain host verification and focused capture runs produce the same icon rendering. Outputs are written to `artifacts/flutter-captures/` at 390 logical pixels and at 320 logical pixels with 200% text scaling.
