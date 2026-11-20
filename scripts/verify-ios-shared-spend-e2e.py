#!/usr/bin/env python3
"""Verify the isolated iOS app's native-owned shared-spend-v2 flow."""
import argparse
import base64
import hashlib
import json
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
REQUIRED_TEST = "AppFlowUITests/testSharedSpendV2SigningFlow()"
TEST_SELECTOR = "RunnerAppUITests/" + REQUIRED_TEST.removesuffix("()")
HEX_FIELDS = {
    "handle", "requestId", "requestDigest", "accountCommitment",
    "reviewHash", "effectHash", "shieldedSighash",
}


def run(command, timeout=60):
    result = subprocess.run(
        [str(item) for item in command], cwd=ROOT, capture_output=True,
        text=True, timeout=timeout,
    )
    if result.returncode:
        raise RuntimeError(f"{Path(str(command[0])).name} failed with exit {result.returncode}")
    return result.stdout.strip()


def hashes(paths, base):
    files = sorted(path for path in paths if path.is_file())
    return {
        str(path.relative_to(base)): hashlib.sha256(path.read_bytes()).hexdigest()
        for path in files
    }


def source_identity():
    files = []
    for name in ("app/ios/Runner", "app/ios/AppE2E", "app/ios/RunnerAppUITests", "app/lib", "crates"):
        files += list((ROOT / name).rglob("*"))
    files += [
        ROOT / "Cargo.toml", ROOT / "Cargo.lock", ROOT / "app/pubspec.yaml",
        ROOT / "app/pubspec.lock", ROOT / "fixtures/native-vault/request-frames.json",
        ROOT / "crates/vault-mobile/test-fixtures/spend-v2-review.json",
        ROOT / "app/ios/Runner.xcodeproj/project.pbxproj",
        ROOT / "app/ios/Runner.xcodeproj/xcshareddata/xcschemes/RunnerAppE2E.xcscheme",
        ROOT / "scripts/prepare-ios-app-e2e.py",
        ROOT / "scripts/verify-ios-shared-spend-e2e.py",
        ROOT / "scripts/decode-qr-raster.swift",
    ]
    return hashes(set(files), ROOT)


def build_command(simulator, build):
    return [
        "xcodebuild", "-workspace", "app/ios/Runner.xcworkspace", "-scheme", "RunnerAppE2E",
        "-configuration", "Debug", "-sdk", "iphonesimulator",
        "-destination", f"platform=iOS Simulator,id={simulator}",
        "-derivedDataPath", build, "CODE_SIGNING_ALLOWED=NO",
        "VAULT_APP_TEST_CONDITIONS=VAULT_APP_E2E", f"VAULT_APP_BUNDLE_IDENTIFIER={PACKAGE}",
        f"VAULT_E2E_FIXTURE_NETWORK={TESTNET_FIXTURE_NETWORK}", "-parallel-testing-enabled", "NO",
    ]


def verify_build_command(command):
    definitions = [
        str(part).removeprefix("VAULT_E2E_FIXTURE_NETWORK=")
        for part in command if str(part).startswith("VAULT_E2E_FIXTURE_NETWORK=")
    ]
    if definitions != [TESTNET_FIXTURE_NETWORK]:
        raise RuntimeError("Shared-spend lane requires one exact Testnet public-fixture input")
    parser = runpy.run_path(str(ROOT / "scripts/read-fixture-network.py"))["fixture_network"]
    if parser(definitions[0], require_explicit=True) != "testnet":
        raise RuntimeError("Shared-spend lane did not select Testnet fixture data")
    return hashlib.sha256(definitions[0].encode()).hexdigest()


def app_identity(bundle):
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    if info["CFBundleIdentifier"] != PACKAGE:
        raise RuntimeError("Refusing an app outside the isolated bundle identity")
    if any(path.is_symlink() for path in bundle.rglob("*")):
        raise RuntimeError("App evidence cannot follow a bundle symlink")
    required = (
        "vault-app-e2e/request-frames.json",
        "vault-app-e2e/shared-spend-v2-review.json",
    )
    if any(not (bundle / name).is_file() for name in required):
        raise RuntimeError("Installed app has no bounded shared-spend fixture")
    return hashes(bundle.rglob("*"), bundle)


