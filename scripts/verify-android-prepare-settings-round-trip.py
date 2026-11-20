#!/usr/bin/env python3
"""Run the empty-store Prepare-to-Settings round trip on an owned emulator."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import runpy
import subprocess


ROOT = Path(__file__).resolve().parents[1]
ANDROID = runpy.run_path(str(ROOT / "scripts/signing-ui-android.py"))
PACKAGE = "com.keplr.vizor.vault.e2e"
RUNNER = PACKAGE + ".test/com.keplr.vizor.vault.RecoveryInstrumentation"
EXPECTED_ACTIONS = {
    "Cellular": ["android.settings.panel.action.INTERNET_CONNECTIVITY",
                 "android.settings.WIRELESS_SETTINGS", "android.settings.SETTINGS"],
    "Bluetooth": ["android.settings.BLUETOOTH_SETTINGS",
                  "android.settings.WIRELESS_SETTINGS", "android.settings.SETTINGS"],
    "Wi-Fi": ["android.settings.panel.action.WIFI", "android.settings.WIFI_SETTINGS",
              "android.settings.WIRELESS_SETTINGS", "android.settings.SETTINGS"],
    "Airplane Mode": ["android.settings.AIRPLANE_MODE_SETTINGS",
                      "android.settings.WIRELESS_SETTINGS", "android.settings.SETTINGS"],
}
EXPECTED_VALUES = {"Cellular": "Off", "Bluetooth": "On", "Wi-Fi": "Off",
                   "Airplane Mode": "Off"}
GLOBAL_KEYS = ("airplane_mode_on", "bluetooth_on", "wifi_on")


def global_state(target: list[object]) -> dict[str, str]:
    return {key: ANDROID["command"](
        target + ["shell", "settings", "get", "global", key]) for key in GLOBAL_KEYS}


def validate_evidence(value: object) -> dict:
    fields = {"schema", "publicEmptyStoreOnly", "physicalDeviceUsed",
              "privateOwnerExemption", "walletAdditionExemption",
              "globalStateRestored", "rows"}
    if not isinstance(value, dict) or set(value) != fields or \
            value["schema"] != "vault.android-prepare-settings-round-trip.v1" or \
            value["publicEmptyStoreOnly"] is not True or \
            value["physicalDeviceUsed"] is not False or \
            value["privateOwnerExemption"] is not False or \
            value["walletAdditionExemption"] is not False or \
            value["globalStateRestored"] is not True:
        raise RuntimeError("Prepare Settings evidence scope is incomplete")
    rows = value["rows"]
    if not isinstance(rows, list) or [row.get("target") for row in rows] != list(EXPECTED_ACTIONS):
        raise RuntimeError("Prepare Settings did not execute all four controls in order")
    row_fields = {"target", "foregroundPackage", "candidateResolutions",
                  "startAttempts", "startedAction", "startedResolvedComponent",
                  "fallbackUsed", "freshValue", "manualChecksPreserved", "inventory",
                  "retirementCoverReleased", "events"}
    for row in rows:
        target_name = row["target"]
        actions = EXPECTED_ACTIONS[target_name]
        if set(row) != row_fields or not isinstance(row["foregroundPackage"], str) or \
                row["freshValue"] != EXPECTED_VALUES[target_name] or \
                row["manualChecksPreserved"] is not True or row["inventory"] != "EMPTY" or \
                row["retirementCoverReleased"] is not True:
            raise RuntimeError(f"Incomplete Prepare return evidence for {target_name}")
        resolutions = row["candidateResolutions"]
        if not isinstance(resolutions, list) or len(resolutions) != len(actions):
            raise RuntimeError(f"Invalid Settings resolution list for {target_name}")
        for resolution, action in zip(resolutions, actions):
            component = resolution.get("resolvedComponent") if isinstance(resolution, dict) else None
            if not isinstance(resolution, dict) or set(resolution) != {"action", "resolvedComponent"} or \
                    resolution["action"] != action or \
                    (component is not None and
                     (not isinstance(component, str) or not component.startswith("com.android.settings/"))):
                raise RuntimeError(f"Unexpected Settings resolution for {target_name}")
        attempts = row["startAttempts"]
        if not isinstance(attempts, list) or not attempts or len(set(attempts)) != len(attempts):
            raise RuntimeError(f"Missing unique Settings start attempts for {target_name}")
        indexes = [actions.index(action) if action in actions else -1 for action in attempts]
        if -1 in indexes or indexes != sorted(indexes) or row["startedAction"] != attempts[-1]:
            raise RuntimeError(f"Settings start attempts are not ordered for {target_name}")
        started_index = actions.index(row["startedAction"])
        resolved = resolutions[started_index]["resolvedComponent"]
        if resolved is None or row["startedResolvedComponent"] != resolved or \
                row["fallbackUsed"] is not (started_index > 0):
            raise RuntimeError(f"Settings target/fallback selection is not exact for {target_name}")
        allowed_foreground_packages = {"com.android.settings"}
        if row["startedAction"] in {
                "android.settings.panel.action.INTERNET_CONNECTIVITY",
                "android.settings.panel.action.WIFI"}:
            allowed_foreground_packages.add("com.android.systemui")
        if row["foregroundPackage"] not in allowed_foreground_packages:
            raise RuntimeError(f"Unexpected Settings foreground package for {target_name}")
        events = row["events"]
        if not isinstance(events, list) or any(not isinstance(event, str) for event in events):
            raise RuntimeError(f"Prepare lifecycle evidence is incomplete for {target_name}")
        if events.count("prepare:visible") != 1 or events.count("retirementCover:released") != 1:
            raise RuntimeError(f"Prepare return observations are not unique for {target_name}")
        lock_results = []
        index = 0
        while index < len(events):
            event = events[index]
            if event == "nativeLock:start":
                if index + 1 >= len(events) or events[index + 1] != "nativeLock:result:true":
                    raise RuntimeError(f"Prepare lifecycle lock was not completed for {target_name}")
                lock_results.append(index + 1)
                index += 2
                continue
            if event.startswith("nativeLock:"):
                raise RuntimeError(f"Unexpected Prepare lifecycle lock event for {target_name}")
            index += 1
        if not lock_results:
            raise RuntimeError(f"Prepare lifecycle lock was not observed for {target_name}")
        last_lock_result = lock_results[-1]
        resume = next((index for index in range(last_lock_result + 1, len(events))
                       if events[index] == "lifecycle:ON_RESUME"), -1)
        prepare = next((index for index in range(resume + 1, len(events))
                        if events[index] == "prepare:visible"), -1) if resume >= 0 else -1
        cover = next((index for index in range(prepare + 1, len(events))
                      if events[index] == "retirementCover:released"), -1) if prepare >= 0 else -1
        paused_before_resume = resume >= 0 and any(
            events[index] == "lifecycle:ON_PAUSE" for index in range(resume)
        )
        if not paused_before_resume or prepare < 0 or cover < 0:
            raise RuntimeError(f"Prepare lifecycle evidence is incomplete for {target_name}")
    return value


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--resource-manifest", type=Path, required=True)
    parser.add_argument("--resource-owner", required=True)
    parser.add_argument("--serial", required=True)
    parser.add_argument("--avd", required=True)
    parser.add_argument("--preflight", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()

    _, resource_sha = ANDROID["load_resources"](
        args.resource_manifest, args.resource_owner, args.serial, args.avd)
    source = ANDROID["source_identity"]()
    if source["dirty"]:
        raise RuntimeError("The kept Prepare Settings lane requires clean committed source")
    preflight = json.loads(args.preflight.read_bytes())
    if not isinstance(preflight, list) or len(preflight) != 2:
        raise RuntimeError("Android compile preflight is incomplete")
    compile_row = preflight[-1]
    if compile_row.get("lane") != "android-native-preflight" or compile_row.get("exit") != 0 or \
            compile_row.get("source") != source["head"] or compile_row.get("tree") != source["tree"] or \
            set(compile_row.get("artifacts", {})) != {"app", "test"}:
        raise RuntimeError("Android compile preflight does not match the clean source")

    adb, aapt = ANDROID["find_android_tools"]()
    target, device = ANDROID["validate_owned_emulator"](adb, args.serial, args.avd)
    args.output.mkdir(parents=True, exist_ok=False)
    selected = {}
    for key in ("app", "test"):
        artifact = compile_row["artifacts"][key]
        path = Path(artifact["path"])
        if ANDROID["digest"](path) != artifact["sha256"]:
            raise RuntimeError(f"Selected {key} APK differs from compile preflight")
        selected[key] = path
    artifacts, installed = ANDROID["install_build"](
        target, aapt, selected["app"], selected["test"], args.output)
    expected_artifacts = {
        "appSha256": compile_row["artifacts"]["app"]["sha256"],
        "testArtifactSha256": compile_row["artifacts"]["test"]["sha256"],
    }
    if artifacts != expected_artifacts:
        raise RuntimeError("Installed APKs differ from compile preflight")

    ANDROID["command"](target + ["shell", "pm", "clear", PACKAGE])
    globals_before = global_state(target)
    invocation = target + ["shell", "am", "instrument", "-r", "-w",
                           "-e", "lane", "prepare-settings-round-trip", RUNNER]
    result = subprocess.run([str(item) for item in invocation], cwd=ROOT,
                            capture_output=True, text=True, timeout=300)
    raw = result.stdout + result.stderr
    (args.output / "instrumentation.log").write_text(raw)
    globals_after = global_state(target)
    codes = re.findall(r"^INSTRUMENTATION_CODE:\s*(-?[0-9]+)\s*$", raw, re.MULTILINE)
    captures = re.findall(
        r"^INSTRUMENTATION_RESULT: prepareSettingsRoundTripEvidence=([^\r\n]+)$", raw,
        re.MULTILINE)
    if result.returncode or codes != ["-1"] or "INSTRUMENTATION_FAILED" in raw or \
            len(captures) != 1 or \
            not 0 < len(captures[0].encode()) <= 128 * 1024:
        raise RuntimeError("Prepare Settings instrumentation did not finish exactly once")
    evidence = validate_evidence(json.loads(captures[0]))
    if globals_after != globals_before:
        raise RuntimeError("Prepare Settings actor changed the owned emulator global state")
    if ANDROID["source_identity"]() != source:
        raise RuntimeError("Source changed during the Prepare Settings lane")
    receipt = {"schema": "vault.android.prepare-settings-round-trip.v1", "status": "PASS",
               "source": source, "resourcesSha256": resource_sha, "device": device,
               "artifacts": artifacts, "installed": installed, "globalStateRestored": True,
               "evidence": evidence, "physicalDevicesUsed": False}
    (args.output / "receipt.json").write_text(json.dumps(receipt, indent=2) + "\n")
    print("PASS: all four empty-store Prepare Settings controls returned with draft and lifecycle intact")


if __name__ == "__main__":
    main()
