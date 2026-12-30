#!/bin/sh
# Compare a minimal iOS executable before and after retaining the Regtest entry.
set -eu
export IPHONEOS_DEPLOYMENT_TARGET=15.0
export CFLAGS_aarch64_apple_ios=-miphoneos-version-min=15.0
cargo build --release --locked --target aarch64-apple-ios --no-default-features --lib
cd target/aarch64-apple-ios/release
archive=libnu9_mobile_bench.a
xcrun strip -S -x -o stripped.a "$archive"
link() {
    xcrun --sdk iphoneos clang -target arm64-apple-ios15.0 -Os -Wl,-dead_strip \
        -framework Security -framework CoreFoundation "$@" -x c -
}
echo 'int main(void) { return 0; }' | link -o empty
echo 'extern void nu9_mobile_bench(void); int main(void) { nu9_mobile_bench(); }' |
    link "$archive" -o linked
xcrun strip -x empty linked
wc -c "$archive" stripped.a empty linked
echo "linked delta (B) = $(( $(stat -f%z linked) - $(stat -f%z empty) ))"
