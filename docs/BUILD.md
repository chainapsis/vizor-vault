# Build and run Vizor Vault and Vizor Companion

Vault is the offline signer and runs on a phone. Companion is the online Vizor
wallet that creates requests and broadcasts the signed result. Companion can run
on a Mac, so one phone is enough; it can also run on a second phone.

## Prerequisites

- Apple Silicon Mac with Xcode
- [FVM](https://fvm.app) (each repository pins its own Flutter version in `.fvmrc`)
- rustup
- For Android: Android SDK, Android NDK and JDK 17

Run `fvm install` once in each repository. Vault also needs the arm64 Rust
targets:

```bash
rustup target add aarch64-linux-android aarch64-apple-ios
```

## Vizor Vault

```bash
git clone https://github.com/chainapsis/vizor-offline-wallet-poc.git
cd vizor-offline-wallet-poc/app
fvm flutter pub get
```

Build from `main`. The Rust signing library is built automatically by Gradle and
Xcode.

### Android

A release build needs a signing key. Create `app/android/key.properties`
(ignored by Git):

```properties
storeFile=/path/to/your.jks
storePassword=...
keyAlias=...
keyPassword=...
```

If you have no keystore yet:

```bash
keytool -genkeypair -keystore ~/vault.jks -alias vault -keyalg RSA -keysize 4096 -validity 10000
```

Build and install:

```bash
fvm flutter build apk --target-platform android-arm64
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

`--target-platform android-arm64` is required. Vault ships arm64 only, and
Gradle's dependency verification rejects the other Flutter engine artifacts.

### iOS

The project does not store a development team, so pass it to `xcodebuild`:

```bash
fvm flutter build ios --no-codesign --config-only
xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner -configuration Release \
  -destination generic/platform=iOS -derivedDataPath ios/build \
  DEVELOPMENT_TEAM=SZTB68DXM4 -allowProvisioningUpdates
xcrun devicectl device install app --device <DEVICE_ID> \
  ios/build/Build/Products/Release-iphoneos/Runner.app
```

Find `<DEVICE_ID>` with `xcrun devicectl list devices`. The iPhone needs
Developer Mode turned on.

### Phones

Use a real phone. Android 12 or later with hardware-backed keystore, or an
iPhone with a passcode. Simulators and emulators cannot hold a wallet.

## Vizor Companion

The matching Companion source is branch `rowan/companion-swap-pay-vault` in the
private Companion repository. The repository's default branch is older and does
not match this Vault.

```bash
git clone https://github.com/chainapsis/vizor-wallet-offline-companion.git
cd vizor-wallet-offline-companion
git checkout rowan/companion-swap-pay-vault
fvm flutter pub get
```

> **Warning:** Companion uses the same app ID as the official Vizor app
> (`com.keplr.vizor`). On a Mac that has the official Vizor installed, this
> build opens the same wallet data. On a phone it replaces the official app.
> Build and run it on a Mac user account or a phone that does not have a real
> Vizor wallet.

### macOS (desktop)

The desktop layout is the default, so no form-factor flag is needed:

```bash
fvm flutter build macos --debug
open build/macos/Build/Products/Debug/Vizor.app
```

Use `--debug`. The Release configuration is set up for the Developer ID
signing used by official releases and fails without that profile.

The Mac's camera scans Vault's QR codes. Continuity Camera with an iPhone also
works; pick the camera from the scan screen.

### Phone builds

Phone builds need `--dart-define=VIZOR_FORM_FACTOR=mobile`. Without it the app
starts in its desktop layout.

#### Android

```bash
fvm flutter build apk --dart-define=VIZOR_FORM_FACTOR=mobile
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

Without `ANDROID_KEYSTORE_PATH`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`
and `ANDROID_KEY_PASSWORD` in the environment, the release APK is signed with
the debug key. Adding `--target-platform android-arm64` builds only for arm64
phones and is much faster.

#### iOS

The project already uses team `SZTB68DXM4`, so Flutter signs it directly:

```bash
fvm flutter build ios --dart-define=VIZOR_FORM_FACTOR=mobile
xcrun devicectl device install app --device <DEVICE_ID> build/ios/iphoneos/Runner.app
```

## Pair and sign

1. On the Vault phone, open Vault, unlock with the device passcode, and create
   or restore a wallet.
2. In Vault, tap **Connect a wallet app**, then tap
   **I'm ready, show my QR code** to show the account QR. This reveal does not
   request a wallet PIN or OS authentication.
3. In Companion, add the wallet by scanning that account QR. On desktop:
   **Accounts → Add account → Import Account → Connect Vizor Vault**.
4. In Companion, create a send. It shows a request QR.
5. In Vault, tap **Scan request**, scan it, review, slide to approve, and enter
   the passcode.
6. Scan Vault's response QR with Companion. Companion broadcasts the transaction.

Both apps must be on the same network. Vault starts on Mainnet; Testnet is a
switch in Vault's Settings. A request from the other network shows
**Wrong network**.

To check a receive address, scan the address QR that Companion shows with
Vault's **Scan request**.

## Updating an installed app

An update keeps the app's data only if it is signed with the same key (Android)
or the same team and bundle ID (iOS) as the installed app. Otherwise the install
fails, and removing the app deletes its data. For Vault that means the wallet,
so have the recovery words before removing it.

After installing Vault, turn off USB debugging and the phone's radios
(Wi-Fi, Bluetooth, cellular, NFC) before using it.
