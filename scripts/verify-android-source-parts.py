#!/usr/bin/env python3
"""Run the excluded Android source-part boundary app lane on a task-owned emulator."""

import argparse
import base64
import hashlib
import json
from pathlib import Path
import re
import runpy
import subprocess
import sys
import tempfile
import zipfile


ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.keplr.vizor.vault.e2e"
verify_runtime_network_entry = runpy.run_path(str(ROOT / "scripts/read-fixture-network.py"))["verify_runtime_network_entry"]
CAPTURE = ROOT / "fixtures/hash-domains-v1/source-part-boundary"
ACCOUNT_EXPORT = ROOT / "fixtures/hash-domains-v1/native-vault/account-export.cbor"
SOURCE_BUILDER = "public-testnet-account-export-orchard-transparent-signing-round-v1"
MANIFEST_SHA256 = "f84a71b82dcf7e15c494c26e06137027c1191c94defaa9a5301569d30ed8cd6c"
REQUEST_SHA256 = "3d6fa7bb526c0d76a5315378ad6a19dad006836c47b9a4d2ca2dcbd89a689263"
REVIEW_ORACLE_SHA256 = "662738cefd4689f7c52424e5b3d1cb1239fe12075cecb7cd859984d5e9b79d2d"
ACCOUNT_EXPORT_SHA256 = "847dab6b54bf145b236b10b435095878c09ed14508ab2af977909bb7368f8abf"
ACCOUNT_COMMITMENT = "f0e139367488a3f0bf8c5ba753634da6abfa01d028ae565834aada07c84510af"
CASES = {
    "at-source-limit": (256, 258, "review", False),
    "over-source-limit": (257, 257, "transport_limit", True),
    "recovery-request": (83, 800, "review", False),
}
EVIDENCE_ORDER = ["at_source_limit", "over_source_limit", "recovery_request"]
EVIDENCE_FIELDS = {
    "id", "terminal", "sourceParts", "deliveredFrames", "ownerHandle", "freshOwner",
    "nativeResponsesValidated", "uiObserved",
    "roundReviewHeaderValidated", "legacySpendReviewCalls",
    "resourceLimitError", "resourceLimitCopy", "reviewMatchedExpected", "requestOwnersAfter",
    "cameraOwnersAfter", "cameraStarts", "cameraStops", "reviewProtectedReads",
    "reviewNativeCalls", "signProtectedReads", "finishCalls", "renderCalls",
    "responseRetained", "frameRetained", "cleanupFault",
}
FORBIDDEN_EVIDENCE_KEYS = {
    "frames", "request", "requestBytes", "review", "response", "seed", "mnemonic",
    "payload", "payloadHex", "protectedPayload",
}


def run(command, *, timeout=60, cwd=ROOT):
    result = subprocess.run(
        [str(item) for item in command], cwd=cwd, capture_output=True,
        text=True, timeout=timeout,
    )
    if result.returncode:
        raise RuntimeError(
            f"Command failed: {Path(str(command[0])).name} (exit {result.returncode})"
        )
    return result.stdout


def digest(value):
    return hashlib.sha256(value).hexdigest()


def read_regular(path, maximum):
    if path.is_symlink() or not path.is_file():
        raise RuntimeError(f"Missing regular fixture file: {path.name}")
    value = path.read_bytes()
    if not 1 <= len(value) <= maximum:
        raise RuntimeError(f"Fixture file is outside its byte bound: {path.name}")
    return value


