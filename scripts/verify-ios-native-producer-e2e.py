#!/usr/bin/env python3
"""Build and verify the isolated Testnet iOS native-producer app lane."""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import secrets
import shutil
import stat
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.chainapsis.seal.e2e"
RUNNER_PACKAGE = PACKAGE + ".uitests.xctrunner"
DESTINATION_TEST_BUNDLE = "__TESTHOST__/PlugIns/RunnerAppUITests.xctest"
TEST_ID = "AppFlowUITests/testNativeProducerSigningProfiles()"
CORPUS_TEST_ID = "AppFlowUITests/testNativeCorpusSigningProfiles()"
IMMEDIATE_TEST_ID = "AppFlowUITests/testNativeImmediateSigningProfiles()"
TEST_SELECTOR = "RunnerAppUITests/" + TEST_ID.removesuffix("()")
REPORT_SCHEMA = "seal.ios-native-producer-e2e.report.v1"
UI_SCHEMA = "seal.ios-native-producer-ui.v1"
PROFILES = ("maximum-no-change", "v5-external-sapling", "v5-owned-internal-sapling")
TESTNET_DEFINE = "U0VBTF9TSUdORVJfTkVUV09SSz10ZXN0bmV0"
FIXTURE_ROOT = ROOT / "fixtures/native-vault-producer"
FIXTURE_INDEX_SHA256 = "8909e290ceb07ab239a9e262505445c7c5f1fc5a2a7e77445aa43dba75554fa6"
FIXTURE_README_SHA256 = "b48e0ed382a1d1eec1a09c3a4cc889ae366cd52ca74787fca4f440cc10bc97f7"
MANIFESTS = {
    "maximum-no-change": (3997, "387a958c201579b1d3bcca4fc0df863642fece2b46e6dea58ffbe5e4ca7ac2eb"),
    "v5-external-sapling": (4162, "78164aee103f30ca54b00e8ab6aec2fbf9eea0e5d4557c7a05dc03edfa845d5d"),
    "v5-owned-internal-sapling": (4209, "d8f240ba927e82147518e6ece5b23f6aca864447188ab9f4871cc05b26931435"),
}
FIXTURE_FILES = {
    "maximum-no-change": {
        "account-pairing.cbor": (481, "bcb41bea0f45c2f0f00caf0940472f54d588fed566dd00e1bcce56d3cb83766a"),
        "compact.pczt": (2001, "a858ebca132d85b7035ae33498a080b59f1b6b16a5fb7e1580ec3be16c74641e"),
        "original.pczt": (7202, "d5fa64e3079debc76d147f2f9466335ea03709a874d3504afc9af8592309bcc9"),
        "request.cbor": (2052, "7bc7eeb0cc85b8aff8d9e9ee54159a4b5612318bd656ece865cbeebf41a89d89"),
    },
    "v5-external-sapling": {
        "account-pairing.cbor": (481, "bcb41bea0f45c2f0f00caf0940472f54d588fed566dd00e1bcce56d3cb83766a"),
        "compact.pczt": (3787, "9995e04e9c1fd48a570d940a950f26006e47d9c7bd9697ffefac8606e54e25c0"),
        "original.pczt": (6740, "ec605de390e159af5821f0823ce876bec6b173caf4c9d5bb4d31e87435d8d81f"),
        "request.cbor": (3930, "644f880578e405c6299207236939a4987a2c8642ab8ebe3869ce1572dcef20c3"),
    },
    "v5-owned-internal-sapling": {
        "account-pairing.cbor": (481, "bcb41bea0f45c2f0f00caf0940472f54d588fed566dd00e1bcce56d3cb83766a"),
        "compact.pczt": (3787, "69b2ad598aa744af095dcc3384a338d490528e0c9bb2c4421f2422d18d7ba6c4"),
        "original.pczt": (6740, "3ba7b541f3655758f61ea5982474c06452edf14fa5c1a46302f31c878a4eea11"),
        "request.cbor": (3930, "3e88e47d45542129c760b048dfab65a9fd644a4c4a194440ca3866ffc7495644"),
    },
}
EXPECTED_ACTIONS = [
    "restored-public-vault", "account-consent", "account-authenticated",
    "account-qr-visible", "account-hidden-home", "request-scanned",
    "review-authenticated", "review-visible", "slide-approved",
    "finish-authenticated", "response-visible", "response-hidden-home",
    "native-cleanup-captured",
]
REVIEW_KEYS = {
    "account_commitment", "action_counts", "consensus_branch_id", "conventional_fee_zat",
    "effect_hash", "expiry_height", "external_debit_zat", "external_payment_zat",
    "fee_overpay_zat", "fee_zat", "inputs", "network", "outputs", "pool_balances",
    "request_digest", "request_id", "required_signatures", "resource_usage", "review_hash",
    "schema_version", "scope", "shielded_sighash", "transaction_version",
}
SOURCE_PATHS = (
    "app/ios/Runner", "app/ios/AppE2E", "app/ios/RunnerAppUITests", "app/lib",
    "crates", "fixtures/native-vault-producer", "Cargo.toml", "Cargo.lock",
    "rust-toolchain.toml", "app/pubspec.yaml", "app/pubspec.lock",
    "app/ios/Runner.xcodeproj/project.pbxproj",
    "app/ios/Runner.xcodeproj/xcshareddata/xcschemes/RunnerAppE2E.xcscheme",
    "scripts/prepare-ios-app-e2e.py", "scripts/build-mobile-native.sh",
    "scripts/check-rng-backend.py",
    "scripts/decode-qr-raster.swift", "scripts/decode-qr-screenshot.swift",
    "scripts/verify-ios-native-producer-e2e.py",
    "scripts/test-verify-ios-native-producer-e2e.py",
)


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def artifact_path(path: Path) -> str:
    try:
        return str(path.absolute().relative_to(ROOT))
    except ValueError:
        return str(path.absolute())


def command(arguments, *, timeout=60) -> str:
    result = subprocess.run([str(item) for item in arguments], cwd=ROOT,
                            capture_output=True, text=True, timeout=timeout)
    if result.returncode:
        raise RuntimeError(f"{Path(str(arguments[0])).name} failed with exit {result.returncode}")
    return result.stdout.strip()


def regular_file_bytes(path: Path, maximum: int) -> bytes:
    descriptor = os.open(path, os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW)
    try:
        before = os.fstat(descriptor)
        if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 or not 0 < before.st_size <= maximum:
            raise RuntimeError(f"Invalid bounded regular file: {path}")
        with os.fdopen(descriptor, "rb", closefd=False) as stream:
            data = stream.read(maximum + 1)
        after = os.fstat(descriptor)
    finally:
        os.close(descriptor)
    if len(data) != before.st_size or len(data) > maximum or \
            (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns) != \
            (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns):
        raise RuntimeError(f"File changed while being collected: {path}")
    return data


def strict_json(path: Path, maximum: int):
    return json.loads(regular_file_bytes(path, maximum))


def tree_identity(root: Path) -> dict[str, str]:
    if not root.is_dir() or root.is_symlink():
        raise RuntimeError(f"Missing or unsafe artifact tree: {root}")
    entries = list(root.rglob("*"))
    if any(path.is_symlink() for path in entries):
        raise RuntimeError(f"Artifact tree contains a symlink: {root}")
    result = {str(path.relative_to(root)): sha256(path) for path in sorted(entries) if path.is_file()}
    if not result:
        raise RuntimeError(f"Artifact tree is empty: {root}")
    return result


def app_identity(bundle: Path) -> dict[str, str]:
    info = plistlib.loads(regular_file_bytes(bundle / "Info.plist", 1024 * 1024))
    if info.get("CFBundleIdentifier") != PACKAGE:
        raise RuntimeError("App artifact is outside the isolated bundle identity")
    return tree_identity(bundle)


