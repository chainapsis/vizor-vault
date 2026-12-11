#!/usr/bin/env bash
set -euo pipefail

task_root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$task_root"
lane="${1:?Usage: build-mobile-native.sh android|ios [build|clippy]}"
task_action="${2:-build}"
case "$task_action" in build|clippy) ;; *) echo "Unknown native action: $task_action" >&2; exit 1 ;; esac

case "$lane" in
  android)
    task_sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}"
    task_ndk="${ANDROID_NDK_HOME:-$task_sdk/ndk/28.2.13676358}"
    task_host_os="$(uname -s)"
    case "$task_host_os" in
      Darwin) task_ndk_host="darwin-x86_64" ;;
      Linux) task_ndk_host="linux-x86_64" ;;
      *) printf 'Unsupported Android NDK host OS: %s\n' "$task_host_os" >&2; exit 1 ;;
    esac
    task_toolchain="$task_ndk/toolchains/llvm/prebuilt/$task_ndk_host/bin"
    task_target="aarch64-linux-android"
    test -x "$task_toolchain/aarch64-linux-android30-clang" || {
      echo "Android NDK 28.2.13676358 is required; set ANDROID_NDK_HOME for an explicit alternative." >&2
      exit 1
    }
    export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$task_toolchain/aarch64-linux-android30-clang"
    export CC_aarch64_linux_android="$task_toolchain/aarch64-linux-android30-clang"
    export AR_aarch64_linux_android="$task_toolchain/llvm-ar"
    task_output="$task_root/app/android/app/src/main/jniLibs/arm64-v8a"
    task_library="libvault_mobile.so"
    task_old_library="libseal_mobile.so"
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
    task_library="libvault_mobile.a"
    task_old_library="libseal_mobile.a"
    ;;
  *) echo "Unknown native build lane: $lane" >&2; exit 1 ;;
esac

rustup target list --installed | grep -qx "$task_target" || {
  echo "Missing Rust target; run: rustup target add $task_target" >&2
  exit 1
}
# Cargo resolves environment/config flags before this wrapper adds path maps.
export VAULT_NATIVE_INHERITED_RUSTC_WRAPPER="${RUSTC_WRAPPER:-${CARGO_BUILD_RUSTC_WRAPPER:-}}"
export RUSTC_WRAPPER="$task_root/scripts/native-build-rustc.py"

if [[ "$task_action" == clippy ]]; then
  task_clippy_allow=()
  # Pinned Clippy 0.1.97 reports missing_const_for_thread_local on already-const
  # thread_local! initializers for aarch64-linux-android only (reproduced without
  # Vault code). Host Clippy still enforces this lint on the same items.
  [[ "$lane" == android ]] && task_clippy_allow=(-A clippy::missing_const_for_thread_local)
  cargo clippy --locked --release -p vault-mobile --lib --target "$task_target" --target-dir "$task_root/target" -- -D warnings ${task_clippy_allow[@]+"${task_clippy_allow[@]}"}
  exit 0
fi
task_test_features=()
if [[ "$lane" == ios && "$task_platform" == iphonesimulator && "${CONFIGURATION:-}" == Debug && "${ENABLE_TESTABILITY:-}" == YES ]]; then
  task_test_features=(--features native-test-isolation)
fi
cargo build --locked --release -p vault-mobile --target "$task_target" --target-dir "$task_root/target" ${task_test_features[@]+"${task_test_features[@]}"}
python3 "$task_root/scripts/check-rng-backend.py" \
  --library "$lane=$task_root/target/$task_target/release/$task_library" \
  --output "$task_root/artifacts/rng-backend-$task_target.json"
mkdir -p "$task_output"
rm -f "$task_output/$task_old_library"
cp "$task_root/target/$task_target/release/$task_library" "$task_output/$task_library"
echo "Built runtime-network native session library for $task_target."
