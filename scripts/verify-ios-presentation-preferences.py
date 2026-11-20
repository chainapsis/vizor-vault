#!/usr/bin/env python3
"""Verify native-bound account naming and QR presentation lifetime on iOS Simulator."""
import argparse
import hashlib
import json
import math
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.keplr.vizor.vault.e2e"
REQUIRED_TEST = "AppFlowUITests/testAccountNameAndQrPresentationLifetime()"
TEST_SELECTOR = "RunnerAppUITests/" + REQUIRED_TEST.removesuffix("()")


def run(command, timeout=60):
    result = subprocess.run(
        [str(item) for item in command], cwd=ROOT, capture_output=True, text=True, timeout=timeout
    )
    if result.returncode:
        raise RuntimeError(f"{Path(str(command[0])).name} failed with exit {result.returncode}")
    return result.stdout.strip()


def bundle_identity(bundle):
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    if info["CFBundleIdentifier"] != PACKAGE:
        raise RuntimeError("Refusing an app outside the isolated bundle identity")
    if any(path.is_symlink() for path in bundle.rglob("*")):
        raise RuntimeError("App evidence cannot follow a bundle symlink")
    return {
        str(path.relative_to(bundle)): hashlib.sha256(path.read_bytes()).hexdigest()
        for path in sorted(bundle.rglob("*")) if path.is_file()
    }


def source_identity():
    files = []
    for directory in ("app/ios/Runner", "app/ios/AppE2E", "app/ios/RunnerAppUITests", "app/lib"):
        files += [path for path in (ROOT / directory).rglob("*") if path.is_file()]
    files += [
        ROOT / ".fvmrc", ROOT / "Cargo.toml", ROOT / "Cargo.lock",
        ROOT / "app/pubspec.yaml", ROOT / "app/pubspec.lock",
        ROOT / "app/ios/Runner.xcodeproj/project.pbxproj",
        ROOT / "app/ios/Runner.xcodeproj/xcshareddata/xcschemes/RunnerAppE2E.xcscheme",
        ROOT / "scripts/prepare-ios-app-e2e.py",
        ROOT / "scripts/verify-ios-presentation-preferences.py",
    ]
    return {
        str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
        for path in sorted(set(files))
    }


def verify_test_result(summary, tests, simulator):
    expected = {"failedTests": 0, "passedTests": 1, "skippedTests": 0, "expectedFailures": 0}
    if summary.get("result") != "Passed" or summary.get("totalTestCount") != 1:
        raise RuntimeError("The presentation-preferences UI test did not pass exactly once")
    configurations = summary.get("devicesAndConfigurations", [])
    if len(configurations) != 1:
        raise RuntimeError("Expected one app test device configuration")
    for record in (summary, configurations[0]):
        if any(type(record.get(key)) is not int or record[key] != value for key, value in expected.items()):
            raise RuntimeError("The presentation-preferences test has failed, missing or skipped results")
    devices = tests.get("devices", [])
    if len(devices) != 1:
        raise RuntimeError("Expected one app test device")
    for device in (configurations[0].get("device", {}), devices[0]):
        if device.get("deviceId") != simulator or device.get("platform") != "iOS Simulator":
            raise RuntimeError("App test result does not match the owned Simulator")
    cases = []

    def visit(nodes):
        for node in nodes:
            if node.get("nodeType") == "Test Case":
                cases.append(node)
            visit(node.get("children", []))

    visit(tests.get("testNodes", []))
    if len(cases) != 1 or cases[0].get("nodeIdentifier") != REQUIRED_TEST or cases[0].get("result") != "Passed":
        raise RuntimeError("The required presentation-preferences test was not the passing test")