def verify_fixture_contract(root: Path = FIXTURE_ROOT) -> dict[str, str]:
    if root.is_symlink() or not root.is_dir():
        raise RuntimeError("Native-producer fixture root is missing or unsafe")
    expected_names = {"INDEX.json", "README.md", *PROFILES}
    if {path.name for path in root.iterdir()} != expected_names:
        raise RuntimeError("Native-producer fixture root inventory changed")
    if sha256(root / "INDEX.json") != FIXTURE_INDEX_SHA256 or \
            sha256(root / "README.md") != FIXTURE_README_SHA256:
        raise RuntimeError("Native-producer INDEX or README digest changed")
    index = strict_json(root / "INDEX.json", 16 * 1024)
    if set(index) != {"fixtures", "schema", "source"} or \
            index["schema"] != "vizor.native-vault-matching-producer.index.v1" or \
            [item.get("fixture") for item in index["fixtures"]] != list(PROFILES):
        raise RuntimeError("Native-producer INDEX contract changed")
    indexed = {item["fixture"]: item.get("manifest") for item in index["fixtures"]}
    result = {"INDEX.json": FIXTURE_INDEX_SHA256, "README.md": FIXTURE_README_SHA256}
    for profile in PROFILES:
        directory = root / profile
        expected = {"manifest.json", *FIXTURE_FILES[profile]}
        if directory.is_symlink() or not directory.is_dir() or \
                {path.name for path in directory.iterdir()} != expected:
            raise RuntimeError(f"{profile} fixture inventory changed")
        manifest_size, manifest_hash = MANIFESTS[profile]
        if indexed[profile] != {"bytes": manifest_size, "path": "manifest.json", "sha256": manifest_hash}:
            raise RuntimeError(f"{profile} INDEX manifest binding changed")
        manifest_path = directory / "manifest.json"
        if manifest_path.stat().st_size != manifest_size or sha256(manifest_path) != manifest_hash:
            raise RuntimeError(f"{profile} manifest digest changed")
        manifest = strict_json(manifest_path, 16 * 1024)
        if manifest.get("fixture") != profile or manifest.get("network") != "testnet" or \
                manifest.get("synthetic_only") is not True or manifest.get("source") != index["source"]:
            raise RuntimeError(f"{profile} manifest binding changed")
        result[f"{profile}/manifest.json"] = manifest_hash
        for name, (size, digest) in FIXTURE_FILES[profile].items():
            path = directory / name
            if path.is_symlink() or path.stat().st_size != size or sha256(path) != digest:
                raise RuntimeError(f"{profile}/{name} digest changed")
            field = {"account-pairing.cbor": "account_pairing", "compact.pczt": "compact",
                     "original.pczt": "original", "request.cbor": "request"}[name]
            if manifest.get(field) != {"bytes": size, "path": name, "sha256": digest}:
                raise RuntimeError(f"{profile}/{name} manifest binding changed")
            result[f"{profile}/{name}"] = digest
    return result


def source_identity() -> dict[str, str]:
    names = command(["git", "ls-files", "-z", "-c", "-o", "--exclude-standard", "--", *SOURCE_PATHS]).split("\0")
    result = {}
    for name in sorted(set(names) - {""}):
        path = ROOT / name
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            raise RuntimeError(f"Source identity contains a non-regular file: {name}")
        result[name] = sha256(path)
    required = {"scripts/verify-ios-native-producer-e2e.py", "scripts/prepare-ios-app-e2e.py",
                "scripts/check-rng-backend.py",
                "app/ios/AppE2E/IOSNativeProducerE2E.swift",
                "app/ios/RunnerAppUITests/AppFlowUITests.swift"}
    if not required.issubset(result):
        raise RuntimeError("Native-producer source identity is incomplete")
    return result


def require_source_unchanged(head: str, identity: dict[str, str], fixtures: dict[str, str], phase: str) -> None:
    if command(["git", "rev-parse", "HEAD"]) != head or source_identity() != identity or \
            verify_fixture_contract() != fixtures:
        raise RuntimeError(f"Source or fixture identity changed during {phase}")


def inject_test_manifest(base: Path, destination: Path, *, corpus_descriptor: str | None = None) -> dict:
    manifest = plistlib.loads(regular_file_bytes(base, 8 * 1024 * 1024))
    if set(manifest) - {"__xctestrun_metadata__"} != {"RunnerAppUITests"}:
        raise RuntimeError("Unexpected iOS test-run target set")
    def relocate(value):
        if isinstance(value, str):
            return value.replace("__TESTROOT__", str(base.parent.absolute()))
        if isinstance(value, list):
            return [relocate(item) for item in value]
        if isinstance(value, dict):
            return {key: relocate(item) for key, item in value.items()}
        return value
    manifest = relocate(manifest)
    target = manifest["RunnerAppUITests"]
    for key in ("EnvironmentVariables", "TestingEnvironmentVariables", "UITargetAppEnvironmentVariables"):
        values = target.setdefault(key, {})
        for stale in ("SEAL_SIGNING_PROFILE", "SEAL_TWO_APP_NAMESPACE", "SEAL_ADOPTION_NETWORK", "SEAL_NATIVE_CORPUS_UI_DESCRIPTOR", "SEAL_NATIVE_PRODUCER_RUN_ID", "SEAL_NATIVE_PRODUCER_RUNTIME_NONCE"):
            values.pop(stale, None)
    if corpus_descriptor is not None:
        if not 0 < len(corpus_descriptor.encode("utf-8")) <= 96 * 1024:
            raise RuntimeError("Unbounded native corpus UI descriptor")
        for key in ("EnvironmentVariables", "TestingEnvironmentVariables"):
            target[key]["SEAL_NATIVE_CORPUS_UI_DESCRIPTOR"] = corpus_descriptor
    run_id = secrets.token_hex(32)
    nonce = secrets.token_hex(32)
    for key in ("EnvironmentVariables", "TestingEnvironmentVariables"):
        target[key]["SEAL_NATIVE_PRODUCER_RUN_ID"] = run_id
        target[key]["SEAL_NATIVE_PRODUCER_RUNTIME_NONCE"] = nonce
    target["UITargetAppCommandLineArguments"] = []
    if target.get("TestHostBundleIdentifier") != RUNNER_PACKAGE or \
            target.get("TestBundlePath") != DESTINATION_TEST_BUNDLE:
        raise RuntimeError("Unexpected native-producer test host or bundle path")
    target.pop("UseDestinationArtifacts", None)
    target.pop("TestBundleDestinationRelativePath", None)
    target.pop("UITargetAppBundleIdentifier", None)
    with destination.open("xb") as stream:
        plistlib.dump(manifest, stream)
    return target


def build_command(build: Path, destination: str, *, network: str = "testnet",
                  native_corpus: bool = False, native_immediate: bool = False) -> list[str | Path]:
    if network not in {"mainnet", "testnet"}:
        raise RuntimeError("Invalid compiled signer network")
    if native_corpus and native_immediate:
        raise RuntimeError("Only one native-producer corpus may be selected")
    define = base64.b64encode(f"SEAL_SIGNER_NETWORK={network}".encode()).decode("ascii")
    corpus_mode = "native-immediate" if native_immediate else "native-roundtrip" if native_corpus else "legacy"
    return [
        "xcodebuild", "-workspace", "app/ios/Runner.xcworkspace", "-scheme", "RunnerAppE2E",
        "-configuration", "Debug", "-sdk", "iphonesimulator", "-destination", destination,
        "-derivedDataPath", build, "CODE_SIGNING_ALLOWED=NO",
        "SEAL_APP_TEST_CONDITIONS=SEAL_APP_E2E", f"SEAL_APP_BUNDLE_IDENTIFIER={PACKAGE}",
        f"DART_DEFINES={define}", f"SEAL_NATIVE_PRODUCER_CORPUS={corpus_mode}",
        "-parallel-testing-enabled", "NO", "build-for-testing",
    ]


def build_lane(build: Path, current: Path, destination: str) -> dict:
    products = build / "Build/Products"
    if products.exists():
        for old in products.glob("RunnerAppE2E_*.xctestrun"):
            old.unlink()
    log_path = current / "build.log"
    with log_path.open("w") as log:
        subprocess.run([str(item) for item in build_command(build, destination)], cwd=ROOT,
                       stdout=log, stderr=subprocess.STDOUT, check=True, timeout=900)
    if "Built testnet native session library for aarch64-apple-ios-sim." not in log_path.read_text(errors="replace"):
        raise RuntimeError("Build log does not prove Testnet native feature selection")
    manifests = list(products.glob("RunnerAppE2E_*.xctestrun"))
    if len(manifests) != 1:
        raise RuntimeError("Expected one exact app test-run manifest")
    selected = current / "NativeProducer.xctestrun"
    target = inject_test_manifest(manifests[0], selected)
    app = products / "Debug-iphonesimulator/Runner.app"
    runner = products / "Debug-iphonesimulator/RunnerAppUITests-Runner.app"
    packaged = {}
    for profile in PROFILES:
        directory = app / "seal-app-e2e/native-producer" / profile
        names = {path.name for path in directory.iterdir()} if directory.is_dir() else set()
        if names != {"manifest.json", "account-pairing.cbor", "request-frames.json"}:
            raise RuntimeError(f"{profile} packaged fixture inventory changed")
        if sha256(directory / "manifest.json") != MANIFESTS[profile][1] or \
                sha256(directory / "account-pairing.cbor") != FIXTURE_FILES[profile]["account-pairing.cbor"][1]:
            raise RuntimeError(f"{profile} packaged fixture differs from the frozen source")
        frame_document = strict_json(directory / "request-frames.json", 96 * 1024)
        frames = frame_document.get("frames") if isinstance(frame_document, dict) else None
        if not isinstance(frames, list) or not 1 <= len(frames) <= 128 or \
                any(not isinstance(frame, str) or not frame.startswith("ur:") for frame in frames):
            raise RuntimeError(f"{profile} packaged request frames are invalid")
        packaged[profile] = {
            "manifestSha256": MANIFESTS[profile][1],
            "accountPairingBytes": FIXTURE_FILES[profile]["account-pairing.cbor"][0],
            "accountPairingSha256": FIXTURE_FILES[profile]["account-pairing.cbor"][1],
            "requestFramesSha256": sha256(directory / "request-frames.json"),
            "requestFrameCount": len(frames),
        }
    return {
        "appPath": app, "runnerPath": runner, "testRunPath": selected,
        "baseTestRunSha256": sha256(manifests[0]), "testRunSha256": sha256(selected),
        "installedAppHashes": app_identity(app), "testRunnerHashes": tree_identity(runner),
        "testBundlePath": target["TestBundlePath"],
        "runId": target["EnvironmentVariables"]["SEAL_NATIVE_PRODUCER_RUN_ID"],
        "runtimeNonce": target["EnvironmentVariables"]["SEAL_NATIVE_PRODUCER_RUNTIME_NONCE"],
        "packagedFixtures": packaged,
    }


