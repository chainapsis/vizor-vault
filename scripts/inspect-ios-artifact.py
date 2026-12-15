#!/usr/bin/env python3
"""Inspect one unsigned or expectation-bound signed iOS Release bundle."""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import stat
import subprocess
import sys
import tempfile
from typing import NamedTuple
import uuid


def find_repository_root(script: Path) -> Path:
    for candidate in script.resolve().parents:
        if (candidate / ".git").exists() and (candidate / "app").is_dir():
            return candidate
    raise RuntimeError("Cannot locate repository root from inspector path")


ROOT = find_repository_root(Path(__file__))
DEFAULT_BUNDLE = ROOT / "app/build/ios/iphoneos/Runner.app"
DEFAULT_REPORT = ROOT / "artifacts/ios-artifact.json"
PRODUCTION_BUNDLE_IDENTIFIER = "com.keplr.vizor.vault"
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
        "/System/Library/Frameworks/SwiftUI.framework/SwiftUI",
        "/System/Library/Frameworks/_Translation_SwiftUI.framework/_Translation_SwiftUI",
        "/usr/lib/swift/libswiftCoreGraphics.dylib",
        "/usr/lib/swift/libswiftSpatial.dylib",
        "/usr/lib/swift/libswift_Concurrency.dylib",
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
        # HomePresentationEffects owns local unlock audio, haptics and gyro tilt.
        "/System/Library/Frameworks/AVFAudio.framework/AVFAudio",
        "/System/Library/Frameworks/AVFoundation.framework/AVFoundation",
        "/System/Library/Frameworks/CoreHaptics.framework/CoreHaptics",
        "/System/Library/Frameworks/CoreMotion.framework/CoreMotion",
        "/System/Library/Frameworks/QuartzCore.framework/QuartzCore",
        "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation",
        "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
        # Importing CoreLocation for the foreground location-services check
        # links the public framework and retains its existing Swift overlay.
        "/System/Library/Frameworks/CoreLocation.framework/CoreLocation",
        "/System/Library/Frameworks/LocalAuthentication.framework/LocalAuthentication",
        # PresentationPreferences hashes its local, vault-bound alias records.
        "/System/Library/Frameworks/CryptoKit.framework/CryptoKit",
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
        # Network.framework/Network redirects to this install name when the
        # Xcode 27 SDK links the product's iOS 15 deployment target.
        "/usr/lib/swift/libswiftNetwork.dylib",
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


class SignedExpectations(NamedTuple):
    bundle_identifier: str
    team_identifier: str
    application_identifier: str
    signing_authority: str
    signing_certificate_sha256: str
    app_entitlements: dict
    profile_entitlements: dict
    distribution_class: str
    framework_identifiers: dict[str, str]

    def validate(self) -> None:
        require(self.bundle_identifier == PRODUCTION_BUNDLE_IDENTIFIER,
                "Signed expectation must name the production bundle identifier")
        require(bool(self.team_identifier) and self.team_identifier.strip() == self.team_identifier,
                "Expected Team ID must be a non-empty exact value")
        require(bool(self.signing_authority) and self.signing_authority.strip() == self.signing_authority,
                "Expected signing authority must be a non-empty exact value")
        require(
            len(self.signing_certificate_sha256) == 64
            and all(character in "0123456789abcdef" for character in self.signing_certificate_sha256),
            "Expected signing certificate SHA-256 must be 64 lowercase hexadecimal characters",
        )
        suffix = "." + self.bundle_identifier
        require(
            self.application_identifier.endswith(suffix)
            and len(self.application_identifier) > len(suffix),
            "Expected application identifier must contain an explicit App ID prefix and production bundle ID",
        )
        require(self.distribution_class in {"development", "ad-hoc", "app-store", "enterprise"},
                "Unknown expected distribution class")
        require(isinstance(self.app_entitlements, dict) and bool(self.app_entitlements),
                "Expected app entitlements must be a non-empty dictionary")
        require(isinstance(self.profile_entitlements, dict) and bool(self.profile_entitlements),
                "Expected profile entitlements must be a non-empty dictionary")
        require(
            isinstance(self.framework_identifiers, dict)
            and set(self.framework_identifiers) == EXPECTED_FRAMEWORKS
            and all(isinstance(value, str) and value.strip() == value and value
                    for value in self.framework_identifiers.values()),
            "Expected framework identifiers must name every approved framework exactly",
        )


