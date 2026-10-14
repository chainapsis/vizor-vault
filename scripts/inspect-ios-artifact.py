#!/usr/bin/env python3
"""Inspect one unsigned iOS Release bundle without widening its evidence claim."""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import uuid


def find_repository_root(script: Path) -> Path:
    for candidate in script.resolve().parents:
        if (candidate / ".git").exists() and (candidate / "app").is_dir():
            return candidate
    raise RuntimeError("Cannot locate repository root from inspector path")


ROOT = find_repository_root(Path(__file__))
DEFAULT_BUNDLE = ROOT / "app/build/ios/iphoneos/Runner.app"
DEFAULT_REPORT = ROOT / "artifacts/ios-artifact.json"
MACHO_MAGIC = {
    bytes.fromhex(value)
    for value in (
        "feedface",
        "cefaedfe",
        "feedfacf",
        "cffaedfe",
        "cafebabe",
        "bebafeca",
        "cafebabf",
        "bfbafeca",
    )
}

EXPECTED_IMAGES = {
    "Runner",
    "Frameworks/App.framework/App",
    "Frameworks/Flutter.framework/Flutter",
}
EXPECTED_FRAMEWORKS = {"App.framework", "Flutter.framework"}

# These are exact install-name sets from the current real unsigned iPhoneOS
# Release artifact. A toolchain or Flutter-engine update must be reviewed and
# deliberately reflected here instead of silently widening the app boundary.
EXPECTED_DEPENDENCIES = {
    "Frameworks/App.framework/App": {
        "@rpath/App.framework/App",
        "/usr/lib/libSystem.B.dylib",
    },
    "Frameworks/Flutter.framework/Flutter": {
        "@rpath/Flutter.framework/Flutter",
        "/usr/lib/libSystem.B.dylib",
        "/System/Library/Frameworks/AudioToolbox.framework/AudioToolbox",
        "/System/Library/Frameworks/CoreMedia.framework/CoreMedia",
        "/System/Library/Frameworks/CoreVideo.framework/CoreVideo",
        "/System/Library/Frameworks/IOSurface.framework/IOSurface",
        "/System/Library/Frameworks/QuartzCore.framework/QuartzCore",
        "/System/Library/Frameworks/WebKit.framework/WebKit",
        "/System/Library/Frameworks/UIKit.framework/UIKit",
        "/System/Library/Frameworks/Foundation.framework/Foundation",
        "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation",
        "/usr/lib/libobjc.A.dylib",
        "/System/Library/Frameworks/ImageIO.framework/ImageIO",
        "/System/Library/Frameworks/MobileCoreServices.framework/MobileCoreServices",
        "/System/Library/Frameworks/CoreServices.framework/CoreServices",
        "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
        "/System/Library/Frameworks/CoreText.framework/CoreText",
        "/System/Library/Frameworks/Metal.framework/Metal",
        "/System/Library/Frameworks/MetalPerformanceShaders.framework/MetalPerformanceShaders",
        "/System/Library/Frameworks/Security.framework/Security",
        "/usr/lib/swift/libswiftCore.dylib",
        "/usr/lib/swift/libswiftDarwin.dylib",
        "/usr/lib/swift/libswiftObjectiveC.dylib",
        "/usr/lib/swift/libswiftCoreFoundation.dylib",
        "/usr/lib/swift/libswiftDispatch.dylib",
        "/usr/lib/swift/libswiftXPC.dylib",
        "/usr/lib/swift/libswiftQuartzCore.dylib",
        "/usr/lib/swift/libswiftMetal.dylib",
        "/usr/lib/swift/libswiftCoreImage.dylib",
        "/usr/lib/swift/libswiftUniformTypeIdentifiers.dylib",
        "/usr/lib/swift/libswiftos.dylib",
        "/usr/lib/swift/libswiftOSLog.dylib",
        "/System/Library/Frameworks/Accessibility.framework/Accessibility",
        "/usr/lib/swift/libswiftCoreMedia.dylib",
        "/usr/lib/swift/libswiftsimd.dylib",
        "/usr/lib/swift/libswiftCoreAudio.dylib",
        "/usr/lib/libc++.1.dylib",
        "/usr/lib/swift/libswiftUIKit.dylib",
        "/usr/lib/swift/libswiftFoundation.dylib",
        "/usr/lib/libc++abi.dylib",
    },
    "Runner": {
        "/System/Library/Frameworks/Foundation.framework/Foundation",
        "/usr/lib/libobjc.A.dylib",
        "/usr/lib/libSystem.B.dylib",
        "/System/Library/Frameworks/AVFoundation.framework/AVFoundation",
        "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation",
        "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
        "/System/Library/Frameworks/CoreText.framework/CoreText",
        "/System/Library/Frameworks/LocalAuthentication.framework/LocalAuthentication",
        "/System/Library/Frameworks/Security.framework/Security",
        "/System/Library/Frameworks/UIKit.framework/UIKit",
        "/usr/lib/libc++.1.dylib",
        "/usr/lib/swift/libswiftAVFoundation.dylib",
        "/usr/lib/swift/libswiftCore.dylib",
        "/usr/lib/swift/libswiftCoreAudio.dylib",
        "/usr/lib/swift/libswiftCoreFoundation.dylib",
        "/usr/lib/swift/libswiftCoreGraphics.dylib",
        "/usr/lib/swift/libswiftCoreImage.dylib",
        "/usr/lib/swift/libswiftCoreLocation.dylib",
        "/usr/lib/swift/libswiftCoreMIDI.dylib",
        "/usr/lib/swift/libswiftDarwin.dylib",
        "/usr/lib/swift/libswiftDispatch.dylib",
        "/usr/lib/swift/libswiftMetal.dylib",
        "/usr/lib/swift/libswiftOSLog.dylib",
        "/usr/lib/swift/libswiftObjectiveC.dylib",
        "/usr/lib/swift/libswiftQuartzCore.dylib",
        "/usr/lib/swift/libswiftSpatial.dylib",
        "/usr/lib/swift/libswiftUniformTypeIdentifiers.dylib",
        "/usr/lib/swift/libswiftXPC.dylib",
        "/usr/lib/swift/libswiftos.dylib",
        "/usr/lib/swift/libswiftsimd.dylib",
        "@rpath/Flutter.framework/Flutter",
        "/usr/lib/swift/libswiftFoundation.dylib",
        "/usr/lib/swift/libswiftUIKit.dylib",
    },
}

