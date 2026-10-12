#!/usr/bin/env python3
"""Independently verify the actual native response attached by simulator tests."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
TEST = "VaultTests/testActualNativeSigningRetainsResponseUntilExplicitDiscard()"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("xcresult", type=Path)
    args = parser.parse_args()
    bundle = args.xcresult.resolve(strict=True)
    summary = json.loads(subprocess.check_output([
        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(bundle),
    ], text=True))
    assert summary["result"] == "Passed" and summary["failedTests"] == 0, summary["result"]
    assert summary["expectedFailures"] == 0 and summary["skippedTests"] == 0
    devices = summary["devicesAndConfigurations"]
    assert devices and all(item["device"]["platform"] == "iOS Simulator" for item in devices)

    with tempfile.TemporaryDirectory(prefix="seal-ios-vault-verification-") as temporary:
        destination = Path(temporary) / "attachments"
        subprocess.run([
            "xcrun", "xcresulttool", "export", "attachments", "--path", str(bundle),
            "--test-id", TEST, "--filter", "*native-vault-signing-response*",
            "--output-path", str(destination),
        ], check=True, capture_output=True, text=True)
        manifest = json.loads((destination / "manifest.json").read_text())
        assert len(manifest) == 1 and manifest[0]["testIdentifier"] == TEST
        attachments = manifest[0]["attachments"]
        assert len(attachments) == 1 and not attachments[0]["isAssociatedWithFailure"]
        name = attachments[0]["exportedFileName"]
        assert name and Path(name).name == name
        source = (destination / name).resolve(strict=True)
        assert source.is_relative_to(destination.resolve()) and 0 < source.stat().st_size <= 70 * 1024
        response = source.read_bytes()

    artifact = ROOT / "artifacts/ios-native-vault-response.cbor"
    artifact.parent.mkdir(exist_ok=True)
    artifact.write_bytes(response)
    subprocess.run([
        "cargo", "run", "--locked", "-p", "seal-test-host", "--", "verify-vault-response",
        str(artifact),
    ], cwd=ROOT, check=True)
    (ROOT / "artifacts/ios-native-vault-verification.json").write_text(json.dumps({
        "result": "passed", "xcresult": str(bundle), "test": TEST,
        "passed_tests": summary["passedTests"],
        "devices": [item["device"] for item in devices],
        "response_sha256": hashlib.sha256(response).hexdigest(),
        "scope": "actual Swift/native BIP39 recovery and signing with a test-target-only synthetic Keychain; independent original-PCZT verification; no OS authentication, whole-app E2E or physical custody claim",
    }, indent=2) + "\n")
    print("iOS native vault: simulator response independently verified against the original PCZT.")


if __name__ == "__main__":
    main()