def verify_test_result(summary: dict, tests: dict, simulator: str, *, test_id: str = TEST_ID) -> str:
    counts = {"failedTests": 0, "passedTests": 1, "skippedTests": 0, "expectedFailures": 0}
    if summary.get("result") != "Passed" or type(summary.get("totalTestCount")) is not int or summary["totalTestCount"] != 1:
        raise RuntimeError("The native-producer UI test did not pass exactly once")
    configurations = summary.get("devicesAndConfigurations")
    if not isinstance(configurations, list) or len(configurations) != 1:
        raise RuntimeError("Expected one native-producer UI test configuration")
    for record in (summary, configurations[0]):
        if any(type(record.get(key)) is not int or record[key] != value for key, value in counts.items()):
            raise RuntimeError("The native-producer UI test failed, was skipped, or is incomplete")
    devices = tests.get("devices")
    if not isinstance(devices, list) or len(devices) != 1:
        raise RuntimeError("Expected one native-producer UI test device")
    for device in (configurations[0].get("device", {}), devices[0]):
        if device.get("deviceId") != simulator or device.get("platform") != "iOS Simulator":
            raise RuntimeError("Native-producer result does not match the owned Simulator")
    cases = []
    def visit(nodes):
        for node in nodes:
            if node.get("nodeType") == "Test Case":
                cases.append(node)
            visit(node.get("children", []))
    visit(tests.get("testNodes", []))
    if len(cases) != 1 or cases[0].get("nodeIdentifier") != test_id or cases[0].get("result") != "Passed":
        raise RuntimeError("The required native-producer UI test was not the sole passing test")
    identifier = cases[0].get("nodeIdentifierURL")
    if not isinstance(identifier, str) or not identifier.startswith("test://com.apple.xcode/"):
        raise RuntimeError("Native-producer UI test has no exact result identifier URL")
    return identifier


def verify_ui_receipt(value: object, profile: str, *, run_id: str | None = None, runtime_nonce: str | None = None) -> tuple[int, int]:
    required = {"schema", "syntheticOnly", "profile", "actions", "accountQrFrames", "responseQrFrames", "terminalRoute", "runId", "runtimeNonce"}
    if not isinstance(value, dict) or set(value) != required or value["schema"] != UI_SCHEMA or \
            value["syntheticOnly"] is not True or value["profile"] != profile or value["terminalRoute"] != "locked-home":
        raise RuntimeError("Invalid native-producer UI receipt")
    if not _hex64(value["runId"]) or (run_id is not None and value["runId"] != run_id) or \
            not _hex64(value["runtimeNonce"]) or (runtime_nonce is not None and value["runtimeNonce"] != runtime_nonce):
        raise RuntimeError("Native-producer UI receipt belongs to another run")
    actions = value["actions"]
    expected = [{"sequence": index, "kind": "ui", "label": label}
                for index, label in enumerate(EXPECTED_ACTIONS, start=1)]
    if actions != expected:
        raise RuntimeError("Native-producer UI action ordering changed")
    counts = (value["accountQrFrames"], value["responseQrFrames"])
    if any(type(count) is not int or not 1 <= count <= 12 for count in counts):
        raise RuntimeError("Native-producer UI QR frame count is invalid")
    return counts


def _exact(value: object, keys: set[str], description: str) -> dict:
    if not isinstance(value, dict) or set(value) != keys:
        raise RuntimeError(f"Invalid native-producer {description} schema")
    return value


def _same_json(left: object, right: object) -> bool:
    if type(left) is not type(right):
        return False
    if isinstance(left, dict):
        return set(left) == set(right) and all(_same_json(left[key], right[key]) for key in left)
    if isinstance(left, list):
        return len(left) == len(right) and all(_same_json(a, b) for a, b in zip(left, right))
    return left == right


def _hex64(value: object) -> bool:
    return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{64}", value) is not None


def matrix_hashes(value: object, canonical: dict) -> list[dict]:
    frames = canonical.get("frames")
    if canonical.get("version") != 1 or not isinstance(frames, list) or not 1 <= len(frames) <= 12:
        raise RuntimeError("Invalid canonical native-producer matrices")
    expected = []
    for index, frame in enumerate(frames):
        if not isinstance(frame, dict) or set(frame) != {"index", "count", "size", "modules"} or \
                frame["index"] != index or frame["count"] != len(frames) or \
                type(frame["size"]) is not int or not isinstance(frame["modules"], str) or \
                len(frame["modules"].encode()) != frame["size"] * frame["size"]:
            raise RuntimeError("Invalid canonical native-producer matrix geometry")
        expected.append({"index": index, "count": len(frames), "size": frame["size"],
                         "modulesSha256": hashlib.sha256(frame["modules"].encode()).hexdigest()})
    if value != expected:
        raise RuntimeError("Native response matrices differ from the canonical response")
    return expected


def verify_scan_owner_order(events: list[dict], handle: str, frame_count: int) -> None:
    starts = [event for event in events if (event.get("kind"), event.get("label")) == ("scan", "started")]
    stops = [event for event in events if (event.get("kind"), event.get("label")) == ("camera", "stopped")]
    responses = [event for event in events if (event.get("kind"), event.get("label")) == ("scan", "response")]
    if len(starts) != 1 or len(stops) != 1 or len(responses) != frame_count or \
            starts[0].get("handle") != handle or stops[0].get("handle") != handle or \
            stops[0].get("wasRunning") is not True or stops[0].get("confirmed") is not True:
        raise RuntimeError("Native-producer scan changed owner or repeated its start/stop")
    start, stop = starts[0]["sequence"], stops[0]["sequence"]
    for ordinal, response in enumerate(responses, start=1):
        expected_status = "sharedSpendAccepted" if ordinal == frame_count else "incomplete"
        if response.get("ok") is not True or response.get("handle") != handle or \
                type(response.get("ordinal")) is not int or response["ordinal"] != ordinal or \
                response.get("status") != expected_status:
            raise RuntimeError("Native-producer scan response is foreign, duplicated or stale")
        position = response["sequence"]
        if not start < stop or (ordinal < frame_count and not start < position < stop) or \
                (ordinal == frame_count and not stop < position):
            raise RuntimeError("Native-producer terminal response must follow confirmed camera stop")


