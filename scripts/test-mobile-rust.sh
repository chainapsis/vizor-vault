#!/usr/bin/env bash
# Local runner. verify.sh also records skipped tests and runs doctests.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${VAULT_USE_NEXTEST:-1}" == 1 ]] && command -v cargo-nextest >/dev/null; then
  exec cargo nextest run --locked --no-fail-fast -p vizor-vault-mobile
fi
exec cargo test --locked -p vizor-vault-mobile
