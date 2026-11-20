#!/usr/bin/env python3
"""Package public fixtures only into the explicit isolated Simulator test app."""
import json
import hashlib
import os
from pathlib import Path
import runpy
import shutil
import stat
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]


def _frozen_inputs(root_value):
    root = Path(root_value)
    root_info = root.lstat()
    if not stat.S_ISDIR(root_info.st_mode) or root.is_symlink():
        raise RuntimeError("Protocol-v1 staged root must be a real directory")
    manifest_path = root / "protocol-v1-manifest.json"
    manifest_info = manifest_path.lstat()
    if not stat.S_ISREG(manifest_info.st_mode) or manifest_path.is_symlink() \
            or not 1 <= manifest_info.st_size <= 2 * 1024 * 1024:
        raise RuntimeError("Protocol-v1 staged manifest is invalid")
    manifest_raw = manifest_path.read_bytes()
    manifest = json.loads(manifest_raw)
    runtime = manifest.get("families", {}).get("runtimeInputs") \
        if isinstance(manifest, dict) else None
    ur_types = manifest.get("urTypes") if isinstance(manifest, dict) else None
    namespace = manifest.get("protocolNamespace") if isinstance(manifest, dict) else None
    if (manifest.get("schema") != "vizor.vault-protocol-fixtures.v1"
            or not isinstance(namespace, str) or not 2 <= len(namespace) <= 8
            or any(character not in "abcdefghijklmnopqrstuvwxyz0123456789-"
                   for character in namespace)
            or not isinstance(runtime, dict)
            or runtime.get("root") != "runtime-inputs"
            or not isinstance(ur_types, dict)
            or ur_types != {
                "account": f"{namespace}-account",
                "signRequest": f"{namespace}-sign-request",
                "signResponse": f"{namespace}-sign-response",
                "roundRequest": f"{namespace}-round-request",
                "roundResponse": f"{namespace}-round-response",
                "batchRequest": f"{namespace}-batch-request",
                "batchResponse": f"{namespace}-batch-response",
            }):
        raise RuntimeError("Protocol-v1 staged manifest identity changed")
    files = manifest.get("files")
    if not isinstance(files, list):
        raise RuntimeError("Protocol-v1 staged file inventory is invalid")
    indexed = {}
    for entry in files:
        if (not isinstance(entry, dict) or set(entry) != {"bytes", "path", "sha256"}
                or type(entry["bytes"]) is not int or entry["bytes"] <= 0
                or not isinstance(entry["path"], str)
                or not isinstance(entry["sha256"], str) or len(entry["sha256"]) != 64
                or any(character not in "0123456789abcdef" for character in entry["sha256"])):
            raise RuntimeError("Protocol-v1 staged file commitment is invalid")
        relative = Path(entry["path"])
        if relative.is_absolute() or ".." in relative.parts or entry["path"] in indexed:
            raise RuntimeError("Protocol-v1 staged file path is invalid")
        indexed[entry["path"]] = entry
    return root, runtime, indexed


def _frozen_source(root, indexed, relative):
    relative = Path(relative)
    key = relative.as_posix()
    entry = indexed.get(key)
    if entry is None:
        raise RuntimeError(f"Protocol-v1 staged manifest omitted {key}")
    current = root
    for part in relative.parts:
        current /= part
        if current.is_symlink():
            raise RuntimeError(f"Protocol-v1 staged path is symlinked: {key}")
    info = current.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_size != entry["bytes"]:
        raise RuntimeError(f"Protocol-v1 staged file size changed: {key}")
    data = current.read_bytes()
    if len(data) != entry["bytes"] or hashlib.sha256(data).hexdigest() != entry["sha256"]:
        raise RuntimeError(f"Protocol-v1 staged file digest changed: {key}")
    return current


def _copy_frozen_file(root, indexed, relative, destination):
    source = _frozen_source(root, indexed, relative)
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source, destination)