def verify_legacy_review(facts: dict, profile: str) -> None:
    manifest = strict_json(FIXTURE_ROOT / profile / "manifest.json", 16 * 1024)
    diagnostic = manifest["single_review_diagnostic"]
    if facts.get("account_commitment") != manifest["base_account_commitment"]:
        raise RuntimeError("Native-producer review uses another account commitment")
    for key in ("transaction_version", "external_payment_zat", "fee_zat", "external_debit_zat",
                "shielded_sighash", "effect_hash"):
        if facts.get(key) != diagnostic[key]:
            raise RuntimeError("Native-producer review differs from the frozen producer facts")
    pools = {"Ironwood": "ironwood", "Orchard": "orchard", "Sapling": "sapling"}
    roles = {"ExternalPayment": "external_payment", "OwnedInternal": "owned_internal"}
    actual_outputs = facts.get("outputs")
    output_keys = {"action_index", "address", "address_kind", "amount_zat", "memo_hex", "memo_kind",
                   "pool", "receiver_hex", "receiver_kind", "role"}
    if not isinstance(actual_outputs, list) or any(
            not isinstance(output, dict) or set(output) != output_keys for output in actual_outputs):
        raise RuntimeError("Native-producer review output schema changed")
    projected_outputs = [{key: output[key] for key in ("address", "amount_zat", "pool", "role")}
                         for output in actual_outputs]
    expected_outputs = [{
        "address": output["address"], "amount_zat": output["amount_zat"],
        "pool": pools[output["pool"]], "role": roles[output["role"]],
    } for output in diagnostic["outputs"]]
    if projected_outputs != expected_outputs:
        raise RuntimeError("Native-producer review outputs differ from the frozen producer facts")
    required = facts.get("required_signatures")
    expected_required = [{"action_index": item["action_index"], "pool": pools[item["pool"]]}
                         for item in diagnostic["required_signatures"]]
    if not isinstance(required, list) or any(
            not isinstance(item, dict) or set(item) != {"action_index", "pool"} for item in required) or \
            required != expected_required:
        raise RuntimeError("Native-producer required signatures differ from the frozen producer facts")



def verify_native_evidence(value: object, profile: str, packaged: dict,
                           canonical_matrices: dict, *, expected_network: str = "testnet",
                           expected_review: dict | None = None, expected_execution: dict | None = None) -> None:
    if expected_network not in {"mainnet", "testnet"}:
        raise RuntimeError("Invalid expected native signer network")
    evidence = _exact(value, {
        "schema", "syntheticCustodyOnly", "network", "profile", "fixture", "events",
        "snapshots", "pairing", "review", "response", "authentication", "execution",
    }, "evidence")
    if evidence["schema"] != "seal.ios-native-producer-app-e2e.v1" or \
            evidence["syntheticCustodyOnly"] is not True or evidence["network"] != expected_network or \
            evidence["profile"] != profile:
        raise RuntimeError("Native-producer evidence has the wrong profile or network")
    execution = _exact(evidence["execution"], {
        "schema", "runId", "runtimeNonce", "dataContainer", "directoryDevice", "directoryInode", "anchorSha256",
    }, "execution")
    if execution["schema"] != "seal.ios-native-producer-execution.v1" or not _hex64(execution["runId"]) or not _hex64(execution["runtimeNonce"]) or \
            not _hex64(execution["anchorSha256"]) or not isinstance(execution["dataContainer"], str) or \
            not Path(execution["dataContainer"]).is_absolute() or any(
                not isinstance(execution[key], str) or re.fullmatch(r"[0-9]{1,20}", execution[key]) is None
                for key in ("directoryDevice", "directoryInode")):
        raise RuntimeError("Invalid native-producer execution identity")
    if expected_execution is not None and execution != expected_execution:
        raise RuntimeError("Native-producer evidence belongs to another execution container")
    fixture = _exact(evidence["fixture"], {
        "manifestSha256", "accountPairingBytes", "accountPairingSha256", "requestFramesSha256",
    }, "fixture")
    if fixture != {key: packaged[key] for key in fixture}:
        raise RuntimeError("Native-producer evidence is not bound to the packaged fixture")

    pairing = _exact(evidence["pairing"], {
        "status", "bytes", "sha256", "fixtureBytes", "fixtureSha256", "exactMatch",
        "renderStatus", "displayBytes", "frameCount", "matrices",
    }, "pairing")
    if pairing["status"] != 0 or pairing["bytes"] != packaged["accountPairingBytes"] or \
            pairing["sha256"] != packaged["accountPairingSha256"] or \
            pairing["fixtureBytes"] != packaged["accountPairingBytes"] or \
            pairing["fixtureSha256"] != packaged["accountPairingSha256"] or \
            pairing["exactMatch"] is not True or pairing["renderStatus"] != 0 or \
            type(pairing["displayBytes"]) is not int or pairing["displayBytes"] <= 0 or \
            type(pairing["frameCount"]) is not int or not 1 <= pairing["frameCount"] <= 12 or \
            not isinstance(pairing["matrices"], list) or len(pairing["matrices"]) != pairing["frameCount"]:
        raise RuntimeError("Native-producer pairing export or rendering changed")
    for index, frame in enumerate(pairing["matrices"]):
        if not isinstance(frame, dict) or set(frame) != {"index", "count", "size", "modulesSha256"} or \
                frame["index"] != index or frame["count"] != pairing["frameCount"] or \
                type(frame["size"]) is not int or not 21 <= frame["size"] <= 117 or \
                not _hex64(frame["modulesSha256"]):
            raise RuntimeError("Invalid native-producer pairing matrices")

    review = _exact(evidence["review"], {
        "status", "bindingBytes", "reviewJsonBytes", "packetBytes", "binding", "json",
    }, "review")
    binding_names = ["handle", "requestId", "requestDigest", "accountCommitment",
                     "reviewHash", "effectHash", "shieldedSighash"]
    binding = review["binding"]
    facts = review["json"]
    if review["status"] != 0 or review["bindingBytes"] != 224 or \
            type(review["reviewJsonBytes"]) is not int or review["reviewJsonBytes"] <= 0 or \
            review["packetBytes"] != 224 + review["reviewJsonBytes"] or \
            not isinstance(binding, dict) or set(binding) != set(binding_names) or \
            any(not _hex64(binding[name]) for name in binding_names) or not isinstance(facts, dict) or \
            set(facts) != REVIEW_KEYS or facts.get("network") != expected_network or \
            facts.get("schema_version") != 2 or facts.get("scope") != {"kind": "single"}:
        raise RuntimeError("Native-producer review packet or binding changed")
    mapping = {"requestId": "request_id", "requestDigest": "request_digest",
               "accountCommitment": "account_commitment", "reviewHash": "review_hash",
               "effectHash": "effect_hash", "shieldedSighash": "shielded_sighash"}
    if any(binding[key] != facts.get(source) for key, source in mapping.items()):
        raise RuntimeError("Native-producer binding is not self-consistent")
    if expected_review is None:
        verify_legacy_review(facts, profile)
    else:
        if not isinstance(expected_review, dict) or set(expected_review) != REVIEW_KEYS or \
                not _same_json(facts, expected_review):
            raise RuntimeError("Native corpus review differs from the complete expected review")

    response = _exact(evidence["response"], {
        "bytes", "sha256", "render", "frameCount", "matrices", "cleanup",
    }, "response")
    if type(response["bytes"]) is not int or not 1 <= response["bytes"] <= 192 * 1024 or \
            not _hex64(response["sha256"]) or response["frameCount"] != len(canonical_matrices["frames"]):
        raise RuntimeError("Invalid native-producer response identity")
    render = _exact(response["render"], {
        "beforeStatus", "beforePhase", "renderStatus", "displayBytes", "afterStatus", "afterPhase",
    }, "response render")
    if render["beforeStatus"] != 0 or render["beforePhase"] != 8 or render["renderStatus"] != 0 or \
            type(render["displayBytes"]) is not int or render["displayBytes"] <= 0 or \
            render["afterStatus"] != 0 or render["afterPhase"] != 8:
        raise RuntimeError("Native-producer response lease did not render in phase 8")
    cleanup = _exact(response["cleanup"], {
        "phaseBeforeStatus", "phaseBefore", "phaseAfterStatus", "phaseAfter",
    }, "cleanup")
    if cleanup != {"phaseBeforeStatus": 0, "phaseBefore": 8, "phaseAfterStatus": 2, "phaseAfter": 0}:
        raise RuntimeError("Native-producer response owner was not retired exactly")
    matrix_hashes(response["matrices"], canonical_matrices)

    authentication = _exact(evidence["authentication"], {"presented", "resolved", "events"}, "authentication")
    expected_auth = []
    for sequence in range(1, 4):
        expected_auth += [{"sequence": sequence, "event": "presented"},
                          {"sequence": sequence, "event": "resolved", "source": "allow"}]
    if authentication != {"presented": 3, "resolved": 3, "events": expected_auth}:
        raise RuntimeError("Native-producer authentication count or ordering changed")

    snapshots = evidence["snapshots"]
    if not isinstance(snapshots, list) or [item.get("label") for item in snapshots] != \
            ["account", "review", "response", "complete"]:
        raise RuntimeError("Native-producer snapshots are missing, reordered, or duplicated")
    snapshot_keys = {"label", "protectedReads", "nativeCreations", "authPresented", "authResolved",
                     "scanCaptureCount", "cameraStopCount", "runtimeEventCount", "renderCount"}
    request_count = packaged["requestFrameCount"]
    expected_fixed = [(1, 1, 0, 0, 0, 0), (2, 2, request_count, 1, request_count + 1, 0),
                      (3, 3, request_count, 1, request_count + 1, 1),
                      (3, 3, request_count, 1, request_count + 2, 1)]
    for snapshot, (reads, auths, scans, stops, runtime_count, renders) in zip(snapshots, expected_fixed):
        _exact(snapshot, snapshot_keys, "snapshot")
        observed = (snapshot["protectedReads"], snapshot["authPresented"], snapshot["scanCaptureCount"],
                    snapshot["cameraStopCount"], snapshot["renderCount"])
        if snapshot["nativeCreations"] != 1 or snapshot["authResolved"] != auths or \
                snapshot["runtimeEventCount"] != runtime_count or \
                observed != (reads, auths, scans, stops, renders):
            raise RuntimeError("Native-producer snapshot counts changed")

    events = evidence["events"]
    if not isinstance(events, list) or not events or any(
            not isinstance(event, dict) or event.get("sequence") != index
            for index, event in enumerate(events, start=1)):
        raise RuntimeError("Native-producer event sequence is invalid")
    pairs = [(event.get("kind"), event.get("label")) for event in events]
    field_sets = {
        ("process", "prepared"): set(), ("scan", "started"): {"handle"},
        ("scan", "response"): {"ok", "status", "handle", "ordinal"},
        ("authentication", "presented"): {"authenticationSequence"},
        ("authentication", "resolved"): {"authenticationSequence", "source"},
        ("pairing", "exported"): {"bytes"}, ("pairing", "rendered"): {"frameCount"},
        ("camera", "stopped"): {"handle", "wasRunning", "confirmed"},
        ("review", "native"): {"bindingBytes", "reviewJsonBytes"},
        ("spend", "begun"): {"status"}, ("spend", "finished"): {"bytes"},
        ("spend", "rendered"): {"frameCount"},
        ("capture", "account"): set(), ("capture", "review"): set(),
        ("capture", "response"): set(), ("capture", "complete"): set(),
    }
    for event in events:
        pair = (event.get("kind"), event.get("label"))
        if pair[0] == "runtime":
            fields = {"id", "result"}
        else:
            fields = field_sets.get(pair)
        if fields is None or set(event) != {"sequence", "kind", "label", *fields}:
            raise RuntimeError("Native-producer event schema or kind changed")
    required_once = [
        ("process", "prepared"), ("pairing", "exported"), ("pairing", "rendered"),
        ("scan", "started"), ("camera", "stopped"), ("review", "native"),
        ("spend", "begun"), ("spend", "finished"), ("spend", "rendered"),
        *[("capture", label) for label in ("account", "review", "response", "complete")],
    ]
    if any(pairs.count(pair) != 1 for pair in required_once):
        raise RuntimeError("Native-producer lifecycle events are missing or duplicated")
    runtime = [event for event in events if event.get("kind") == "runtime"]
    runtime_phases = [event.get("label") for event in runtime]
    expected_runtime = ["scanProgress"] * (packaged["requestFrameCount"] - 1) + ["scanReady", "review", "revoked"]
    if runtime_phases != expected_runtime or len({event.get("id") for event in runtime}) != 1 or \
            not _hex64(runtime[0].get("id")) or \
            any(not isinstance(event.get("result"), dict) for event in runtime):
        raise RuntimeError("Native-producer operation owner did not reach review and exact revocation")
    for unique, event in enumerate(runtime[:packaged["requestFrameCount"] - 1], start=1):
        if set(event["result"]) != {"uniqueFragments", "expectedFragments", "remainingMs"} or \
                event["result"]["uniqueFragments"] != unique or \
                event["result"]["expectedFragments"] != packaged["requestFrameCount"] or \
                type(event["result"]["remainingMs"]) is not int or not 1 <= event["result"]["remainingMs"] <= 120_000:
            raise RuntimeError("Native-producer scan progress differs from the fixed request")
    # spend_api.rs grants REVIEW_TIMEOUT after scanReady and while reviewing.
    ready, runtime_review, revoked = runtime[-3:]
    if set(ready["result"]) != {"handle", "remainingMs"} or ready["result"]["handle"] != binding["handle"] or \
            type(ready["result"]["remainingMs"]) is not int or not 1 <= ready["result"]["remainingMs"] <= 300_000 or \
            set(runtime_review["result"]) != {"review", "binding", "remainingMs"} or \
            runtime_review["result"]["review"] != facts or runtime_review["result"]["binding"] != binding or \
            type(runtime_review["result"]["remainingMs"]) is not int or \
            not 1 <= runtime_review["result"]["remainingMs"] <= 300_000 or revoked["result"] != {}:
        raise RuntimeError("Native-producer runtime review or revocation differs from native evidence")
    verify_scan_owner_order(events, binding["handle"], packaged["requestFrameCount"])
    if next(event for event in events if (event.get("kind"), event.get("label")) == ("spend", "begun"))["status"] != 0:
        raise RuntimeError("Native-producer spend begin failed")
    captures = [pair[1] for pair in pairs if pair[0] == "capture"]
    if captures != ["account", "review", "response", "complete"] or ("spend", "abort") in pairs:
        raise RuntimeError("Native-producer capture or cleanup ordering changed")
    if snapshots[-1]["runtimeEventCount"] != len(runtime) or \
            snapshots[-1]["runtimeEventCount"] != snapshots[-2]["runtimeEventCount"] + 1:
        raise RuntimeError("Native-producer cleanup snapshot does not contain one final revocation")


