#!/usr/bin/env python3
"""Run and verify the excluded Android current-request intake fault lane."""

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
FIXTURE_NETWORK = "testnet"
CASE_ORDER = [
    "wrong_account_request",
    "wrong_network_request",
    "malformed_input",
    "valid_a_review_cancel",
]
FIXTURE_NAMES = (
    "valid-current-request",
    "wrong-account-request",
    "wrong-network-request",
    "malformed-envelope",
)
TERMINALS = {
    "wrong_account_request": "rejected",
    "wrong_network_request": "invalid_rejected",
    "malformed_input": "malformed_rejected",
    "valid_a_review_cancel": "review_cancelled",
}
CASE_FIELDS = {
    "id", "terminal", "uiObserved", "requestOwnersAfter", "cameraOwnersAfter",
    "reviewProtectedReads", "signProtectedReads", "finishCalls", "renderCalls",
    "responseRetained", "frameRetained", "staleCallbackAccepted",
    "replacementOwnerPreserved", "cleanupFault",
}
FORBIDDEN_KEYS = {
    "payload", "payloadHex", "request", "requestBytes", "response",
    "responseBytes", "frames", "qr", "seed", "mnemonic", "protectedPayload",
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


def source_identity():
    paths = run([
        "git", "ls-files", "-z", "-c", "-o", "--exclude-standard", "--",
        "app/android", "app/lib", "app/assets", "crates", "fixtures/native-vault",
        "fixtures/native-vault-producer", "fixtures/native-vault-producer-proofs",
        ".fvmrc", "Cargo.toml", "Cargo.lock", "rust-toolchain.toml",
        "app/pubspec.yaml", "app/pubspec.lock", "scripts/verify-android-app-faults.py",
        "scripts/read-fixture-network.py", "scripts/build-mobile-native.sh", "scripts/inspect-android-artifact.py",
    ])
    return {
        name: hashlib.sha256((ROOT / name).read_bytes()).hexdigest()
        for name in sorted(set(paths.split("\0")) - {""})
    }


def verify_sources(source, head):
    if source_identity() != source or run(["git", "rev-parse", "HEAD"]).strip() != head:
        raise RuntimeError("Source identity changed during the Android app-fault run")


def _reject_sensitive_fields(value):
    if isinstance(value, dict):
        if set(value) & FORBIDDEN_KEYS:
            raise RuntimeError("App-fault evidence contains a protected or transport field")
        for nested in value.values():
            _reject_sensitive_fields(nested)
    elif isinstance(value, list):
        for nested in value:
            _reject_sensitive_fields(nested)
    elif isinstance(value, str) and ("ur:bytes/" in value.lower() or len(value) > 512):
        raise RuntimeError("App-fault evidence contains an oversized or QR transport string")


def verify_evidence(value):
    if not isinstance(value, dict) or set(value) != {
        "schema", "syntheticCustodyOnly", "fixtureSchema", "callbackKind", "cases",
    }:
        raise RuntimeError("Unexpected Android app-fault evidence shape")
    if value["schema"] != "vault.android-app-faults.v3" or \
            value["fixtureSchema"] != "vizor.app-fault-fixtures.v2" or \
            value["callbackKind"] != "native_camera_frame" or \
            value["syntheticCustodyOnly"] is not True:
        raise RuntimeError("Android app-fault evidence has the wrong contract")
    cases = value["cases"]
    if not isinstance(cases, list) or [case.get("id") for case in cases] != CASE_ORDER:
        raise RuntimeError("Android app-fault cases are missing, duplicated or reordered")
    for case in cases:
        case_id = case["id"]
        if set(case) != CASE_FIELDS or case["terminal"] != TERMINALS[case_id]:
            raise RuntimeError(f"Unexpected evidence fields for {case_id}")
        if case["uiObserved"] is not True or case["replacementOwnerPreserved"] is not True:
            raise RuntimeError(f"Missing visible terminal or fresh-owner control for {case_id}")
        if any(type(case[field]) is not int or case[field] != 0 for field in (
            "requestOwnersAfter", "cameraOwnersAfter", "signProtectedReads",
            "finishCalls", "renderCalls",
        )):
            raise RuntimeError(f"Owner or signing work leaked in {case_id}")
        expected_review_reads = 0
        if type(case["reviewProtectedReads"]) is not int or \
                case["reviewProtectedReads"] != expected_review_reads:
            raise RuntimeError(f"Unexpected protected review reads in {case_id}")
        for field in ("responseRetained", "frameRetained", "staleCallbackAccepted", "cleanupFault"):
            if case[field] is not False:
                raise RuntimeError(f"Unexpected retained state in {case_id}")
    _reject_sensitive_fields(value)
    return value


def verify_fixture_manifest(value):
    if not isinstance(value, dict) or value.get("schema") != "vizor.app-fault-fixtures.v2" or \
            value.get("synthetic") is not True or value.get("publicTestMaterialOnly") is not True:
        raise RuntimeError("Installed APK has the wrong app-fault fixture contract")
    coverage = value.get("coverage")
    cases = coverage.get("signerBoundary") if isinstance(coverage, dict) else None
    if not isinstance(cases, list):
        raise RuntimeError("Installed app-fault fixture manifest has no signer cases")
    selected = {
        "valid-current-request": 10,
        "wrong-account-request": 10,
        "wrong-network-request": 10,
        "malformed-envelope": None,
    }
    by_name = {item.get("name"): item for item in cases if isinstance(item, dict)}
    if not set(selected) <= set(by_name):
        raise RuntimeError("Installed app-fault fixture manifest is incomplete")
    for name, kind in selected.items():
        item = by_name[name]
        if item.get("lane") != "signer" or item.get("messageKind") != kind or \
                item.get("directNativeOnly") is not False or \
                item.get("appQrTransportEligible") is not True:
            raise RuntimeError(f"Installed fixture {name} is outside the app QR boundary")
        expected_admission = (
            "accepted-current-testnet-platform-e2e"
            if name == "valid-current-request" else "rejected"
        )
        if item.get("productAdmission") != expected_admission:
            raise RuntimeError(f"Installed fixture {name} has the wrong product admission")
        for field, upper in (("frameCount", 128), ("maximumFrameBytes", 2048), ("framesJsonBytes", 96 * 1024)):
            if type(item.get(field)) is not int or not 1 <= item[field] <= upper:
                raise RuntimeError(f"Installed fixture {name} exceeds {field}")
    return by_name


def generate_reference_fixtures(output):
    run([
        "cargo", "run", "--locked", "-p", "vault-test-host", "--",
        "app-fault-fixtures", output,
    ], timeout=180)
    manifest = output / "manifest.json"
    if not manifest.is_file():
        raise RuntimeError("Fresh host generation produced no app-fault manifest")
    return output


def verify_apk_fixtures(apk, reference):
    reference_manifest = (reference / "manifest.json").read_bytes()
    with zipfile.ZipFile(apk) as archive:
        manifest_name = "assets/app-faults/manifest.json"
        matches = [entry for entry in archive.infolist() if entry.filename == manifest_name]
        if len(matches) != 1 or not 1 <= matches[0].file_size <= 128 * 1024:
            raise RuntimeError("E2E APK has no bounded unique app-fault manifest")
        manifest_bytes = archive.read(matches[0])
        if manifest_bytes != reference_manifest:
            raise RuntimeError("E2E APK fixture manifest differs from fresh host generation")
        cases = verify_fixture_manifest(json.loads(manifest_bytes))
        packaged = set()
        for name in FIXTURE_NAMES:
            path = f"assets/app-faults/signer/{name}/frames.json"
            entries = [entry for entry in archive.infolist() if entry.filename == path]
            if len(entries) != 1 or entries[0].file_size != cases[name]["framesJsonBytes"]:
                raise RuntimeError(f"E2E APK has the wrong {name} frame asset")
            frame_bytes = archive.read(entries[0])
            reference_frames = reference / "signer" / name / "frames.json"
            if not reference_frames.is_file() or frame_bytes != reference_frames.read_bytes():
                raise RuntimeError(
                    f"E2E APK {name} carrier differs from fresh host generation"
                )
            frame_value = json.loads(frame_bytes)
            frames = frame_value.get("frames") if isinstance(frame_value, dict) else None
            if not isinstance(frames, list) or len(frames) != cases[name]["frameCount"] or \
                    not all(isinstance(frame, str) and 1 <= len(frame) <= 2048 for frame in frames):
                raise RuntimeError(f"E2E APK has malformed {name} frames")
            packaged.add(path)
        unexpected = [
            entry.filename for entry in archive.infolist()
            if entry.filename.startswith("assets/app-faults/") and
            entry.filename not in packaged | {manifest_name}
        ]
        if unexpected:
            raise RuntimeError("E2E APK packages an unapproved app-fault vector")
    return hashlib.sha256(manifest_bytes).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serial", required=True, help="task-owned emulator-NNNN serial")
    parser.add_argument("--avd", required=True, help="expected task-owned AVD name")
    parser.add_argument(
        "--output", required=True,
        help="new run-specific directory directly below artifacts/",
    )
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
    with tempfile.TemporaryDirectory(prefix="vault-app-fault-reference-") as temporary:
        reference = generate_reference_fixtures(Path(temporary) / "fixtures")
        verify_sources(source, head)
        with (output / "build.log").open("w") as log:
            subprocess.run(
                [
                    "./gradlew", "-PvaultNativeE2e=true",
                    "assembleE2e", "assembleE2eAndroidTest",
                ],
                cwd=ROOT / "app/android", stdout=log, stderr=subprocess.STDOUT,
                check=True, timeout=600,
            )
        if "Built runtime-network native session library for aarch64-linux-android." not in \
                (output / "build.log").read_text(errors="replace"):
            raise RuntimeError("Build log does not prove the runtime-network native input")
        verify_sources(source, head)
        apks = [
            ROOT / "app/build/app/outputs/apk/e2e/app-e2e.apk",
            ROOT / "app/build/app/outputs/apk/androidTest/e2e/app-e2e-androidTest.apk",
        ]
        fixture_manifest_sha256 = verify_apk_fixtures(apks[0], reference)
    installed = []
    for apk, expected, filename in zip(
        apks, (PACKAGE, PACKAGE + ".test"), ("installed-app.apk", "installed-test.apk"),
    ):
        badging = run([aapt, "dump", "badging", apk])
        if not re.search(rf"^package: name='{re.escape(expected)}'", badging, re.MULTILINE):
            raise RuntimeError("APK package is outside the isolated test lane")
        digest = hashlib.sha256(apk.read_bytes()).hexdigest()
        run(target + ["install", "-r", apk])
        paths = run(target + ["shell", "pm", "path", expected]).splitlines()
        if len(paths) != 1 or re.fullmatch(
            r"package:/data/app/[A-Za-z0-9_./=+~\-]+/base\.apk", paths[0]
        ) is None:
            raise RuntimeError("Installed package does not have one bounded base APK")
        remote = paths[0].removeprefix("package:")
        evidence = output / filename
        run(target + ["pull", remote, evidence])
        if hashlib.sha256(evidence.read_bytes()).hexdigest() != digest:
            raise RuntimeError("Installed APK differs from the selected build")
        installed.append({
            "package": expected, "remotePath": remote,
            "path": str(evidence.relative_to(ROOT)), "sha256": digest,
        })
    run(target + ["shell", "pm", "grant", PACKAGE, "android.permission.CAMERA"])
    raw = run(target + [
        "shell", "am", "instrument", "-r", "-w", "-e", "lane", "app-faults",
        "-e", "fixtureNetwork", "testnet",
        PACKAGE + ".test/com.keplr.vizor.vault.RecoveryInstrumentation",
    ], timeout=240)
    (output / "instrumentation.txt").write_text(raw)
    if not re.search(r"^INSTRUMENTATION_CODE: -1\s*$", raw, re.MULTILINE):
        raise RuntimeError("Android app-fault instrumentation failed")
    matches = re.findall(
        r"^INSTRUMENTATION_RESULT: appFaultEvidence=([^\r\n]{1,16384})$", raw, re.MULTILINE,
    )
    if len(matches) != 1:
        raise RuntimeError("Missing or ambiguous Android app-fault evidence")
    runtime_network_entry = verify_runtime_network_entry(raw, "testnet")
    evidence = verify_evidence(json.loads(matches[0]))
    for item in installed:
        paths = run(target + ["shell", "pm", "path", item["package"]]).splitlines()
        digest = run(target + ["shell", "sha256sum", item["remotePath"]]).split()
        if paths != ["package:" + item["remotePath"]] or not digest or digest[0] != item["sha256"]:
            raise RuntimeError("Installed APK identity changed during the run")
    verify_sources(source, head)
    (output / "evidence.json").write_text(json.dumps(evidence, indent=2) + "\n")
    report = {
        "schema": "vault.android-app-faults-run.v1",
        "status": "pass",
        "head": head,
        "sourceHashes": source,
        "freshBuild": True,
        "emulator": {"serial": args.serial, "avd": args.avd, "airplaneMode": True},
        "apks": installed,
        "fixtureManifestSha256": fixture_manifest_sha256,
        "fixtureNetwork": FIXTURE_NETWORK,
        "runtimeNetworkEntry": runtime_network_entry,
        "evidence": str((output / "evidence.json").relative_to(ROOT)),
        "syntheticCustodyOnly": True,
        "notEstablished": [
            "physical secure hardware", "physical camera capture",
            "screen-to-camera exchange", "device air gap",
            "protected-read stale callback isolation",
        ],
    }
    (output / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print(f"Android app-fault lane passed: {output / 'report.json'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        print(f"Android app-fault lane failed: {error}", file=sys.stderr)
        sys.exit(1)
