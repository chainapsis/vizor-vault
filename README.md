![Vizor Vault banner](.github/assets/gh-vizor-vault-banner.png)

# Vizor Vault

Vizor Vault is an offline Zcash signer for Android and iOS. It keeps your
recovery material and spending keys on an offline phone and signs transactions
prepared by [Vizor Wallet](https://github.com/chainapsis/vizor-wallet). The two
apps communicate only through QR codes. Vizor Wallet builds, proves and
broadcasts transactions, while Vizor Vault reviews and signs them.

## How it works

1. **Set up Vault.** Create a new vault on an offline phone or restore from
   your 24-word secret passphrase.
2. **Connect Vizor Wallet.** Scan the account QR from Vizor Vault in Vizor
   Wallet. The QR shares private viewing information and an account name. You can
   include a post-quantum public key. Neither option shares spending keys.
3. **Prepare.** Vizor Wallet builds a transaction and displays a signing
   request QR.
4. **Review and sign.** Scan the request in Vizor Vault, verify the details on
   screen, approve and authenticate to display the signed response QR.
5. **Broadcast.** Scan the signed response in Vizor Wallet to broadcast.

## Features

- **Offline by design.** Vault exchanges wallet data only by QR. It has no network
  sync, RPC, proving, telemetry or remote crash reporting.
- **Independent review.** Vault treats every scanned QR as untrusted, validates
  signing requests against the selected account and network, and signs only
  approved requests.
- **Encrypted on-device custody.** Vaults are encrypted with Argon2id and
  ChaCha20-Poly1305, bound to Android Keystore or iOS Keychain, and protected
  by a PIN or password (with optional biometrics).
- **Multi-vault and multi-network.** Store up to five vaults per installation
  and switch between Mainnet and Testnet.
- **Passphrase accounts.** An optional BIP39 passphrase opens a separate
  account for the same 24 words. To recover it, you need both the words
  and that passphrase.
- **Post-quantum support.** Vault can export one post-quantum public key
  and sign ZIP 333 Bonsai transactions.

## Downloads & platforms

Coming soon to the App Store and Google Play.

- **Android:** Android 11 (API 30) or newer (`arm64-v8a`)
- **iOS:** iOS 15.0 or newer (`arm64`)

You can also try the QR signing flow in the browser with the
[Vizor Vault demo](https://vizor-vault-demo.vercel.app) (synthetic transactions
only).

## Build from source

Use [Rust](https://rustup.rs/) 1.97.1 (`rust-toolchain.toml`) and
[FVM](https://fvm.app/) with Flutter 3.50.0 (`app/.fvmrc`).

- **Android** requires the Android SDK and NDK (default `28.2.13676358`).
  Run `rustup target add aarch64-linux-android`. Android JVM checks
  require JDK 21 or newer.
- **iOS** requires macOS and Xcode. Run `rustup target add aarch64-apple-ios`
  for devices or `rustup target add aarch64-apple-ios-sim` for the simulator.

For host verification, use Python 3.11 or newer with the packages in
[`app/design/icons/requirements.txt`](app/design/icons/requirements.txt) and install
[`cargo-nextest`](https://nexte.st/). Run the checks from the repository root.

```sh
bash scripts/verify.sh host
```

The [desktop host](simulator) runs the Vault mobile UI on macOS 14 or later.
See the [simulator guide](crates/vizor-vault-simulator/README.md#desktop-window)
for setup and pairing instructions.
Run `python3 scripts/vault-gui.py` for an interactive window or
`python3 scripts/vault-gui.py --test` for offscreen signing and QR verification.
Both use a disposable public Testnet vault. In the interactive app, use the
macOS Camera menu to scan a Wallet window or a phone shown to the webcam.

Build an Android debug APK (this automatically compiles the Rust libraries):

```sh
cd app
fvm flutter pub get --enforce-lockfile
fvm flutter build apk --debug
```

For signed release builds, see [`scripts/mobile/`](scripts/mobile).

## Repository structure

- [`app/`](app): Flutter app with Android (Kotlin) and iOS (Swift) hosts
- [`crates/`](crates): Rust workspace, including the public
  [`vizor-vault-protocol`](crates/vizor-vault-protocol) and
  [`vizor-vault-core`](crates/vizor-vault-core) libraries (see
  [`.github/CRATE_RELEASE.md`](.github/CRATE_RELEASE.md))
- [`docs/`](docs): Project documentation
- [`examples/`](examples): Browser QR protocol demo
- [`scripts/`](scripts): Verification, build and release scripts
- [`simulator/`](simulator): macOS host (Swift and Dart) and offscreen tests
  for the [Rust simulator backend](crates/vizor-vault-simulator)

See [`PROTOCOL.md`](crates/vizor-vault-protocol/PROTOCOL.md) for the wire
format.

## Security

Please report suspected vulnerabilities privately as described in
[SECURITY.md](SECURITY.md). Never send real recovery phrases, seeds or keys.

## Documentation

- [Documentation website](website/README.md): setup, security and wallet
  integration, with an [integration guide](website/content/developers/introduction.md)
  and a [companion wallet example](website/examples/companion-wallet).
- [Architecture](docs/ARCHITECTURE.md): responsibilities of Vault and Vizor
  Wallet, validation boundaries and modules.
- [Security baseline](docs/SECURITY.md): trust assumptions, custody, recovery,
  authorization and privacy.
- [QR transport](docs/QR_TRANSPORT.md): scan sessions, bounds and QR display.
- [Wallet feature parity](docs/WALLET_PARITY.md): supported Vizor Wallet
  features for Vault accounts.

## License

Apache License 2.0. See [LICENSE](LICENSE).
