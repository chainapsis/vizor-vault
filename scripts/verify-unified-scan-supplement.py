#!/usr/bin/env python3
"""Execute the bounded F1 address/unknown supplement using the exact-current-source UI build."""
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
TITLES = ["Receive address verified", "This is a change address", "Not from Account 0"]
IOS_LEAF = "testUnifiedScanAddressOwnershipAndUnknownCancellation"


def require(condition: bool, message: str) -> None:
    if not condition:
        raise RuntimeError(message)


def validate_manifest_receipt(receipt: dict, manifest_path: Path, identity: dict) -> None:
    _, definitions = GATE["load_manifest"](manifest_path)
    # load_manifest returns contents, not a digest. Use exact on-disk bytes.
    manifest_sha = GATE["digest"](manifest_path)
    case_id = receipt.get("caseId")
    require(case_id in definitions, "unknown central receipt case")
    GATE["validate_receipt"](receipt, definitions[case_id], manifest_sha, identity)


def current_authority(gate_root: Path, identity: dict) -> dict:
    require(identity.get("dirty") is False, "supplement requires exact clean current source")
    manifest_path = ROOT / "scripts/signing-ui-cases.json"
    _, definitions = GATE["load_manifest"](manifest_path)
    receipt_hashes = {}
    for case_id in sorted(definitions):
        path = gate_root / "receipts" / (case_id + ".json")
        receipt = IOS["strict_json"](path, 4 * 1024 * 1024)
        validate_manifest_receipt(receipt, manifest_path, identity)
        receipt_hashes[case_id] = IOS["digest"](path)
    return {"buildSource": identity, "runnerSource": identity,
            "manifestSha256": GATE["digest"](manifest_path), "receiptSha256": receipt_hashes}


def zero(value: object, fields: list[str]) -> None:
    require(isinstance(value, dict) and all(value.get(k) is False for k in fields),
            "a native selected or unified owner remains")


def validate_android(value: dict) -> None:
    fields = {
        "schema", "provenance", "cameraXCoverage", "addressCameraXCoverage",
        "cases", "syntheticLogicalHandoffs", "unknownCancelled",
        "settingsAndNetworkEnabled", "additionalProtectedReads", "finalNative",
    }
    require(isinstance(value, dict) and set(value) == fields
            and value["schema"] == "vizor.android-unified-scan-supplement.v2"
            and value["provenance"] == "synthetic-logical-capture"
            and value["cameraXCoverage"] == "none"
            and value["addressCameraXCoverage"] is False, "wrong Android evidence")
    cases = value.get("cases")
    require(isinstance(cases, list) and len(cases) == 3, "missing address cases")
    handoffs = value.get("syntheticLogicalHandoffs")
    require(isinstance(handoffs, list) and len(handoffs) == 4, "missing neutral input observations")
    for index, row in enumerate(handoffs[:3]):
        ANDROID["validate_synthetic_address_handoff"](row)
        item, name, title = cases[index], CASES[index], TITLES[index]
        require(isinstance(item, dict) and set(item) == {"case", "visibleTitle", "native"}
                and item["case"] == name and item["visibleTitle"] == title, "wrong address UI result")
        native = item["native"]
        require(isinstance(native, dict)
                and set(native) == {"ownerPresent", "passivePresent", "addressOwnerPresent", "capture"},
                "address native result shape changed")
        zero(native, ["ownerPresent", "passivePresent", "addressOwnerPresent"])
        ANDROID["validate_synthetic_capture_snapshot"](native["capture"], handoffs[:index + 1])
    ANDROID["validate_synthetic_unknown_handoff"](handoffs[3])
    require(value.get("unknownCancelled") is True and value.get("settingsAndNetworkEnabled") is True,
            "unknown cancellation/Settings did not complete")
    require(type(value.get("additionalProtectedReads")) is int and value["additionalProtectedReads"] == 0,
            "address/unknown supplement read protected custody")
    final = value.get("finalNative")
    require(isinstance(final, dict)
            and set(final) == {"ownerPresent", "passivePresent", "addressOwnerPresent", "capture"},
            "final Android native result shape changed")
    zero(final, ["ownerPresent", "passivePresent", "addressOwnerPresent"])
    ANDROID["validate_synthetic_capture_snapshot"](final["capture"], handoffs)


