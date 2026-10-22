#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
output_path="${1:-$repo_root/artifacts/qr-resource-measurement.json}"

mkdir -p "$(dirname "$output_path")"

CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-/tmp/vizor-qr-budget-target}" \
CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-2}" \
RAYON_NUM_THREADS="${RAYON_NUM_THREADS:-2}" \
  cargo run \
    --offline \
    --locked \
    --quiet \
    --manifest-path "$repo_root/Cargo.toml" \
    -p vault-test-host \
    --example qr_resource_measure \
    -- \
    "$repo_root/fixtures/producer-contract/immediate-migration-17-inputs/legacy-request.cbor" \
    "$repo_root/fixtures/producer-contract/immediate-migration-16-inputs/legacy-request.cbor" \
    "$output_path"

for fragment_bytes in 600 800 1024; do
  xcrun swift "$repo_root/scripts/decode-qr-raster.swift" \
    "$(dirname "$output_path")/qr-resource-rasters/$fragment_bytes"
done

echo "Wrote host-only QR resource measurements to $output_path"