def is_hex64(value):
    return isinstance(value, str) and len(value) == 64 and all(c in "0123456789abcdef" for c in value)


def verify_test_result(summary, tests, simulator):
    counts = {"failedTests": 0, "passedTests": 1, "skippedTests": 0, "expectedFailures": 0}
    if summary.get("result") != "Passed" or summary.get("totalTestCount") != 1:
        raise RuntimeError("The focused shared-spend UI test did not pass exactly once")
    configurations = summary.get("devicesAndConfigurations", [])
    devices = tests.get("devices", [])
    if len(configurations) != 1 or len(devices) != 1:
        raise RuntimeError("Expected one exact Simulator configuration")
    for record in (summary, configurations[0]):
        if any(type(record.get(key)) is not int or record[key] != value for key, value in counts.items()):
            raise RuntimeError("The focused UI test has failed, missing, or skipped results")
    for device in (configurations[0].get("device", {}), devices[0]):
        if device.get("deviceId") != simulator or device.get("platform") != "iOS Simulator":
            raise RuntimeError("Test result does not match the owned Simulator")
    cases = []

    def visit(nodes):
        for node in nodes:
            if node.get("nodeType") == "Test Case":
                cases.append(node)
            visit(node.get("children", []))

    visit(tests.get("testNodes", []))
    if len(cases) != 1 or cases[0].get("nodeIdentifier") != REQUIRED_TEST or cases[0].get("result") != "Passed":
        raise RuntimeError("The required shared-spend test was not the passing test")


