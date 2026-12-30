#!/bin/sh
set -eu
cargo build --release --locked --target aarch64-apple-ios-sim \
    --no-default-features --features verify --bin prove
sim=$(xcrun simctl create "NU9-bench-$$" com.apple.CoreSimulator.SimDeviceType.iPhone-12-mini \
    com.apple.CoreSimulator.SimRuntime.iOS-27-0)
cleanup() {
    xcrun simctl shutdown "$sim" || true
    xcrun simctl delete "$sim"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
xcrun simctl bootstatus "$sim" -b >&2
for run in 1 2 3 4 5; do
    xcrun simctl spawn "$sim" "$PWD/target/aarch64-apple-ios-sim/release/prove"
done
