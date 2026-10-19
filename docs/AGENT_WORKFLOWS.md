# Agent build and verification workflows

These operating instructions complement [AGENTS.md](../AGENTS.md). Command
availability does not authorize execution outside the active task or establish
a passing result.

## Build-selected signing network

Physical Release builds explicitly select the network with
`--dart-define=SEAL_SIGNER_NETWORK=mainnet` (or `testnet`). Dart and native
bootstrap must agree before setup or unlock; an omitted Release selection
fails packaging. Protected custody is network-bound. A mismatched stored record
does not silently become a signing key for the build's network. The observed
iOS legacy record has a deliberate native-authenticated Mainnet adoption and
interrupted-update reconciliation path that preserves its entropy; Android
unbound legacy custody remains blocked. Bounded multiple-recipient and independent-batch policies now admit the selected public network without converting protected records. Shared-spend Mainnet/Testnet software
evidence is recorded separately from historical ordinary-profile results. See
the [mobile network contract](G2_MOBILE.md#build-selected-signing-network).
These checks do not establish a physical protected-store transition, camera
exchange or live-chain confirmation.

## Verification boundaries

- G1 Rust validation commands are `cargo test --locked -p seal-protocol`, `cargo test --locked -p seal-core`, and `cargo test --locked -p seal-test-host`. Run formatting and Clippy for changed crates. Command availability does not establish a passing result.
- Run `python3 scripts/check-signer-boundary.py` for the independently selected signer graph, `python3 scripts/inspect-dependency-pins.py` for dependency pins, and `python3 scripts/check-clean-source.py` for a source-only rebuild in a separate target directory. Audit the source boundary in addition to the graph. `bash scripts/verify-g2.sh host|android|ios` runs the separate G2.1 lanes; `all` runs them sequentially. `seal-mobile` must never enable `test-authorization`. `bash scripts/verify-qr.sh host|android|ios|ios-tests` adds the camera review/QR raster checks; the host raster decoder requires macOS Vision.
- Use `fvm flutter`, never bare `flutter`. Flutter 3.47.2 and Rust 1.95.0 are pinned. Do not copy Vizor-specific form-factor defines into this project unless it actually implements that build contract.
- Private companion tooling checks are `python3 scripts/test-private-companion-source.py`, `python3 scripts/test-vizor-integration-verifier.py` and `python3 scripts/test-companion-validation-snapshot.py`; synthetic orchestration tests are separate from the actual direct-source Cargo lane.
- Rust changes require focused tests plus formatting/static checks for the affected crate. Use authoritative upstream APIs and pin the exact Zcash/PCZT dependency revisions.
- Host/simulator tests cannot prove hardware-backed custody, OS authentication, camera QR usability, update preservation, or an offline physical-device flow. Mark those as unverified until measured on a supported device for each platform.
- Device interaction has one owner. Use release builds for physical acceptance and `devicectl` for agreed iOS installation; it does not apply to Android. Installation requires an agreed test device and delivery scope. Do not enable debugging, reset a device, or interrupt a running user app without authorization.
- Report validation by layer: core, transport, Android build/device/distribution, iOS build/device/distribution, and Vizor integration. A pass in one layer or platform must not become an overall readiness claim.
- Before committing, inspect `git status --short` and staged diff. PR titles must not include `[codex]`, `[desktop]`, or `[mobile]`. Set an assignee to the user's account only when an issue/PR workflow is requested and the identity is known.

## Reference command list

Select the signer independently from the host prover to avoid Cargo feature
unification. The reference workspace contains `seal-core`, `seal-protocol`,
`seal-test-host` and `seal-mobile`.

```bash
cargo test --locked -p seal-protocol
cargo test --locked -p seal-core
cargo test --locked -p seal-test-host
python3 scripts/check-signer-boundary.py
python3 scripts/inspect-dependency-pins.py
python3 scripts/check-clean-source.py
bash scripts/verify-g2.sh host
bash scripts/verify-g2.sh android
bash scripts/verify-g2.sh ios
bash scripts/verify-qr.sh host
```

On macOS, `bash scripts/verify-g1.sh` combines formatting, tests, Clippy, the independently selected signer dependency graph, dependency-pin inspection, a measured real proof, and a source-only rebuild with a fresh target directory. Local execution logs and measurement records are ignored artifacts; the fixture manifest and tests preserve the expected reference behavior. A successful software run does not establish mobile custody or chain acceptance.

The host CLI uses only synthetic fixtures; `generate` writes or overwrites its generated artifacts and manifest without removing unrelated destination files, while `reprove` measures proving without altering the frozen input.
