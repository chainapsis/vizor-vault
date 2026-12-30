#!/usr/bin/env python3
"""Required-check results must describe execution, not only a parent exit."""
import ast
import contextlib
import functools
import importlib.util
import os
from pathlib import Path
import re
import shutil
import unittest
import tempfile
import sys
import json
import subprocess
from unittest import mock

spec = importlib.util.spec_from_file_location("required_checks", Path(__file__).with_name("required-checks.py"))
checks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checks)


class RequiredOutcomes(unittest.TestCase):
    def test_silently_deleted_check_with_successful_parent_is_not_run(self):
        report = checks.build_report({"wire": {}, "name": {}}, {"wire": {"status": "PASSED"}})
        self.assertEqual(report["checks"]["name"]["status"], "NOT_RUN")
        self.assertEqual(report["notRunChecks"], ["name"])
        self.assertFalse(report["complete"])

    def test_executed_failing_check_is_failed_even_with_known_baseline(self):
        report = checks.build_report({"flutter": {}}, {"flutter": {"status": "FAILED", "exitCode": 1, "baselineEquivalent": True}})
        self.assertEqual(report["checks"]["flutter"]["status"], "FAILED")
        self.assertEqual(report["failedChecks"], ["flutter"])
        self.assertEqual(report["checks"]["flutter"]["exitCode"], 1)

    def test_failure_and_unreached_checks_are_reported_together(self):
        report = checks.build_report({"flutter": {}, "jvm": {}, "ios": {}},
                                     {"flutter": {"status": "FAILED", "exitCode": 1}})
        self.assertEqual(report["failedChecks"], ["flutter"])
        self.assertEqual(report["notRunChecks"], ["jvm", "ios"])
        self.assertFalse(report["complete"])

    def test_observed_nonzero_cannot_be_overridden_by_a_pass(self):
        report = checks.build_report({"native": {}},
                                     {"native": {"status": "PASSED", "exitCode": 65}})
        self.assertEqual(report["checks"]["native"]["status"], "FAILED")
        self.assertEqual(report["checks"]["native"]["exitCode"], 65)

    def test_required_coverage_gap_and_failed_collector_are_distinct(self):
        report = checks.build_report({"coverage": {}, "collector": {}}, {
            "coverage": {"status": "NOT_RUN", "reason": "missing_required_anchor"},
            "collector": {"status": "FAILED", "exitCode": 2},
        })
        self.assertEqual(report["failedChecks"], ["collector"])
        self.assertEqual(report["notRunChecks"], ["coverage"])

    def test_unselected_scope_is_visible_without_blocking_completeness(self):
        report = checks.build_report({"host": {}, "ios": {
            "required": False, "selectionReason": "no_native_contract_change"}},
            {"host": {"status": "PASSED", "exitCode": 0}})
        self.assertTrue(report["complete"])
        self.assertEqual(report["checks"]["ios"]["status"], "NOT_RUN")
        self.assertEqual(report["checks"]["ios"]["selectionReason"], "no_native_contract_change")

    def test_bad_status_and_unknown_check_are_not_accepted(self):
        for receipts in ({"host": {"status": "SKIPPED"}}, {"other": {"status": "PASSED"}}):
            with self.subTest(receipts=receipts), self.assertRaises(ValueError):
                checks.build_report({"host": {}}, receipts)

    def test_only_actual_required_passes_complete_the_report(self):
        report = checks.build_report({"one": {}, "two": {}}, {
            "one": {"status": "PASSED", "exitCode": 0},
            "two": {"status": "PASSED", "exitCode": 0},
        })
        self.assertTrue(report["complete"])
        self.assertEqual(report["failedChecks"], [])
        self.assertEqual(report["notRunChecks"], [])


