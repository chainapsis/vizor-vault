#!/usr/bin/env python3
"""Verify passcode-only cold entry and background lifetime on iOS Simulator."""
import argparse
import base64
import hashlib
import json
import math
from pathlib import Path
import plistlib
import runpy
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.keplr.vizor.vault.e2e"
TESTNET_FIXTURE_NETWORK = "testnet"
REQUIRED_TEST = "AppFlowUITests/testColdLaunchViewingLifetime()"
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
    for directory in (
        "app/ios/Runner", "app/ios/AppE2E", "app/ios/RunnerAppUITests",
        "app/ios/RunnerTests", "app/lib", "crates"
    ):
        files += [path for path in (ROOT / directory).rglob("*") if path.is_file()]
    files += [
        ROOT / ".fvmrc", ROOT / "Cargo.toml", ROOT / "Cargo.lock",
        ROOT / "app/pubspec.yaml", ROOT / "app/pubspec.lock",
        ROOT / "app/ios/Runner.xcodeproj/project.pbxproj",
        ROOT / "app/ios/Runner.xcodeproj/xcshareddata/xcschemes/RunnerAppE2E.xcscheme",
        ROOT / "scripts/prepare-ios-app-e2e.py",
        ROOT / "scripts/verify-ios-cold-entry-e2e.py",
        ROOT / "scripts/test-verify-ios-cold-entry-e2e.py",
        ROOT / "scripts/read-fixture-network.py",
    ]
    return {
        str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
        for path in sorted(set(files))
    }


def build_command(simulator, build):
    return [
        "xcodebuild", "-workspace", "app/ios/Runner.xcworkspace", "-scheme", "RunnerAppE2E",
        "-configuration", "Debug", "-sdk", "iphonesimulator",
        "-destination", f"platform=iOS Simulator,id={simulator}",
        "-derivedDataPath", str(build), "CODE_SIGNING_ALLOWED=NO",
        "VAULT_APP_TEST_CONDITIONS=VAULT_APP_E2E", "VAULT_APP_BUNDLE_IDENTIFIER=" + PACKAGE,
        f"VAULT_E2E_FIXTURE_NETWORK={TESTNET_FIXTURE_NETWORK}", "-parallel-testing-enabled", "NO",
    ]


def verify_build_command(command):
    definitions = [
        str(part).removeprefix("VAULT_E2E_FIXTURE_NETWORK=")
        for part in command if str(part).startswith("VAULT_E2E_FIXTURE_NETWORK=")
    ]
    if definitions != [TESTNET_FIXTURE_NETWORK]:
        raise RuntimeError("Cold-entry lane requires one exact Testnet public-fixture input")
    parser = runpy.run_path(str(ROOT / "scripts/read-fixture-network.py"))["fixture_network"]
    if parser(definitions[0], require_explicit=True) != "testnet":
        raise RuntimeError("Cold-entry lane did not select Testnet fixture data")
    return hashlib.sha256(definitions[0].encode()).hexdigest()


def verify_test_result(summary, tests, simulator):
    expected = {"failedTests": 0, "passedTests": 1, "skippedTests": 0, "expectedFailures": 0}
    if summary.get("result") != "Passed" or summary.get("totalTestCount") != 1:
        raise RuntimeError("The cold-entry UI test did not pass exactly once")
    configurations = summary.get("devicesAndConfigurations", [])
    if len(configurations) != 1:
        raise RuntimeError("Expected one app test device configuration")
    for record in (summary, configurations[0]):
        if any(type(record.get(key)) is not int or record[key] != value for key, value in expected.items()):
            raise RuntimeError("The cold-entry test has failed, missing or skipped results")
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
        raise RuntimeError("The required cold-entry test was not the passing test")