FORBIDDEN_INFO_KEYS = {
    "CFBundleDocumentTypes",
    "CFBundleURLTypes",
    "LSApplicationQueriesSchemes",
    "NSAppTransportSecurity",
    "UIBackgroundModes",
    "UISupportsDocumentBrowser",
    "UTExportedTypeDeclarations",
    "UTImportedTypeDeclarations",
}


class InspectionError(RuntimeError):
    """The selected artifact does not match the bounded release policy."""


def require(condition: bool, message: str) -> None:
    if not condition:
        raise InspectionError(message)


def sha256_bytes(value: bytes) -> str:
    return hashlib.sha256(value).hexdigest()


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def command(arguments: list[str], *, binary: bool = False) -> str | bytes:
    return subprocess.check_output(arguments, cwd=ROOT, text=not binary)


def validate_info(info: dict) -> dict:
    require(info.get("CFBundleIdentifier") == "com.chainapsis.seal", "Unexpected production bundle identifier")
    require(info.get("CFBundleExecutable") == "Runner", "Unexpected bundle executable")
    require(info.get("CFBundlePackageType") == "APPL", "Unexpected bundle package type")
    require(info.get("CFBundleSupportedPlatforms") == ["iPhoneOS"], "Artifact is not an iPhoneOS application")
    require(isinstance(info.get("NSCameraUsageDescription"), str) and bool(info["NSCameraUsageDescription"]),
            "Camera purpose text is missing")
    require(isinstance(info.get("NSFaceIDUsageDescription"), str) and bool(info["NSFaceIDUsageDescription"]),
            "Face ID purpose text is missing")
    for key in ("NSMicrophoneUsageDescription", "NSPhotoLibraryUsageDescription", "NSPhotoLibraryAddUsageDescription"):
        require(key not in info, f"Unexpected privacy purpose key: {key}")
    require(info.get("UIFileSharingEnabled") is False, "File sharing must be explicitly disabled")
    require(info.get("LSSupportsOpeningDocumentsInPlace") is False,
            "Opening documents in place must be explicitly disabled")
    unexpected = sorted(FORBIDDEN_INFO_KEYS.intersection(info))
    require(not unexpected, "Forbidden production Info.plist keys: " + ", ".join(unexpected))
    return {
        "bundleIdentifier": info["CFBundleIdentifier"],
        "bundleExecutable": info["CFBundleExecutable"],
        "bundleVersion": info.get("CFBundleVersion"),
        "shortVersion": info.get("CFBundleShortVersionString"),
        "supportedPlatforms": info["CFBundleSupportedPlatforms"],
        "minimumOSVersion": info.get("MinimumOSVersion"),
        "xcodeBuild": info.get("DTXcodeBuild"),
        "sdkBuild": info.get("DTSDKBuild"),
        "sdkName": info.get("DTSDKName"),
        "privacyPurposeKeys": ["NSCameraUsageDescription", "NSFaceIDUsageDescription"],
        "fileSharing": False,
        "openDocumentsInPlace": False,
        "urlHandlers": False,
        "backgroundModes": False,
        "appTransportSecurityOverrides": False,
        "documentTypes": False,
    }