class ExecutionReceipts(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="vault-required-checks-")
        self.addCleanup(self.temporary.cleanup)
        self.directory = Path(self.temporary.name)

    def test_child_failure_preserves_exit_and_both_output_streams(self):
        receipt = checks.execute_step(self.directory, "example", [sys.executable, "-c",
            "import sys; print('out'); print('err', file=sys.stderr); sys.exit(7)"], self.directory)
        self.assertEqual(receipt["exitCode"], 7)
        self.assertEqual(receipt["status"], "FAILED")
        raw = (self.directory / receipt["log"]).read_text()
        self.assertIn("out", raw)
        self.assertIn("err", raw)
        self.assertEqual(checks.read_step(self.directory, "example")["exitCode"], 7)

    def test_deleted_call_is_not_a_pass_and_duplicate_call_is_refused(self):
        checks.execute_step(self.directory, "one", [sys.executable, "-c", "pass"], self.directory)
        with self.assertRaises(ValueError):
            checks.execute_step(self.directory, "one", [sys.executable, "-c", "pass"], self.directory)
        self.assertIsNone(checks.read_step(self.directory, "missing"))

    def test_started_without_completion_is_not_run(self):
        (self.directory / "one.started.json").write_text('{}')
        self.assertEqual(checks.read_step(self.directory, "one")["status"], "NOT_RUN")

    def test_changed_log_is_not_usable(self):
        receipt = checks.execute_step(self.directory, "one", [sys.executable, "-c", "pass"], self.directory)
        (self.directory / receipt["log"]).write_text("substituted")
        with self.assertRaises(ValueError):
            checks.read_step(self.directory, "one")

    def test_exit_zero_without_required_anchor_is_not_coverage(self):
        outcomes = [{"id": "suite/other", "status": "PASSED"}]
        result = checks.check_coverage(outcomes, ["suite/required"])
        self.assertEqual(result["status"], "NOT_RUN")
        self.assertEqual(result["missing"], ["suite/required"])

    def test_ignored_anchor_and_empty_test_selection_are_not_coverage(self):
        for outcomes in ([], [{"id": "suite/required", "status": "SKIPPED"}]):
            result = checks.check_coverage(outcomes, ["suite/required"])
            self.assertEqual(result["status"], "NOT_RUN")
        self.assertEqual(checks.check_coverage([{"id": "exporter", "status": "SKIPPED"}], [])["status"], "NOT_RUN")

    def test_required_assertion_failure_is_failed(self):
        result = checks.check_coverage([{"id": "suite/required", "status": "FAILED"}], ["suite/required"])
        self.assertEqual(result["status"], "FAILED")

    def test_registry_rejects_duplicate_ids_and_dangling_dependencies(self):
        for rows in ([{"id": "one"}, {"id": "one"}],
                     [{"id": "one", "prerequisites": ["missing"]}]):
            with self.subTest(rows=rows), self.assertRaises(ValueError):
                checks.validate_registry({"schema": 1, "checks": rows, "contracts": {}})

    def test_registry_removal_cannot_silently_relax_a_base_check(self):
        baseline = {"schema": 1, "contracts": {}, "checks": [{"id": "one", "lane": "host", "argv": ["true"]}]}
        head = {"schema": 1, "contracts": {}, "checks": []}
        self.assertEqual(checks.registry_delta(baseline, head)["removed"], ["one"])

    def test_real_registry_covers_current_check_entry_points(self):
        registry = checks.load_registry(Path(__file__).resolve().parents[1])
        rows = {row["id"]: row for row in registry["checks"]}
        self.assertEqual(rows["host.wire-protocol"]["argv"], ["cargo", "test", "--locked", "-p", "vizor-vault-protocol"])
        self.assertEqual(rows["host.name-boundary"]["argv"], ["python3", "-I", "-B", "scripts/test-account-qr-name-boundary.py", "-v"])
        self.assertEqual(rows["android.jvm.debug"]["format"], "junit")
        self.assertEqual(rows["android.jvm.e2e"]["format"], "junit")
        self.assertIn("-only-testing:RunnerTests", rows["ios.runner-tests"]["argv"])
        self.assertNotIn("-only-testing:SharedSpendTests", rows["ios.runner-tests"]["argv"])
        entry_point = Path(__file__).with_name("verify.sh").read_text()
        import re
        calls = re.findall(r"run_check ([a-z0-9_.-]+)", entry_point)
        self.assertEqual(set(calls), set(rows))
        self.assertEqual(len(calls), len(set(calls)), "every registry command is wired once")
        self.assertIsNone(re.search(r"^\s*(?:cargo (?:test|fmt|build|clippy|run)|fvm |python3 scripts/)", entry_point, re.MULTILINE))

    @staticmethod
    def discover_suites(root):
        def is_suite(path):
            if path.name != "run-python-tests.py" and re.search(r"^test|[-_]tests?$", path.stem, re.I):
                return True
            tree = ast.parse(path.read_text(), filename=str(path))
            return any(isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef))
                       and node.name.startswith("test_")
                       # This helper assembles an xcodebuild argv for two runners.
                       and (path.relative_to(root).as_posix(), node.name) != ("scripts/signing-ui-ios.py", "test_command")
                       for node in ast.walk(tree))
        return {p.relative_to(root).as_posix() for p in (root / "scripts").rglob("*.py") if is_suite(p)}

    def test_nested_and_nonstandard_suites(self):
        nested = self.directory / "scripts/sub"
        nested.mkdir(parents=True, exist_ok=True)
        for name in ("test-a", "test_b", "c_test", "extra"):
            (nested / (name + ".py")).write_text("def test_real(): pass" if name == "extra" else "")
        self.assertEqual(len(self.discover_suites(self.directory)), 4)

    def test_doc_gate_requires_executed_examples(self):
        root = Path(__file__).resolve().parents[1]
        rows = {r["id"]: r for r in checks.load_registry(root)["checks"]}
        spec = rows["host.doc-vault-mobile"]
        self.assertEqual(spec["format"], "rust")
        for count, ignored in [(0, 0), (1, 1), (1, 0)]:
            text = f"Doc-tests vizor_vault_mobile\nrunning {count} tests\n"
            if count:
                text += "test crates/vizor-vault-mobile/src/lib.rs - (line 5) ... " + ("ignored" if ignored else "ok") + "\n"
            text += f"test result: ok. {count-ignored} passed; 0 failed; {ignored} ignored; 0 measured; 0 filtered out\n"
            (self.directory / "doc.log").write_text(text)
            parsed = checks.collect_step(self.directory, spec["id"], spec, {"log": "doc.log"})
            self.assertEqual(parsed["complete"], count > ignored)

        store_spec = rows["host.doc-vault-store"]
        self.assertEqual(store_spec["format"], "rust")
        for line, expected in [
            ("test crates/vizor-vault-store/src/native_operation.rs - native_operation::NativeSigningRoundOperation (line 185) - compile fail ... ok\n", True),
            ("test crates/vizor-vault-store/src/native_operation.rs - native_operation::NativeSigningRoundOperation (line 185) ... ok\n", False),
            ("test crates/vizor-vault-store/src/lib.rs - (line 5) - compile fail ... ok\n", False),
            ("test crates/vizor-vault-store/src/native_operation.rs - native_operation::NativeSigningRoundOperation (line 185) - compile fail ... ignored\n", False),
        ]:
            ignored = 1 if line.endswith("ignored\n") else 0
            text = ("Doc-tests vizor_vault_store\nrunning 1 test\n" + line +
                    f"test result: ok. {1-ignored} passed; 0 failed; {ignored} ignored; 0 measured; 0 filtered out\n")
            (self.directory / "store-doc.log").write_text(text)
            parsed = checks.collect_step(self.directory, store_spec["id"], store_spec, {"log": "store-doc.log"})
            self.assertEqual(parsed["complete"], expected, line)

    def test_host_registry_accounts_for_every_python_test_script(self):
        root = Path(__file__).resolve().parents[1]
        discovered = self.discover_suites(root)
        registered = {arg for row in checks.load_registry(root)["checks"] if row["lane"] == "host"
                      for arg in row["argv"] if arg.startswith("scripts/") and arg.endswith(".py") and arg in discovered}
        standalone = {
            "scripts/test-camera-ui-runners.py",  # Device runner harness.
            "scripts/test-generate-vault-icons.py",  # Design tool dependencies.
            "scripts/test-run-e2e-suite.py",  # Device E2E runner harness.
            "scripts/test-settings-ui-runners.py",  # Device UI runner harness.
            "scripts/test-verify-core-flows-e2e.py",  # Device E2E verifier harness.
            "scripts/test-verify-credential-e2e.py",  # Device E2E verifier harness.
            "scripts/test-verify-lifecycle-e2e.py",  # Device E2E verifier harness.
        }
        self.assertFalse(registered & standalone, "registered suites must leave the standalone list")
        self.assertEqual(discovered, registered | standalone)

    def test_command_filter_and_other_report_path_are_refused(self):
        argv = ["fvm", "flutter", "test", "--no-pub", "--file-reporter", "@flutter-reporter"]
        actual = argv[:-1] + ["json:" + str(self.directory / "flutter-events.jsonl")]
        self.assertTrue(checks.match_argv(argv, actual, self.directory, self.directory))
        self.assertFalse(checks.match_argv(argv, actual + ["--plain-name", "one"], self.directory, self.directory))
        self.assertFalse(checks.match_argv(argv, actual[:-1] + ["json:/old/events.jsonl"], self.directory, self.directory))

    def test_source_change_stops_a_later_step_and_run_directory_cannot_be_reused(self):
        root = self.directory / "repo"
        (root / "scripts").mkdir(parents=True)
        subprocess.run(["git", "init", "-q", str(root)], check=True)
        (root / "source.txt").write_text("before")
        (root / "scripts/required-checks.json").write_text(json.dumps({"schema": 1, "contracts": {}, "checks": [
            {"id": "one", "lane": "host", "cwd": ".", "argv": [sys.executable, "-c", "pass"]}]}))
        subprocess.run(["git", "add", "."], cwd=root, check=True)
        subprocess.run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "fixture"], cwd=root, check=True)
        directory = self.directory / "run"
        checks.initialize(root, directory, "HEAD", "host")
        with self.assertRaises(ValueError):
            checks.initialize(root, directory, "HEAD", "host")
        (root / "source.txt").write_text("after")
        with self.assertRaisesRegex(ValueError, "source changed"):
            checks.run_registered(root, directory, "one", [sys.executable, "-c", "pass"], root)

    def test_finish_writes_failed_and_unrun_rows_and_preserves_parent_exit(self):
        root = self.directory
        manifest = {"source": {"synthetic": True}, "expected": {"one": {}, "two": {}},
                    "registryDelta": {"removed": [], "changed": []}, "unmappedPaths": []}
        checks.write_json(root / "run.json", manifest)
        checks.execute_step(root, "one", [sys.executable, "-c", "raise SystemExit(7)"], root)
        report = checks.finish_run(root, manifest, parent_exit=7, current_source={"synthetic": True})
        self.assertIn("one", report["failedChecks"])
        self.assertIn("two", report["notRunChecks"])
        self.assertEqual(report["parentExitCode"], 7)
        self.assertFalse(report["complete"])
        self.assertTrue((root / "report.json").is_file())
        self.assertTrue((root / "report.md").is_file())

    def test_unusable_receipt_fails_collector_and_does_not_pass_execution(self):
        root = self.directory
        manifest = {"source": {}, "expected": {"one": {}}, "registryDelta": {"removed": [], "changed": []}, "unmappedPaths": []}
        receipt = checks.execute_step(root, "one", [sys.executable, "-c", "pass"], root)
        (root / receipt["log"]).write_text("changed")
        report = checks.finish_run(root, manifest, parent_exit=0, current_source={})
        self.assertEqual(report["checks"]["one"]["status"], "NOT_RUN")
        self.assertEqual(report["checks"]["one.collector"]["status"], "FAILED")

    def test_source_change_prevents_a_previous_pass_from_becoming_candidate_pass(self):
        root = self.directory
        manifest = {"source": {"sha": "old"}, "expected": {"one": {}}, "registryDelta": {"removed": [], "changed": []}, "unmappedPaths": []}
        checks.execute_step(root, "one", [sys.executable, "-c", "pass"], root)
        report = checks.finish_run(root, manifest, parent_exit=0, current_source={"sha": "changed"})
        self.assertEqual(report["checks"]["one"]["status"], "NOT_RUN")
        self.assertEqual(report["checks"]["source.integrity"]["status"], "FAILED")


