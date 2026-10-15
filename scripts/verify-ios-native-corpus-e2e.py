#!/usr/bin/env python3
"""Isolated, explicitly compiled Mainnet/Testnet iOS native-corpus app lane."""
from __future__ import annotations

import argparse
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile

import ios_native_corpus as corpus

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("ios_native_producer_lane", ROOT / "scripts/verify-ios-native-producer-e2e.py")
base = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = base
SPEC.loader.exec_module(base)
REPORT_SCHEMA = "seal.ios-native-corpus-e2e.report.v1"
TEST_ID = base.CORPUS_TEST_ID
EXTRA_SOURCES = (
    "fixtures/native-producer-roundtrip", "scripts/ios_native_corpus.py",
    "scripts/test-ios-native-corpus.py", "scripts/read-signer-network.py",
    "scripts/verify-ios-native-corpus-e2e.py", "scripts/test-verify-ios-native-corpus-e2e.py",
)


def source_identity() -> dict[str, str]:
    result = base.source_identity()
    names = base.command(["git", "ls-files", "-z", "-c", "-o", "--exclude-standard", "--", *EXTRA_SOURCES]).split("\0")
    for name in sorted(set(names) - {""}):
        path = ROOT / name
        result[name] = corpus.digest(corpus.read_file(path, 2 * 1024 * 1024))
    return result


def fixture_identity() -> dict[str, str]:
    _, current = corpus.load_corpus()
    legacy = base.verify_fixture_contract()
    return {**{f"native-producer-roundtrip/{name}": digest for name, digest in current.items()},
            **{f"native-vault-producer/{name}": digest for name, digest in legacy.items()}}


def require_unchanged(head, sources, fixtures, phase):
    if base.command(["git", "rev-parse", "HEAD"]) != head or source_identity() != sources or fixture_identity() != fixtures:
        raise RuntimeError(f"Native corpus source or fixture identity changed during {phase}")


def collect_packaged(app: Path, network: str) -> tuple[dict, dict, bytes]:
    cases = corpus.select_cases(network)
    parent = app / "seal-app-e2e/native-producer"
    if parent.is_symlink() or not parent.is_dir() or {p.name for p in parent.iterdir()} != {case.identifier for case in cases}:
        raise RuntimeError("Packaged native corpus has missing, extra or opposite-network cases")
    reviews, packaged = {}, {}
    for case in cases:
        directory = parent / case.identifier
        if directory.is_symlink() or not directory.is_dir() or {p.name for p in directory.iterdir()} != {
                "manifest.json", "fixture-manifest.json", "account-pairing.cbor", "expected-review.json", "request-frames.json"}:
            raise RuntimeError("Packaged native corpus case inventory changed")
        source = corpus.read_file(directory / "manifest.json", 16 * 1024)
        pairing = corpus.read_file(directory / "account-pairing.cbor", 1024)
        review_bytes = corpus.read_file(directory / "expected-review.json", 128 * 1024)
        frames_bytes = corpus.read_file(directory / "request-frames.json", 96 * 1024)
        if source != case.manifest_bytes or corpus.commitment(pairing) != {
                key: case.file_record("account")[key] for key in ("bytes", "sha256")}:
            raise RuntimeError("Packaged corpus account or source differs from the immutable capture")
        reviews[case.identifier] = case.verify_review(corpus.decode_json(review_bytes))
        metadata = corpus.decode_json(corpus.read_file(directory / "fixture-manifest.json", 16 * 1024))
        corpus.verify_request_metadata(case, metadata, review_bytes)
        frames = corpus.decode_frames(frames_bytes, "NativeCorpusSigningRequest", 250, 128)
        packaged[case.identifier] = {
            "manifestSha256": case.manifest_sha256, "accountPairingBytes": len(pairing),
            "accountPairingSha256": corpus.digest(pairing), "requestFramesSha256": corpus.digest(frames_bytes),
            "requestFrameCount": len(frames),
        }
    descriptor = corpus.lane_descriptor(network, reviews)
    if corpus.read_file(app / "seal-app-e2e/native-producer-cases.json", 96 * 1024) != descriptor:
        raise RuntimeError("Packaged corpus UI descriptor differs from the exact compiled-network cases")
    return packaged, reviews, descriptor


