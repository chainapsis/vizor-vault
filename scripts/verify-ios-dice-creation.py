#!/usr/bin/env python3
"""Validate the iOS synthetic dice-UI evidence contract.

The adapter now uses a genuinely generated backup draft, so the former public
account QR oracle no longer applies. The runtime selector stays deferred until
it has an independent oracle for the generated account; direct-C tests remain
the production dice-mixing evidence.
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
import time

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.keplr.vizor.vault.e2e"
REQUIRED_TEST = "AppFlowUITests/testSuccessfulDiceCreationWithPublicUIAdapter()"
TEST_SELECTOR = "RunnerAppUITests/" + REQUIRED_TEST.removesuffix("()")
CASES = ["diceSelector", "basePreviousRoundTrip", "fixedDiceControls", "undo",
         "generatedWalletBackup", "backupConfirmation", "protectedCommit",
         "createdSetupMetadata", "accountQr"]
BASIC = None


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def source_identity():
    files = []
    for directory in ("app/ios/Runner", "app/ios/AppE2E", "app/ios/RunnerAppUITests",
                      "app/lib", "app/assets", "crates", "fixtures/native-vault"):
        files.extend(path for path in (ROOT / directory).rglob("*") if path.is_file())
    files.extend(ROOT / name for name in (
        ".fvmrc", "Cargo.toml", "Cargo.lock", "rust-toolchain.toml", "app/pubspec.yaml",
        "app/pubspec.lock", "app/ios/Runner.xcodeproj/project.pbxproj",
        "app/ios/Runner.xcodeproj/xcshareddata/xcschemes/RunnerAppE2E.xcscheme",
        "scripts/verify-ios-app.py", "scripts/prepare-ios-app-e2e.py",
        "scripts/verify-ios-native-vault.py", "scripts/decode-qr-raster.swift",
        "scripts/read-fixture-network.py", "scripts/verify-ios-dice-creation.py",
        "scripts/test-verify-ios-dice-creation.py"))
    return {str(path.relative_to(ROOT)): sha(path) for path in sorted(set(files))}


def load_checked_helper(path, expected_hash):
    verify_file_hashes({path: expected_hash})
    loaded = runpy.run_path(str(path))
    verify_file_hashes({path: expected_hash})
    return loaded


def inject_manifest(original, destination, run_id, nonce):
    if destination.exists() or original.parent != destination.parent:
        raise RuntimeError("Selected manifest must be new and beside the build manifest")
    if not all(re.fullmatch(r"[0-9a-f]{64}", value) for value in (run_id, nonce)):
        raise RuntimeError("Invalid dice-creation run identity")
    manifest = plistlib.loads(original.read_bytes())
    if set(manifest) - {"__xctestrun_metadata__"} != {"RunnerAppUITests"}:
        raise RuntimeError("Unexpected app test targets")
    target = manifest["RunnerAppUITests"]
    for key in ("EnvironmentVariables", "TestingEnvironmentVariables", "UITargetAppEnvironmentVariables"):
        env = {name: value for name, value in target.get(key, {}).items() if not name.startswith("VAULT_")}
        if key != "UITargetAppEnvironmentVariables":
            env.update(VAULT_IOS_DICE_RUN_ID=run_id, VAULT_IOS_DICE_NONCE=nonce)
        target[key] = env
    target["UITargetAppCommandLineArguments"] = []
    target["OnlyTestIdentifiers"] = [REQUIRED_TEST.removesuffix("()")]
    destination.write_bytes(plistlib.dumps(manifest, sort_keys=True))


def verify_native(record, run_id, nonce):
    keys = {"schema", "syntheticCustodyOnly", "runId", "nonce", "draftSource",
            "productionDiceMixExercised", "systemKeychainExercised", "createCalls",
            "diceCount", "finishCalls", "storeCommits", "protectedReads", "removals",
            "authenticationEvents", "addressCaptures"}
    if not isinstance(record, dict) or set(record) != keys or \
            record["schema"] != "vault.ios-dice-create-app.v1" or \
            record["syntheticCustodyOnly"] is not True or record["runId"] != run_id or \
            record["nonce"] != nonce:
        raise RuntimeError("Missing or stale native dice-creation evidence")
    if record["productionDiceMixExercised"] is not False or \
            record["systemKeychainExercised"] is not False or \
            record["draftSource"] != "native generated draft behind synthetic dice roll-count observations":
        raise RuntimeError("The synthetic dice UI lane misstates its generated draft or custody scope")
    expected = {"createCalls": 1, "diceCount": 50, "finishCalls": 1,
                "storeCommits": 1, "protectedReads": 1, "removals": 0}
    if any(type(record[key]) is not int or record[key] != value for key, value in expected.items()):
        raise RuntimeError("Unexpected native dice, commit, read, or removal count")
    if record["addressCaptures"] != []:
        raise RuntimeError("Unexpected address operation in dice creation")
    if record["authenticationEvents"] != [
            {"sequence": 1, "event": "presented"},
            {"sequence": 1, "event": "resolved", "source": "allow"}]:
        raise RuntimeError("Account export did not receive one distinct test authentication")


def verify_ui(record):
    keys = {"schema", "syntheticCustodyOnly", "publicFinalVector",
            "productionDiceMixExercised", "basePageCounts", "walletPageCounts",
            "diceRollsBeforeMix", "challengePositions", "accountQrFrames",
            "setupOrigin", "cases"}
    if not isinstance(record, dict) or set(record) != keys or \
            record["schema"] != "vault.ios-dice-create-ui.v1" or \
            record["syntheticCustodyOnly"] is not True or \
            record["publicFinalVector"] is not False or \
            record["productionDiceMixExercised"] is not False or \
            record["setupOrigin"] != "created" or record["cases"] != CASES:
        raise RuntimeError("Missing dice-creation UI stages or incorrect scope")
    for key in ("basePageCounts", "walletPageCounts"):
        if record[key] != [24] or any(type(value) is not int for value in record[key]):
            raise RuntimeError("The native grid did not contain exactly 24 words")
    if type(record["diceRollsBeforeMix"]) is not int or record["diceRollsBeforeMix"] != 50:
        raise RuntimeError("The minimum physical-roll UI sequence was not completed")
    positions = record["challengePositions"]
    if not isinstance(positions, list) or len(positions) != 3 or \
            any(type(value) is not int or not 1 <= value <= 24 for value in positions) or \
            len(set(positions)) != 3:
        raise RuntimeError("Three distinct native backup positions were not confirmed")
    if type(record["accountQrFrames"]) is not int or not 1 <= record["accountQrFrames"] <= 6:
        raise RuntimeError("Account QR frame count is outside the display policy")


def tree_hashes(directory):
    if not directory.is_dir() or any(path.is_symlink() for path in directory.rglob("*")):
        raise RuntimeError("Missing or linked evidence tree")
    result = {str(path.relative_to(directory)): sha(path)
              for path in sorted(directory.rglob("*")) if path.is_file()}
    if not result:
        raise RuntimeError("Empty test runner")
    return result


def tree_diff(expected, observed):
    return {name: {"expected": expected.get(name), "observed": observed.get(name)}
            for name in sorted(set(expected) | set(observed))
            if expected.get(name) != observed.get(name)}


def settle_tree_hashes(directory, *, interval=1.0, timeout=10.0, record=None,
                       sample=tree_hashes, sleep=time.sleep, monotonic=time.monotonic):
    """Wait for two consecutive content-identical snapshots of a result tree."""
    def persist():
        if record is not None:
            record.write_text(json.dumps({
                "schema": "vault.ios-dice-xcresult-stabilization.v1",
                "intervalSeconds": interval, "timeoutSeconds": timeout,
                "samples": history,
            }, indent=2, sort_keys=True) + "\n")

    deadline = monotonic() + timeout
    previous = sample(directory)
    history = [{"sample": 1, "hashes": previous, "deltaFromPrevious": {}}]
    persist()
    while True:
        if monotonic() >= deadline:
            raise RuntimeError("Test result did not settle before the verification deadline")
        sleep(interval)
        observed = sample(directory)
        difference = tree_diff(previous, observed)
        history.append({"sample": len(history) + 1, "hashes": observed,
                        "deltaFromPrevious": difference})
        persist()
        if monotonic() >= deadline:
            raise RuntimeError("Test result did not settle before the verification deadline")
        if not difference:
            return observed, history
        previous = observed


def require_tree_unchanged(label, directory, expected, diagnostic):
    observed = tree_hashes(directory)
    difference = tree_diff(expected, observed)
    if difference:
        diagnostic.write_text(json.dumps({"schema": "vault.ios-dice-input-mismatch.v1",
                                          "input": label, "diff": difference},
                                         indent=2, sort_keys=True) + "\n")
        raise RuntimeError(f"{label} changed during final dice verification")


def copy_analysis_tree(source, destination, expected):
    if destination.exists():
        raise RuntimeError("Analysis result destination already exists")
    shutil.copytree(source, destination)
    observed = tree_hashes(destination)
    difference = tree_diff(expected, observed)
    if difference:
        raise RuntimeError("Analysis result copy differs from the sealed raw result")
    return observed


def validate_analysis_derivation(raw, analysis):
    difference = tree_diff(raw, analysis)
    for name, change in difference.items():
        if name != "database.sqlite3" or change["expected"] is not None:
            raise RuntimeError(f"Unexpected analysis result change: {name}")
    return difference


def verify_file_hashes(expected):
    for path, expected_hash in expected.items():
        if not path.is_file() or sha(path) != expected_hash:
            raise RuntimeError(f"Verification input changed: {path.name}")


def publish_checked_report(path, report, revalidate):
    """Atomically publish the one authoritative run receipt after final checks."""
    encoded = json.dumps(report, indent=2, sort_keys=True) + "\n"
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(mode="w", dir=path.parent,
                                         prefix=".dice-create-report-", delete=False) as stream:
            temporary = Path(stream.name)
            stream.write(encoded)
        revalidate()
        temporary.replace(path)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def main():
    global BASIC
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--simulator", required=True)
    args = parser.parse_args()
    raise RuntimeError(
        "Dice creation UI selector is deferred: its generated account has no independent QR oracle")
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    source = source_identity()
    basic_path = ROOT / "scripts/verify-ios-app.py"
    BASIC = load_checked_helper(basic_path, source["scripts/verify-ios-app.py"])
    run = BASIC["run"]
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

    output = ROOT / "artifacts/ios-dice-creation-e2e"
    output.mkdir(parents=True, exist_ok=True)
    current = Path(tempfile.mkdtemp(prefix="run-", dir=output))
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
    selected = products / ("dice-create-" + nonce + ".xctestrun")
    inject_manifest(test_runs[0], selected, run_id, nonce)
    selected_hash = sha(selected)
    runner = products / "Debug-iphonesimulator/RunnerAppUITests-Runner.app"
    runner_hashes = tree_hashes(runner)
    runner_record = current / "test-runner-before.json"
    runner_record.write_text(json.dumps(runner_hashes, indent=2, sort_keys=True) + "\n")
    runner_record_hash = sha(runner_record)
    bundle = products / "Debug-iphonesimulator/Runner.app"
    expected_app = BASIC["identity"](bundle)
    run(["xcrun", "simctl", "install", args.simulator, bundle])

    def installed_identity():
        path = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "app"]))
        return BASIC["identity"](path)
    if installed_identity() != expected_app:
        raise RuntimeError("Installed isolated app differs from the build")

    result = current / "DiceCreation.xcresult"
    test_command = ["xcodebuild", "test-without-building", "-xctestrun", str(selected),
                    "-destination", f"platform=iOS Simulator,id={args.simulator}",
                    "-parallel-testing-enabled", "NO", "-only-testing:" + TEST_SELECTOR,
                    "-collect-test-diagnostics", "never", "-resultBundlePath", str(result)]
    with (current / "test.log").open("w") as log:
        subprocess.run(test_command, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT,
                       check=True, timeout=1200)
    result_record = current / "xcresult-stabilization.json"
    result_hashes, _ = settle_tree_hashes(result, record=result_record)
    result_record_hash = sha(result_record)
    require_tree_unchanged("Raw test result", result, result_hashes,
                           current / "raw-xcresult-copy-mismatch.json")
    analysis_result = current / "DiceCreation.analysis.xcresult"
    analysis_initial_hashes = copy_analysis_tree(result, analysis_result, result_hashes)
    require_tree_unchanged("Raw test result after analysis copy", result, result_hashes,
                           current / "raw-xcresult-post-copy-mismatch.json")
    summary = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "summary",
                              "--path", analysis_result]))
    tests = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "tests",
                            "--path", analysis_result]))
    BASIC["verify_test_result"](summary, tests, args.simulator, REQUIRED_TEST)
    (current / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    (current / "tests.json").write_text(json.dumps(tests, indent=2) + "\n")

    data_path = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, PACKAGE, "data"]))
    native_path = data_path / "Documents/vault-dice-create.json"
    if native_path.is_symlink() or not 1 <= native_path.stat().st_size <= 64 * 1024:
        raise RuntimeError("Missing or oversized native dice receipt")
    native_receipt_hash = sha(native_path)
    native = json.loads(native_path.read_text())
    verify_native(native, run_id, nonce)
    shutil.copyfile(native_path, current / "native.json")
    attachment_path = ROOT / "scripts/verify-ios-native-vault.py"
    attachment = load_checked_helper(
        attachment_path, source["scripts/verify-ios-native-vault.py"])["attachment"]
    ui_bytes = attachment(analysis_result, REQUIRED_TEST, "*dice-creation-ui*", 4096)
    (current / "ui-cases.json").write_bytes(ui_bytes)
    ui_receipt_hash = sha(current / "ui-cases.json")
    verify_ui(json.loads(ui_bytes))

    oracle = current / "pairing-oracle"
    run(["cargo", "run", "--locked", "-p", "vault-test-host", "--",
         "vault-pairing-context-qr-fixture", oracle], timeout=180)
    host = ROOT / "target/debug/vault-test-host"
    native = ROOT / "app/ios/Native/iphonesimulator/libvault_mobile.a"
    if not host.is_file() or not native.is_file():
        raise RuntimeError("Missing native or host verification binary")
    host_hash, native_hash = sha(host), sha(native)
    oracle_hashes = tree_hashes(oracle)
    frame_count = len(json.loads((oracle / "frames.json").read_text())["frames"])
    if frame_count != json.loads(ui_bytes)["accountQrFrames"]:
        raise RuntimeError("Captured account QR frame count differs from the independent oracle")
    captures = current / "account-qr"
    captures.mkdir()
    shutil.copyfile(oracle / "frames.json", captures / "frames.json")
    for index in range(1, frame_count + 1):
        pixels = attachment(analysis_result, REQUIRED_TEST,
                            f"*dice-created-account-{index}*", 16 * 1024 * 1024)
        if not pixels.startswith(b"\x89PNG\r\n\x1a\n"):
            raise RuntimeError("Actual account capture is not PNG")
        (captures / f"frame-{index - 1:03}.png").write_bytes(pixels)
    capture_inputs = tree_hashes(captures)
    run(["swift", ROOT / "scripts/decode-qr-raster.swift", captures], timeout=180)
    decoded_hash = sha(captures / "decoded-frames.json")
    run([host, "verify-pairing-context-frames", captures / "decoded-frames.json",
         oracle / "pairing-context.cbor"], timeout=180)

    analysis_stabilization_record = current / "xcresult-analysis-stabilization.json"
    analysis_hashes, _ = settle_tree_hashes(
        analysis_result, record=analysis_stabilization_record)
    analysis_stabilization_hash = sha(analysis_stabilization_record)
    analysis_difference = validate_analysis_derivation(result_hashes, analysis_hashes)
    analysis_record = current / "xcresult-analysis.json"
    analysis_record.write_text(json.dumps({
        "schema": "vault.ios-dice-xcresult-analysis.v1",
        "initialHashes": analysis_initial_hashes,
        "finalHashes": analysis_hashes,
        "rawToFinalAnalysisDiff": analysis_difference,
    }, indent=2, sort_keys=True) + "\n")
    analysis_record_hash = sha(analysis_record)

    immutable_files = {
        selected: selected_hash, native: native_hash, host: host_hash,
        native_path: native_receipt_hash, current / "native.json": native_receipt_hash,
        current / "ui-cases.json": ui_receipt_hash,
        captures / "decoded-frames.json": decoded_hash,
        runner_record: runner_record_hash, result_record: result_record_hash,
        analysis_stabilization_record: analysis_stabilization_hash,
        analysis_record: analysis_record_hash,
    }
    immutable_files.update({oracle / name: digest for name, digest in oracle_hashes.items()})
    immutable_files.update({captures / name: digest for name, digest in capture_inputs.items()})
    final_inputs = {
        "nativeArchive": native_hash, "hostVerifier": host_hash,
        "nativeReceipt": native_receipt_hash, "uiReceipt": ui_receipt_hash,
        "oracleFiles": oracle_hashes, "capturedQrInputs": capture_inputs,
        "decodedFrames": decoded_hash, "xcresultFiles": result_hashes,
        "analysisXcresultFiles": analysis_hashes,
        "rawToFinalAnalysisDiff": analysis_difference,
        "testRunnerBefore": runner_record_hash,
        "xcresultStabilization": result_record_hash,
        "analysisXcresultStabilization": analysis_stabilization_hash,
        "xcresultAnalysis": analysis_record_hash}
    report = {"schema": "vault.ios-dice-create-e2e.report.v1", "status": "pass",
              "head": head, "sourceHashes": source, "runId": run_id, "nonce": nonce,
              "buildCommand": command, "testCommand": test_command,
              "testManifestSha256": selected_hash, "testRunnerHashes": runner_hashes,
              "installedAppHashes": expected_app,
              "xcresult": str(result.relative_to(ROOT)),
              "analysisXcresult": str(analysis_result.relative_to(ROOT)),
              "finalInputs": final_inputs, "syntheticCustodyOnly": True,
              "publicFinalVector": False, "productionDiceMixExercised": False,
              "verified": CASES,
              "notEstablished": ["production dice mixing in this UI lane", "physical dice quality",
                  "system Keychain or OS authentication", "camera acquisition", "physical acceptance"]}
    def revalidate_final_inputs():
        if source_identity() != source or run(["git", "rev-parse", "HEAD"]) != head:
            raise RuntimeError("Source changed during final dice verification")
        if BASIC["identity"](bundle) != expected_app or installed_identity() != expected_app:
            raise RuntimeError("Built or installed app changed during final dice verification")
        require_tree_unchanged("Test runner", runner, runner_hashes,
                               current / "test-runner-mismatch.json")
        require_tree_unchanged("Raw test result", result, result_hashes,
                               current / "raw-xcresult-mismatch.json")
        require_tree_unchanged("Analysis test result", analysis_result, analysis_hashes,
                               current / "analysis-xcresult-mismatch.json")
        verify_file_hashes(immutable_files)

    publish_checked_report(current / "report.json", report, revalidate_final_inputs)
    print("iOS dice creation app case passed; direct-C mixing evidence is separate.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        print(f"iOS dice creation app case failed: {error}", file=sys.stderr)
        sys.exit(1)
