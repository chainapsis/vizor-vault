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
    ["git", "grep", "-n", "--", retired], cwd=ROOT, text=True, capture_output=True
)
if result.returncode != 1:
    raise SystemExit(result.stdout or result.stderr or "retired domain remains")

owner = ROOT / "crates/vizor-vault-protocol/src/hash_domains.rs"
domains = re.findall(r'pub const \w+: &\[u8\] = b"([^"\n]+)";', owner.read_text())
assert len(domains) == len(set(domains)) == 7
for domain in domains:
    assert domain.startswith("vizor-vault/") and domain.endswith(r"/v1\0"), domain
    matches = [
        path
        for path in (ROOT / "crates").rglob("*.rs")
        if f'b"{domain}"' in path.read_text()
    ]
    assert matches == [owner], (domain, matches)
print("Seven Vault hash domains are defined once; no retired namespace remains.")
