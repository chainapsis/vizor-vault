#!/usr/bin/env bash
# Local accelerator. The evidence gate still needs libtest's individual anchors.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${VAULT_USE_NEXTEST:-1}" == 1 ]] && command -v cargo-nextest >/dev/null; then
  exec cargo nextest run --locked --no-fail-fast -p vault-mobile
fi
exec cargo test --locked -p vault-mobile
