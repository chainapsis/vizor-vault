#!/usr/bin/env bash
set -euo pipefail

task_root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$task_root"

cargo fmt --all -- --check
cargo test --locked -p seal-protocol
cargo clippy --locked -p seal-protocol --all-targets -- -D warnings
cargo test --locked -p seal-core --no-default-features
cargo clippy --locked -p seal-core --no-default-features --all-targets -- -D warnings
python3 scripts/check-signer-boundary.py
cargo test --locked -p seal-test-host
cargo clippy --locked -p seal-test-host --all-targets -- -D warnings
cargo build --locked --release -p seal-test-host --target-dir "$task_root/target"
python3 scripts/measure-proof.py
python3 scripts/inspect-dependency-pins.py
python3 scripts/check-clean-source.py
