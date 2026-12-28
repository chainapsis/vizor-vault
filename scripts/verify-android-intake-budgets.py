#!/usr/bin/env python3
"""Verify actual excluded Android intake-budget rejection and fresh-owner recovery."""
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
COMMON = runpy.run_path(str(ROOT / "scripts/verify-android-source-parts.py"))
run = COMMON["run"]
digest = COMMON["digest"]
read_regular = COMMON["read_regular"]
INTAKE_REQUEST_SHA256 = "fe622714b79c926dd2b80f7e694dd02b5e4b54d6de01bf7a6db61a112249001a"
INTAKE_REVIEW_SHA256 = "2aed0feb1c9fa4b932757f999feb4ffb238359be4b99400e7d50b4ba2b4dc5fe"
MANIFEST_SHA256 = "d5fd737c2a0653bf7e990448439064010cabe8cd433a7cf9640eb477964d01ca"
FAILURES = ["ingest-attempt-limit", "cumulative-byte-limit", "conflicting-shard", "decoded-frame-limit"]
FIXTURE_MANIFEST = None


def verify_fixture(root):
    root = Path(root)
    manifest_bytes = read_regular(root / "manifest.json", 16 * 1024)
    if digest(manifest_bytes) != MANIFEST_SHA256:
        raise RuntimeError("Intake-budget manifest differs from the frozen producer contract")
    manifest = json.loads(manifest_bytes)
    if [x["id"] for x in manifest["failureCases"]] != FAILURES:
        raise RuntimeError("Intake case order changed")
    files = {"manifest.json": manifest_bytes}
    for name, expected in [
        ("request.pb", INTAKE_REQUEST_SHA256),
        ("expected-review.json", INTAKE_REVIEW_SHA256),
    ]:
        files[name] = read_regular(root / name, 32 * 1024)
        if digest(files[name]) != expected:
            raise RuntimeError("Immutable producer request/review changed")
    for spec in manifest["failureCases"] + [manifest["recovery"]]:
        name = spec["frames"]
        payload = read_regular(root / name, 256 * 1024)
        if digest(payload) != spec["framesSha256"]:
            raise RuntimeError("Intake carrier changed")
        carrier = json.loads(payload)
        seeds, schedule = carrier["fragments"], carrier["schedule"]
        if not 1 <= len(seeds) <= 513 or not 1 <= len(schedule) <= 1025:
            raise RuntimeError("Intake carrier allocation bound changed")
        if any(type(i) is not int or not 0 <= i < len(seeds) for i in schedule):
            raise RuntimeError("Intake carrier schedule changed")
        limit = 1569 if spec["id"] == "decoded-frame-limit" else 1568
        if any(not isinstance(f, list) or not 1 <= len(f) <= limit
               or any(type(b) is not int or not 0 <= b <= 255 for b in f) for f in seeds):
            raise RuntimeError("Intake frame bound changed")
        files[name] = payload
    actual = {str(p.relative_to(root)) for p in root.rglob("*") if p.is_file()}
    if actual != set(files) or any(p.is_symlink() for p in root.rglob("*")):
        raise RuntimeError("Intake fixture inventory changed")
    return manifest, files


def verify_apk(apk, reference_files):
    prefix = "assets/intake-budgets/"
    with zipfile.ZipFile(apk) as archive:
        entries = {e.filename: e for e in archive.infolist() if e.filename.startswith(prefix) and not e.is_dir()}
        if set(entries) != {prefix + name for name in reference_files}:
            raise RuntimeError("Installed intake fixture inventory changed")
        for name, data in reference_files.items():
            if entries[prefix + name].file_size != len(data) or archive.read(entries[prefix + name]) != data:
                raise RuntimeError("Installed intake fixture content changed")


def equal(actual, expected):
    if type(actual) is not type(expected) or actual != expected:
        raise RuntimeError("Intake evidence field does not match its exact expected value")


