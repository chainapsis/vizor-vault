# Offline signer mobile prototype

Android/iOS product shell using the shared native validator. It includes the preparation checklist, typed fail-closed capability observations, limited Home/Security/Settings surfaces, and a clearly separated synthetic QR review workflow.

No vault, recovery, account export, production authorization or signing operation is exposed to Flutter. Shared native BIP39 vault/signing primitives, an iOS protected-store/coordinator and an Android encrypted-store component exist. Dedicated native screens, Android authentication coordination and product-flow composition remain outstanding. A disposable native capability probe can report that platform primitives are present, but it never makes custody eligible. The unavailable controls remain disabled until native implementations and physical acceptance exist. See [the mobile contract](../docs/G2_MOBILE.md) for architecture, commands, platform differences and remaining physical validation.

The UI follows the root `DESIGN.md` contract and bundles Geist, Geist Mono and Young Serif under the SIL Open Font License. License texts are in `assets/fonts/licenses/`.

Run checks from the repository root with `bash scripts/verify-g2.sh host|android|ios`. Flutter is pinned through FVM; Android and iOS builds invoke the shared native build script. Physical-device installation and production signing are separate work.

Generate the deterministic Flutter review captures from `app/` with `fvm flutter test --no-pub test/visual_capture_test.dart`. The test loads the Material Icons font from Flutter's bundled `fonts/MaterialIcons-Regular.otf` asset, so plain host verification and focused capture runs produce the same icon rendering. Outputs are written to `artifacts/flutter-captures/` at 390 logical pixels and at 320 logical pixels with 200% text scaling.