class FrameworkEvidence(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="vault-check-evidence-")
        self.addCleanup(self.temporary.cleanup)
        self.directory = Path(self.temporary.name)

    def test_plain_unittest_requires_executed_tests(self):
        log = self.directory / "summary.log"
        for total, outcome, passed in ((0, "OK", False), (2, "OK (skipped=2)", False),
                                       (1, "OK (skipped=2)", False), (2, "FAILED", False),
                                       (2, "OK (skipped=1)", True), (2, "OK", True)):
            with self.subTest(total=total, outcome=outcome):
                log.write_text(f"Ran {total} tests in 0.001s\n\n{outcome}\n")
                result = checks.collect_step(self.directory, "suite", {"format": "unittest"}, {"log": log.name})
                self.assertEqual(result["complete"], passed)
                self.assertEqual(checks.check_coverage(result["outcomes"], [])["status"] == "PASSED", passed)

    def test_method_inventory_rejects_incomplete_or_ambiguous_logs(self):
        spec = {"format": "unittest-methods", "anchorSuffixes": ["Suite/test_required"]}
        log = self.directory / "methods.log"

        def collect(text):
            log.write_text(text)
            return checks.collect_step(self.directory, "suite", spec, {"log": log.name})

        method = "test_required (__main__.Suite.test_required) ... ok\n"
        summary = "Ran 1 test in 0.001s\n\nOK\n"
        self.assertTrue(collect(method + summary)["complete"])
        self.assertTrue(collect(method.replace(".test_required)", ")") + summary)["complete"])
        for invalid in (
            summary, method, method + summary * 2, method + summary.replace("OK", "FAILED"),
            method + summary.replace("1 test", "2 tests"),
            method * 2 + summary.replace("1 test", "2 tests"),
            method.replace("Suite", "OtherSuite") + summary,
            method.replace("ok", "skipped 'optional'") + summary.replace("OK", "OK (skipped=1)"),
            method.replace("ok", "FAIL") + summary,
        ):
            with self.subTest(log=invalid):
                self.assertFalse(collect(invalid)["complete"])

    def test_method_registry_requires_explicit_unique_anchors_and_verbose_output(self):
        row = {"id": "suite", "argv": ["python3", "suite.py", "-v"],
               "format": "unittest-methods", "anchorSuffixes": ["Suite/test_required"]}
        for edit in ({"argv": row["argv"][:-1]}, {"anchorSuffixes": []},
                     {"anchorSuffixes": row["anchorSuffixes"] * 2}, {"anchorSuffixes": ["test"]}):
            with self.subTest(edit=edit), self.assertRaises(ValueError):
                checks.validate_registry({"schema": 1, "contracts": {}, "checks": [{**row, **edit}]})

    def flutter(self, *, complete=True, finish=True, duplicate=False, failure=False):
        events = [
            {"type": "start"},
            {"type": "suite", "suite": {"id": 0, "path": "/checkout/app/test/example_test.dart"}},
            {"type": "testStart", "test": {"id": 1, "name": "same name", "suiteID": 0}},
        ]
        if failure:
            events.append({"type": "error", "testID": 1, "error": "Expected: 2, Actual: 1", "stackTrace": "source.dart:12"})
        if finish:
            events.append({"type": "testDone", "testID": 1, "result": "failure" if failure else "success", "skipped": False, "hidden": False})
        if duplicate:
            events.append(events[-1])
        if complete:
            events.append({"type": "done", "success": not failure})
        path = self.directory / "events.jsonl"
        path.write_text("\n".join(json.dumps(row) for row in events) + "\n")
        return checks.parse_flutter(path)

    def test_flutter_requires_done_and_every_test_done(self):
        self.assertTrue(self.flutter()["complete"])
        self.assertFalse(self.flutter(complete=False)["complete"])
        self.assertFalse(self.flutter(finish=False)["complete"])
        with self.assertRaises(ValueError):
            self.flutter(duplicate=True)

    def test_flutter_keeps_full_identity_and_failure_cause(self):
        outcome = self.flutter(failure=True)["outcomes"][0]
        self.assertEqual(outcome["id"], "test/example_test.dart: same name")
        self.assertEqual(outcome["status"], "FAILED")
        self.assertIn("Expected: 2, Actual: 1", outcome["cause"])

    def test_same_name_and_count_with_changed_cause_fails_comparison(self):
        before = [{"id": "same", "status": "FAILED", "cause": "expected 1"}]
        after = [{"id": "same", "status": "FAILED", "cause": "expected 2"}]
        self.assertEqual(checks.compare_outcomes(before, after)["status"], "FAILED")
        self.assertEqual(checks.compare_outcomes(before, before)["status"], "PASSED")

    def test_removed_duplicate_or_new_skip_cannot_look_like_improvement(self):
        row = {"id": "same", "status": "PASSED", "cause": ""}
        self.assertEqual(checks.compare_outcomes([row, row], [row])["status"], "FAILED")
        self.assertEqual(checks.compare_outcomes([row], [{**row, "status": "SKIPPED"}])["status"], "FAILED")

    def test_junit_retains_variant_and_assertion_even_without_native_validator(self):
        path = self.directory / "TEST-example.xml"
        path.write_text('<testsuite tests="2" failures="1" errors="0" skipped="0"><testcase classname="Example" name="one"/><testcase classname="Example" name="two"><failure message="different value">expected 7</failure></testcase></testsuite>')
        result = checks.parse_junit([path], "e2e")
        self.assertTrue(result["complete"])
        self.assertEqual(result["outcomes"][1]["id"], "e2e:Example/two")
        self.assertEqual(result["outcomes"][1]["status"], "FAILED")
        self.assertIn("expected 7", result["outcomes"][1]["cause"])

    def test_junit_count_mismatch_and_zero_tests_are_not_complete(self):
        path = self.directory / "TEST-example.xml"
        for text in ('<testsuite tests="3" failures="0" errors="0" skipped="0"><testcase classname="Example" name="one"/></testsuite>',
                     '<testsuite tests="0" failures="0" errors="0" skipped="0"/>'):
            path.write_text(text)
            self.assertFalse(checks.parse_junit([path], "debug")["complete"])

    def test_nextest_requires_each_outcome_and_matching_summary(self):
        raw = ("Nextest run ID example\nStarting 1 test across 2 binaries (1 test skipped)\n"
               "PASS [ 0.01s] (1/1) vizor-vault-mobile owner::required\n"
               "SKIP [      ] (───) vizor-vault-mobile::session_contract ignored\n"
               "Summary [ 0.02s] 1 test run: 1 passed, 1 skipped\n")
        parsed = checks.parse_rust(raw)
        self.assertTrue(parsed["complete"])
        self.assertTrue(checks.parse_rust(raw.replace("1 passed", "1 passed (1 slow)"))["complete"])
        self.assertEqual(parsed["outcomes"][0]["id"], "Running unittests src/lib.rs::owner::required")
        for bad in (raw.split("Summary")[0], raw.replace("SKIP", "missing"),
                    raw.replace("1 passed", "2 passed"), raw + raw):
            self.assertFalse(checks.parse_rust(bad)["complete"])

        other_crates = (
            "Nextest run ID workspace\nStarting 3 tests across 3 binaries (1 test skipped)\n"
            "PASS [ 0.01s] (1/3) vizor-vault-core bonsai::preflight::tests::post_quantum_inputs_are_counted\n"
            "PASS [ 0.02s] (2/3) vizor-vault-store::signing_round_verification shared_verifier_rejects_unobserved_binding_before_signing\n"
            "PASS [ 0.01s] (3/3) vizor-vault-core::bin/helper cli_check\n"
            "SKIP [      ] (───) vizor-vault-store::multi-wallet skipped_case\n"
            "Summary [ 0.03s] 3 tests run: 3 passed, 1 skipped\n"
        )
        parsed_other = checks.parse_rust(other_crates)
        self.assertTrue(parsed_other["complete"], parsed_other["gaps"])
        self.assertEqual([row["id"] for row in parsed_other["outcomes"]], [
            "Running unittests src/lib.rs::bonsai::preflight::tests::post_quantum_inputs_are_counted",
            "Running tests/signing_round_verification.rs::shared_verifier_rejects_unobserved_binding_before_signing",
            "Running unittests src/bin/helper.rs::cli_check",
            "Running tests/multi-wallet.rs::skipped_case",
        ])

    def test_rust_needs_individual_tests_and_terminal_summary(self):
        raw = 'Running unittests src/lib.rs (target/debug/deps/example)\ntest owner::required ... ok\ntest result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.1s\n'
        self.assertTrue(checks.parse_rust(raw)["complete"])
        self.assertFalse(checks.parse_rust(raw.split('test result:')[0])["complete"])
        self.assertFalse(checks.parse_rust('test result: ok. 0 passed; 0 failed; 0 ignored; 0 measured; 1 filtered out; finished in 0s')["complete"])

    def test_xcresult_failed_case_survives_missing_success_validator(self):
        summary = {"passedTests": 1, "failedTests": 1, "skippedTests": 0, "totalTestCount": 2,
                   "testFailures": [{"testIdentifierString": "Example/two()", "failureText": "expected success"}]}
        tree = {"testNodes": [{"nodeType": "Test Case", "nodeIdentifier": "Example/one()", "result": "Passed"},
                              {"nodeType": "Test Case", "nodeIdentifier": "Example/two()", "result": "Failed"}]}
        result = checks.parse_xcresult(summary, tree)
        self.assertTrue(result["complete"])
        self.assertEqual(result["outcomes"][1]["status"], "FAILED")
        self.assertIn("expected success", result["outcomes"][1]["cause"])

    def test_xcresult_count_and_duplicate_id_mismatch_are_rejected(self):
        summary = {"passedTests": 2, "failedTests": 0, "skippedTests": 0, "totalTestCount": 2}
        case = {"nodeType": "Test Case", "nodeIdentifier": "Example/one()", "result": "Passed"}
        self.assertFalse(checks.parse_xcresult(summary, {"testNodes": [case]})["complete"])
        with self.assertRaises(ValueError):
            checks.parse_xcresult(summary, {"testNodes": [case, case]})

    def test_baseline_source_or_variant_mismatch_is_not_run(self):
        item = {"requestedSha": "base", "scope": "full", "format": "junit", "variant": "debug",
                "result": {"complete": True, "outcomes": [{"id": "debug:Example/one", "status": "PASSED"}]}}
        result = item["result"]
        self.assertEqual(checks.compare_inventory(item, result, "different", "junit", "debug")["status"], "NOT_RUN")
        self.assertEqual(checks.compare_inventory(item, result, "base", "junit", "e2e")["status"], "NOT_RUN")

    def test_selected_ios_result_cannot_supply_full_baseline(self):
        item = {"requestedSha": "base", "scope": "selected", "format": "xcresult", "variant": "RunnerTests",
                "result": {"complete": True, "outcomes": [{"id": "Example/one()", "status": "PASSED"}]}}
        self.assertEqual(checks.compare_inventory(item, item["result"], "base", "xcresult", "RunnerTests")["status"], "NOT_RUN")

    def test_baseline_equality_is_independent_of_candidate_execution_failure(self):
        rows = [{"id": "same", "status": "FAILED", "cause": "Expected 1"}]
        item = {"requestedSha": "base", "scope": "full", "format": "flutter", "variant": "host",
                "result": {"complete": True, "outcomes": rows}}
        comparison = checks.compare_inventory(item, item["result"], "base", "flutter", "host")
        self.assertEqual(comparison["status"], "PASSED")
        report = checks.build_report({"execution": {}, "comparison": {}}, {
            "execution": {"status": "FAILED", "exitCode": 1}, "comparison": comparison})
        self.assertEqual(report["failedChecks"], ["execution"])


