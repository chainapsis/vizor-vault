#!/usr/bin/env python3
"""Build and verify the isolated iOS network-adoption Flutter/native lane."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.chainapsis.seal.e2e"
TEST_ID = "AppFlowUITests/testNetworkAdoptionFlow()"
TEST_SELECTOR = "RunnerAppUITests/" + TEST_ID.removesuffix("()")
EVIDENCE_SCHEMA = "seal.ios-network-adoption-e2e.v1"
UI_SCHEMA = "seal.ios-network-adoption-ui.v1"
REPORT_SCHEMA = "seal.ios-network-adoption-e2e.report.v1"
LEGACY_MARKER = "5345414c455850000001030000000000"
MAINNET_ADOPTED_MARKER = "5345414c455850000002030101000000"
TESTNET_CREATED_MARKER = "5345414c455850000002030200000000"
CORRUPT_MARKER = "a5" * 16
LEGACY_SHA256 = "803210917e50d9b32dad660a900217a8fb43f15588f433ae1fea583bca3c40be"
ADOPTED_SHA256 = "efa5603bfae3787e4154918663fd8356e8b4bd2ddddc856b41fe094124383931"
CORRUPT_LEGACY_SHA256 = "6b30f9fe63ff86b60e25df39d3de8964724fe75c1beb5f593c57617c33cd9c25"
HEX_64 = re.compile(r"[0-9a-f]{64}")
HEX_MARKER = re.compile(r"[0-9a-f]{32}")

SCENARIOS = {
    "mainnet": (
        "consent-cancel", "auth-denied", "background-consent", "background-auth",
        "success", "postcommit", "foreign", "corrupt-marker", "corrupt-record",
    ),
    "testnet": ("reverse", "unadoptable"),
}
DEFINES = {
    "mainnet": "U0VBTF9TSUdORVJfTkVUV09SSz1tYWlubmV0",
    "testnet": "U0VBTF9TSUdORVJfTkVUV09SSz10ZXN0bmV0",
}
EVENT_KINDS = {"process", "keychain", "fault", "guard"}
EVENT_LABELS = {
    "process": {"fresh", "resume"},
    "keychain": {
        "protected-read-started", "protected-read-completed", "protected-read-rejected",
        "added-bound-mainnet", "legacy-retired", "deleted-bound-mainnet",
    },
    "fault": {"postcommit-marker-swap"},
    "guard": {
        "export-vault_adoption_uncertain", "review-vault_adoption_uncertain",
        "phrase-vault_adoption_uncertain", "adoption-vault_adoption_uncertain",
    },
}
SNAPSHOT_LABELS = {"prepared", "sheet", "terminal", "blocked", "complete", "resumed"}
FORMS = {
    "absent", "legacy", "bound-mainnet-adopted", "bound-mainnet-created",
    "bound-testnet-adopted", "bound-testnet-created", "corrupt", "unavailable",
}
IDENTITIES = {"legacy-testnet", "bound-mainnet", "bound-testnet"}
UI_EXPECTATIONS = {
    "foreign": (["blocked-without-consent-or-key-access", "snapshot-terminal"], "blocked"),
    "reverse": (["blocked-without-consent-or-key-access", "snapshot-terminal"], "blocked"),
    "unadoptable": (["blocked-without-consent-or-key-access", "snapshot-terminal"], "blocked"),
    "corrupt-marker": (["blocked-without-consent-or-key-access", "snapshot-terminal"], "blocked"),
    "consent-cancel": ([
        "adoption-required", "native-consent-before-key-access", "snapshot-sheet",
        "native-cancel", "adoption-cancelled", "snapshot-terminal",
    ], "adoption-required"),
    "background-consent": ([
        "adoption-required", "native-consent-before-key-access", "snapshot-sheet",
        "background-before-consent", "adoption-cancelled", "snapshot-terminal",
    ], "adoption-required"),
    "auth-denied": ([
        "adoption-required", "native-consent-before-key-access", "snapshot-sheet",
        "native-confirm", "authentication-denied", "adoption-denied", "snapshot-terminal",
    ], "adoption-required"),
    "background-auth": ([
        "adoption-required", "native-consent-before-key-access", "snapshot-sheet",
        "native-confirm", "delayed-authentication-scheduled", "background-during-key-access",
        "adoption-cancelled", "snapshot-terminal",
    ], "adoption-required"),
    "success": ([
        "adoption-required", "native-consent-before-key-access", "snapshot-sheet",
        "native-confirm", "authentication-allowed", "locked-home", "snapshot-complete",
    ], "locked-home"),
    "corrupt-record": ([
        "adoption-required", "native-consent-before-key-access", "snapshot-sheet",
        "native-confirm", "authentication-allowed", "corrupt-record-refused", "snapshot-terminal",
    ], "adoption-required"),
    "postcommit": ([
        "adoption-required", "native-consent-before-key-access", "snapshot-sheet",
        "native-confirm", "authentication-allowed", "postcommit-blocked", "snapshot-blocked",
        "process-restarted", "reconciliation-required", "snapshot-resumed",
        "native-reconciliation-consent", "native-finish", "reconciliation-authentication-allowed",
        "locked-home", "snapshot-complete",
    ], "locked-home"),
}
SOURCE_PATHS = (
    "app/ios/Runner", "app/ios/AppE2E", "app/ios/RunnerAppUITests", "app/lib",
    "crates", "Cargo.toml", "Cargo.lock", "rust-toolchain.toml",
    "app/pubspec.yaml", "app/pubspec.lock", "app/ios/Runner.xcodeproj/project.pbxproj",
    "app/ios/Runner.xcodeproj/xcshareddata/xcschemes/RunnerAppE2E.xcscheme",
    "scripts/verify-ios-network-adoption-e2e.py", "scripts/prepare-ios-app-e2e.py",
    "scripts/test-verify-ios-network-adoption-e2e.py",
    "scripts/build-mobile-native.sh", "scripts/read-signer-network.py",
)


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def artifact_path(path: Path) -> str:
    absolute = path.absolute()
    try:
        return str(absolute.relative_to(ROOT))
    except ValueError:
        return str(absolute)


def command(arguments, *, timeout=60, environment=None) -> str:
    result = subprocess.run(
        [str(item) for item in arguments], cwd=ROOT, capture_output=True, text=True,
        timeout=timeout, env=environment,
    )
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
    identity = {str(path.relative_to(root)): sha256(path) for path in sorted(entries) if path.is_file()}
    if not identity:
        raise RuntimeError(f"Artifact tree is empty: {root}")
    return identity


def app_identity(bundle: Path) -> dict[str, str]:
    info = plistlib.loads(regular_file_bytes(bundle / "Info.plist", 1024 * 1024))
    if info.get("CFBundleIdentifier") != PACKAGE:
        raise RuntimeError("App artifact is outside the isolated bundle identity")
    return tree_identity(bundle)


def source_identity() -> dict[str, str]:
    names = command(["git", "ls-files", "-z", "-c", "-o", "--exclude-standard", "--", *SOURCE_PATHS]).split("\0")
    result = {}
    for name in sorted(set(names) - {""}):
        path = ROOT / name
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            raise RuntimeError(f"Source identity contains a non-regular file: {name}")
        result[name] = sha256(path)
    required = {
        "scripts/verify-ios-network-adoption-e2e.py",
        "app/ios/AppE2E/IOSNetworkAdoptionE2E.swift",
        "app/ios/RunnerAppUITests/AppFlowUITests.swift",
    }
    if not required.issubset(result):
        raise RuntimeError("Network-adoption source identity is incomplete")
    return result


def require_source_unchanged(head: str, identity: dict[str, str], phase: str) -> None:
    if command(["git", "rev-parse", "HEAD"]) != head or source_identity() != identity:
        raise RuntimeError(f"Source identity changed during {phase}")


def inject_test_manifest(base: Path, destination: Path, network: str) -> dict:
    if network not in SCENARIOS:
        raise RuntimeError("Unsupported network-adoption build network")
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
    for key in ("EnvironmentVariables", "TestingEnvironmentVariables"):
        values = target.setdefault(key, {})
        for stale in ("SEAL_SIGNING_PROFILE", "SEAL_TWO_APP_NAMESPACE", "SEAL_ADOPTION_NETWORK"):
            values.pop(stale, None)
        values["SEAL_ADOPTION_NETWORK"] = network
    for key in ("UITargetAppEnvironmentVariables",):
        values = target.setdefault(key, {})
        for stale in ("SEAL_SIGNING_PROFILE", "SEAL_TWO_APP_NAMESPACE", "SEAL_ADOPTION_NETWORK"):
            values.pop(stale, None)
    target["UITargetAppCommandLineArguments"] = []
    with destination.open("xb") as stream:
        plistlib.dump(manifest, stream)
    return target


def build_command(network: str, build: Path, destination: str) -> list[str | Path]:
    if network not in DEFINES:
        raise RuntimeError("Unsupported network-adoption build network")
    return [
        "xcodebuild", "-workspace", "app/ios/Runner.xcworkspace", "-scheme", "RunnerAppE2E",
        "-configuration", "Debug", "-sdk", "iphonesimulator", "-destination", destination,
        "-derivedDataPath", build, "CODE_SIGNING_ALLOWED=NO",
        "SEAL_APP_TEST_CONDITIONS=SEAL_APP_E2E", f"SEAL_APP_BUNDLE_IDENTIFIER={PACKAGE}",
        f"DART_DEFINES={DEFINES[network]}", "-parallel-testing-enabled", "NO", "build-for-testing",
    ]


def build_lane(network: str, build: Path, current: Path, destination: str) -> dict:
    products = build / "Build/Products"
    if products.exists():
        for old in products.glob("RunnerAppE2E_*.xctestrun"):
            old.unlink()
    log_path = current / f"build-{network}.log"
    with log_path.open("w") as log:
        subprocess.run(
            [str(item) for item in build_command(network, build, destination)], cwd=ROOT,
            stdout=log, stderr=subprocess.STDOUT, check=True, timeout=900,
        )
    log_text = log_path.read_text(errors="replace")
    expected_line = f"Built {network} native session library for aarch64-apple-ios-sim."
    if expected_line not in log_text:
        raise RuntimeError(f"Build log does not prove the {network} native feature selection")
    manifests = list(products.glob("RunnerAppE2E_*.xctestrun"))
    if len(manifests) != 1:
        raise RuntimeError("Expected one exact app test-run manifest")
    selected = current / f"NetworkAdoption-{network}.xctestrun"
    target = inject_test_manifest(manifests[0], selected, network)
    app = products / "Debug-iphonesimulator/Runner.app"
    runner = products / "Debug-iphonesimulator/RunnerAppUITests-Runner.app"
    return {
        "network": network,
        "appPath": app,
        "runnerPath": runner,
        "testRunPath": selected,
        "baseTestRunSha256": sha256(manifests[0]),
        "testRunSha256": sha256(selected),
        "installedAppHashes": app_identity(app),
        "testRunnerHashes": tree_identity(runner),
        "testBundlePath": target.get("TestBundlePath"),
    }


def verify_test_result(summary: dict, tests: dict, simulator: str) -> str:
    counts = {"failedTests": 0, "passedTests": 1, "skippedTests": 0, "expectedFailures": 0}
    if summary.get("result") != "Passed" or type(summary.get("totalTestCount")) is not int or \
            summary["totalTestCount"] != 1:
        raise RuntimeError("The network-adoption UI test did not pass exactly once")
    configurations = summary.get("devicesAndConfigurations")
    if not isinstance(configurations, list) or len(configurations) != 1:
        raise RuntimeError("Expected one network-adoption UI test configuration")
    for record in (summary, configurations[0]):
        if any(type(record.get(key)) is not int or record[key] != value for key, value in counts.items()):
            raise RuntimeError("The network-adoption UI test failed, was skipped, or is incomplete")
    devices = tests.get("devices")
    if not isinstance(devices, list) or len(devices) != 1:
        raise RuntimeError("Expected one network-adoption UI test device")
    for device in (configurations[0].get("device", {}), devices[0]):
        if device.get("deviceId") != simulator or device.get("platform") != "iOS Simulator":
            raise RuntimeError("Network-adoption result does not match the owned Simulator")
    cases = []

    def visit(nodes):
        for node in nodes:
            if node.get("nodeType") == "Test Case":
                cases.append(node)
            visit(node.get("children", []))

    visit(tests.get("testNodes", []))
    if len(cases) != 1 or cases[0].get("nodeIdentifier") != TEST_ID or cases[0].get("result") != "Passed":
        raise RuntimeError("The required network-adoption UI test was not the sole passing test")
    identifier_url = cases[0].get("nodeIdentifierURL")
    if not isinstance(identifier_url, str) or not identifier_url.startswith("test://com.apple.xcode/"):
        raise RuntimeError("Network-adoption UI test has no exact result identifier URL")
    return identifier_url


def _exact_dict(value, keys: set[str], description: str) -> dict:
    if not isinstance(value, dict) or set(value) != keys:
        raise RuntimeError(f"Invalid {description} schema")
    return value


def _integer(value, description: str) -> int:
    if type(value) is not int or value < 0:
        raise RuntimeError(f"Invalid {description}")
    return value


def verify_fixture(value: object) -> None:
    fixture = _exact_dict(value, {"legacySha256", "adoptedSha256", "sameEntropy", "account0"}, "fixture")
    if fixture != {
        "legacySha256": LEGACY_SHA256, "adoptedSha256": ADOPTED_SHA256,
        "sameEntropy": True, "account0": True,
    }:
        raise RuntimeError("Network-adoption evidence does not use the exact public account-0 fixtures")


def verify_record(value: object) -> None:
    record = _exact_dict(
        value, {"identity", "size", "sha256", "matchesPublicFixture", "protectionValid"}, "record",
    )
    identity = record["identity"]
    expected_hash = ADOPTED_SHA256 if identity == "bound-mainnet" else LEGACY_SHA256
    if identity not in IDENTITIES or type(record["size"]) is not int or record["size"] != 80 or \
            not isinstance(record["sha256"], str) or HEX_64.fullmatch(record["sha256"]) is None or \
            type(record["matchesPublicFixture"]) is not bool or type(record["protectionValid"]) is not bool:
        raise RuntimeError("Invalid network-adoption record evidence")
    if record["matchesPublicFixture"] is True and record["sha256"] != expected_hash:
        raise RuntimeError("Record claims the public fixture under a different digest")
    if identity != "legacy-testnet" and record["matchesPublicFixture"] is not True:
        raise RuntimeError("Bound network record differs from its exact public fixture")
    if record["protectionValid"] is not True:
        raise RuntimeError("Synthetic Keychain record fell below the required protection floor")


def verify_snapshot(value: object) -> None:
    snapshot = _exact_dict(
        value,
        {"label", "inventory", "inspectionCode", "form", "markerHex", "records", "fixture", "counts"},
        "snapshot",
    )
    if snapshot["label"] not in SNAPSHOT_LABELS or not isinstance(snapshot["inventory"], str) or \
            not snapshot["inventory"] or \
            (snapshot["inspectionCode"] is not None and not isinstance(snapshot["inspectionCode"], str)) or \
            snapshot["form"] not in FORMS or \
            (snapshot["markerHex"] is not None and
             (not isinstance(snapshot["markerHex"], str) or HEX_MARKER.fullmatch(snapshot["markerHex"]) is None)):
        raise RuntimeError("Invalid network-adoption snapshot values")
    records = snapshot["records"]
    if not isinstance(records, list):
        raise RuntimeError("Invalid network-adoption record list")
    for record in records:
        verify_record(record)
    tags = [record["identity"] for record in records]
    if tags != sorted(tags) or len(tags) != len(set(tags)):
        raise RuntimeError("Network-adoption identities are duplicated or unordered")
    verify_fixture(snapshot["fixture"])
    counts = _exact_dict(
        snapshot["counts"], {"adds", "deletes", "inventoryReads", "protectedReads", "authentications"},
        "snapshot count",
    )
    for key, count in counts.items():
        _integer(count, f"snapshot {key} count")


def _snapshot_by_label(evidence: dict, label: str) -> dict:
    matches = [snapshot for snapshot in evidence["snapshots"] if snapshot["label"] == label]
    if len(matches) != 1:
        raise RuntimeError(f"Scenario requires one exact {label} snapshot")
    return matches[0]


def _record_map(snapshot: dict) -> dict[str, dict]:
    return {record["identity"]: record for record in snapshot["records"]}


def verify_scenario_semantics(evidence: dict) -> None:
    scenario = evidence["scenario"]
    labels_by_scenario = {
        "foreign": ["prepared", "terminal"],
        "reverse": ["prepared", "terminal"],
        "unadoptable": ["prepared", "terminal"],
        "corrupt-marker": ["prepared", "terminal"],
        "consent-cancel": ["prepared", "sheet", "terminal"],
        "background-consent": ["prepared", "sheet", "terminal"],
        "auth-denied": ["prepared", "sheet", "terminal"],
        "background-auth": ["prepared", "sheet", "terminal"],
        "corrupt-record": ["prepared", "sheet", "terminal"],
        "success": ["prepared", "sheet", "complete"],
        "postcommit": ["prepared", "sheet", "blocked", "resumed", "complete"],
    }
    labels = [snapshot["label"] for snapshot in evidence["snapshots"]]
    if labels != labels_by_scenario[scenario]:
        raise RuntimeError("Network-adoption snapshots are missing, reordered, or substituted")

    expected_event_pairs = {
        "consent-cancel": [], "background-consent": [], "foreign": [],
        "corrupt-marker": [], "reverse": [], "unadoptable": [],
        "auth-denied": [
            ("keychain", "protected-read-started"),
            ("keychain", "protected-read-rejected"),
        ],
        "background-auth": [
            ("keychain", "protected-read-started"),
            ("keychain", "protected-read-rejected"),
        ],
        "corrupt-record": [
            ("keychain", "protected-read-started"),
            ("keychain", "protected-read-completed"),
        ],
        "success": [
            ("keychain", "protected-read-started"),
            ("keychain", "protected-read-completed"),
            ("keychain", "added-bound-mainnet"),
            ("keychain", "protected-read-started"),
            ("keychain", "protected-read-completed"),
            ("keychain", "legacy-retired"),
        ],
        "postcommit": [
            ("keychain", "protected-read-started"),
            ("keychain", "protected-read-completed"),
            ("keychain", "added-bound-mainnet"),
            ("keychain", "protected-read-started"),
            ("keychain", "protected-read-completed"),
            ("fault", "postcommit-marker-swap"),
            ("guard", "export-vault_adoption_uncertain"),
            ("guard", "review-vault_adoption_uncertain"),
            ("guard", "phrase-vault_adoption_uncertain"),
            ("guard", "adoption-vault_adoption_uncertain"),
            ("process", "resume"),
            ("keychain", "protected-read-started"),
            ("keychain", "protected-read-completed"),
            ("keychain", "legacy-retired"),
        ],
    }
    event_pairs = [(event["kind"], event["label"]) for event in evidence["events"]]
    if event_pairs != [("process", "fresh"), *expected_event_pairs[scenario]]:
        raise RuntimeError("Network-adoption scenario events are missing, reordered, or substituted")

    prepared = _snapshot_by_label(evidence, "prepared")
    records = _record_map(prepared)
    if scenario != "corrupt-record" and any(
            record["matchesPublicFixture"] is not True for record in prepared["records"]):
        raise RuntimeError("Scenario did not start from its exact public record fixture")
    if any(prepared["counts"][key] != 0 for key in ("adds", "deletes", "protectedReads", "authentications")):
        raise RuntimeError("Prepared adoption state already performed protected work or mutation")
    if scenario in {"consent-cancel", "auth-denied", "background-consent", "background-auth", "success", "postcommit", "corrupt-record"}:
        if prepared["form"] != "legacy" or prepared["markerHex"] != LEGACY_MARKER or \
                set(records) != {"legacy-testnet"} or prepared["inventory"] != "adoptionRequired":
            raise RuntimeError("Mainnet legacy scenario did not start from exact adoption-required custody")
    if scenario == "foreign":
        if prepared["form"] != "bound-testnet-created" or prepared["markerHex"] != TESTNET_CREATED_MARKER or \
                set(records) != {"bound-testnet"} or prepared["inventory"] != "networkMismatch":
            raise RuntimeError("Foreign-network refusal fixture is not exact")
    elif scenario == "corrupt-marker":
        if prepared["form"] != "corrupt" or prepared["markerHex"] != CORRUPT_MARKER or \
                set(records) != {"legacy-testnet"}:
            raise RuntimeError("Corrupt-marker refusal fixture is not exact")
    elif scenario == "reverse":
        if prepared["form"] != "bound-mainnet-adopted" or prepared["markerHex"] != MAINNET_ADOPTED_MARKER or \
                set(records) != {"bound-mainnet"} or prepared["inventory"] != "networkMismatch":
            raise RuntimeError("Reverse-network refusal fixture is not exact")
    elif scenario == "unadoptable":
        if prepared["form"] != "legacy" or prepared["markerHex"] != LEGACY_MARKER or \
                set(records) != {"legacy-testnet"} or prepared["inventory"] != "networkMismatch" or \
                prepared["inspectionCode"] != "IOS-N02":
            raise RuntimeError("Testnet legacy refusal fixture is not exact")
    elif scenario == "corrupt-record":
        record = records["legacy-testnet"]
        if record["matchesPublicFixture"] is not False or record["sha256"] != CORRUPT_LEGACY_SHA256:
            raise RuntimeError("Corrupt-record refusal used the valid public record")

    final = evidence["snapshots"][-1]
    if "sheet" in labels:
        sheet = _snapshot_by_label(evidence, "sheet")
        if (sheet["form"], sheet["markerHex"], sheet["records"]) != \
                (prepared["form"], prepared["markerHex"], prepared["records"]) or \
                any(sheet["counts"][key] != 0 for key in ("adds", "deletes", "protectedReads", "authentications")):
            raise RuntimeError("Native consent sheet crossed the protected read or mutation boundary")
    if scenario == "success":
        complete = _snapshot_by_label(evidence, "complete")
        if complete["form"] != "bound-mainnet-adopted" or complete["markerHex"] != MAINNET_ADOPTED_MARKER or \
                set(_record_map(complete)) != {"bound-mainnet"} or complete["inventory"] != "locked" or \
                {key: complete["counts"][key] for key in ("adds", "deletes", "protectedReads", "authentications")} != \
                {"adds": 1, "deletes": 1, "protectedReads": 2, "authentications": 1}:
            raise RuntimeError("Successful adoption did not commit the exact Mainnet custody")
    elif scenario == "postcommit":
        blocked, resumed, complete = (_snapshot_by_label(evidence, label) for label in ("blocked", "resumed", "complete"))
        for snapshot in (blocked, resumed):
            if snapshot["form"] != "bound-mainnet-adopted" or snapshot["markerHex"] != MAINNET_ADOPTED_MARKER or \
                    set(_record_map(snapshot)) != {"legacy-testnet", "bound-mainnet"} or \
                    snapshot["inventory"] != "adoptionIncomplete":
                raise RuntimeError("Postcommit interruption was not durably gated for reconciliation")
        if complete["form"] != "bound-mainnet-adopted" or complete["markerHex"] != MAINNET_ADOPTED_MARKER or \
                set(_record_map(complete)) != {"bound-mainnet"} or complete["inventory"] != "locked" or \
                {key: complete["counts"][key] for key in ("adds", "deletes", "protectedReads", "authentications")} != \
                {"adds": 0, "deletes": 1, "protectedReads": 1, "authentications": 1}:
            raise RuntimeError("Postcommit reconciliation did not retire only legacy custody")
        blocked_counts = blocked["counts"]
        if {key: blocked_counts[key] for key in ("adds", "deletes", "protectedReads", "authentications")} != \
                {"adds": 1, "deletes": 0, "protectedReads": 2, "authentications": 1}:
            raise RuntimeError("Postcommit gate probes performed protected work or mutation")
        if any(resumed["counts"][key] != 0 for key in ("adds", "deletes", "protectedReads", "authentications")):
            raise RuntimeError("Postcommit resume performed work before explicit reconciliation")
    else:
        expected_reads = 1 if scenario in {"auth-denied", "background-auth", "corrupt-record"} else 0
        expected_authentications = expected_reads
        if (final["form"], final["markerHex"], final["records"]) != \
                (prepared["form"], prepared["markerHex"], prepared["records"]) or \
                {key: final["counts"][key] for key in ("adds", "deletes", "protectedReads", "authentications")} != \
                {"adds": 0, "deletes": 0, "protectedReads": expected_reads,
                 "authentications": expected_authentications}:
            raise RuntimeError("Refusal or cancellation changed or auto-deleted custody")


def verify_native_evidence(value: object, network: str, scenario: str) -> None:
    evidence = _exact_dict(
        value, {"schema", "syntheticCustodyOnly", "buildNetwork", "scenario", "events", "snapshots"},
        "network-adoption evidence",
    )
    if evidence["schema"] != EVIDENCE_SCHEMA or evidence["syntheticCustodyOnly"] is not True or \
            evidence["buildNetwork"] != network or evidence["scenario"] != scenario or \
            scenario not in SCENARIOS.get(network, ()):
        raise RuntimeError("Network-adoption evidence is outside the selected build/scenario")
    events = evidence["events"]
    if not isinstance(events, list) or not events:
        raise RuntimeError("Network-adoption evidence has no ordered events")
    for index, value in enumerate(events, start=1):
        event = _exact_dict(value, {"sequence", "kind", "label"}, "event")
        if type(event["sequence"]) is not int or event["sequence"] != index or event["kind"] not in EVENT_KINDS or \
                event["label"] not in EVENT_LABELS[event["kind"]]:
            raise RuntimeError("Network-adoption events are invalid, reordered, or substituted")
    if events[0] != {"sequence": 1, "kind": "process", "label": "fresh"}:
        raise RuntimeError("Network-adoption scenario did not begin in a fresh process")
    snapshots = evidence["snapshots"]
    if not isinstance(snapshots, list) or not snapshots:
        raise RuntimeError("Network-adoption evidence has no snapshots")
    for snapshot in snapshots:
        verify_snapshot(snapshot)
    labels = [snapshot["label"] for snapshot in snapshots]
    if len(labels) != len(set(labels)) or labels[0] != "prepared":
        raise RuntimeError("Network-adoption snapshots are duplicated or lack prepared state")
    verify_scenario_semantics(evidence)


def verify_ui_receipt(value: object, network: str, scenario: str) -> None:
    receipt = _exact_dict(
        value, {"schema", "syntheticCustodyOnly", "buildNetwork", "scenario", "actions", "terminalRoute"},
        "network-adoption UI receipt",
    )
    if receipt["schema"] != UI_SCHEMA or receipt["syntheticCustodyOnly"] is not True or \
            receipt["buildNetwork"] != network or receipt["scenario"] != scenario or \
            not isinstance(receipt["terminalRoute"], str) or not receipt["terminalRoute"]:
        raise RuntimeError("Network-adoption UI receipt is outside the selected scenario")
    actions = receipt["actions"]
    if not isinstance(actions, list) or not actions:
        raise RuntimeError("Network-adoption UI receipt has no actions")
    observed = []
    for index, action in enumerate(actions, start=1):
        action = _exact_dict(action, {"sequence", "kind", "label"}, "UI action")
        if action != {"sequence": index, "kind": "ui", "label": action["label"]} or \
                not isinstance(action["label"], str) or not action["label"]:
            raise RuntimeError("Network-adoption UI actions are invalid or reordered")
        observed.append(action["label"])
    expected_actions, expected_route = UI_EXPECTATIONS[scenario]
    if observed != expected_actions or receipt["terminalRoute"] != expected_route:
        raise RuntimeError("Network-adoption UI actions or terminal route differ from the fixed scenario")


def clear_evidence(data: Path) -> None:
    documents = data / "Documents"
    for path in documents.glob("seal-ios-network-adoption-*.json"):
        if path.is_symlink() or not path.is_file():
            raise RuntimeError("Unsafe pre-existing network-adoption evidence path")
        path.unlink()


def collect_native_evidence(data: Path, network: str, destination: Path) -> dict[str, dict]:
    documents = data / "Documents"
    expected = {f"seal-ios-network-adoption-{scenario}.json" for scenario in SCENARIOS[network]}
    observed = {
        path.name for path in documents.glob("seal-ios-network-adoption-*.json")
        if path.name != "seal-ios-network-adoption-state.json"
    }
    if observed != expected:
        raise RuntimeError("Network-adoption evidence file set is missing, stale, or unexpected")
    result = {}
    destination.mkdir(parents=True, exist_ok=False)
    for scenario in SCENARIOS[network]:
        source = documents / f"seal-ios-network-adoption-{scenario}.json"
        value = json.loads(regular_file_bytes(source, 128 * 1024))
        verify_native_evidence(value, network, scenario)
        target = destination / source.name
        target.write_bytes(regular_file_bytes(source, 128 * 1024))
        result[scenario] = {"sha256": sha256(target), "path": artifact_path(target)}
    return result


def collect_ui_receipts(result: Path, simulator: str, network: str, destination: Path) -> dict[str, dict]:
    destination.mkdir(parents=True, exist_ok=False)
    exported = destination / "exported"
    command([
        "xcrun", "xcresulttool", "export", "attachments", "--path", result,
        "--test-id", TEST_ID, "--output-path", exported,
    ], timeout=180)
    manifest = strict_json(exported / "manifest.json", 1024 * 1024)
    if not isinstance(manifest, list) or len(manifest) != 1 or manifest[0].get("testIdentifier") != TEST_ID:
        raise RuntimeError("Network-adoption attachments belong to another test")
    rows = manifest[0].get("attachments")
    if not isinstance(rows, list):
        raise RuntimeError("Network-adoption attachment manifest is invalid")
    selected = {}
    screenshots = {}
    pattern = re.compile(r"seal-ios-network-adoption-ui-([a-z-]+)_0_[0-9A-Fa-f-]{36}\.json")
    screenshot_pattern = re.compile(r"network-adoption-" + re.escape(network) +
                                    r"-([a-z-]+)-terminal_0_[0-9A-Fa-f-]{36}\.png")
    for row in rows:
        match = pattern.fullmatch(row.get("suggestedHumanReadableName", ""))
        screenshot_match = screenshot_pattern.fullmatch(row.get("suggestedHumanReadableName", ""))
        if match is None and screenshot_match is None:
            continue
        scenario = (match or screenshot_match).group(1)
        collection = selected if match is not None else screenshots
        if scenario in collection or scenario not in SCENARIOS[network] or row.get("deviceId") != simulator or \
                row.get("isAssociatedWithFailure") is not False:
            raise RuntimeError("Network-adoption UI attachment is duplicated, foreign, or failed")
        name = row.get("exportedFileName")
        if not isinstance(name, str) or Path(name).name != name:
            raise RuntimeError("Network-adoption UI attachment name is unsafe")
        source = exported / name
        if match is not None:
            value = json.loads(regular_file_bytes(source, 64 * 1024))
            verify_ui_receipt(value, network, scenario)
            target = destination / f"seal-ios-network-adoption-ui-{scenario}.json"
            target.write_bytes(regular_file_bytes(source, 64 * 1024))
        else:
            pixels = regular_file_bytes(source, 16 * 1024 * 1024)
            if not pixels.startswith(b"\x89PNG\r\n\x1a\n"):
                raise RuntimeError("Network-adoption terminal capture is not PNG")
            target = destination / f"network-adoption-{network}-{scenario}-terminal.png"
            target.write_bytes(pixels)
        collection[scenario] = {"sha256": sha256(target), "path": artifact_path(target)}
    expected = set(SCENARIOS[network])
    if set(selected) != expected or set(screenshots) != expected:
        raise RuntimeError("Missing exact network-adoption UI receipts or terminal captures")
    shutil.rmtree(exported)
    return {scenario: {"receipt": selected[scenario], "terminalCapture": screenshots[scenario]}
            for scenario in SCENARIOS[network]}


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


def run_lane(network: str, artifact: dict, simulator: str, current: Path) -> dict:
    app = artifact.pop("appPath")
    runner = artifact.pop("runnerPath")
    test_run = artifact.pop("testRunPath")
    expected_app = artifact["installedAppHashes"]
    expected_runner = artifact["testRunnerHashes"]
    expected_test_run = artifact["testRunSha256"]
    command(["xcrun", "simctl", "install", simulator, app], timeout=180)
    installed = Path(command(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "app"]))
    if app_identity(installed) != expected_app:
        raise RuntimeError("Installed app differs from the selected network build")
    data = Path(command(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "data"]))
    clear_evidence(data)
    result = current / f"NetworkAdoption-{network}.xcresult"
    with (current / f"test-{network}.log").open("w") as log:
        subprocess.run([
            "xcodebuild", "test-without-building", "-xctestrun", str(test_run),
            "-destination", f"platform=iOS Simulator,id={simulator}", "-parallel-testing-enabled", "NO",
            "-only-testing:" + TEST_SELECTOR, "-collect-test-diagnostics", "never",
            "-resultBundlePath", str(result),
        ], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=1200)
    summary = json.loads(command(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result]))
    tests = json.loads(command(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", result]))
    identifier_url = verify_test_result(summary, tests, simulator)
    installed_after = Path(command(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "app"]))
    if app_identity(installed_after) != expected_app or app_identity(app) != expected_app or \
            tree_identity(runner) != expected_runner or sha256(test_run) != expected_test_run:
        raise RuntimeError("App, runner, or test-run identity changed during execution")
    data_after = Path(command(["xcrun", "simctl", "get_app_container", simulator, PACKAGE, "data"]))
    lane_output = current / network
    native = collect_native_evidence(data_after, network, lane_output / "native")
    ui = collect_ui_receipts(result, simulator, network, lane_output / "ui")
    return {
        **artifact,
        "xcresult": artifact_path(result),
        "testIdentifierURL": identifier_url,
        "nativeEvidence": native,
        "uiReceipts": ui,
    }


def verify(args: argparse.Namespace) -> Path:
    if args.build_only and args.simulator is not None:
        raise RuntimeError("--build-only does not accept or inspect a Simulator")
    if not args.build_only and not args.simulator:
        raise RuntimeError("A task-owned --simulator is required for runtime verification")
    output = (args.output or ROOT / "artifacts/ios-network-adoption-e2e").absolute()
    output.mkdir(parents=True, exist_ok=True)
    for stale in (output / "report.json", output / "report.json.pending"):
        stale.unlink(missing_ok=True)
    current = Path(tempfile.mkdtemp(prefix="run-", dir=output))
    build = output / "build"
    head = command(["git", "rev-parse", "HEAD"])
    sources = source_identity()
    if not args.build_only:
        owned_simulator(args.simulator)
    destination = "generic/platform=iOS Simulator" if args.build_only else f"platform=iOS Simulator,id={args.simulator}"
    lanes = []
    for network in ("mainnet", "testnet"):
        artifact = build_lane(network, build, current, destination)
        require_source_unchanged(head, sources, f"the {network} build")
        if args.build_only:
            artifact = {key: value for key, value in artifact.items() if not key.endswith("Path")}
        else:
            artifact = run_lane(network, artifact, args.simulator, current)
            require_source_unchanged(head, sources, f"the {network} app run")
        lanes.append(artifact)
    report = {
        "schema": REPORT_SCHEMA,
        "status": "built" if args.build_only else "pass",
        "buildOnly": args.build_only,
        "head": head,
        "sourceHashes": sources,
        "derivedData": artifact_path(build),
        "lanes": lanes,
        "verified": ([
            "Mainnet and Testnet isolated AppE2E artifacts built sequentially in one DerivedData cache",
            "each build log proves the native feature selected from the same DART_DEFINES input",
            "source, app bundle, UI runner, and selected xctestrun identities are exact",
        ] if args.build_only else [
            "actual Flutter and native network-adoption UI test passed exactly once in each compiled network lane",
            "legacy consent cancellation, denial, background and corruption preserve synthetic custody",
            "success preserves public account-0 entropy and commits the exact Mainnet marker and record",
            "postcommit interruption remains gated across restart and reconciliation retires only legacy custody",
            "foreign, corrupt and reverse-network fixtures are refused without automatic deletion",
        ]),
        "notEstablished": (["application UI/runtime adoption scenarios were not executed"] if args.build_only else []) + [
            "real LocalAuthentication or system Keychain custody",
            "physical-device file protection or backup exclusion",
            "certificate, distribution, or private Vizor integration",
        ],
    }
    report_path = current / "report.json"
    report_path.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    temporary = output / "report.json.pending"
    temporary.write_bytes(report_path.read_bytes())
    temporary.replace(output / "report.json")
    return output / "report.json"


def parse_args(argv=None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-only", action="store_true")
    parser.add_argument("--simulator")
    parser.add_argument("--output", type=Path)
    return parser.parse_args(argv)


def main(argv=None) -> None:
    try:
        report = verify(parse_args(argv))
        print("iOS network-adoption artifacts built." if "\"status\": \"built\"" in report.read_text()
              else "iOS network-adoption app flow passed.")
        print(f"Evidence: {report}")
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError, json.JSONDecodeError) as error:
        print(f"iOS network-adoption verification failed: {error}", file=sys.stderr)
        raise SystemExit(1)


if __name__ == "__main__":
    main()
