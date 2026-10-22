#!/usr/bin/env python3
"""Measure one real host proof without replacing the frozen fixture."""

import hashlib
import json
from pathlib import Path
import platform
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    binary = ROOT / "target/release/vault-test-host"
    base = ROOT / "fixtures/ordinary-send/base.pczt"
    artifacts = ROOT / "artifacts"
    artifacts.mkdir(exist_ok=True)
    system = platform.system()
    if system != "Darwin":
        raise RuntimeError("This measurement lane uses macOS /usr/bin/time -l.")
    command = ["/usr/bin/time", "-l", str(binary), "reprove", str(base)]
    result = subprocess.run(command, cwd=ROOT, text=True, capture_output=True, check=True)
    (artifacts / "proof-run.stdout.txt").write_text(result.stdout)
    (artifacts / "proof-run.time.txt").write_text(result.stderr)
    timing = re.search(r"([0-9.]+) real\s+([0-9.]+) user\s+([0-9.]+) sys", result.stderr)
    maximum_rss = re.search(r"(\d+)\s+maximum resident set size", result.stderr)
    if timing is None or maximum_rss is None:
        raise RuntimeError("Could not parse macOS time output; raw output was preserved.")
    cpu = subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip()
    os_release = subprocess.check_output(["sw_vers"], text=True).strip()
    record = {
        "command": command,
        "binary_sha256": sha256(binary),
        "base_pczt_sha256": sha256(base),
        "lockfile_sha256": sha256(ROOT / "Cargo.lock"),
        "os": os_release,
        "architecture": platform.machine(),
        "cpu": cpu,
        "elapsed_seconds": float(timing[1]),
        "user_seconds": float(timing[2]),
        "system_seconds": float(timing[3]),
        "maximum_resident_set_bytes": int(maximum_rss[1]),
        "proof": json.loads(result.stdout),
        "conditions": [
            "Single synthetic two-action Ironwood transaction; real upstream proof generation.",
            "Release binary built before measurement; compilation excluded.",
            "Fresh process and proving-key creation; operating-system file caches may be warm.",
            "Default thread configuration; no CPU isolation; concurrent development may affect timing.",
            "One sample on this Mac; not a smartphone benchmark or a camera limit.",
        ],
    }
    (artifacts / "proof-measurement.json").write_text(json.dumps(record, indent=2) + "\n")
    print(json.dumps({key: record[key] for key in (
        "elapsed_seconds", "maximum_resident_set_bytes", "base_pczt_sha256",
    )}, indent=2))


if __name__ == "__main__":
    main()
