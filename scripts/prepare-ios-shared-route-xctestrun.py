#!/usr/bin/env python3
"""Create one bounded iOS xctestrun manifest for a shared-route UI case."""
from __future__ import annotations

import argparse
from pathlib import Path
import plistlib
import stat


CASES = {
    "linked-ordinary-shielded-parent-testnet",
    "linked-ordinary-transparent-parent-testnet",
    "ordinary-transparent-external-testnet",
    "shield-ephemeral-testnet",
}


def prepare(source: Path, destination: Path, case: str) -> None:
    if case not in CASES:
        raise RuntimeError("Unknown shared-route case")
    info = source.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or not 0 < info.st_size <= 8 * 1024 * 1024:
        raise RuntimeError("Expected one bounded regular xctestrun manifest")
    manifest = plistlib.loads(source.read_bytes())
    if set(manifest) - {"__xctestrun_metadata__"} != {"RunnerAppUITests"}:
        raise RuntimeError("Unexpected iOS test-run target set")

    def relocate(value: object) -> object:
        if isinstance(value, str):
            return value.replace("__TESTROOT__", str(source.parent.absolute()))
        if isinstance(value, list):
            return [relocate(item) for item in value]
        if isinstance(value, dict):
            return {key: relocate(item) for key, item in value.items()}
        return value

    manifest = relocate(manifest)
    target = manifest["RunnerAppUITests"]
    if target.get("TestHostBundleIdentifier") != "com.chainapsis.seal.e2e.uitests.xctrunner":
        raise RuntimeError("Unexpected iOS UI test host")
    for key in ("EnvironmentVariables", "TestingEnvironmentVariables"):
        values = target.setdefault(key, {})
        for stale in (
            "SEAL_SIGNING_PROFILE", "SEAL_TWO_APP_NAMESPACE", "SEAL_ADOPTION_NETWORK",
            "SEAL_NATIVE_CORPUS_UI_DESCRIPTOR", "SEAL_NATIVE_PRODUCER_RUN_ID",
            "SEAL_NATIVE_PRODUCER_RUNTIME_NONCE", "SEAL_SHARED_ROUTE_CASE",
        ):
            values.pop(stale, None)
        values["SEAL_SHARED_ROUTE_CASE"] = case
    target["UITargetAppCommandLineArguments"] = []
    target.pop("UseDestinationArtifacts", None)
    target.pop("TestBundleDestinationRelativePath", None)
    target.pop("UITargetAppBundleIdentifier", None)
    destination.parent.mkdir(parents=True, exist_ok=True)
    with destination.open("xb") as stream:
        plistlib.dump(manifest, stream)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("case", choices=sorted(CASES))
    args = parser.parse_args()
    prepare(args.source, args.destination, args.case)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