class ReviewRegressions(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        seed_temp = tempfile.TemporaryDirectory(prefix="vault-check-review-seed-")
        cls.addClassCleanup(seed_temp.cleanup)
        seed_base = Path(seed_temp.name)

        cls._git_seed = seed_base / "empty-git"
        subprocess.run(["git", "init", "-q", str(cls._git_seed)], check=True)
        subprocess.run(["git", "config", "user.name", "Test"], cwd=cls._git_seed, check=True)
        subprocess.run(["git", "config", "user.email", "test@example.invalid"], cwd=cls._git_seed, check=True)

        scripts = Path(__file__).parent
        cls._verify_sh_text = (scripts / "verify.sh").read_text()
        cls._required_checks_text = (scripts / "required-checks.py").read_text()
        cls._real_registry = checks.load_registry(scripts.parent)
        cls._signing_step = next(row for row in cls._real_registry["checks"] if row["id"] == "signing-ui.eight-case")

        cls._signing_seed = cls._build_repo(
            seed_base / "signing-seed",
            {**cls._real_registry, "checks": [cls._signing_step]},
            {
                "scripts/verify.sh": cls._verify_sh_text,
                "scripts/required-checks.py": cls._required_checks_text,
                "scripts/verify-signing-ui-gate.py": "raise SystemExit(0)\n",
            },
        )

        gradle_task = "testE2eUnitTest"
        gradle_command = ["./gradlew", ":app:" + gradle_task]
        cls._gradle_command = gradle_command
        gradle_registry = {"schema": 1, "contracts": {}, "checks": [{
            "id": "android.jvm.e2e", "lane": "android-e2e", "cwd": "app/android",
            "argv": gradle_command, "format": "junit"}]}
        gradle_script = (
            "#!" + sys.executable + "\nimport os\nfrom pathlib import Path\n"
            "state = os.environ['VAULT_TEST_GRADLE_STATE']\n"
            "xml = ('<testsuite tests=\"1\" failures=\"1\" errors=\"0\" skipped=\"0\">"
            "<testcase classname=\"Example\" name=\"one\"><failure message=\"expected 7\"/></testcase></testsuite>'"
            " if state == 'FAILED' else '<testsuite tests=\"1\" failures=\"0\" errors=\"0\" skipped=\"0\">"
            "<testcase classname=\"Example\" name=\"one\"/></testsuite>')\n"
            "p = Path('../build/app/test-results/testE2eUnitTest/TEST-example.xml')\n"
            "p.parent.mkdir(parents=True, exist_ok=True)\n"
            "p.write_text(xml)\n"
            "line = 'BUILD SUCCESSFUL' if state == 'missing' else ('> Task :app:testE2eUnitTest' + ('' if state == 'EXECUTED' else ' ' + state))\n"
            "print(line)\n"
            "if state == 'FAILED': raise SystemExit(7)\n"
        )
        cls._gradle_seed = cls._build_repo(
            seed_base / "gradle-seed", gradle_registry, {"app/android/gradlew": gradle_script},
        )

    @classmethod
    def _build_repo(cls, root, registry, files):
        shutil.copytree(cls._git_seed, root)
        (root / "scripts").mkdir(parents=True, exist_ok=True)
        (root / "scripts/required-checks.json").write_text(json.dumps(registry))
        (root / ".gitignore").write_text("app/build/\n")
        for name, content in files.items():
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(content)
            if name.endswith("gradlew"):
                path.chmod(0o755)
        subprocess.run(["git", "add", "."], cwd=root, check=True)
        subprocess.run(["git", "commit", "-qm", "fixture"], cwd=root, check=True)
        return root

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="vault-check-review-")
        self.addCleanup(self.temporary.cleanup)
        self.directory = Path(self.temporary.name)

    def repo(self, name, registry, files):
        return self._build_repo(self.directory / name, registry, files)

    def test_verify_propagates_incomplete_reports_without_masking_lane_failures(self):
        registry = self._real_registry
        step = self._signing_step
        for case, lane_exit, expected_exit in (("clean", 0, 0), ("omitted", 0, 1),
                                               ("bad-baseline", 0, 1), ("failed", 42, 42)):
            with self.subTest(case=case):
                root = self.directory / case
                shutil.copytree(self._signing_seed, root)
                dirty = False
                if case == "omitted":
                    rows = [step, {**step, "id": "signing-ui.omitted"}]
                    (root / "scripts/required-checks.json").write_text(json.dumps({**registry, "checks": rows}))
                    dirty = True
                if lane_exit != 0:
                    (root / "scripts/verify-signing-ui-gate.py").write_text(f"raise SystemExit({lane_exit})\n")
                    dirty = True
                if dirty:
                    subprocess.run(["git", "commit", "-qam", "mutate"], cwd=root, check=True)
                run = self.directory / ("run-" + case)
                env = {key: value for key, value in os.environ.items() if key not in checks.RUN_ENVIRONMENT}
                env.update(VAULT_REQUIRED_CHECK_RUN=str(run),
                           VAULT_SIGNING_UI_CONFIG=str(root / "scripts/required-checks.json"),
                           VAULT_SIGNING_UI_RECEIPTS=str(self.directory / "output"))
                if case == "bad-baseline":
                    env["VAULT_REQUIRED_CHECK_BASELINE"] = str(self.directory / "absent.json")
                result = subprocess.run(["bash", "scripts/verify.sh", "signing-ui"], cwd=root,
                                        env=env, capture_output=True, text=True)
                report = json.loads((run / "report.json").read_text())
                self.assertEqual(result.returncode, expected_exit, result.stderr)
                self.assertEqual(report["parentExitCode"], lane_exit)
                self.assertEqual(report["complete"], case == "clean")
                if case == "omitted":
                    self.assertIn("signing-ui.omitted", report["notRunChecks"])
                if case == "bad-baseline":
                    self.assertIn("comparison.failure-names", report["notRunChecks"])
                    self.assertIn("comparison.failure-names", result.stderr)

    def test_imported_baseline_is_required_and_removed_tests_fail_finish(self):
        check_id = "host.example"
        log = ("Running unittests src/lib.rs (target/debug/deps/example)\nrunning 1 test\n"
               "test example ... ok\n"
               "test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0s\n")
        command = [sys.executable, "-c", f"print({log!r})"]
        registry = {"schema": 1, "contracts": {}, "checks": [
            {"id": check_id, "lane": "host", "argv": command, "format": "rust"}]}
        root = self.repo("comparison", registry, {
            "scripts/required-checks.py": self._required_checks_text,
        })
        run = self.directory / "run"
        checks.initialize(root, run, "HEAD", "host")
        checks.run_registered(root, run, check_id, command, root)
        for name in ("example", "removed"):
            with self.subTest(name=name):
                artifact = self.directory / (name + ".log")
                artifact.write_text(log.replace("test example", "test " + name))
                bundle = self.directory / (name + ".json")
                checks.collect_external(root, check_id, artifact, run / "run.json", "HEAD", "HEAD",
                                        "rust", "full", 0, bundle)
                result = subprocess.run(
                    [sys.executable, "-IB", "scripts/required-checks.py", "finish", "--run", str(run),
                     "--parent-exit", "0", "--baseline", str(bundle)],
                    cwd=root, capture_output=True, text=True)
                self.assertEqual(result.returncode, 0 if name == "example" else 1, result.stderr)
                if name == "removed":
                    self.assertIn("comparison.failure-names", result.stderr)
                report = json.loads((run / "report.json").read_text())
                comparison = report["checks"]["comparison.failure-names"]
                self.assertTrue(comparison["required"])
                self.assertEqual(comparison["status"], "PASSED" if name == "example" else "FAILED")
                self.assertEqual(report["complete"], name == "example")

    def test_desktop_host_changes_select_simulator_backend_checks(self):
        # Use a non-host lane so the changed path alone must select these checks.
        for path in ("simulator/MainFlutterWindow.swift", "simulator/lib/main.dart",
                     "simulator/test/desktop_test.dart"):
            with self.subTest(path=path):
                name = Path(path).stem
                root = self.repo(name, self._real_registry, {path: "before"})
                (root / path).write_text("after")
                manifest = checks.initialize(root, self.directory / ("run-" + name), "HEAD", "ios")
                self.assertEqual(manifest["unmappedPaths"], [])
                self.assertTrue(manifest["expected"]["host.test-vault-simulator"]["required"])
                self.assertTrue(manifest["expected"]["host.clippy-vault-simulator"]["required"])

    def test_rename_selects_original_and_new_contracts(self):
        registry = {"schema": 1, "contracts": {"wire": ["fixtures/*"], "tooling": ["scripts/*"]}, "checks": [
            {"id": "host.one", "lane": "host", "argv": ["true"], "contracts": ["tooling"]},
            {"id": "android.jvm.debug", "lane": "android", "argv": ["true"], "contracts": ["wire"]}]}
        rename_seed = self.repo("rename-seed", registry, {"fixtures/example.txt": "same"})
        subprocess.run(["git", "config", "diff.renames", "true"], cwd=rename_seed, check=True)
        base = checks.git(rename_seed, "rev-parse", "HEAD").decode().strip()
        for committed in (False, True):
            with self.subTest(committed=committed):
                root = self.directory / ("rename-" + str(committed))
                shutil.copytree(rename_seed, root)
                subprocess.run(["git", "mv", "fixtures/example.txt", "scripts/example.txt"], cwd=root, check=True)
                if committed:
                    subprocess.run(["git", "commit", "-qm", "rename"], cwd=root, check=True)
                manifest = checks.initialize(root, self.directory / ("run-" + str(committed)), base, "host")
                self.assertIn("fixtures/example.txt", manifest["changedPaths"])
                self.assertIn("scripts/example.txt", manifest["changedPaths"])
                self.assertTrue(manifest["expected"]["android.jvm.debug"]["required"])

    def test_fresh_xml_from_unexecuted_gradle_task_is_not_coverage(self):
        for state in ("FROM-CACHE", "UP-TO-DATE", "SKIPPED", "NO-SOURCE", "missing", "EXECUTED", "FAILED"):
            with self.subTest(state=state):
                root = self.directory / ("gradle-" + state)
                shutil.copytree(self._gradle_seed, root)
                directory = self.directory / ("receipt-" + state)
                manifest = checks.initialize(root, directory, "HEAD", "android-e2e")
                with mock.patch.dict(os.environ, {"VAULT_TEST_GRADLE_STATE": state}):
                    receipt = checks.run_registered(root, directory, "android.jvm.e2e", self._gradle_command, root / "app/android")
                self.assertEqual(receipt["exitCode"], 7 if state == "FAILED" else 0, "keep the actual command exit")
                report = checks.finish_run(directory, manifest, receipt["exitCode"], checks.source_identity(root))
                self.assertEqual(report["checks"]["android.jvm.e2e"]["status"], "FAILED" if state == "FAILED" else "PASSED")
                actual_execution = state in ("EXECUTED", "FAILED")
                self.assertEqual(report["checks"]["android.jvm.e2e.coverage"]["status"],
                                 ("FAILED" if state == "FAILED" else "PASSED") if actual_execution else "NOT_RUN")
                self.assertEqual(report["checks"]["android.jvm.e2e.collector"]["status"], "PASSED" if actual_execution else "FAILED")

    def test_actual_status_labels_pass_through_finish(self):
        root = Path(__file__).resolve().parents[1]
        specification = next(row for row in checks.load_registry(root)["checks"]
                             if row["id"] == "host.test-check-native-status-table")
        check_id = specification["id"]
        checks.execute_step(self.directory, check_id,
                            [sys.executable, "scripts/test-check-native-status-table.py"], root)
        manifest = {"source": {}, "expected": {check_id: specification},
                    "registryDelta": {}, "unmappedPaths": []}
        report = checks.finish_run(self.directory, manifest, 0, {})
        self.assertEqual(report["checks"][check_id + ".collector"]["status"], "PASSED")
        self.assertEqual(report["checks"][check_id + ".coverage"]["status"], "PASSED")
        self.assertTrue(report["complete"])
        comparison = report["checks"]["comparison.failure-names"]
        self.assertFalse(comparison["required"])
        self.assertEqual(comparison["status"], "NOT_RUN")
        self.assertEqual(comparison["reason"], "baseline_not_imported")

    def test_second_rust_binary_without_any_outcome_is_incomplete(self):
        first = ('Running unittests src/lib.rs (target/debug/deps/first)\nrunning 1 test\n'
                 'test owner::required ... ok\n'
                 'test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0s\n')
        for second in ('Running tests/second.rs (target/debug/deps/second)\nrunning 3 tests\n',
                       'Running tests/second.rs (target/debug/deps/second)\n',
                       'Running tests/second.rs (target/debug/deps/second)\nrunning 0 tests\n'):
            with self.subTest(second=second):
                result = checks.parse_rust(first + second)
                self.assertFalse(result["complete"])
                baseline = {"requestedSha": "base", "scope": "full", "format": "rust", "variant": "host", "result": result}
                self.assertEqual(checks.compare_inventory(baseline, checks.parse_rust(first), "base", "rust", "host")["status"], "NOT_RUN")

    @staticmethod
    def rustdoc_groups():
        first = ('running 1 test\n'
                 'test crates/example/src/lib.rs - Example (line 10) - compile ... ok\n'
                 'test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0s\n')
        second = ('running 1 test\n'
                  'test crates/example/src/lib.rs - Example (line 20) - compile fail ... ok\n'
                  'test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0s\n')
        footer = 'all doctests ran in 0.53s; merged doctests compilation took 0.15s\n'
        return 'Doc-tests example\n', first, second, footer

    def test_rustdoc_split_compile_groups_each_require_their_own_summary(self):
        # Observed with the pinned toolchain: one Doc-tests header, separate
        # compile and compile-fail groups, then the rustdoc completion footer.
        header, first, second, footer = self.rustdoc_groups()
        result = checks.parse_rust(header + first + second + footer)
        self.assertTrue(result["complete"], result["gaps"])
        self.assertEqual(len(result["outcomes"]), 2)
        self.assertFalse(checks.parse_rust(header + first + 'running 6 tests\n')["complete"])
        self.assertFalse(checks.parse_rust(header + first + second.split('test result:')[0])["complete"])
        # Ordinary test binaries still need their own Running header.
        ordinary = 'Running unittests src/lib.rs (target/debug/deps/example)\n' + first
        self.assertFalse(checks.parse_rust(ordinary + second + footer)["complete"])

    def assert_unusable_rustdoc(self, raw, label):
        parsed = checks.parse_rust(raw)
        self.assertFalse(parsed["complete"], parsed)
        baseline = {"requestedSha": "base", "scope": "full", "format": "rust", "variant": "host", "result": parsed}
        self.assertEqual(checks.compare_inventory(baseline, parsed, "base", "rust", "host")["status"], "NOT_RUN")
        directory = self.directory / label
        checks.execute_step(directory, "host.docs", [sys.executable, "-c", "print(" + repr(raw) + ")"], self.directory)
        manifest = {"source": {}, "expected": {"host.docs": {"format": "rust"}},
                    "registryDelta": {}, "unmappedPaths": []}
        report = checks.finish_run(directory, manifest, 0, {})
        self.assertEqual(report["checks"]["host.docs"]["status"], "PASSED")
        self.assertEqual(report["checks"]["host.docs.collector"]["status"], "FAILED")
        self.assertEqual(report["checks"]["host.docs.coverage"]["status"], "NOT_RUN")

    def test_rustdoc_rejects_repeated_group_before_and_after_footer(self):
        header, first, second, footer = self.rustdoc_groups()
        variants = (header + first + second + second + footer,
                    header + first + second + footer + second,
                    header + first + first + second + footer)
        for index, raw in enumerate(variants):
            with self.subTest(index=index):
                self.assert_unusable_rustdoc(raw, "duplicate-" + str(index))

    def test_rustdoc_rejects_headerless_ordinary_group_before_and_after_footer(self):
        header, first, second, footer = self.rustdoc_groups()
        ordinary = ('running 1 test\ntest ordinary::not_a_doctest ... ok\n'
                    'test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0s\n')
        for index, raw in enumerate((header + first + second + ordinary + footer,
                                     header + first + second + footer + ordinary)):
            with self.subTest(index=index):
                self.assert_unusable_rustdoc(raw, "ordinary-" + str(index))


