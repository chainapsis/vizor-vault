#!/usr/bin/env bash
set -euo pipefail

task_root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$task_root"
lane="${1:?Usage: build-mobile-native.sh android|ios [build|clippy]}"
task_action="${2:-build}"
case "$task_action" in build|clippy) ;; *) echo "Unknown native action: $task_action" >&2; exit 1 ;; esac
task_network_command=(python3 "$task_root/scripts/read-signer-network.py")
if [[ "${CONFIGURATION:-}" == Release || "${SEAL_REQUIRE_EXPLICIT_NETWORK:-false}" == true ]]; then
  task_network_command+=(--require-explicit)
fi
task_network="$("${task_network_command[@]}")"
task_features=(--no-default-features --features "$task_network")

case "$lane" in
  android)
    task_sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}"
    task_ndk="${ANDROID_NDK_HOME:-$task_sdk/ndk/28.2.13676358}"
    task_toolchain="$task_ndk/toolchains/llvm/prebuilt/darwin-x86_64/bin"
    task_target="aarch64-linux-android"
    test -x "$task_toolchain/aarch64-linux-android30-clang" || {
      echo "Android NDK 28.2.13676358 is required; set ANDROID_NDK_HOME for an explicit alternative." >&2
      exit 1
    }
    export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$task_toolchain/aarch64-linux-android30-clang"
    export CC_aarch64_linux_android="$task_toolchain/aarch64-linux-android30-clang"
    export AR_aarch64_linux_android="$task_toolchain/llvm-ar"
    task_output="$task_root/app/android/app/src/main/jniLibs/arm64-v8a"
    task_library="libseal_mobile.so"
    ;;
  ios)
    task_platform="${PLATFORM_NAME:-iphoneos}"
    case "$task_platform" in
      iphoneos) task_target="aarch64-apple-ios" ;;
      iphonesimulator) task_target="aarch64-apple-ios-sim" ;;
      *) echo "Unsupported Apple platform: $task_platform" >&2; exit 1 ;;
    esac
    export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-13.0}"
    task_output="$task_root/app/ios/Native/$task_platform"
    task_library="libseal_mobile.a"
    ;;
  *) echo "Unknown native build lane: $lane" >&2; exit 1 ;;
esac

rustup target list --installed | grep -qx "$task_target" || {
  echo "Missing Rust target; run: rustup target add $task_target" >&2
  exit 1
}
# Cargo resolves environment/config flags before this wrapper adds path maps.
export SEAL_NATIVE_INHERITED_RUSTC_WRAPPER="${RUSTC_WRAPPER:-${CARGO_BUILD_RUSTC_WRAPPER:-}}"
export RUSTC_WRAPPER="$task_root/scripts/native-build-rustc.py"

if [[ "$task_action" == clippy ]]; then
  cargo clippy --locked --release -p seal-mobile "${task_features[@]}" --lib --target "$task_target" --target-dir "$task_root/target" -- -D warnings
  exit 0
fi
cargo build --locked --release -p seal-mobile "${task_features[@]}" --target "$task_target" --target-dir "$task_root/target"
python3 "$task_root/scripts/check-rng-backend.py" \
  --library "$lane=$task_root/target/$task_target/release/$task_library" \
  --output "$task_root/artifacts/rng-backend-$task_target.json"
mkdir -p "$task_output"
cp "$task_root/target/$task_target/release/$task_library" "$task_output/$task_library"
echo "Built $task_network native session library for $task_target."