def validate_unsigned_codesign(
    bundle: Path,
    result: subprocess.CompletedProcess[str],
) -> dict:
    expected_diagnostic = f"{bundle}: code object is not signed at all"
    stderr_lines = [line.rstrip() for line in result.stderr.splitlines() if line.strip()]
    require(result.returncode != 0, "Artifact unexpectedly has a valid code signature")
    require(not result.stdout.strip(), "Unexpected codesign standard output for unsigned artifact")
    require(
        stderr_lines == [expected_diagnostic],
        "codesign did not return the exact unsigned-artifact diagnostic",
    )
    top_level_signature = bundle / "_CodeSignature"
    require(not top_level_signature.exists(), "Unsigned Runner.app contains a top-level signature container")
    provisioning_profiles = sorted(
        str(path.relative_to(bundle))
        for path in bundle.rglob("embedded.mobileprovision")
    )
    require(
        not provisioning_profiles,
        "Unsigned artifact contains provisioning profiles: " + repr(provisioning_profiles),
    )
    nested_signatures = []
    for path in bundle.rglob("_CodeSignature"):
        if path == top_level_signature:
            continue
        relative = path.relative_to(bundle)
        require(
            len(relative.parts) == 3
            and relative.parts[0] == "Frameworks"
            and relative.parts[1] in EXPECTED_FRAMEWORKS,
            "Unexpected nested signature container: " + str(relative),
        )
        nested_signatures.append(str(relative))
    return {
        "status": "unsigned",
        "diagnostic": expected_diagnostic,
        "topLevelSignatureContainer": None,
        "provisioningProfiles": [],
        "nestedFrameworkSignatureContainers": sorted(nested_signatures),
        "nestedSignatureLimit": (
            "Nested framework signature containers are inventory only; their presence does not establish "
            "signature validity or authenticity."
        ),
    }


def macho_images(bundle: Path) -> dict[str, Path]:
    images: dict[str, Path] = {}
    for path in sorted(bundle.rglob("*")):
        require(not path.is_symlink(), f"Artifact contains a symlink: {path.relative_to(bundle)}")
        if not path.is_file():
            continue
        with path.open("rb") as source:
            if source.read(4) not in MACHO_MAGIC:
                continue
        images[str(path.relative_to(bundle))] = path
    require(set(images) == EXPECTED_IMAGES, "Unexpected Mach-O image set: " + repr(sorted(images)))
    frameworks = bundle / "Frameworks"
    names = {path.name for path in frameworks.iterdir()} if frameworks.is_dir() else set()
    require(names == EXPECTED_FRAMEWORKS, "Unexpected embedded framework set: " + repr(sorted(names)))
    return images


def parse_otool_dependencies(output: str) -> set[str]:
    values = set()
    for line in output.splitlines()[1:]:
        stripped = line.strip()
        if stripped:
            values.add(stripped.split(" (compatibility version ", 1)[0])
    return values


def classify_dependency(value: str) -> str:
    if value.startswith("@rpath/"):
        return "embedded"
    if value.startswith("/System/Library/Frameworks/"):
        return "system-framework"
    if value.startswith("/usr/lib/"):
        return "system-library"
    return "unexpected"