FIXTURE_TEST = "test/review_display_fixture_test.dart: "
INTENT_TEST = "test/signing_intent_review_test.dart: "
# Spelled out here so that deleting a name from the registry fails this file.
DISPLAY_CHECKS = {
    "host.test-vault-mobile": ("anchorSuffixes", [
        "::round_api::tests::review_display::linked_transparent_parent_display_matches_live_owner",
        "::round_api::tests::review_display::above_standard_fee_display_matches_live_owner",
        "::round_api::tests::review_display::shield_internal_display_matches_live_owner",
        "::round_api::tests::review_display::review_display_directory_lists_only_generated_cases",
        "::round_api::tests::review_display::unusual_change_index_display_matches_live_owner",
        "::round_api::tests::review_display::orchard_to_ironwood_migration_display_matches_live_owner",
        "::round_api::tests::review_display::linked_tex_display_matches_live_owner",
        "::round_api::tests::one_time_mixed_round_projects_sources_and_verifies_the_native_response",
        "::round_api::tests::mainnet_owned_external_payment_projects_native_review",
        "::round_api::tests::sapling_payments_project_native_destination_and_debit",
        "::round_api::tests::mainnet_plain_transparent_external_payment_projects_native_review",
        "::round_api::tests::sapling_consolidation_projects_owned_nonzero_outputs",
        "::round_api::tests::self_only_sapling_round_projects_strict_native_review_before_approval",
        "::independent_native_reviews::tex_payment_review_matches_live_owner",
    ]),
    "host.flutter": ("anchorPrefixes", [
        FIXTURE_TEST + "review display corpus covers referenced and warning rounds",
        FIXTURE_TEST + "decoded review presents the Rust review values: above-standard-fee.json",
        FIXTURE_TEST + "decoded review presents the Rust review values: linked-transparent-parent.json",
        FIXTURE_TEST + "decoded review presents the Rust review values: shield-internal.json",
        FIXTURE_TEST + "decoded review presents the Rust review values: mixed.json",
        FIXTURE_TEST + "decoded review presents the Rust review values: owned-external.json",
        FIXTURE_TEST + "decoded review presents the Rust review values: owned-transparent.json",
        FIXTURE_TEST + "decoded review presents the Rust review values: payments/external-ironwood.json",
        FIXTURE_TEST + "decoded review presents the Rust review values: payments/owned-transparent.json",
        FIXTURE_TEST + "decoded review presents the Rust review values: payments/transparent-script-hash.json",
        FIXTURE_TEST + "decoded review presents the Rust review values: payments/transparent.json",
        FIXTURE_TEST + "decoded review presents the Rust review values: plain-t-mainnet.json",
        FIXTURE_TEST + "decoded review presents the Rust review values: sapling-consolidation.json",
        FIXTURE_TEST + "decoded review presents the Rust review values: sapling-self.json",
        FIXTURE_TEST + "decoded review presents the Rust review values: unusual-change-index.json",
        FIXTURE_TEST + "decoded review presents the Rust review values: orchard-to-ironwood-migration.json",
        FIXTURE_TEST + "a linked TEX route presents the Rust review values: coin/linked-tex.json",
        FIXTURE_TEST + "a linked TEX route presents the Rust review values: coin/linked-tex-fee-limit.json",
        "test/shared_request_screen_test.dart: coin capture review and details ",
        "test/coin_round_review_test.dart: coin input fields and signature coordinates have closed types",
        INTENT_TEST + "decision Change never repeats a shown recipient (sapling-self.json)",
        INTENT_TEST + "decision Change never repeats a shown recipient (sapling-consolidation.json)",
        INTENT_TEST + "decision Change never repeats a shown recipient (owned-external.json)",
        INTENT_TEST + "decision Change never repeats a shown recipient (mixed.json)",
    ]),
}


