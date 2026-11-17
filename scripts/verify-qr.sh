#!/usr/bin/env bash
set -euo pipefail

task_root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$task_root"
lane="${1:-host}"
case "$lane" in host|android|ios|ios-tests|all) ;; *) echo "Usage: verify-qr.sh host|android|ios|ios-tests|all" >&2; exit 1 ;; esac

if [[ "$lane" == ios-tests || "$lane" == all ]]; then
  : "${VAULT_IOS_TEST_DESTINATION:?Set an explicit platform=iOS Simulator,id=<simulator UDID> destination.}"
fi

if [[ "$lane" == host || "$lane" == all ]]; then
  bash scripts/verify-g2.sh host
  cargo test --locked -p vault-protocol
  cargo test --locked -p vault-test-host
  cargo clippy --locked -p vault-test-host --all-targets -- -D warnings
  cargo run --locked -p vault-test-host -- round-qr-fixture
  xcrun swift scripts/decode-qr-raster.swift artifacts/qr-fixture
  python3 scripts/check-qr-abi.py artifacts/qr-fixture/decoded-frames.json
  python3 scripts/inspect-dependency-pins.py
fi
if [[ "$lane" == android || "$lane" == all ]]; then
  bash scripts/verify-g2.sh android
  (cd app/android && ./gradlew :app:dependencies --configuration inspectionRuntimeClasspath) > artifacts/qr-android-dependencies.log
  python3 scripts/check-camera-dependencies.py
fi
if [[ "$lane" == ios || "$lane" == all ]]; then
  bash scripts/verify-g2.sh ios
fi
if [[ "$lane" == ios-tests || "$lane" == all ]]; then
  bash scripts/verify-g2.sh ios-tests
fi
