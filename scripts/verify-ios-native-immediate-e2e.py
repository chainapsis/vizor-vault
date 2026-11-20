#!/usr/bin/env python3
"""Build and verify the isolated four-case native Immediate iOS app lane."""
from __future__ import annotations

import argparse
import importlib.util
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import ios_native_corpus as current_corpus
import ios_native_immediate_corpus as corpus


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "ios_native_producer_lane", ROOT / "scripts/verify-ios-native-producer-e2e.py")
base = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = base
SPEC.loader.exec_module(base)
REPORT_SCHEMA = "vault.ios-native-immediate-e2e.report.v1"
TEST_ID = base.IMMEDIATE_TEST_ID
EXTRA_SOURCES = (
    "fixtures/native-immediate-producer", "scripts/ios_native_immediate_corpus.py",
    "scripts/test-ios-native-immediate-corpus.py", "scripts/read-fixture-network.py",
    "scripts/verify-ios-native-immediate-e2e.py", "scripts/test-verify-ios-native-immediate-e2e.py",
)


def source_identity() -> dict[str, str]:
    result = base.source_identity()
    names = base.command(["git", "ls-files", "-z", "-c", "-o", "--exclude-standard", "--", *EXTRA_SOURCES]).split("\0")
    for name in sorted(set(names) - {""}):
        path = ROOT / name
        result[name] = corpus.digest(corpus.read_file(path, 2 * 1024 * 1024))
    return result


def fixture_identity(immediate_root: Path = corpus.CORPUS_ROOT,
                     current_root: Path = current_corpus.CORPUS_ROOT) -> dict[str, str]:
    _, immediate = corpus.load_corpus(immediate_root)
    _, current = current_corpus.load_corpus(current_root)
    return {
        **{f"native-immediate-producer/{name}": digest for name, digest in immediate.items()},
        **{f"native-producer-roundtrip/{name}": digest for name, digest in current.items()},
    }


def require_unchanged(head, sources, fixtures, phase):
    if base.command(["git", "rev-parse", "HEAD"]) != head or \
            source_identity() != sources or fixture_identity() != fixtures:
        raise RuntimeError(f"Native Immediate source or fixture identity changed during {phase}")


def collect_packaged(app: Path, network: str) -> tuple[dict, dict, bytes]:
    cases = corpus.select_cases(network)
    parent = app / "vault-app-e2e/native-producer"
    if parent.is_symlink() or not parent.is_dir() or \
            {path.name for path in parent.iterdir()} != {case.identifier for case in cases}:
        raise RuntimeError("Packaged Immediate corpus has missing, extra, or opposite-network cases")
    reviews, manifests, packaged = {}, {}, {}
    for case in cases:
        directory = parent / case.identifier
        if directory.is_symlink() or not directory.is_dir() or {path.name for path in directory.iterdir()} != {
                "manifest.json", "account-export.cbor", "expected-review.json", "request-frames.json"}:
            raise RuntimeError("Packaged Immediate case inventory changed")
        manifest = corpus.read_file(directory / "manifest.json", 16 * 1024)
        account = corpus.read_file(directory / "account-export.cbor", 1024)
        review_bytes = corpus.read_file(directory / "expected-review.json", 128 * 1024)
        frames_bytes = corpus.read_file(directory / "request-frames.json", 96 * 1024)
        metadata = corpus.decode_json(manifest)
        reviews[case.identifier] = case.verify_review(corpus.decode_json(review_bytes))
        manifests[case.identifier] = manifest
        if metadata.get("account_export") != corpus.commitment(account) or \
                metadata.get("expected_review") != corpus.commitment(review_bytes):
            raise RuntimeError("Packaged Immediate account or review differs from generated metadata")
        frames = corpus.decode_frames(frames_bytes, "ImmediateSigningRequest",
                                      22 if case.input_count == 3 else 104,
                                      metadata["request_ur_type"])
        packaged[case.identifier] = {
            "manifestSha256": corpus.digest(manifest), "accountPairingBytes": len(account),
            "accountPairingSha256": corpus.digest(account), "requestFramesSha256": corpus.digest(frames_bytes),
            "requestFrameCount": len(frames), "responseUrType": metadata["expected_response_ur_type"],
        }
    descriptor = corpus.lane_descriptor(network, reviews, manifests)
    if corpus.read_file(app / "vault-app-e2e/native-producer-cases.json", 96 * 1024) != descriptor:
        raise RuntimeError("Packaged Immediate UI descriptor changed")
    return packaged, reviews, descriptor


