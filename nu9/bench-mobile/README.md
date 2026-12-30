# NU9 mobile Key Switch measurements

The largest of 33 Regtest proofs used **56,565 B** in a synthetic Vault response, leaving **1,005 B** under the ordinary byte ceiling. At 882 B per primary frame it required 65 frames, one too many for Vault's coarser display option. Keep the existing limits. A production Key Switch schema and a worst-case proof bound are still open.

Measured on Apple M5 Pro with rustc 1.97.1, Xcode 27.0 (27A266a) and the adapter at `87bd2e484`. Run commands from this standalone workspace with Cargo's default target directory.

```sh
cargo test --release
cargo clippy --all-targets -- -D warnings
cargo run --release --locked --bin qr
sh simulator.sh
sh footprint.sh
(cd ../.. && python3 scripts/check-zakura-dependencies.py)
```

The checked-in `regtest.bin` contains the synthetic [host](../src/upstream/tests/host.rs)'s 3,336 B request, 64 B commitment and 32 B full-transaction SigHash. It uses the adapter test's public dummy seed, account 0, tip 999, one 10×2 JoinSplit and no old spends. To replace it with a fresh randomized fixture, run `cargo run --release --example fixture`. Only the generator imports the host test modules. Every proof follows the public derive, review, approve and authorize path, checks the host SigHash and uses OS randomness.

## QR round trip on macOS