def merge_decoded(parts: list[Path], destination: Path) -> None:
    frames = []
    for part in parts:
        value = strict_json(part, 16 * 1024)
        if set(value) != {"synthetic", "decoder", "width", "height", "frames"} or \
                value["synthetic"] is not True or not isinstance(value["frames"], list) or len(value["frames"]) != 1:
            raise RuntimeError("Screenshot decoder output changed")
        frames.extend(value["frames"])
    destination.write_text(json.dumps({"synthetic": True, "decoder": "macOS Vision actual app screenshots", "frames": frames}, sort_keys=True))


def screenshot_rows(rows: list[dict], profile: str, kind: str, count: int) -> list[dict]:
    prefix = f"native-producer-{profile}-{kind}-frame-"
    pattern = re.compile(rf"^{re.escape(prefix)}([0-9]{{3}})_0_[A-Fa-f0-9-]{{36}}\.png$")
    selected = []
    for row in rows:
        match = pattern.fullmatch(row.get("suggestedHumanReadableName", ""))
        if match:
            selected.append((int(match.group(1)), row))
    selected.sort(key=lambda item: item[0])
    if [index for index, _ in selected] != list(range(1, count + 1)) or any(
            row.get("isAssociatedWithFailure") is not False for _, row in selected):
        raise RuntimeError(f"Missing, failed, or reordered {profile} {kind} screenshots")
    return [row for _, row in selected]


def decode_screenshots(rows: list[dict], exported: Path, destination: Path,
                       label: str) -> tuple[Path, list[dict]]:
    destination.mkdir(parents=True, exist_ok=False)
    decoded = []
    receipts = []
    for index, row in enumerate(rows, start=1):
        name = row.get("exportedFileName")
        if not isinstance(name, str) or Path(name).name != name:
            raise RuntimeError(f"Unsafe {label} attachment name")
        pixels = regular_file_bytes(exported / name, 16 * 1024 * 1024)
        if not pixels.startswith(b"\x89PNG\r\n\x1a\n"):
            raise RuntimeError(f"{label} attachment is not PNG")
        screenshot = destination / f"frame-{index:03}.png"
        screenshot.write_bytes(pixels)
        part = destination / f"decoded-{index:03}.json"
        command(["swift", ROOT / "scripts/decode-qr-screenshot.swift", screenshot, part], timeout=180)
        decoded.append(part)
        receipts.append({"sha256": sha256(screenshot), "path": artifact_path(screenshot)})
    merged = destination / "decoded-frames.json"
    merge_decoded(decoded, merged)
    return merged, receipts


def collect_attachment_rows(result: Path, *, test_id: str = TEST_ID) -> tuple[Path, list[dict]]:
    exported = result.parent / "attachments-exported"
    command(["xcrun", "xcresulttool", "export", "attachments", "--path", result,
             "--test-id", test_id, "--output-path", exported], timeout=180)
    manifest = strict_json(exported / "manifest.json", 1024 * 1024)
    if not isinstance(manifest, list) or len(manifest) != 1 or manifest[0].get("testIdentifier") != test_id:
        raise RuntimeError("Native-producer attachments belong to another test")
    rows = manifest[0].get("attachments")
    if not isinstance(rows, list):
        raise RuntimeError("Native-producer attachment manifest is invalid")
    return exported, rows


