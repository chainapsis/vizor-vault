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
enabled = os.environ.get("VAULT_APP_TEST_CONDITIONS") == "VAULT_APP_E2E"
if enabled:
    assert os.environ["CONFIGURATION"] == "Debug"
    assert os.environ["PLATFORM_NAME"] == "iphonesimulator"
    assert os.environ["PRODUCT_BUNDLE_IDENTIFIER"] == "com.chainapsis.seal.e2e"
if output.is_symlink():
    raise RuntimeError("Test fixture output must not be a symlink")
if output.exists():
    shutil.rmtree(output)
if enabled:
    corpus_mode = os.environ.get("VAULT_NATIVE_PRODUCER_CORPUS", "native-roundtrip")
    if corpus_mode not in {
            "native-roundtrip", "native-immediate", "shared-routes", "signing-round-v1",
            "source-parts"}:
        raise RuntimeError("Unknown native-producer fixture corpus")
    generated = Path(os.environ["DERIVED_FILE_DIR"]) / "seal-app-e2e-qr"
    subprocess.run(["cargo", "run", "--locked", "-p", "vault-test-host", "--",
                    "vault-request-qr-fixture", str(generated)], cwd=ROOT, check=True)
    host_sdk = subprocess.run(["xcrun", "--sdk", "macosx", "--show-sdk-path"],
                              check=True, capture_output=True, text=True).stdout.strip()
    subprocess.run(["xcrun", "--sdk", "macosx", "swift", "-sdk", host_sdk,
                    str(ROOT / "scripts/receive-address-qr.swift"), str(generated)], cwd=ROOT, check=True)
    output.mkdir(parents=True)
    if intake_root := os.environ.get("VAULT_IOS_INTAKE_FAULT_FIXTURE_ROOT"):
        lane = runpy.run_path(str(ROOT / "scripts/verify-ios-intake-fault-e2e.py"))
        lane["package_intake_fault_fixtures"](
            Path(intake_root), output / "intake-faults")
    shutil.copyfile(generated / "frames.json", output / "request-frames.json")
    shutil.copyfile(generated / "receive-qr-decoded.json", output / "receive-qr-decoded.json")
    shutil.copyfile(
        ROOT
        / "crates/vault-mobile/test-fixtures/multiple-recipient-native-vault/request-frames.json",
        output / "multiple-recipient-request-frames.json",
    )
    shutil.copyfile(
        ROOT
        / "crates/vault-mobile/test-fixtures/independent-batch-native-vault/request-frames.json",
        output / "independent-batch-request-frames.json",
    )
    for profile in ("multiple-recipient", "independent-batch"):
        fixture = ROOT / "crates/vault-mobile/test-fixtures" / f"{profile}-native-vault"
        for name in ("review.json", "manifest.json"):
            shutil.copyfile(fixture / name, output / f"{profile}-{name}")
    for name in ("review.json", "manifest.json"):
        shutil.copyfile(ROOT / "fixtures/native-vault" / name, output / name)
    if corpus_mode not in {"source-parts", "signing-round-v1"}:
        hidden_source = ROOT / "artifacts/standard-ufvk-20261018/final2-hidden-producer"
        hidden_target = output / "passphrase-hidden"
        hidden_target.mkdir()
        for source, destination in (
            (hidden_source / "manifest.json", "manifest.json"),
            (hidden_source / "request-frames.json", "request-frames.json"),
            (ROOT / "artifacts/standard-ufvk-20261018/final2-hidden-native-roundtrip/native-review.json",
             "native-review.json"),
        ):
            shutil.copyfile(source, hidden_target / destination)
    shutil.copyfile(
        ROOT / "crates/vault-mobile/test-fixtures/spend-v2-review.json",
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
    if corpus_mode == "native-roundtrip":
        from ios_native_corpus import lane_descriptor, select_cases, verify_generated_request

        # Fixture selection is test data only; the app always starts Mainnet.
        network = os.environ.get("VAULT_E2E_FIXTURE_NETWORK", "testnet")
        if network not in {"mainnet", "testnet"}:
            raise ValueError("Unsupported test fixture network")
        reviews = {}
        for case in select_cases(network):
            generated_case = generated / "native-corpus" / case.identifier
            if generated_case.is_symlink():
                raise RuntimeError("Native corpus generation path must not be a symlink")
            if generated_case.exists():
                shutil.rmtree(generated_case)
            subprocess.run(
                ["cargo", "run", "--locked", "-p", "vault-test-host", "--",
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

        # Fixture selection is test data only; the app always starts Mainnet.
        network = os.environ.get("VAULT_E2E_FIXTURE_NETWORK", "testnet")
        if network not in {"mainnet", "testnet"}:
            raise ValueError("Unsupported test fixture network")
        reviews, manifests = {}, {}
        for case in select_cases(network):
            generated_case = generated / "native-immediate" / case.identifier
            if generated_case.is_symlink():
                raise RuntimeError("Native Immediate generation path must not be a symlink")
            if generated_case.exists():
                shutil.rmtree(generated_case)
            subprocess.run(
                ["cargo", "run", "--locked", "-p", "vault-test-host", "--",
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
    if corpus_mode == "signing-round-v1":
        round_fixtures = generated / "signing-round-v1"
        if round_fixtures.is_symlink():
            raise RuntimeError("Signing-round fixture generation path must not be a symlink")
        if round_fixtures.exists():
            shutil.rmtree(round_fixtures)
        subprocess.run(
            ["cargo", "run", "--locked", "--offline", "-p", "vault-test-host", "--bin",
             "package_signing_round_app_e2e", "--", str(round_fixtures)],
            cwd=ROOT, check=True,
        )
        shutil.copytree(round_fixtures, output / "signing-round-v1")
    print(json.dumps({"testFixtures": "public native-vault QR/review only", "isolatedSimulatorApp": True}))