class CodeSignatureEvidence(NamedTuple):
    verify_result: subprocess.CompletedProcess[str]
    display_result: subprocess.CompletedProcess[str]
    certificates: list[bytes]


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


def validate_info(info: dict, expected_bundle_identifier: str = PRODUCTION_BUNDLE_IDENTIFIER) -> dict:
    require(expected_bundle_identifier == PRODUCTION_BUNDLE_IDENTIFIER,
            "Expected bundle identifier does not match the production policy")
    require(info.get("CFBundleIdentifier") == expected_bundle_identifier,
            "Unexpected production bundle identifier")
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


def _metadata_values(output: str, key: str) -> list[str]:
    prefix = key + "="
    return [line[len(prefix):] for line in output.splitlines() if line.startswith(prefix)]


def _profile_distribution_class(profile: dict) -> str:
    entitlements = profile.get("Entitlements")
    require(isinstance(entitlements, dict), "Provisioning profile Entitlements is not a dictionary")
    get_task_allow = entitlements.get("get-task-allow")
    require(isinstance(get_task_allow, bool),
            "Provisioning profile must explicitly declare boolean get-task-allow")
    provisioned_devices = profile.get("ProvisionedDevices")
    provisions_all_devices = profile.get("ProvisionsAllDevices", False)
    require(provisioned_devices is None or (
        isinstance(provisioned_devices, list)
        and bool(provisioned_devices)
        and all(isinstance(device, str) and device for device in provisioned_devices)
    ), "ProvisionedDevices must be absent or a non-empty string list")
    require(isinstance(provisions_all_devices, bool), "ProvisionsAllDevices must be boolean when present")
    require(not (provisioned_devices is not None and provisions_all_devices),
            "Provisioning profile cannot combine device and all-device distribution")
    if get_task_allow:
        require(provisioned_devices is not None and not provisions_all_devices,
                "Development profile must enumerate devices")
        return "development"
    if provisioned_devices is not None:
        return "ad-hoc"
    if provisions_all_devices:
        return "enterprise"
    return "app-store"


def _profile_date(value: object, label: str) -> dt.datetime:
    require(isinstance(value, dt.datetime), f"Provisioning profile {label} is missing or invalid")
    if value.tzinfo is None:
        return value.replace(tzinfo=dt.timezone.utc)
    return value.astimezone(dt.timezone.utc)


def _authorized_entitlement(actual: object, allowed: object) -> bool:
    if isinstance(actual, str) and isinstance(allowed, str):
        return actual == allowed or (allowed.endswith("*") and actual.startswith(allowed[:-1]))
    if isinstance(actual, list) and isinstance(allowed, list):
        return all(any(_authorized_entitlement(item, candidate) for candidate in allowed) for item in actual)
    if isinstance(actual, dict) and isinstance(allowed, dict):
        return all(key in allowed and _authorized_entitlement(value, allowed[key])
                   for key, value in actual.items())
    return actual == allowed


def _validate_entitlement_authorization(app_entitlements: dict, profile_entitlements: dict) -> None:
    for key, value in app_entitlements.items():
        require(key in profile_entitlements,
                f"Effective app entitlement is absent from the provisioning profile: {key}")
        require(_authorized_entitlement(value, profile_entitlements[key]),
                f"Provisioning profile does not authorize effective app entitlement: {key}")


