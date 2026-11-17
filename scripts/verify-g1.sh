#!/usr/bin/env bash
set -euo pipefail

task_root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$task_root"

python3 scripts/test-check-clean-source.py
cargo fmt --all -- --check
cargo test --locked -p vault-protocol
cargo clippy --locked -p vault-protocol --all-targets -- -D warnings
cargo test --locked -p vault-core --no-default-features
cargo clippy --locked -p vault-core --no-default-features --all-targets -- -D warnings
python3 scripts/check-signer-boundary.py
cargo test --locked -p vault-test-host
cargo clippy --locked -p vault-test-host --all-targets -- -D warnings
cargo build --locked --release -p vault-test-host --target-dir "$task_root/target"
python3 scripts/measure-proof.py
python3 scripts/inspect-dependency-pins.py
python3 scripts/check-clean-source.py