def ui_receipt_row(rows: list[dict], profile: str) -> dict:
    pattern = re.compile(rf"^seal-ios-native-producer-ui-{re.escape(profile)}_0_[A-Fa-f0-9-]{{36}}\.json$")
    selected = [row for row in rows if pattern.fullmatch(row.get("suggestedHumanReadableName", ""))]
    if len(selected) != 1 or selected[0].get("isAssociatedWithFailure") is not False:
        raise RuntimeError(f"Missing, duplicated, or failed {profile} UI receipt")
    return selected[0]


def copy_attachment(row: dict, exported: Path, target: Path, maximum: int) -> bytes:
    name = row.get("exportedFileName")
    if not isinstance(name, str) or Path(name).name != name:
        raise RuntimeError("Unsafe native-producer attachment name")
    data = regular_file_bytes(exported / name, maximum)
    target.write_bytes(data)
    return data


def owned_simulator(identifier: str) -> None:
    resources = strict_json(ROOT / "artifacts/platform-test-resources.json", 64 * 1024)
    if resources.get("ios_simulator", {}).get("id") != identifier:
        raise RuntimeError("Simulator does not match this task's owned resource")
    devices = json.loads(command(["xcrun", "simctl", "list", "devices", "available", "--json"]))["devices"]
    matches = [device for values in devices.values() for device in values if device.get("udid") == identifier]
    if len(matches) != 1:
        raise RuntimeError("Owned Simulator is unavailable")
    if matches[0].get("state") == "Shutdown":
        command(["xcrun", "simctl", "boot", identifier], timeout=180)
    command(["xcrun", "simctl", "bootstatus", identifier, "-b"], timeout=180)


def require_artifact_identity(app: Path, installed: Path, runner: Path, test_run: Path,
                              expected_app: dict, expected_runner: dict,
                              expected_test_run: str, *, installed_runner: Path | None = None) -> None:
    if app_identity(installed) != expected_app or app_identity(app) != expected_app or \
            tree_identity(runner) != expected_runner or sha256(test_run) != expected_test_run or \
            (installed_runner is not None and tree_identity(installed_runner) != expected_runner):
        raise RuntimeError("App, runner, or test-run identity changed during execution")


def deploy_artifacts(app: Path, runner: Path, test_run: Path, simulator: str,
                     expected_app: dict, expected_runner: dict, expected_test_run: str) -> Path:
    manifest = plistlib.loads(regular_file_bytes(test_run, 8 * 1024 * 1024))
    target = manifest.get("RunnerAppUITests", {})
    if set(manifest) - {"__xctestrun_metadata__"} != {"RunnerAppUITests"} or \
            any(key in target for key in ("UseDestinationArtifacts", "TestBundleDestinationRelativePath", "UITargetAppBundleIdentifier")) or \
            target.get("TestHostBundleIdentifier") != RUNNER_PACKAGE or \
            target.get("TestHostPath") != str(runner.absolute()) or \
            target.get("UITargetAppPath") != str(app.absolute()) or \
            target.get("TestBundlePath") != DESTINATION_TEST_BUNDLE:
        raise RuntimeError("Native-producer XCTest must use the selected Simulator artifact paths")
    runner_info = plistlib.loads(regular_file_bytes(runner / "Info.plist", 1024 * 1024))
    if runner_info.get("CFBundleIdentifier") != RUNNER_PACKAGE:
        raise RuntimeError("UI runner is outside the isolated bundle identity")
    require_artifact_identity(app, app, runner, test_run, expected_app,
                              expected_runner, expected_test_run)
    for bundle in (app, runner):
        command(["xcrun", "simctl", "install", simulator, bundle], timeout=180)
    installed = Path(command(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "app"]))
    installed_runner = Path(command([
        "xcrun", "simctl", "get_app_container", simulator, RUNNER_PACKAGE, "app"]))
    require_artifact_identity(app, installed, runner, test_run, expected_app,
                              expected_runner, expected_test_run, installed_runner=installed_runner)
    return Path(command(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "data"]))


def execution_container(data: Path, run_id: str, runtime_nonce: str, profiles=PROFILES) -> dict:
    if not _hex64(run_id) or not _hex64(runtime_nonce) or not data.is_dir() or data.is_symlink():
        raise RuntimeError("Invalid native-producer execution container")
    attributes = data.stat()
    anchor = {"schema": "seal.ios-native-producer-execution.v1", "runId": run_id, "runtimeNonce": runtime_nonce,
              "dataContainer": str(data.resolve()), "directoryDevice": str(attributes.st_dev),
              "directoryInode": str(attributes.st_ino)}
    documents = data / "Documents"
    marker = documents / f"seal-ios-native-producer-{run_id}-execution.json"
    encoded = regular_file_bytes(marker, 4096)
    if json.loads(encoded) != anchor:
        raise RuntimeError("Native-producer execution container changed after the first app launch")
    expected = {**anchor, "anchorSha256": hashlib.sha256(encoded).hexdigest()}
    for profile in profiles:
        evidence = strict_json(documents / f"seal-ios-native-producer-{profile}.json", 512 * 1024)
        if evidence.get("profile") != profile or evidence.get("execution") != expected:
            raise RuntimeError("Native-producer execution container changed between profiles")
    return expected


def container_identity(data: Path) -> dict:
    if not data.is_dir() or data.is_symlink():
        raise RuntimeError("Missing or unsafe native-producer data container")
    attributes = data.stat()
    return {"path": str(data.resolve()), "device": str(attributes.st_dev), "inode": str(attributes.st_ino)}


def require_containers(anchors: dict) -> None:
    for identity in anchors.values():
        if container_identity(Path(identity["path"])) != identity:
            raise RuntimeError("Native-producer data container changed during execution")


def acknowledge_prelaunch(process, artifact: dict, simulator: str, current: Path, deadline: float) -> dict:
    run_id = artifact["runId"]
    if not _hex64(run_id):
        raise RuntimeError("Invalid native-producer run identifier")
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise RuntimeError("XCTest exited before its native-producer prelaunch barrier")
        runner_data = Path(command([
            "xcrun", "simctl", "get_app_container", simulator, RUNNER_PACKAGE, "data"], timeout=10))
        ready_path = runner_data / "Documents" / f"seal-native-producer-{run_id}-ready.json"
        if ready_path.exists() or ready_path.is_symlink():
            ready_bytes = regular_file_bytes(ready_path, 4096)
            ready = json.loads(ready_bytes)
            runner_anchor = container_identity(runner_data)
            if ready != {"schema": "seal.ios-native-producer-ready.v1", "runId": run_id,
                         "runnerDataContainer": runner_anchor["path"],
                         "directoryDevice": runner_anchor["device"], "directoryInode": runner_anchor["inode"]}:
                raise RuntimeError("Invalid native-producer prelaunch ready identity")
            installed = Path(command(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "app"]))
            installed_runner = Path(command([
                "xcrun", "simctl", "get_app_container", simulator, RUNNER_PACKAGE, "app"]))
            require_artifact_identity(artifact["appPath"], installed, artifact["runnerPath"], artifact["testRunPath"],
                                      artifact["installedAppHashes"], artifact["testRunnerHashes"], artifact["testRunSha256"],
                                      installed_runner=installed_runner)
            data = Path(command(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "data"]))
            anchors = {"app": container_identity(data), "runner": runner_anchor}
            for stale in (data / "Documents").glob("seal-ios-native-producer-*"):
                regular_file_bytes(stale, 512 * 1024)
                stale.unlink()
            require_containers(anchors)
            for role, package in (("app", PACKAGE), ("runner", RUNNER_PACKAGE)):
                selected_data = Path(command(["xcrun", "simctl", "get_app_container", simulator, package, "data"]))
                if container_identity(selected_data) != anchors[role]:
                    raise RuntimeError("Native-producer deployment changed before acknowledgement")
            if process.poll() is not None or time.monotonic() >= deadline:
                raise RuntimeError("Native-producer prelaunch barrier expired before acknowledgement")
            # Persist the pre-app-launch baseline before the atomic acknowledgement.
            (current / "prelaunch-ready.json").write_bytes(ready_bytes)
            (current / "deployment-anchor.json").write_text(json.dumps(anchors, sort_keys=True) + "\n")
            ack = runner_data / "Documents" / f"seal-native-producer-{run_id}-ack.json"
            pending = ack.with_suffix(".json.pending")
            if ack.exists() or ack.is_symlink():
                raise RuntimeError("Native-producer prelaunch acknowledgement already exists")
            with pending.open("xb") as stream:
                stream.write(json.dumps({"schema": "seal.ios-native-producer-ack.v1", "runId": run_id}).encode())
            pending.replace(ack)
            return anchors
        time.sleep(0.1)
    raise RuntimeError("Timed out waiting for the native-producer prelaunch barrier")