The [upstream reply](https://github.com/zakura-core/wallet-libraries/blob/22eb4e6d74d4ce739c1935fae7413b0a8d467b69/librustzcash/zcash_client_backend/src/pq_shielded/keystone.rs#L172-L175) consists of HWKS v14 kind 4, a little-endian u32 length and the proof. Vault has no Key Switch field. To exercise the actual closed response codec, this benchmark stores the reply in one synthetic Testnet `SigningRoundResponse` member with 64 B Ironwood slots followed by seven 7,812 B QuantumSafe slots, zero-padding the tail. These are inert byte containers with dummy bindings and no valid payment signatures. The local pending-PQ flag selects unified admission. Ordinary headroom is a byte comparison only. Never submit this carrier to a wallet.

An earlier batch at `aa1b42a52` reached 56,374 B raw and 56,701 B wrapped (869 B spare). The smaller maximum below reflects a new randomized sample after #941.

The median and largest proofs by length pass Common's `KeySwitchAuthKey::verify`. Each scan checks equality of the entire decoded response and the extracted proof. The size-only row serializes the [earlier maximum length](../README.md) with zero bytes. It is excluded from scans.

[Mobile playback](../../crates/vizor-vault-mobile/src/display.rs) uses 882 B primary and 441 B coarse via `with_packing(1)` only up to 64 primary frames (56,448 B). The 800 B row is the protocol default for comparison. Vault uses bounded source and repair cycles. Each row starts at sequence 1 with a fresh encoder and pending-PQ reassembler. The loss probability uses a seeded draw per displayed frame (0x5eed), so the realized fraction varies. Shown includes drops. Estimated seconds equal shown divided by fps.

Encode sums response serialization, encoder setup and frame generation through completion. Decode sums receive calls including repair and Protobuf decoding. These single-run timings exclude proof work, synthetic carrier construction, equality checks, QR rendering and camera work.

```text
size-only raw=56278 hwks=56288 wrapped=56633 ordinary(57570)=+937 unified(131072)=+74439 B
verified-median/33 raw=55574 hwks=55584 wrapped=55885 ordinary(57570)=+1685 unified(131072)=+75187 B
piece_B loss source shown received dropped encode_ms decode_ms s@8 s@10 s@12
441 0% 128 128 128 0 0.138665 0.104584 16.000 12.800 10.667
441 10% 128 147 128 19 0.197625 0.178254 18.375 14.700 12.250
441 20% 128 166 128 38 0.177665 0.183415 20.750 16.600 13.833
800 0% 70 70 70 0 0.095295 0.090282 8.750 7.000 5.833
800 10% 70 84 70 14 0.220249 0.197377 10.500 8.400 7.000
800 20% 70 92 70 22 0.227998 0.201627 11.500 9.200 7.667
882 0% 64 64 64 0 0.095169 0.090833 8.000 6.400 5.333
882 10% 64 78 64 14 0.160207 0.174127 9.750 7.800 6.500
882 20% 64 85 64 21 0.170250 0.183289 10.625 8.500 7.083
verified-max/33 raw=56214 hwks=56224 wrapped=56565 ordinary(57570)=+1005 unified(131072)=+74507 B
piece_B loss source shown received dropped encode_ms decode_ms s@8 s@10 s@12
441 unavailable for this size
800 0% 71 71 71 0 0.093544 0.089497 8.875 7.100 5.917
800 10% 71 85 71 14 0.217206 0.191167 10.625 8.500 7.083
800 20% 71 93 71 22 0.217166 0.192711 11.625 9.300 7.750
882 0% 65 65 65 0 0.091917 0.086124 8.125 6.500 5.417
882 10% 65 79 65 14 0.211253 0.194665 9.875 7.900 6.583
882 20% 65 86 65 21 0.214875 0.189418 10.750 8.600 7.167
```

## ARM64 iOS Simulator

`simulator.sh` creates an iPhone 12 mini simulator on iOS 27.0, starts five fresh release processes with `simctl spawn`, then shuts down and deletes that simulator. **The CPU is the host M5 Pro. Physical A14 and A18 Pro timings remain unmeasured.** The adapter times only `Witness.prove`, excluding synthesis, key decoding and verification. Darwin `getrusage(RUSAGE_SELF)` reports cumulative peak resident bytes before and after upstream verification, including setup and the runtime.

| Five runs after boot | Min | Median | Max |
| --- | ---: | ---: | ---: |
| Proof (B) | 54,646 | 55,350 | 55,990 |
| Prove (ms) | 86.877750 | 148.365291 | 193.312916 |
| Peak through proving (B) | 19,382,272 | 19,415,040 | 19,431,424 |
| Peak through verification (B) | 45,531,136 | 45,547,520 | 45,842,432 |

Final batch with no concurrent benchmark builds. Exploratory runs at `aa1b42a52` with other builds active reached 242.296792 ms.

```text
proof_B=55350 prove_ms=166.774917 through_prove_peak_B=19382272 process_peak_B=45531136 verified=true
proof_B=55862 prove_ms=90.148917 through_prove_peak_B=19415040 process_peak_B=45547520 verified=true
proof_B=54646 prove_ms=193.312916 through_prove_peak_B=19431424 process_peak_B=45531136 verified=true
proof_B=55990 prove_ms=148.365291 through_prove_peak_B=19431424 process_peak_B=45547520 verified=true
proof_B=55350 prove_ms=86.877750 through_prove_peak_B=19398656 process_peak_B=45842432 verified=true
```

## Device footprint and cross-compilation

`sh footprint.sh` builds the release prover for `aarch64-apple-ios` with the verifier and QR dependencies disabled. It measures a stripped archive copy (`strip -S -x`) and links the original archive into a minimal C executable with dead stripping. Both executables are stripped with `strip -x`.

| iOS 15 deployment target, ARM64 | Bytes |
| --- | ---: |
| libnu9_mobile_bench.a | 34,734,928 |
| stripped.a | 18,396,656 |
| Empty executable | 32,944 |
| Executable calling nu9_mobile_bench | 2,713,000 |
| Linked increase | 2,680,056 |

The increase includes Rust runtime, adapter, fixture and measurement code. The actual Vault app delta depends on shared code, linker flags and packaging. Link the original archive because pre-stripping local symbols produced duplicate-symbol warnings.

Android NDK 28.2.13676358, API 24 produced a 45,172,526 B staticlib and linked an ARM64 ELF executable. No Android device run was performed.

```sh
export NDK_BIN="$HOME/Library/Android/sdk/ndk/28.2.13676358/toolchains/llvm/prebuilt/darwin-x86_64/bin"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$NDK_BIN/aarch64-linux-android24-clang"
export CC_aarch64_linux_android="$CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER" AR_aarch64_linux_android="$NDK_BIN/llvm-ar"
cargo build --release --locked --no-default-features --target aarch64-linux-android --lib --bin prove
```

### Optional physical iPhone run

The verification-enabled device archive also linked successfully. To reproduce the simulator workload on a paired iPhone 12 mini or iPhone 16 Pro, build it separately.

```sh
export IPHONEOS_DEPLOYMENT_TARGET=15.0 CFLAGS_aarch64_apple_ios=-miphoneos-version-min=15.0
cargo build --release --locked --target aarch64-apple-ios --target-dir target/verified \
  --no-default-features --features verify --lib
```

In a separate, development-signed iOS App target, link `target/verified/aarch64-apple-ios/release/libnu9_mobile_bench.a`, Security and CoreFoundation. Add `void nu9_mobile_bench(void);` to the bridging header. Call `nu9_mobile_bench()` once from the Swift app initializer. Build Release for the device. Set `UDID` from the local device list, `APP` to the signed .app path and `BUNDLE_ID` to this test target's identifier. Keep device identifiers local.

```sh
xcrun devicectl list devices
xcrun devicectl device install app --device "$UDID" "$APP"
xcrun devicectl device process launch --device "$UDID" --console "$BUNDLE_ID"
```

Read the printed line and close the test app between launches. Its process peak includes UIKit.