class DisplayChecks(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="vault-check-display-")
        self.addCleanup(self.temporary.cleanup)
        self.directory = Path(self.temporary.name)
        registry = checks.load_registry(Path(__file__).resolve().parents[1])
        self.rows = {row["id"]: row for row in registry["checks"]}

    def report(self, name, check_id, anchors):
        """Finish a run of the registered row in which exactly these tests passed."""
        run = self.directory / name
        specification = self.rows[check_id]
        if specification["format"] == "rust":
            log = "\n".join(["Running unittests src/lib.rs (target/debug/deps/example)"]
                            + ["test " + anchor.removeprefix("::") + " ... ok" for anchor in anchors]
                            + [f"test result: ok. {len(anchors)} passed; 0 failed; 0 ignored; 0 measured; "
                               "0 filtered out; finished in 0s"])
        else:
            log = ""
        receipt = checks.execute_step(run, check_id, [sys.executable, "-c", f"print({log!r})"], self.directory)
        if specification["format"] == "flutter":
            events = [{"type": "start"}]
            for index, anchor in enumerate(anchors):
                path, test = anchor.split(": ", 1)
                events += [{"type": "suite", "suite": {"id": index, "path": "/checkout/app/" + path}},
                           {"type": "testStart", "test": {"id": index, "name": test, "suiteID": index}},
                           {"type": "testDone", "testID": index, "result": "success"}]
            events.append({"type": "done"})
            artifact = run / "flutter-events.jsonl"
            artifact.write_text("\n".join(json.dumps(event) for event in events) + "\n")
            receipt["artifacts"] = {artifact.name: checks.digest(artifact)}
            checks.write_json(run / (check_id + ".json"), receipt)
        manifest = {"source": {}, "expected": {check_id: specification},
                    "registryDelta": {}, "unmappedPaths": []}
        return checks.finish_run(run, manifest, parent_exit=0, current_source={})

    def test_registry_names_every_display_check(self):
        for check_id, (field, names) in DISPLAY_CHECKS.items():
            self.assertEqual(set(names) - set(self.rows[check_id][field]), set(), check_id)

    def test_removing_a_named_display_check_fails_the_report(self):
        for check_id, (field, names) in DISPLAY_CHECKS.items():
            anchors = self.rows[check_id][field]
            complete = self.report(check_id + "-all", check_id, anchors)
            self.assertTrue(complete["complete"], complete["notRunChecks"])
            for index, name in enumerate(names):
                with self.subTest(name=name):
                    report = self.report(f"{check_id}-{index}", check_id, [a for a in anchors if a != name])
                    self.assertFalse(report["complete"])
                    missing = [report["checks"][row] for row in report["notRunChecks"]]
                    self.assertEqual([row.get("anchorSuffix", row.get("anchorPrefix")) for row in missing], [name])

    def test_losing_both_linked_tex_comparisons_fails_the_report(self):
        anchors = self.rows["host.flutter"]["anchorPrefixes"]
        linked = [anchor for anchor in anchors if "a linked TEX route" in anchor]
        self.assertEqual(len(linked), 2)
        # The corpus test, which only lists the two files, still passes.
        report = self.report("no-linked", "host.flutter", [a for a in anchors if a not in linked])
        self.assertFalse(report["complete"])
        missing = [report["checks"][row]["anchorPrefix"] for row in report["notRunChecks"]]
        self.assertEqual(sorted(missing), sorted(linked))


anchor_spec = importlib.util.spec_from_file_location(
    "required_check_anchors", Path(__file__).with_name("required-check-anchors.py"))
anchor_sources = importlib.util.module_from_spec(anchor_spec)
anchor_spec.loader.exec_module(anchor_sources)

CORPUS = """const _root = '../fixtures/review-display';
const _linkedTexPrefix = 'coin/';
void main() {
""" + anchor_sources.CORPUS_LISTING + anchor_sources.CORPUS_SPLIT + """
  test('corpus', () {});
  for (final path in files) {
    test('decoded: $path', () {});
  }
  for (final path in linkedTex) {
    test('linked: $path', () {});
  }
}
"""


