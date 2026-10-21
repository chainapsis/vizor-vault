#!/usr/bin/env python3
"""Verify the exact private Companion, canonical PoC and native test catalog.

Schema 3 binds source/tree/provenance plus an immutable fully-qualified test
catalog. Every normal and resource-gated shared-spend command must execute the
exact reviewed set; missing public parameters, frozen corpus inputs, skips,
extra names and stale listings fail closed. App, simulator and physical-device
acceptance remain separate evidence.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import runpy
import re
import shlex
import shutil
import subprocess
import sys
import time

from cargo_native_cache import (
    COMPANION_SOURCE, POC_SOURCE, CacheLease, collect_identity, compiler_environment,
    filesystem_source_inventory, git_source_inventory, local_workspace_packages,
    helper_sha256, marker_value, pin_cache_environment, require_identity_unchanged,
)


ROOT = Path(__file__).resolve().parents[1]
SOURCE = runpy.run_path(str(ROOT / "scripts/private-companion-source.py"))
SNAPSHOT = runpy.run_path(str(ROOT / "scripts/verify-companion-validation-snapshot.py"))
GIT = SOURCE["run_git"]
SOURCE["GIT_ENV"]["GIT_OPTIONAL_LOCKS"] = "0"
VECTOR_PATH = "fixtures/companion-account/vectors.json"
VIZOR_VECTOR_PATH = "rust/src/wallet/offline/fixtures/account-vectors.json"
SCOPE = "native-shared-spend-durable-submission-original-pczt-and-resource-verification"
CATALOG = runpy.run_path(str(ROOT / "scripts/vizor-native-test-catalog.py"))
EXPECTED_TESTS = CATALOG["EXPECTED_TESTS"]
RESOURCE_TESTS = CATALOG["RESOURCE_TESTS"]
INVENTORY_PROVENANCE = CATALOG["INVENTORY_PROVENANCE"]
VIZOR_SELECTORS = (
    "wallet::offline::", "wallet::sync::offline_signing::tests::",
    "api::offline_signing::tests::", "wallet::ledger::operations::tests::",
    "wallet::keystone::", "wallet::keys::", "api::voting::",
    "api::voting_session::", "wallet::sync::send::gift_card_input::",
    "wallet::sync::tests::", "wallet::sync::proposal_locks::tests::",
    "wallet::sync::pczt::tests::", "wallet::sync::send::tests::",
    "wallet::ledger::operations::mined_recovery_tests::",
    "wallet::sync::send::producer_vectors::",
)
POC_CHECKS = [
    ["cargo", "test", "--locked", "--offline", "-p", "seal-protocol"],
    ["cargo", "test", "--locked", "--offline", "-p", "seal-test-host", "--", "--include-ignored"],
    ["cargo", "test", "--locked", "--offline", "-p", "seal-core"],
]
DEFAULT_SELECTOR_SKIPS = {
    "wallet::offline::": (
        "wallet::offline::signing::shared_spend::tests::context::sapling_context_proves_extracts_and_revalidates_with_both_legitimate_keys",
    ),
    "wallet::sync::send::producer_vectors::": (
        "wallet::sync::send::producer_vectors::internal_sapling_watch::internal_sapling_self_final_transaction_is_mined_received_and_reopened",
        "wallet::sync::send::producer_vectors::native_lifecycle::paired_sapling_owner_proves_checkpoints_and_restarts_with_both_parameters",
        "wallet::sync::send::producer_vectors::native_lifecycle::valid_cached_parameters_do_not_open_public_sapling_quotes",
        "wallet::sync::send::producer_vectors::native_roundtrip::frozen::frozen_native_producer_originals_gain_only_proofs_and_finalize_captured_responses",
        "wallet::sync::send::producer_vectors::public_sapling_app::public_sapling_native_owner_uses_context_qr_proofs_checkpoint_and_one_submission",
        "wallet::sync::send::producer_vectors::routed_app::serve_current_shared_spend_app_fixture",
        "wallet::sync::send::producer_vectors::paired_platform::serve_connect_created_core_platform_fixture",
        "wallet::sync::send::producer_vectors::paired_platform::serve_connect_created_ordinary_platform_fixture",
    ),
}
VIZOR_CHECKS = [
    ["cargo", "test", "--locked", "--offline", "--manifest-path", "rust/Cargo.toml", "--lib", selector]
    for selector in VIZOR_SELECTORS
]
for command in VIZOR_CHECKS:
    selector = command[command.index("--lib") + 1]
    if selector == "wallet::sync::send::tests::":
        command.extend(["--", "--include-ignored"])
    elif selector in DEFAULT_SELECTOR_SKIPS:
        command.append("--")
        for test_name in DEFAULT_SELECTOR_SKIPS[selector]:
            command.extend(["--skip", test_name])
VIZOR_CHECKS += [
    ["cargo", "test", "--locked", "--offline", "--manifest-path", "rust/Cargo.toml", "-p", package]
    for package in ("seal-core", "seal-protocol")
]
RESOURCE_CASES = (
    ("sapling-context-proof", True),
    ("producer-sapling-cache", True),
    ("producer-sapling-owner", True),
    ("producer-public-sapling-owner", True),
    ("producer-internal-watch", True),
    ("producer-frozen-roundtrip", True),
    ("producer-native-roundtrip", False),
)
for case, ignored in RESOURCE_CASES:
    command = ["cargo", "test", "--locked", "--offline", "--manifest-path", "rust/Cargo.toml", "--lib", RESOURCE_TESTS[case][0], "--"]
    if ignored:
        command.append("--ignored")
    command.append("--exact")
    VIZOR_CHECKS.append(command)

DOC_PATTERN = re.compile(r"(?:^|/)seal-core/src/lib\.rs - AuthorizedRequest \(line \d+\) - compile fail$")
# Compatibility aliases keep the pure-Python regression suite readable while
# acceptance is driven exclusively by EXPECTED_TESTS and exact command keys.
OWNER_SELECTOR = "wallet::sync::offline_signing::tests::"
OUTBOX_SELECTOR = "wallet::ledger::operations::tests::"
REQUIRED_VIZOR_TESTS = {name.removeprefix("wallet::offline::") for name in EXPECTED_TESTS["vizor:wallet::offline::"]}
REQUIRED_OWNER_TESTS = {name.removeprefix(OWNER_SELECTOR) for name in EXPECTED_TESTS["vizor:" + OWNER_SELECTOR]}
REQUIRED_OUTBOX_TESTS = {name.removeprefix(OUTBOX_SELECTOR) for name in EXPECTED_TESTS["vizor:" + OUTBOX_SELECTOR]}
POC_TEST_COUNTS = {name: len(EXPECTED_TESTS["poc:" + name]) for name in ("seal-protocol", "seal-test-host", "seal-core")}
REQUIRED_POC_TESTS = {name: set(EXPECTED_TESTS["poc:" + name]) for name in POC_TEST_COUNTS}
VIZOR_REGRESSION_COUNTS = {selector: len(EXPECTED_TESTS["vizor:" + selector]) for selector in VIZOR_SELECTORS[4:]}



class VerificationError(RuntimeError):
    """A bundle or verification result failed its acceptance checks."""


def require_bundle_manifest(path: Path) -> None:
    if path != ROOT / "integration/vizor/pairing.toml":
        raise VerificationError("Verify the canonical full-source integration/vizor/pairing.toml binding")


def execution_environment(target: Path) -> dict:
    environment = SOURCE["clean_git_environment"]()
    for key in compiler_environment(environment):
        environment.pop(key, None)
    for key in list(environment):
        if (key.startswith("CARGO_") and key != "CARGO_HOME") or key in {
            "RUSTFLAGS", "RUSTC", "RUSTDOC", "RUSTC_BOOTSTRAP", "RUSTC_WRAPPER", "RUSTC_WORKSPACE_WRAPPER",
        }:
            environment.pop(key, None)
    environment.update({"CARGO_NET_OFFLINE": "true", "CARGO_BUILD_JOBS": "2", "RUSTUP_TOOLCHAIN": "1.97.1"})
    return pin_cache_environment(environment, target)


def toolchain_provenance(checkouts: list[Path], target: Path) -> dict:
    cargo_home = Path(os.environ.get("CARGO_HOME", str(Path.home() / ".cargo"))).absolute()
    candidates = {cargo_home / "config", cargo_home / "config.toml"}
    for checkout in checkouts:
        for parent in [checkout, checkout / "rust", *checkout.parents]:
            candidates.update([parent / ".cargo/config", parent / ".cargo/config.toml"])
    if any(path.exists() or path.is_symlink() for path in candidates):
        raise VerificationError("Unexpected Cargo configuration would override the pinned verification environment")
    environment = execution_environment(target)
    rustup = shutil.which("rustup")
    if rustup is None:
        raise VerificationError("Pinned Rust toolchain resolver is unavailable")
    receipt = {"toolchain": "1.97.1", "cargo_home": str(cargo_home), "cargo_configuration": "none", "tools": {}}
    for name, flags in [("cargo", ["--version"]), ("rustc", ["--version", "--verbose"])]:
        selected = subprocess.run([rustup, "which", "--toolchain", "1.97.1", name], env=environment, capture_output=True, text=True, check=True)
        executable = Path(selected.stdout.strip()).resolve(strict=True)
        version = subprocess.run([str(executable), *flags], env=environment, capture_output=True, text=True, check=True)
        receipt["tools"][name] = {"path": str(executable), "sha256": SOURCE["sha256"](executable), "version": version.stdout.strip()}
    return receipt


def expected_test_key(arguments: list[str]) -> str:
    command = tuple(arguments)
    for package_command in POC_CHECKS:
        if command == tuple(package_command):
            return "poc:" + package_command[package_command.index("-p") + 1]
    for candidate in VIZOR_CHECKS:
        if command != tuple(candidate):
            continue
        if "--lib" in candidate:
            target = candidate[candidate.index("--lib") + 1]
            for case, _ignored in RESOURCE_CASES:
                if RESOURCE_TESTS[case][0] == target:
                    return "resource:" + case
            return "vizor:" + target
        return "vizor:" + candidate[-1]
    raise VerificationError("Unexpected test-output scope")


def verify_test_output(arguments: list[str], output: str) -> dict:
    if arguments[1] != "test":
        return {}
    key = expected_test_key(arguments)
    all_passed = re.findall(r"(?m)^test (.+) \.\.\. ok$", output)
    documents = [name for name in all_passed if name.endswith(" - compile fail")]
    passed = [name for name in all_passed if name not in documents]
    if re.search(r"(?m)^test .+ \.\.\. (?:ignored|FAILED)", output):
        raise VerificationError("A required test failed or was skipped")
    expected = set(RESOURCE_TESTS[key.removeprefix("resource:")]) if key.startswith("resource:") else set(EXPECTED_TESTS[key])
    if set(passed) != expected or len(passed) != len(expected):
        raise VerificationError(f"The exact frozen native test set is incomplete for {key}")
    requires_document = key in {"poc:seal-core", "vizor:seal-core"}
    if requires_document:
        if len(documents) != 1 or DOC_PATTERN.search(documents[0]) is None:
            raise VerificationError("The one-use AuthorizedRequest compile-failure check is incomplete")
    elif documents:
        raise VerificationError("An unexpected documentation test entered the bounded scope")
    return {"catalog": key, "passed": len(passed), "failed": 0, "ignored": 0,
            "names": sorted(passed), "doc_passed": len(documents), "doc_names": documents}


def publish_report(output: Path, receipt: dict) -> None:
    pending = output / "report.pending.json"
    with pending.open("x", encoding="utf-8") as handle:
        json.dump(receipt, handle, indent=2)
        handle.write("\n")
        handle.flush()
        os.fsync(handle.fileno())
    pending.replace(output / "report.json")


PARAMETER_CONTRACT = {
    "sapling_spend_params": (47_958_396, "sapling_spend_params_sha256"),
    "sapling_output_params": (3_592_860, "sapling_output_params_sha256"),
}


def regular_file_digest(path: Path, label: str) -> tuple[int, str]:
    if not path.is_file() or path.is_symlink():
        raise VerificationError(f"{label} must be a regular immutable input file")
    return path.stat().st_size, SOURCE["sha256"](path)


def poc_parameter_directory(arguments: argparse.Namespace) -> Path:
    spend = arguments.sapling_spend_params.absolute()
    output = arguments.sapling_output_params.absolute()
    if (spend.name != "sapling-spend.params" or output.name != "sapling-output.params"
            or spend.parent != output.parent):
        raise VerificationError(
            "PoC proof tests require the two pinned Sapling files under their canonical names in one directory"
        )
    return spend.parent


def verify_resources(arguments: argparse.Namespace, manifest: dict) -> dict:
    receipt = {"parameters": {}, "frozen_native_producer": {},
               "poc_parameter_directory": str(poc_parameter_directory(arguments))}
    for attribute, (expected_size, hash_field) in PARAMETER_CONTRACT.items():
        size, digest = regular_file_digest(getattr(arguments, attribute).absolute(), attribute)
        if size != expected_size or digest != manifest[hash_field]:
            raise VerificationError(f"{attribute} does not match the pinned public parameter")
        receipt["parameters"][attribute] = {"bytes": size, "sha256": digest}
    corpus = arguments.frozen_native_producer_dir.absolute()
    if not corpus.is_dir() or corpus.is_symlink():
        raise VerificationError("The frozen native producer corpus must be a regular directory")
    index = corpus / "INDEX.json"
    _size, index_digest = regular_file_digest(index, "frozen_native_producer_index")
    if index_digest != manifest["frozen_native_producer_index_sha256"]:
        raise VerificationError("The frozen native producer corpus index is not the reviewed corpus")
    report_path = arguments.native_response_report.absolute()
    report_size, report_digest = regular_file_digest(report_path, "native_response_report")
    try:
        report = json.loads(report_path.read_text(encoding="utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise VerificationError("The native response report is not valid JSON") from error
    if report.get("status") != "pass":
        raise VerificationError("The native response report is not a passing immutable input")
    receipt["frozen_native_producer"] = {
        "index_sha256": index_digest,
        "response_report": {"bytes": report_size, "sha256": report_digest, "status": "pass"},
    }
    return receipt


def fresh_resource_destination(output: Path, name: str) -> Path:
    destination = output / name
    SOURCE["reject_symlink_components"](destination, allow_missing_leaf=True)
    if destination.exists() or destination.is_symlink():
        raise VerificationError(f"The {name} resource destination must not exist before dispatch")
    return destination


def resource_environment(command: list[str], base: dict, arguments: argparse.Namespace, output: Path) -> dict:
    environment = dict(base)
    if command in POC_CHECKS and "seal-test-host" in command:
        environment["SEAL_SAPLING_PARAMS_DIR"] = str(poc_parameter_directory(arguments))
        return environment
    target = command[command.index("--lib") + 1] if "--lib" in command else None
    test_name = next((name for names in RESOURCE_TESTS.values() for name in names if name == target), None)
    if test_name is None:
        return environment
    environment.update({
        "VIZOR_SAPLING_SPEND_PARAMS": str(arguments.sapling_spend_params.absolute()),
        "VIZOR_SAPLING_OUTPUT_PARAMS": str(arguments.sapling_output_params.absolute()),
    })
    if test_name in RESOURCE_TESTS["producer-native-roundtrip"]:
        destination = fresh_resource_destination(output, "resource-native-roundtrip")
        environment.update({"VIZOR_PROVE_NATIVE_ROUNDTRIP": "1", "VIZOR_NATIVE_ROUNDTRIP_FIXTURE_DIR": str(destination)})
    elif test_name in RESOURCE_TESTS["producer-frozen-roundtrip"]:
        destination = fresh_resource_destination(output, "resource-frozen-proof")
        environment.update({
            "VIZOR_FROZEN_NATIVE_PRODUCER_DIR": str(arguments.frozen_native_producer_dir.absolute()),
            "VIZOR_NATIVE_RESPONSE_REPORT": str(arguments.native_response_report.absolute()),
            "VIZOR_FROZEN_PRODUCER_PROOF_DIR": str(destination),
        })
    elif test_name in RESOURCE_TESTS["producer-internal-watch"]:
        destination = fresh_resource_destination(output, "resource-internal-watch")
        environment["VIZOR_INTERNAL_SAPLING_WATCH_DIR"] = str(destination)
    return environment

def source_snapshot(path: Path) -> dict:
    """Bind this checkout and protected refs while other worktrees can commit."""
    untracked = GIT(["ls-files", "--others", "--exclude-standard", "-z"], cwd=path).stdout
    head_ref = GIT(["rev-parse", "--symbolic-full-name", "HEAD"], cwd=path).stdout.strip()
    watched_refs = {"refs/heads/main", "refs/remotes/origin/main"}
    if head_ref.startswith("refs/heads/"):
        watched_refs.update({head_ref, "refs/remotes/origin/" + head_ref.removeprefix("refs/heads/")})
    return {
        "head": GIT(["rev-parse", "HEAD"], cwd=path).stdout.strip(),
        "head_ref": head_ref,
        "refs": GIT(["for-each-ref", "--format=%(refname) %(objectname)", *sorted(watched_refs)], cwd=path).stdout,
        "status_sha256": hashlib.sha256(GIT(["status", "--porcelain=v1", "-z"], cwd=path, text=False).stdout).hexdigest(),
        "diff_sha256": hashlib.sha256(GIT(["diff", "--binary", "HEAD"], cwd=path, text=False).stdout).hexdigest(),
        "working_source_sha256": SOURCE["working_source_digest"](path),
        "untracked": {
            name: hashlib.sha256((path / name).read_bytes()).hexdigest()
            for name in untracked.split("\0") if name and (path / name).is_file()
        },
    }


def test_command(command: str) -> list[str]:
    # Commands are arguments, never shell source. Keep this bounded bundle to
    # offline Cargo tests instead of executing arbitrary manifest programs.
    if any(char in command for char in "\n\r;|&<>$`"):
        raise VerificationError("Manifest test commands may not contain shell syntax")
    arguments = shlex.split(command)
    if arguments[:2] != ["cargo", "test"] or not {"--locked", "--offline"} <= set(arguments):
        raise VerificationError("Manifest checks must be cargo test --locked --offline commands")
    if any(value.startswith(("--config", "-Z")) for value in arguments):
        raise VerificationError("Manifest commands may not override Cargo configuration")
    return arguments


def assemble_poc(revision: str, destination: Path) -> str:
    SOURCE["reject_symlink_components"](destination, allow_missing_leaf=True)
    if destination.exists() or ROOT / "artifacts" not in destination.parents:
        raise VerificationError("Pinned PoC assembly must use a new private artifacts directory")
    destination.mkdir(mode=0o700)
    GIT(["init", "--quiet"], cwd=destination)
    guard = SOURCE["install_push_guard"](destination)
    SOURCE["verify_guard"](destination, guard)
    GIT(["-c", "protocol.allow=never", "-c", "protocol.file.allow=always",
         "fetch", "--quiet", "--no-tags", str(ROOT), revision], cwd=destination)
    GIT(["checkout", "--quiet", "--detach", "FETCH_HEAD"], cwd=destination)
    if GIT(["rev-parse", "HEAD"], cwd=destination).stdout.strip() != revision:
        raise VerificationError("PoC source does not match the paired revision")
    SOURCE["verify_guard"](destination, guard)
    return guard


def run_check(
    arguments: list[str], cwd: Path, target: Path, log_path: Path,
    environment: dict | None = None, cargo_path: str | None = None,
) -> dict:
    environment = environment or execution_environment(target)
    if cargo_path is None:
        rustup = shutil.which("rustup")
        if rustup is None:
            raise VerificationError("Pinned Rust toolchain resolver is unavailable")
        selected = subprocess.run(
            [rustup, "which", "--toolchain", "1.97.1", "cargo"],
            env=environment, capture_output=True, text=True, check=True,
        )
        cargo_path = selected.stdout.strip()
    executable = Path(cargo_path).resolve(strict=True)
    started = time.monotonic()
    machine_output = arguments[1] in {"metadata", "tree"} or any(
        value.startswith("--message-format") for value in arguments)
    stderr_path = log_path.with_suffix(".stderr.log") if machine_output else None
    with log_path.open("x", encoding="utf-8") as log:
        if stderr_path is not None:
            with stderr_path.open("x", encoding="utf-8") as stderr:
                result = subprocess.run([str(executable), *arguments[1:]], cwd=cwd, env=environment, stdout=log, stderr=stderr)
        else:
            result = subprocess.run([str(executable), *arguments[1:]], cwd=cwd, env=environment, stdout=log, stderr=subprocess.STDOUT)
    receipt = {
        "arguments": arguments, "executable": str(executable), "executable_sha256": SOURCE["sha256"](executable), "source": str(cwd), "target": str(target),
        "log": str(log_path), "log_sha256": SOURCE["sha256"](log_path),
        "exit_code": result.returncode, "seconds": round(time.monotonic() - started, 3),
    }
    if stderr_path is not None:
        receipt.update(stderr_log=str(stderr_path), stderr_sha256=SOURCE["sha256"](stderr_path))
    if result.returncode:
        failure = VerificationError(f"Verification command failed; inspect {log_path}")
        failure.receipt = receipt
        raise failure
    receipt["tests"] = verify_test_output(arguments, log_path.read_text(encoding="utf-8"))
    return receipt


def collect_production_context(
    companion: Path, target: Path, output: Path, *, toolchain: dict | None = None,
    environment: dict | None = None, cargo_path: str | None = None,
    metadata_receipt: dict | None = None, before_inputs: dict | None = None,
) -> dict:
    """Collect one normal library check; callers never supply a safety assertion."""
    companion, target, output = companion.absolute(), target.absolute(), output.absolute()
    if output.exists():
        raise VerificationError("Production evidence output must be a fresh directory")
    SOURCE["reject_symlink_components"](output, allow_missing_leaf=True)
    output.mkdir()
    receipt = {
        "schema": "vizor.production-validation-context.v1", "status": "preflight", "cwd": str(companion),
        "target": {"kind": "host", "directory": str(target)}, "checks": {},
    }
    try:
        publish_report(output, receipt)
        receipt["before"] = before_inputs if before_inputs is not None else SNAPSHOT["production_inputs"](companion)
        publish_report(output, receipt)
        tools = toolchain or toolchain_provenance([companion], target)
        environment = environment or execution_environment(target)
        cargo_path = cargo_path or tools["tools"]["cargo"]["path"]
        selected_environment = compiler_environment(environment)
        selected_environment.update({key: environment[key] for key in
                                     ("CARGO_NET_OFFLINE", "CARGO_BUILD_JOBS", "CARGO_HOME") if key in environment})
        receipt.update(toolchain=tools, environment=selected_environment)
        SNAPSHOT["verify_production_environment"](selected_environment, tools, target)
        if str(Path(cargo_path).resolve(strict=True)) != tools["tools"]["cargo"]["path"]:
            raise VerificationError("The production Cargo executable differs from the pinned toolchain")
        receipt["status"] = "collecting"
        # Before/pending state precedes every child. Default callers receive the
        # internally pinned toolchain; inherited SDK/compiler overrides cannot
        # leak into the controlled host check.
        publish_report(output, receipt)
        for name, command in SNAPSHOT["production_commands"]().items():
            receipt["pending_command"] = {"phase": name, "arguments": command}
            publish_report(output, receipt)
            if name == "metadata" and metadata_receipt is not None:
                receipt["checks"][name] = metadata_receipt
            else:
                receipt["checks"][name] = run_check(
                    command, companion, target, output / (name + ".log"),
                    environment=environment, cargo_path=cargo_path)
            publish_report(output, receipt)
            if name == "metadata":
                SNAPSHOT["verify_graph_structure"](
                    json.loads(Path(receipt["checks"][name]["log"]).read_text()), companion)
        receipt["after"] = SNAPSHOT["production_inputs"](companion)
        publish_report(output, receipt)
        checks = receipt["checks"]
        metadata = json.loads(Path(checks["metadata"]["log"]).read_text())
        captured_outputs = output / "outputs"
        captured_outputs.mkdir()
        receipt["artifact_snapshots"] = SNAPSHOT["compiler_outputs"](
            metadata, SNAPSHOT["compiler_messages"](Path(checks["compiler"]["log"])), target, captured_outputs)
        receipt["artifact_files"] = {name: record["sha256"] for name, record in receipt["artifact_snapshots"].items()}
        if receipt["before"] != receipt["after"]:
            raise VerificationError("Production source changed during the normal check")
        receipt.pop("pending_command", None)
        receipt["status"] = "complete"
        path = output / "context.json"
        pending = output / "context.pending.json"
        with pending.open("x") as handle:
            json.dump(receipt, handle, indent=2)
            handle.write("\n")
        SNAPSHOT["_verify_production_context"](metadata, companion, pending)
        pending.replace(path)
        publish_report(output, receipt)
        return {"path": str(path), "sha256": SOURCE["sha256"](path), "checks": checks}
    except Exception as error:
        receipt["status"] = "failed"
        receipt["error"] = str(error)
        if "after" not in receipt:
            try:
                receipt["after"] = SNAPSHOT["production_inputs"](companion)
            except Exception as observation_error:
                receipt["after_error"] = str(observation_error)
        if hasattr(error, "receipt"):
            receipt["failed_command"] = error.receipt
        # A failed final publication must not leave an acceptable context.
        # Keep the candidate and raw output for diagnosis, with a durable failure
        # tombstone that the public verifier always rejects.
        with (output / "failure.json").open("x") as handle:
            json.dump(receipt, handle, indent=2)
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
        completed = output / "context.json"
        if completed.exists():
            completed.replace(output / "failed-context.json")
        if not (output / "report.pending.json").exists():
            publish_report(output, receipt)
        raise


def verify_validation_boundary(
    poc: Path,
    vizor: Path,
    manifest: dict,
    metadata: Path,
    production_context: Path,
) -> dict:
    try:
        receipt = SNAPSHOT["verify_sources"](poc, vizor, manifest["poc_revision"])
        receipt.update(SNAPSHOT["verify_graph"](json.loads(metadata.read_text()), vizor, production_context))
    except (SNAPSHOT["SnapshotError"], ValueError, KeyError) as error:
        raise VerificationError("The pinned companion validation source or graph is invalid") from error
    if receipt["tree"] != manifest["poc_tree"]:
        raise VerificationError("The validation snapshot canonical tree differs from schema 3")
    if receipt["provenance_sha256"] != manifest["validation_snapshot_provenance_sha256"]:
        raise VerificationError("The generated validation snapshot provenance differs from schema 3")
    receipt["metadata_sha256"] = SOURCE["sha256"](metadata)
    return receipt


def verify_vectors(poc: Path, vizor: Path, generated: Path) -> str:
    original = (poc / VECTOR_PATH).read_bytes()
    if generated.read_bytes() != original or (vizor / VIZOR_VECTOR_PATH).read_bytes() != original:
        raise VerificationError("Independent companion vectors differ from the pinned PoC generator")
    document = json.loads(original)
    if document.get("schema") != "vizor.offline-account-vectors.v1" or document.get("synthetic") is not True:
        raise VerificationError("Unexpected companion vector identity")
    expected = {"ordinary-send", "native-vault"}
    cases = document.get("cases", [])
    if len(cases) != 2 or {case.get("name") for case in cases} != expected:
        raise VerificationError("Both original synthetic account vectors are required")
    for case in cases:
        name = case["name"]
        raw = (poc / "fixtures" / name / "account-export.cbor").read_bytes()
        if bytes.fromhex(case["envelope_hex"]) != raw or hashlib.sha256(raw).hexdigest() != case["envelope_sha256"]:
            raise VerificationError("Account vector does not match its original canonical envelope")
    return hashlib.sha256(original).hexdigest()


def verify(arguments: argparse.Namespace) -> dict:
    manifest_path = arguments.manifest.absolute()
    require_bundle_manifest(manifest_path)
    manifest = SOURCE["validate_manifest"](manifest_path, SOURCE["load_manifest"](manifest_path))
    provenance_fields = {
        "native_inventory_manifest_sha256": INVENTORY_PROVENANCE["manifest_sha256"],
        "native_inventory_sha256": INVENTORY_PROVENANCE["inventory_sha256"],
        "native_test_catalog_sha256": SOURCE["sha256"](ROOT / "scripts/vizor-native-test-catalog.py"),
    }
    if any(manifest[name] != value for name, value in provenance_fields.items()):
        raise VerificationError("The manifest native inventory provenance is not the reviewed immutable catalog")
    poc_commands = [test_command(value) for value in manifest["poc_commands"]]
    vizor_commands = [test_command(value) for value in manifest["vizor_commands"]]
    if poc_commands != POC_CHECKS or vizor_commands != VIZOR_CHECKS:
        raise VerificationError("Manifest checks do not match the native ordinary owner verification scope")
    source = arguments.source.absolute()
    output = arguments.output.absolute()
    SOURCE["reject_symlink_components"](output, allow_missing_leaf=True)
    if ROOT / "artifacts" not in output.parents or output.exists():
        raise VerificationError("Output must be a new directory below the private PoC artifacts directory")
    if source == ROOT or source in output.parents:
        raise VerificationError("Output may not be within the pinned companion source")
    companion = SOURCE["validate_companion"](source, manifest)
    canonical_source = SOURCE["validate_poc_binding"](
        manifest["poc_revision"],
        manifest["poc_tree"],
        manifest["historical_vector_hash"],
    )
    resources = verify_resources(arguments, manifest)
    before = {"vizor": source_snapshot(source), "poc": source_snapshot(ROOT)}
    bundle_hash = SOURCE["sha256"](manifest_path)
    output.mkdir(mode=0o700, parents=True)
    poc = output / "poc-source"
    vizor = source
    receipt = {
        "schema": "vizor.private-integration-verification.v3", "status": "running",
        "scope": SCOPE, "manifest": "integration/vizor/pairing.toml", "manifest_sha256": bundle_hash,
        "verifier_sources": {name: SOURCE["sha256"](ROOT / "scripts" / name) for name in ("verify-vizor-integration.py", "vizor-native-test-catalog.py", "verify-vizor-integration.sh", "private-companion-source.py", "verify-companion-validation-snapshot.py", "cargo_native_cache.py")},
        "poc_revision": manifest["poc_revision"], "poc_tree": manifest["poc_tree"],
        "validation_snapshot_provenance_sha256": manifest["validation_snapshot_provenance_sha256"],
        "canonical_source": canonical_source,
        "vizor_base": manifest["base_commit"],
        "source_model": "full-private-repository", "companion_repository": manifest["companion_repository"],
        "companion_revision": manifest["companion_revision"], "companion": companion,
        "expected_tree": manifest["expected_tree"], "native_inventory": INVENTORY_PROVENANCE, "resources": resources, "checks": [],
        "cache_reused": arguments.reuse_cache,
        "limitations": ["The exact native catalog is frozen from immutable listings; this receipt exists only after executing every required command and resource-gated case", "Flutter and app checks run separately", "No physical camera acceptance", "Native proposal owner, atomic checkpoint, owned submission/reconciliation/ACK and synthetic SQLite/QR/proof/restart checks; no application lifecycle wiring or complete transaction app E2E", "Synthetic RPC and stored scan observations do not establish named-chain submission or confirmation", "Temporary ordinary-heap copies of non-secret request/QR metadata remain", "No physical device acceptance", "Cargo offline dependency mode; no process network sandbox", "Raw Cargo metadata may merge the same-path native-vault dev dependency; only the bound normal host --lib compiler artifacts attest feature-free production SDKs, not tests or linked runtime"],
    }
    poc_target = ROOT / "artifacts/canonical-poc-integration-target" if arguments.reuse_cache else output / "poc-target"
    vizor_target = ROOT / "artifacts/vizor-integration-target" if arguments.reuse_cache else output / "vizor-target"
    cache_leases = []
    cache_identities = {}
    cache_environments = {}
    cache_packages = {}
    try:
        for target in (poc_target, vizor_target):
            SOURCE["reject_symlink_components"](target, allow_missing_leaf=True)
        poc_guard = assemble_poc(manifest["poc_revision"], poc)
        receipt["toolchain"] = toolchain_provenance([poc, vizor], poc_target)
        if arguments.reuse_cache:
            cache_environments = {
                "poc": execution_environment(poc_target),
                "vizor": execution_environment(vizor_target),
            }
            cache_identities = {
                "poc": collect_identity(
                    poc, cache_environments["poc"], POC_SOURCE,
                    filesystem_source_inventory(poc, POC_SOURCE),
                ),
                "vizor": collect_identity(
                    vizor, cache_environments["vizor"], COMPANION_SOURCE,
                    git_source_inventory(vizor, COMPANION_SOURCE),
                ),
            }
            for lane, target in (("poc", poc_target), ("vizor", vizor_target)):
                lease = CacheLease(target, cache_identities[lane])
                cache_leases.append(lease)
            require_identity_unchanged(
                cache_identities["poc"], poc, cache_environments["poc"], POC_SOURCE,
                filesystem_source_inventory(poc, POC_SOURCE),
            )
            require_identity_unchanged(
                cache_identities["vizor"], vizor, cache_environments["vizor"],
                COMPANION_SOURCE, git_source_inventory(vizor, COMPANION_SOURCE),
            )
        metadata = output / "companion-metadata.json"
        production_before = SNAPSHOT["production_inputs"](vizor)
        receipt["production_before"] = production_before
        receipt["pending_command"] = {"phase": "production-metadata", "arguments": SNAPSHOT["production_commands"]()["metadata"]}
        publish_report(output, receipt)
        receipt["checks"].append(run_check(
            ["cargo", "metadata", "--locked", "--offline", "--manifest-path", "rust/Cargo.toml", "--format-version", "1"],
            vizor, vizor_target, metadata,
            **({"environment": cache_environments["vizor"],
                "cargo_path": cache_identities["vizor"].cargo_path}
               if arguments.reuse_cache else {}),
        ))
        if arguments.reuse_cache:
            poc_metadata = output / "poc-metadata.json"
            receipt["checks"].append(run_check(
                ["cargo", "metadata", "--locked", "--offline", "--format-version", "1"],
                poc, poc_target, poc_metadata, cache_environments["poc"],
                cache_identities["poc"].cargo_path,
            ))
            cache_packages = {
                "poc": local_workspace_packages(json.loads(poc_metadata.read_text()), poc, POC_SOURCE),
                "vizor": local_workspace_packages(json.loads(metadata.read_text()), vizor, COMPANION_SOURCE),
            }
            for index, (lane, cwd, manifest_root) in enumerate((
                ("poc", poc, poc / "Cargo.toml"),
                ("vizor", vizor, vizor / "rust/Cargo.toml"),
            )):
                lease = cache_leases[index]
                for command in lease.prepare_commands(manifest_root, cache_packages[lane]):
                    receipt["checks"].append(run_check(
                        command, cwd, lease.target, output / f"{lane}-cache-clean.log",
                        cache_environments[lane], cache_identities[lane].cargo_path,
                    ))
        SNAPSHOT["verify_sources"](poc, vizor, manifest["poc_revision"])
        SNAPSHOT["verify_graph_structure"](json.loads(metadata.read_text()), vizor)
        production_context = collect_production_context(
            vizor, vizor_target, output / "production-context", toolchain=receipt["toolchain"],
            environment=cache_environments["vizor"] if arguments.reuse_cache else execution_environment(vizor_target),
            cargo_path=receipt["toolchain"]["tools"]["cargo"]["path"],
            metadata_receipt=receipt["checks"][0], before_inputs=production_before,
        )
        receipt["checks"].extend(production_context["checks"][name] for name in ("tree", "compiler"))
        receipt["production_context"] = {key: value for key, value in production_context.items() if key != "checks"}
        receipt.pop("pending_command", None)
        receipt["validation_snapshot"] = verify_validation_boundary(
            poc, vizor, manifest, metadata, Path(production_context["path"]))
        for lane, commands, cwd, target in [
            ("poc", poc_commands, poc, poc_target),
            ("vizor", vizor_commands, vizor, vizor_target),
        ]:
            for index, command in enumerate(commands):
                print(f"Checking {lane} command {index + 1} against its pinned source", flush=True)
                base_environment = cache_environments[lane] if arguments.reuse_cache else execution_environment(target)
                environment = resource_environment(command, base_environment, arguments, output)
                receipt["checks"].append(run_check(
                    command, cwd, target, output / f"{lane}-{index + 1}.log",
                    environment=environment,
                    **({"cargo_path": cache_identities[lane].cargo_path}
                       if arguments.reuse_cache else {}),
                ))
        generated = output / "generated-vectors.json"
        receipt["checks"].append(run_check(
            ["cargo", "run", "--locked", "--offline", "-p", "seal-test-host", "--",
             "companion-account-vectors", str(generated)], poc, poc_target, output / "vectors.log",
            **({"environment": cache_environments["poc"],
                "cargo_path": cache_identities["poc"].cargo_path}
               if arguments.reuse_cache else {})))
        receipt["vectors_sha256"] = verify_vectors(poc, vizor, generated)
        if verify_validation_boundary(poc, vizor, manifest, metadata, Path(production_context["path"])) != receipt["validation_snapshot"]:
            raise VerificationError("The validation snapshot or dependency evidence changed during checks")
        if toolchain_provenance([poc, vizor], poc_target) != receipt["toolchain"]:
            raise VerificationError("The pinned toolchain or Cargo configuration changed during checks")
        cargo = receipt["toolchain"]["tools"]["cargo"]
        if any(check.get("executable") != cargo["path"] or check.get("executable_sha256") != cargo["sha256"] for check in receipt["checks"]):
            raise VerificationError("A check used a different Cargo executable from the pinned toolchain")
        if arguments.reuse_cache:
            require_identity_unchanged(
                cache_identities["poc"], poc, cache_environments["poc"], POC_SOURCE,
                filesystem_source_inventory(poc, POC_SOURCE),
            )
            require_identity_unchanged(
                cache_identities["vizor"], vizor, cache_environments["vizor"],
                COMPANION_SOURCE, git_source_inventory(vizor, COMPANION_SOURCE),
            )
            for lane, lease in zip(("poc", "vizor"), cache_leases):
                lease.commit()
            receipt["cache_provenance"] = {
                lane: {
                    "target": str(lease.target),
                    "packages": cache_packages[lane],
                    "marker": marker_value(cache_identities[lane]),
                    "helper_sha256": helper_sha256(),
                }
                for lane, lease in zip(("poc", "vizor"), cache_leases)
            }
        for path, guard in [(poc, poc_guard)]:
            SOURCE["verify_guard"](path, guard)
            if GIT(["status", "--porcelain"], cwd=path).stdout:
                raise VerificationError("A test changed an assembled source checkout")
        if SOURCE["validate_companion"](source, manifest) != companion:
            raise VerificationError("Vizor source tree changed during verification")
        if GIT(["rev-parse", "HEAD"], cwd=poc).stdout.strip() != manifest["poc_revision"]:
            raise VerificationError("PoC revision changed during verification")
        receipt["observed_poc_revision"] = GIT(["rev-parse", "HEAD"], cwd=poc).stdout.strip()
        receipt["observed_poc_tree"] = GIT(["rev-parse", "HEAD^{tree}"], cwd=poc).stdout.strip()
        receipt["observed_vizor_tree"] = companion["tree"]
        receipt["observed_vizor_revision"] = companion["head"]
        receipt["assemblies"] = [{"path": str(path), "remotes": GIT(["remote"], cwd=path).stdout.splitlines(), "alternates": False, "push_guard_sha256": guard} for path, guard in [(poc, poc_guard)]]
        if SOURCE["sha256"](manifest_path) != bundle_hash:
            raise VerificationError("Pairing manifest changed during verification")
        SOURCE["validate_manifest"](manifest_path, SOURCE["load_manifest"](manifest_path))
        receipt.update({"status": "pass", "poc_assembly_has_no_remotes": True, "push_guards_verified": True})
    except Exception as error:
        receipt.update({"status": "fail", "error": str(error)})
        raise
    except KeyboardInterrupt:
        receipt.update({"status": "fail", "error": "Verification interrupted"})
        raise
    finally:
        try:
            after = {"vizor": source_snapshot(source), "poc": source_snapshot(ROOT)}
            receipt["source_snapshots_preserved"] = before == after
        except (SOURCE["SourceError"], OSError, ValueError, subprocess.CalledProcessError):
            receipt["source_snapshots_preserved"] = False
        if not receipt["source_snapshots_preserved"]:
            receipt.update({"status": "fail", "error": "A pinned source changed during verification"})
        cleanup_errors = []
        for lease in reversed(cache_leases):
            try:
                lease.close()
            except (OSError, RuntimeError) as error:
                cleanup_errors.append(
                    f"cache lease cleanup failed for {lease.target}: {error}"
                )
        if cleanup_errors:
            receipt["cleanupErrors"] = cleanup_errors
            receipt.update(status="fail", error="; ".join(cleanup_errors))
        publish_report(output, receipt)
    if receipt["status"] != "pass":
        raise VerificationError("Pinned source preservation failed")
    return receipt


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, default=ROOT / "integration/vizor/pairing.toml")
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--sapling-spend-params", type=Path, required=True)
    parser.add_argument("--sapling-output-params", type=Path, required=True)
    parser.add_argument("--frozen-native-producer-dir", type=Path, required=True)
    parser.add_argument("--native-response-report", type=Path, required=True)
    parser.add_argument("--reuse-cache", action="store_true", help="Reuse private Cargo caches and record that limitation in the receipt")
    arguments = parser.parse_args()
    try:
        receipt = verify(arguments)
    except (VerificationError, SOURCE["SourceError"], OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"Private integration verification failed: {error}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("Private verification interrupted; guarded local assemblies retained", file=sys.stderr)
        return 130
    print(f"Passed {receipt['scope']}; report: {arguments.output / 'report.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