class ImmediateRuntimeProvider:
    test_id = TEST_ID

    def __init__(self, cases, response_types: dict[str, str], finalize: bool = False):
        self.by_case = {case.identifier: case for case in cases}
        self.response_types = response_types
        self.finalize = finalize

    def verify_pairing(self, case, decoded: Path) -> None:
        base.command(["cargo", "run", "--locked", "-p", "vault-test-host", "--",
                      "verify-immediate-corpus-account-frames", case.identifier, decoded], timeout=180)

    def prepare_response(self, case, response: Path, destination: Path, expected_review: dict) -> Path:
        base.command(["cargo", "run", "--locked", "-p", "vault-test-host", "--",
                      "immediate-corpus-response-qr-fixture", case.identifier, response, destination], timeout=180)
        response_bytes = base.regular_file_bytes(response, 192 * 1024)
        metadata = base.strict_json(destination / "manifest.json", 16 * 1024)
        expected = {
            "schema": "vizor.native-immediate-response-fixture.v1", "case": case.identifier,
            "network": case.network,
            "source": {"producer_commit": corpus.PRODUCER_COMMIT,
                       "corpus_index_sha256": corpus.INDEX_SHA256},
            "response": corpus.commitment(response_bytes),
            "signature_count": len(expected_review["required_signatures"]),
            "proof_or_finalization_verified": False,
        }
        if not corpus.same_json(metadata, expected) or \
                base.regular_file_bytes(destination / "response.cbor", 192 * 1024) != response_bytes:
            raise RuntimeError("Fresh Immediate response authorization metadata changed")
        matrix_root = destination / "response-qr"
        frame_bytes = base.regular_file_bytes(matrix_root / "frames.json", 96 * 1024)
        parsed = corpus.decode_json(frame_bytes)
        frames = parsed.get("frames") if isinstance(parsed, dict) else None
        if not isinstance(frames, list):
            raise RuntimeError("Immediate response frames are missing")
        corpus.decode_frames(frame_bytes, "ImmediateSigningResponse", len(frames),
                             self.response_types[case.identifier])
        return matrix_root

    def verify_response_frames(self, case, decoded: Path, response: Path,
                               profile_output: Path) -> dict | None:
        base.command(["cargo", "run", "--locked", "-p", "vault-test-host", "--",
                      "verify-immediate-corpus-response-frames", case.identifier, decoded, response], timeout=180)
        if not self.finalize:
            return None
        receipt_path = profile_output / "proof-finalization.json"
        if receipt_path.exists() or receipt_path.is_symlink():
            raise RuntimeError("Duplicate Immediate proof finalization receipt")
        encoded = base.command(["cargo", "run", "--locked", "-p", "vault-test-host", "--",
                                "finalize-immediate-corpus-response", case.identifier, response], timeout=900)
        finalization = corpus.decode_json(encoded.encode())
        expected_keys = {"schema", "case", "network", "txid", "proof_and_extraction_verified",
                         "all_note_selection_authenticated"}
        if not isinstance(finalization, dict) or set(finalization) != expected_keys or \
                finalization.get("schema") != "vault.native-immediate-response-finalization.v1" or \
                finalization.get("case") != case.identifier or finalization.get("network") != case.network or \
                finalization.get("proof_and_extraction_verified") is not True or \
                finalization.get("all_note_selection_authenticated") is not False or \
                not isinstance(finalization.get("txid"), str) or \
                re.fullmatch(r"[0-9a-f]{64}", finalization["txid"]) is None:
            raise RuntimeError("Immediate proof finalization receipt differs")
        response_sha256 = corpus.digest(base.regular_file_bytes(response, 192 * 1024))
        receipt = {**finalization, "response_sha256": response_sha256}
        receipt_path.write_text(json.dumps(receipt, sort_keys=True, separators=(",", ":")) + "\n")
        return {"path": base.artifact_path(receipt_path), "sha256": base.sha256(receipt_path),
                "responseSha256": response_sha256, "txid": finalization["txid"]}