def verify_native_evidence(evidence):
    if set(evidence) != {"schema", "syntheticCustodyOnly", "events"} or \
            evidence["schema"] != "vault.ios-presentation-preferences-e2e.v1" or \
            evidence["syntheticCustodyOnly"] is not True or not isinstance(evidence["events"], list):
        raise RuntimeError("Invalid cold-entry evidence schema")
    events = evidence["events"]
    if any(not isinstance(event, dict) or event.get("kind") not in
           {"process", "accountName", "custody", "viewing"} for event in events):
        raise RuntimeError("Unknown cold-entry evidence event")
    processes = [event for event in events if event.get("kind") == "process"]
    if processes != [{"kind": "process", "phase": "fresh"},
                     {"kind": "process", "phase": "resume"}]:
        raise RuntimeError("The public fixture was not observed across one exact app restart")
    if any(event.get("kind") == "accountName" and event.get("operation") == "write"
           for event in events):
        raise RuntimeError("The cold-entry lane unexpectedly changed the account name")
    custody = [event for event in events if event.get("kind") == "custody"]
    expected = [
        {"kind": "custody", "action": "cold-pending", "protectedReads": 1,
         "authenticationPresented": 1, "authenticationResolved": 0, "viewingStatus": 4},
        {"kind": "custody", "action": "cold-ready", "protectedReads": 1,
         "authenticationPresented": 1, "authenticationResolved": 1, "viewingStatus": 0},
        {"kind": "custody", "action": "resume-ready", "protectedReads": 1,
         "authenticationPresented": 1, "authenticationResolved": 1, "viewingStatus": 0},
    ]
    if custody != expected:
        raise RuntimeError(f"Unexpected cold-entry custody lifetime: {custody}")
    resume_index = events.index(processes[1])
    if any(events.index(event) <= resume_index for event in custody):
        raise RuntimeError("Cold-entry evidence ran before the persisted fixture process")
    for event in custody:
        for key in ("protectedReads", "authenticationPresented", "authenticationResolved",
                    "viewingStatus"):
            if type(event[key]) is not int:
                raise RuntimeError("Cold-entry counters must be strict integers")
    viewing = [event for event in events if event.get("kind") == "viewing"]
    if viewing != [
        {"kind": "viewing", "action": "begin", "status": 0},
        {"kind": "viewing", "action": "prepare", "status": 0},
        {"kind": "viewing", "action": "commit", "status": 0},
    ]:
        raise RuntimeError(f"Unexpected viewing-install lifecycle: {viewing}")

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

    output = ROOT / "artifacts/ios-cold-entry-e2e"
    output.mkdir(parents=True, exist_ok=True)
    (output / "report.json").unlink(missing_ok=True)
    current = Path(tempfile.mkdtemp(prefix="run-", dir=output))
    build = output / "build"
    head = run(["git", "rev-parse", "HEAD"])
    source = source_identity()
    command = build_command(args.simulator, build)
    network_input_sha256 = verify_build_command(command)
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
    result = current / "ColdEntry.xcresult"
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
        raise RuntimeError("Missing or oversized cold-entry evidence")
    evidence = json.loads(evidence_file.read_text())
    verify_native_evidence(evidence)
    shutil.copyfile(evidence_file, current / "native-evidence.json")
    if (current_data / "Documents/vault-app-e2e-signed-response.cbor").exists():
        raise RuntimeError("Cold-entry lane unexpectedly produced a signing response")
    source_packet = current / "source-packet"
    packet_files = [
        "app/ios/AppE2E/IOSAppE2E.swift", "app/ios/Runner/VaultStore.swift",
        "app/ios/RunnerTests/VaultTests.swift", "app/ios/RunnerAppUITests/AppFlowUITests.swift",
        "scripts/verify-ios-cold-entry-e2e.py", "scripts/test-verify-ios-cold-entry-e2e.py",
        "scripts/read-fixture-network.py",
    ]
    for relative in packet_files:
        destination = source_packet / relative
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / relative, destination)
    packet_manifest = {relative: source[relative] for relative in packet_files}
    (source_packet / "manifest.json").write_text(json.dumps(packet_manifest, indent=2) + "\n")
    report = {
        "schema": "vault.ios-cold-entry-e2e.report.v1",
        "status": "pass", "simulator": args.simulator, "head": head,
        "network": "testnet", "networkInputSha256": network_input_sha256,
        "sourceHashes": source,
        "sourcePacket": str(source_packet.relative_to(ROOT)),
        "xcresult": str(result.relative_to(ROOT)),
        "nativeEvidence": str((current / "native-evidence.json").relative_to(ROOT)),
        "verified": [
            "an existing synthetic protected record causes one cold-entry protected read and one synthetic authentication",
            "successful cold entry publishes the process viewing context before Home",
            "Home background and reactivation preserve Ready without another protected read or authentication",
        ],
        "syntheticCustodyOnly": True,
        "notEstablished": [
            "real LocalAuthentication or system Keychain custody",
            "physical-device passcode prompt behavior", "physical-device process lifetime",
        ],
    }
    (output / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print("iOS cold-entry viewing lifetime flow passed on Simulator.")
    print(f"Evidence: {output / 'report.json'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        print(f"iOS cold-entry flow failed: {error}", file=sys.stderr)
        sys.exit(1)
