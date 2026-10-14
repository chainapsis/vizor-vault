#!/usr/bin/env python3
"""Verify the private bundle using exact, guarded local source assemblies.

The bundle verifies account admission, unsupported-operation gates and native
ordinary request review, original-PCZT signatures, proofs and extraction.
Application proposal ownership, submission and physical acceptance remain
separate from this bounded native lane.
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


ROOT = Path(__file__).resolve().parents[1]
MATERIALIZER = runpy.run_path(str(ROOT / "scripts/materialize-vizor-integration.py"))
SNAPSHOT = runpy.run_path(str(ROOT / "scripts/verify-companion-validation-snapshot.py"))
GIT = MATERIALIZER["run_git"]
MATERIALIZER["GIT_ENV"]["GIT_OPTIONAL_LOCKS"] = "0"
VECTOR_PATH = "fixtures/companion-account/vectors.json"
VIZOR_VECTOR_PATH = "rust/src/wallet/offline/fixtures/account-vectors.json"
POC_CHECKS = [
    ["cargo", "test", "--locked", "--offline", "-p", "seal-protocol"],
    ["cargo", "test", "--locked", "--offline", "-p", "seal-test-host"],
    ["cargo", "test", "--locked", "--offline", "-p", "seal-core"],
]
VIZOR_REGRESSION_COUNTS = {
    "wallet::keystone::": 26,
    "wallet::keys::": 46,
    "api::voting::": 54,
    "api::voting_session::": 8,
    "wallet::sync::send::gift_card_input::": 22,
}
VIZOR_CHECKS = [["cargo", "test", "--locked", "--offline", "--manifest-path", "rust/Cargo.toml", "--lib", selector] for selector in ("wallet::offline::", *VIZOR_REGRESSION_COUNTS)]
VIZOR_CHECKS += [["cargo", "test", "--locked", "--offline", "--manifest-path", "rust/Cargo.toml", "-p", package] for package in ("seal-core", "seal-protocol")]
REQUIRED_VIZOR_TESTS = {
    "signing::tests::compact_request_and_full_review_match_independent_frozen_signer",
    "signing::tests::frozen_signature_applies_to_original_proofs_and_preserves_transaction_identity",
    "signing::tests::response_cannot_choose_its_own_expected_review_or_request_binding",
    "signing::tests::forged_and_other_transaction_signatures_fail_on_original_sighash",
    "signing::tests::response_locations_must_equal_the_original_single_ironwood_action",
    "signing::tests::retained_original_and_request_cannot_be_replaced_after_review",
    "signing::tests::proposal_owner_stays_in_original_and_is_absent_from_export",
    "signing::tests::actual_ironwood_proposal_builder_matches_offline_ordinary_profile",
    "signing::tests::actual_builder_rejects_regtest_user_address_in_testnet_request",
    "signing::tests::unknown_online_metadata_never_leaves_in_signing_request",
    "signing::tests::public_prepare_uses_native_offline_source_and_verified_database_binding",
    'session::tests::exact_owner_cancellation_cannot_close_a_replacement',
    'session::tests::deadline_includes_wait_before_first_frame_and_allows_new_owner',
    'session::tests::malformed_input_and_clock_rollback_are_terminal_only_for_the_owner',
    'storage_tests::unsupported_signers_cannot_warm_voting_or_store_signatures_or_ballots',
    'storage_tests::offline_import_persists_distinct_identity_birthday_binding_and_receive_address',
    'storage_tests::metadata_insert_failure_rolls_back_library_account_and_receive_address',
    'storage_tests::invalid_metadata_preserves_offline_identity_without_verified_binding',
    'storage_tests::metadata_types_lengths_capabilities_and_authoritative_account_are_checked',
    'storage_tests::explicit_unknown_key_source_never_becomes_software_or_another_vendor',
    'storage_tests::metadata_delete_failure_rolls_back_account_and_address_cleanup',
    'storage_tests::unsupported_imports_and_invalid_birthday_never_create_a_database',
    'storage_tests::unsupported_signers_cannot_create_proposals_migrations_or_reach_network_signing_paths',
    "qr::tests::unique_fragment_bookkeeping_accepts_maximum_then_rejects_and_disposes",
    "qr::tests::same_metadata_primary_payload_conflict_closes_and_disposes_the_scan",
    "qr::tests::noncanonical_or_trailing_inner_cbor_and_bad_bytewords_fail_terminally",
    "qr::tests::fountain_metadata_and_padding_limits_reject_before_fountain_decoder_ingestion",
    "qr::tests::cumulative_byte_limit_counts_duplicates_separately_from_attempts",
    "tests::mixed_accounts_and_single_in_multipart_fail_terminally",
    "tests::timeout_includes_initial_wait_and_later_frames_and_rejects_clock_rollback",
    "tests::wrong_ur_types_raw_envelopes_and_noncanonical_wrappers_cannot_pair",
    "tests::fragment_header_indices_must_match_canonical_inner_indices",
    "tests::independent_account_vectors_match_the_original_bytes_and_commitments",
    "tests::fingerprint_is_untrusted_metadata_outside_the_account_commitment",
    "tests::cancellation_and_old_scan_failures_leave_a_replacement_independent",
    "tests::account_envelope_rejects_shape_version_kind_network_and_trailing_bytes",
    "tests::independent_fountain_frames_recover_without_any_primary_frame",
    "tests::independent_single_and_shuffled_primary_ur_vectors_reconstruct_exact_accounts",
    "tests::duplicate_attempts_are_bounded_and_error_closes_the_exact_scan",
    "tests::syntactic_account_compatibility_cannot_expand_the_local_pairing_profile",
    "tests::valid_mainnet_viewing_key_decodes_but_cannot_expand_pairing_policy",
    "tests::account_envelope_rejects_bounds_truncation_wrong_types_and_bad_commitments",
}


class VerificationError(RuntimeError):
    """A bundle or verification result failed its acceptance checks."""


def require_bundle_manifest(path: Path) -> None:
    if path != ROOT / "integration/vizor/pairing.toml":
        raise VerificationError("Verify the canonical private integration/vizor/pairing.toml bundle")


def execution_environment(target: Path) -> dict:
    environment = MATERIALIZER["clean_git_environment"]()
    for key in list(environment):
        if (key.startswith("CARGO_") and key != "CARGO_HOME") or key in {
            "RUSTFLAGS", "RUSTC", "RUSTDOC", "RUSTC_BOOTSTRAP", "RUSTC_WRAPPER", "RUSTC_WORKSPACE_WRAPPER",
        }:
            environment.pop(key, None)
    environment.update({"CARGO_NET_OFFLINE": "true", "CARGO_TARGET_DIR": str(target), "RUSTUP_TOOLCHAIN": "1.95.0"})
    return environment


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
    receipt = {"toolchain": "1.95.0", "cargo_home": str(cargo_home), "cargo_configuration": "none", "tools": {}}
    for name, flags in [("cargo", ["--version"]), ("rustc", ["--version", "--verbose"])]:
        selected = subprocess.run([rustup, "which", "--toolchain", "1.95.0", name], env=environment, capture_output=True, text=True, check=True)
        executable = Path(selected.stdout.strip())
        version = subprocess.run([str(executable), *flags], env=environment, capture_output=True, text=True, check=True)
        receipt["tools"][name] = {"path": str(executable), "sha256": MATERIALIZER["sha256"](executable), "version": version.stdout.strip()}
    return receipt


def verify_test_output(arguments: list[str], output: str) -> dict:
    if arguments[1] != "test":
        return {}
    all_passed = re.findall(r"(?m)^test (.+) \.\.\. ok$", output)
    documents = [name for name in all_passed if name.endswith(" - compile fail")]
    passed = [name for name in all_passed if name not in documents]
    if re.search(r"(?m)^test .+ \.\.\. (?:ignored|FAILED)", output):
        raise VerificationError("A required test failed or was skipped")
    if "wallet::offline::" in arguments:
        expected = {"wallet::offline::" + name for name in REQUIRED_VIZOR_TESTS}
        if set(passed) != expected or len(passed) != len(expected):
            raise VerificationError("The actual Vizor account storage test set is incomplete")
    elif arguments[-1] in VIZOR_REGRESSION_COUNTS:
        selector = arguments[-1]
        if len(passed) != VIZOR_REGRESSION_COUNTS[selector] or any(not name.startswith(selector) for name in passed):
            raise VerificationError("The adjacent signer regression set is incomplete")
        if selector == "wallet::sync::send::gift_card_input::" and selector + "tests::a_confirmed_card_never_bypasses_an_unavailable_source_signer" not in passed:
            raise VerificationError("The actual Gift Card source denial regression is missing")
    elif "seal-protocol" in arguments:
        if len(passed) != 20:
            raise VerificationError("The actual pinned protocol test set is incomplete")
    elif "seal-test-host" in arguments:
        required = "qr_fixture::tests::companion_account_vectors_reproduce_both_public_accounts"
        if len(passed) != 22 or required not in passed:
            raise VerificationError("The actual pinned host test set is incomplete")
    elif "seal-core" in arguments:
        if len(passed) != 14 or len(documents) != 1 or not documents[0].endswith(
            "/src/lib.rs - AuthorizedRequest (line 222) - compile fail"
        ):
            raise VerificationError("The actual pinned validation core and one-use type checks are incomplete")
    else:
        raise VerificationError("Unexpected test-output scope")
    if documents and "seal-core" not in arguments:
        raise VerificationError("An unexpected documentation test entered the bounded scope")
    return {"passed": len(passed), "failed": 0, "ignored": 0, "names": sorted(passed),
            "doc_passed": len(documents), "doc_names": documents}


def publish_report(output: Path, receipt: dict) -> None:
    pending = output / "report.pending.json"
    with pending.open("x", encoding="utf-8") as handle:
        json.dump(receipt, handle, indent=2)
        handle.write("\n")
        handle.flush()
        os.fsync(handle.fileno())
    pending.replace(output / "report.json")


def source_snapshot(path: Path) -> dict:
    """Compare only source state; build outputs do not alter this receipt."""
    untracked = GIT(["ls-files", "--others", "--exclude-standard", "-z"], cwd=path).stdout
    return {
        "head": GIT(["rev-parse", "HEAD"], cwd=path).stdout.strip(),
        "refs": GIT(["for-each-ref", "--format=%(refname) %(objectname)"], cwd=path).stdout,
        "status_sha256": hashlib.sha256(GIT(["status", "--porcelain=v1", "-z"], cwd=path, text=False).stdout).hexdigest(),
        "diff_sha256": hashlib.sha256(GIT(["diff", "--binary", "HEAD"], cwd=path, text=False).stdout).hexdigest(),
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
    MATERIALIZER["reject_symlink_components"](destination, allow_missing_leaf=True)
    if destination.exists() or ROOT / "artifacts" not in destination.parents:
        raise VerificationError("Pinned PoC assembly must use a new private artifacts directory")
    destination.mkdir(mode=0o700)
    GIT(["init", "--quiet"], cwd=destination)
    guard = MATERIALIZER["install_push_guard"](destination)
    MATERIALIZER["verify_guard"](destination, guard)
    GIT(["-c", "protocol.allow=never", "-c", "protocol.file.allow=always",
         "fetch", "--quiet", "--no-tags", str(ROOT), revision], cwd=destination)
    GIT(["checkout", "--quiet", "--detach", "FETCH_HEAD"], cwd=destination)
    if GIT(["rev-parse", "HEAD"], cwd=destination).stdout.strip() != revision:
        raise VerificationError("PoC source does not match the paired revision")
    MATERIALIZER["verify_guard"](destination, guard)
    return guard


def run_check(arguments: list[str], cwd: Path, target: Path, log_path: Path) -> dict:
    environment = execution_environment(target)
    rustup = shutil.which("rustup")
    if rustup is None:
        raise VerificationError("Pinned Rust toolchain resolver is unavailable")
    selected = subprocess.run([rustup, "which", "--toolchain", "1.95.0", "cargo"], env=environment, capture_output=True, text=True, check=True)
    executable = Path(selected.stdout.strip())
    started = time.monotonic()
    metadata = arguments[1] == "metadata"
    stderr_path = log_path.with_suffix(".stderr.log") if metadata else None
    with log_path.open("x", encoding="utf-8") as log:
        if stderr_path is not None:
            with stderr_path.open("x", encoding="utf-8") as stderr:
                result = subprocess.run([str(executable), *arguments[1:]], cwd=cwd, env=environment, stdout=log, stderr=stderr)
        else:
            result = subprocess.run([str(executable), *arguments[1:]], cwd=cwd, env=environment, stdout=log, stderr=subprocess.STDOUT)
    receipt = {
        "arguments": arguments, "executable": str(executable), "executable_sha256": MATERIALIZER["sha256"](executable), "source": str(cwd), "target": str(target),
        "log": str(log_path), "log_sha256": MATERIALIZER["sha256"](log_path),
        "exit_code": result.returncode, "seconds": round(time.monotonic() - started, 3),
    }
    if stderr_path is not None:
        receipt.update(stderr_log=str(stderr_path), stderr_sha256=MATERIALIZER["sha256"](stderr_path))
    if result.returncode:
        raise VerificationError(f"Verification command failed; inspect {log_path}")
    receipt["tests"] = verify_test_output(arguments, log_path.read_text(encoding="utf-8"))
    return receipt


def verify_validation_boundary(poc: Path, vizor: Path, revision: str, metadata: Path) -> dict:
    try:
        receipt = SNAPSHOT["verify_sources"](poc, vizor, revision)
        receipt.update(SNAPSHOT["verify_graph"](json.loads(metadata.read_text()), vizor))
    except (SNAPSHOT["SnapshotError"], ValueError, KeyError) as error:
        raise VerificationError("The pinned companion validation source or graph is invalid") from error
    receipt["metadata_sha256"] = MATERIALIZER["sha256"](metadata)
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
    manifest = MATERIALIZER["validate_manifest"](manifest_path, MATERIALIZER["load_manifest"](manifest_path))
    poc_commands = [test_command(value) for value in manifest["poc_commands"]]
    vizor_commands = [test_command(value) for value in manifest["vizor_commands"]]
    if poc_commands != POC_CHECKS or vizor_commands != VIZOR_CHECKS:
        raise VerificationError("Manifest checks do not match the ordinary request and original-PCZT verification scope")
    source = arguments.source.absolute()
    output = arguments.output.absolute()
    MATERIALIZER["reject_symlink_components"](output, allow_missing_leaf=True)
    if ROOT / "artifacts" not in output.parents or output.exists():
        raise VerificationError("Output must be a new directory below the private PoC artifacts directory")
    if source == ROOT or source in output.parents:
        raise VerificationError("Output may not be within the read-only Vizor source")
    MATERIALIZER["validate_source"](source, manifest["base_commit"], manifest["upstream"])
    MATERIALIZER["validate_poc_binding"](manifest["poc_revision"], manifest["fixture_hash"])
    before = {"vizor": source_snapshot(source), "poc": source_snapshot(ROOT)}
    bundle_hash = MATERIALIZER["sha256"](manifest_path)
    output.mkdir(mode=0o700, parents=True)
    poc = output / "poc-source"
    vizor = output / "vizor-source"
    receipt = {
        "schema": "vizor.private-integration-verification.v1", "status": "running",
        "scope": "ordinary-request-review-and-original-pczt-verification", "manifest": "integration/vizor/pairing.toml", "manifest_sha256": bundle_hash,
        "verifier_sources": {name: MATERIALIZER["sha256"](ROOT / "scripts" / name) for name in ("verify-vizor-integration.py", "verify-vizor-integration.sh", "materialize-vizor-integration.py", "verify-companion-validation-snapshot.py")},
        "poc_revision": manifest["poc_revision"], "vizor_base": manifest["base_commit"],
        "expected_tree": manifest["expected_tree"], "checks": [],
        "patches": [{"path": str(path.relative_to(manifest_path.parent)), "sha256": MATERIALIZER["sha256"](path)} for path in manifest["patches"]],
        "cache_reused": arguments.reuse_cache,
        "limitations": ["Flutter and app checks run separately", "No physical camera acceptance", "Native review, signature verification, proofs and extraction only; no app proposal lifecycle or transaction submission", "No physical device acceptance", "Cargo offline dependency mode; no process network sandbox", "Existing online PCZT features are unified; validation crates have no privileged features"],
    }
    poc_target = ROOT / "target" if arguments.reuse_cache else output / "poc-target"
    vizor_target = ROOT / "artifacts/vizor-integration-target" if arguments.reuse_cache else output / "vizor-target"
    try:
        for target in (poc_target, vizor_target):
            MATERIALIZER["reject_symlink_components"](target, allow_missing_leaf=True)
        poc_guard = assemble_poc(manifest["poc_revision"], poc)
        assembled = MATERIALIZER["materialize"](manifest_path, source, vizor)
        vizor_guard = MATERIALIZER["sha256"](MATERIALIZER["hook_path"](vizor))
        receipt["toolchain"] = toolchain_provenance([poc, vizor], poc_target)
        metadata = output / "companion-metadata.json"
        receipt["checks"].append(run_check(
            ["cargo", "metadata", "--locked", "--offline", "--manifest-path", "rust/Cargo.toml", "--format-version", "1"],
            vizor, vizor_target, metadata,
        ))
        receipt["validation_snapshot"] = verify_validation_boundary(poc, vizor, manifest["poc_revision"], metadata)
        for lane, commands, cwd, target in [
            ("poc", poc_commands, poc, poc_target),
            ("vizor", vizor_commands, vizor, vizor_target),
        ]:
            for index, command in enumerate(commands):
                print(f"Checking {lane} command {index + 1} from its pinned assembly", flush=True)
                receipt["checks"].append(run_check(command, cwd, target, output / f"{lane}-{index + 1}.log"))
        generated = output / "generated-vectors.json"
        receipt["checks"].append(run_check(
            ["cargo", "run", "--locked", "--offline", "-p", "seal-test-host", "--",
             "companion-account-vectors", str(generated)], poc, poc_target, output / "vectors.log"))
        receipt["vectors_sha256"] = verify_vectors(poc, vizor, generated)
        if verify_validation_boundary(poc, vizor, manifest["poc_revision"], metadata) != receipt["validation_snapshot"]:
            raise VerificationError("The validation snapshot or dependency evidence changed during checks")
        if toolchain_provenance([poc, vizor], poc_target) != receipt["toolchain"]:
            raise VerificationError("The pinned toolchain or Cargo configuration changed during checks")
        cargo = receipt["toolchain"]["tools"]["cargo"]
        if any(check.get("executable") != cargo["path"] or check.get("executable_sha256") != cargo["sha256"] for check in receipt["checks"]):
            raise VerificationError("A check used a different Cargo executable from the pinned toolchain")
        for path, guard in [(poc, poc_guard), (vizor, vizor_guard)]:
            MATERIALIZER["verify_guard"](path, guard)
            if GIT(["status", "--porcelain"], cwd=path).stdout:
                raise VerificationError("A test changed an assembled source checkout")
        if GIT(["rev-parse", "HEAD^{tree}"], cwd=vizor).stdout.strip() != assembled["tree"]:
            raise VerificationError("Vizor source tree changed during verification")
        if GIT(["rev-parse", "HEAD"], cwd=poc).stdout.strip() != manifest["poc_revision"]:
            raise VerificationError("PoC revision changed during verification")
        receipt["observed_poc_revision"] = GIT(["rev-parse", "HEAD"], cwd=poc).stdout.strip()
        receipt["observed_poc_tree"] = GIT(["rev-parse", "HEAD^{tree}"], cwd=poc).stdout.strip()
        receipt["observed_vizor_tree"] = assembled["tree"]
        receipt["assemblies"] = [{"path": str(path), "remotes": GIT(["remote"], cwd=path).stdout.splitlines(), "alternates": False, "push_guard_sha256": guard} for path, guard in [(poc, poc_guard), (vizor, vizor_guard)]]
        if MATERIALIZER["sha256"](manifest_path) != bundle_hash:
            raise VerificationError("Pairing manifest changed during verification")
        MATERIALIZER["validate_manifest"](manifest_path, MATERIALIZER["load_manifest"](manifest_path))
        receipt.update({"status": "pass", "no_remotes": True, "push_guards_verified": True})
    except Exception as error:
        receipt.update({"status": "fail", "error": str(error)})
        raise
    except KeyboardInterrupt:
        receipt.update({"status": "fail", "error": "Verification interrupted"})
        raise
    finally:
        after = {"vizor": source_snapshot(source), "poc": source_snapshot(ROOT)}
        receipt["read_only_sources_preserved"] = before == after
        if before != after:
            receipt.update({"status": "fail", "error": "A read-only source changed during verification"})
        publish_report(output, receipt)
    if receipt["status"] != "pass":
        raise VerificationError("Read-only source preservation failed")
    return receipt


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, default=ROOT / "integration/vizor/pairing.toml")
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--reuse-cache", action="store_true", help="Reuse private Cargo caches and record that limitation in the receipt")
    arguments = parser.parse_args()
    try:
        receipt = verify(arguments)
    except (VerificationError, MATERIALIZER["MaterializeError"], OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"Private integration verification failed: {error}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("Private verification interrupted; guarded local assemblies retained", file=sys.stderr)
        return 130
    print(f"Passed {receipt['scope']}; report: {arguments.output / 'report.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
