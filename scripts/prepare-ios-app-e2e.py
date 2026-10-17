#!/usr/bin/env python3
"""Package public fixtures only into the explicit isolated Simulator test app."""
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
output = Path(os.environ["TARGET_BUILD_DIR"]) / os.environ["UNLOCALIZED_RESOURCES_FOLDER_PATH"] / "seal-app-e2e"
enabled = os.environ.get("SEAL_APP_TEST_CONDITIONS") == "SEAL_APP_E2E"
if enabled:
    assert os.environ["CONFIGURATION"] == "Debug"
    assert os.environ["PLATFORM_NAME"] == "iphonesimulator"
    assert os.environ["PRODUCT_BUNDLE_IDENTIFIER"] == "com.chainapsis.seal.e2e"
if output.is_symlink():
    raise RuntimeError("Test fixture output must not be a symlink")
if output.exists():
    shutil.rmtree(output)
if enabled:
    corpus_mode = os.environ.get("SEAL_NATIVE_PRODUCER_CORPUS", "legacy")
    if corpus_mode not in {"legacy", "native-roundtrip", "native-immediate", "shared-routes"}:
        raise RuntimeError("Unknown native-producer fixture corpus")
    generated = Path(os.environ["DERIVED_FILE_DIR"]) / "seal-app-e2e-qr"
    subprocess.run(["cargo", "run", "--locked", "-p", "seal-test-host", "--",
                    "vault-request-qr-fixture", str(generated)], cwd=ROOT, check=True)
    host_sdk = subprocess.run(["xcrun", "--sdk", "macosx", "--show-sdk-path"],
                              check=True, capture_output=True, text=True).stdout.strip()
    subprocess.run(["xcrun", "--sdk", "macosx", "swift", "-sdk", host_sdk,
                    str(ROOT / "scripts/receive-address-qr.swift"), str(generated)], cwd=ROOT, check=True)
    output.mkdir(parents=True)
    if intake_root := os.environ.get("SEAL_IOS_INTAKE_FAULT_FIXTURE_ROOT"):
        lane = runpy.run_path(str(ROOT / "scripts/verify-ios-intake-fault-e2e.py"))
        lane["package_intake_fault_fixtures"](
            Path(intake_root), output / "intake-faults")
    shutil.copyfile(generated / "frames.json", output / "request-frames.json")
    shutil.copyfile(generated / "receive-qr-decoded.json", output / "receive-qr-decoded.json")
    shutil.copyfile(
        ROOT
        / "crates/seal-mobile/test-fixtures/multiple-recipient-native-vault/request-frames.json",
        output / "multiple-recipient-request-frames.json",
    )
    shutil.copyfile(
        ROOT
        / "crates/seal-mobile/test-fixtures/independent-batch-native-vault/request-frames.json",
        output / "independent-batch-request-frames.json",
    )
    for profile in ("multiple-recipient", "independent-batch"):
        fixture = ROOT / "crates/seal-mobile/test-fixtures" / f"{profile}-native-vault"
        for name in ("review.json", "manifest.json"):
            shutil.copyfile(fixture / name, output / f"{profile}-{name}")
    for name in ("review.json", "manifest.json"):
        shutil.copyfile(ROOT / "fixtures/native-vault" / name, output / name)
    shutil.copyfile(
        ROOT / "crates/seal-mobile/test-fixtures/spend-v2-review.json",
        output / "shared-spend-v2-review.json",
    )
    if corpus_mode == "shared-routes":
        for case in (
            "linked-ordinary-shielded-parent-testnet",
            "linked-ordinary-transparent-parent-testnet",
            "ordinary-transparent-external-testnet",
            "shield-ephemeral-testnet",
        ):
            source = ROOT / "fixtures/transparent-operations" / case
            target = output / "transparent-operations" / case
            target.mkdir(parents=True)
            for name in ("manifest.json", "review.json", "request-frames.json"):
                shutil.copyfile(source / name, target / name)
    profiles = ("maximum-no-change", "v5-external-sapling", "v5-owned-internal-sapling") if corpus_mode == "legacy" else ()
    for profile in profiles:
        generated_profile = generated / "native-producer" / profile
        subprocess.run(
            [
                "cargo", "run", "--locked", "-p", "seal-test-host", "--",
                "native-producer-request-qr-fixture", profile, str(generated_profile),
            ],
            cwd=ROOT,
            check=True,
        )
        source_profile = ROOT / "fixtures/native-vault-producer" / profile
        output_profile = output / "native-producer" / profile
        output_profile.mkdir(parents=True)
        shutil.copyfile(generated_profile / "frames.json", output_profile / "request-frames.json")
        shutil.copyfile(source_profile / "account-pairing.cbor", output_profile / "account-pairing.cbor")
        shutil.copyfile(source_profile / "manifest.json", output_profile / "manifest.json")
    if corpus_mode == "native-roundtrip":
        from ios_native_corpus import lane_descriptor, select_cases, verify_generated_request

        network = subprocess.run(
            [sys.executable, str(ROOT / "scripts/read-signer-network.py"), "--require-explicit"],
            cwd=ROOT, check=True, capture_output=True, text=True,
        ).stdout.strip()
        reviews = {}
        for case in select_cases(network):
            generated_case = generated / "native-corpus" / case.identifier
            if generated_case.is_symlink():
                raise RuntimeError("Native corpus generation path must not be a symlink")
            if generated_case.exists():
                shutil.rmtree(generated_case)
            subprocess.run(
                ["cargo", "run", "--locked", "-p", "seal-test-host", "--",
                 "native-corpus-request-qr-fixture", case.identifier, str(generated_case)],
                cwd=ROOT, check=True,
            )
            reviews[case.identifier] = verify_generated_request(case, generated_case)
            target = output / "native-producer" / case.identifier
            target.mkdir(parents=True)
            for source, destination in (
                ("source-manifest.json", "manifest.json"),
                ("manifest.json", "fixture-manifest.json"),
                ("expected-review.json", "expected-review.json"),
                ("account-pairing.cbor", "account-pairing.cbor"),
                ("request-qr/frames.json", "request-frames.json"),
            ):
                shutil.copyfile(generated_case / source, target / destination)
        (output / "native-producer-cases.json").write_bytes(lane_descriptor(network, reviews))
    if corpus_mode == "native-immediate":
        from ios_native_immediate_corpus import lane_descriptor, select_cases, verify_generated_request

        network = subprocess.run(
            [sys.executable, str(ROOT / "scripts/read-signer-network.py"), "--require-explicit"],
            cwd=ROOT, check=True, capture_output=True, text=True,
        ).stdout.strip()
        reviews, manifests = {}, {}
        for case in select_cases(network):
            generated_case = generated / "native-immediate" / case.identifier
            if generated_case.is_symlink():
                raise RuntimeError("Native Immediate generation path must not be a symlink")
            if generated_case.exists():
                shutil.rmtree(generated_case)
            subprocess.run(
                ["cargo", "run", "--locked", "-p", "seal-test-host", "--",
                 "immediate-corpus-request-qr-fixture", case.identifier, str(generated_case)],
                cwd=ROOT, check=True,
            )
            reviews[case.identifier], manifests[case.identifier] = verify_generated_request(case, generated_case)
            target = output / "native-producer" / case.identifier
            target.mkdir(parents=True)
            for source, destination in (
                ("manifest.json", "manifest.json"),
                ("expected-review.json", "expected-review.json"),
                ("account-pairing.cbor", "account-pairing.cbor"),
                ("request-qr/frames.json", "request-frames.json"),
            ):
                shutil.copyfile(generated_case / source, target / destination)
        (output / "native-producer-cases.json").write_bytes(lane_descriptor(network, reviews, manifests))
    print(json.dumps({"testFixtures": "public native-vault QR/review only", "isolatedSimulatorApp": True}))
