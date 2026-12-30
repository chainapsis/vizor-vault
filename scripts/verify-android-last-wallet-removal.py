#!/usr/bin/env python3
"""Run the real-Keystore create/remove/cold-entry regression on an owned AVD."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import runpy
import secrets
import subprocess

ROOT = Path(__file__).resolve().parents[1]
ANDROID = runpy.run_path(str(ROOT / "scripts/signing-ui-android.py"))
PHASES = ("create", "remove", "reopen", "restore", "open-restored",
          "remove-restored", "create-again", "open-created")
RETIREMENT_STAGES = ("set", "confirm", "masked", "revealed", "quiz", "quiz-complete",
                     "restore-entry", "restore-all-entered")
EMPTY_PHASES = {"remove", "reopen", "remove-restored"}
SETUP_PHASES = {"create", "restore", "create-again"}
COLD_PIN_PHASES = {"remove", "open-restored", "remove-restored", "open-created"}
PACKAGE = "com.keplr.vizor.vault.e2e"
RUNNER = PACKAGE + ".test/com.keplr.vizor.vault.MultiWalletInstrumentation"
EMPTY = {"version": 1, "state": "empty", "recoveryEligible": False}
FIELDS = {"phase", "pid", "namespace", "inventory", "viewingStatus",
          "realAndroidKeyStore", "securityLevel", "productHardwarePolicyAccepted",
          "testOnlySoftwareAdmission", "retainedRootProfile", "rootRecordUnchanged",
          "walletProfile", "ordinarySetup", "homeOpened", "coldPINAccepted"}


def validate_metadata(value: dict, phase: str, namespace: str) -> None:
    if set(value) != FIELDS or value.get("phase") != phase or value.get("namespace") != namespace:
        raise ValueError("Unexpected last-removal evidence shape")
    if phase not in PHASES:
        raise ValueError("Unknown journey phase")
    expected = EMPTY if phase in EMPTY_PHASES else {
        "version": 1, "state": "locked", "recoveryEligible": True, "profile": "android-tee"}
    # Strict JSON types: bool is an int subclass in Python.
    if json.dumps(value.get("inventory"), sort_keys=True) != json.dumps(expected, sort_keys=True):
        raise ValueError("Non-canonical inventory")
    if type(value.get("pid")) is not int or value["pid"] <= 0 or \
            type(value.get("viewingStatus")) is not int or \
            value["viewingStatus"] != (14 if phase in EMPTY_PHASES or phase == "reopen" else 0):
        raise ValueError("Unexpected process/viewing state")
    if value.get("realAndroidKeyStore") is not True or \
            type(value.get("securityLevel")) is not int or value["securityLevel"] != 0 or \
            value.get("productHardwarePolicyAccepted") is not False or \
            value.get("testOnlySoftwareAdmission") is not True:
        raise ValueError("Actual Keystore/test-only admission evidence missing")
    if value.get("retainedRootProfile") != "android-tee" or \
            value.get("rootRecordUnchanged") is not True or \
            value.get("walletProfile") != (None if phase in EMPTY_PHASES or phase == "reopen" else "android-tee") or \
            value.get("ordinarySetup") is not (phase in SETUP_PHASES) or \
            value.get("homeOpened") is not (phase != "reopen") or \
            value.get("coldPINAccepted") is not (phase in COLD_PIN_PHASES):
        raise ValueError("Incomplete ordinary setup/cold-open or changed root profile")


def validate_processes(rows: list[dict]) -> None:
    if [row.get("phase") for row in rows] != list(PHASES) or \
            len({row.get("pid") for row in rows}) != len(PHASES):
        raise ValueError("All eight distinct journey processes are required")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--resource-manifest", type=Path, required=True)
    parser.add_argument("--resource-owner", required=True)
    parser.add_argument("--serial", required=True)
    parser.add_argument("--avd", required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--setup-retirement", action="store_true",
                        help="Run cancel and OS background separately for each native setup stage.")
    parser.add_argument("--prebuilt", type=Path)
    args = parser.parse_args()
    lock = runpy.run_path(str(ROOT / "scripts/device_lock.py"))["adapter_lock"]
    with lock("android", args.serial, "removal-android"):
        run(args)


def run(args):
    _, resource_sha = ANDROID["load_resources"](
        args.resource_manifest, args.resource_owner, args.serial, args.avd)
    source = ANDROID["source_identity"]()
    if source["dirty"]:
        raise RuntimeError("The kept lane requires a clean committed source")
    adb, aapt = ANDROID["find_android_tools"]()
    target, device = ANDROID["validate_owned_emulator"](adb, args.serial, args.avd)
    args.output.mkdir(parents=True, exist_ok=False)
    command = [str(ANDROID["gradle_wrapper"]()), "-PvaultNativeE2e=true",
               "-PvaultMultiWalletE2e=true", ":app:assembleE2e", ":app:assembleE2eAndroidTest"]
    if args.prebuilt:
        record, _, _ = ANDROID["load_prebuilt"](args.prebuilt, source)
        if record["command"] != command:
            raise RuntimeError("Last removal requires the multi-wallet instrumentation runner")
    else:
        with (args.output / "build.log").open("xb") as log:
            result = subprocess.run(command, cwd=ROOT / "app/android", stdout=log,
                                    stderr=subprocess.STDOUT, timeout=900)
        if result.returncode:
            raise RuntimeError("Last-removal test build failed")
        ANDROID["command"](["cargo", "build", "--locked", "--offline", "-p", "vizor-vault-test-host",
                            "--bin", ANDROID["VERIFIER"].name], timeout=1800)
        app, test = ANDROID["built_apks"]()
        ANDROID["atomic_json"](args.output / "build-receipt.json", {"source": source, "build": {
            "command": command, "exitCode": 0, "appSha256": ANDROID["digest"](app),
            "testArtifactSha256": ANDROID["digest"](test),
            "verifierSha256": ANDROID["digest"](ANDROID["VERIFIER"])}})
    build = ROOT / "app/build/app/outputs/apk"
    apks, installed = ANDROID["install_build"](
        target, aapt, build / "e2e/app-e2e.apk",
        build / "androidTest/e2e/app-e2e-androidTest.apk", args.output)
    command_output = ANDROID["command"]

    def run_phase(phase, namespace, name, options=()):
        command_output(target + ["shell", "am", "force-stop", PACKAGE])
        invocation = target + ["shell", "am", "instrument", "-r", "-w",
                               "-e", "case", "actual-keystore-last-removal",
                               "-e", "phase", phase, "-e", "namespace", namespace, *options, RUNNER]
        raw = command_output(invocation, timeout=300)
        (args.output / f"{name}.log").write_text(raw)
        if re.findall(r"^INSTRUMENTATION_CODE:\s*(-?\d+)\s*$", raw, re.MULTILINE) != ["-1"] or \
                "INSTRUMENTATION_RESULT: status=PASS" not in raw:
            raise RuntimeError(f"Native setup case {name} failed; first failure preserved")
        reports = re.findall(r"^INSTRUMENTATION_RESULT: report=(.+)$", raw, re.MULTILINE)
        if len(reports) != 1 or re.fullmatch(
                rf"/data/user/0/{re.escape(PACKAGE)}/no_backup/multi-wallet-phase3-\d+/report.json",
                reports[0].strip()) is None:
            raise RuntimeError("Missing bounded last-removal report")
        report_path = reports[0].strip()
        metadata = str(Path(report_path).with_name(f"last-removal-{phase}.json"))
        encoded = command_output(target + ["exec-out", "run-as", PACKAGE, "cat", metadata])
        if not 0 < len(encoded.encode()) <= 16_384:
            raise RuntimeError("Last-removal metadata size is invalid")
        return json.loads(encoded)

    if args.setup_retirement:
        rows = []
        failures = []
        for stage in RETIREMENT_STAGES:
            for event in ("cancel", "background"):
                name = f"{stage}-{event}"
                try:
                    # Each canceled PIN was a real, durable guess. Give each case
                    # its own root and checkpoint so prior cases cannot arm a wait.
                    command_output(target + ["shell", "pm", "clear", PACKAGE])
                    namespace = "h1-" + secrets.token_hex(16)
                    value = run_phase("setup-retirement", namespace, name,
                                      ["-e", "stage", stage, "-e", "retire", event])
                    expected = {
                        "phase": "setup-retirement", "namespace": namespace, "stage": stage,
                        "background": event == "background", "emptyAfterRetirement": True,
                        "privateViewsAbsent": True, "generatedWordsExported": False,
                    }
                    pid = value.get("pid")
                    if type(pid) is not int or pid <= 0 or \
                            json.dumps(value, sort_keys=True) != json.dumps(dict(expected, pid=pid), sort_keys=True):
                        raise RuntimeError(f"Unexpected retirement evidence for {name}")
                    rows.append(value)
                    (args.output / f"{name}.json").write_text(json.dumps(value, indent=2) + "\n")
                except Exception as error:
                    failures.append({"name": name, "error": f"{type(error).__name__}: {error}"})
                    (args.output / f"{name}.failure.json").write_text(
                        json.dumps(failures[-1], indent=2) + "\n")
                    continue
        if ANDROID["source_identity"]() != source:
            raise RuntimeError("Source changed during the setup-retirement matrix")
        receipt = {"schema": "vault.android.actual-keystore.setup-retirement.v1",
                   "status": "FAIL" if failures else "PASS",
                   "source": source, "resourcesSha256": resource_sha, "device": device,
                   "artifacts": apks, "installed": installed, "cases": rows,
                   "failures": failures, "physicalDevicesUsed": False}
        (args.output / "receipt.json").write_text(json.dumps(receipt, indent=2) + "\n")
        if failures:
            raise RuntimeError(
                f"{len(failures)} native setup case(s) failed after running all cases: "
                + ", ".join(item["name"] for item in failures))
        print(f"PASS: {len(rows)} native setup cancellation/background cases")
        return

    command_output(target + ["shell", "pm", "clear", PACKAGE])
    namespace = "h1-" + secrets.token_hex(16)
    rows = []
    for phase in PHASES:
        value = run_phase(phase, namespace, phase)
        validate_metadata(value, phase, namespace)
        rows.append(value)
        (args.output / f"{phase}.json").write_text(json.dumps(value, indent=2) + "\n")
    validate_processes(rows)
    if ANDROID["source_identity"]() != source:
        raise RuntimeError("Source changed during the last-removal lane")
    receipt = {"schema": "vault.android.actual-keystore.last-removal.v2", "status": "PASS",
               "source": source, "resourcesSha256": resource_sha, "device": device,
               "artifacts": apks, "installed": installed, "phases": rows,
               "welcomeAssertedInApp": True, "ordinaryRestoreAndCreateCompleted": True,
               "restoredAndCreatedWalletsColdOpened": True, "retainedRootProfile": "android-tee", "generatedWordsExported": False,
               "hardwareCustodyEstablished": False, "physicalDevicesUsed": False}
    (args.output / "receipt.json").write_text(json.dumps(receipt, indent=2) + "\n")
    print("PASS: actual Keystore remove, cold Welcome, ordinary restore/create and cold PIN-opened Home; test admission only")


if __name__ == "__main__":
    main()