def build_lane(build: Path, current: Path, destination: str, network: str) -> tuple[dict, dict]:
    products = build / "Build/Products"
    if products.exists():
        for old in products.glob("RunnerAppE2E_*.xctestrun"):
            old.unlink()
    log_path = current / "build.log"
    with log_path.open("w") as log:
        subprocess.run([str(item) for item in base.build_command(
            build, destination, network=network, native_immediate=True)], cwd=ROOT,
            stdout=log, stderr=subprocess.STDOUT, check=True, timeout=900)
    if f"Built {network} native session library for aarch64-apple-ios-sim." not in log_path.read_text(errors="replace"):
        raise RuntimeError("Immediate build log does not prove the selected native network feature")
    manifests = list(products.glob("RunnerAppE2E_*.xctestrun"))
    if len(manifests) != 1:
        raise RuntimeError("Expected one exact Immediate app test-run manifest")
    app = products / "Debug-iphonesimulator/Runner.app"
    runner = products / "Debug-iphonesimulator/RunnerAppUITests-Runner.app"
    packaged, reviews, descriptor = collect_packaged(app, network)
    selected = current / "NativeImmediate.xctestrun"
    target = base.inject_test_manifest(manifests[0], selected, corpus_descriptor=descriptor.decode())
    return {
        "appPath": app, "runnerPath": runner, "testRunPath": selected,
        "baseTestRunSha256": base.sha256(manifests[0]), "testRunSha256": base.sha256(selected),
        "installedAppHashes": base.app_identity(app), "testRunnerHashes": base.tree_identity(runner),
        "testBundlePath": target["TestBundlePath"], "packagedFixtures": packaged,
        "runId": target["EnvironmentVariables"]["VAULT_NATIVE_PRODUCER_RUN_ID"],
        "runtimeNonce": target["EnvironmentVariables"]["VAULT_NATIVE_PRODUCER_RUNTIME_NONCE"],
        "corpusDescriptorSha256": corpus.digest(descriptor),
    }, reviews


def verify(args: argparse.Namespace) -> Path:
    cases = corpus.select_cases(args.network)
    if args.build_only and (args.simulator is not None or args.finalize_responses):
        raise RuntimeError("--build-only does not accept a Simulator or response finalization")
    if not args.build_only and not args.simulator:
        raise RuntimeError("A task-owned --simulator is required for Immediate runtime verification")
    output = (args.output or ROOT / "artifacts/ios-native-immediate-e2e").absolute()
    output.mkdir(parents=True, exist_ok=True)
    report_name = f"report-{args.network}.json"
    for stale in (output / report_name, output / (report_name + ".pending")):
        stale.unlink(missing_ok=True)
    current = Path(tempfile.mkdtemp(prefix=f"run-{args.network}-", dir=output))
    build = output / "build"
    head = base.command(["git", "rev-parse", "HEAD"])
    sources, fixtures = source_identity(), fixture_identity()
    if not args.build_only:
        base.owned_simulator(args.simulator)
    destination = "generic/platform=iOS Simulator" if args.build_only else f"platform=iOS Simulator,id={args.simulator}"
    artifact, reviews = build_lane(build, current, destination, args.network)
    require_unchanged(head, sources, fixtures, "the network-specific Immediate build")
    if args.build_only:
        artifact = {key: value for key, value in artifact.items() if not key.endswith("Path")}
    else:
        provider = ImmediateRuntimeProvider(
            cases,
            {name: value["responseUrType"] for name, value in artifact["packagedFixtures"].items()},
            finalize=args.finalize_responses,
        )
        artifact = base.run_lane(artifact, args.simulator, current, expected_reviews=reviews,
                                 corpus_provider=provider)
        require_unchanged(head, sources, fixtures, "the Immediate application run")
    report = {
        "schema": REPORT_SCHEMA, "status": "built" if args.build_only else "pass",
        "buildOnly": args.build_only, "head": head, "network": args.network, "testId": TEST_ID,
        "corpusIndexSha256": corpus.INDEX_SHA256, "caseIds": [case.identifier for case in cases],
        "sourceHashes": sources, "fixtureHashes": fixtures, "derivedData": base.artifact_path(build),
        "artifact": artifact,
        "verified": (["one isolated app/UI runner was built with explicit Dart and native network selection",
                      "both packaged Immediate cases, full reviews, 200-byte request framing, and descriptor match"]
                     if args.build_only else [
            "both selected-network Immediate cases completed through actual native authorization and cleanup",
            "actual account and response pixels decode to exact native transports",
            "each current response authorizes the retained original with the exact Orchard signature set",
            "positive migrated Amount, Fees, full owned Ironwood address, and fee-only debit were displayed",
        ]) + (["fresh proofs and final transaction extraction completed for each app response"]
              if args.finalize_responses else []),
        "notEstablished": (["application Immediate runtime was not executed"] if args.build_only else []) +
            ([] if args.finalize_responses else ["proof completion or final transaction extraction for the current app response"]) + [
                "chain acceptance", "the producer selected every currently spendable Orchard note",
                "real OS authentication or Keychain protection", "physical camera or device custody"],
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
    parser.add_argument("--finalize-responses", action="store_true")
    parser.add_argument("--output", type=Path)
    return parser.parse_args(argv)


if __name__ == "__main__":
    try:
        result = verify(parse_args())
        print(f"Native Immediate evidence: {result}")
    except (OSError, RuntimeError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(f"Native Immediate verification failed: {error}", file=sys.stderr)
        sys.exit(1)
