# Vizor Vault app

The Android and iOS app. Flutter draws the screens and holds the app state. Native Kotlin and Swift code owns custody: creating and restoring wallets, entering and showing recovery words, protected storage and authentication. The Rust `vault-mobile` bridge validates requests and signs.

Flutter receives only opaque handles, non-secret review models and status. Recovery words, credentials and seed material never reach it.

Flutter is pinned through FVM (`.fvmrc`).
