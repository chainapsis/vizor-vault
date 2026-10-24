#!/usr/bin/env python3
"""Execute the bounded F1 address/unknown supplement using the accepted UI build."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import runpy
import secrets
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
ANDROID = runpy.run_path(str(ROOT / "scripts/signing-ui-android.py"))
IOS = runpy.run_path(str(ROOT / "scripts/signing-ui-ios.py"))
GATE = runpy.run_path(str(ROOT / "scripts/verify-signing-ui-gate.py"))
CASES = ["rotated_external", "internal_change", "other_account"]
TITLES = ["Receive address verified", "This is a change address", "Not from this wallet"]
IOS_LEAF = "testUnifiedScanAddressOwnershipAndUnknownCancellation"


def require(condition: bool, message: str) -> None:
    if not condition:
        raise RuntimeError(message)


def zero(value: object, fields: list[str]) -> None:
    require(isinstance(value, dict) and all(value.get(k) is False for k in fields),
            "a native selected or unified owner remains")


def validate_android(value: dict) -> None:
    require(value.get("schema") == "vizor.android-unified-scan-supplement.v1", "wrong Android evidence")
    cases = value.get("cases")
    require(isinstance(cases, list) and len(cases) == 3, "missing address cases")
    for item, name, title in zip(cases, CASES, TITLES):
        require(item.get("case") == name and item.get("visibleTitle") == title, "wrong address UI result")
        zero(item.get("native"), ["ownerPresent", "passivePresent", "addressOwnerPresent"])
    require(value.get("unknownCancelled") is True and value.get("settingsAndNetworkEnabled") is True,
            "unknown cancellation/Settings did not complete")
    require(type(value.get("additionalProtectedReads")) is int and value["additionalProtectedReads"] == 0,
            "address/unknown supplement read protected custody")
    zero(value.get("finalNative"), ["ownerPresent", "passivePresent", "addressOwnerPresent"])
    handoffs = value.get("handoffs")
    require(isinstance(handoffs, list) and len(handoffs) == 4, "missing neutral input observations")
    for index, row in enumerate(handoffs):
        require(row.get("cameraAuthorized") is True and type(row.get("neutralFragments")) is int
                and row["neutralFragments"] == 1 and type(row.get("closedCount")) is int and row["closedCount"] == 1 and row.get("stopEvidence") == "CLOSED", "no native CLOSED receipt")
        if index < 3:
            require(row.get("hiddenAdoptionObserved") is True and row.get("selection") == "address"
                    and row.get("firstFragmentReinjected") is False, "address bypassed unified adoption")
        else:
            require(row.get("unsupportedObserved") is True and row.get("retiredWithoutSelection") is True,
                    "unknown QR was not observed and retired")


def validate_ios(value: dict) -> None:
    require(value.get("schema") == "seal.ios-app-e2e.v1" and value.get("cameraAuthorization") == 3,
            "missing real authorized iOS application evidence")
    rows = value.get("unifiedHandoffs")
    require(isinstance(rows, list) and len(rows) == 4, "missing iOS unified observations")
    for index, row in enumerate(rows):
        require(row.get("cameraAuthorized") is True and type(row.get("neutralFragments")) is int and row["neutralFragments"] == 1,
                "neutral input was not authorized")
        if index < 3:
            require(row.get("closedCount") == 1 and row.get("stopConfirmed") is True
                    and row.get("stopEvidence") == "CLOSED" and row.get("hiddenAdoptionObserved") is True
                    and row.get("selectedAckObserved") is True and row.get("selection") == "address"
                    and row.get("firstFragmentReinjected") is False, "missing CLOSED/hidden/address selection")
        else:
            require(row.get("unsupportedObserved") is True, "unknown QR never reached native classifier")
    exits = value.get("unifiedExits")
    require(isinstance(exits, list) and len(exits) == 5, "missing address/cancel/Settings native exit witnesses")
    for row in exits:
        zero(row, ["canonicalOwnerPresent", "addressOwnerPresent", "sharedOwnerPresent", "unifiedOwnerPresent",
                   "unifiedPassivePresent", "cameraOwnerPresent", "vaultBusy"])
        require(type(row.get("additionalProtectedReads")) is int and row["additionalProtectedReads"] == 0,
                "unexpected protected read")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--platform", choices=["android", "ios"], required=True)
    parser.add_argument("--gate-root", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--resource-manifest", type=Path, required=True)
    parser.add_argument("--resource-owner", required=True)
    parser.add_argument("--serial")
    parser.add_argument("--avd")
    parser.add_argument("--destination")
    args = parser.parse_args()
    require((args.platform == "android" and bool(args.serial) and bool(args.avd) and args.destination is None)
            or (args.platform == "ios" and bool(args.destination) and args.serial is None and args.avd is None),
            "provide only explicit platform-owned resource arguments")
    identity = IOS["source_identity"]()
    require(identity["dirty"] is False, "supplement requires clean source")
    manifest_sha, definitions = GATE["load_manifest"](ROOT / "scripts/signing-ui-cases.json")
    for case_id, definition in definitions.items():
        receipt = IOS["strict_json"](args.gate_root / "receipts" / (case_id + ".json"), 4 * 1024 * 1024)
        GATE["validate_receipt"](receipt, definition, manifest_sha, identity)
    output = args.output.absolute()
    require(not output.exists() and not output.is_symlink(), "output must be fresh")
    output.mkdir(parents=True, mode=0o700)
    authority = args.gate_root / "adapters" / (args.platform + "-voting-completion")
    gate_receipt = IOS["strict_json"](authority / "adapter-receipt.json", 4 * 1024 * 1024)
    started = time.time_ns()
    if args.platform == "android":
        resources, resource_sha = ANDROID["load_resources"](
            args.resource_manifest, args.resource_owner, args.serial, args.avd)
        adb, aapt = ANDROID["find_android_tools"]()
        target, device = ANDROID["validate_owned_emulator"](adb, args.serial, args.avd)
        app, test = authority / "installed-app.apk", authority / "installed-test.apk"
        require(ANDROID["digest"](app) == gate_receipt["build"]["appSha256"]
                and ANDROID["digest"](test) == gate_receipt["build"]["testArtifactSha256"], "wrong accepted APK build")
        _, installed = ANDROID["install_build"](target, aapt, app, test, output)
        require(ANDROID["command"](target + ["shell", "pm", "clear", ANDROID["PACKAGE"]]) == "Success", "E2E clear failed")
        command = target + ["shell", "am", "instrument", "-r", "-w", "-e", "lane", "unified-scan",
                            "-e", "fixtureNetwork", "testnet", ANDROID["TEST_ID"]]
        process = subprocess.run([str(x) for x in command], cwd=ROOT, capture_output=True, text=True, timeout=900)
        raw = process.stdout + "\nSTDERR\n" + process.stderr
        (output / "instrumentation.txt").write_text(raw)
        require(process.returncode == 0 and raw.splitlines().count("INSTRUMENTATION_CODE: -1") == 1,
                "Android supplement execution failed")
        prefix = "INSTRUMENTATION_RESULT: unifiedScanEvidence="
        evidence_lines = [line[len(prefix):] for line in raw.splitlines() if line.startswith(prefix)]
        require(len(evidence_lines) == 1 and len(evidence_lines[0].encode()) <= 96 * 1024, "missing bounded evidence")
        evidence = json.loads(evidence_lines[0]); validate_android(evidence)
        ANDROID["check_installed_unchanged"](target, installed["artifacts"], output)
        result = {"exactInvocation": ANDROID["TEST_ID"], "lane": "unified-scan", "evidence": evidence}
    else:
        simulator, resource_sha = IOS["parse_destination"](args.destination, args.resource_manifest, args.resource_owner)
        built = IOS["resolve_build"](args.gate_root / "derived-data/ios-voting-completion")
        require(built["appSha256"] == gate_receipt["build"]["appSha256"]
                and built["testArtifactSha256"] == gate_receipt["build"]["testArtifactSha256"], "wrong accepted iOS build")
        selector = "RunnerAppUITests/AppFlowUITests/" + IOS_LEAF
        effective = output / "selected.xctestrun"
        IOS["inject_manifest"](built["manifest"], effective, selector, secrets.token_hex(32), secrets.token_hex(32))
        xcresult = output / "result.xcresult"
        command = IOS["test_command"](effective, args.destination, selector, xcresult)
        process = IOS["execute"](command, timeout=1800, stdout_path=output / "test.log")
        require(process.returncode == 0, "iOS supplement execution failed")
        require(IOS["tree_digest"](built["app"]) == built["appSha256"]
                and IOS["tree_digest"](built["runner"]) == built["testArtifactSha256"], "accepted built bundle changed")
        installed_sha = IOS["validate_installed_artifacts"](simulator, built, output / "installed")
        summary = IOS["strict_json_from_command"](["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", xcresult, "--compact"])
        tests = IOS["strict_json_from_command"](["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", xcresult, "--compact"])
        counts = IOS["xcresult_counts"](summary, tests, simulator, IOS_LEAF)
        evidence, evidence_sha = IOS["app_evidence"](simulator, output, started)
        validate_ios(evidence)
        result = {"exactInvocation": selector, "counts": counts, "evidenceSha256": evidence_sha,
                  "installedArtifactsSha256": installed_sha, "nativeExits": evidence["unifiedExits"]}
    require(IOS["source_identity"]() == identity, "source changed during supplement")
    require(IOS["digest"](args.resource_manifest) == resource_sha, "resource manifest changed")
    IOS["atomic_json"](output / "result.json", {"schema": "vizor.unified-scan-supplement.v1", "source": identity,
        "platform": args.platform, "startedNs": started, "finishedNs": time.time_ns(), "status": "Passed", **result})
    print(f"PASS: {args.platform} address/unknown unified-scan supplement")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (RuntimeError, OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"FAIL: {error}")
        raise SystemExit(1)