def verify_evidence(value, manifest=None):
    manifest = manifest or FIXTURE_MANIFEST
    if not isinstance(value, dict) or set(value) != {
        "schema", "syntheticCustodyOnly", "decodedFramesInjected", "requestSha256",
        "expectedReviewSha256", "decodedFrameBoundary", "cases",
    }:
        raise RuntimeError("Intake evidence shape changed")
    for k, expected in {"schema":"vault.android-intake-budget.v1", "syntheticCustodyOnly":True,
        "decodedFramesInjected":True, "requestSha256":INTAKE_REQUEST_SHA256,
        "expectedReviewSha256":INTAKE_REVIEW_SHA256,
        "decodedFrameBoundary":"direct-native-jni-length-guard"}.items():
        equal(value[k], expected)
    if not isinstance(value["cases"], list) or len(value["cases"]) != 8:
        raise RuntimeError("Intake case coverage is incomplete")
    seen = set()
    fields = {"id", "ownerHandle", "nativeResponses", "acceptedAttempts", "acceptedCumulativeCost",
        "uniqueBeforeTerminal", "nativeTerminal", "nativeResponsesValidated", "nativeLengthProbe",
        "runtime", "resourceLimitCopyObserved", "reviewMatchedExpected", "authenticationEvents"}
    runtime_fields = {"requestOwnersAfter", "cameraOwnersAfter", "reviewProtectedReads", "signProtectedReads",
        "finishCalls", "renderCalls", "cameraStarts", "cameraStops", "deliveredFrames", "reviewNativeCalls",
        "responseRetained", "frameRetained", "cleanupFault"}
    for index, item in enumerate(value["cases"]):
        if not isinstance(item, dict) or set(item) != fields:
            raise RuntimeError("Intake case evidence shape changed")
        failure = manifest["failureCases"][index // 2]
        recovery = index % 2 == 1
        equal(item["id"], failure["id"] + ("-recovery" if recovery else ""))
        owner = item["ownerHandle"]
        if not isinstance(owner,str) or re.fullmatch(r"[0-9a-f]{64}",owner) is None or owner in seen:
            raise RuntimeError("Intake owner is missing or reused")
        seen.add(owner)
        count = 105 if recovery else failure["deliveredAttempts"]
        accepted = 105 if recovery else failure["acceptedAttempts"]
        for key, expected in {"nativeResponses":count,"acceptedAttempts":accepted,
            "nativeResponsesValidated":True,"nativeTerminal":"preflightComplete" if recovery else "native" if failure["id"]=="conflicting-shard" else "resource_limit",
            "uniqueBeforeTerminal":104 if recovery else failure["uniqueBeforeRejection"],
            "nativeLengthProbe":not recovery and failure["id"]=="decoded-frame-limit",
            "resourceLimitCopyObserved":not recovery and failure["id"]!="conflicting-shard","reviewMatchedExpected":recovery,
            "authenticationEvents":0}.items(): equal(item[key],expected)
        equal(item["acceptedCumulativeCost"], 47_565 if recovery else failure["acceptedCumulativeCost"])
        runtime = item["runtime"]
        if not isinstance(runtime,dict) or set(runtime)!=runtime_fields:
            raise RuntimeError("Intake runtime evidence shape changed")
        expected = {k:0 for k in runtime_fields}
        expected.update(cameraStarts=1,cameraStops=1,deliveredFrames=count,
            reviewProtectedReads=0,reviewNativeCalls=1 if recovery else 0,
            responseRetained=False,frameRetained=False,cleanupFault=False)
        for key, wanted in expected.items(): equal(runtime[key],wanted)
    return value


def source_identity():
    source = COMMON["source_identity"]()
    for name in ["scripts/verify-android-intake-budgets.py", "scripts/test-verify-android-intake-budgets.py"]:
        source[name] = digest((ROOT / name).read_bytes())
    return dict(sorted(source.items()))


def verify_sources(source, head):
    if source_identity() != source or run(["git", "rev-parse", "HEAD"]).strip() != head:
        raise RuntimeError("Intake source changed during application verification")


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
    with tempfile.TemporaryDirectory(prefix="vault-intake-budgets-") as temporary:
        reference = Path(temporary) / "fixtures"
        run([
            "cargo", "run", "--locked", "-p", "vizor-vault-test-host", "--",
            "intake-budget-fixtures", reference,
        ], timeout=180)
        manifest, reference_files = verify_fixture(reference)
        fixture_manifest_sha256 = digest(reference_files["manifest.json"])
        global FIXTURE_MANIFEST
        FIXTURE_MANIFEST = manifest
        verify_sources(source, head)
        with (output / "build.log").open("w") as log:
            subprocess.run([
                "./gradlew", "-PvaultNativeE2e=true", "-PvaultIntakeBudgetE2e=true",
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
        "shell", "am", "instrument", "-r", "-w", "-e", "lane", "intake-budgets",
        "-e", "fixtureNetwork", "testnet",
        PACKAGE + ".test/com.keplr.vizor.vault.RecoveryInstrumentation",
    ], timeout=240)
    (output / "instrumentation.txt").write_text(raw)
    if not re.search(r"^INSTRUMENTATION_CODE: -1\s*$", raw, re.MULTILINE):
        raise RuntimeError("Android intake-budget instrumentation failed")
    matches = re.findall(
        r"^INSTRUMENTATION_RESULT: intakeBudgetEvidence=([^\r\n]{1,16384})$",
        raw, re.MULTILINE,
    )
    if len(matches) != 1:
        raise RuntimeError("Missing or ambiguous Android intake-budget evidence")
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
        "schema": "vault.android-intake-budget-run.v1", "status": "pass",
        "head": head, "sourceHashes": source, "freshBuild": True,
        "emulator": {"serial": args.serial, "avd": args.avd, "airplaneMode": True},
        "apks": installed, "fixtureManifestSha256": fixture_manifest_sha256,
        "requestSha256": INTAKE_REQUEST_SHA256,
        "expectedReviewSha256": INTAKE_REVIEW_SHA256,
        "fixtureNetwork": "testnet",
        "runtimeNetworkEntry": runtime_network_entry,
        "evidence": str((output / "evidence.json").relative_to(ROOT)),
        "syntheticCustodyOnly": True, "decodedFramesInjected": True,
        "notEstablished": [
            "normal Android camera guard for the direct-JNI byte probe",
            "maximum-byte PCZT or envelope", "phone camera throughput",
            "physical camera capture", "physical secure hardware", "physical device support",
        ],
    }
    (output / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print(f"Android intake-budget lane passed: {output / 'report.json'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        print(f"Android intake-budget lane failed: {error}", file=sys.stderr)
        sys.exit(1)
