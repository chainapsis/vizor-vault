#!/usr/bin/env python3
"""Verify actual excluded Android byte-boundary rejection and fresh-owner recovery."""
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
SOURCE_REQUEST_SHA256 = "fe622714b79c926dd2b80f7e694dd02b5e4b54d6de01bf7a6db61a112249001a"
MANIFEST_SHA256 = "614c8d94098817eb225a5d40c93f06b75d05468d32cdf23a1f87623378af6a7f"
CASE_IDS = ["pczt-at-limit", "pczt-over-limit", "envelope-at-limit", "envelope-over-limit"]
SEQUENCE = ["pczt-at-limit", "pczt-over-limit", "pczt-over-limit-recovery", "envelope-at-limit",
    "envelope-at-limit-recovery", "envelope-over-limit", "envelope-over-limit-recovery"]
FIXTURE_MANIFEST = None


def verify_fixture(root):
    root = Path(root)
    manifest_bytes = read_regular(root / "manifest.json", 16 * 1024)
    if digest(manifest_bytes) != MANIFEST_SHA256:
        raise RuntimeError("Byte-boundary manifest differs from the frozen contract")
    manifest = json.loads(manifest_bytes)
    if [x["id"] for x in manifest["cases"]] != CASE_IDS or \
            manifest["sourceRequestSha256"] != SOURCE_REQUEST_SHA256:
        raise RuntimeError("Byte-boundary source or case order changed")
    files = {"manifest.json": manifest_bytes}
    for spec in manifest["cases"] + [manifest["recovery"]]:
        name = spec["id"]
        for field, limit in [("frames", 288 * 1024), ("payload", 128 * 1024 + 1), ("expectedReview", 32 * 1024)]:
            relative = spec[field]
            if relative is None:
                if field != "expectedReview" or spec[field + "Sha256"] is not None:
                    raise RuntimeError("Unexpected absent fixture field")
                continue
            if relative != name + "/" + {"frames":"frames.json", "payload":"payload.pb", "expectedReview":"expected-review.json"}[field]:
                raise RuntimeError("Byte-boundary fixture path changed")
            payload = read_regular(root / relative, limit)
            if digest(payload) != spec[field + "Sha256"]:
                raise RuntimeError("Byte-boundary fixture digest changed")
            files[relative] = payload
        carrier = json.loads(files[spec["frames"]])
        frames = carrier["frames"]
        if carrier["schema"] != "seal.byte-boundary-carrier.v1" or carrier["id"] != name or carrier["syntheticOnly"] is not True:
            raise RuntimeError("Byte-boundary carrier shape changed")
        if not 1 <= len(frames) <= 256 or spec["deliveredAttempts"] != (1 if name == "envelope-over-limit" else len(frames)):
            raise RuntimeError("Byte-boundary carrier count changed")
        if (any(not isinstance(f, list) or not 1 <= len(f) <= 1568 or any(
                type(b) is not int or not 0 <= b <= 255 for b in f) for f in frames)
                or len(set(map(bytes, frames))) != len(frames)):
            raise RuntimeError("Byte-boundary text bound changed")
        if len(frames) != carrier["sourceParts"] or len(frames) != spec["sourceParts"]:
            raise RuntimeError("Byte-boundary source count changed")
        if sum(map(len,frames)) != spec["cumulativeFrameBytes"] or sum(map(len,frames)) > 512 * 1024:
            raise RuntimeError("Byte-boundary cumulative bytes changed")
        accepted = 0 if name == "envelope-over-limit" else len(frames) if spec["expectedPacketCategory"] == "review" else len(frames) - 1
        if spec["acceptedAttempts"] != accepted or spec["acceptedCumulativeCost"] != sum(2 * len(f) + 3 for f in frames[:accepted]):
            raise RuntimeError("Byte-boundary accepted counters changed")
    actual = {str(p.relative_to(root)) for p in root.rglob("*") if p.is_file()}
    if actual != set(files) or any(p.is_symlink() for p in root.rglob("*")):
        raise RuntimeError("Byte-boundary fixture inventory changed")
    return manifest, files


def verify_apk(apk, reference_files):
    prefix = "assets/byte-boundaries/"
    with zipfile.ZipFile(apk) as archive:
        entries = {e.filename: e for e in archive.infolist() if e.filename.startswith(prefix) and not e.is_dir()}
        if set(entries) != {prefix + name for name in reference_files}:
            raise RuntimeError("Installed byte-boundary fixture inventory changed")
        for name, data in reference_files.items():
            if entries[prefix + name].file_size != len(data) or archive.read(entries[prefix + name]) != data:
                raise RuntimeError("Installed byte-boundary fixture content changed")


def equal(actual, expected):
    if type(actual) is not type(expected) or actual != expected:
        raise RuntimeError("Byte-boundary evidence field does not match its exact expected value")