def verify_fixture(root):
    if root.is_symlink() or any(path.is_symlink() for path in root.rglob("*")):
        raise RuntimeError("Source-part fixture contains a symlink")
    manifest_bytes = read_regular(root / "manifest.json", 64 * 1024)
    # The pinned manifest also binds all three carrier digests.
    if digest(manifest_bytes) != MANIFEST_SHA256:
        raise RuntimeError("Source-part manifest digest changed")
    manifest = json.loads(manifest_bytes)
    expected_keys = {
        "schema", "syntheticOnly", "sourceBuilder", "referenceWallet", "sourceAccountExportSha256",
        "urTypes",
        "accountCommitment", "requestBytes", "requestSha256", "reviewOracleSha256",
        "memberCount", "requiredSignatures", "sourcePartLimit",
        "sameCanonicalRequestForEveryCarrier", "cases", "scope", "notEstablished",
    }
    if not isinstance(manifest, dict) or set(manifest) != expected_keys:
        raise RuntimeError("Unexpected source-part fixture manifest shape")
    if manifest["schema"] != "seal.source-part-boundary-fixtures.v2" or \
            manifest["syntheticOnly"] is not True or \
            manifest["sourceBuilder"] != SOURCE_BUILDER or \
            manifest["referenceWallet"] != "testnet-bip39-zero256-empty-passphrase-account-0" or \
            manifest["sourceAccountExportSha256"] != ACCOUNT_EXPORT_SHA256 or \
            digest(read_regular(ACCOUNT_EXPORT, 2048)) != ACCOUNT_EXPORT_SHA256 or \
            manifest["accountCommitment"] != ACCOUNT_COMMITMENT or \
            manifest["memberCount"] != 39 or manifest["requiredSignatures"] != 94 or \
            manifest["sourcePartLimit"] != 256 or manifest["requestBytes"] != 66025 or \
            manifest["sameCanonicalRequestForEveryCarrier"] is not True:
        raise RuntimeError("Source-part fixture manifest has the wrong contract")
    types = manifest["urTypes"]
    namespace = types["account"].removesuffix("-account")
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,6}[a-z0-9]", namespace) or types != {
        "account": f"{namespace}-account",
        "roundRequest": f"{namespace}-round-request",
        "roundResponse": f"{namespace}-round-response",
    }:
        raise RuntimeError("Source-part UR family changed")
    request = read_regular(root / "request.cbor", 128 * 1024)
    review = read_regular(root / "expected-review-oracle.json", 64 * 1024)
    if len(request) != manifest["requestBytes"] or digest(request) != REQUEST_SHA256 or \
            manifest["requestSha256"] != REQUEST_SHA256 or digest(review) != REVIEW_ORACLE_SHA256 or \
            manifest["reviewOracleSha256"] != REVIEW_ORACLE_SHA256:
        raise RuntimeError("Source-part fixture changed the canonical request or review")
    oracle = json.loads(review)
    if not isinstance(oracle, dict) or oracle.get("schema") != "seal.signing-round-review-oracle.v1" or \
            oracle.get("profile") != "signing_request" or oracle.get("purpose") != "payment" or \
            oracle.get("reviewBinding") != "c9bb4215d1a892b620a3dc8019df7cd2a067bc6eb3fcf8686bf25bb036c54c18" or \
            oracle.get("accountCommitment") != ACCOUNT_COMMITMENT or oracle.get("memberCount") != 39 or \
            len(oracle.get("members", [])) != 39 or \
            sum(len(item.get("requiredSignatures", [])) for item in oracle.get("members", [])) != 94:
        raise RuntimeError("Source-part review oracle changed shape")
    records = manifest["cases"]
    if not isinstance(records, list) or [item.get("case") for item in records] != list(CASES):
        raise RuntimeError("Source-part fixture cases are missing, duplicated or reordered")
    files = {"manifest.json": manifest_bytes, "request.cbor": request,
             "expected-review-oracle.json": review}
    for item in records:
        name = item["case"]
        parts, data_bytes, admission, first_rejects = CASES[name]
        if set(item) != {
            "case", "frames", "primarySourceParts", "fragmentDataBytes", "framesSha256",
            "appAdmission", "firstFrameRejects",
        } or item["frames"] != f"{name}/frames.json" or \
                item["primarySourceParts"] != parts or item["fragmentDataBytes"] != data_bytes or \
                item["appAdmission"] != admission or item["firstFrameRejects"] is not first_rejects:
            raise RuntimeError(f"Source-part fixture metadata changed for {name}")
        frame_bytes = read_regular(root / item["frames"], 256 * 1024)
        if digest(frame_bytes) != item["framesSha256"]:
            raise RuntimeError(f"Source-part carrier digest changed for {name}")
        value = json.loads(frame_bytes)
        if not isinstance(value, dict) or set(value) != {
            "schema", "syntheticOnly", "frames", "primarySourceParts", "fragmentDataBytes", "urType",
        } or value["schema"] != "seal.source-part-carrier.v1" or \
                value["syntheticOnly"] is not True or value["primarySourceParts"] != parts or \
                value["fragmentDataBytes"] != data_bytes or value["urType"] != types["roundRequest"]:
            raise RuntimeError(f"Source-part carrier contract changed for {name}")
        frames = value["frames"]
        if not isinstance(frames, list) or len(frames) != parts or not all(
            isinstance(frame, str) and 1 <= len(frame.encode("ascii")) <= 4096
            and frame.startswith(f"ur:{types['roundRequest']}/{index}-{parts}/")
            for index, frame in enumerate(frames, 1)
        ):
            raise RuntimeError(f"Source-part carrier frames are malformed for {name}")
        files[item["frames"]] = frame_bytes
    inventory = sorted(str(path.relative_to(root)) for path in root.rglob("*") if path.is_file())
    if inventory != sorted(files):
        raise RuntimeError("Source-part fixture inventory changed")
    return manifest, files