def await_execution_anchor(process, artifact: dict, simulator: str, current: Path,
                            prelaunch: dict, deadline: float) -> dict:
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise RuntimeError("XCTest exited before its fresh native-producer execution anchor")
        require_containers({"runner": prelaunch["runner"]})
        runner_data = Path(command(["xcrun", "simctl", "get_app_container", simulator, RUNNER_PACKAGE, "data"], timeout=10))
        if container_identity(runner_data) != prelaunch["runner"]:
            raise RuntimeError("Native-producer runner changed before the first app execution anchor")
        # The app explicitly blocks before fixture mutation until this fresh
        # native marker and the current managed-launch container are verified.
        data = Path(command(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "data"], timeout=10))
        documents = data / "Documents"
        ready = documents / f"seal-ios-native-producer-{artifact['runId']}-runtime-ready.json"
        if ready.exists() or ready.is_symlink():
            ready_bytes = regular_file_bytes(ready, 4096)
            execution = execution_container(data, artifact["runId"], artifact["runtimeNonce"], ())
            if json.loads(ready_bytes) != {"schema": "seal.ios-native-producer-runtime-ready.v1", "execution": execution}:
                raise RuntimeError("Invalid fresh native-producer runtime ready marker")
            anchors = {"app": container_identity(data), "runner": prelaunch["runner"]}
            installed = Path(command(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "app"]))
            installed_runner = Path(command(["xcrun", "simctl", "get_app_container", simulator, RUNNER_PACKAGE, "app"]))
            require_artifact_identity(artifact["appPath"], installed, artifact["runnerPath"], artifact["testRunPath"],
                                      artifact["installedAppHashes"], artifact["testRunnerHashes"], artifact["testRunSha256"],
                                      installed_runner=installed_runner)
            for role, package in (("app", PACKAGE), ("runner", RUNNER_PACKAGE)):
                selected = Path(command(["xcrun", "simctl", "get_app_container", simulator, package, "data"]))
                if container_identity(selected) != anchors[role]:
                    raise RuntimeError("Native-producer container changed while binding the first execution anchor")
            require_containers(anchors)
            if execution_container(data, artifact["runId"], artifact["runtimeNonce"], ()) != execution or \
                    regular_file_bytes(ready, 4096) != ready_bytes:
                raise RuntimeError("Native-producer runtime marker changed before acknowledgement")
            ack = documents / f"seal-ios-native-producer-{artifact['runId']}-runtime-ack.json"
            if ack.exists() or ack.is_symlink():
                raise RuntimeError("Native-producer runtime acknowledgement already exists")
            retained = {ready.name, f"seal-ios-native-producer-{artifact['runId']}-execution.json"}
            for stale in documents.glob("seal-ios-native-producer-*"):
                if stale.name not in retained:
                    regular_file_bytes(stale, 512 * 1024)
                    stale.unlink()
            if process.poll() is not None or time.monotonic() >= deadline:
                raise RuntimeError("Native-producer runtime barrier expired before acknowledgement")
            (current / "execution-anchor.json").write_text(json.dumps({
                "containers": anchors, "nativeExecution": execution,
                "managedFirstLaunchTransition": prelaunch["app"] != anchors["app"],
            }, sort_keys=True) + "\n")
            (current / "runtime-ready.json").write_bytes(ready_bytes)
            with ack.with_suffix(".json.pending").open("xb") as stream:
                stream.write(json.dumps({"schema": "seal.ios-native-producer-runtime-ack.v1", "runId": artifact["runId"],
                                         "runtimeNonce": artifact["runtimeNonce"], "anchorSha256": execution["anchorSha256"]}).encode())
            ack.with_suffix(".json.pending").replace(ack)
            return anchors
        time.sleep(0.1)
    raise RuntimeError("Timed out waiting for the fresh native-producer execution anchor")


def execute_ui_test(arguments: list, artifact: dict, simulator: str, current: Path) -> dict:
    deadline = time.monotonic() + 1800
    with (current / "test.log").open("w") as log:
        process = subprocess.Popen(arguments, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
        try:
            prelaunch = acknowledge_prelaunch(process, artifact, simulator, current, min(deadline, time.monotonic() + 90))
            anchors = await_execution_anchor(process, artifact, simulator, current, prelaunch,
                                              min(deadline, time.monotonic() + 90))
            while process.poll() is None:
                require_containers(anchors)
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise RuntimeError("Native-producer XCTest exceeded its execution deadline")
                try:
                    process.wait(timeout=min(0.25, remaining))
                except subprocess.TimeoutExpired:
                    pass
            if process.returncode != 0:
                raise RuntimeError(f"Native-producer XCTest failed with exit {process.returncode}")
            require_containers(anchors)
            return anchors
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)


def verify(args: argparse.Namespace) -> Path:
    if args.build_only and args.simulator is not None:
        raise RuntimeError("--build-only does not accept or inspect a Simulator")
    if not args.build_only and not args.simulator:
        raise RuntimeError("A task-owned --simulator is required for runtime verification")
    output = (args.output or ROOT / "artifacts/ios-native-producer-e2e").absolute()
    output.mkdir(parents=True, exist_ok=True)
    for stale in (output / "report.json", output / "report.json.pending"):
        stale.unlink(missing_ok=True)
    current = Path(tempfile.mkdtemp(prefix="run-", dir=output))
    build = output / "build"
    head = command(["git", "rev-parse", "HEAD"])
    sources = source_identity()
    fixtures = verify_fixture_contract()
    if not args.build_only:
        owned_simulator(args.simulator)
    destination = "generic/platform=iOS Simulator" if args.build_only else f"platform=iOS Simulator,id={args.simulator}"
    artifact = build_lane(build, current, destination)
    require_source_unchanged(head, sources, fixtures, "the Testnet build")
    if args.build_only:
        artifact = {key: value for key, value in artifact.items() if not key.endswith("Path")}
    else:
        artifact = run_lane(artifact, args.simulator, current)
        require_source_unchanged(head, sources, fixtures, "the Testnet app run")
    report = {
        "schema": REPORT_SCHEMA, "status": "built" if args.build_only else "pass",
        "buildOnly": args.build_only, "head": head, "sourceHashes": sources,
        "fixtureHashes": fixtures, "derivedData": artifact_path(build), "artifact": artifact,
        "verified": ([
            "one isolated Testnet RunnerAppE2E build produced exact app, UI runner, and xctestrun identities",
            "all three native-producer fixtures match the frozen INDEX, manifest, inventory, and byte hashes",
        ] if args.build_only else [
            "one focused UI test ran all three native-producer profiles in fresh app processes",
            "actual account and signed-response screenshots decoded to their exact canonical transports",
            "native responses preserve the original PCZT signature and effects with proof still pending",
            "each response was hidden and every native owner was cleaned before returning home",
        ]),
        "notEstablished": (["application UI/runtime native-producer scenarios were not executed"] if args.build_only else []) + [
            "proof completion, final transaction extraction, or chain acceptance",
            "real OS authentication or Keychain protection", "physical camera or device custody", "Mainnet behavior",
        ],
    }
    report_path = current / "report.json"
    report_path.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    pending = output / "report.json.pending"
    pending.write_bytes(report_path.read_bytes())
    pending.replace(output / "report.json")
    return output / "report.json"


def verify_pairing_transport(profile: str, decoded: Path, *, corpus_case=None) -> None:
    arguments = ["cargo", "run", "--locked", "-p", "seal-test-host", "--"]
    if corpus_case is None:
        arguments += ["verify-pairing-context-frames", decoded, FIXTURE_ROOT / profile / "account-pairing.cbor"]
    else:
        arguments += ["verify-native-corpus-pairing-frames", corpus_case.identifier, decoded]
    command(arguments, timeout=180)