def verify_evidence(value, manifest=None):
    manifest = manifest or FIXTURE_MANIFEST
    if not isinstance(value,dict) or set(value) != {"schema", "syntheticCustodyOnly", "decodedFramesInjected",
        "sourceRequestSha256", "fixtureManifestSha256", "cases"}:
        raise RuntimeError("Byte-boundary evidence shape changed")
    for key,wanted in {"schema":"vault.android-byte-boundaries.v1", "syntheticCustodyOnly":True,
        "decodedFramesInjected":True,"sourceRequestSha256":SOURCE_REQUEST_SHA256,
        "fixtureManifestSha256":MANIFEST_SHA256}.items():
        equal(value[key],wanted)
    if not isinstance(value["cases"],list) or len(value["cases"]) != len(SEQUENCE):
        raise RuntimeError("Byte-boundary coverage is incomplete")
    by_id = {x["id"]:x for x in manifest["cases"]}
    seen = set()
    fields = {"id", "ownerHandle", "nativeResponses", "acceptedAttempts", "acceptedCumulativeCost", "nativeTerminal",
        "nativeResponsesValidated", "runtime", "errorCopyObserved", "reviewMatchedExpected", "expectedReviewSha256", "authenticationEvents"}
    runtime_fields = {"requestOwnersAfter", "cameraOwnersAfter", "reviewProtectedReads", "signProtectedReads",
        "finishCalls", "renderCalls", "cameraStarts", "cameraStops", "deliveredFrames", "reviewNativeCalls",
        "responseRetained", "frameRetained", "cleanupFault"}
    for index,item in enumerate(value["cases"]):
        if not isinstance(item,dict) or set(item) != fields:
            raise RuntimeError("Byte-boundary case evidence shape changed")
        name = SEQUENCE[index]
        spec = manifest["recovery"] if name.endswith("-recovery") else by_id[name]
        reviews = spec["expectedPacketCategory"] == "review"
        equal(item["id"],name)
        owner = item["ownerHandle"]
        if not isinstance(owner,str) or re.fullmatch(r"[0-9a-f]{64}",owner) is None or owner in seen:
            raise RuntimeError("Byte-boundary owner is missing or reused")
        seen.add(owner)
        for key,wanted in {"nativeResponses":spec["deliveredAttempts"],"acceptedAttempts":spec["acceptedAttempts"],
            "acceptedCumulativeCost":spec["acceptedCumulativeCost"],"nativeTerminal":"native" if spec["expectedTerminal"] == "invalid_input" else spec["expectedTerminal"],
            "nativeResponsesValidated":True,"errorCopyObserved":not reviews,"reviewMatchedExpected":reviews,
            "expectedReviewSha256":spec["expectedReviewSha256"],"authenticationEvents":0}.items(): equal(item[key],wanted)
        runtime = item["runtime"]
        if not isinstance(runtime,dict) or set(runtime) != runtime_fields:
            raise RuntimeError("Byte-boundary runtime evidence shape changed")
        expected = {k:0 for k in runtime_fields}
        expected.update(cameraStarts=1,cameraStops=1,deliveredFrames=spec["deliveredAttempts"],
            reviewProtectedReads=0,reviewNativeCalls=1 if reviews else 0,
            responseRetained=False,frameRetained=False,cleanupFault=False)
        for key,wanted in expected.items(): equal(runtime[key],wanted)
    return value


def source_identity():
    source = COMMON["source_identity"]()
    for name in ["scripts/verify-android-byte-boundaries.py", "scripts/test-verify-android-byte-boundaries.py"]:
        source[name] = digest((ROOT / name).read_bytes())
    return dict(sorted(source.items()))


def verify_sources(source, head):
    if source_identity() != source or run(["git", "rev-parse", "HEAD"]).strip() != head:
        raise RuntimeError("Byte-boundary source changed during application verification")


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
    with tempfile.TemporaryDirectory(prefix="vault-byte-boundaries-") as temporary:
        reference = Path(temporary) / "fixtures"
        run([
            "cargo", "run", "--locked", "-p", "vizor-vault-test-host", "--",
            "byte-boundary-fixtures", reference,
        ], timeout=180)
        manifest, reference_files = verify_fixture(reference)
        fixture_manifest_sha256 = digest(reference_files["manifest.json"])
        global FIXTURE_MANIFEST
        FIXTURE_MANIFEST = manifest
        verify_sources(source, head)
        with (output / "build.log").open("w") as log:
            subprocess.run([
                "./gradlew", "-PvaultNativeE2e=true", "-PvaultByteBoundaryE2e=true",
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
        "shell", "am", "instrument", "-r", "-w", "-e", "lane", "byte-boundaries",
        "-e", "fixtureNetwork", "testnet",
        PACKAGE + ".test/com.keplr.vizor.vault.RecoveryInstrumentation",
    ], timeout=240)
    (output / "instrumentation.txt").write_text(raw)
    if not re.search(r"^INSTRUMENTATION_CODE: -1\s*$", raw, re.MULTILINE):
        raise RuntimeError("Android byte-boundary instrumentation failed")
    matches = re.findall(
        r"^INSTRUMENTATION_RESULT: byteBoundaryEvidence=([^\r\n]{1,16384})$",
        raw, re.MULTILINE,
    )
    if len(matches) != 1:
        raise RuntimeError("Missing or ambiguous Android byte-boundary evidence")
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
        "schema": "vault.android-byte-boundary-run.v1", "status": "pass",
        "head": head, "sourceHashes": source, "freshBuild": True,
        "emulator": {"serial": args.serial, "avd": args.avd, "airplaneMode": True},
        "apks": installed, "fixtureManifestSha256": fixture_manifest_sha256,
        "sourceRequestSha256": SOURCE_REQUEST_SHA256,
        "expectedBoundaryReviewSha256": manifest["cases"][0]["expectedReviewSha256"],
        "fixtureNetwork": "testnet",
        "runtimeNetworkEntry": runtime_network_entry,
        "evidence": str((output / "evidence.json").relative_to(ROOT)),
        "syntheticCustodyOnly": True, "decodedFramesInjected": True,
        "notEstablished": [
            "unchanged producer request at the PCZT byte ceiling",
            "valid transaction at the raw envelope ceiling", "phone camera throughput",
            "physical camera capture", "physical secure hardware", "physical device support",
        ],
    }
    (output / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print(f"Android byte-boundary lane passed: {output / 'report.json'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        print(f"Android byte-boundary lane failed: {error}", file=sys.stderr)
        sys.exit(1)
