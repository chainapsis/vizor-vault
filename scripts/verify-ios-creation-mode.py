#!/usr/bin/env python3
"""Verify generated create, restart, and public restore on Simulator.

The app case exercises native generation and backup confirmation with a
synthetic keychain, then restores the accepted public account independently.
"""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import runpy
import secrets
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.keplr.vizor.vault.e2e"
REQUIRED_TEST = "AppFlowUITests/testSuccessfulCreationModeRestartAndRestore()"
TEST_SELECTOR = "RunnerAppUITests/" + REQUIRED_TEST.removesuffix("()")
CASES = ["createModeReveal", "allRecoveryWords", "backupConfirmation", "protectedCommit", "accountQr",
         "processRestart", "protectedAccountQrAfterRestart", "removePublicFixture",
         "restoreEditReturn", "restorePublicAccount", "rotatedAddressOwnership"]
BASIC = runpy.run_path(str(ROOT / "scripts/verify-ios-app.py"))
run = BASIC["run"]


def source_identity():
    files = BASIC["source_identity"]()
    for name in ("verify-ios-creation-mode.py", "test-verify-ios-creation-mode.py"):
        path = ROOT / "scripts" / name
        files[str(path.relative_to(ROOT))] = hashlib.sha256(path.read_bytes()).hexdigest()
    return files


def inject_manifest(original, destination, run_id, nonce):
    if destination.exists() or original.parent != destination.parent:
        raise RuntimeError("Selected manifest must be new and beside the build manifest")
    if not all(re.fullmatch(r"[0-9a-f]{64}", value) for value in (run_id, nonce)):
        raise RuntimeError("Invalid creation-mode run identity")
    manifest = plistlib.loads(original.read_bytes())
    if set(manifest) - {"__xctestrun_metadata__"} != {"RunnerAppUITests"}:
        raise RuntimeError("Unexpected app test targets")
    target = manifest["RunnerAppUITests"]
    for key in ("EnvironmentVariables", "TestingEnvironmentVariables", "UITargetAppEnvironmentVariables"):
        env = {key: value for key, value in target.get(key, {}).items() if not key.startswith("VAULT_")}
        if key != "UITargetAppEnvironmentVariables":
            env.update(VAULT_IOS_CREATION_RUN_ID=run_id, VAULT_IOS_CREATION_NONCE=nonce,
                       VAULT_CREATED_QUIZ_EFFECTIVE_XCTESTRUN=str(destination.absolute()))
        target[key] = env
    target["SystemAttachmentLifetime"] = "keepNever"
    target["UITargetAppCommandLineArguments"] = []
    target["OnlyTestIdentifiers"] = [REQUIRED_TEST.removesuffix("()")]
    destination.write_bytes(plistlib.dumps(manifest, sort_keys=True))