def _validate_signed_image(
    label: str,
    evidence: CodeSignatureEvidence,
    expected_identifier: str,
    expectations: SignedExpectations,
) -> dict:
    verify_result, display_result, certificates = evidence
    require(verify_result.returncode == 0, f"{label} failed strict code-signature verification")
    require(not verify_result.stdout.strip(), f"Unexpected {label} verification standard output")
    require(display_result.returncode == 0, f"{label} signature metadata could not be read")
    require(not display_result.stdout.strip(), f"Unexpected {label} signature metadata standard output")
    identifiers = _metadata_values(display_result.stderr, "Identifier")
    teams = _metadata_values(display_result.stderr, "TeamIdentifier")
    authorities = _metadata_values(display_result.stderr, "Authority")
    require(identifiers == [expected_identifier], f"{label} signature identifier does not match expectation")
    require(teams == [expectations.team_identifier], f"{label} signature Team ID does not match expectation")
    require(bool(authorities) and authorities[0] == expectations.signing_authority,
            f"{label} leaf signing authority does not match expectation")
    require(bool(certificates), f"{label} contains no extractable signing certificate")
    leaf_sha256 = sha256_bytes(certificates[0])
    require(leaf_sha256 == expectations.signing_certificate_sha256,
            f"{label} leaf signing certificate SHA-256 does not match expectation")
    return {
        "identifier": identifiers[0],
        "teamIdentifier": teams[0],
        "authorities": authorities,
        "leafCertificateSha256": leaf_sha256,
        "verification": "codesign --verify --strict",
    }


