#!/usr/bin/env bash
set -euo pipefail

task_root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$task_root"

cargo fmt --all -- --check
cargo test --locked -p haze-protocol
cargo clippy --locked -p haze-protocol --all-targets -- -D warnings
cargo test --locked -p haze-core --no-default-features
cargo clippy --locked -p haze-core --no-default-features --all-targets -- -D warnings
python3 scripts/check-signer-boundary.py
cargo test --locked -p haze-test-host
cargo clippy --locked -p haze-test-host --all-targets -- -D warnings
cargo build --locked --release -p haze-test-host --target-dir "$task_root/target"
python3 scripts/measure-proof.py
python3 scripts/inspect-dependency-pins.py
python3 scripts/check-clean-source.py
