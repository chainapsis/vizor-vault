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
        self.arguments = argparse.Namespace(
            profile="baseline", manifest=self.fixture.manifest, source=self.source,
            output=self.output, reuse_cache=False,
        )
        self.calls = []

    def tearDown(self):
        if self.output.exists():
            shutil.rmtree(self.output)
        self.fixture.tearDown()

    def synthetic_check(self, arguments, cwd, target, log_path, profile=RUNNER["BASELINE_PROFILE"]):
        self.calls.append((arguments, cwd))
        log_path.write_text("Synthetic orchestration check; Cargo not executed.\n")
        if "companion-account-vectors" in arguments:
            Path(arguments[-1]).write_bytes((cwd / RUNNER["VECTOR_PATH"]).read_bytes())
        provenance = RUNNER["toolchain_provenance"]([cwd], target)["tools"]["cargo"]
        return {"arguments": arguments, "executable": provenance["path"], "executable_sha256": provenance["sha256"], "source": str(cwd), "log": str(log_path), "exit_code": 0}

    def run_verify(self, check=None, boundary=None):
        with patch.dict(RUNNER["verify"].__globals__, {
            "run_check": check or self.synthetic_check,
            "require_bundle_manifest": lambda path, profile: None,
            # Source/graph tampering has its own real temporary-source suite.
            # These cases exercise only assembly and orchestration failure gates.
            "verify_validation_boundary": boundary or (lambda *args: {"synthetic_orchestration": True}),
        }):
            return RUNNER["verify"](self.arguments)

    def report(self):
        return json.loads((self.output / "report.json").read_text())

    def use_advanced_profile(self):
        profile = RUNNER["ADVANCED_PROFILE"]
        self.git(self.source, "checkout", "--quiet", "-b", profile.companion_branch)
        self.fixture.record.update({
            "companion_branch": profile.companion_branch,
            "poc_test_commands": [" ".join(command) for command in profile.poc_checks],
            "vizor_test_commands": [" ".join(command) for command in profile.vizor_checks],
        })
        self.fixture.manifest.write_text(
            "\n".join(key + " = " + json.dumps(value) for key, value in self.fixture.record.items()) + "\n"
        )
        self.arguments.profile = profile.name
        return profile

    def test_verifies_full_private_source_directly_and_preserves_inputs(self):
        before = RUNNER["source_snapshot"](self.source)
        report = self.run_verify()
        self.assertEqual(report["status"], "pass")
        self.assertEqual(report["scope"], RUNNER["SCOPE"])
        self.assertTrue(report["source_snapshots_preserved"])
        self.assertEqual(before, RUNNER["source_snapshot"](self.source))
        self.assertEqual(len(self.calls), len(RUNNER["POC_CHECKS"]) + len(RUNNER["VIZOR_CHECKS"]) + 2)
        self.assertFalse(report["cache_reused"])
        self.assertEqual(report["observed_poc_revision"], self.fixture.poc_revision)
        self.assertEqual(report["observed_vizor_tree"], report["expected_tree"])
        self.assertEqual(report["source_model"], "full-private-repository")
        self.assertEqual(report["companion_revision"], self.fixture.record["companion_revision"])
        self.assertFalse((self.output / "vizor-source").exists())
        self.assertEqual(report["toolchain"]["toolchain"], "1.95.0")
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

    def test_advanced_profile_selects_only_its_explicit_contract(self):
        profile = self.use_advanced_profile()
        report = self.run_verify()
        self.assertEqual(report["status"], "pass")
        self.assertEqual(report["profile"], "advanced")
        self.assertEqual(report["snapshot_layout"], "advanced")
        self.assertEqual(report["validation_snapshot"]["synthetic_orchestration"], True)
        self.assertEqual(report["manifest"], profile.canonical_manifest)
        self.assertEqual(report["scope"], profile.scope)
        self.assertEqual(
            len(self.calls), len(profile.poc_checks) + len(profile.vizor_checks) + 2,
        )
        vector_calls = [arguments for arguments, _ in self.calls if "companion-account-vectors" in arguments]
        self.assertEqual(len(vector_calls), 1)
        self.assertIn(profile.vector_generator_package, vector_calls[0])

    def test_profile_and_canonical_manifest_paths_cannot_cross(self):
        baseline = RUNNER["BASELINE_PROFILE"]
        advanced = RUNNER["ADVANCED_PROFILE"]
        baseline_path = ROOT / baseline.canonical_manifest
        advanced_path = ROOT / advanced.canonical_manifest
        RUNNER["require_bundle_manifest"](baseline_path, baseline)
        RUNNER["require_bundle_manifest"](advanced_path, advanced)
        for path, profile in [
            (baseline_path, advanced),
            (advanced_path, baseline),
            (self.fixture.manifest, baseline),
            (self.fixture.manifest, advanced),
        ]:
            with self.subTest(path=path, profile=profile.name), self.assertRaises(REJECTED):
                RUNNER["require_bundle_manifest"](path, profile)

    def test_advanced_snapshot_layout_is_passed_to_both_guards(self):
        metadata = self.fixture.root / "advanced-metadata.json"
        metadata.write_text("{}")
        calls = []

        def verify_sources(poc, companion, revision, *, layout):
            calls.append(("source", layout))
            return {"source": True}

        def verify_graph(document, companion, *, layout):
            calls.append(("graph", layout))
            return {"graph": True}

        with patch.dict(RUNNER["SNAPSHOT"], {
            "verify_sources": verify_sources,
            "verify_graph": verify_graph,
        }):
            result = RUNNER["verify_validation_boundary"](
                self.fixture.root, self.source, self.fixture.poc_revision, metadata,
                RUNNER["ADVANCED_PROFILE"],
            )
        self.assertEqual(calls, [("source", "advanced"), ("graph", "advanced")])
        self.assertEqual(result["layout"], "advanced")

    def test_advanced_packages_require_their_exact_static_contracts(self):
        profile = RUNNER["ADVANCED_PROFILE"]
        validate = RUNNER["verify_test_output"]
        for package, count, required, document_suffix in profile.package_test_contracts:
            command = next(list(value) for value in profile.poc_checks if package in value)
            names = sorted(required) + [
                f"synthetic_{index}" for index in range(count - len(required))
            ]
            output = "\n".join("test " + name + " ... ok" for name in names)
            if document_suffix is not None:
                output += "\ntest crates/haze-core" + document_suffix + " ... ok"
            result = validate(command, output, profile)
            self.assertEqual(result["passed"], count)
            self.assertEqual(result["doc_passed"], int(document_suffix is not None))
            with self.subTest(package=package), self.assertRaises(REJECTED):
                validate(command, output.replace(names[0], "unrelated", 1), profile)
        with self.assertRaises(REJECTED):
            validate(RUNNER["POC_CHECKS"][0], "test unrelated ... ok", profile)

    def test_advanced_companion_offline_scope_requires_every_named_case(self):
        profile = RUNNER["ADVANCED_PROFILE"]
        selector, required, _ = profile.exact_test_contracts[0]
        command = next(list(value) for value in profile.vizor_checks if selector in value)
        names = sorted(selector + name for name in required)
        output = "\n".join("test " + name + " ... ok" for name in names)
        result = RUNNER["verify_test_output"](command, output, profile)
        self.assertEqual(result["passed"], 58)
        for altered in [
            "\n".join(output.splitlines()[1:]),
            output + "\ntest " + names[0] + " ... ok",
            output.replace(names[0], selector + "unrelated", 1),
        ]:
            with self.assertRaises(REJECTED):
                RUNNER["verify_test_output"](command, altered, profile)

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
        def failed(*args, **kwargs):
            self.synthetic_check(*args, **kwargs)
            raise VerificationError("Synthetic test failure")
        with self.assertRaises(REJECTED):
            self.run_verify(failed)
        self.assertEqual(self.report()["status"], "fail")
        self.assertTrue(self.report()["source_snapshots_preserved"])
        self.assertTrue((self.output / "poc-source/.git/source-verification-hooks/pre-push").is_file())
        self.assertTrue((self.source / ".git/private-companion-hooks/pre-push").is_file())

    def test_generated_vector_mutation_cannot_pass(self):
        def altered(*args, **kwargs):
            receipt = self.synthetic_check(*args, **kwargs)
            if "companion-account-vectors" in args[0]:
                Path(args[0][-1]).write_text("{}")
            return receipt
        with self.assertRaises(REJECTED):
            self.run_verify(altered)
        self.assertEqual(self.report()["status"], "fail")

    def test_source_and_manifest_changes_during_checks_cannot_pass(self):
        def changed(*args, **kwargs):
            receipt = self.synthetic_check(*args, **kwargs)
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
        def changed(*args, **kwargs):
            receipt = self.synthetic_check(*args, **kwargs)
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
        def changed(*args, **kwargs):
            nonlocal mutated
            receipt = self.synthetic_check(*args, **kwargs)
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
        self.assertEqual(validate(command, complete)["passed"], 49)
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
        self.assertEqual(validate(command, output)["passed"], 47)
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
        self.assertEqual(validate(command, output)["passed"], 19)
        for altered in ["\n".join(output.splitlines()[1:]),
                        output + "\ntest " + names[0] + " ... ok",
                        output.replace(names[0], selector + "unrelated"),
                        output.replace(" ... ok", " ... ignored", 1)]:
            with self.assertRaises(REJECTED):
                validate(command, altered)

    def test_adjacent_regressions_require_their_scope_and_named_guards(self):
        validate = RUNNER["verify_test_output"]
        for command in RUNNER["VIZOR_CHECKS"][1:]:
            with self.assertRaises(REJECTED):
                validate(command, "test result: ok. 0 passed; 0 failed;\n")
            with self.assertRaises(REJECTED):
                validate(command, "test unrelated::case ... ok\n")
        command = next(command for command in RUNNER["VIZOR_CHECKS"]
                       if command[-1] == "wallet::sync::send::gift_card_input::")
        selector = command[-1]
        required = selector + "tests::a_confirmed_card_never_bypasses_an_unavailable_source_signer"
        output = "\n".join("test " + name + " ... ok" for name in [required] + [selector + f"tests::synthetic_{index}" for index in range(21)])
        self.assertEqual(validate(command, output)["passed"], 22)
        with self.assertRaises(REJECTED):
            validate(command, output.replace(required, selector + "tests::unrelated"))

        selector = "wallet::sync::send::tests::"
        command = next(command for command in RUNNER["VIZOR_CHECKS"] if selector in command)
        required = selector + "offline_multiple_recipient_request_is_bounded_and_preserves_memos"
        output = "\n".join("test " + name + " ... ok" for name in
                           [required] + [selector + f"synthetic_{index}" for index in range(106)])
        self.assertEqual(validate(command, output)["passed"], 107)
        with self.assertRaises(REJECTED):
            validate(command, output.replace(required, selector + "unrelated"))

    def test_snapshot_failure_prevents_checks_and_a_pass_receipt(self):
        def rejected(poc, vizor, revision, metadata, profile):
            self.assertEqual(poc.name, "poc-source")
            self.assertEqual(vizor, self.source)
            self.assertEqual(revision, self.fixture.poc_revision)
            self.assertEqual(metadata.name, "companion-metadata.json")
            self.assertEqual(profile, RUNNER["BASELINE_PROFILE"])
            raise VerificationError("Synthetic source boundary rejection")
        with self.assertRaises(REJECTED):
            self.run_verify(boundary=rejected)
        self.assertEqual(self.report()["status"], "fail")
        self.assertEqual(len(self.calls), 1)
        self.assertEqual(self.calls[0][0][1], "metadata")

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
        self.assertEqual(result["passed"], 17)
        self.assertEqual(result["doc_passed"], 1)
        for output in [units, units + "\n" + document.replace(" ... ok", " ... ignored"),
                       units + "\n" + document.replace("AuthorizedRequest", "unrelated")]:
            with self.subTest(output=output), self.assertRaises(REJECTED):
                validate(command, output)

    def test_external_cargo_configuration_created_during_checks_cannot_pass(self):
        cargo_home = self.fixture.root / "cargo-home"
        cargo_home.mkdir()
        def changed(*args, **kwargs):
            receipt = self.synthetic_check(*args, **kwargs)
            if "companion-account-vectors" in args[0]:
                (cargo_home / "config.toml").write_text("[build]\nrustflags = []\n")
            return receipt
        with patch.dict(os.environ, {"CARGO_HOME": str(cargo_home)}):
            with self.assertRaises(REJECTED):
                self.run_verify(changed)
        self.assertEqual(self.report()["status"], "fail")

    def test_a_different_cargo_executable_hash_cannot_pass(self):
        def changed(*args, **kwargs):
            receipt = self.synthetic_check(*args, **kwargs)
            receipt["executable_sha256"] = "0" * 64
            return receipt
        with self.assertRaises(REJECTED):
            self.run_verify(changed)
        self.assertEqual(self.report()["status"], "fail")

    def test_nested_cargo_assembly_keeps_its_own_workspace(self):
        self.output.mkdir()
        rust = self.output / "vizor-source/rust"
        (rust / "src").mkdir(parents=True)
        (rust / "src/lib.rs").write_text("// Synthetic Cargo metadata fixture.\n")
        (rust / "Cargo.toml").write_text('[package]\nname = "synthetic_nested_assembly"\nversion = "0.0.0"\nedition = "2021"\n')
        result = subprocess.run(["cargo", "metadata", "--offline", "--no-deps", "--format-version", "1", "--manifest-path", str(rust / "Cargo.toml")], cwd=rust, env=RUNNER["execution_environment"](self.output / "metadata-target"), text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(Path(json.loads(result.stdout)["workspace_root"]), rust)


if __name__ == "__main__":
    unittest.main()