def verify_apk(apk, reference_files):
    prefix = "assets/source-part-boundary/"
    with zipfile.ZipFile(apk) as archive:
        packaged = {
            entry.filename: entry for entry in archive.infolist()
            if entry.filename.startswith(prefix) and not entry.is_dir()
        }
        expected = {prefix + name: value for name, value in reference_files.items()}
        if set(packaged) != set(expected):
            raise RuntimeError("E2E APK source-part fixture inventory changed")
        for name, value in expected.items():
            if packaged[name].file_size != len(value) or archive.read(packaged[name]) != value:
                raise RuntimeError(f"E2E APK source-part fixture differs: {name}")


def reject_sensitive(value):
    if isinstance(value, dict):
        if set(value) & FORBIDDEN_EVIDENCE_KEYS:
            raise RuntimeError("Source-part evidence contains transport or protected material")
        for nested in value.values():
            reject_sensitive(nested)
    elif isinstance(value, list):
        for nested in value:
            reject_sensitive(nested)
    elif isinstance(value, str) and ("ur:" in value.lower() or len(value) > 512):
        raise RuntimeError("Source-part evidence contains a carrier or oversized value")


def verify_evidence(value):
    expected_top = {
        "schema", "syntheticCustodyOnly", "decodedFramesInjected", "fixtureSchema",
        "sourceBuilder", "accountCommitment", "requestSha256", "reviewOracleSha256",
        "sameCanonicalRequestForEveryCarrier", "callbackKind", "cases",
    }
    if not isinstance(value, dict) or set(value) != expected_top or \
            value["schema"] != "vault.android-source-part-boundary.v1" or \
            value["syntheticCustodyOnly"] is not True or value["decodedFramesInjected"] is not True or \
            value["fixtureSchema"] != "seal.source-part-boundary-fixtures.v2" or \
            value["sourceBuilder"] != SOURCE_BUILDER or \
            value["accountCommitment"] != ACCOUNT_COMMITMENT or \
            value["requestSha256"] != REQUEST_SHA256 or value["reviewOracleSha256"] != REVIEW_ORACLE_SHA256 or \
            value["sameCanonicalRequestForEveryCarrier"] is not True or \
            value["callbackKind"] != "native_camera_frame":
        raise RuntimeError("Android source-part evidence has the wrong contract")
    cases = value["cases"]
    if not isinstance(cases, list) or [item.get("id") for item in cases] != EVIDENCE_ORDER:
        raise RuntimeError("Android source-part evidence cases are missing or reordered")
    expectations = {
        "at_source_limit": (256, 256, True),
        "over_source_limit": (257, 1, False),
        "recovery_request": (83, 83, True),
    }
    owner_handles = set()
    for item in cases:
        if set(item) != EVIDENCE_FIELDS:
            raise RuntimeError("Android source-part case shape changed")
        parts, delivered, accepted = expectations[item["id"]]
        if item["sourceParts"] != parts or item["deliveredFrames"] != delivered or \
                item["terminal"] != ("review_cancelled" if accepted else "resource_limit_rejected") or \
                re.fullmatch(r"[0-9a-f]{64}", item["ownerHandle"]) is None or \
                item["freshOwner"] is not True or item["nativeResponsesValidated"] is not True or \
                item["uiObserved"] is not True or \
                item["resourceLimitError"] is not (not accepted) or \
                item["resourceLimitCopy"] is not (not accepted) or \
                item["reviewMatchedExpected"] is not accepted or \
                item["roundReviewHeaderValidated"] is not accepted:
            raise RuntimeError(f"Android source-part terminal changed for {item['id']}")
        if item["cameraStarts"] != 1 or item["cameraStops"] != 1 or \
                item["reviewProtectedReads"] != 0 or \
                type(item["reviewNativeCalls"]) is not int or \
                item["reviewNativeCalls"] != int(accepted) or item["legacySpendReviewCalls"] != 0:
            raise RuntimeError(f"Android source-part native path changed for {item['id']}")
        for field in (
            "requestOwnersAfter", "cameraOwnersAfter", "signProtectedReads", "finishCalls",
            "renderCalls",
        ):
            if type(item[field]) is not int or item[field] != 0:
                raise RuntimeError(f"Android source-part cleanup/sign boundary changed for {item['id']}")
        for field in ("responseRetained", "frameRetained", "cleanupFault"):
            if item[field] is not False:
                raise RuntimeError(f"Android source-part state leaked for {item['id']}")
        if item["ownerHandle"] in owner_handles:
            raise RuntimeError("Android source-part lane reused a retired request owner")
        owner_handles.add(item["ownerHandle"])
    reject_sensitive(value)
    return value