def run_lane(artifact: dict, simulator: str, current: Path, *, corpus_cases=(), expected_reviews=None,
             corpus_provider=None) -> dict:
    if corpus_provider is not None and corpus_cases:
        raise RuntimeError("Use one explicit corpus provider")
    by_case = (corpus_provider.by_case if corpus_provider is not None
               else {case.identifier: case for case in corpus_cases})
    profiles_to_run = tuple(by_case) if by_case else PROFILES
    test_id = corpus_provider.test_id if corpus_provider is not None else CORPUS_TEST_ID if corpus_cases else TEST_ID
    test_selector = "RunnerAppUITests/" + test_id.removesuffix("()")
    app = artifact["appPath"]
    runner = artifact["runnerPath"]
    test_run = artifact["testRunPath"]
    expected_app = artifact["installedAppHashes"]
    expected_runner = artifact["testRunnerHashes"]
    expected_test_run = artifact["testRunSha256"]
    data = deploy_artifacts(app, runner, test_run, simulator, expected_app,
                            expected_runner, expected_test_run)
    documents = data / "Documents"
    for stale in documents.glob("seal-ios-native-producer-*"):
        if stale.is_file() and not stale.is_symlink():
            stale.unlink()
        else:
            raise RuntimeError("Unsafe stale native-producer evidence path")
    result = current / "NativeProducer.xcresult"
    anchors = execute_ui_test([
        "xcodebuild", "test-without-building", "-xctestrun", str(test_run),
        "-destination", f"platform=iOS Simulator,id={simulator}", "-parallel-testing-enabled", "NO",
        "-only-testing:" + test_selector, "-collect-test-diagnostics", "never",
        "-resultBundlePath", str(result),
    ], artifact, simulator, current)
    summary = json.loads(command(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result]))
    tests = json.loads(command(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", result]))
    identifier_url = (verify_test_result(summary, tests, simulator, test_id=test_id) if by_case
                      else verify_test_result(summary, tests, simulator))
    installed_after = Path(command(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "app"]))
    installed_runner_after = Path(command([
        "xcrun", "simctl", "get_app_container", simulator, RUNNER_PACKAGE, "app"]))
    require_artifact_identity(app, installed_after, runner, test_run, expected_app,
                              expected_runner, expected_test_run, installed_runner=installed_runner_after)
    data_after = Path(command(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "data"]))
    runner_data_after = Path(command(["xcrun", "simctl", "get_app_container", simulator, RUNNER_PACKAGE, "data"]))
    if container_identity(data_after) != anchors["app"] or container_identity(runner_data_after) != anchors["runner"]:
        raise RuntimeError("Native-producer data container changed during execution")
    execution = execution_container(data_after, artifact["runId"], artifact["runtimeNonce"], profiles_to_run)
    documents = data_after / "Documents"
    exported, rows = collect_attachment_rows(result, test_id=test_id)
    profiles = []
    for profile in profiles_to_run:
        profile_output = current / profile
        profile_output.mkdir()
        receipt_row = ui_receipt_row(rows, profile)
        receipt_path = profile_output / "ui-receipt.json"
        receipt = json.loads(copy_attachment(receipt_row, exported, receipt_path, 64 * 1024))
        account_count, response_count = verify_ui_receipt(receipt, profile, run_id=artifact["runId"], runtime_nonce=artifact["runtimeNonce"])
        account_rows = screenshot_rows(rows, profile, "account", account_count)
        response_rows = screenshot_rows(rows, profile, "signed-response", response_count)
        account_decoded, account_captures = decode_screenshots(
            account_rows, exported, profile_output / "account-screenshots", f"{profile} account")
        response_decoded, response_captures = decode_screenshots(
            response_rows, exported, profile_output / "response-screenshots", f"{profile} response")

        case = by_case.get(profile)
        if corpus_provider is None:
            verify_pairing_transport(profile, account_decoded, corpus_case=case)
        else:
            corpus_provider.verify_pairing(case, account_decoded)
        response_source = documents / f"seal-ios-native-producer-{profile}-response.cbor"
        response = profile_output / "response.cbor"
        response.write_bytes(regular_file_bytes(response_source, 192 * 1024))
        qr = profile_output / "canonical-response-qr"
        if case is None:
            command(["cargo", "run", "--locked", "-p", "seal-test-host", "--bin",
                     "verify_native_producer_spend_response", "--", profile, response], timeout=180)
            command(["cargo", "run", "--locked", "-p", "seal-test-host", "--",
                     "native-producer-response-qr-fixture", profile, response, qr], timeout=180)
            matrix_root = qr
            verify_frames_command = "verify-native-producer-response-frames"
        elif corpus_provider is None:
            from ios_native_corpus import (decode_frames, commitment, same_json, INDEX_SHA256, PRODUCER_COMMIT)
            command(["cargo", "run", "--locked", "-p", "seal-test-host", "--",
                     "native-corpus-response-qr-fixture", profile, response, qr], timeout=180)
            response_bytes = regular_file_bytes(response, 192 * 1024)
            metadata = strict_json(qr / "manifest.json", 16 * 1024)
            expected_metadata = {
                "schema": "vizor.native-corpus-response-fixture.v1", "case": profile, "network": case.network,
                "source": {"producer_commit": PRODUCER_COMMIT, "corpus_index_sha256": INDEX_SHA256},
                "response": commitment(response_bytes),
                "signature_count": len(expected_reviews[profile]["required_signatures"]),
                "proof_or_finalization_verified": False,
            }
            if not same_json(metadata, expected_metadata) or regular_file_bytes(qr / "response.cbor", 192 * 1024) != response_bytes:
                raise RuntimeError("Fresh corpus response authorization metadata changed")
            matrix_root = qr / "response-qr"
            decode_frames(regular_file_bytes(matrix_root / "frames.json", 96 * 1024), "NativeCorpusSigningResponse", 400, 12)
            verify_frames_command = "verify-native-corpus-response-frames"
        else:
            matrix_root = corpus_provider.prepare_response(case, response, qr, expected_reviews[profile])
            verify_frames_command = None
        canonical_matrices = strict_json(matrix_root / "expected-matrices.json", 512 * 1024)
        canonical_frames = strict_json(matrix_root / "frames.json", 128 * 1024).get("frames")
        if not isinstance(canonical_frames, list) or len(canonical_frames) != response_count:
            raise RuntimeError(f"{profile} response screenshot count differs from the canonical transport")
        proof_finalization = None
        if corpus_provider is None:
            command(["cargo", "run", "--locked", "-p", "seal-test-host", "--",
                     verify_frames_command, profile, response_decoded, response], timeout=180)
        else:
            proof_finalization = corpus_provider.verify_response_frames(
                case, response_decoded, response, profile_output)

        evidence_source = documents / f"seal-ios-native-producer-{profile}.json"
        evidence_path = profile_output / "native-evidence.json"
        evidence_bytes = regular_file_bytes(evidence_source, 512 * 1024)
        evidence_path.write_bytes(evidence_bytes)
        evidence = json.loads(evidence_bytes)
        if case is None:
            verify_native_evidence(evidence, profile, artifact["packagedFixtures"][profile], canonical_matrices,
                                   expected_execution=execution)
        else:
            verify_native_evidence(evidence, profile, artifact["packagedFixtures"][profile], canonical_matrices,
                                  expected_network=case.network, expected_review=expected_reviews[profile],
                                  expected_execution=execution)
        if evidence["response"]["bytes"] != response.stat().st_size or \
                evidence["response"]["sha256"] != sha256(response) or \
                evidence["pairing"]["frameCount"] != account_count:
            raise RuntimeError(f"{profile} native evidence differs from actual response or QR captures")
        profile_record = {
            "profile": profile, "uiReceiptSha256": sha256(receipt_path),
            "nativeEvidenceSha256": sha256(evidence_path), "responseSha256": sha256(response),
            "accountScreenshots": account_captures, "responseScreenshots": response_captures,
            "decodedAccountFrames": artifact_path(account_decoded),
            "decodedResponseFrames": artifact_path(response_decoded),
        }
        if proof_finalization is not None:
            profile_record["proofFinalization"] = proof_finalization
        profiles.append(profile_record)
    final_data = Path(command(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "data"]))
    require_containers(anchors)
    if container_identity(final_data) != anchors["app"] or execution_container(final_data, artifact["runId"], artifact["runtimeNonce"], profiles_to_run) != execution:
        raise RuntimeError("Native-producer app data container changed during collection")
    shutil.rmtree(exported)
    return {**{key: value for key, value in artifact.items() if not key.endswith("Path")},
            "xcresult": artifact_path(result), "testIdentifierURL": identifier_url,
            "preTestDataContainer": str(data), "executionAnchors": anchors, "execution": execution, "profiles": profiles}


def parse_args(argv=None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-only", action="store_true")
    parser.add_argument("--simulator")
    parser.add_argument("--output", type=Path)
    return parser.parse_args(argv)


def main(argv=None) -> None:
    try:
        report = verify(parse_args(argv))
        print("iOS native-producer artifacts built." if '"status": "built"' in report.read_text()
              else "iOS native-producer app flow passed.")
        print(f"Evidence: {report}")
    except (OSError, RuntimeError, ValueError, KeyError, subprocess.SubprocessError, json.JSONDecodeError) as error:
        print(f"iOS native-producer verification failed: {error}", file=sys.stderr)
        raise SystemExit(1)


if __name__ == "__main__":
    main()
