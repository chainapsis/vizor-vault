#!/usr/bin/env python3
"""Run isolated recovery/account lanes on an explicitly owned emulator."""

import argparse
import base64
import hashlib
import json
from pathlib import Path
import re
import runpy
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.chainapsis.seal.e2e"


def run(command, *, timeout=60, cwd=ROOT):
    result = subprocess.run([str(item) for item in command], cwd=cwd, capture_output=True,
                            text=True, timeout=timeout)
    if result.returncode:
        raise RuntimeError(f"Command failed: {Path(str(command[0])).name} (exit {result.returncode})")
    return result.stdout


def decode_capture_packets(raw, index):
    lines = re.findall(rf"^INSTRUMENTATION_STATUS: accountQr{index}Part=([^\r\n]*)", raw, re.MULTILINE)
    if not 1 <= len(lines) <= 384:
        raise RuntimeError("Missing or oversized public account QR capture")
    encoded = []
    for position, line in enumerate(lines):
        match = re.fullmatch(r"([0-9]{1,3})/([0-9]{1,3}):([A-Za-z0-9+/=]{1,32768})", line)
        if match is None or int(match.group(1)) != position or int(match.group(2)) != len(lines):
            raise RuntimeError("Invalid or incomplete account capture packets")
        encoded.append(match.group(3))
    image = base64.b64decode("".join(encoded), validate=True)
    if not image.startswith(b"\x89PNG\r\n\x1a\n") or len(image) > 8 * 1024 * 1024:
        raise RuntimeError("Account capture is not bounded PNG")
    return image


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serial", required=True, help="task-owned emulator-NNNN serial")
    parser.add_argument("--avd", required=True, help="expected task-owned AVD name")
    parser.add_argument("--skip-build", action="store_true")
    parser.add_argument("--app-flow", action="store_true", help="drive actual Flutter setup and native recovery through app controls")
    args = parser.parse_args()
    if re.fullmatch(r"emulator-[0-9]+", args.serial) is None:
        raise RuntimeError("This lane refuses physical devices")

    inspection = runpy.run_path(str(ROOT / "scripts/inspect-android-artifact.py"))
    sdk, _, aapt, _ = inspection["find_build_tools"]()
    adb = sdk / "platform-tools/adb"
    target = [adb, "-s", args.serial]
    name = run(target + ["emu", "avd", "name"]).splitlines()
    if not name or name[0].strip() != args.avd:
        raise RuntimeError("Emulator AVD does not match the explicitly selected owner")
    if run(target + ["shell", "getprop", "ro.kernel.qemu"]).strip() != "1":
        raise RuntimeError("Target is not an Android emulator")
    if run(target + ["shell", "settings", "get", "global", "airplane_mode_on"]).strip() != "1":
        raise RuntimeError("Prepare this test emulator in airplane mode before running")

    output = ROOT / ("artifacts/android-app-recovery" if args.app_flow else "artifacts/android-recovery")
    output.mkdir(parents=True, exist_ok=True)
    (output / "report.json").unlink(missing_ok=True)
    if not args.skip_build:
        with (output / "build.log").open("w") as log:
            subprocess.run(["./gradlew", "-PsealNativeE2e=true", "assembleE2e", "assembleE2eAndroidTest"],
                           cwd=ROOT / "app/android", stdout=log, stderr=subprocess.STDOUT,
                           check=True, timeout=600)
    apks = [ROOT / "app/build/app/outputs/apk/e2e/app-e2e.apk",
            ROOT / "app/build/app/outputs/apk/androidTest/e2e/app-e2e-androidTest.apk"]
    for apk, expected in zip(apks, (PACKAGE, PACKAGE + ".test")):
        badging = run([aapt, "dump", "badging", apk])
        if not re.search(rf"^package: name='{re.escape(expected)}'", badging, re.MULTILINE):
            raise RuntimeError("APK package is outside the isolated test lane")
        run(target + ["install", "-r", apk])

    raw = run(target + ["shell", "am", "instrument", "-r", "-w", "-e", "lane", "app" if args.app_flow else "component",
                       PACKAGE + ".test/com.chainapsis.seal.RecoveryInstrumentation"], timeout=180)
    (output / "instrumentation.txt").write_text(raw)
    if not re.search(r"^INSTRUMENTATION_CODE: -1\s*$", raw, re.MULTILINE):
        failure = re.search(r"Native recovery component failed:[^\n]+", raw)
        raise RuntimeError(failure.group(0) if failure else "Native recovery instrumentation failed")
    if not re.search(r"^INSTRUMENTATION_RESULT: nativeReviewScanTransfer=true\s*$", raw, re.MULTILINE):
        raise RuntimeError("No successful protected native scan transfer acknowledgement")
    response = re.search(r"^INSTRUMENTATION_RESULT: responseHex=([0-9a-f]{2,262144})\s*$", raw, re.MULTILINE)
    if response is None or len(response.group(1)) % 2:
        raise RuntimeError("No bounded fresh native signing response")
    response_path = output / "response.cbor"
    response_path.write_bytes(bytes.fromhex(response.group(1)))
    for field, filename in (("restorePng", "restore.png"), ("confirmPng", "confirm.png")):
        match = re.search(rf"^INSTRUMENTATION_RESULT: {field}=([A-Za-z0-9+/=]+)\s*$", raw, re.MULTILINE)
        if match is None or len(match.group(1)) > 16 * 1024 * 1024:
            raise RuntimeError("Missing or oversized public-fixture UI capture")
        image = base64.b64decode(match.group(1), validate=True)
        if not image.startswith(b"\x89PNG\r\n\x1a\n"):
            raise RuntimeError("Native capture is not PNG")
        (output / filename).write_bytes(image)
    verification = run(["cargo", "run", "--locked", "-p", "seal-test-host", "--",
                        "verify-vault-response", response_path], timeout=180)
    (output / "verification.json").write_text(verification)
    report = {
        "schema": "seal.android-app-recovery.v1" if args.app_flow else "seal.android-native-recovery-component.v1",
        "status": "pass",
        "emulator": {"serial": args.serial, "avd": args.avd,
                     "sdk": run(target + ["shell", "getprop", "ro.build.version.sdk"]).strip(),
                     "airplaneMode": True},
        "apks": [{"path": str(apk.relative_to(ROOT)),
                  "sha256": hashlib.sha256(apk.read_bytes()).hexdigest()} for apk in apks],
        "verified": ["atomic no-replace publication", "existing and symlink target preservation", "invalid publication rejection", "native draft ownership isolation", "read-only vault header and unsafe file rejection", "native word controls", "modal touch isolation", "confirmed BIP39 restore",
                     "encrypted native vault", "explicit account export", "one-use JNI signing",
                     "protected native scan handle-only adoption and transfer without reset",
                     "stale exact JNI cancellation preserves the replacement scan",
                     "delivered response erasure", "cleanup-fault presentation gate",
                     "independent original-PCZT signature verification"],
        "notEstablished": ["real Keystore or OS authentication", "whole Flutter app E2E",
                           "camera QR exchange", "physical custody or offline distribution",
                           "runtime network isolation or device air gap"],
        "syntheticCustodyOnly": True,
    }
    if args.app_flow:
        if not re.search(r"^INSTRUMENTATION_RESULT: flutterRecoveryFlow=true\s*$", raw, re.MULTILINE):
            raise RuntimeError("No successful actual Flutter recovery flow acknowledgement")
        if not re.search(r"^INSTRUMENTATION_RESULT: flutterAccountFlow=true\s*$", raw, re.MULTILINE):
            raise RuntimeError("No successful actual Flutter account reveal flow acknowledgement")
        qr_output = output / "account-qr"
        run(["cargo", "run", "--locked", "-p", "seal-test-host", "--", "account-qr-fixture", qr_output], timeout=180)
        for index in (1, 2):
            (qr_output / f"frame-{index - 1:03}.png").write_bytes(decode_capture_packets(raw, index))
        run(["swift", ROOT / "scripts/decode-qr-raster.swift", qr_output], timeout=180)
        run(["cargo", "run", "--locked", "-p", "seal-test-host", "--", "verify-account-frames", qr_output / "decoded-frames.json"], timeout=180)
        report["verified"].remove("modal touch isolation")
        report["verified"] += ["Flutter bootstrap and preparation", "Flutter exact-profile launch channel", "native creation cancellation returned to Flutter", "native restoration completion returned to locked Flutter Home", "fresh post-recovery inventory", "explicit viewing-key warning and acknowledgement", "denied account reveal", "actual Android Flutter QR pixels decoded to exact original public account CBOR", "hide releases native display before a second protected reveal"]
        report["notEstablished"] = ["real Keystore or OS authentication", "whole-app signing E2E", "camera QR exchange", "physical custody or offline distribution", "runtime network isolation or device air gap"]
    (output / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print("Android Flutter recovery and account flows passed; synthetic custody only." if args.app_flow else "Android native recovery component passed; synthetic custody only.")
    print(f"Evidence: {output / 'report.json'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        print(f"Android native recovery component failed: {error}", file=sys.stderr)
        sys.exit(1)
