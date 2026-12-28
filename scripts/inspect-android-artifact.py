#!/usr/bin/env python3
"""Inspect the final Vault APK without installing or running it."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile
import zipfile


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_INSPECTION_APK = ROOT / "app/build/app/outputs/apk/inspection/app-inspection-unsigned.apk"
DEFAULT_RELEASE_APK = ROOT / "app/build/app/outputs/flutter-apk/app-release.apk"
DEFAULT_OUTPUT = ROOT / "artifacts/android-artifact.json"
BUILD_TOOLS_VERSION = "36.0.0"
BASE_PACKAGE = "com.keplr.vizor.vault"


def expected_permissions(signature_permission):
    return {
        "android.permission.CAMERA",
        "android.permission.HIDE_OVERLAY_WINDOWS",
        "android.permission.USE_BIOMETRIC",
        signature_permission,
    }
EXPECTED_LIBRARIES = {
    "lib/arm64-v8a/libapp.so",
    "lib/arm64-v8a/libflutter.so",
    "lib/arm64-v8a/libvault_mobile.so",
    "lib/arm64-v8a/libimage_processing_util_jni.so",
    "lib/arm64-v8a/libsurface_util_jni.so",
    "lib/arm64-v8a/libzxingcpp_android.so",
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
    selected = sdk / "build-tools" / BUILD_TOOLS_VERSION
    if not all((selected / tool).is_file() for tool in ("aapt2", "apksigner")):
        raise RuntimeError(f"Install Android build-tools;{BUILD_TOOLS_VERSION} under {sdk}")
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


def regular_file_identity(path):
    metadata = path.lstat()
    if stat.S_ISLNK(metadata.st_mode) or not stat.S_ISREG(metadata.st_mode):
        raise RuntimeError(f"APK must be one regular non-symlink file: {path}")
    flags = os.O_RDONLY | getattr(os, "O_CLOEXEC", 0) | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
    descriptor = os.open(path, flags)
    try:
        opened = os.fstat(descriptor)
        if not stat.S_ISREG(opened.st_mode) or (opened.st_dev, opened.st_ino) != (metadata.st_dev, metadata.st_ino):
            raise RuntimeError(f"APK changed while it was opened: {path}")
        digest = hashlib.sha256()
        size = 0
        with os.fdopen(descriptor, "rb", closefd=False) as stream:
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(block)
                size += len(block)
        finished = os.fstat(descriptor)
    finally:
        os.close(descriptor)
    current = path.lstat()
    stable_fields = ("st_dev", "st_ino", "st_size", "st_mode", "st_mtime_ns", "st_ctime_ns")
    if any(getattr(opened, field) != getattr(finished, field) for field in stable_fields):
        raise RuntimeError(f"APK changed while it was hashed: {path}")
    if not stat.S_ISREG(current.st_mode) or (current.st_dev, current.st_ino) != (opened.st_dev, opened.st_ino):
        raise RuntimeError(f"APK path was replaced while it was hashed: {path}")
    if any(getattr(current, field) != getattr(finished, field) for field in stable_fields):
        raise RuntimeError(f"APK path changed after it was hashed: {path}")
    if size != finished.st_size:
        raise RuntimeError(f"APK size changed while it was hashed: {path}")
    return {
        "sha256": digest.hexdigest(),
        "bytes": size,
        "mode": finished.st_mode & 0o777,
        "device": finished.st_dev,
        "inode": finished.st_ino,
        "mtimeNs": finished.st_mtime_ns,
        "ctimeNs": finished.st_ctime_ns,
    }


def _same_file_identity(left, right):
    return all(left[key] == right[key] for key in (
        "sha256", "bytes", "mode", "device", "inode", "mtimeNs", "ctimeNs",
    ))


def _same_file_content(left, right):
    return left["sha256"] == right["sha256"] and left["bytes"] == right["bytes"]


def copy_regular_apk(source, destination):
    read_flags = os.O_RDONLY | getattr(os, "O_CLOEXEC", 0) | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
    source_descriptor = os.open(source, read_flags)
    destination_descriptor = None
    try:
        source_metadata = os.fstat(source_descriptor)
        if not stat.S_ISREG(source_metadata.st_mode):
            raise RuntimeError(f"APK must remain a regular file while copied: {source}")
        destination_descriptor = os.open(
            destination,
            os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_CLOEXEC", 0),
            source_metadata.st_mode & 0o777,
        )
        while True:
            block = os.read(source_descriptor, 1024 * 1024)
            if not block:
                break
            remaining = memoryview(block)
            while remaining:
                written = os.write(destination_descriptor, remaining)
                if written <= 0:
                    raise OSError("Could not complete private APK snapshot write")
                remaining = remaining[written:]
        os.fchmod(destination_descriptor, source_metadata.st_mode & 0o777)
        os.fsync(destination_descriptor)
    finally:
        if destination_descriptor is not None:
            os.close(destination_descriptor)
        os.close(source_descriptor)


def inspect_stable_apk(source, collector, copy_file=copy_regular_apk):
    with tempfile.TemporaryDirectory(prefix="vault-android-artifact-") as temporary:
        snapshot = Path(temporary) / "artifact.apk"
        source_before = regular_file_identity(source)
        copy_file(source, snapshot)
        source_after_copy = regular_file_identity(source)
        snapshot_before = regular_file_identity(snapshot)
        if not _same_file_identity(source_before, source_after_copy):
            raise RuntimeError("Source APK changed while the inspection snapshot was created")
        if not _same_file_content(source_before, snapshot_before):
            raise RuntimeError("Inspection snapshot does not match the selected APK")

        report = collector(snapshot)
        snapshot_after = regular_file_identity(snapshot)
        source_after = regular_file_identity(source)
        if not _same_file_identity(snapshot_before, snapshot_after):
            raise RuntimeError("Private APK inspection snapshot changed during inspection")
        if not _same_file_identity(source_before, source_after):
            raise RuntimeError("Source APK changed during inspection")
        if not _same_file_content(snapshot_after, source_after):
            raise RuntimeError("Inspected snapshot no longer matches the selected APK")

    try:
        artifact_path = str(source.relative_to(ROOT))
    except ValueError:
        artifact_path = str(source)
    artifact = report.setdefault("artifact", {})
    artifact.update({
        "path": artifact_path,
        "bytes": snapshot_after["bytes"],
        "sha256": snapshot_after["sha256"],
        "inspectionSnapshot": {
            "method": "private temporary regular-file copy",
            "sourceSha256BeforeCopy": source_before["sha256"],
            "sourceBytesBeforeCopy": source_before["bytes"],
            "sourceSha256AfterCopy": source_after_copy["sha256"],
            "sourceBytesAfterCopy": source_after_copy["bytes"],
            "snapshotSha256BeforeInspection": snapshot_before["sha256"],
            "snapshotBytesBeforeInspection": snapshot_before["bytes"],
            "snapshotSha256AfterInspection": snapshot_after["sha256"],
            "snapshotBytesAfterInspection": snapshot_after["bytes"],
            "sourceSha256AfterInspection": source_after["sha256"],
            "sourceBytesAfterInspection": source_after["bytes"],
            "bindingLimit": (
                "Every manifest, signature, library and artifact-hash check used one private copied regular APK. "
                "The source copy is not an atomic filesystem snapshot; matching source and snapshot SHA-256/size "
                "identities plus stable file identities detect observed replacement or mutation, but do not establish "
                "official provenance, reproducibility, release-key custody or physical-device acceptance."
            ),
        },
    })
    return report


def _paths_overlap(candidate, source):
    return candidate == source or source in candidate.parents or candidate in source.parents


def validate_report_destination(source, destination):
    pending = destination.parent / (destination.name + ".pending")
    lexical_source = Path(os.path.abspath(os.fspath(source)))
    resolved_source = source.resolve(strict=False)
    try:
        source_metadata = source.lstat()
    except FileNotFoundError:
        source_metadata = None
    for label, candidate in (("report", destination), ("pending report", pending)):
        lexical_candidate = Path(os.path.abspath(os.fspath(candidate)))
        resolved_candidate = candidate.resolve(strict=False)
        if any(
            _paths_overlap(candidate_path, source_path)
            for candidate_path in (lexical_candidate, resolved_candidate)
            for source_path in (lexical_source, resolved_source)
        ):
            raise RuntimeError(f"Normalized or resolved {label} path overlaps the source APK")
        if candidate.is_symlink():
            raise RuntimeError(f"{label.capitalize()} path must not be a symbolic link")
        if source_metadata is not None and candidate.exists():
            candidate_metadata = candidate.lstat()
            if (candidate_metadata.st_dev, candidate_metadata.st_ino) == (source_metadata.st_dev, source_metadata.st_ino):
                raise RuntimeError(f"{label.capitalize()} path is a hard link to the source APK")


def write_fresh_report(destination, source, collector):
    validate_report_destination(source, destination)
    pending = destination.parent / (destination.name + ".pending")
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.unlink(missing_ok=True)
    pending.unlink(missing_ok=True)
    try:
        report = collector()
        with pending.open("x", encoding="utf-8") as stream:
            json.dump(report, stream, indent=2, sort_keys=True)
            stream.write("\n")
            stream.flush()
            os.fsync(stream.fileno())
        pending.replace(destination)
        return report
    except BaseException:
        pending.unlink(missing_ok=True)
        destination.unlink(missing_ok=True)
        raise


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


def permission_declaration_is_signature(manifest_tree, signature_permission):
    blocks = re.findall(
        r"(?ms)^\s+E: permission\b.*?(?=^\s+E: (?:uses-permission|application|queries)\b|\Z)",
        manifest_tree,
    )
    return any(
        f'="{signature_permission}"' in block
        and re.search(r"protectionLevel[^\n]*=0x0*2\b", block)
        for block in blocks
    )


def signing_identity(output):
    # Build Tools 36 numbers signers. Version 37 labels them by scheme.
    counts = re.findall(r"^Number of signers: (.*)$", output, re.M)
    names = re.findall(r"^(.+) certificate DN: (.+)$", output, re.M)
    pins = re.findall(r"^(.+) certificate SHA-256 digest: (.*)$", output, re.M)
    if counts != ["1"] or len(names) != 1 or len(pins) != 1:
        raise ValueError("Expected a single APK signing certificate")
    label, name = names[0]
    signer, pin = pins[0]
    if (label != signer or not re.fullmatch(r"Signer #1|V(?:1|2|3\.[012]) Signer:", label)
            or not re.fullmatch(r"[0-9a-fA-F]{64}", pin)):
        raise ValueError("Unexpected APK signing certificate format")
    return name, pin.lower()


def assess_signing(profile, returncode, output, expected_certificate_sha256=None):
    if profile == "inspection":
        normalized = output.lower()
        unsigned_markers = (
            "no signatures found",
            "no signers found",
            "missing meta-inf/manifest.mf",
        )
        invalid_signature_markers = (
            "digest did not verify",
            "signature did not verify",
            "failed to verify",
            "malformed",
            "signer #",
        )
        is_unsigned = (
            returncode != 0
            and "does not verify" in normalized
            and any(marker in normalized for marker in unsigned_markers)
            and not any(marker in normalized for marker in invalid_signature_markers)
        )
        return {
            "valid": is_unsigned,
            "verified": False,
            "schemes": {},
            "signerCount": 0,
            "certificateDn": None,
            "certificateSha256": None,
            "developmentSigned": False,
            "productionReleaseIdentityValidated": False,
            "assessment": (
                "Unsigned inspection artifact; no production release identity is claimed."
                if is_unsigned else
                "Inspection artifact is signed or its signature state is not unambiguously unsigned."
            ),
        }
    expected = (expected_certificate_sha256 or "").lower()
    if re.fullmatch(r"[0-9a-f]{64}", expected) is None:
        raise ValueError("Release inspection requires an exact 64-hex expected certificate SHA-256.")
    if returncode != 0:
        return {
            "valid": False,
            "verified": False,
            "schemes": {},
            "signerCount": 0,
            "certificateDn": None,
            "certificateSha256": None,
            "developmentSigned": False,
            "productionReleaseIdentityValidated": False,
            "assessment": "Production release signature did not verify.",
        }
    certificate_dn, certificate_sha256 = signing_identity(output)
    schemes = {
        match.group(1): match.group(2) == "true"
        for match in re.finditer(
            r"^Verified using (v[0-9.]+) scheme[^:]*: (true|false)$",
            output,
            re.MULTILINE,
        )
    }
    development_signed = "CN=Android Debug" in certificate_dn
    identity_valid = not development_signed and certificate_sha256 == expected
    return {
        "valid": identity_valid,
        "verified": True,
        "schemes": schemes,
        "signerCount": 1,
        "certificateDn": certificate_dn,
        "certificateSha256": certificate_sha256,
        "developmentSigned": development_signed,
        "productionReleaseIdentityValidated": identity_valid,
        "assessment": (
            "Production release signature and pinned publisher certificate verified."
            if identity_valid else
            "Signature exists, but the exact production publisher identity did not validate."
        ),
    }


def collect_apk_report(apk, profile, expected_certificate_sha256, build_tools, aapt2, apksigner, expected_version=None):
    badging = run([aapt2, "dump", "badging", apk])
    if expected_version is not None:
        version = (match_one(r"^package: .* versionName='([^']+)'", badging, "version name"),
                   match_one(r"^package: .* versionCode='([0-9]+)'", badging, "version code"))
        if version != expected_version:
            raise ValueError("Packaged Android version does not match the requested release")
    permissions_dump = run([aapt2, "dump", "permissions", apk])
    manifest_tree = run([aapt2, "dump", "xmltree", apk, "--file", "AndroidManifest.xml"])
    resources = run([aapt2, "dump", "resources", apk])
    backup_id, backup_file = resource_file(resources, "xml/backup_rules")
    extraction_id, extraction_file = resource_file(resources, "xml/data_extraction_rules")
    backup_tree = run([aapt2, "dump", "xmltree", apk, "--file", backup_file])
    extraction_tree = run([aapt2, "dump", "xmltree", apk, "--file", extraction_file])
    signing_process = subprocess.run(
        [apksigner, "verify", "--verbose", "--print-certs", apk],
        text=True,
        capture_output=True,
    )
    signing = assess_signing(
        profile,
        signing_process.returncode,
        signing_process.stdout + signing_process.stderr,
        expected_certificate_sha256,
    )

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
        for name in archive.namelist():
            if any(marker in name.lower() for marker in ("vaultbench", "qr_bench", "main_bench", "benchlibs")):
                raise RuntimeError(f"QR bench file in APK: {name}")
            if name.endswith((".so", ".dex")):
                contents = archive.read(name)
                if b"qr_bench" in contents or b"vaultbench" in contents:
                    raise RuntimeError(f"QR bench marker in APK: {name}")
        test_components_absent = all(
            marker not in archive.read(name)
            for name in archive.namelist()
            if re.fullmatch(r"classes[0-9]*\.dex", name)
            or (name.startswith("lib/") and name.endswith(".so"))
            for marker in (
                b"preseeded-wallet", b"vaultPreseededSigningProfile", b"root64.bin",
                b"E2EMainActivity", b"E2EVaultKeys", b"E2EVaultAuthenticator",
                b"E2EReviewQrViewFactory", b"E2EReviewQrView", b"E2EReviewCaptures", b"E2EAddressCaptures",
                b"E2ESelectedMailbox", b"flowSelectedObservation",
                b"RecoveryInstrumentation", b"Synthetic key access", b"e2e-recovery",
                b"vault.custody-fault-ui.v1", b"flutterCustodyFaultCases",
                b"observeAccountDisplay", b"publicAccountDisplay", b"accountQr",
            )
        )
        test_assets_absent = not any(name.startswith(("assets/native-vault/", "assets/preseeded-wallet/")) for name in archive.namelist())
    abis = sorted({name.split("/")[1] for name in libraries})

    legacy_domains, legacy_count = excluded_domains(backup_tree)
    cloud_text, marker, transfer_text = extraction_tree.partition("E: device-transfer")
    if not marker:
        raise RuntimeError("Packaged data_extraction_rules lacks device-transfer")
    cloud_domains, cloud_count = excluded_domains(cloud_text)
    transfer_domains, transfer_count = excluded_domains(marker + transfer_text)

    def exact_exclusions(domains, count):
        return domains == BACKUP_DOMAINS and count == len(BACKUP_DOMAINS)

    expected_package = BASE_PACKAGE + (".inspection" if profile == "inspection" else "")
    signature_permission = f"{expected_package}.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION"
    checks = {
        "signing_matches_profile": signing["valid"],
        "package_matches_profile": package == expected_package,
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
        "permissions_are_exact": set(permissions) == expected_permissions(signature_permission),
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
        "app_permission_is_signature_protected": permission_declaration_is_signature(manifest_tree, signature_permission),
        "native_libraries_are_exact_arm64_set": set(libraries) == EXPECTED_LIBRARIES,
        "test_custody_components_are_absent": test_components_absent,
        "test_vault_fixtures_are_absent": test_assets_absent,
        "test_manifest_components_are_absent": "E2EMainActivity" not in manifest_tree and "RecoveryInstrumentation" not in manifest_tree,
    }
    status = "pass" if all(checks.values()) else "fail"
    report = {
        "schema": "vault.android-artifact-inspection.v1",
        "status": status,
        "artifact": {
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
            "declaredAppPermission": signature_permission,
            "declaredAppPermissionProtection": "signature",
        },
        "nativeLibraries": {"abis": abis, "files": libraries},
        "backup": {
            "legacyExcludedDomains": sorted(legacy_domains),
            "cloudExcludedDomains": sorted(cloud_domains),
            "deviceTransferExcludedDomains": sorted(transfer_domains),
        },
        "signing": signing,
        "checks": checks,
        "limitations": [
            "Static APK inspection does not execute the app or prove runtime network or radio behavior.",
            "Manifest and backup-resource inspection does not validate OEM device-transfer behavior.",
            "The inspection profile is unsigned; release identity is accepted only against an explicit certificate SHA-256.",
            "A valid signature and pinned certificate do not establish the official distribution source, signing-key custody, reproducible source correspondence, or release-process integrity.",
            "No physical-device, Android Keystore, installation, or update behavior is validated here.",
        ],
    }
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", choices=("inspection", "release"), default="inspection")
    parser.add_argument("--apk", help="APK to inspect; defaults to the selected profile output")
    parser.add_argument("--expected-certificate-sha256")
    parser.add_argument("--output", default=str(DEFAULT_OUTPUT), help="JSON report path")
    parser.add_argument("--expected-version-name")
    parser.add_argument("--expected-version-code")
    args = parser.parse_args()
    if (args.expected_version_name is None) != (args.expected_version_code is None):
        parser.error("Specify both the version name and code")
    if args.profile == "release" and args.expected_certificate_sha256 is None:
        parser.error("--expected-certificate-sha256 is required for release inspection")
    default_apk = DEFAULT_INSPECTION_APK if args.profile == "inspection" else DEFAULT_RELEASE_APK
    apk = resolve_from_root(args.apk or default_apk)
    output = resolve_from_root(args.output)
    validate_report_destination(apk, output)

    def collect():
        regular_file_identity(apk)
        _, build_tools, aapt2, apksigner = find_build_tools()
        return inspect_stable_apk(
            apk,
            lambda snapshot: collect_apk_report(
                snapshot,
                args.profile,
                args.expected_certificate_sha256,
                build_tools,
                aapt2,
                apksigner,
                (args.expected_version_name, args.expected_version_code) if args.expected_version_name else None,
            ),
        )

    report = write_fresh_report(
        output,
        apk,
        collect,
    )
    status = report["status"]
    artifact_path = report["artifact"]["path"]
    signing = report["signing"]
    checks = report["checks"]
    print(f"Android artifact inspection {status}: {artifact_path}")
    print(f"Signing: {signing['assessment']}")
    print(f"Report: {output}")
    if status != "pass":
        failed = ", ".join(name for name, passed in checks.items() if not passed)
        print(f"Failed checks: {failed}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError, zipfile.BadZipFile) as error:
        print(f"Android artifact inspection error: {error}", file=sys.stderr)
        sys.exit(2)
