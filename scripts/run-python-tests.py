#!/usr/bin/env python3
"""Run independent host checks with separate logs, outside the evidence gate."""
import argparse
import os
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]


def commands():
    for path in sorted((ROOT / "scripts").glob("test-*.py")):
        yield path.name, [str(path)]
    for name in ("doc-links", "wallet-parity", "native-status-table", "native-refusal-names",
                 "zakura-dependencies", "hash-domains"):
        path = f"scripts/check-{name}.py"
        if name in ("doc-links", "wallet-parity"):
            yield name + "-self-test", [path, "--self-test"]
        yield name, [path, *(["--check"] if name == "native-status-table" else [])]


def run(directory, task):
    name, args = task
    log = directory / (name + ".log")
    start = time.monotonic()
    environment = dict(os.environ)
    environment.pop("PYTHONOPTIMIZE", None)
    with log.open("wb") as output:
        result = subprocess.run([sys.executable, "-E", "-B", *args], cwd=ROOT, env=environment,
                                stdout=output, stderr=subprocess.STDOUT)
    ok = result.returncode == 0
    # The native status script uses explicit expectations instead of unittest.
    if name.startswith("test-") and name != "test-check-native-status-table.py":
        ok = ok and bool(re.search(rb"(?m)^Ran [1-9]\d* tests? in ", log.read_bytes()))
    print(f"{'PASS' if ok else 'FAIL'} {name} {time.monotonic() - start:.2f}s", flush=True)
    return ok


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("-j", type=int, default=6)
    options = parser.parse_args()
    parent = ROOT / "artifacts"
    parent.mkdir(exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="python-tests-", dir=parent))
    print(directory, flush=True)
    with ThreadPoolExecutor(max_workers=options.j) as pool:
        results = list(pool.map(lambda task: run(directory, task), commands()))
    return int(not results or not all(results))


if __name__ == "__main__":
    sys.exit(main())