def validate_linkage(observed: dict[str, set[str]]) -> dict[str, list[dict[str, str]]]:
    require(set(observed) == EXPECTED_IMAGES, "Dependency evidence does not cover the exact Mach-O image set")
    for image, dependencies in observed.items():
        expected = EXPECTED_DEPENDENCIES[image]
        missing = sorted(expected - dependencies)
        added = sorted(dependencies - expected)
        require(not missing and not added,
                f"Unexpected linkage for {image}; missing={missing!r}, added={added!r}")
        require(all(classify_dependency(value) != "unexpected" for value in dependencies),
                f"Non-system or unapproved embedded linkage in {image}")
    return {
        image: [
            {"installName": value, "classification": classify_dependency(value)}
            for value in sorted(dependencies)
        ]
        for image, dependencies in sorted(observed.items())
    }


def bundle_identity(bundle: Path) -> dict:
    digest = hashlib.sha256()
    files = 0
    for path in sorted(bundle.rglob("*")):
        require(not path.is_symlink(), f"Artifact contains a symlink: {path.relative_to(bundle)}")
        if not path.is_file():
            continue
        relative = str(path.relative_to(bundle))
        content = sha256_file(path)
        mode = path.stat().st_mode & 0o777
        digest.update(relative.encode() + b"\0" + f"{mode:o}".encode() + b"\0" + content.encode() + b"\0")
        files += 1
    require(files > 0, "Artifact bundle is empty")
    return {"path": str(bundle), "treeSha256": digest.hexdigest(), "regularFileCount": files}


def source_identity() -> dict:
    head = command(["git", "rev-parse", "HEAD"]).strip()
    tree = command(["git", "rev-parse", "HEAD^{tree}"]).strip()
    status = command(["git", "status", "--porcelain=v1", "-z", "--untracked-files=all"], binary=True)
    unstaged = command(["git", "diff", "--binary", "HEAD"], binary=True)
    staged = command(["git", "diff", "--binary", "--cached", "HEAD"], binary=True)
    listed = command(["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"], binary=True)
    digest = hashlib.sha256()
    count = 0
    for raw_name in listed.split(b"\0"):
        if not raw_name:
            continue
        name = raw_name.decode("utf-8")
        path = ROOT / name
        require(path.is_file() and not path.is_symlink(), f"Source identity contains a non-regular path: {name}")
        digest.update(raw_name + b"\0" + sha256_file(path).encode() + b"\0")
        count += 1
    return {
        "head": head,
        "headTree": tree,
        "statusSha256": sha256_bytes(status),
        "unstagedDiffSha256": sha256_bytes(unstaged),
        "stagedDiffSha256": sha256_bytes(staged),
        "workingSourceSha256": digest.hexdigest(),
        "workingSourceFileCount": count,
        "bindingLimit": "This is the checkout observed at inspection. The unsigned app does not embed a source revision, so these hashes do not independently prove compile-source correspondence.",
    }