def validate_signed_codesign(
    bundle: Path,
    verify_result: subprocess.CompletedProcess[str],
    display_result: subprocess.CompletedProcess[str],
    app_entitlements: dict,
    profile: dict,
    extracted_certificates: list[bytes],
    framework_signatures: dict[str, CodeSignatureEvidence],
    expectations: SignedExpectations,
    *,
    now: dt.datetime | None = None,
) -> dict:
    expectations.validate()
    root_signature = _validate_signed_image(
        "Runner.app",
        CodeSignatureEvidence(verify_result, display_result, extracted_certificates),
        expectations.bundle_identifier,
        expectations,
    )
    require(set(framework_signatures) == EXPECTED_FRAMEWORKS,
            "Signed framework evidence must cover every approved framework exactly")
    nested_signatures = {
        name: _validate_signed_image(
            name,
            framework_signatures[name],
            expectations.framework_identifiers[name],
            expectations,
        )
        for name in sorted(EXPECTED_FRAMEWORKS)
    }

    signature_containers = {
        str(path.relative_to(bundle))
        for path in bundle.rglob("_CodeSignature")
    }
    require(
        signature_containers == {
            "_CodeSignature",
            "Frameworks/App.framework/_CodeSignature",
            "Frameworks/Flutter.framework/_CodeSignature",
        },
        "Signed bundle has an unexpected code-signature container set",
    )
    profiles = sorted(bundle.rglob("embedded.mobileprovision"))
    require(profiles == [bundle / "embedded.mobileprovision"],
            "Signed bundle must contain exactly one root embedded provisioning profile")

    require(app_entitlements == expectations.app_entitlements,
            "Effective app entitlements do not exactly match the public expectation")
    profile_entitlements = profile.get("Entitlements")
    require(profile_entitlements == expectations.profile_entitlements,
            "Provisioning profile entitlements do not exactly match the public expectation")
    require(app_entitlements.get("application-identifier") == expectations.application_identifier,
            "Effective application identifier does not match expectation")
    require(app_entitlements.get("com.apple.developer.team-identifier") == expectations.team_identifier,
            "Effective entitlement Team ID does not match expectation")
    require(profile_entitlements.get("com.apple.developer.team-identifier") == expectations.team_identifier,
            "Provisioning profile entitlement Team ID does not match expectation")
    _validate_entitlement_authorization(app_entitlements, profile_entitlements)

    profile_teams = profile.get("TeamIdentifier")
    require(profile_teams == [expectations.team_identifier],
            "Provisioning profile TeamIdentifier does not exactly match expectation")
    prefix = expectations.application_identifier.removesuffix("." + expectations.bundle_identifier)
    profile_prefixes = profile.get("ApplicationIdentifierPrefix")
    require(isinstance(profile_prefixes, list) and prefix in profile_prefixes,
            "Provisioning profile does not contain the expected App ID prefix")

    developer_certificates = profile.get("DeveloperCertificates")
    require(isinstance(developer_certificates, list) and developer_certificates
            and all(isinstance(certificate, bytes) for certificate in developer_certificates),
            "Provisioning profile DeveloperCertificates is missing or invalid")
    require(extracted_certificates[0] in developer_certificates,
            "Leaf code-signing certificate is absent from the provisioning profile")

    distribution_class = _profile_distribution_class(profile)
    require(distribution_class == expectations.distribution_class,
            "Provisioning profile distribution class does not match expectation")
    effective_get_task_allow = app_entitlements.get("get-task-allow")
    require(isinstance(effective_get_task_allow, bool),
            "Effective app entitlements must explicitly declare boolean get-task-allow")
    require(effective_get_task_allow == (distribution_class == "development"),
            "Effective get-task-allow is inconsistent with the distribution class")

    current = (now or dt.datetime.now(dt.timezone.utc)).astimezone(dt.timezone.utc)
    created = _profile_date(profile.get("CreationDate"), "CreationDate")
    expires = _profile_date(profile.get("ExpirationDate"), "ExpirationDate")
    require(created <= current < expires, "Provisioning profile is not currently valid")
    profile_uuid = profile.get("UUID")
    profile_name = profile.get("Name")
    require(isinstance(profile_uuid, str) and bool(profile_uuid), "Provisioning profile UUID is missing")
    require(isinstance(profile_name, str) and bool(profile_name), "Provisioning profile Name is missing")

    return {
        "status": "signed",
        "verification": "codesign --verify --deep --strict",
        "identifier": root_signature["identifier"],
        "teamIdentifier": root_signature["teamIdentifier"],
        "authorities": root_signature["authorities"],
        "leafCertificateSha256": root_signature["leafCertificateSha256"],
        "expectedLeafAuthority": expectations.signing_authority,
        "nestedImages": nested_signatures,
        "profile": {
            "path": "embedded.mobileprovision",
            "uuid": profile_uuid,
            "name": profile_name,
            "teamIdentifier": expectations.team_identifier,
            "applicationIdentifierPrefix": prefix,
            "distributionClass": distribution_class,
            "creationDateUtc": created.isoformat(),
            "expirationDateUtc": expires.isoformat(),
            "developerCertificateSha256": sorted(sha256_bytes(value) for value in developer_certificates),
        },
        "effectiveEntitlementsSha256": sha256_bytes(plistlib.dumps(app_entitlements, sort_keys=True)),
        "profileEntitlementsSha256": sha256_bytes(plistlib.dumps(profile_entitlements, sort_keys=True)),
        "trustLimit": (
            "Signature integrity, embedded-profile consistency and caller-supplied public pins were checked. "
            "Profile decoding does not establish the official distribution source, current Apple trust or revocation state."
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
    directories = 0
    root_metadata = bundle.lstat()
    require(stat.S_ISDIR(root_metadata.st_mode) and not bundle.is_symlink(),
            "Artifact root is not one regular directory")
    digest.update(b".\0directory\0" + f"{root_metadata.st_mode & 0o777:o}".encode() + b"\0")
    directories += 1
    for path in sorted(bundle.rglob("*")):
        relative = str(path.relative_to(bundle))
        metadata = path.lstat()
        require(not stat.S_ISLNK(metadata.st_mode), f"Artifact contains a symlink: {relative}")
        mode = f"{metadata.st_mode & 0o777:o}".encode()
        if stat.S_ISDIR(metadata.st_mode):
            digest.update(relative.encode() + b"\0directory\0" + mode + b"\0")
            directories += 1
        elif stat.S_ISREG(metadata.st_mode):
            content = sha256_file(path)
            digest.update(relative.encode() + b"\0file\0" + mode + b"\0" + content.encode() + b"\0")
            files += 1
        else:
            raise InspectionError(f"Artifact contains an unsupported filesystem entry: {relative}")
    require(files > 0, "Artifact bundle is empty")
    return {
        "path": str(bundle),
        "treeSha256": digest.hexdigest(),
        "regularFileCount": files,
        "directoryCount": directories,
        "treeDigestScope": (
            "Root and descendant directory paths, types and modes; descendant regular-file paths, types, modes and "
            "content SHA-256 values. Symlinks and other filesystem entry types are rejected."
        ),
    }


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
        "bindingLimit": "This is the checkout observed at inspection. The app does not embed a source revision, so these hashes do not independently prove compile-source correspondence.",
    }


def load_expected_plist(path: Path, label: str) -> dict:
    require(path.is_file() and not path.is_symlink(), f"{label} must be one regular plist file")
    value = plistlib.loads(path.read_bytes())
    require(isinstance(value, dict) and bool(value), f"{label} must contain a non-empty dictionary")
    return value


def _collect_codesign_evidence(
    image: Path,
    temporary: Path,
    label: str,
    *,
    deep: bool = False,
) -> CodeSignatureEvidence:
    verify_arguments = ["codesign", "--verify"]
    if deep:
        verify_arguments.append("--deep")
    verify_arguments.extend(["--strict", "--verbose=4", str(image)])
    verify_result = subprocess.run(
        verify_arguments,
        cwd=ROOT,
        capture_output=True,
        text=True,
    )
    display_result = subprocess.run(
        ["codesign", "--display", "--verbose=4", str(image)],
        cwd=ROOT,
        capture_output=True,
        text=True,
    )
    certificate_prefix = temporary / f"{label}-certificate"
    certificate_result = subprocess.run(
        ["codesign", "--display", f"--extract-certificates={certificate_prefix}", str(image)],
        cwd=ROOT,
        capture_output=True,
        text=True,
    )
    require(certificate_result.returncode == 0, f"{label} signing certificate chain could not be extracted")
    certificates = [path.read_bytes() for path in sorted(temporary.glob(f"{label}-certificate*"))]
    return CodeSignatureEvidence(verify_result, display_result, certificates)


def _collect_signed_entitlements(image: Path, temporary: Path) -> dict:
    entitlement_path = temporary / "effective-entitlements.plist"
    entitlement_result = subprocess.run(
        ["codesign", "--display", "--xml", "--entitlements", str(entitlement_path), str(image)],
        cwd=ROOT,
        capture_output=True,
        text=True,
    )
    require(entitlement_result.returncode == 0 and entitlement_path.is_file(),
            "Effective app entitlements could not be extracted")
    app_entitlements = plistlib.loads(entitlement_path.read_bytes())
    require(isinstance(app_entitlements, dict), "Effective app entitlements are not a dictionary")
    return app_entitlements


def collect_signed_evidence(bundle: Path, expectations: SignedExpectations) -> dict:
    profile_path = bundle / "embedded.mobileprovision"
    require(profile_path.is_file() and not profile_path.is_symlink(),
            "Signed bundle is missing a regular root embedded provisioning profile")
    profile = plistlib.loads(command(["security", "cms", "-D", "-i", str(profile_path)], binary=True))
    require(isinstance(profile, dict), "Decoded provisioning profile is not a dictionary")
    with tempfile.TemporaryDirectory(prefix="vault-ios-signature-") as temporary:
        temporary_path = Path(temporary)
        root_signature = _collect_codesign_evidence(bundle, temporary_path, "runner", deep=True)
        framework_signatures = {
            name: _collect_codesign_evidence(
                bundle / "Frameworks" / name,
                temporary_path,
                name.removesuffix(".framework").lower(),
            )
            for name in sorted(EXPECTED_FRAMEWORKS)
        }
        app_entitlements = _collect_signed_entitlements(bundle, temporary_path)

    return validate_signed_codesign(
        bundle,
        root_signature.verify_result,
        root_signature.display_result,
        app_entitlements,
        profile,
        root_signature.certificates,
        framework_signatures,
        expectations,
    )


def _collect_snapshot_report(bundle: Path, signed_expectations: SignedExpectations | None = None) -> dict:
    require(bundle.is_dir() and not bundle.is_symlink(), "Select one regular Runner.app bundle")
    binary = bundle / "Runner"
    info_path = bundle / "Info.plist"
    require(binary.is_file() and info_path.is_file(), "Runner binary or Info.plist is missing")
    info = plistlib.loads(info_path.read_bytes())
    info_policy = validate_info(
        info,
        signed_expectations.bundle_identifier if signed_expectations else PRODUCTION_BUNDLE_IDENTIFIER,
    )
    require(not list(bundle.rglob("*vault_mobile*")), "Rust must link into one image")
    require(not (bundle / "vault-app-e2e").exists(), "Release must exclude app test fixtures")

    for path in bundle.rglob("*"):
        require(not any(marker in path.name.lower() for marker in
                        ("vaultbench", "qr_bench", "main_bench", "benchlibs")),
                "Release contains a QR bench file")
    expected_symbols = ("_vault_mobile_call", "_vault_mobile_free", "_vault_phrase_reveal_begin", "_vault_custody_reveal_phrase")
    images = macho_images(bundle)
    observed_linkage: dict[str, set[str]] = {}
    image_records = []
    for name, path in sorted(images.items()):
        architectures = command(["lipo", "-archs", str(path)]).split()
        symbols = command(["nm", "-gU", str(path)])
        for test_symbol in (
            "qr_bench", "testKeychain", "beforeCreateCommit", "beforeReviewDelivery", "beforeAddressDelivery",
            "beforeScanTransferDrain", "SyntheticVaultKeychain", "testMode", "testCapture",
            "setTestCapture", "testShieldVisible", "RecoveryTests", "testVault", "testPresentationSafe",
            "testCameraAuthorized", "NativeBridgeTestMessenger", "testInventory", "testCapabilities",
            "testProtection", "testDirectory", "testBeforeRemoval", "IOSVaultExpectationTestProtection",
            "SyntheticVaultFileProtection", "IOSAppE2E", "IOSAppE2EQrFactory", "IOSAppE2EQrView", "scanPreviewFixtureRasterRendered",
            "testBeforeGenericDispatch", "testGenericResult", "testGenericReset", "testRetirements",
            "IOSBasicRecoveryGate", "iosBasicRecoveryGateCallback", "injectDocumentFault", "recordPhraseDisclosure",
        ):
            require(test_symbol not in symbols, f"Release contains test symbol marker: {test_symbol}")
        raw = path.read_bytes()
        for marker in (
            b"qr_bench", b"vaultbench", b"IOSVaultExpectationTestProtection", b"SyntheticVaultFileProtection", b"IOSAppE2EFileProtection",
            b"testProtection", b"testBeforeRemoval", b"Return corrupt fixture", b"corruptFixtureReads",
            b"scanPreviewFixtureRasterRendered", b"IOSBasicRecoveryGate",
            b"iosBasicRecoveryGateCallback", b"injectDocumentFault", b"recordPhraseDisclosure", b"vault-basic-recovery-gate",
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

    if signed_expectations is None:
        signature = subprocess.run(
            ["codesign", "-d", "--verbose=4", str(bundle)],
            cwd=ROOT,
            capture_output=True,
            text=True,
        )
        signature_evidence = validate_unsigned_codesign(bundle, signature)
        limits = [
            "Unsigned inspection does not inspect effective signed entitlements or an embedded provisioning profile.",
            "System and Flutter linkage includes APIs that can perform networking. Linkage inspection does not establish API non-use or runtime network isolation.",
            "This inspection does not establish OS radio state, physical privacy, custody, installation, backup, update, or distribution acceptance.",
        ]
    else:
        signature_evidence = collect_signed_evidence(bundle, signed_expectations)
        limits = [
            signature_evidence["trustLimit"],
            "System and Flutter linkage includes APIs that can perform networking. Linkage inspection does not establish API non-use or runtime network isolation.",
            "Signed artifact inspection does not establish device installation, offline launch lifetime, physical privacy, custody, backup, update continuity, or distribution acceptance.",
        ]

    return {
        "schema": "vault.ios-artifact-inspection.v3" if signed_expectations else "vault.ios-artifact-inspection.v2",
        "status": "pass",
        "inspectionId": str(uuid.uuid4()),
        "inspectedAtUtc": dt.datetime.now(dt.timezone.utc).isoformat(),
        "source": source_identity(),
        "bundle": {**bundle_identity(bundle), **info_policy, "runnerSha256": sha256_file(binary)},
        "machoImages": image_records,
        "linkage": validate_linkage(observed_linkage),
        "testCustodySymbolsAbsent": True,
        "testFixturesAbsent": True,
        "signed": signed_expectations is not None,
        "codeSignature": signature_evidence,
        "limits": limits,
    }


def _same_bundle_identity(left: dict, right: dict) -> bool:
    return (
        left["treeSha256"] == right["treeSha256"]
        and left["regularFileCount"] == right["regularFileCount"]
        and left["directoryCount"] == right["directoryCount"]
    )


def create_stable_bundle_snapshot(
    bundle: Path,
    snapshot: Path,
    *,
    copy_tree=shutil.copytree,
) -> tuple[dict, dict, dict]:
    require(bundle.is_dir() and not bundle.is_symlink(), "Select one regular Runner.app bundle")
    before_copy = bundle_identity(bundle)
    copy_tree(bundle, snapshot, symlinks=True, copy_function=shutil.copy2)
    after_copy = bundle_identity(bundle)
    snapshot_identity = bundle_identity(snapshot)
    require(_same_bundle_identity(before_copy, after_copy),
            "Input bundle changed while the inspection snapshot was created")
    require(_same_bundle_identity(before_copy, snapshot_identity),
            "Inspection snapshot does not match the input bundle")
    return before_copy, after_copy, snapshot_identity


def collect_report(bundle: Path, signed_expectations: SignedExpectations | None = None) -> dict:
    original_bundle = bundle
    with tempfile.TemporaryDirectory(prefix="vault-ios-artifact-") as temporary:
        snapshot = Path(temporary) / "Runner.app"
        original_before, original_after_copy, snapshot_before = create_stable_bundle_snapshot(
            original_bundle,
            snapshot,
        )
        report = _collect_snapshot_report(snapshot, signed_expectations)
        snapshot_after = bundle_identity(snapshot)
        original_after = bundle_identity(original_bundle)
        require(_same_bundle_identity(snapshot_before, snapshot_after),
                "Private inspection snapshot changed during inspection")
        require(_same_bundle_identity(original_before, original_after),
                "Input bundle changed during inspection")
        require(_same_bundle_identity(snapshot_after, original_after),
                "Inspected snapshot no longer matches the input bundle")

    report["bundle"]["path"] = str(original_bundle)
    report["bundle"]["inspectionSnapshot"] = {
        "method": "private temporary filesystem copy",
        "inputTreeSha256BeforeCopy": original_before["treeSha256"],
        "inputTreeSha256AfterCopy": original_after_copy["treeSha256"],
        "snapshotTreeSha256BeforeInspection": snapshot_before["treeSha256"],
        "snapshotTreeSha256AfterInspection": snapshot_after["treeSha256"],
        "inputTreeSha256AfterInspection": original_after["treeSha256"],
        "regularFileCount": snapshot_after["regularFileCount"],
        "directoryCount": snapshot_after["directoryCount"],
        "treeDigestScope": snapshot_after["treeDigestScope"],
        "bindingLimit": (
            "Every plist, Mach-O, linkage and signature check used one private copied tree. "
            "The source copy is not an atomic filesystem snapshot; matching SHA-256 tree identities before copying, "
            "after copying and after inspection detect persistent or copied-byte changes, but do not observe transient "
            "source states that begin and end between identity observations."
        ),
    }
    return report


def validate_report_destination(source_bundle: Path, destination: Path) -> None:
    pending = destination.parent / (destination.name + ".pending")
    lexical_source = Path(os.path.abspath(os.fspath(source_bundle)))
    try:
        resolved_source = source_bundle.resolve(strict=False)
    except (OSError, RuntimeError) as error:
        raise InspectionError(f"Source bundle path could not be resolved safely: {error}") from error
    for label, candidate in (("report", destination), ("pending report", pending)):
        lexical_candidate = Path(os.path.abspath(os.fspath(candidate)))
        try:
            resolved_candidate = candidate.resolve(strict=False)
        except (OSError, RuntimeError) as error:
            raise InspectionError(f"{label.capitalize()} path could not be resolved safely: {error}") from error
        overlaps_source = any(
            candidate_path == source_path
            or source_path in candidate_path.parents
            or candidate_path in source_path.parents
            for candidate_path in (lexical_candidate, resolved_candidate)
            for source_path in (lexical_source, resolved_source)
        )
        require(not overlaps_source, f"Normalized or resolved {label} path overlaps the source bundle")
        require(not candidate.is_symlink(), f"{label.capitalize()} path must not be a symbolic link")


def write_fresh_report(destination: Path, source_bundle: Path, collector) -> dict:
    validate_report_destination(source_bundle, destination)
    pending = destination.parent / (destination.name + ".pending")
    destination.parent.mkdir(parents=True, exist_ok=True)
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
    parser.add_argument(
        "--mode", choices=("unsigned", "signed"), default="unsigned",
        help="Unsigned inspection is the default; signed inspection requires every public identity expectation.",
    )
    parser.add_argument("--bundle", type=Path, default=DEFAULT_BUNDLE)
    parser.add_argument("--report", type=Path, default=DEFAULT_REPORT)
    parser.add_argument("--expected-bundle-identifier", help="Exact production CFBundleIdentifier.")
    parser.add_argument("--expected-team-identifier", help="Exact public Apple Team ID.")
    parser.add_argument("--expected-application-identifier", help="Exact effective application-identifier entitlement.")
    parser.add_argument("--expected-signing-authority", help="Exact leaf Authority value reported by codesign.")
    parser.add_argument(
        "--expected-signing-certificate-sha256", type=str.lower,
        help="Pinned SHA-256 of the public leaf signing certificate.",
    )
    parser.add_argument(
        "--expected-app-entitlements", type=Path,
        help="Public plist containing the exact expected effective app entitlements.",
    )
    parser.add_argument(
        "--expected-profile-entitlements", type=Path,
        help="Public plist containing the exact expected embedded-profile entitlements.",
    )
    parser.add_argument(
        "--expected-distribution-class",
        choices=("development", "ad-hoc", "app-store", "enterprise"),
        help="Expected class derived from profile flags and device provisioning.",
    )
    parser.add_argument(
        "--expected-app-framework-identifier",
        help="Exact code-signature Identifier for App.framework.",
    )
    parser.add_argument(
        "--expected-flutter-framework-identifier",
        help="Exact code-signature Identifier for Flutter.framework.",
    )
    arguments = parser.parse_args()
    signed_values = {
        "--expected-bundle-identifier": arguments.expected_bundle_identifier,
        "--expected-team-identifier": arguments.expected_team_identifier,
        "--expected-application-identifier": arguments.expected_application_identifier,
        "--expected-signing-authority": arguments.expected_signing_authority,
        "--expected-signing-certificate-sha256": arguments.expected_signing_certificate_sha256,
        "--expected-app-entitlements": arguments.expected_app_entitlements,
        "--expected-profile-entitlements": arguments.expected_profile_entitlements,
        "--expected-distribution-class": arguments.expected_distribution_class,
        "--expected-app-framework-identifier": arguments.expected_app_framework_identifier,
        "--expected-flutter-framework-identifier": arguments.expected_flutter_framework_identifier,
    }
    if arguments.mode == "signed":
        missing = [name for name, value in signed_values.items() if value is None]
        if missing:
            parser.error("signed mode requires " + ", ".join(missing))
    elif any(value is not None for value in signed_values.values()):
        parser.error("signed-artifact expectations require --mode signed")
    try:
        expectations = None
        if arguments.mode == "signed":
            expectations = SignedExpectations(
                bundle_identifier=arguments.expected_bundle_identifier,
                team_identifier=arguments.expected_team_identifier,
                application_identifier=arguments.expected_application_identifier,
                signing_authority=arguments.expected_signing_authority,
                signing_certificate_sha256=arguments.expected_signing_certificate_sha256,
                app_entitlements=load_expected_plist(
                    arguments.expected_app_entitlements.absolute(),
                    "Expected app entitlements",
                ),
                profile_entitlements=load_expected_plist(
                    arguments.expected_profile_entitlements.absolute(),
                    "Expected profile entitlements",
                ),
                distribution_class=arguments.expected_distribution_class,
                framework_identifiers={
                    "App.framework": arguments.expected_app_framework_identifier,
                    "Flutter.framework": arguments.expected_flutter_framework_identifier,
                },
            )
            expectations.validate()
        report = write_fresh_report(
            arguments.report.absolute(),
            arguments.bundle.absolute(),
            lambda: collect_report(arguments.bundle.absolute(), expectations),
        )
    except (InspectionError, OSError, ValueError, KeyError, plistlib.InvalidFileException, subprocess.SubprocessError) as error:
        print(f"iOS {arguments.mode} artifact inspection failed: {error}", file=sys.stderr)
        return 1
    print(
        f"iOS {arguments.mode} artifact passed: production plist boundary, exact Mach-O/linkage set, "
        f"test exclusion, source snapshot and bundle {report['bundle']['treeSha256']}."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