def verify_native(fresh, resumed, run_id, nonce, rotated_address):
    keys = {"schema", "syntheticCustodyOnly", "runId", "nonce", "phase", "processId",
            "draftSource", "productionCreateExercised", "systemKeychainExercised",
            "createDraftCalls", "restoreDraftCalls", "storeCommits", "protectedReads",
            "removals", "authenticationEvents", "addressCaptures", "signingOperations"}
    for phase, record in (("fresh", fresh), ("resume", resumed)):
        if not isinstance(record, dict) or set(record) != keys or \
                record["schema"] != "vault.ios-create-mode-app.v1" or record["phase"] != phase or \
                record["syntheticCustodyOnly"] is not True or record["runId"] != run_id or record["nonce"] != nonce:
            raise RuntimeError("Missing or stale native creation-mode evidence")
        expected_source = "native generated draft" if phase == "fresh" else "native restored public BIP39 vector"
        if record["productionCreateExercised"] is not True or record["systemKeychainExercised"] is not False or \
                record["draftSource"] != expected_source:
            raise RuntimeError("The app case misstates generated or restored draft provenance")
        expected = {"createDraftCalls": 1 if phase == "fresh" else 0,
                    "restoreDraftCalls": 0 if phase == "fresh" else 1,
                    "storeCommits": 1, "protectedReads": 1 if phase == "fresh" else 3,
                    "removals": 0 if phase == "fresh" else 1, "signingOperations": 0}
        if any(type(record[key]) is not int or record[key] != value for key, value in expected.items()):
            raise RuntimeError("Unexpected native draft, commit, retrieval or removal count")
        if type(record["processId"]) is not int or record["processId"] <= 0:
            raise RuntimeError("Missing native process identity")
        events = []
        for index in range(1, expected["protectedReads"] + 1):
            events += [{"sequence": index, "event": "presented"},
                       {"sequence": index, "event": "resolved", "source": "allow"}]
        if record["authenticationEvents"] != events:
            raise RuntimeError("Protected retrieval did not receive distinct native test authentication")
    if fresh["processId"] == resumed["processId"]:
        raise RuntimeError("Account export was not tested across an actual app process restart")
    if fresh["addressCaptures"] != []:
        raise RuntimeError("Unexpected address operation before restart")
    captures = resumed["addressCaptures"]
    if not isinstance(captures, list) or len(captures) != 1:
        raise RuntimeError("Missing one rotated-address ownership operation")
    capture = captures[0]
    if not isinstance(capture, dict) or set(capture) != {"handle", "name", "address", "stopped"} or \
            capture["name"] != "rotated_external" or capture["address"] != rotated_address or \
            capture["stopped"] is not True or not isinstance(capture["handle"], str) or \
            not 1 <= len(capture["handle"]) <= 128:
        raise RuntimeError("The exact rotated input did not stop capture before native ownership verification")


def verify_ui(record):
    if not isinstance(record, dict) or set(record) != {"schema", "syntheticCustodyOnly",
            "productionCreateExercised", "wordCounts", "challengePositions", "accountQrFrameCounts", "cases"} or \
            record["schema"] != "vault.ios-create-mode-ui.v1" or record["syntheticCustodyOnly"] is not True or \
            record["productionCreateExercised"] is not True or record["cases"] != CASES:
        raise RuntimeError("Missing successful create-mode UI stages or incorrect scope")
    if record["wordCounts"] != [24] or any(type(v) is not int for v in record["wordCounts"]):
        raise RuntimeError("The native grid did not contain exactly 24 words")
    counts = record["accountQrFrameCounts"]
    if not isinstance(counts, list) or len(counts) != 3 or any(type(v) is not int or not 1 <= v <= 6 for v in counts):
        raise RuntimeError("Missing bounded generated, restarted or restored account QR frames")
    if counts[0] != counts[1]:
        raise RuntimeError("Generated account QR geometry changed across restart")
    positions = record["challengePositions"]
    if not isinstance(positions, list) or positions != list(range(1, 25)) or \
            any(type(value) is not int for value in positions):
        raise RuntimeError("The native backup quiz did not confirm each word in order")