class AnchorsMatchSources(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="vault-check-anchor-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)

    def write(self, files):
        for name, content in files.items():
            (self.root / name).parent.mkdir(parents=True, exist_ok=True)
            (self.root / name).write_text(content)

    def assert_dart(self, source, resolved, unresolved, path="test/a_test.dart"):
        self.write({"app/" + path: source})
        anchors = [path + ": " + name for name in resolved + unresolved]
        rows = [{"id": "host.flutter", "anchorPrefixes": anchors}]
        self.assertEqual(anchor_sources.unresolved_anchors(self.root, rows), anchors[len(resolved):])

    def test_every_registered_host_anchor_matches_a_declared_test(self):
        root = Path(__file__).resolve().parents[1]
        rows = checks.load_registry(root)["checks"]
        self.assertEqual(anchor_sources.unresolved_anchors(root, rows), [])

    def test_method_anchors_match_declared_tests_and_registered_commands(self):
        root = Path(__file__).resolve().parents[1]
        commands = (root / "scripts/verify.sh").read_text().splitlines()
        for row in checks.load_registry(root)["checks"]:
            if row.get("format") != "unittest-methods":
                continue
            with self.subTest(check=row["id"]):
                self.assertIn("  run_check " + row["id"] + " " + " ".join(row["argv"]), commands)
                source = root / row["argv"][-2]
                declared = {
                    suite.name + "/" + method.name
                    for suite in ast.parse(source.read_text()).body if isinstance(suite, ast.ClassDef)
                    for method in suite.body if isinstance(method, ast.FunctionDef)
                }
                self.assertFalse(set(row["anchorSuffixes"]) - declared)

    def test_commented_and_unreached_dart_declarations_do_not_count(self):
        self.assert_dart("""void main() {
  // test('line', run);
  /* outer /* nested */ test('block', run); */
  test('kept // not a comment', () { expect("test('quoted', run);", 1); });
  if (ready) test('guarded', run);
  if (ready) {
    test('conditional', run);
  }
  if (ready) for (final v in ['a']) {
    test('conditional loop $v', run);
  }
  for (final v in ['a']) {
    if (ready) continue;
    test('skipped $v', run);
  }
  test(
    'split '
    'literal',
    run,
  );
}
void unused() {
  test('helper', run);
}
""", ["kept // not a comment", "split literal"],
                         ["line", "block", "quoted", "guarded", "conditional", "helper", "conditional loop a",
                          "skipped a"])

    def test_interpolated_values_must_come_from_the_loop(self):
        self.assert_dart("""void main() {
  for (final scenario in ['one', 'two']) {
    testWidgets('Bonsai $scenario run', run);
  }
  for (final row in rows) {
    test('row ${row['id']}', run);
  }
}
""", ["Bonsai one run", "Bonsai two run", "row "], ["Bonsai three run", "row a"])

    def test_viewport_names_come_from_the_indexed_entries(self):
        self.write({"app/test/support/design_capture.dart": """
const captureViewports = <CaptureViewport>[
  (name: _rulesCapture ? '393-dark' : '390-dark', size: Size(390, 844)),
  (name: '320-light', size: Size(320, 740)),
];
"""})
        self.assert_dart("""import 'support/design_capture.dart';
void main() {
  for (final viewport in [captureViewports[0]]) {
    testWidgets('at ${viewport.name}', run);
  }
}
""", ["at 390-dark"], ["at 393-dark", "at 320-light"])

    def test_a_fixture_name_must_be_in_the_list_of_its_own_loop(self):
        self.write({"fixtures/review-display/kept.json": "{}",
                    "fixtures/review-display/coin/linked.json": "{}"})
        path = anchor_sources.CORPUS_TEST
        self.assert_dart(CORPUS, ["decoded: kept.json", "linked: coin/linked.json"],
                         ["decoded: coin/linked.json", "linked: kept.json", "decoded: gone.json"], path)
        # A list built any other way is not one this can read.
        narrowed = CORPUS.replace("  test('corpus'", "  files.removeLast();\n  test('corpus'")
        self.assert_dart(narrowed, ["corpus"], ["decoded: kept.json"], path)

    def test_a_group_prefixes_only_the_tests_inside_it(self):
        self.assert_dart("""void main() {
  group('outer', () {
    test('inside', run);
  });
  test('outside', run);
}
""", ["outer inside", "outside"], ["outer outside", "inside"])

    def test_rust_anchors_need_a_test_at_that_module_path(self):
        self.write({
            "crates/a/src/lib.rs": """mod moved;
#[cfg(test)]
#[path = "../extra/kept.rs"]
mod renamed;
#[cfg(feature = "off")]
mod gated;
mod inline {
    #[test]
    fn nested() { let brace = '{'; let text = r#"#[test] fn quoted() {}"#; }
    fn helper() {}
    #[test]
    #[ignore = "slow"]
    fn skipped() {}
}
// #[test] fn commented() {}
""",
            "crates/a/src/moved.rs": "#[test]\nfn child() {}\n",
            "crates/a/extra/kept.rs": "#[test]\nfn there() {}\n",
            "crates/a/src/gated.rs": "#[test]\nfn hidden() {}\n",
            "crates/b/src/lib.rs": "#[test]\nfn elsewhere() {}\n"})
        resolved = ["::inline::nested", "::moved::child", "::renamed::there"]
        unresolved = ["::other::nested", "::inline::helper", "::inline::skipped", "::quoted",
                      "::commented", "::gated::hidden", "::elsewhere"]
        rows = [{"id": "host.rust", "format": "rust", "argv": ["cargo", "test", "-p", "a"],
                 "anchorSuffixes": resolved + unresolved}]
        self.assertEqual(anchor_sources.unresolved_anchors(self.root, rows), unresolved)


class DisplayCoverage(unittest.TestCase):
    """Each case breaks one thing in a copy of the real display sources."""
    DART = "app/" + anchor_sources.CORPUS_TEST
    TESTS = "crates/vizor-vault-mobile/src/round_api/tests.rs"

    @classmethod
    def setUpClass(cls):
        # Mutations change source bytes, not just paths. Cache only the pure
        # lexical passes, keyed by the full input, for this class's lifetime.
        for name in ("mask", "pairs", "squeeze"):
            original = getattr(anchor_sources, name)
            cls.addClassCleanup(setattr, anchor_sources, name, original)
            setattr(anchor_sources, name, functools.lru_cache(maxsize=512)(original))
        # Only edited() mutates Rust sources in this isolated tree. Invalidate
        # every module that transitively read the edited file, including a
        # producer whose deletion would otherwise disappear from its inventory.
        original_tests = anchor_sources.rust_tests
        cache = {}
        dependencies = []

        def cached_tests(path, modules=(), mod_rs=True):
            key = (path, modules, mod_rs)
            if key not in cache:
                dependencies.append({path})
                try:
                    rows = tuple(original_tests(path, modules, mod_rs))
                    cache[key] = rows, dependencies[-1]
                finally:
                    dependencies.pop()
            rows, files = cache[key]
            if dependencies:
                dependencies[-1].update(files)
            return iter(rows)

        cls.test_cache = cache
        cls.addClassCleanup(setattr, anchor_sources, "rust_tests", original_tests)
        anchor_sources.rust_tests = cached_tests
        cls._file_caches = []
        for name in ("rust_source", "chain_holds", "string_list", "produces", "DartSource"):
            original = getattr(anchor_sources, name)
            cls.addClassCleanup(setattr, anchor_sources, name, original)
            wrapped = functools.cache(original)
            setattr(anchor_sources, name, wrapped)
            cls._file_caches.append(wrapped)
        temporary = tempfile.TemporaryDirectory(prefix="vault-check-coverage-")
        cls.addClassCleanup(temporary.cleanup)
        cls.root = Path(temporary.name)
        source = Path(__file__).resolve().parents[1]
        for name in ("crates/vizor-vault-mobile", anchor_sources.FIXTURES):
            shutil.copytree(source / name, cls.root / name)
        (cls.root / cls.DART).parent.mkdir(parents=True)
        shutil.copyfile(source / cls.DART, cls.root / cls.DART)
        cls.rows = checks.load_registry(source)["checks"]
        directory = cls.root / anchor_sources.FIXTURES
        cls.fixtures = {path.relative_to(directory).as_posix()
                        for path in directory.rglob("*") if path.is_file()}

    def uncovered(self, rows=None):
        return set(anchor_sources.uncovered_display_fixtures(self.root, rows or self.rows))

    def every(self, side, fixtures=None):
        return {side + " " + name for name in (self.fixtures if fixtures is None else fixtures)}

    def without(self, check_id, field, anchor):
        return [{**row, field: [a for a in row[field] if a != anchor]} if row["id"] == check_id else row
                for row in self.rows]

    @contextlib.contextmanager
    def edited(self, name, start, end, replacement):
        path = self.root / name
        original = path.read_text()
        def invalidate():
            for cached in self._file_caches:
                cached.cache_clear()
            for key, (_, files) in list(self.test_cache.items()):
                if path in files:
                    del self.test_cache[key]
        invalidate()
        path.write_text(original[:start] + replacement + original[end:])
        try:
            yield
        finally:
            invalidate()
            path.write_text(original)
            invalidate()

    def calls(self, name, pattern):
        found = [match.span() for match in re.finditer(pattern, (self.root / name).read_text(), re.S)]
        self.assertTrue(found, pattern)
        return found

    def test_the_unchanged_sources_cover_every_fixture(self):
        self.assertTrue(self.fixtures)
        self.assertEqual(self.uncovered(), set())

    def test_removing_any_flutter_anchor_is_reported(self):
        anchors = next(row for row in self.rows if row["id"] == "host.flutter")["anchorPrefixes"]
        reported = set()
        for anchor in anchors:
            if "Rust review values: " in anchor:
                missing = self.uncovered(self.without("host.flutter", "anchorPrefixes", anchor))
                self.assertEqual(missing, {"flutter " + anchor.rsplit(": ", 1)[1]})
                reported |= missing
        self.assertEqual(reported, self.every("flutter"))

    def test_removing_any_producer_anchor_is_reported(self):
        row = next(row for row in self.rows if row["id"] == "host.test-vault-mobile")
        reported = set()
        for anchor in row["anchorSuffixes"]:
            reported |= self.uncovered(self.without(row["id"], "anchorSuffixes", anchor))
        self.assertEqual(reported, self.every("rust"))

    def test_removing_any_producer_call_is_reported(self):
        display = anchor_sources.PRODUCERS
        reported = set()
        for name, pattern in (
                (self.TESTS, r"independent_native_reviews::check\([^;]*;"),
                (anchor_sources.REFERENCED_PRODUCERS, r'(?<![\w.:])check\("[^;]*;'),
                (display, r"check_embedded\(EMBEDDED\[[^;]*;"),
                (display, r'write\(path, json!\(\{"review"[^;]*;')):
            for start, end in self.calls(name, pattern):
                for replacement in ("", "// " + (self.root / name).read_text()[start:end].split("\n")[0]):
                    with self.edited(name, start, end, replacement):
                        missing = self.uncovered()
                    self.assertTrue(missing, (name, start))
                reported |= missing
        self.assertEqual(reported, self.every("rust"))

    def test_a_conditional_producer_call_is_reported(self):
        for start, end in self.calls(anchor_sources.PRODUCERS, r"check_embedded\(EMBEDDED\[[^;]*;"):
            call = (self.root / anchor_sources.PRODUCERS).read_text()[start:end]
            for replacement in ("if false { " + call + " }", "return; " + call):
                with self.edited(anchor_sources.PRODUCERS, start, end, replacement):
                    self.assertTrue(self.uncovered(), replacement)

    def test_dropping_one_loop_case_is_reported(self):
        for name, old, new, fixture in (
                (self.TESTS, '"owned-transparent",\n            include_bytes!',
                 '"other",\n            include_bytes!', "payments/owned-transparent.json"),
                (anchor_sources.PRODUCERS, "(COIN_LINKED_TEX[1], ", "(COIN_LINKED_TEX[0], ",
                 "coin/linked-tex-fee-limit.json")):
            start = (self.root / name).read_text().index(old)
            with self.edited(name, start, start + len(old), new):
                self.assertEqual(self.uncovered(), {"rust " + fixture})

    def test_breaking_a_step_down_to_the_comparison_is_reported(self):
        steps = [*anchor_sources.CHAIN["referenced"], *anchor_sources.CHAIN["embedded"],
                 anchor_sources.COMPARE]
        for name, function, statement in steps:
            text = (self.root / name).read_text()
            start = text.index(statement.split("(")[0] + "(", text.index("fn " + function))
            end = text.index(";", start) + 1
            with self.edited(name, start, end, ""):
                self.assertTrue(self.uncovered(), (function, statement))

    def test_removing_a_flutter_comparison_is_reported(self):
        linked = {name for name in self.fixtures if name.startswith("coin/")}
        for call, expected in (("_presented", self.fixtures - linked), ("_linkedTex", linked)):
            (start, end), = self.calls(self.DART, rf"expect\({call}\(review\), file\['display'\]\);")
            with self.edited(self.DART, start, end, ""):
                self.assertEqual(self.uncovered(), self.every("flutter", expected))

    def test_deleting_the_linked_tex_loop_is_reported_while_the_file_list_check_remains(self):
        (start, end), = self.calls(self.DART, r"  for \(final path in linkedTex\) \{.*?\n  \}\n")
        linked = self.every("flutter", {name for name in self.fixtures if name.startswith("coin/")})
        with self.edited(self.DART, start, end, ""):
            self.assertIn("expect(linkedTex, [", (self.root / self.DART).read_text())
            unresolved = anchor_sources.unresolved_anchors(self.root, [
                row for row in self.rows if row["id"] == "host.flutter"])
            self.assertEqual({"flutter " + a.rsplit(": ", 1)[1] for a in unresolved
                              if "a linked TEX route" in a}, linked)
            # Removing the two names along with the loop does not hide it.
            rows = self.rows
            for anchor in [a for a in unresolved if "a linked TEX route" in a]:
                rows = [{**row, "anchorPrefixes": [a for a in row["anchorPrefixes"] if a != anchor]}
                        if row["id"] == "host.flutter" else row for row in rows]
            self.assertEqual(self.uncovered(rows), linked)

    def test_a_new_fixture_needs_both_checks(self):
        path = self.root / anchor_sources.FIXTURES / "new.json"
        path.write_text("{}")
        self.addCleanup(path.unlink)
        self.assertEqual(self.uncovered(), {"flutter new.json", "rust new.json"})

    def test_a_file_prefix_does_not_stand_for_its_cases(self):
        rows = [{**row, "anchorPrefixes": [anchor_sources.CORPUS_TEST + ": "]}
                if row["id"] == "host.flutter" else row for row in self.rows]
        self.assertEqual(self.uncovered(rows), self.every("flutter"))


class WalletEvidence(unittest.TestCase):
    PASSED_LOG = ("external_peer::send ok\n"
                  "test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 9 filtered out\n")

    @classmethod
    def setUpClass(cls):
        temporary = tempfile.TemporaryDirectory(prefix="vault-check-template-")
        cls.addClassCleanup(temporary.cleanup)
        base = Path(temporary.name)
        cls.template = base / "vault"
        cls.older = cls.commit(cls.template, {"source.txt": "older"})
        cls.head = cls.commit(cls.template, {"source.txt": "head"})
        cls.wallet_template = base / "wallet-head"
        cls.wallet_head_commit = cls.commit(cls.wallet_template, {
            checks.WALLET_PEER_PIN: "# pin\nrepository=example\ncommit=" + cls.head + "\n",
            "rust/Cargo.toml": (
                '[dependencies]\n'
                'vizor-vault-core = { path = "vendor/vault/crates/vizor-vault-core" }\n'
                'vizor-vault-protocol = { path = "vendor/vault/crates/vizor-vault-protocol" }\n'
                '[dev-dependencies]\n'
                'vizor-vault-store = { path = "vendor/vault-host/crates/vizor-vault-store" }\n'
            ),
            "rust/Cargo.lock": "".join(f'[[package]]\nname = "vizor-vault-{name}"\n'
                                      for name in ("core", "protocol", "store")),
            checks.WALLET_SDK_PROVENANCE: json.dumps({"source_revision": "a" * 40, "source_tree": "b" * 40}),
        })

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="vault-check-wallet-")
        self.addCleanup(self.temporary.cleanup)
        self.directory = Path(self.temporary.name)
        self.vault = self.directory / "vault"
        shutil.copytree(self.template, self.vault)

    @staticmethod
    def commit(root, files):
        if not (root / ".git").exists():
            subprocess.run(["git", "init", "-q", str(root)], check=True)
        for name, content in files.items():
            (root / name).parent.mkdir(parents=True, exist_ok=True)
            (root / name).write_text(content)
        subprocess.run(["git", "add", "."], cwd=root, check=True)
        subprocess.run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                        "commit", "-qm", "fixture", "--allow-empty"], cwd=root, check=True)
        return checks.git(root, "rev-parse", "HEAD").decode().strip()

    def evidence(self, name, *, peer=None, log=None, scope="full", exit_code=0):
        wallet = self.directory / ("wallet-" + name)
        target_peer = peer or self.head
        if target_peer == type(self).head:
            shutil.copytree(self.wallet_template, wallet)
            commit = self.wallet_head_commit
        else:
            shutil.copytree(self.wallet_template, wallet)
            (wallet / checks.WALLET_PEER_PIN).write_text(
                "# pin\nrepository=example\ncommit=" + target_peer + "\n"
            )
            subprocess.run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                            "commit", "-qam", "fixture"], cwd=wallet, check=True)
            commit = checks.git(wallet, "rev-parse", "HEAD").decode().strip()
        output = self.directory / (name + ".log")
        output.write_text(self.PASSED_LOG if log is None else log)
        path = self.directory / (name + ".json")
        checks.collect_wallet(wallet, commit, output, scope, exit_code, path)
        return path, commit

    def finish(self, name, path):
        run = self.directory / ("run-" + name)
        run.mkdir()
        manifest = {"root": str(self.vault), "source": checks.source_identity(self.vault),
                    "expected": {}, "registryDelta": {}, "unmappedPaths": []}
        report = checks.finish_run(run, manifest, 0, manifest["source"], wallet_evidence=path)
        return report, report["checks"]["external.wallet-peer"], (run / "report.md").read_text()

    def test_missing_evidence_is_listed_as_not_run(self):
        report, row, markdown = self.finish("missing", None)
        self.assertEqual((row["status"], row["required"]), ("NOT_RUN", False))
        self.assertIn("| external.wallet-peer | False | NOT_RUN | not run", markdown)
        self.assertTrue(report["complete"])

    def test_matching_evidence_records_the_wallet_commit_and_pins(self):
        path, commit = self.evidence("match")
        report, row, markdown = self.finish("match", path)
        self.assertEqual((row["status"], row["required"]), ("PASSED", True))
        self.assertEqual((row["walletCommit"], row["peerCommit"], row["sdkSourceRevision"]),
                         (commit, self.head, "a" * 40))
        for value in (commit, self.head, "a" * 40):
            self.assertIn(value, markdown)
        self.assertTrue(report["complete"])

    def test_vendored_wallet_before_crate_rename(self):
        wallet = self.directory / "wallet-legacy"
        shutil.copytree(self.wallet_template, wallet)
        commit = self.commit(wallet, {
            path: (wallet / path).read_text().replace("vizor-vault-", "vault-")
            for path in ("rust/Cargo.toml", "rust/Cargo.lock")
        })
        self.assertEqual(checks.wallet_sdk(wallet, commit)["source_revision"], "a" * 40)

    def git_sdk_files(self):
        url = "https://github.com/chainapsis/vizor-vault.git"
        spec = f'git = "{url}", rev = "{self.older}"'
        manifest = f"""[dependencies]
vizor-vault-core = {{ {spec} }}
vizor-vault-protocol = {{ {spec} }}
[dev-dependencies.vizor-vault-store]
git = "{url}"
rev = "{self.older}"
features = ["test-authorization"]
"""
        packages = [f'[[package]]\nname = "vizor-vault-{name}"\nversion = "0.1.0"\n'
                    f'source = "git+{url}?rev={self.older}#{self.older}"\n'
                    for name in ("core", "protocol", "store")]
        return {checks.WALLET_PEER_PIN: "commit=" + self.head + "\n",
                "rust/Cargo.toml": manifest, "rust/Cargo.lock": "".join(packages)}

    def test_git_sdk_uses_the_committed_lock_and_resolves_the_sdk_tree_separately(self):
        wallet = self.directory / "wallet"
        commit = self.commit(wallet, self.git_sdk_files())
        (wallet / "rust/Cargo.toml").write_text("uncommitted")
        (wallet / "rust/Cargo.lock").unlink()
        log = self.directory / "run.log"
        log.write_text(self.PASSED_LOG)
        path = self.directory / "evidence.json"
        with mock.patch.object(checks, "ROOT", self.vault):
            checks.collect_wallet(wallet, commit, log, "full", 0, path)
        _, row, _ = self.finish("git", path)
        self.assertEqual(row["status"], "PASSED")
        self.assertEqual((row["peerCommit"], row["sdkSourceRevision"]), (self.head, self.older))
        self.assertEqual(row["sdkSourceTree"], checks.git(self.vault, "rev-parse", self.older + "^{tree}").decode().strip())

    def test_git_sdk_rejects_leftover_provenance(self):
        wallet = self.directory / "wallet"
        files = self.git_sdk_files()
        files[checks.WALLET_SDK_PROVENANCE] = json.dumps({"source_revision": self.head})
        commit = self.commit(wallet, files)
        with self.assertRaisesRegex(ValueError, "conflicts with vendored provenance"):
            checks.wallet_sdk(wallet, commit)

    def test_git_sdk_rejects_individually_locked_but_mixed_revisions(self):
        wallet = self.directory / "wallet"
        files = self.git_sdk_files()
        files["rust/Cargo.toml"] = files["rust/Cargo.toml"].replace(self.older, self.head, 1)
        files["rust/Cargo.lock"] = files["rust/Cargo.lock"].replace(self.older, self.head, 2)
        commit = self.commit(wallet, files)
        with self.assertRaisesRegex(ValueError, "different Vault revisions"):
            checks.wallet_sdk(wallet, commit)

    def test_git_sdk_rejects_inconsistent_or_incomplete_pins(self):
        wallet = self.directory / "wallet"
        for name, change, error in (
            ("Cargo.toml", lambda s: s.replace(self.older, "abcd", 1), "full Vault commit"),
            ("Cargo.toml", lambda s: s.replace("chainapsis/", "elsewhere/"), "must use"),
            ("Cargo.toml", lambda s: s.replace("dev-dependencies.", "dependencies."), "dev-dependencies"),
            ("Cargo.lock", lambda s: s.replace("#" + self.older, "#" + self.head), "matching Git source"),
            ("Cargo.lock", lambda s: s.rsplit("[[package]]", 1)[0], "matching Git source"),
            ("Cargo.lock", lambda s: s + s, "matching Git source"),
        ):
            with self.subTest(case=error, file=name):
                files = self.git_sdk_files()
                key = "rust/" + name
                files[key] = change(files[key])
                commit = self.commit(wallet, files)
                with self.assertRaisesRegex(ValueError, error):
                    checks.wallet_sdk(wallet, commit)

    def test_evidence_that_did_not_validate_this_source_is_never_a_pass(self):
        cases = (("stale", {"peer": self.older}, "NOT_RUN", "stale: peer pin differs"),
                 ("unknown", {"peer": "c" * 40}, "NOT_RUN", "stale: peer commit is unknown"),
                 ("selected", {"scope": "selected"}, "NOT_RUN", "selected_scenarios_only"),
                 ("empty", {"log": "test result: ok. 3 passed\n"}, "NOT_RUN", "no_completed_wallet_run"),
                 ("failed", {"exit_code": 101}, "FAILED", "wallet_run_failed"))
        for name, options, status, reason in cases:
            with self.subTest(name=name):
                report, row, _ = self.finish(name, self.evidence(name, **options)[0])
                self.assertEqual(row["status"], status)
                self.assertIn(reason, row["reason"])
                self.assertFalse(report["complete"])

    def test_uncommitted_vault_source_makes_evidence_stale(self):
        path, _ = self.evidence("dirty")
        (self.vault / "source.txt").write_text("edited")
        report, row, _ = self.finish("dirty", path)
        self.assertEqual(row["status"], "NOT_RUN")
        self.assertIn("uncommitted", row["reason"])
        self.assertFalse(report["complete"])

    def test_absent_or_changed_recorded_files_fail(self):
        path, _ = self.evidence("changed")
        (self.directory / "changed.log").write_text("substituted")
        for name, supplied in (("changed", path), ("absent", self.directory / "absent.json")):
            with self.subTest(name=name):
                report, row, _ = self.finish(name, supplied)
                self.assertEqual(row["status"], "FAILED")
                self.assertFalse(report["complete"])

    def test_commands_record_and_judge_evidence_from_the_environment(self):
        scripts = self.vault / "scripts"
        self.head = self.commit(self.vault, {
            "scripts/required-checks.py": Path(__file__).with_name("required-checks.py").read_text(),
            "scripts/required-checks.json": json.dumps({"schema": 1, "contracts": {}, "checks": []}),
        })
        _, commit = self.evidence("source")
        log = self.directory / "source.log"
        recorded = self.directory / "recorded.json"
        env = {key: value for key, value in os.environ.items() if key not in checks.RUN_ENVIRONMENT}
        command = [sys.executable, "-IB", str(scripts / "required-checks.py")]
        subprocess.run(command + ["collect-wallet", "--checkout", str(self.directory / "wallet-source"),
                                  "--wallet-source", commit, "--log", str(log), "--scope", "full",
                                  "--exit-code", "0", "--output", str(recorded)], env=env, check=True)
        run = self.directory / "run-command"
        checks.initialize(self.vault, run, "HEAD", "host")
        result = subprocess.run(command + ["finish", "--run", str(run), "--parent-exit", "0"],
                                env={**env, "VAULT_REQUIRED_CHECK_WALLET_EVIDENCE": str(recorded)},
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("external.wallet-peer PASSED", result.stdout)


if __name__ == "__main__":
    unittest.main(verbosity=2)
