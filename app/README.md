# Offline Signer Mobile App

Flutter + Kotlin/Swift + Rust QR-only signer. Flutter is pinned via FVM (`app/.fvmrc`); Android JVM tests require JDK 21+.

From the repository root run `bash scripts/verify.sh host`. Choose `bash scripts/verify.sh android` or `bash scripts/verify.sh ios` for platform checks. For native simulator tests, set `VAULT_IOS_TEST_DESTINATION` to `platform=iOS Simulator,id=<simulator UDID>` and run `bash scripts/verify.sh ios-tests`. See [architecture](../docs/ARCHITECTURE.md), [security](../docs/SECURITY.md#threat-model-and-evidence) and [design](../docs/DESIGN.md).