def source_identity():
    paths = run([
        "git", "ls-files", "-z", "-c", "-o", "--exclude-standard", "--",
        "app/android", "app/lib", "app/assets", "crates",
        str(CAPTURE.relative_to(ROOT)), str(ACCOUNT_EXPORT.relative_to(ROOT)),
        "fixtures/signing-round-v1/testnet/base-owned-transparent-two-round/account-export.cbor",
        "app/.fvmrc", "Cargo.toml", "Cargo.lock", "rust-toolchain.toml", "app/pubspec.yaml",
        "app/pubspec.lock", "scripts/verify-android-source-parts.py",
        "scripts/read-fixture-network.py", "scripts/build-mobile-native.sh", "scripts/inspect-android-artifact.py",
    ])
    return {
        name: digest((ROOT / name).read_bytes())
        for name in sorted(set(paths.split("\0")) - {""})
    }


def verify_sources(source, head):
    if source_identity() != source or run(["git", "rev-parse", "HEAD"]).strip() != head:
        raise RuntimeError("Source identity changed during the Android source-part run")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serial", required=True, help="task-owned emulator-NNNN serial")
    parser.add_argument("--avd", required=True, help="expected task-owned AVD name")
    parser.add_argument("--output", required=True, help="new run directory directly below artifacts/")
    args = parser.parse_args()
    if re.fullmatch(r"emulator-[0-9]+", args.serial) is None:
        raise RuntimeError("This lane refuses physical devices")
    artifacts = (ROOT / "artifacts").resolve()
    output = Path(args.output)
    if not output.is_absolute():
        output = ROOT / output
    if output.resolve(strict=False).parent != artifacts:
        raise RuntimeError("Output must be a run-specific directory directly below artifacts")
    try:
        output.mkdir()
    except FileExistsError as error:
        raise RuntimeError("Output directory already exists; refusing to overwrite evidence") from error

    inspection = runpy.run_path(str(ROOT / "scripts/inspect-android-artifact.py"))
    sdk, _, aapt, _ = inspection["find_build_tools"]()
    adb = sdk / "platform-tools/adb"
    target = [adb, "-s", args.serial]
    avd = run(target + ["emu", "avd", "name"]).splitlines()
    if not avd or avd[0].strip() != args.avd or \
            run(target + ["shell", "getprop", "ro.kernel.qemu"]).strip() != "1":
        raise RuntimeError("Target is not the explicitly selected emulator")
    if run(target + ["shell", "settings", "get", "global", "airplane_mode_on"]).strip() != "1":
        raise RuntimeError("Prepare this test emulator in airplane mode before running")

    source = source_identity()
    head = run(["git", "rev-parse", "HEAD"]).strip()
    _, captured_files = verify_fixture(CAPTURE)
    with tempfile.TemporaryDirectory(prefix="vault-source-parts-") as temporary:
        reference = Path(temporary) / "fixtures"
        run([
            "cargo", "run", "--locked", "-p", "vault-test-host", "--",
            "source-part-boundary-fixtures", reference,
        ], timeout=180)
        _, reference_files = verify_fixture(reference)
        if reference_files != captured_files:
            raise RuntimeError("Generated source-part fixtures differ from the checked-in capture")
        fixture_manifest_sha256 = digest(reference_files["manifest.json"])
        verify_sources(source, head)
        with (output / "build.log").open("w") as log:
            subprocess.run([
                "./gradlew", "-PvaultNativeE2e=true", "-PvaultSourcePartBoundaryE2e=true",
                "assembleE2e", "assembleE2eAndroidTest",
            ], cwd=ROOT / "app/android", stdout=log, stderr=subprocess.STDOUT,
                check=True, timeout=600)
        if "Built runtime-network native session library for aarch64-linux-android." not in \
                (output / "build.log").read_text(errors="replace"):
            raise RuntimeError("Build log does not prove the runtime-network native input")
        verify_sources(source, head)
        apks = [
            ROOT / "app/build/app/outputs/apk/e2e/app-e2e.apk",
            ROOT / "app/build/app/outputs/apk/androidTest/e2e/app-e2e-androidTest.apk",
        ]
        verify_apk(apks[0], reference_files)

    installed = []
    for apk, expected, filename in zip(
        apks, (PACKAGE, PACKAGE + ".test"), ("installed-app.apk", "installed-test.apk"),
    ):
        badging = run([aapt, "dump", "badging", apk])
        if not re.search(rf"^package: name='{re.escape(expected)}'", badging, re.MULTILINE):
            raise RuntimeError("APK package is outside the isolated test lane")
        apk_sha256 = digest(apk.read_bytes())
        run(target + ["install", "-r", apk])
        paths = run(target + ["shell", "pm", "path", expected]).splitlines()
        if len(paths) != 1 or re.fullmatch(
            r"package:/data/app/[A-Za-z0-9_./=+~\-]+/base\.apk", paths[0]
        ) is None:
            raise RuntimeError("Installed package does not have one bounded base APK")
        remote = paths[0].removeprefix("package:")
        saved = output / filename
        run(target + ["pull", remote, saved])
        if digest(saved.read_bytes()) != apk_sha256:
            raise RuntimeError("Installed APK differs from the selected build")
        installed.append({
            "package": expected, "remotePath": remote,
            "path": str(saved.relative_to(ROOT)), "sha256": apk_sha256,
        })
    run(target + ["shell", "pm", "grant", PACKAGE, "android.permission.CAMERA"])
    raw = run(target + [
        "shell", "am", "instrument", "-r", "-w", "-e", "lane", "source-part-boundary",
        "-e", "fixtureNetwork", "testnet",
        PACKAGE + ".test/com.keplr.vizor.vault.RecoveryInstrumentation",
    ], timeout=240)
    (output / "instrumentation.txt").write_text(raw)
    if not re.search(r"^INSTRUMENTATION_CODE: -1\s*$", raw, re.MULTILINE):
        raise RuntimeError("Android source-part instrumentation failed")
    matches = re.findall(
        r"^INSTRUMENTATION_RESULT: sourcePartBoundaryEvidence=([^\r\n]{1,16384})$",
        raw, re.MULTILINE,
    )
    if len(matches) != 1:
        raise RuntimeError("Missing or ambiguous Android source-part evidence")
    runtime_network_entry = verify_runtime_network_entry(raw, "testnet")
    evidence = verify_evidence(json.loads(matches[0]))
    for item in installed:
        paths = run(target + ["shell", "pm", "path", item["package"]]).splitlines()
        remote_digest = run(target + ["shell", "sha256sum", item["remotePath"]]).split()
        if paths != ["package:" + item["remotePath"]] or not remote_digest or \
                remote_digest[0] != item["sha256"]:
            raise RuntimeError("Installed APK identity changed during the run")
    verify_sources(source, head)
    (output / "evidence.json").write_text(json.dumps(evidence, indent=2) + "\n")
    report = {
        "schema": "vault.android-source-part-boundary-run.v1", "status": "pass",
        "head": head, "sourceHashes": source, "freshBuild": True,
        "emulator": {"serial": args.serial, "avd": args.avd, "airplaneMode": True},
        "apks": installed, "fixtureManifestSha256": fixture_manifest_sha256,
        "requestSha256": REQUEST_SHA256, "reviewOracleSha256": REVIEW_ORACLE_SHA256,
        "fixtureNetwork": "testnet",
        "runtimeNetworkEntry": runtime_network_entry,
        "evidence": str((output / "evidence.json").relative_to(ROOT)),
        "syntheticCustodyOnly": True, "decodedFramesInjected": True,
        "notEstablished": [
            "maximum-byte PCZT or envelope", "phone camera throughput",
            "physical camera capture", "physical secure hardware", "physical device support",
        ],
    }
    (output / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print(f"Android source-part boundary lane passed: {output / 'report.json'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        print(f"Android source-part boundary lane failed: {error}", file=sys.stderr)
        sys.exit(1)