def verify_native_evidence(evidence):
    if set(evidence) != {"schema", "syntheticCustodyOnly", "events"} or \
            evidence["schema"] != "vault.ios-presentation-preferences-e2e.v1" or \
            evidence["syntheticCustodyOnly"] is not True or not isinstance(evidence["events"], list):
        raise RuntimeError("Invalid presentation-preferences evidence schema")
    events = evidence["events"]
    if any(not isinstance(event, dict) or event.get("kind") not in {"process", "accountName", "qr"}
           for event in events):
        raise RuntimeError("Unknown presentation-preferences evidence event")
    processes = [event for event in events if event.get("kind") == "process"]
    if processes != [{"kind": "process", "phase": "fresh"}, {"kind": "process", "phase": "resume"}]:
        raise RuntimeError("The public fixture was not observed across one exact app restart")
    writes = [event for event in events if event.get("kind") == "accountName" and event.get("operation") == "write"]
    if writes != [{"kind": "accountName", "operation": "write", "value": "Field signer"}]:
        raise RuntimeError("Validation or cancellation reached the native write boundary")
    fresh_index = events.index(processes[0])
    resume_index = events.index(processes[1])
    write_index = events.index(writes[0])
    if not fresh_index < write_index < resume_index:
        raise RuntimeError("Native account-name write did not precede the app restart")
    name_events = [event for event in events if event.get("kind") == "accountName"]
    for event in name_events:
        if set(event) != {"kind", "operation", "value"} or event["operation"] not in {"read", "write"}:
            raise RuntimeError("Invalid native account-name observation")
        if event["operation"] == "read":
            index = events.index(event)
            expected_value = None if index < write_index else "Field signer"
            if event["value"] != expected_value:
                raise RuntimeError("Native account-name read crossed a vault-generation boundary")
    if not any(event.get("kind") == "accountName" and event.get("operation") == "read" and
               event.get("value") is None for event in events[fresh_index + 1:resume_index]):
        raise RuntimeError("Missing initial native default-name read")
    if not any(event.get("kind") == "accountName" and event.get("operation") == "read" and
               event.get("value") == "Field signer" for event in events[resume_index + 1:]):
        raise RuntimeError("Saved native account name was not reloaded after restart")

    qr = [event for event in events if event.get("kind") == "qr"]
    if qr and events.index(qr[0]) <= resume_index:
        raise RuntimeError("QR presentation ran before the persisted-name reload")
    actions = [event.get("action") for event in qr]
    expected_actions = [
        "effectsBegin", "manualBrightness", "effectsEnd",
        "effectsBegin", "effectsEnd", "inactive", "background",
    ]
    if actions != expected_actions:
        raise RuntimeError(f"Unexpected QR presentation lifetime: {actions}")
    expected_idle = [True, True, False, True, False, False, False]
    for index, event in enumerate(qr):
        expected_keys = {
            "kind", "action", "brightness", "idleTimerDisabled", "activationState", "windowVisible",
        }
        if event["action"] == "effectsBegin":
            expected_keys.add("boostBrightnessRequested")
        if set(event) != expected_keys:
            raise RuntimeError("Invalid QR presentation observation")
        brightness = event["brightness"]
        if not isinstance(brightness, (int, float)) or isinstance(brightness, bool) or \
                not math.isfinite(brightness) or not 0 <= brightness <= 1 or \
                event["idleTimerDisabled"] is not expected_idle[index] or \
                type(event["windowVisible"]) is not bool or type(event["activationState"]) is not int:
            raise RuntimeError("UIKit presentation effects were not acquired or restored as expected")
        if event["action"] == "effectsBegin" and event["boostBrightnessRequested"] is not True:
            raise RuntimeError("Account QR did not request the native brightness boost")
        if index < 4 and event["windowVisible"] is not True:
            raise RuntimeError("Foreground QR presentation was not observed in the app window")
    if any(event["activationState"] != 0 for event in qr[:4]):
        raise RuntimeError("Foreground QR presentation did not stay foreground active")
    will_resign_state = qr[4]["activationState"]
    if will_resign_state not in {0, 1} or qr[5]["activationState"] != will_resign_state:
        raise RuntimeError("Unexpected willResignActive scene state around QR release")
    if qr[6]["activationState"] != 2:
        raise RuntimeError("The passed UI test did not produce a background scene observation")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--simulator", required=True)
    args = parser.parse_args()
    ownership = json.loads((ROOT / "artifacts/platform-test-resources.json").read_text())
    if args.simulator != ownership["ios_simulator"]["id"]:
        raise RuntimeError("Simulator does not match this task's owned resource")
    devices = json.loads(run(["xcrun", "simctl", "list", "devices", "available", "--json"]))["devices"]
    matches = [device for values in devices.values() for device in values if device["udid"] == args.simulator]
    if len(matches) != 1:
        raise RuntimeError("Owned Simulator is not available")
    if matches[0]["state"] == "Shutdown":
        run(["xcrun", "simctl", "boot", args.simulator])
    run(["xcrun", "simctl", "bootstatus", args.simulator, "-b"], timeout=180)

    output = ROOT / "artifacts/ios-presentation-preferences-e2e"
    output.mkdir(parents=True, exist_ok=True)
    (output / "report.json").unlink(missing_ok=True)
    current = Path(tempfile.mkdtemp(prefix="run-", dir=output))
    build = output / "build"
    head = run(["git", "rev-parse", "HEAD"])
    source = source_identity()
    command = [
        "xcodebuild", "-workspace", "app/ios/Runner.xcworkspace", "-scheme", "RunnerAppE2E",
        "-configuration", "Debug", "-sdk", "iphonesimulator",
        "-destination", f"platform=iOS Simulator,id={args.simulator}",
        "-derivedDataPath", str(build), "CODE_SIGNING_ALLOWED=NO",
        "VAULT_APP_TEST_CONDITIONS=VAULT_APP_E2E", "VAULT_APP_BUNDLE_IDENTIFIER=" + PACKAGE,
        "-parallel-testing-enabled", "NO",
    ]
    with (current / "build.log").open("w") as log:
        subprocess.run(command + ["build-for-testing"], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT,
                       check=True, timeout=600)
    if source_identity() != source or run(["git", "rev-parse", "HEAD"]) != head:
        raise RuntimeError("Source identity changed during the build")
    test_runs = list((build / "Build/Products").glob("RunnerAppE2E_*.xctestrun"))
    if len(test_runs) != 1:
        raise RuntimeError("Expected one exact app test-run manifest")
    test_run = test_runs[0]
    bundle = build / "Build/Products/Debug-iphonesimulator/Runner.app"
    expected_app = bundle_identity(bundle)
    run(["xcrun", "simctl", "install", args.simulator, bundle])
    installed = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "app"]))
    if bundle_identity(installed) != expected_app:
        raise RuntimeError("Installed app differs from the selected build")
    initial_data_path = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "data"]))
    (initial_data_path / "Documents/vault-ios-presentation-preferences-evidence.json").unlink(missing_ok=True)
    result = current / "PresentationPreferences.xcresult"
    with (current / "test.log").open("w") as log:
        subprocess.run([
            "xcodebuild", "test-without-building", "-xctestrun", str(test_run),
            "-destination", f"platform=iOS Simulator,id={args.simulator}",
            "-parallel-testing-enabled", "NO", "-only-testing:" + TEST_SELECTOR,
            "-collect-test-diagnostics", "never", "-resultBundlePath", str(result),
        ], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=900)
    summary = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result]))
    tests = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", result]))
    verify_test_result(summary, tests, args.simulator)
    current_app = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "app"]))
    if bundle_identity(current_app) != expected_app:
        raise RuntimeError("Installed app identity changed during execution")
    if source_identity() != source or run(["git", "rev-parse", "HEAD"]) != head:
        raise RuntimeError("Source identity changed during the app run")
    current_data = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "data"]))
    evidence_file = current_data / "Documents/vault-ios-presentation-preferences-evidence.json"
    if not evidence_file.is_file() or not 1 <= evidence_file.stat().st_size <= 64 * 1024:
        raise RuntimeError("Missing or oversized presentation-preferences evidence")
    evidence = json.loads(evidence_file.read_text())
    verify_native_evidence(evidence)
    shutil.copyfile(evidence_file, current / "native-evidence.json")
    if (current_data / "Documents/vault-app-e2e-signed-response.cbor").exists():
        raise RuntimeError("Presentation-preferences lane unexpectedly produced a signing response")
    report = {
        "schema": "vault.ios-presentation-preferences-e2e.report.v1",
        "status": "pass", "simulator": args.simulator, "head": head,
        "sourceHashes": source,
        "xcresult": str(result.relative_to(ROOT)),
        "nativeEvidence": str((current / "native-evidence.json").relative_to(ROOT)),
        "verified": [
            "invalid local account name and cancellation do not cross the native write boundary",
            "one native-bound account name survives an app termination and public-fixture reload",
            "account QR requests a brightness boost and actual Simulator UIKit idle timer acquires and releases at the effects boundary",
            "manual Simulator brightness input and the native effects release are observed without inferring brightness setter fidelity",
            "actual Simulator inactive and background lifecycle releases the second QR lease",
        ],
        "syntheticCustodyOnly": True,
        "notEstablished": [
            "actual Simulator screen-brightness change or restoration",
            "physical-device brightness behavior", "physical-device idle timer behavior",
            "real LocalAuthentication or system Keychain custody", "private Vizor integration",
        ],
    }
    (output / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print("iOS account-name and QR presentation lifetime flow passed on Simulator.")
    print(f"Evidence: {output / 'report.json'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        print(f"iOS presentation-preferences flow failed: {error}", file=sys.stderr)
        sys.exit(1)