def tree_hashes(directory):
    if not directory.is_dir() or any(p.is_symlink() for p in directory.rglob("*")):
        raise RuntimeError("Missing or linked test runner")
    result = {str(p.relative_to(directory)): hashlib.sha256(p.read_bytes()).hexdigest()
              for p in sorted(directory.rglob("*")) if p.is_file()}
    if not result:
        raise RuntimeError("Empty test runner")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--simulator", required=True)
    args = parser.parse_args()
    ownership = json.loads((ROOT / "artifacts/platform-test-resources.json").read_text())
    if args.simulator != ownership["ios_basic_simulator"]["id"]:
        raise RuntimeError("Refusing a Simulator outside this task's isolated basic resource")
    devices = json.loads(run(["xcrun", "simctl", "list", "devices", "available", "--json"]))["devices"]
    matches = [device for values in devices.values() for device in values if device["udid"] == args.simulator]
    if len(matches) != 1:
        raise RuntimeError("Owned Simulator is unavailable")
    if matches[0]["state"] == "Shutdown":
        run(["xcrun", "simctl", "boot", args.simulator])
    run(["xcrun", "simctl", "bootstatus", args.simulator, "-b"], timeout=180)
    output = ROOT / "artifacts/ios-creation-mode-e2e"
    output.mkdir(parents=True, exist_ok=True)
    (output / "report.json").unlink(missing_ok=True)
    current = Path(tempfile.mkdtemp(prefix="run-", dir=output))
    head = run(["git", "rev-parse", "HEAD"])
    source = source_identity()
    nonce = secrets.token_hex(32)
    run_id = hashlib.sha256(json.dumps({"head": head, "source": source, "nonce": nonce},
                                       sort_keys=True).encode()).hexdigest()
    build = output / "build"
    command = BASIC["build_command"](args.simulator, build) + ["build-for-testing"]
    with (current / "build.log").open("w") as log:
        subprocess.run(command, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=1200)
    if source_identity() != source or run(["git", "rev-parse", "HEAD"]) != head:
        raise RuntimeError("Source changed during the build")
    products = build / "Build/Products"
    test_runs = list(products.glob("RunnerAppE2E_*.xctestrun"))
    if len(test_runs) != 1:
        raise RuntimeError("Expected one build test-run manifest")
    selected = products / ("creation-mode-" + nonce + ".xctestrun")
    inject_manifest(test_runs[0], selected, run_id, nonce)
    selected_hash = hashlib.sha256(selected.read_bytes()).hexdigest()
    runner = products / "Debug-iphonesimulator/RunnerAppUITests-Runner.app"
    runner_hashes = tree_hashes(runner)
    bundle = products / "Debug-iphonesimulator/Runner.app"
    expected = BASIC["identity"](bundle)
    run(["xcrun", "simctl", "install", args.simulator, bundle])
    def installed_identity():
        return BASIC["identity"](Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "app"])))
    if installed_identity() != expected:
        raise RuntimeError("Installed isolated app differs from the build")
    result = current / "CreationMode.xcresult"
    test_command = ["xcodebuild", "test-without-building", "-xctestrun", str(selected),
                    "-destination", f"platform=iOS Simulator,id={args.simulator}",
                    "-parallel-testing-enabled", "NO", "-only-testing:" + TEST_SELECTOR,
                    "-collect-test-diagnostics", "never", "-resultBundlePath", str(result)]
    with (current / "test.log").open("w") as log:
        subprocess.run(test_command, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=1200)
    summary = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result]))
    tests = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", result]))
    BASIC["verify_test_result"](summary, tests, args.simulator, REQUIRED_TEST)
    for name, value in (("summary.json", summary), ("tests.json", tests)):
        (current / name).write_text(json.dumps(value, indent=2) + "\n")
    if installed_identity() != expected or BASIC["identity"](bundle) != expected or \
            tree_hashes(runner) != runner_hashes or hashlib.sha256(selected.read_bytes()).hexdigest() != selected_hash or \
            source_identity() != source or run(["git", "rev-parse", "HEAD"]) != head:
        raise RuntimeError("Source, test runner, manifest or app changed during execution")
    data_path = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "data"]))
    records = []
    for phase in ("fresh", "resume"):
        path = data_path / f"Documents/vault-create-mode-{phase}.json"
        if path.is_symlink() or not 1 <= path.stat().st_size <= 64 * 1024:
            raise RuntimeError("Missing or oversized native creation-mode receipt")
        records.append(json.loads(path.read_text()))
        shutil.copyfile(path, current / f"native-{phase}.json")
    addresses = bundle / "vault-app-e2e/receive-qr-decoded.json"
    decoded_addresses = json.loads(addresses.read_text())
    runpy.run_path(str(ROOT / "scripts/verify-android-recovery.py"))["verify_address_qr_input"](decoded_addresses)
    rotated = next(case["address"] for case in decoded_addresses["cases"] if case["name"] == "rotated_external")
    verify_native(*records, run_id, nonce, rotated)
    attachment = runpy.run_path(str(ROOT / "scripts/verify-ios-native-vault.py"))["attachment"]
    ui_bytes = attachment(result, REQUIRED_TEST, "*creation-mode-ui*", 4096)
    verify_ui(json.loads(ui_bytes))
    (current / "ui-cases.json").write_bytes(ui_bytes)
    oracle = current / "account-oracle"
    run(["cargo", "run", "--locked", "-p", "vizor-vault-test-host", "--",
         "vault-account-context-qr-fixture", oracle], timeout=180)
    frame_count = len(json.loads((oracle / "frames.json").read_text())["frames"])
    account_protobuf = oracle / "account-export.pb"
    if not 1 <= frame_count <= 6 or not 1 <= account_protobuf.stat().st_size <= 2048:
        raise RuntimeError("Protected account-context fixture exceeds its source bounds")
    counts = json.loads(ui_bytes)["accountQrFrameCounts"]
    stage_pixels = {}
    for stage, count in zip(("created", "restarted", "restored"), counts):
        captures = current / stage
        captures.mkdir()
        stage_pixels[stage] = []
        for index in range(1, count + 1):
            pixels = attachment(result, REQUIRED_TEST, f"*creation-{stage}-account-sample-{index}_*.png", 16 * 1024 * 1024)
            if not pixels.startswith(b"\x89PNG\r\n\x1a\n"):
                raise RuntimeError("Actual account capture is not PNG")
            stage_pixels[stage].append(pixels)
            (captures / f"capture-{index - 1:03}.png").write_bytes(pixels)
    if stage_pixels["created"] != stage_pixels["restarted"]:
        raise RuntimeError("Generated account QR pixels changed across process restart")
    if counts[2] != frame_count:
        raise RuntimeError("Restored public account QR geometry differs from the independent oracle")
    restored = current / "restored"
    shutil.copyfile(oracle / "frames.json", restored / "frames.json")
    run(["swift", ROOT / "scripts/decode-qr-raster.swift", restored, "--indexed-account"], timeout=180)
    run(["cargo", "run", "--locked", "-p", "vizor-vault-test-host", "--", "verify-account-context-frames",
         restored / "decoded-frames.json", account_protobuf], timeout=180)
    if (data_path / "Documents/vault-app-e2e-signed-response.pb").exists():
        raise RuntimeError("Creation case unexpectedly produced a signing response")
    # The independent decoder and account oracle are source inputs too. Bind
    # their complete execution, rather than stopping the check at XCTest exit.
    if installed_identity() != expected or BASIC["identity"](bundle) != expected or \
            tree_hashes(runner) != runner_hashes or hashlib.sha256(selected.read_bytes()).hexdigest() != selected_hash or \
            source_identity() != source or run(["git", "rev-parse", "HEAD"]) != head:
        raise RuntimeError("Execution inputs changed during independent QR verification")
    report = {"schema": "vault.ios-create-mode-e2e.report.v1", "status": "pass",
              "head": head, "sourceHashes": source, "runId": run_id, "nonce": nonce,
              "buildCommand": command, "testCommand": test_command,
              "testManifestSha256": selected_hash, "testRunnerHashes": runner_hashes,
              "installedAppHashes": expected, "xcresult": str(result.relative_to(ROOT)),
              "syntheticCustodyOnly": True, "productionCreateExercised": True,
              "verified": CASES + ["generated account QR is pixel-identical across restart",
                                    "restored public QR matches the independent account oracle"],
              "notEstablished": ["system Keychain or OS authentication", "physical file protection",
                  "camera acquisition", "physical acceptance", "private Vizor integration"]}
    (current / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    shutil.copyfile(current / "report.json", output / "report.json")
    print("iOS generated-create/restart/public-restore app case passed; physical custody remains separate.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, StopIteration, subprocess.SubprocessError) as error:
        print(f"iOS creation-mode app case failed: {error}", file=sys.stderr)
        sys.exit(1)