def collect_report(bundle: Path) -> dict:
    require(bundle.is_dir() and not bundle.is_symlink(), "Select one regular Runner.app bundle")
    binary = bundle / "Runner"
    info_path = bundle / "Info.plist"
    require(binary.is_file() and info_path.is_file(), "Runner binary or Info.plist is missing")
    info = plistlib.loads(info_path.read_bytes())
    info_policy = validate_info(info)
    require(not list(bundle.rglob("*seal_mobile*")), "Rust must link into one image")
    require(not (bundle / "seal-app-e2e").exists(), "Release must exclude app test fixtures")

    expected_symbols = ("_seal_mobile_call", "_seal_mobile_free", "_seal_phrase_reveal_begin", "_seal_vault_reveal_phrase")
    images = macho_images(bundle)
    observed_linkage: dict[str, set[str]] = {}
    image_records = []
    for name, path in sorted(images.items()):
        architectures = command(["lipo", "-archs", str(path)]).split()
        symbols = command(["nm", "-gU", str(path)])
        for test_symbol in (
            "testKeychain", "beforeCreateCommit", "beforeReviewDelivery", "beforeAddressDelivery",
            "beforeScanTransferDrain", "SyntheticVaultKeychain", "testMode", "testCapture",
            "setTestCapture", "testShieldVisible", "RecoveryTests", "testVault", "testPresentationSafe",
            "testCameraAuthorized", "NativeBridgeTestMessenger", "testInventory", "testCapabilities",
            "testProtection", "testDirectory", "testBeforeRemoval", "IOSVaultExpectationTestProtection",
            "SyntheticVaultFileProtection", "IOSAppE2E", "IOSAppE2EQrFactory", "IOSAppE2EQrView",
            "testBeforeGenericDispatch", "testGenericResult", "testGenericReset", "testRetirements",
        ):
            require(test_symbol not in symbols, f"Release contains test symbol marker: {test_symbol}")
        raw = path.read_bytes()
        for marker in (
            b"IOSVaultExpectationTestProtection", b"SyntheticVaultFileProtection", b"IOSAppE2EFileProtection",
            b"testProtection", b"testBeforeRemoval", b"Return corrupt fixture", b"corruptFixtureReads",
        ):
            require(marker not in raw, f"Release contains test fixture marker: {marker!r}")
        counts = {
            symbol: sum(parts[-1] == symbol for line in symbols.splitlines() if (parts := line.split()))
            for symbol in expected_symbols
        }
        observed_linkage[name] = parse_otool_dependencies(command(["otool", "-L", str(path)]))
        image_records.append({"path": name, "architectures": architectures, "definedRustSymbols": counts})

    runner = next(record for record in image_records if record["path"] == "Runner")
    require(runner["architectures"] == ["arm64"], "Runner must contain only arm64")
    for symbol in expected_symbols:
        require(runner["definedRustSymbols"][symbol] == 1, f"Runner must define {symbol} exactly once")
        require(sum(record["definedRustSymbols"][symbol] for record in image_records) == 1,
                f"Artifact must define {symbol} in one image")

    signature = subprocess.run(
        ["codesign", "-d", "--verbose=4", str(bundle)],
        cwd=ROOT,
        capture_output=True,
        text=True,
    )
    signature_evidence = validate_unsigned_codesign(bundle, signature)

    return {
        "schema": "seal.ios-artifact-inspection.v2",
        "status": "pass",
        "inspectionId": str(uuid.uuid4()),
        "inspectedAtUtc": dt.datetime.now(dt.timezone.utc).isoformat(),
        "source": source_identity(),
        "bundle": {**bundle_identity(bundle), **info_policy, "runnerSha256": sha256_file(binary)},
        "machoImages": image_records,
        "linkage": validate_linkage(observed_linkage),
        "testCustodySymbolsAbsent": True,
        "testFixturesAbsent": True,
        "signed": False,
        "codeSignature": signature_evidence,
        "limits": [
            "Unsigned inspection does not inspect effective signed entitlements or an embedded provisioning profile.",
            "System and Flutter linkage includes APIs that can perform networking. Linkage inspection does not establish API non-use or runtime network isolation.",
            "This inspection does not establish OS radio state, physical privacy, custody, installation, backup, update, or distribution acceptance.",
        ],
    }


def write_fresh_report(destination: Path, collector) -> dict:
    destination.parent.mkdir(parents=True, exist_ok=True)
    pending = destination.with_name(destination.name + ".pending")
    destination.unlink(missing_ok=True)
    pending.unlink(missing_ok=True)
    try:
        report = collector()
        with pending.open("x", encoding="utf-8") as handle:
            json.dump(report, handle, indent=2, sort_keys=True)
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
        pending.replace(destination)
        return report
    except BaseException:
        pending.unlink(missing_ok=True)
        destination.unlink(missing_ok=True)
        raise


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bundle", type=Path, default=DEFAULT_BUNDLE)
    parser.add_argument("--report", type=Path, default=DEFAULT_REPORT)
    arguments = parser.parse_args()
    try:
        report = write_fresh_report(arguments.report.absolute(), lambda: collect_report(arguments.bundle.absolute()))
    except (InspectionError, OSError, ValueError, KeyError, plistlib.InvalidFileException, subprocess.SubprocessError) as error:
        print(f"iOS unsigned artifact inspection failed: {error}", file=sys.stderr)
        return 1
    print(
        "iOS unsigned artifact passed: production plist boundary, exact Mach-O/linkage set, "
        f"test exclusion, source snapshot and bundle {report['bundle']['treeSha256']}."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
