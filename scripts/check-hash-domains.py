#!/usr/bin/env python3
"""Reject retired Vault domains and repeated current domain definitions."""

if not __debug__:
    raise SystemExit("Optimized Python is forbidden for this verifier")

from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
retired = "zcash" + "-offline-signer"
result = subprocess.run(
    ["git", "grep", "-n", "-e", retired, "-e", "VizorVault/" + "PQKeys/v1"],
    cwd=ROOT, text=True, capture_output=True,
)
if result.returncode != 1:
    raise SystemExit(result.stdout or result.stderr or "retired domain remains")

owner = ROOT / "crates/vizor-vault-protocol/src/hash_domains.rs"
expected = {
    "ACCOUNT", "ACCOUNT_PQ_KEYS", "ACCOUNT_SHIELDED_PQ_KEYS", "REQUEST",
    "INDEPENDENT_REQUEST", "SPEND_REVIEW", "INDEPENDENT_REVIEW",
    "VOTING_REVIEW", "TEX_ACCOUNT", "KEY_SWITCH_REVIEW", "PQ_SHIELDED_REVIEW",
}
definitions = re.findall(r'pub const (\w+): &\[u8\] = b"([^"\n]+)";', owner.read_text())
assert {name for name, _ in definitions} == expected
assert len(definitions) == len({value for _, value in definitions}) == len(expected)
for _, domain in definitions:
    assert domain.startswith("vizor-vault/") and domain.endswith(r"/v1\0"), domain
    matches = [
        path
        for path in (ROOT / "crates").rglob("*.rs")
        if f'b"{domain}"' in path.read_text()
    ]
    assert matches == [owner], (domain, matches)
print(f"{len(expected)} Vault hash domains are defined once; no retired namespace remains.")