def verify_native_evidence(evidence, expected_review):
    required = {
        "schema", "captures", "addressCaptures", "sharedSpendEvents",
        "sharedSpendCameraStops", "sharedSpendRenderEvents", "authenticationEvents", "nativeCreations",
        "protectedReads", "corruptFixtureReads", "postFaultCustody",
        "cameraAuthorization", "retirementReceipts", "retirementEmptyObservations", "scanResults",
        "viewingStatusBeforeScans", "reviewCheckpoints", "afterSign",
    }
    if not isinstance(evidence, dict) or set(evidence) != required or evidence["schema"] != "vault.ios-shared-spend-app-e2e.v2":
        raise RuntimeError("Invalid focused iOS evidence schema")
    for key, value in {"nativeCreations": 1, "protectedReads": 3, "corruptFixtureReads": 0}.items():
        if type(evidence[key]) is not int or evidence[key] != value:
            raise RuntimeError(f"Unexpected {key} count")
    if evidence["addressCaptures"] or evidence["postFaultCustody"] or evidence["retirementReceipts"] or evidence["retirementEmptyObservations"]:
        raise RuntimeError("Focused shared-spend lane contains unrelated evidence")

    statuses = evidence["viewingStatusBeforeScans"]
    if not isinstance(statuses, list) or len(statuses) != 3 or any(
            type(status) is not int or status != 0 for status in statuses):
        raise RuntimeError("Process viewing identity did not remain ready across all three scans")
    checkpoints = evidence["reviewCheckpoints"]
    if not isinstance(checkpoints, list) or len(checkpoints) != 3:
        raise RuntimeError("Missing exact viewing-only review checkpoints")
    for index, checkpoint in enumerate(checkpoints):
        expected = {
            "authenticationPresented": index, "authenticationResolved": index,
            "protectedReads": index, "reviewNativeCalls": index + 1,
            "reviewProtectedReads": 0,
            "reviewPacketPresent": True,
        }
        if not isinstance(checkpoint, dict) or set(checkpoint) != set(expected) or any(
                type(checkpoint[key]) is not type(value) or checkpoint[key] != value
                for key, value in expected.items()):
            raise RuntimeError("A review used protected custody or omitted its native review packet")
    expected_after = {
        "authenticationPresented": 3, "authenticationResolved": 3,
        "protectedReads": 3, "priorAttemptProtectedReads": 2,
        "reviewProtectedReads": 0,
        "signProtectedReads": 1, "reviewNativeCalls": 3,
        "finishCalls": 1, "responsePresent": True,
    }
    after = evidence["afterSign"]
    if not isinstance(after, dict) or set(after) != set(expected_after) or any(
            type(after[key]) is not type(value) or after[key] != value
            for key, value in expected_after.items()):
        raise RuntimeError("Final signing did not use one fresh protected read and one finish")

    captures = evidence["captures"]
    if not isinstance(captures, list) or len(captures) != 3:
        raise RuntimeError("Expected denial, background cancellation, and success scan captures")
    handles = []
    for capture in captures:
        if not isinstance(capture, dict) or set(capture) != {"handle", "responses"}:
            raise RuntimeError("Invalid shared-spend capture")
        handle = capture["handle"]
        responses = capture["responses"]
        if not is_hex64(handle) or not isinstance(responses, list) or len(responses) != 6:
            raise RuntimeError("Shared-spend scan did not consume the exact public frame sequence")
        if responses[-1].get("status") != "sharedSpendAccepted" or responses[-1].get("handle") != handle:
            raise RuntimeError("Shared-spend scan did not reach its native accepted terminal")
        handles.append(handle)
    if len(set(handles)) != 3:
        raise RuntimeError("Each shared-spend attempt must use a distinct native handle")

    scans = evidence["scanResults"]
    scan_keys = {
        "status", "handle", "uniqueFragments", "expectedFragments", "phaseStatus", "profile",
    }
    if not isinstance(scans, list) or len(scans) != 18:
        raise RuntimeError("Missing exact native scan-result receipts")
    for attempt, handle in enumerate(handles):
        group = scans[attempt * 6:(attempt + 1) * 6]
        for part, receipt in enumerate(group[:5], 1):
            expected = {
                "status": 4, "handle": handle, "uniqueFragments": part,
                "expectedFragments": 6, "phaseStatus": 0, "profile": 0,
            }
            if not isinstance(receipt, dict) or set(receipt) != scan_keys or any(
                    type(receipt[key]) is not type(value) or receipt[key] != value
                    for key, value in expected.items()):
                raise RuntimeError("Native request scan progress changed")
        terminal = group[-1]
        expected_terminal = {
            "status": 0, "handle": handle, "uniqueFragments": 0,
            "expectedFragments": 0, "phaseStatus": 0, "profile": 1,
        }
        if not isinstance(terminal, dict) or set(terminal) != scan_keys or any(
                type(terminal[key]) is not type(value) or terminal[key] != value
                for key, value in expected_terminal.items()):
            raise RuntimeError("Native request scan did not reach the ordinary accepted phase")

    stops = evidence["sharedSpendCameraStops"]
    if not isinstance(stops, list) or len(stops) != 3:
        raise RuntimeError("Missing exact shared-spend camera-stop receipts")
    if [item.get("handle") for item in stops] != handles or any(
        set(item) != {"handle", "wasRunning", "confirmed"}
        or item["wasRunning"] is not True or item["confirmed"] is not True
        for item in stops
    ):
        raise RuntimeError("Native scan-ready preceded physical-stop acknowledgement")

    auth = evidence["authenticationEvents"]
    expected_auth = [
        {"sequence": 1, "event": "presented"},
        {"sequence": 1, "event": "resolved", "source": "deny"},
        {"sequence": 2, "event": "presented"},
        {"sequence": 2, "event": "resolved", "source": "background"},
        {"sequence": 2, "event": "lateIgnored", "source": "delayedAllow"},
        {"sequence": 3, "event": "presented"},
        {"sequence": 3, "event": "resolved", "source": "allow"},
    ]
    if auth != expected_auth:
        raise RuntimeError("Authentication denial/background/late-result ordering changed")

    renders = evidence["sharedSpendRenderEvents"]
    render_keys = {"beforeStatus", "beforePhase", "renderStatus", "displayBytes", "afterStatus", "afterPhase"}
    if (not isinstance(renders, list) or len(renders) != 1 or
            not isinstance(renders[0], dict) or set(renders[0]) != render_keys or
            any(type(value) is not int for value in renders[0].values()) or
            any(renders[0][key] != 0 for key in ("beforeStatus", "renderStatus", "afterStatus")) or
            any(renders[0][key] != 8 for key in ("beforePhase", "afterPhase")) or
            not 1 <= renders[0]["displayBytes"] <= 192 * 1024):
        raise RuntimeError("The exact native response lease did not render successfully once")

    events = evidence["sharedSpendEvents"]
    if not isinstance(events, list):
        raise RuntimeError("Missing shared-spend native events")
    by_id = {}
    for event in events:
        if not isinstance(event, dict) or set(event) != {"id", "phase", "result"} or not is_hex64(event["id"]):
            raise RuntimeError("Invalid shared-spend event envelope")
        by_id.setdefault(event["id"], []).append(event)
    if len(by_id) != 3:
        raise RuntimeError("Expected three distinct shared-spend operation owners")
    sequences = [list(map(lambda event: event["phase"], group)) for group in by_id.values()]
    progress_prefix = ["scanProgress"] * 5
    expected_sequence = progress_prefix + ["scanReady", "review", "revoked"]
    if sequences != [expected_sequence] * 3:
        raise RuntimeError("Every owner must publish one viewing-only review before retirement")
    for index, group in enumerate(by_id.values()):
        if group[-1]["result"] != {} or group[5]["result"].get("handle") != handles[index]:
            raise RuntimeError("Camera-stop and exact terminal owner evidence diverged")
        for part, event in enumerate(group[:5], 1):
            result = event["result"]
            if (set(result) != {"uniqueFragments", "expectedFragments", "remainingMs"} or
                    result["uniqueFragments"] != part or result["expectedFragments"] != 6 or
                    type(result["remainingMs"]) is not int or not 1 <= result["remainingMs"] <= 120_000):
                raise RuntimeError("Fixed request progress did not match bounded source parts")
    mapping = {
        "requestId": "request_id", "requestDigest": "request_digest",
        "accountCommitment": "account_commitment", "reviewHash": "review_hash",
        "effectHash": "effect_hash", "shieldedSighash": "shielded_sighash",
    }
    for index, group in enumerate(by_id.values()):
        review_event = group[-2]["result"]
        if set(review_event) != {"review", "binding", "remainingMs"}:
            raise RuntimeError("Invalid shared-spend review event")
        review = review_event["review"]
        binding = review_event["binding"]
        if review != expected_review or not isinstance(binding, dict) or set(binding) != HEX_FIELDS:
            raise RuntimeError("Native review differs from the frozen shared-spend-v2 fixture")
        if binding["handle"] != handles[index] or any(
            not is_hex64(binding[field]) or binding[field] != review[source]
            for field, source in mapping.items()
        ):
            raise RuntimeError("Review and native binding identities diverged")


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
        raise RuntimeError("Owned Simulator is unavailable")
    if matches[0]["state"] == "Shutdown":
        run(["xcrun", "simctl", "boot", args.simulator])
    run(["xcrun", "simctl", "bootstatus", args.simulator, "-b"], timeout=180)

    output = ROOT / "artifacts/ios-shared-spend-e2e"
    output.mkdir(parents=True, exist_ok=True)
    (output / "report.json").unlink(missing_ok=True)
    current = Path(tempfile.mkdtemp(prefix="run-", dir=output))
    build = output / "build"
    head = run(["git", "rev-parse", "HEAD"])
    source = source_identity()
    command = build_command(args.simulator, build)
    network_input_sha256 = verify_build_command(command)
    with (current / "build.log").open("w") as log:
        subprocess.run(command + ["build-for-testing"], cwd=ROOT, stdout=log,
                       stderr=subprocess.STDOUT, check=True, timeout=600)
    if source_identity() != source or run(["git", "rev-parse", "HEAD"]) != head:
        raise RuntimeError("Source identity changed during build")
    manifests = list((build / "Build/Products").glob("RunnerAppE2E_*.xctestrun"))
    if len(manifests) != 1:
        raise RuntimeError("Expected one exact app test-run manifest")
    test_run = manifests[0]
    bundle = build / "Build/Products/Debug-iphonesimulator/Runner.app"
    expected_app = app_identity(bundle)
    run(["xcrun", "simctl", "install", args.simulator, bundle], timeout=120)
    installed = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "app"]))
    if app_identity(installed) != expected_app:
        raise RuntimeError("Installed app differs from selected build")
    data = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "data"]))
    for name in ("vault-app-e2e-evidence.json", "vault-app-e2e-signed-response.cbor"):
        (data / "Documents" / name).unlink(missing_ok=True)

    result = current / "SharedSpend.xcresult"
    with (current / "test.log").open("w") as log:
        subprocess.run([
            "xcodebuild", "test-without-building", "-xctestrun", test_run,
            "-destination", f"platform=iOS Simulator,id={args.simulator}",
            "-parallel-testing-enabled", "NO", "-only-testing:" + TEST_SELECTOR,
            "-collect-test-diagnostics", "never", "-resultBundlePath", result,
        ], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=900)
    summary = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result]))
    tests = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", result]))
    verify_test_result(summary, tests, args.simulator)
    installed_after = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "app"]))
    if app_identity(installed_after) != expected_app or source_identity() != source:
        raise RuntimeError("App or source identity changed during execution")

    data = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "data"]))
    evidence_path = data / "Documents/vault-app-e2e-evidence.json"
    if not evidence_path.is_file() or not 1 <= evidence_path.stat().st_size <= 256 * 1024:
        raise RuntimeError("Missing or oversized native app evidence")
    expected_review = json.loads((installed_after / "vault-app-e2e/shared-spend-v2-review.json").read_text())
    evidence = json.loads(evidence_path.read_text())
    verify_native_evidence(evidence, expected_review)
    shutil.copyfile(evidence_path, current / "native-evidence.json")
    request_frames = installed_after / "vault-app-e2e/request-frames.json"
    shutil.copyfile(request_frames, current / "request-frames.json")
    run(["cargo", "run", "--locked", "-p", "vault-test-host", "--",
         "verify-vault-request-frames", current / "request-frames.json"], timeout=180)

    response_path = data / "Documents/vault-app-e2e-signed-response.cbor"
    if not response_path.is_file() or not 1 <= response_path.stat().st_size <= 1536:
        raise RuntimeError("Missing or oversized native shared-spend response")
    response = current / "shared-spend-response.cbor"
    shutil.copyfile(response_path, response)
    run(["cargo", "run", "--locked", "-p", "vault-test-host", "--", "verify-vault-shared-response", response], timeout=180)
    qr = current / "response-qr"
    run(["cargo", "run", "--locked", "-p", "vault-test-host", "--", "shared-response-qr-fixture", response, qr], timeout=180)
    attachment = runpy.run_path(str(ROOT / "scripts/verify-ios-native-vault.py"))["attachment"]
    pixels = attachment(result, REQUIRED_TEST, "*shared-spend-v2-response*", 16 * 1024 * 1024)
    if not pixels.startswith(b"\x89PNG\r\n\x1a\n"):
        raise RuntimeError("Shared-spend response attachment is not PNG")
    (qr / "frame-000.png").write_bytes(pixels)
    run(["swift", ROOT / "scripts/decode-qr-raster.swift", qr], timeout=180)
    run(["cargo", "run", "--locked", "-p", "vault-test-host", "--",
         "verify-shared-response-frames", qr / "decoded-frames.json", response], timeout=180)

    report = {
        "schema": "vault.ios-shared-spend-e2e.v1", "status": "pass",
        "simulator": args.simulator, "head": head, "sourceHashes": source,
        "network": "testnet", "networkInputSha256": network_input_sha256,
        "installedAppHashes": expected_app,
        "xcresult": str(result.relative_to(ROOT)),
        "nativeEvidence": str((current / "native-evidence.json").relative_to(ROOT)),
        "responseSha256": hashlib.sha256(response.read_bytes()).hexdigest(),
        "responseQrSha256": hashlib.sha256(pixels).hexdigest(),
        "verified": [
            "three distinct native shared-spend owners for denial, background cancellation, and success",
            "physical-stop fixture callback and native camera-stopped acknowledgement before scan-ready",
            "late synthetic authorization ignored after background cancellation",
            "schema-2 review and seven binding identities equal the frozen public fixture",
            "viewing-only reviews, three post-Slide protected reads, one canonical C finish, and decoded response QR pixels",
        ],
        "syntheticOnly": ["Keychain custody", "authentication", "camera sensor stop fixture"],
    }
    (output / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print("iOS shared-spend-v2 app flow passed with native review, finish, response, and QR evidence.")
    print(f"Evidence: {output / 'report.json'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        print(f"iOS shared-spend app flow failed: {error}", file=sys.stderr)
        sys.exit(1)