def build_lane(build: Path, current: Path, destination: str, network: str) -> tuple[dict, dict]:
    products = build / "Build/Products"
    if products.exists():
        for old in products.glob("RunnerAppE2E_*.xctestrun"):
            old.unlink()
    log_path = current / "build.log"
    with log_path.open("w") as log:
        subprocess.run([str(item) for item in base.build_command(build, destination, network=network, native_corpus=True)],
                       cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=900)
    marker = f"Built {network} native session library for aarch64-apple-ios-sim."
    if marker not in log_path.read_text(errors="replace"):
        raise RuntimeError("Corpus build log does not prove the selected native network feature")
    manifests = list(products.glob("RunnerAppE2E_*.xctestrun"))
    if len(manifests) != 1:
        raise RuntimeError("Expected one exact corpus app test-run manifest")
    app = products / "Debug-iphonesimulator/Runner.app"
    runner = products / "Debug-iphonesimulator/RunnerAppUITests-Runner.app"
    packaged, reviews, descriptor = collect_packaged(app, network)
    selected = current / "NativeCorpus.xctestrun"
    target = base.inject_test_manifest(manifests[0], selected, corpus_descriptor=descriptor.decode("utf-8"))
    return {
        "appPath": app, "runnerPath": runner, "testRunPath": selected,
        "baseTestRunSha256": base.sha256(manifests[0]), "testRunSha256": base.sha256(selected),
        "installedAppHashes": base.app_identity(app), "testRunnerHashes": base.tree_identity(runner),
        "testBundlePath": target["TestBundlePath"], "packagedFixtures": packaged,
        "runId": target["EnvironmentVariables"]["SEAL_NATIVE_PRODUCER_RUN_ID"],
        "runtimeNonce": target["EnvironmentVariables"]["SEAL_NATIVE_PRODUCER_RUNTIME_NONCE"],
        "corpusDescriptorSha256": corpus.digest(descriptor),
    }, reviews


def verify(args: argparse.Namespace) -> Path:
    cases = corpus.select_cases(args.network)
    if args.build_only and args.simulator is not None:
        raise RuntimeError("--build-only does not accept or inspect a Simulator")
    if not args.build_only and not args.simulator:
        raise RuntimeError("A task-owned --simulator is required for corpus runtime verification")
    output = (args.output or ROOT / "artifacts/ios-native-corpus-e2e").absolute()
    output.mkdir(parents=True, exist_ok=True)
    report_name = f"report-{args.network}.json"
    for stale in (output / report_name, output / (report_name + ".pending")):
        stale.unlink(missing_ok=True)
    current = Path(tempfile.mkdtemp(prefix=f"run-{args.network}-", dir=output))
    # Both network lanes reuse this DerivedData tree sequentially. Run receipts
    # and per-network reports remain distinct; do not run the builds in parallel.
    build = output / "build"
    head = base.command(["git", "rev-parse", "HEAD"])
    sources, fixtures = source_identity(), fixture_identity()
    if not args.build_only:
        base.owned_simulator(args.simulator)
    destination = "generic/platform=iOS Simulator" if args.build_only else f"platform=iOS Simulator,id={args.simulator}"
    artifact, reviews = build_lane(build, current, destination, args.network)
    require_unchanged(head, sources, fixtures, "the network-specific corpus build")
    if args.build_only:
        artifact = {key: value for key, value in artifact.items() if not key.endswith("Path")}
    else:
        artifact = base.run_lane(artifact, args.simulator, current, corpus_cases=cases, expected_reviews=reviews)
        require_unchanged(head, sources, fixtures, "the corpus application run")
    report = {
        "schema": REPORT_SCHEMA, "status": "built" if args.build_only else "pass",
        "buildOnly": args.build_only, "head": head, "network": args.network,
        "testId": TEST_ID,
        "corpusIndexSha256": corpus.INDEX_SHA256, "caseIds": [case.identifier for case in cases],
        "sourceHashes": sources, "fixtureHashes": fixtures, "derivedData": base.artifact_path(build), "artifact": artifact,
        "verified": (["one isolated app/UI runner was built with the explicit Dart and native network selection",
                      "all packaged cases, full reviews and descriptor match the immutable network corpus"] if args.build_only else [
            "every selected network case completed in a fresh app process with three protected synthetic reads",
            "actual account and response pixels decode to exact native transports",
            "each current response authorizes the retained original PCZT with its exact required signature set",
            "exact owner, stopped capture, bound review, slide, response and cleanup gates passed",
        ]),
        "notEstablished": (["application corpus runtime was not executed"] if args.build_only else []) + [
            "proof completion or final transaction extraction for the current app response", "chain acceptance",
            "real OS authentication or Keychain protection", "physical camera or device custody",
            "denomination splits, general multiple change or complete pool migration",
        ],
    }
    report_path = current / "report.json"
    report_path.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    pending = output / (report_name + ".pending")
    pending.write_bytes(report_path.read_bytes())
    pending.replace(output / report_name)
    return output / report_name


def parse_args(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--network", required=True, choices=("mainnet", "testnet"))
    parser.add_argument("--build-only", action="store_true")
    parser.add_argument("--simulator")
    parser.add_argument("--output", type=Path)
    return parser.parse_args(argv)


if __name__ == "__main__":
    try:
        result = verify(parse_args())
        print(f"Native corpus evidence: {result}")
    except (OSError, RuntimeError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(f"Native corpus verification failed: {error}", file=sys.stderr)
        sys.exit(1)
