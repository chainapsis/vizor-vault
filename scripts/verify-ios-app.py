#!/usr/bin/env python3
"""Run the non-signing basic Flutter/native UI flow on an owned iOS Simulator."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import plistlib
import re
import runpy
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.keplr.vizor.vault.e2e"
REQUIRED_TEST = "AppFlowUITests/testBasicRecoveryAccountAddressPhraseAndRetirementWithoutSigning()"
TEST_SELECTOR = "RunnerAppUITests/" + REQUIRED_TEST.removesuffix("()")


def build_command(simulator, build):
    define = "testnet"
    return ["xcodebuild", "-workspace", "app/ios/Runner.xcworkspace", "-scheme", "RunnerAppE2E",
            "-configuration", "Debug", "-sdk", "iphonesimulator", "-destination", f"platform=iOS Simulator,id={simulator}",
            "-derivedDataPath", str(build), "CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_IDENTITY=-",
            "VAULT_APP_TEST_CONDITIONS=VAULT_APP_E2E",
            "VAULT_APP_BUNDLE_IDENTIFIER=" + PACKAGE, f"VAULT_E2E_FIXTURE_NETWORK={define}", "-parallel-testing-enabled", "NO"]


def run(command, timeout=60, optional=False):
    result = subprocess.run([str(item) for item in command], cwd=ROOT, capture_output=True, text=True, timeout=timeout)
    if result.returncode and not optional:
        raise RuntimeError(f"{Path(str(command[0])).name} failed with exit {result.returncode}")
    return result.stdout.strip() if result.returncode == 0 else None


def identity(bundle):
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    if info["CFBundleIdentifier"] != PACKAGE:
        raise RuntimeError("Refusing an app outside the isolated bundle identity")
    files = sorted(path for path in bundle.rglob("*") if path.is_file())
    if any(path.is_symlink() for path in bundle.rglob("*")):
        raise RuntimeError("App evidence cannot follow a bundle symlink")
    if not (bundle / "vault-app-e2e/request-frames.json").is_file() or not (bundle / "vault-app-e2e/receive-qr-decoded.json").is_file():
        raise RuntimeError("Installed app has no bounded test QR input")
    return {str(path.relative_to(bundle)): hashlib.sha256(path.read_bytes()).hexdigest() for path in files}


def source_identity():
    files = []
    for directory in ("app/ios/Runner", "app/ios/AppE2E", "app/ios/RunnerAppUITests", "app/lib", "app/assets", "crates", "third_party", "fixtures/native-vault"):
        files += [path for path in (ROOT / directory).rglob("*") if path.is_file()]
    files += [ROOT / name for name in ("app/.fvmrc", "Cargo.toml", "Cargo.lock", "rust-toolchain.toml", "app/pubspec.yaml", "app/pubspec.lock",
              "app/ios/Runner.xcodeproj/project.pbxproj", "app/ios/Runner.xcodeproj/xcshareddata/xcschemes/RunnerAppE2E.xcscheme",
              "scripts/verify-ios-app.py", "scripts/prepare-ios-app-e2e.py", "scripts/verify-android-recovery.py",
              "scripts/verify-ios-native-vault.py", "scripts/decode-qr-raster.swift", "scripts/receive-address-qr.swift",
              "scripts/verify-ios-public-word-grid.swift")]
    return {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest() for path in sorted(set(files))}


def verify_test_result(summary, tests, simulator, required_test=REQUIRED_TEST):
    expected_counts = {"failedTests": 0, "passedTests": 1, "skippedTests": 0, "expectedFailures": 0}
    if summary.get("result") != "Passed" or summary.get("totalTestCount") != 1:
        raise RuntimeError("The required app UI test did not pass exactly once")
    configurations = summary.get("devicesAndConfigurations", [])
    if len(configurations) != 1:
        raise RuntimeError("Expected one app test device configuration")
    for record in (summary, configurations[0]):
        if any(type(record.get(key)) is not int or record[key] != value for key, value in expected_counts.items()):
            raise RuntimeError("The required app UI test has failed, missing or skipped results")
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
    if len(cases) != 1 or cases[0].get("nodeIdentifier") != required_test or cases[0].get("result") != "Passed":
        raise RuntimeError("The required app UI test was not the passing test")


# Shared-budget reset/refund policy: docs/SECURITY.md:542-551. Initial setup's
# unmatched duplicate probe uses the reset at the first successful network PIN.
# Later correct PINs refund their own reservation within that same hour.
BASIC_CHECKPOINTS = [
    ("coldPending", 0, 0), ("coldHome", 3, 0), ("accountHidden", 1, 0), ("addresses", 0, 0),
    ("phraseCancelled", 0, 0), ("phraseWrong", 1, 1), ("phraseDone", 2, 1), ("phraseClosed", 2, 1),
    ("phraseInterrupted", 2, 1), ("keep", 0, 1), ("removeBack", 0, 1), ("removeBackRetry", 0, 1),
    # Zero-slot observations also validate the unclaimed root. Removal adds
    # cover settlement to deletion. Empty entry observes inventory, attach,
    # readiness and release. Restore adds preflight, preparation and submission
    # to authorization, commit and the two network reads.
    ("removed", 2, 1), ("emptyPending", 4, 1), ("restored", 7, 2),
    ("faultInjected", 0, 2), ("faultPending", 0, 2), ("fault", 1, 2), ("guide", 0, 2),
    ("guideBackground", 0, 2), ("faultBack", 0, 2), ("faultBackground", 0, 2),
    ("coldFaultPending", 0, 2), ("coldFault", 1, 2),
]


def verify_basic_recovery_gate(gate):
    if not isinstance(gate, dict) or set(gate) != {"schema", "checkpoints", "addresses", "authenticationEvents", "processes"} or \
            gate["schema"] != "vault.ios-basic-recovery-gate.v1" or gate["authenticationEvents"] != []:
        raise RuntimeError("Invalid current-store BasicRecovery evidence or legacy authentication ledger")
    processes = gate["processes"]
    endings = ("initialRestore", "removed", "faultBackground", "coldFault")
    if not isinstance(processes, list) or len(processes) != len(endings):
        raise RuntimeError("Missing BasicRecovery process evidence")
    for record, step in zip(processes, endings):
        counts = {"captures": 0, "sharedSpendEvents": 0, "sharedSpendCameraStops": 0,
                  "sharedSpendRenderEvents": 0, "authenticationEvents": 0,
                  "nativeAdditions": int(step == "initialRestore")}
        if not isinstance(record, dict) or set(record) != set(counts) | {"step", "signedResponse"} or \
                record["step"] != step or record["signedResponse"] is not False or \
                any(type(record[k]) is not int or record[k] != v for k, v in counts.items()):
            raise RuntimeError(f"Unexpected signing, authentication or creation evidence at {step}")
    checkpoints = gate["checkpoints"]
    keys = {"step", "protectedReads", "readDelta", "attemptFailures", "rootSha256",
            "documentSha256", "documentBytes", "documentInode", "nativeIdle",
            "phraseDisclosures", "faultCoverObservations", "faultOffset"}
    if not isinstance(checkpoints, list) or len(checkpoints) != len(BASIC_CHECKPOINTS):
        raise RuntimeError("Missing exact current-store checkpoints")
    by_step = {}
    root = None
    fault_document = None
    fault_inode = None
    reads = 0
    disclosures = 0
    for record, (step, delta, failures) in zip(checkpoints, BASIC_CHECKPOINTS):
        if not isinstance(record, dict) or set(record) != keys or record["step"] != step:
            raise RuntimeError("Reordered or substituted current-store checkpoint")
        by_step[step] = record
        if step in ("coldPending", "emptyPending", "coldFaultPending"):
            reads = 0
            disclosures = 0
        reads += delta
        if step in ("phraseDone", "phraseClosed", "phraseInterrupted"):
            disclosures += 1
        covers = 1 if step in ("guideBackground", "faultBack") else 2 if step == "faultBackground" else 0
        expected = {"protectedReads": reads, "readDelta": delta,
                    "attemptFailures": failures,
                    "documentBytes": 1652, "phraseDisclosures": disclosures,
                    "faultCoverObservations": covers}
        if any(type(record[key]) is not int or record[key] != value for key, value in expected.items()):
            raise RuntimeError(f"Unexpected exact read, attempt, disclosure or cover count at {step}")
        if type(record["documentInode"]) is not int or record["documentInode"] == 0:
            raise RuntimeError("Missing actual document inode")
        for key in ("rootSha256", "documentSha256"):
            if not isinstance(record[key], str) or re.fullmatch(r"[0-9a-f]{64}", record[key]) is None:
                raise RuntimeError("Missing bounded synthetic custody digest")
        root = root or record["rootSha256"]
        if record["rootSha256"] != root:
            raise RuntimeError("Root64 was removed, replaced or corrupted")
        idle = step not in ("coldPending", "phraseWrong", "faultPending", "coldFaultPending")
        if record["nativeIdle"] is not idle:
            raise RuntimeError("Unexpected native owner observation")
        if step == "faultInjected":
            fault_document = record["documentSha256"]
            fault_inode = record["documentInode"]
            if fault_document == by_step["restored"]["documentSha256"]:
                raise RuntimeError("Document fault did not change the actual document")
        if fault_document is not None:
            if record["documentSha256"] != fault_document or record["documentInode"] != fault_inode or \
                    type(record["faultOffset"]) is not int or record["faultOffset"] != 12:
                raise RuntimeError("Fault document was repaired, removed, replaced or changed")
            if step not in ("faultPending", "coldFaultPending") and record["nativeIdle"] is not True:
                raise RuntimeError("A postfault native owner did not settle")
        elif record["faultOffset"] is not None:
            raise RuntimeError("Unexpected fault before healthy retirement and restore")
    for first, last in [("coldPending", "coldHome"), ("coldHome", "accountHidden"),
                        ("accountHidden", "addresses"), ("addresses", "phraseCancelled"),
                        ("phraseCancelled", "phraseWrong"), ("phraseWrong", "phraseDone"),
                        ("phraseDone", "phraseClosed"), ("phraseClosed", "phraseInterrupted"),
                        ("phraseInterrupted", "keep"), ("keep", "removeBack"),
                        ("removeBack", "removeBackRetry"), ("removed", "emptyPending")]:
        if by_step[first]["documentSha256"] != by_step[last]["documentSha256"] or \
                by_step[first]["documentInode"] != by_step[last]["documentInode"]:
            raise RuntimeError("Read, denial, cancellation or cold restart changed the wallet document")
    if by_step["removeBackRetry"]["documentSha256"] == by_step["removed"]["documentSha256"] or \
            by_step["emptyPending"]["documentSha256"] == by_step["restored"]["documentSha256"]:
        raise RuntimeError("Healthy retirement or fresh restore did not change the actual document")
    checkers = runpy.run_path(str(ROOT / "scripts/verify-android-recovery.py"))
    checkers["verify_native_address_captures"](gate["addresses"])


def verify_native_evidence(evidence, gate):
    keys = {"schema", "captures", "addressCaptures", "sharedSpendEvents", "sharedSpendCameraStops",
            "sharedSpendRenderEvents", "authenticationEvents", "nativeCreations", "protectedReads",
            "corruptFixtureReads", "postFaultCustody", "cameraAuthorization", "retirementReceipts",
            "retirementEmptyObservations"}
    if not isinstance(evidence, dict) or set(evidence) != keys or evidence["schema"] != "vault.ios-app-review.v1":
        raise RuntimeError("Invalid iOS app evidence schema")
    for key in ("captures", "addressCaptures", "sharedSpendEvents", "sharedSpendCameraStops",
                "sharedSpendRenderEvents", "authenticationEvents", "retirementReceipts",
                "retirementEmptyObservations"):
        if evidence[key] != []:
            raise RuntimeError("Unexpected legacy/signing evidence in the final cold-fault process")
    for key, value in {"nativeCreations": 1, "protectedReads": 1, "corruptFixtureReads": 0,
                       "cameraAuthorization": 3}.items():
        if type(evidence[key]) is not int or evidence[key] != value:
            raise RuntimeError("Unexpected final-process custody/camera observation")
    if evidence["postFaultCustody"] != {}:
        raise RuntimeError("Legacy corrupt-Root fixture must remain unused")
    verify_basic_recovery_gate(gate)


def verify_custody_fault_cases(cases):
    expected = {"schema": "vault.ios-custody-fault-ui.v2", "syntheticOnly": True,
                "fault": "corrupt", "custodyRetained": True,
                "expectedNativeCode": "vault_custody_corrupt", "classificationSource": "flutterCorruptSurface",
                "cases": ["protectedRead", "blocked", "noPublicRetry", "deviceFaultGuide",
                          "exposureGuide", "background", "back", "coldRelaunch"]}
    if not isinstance(cases, dict) or cases != expected or cases["syntheticOnly"] is not True or cases["custodyRetained"] is not True:
        raise RuntimeError("Missing actual Flutter custody-corrupt surface and cold-relaunch assertions")


def verify_phrase_cases(cases):
    if not isinstance(cases, dict) or set(cases) != {"syntheticOnly", "cases", "wordCounts"} or cases["syntheticOnly"] is not True:
        raise RuntimeError("Invalid native phrase UI evidence")
    if cases["cases"] != ["credentialBack", "wrongPIN", "allWords", "hide", "background"]:
        raise RuntimeError("Missing native phrase UI cases")
    if cases["wordCounts"] != [24] or any(type(count) is not int for count in cases["wordCounts"]):
        raise RuntimeError("The phrase grid must contain exactly 24 positions without word-bearing accessibility values")


def verify_retirement_cases(value):
    if not isinstance(value, dict) or set(value) != {"schema", "syntheticOnly", "cases"} or \
            value["schema"] != "vault.ios-retirement-app.v2" or value["syntheticOnly"] is not True or \
            value["cases"] != ["flutterConsent", "keepBeforeApproval", "credentialBack", "credentialBackRetry", "healthyVault", "freshEmptyAfterRemoval", "freshRestore", "corruptDocumentPreserved"]:
        raise RuntimeError("Missing live Flutter-consent/native-credential retirement UI evidence")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--simulator", required=True)
    args = parser.parse_args()
    ownership = json.loads((ROOT / "artifacts/platform-test-resources.json").read_text())
    if args.simulator != ownership["ios_basic_simulator"]["id"]:
        raise RuntimeError("Simulator does not match this task's owned basic resource")
    devices = json.loads(run(["xcrun", "simctl", "list", "devices", "available", "--json"]))["devices"]
    matches = [device for values in devices.values() for device in values if device["udid"] == args.simulator]
    if len(matches) != 1:
        raise RuntimeError("Owned Simulator is not available")
    if matches[0]["state"] == "Shutdown":
        run(["xcrun", "simctl", "boot", args.simulator])
    run(["xcrun", "simctl", "bootstatus", args.simulator, "-b"], timeout=180)
    output = ROOT / "artifacts/ios-app-e2e"
    output.mkdir(parents=True, exist_ok=True)
    (output / "report.json").unlink(missing_ok=True)
    current = Path(tempfile.mkdtemp(prefix="run-", dir=output))
    build = output / "build"
    head = run(["git", "rev-parse", "HEAD"])
    source = source_identity()
    command = build_command(args.simulator, build)
    with (current / "build.log").open("w") as log:
        subprocess.run(command + ["build-for-testing"], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT,
                       check=True, timeout=600)
    if source_identity() != source or run(["git", "rev-parse", "HEAD"]) != head:
        raise RuntimeError("Source identity changed during the build")
    test_runs = list((build / "Build/Products").glob("RunnerAppE2E_*.xctestrun"))
    if len(test_runs) != 1:
        raise RuntimeError("Expected one exact app test-run manifest")
    test_run = test_runs[0]
    test_runner = build / "Build/Products/Debug-iphonesimulator/RunnerAppUITests-Runner.app"
    test_hashes = {str(path.relative_to(test_runner)): hashlib.sha256(path.read_bytes()).hexdigest()
                   for path in sorted(test_runner.rglob("*")) if path.is_file()}
    if not test_hashes:
        raise RuntimeError("Missing UI test runner")
    test_run_hash = hashlib.sha256(test_run.read_bytes()).hexdigest()
    bundle = build / "Build/Products/Debug-iphonesimulator/Runner.app"
    expected = identity(bundle)
    run(["xcrun", "simctl", "install", args.simulator, bundle])
    installed = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "app"]))
    if identity(installed) != expected:
        raise RuntimeError("Installed app differs from the selected build")
    data_path = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "data"]))
    evidence_file = data_path / "Documents/vault-app-e2e-evidence.json"
    evidence_file.unlink(missing_ok=True)
    (data_path / "Documents/vault-app-e2e-signed-response.cbor").unlink(missing_ok=True)
    result = current / "AppFlow.xcresult"
    with (current / "test.log").open("w") as log:
        subprocess.run(["xcodebuild", "test-without-building", "-xctestrun", str(test_run),
                        "-destination", f"platform=iOS Simulator,id={args.simulator}", "-parallel-testing-enabled", "NO",
                        "-only-testing:" + TEST_SELECTOR,
                        "-collect-test-diagnostics", "never", "-resultBundlePath", str(result)], cwd=ROOT,
                       stdout=log, stderr=subprocess.STDOUT, check=True, timeout=900)
    summary = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result]))
    tests = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", result]))
    verify_test_result(summary, tests, args.simulator)
    after = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "app"]))
    if identity(after) != expected or identity(bundle) != expected:
        raise RuntimeError("App or test input identity changed during execution")
    after_tests = {str(path.relative_to(test_runner)): hashlib.sha256(path.read_bytes()).hexdigest()
                   for path in sorted(test_runner.rglob("*")) if path.is_file()}
    if after_tests != test_hashes or hashlib.sha256(test_run.read_bytes()).hexdigest() != test_run_hash:
        raise RuntimeError("UI test identity changed during execution")
    if source_identity() != source or run(["git", "rev-parse", "HEAD"]) != head:
        raise RuntimeError("Source identity changed during the app run")
    data_path = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "data"]))
    evidence_file = data_path / "Documents/vault-app-e2e-evidence.json"
    if not 1 <= evidence_file.stat().st_size <= 256 * 1024:
        raise RuntimeError("Missing or oversized native app evidence")
    evidence = json.loads(evidence_file.read_text())
    gate_file = data_path / "Documents/vault-basic-recovery-gate.json"
    if not 1 <= gate_file.stat().st_size <= 64 * 1024:
        raise RuntimeError("Missing or oversized current-store BasicRecovery gate")
    gate = json.loads(gate_file.read_text())
    verify_native_evidence(evidence, gate)
    shutil.copyfile(gate_file, current / "basic-recovery-gate.json")
    shutil.copyfile(evidence_file, current / "native-evidence.json")
    addresses = after / "vault-app-e2e/receive-qr-decoded.json"
    runpy.run_path(str(ROOT / "scripts/verify-android-recovery.py"))["verify_address_qr_input"](json.loads(addresses.read_text()))
    shutil.copyfile(addresses, current / "receive-qr-decoded.json")
    signed_response = data_path / "Documents/vault-app-e2e-signed-response.cbor"
    if signed_response.exists():
        raise RuntimeError("Basic iOS app lane unexpectedly produced a signing response")
    export_attachment = runpy.run_path(str(ROOT / "scripts/verify-ios-native-vault.py"))["attachment"]
    pairing_qr = current / "pairing-context-qr"
    run(["cargo", "run", "--locked", "-p", "vault-test-host", "--", "vault-account-context-qr-fixture", pairing_qr], timeout=180)
    pairing_frames = json.loads((pairing_qr / "frames.json").read_text())["frames"]
    pairing_cbor = pairing_qr / "account-export.cbor"
    if not isinstance(pairing_frames, list) or not 1 <= len(pairing_frames) <= 6 or \
            not 1 <= pairing_cbor.stat().st_size <= 2048:
        raise RuntimeError("Strict account-context fixture exceeds its source bounds")
    captures = json.loads(export_attachment(result, REQUIRED_TEST, "*app-account-capture_*.json", 4096))
    if set(captures) != {"schema", "frameCount", "sampleCount"} or \
            captures["schema"] != "vault.ios-account-qr-captures.v1" or \
            type(captures["frameCount"]) is not int or captures["frameCount"] != len(pairing_frames) or \
            type(captures["sampleCount"]) is not int or not 1 <= captures["sampleCount"] <= 80 or \
            (len(pairing_frames) == 1 and captures["sampleCount"] != 1) or \
            (len(pairing_frames) > 1 and captures["sampleCount"] < 2):
        raise RuntimeError("Invalid account QR capture receipt")
    total_capture_bytes = 0
    for index in range(1, captures["sampleCount"] + 1):
        capture = export_attachment(result, REQUIRED_TEST, f"*app-account-sample-{index}_*.png", 16 * 1024 * 1024)
        if not capture.startswith(b"\x89PNG\r\n\x1a\n"):
            raise RuntimeError("Account pairing QR app capture is not PNG")
        total_capture_bytes += len(capture)
        if total_capture_bytes > 96 * 1024 * 1024:
            raise RuntimeError("Account QR captures exceed the aggregate raster budget")
        (pairing_qr / f"capture-{index - 1:03}.png").write_bytes(capture)
    run(["swift", ROOT / "scripts/decode-qr-raster.swift", pairing_qr, "--account-captures"], timeout=180)
    run(["cargo", "run", "--locked", "-p", "vault-test-host", "--", "verify-account-context-frames",
         pairing_qr / "decoded-frames.json", pairing_cbor], timeout=180)
    for name in ("rotated_external", "internal_change", "other_account"):
        capture = export_attachment(result, REQUIRED_TEST, f"*app-address-{name}*", 16 * 1024 * 1024)
        if not capture.startswith(b"\x89PNG\r\n\x1a\n"):
            raise RuntimeError("Address app capture is not PNG")
        (current / f"address-{name}.png").write_bytes(capture)
    phrase_pixels = export_attachment(result, REQUIRED_TEST, "*app-phrase-view*", 16 * 1024 * 1024)
    if not phrase_pixels.startswith(b"\x89PNG\r\n\x1a\n"):
        raise RuntimeError("Native phrase app capture is not PNG")
    (current / "phrase-view.png").write_bytes(phrase_pixels)
    cells = export_attachment(result, REQUIRED_TEST, "*app-phrase-cells_*.json", 4096)
    (current / "phrase-cells.json").write_bytes(cells)
    run(["swift", ROOT / "scripts/verify-ios-public-word-grid.swift",
         current / "phrase-view.png", current / "phrase-cells.json"], timeout=120)
    phrase_cases = export_attachment(result, REQUIRED_TEST, "*app-phrase-cases*", 4096)
    verify_phrase_cases(json.loads(phrase_cases))
    (current / "phrase-cases.json").write_bytes(phrase_cases)
    fault_cases = export_attachment(result, REQUIRED_TEST, "*app-custody-fault-cases*", 4096)
    verify_custody_fault_cases(json.loads(fault_cases))
    (current / "custody-fault-cases.json").write_bytes(fault_cases)
    fault_pixels = export_attachment(result, REQUIRED_TEST, "*app-custody-fault-view*", 16 * 1024 * 1024)
    if not fault_pixels.startswith(b"\x89PNG\r\n\x1a\n"):
        raise RuntimeError("Custody-fault app capture is not PNG")
    (current / "custody-fault.png").write_bytes(fault_pixels)
    retirement_cases = export_attachment(result, REQUIRED_TEST, "*app-retirement-cases*", 4096)
    verify_retirement_cases(json.loads(retirement_cases))
    (current / "retirement-cases.json").write_bytes(retirement_cases)
    retirement_pixels = export_attachment(result, REQUIRED_TEST, "*app-retirement-confirm*", 16 * 1024 * 1024)
    if not retirement_pixels.startswith(b"\x89PNG\r\n\x1a\n"):
        raise RuntimeError("Native retirement confirmation capture is not PNG")
    (current / "retirement-confirm.png").write_bytes(retirement_pixels)
    report = {"schema": "vault.ios-app-e2e.v1", "status": "pass", "simulator": args.simulator,
              "head": head, "sourceHashes": source, "testRunHash": test_run_hash, "testRunnerHashes": test_hashes,
              "installedAppHashes": expected, "xcresult": str(result.relative_to(ROOT)),
              "nativeEvidence": str((current / "native-evidence.json").relative_to(ROOT)),
              "verified": ["actual Flutter setup and native recovery controls", "fresh native inventory and locked Home",
                           "account reveal denial and fresh account QR pixels decoded to the canonical protected account-export CBOR before hide",
                           "no request review, signing operation or signing response in the basic lane"],
              "syntheticCustodyOnly": True,
              "notEstablished": ["LocalAuthentication or system Keychain custody", "physical complete-file-protection enforcement (synthetic Simulator observation)", "AVFoundation sensor capture or pixel decoding",
                                 "physical privacy/distribution", "runtime network isolation", "private Vizor integration"]}
    report["verified"] += ["plain-address QR pixels independently decoded by macOS Vision",
                           "native address purpose and stop acknowledgement before process-view ownership verification",
                           "actual Flutter external, internal-change and not-owned results with no address authentication",
                           "full canonical address and fixed profile displayed before hidden ACK and locked Home"]
    report["verified"] += ["deliberate protected phrase request and actual credential Back with zero protected reads",
                           "24 rendered public fixture words in order with position-only accessibility and no text input",
                           "Done, hide and actual Simulator Home/background/return conceal words before closure"]
    report["phraseCaptureSha256"] = hashlib.sha256(phrase_pixels).hexdigest()
    report["phraseCases"] = str((current / "phrase-cases.json").relative_to(ROOT))
    report["custodyFaultCases"] = str((current / "custody-fault-cases.json").relative_to(ROOT))
    report["custodyFaultCaptureSha256"] = hashlib.sha256(fault_pixels).hexdigest()
    report["verified"] += ["actual offset-12 authenticated-document fault consumes exactly one Root64 read and reaches the Flutter custody-corrupt surface",
                           "fault guidance/background/cold relaunch preserve the exact corrupted document and Root64; actual native cover is observed on background"]
    report["retirementCases"] = str((current / "retirement-cases.json").relative_to(ROOT))
    report["retirementCaptureSha256"] = hashlib.sha256(retirement_pixels).hexdigest()
    report["verified"] += ["Flutter removal consent/Keep and repeated native credential Back preserve the document and perform zero protected reads",
                           "healthy removal consumes exactly one credential Root64 read; cold empty entry and fresh restore retain Root64",
                           "one wrong protected-action PIN charges exactly one encrypted-counter attempt and discloses no words; terminal corrupted custody is never force-deleted"]
    (output / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print("iOS basic Flutter recovery, account, address, phrase and retirement flow passed; synthetic custody only.")
    print(f"Evidence: {output / 'report.json'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        print(f"iOS app flow failed: {error}", file=sys.stderr)
        sys.exit(1)
