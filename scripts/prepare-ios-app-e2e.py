#!/usr/bin/env python3
"""Package public fixtures only into the explicit isolated Simulator test app."""
import json
import os
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
output = Path(os.environ["TARGET_BUILD_DIR"]) / os.environ["UNLOCALIZED_RESOURCES_FOLDER_PATH"] / "seal-app-e2e"
enabled = os.environ.get("SEAL_APP_TEST_CONDITIONS") == "SEAL_APP_E2E"
if enabled:
    assert os.environ["CONFIGURATION"] == "Debug"
    assert os.environ["PLATFORM_NAME"] == "iphonesimulator"
    assert os.environ["PRODUCT_BUNDLE_IDENTIFIER"] == "com.chainapsis.seal.e2e"
if output.is_symlink():
    raise RuntimeError("Test fixture output must not be a symlink")
if output.exists():
    shutil.rmtree(output)
if enabled:
    generated = Path(os.environ["DERIVED_FILE_DIR"]) / "seal-app-e2e-qr"
    subprocess.run(["cargo", "run", "--locked", "-p", "haze-test-host", "--",
                    "vault-request-qr-fixture", str(generated)], cwd=ROOT, check=True)
    host_sdk = subprocess.run(["xcrun", "--sdk", "macosx", "--show-sdk-path"],
                              check=True, capture_output=True, text=True).stdout.strip()
    subprocess.run(["xcrun", "--sdk", "macosx", "swift", "-sdk", host_sdk,
                    str(ROOT / "scripts/receive-address-qr.swift"), str(generated)], cwd=ROOT, check=True)
    output.mkdir(parents=True)
    shutil.copyfile(generated / "frames.json", output / "request-frames.json")
    shutil.copyfile(generated / "receive-qr-decoded.json", output / "receive-qr-decoded.json")
    shutil.copyfile(
        ROOT
        / "crates/haze-mobile/test-fixtures/multiple-recipient-native-vault/request-frames.json",
        output / "multiple-recipient-request-frames.json",
    )
    shutil.copyfile(
        ROOT
        / "crates/haze-mobile/test-fixtures/independent-batch-native-vault/request-frames.json",
        output / "independent-batch-request-frames.json",
    )
    shutil.copyfile(
        ROOT
        / "fixtures/native-vault-mixed-pool/request-frames.json",
        output / "mixed-pool-request-frames.json",
    )
    shutil.copyfile(
        ROOT / "crates/haze-mobile/test-fixtures/linked-tex-native-vault/request-frames.json",
        output / "linked-tex-request-frames.json",
    )
    for profile in ("multiple-recipient", "independent-batch", "linked-tex"):
        fixture = ROOT / "crates/haze-mobile/test-fixtures" / f"{profile}-native-vault"
        for name in ("review.json", "manifest.json"):
            shutil.copyfile(fixture / name, output / f"{profile}-{name}")
    for name in ("review.json", "manifest.json"):
        shutil.copyfile(
            ROOT / "fixtures/native-vault-mixed-pool" / name,
            output / f"mixed-pool-{name}",
        )
    for name in ("review.json", "manifest.json"):
        shutil.copyfile(ROOT / "fixtures/native-vault" / name, output / name)
    print(json.dumps({"testFixtures": "public native-vault QR/review only", "isolatedSimulatorApp": True}))
