#!/usr/bin/env python3
"""Inspect the final Seal APK without installing or running it."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import zipfile


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_APK = ROOT / "app/build/app/outputs/flutter-apk/app-release.apk"
DEFAULT_OUTPUT = ROOT / "artifacts/android-artifact.json"
PACKAGE = "com.chainapsis.seal"
SIGNATURE_PERMISSION = f"{PACKAGE}.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION"
EXPECTED_PERMISSIONS = {
    "android.permission.CAMERA",
    "android.permission.USE_BIOMETRIC",
    "android.permission.HIDE_OVERLAY_WINDOWS",
    SIGNATURE_PERMISSION,
}
EXPECTED_LIBRARIES = {
    "lib/arm64-v8a/libapp.so",
    "lib/arm64-v8a/libflutter.so",
    "lib/arm64-v8a/libseal_mobile.so",
    "lib/arm64-v8a/libimage_processing_util_jni.so",
    "lib/arm64-v8a/libsurface_util_jni.so",
}
BACKUP_DOMAINS = {
    "root",
    "file",
    "database",
    "sharedpref",
    "external",
    "device_root",
    "device_file",
    "device_database",
    "device_sharedpref",
}


def resolve_from_root(value):
    path = Path(value).expanduser()
    return path if path.is_absolute() else ROOT / path


def read_local_sdk():
    properties = ROOT / "app/android/local.properties"
    if not properties.is_file():
        return None
    for line in properties.read_text().splitlines():
        if line.startswith("sdk.dir="):
            value = line.partition("=")[2].replace(r"\:", ":").replace(r"\\", "\\")
            return Path(value).expanduser()
    return None


def version_key(value):
    return tuple(
        int(part) if part.isdigit() else part.lower()
        for part in re.split(r"([0-9]+)", value)
        if part
    )


def find_build_tools():
    candidates = [
        os.environ.get("ANDROID_SDK_ROOT"),
        os.environ.get("ANDROID_HOME"),
        read_local_sdk(),
        Path.home() / "Library/Android/sdk",
        Path.home() / "Android/Sdk",
    ]
    sdk = next((Path(item) for item in candidates if item and Path(item).is_dir()), None)
    if sdk is None:
        raise RuntimeError("Android SDK not found in the environment or app/android/local.properties")
    directories = []
    for directory in (sdk / "build-tools").iterdir():
        if (directory / "aapt2").is_file() and (directory / "apksigner").is_file():
            directories.append(directory)
    if not directories:
        raise RuntimeError(f"No installed Android build-tools with aapt2 and apksigner under {sdk}")
    selected = max(directories, key=lambda item: version_key(item.name))
    return sdk, selected, selected / "aapt2", selected / "apksigner"


def run(command):
    result = subprocess.run(command, text=True, capture_output=True)
    if result.returncode != 0:
        detail = result.stderr.strip() or result.stdout.strip()
        raise RuntimeError(f"Command failed ({' '.join(map(str, command))}): {detail}")
    return result.stdout


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def match_one(pattern, text, description):
    match = re.search(pattern, text, re.MULTILINE)
    if match is None:
        raise RuntimeError(f"Could not read {description} from packaged APK")
    return match.group(1)


def resource_file(resources, resource_name):
    pattern = (
        rf"resource (0x[0-9a-f]+) {re.escape(resource_name)}\s+"
        rf"\(\) \(file\) (\S+) type=XML"
    )
    match = re.search(pattern, resources, re.MULTILINE)
    if match is None:
        raise RuntimeError(f"Could not resolve {resource_name} from packaged resources")
    return match.group(1), match.group(2)


def excluded_domains(xmltree):
    pairs = re.findall(
        r'E: exclude\b.*?A: domain="([^"]+)".*?A: path="([^"]+)"',
        xmltree,
        re.DOTALL,
    )
    return {domain for domain, path in pairs if path == "."}, len(pairs)


def permission_declaration_is_signature(manifest_tree):
    blocks = re.findall(
        r"(?ms)^\s+E: permission\b.*?(?=^\s+E: (?:uses-permission|application|queries)\b|\Z)",
        manifest_tree,
    )
    return any(
        f'="{SIGNATURE_PERMISSION}"' in block
        and re.search(r"protectionLevel[^\n]*=0x0*2\b", block)
        for block in blocks
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apk", default=str(DEFAULT_APK), help="release APK to inspect")
    parser.add_argument("--output", default=str(DEFAULT_OUTPUT), help="JSON report path")
    args = parser.parse_args()
    apk = resolve_from_root(args.apk)
    output = resolve_from_root(args.output)
    if not apk.is_file():
        raise RuntimeError(f"APK not found: {apk}")

    _, build_tools, aapt2, apksigner = find_build_tools()
    badging = run([aapt2, "dump", "badging", apk])
    permissions_dump = run([aapt2, "dump", "permissions", apk])
    manifest_tree = run([aapt2, "dump", "xmltree", apk, "--file", "AndroidManifest.xml"])
    resources = run([aapt2, "dump", "resources", apk])
    backup_id, backup_file = resource_file(resources, "xml/backup_rules")
    extraction_id, extraction_file = resource_file(resources, "xml/data_extraction_rules")
    backup_tree = run([aapt2, "dump", "xmltree", apk, "--file", backup_file])
    extraction_tree = run([aapt2, "dump", "xmltree", apk, "--file", extraction_file])
    signing = run([apksigner, "verify", "--verbose", "--print-certs", apk])

    package = match_one(r"^package: name='([^']+)'", badging, "package name")
    minimum_sdk = int(match_one(r"^minSdkVersion:'([0-9]+)'", badging, "minimum SDK"))
    target_sdk = int(match_one(r"^targetSdkVersion:'([0-9]+)'", badging, "target SDK"))
    application_label = match_one(r"^application-label:'([^']*)'", badging, "application label")
    allow_backup = match_one(r"allowBackup[^\n]*=(true|false)", manifest_tree, "allowBackup") == "true"
    permissions = sorted(set(re.findall(r"uses-permission: name='([^']+)'", permissions_dump)))

    with zipfile.ZipFile(apk) as archive:
        libraries = sorted(
            name for name in archive.namelist() if name.startswith("lib/") and name.endswith(".so")
        )
        test_components_absent = all(
            marker not in archive.read(name)
            for name in archive.namelist() if re.fullmatch(r"classes[0-9]*\.dex", name)
            for marker in (
                b"E2EMainActivity", b"E2EVaultKeys", b"E2EVaultAuthenticator",
                b"E2EReviewQrViewFactory", b"E2EReviewQrView", b"E2EReviewCaptures", b"E2EAddressCaptures",
                b"RecoveryInstrumentation", b"Synthetic key access", b"e2e-recovery",
                b"seal.custody-fault-ui.v1", b"flutterCustodyFaultCases",
                b"observeAccountDisplay", b"publicAccountDisplay", b"accountQr",
            )
        )
        test_assets_absent = not any(name.startswith("assets/native-vault/") for name in archive.namelist())
    abis = sorted({name.split("/")[1] for name in libraries})

    legacy_domains, legacy_count = excluded_domains(backup_tree)
    cloud_text, marker, transfer_text = extraction_tree.partition("E: device-transfer")
    if not marker:
        raise RuntimeError("Packaged data_extraction_rules lacks device-transfer")
    cloud_domains, cloud_count = excluded_domains(cloud_text)
    transfer_domains, transfer_count = excluded_domains(marker + transfer_text)

    certificate_dn = match_one(r"^Signer #1 certificate DN: (.+)$", signing, "certificate DN")
    certificate_sha256 = match_one(
        r"^Signer #1 certificate SHA-256 digest: ([0-9a-f]+)$",
        signing,
        "certificate SHA-256",
    )
    signer_count = int(match_one(r"^Number of signers: ([0-9]+)$", signing, "signer count"))
    schemes = {
        match.group(1): match.group(2) == "true"
        for match in re.finditer(
            r"^Verified using (v[0-9.]+) scheme[^:]*: (true|false)$",
            signing,
            re.MULTILINE,
        )
    }
    development_certificate = "CN=Android Debug" in certificate_dn

    def exact_exclusions(domains, count):
        return domains == BACKUP_DOMAINS and count == len(BACKUP_DOMAINS)

    checks = {
        "signature_verifies": True,
        "one_development_signer": signer_count == 1 and development_certificate,
        "package_is_seal": package == PACKAGE,
        "minimum_sdk_is_30": minimum_sdk == 30,
        "backup_is_disabled": not allow_backup,
        "backup_resources_are_referenced": (
            re.search(rf"fullBackupContent[^\n]*=@{backup_id}\b", manifest_tree) is not None
            and re.search(rf"dataExtractionRules[^\n]*=@{extraction_id}\b", manifest_tree) is not None
        ),
        "legacy_backup_root_is_exact": backup_tree.startswith("E: full-backup-content"),
        "android_12_backup_sections_are_exact": (
            extraction_tree.startswith("E: data-extraction-rules")
            and len(re.findall(r"^\s+E: cloud-backup\b", extraction_tree, re.MULTILINE)) == 1
            and len(re.findall(r"^\s+E: device-transfer\b", extraction_tree, re.MULTILINE)) == 1
        ),
        "legacy_backup_excludes_all_domains": exact_exclusions(legacy_domains, legacy_count),
        "cloud_backup_excludes_all_domains": exact_exclusions(cloud_domains, cloud_count),
        "device_transfer_excludes_all_domains": exact_exclusions(transfer_domains, transfer_count),
        "permissions_are_exact": set(permissions) == EXPECTED_PERMISSIONS,
        "internet_bluetooth_nfc_microphone_permissions_are_absent": not any(
            permission in {
                "android.permission.INTERNET",
                "android.permission.NFC",
                "android.permission.RECORD_AUDIO",
                "android.permission.ACCESS_NETWORK_STATE",
            }
            or "BLUETOOTH" in permission
            for permission in permissions
        ),
        "app_permission_is_signature_protected": permission_declaration_is_signature(manifest_tree),
        "native_libraries_are_exact_arm64_set": set(libraries) == EXPECTED_LIBRARIES,
        "test_custody_components_are_absent": test_components_absent,
        "test_vault_fixtures_are_absent": test_assets_absent,
        "test_manifest_components_are_absent": "E2EMainActivity" not in manifest_tree and "RecoveryInstrumentation" not in manifest_tree,
    }
    status = "pass" if all(checks.values()) else "fail"
    try:
        artifact_path = str(apk.relative_to(ROOT))
    except ValueError:
        artifact_path = str(apk)

    report = {
        "schema": "seal.android-artifact-inspection.v1",
        "status": status,
        "artifact": {
            "path": artifact_path,
            "bytes": apk.stat().st_size,
            "sha256": sha256(apk),
        },
        "tools": {
            "buildToolsVersion": build_tools.name,
        },
        "manifest": {
            "package": package,
            "applicationLabel": application_label,
            "minSdk": minimum_sdk,
            "targetSdk": target_sdk,
            "allowBackup": allow_backup,
        },
        "permissions": {
            "uses": permissions,
            "declaredAppPermission": SIGNATURE_PERMISSION,
            "declaredAppPermissionProtection": "signature",
        },
        "nativeLibraries": {"abis": abis, "files": libraries},
        "backup": {
            "legacyExcludedDomains": sorted(legacy_domains),
            "cloudExcludedDomains": sorted(cloud_domains),
            "deviceTransferExcludedDomains": sorted(transfer_domains),
        },
        "signing": {
            "verified": checks["signature_verifies"],
            "schemes": schemes,
            "signerCount": signer_count,
            "certificateDn": certificate_dn,
            "certificateSha256": certificate_sha256,
            "developmentSignedPrototype": development_certificate,
            "productionReleaseIdentityValidated": False,
            "assessment": "Development-signed prototype; this is not a production release identity.",
        },
        "checks": checks,
        "limitations": [
            "Static APK inspection does not execute the app or prove runtime network or radio behavior.",
            "Manifest and backup-resource inspection does not validate OEM device-transfer behavior.",
            "The development certificate establishes APK integrity only, not a production publisher identity.",
            "No physical-device, Android Keystore, installation, or update behavior is validated here.",
        ],
    }
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    print(f"Android artifact inspection {status}: {artifact_path}")
    print("Signing: verified development-signed prototype; production release identity not validated.")
    print(f"Report: {output}")
    if status != "pass":
        failed = ", ".join(name for name, passed in checks.items() if not passed)
        print(f"Failed checks: {failed}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, RuntimeError, subprocess.SubprocessError, zipfile.BadZipFile) as error:
        print(f"Android artifact inspection error: {error}", file=sys.stderr)
        sys.exit(2)
