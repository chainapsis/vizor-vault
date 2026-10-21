#!/usr/bin/env python3
"""Verify orchestration gates with disposable local Git and synthetic checks.

Cargo tests/builds are not run here; the real lane provides that evidence.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
RUNNER = runpy.run_path(str(ROOT / "scripts/verify-vizor-integration.py"))
FIXTURES = runpy.run_path(str(ROOT / "scripts/test-private-companion-source.py"))
VerificationError = RUNNER["VerificationError"]
REJECTED = (VerificationError, RUNNER["SOURCE"]["SourceError"])


class VerifierTest(unittest.TestCase):
    def setUp(self):
        self.fixture = FIXTURES["SourceFixture"]()
        self.fixture.setUp()
        self.source = self.fixture.source
        self.output = Path(tempfile.mkdtemp(prefix="vizor-verifier-test-", dir=ROOT / "artifacts"))
        self.output.rmdir()
        self.git = FIXTURES["git"]
        self.arguments = argparse.Namespace(manifest=self.fixture.manifest, source=self.source, output=self.output, reuse_cache=False, sapling_spend_params=Path("unused/sapling-spend.params"), sapling_output_params=Path("unused/sapling-output.params"), frozen_native_producer_dir=Path("unused-corpus"), native_response_report=Path("unused-report"))
        self.calls = []

    def tearDown(self):
        if self.output.exists():
            shutil.rmtree(self.output)
        self.fixture.tearDown()

    def synthetic_check(self, arguments, cwd, target, log_path, **_keywords):
        self.calls.append((arguments, cwd))
        log_path.write_text("{}\n" if arguments[1] == "metadata" else "Synthetic orchestration check; Cargo not executed.\n")
        if "companion-account-vectors" in arguments:
            Path(arguments[-1]).write_bytes((cwd / RUNNER["VECTOR_PATH"]).read_bytes())
        provenance = self.synthetic_provenance([cwd], target)["tools"]["cargo"]
        return {"arguments": arguments, "executable": provenance["path"], "executable_sha256": provenance["sha256"], "source": str(cwd), "log": str(log_path), "exit_code": 0}

    def synthetic_provenance(self, checkouts, target):
        cargo_home = Path(os.environ.get("CARGO_HOME", str(Path.home() / ".cargo"))).absolute()
        try:
            for checkout in checkouts:
                RUNNER["SNAPSHOT"]["verify_no_cargo_configuration"](checkout, cargo_home)
        except RUNNER["SNAPSHOT"]["SnapshotError"] as error:
            raise VerificationError(str(error)) from error
        tool = {"path": str(Path(sys.executable).resolve()),
                "sha256": RUNNER["SOURCE"]["sha256"](Path(sys.executable).resolve()),
                "version": "synthetic toolchain; no compiler invoked"}
        return {"toolchain": "1.97.1", "cargo_home": str(cargo_home),
                "cargo_configuration": "none", "tools": {"cargo": tool, "rustc": tool}}

    def run_verify(self, check=None, boundary=None, preflight=None):
        selected_check = check or self.synthetic_check
        def adapted_check(*args, **_keywords):
            return selected_check(*args)
        def synthetic_context(companion, target, output, **keywords):
            output.mkdir()
            path = output / "context.json"
            path.write_text('{"synthetic_orchestration":true}\n')
            checks = {"metadata": keywords["metadata_receipt"]}
            for name in ("tree", "compiler"):
                checks[name] = adapted_check(RUNNER["SNAPSHOT"]["production_commands"]()[name],
                                             companion, target, output / (name + ".log"))
            return {"path": str(path), "sha256": RUNNER["SOURCE"]["sha256"](path), "checks": checks}
        with patch.dict(RUNNER["SNAPSHOT"], {
            "production_inputs": lambda *args: {"synthetic_orchestration": True},
            "verify_sources": lambda *args: {}, "verify_graph_structure": preflight or (lambda *args: {}),
        }), patch.dict(RUNNER["verify"].__globals__, {
            "run_check": adapted_check,
            "toolchain_provenance": self.synthetic_provenance,
            "execution_environment": lambda target: {"CARGO_TARGET_DIR": str(target)},
            "collect_production_context": synthetic_context,
            "require_bundle_manifest": lambda path: None,
            # Source/context tampering and the real collector have their own
            # temporary-source suites; this fixture covers orchestration only.
            "verify_validation_boundary": boundary or (lambda *args: {"synthetic_orchestration": True}),
            "verify_resources": lambda *args: {"synthetic_resources": True},
        }):
            return RUNNER["verify"](self.arguments)

    def report(self):
        return json.loads((self.output / "report.json").read_text())

    def test_verifies_full_private_source_directly_and_preserves_inputs(self):
        before = RUNNER["source_snapshot"](self.source)
        report = self.run_verify()
        self.assertEqual(report["status"], "pass")
        self.assertEqual(report["scope"], RUNNER["SCOPE"])
        self.assertTrue(report["source_snapshots_preserved"])
        self.assertEqual(before, RUNNER["source_snapshot"](self.source))
        self.assertEqual(len(self.calls), len(RUNNER["POC_CHECKS"]) + len(RUNNER["VIZOR_CHECKS"]) + 4)
        self.assertFalse(report["cache_reused"])
        self.assertEqual(report["observed_poc_revision"], self.fixture.poc_revision)
        self.assertEqual(report["poc_tree"], self.fixture.poc_tree)
        self.assertEqual(
            report["validation_snapshot_provenance_sha256"],
            self.fixture.provenance_hash,
        )
        self.assertEqual(report["canonical_source"]["tree"], self.fixture.poc_tree)
        self.assertEqual(report["observed_vizor_tree"], report["expected_tree"])
        self.assertEqual(report["source_model"], "full-private-repository")
        self.assertEqual(report["companion_revision"], self.fixture.record["companion_revision"])
        self.assertFalse((self.output / "vizor-source").exists())
        self.assertEqual(report["toolchain"]["toolchain"], "1.97.1")
        self.assertEqual(report["toolchain"]["cargo_configuration"], "none")
        poc = self.output / "poc-source"
        vizor = self.source
        self.assertEqual(self.git(poc, "rev-parse", "HEAD").stdout.strip(), self.fixture.poc_revision)
        self.assertEqual(self.git(vizor, "rev-parse", "HEAD^{tree}").stdout.strip(), report["expected_tree"])
        for _, path in self.calls:
            self.assertIn(path, [poc, vizor])
        for path in [poc]:
            self.assertEqual(self.git(path, "remote").stdout.strip(), "")
            hook = RUNNER["SOURCE"]["hook_path"](path)
            RUNNER["SOURCE"]["verify_guard"](path, hashlib.sha256(hook.read_bytes()).hexdigest())

    def test_commands_cannot_run_shell_or_escape_the_bounded_verification_scope(self):
        for value in ["cargo test --locked --offline; touch surprise", "sh -c true", "cargo test -p seal-protocol", "cargo test --locked --offline --config x=y"]:
            with self.assertRaises(REJECTED):
                RUNNER["test_command"](value)
        text = self.fixture.manifest.read_text().replace("wallet::offline::", "--manifest-path /outside/Cargo.toml")
        self.fixture.manifest.write_text(text)
        with self.assertRaises(REJECTED):
            self.run_verify()
        self.assertFalse(self.output.exists())

    def test_parallel_worktree_commit_preserves_the_pinned_checkout_snapshot(self):
        before = RUNNER["source_snapshot"](self.source)
        parallel = self.fixture.root / "parallel-companion"
        self.git(self.source, "worktree", "add", "--quiet", "-b", "rowan/parallel-test", str(parallel))
        (parallel / "tracked.txt").write_text("Synthetic parallel implementation.\n")
        self.git(parallel, "add", "tracked.txt")
        self.git(parallel, "commit", "--quiet", "-m", "test: commit parallel implementation")
        self.assertEqual(before, RUNNER["source_snapshot"](self.source))

    def test_current_checkout_commit_and_branch_changes_are_detected(self):
        before = RUNNER["source_snapshot"](self.source)
        self.git(self.source, "commit", "--quiet", "--allow-empty", "-m", "test: change pinned head")
        self.assertNotEqual(before, RUNNER["source_snapshot"](self.source))
        committed = RUNNER["source_snapshot"](self.source)
        self.git(self.source, "checkout", "--quiet", "-b", "rowan/switched-checkout")
        self.assertNotEqual(committed, RUNNER["source_snapshot"](self.source))

    def test_protected_main_ref_and_upstream_changes_are_detected(self):
        before = RUNNER["source_snapshot"](self.source)
        self.git(self.source, "update-ref", "refs/heads/main", self.fixture.base)
        self.assertNotEqual(before, RUNNER["source_snapshot"](self.source))
        protected = RUNNER["source_snapshot"](self.source)
        branch = self.git(self.source, "branch", "--show-current").stdout.strip()
        self.git(self.source, "update-ref", "refs/remotes/origin/" + branch, self.fixture.base)
        self.assertNotEqual(protected, RUNNER["source_snapshot"](self.source))

    def test_failed_check_has_no_pass_receipt_and_retains_guarded_assemblies(self):
        def failed(*args):
            self.synthetic_check(*args)
            raise VerificationError("Synthetic test failure")
        with self.assertRaises(REJECTED):
            self.run_verify(failed)
        self.assertEqual(self.report()["status"], "fail")
        self.assertTrue(self.report()["source_snapshots_preserved"])
        self.assertTrue((self.output / "poc-source/.git/source-verification-hooks/pre-push").is_file())
        self.assertTrue((self.source / ".git/private-companion-hooks/pre-push").is_file())

    def test_generated_vector_mutation_cannot_pass(self):
        def altered(*args):
            receipt = self.synthetic_check(*args)
            if "companion-account-vectors" in args[0]:
                Path(args[0][-1]).write_text("{}")
            return receipt
        with self.assertRaises(REJECTED):
            self.run_verify(altered)
        self.assertEqual(self.report()["status"], "fail")

    def test_source_and_manifest_changes_during_checks_cannot_pass(self):
        def changed(*args):
            receipt = self.synthetic_check(*args)
            if len(self.calls) == 1:
                (self.source / "tracked.txt").write_text("concurrent synthetic change\n")
                self.fixture.manifest.write_text(self.fixture.manifest.read_text() + "\n")
            return receipt
        with self.assertRaises(REJECTED):
            self.run_verify(changed)
        report = self.report()
        self.assertEqual(report["status"], "fail")
        self.assertFalse(report["source_snapshots_preserved"])

    def test_test_mutation_of_assembled_source_cannot_pass(self):
        def changed(*args):
            receipt = self.synthetic_check(*args)
            if len(self.calls) == 1:
                (args[1] / "unexpected.txt").write_text("synthetic check source mutation\n")
            return receipt
        with self.assertRaises(REJECTED):
            self.run_verify(changed)
        self.assertEqual(self.report()["status"], "fail")

    def test_existing_output_is_never_reused(self):
        self.output.mkdir()
        keep = self.output / "preserve.txt"
        keep.write_text("preserve existing output\n")
        with self.assertRaises(REJECTED):
            self.run_verify()
        self.assertEqual(keep.read_text(), "preserve existing output\n")

    def test_missing_executable_is_recorded_as_failed(self):
        def missing(*args):
            raise FileNotFoundError("Synthetic missing executable")
        with self.assertRaises(FileNotFoundError):
            self.run_verify(missing)
        self.assertEqual(self.report()["status"], "fail")

    def test_clean_poc_revision_change_cannot_pass(self):
        mutated = False
        def changed(*args):
            nonlocal mutated
            receipt = self.synthetic_check(*args)
            if args[1].name == "poc-source" and not mutated:
                mutated = True
                self.git(args[1], "config", "user.name", "Synthetic Test")
                self.git(args[1], "config", "user.email", "synthetic@example.invalid")
                self.git(args[1], "commit", "--quiet", "--allow-empty", "-m", "test: change synthetic head")
            return receipt
        with self.assertRaises(REJECTED):
            self.run_verify(changed)
        self.assertEqual(self.report()["status"], "fail")

    def test_external_bundle_and_fake_zero_test_success_are_rejected(self):
        with self.assertRaises(REJECTED):
            RUNNER["require_bundle_manifest"](self.fixture.manifest)
        validate = RUNNER["verify_test_output"]
        command = RUNNER["VIZOR_CHECKS"][0]
        with self.assertRaises(REJECTED):
            validate(command, "test result: ok. 0 passed; 0 failed;\n")
        complete = "\n".join("test wallet::offline::" + name + " ... ok" for name in RUNNER["REQUIRED_VIZOR_TESTS"])
        self.assertEqual(validate(command, complete)["passed"], len(RUNNER["REQUIRED_VIZOR_TESTS"]))
        with self.assertRaises(REJECTED):
            validate(command, complete.replace(" ... ok", " ... ignored", 1))

    def test_report_write_failure_leaves_no_final_pass(self):
        self.output.mkdir()
        with patch.object(Path, "replace", side_effect=OSError("Synthetic publication failure")):
            with self.assertRaises(OSError):
                RUNNER["publish_report"](self.output, {"status": "pass"})
        self.assertFalse((self.output / "report.json").exists())
        self.assertEqual(json.loads((self.output / "report.pending.json").read_text()), {"status": "pass"})

    def test_native_owner_requires_every_named_case_once(self):
        validate = RUNNER["verify_test_output"]
        selector = RUNNER["OWNER_SELECTOR"]
        command = next(value for value in RUNNER["VIZOR_CHECKS"] if value[-1] == selector)
        names = sorted(selector + name for name in RUNNER["REQUIRED_OWNER_TESTS"])
        output = "\n".join("test " + name + " ... ok" for name in names)
        self.assertEqual(validate(command, output)["passed"], len(names))
        for altered in [
            "\n".join(output.splitlines()[1:]),
            output + "\ntest " + names[0] + " ... ok",
            output.replace(names[0], selector + "unrelated"),
            output.replace(" ... ok", " ... ignored", 1),
        ]:
            with self.assertRaises(REJECTED):
                validate(command, altered)

    def test_outbox_requires_exact_family_and_atomic_checkpoint_cases(self):
        selector = RUNNER["OUTBOX_SELECTOR"]
        command = next(value for value in RUNNER["VIZOR_CHECKS"] if value[-1] == selector)
        names = sorted(selector + name for name in RUNNER["REQUIRED_OUTBOX_TESTS"])
        output = "\n".join("test " + name + " ... ok" for name in names)
        validate = RUNNER["verify_test_output"]
        self.assertEqual(validate(command, output)["passed"], len(names))
        for altered in ["\n".join(output.splitlines()[1:]),
                        output + "\ntest " + names[0] + " ... ok",
                        output.replace(names[0], selector + "unrelated"),
                        output.replace(" ... ok", " ... ignored", 1)]:
            with self.assertRaises(REJECTED):
                validate(command, altered)

    def test_adjacent_regressions_require_exact_frozen_names(self):
        validate = RUNNER["verify_test_output"]
        for command in RUNNER["VIZOR_CHECKS"]:
            if "--lib" not in command or command[command.index("--lib") + 1] not in RUNNER["VIZOR_REGRESSION_COUNTS"]:
                continue
            selector = command[command.index("--lib") + 1]
            names = RUNNER["EXPECTED_TESTS"]["vizor:" + selector]
            output = "\n".join("test " + name + " ... ok" for name in names)
            self.assertEqual(validate(command, output)["passed"], len(names))
            with self.subTest(selector=selector), self.assertRaises(REJECTED):
                validate(command, "\n".join(output.splitlines()[1:]))
            with self.subTest(selector=selector), self.assertRaises(REJECTED):
                validate(command, output + "\ntest unrelated::case ... ok")

    def test_compilation_context_rejection_prevents_catalog_and_pass_receipt(self):
        def rejected(poc, vizor, manifest, metadata, production_context):
            self.assertEqual(poc.name, "poc-source")
            self.assertEqual(vizor, self.source)
            self.assertEqual(manifest["poc_revision"], self.fixture.poc_revision)
            self.assertEqual(manifest["poc_tree"], self.fixture.poc_tree)
            self.assertEqual(metadata.name, "companion-metadata.json")
            raise VerificationError("Synthetic source boundary rejection")
        with self.assertRaises(REJECTED):
            self.run_verify(boundary=rejected)
        self.assertEqual(self.report()["status"], "fail")
        self.assertEqual([command[1] for command, _ in self.calls], ["metadata", "tree", "check"])

    def test_structural_preflight_rejection_prevents_the_normal_compile(self):
        def rejected(*args):
            raise VerificationError("synthetic invalid production declaration")
        with self.assertRaisesRegex(VerificationError, "invalid production declaration"):
            self.run_verify(preflight=rejected)
        self.assertEqual([command[1] for command, _ in self.calls], ["metadata"])
        self.assertEqual(self.report()["status"], "fail")

    def test_validation_snapshot_requires_schema_three_tree_and_provenance(self):
        metadata = self.fixture.root / "metadata.json"
        metadata.write_text("{}")
        manifest = self.fixture.parsed()
        source_receipt = {
            "tree": manifest["poc_tree"],
            "provenance_sha256": manifest["validation_snapshot_provenance_sha256"],
        }
        with patch.dict(RUNNER["SNAPSHOT"], {
            "verify_sources": lambda *args: dict(source_receipt),
            "verify_graph": lambda *args: {"graph": "verified"},
        }):
            result = RUNNER["verify_validation_boundary"](
                self.fixture.root,
                self.source,
                manifest,
                metadata,
                self.fixture.root / "synthetic-context.json",
            )
            self.assertEqual(result["tree"], manifest["poc_tree"])
            self.assertEqual(result["graph"], "verified")
            for field in ("poc_tree", "validation_snapshot_provenance_sha256"):
                changed = {**manifest, field: "0" * len(manifest[field])}
                with self.subTest(field=field), self.assertRaises(VerificationError):
                    RUNNER["verify_validation_boundary"](
                        self.fixture.root,
                        self.source,
                        changed,
                        metadata,
                        self.fixture.root / "synthetic-context.json",
                    )

    def test_metadata_stderr_cannot_corrupt_json_and_is_hashed(self):
        self.output.mkdir()
        metadata = self.output / "companion-metadata.json"
        def synthetic_process(arguments, **keywords):
            if "which" in arguments:
                return subprocess.CompletedProcess(arguments, 0, stdout=sys.executable + "\n", stderr="")
            self.assertIsNot(keywords["stdout"], keywords["stderr"])
            keywords["stdout"].write('{"synthetic_metadata": true}\n')
            keywords["stderr"].write("Synthetic Cargo warning\n")
            return subprocess.CompletedProcess(arguments, 0)
        with patch.object(subprocess, "run", side_effect=synthetic_process):
            receipt = RUNNER["run_check"](["cargo", "metadata"], self.source, self.output / "target", metadata)
            compiler = self.output / "compiler.jsonl"
            compiler_receipt = RUNNER["run_check"](
                ["cargo", "check", "--lib", "--message-format=json-render-diagnostics"],
                self.source, self.output / "target", compiler)
        self.assertEqual(compiler_receipt["tests"], {})
        self.assertEqual(json.loads(compiler.read_text()), {"synthetic_metadata": True})
        self.assertEqual(json.loads(metadata.read_text()), {"synthetic_metadata": True})
        self.assertEqual(Path(receipt["stderr_log"]).read_text(), "Synthetic Cargo warning\n")
        self.assertEqual(receipt["stderr_sha256"], hashlib.sha256(b"Synthetic Cargo warning\n").hexdigest())

    def test_poc_packages_require_the_new_named_native_regressions(self):
        validate = RUNNER["verify_test_output"]
        for package, count in RUNNER["POC_TEST_COUNTS"].items():
            command = next(command for command in RUNNER["POC_CHECKS"] if package in command)
            required = sorted(RUNNER["REQUIRED_POC_TESTS"][package])
            names = required + [f"synthetic_{index}" for index in range(count - len(required))]
            output = "\n".join("test " + name + " ... ok" for name in names)
            if package == "seal-core":
                output += "\ntest crates/seal-core/src/lib.rs - AuthorizedRequest (line 224) - compile fail ... ok"
            result = validate(command, output)
            self.assertEqual(result["passed"], count)
            with self.subTest(package=package), self.assertRaises(REJECTED):
                validate(command, output.replace(required[0], "unrelated", 1))

    def test_core_requires_the_pinned_one_use_compile_failure(self):
        validate = RUNNER["verify_test_output"]
        command = RUNNER["POC_CHECKS"][-1]
        required = sorted(RUNNER["REQUIRED_POC_TESTS"]["seal-core"])
        names = required + [f"tests::synthetic_{index}" for index in range(17 - len(required))]
        units = "\n".join("test " + name + " ... ok" for name in names)
        document = "test crates/seal-core/src/lib.rs - AuthorizedRequest (line 224) - compile fail ... ok"
        result = validate(command, units + "\n" + document)
        self.assertEqual(result["passed"], len(required))
        self.assertEqual(result["doc_passed"], 1)
        for output in [units, units + "\n" + document.replace(" ... ok", " ... ignored"),
                       units + "\n" + document.replace("AuthorizedRequest", "unrelated")]:
            with self.subTest(output=output), self.assertRaises(REJECTED):
                validate(command, output)

    def test_external_cargo_configuration_created_during_checks_cannot_pass(self):
        cargo_home = self.fixture.root / "cargo-home"
        cargo_home.mkdir()
        def changed(*args):
            receipt = self.synthetic_check(*args)
            if "companion-account-vectors" in args[0]:
                (cargo_home / "config.toml").write_text("[build]\nrustflags = []\n")
            return receipt
        with patch.dict(os.environ, {"CARGO_HOME": str(cargo_home)}):
            with self.assertRaises(REJECTED):
                self.run_verify(changed)
        self.assertEqual(self.report()["status"], "fail")

    def test_a_different_cargo_executable_hash_cannot_pass(self):
        def changed(*args):
            receipt = self.synthetic_check(*args)
            receipt["executable_sha256"] = "0" * 64
            return receipt
        with self.assertRaises(REJECTED):
            self.run_verify(changed)
        self.assertEqual(self.report()["status"], "fail")

    def test_resources_require_exact_parameter_and_corpus_hashes(self):
        root = Path(tempfile.mkdtemp(prefix="vizor-resource-test-", dir=ROOT / "artifacts"))
        self.addCleanup(shutil.rmtree, root)
        spend = root / "sapling-spend.params"; spend.write_bytes(b"spend")
        output = root / "sapling-output.params"; output.write_bytes(b"output")
        corpus = root / "corpus"; corpus.mkdir()
        index = corpus / "INDEX.json"; index.write_text("{}")
        report = root / "report.json"; report.write_text('{"status":"pass"}')
        arguments = argparse.Namespace(sapling_spend_params=spend, sapling_output_params=output,
            frozen_native_producer_dir=corpus, native_response_report=report)
        manifest = {
            "sapling_spend_params_sha256": hashlib.sha256(b"spend").hexdigest(),
            "sapling_output_params_sha256": hashlib.sha256(b"output").hexdigest(),
            "frozen_native_producer_index_sha256": hashlib.sha256(b"{}").hexdigest(),
        }
        contract = {"sapling_spend_params": (5, "sapling_spend_params_sha256"),
                    "sapling_output_params": (6, "sapling_output_params_sha256")}
        with patch.dict(RUNNER["verify_resources"].__globals__, {"PARAMETER_CONTRACT": contract}):
            receipt = RUNNER["verify_resources"](arguments, manifest)
            self.assertEqual(receipt["parameters"]["sapling_spend_params"]["bytes"], 5)
            spend.write_bytes(b"wrong")
            with self.assertRaises(REJECTED):
                RUNNER["verify_resources"](arguments, manifest)

    def test_poc_host_executes_opt_in_proof_cases_with_the_verified_parameter_directory(self):
        command = next(command for command in RUNNER["POC_CHECKS"] if "seal-test-host" in command)
        self.assertEqual(command[-2:], ["--", "--include-ignored"])
        self.assertEqual(RUNNER["expected_test_key"](command), "poc:seal-test-host")
        base = {"KEEP": "unchanged", "SEAL_SAPLING_PARAMS_DIR": "unverified"}
        selected = RUNNER["resource_environment"](command, base, self.arguments, self.output)
        self.assertEqual(selected["KEEP"], "unchanged")
        self.assertEqual(selected["SEAL_SAPLING_PARAMS_DIR"], str(Path("unused").absolute()))
        self.assertEqual(base["SEAL_SAPLING_PARAMS_DIR"], "unverified")
        for spend, output in [(Path("renamed.params"), self.arguments.sapling_output_params),
                              (self.arguments.sapling_spend_params, Path("other/sapling-output.params"))]:
            arguments = argparse.Namespace(sapling_spend_params=spend, sapling_output_params=output)
            with self.subTest(spend=spend, output=output), self.assertRaises(REJECTED):
                RUNNER["resource_environment"](command, base, arguments, self.output)

    def test_resource_output_paths_remain_fresh_for_rust_exclusive_creation(self):
        output = Path(tempfile.mkdtemp(prefix="vizor-resource-output-", dir=ROOT / "artifacts"))
        self.addCleanup(shutil.rmtree, output)
        cases = {
            "producer-native-roundtrip": ("VIZOR_NATIVE_ROUNDTRIP_FIXTURE_DIR", "resource-native-roundtrip"),
            "producer-frozen-roundtrip": ("VIZOR_FROZEN_PRODUCER_PROOF_DIR", "resource-frozen-proof"),
            "producer-internal-watch": ("VIZOR_INTERNAL_SAPLING_WATCH_DIR", "resource-internal-watch"),
        }
        for case, (variable, child) in cases.items():
            name = RUNNER["RESOURCE_TESTS"][case][0]
            command = next(command for command in RUNNER["VIZOR_CHECKS"]
                           if "--lib" in command and command[command.index("--lib") + 1] == name)
            environment = RUNNER["resource_environment"](command, {}, self.arguments, output)
            destination = output / child
            self.assertEqual(environment[variable], str(destination))
            self.assertFalse(destination.exists())
            destination.mkdir()
            with self.subTest(case=case, state="existing"), self.assertRaises(REJECTED):
                RUNNER["resource_environment"](command, {}, self.arguments, output)
            destination.rmdir()
            destination.symlink_to(output / "missing-target", target_is_directory=True)
            with self.subTest(case=case, state="symlink"), self.assertRaises(REJECTED):
                RUNNER["resource_environment"](command, {}, self.arguments, output)
            destination.unlink()

    def test_public_sapling_owner_receives_verified_parameters_without_output_destination(self):
        case = "producer-public-sapling-owner"
        name = RUNNER["RESOURCE_TESTS"][case][0]
        command = next(command for command in RUNNER["VIZOR_CHECKS"]
                       if "--lib" in command and command[command.index("--lib") + 1] == name)
        environment = RUNNER["resource_environment"](
            command, {"KEEP": "unchanged"}, self.arguments, self.output)
        self.assertEqual(environment["KEEP"], "unchanged")
        self.assertEqual(
            environment["VIZOR_SAPLING_SPEND_PARAMS"],
            str(self.arguments.sapling_spend_params.absolute()),
        )
        self.assertEqual(
            environment["VIZOR_SAPLING_OUTPUT_PARAMS"],
            str(self.arguments.sapling_output_params.absolute()),
        )
        self.assertNotIn("VIZOR_NATIVE_ROUNDTRIP_FIXTURE_DIR", environment)
        self.assertNotIn("VIZOR_FROZEN_PRODUCER_PROOF_DIR", environment)
        self.assertNotIn("VIZOR_INTERNAL_SAPLING_WATCH_DIR", environment)
        self.assertFalse(self.output.exists())

    def test_default_selectors_explicitly_skip_only_reviewed_manual_cases(self):
        validate = RUNNER["verify_test_output"]
        dedicated = {
            RUNNER["RESOURCE_TESTS"][case][0]
            for case, ignored in RUNNER["RESOURCE_CASES"] if ignored
        }
        observed_skips = set()
        for selector, skips in RUNNER["DEFAULT_SELECTOR_SKIPS"].items():
            command = next(command for command in RUNNER["VIZOR_CHECKS"]
                           if "--lib" in command and command[command.index("--lib") + 1] == selector)
            separator = command.index("--")
            self.assertEqual(command[separator + 1::2], ["--skip"] * len(skips))
            self.assertEqual(command[separator + 2::2], list(skips))
            observed_skips.update(skips)
            names = RUNNER["EXPECTED_TESTS"]["vizor:" + selector]
            output = "\n".join(f"test {name} ... ok" for name in names)
            self.assertEqual(validate(command, output)["passed"], len(names))
            for skipped in skips:
                with self.subTest(selector=selector, skipped=skipped), self.assertRaises(REJECTED):
                    validate(command, output + f"\ntest {skipped} ... ignored")
            with self.assertRaises(REJECTED):
                validate(command, output + "\ntest unknown::manual_case ... ignored")
        routed = "wallet::sync::send::producer_vectors::routed_app::serve_current_shared_spend_app_fixture"
        core = "wallet::sync::send::producer_vectors::paired_platform::serve_connect_created_core_platform_fixture"
        paired = "wallet::sync::send::producer_vectors::paired_platform::serve_connect_created_ordinary_platform_fixture"
        self.assertEqual(observed_skips, dedicated | {routed, core, paired})
        for required in dedicated:
            exact = [command for command in RUNNER["VIZOR_CHECKS"]
                     if required in command and "--exact" in command]
            self.assertEqual(len(exact), 1)

    def test_resource_cases_are_exact_and_cannot_be_reported_as_skipped(self):
        validate = RUNNER["verify_test_output"]
        for case, _ignored in RUNNER["RESOURCE_CASES"]:
            name = RUNNER["RESOURCE_TESTS"][case][0]
            command = next(command for command in RUNNER["VIZOR_CHECKS"]
                           if name in command and "--exact" in command)
            self.assertEqual(validate(command, f"test {name} ... ok\n")["catalog"], "resource:" + case)
            with self.assertRaises(REJECTED):
                validate(command, f"test {name} ... ignored\n")

    def test_nested_cargo_assembly_keeps_its_own_workspace(self):
        self.output.mkdir()
        rust = self.output / "vizor-source/rust"
        (rust / "src").mkdir(parents=True)
        (rust / "src/lib.rs").write_text("// Synthetic Cargo metadata fixture.\n")
        (rust / "Cargo.toml").write_text('[package]\nname = "synthetic_nested_assembly"\nversion = "0.0.0"\nedition = "2021"\n')
        result = subprocess.run(["cargo", "metadata", "--offline", "--no-deps", "--format-version", "1", "--manifest-path", str(rust / "Cargo.toml")], cwd=rust, env=RUNNER["execution_environment"](self.output / "metadata-target"), text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(Path(json.loads(result.stdout)["workspace_root"]), rust)


class CollectorTest(unittest.TestCase):
    def setUp(self):
        fixtures = runpy.run_path(str(ROOT / "scripts/test-companion-validation-snapshot.py"))
        self.fixture = fixtures["SnapshotTests"]()
        self.fixture.setUp()
        self.addCleanup(self.fixture.tearDown)
        self.metadata = self.fixture.dev_graph()
        source = self.fixture.context(self.metadata)
        self.context = json.loads(source.read_text())
        self.output = self.fixture.root / "collected"
        self.target = Path(self.context["target"]["directory"])
        self.environment = {**self.context["environment"], "RUST_LOG": "warn"}
        self.calls = []

    def fake_check(self, command, cwd, target, log_path, **keywords):
        before = json.loads((self.output / "report.json").read_text())
        self.assertEqual(before["before"], self.context["before"])
        self.assertEqual(before["status"], "collecting")
        self.assertEqual(before["pending_command"]["arguments"], command)
        phase = next(key for key, value in RUNNER["SNAPSHOT"]["production_commands"]().items() if value == command)
        self.calls.append(phase)
        record = dict(self.context["checks"][phase])
        stderr = log_path.with_suffix(".stderr.log")
        log_path.write_bytes(Path(record["log"]).read_bytes())
        stderr.write_bytes(Path(record["stderr_log"]).read_bytes())
        record.update(log=str(log_path), stderr_log=str(stderr))
        return record

    def collect(self, check=None):
        with patch.dict(RUNNER["collect_production_context"].__globals__, {"run_check": check or self.fake_check}):
            return RUNNER["collect_production_context"](
                self.fixture.companion, self.target, self.output,
                toolchain=self.context["toolchain"], environment=self.environment)

    def test_hardlinked_outputs_and_non_build_logging_environment_are_collected_once(self):
        for name in self.context["artifact_files"]:
            path = Path(name)
            os.link(path, path.with_suffix(".hardlink"))
        result = self.collect()
        self.assertEqual(self.calls, ["metadata", "tree", "compiler"])
        context = json.loads(Path(result["path"]).read_text())
        self.assertNotIn("RUST_LOG", context["environment"])
        self.assertTrue(all(record["observation"]["nlink"] == 2 for record in context["artifact_snapshots"].values()))
        RUNNER["SNAPSHOT"]["verify_graph"](self.metadata, self.fixture.companion, Path(result["path"]))
        with self.assertRaises(VerificationError):
            self.collect()

    def test_postprocessing_failure_retains_before_after_and_all_raw_command_outputs(self):
        with patch.dict(RUNNER["SNAPSHOT"], {"compiler_outputs": lambda *args: (_ for _ in ()).throw(ValueError("synthetic output failure"))}):
            with self.assertRaisesRegex(ValueError, "synthetic output failure"):
                self.collect()
        report = json.loads((self.output / "report.json").read_text())
        self.assertEqual(report["status"], "failed")
        self.assertEqual(report["before"], report["after"])
        self.assertEqual(set(report["checks"]), {"metadata", "tree", "compiler"})
        self.assertFalse((self.output / "context.json").exists())
        for check in report["checks"].values():
            self.assertTrue(Path(check["log"]).exists())
            self.assertTrue(Path(check["stderr_log"]).exists())

    def test_failed_child_retains_its_exit_receipt_and_available_after_context(self):
        def failed(command, *args, **keywords):
            receipt = self.fake_check(command, *args, **keywords)
            if command[1] == "check":
                receipt["exit_code"] = 101
                error = VerificationError("synthetic compiler failure")
                error.receipt = receipt
                raise error
            return receipt
        with self.assertRaisesRegex(VerificationError, "synthetic compiler failure"):
            self.collect(failed)
        report = json.loads((self.output / "report.json").read_text())
        self.assertEqual(report["status"], "failed")
        self.assertEqual(report["failed_command"]["exit_code"], 101)
        self.assertEqual(report["before"], report["after"])
        self.assertFalse((self.output / "context.json").exists())

    def test_final_report_publication_failure_never_leaves_an_acceptable_context(self):
        original = Path.replace
        def failed(path, target):
            if path.name == "report.pending.json" and (self.output / "context.json").exists():
                raise OSError("synthetic terminal publication failure")
            return original(path, target)
        with patch.object(Path, "replace", failed), self.assertRaisesRegex(OSError, "terminal publication failure"):
            self.collect()
        self.assertEqual(json.loads((self.output / "failure.json").read_text())["status"], "failed")
        self.assertTrue((self.output / "failed-context.json").exists())
        self.assertTrue((self.output / "report.pending.json").exists())
        self.assertFalse((self.output / "context.json").exists())
        for name in ("failed-context.json", "report.pending.json"):
            with self.assertRaises(RUNNER["SNAPSHOT"]["SnapshotError"]):
                RUNNER["SNAPSHOT"]["verify_graph"](self.metadata, self.fixture.companion, self.output / name)

    def test_default_and_strict_callers_clean_ambient_sdk_and_pin_missing_rustc(self):
        ambient = {"PATH": "/synthetic", "SDKROOT": "/ambient-sdk", "CC": "/ambient-cc",
                   "RUSTFLAGS": "--cfg ambient", "CARGO_TARGET_DIR": "/ambient-target", "RUST_LOG": "warn"}
        self.assertNotIn("RUSTC", ambient)
        def pinned(environment, target):
            self.assertNotIn("SDKROOT", environment)
            self.assertNotIn("CC", environment)
            self.assertNotIn("RUSTFLAGS", environment)
            self.assertEqual(environment["RUSTUP_TOOLCHAIN"], "1.97.1")
            return {**environment, "RUSTC": self.context["toolchain"]["tools"]["rustc"]["path"],
                    "CARGO_TARGET_DIR": str(target)}
        for strict in (False, True):
            self.output = self.fixture.root / ("strict-context" if strict else "default-context")
            with self.subTest(strict=strict), patch.dict(RUNNER["SOURCE"], {"clean_git_environment": lambda: dict(ambient)}), patch.dict(RUNNER["collect_production_context"].__globals__, {
                "run_check": self.fake_check, "pin_cache_environment": pinned,
                "toolchain_provenance": lambda *args: self.context["toolchain"],
            }):
                keywords = {}
                if strict:
                    keywords = {"toolchain": self.context["toolchain"],
                                "environment": RUNNER["execution_environment"](self.target),
                                "cargo_path": self.context["toolchain"]["tools"]["cargo"]["path"]}
                result = RUNNER["collect_production_context"](self.fixture.companion, self.target, self.output, **keywords)
                context = json.loads(Path(result["path"]).read_text())
                self.assertEqual(context["environment"]["RUSTC"], self.context["toolchain"]["tools"]["rustc"]["path"])
                self.assertNotIn("SDKROOT", context["environment"])
                self.assertEqual(context["status"], "complete")

    def test_foreign_cargo_path_is_rejected_before_any_command(self):
        foreign = self.fixture.root / "foreign-cargo"
        foreign.write_bytes(b"synthetic foreign tool; never executed")
        with patch.dict(RUNNER["collect_production_context"].__globals__, {"run_check": self.fake_check}):
            with self.assertRaisesRegex(VerificationError, "Cargo executable differs"):
                RUNNER["collect_production_context"](
                    self.fixture.companion, self.target, self.output,
                    toolchain=self.context["toolchain"], environment=self.environment, cargo_path=str(foreign))
        self.assertEqual(self.calls, [])
        self.assertEqual(json.loads((self.output / "failure.json").read_text())["checks"], {})

    def test_compiler_override_is_rejected_before_launch(self):
        self.environment["RUSTC_WRAPPER"] = "/synthetic-wrapper"
        with self.assertRaises(RUNNER["SNAPSHOT"]["SnapshotError"]):
            self.collect()
        self.assertEqual(self.calls, [])
        report = json.loads((self.output / "report.json").read_text())
        self.assertEqual(report["status"], "failed")
        self.assertEqual(report["checks"], {})
        self.assertEqual(report["before"], report["after"])
        self.assertEqual(json.loads((self.output / "failure.json").read_text())["status"], "failed")


if __name__ == "__main__":
    unittest.main()