def validate_ios(value: dict) -> None:
    require(value.get("schema") == "vault.ios-unified-scan-supplement.v2"
            and value.get("syntheticOnly") == IOS["SUPPLEMENT_SYNTHETIC_ONLY"]
            and value.get("cameraAuthorization") == 3,
            "missing real authorized iOS application evidence")
    rows = value.get("unifiedHandoffs")
    require(isinstance(rows, list) and len(rows) == 4, "missing iOS unified observations")
    for row in rows[:3]:
        IOS["validate_ios_address_handoff"](row)
    IOS["validate_ios_unknown_handoff"](rows[3])
    exits = value.get("unifiedExits")
    require(isinstance(exits, list) and len(exits) == 5, "missing address/cancel/Settings native exit witnesses")
    exit_fields = {
        "canonicalOwnerPresent", "addressOwnerPresent", "sharedOwnerPresent",
        "unifiedOwnerPresent", "unifiedPassivePresent", "cameraOwnerPresent",
        "vaultBusy", "additionalProtectedReads",
    }
    for row in exits:
        require(isinstance(row, dict) and set(row) == exit_fields, "iOS native exit shape changed")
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
    authority_binding = current_authority(args.gate_root, identity)
    output = args.output.absolute()
    require(not output.exists() and not output.is_symlink(), "output must be fresh")
    output.mkdir(parents=True, mode=0o700)
    authority = args.gate_root / "adapters" / (args.platform + "-voting-completion")
    gate_receipt = IOS["strict_json"](authority / "adapter-receipt.json", 4 * 1024 * 1024)
    current_central = IOS["strict_json"](
        args.gate_root / "receipts" / (args.platform + "-voting-completion.json"), 4 * 1024 * 1024)
    require(gate_receipt == current_central["adapter"]["receipt"], "current adapter authority changed")
    IOS["atomic_json"](output / "authority.json", authority_binding)
    started = time.time_ns()
    if args.platform == "android":
        resources, resource_sha = ANDROID["load_resources"](
            args.resource_manifest, args.resource_owner, args.serial, args.avd)
        adb, aapt = ANDROID["find_android_tools"]()
        target, device = ANDROID["validate_owned_emulator"](adb, args.serial, args.avd)
        app, test = authority / "installed-app.apk", authority / "installed-test.apk"
        require(ANDROID["digest"](app) == gate_receipt["build"]["appSha256"]
                and ANDROID["digest"](test) == gate_receipt["build"]["testArtifactSha256"], "wrong current APK build")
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
                and built["testArtifactSha256"] == gate_receipt["build"]["testArtifactSha256"], "wrong current iOS build")
        selector = "RunnerAppUITests/AppFlowUITests/" + IOS_LEAF
        effective = output / "selected.xctestrun"
        IOS["inject_manifest"](built["manifest"], effective, selector, secrets.token_hex(32), secrets.token_hex(32))
        xcresult = output / "result.xcresult"
        command = IOS["test_command"](effective, args.destination, selector, xcresult)
        process = IOS["execute"](command, timeout=1800, stdout_path=output / "test.log")
        require(process.returncode == 0, "iOS supplement execution failed")
        require(IOS["tree_digest"](built["app"]) == built["appSha256"]
                and IOS["tree_digest"](built["runner"]) == built["testArtifactSha256"], "current built bundle changed")
        installed_sha = IOS["validate_installed_artifacts"](simulator, built, output / "installed")
        summary = IOS["strict_json_from_command"](["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", xcresult, "--compact"])
        tests = IOS["strict_json_from_command"](["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", xcresult, "--compact"])
        counts = IOS["xcresult_counts"](summary, tests, simulator, IOS_LEAF)
        evidence, evidence_sha = IOS["app_evidence"](simulator, output, started)
        validate_ios(evidence)
        result = {"exactInvocation": selector, "counts": counts, "evidenceSha256": evidence_sha,
                  "installedArtifactsSha256": installed_sha, "nativeExits": evidence["unifiedExits"]}
    require(IOS["source_identity"]() == identity, "source changed during supplement")
    require(current_authority(args.gate_root, identity) == authority_binding, "central authority changed during supplement")
    require(IOS["digest"](args.resource_manifest) == resource_sha, "resource manifest changed")
    IOS["atomic_json"](output / "result.json", {"schema": "vizor.unified-scan-supplement.v1", "source": identity, "authority": authority_binding,
        "platform": args.platform, "startedNs": started, "finishedNs": time.time_ns(), "status": "Passed", **result})
    print(f"PASS: {args.platform} address/unknown unified-scan supplement")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (RuntimeError, OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"FAIL: {error}")
        raise SystemExit(1)
