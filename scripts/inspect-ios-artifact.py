#!/usr/bin/env python3
"""Inspect the unsigned arm64 prototype, without claiming physical isolation."""

import hashlib
import json
from pathlib import Path
import plistlib
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def main():
    bundle = ROOT / "app/build/ios/iphoneos/Runner.app"
    binary = bundle / "Runner"
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    assert info["CFBundleIdentifier"] == "com.chainapsis.seal"
    assert isinstance(info.get("NSCameraUsageDescription"), str) and info["NSCameraUsageDescription"]
    assert isinstance(info.get("NSFaceIDUsageDescription"), str) and info["NSFaceIDUsageDescription"]
    assert not any(key in info for key in ("NSMicrophoneUsageDescription", "NSPhotoLibraryUsageDescription", "NSPhotoLibraryAddUsageDescription"))
    assert info.get("UIFileSharingEnabled") is False
    assert info.get("LSSupportsOpeningDocumentsInPlace") is False
    assert not list(bundle.rglob("*seal_mobile*")), "Rust must link into one image"
    assert not (bundle / "seal-app-e2e").exists(), "Release must exclude app test fixtures"
    expected_symbols = ("_seal_mobile_call", "_seal_mobile_free", "_seal_phrase_reveal_begin", "_seal_vault_reveal_phrase")
    images = []
    magic = {bytes.fromhex(value) for value in (
        "feedface", "cefaedfe", "feedfacf", "cffaedfe", "cafebabe", "bebafeca",
        "cafebabf", "bfbafeca",
    )}
    for path in sorted(bundle.rglob("*")):
        if not path.is_file():
            continue
        with path.open("rb") as source:
            if source.read(4) not in magic:
                continue
        architectures = subprocess.check_output(["lipo", "-archs", str(path)], text=True).split()
        symbols = subprocess.check_output(["nm", "-gU", str(path)], text=True)
        assert not any(test_symbol in symbols for test_symbol in (
            "testKeychain", "beforeCreateCommit", "beforeReviewDelivery", "beforeAddressDelivery", "beforeScanTransferDrain", "SyntheticVaultKeychain",
            "testMode", "testCapture", "setTestCapture", "testShieldVisible", "RecoveryTests",
            "testVault", "testPresentationSafe", "testCameraAuthorized", "NativeBridgeTestMessenger",
            "testInventory", "testCapabilities", "testProtection", "testDirectory", "testBeforeRemoval", "IOSVaultExpectationTestProtection", "SyntheticVaultFileProtection", "IOSAppE2E", "IOSAppE2EQrFactory", "IOSAppE2EQrView",
            "testBeforeGenericDispatch", "testGenericResult", "testGenericReset", "testRetirements",
        )), "Release must exclude synthetic custody adapters and race hooks"
        assert not any(name in path.read_bytes() for name in (
            b"IOSVaultExpectationTestProtection", b"SyntheticVaultFileProtection",
            b"IOSAppE2EFileProtection", b"testProtection", b"testBeforeRemoval",
            b"Return corrupt fixture", b"corruptFixtureReads",
        )), "Release must exclude synthetic file-protection observations"
        counts = {symbol: sum(line.split()[-1] == symbol
                  for line in symbols.splitlines() if line.split()) for symbol in expected_symbols}
        images.append({"path": str(path.relative_to(bundle)), "architectures": architectures,
                       "defined_rust_symbols": counts})
    runner = next(image for image in images if image["path"] == "Runner")
    assert runner["architectures"] == ["arm64"]
    for symbol in expected_symbols:
        assert runner["defined_rust_symbols"][symbol] == 1
        assert sum(image["defined_rust_symbols"][symbol] for image in images) == 1
    dependencies = subprocess.check_output(["otool", "-L", str(binary)], text=True)
    assert "libseal_mobile" not in dependencies
    signature = subprocess.run(["codesign", "-d", "--entitlements", ":-", str(bundle)],
                               capture_output=True, text=True)
    assert signature.returncode != 0, "This lane requires an unsigned prototype"
    destination = ROOT / "artifacts/ios-artifact.json"
    destination.parent.mkdir(exist_ok=True)
    destination.write_text(json.dumps({
        "result": "passed", "binary_sha256": hashlib.sha256(binary.read_bytes()).hexdigest(),
        "bundle_identity": info["CFBundleIdentifier"], "signed": False,
        "rust_symbols": "one definition of each checked Rust ABI symbol in the main image; no embedded Rust library",
        "macho_images": images,
        "camera_purpose_present": True, "microphone_photos_purpose_absent": True,
        "face_id_purpose_present": True, "test_custody_symbols_absent": True, "test_fixtures_absent": True,
        "file_sharing": False, "open_documents_in_place": False,
        "dynamic_dependencies": dependencies.splitlines()[1:],
        "limits": "System/Flutter frameworks have networking APIs. Inspection does not prove runtime no-network behavior, OS radio state, custody, backup or update acceptance.",
    }, indent=2) + "\n")
    print("iOS unsigned artifact: identity, file-sharing flags and single Rust image passed.")


if __name__ == "__main__":
    main()