def _copy_frozen_tree(root, indexed, relative, destination):
    prefix = Path(relative).as_posix().rstrip("/") + "/"
    names = sorted(path for path in indexed if path.startswith(prefix))
    if not names:
        raise RuntimeError(f"Protocol-v1 staged tree is absent: {relative}")
    source_root = root / relative
    actual = sorted(path.relative_to(root).as_posix()
                    for path in source_root.rglob("*") if path.is_file())
    if actual != names or any(path.is_symlink() for path in source_root.rglob("*")):
        raise RuntimeError(f"Protocol-v1 staged tree inventory changed: {relative}")
    destination.mkdir(parents=True)
    for name in names:
        _copy_frozen_file(root, indexed, name, destination / Path(name).relative_to(relative))


output = Path(os.environ["TARGET_BUILD_DIR"]) / os.environ["UNLOCALIZED_RESOURCES_FOLDER_PATH"] / "vault-app-e2e"
enabled = os.environ.get("VAULT_APP_TEST_CONDITIONS") == "VAULT_APP_E2E"
if enabled:
    assert os.environ["CONFIGURATION"] == "Debug"
    assert os.environ["PLATFORM_NAME"] == "iphonesimulator"
    assert os.environ["PRODUCT_BUNDLE_IDENTIFIER"] == "com.keplr.vizor.vault.e2e"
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
    generated = Path(os.environ["DERIVED_FILE_DIR"]) / "vault-app-e2e-qr"
    frozen = (_frozen_inputs(os.environ["VAULT_PROTOCOL_V1_STAGED_ROOT"])
              if os.environ.get("VAULT_PROTOCOL_V1_STAGED_ROOT") else None)
    if frozen:
        frozen_root, runtime_inputs, frozen_index = frozen
    else:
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
    if frozen:
        request_root = runtime_inputs.get("requestQr")
        if request_root != "runtime-inputs/request-qr":
            raise RuntimeError("Protocol-v1 request runtime input changed")
        _copy_frozen_file(frozen_root, frozen_index, f"{request_root}/frames.json",
                          output / "request-frames.json")
        _copy_frozen_file(frozen_root, frozen_index, f"{request_root}/receive-qr-decoded.json",
                          output / "receive-qr-decoded.json")
    else:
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
            if frozen:
                corpus_root = runtime_inputs.get("nativeCorpusQr")
                if corpus_root != "runtime-inputs/native-corpus-qr":
                    raise RuntimeError("Protocol-v1 native corpus runtime input changed")
                generated_case = frozen_root / corpus_root / case.identifier
            else:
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
                ("account-export.cbor", "account-export.cbor"),
                ("request-qr/frames.json", "request-frames.json"),
            ):
                if frozen:
                    _copy_frozen_file(
                        frozen_root, frozen_index,
                        f"{corpus_root}/{case.identifier}/{source}", target / destination)
                else:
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
            if frozen:
                immediate_root = runtime_inputs.get("nativeImmediateQr")
                if immediate_root != "runtime-inputs/native-immediate-qr":
                    raise RuntimeError("Protocol-v1 Immediate runtime input changed")
                generated_case = frozen_root / immediate_root / case.identifier
            else:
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
                ("account-export.cbor", "account-export.cbor"),
                ("request-qr/frames.json", "request-frames.json"),
            ):
                if frozen:
                    _copy_frozen_file(
                        frozen_root, frozen_index,
                        f"{immediate_root}/{case.identifier}/{source}", target / destination)
                else:
                    shutil.copyfile(generated_case / source, target / destination)
        (output / "native-producer-cases.json").write_bytes(lane_descriptor(network, reviews, manifests))
    if corpus_mode == "signing-round-v1":
        if frozen:
            round_root = runtime_inputs.get("signingRound")
            if round_root != "runtime-inputs/signing-round-v1":
                raise RuntimeError("Protocol-v1 signing-round runtime input changed")
            _copy_frozen_tree(frozen_root, frozen_index, round_root,
                              output / "signing-round-v1")
        else:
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
    if corpus_mode == "source-parts" and frozen:
        source_part_root = runtime_inputs.get("sourcePartBoundary")
        if source_part_root != "runtime-inputs/source-part-boundary":
            raise RuntimeError("Protocol-v1 source-part runtime input changed")
        _copy_frozen_tree(
            frozen_root, frozen_index, source_part_root, output / "source-parts")
    print(json.dumps({"testFixtures": "public native-vault QR/review only", "isolatedSimulatorApp": True}))
