# Vault QR Bench

Use only this standalone Debug application with Wallet QR Bench. The signer
reconstructs the published Testnet zero-entropy fixture in memory. There is
no onboarding, credential prompt, protected store, real account or network.
This exercises the QR codec, review, one-use approval and native signing.
It cannot establish protected-read performance, production UI or hardware
qualification. Product limits stay unchanged.

## Build from this directory

Use the pinned Flutter SDK and a Rust toolchain with the selected target.
Only ARM64 is wired. Start with `fvm flutter pub get`. For an Apple Silicon
simulator run the following.

```sh
cargo build --manifest-path native/Cargo.toml --locked --target aarch64-apple-ios-sim
fvm flutter build ios --debug --simulator -t lib/main_bench.dart --dart-define=BENCH_BUILD=$(git rev-parse HEAD)
```

For iOS hardware use the `aarch64-apple-ios` Rust target and Xcode Debug
with the same Flutter target and define, under development signing only.
For Android on macOS, set ANDROID_NDK_HOME to the installed NDK directory.

```sh
BIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/darwin-x86_64/bin"
export CC_aarch64_linux_android="$BIN/aarch64-linux-android24-clang"
export CXX_aarch64_linux_android="$BIN/aarch64-linux-android24-clang++"
export AR_aarch64_linux_android="$BIN/llvm-ar"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$CC_aarch64_linux_android"
cargo build --manifest-path native/Cargo.toml --locked --target aarch64-linux-android
mkdir -p android/app/src/debug/benchLibs/arm64-v8a
cp native/target/aarch64-linux-android/debug/libvault_qr_bench.so android/app/src/debug/benchLibs/arm64-v8a/
fvm flutter build apk --debug --target-platform android-arm64 -t lib/main_bench.dart --dart-define=BENCH_BUILD=$(git rev-parse HEAD)
```

## Run

1. Open **Show public account QR**. Pair from Wallet and tap **Reset** here.
2. Choose the same shape and width on both phones. Tap **Scan request**.
   Check the native summary and tap **Sign with public fixture** once.
3. Let Wallet scan the response. Tap **Wallet verified** only after Wallet
   displays **Verified and discarded**. Wallet is authoritative. For a
   refusal reset both ends. Each run needs a fresh request.
4. Keep both apps foregrounded. Reset and background count as refusals.
   A transfer times out in ten minutes. The review and signing checks
   each have a 120-second limit. Each terminal result appends a line to
   Documents/signing-results.jsonl (Android app_flutter). Start frames
   are zero-based. Counters describe callbacks and playback ticks, and RSS
   high water is process-wide. No raw frames or signatures belong in results.

See the companion Wallet bench README for the trial matrix and role swap.
