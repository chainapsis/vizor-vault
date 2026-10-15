#!/usr/bin/env python3
"""Pure fail-closed tests for the iOS network-adoption host verifier."""
import argparse
import copy
import json
from pathlib import Path
import plistlib
import runpy
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
LANE = runpy.run_path(str(ROOT / "scripts/verify-ios-network-adoption-e2e.py"))
SIMULATOR = "owned-simulator"


def record(identity="legacy-testnet", *, digest=None, matches=True):
    if digest is None:
        digest = LANE["ADOPTED_SHA256"] if identity == "bound-mainnet" else LANE["LEGACY_SHA256"]
    return {
        "identity": identity,
        "size": 80,
        "sha256": digest,
        "matchesPublicFixture": matches,
        "protectionValid": True,
    }


def counts(*, adds=0, deletes=0, inventory=1, protected=0, authentications=0):
    return {
        "adds": adds,
        "deletes": deletes,
        "inventoryReads": inventory,
        "protectedReads": protected,
        "authentications": authentications,
    }


def snapshot(label, *, inventory="adoptionRequired", form="legacy", marker=None,
             records=None, observed_counts=None, inspection=None):
    return {
        "label": label,
        "inventory": inventory,
        "inspectionCode": inspection,
        "form": form,
        "markerHex": marker if marker is not None else LANE["LEGACY_MARKER"],
        "records": records if records is not None else [record()],
        "fixture": {
            "legacySha256": LANE["LEGACY_SHA256"],
            "adoptedSha256": LANE["ADOPTED_SHA256"],
            "sameEntropy": True,
            "account0": True,
        },
        "counts": observed_counts if observed_counts is not None else counts(),
    }


def event(sequence, kind, label):
    return {"sequence": sequence, "kind": kind, "label": label}


def evidence(network="mainnet", scenario="consent-cancel"):
    return {
        "schema": LANE["EVIDENCE_SCHEMA"],
        "syntheticCustodyOnly": True,
        "buildNetwork": network,
        "scenario": scenario,
        "events": [event(1, "process", "fresh")],
        "snapshots": [snapshot("prepared"), snapshot("sheet"), snapshot("terminal")],
    }


def success_evidence():
    value = evidence(scenario="success")
    labels = [
        ("keychain", "protected-read-started"),
        ("keychain", "protected-read-completed"),
        ("keychain", "added-bound-mainnet"),
        ("keychain", "protected-read-started"),
        ("keychain", "protected-read-completed"),
        ("keychain", "legacy-retired"),
    ]
    value["events"] += [event(index, *pair) for index, pair in enumerate(labels, start=2)]
    value["snapshots"][-1] = snapshot(
        "complete", inventory="locked", form="bound-mainnet-adopted",
        marker=LANE["MAINNET_ADOPTED_MARKER"], records=[record("bound-mainnet")],
        observed_counts=counts(adds=1, deletes=1, protected=2, authentications=1),
    )
    return value


def postcommit_evidence():
    value = evidence(scenario="postcommit")
    pairs = [
        ("keychain", "protected-read-started"),
        ("keychain", "protected-read-completed"),
        ("keychain", "added-bound-mainnet"),
        ("keychain", "protected-read-started"),
        ("keychain", "protected-read-completed"),
        ("fault", "postcommit-marker-swap"),
        ("guard", "export-vault_adoption_uncertain"),
        ("guard", "review-vault_adoption_uncertain"),
        ("guard", "phrase-vault_adoption_uncertain"),
        ("guard", "adoption-vault_adoption_uncertain"),
        ("process", "resume"),
        ("keychain", "protected-read-started"),
        ("keychain", "protected-read-completed"),
        ("keychain", "legacy-retired"),
    ]
    value["events"] += [event(index, *pair) for index, pair in enumerate(pairs, start=2)]
    interrupted_records = [record("bound-mainnet"), record()]
    value["snapshots"] = [
        snapshot("prepared"),
        snapshot("sheet"),
        snapshot(
            "blocked", inventory="adoptionIncomplete", form="bound-mainnet-adopted",
            marker=LANE["MAINNET_ADOPTED_MARKER"], records=interrupted_records,
            observed_counts=counts(adds=1, protected=2, authentications=1),
        ),
        snapshot(
            "resumed", inventory="adoptionIncomplete", form="bound-mainnet-adopted",
            marker=LANE["MAINNET_ADOPTED_MARKER"], records=interrupted_records,
            observed_counts=counts(),
        ),
        snapshot(
            "complete", inventory="locked", form="bound-mainnet-adopted",
            marker=LANE["MAINNET_ADOPTED_MARKER"], records=[record("bound-mainnet")],
            observed_counts=counts(deletes=1, protected=1, authentications=1),
        ),
    ]
    return value


class NetworkAdoptionVerifierTests(unittest.TestCase):
    def test_accepts_exact_cancel_success_postcommit_and_testnet_refusal(self):
        LANE["verify_native_evidence"](evidence(), "mainnet", "consent-cancel")
        LANE["verify_native_evidence"](success_evidence(), "mainnet", "success")
        LANE["verify_native_evidence"](postcommit_evidence(), "mainnet", "postcommit")
        refusal = evidence("testnet", "unadoptable")
        refusal["snapshots"] = [snapshot(
            "prepared", inventory="networkMismatch", inspection="IOS-N02"
        ), snapshot("terminal", inventory="networkMismatch", inspection="IOS-N02")]
        LANE["verify_native_evidence"](refusal, "testnet", "unadoptable")

    def test_missing_and_extra_evidence_keys_fail_closed(self):
        baseline = evidence()
        for mutate in (
            lambda value: value.pop("events"),
            lambda value: value.__setitem__("unexpected", True),
            lambda value: value["snapshots"][0].pop("counts"),
            lambda value: value["snapshots"][0]["counts"].__setitem__("extra", 0),
        ):
            altered = copy.deepcopy(baseline)
            mutate(altered)
            with self.subTest(keys=altered.keys()), self.assertRaises(RuntimeError):
                LANE["verify_native_evidence"](altered, "mainnet", "consent-cancel")

    def test_wrong_network_fixture_marker_or_protection_fails_closed(self):
        mutations = [
            lambda value: value.__setitem__("buildNetwork", "testnet"),
            lambda value: value["snapshots"][0].__setitem__("markerHex", "00" * 16),
            lambda value: value["snapshots"][0]["fixture"].__setitem__("sameEntropy", False),
            lambda value: value["snapshots"][0]["records"][0].__setitem__("sha256", "0" * 64),
            lambda value: value["snapshots"][0]["records"][0].__setitem__("protectionValid", False),
        ]
        for mutate in mutations:
            altered = evidence()
            mutate(altered)
            with self.subTest(mutate=mutate), self.assertRaises(RuntimeError):
                LANE["verify_native_evidence"](altered, "mainnet", "consent-cancel")

    def test_postcommit_requires_all_guard_probes_before_resume_without_extra_work(self):
        baseline = postcommit_evidence()
        LANE["verify_native_evidence"](baseline, "mainnet", "postcommit")
        altered = copy.deepcopy(baseline)
        del altered["events"][7]
        for index, item in enumerate(altered["events"], start=1):
            item["sequence"] = index
        with self.assertRaisesRegex(RuntimeError, "events"):
            LANE["verify_native_evidence"](altered, "mainnet", "postcommit")
        altered = copy.deepcopy(baseline)
        altered["snapshots"][2]["counts"]["protectedReads"] += 1
        with self.assertRaisesRegex(RuntimeError, "protected work"):
            LANE["verify_native_evidence"](altered, "mainnet", "postcommit")

    def test_terminal_custody_and_exact_operation_counts_cannot_drift(self):
        cancelled = evidence()
        altered = copy.deepcopy(cancelled)
        altered["snapshots"][-1]["records"] = []
        with self.assertRaisesRegex(RuntimeError, "changed or auto-deleted"):
            LANE["verify_native_evidence"](altered, "mainnet", "consent-cancel")
        altered = success_evidence()
        altered["snapshots"][-1]["counts"]["adds"] = 2
        with self.assertRaisesRegex(RuntimeError, "Successful adoption"):
            LANE["verify_native_evidence"](altered, "mainnet", "success")
        corrupt = evidence(scenario="corrupt-record")
        bad = record(digest=LANE["CORRUPT_LEGACY_SHA256"], matches=False)
        corrupt["snapshots"] = [
            snapshot("prepared", records=[bad]), snapshot("sheet", records=[bad]),
            snapshot("terminal", records=[bad], observed_counts=counts(protected=1, authentications=1)),
        ]
        corrupt["events"] += [
            event(2, "keychain", "protected-read-started"),
            event(3, "keychain", "protected-read-completed"),
        ]
        LANE["verify_native_evidence"](corrupt, "mainnet", "corrupt-record")
        corrupt["snapshots"][0]["records"][0]["sha256"] = "1" * 64
        with self.assertRaisesRegex(RuntimeError, "Corrupt-record"):
            LANE["verify_native_evidence"](corrupt, "mainnet", "corrupt-record")

    def test_ui_receipt_requires_exact_order_and_terminal_route(self):
        actions, route = LANE["UI_EXPECTATIONS"]["auth-denied"]
        receipt = {
            "schema": LANE["UI_SCHEMA"], "syntheticCustodyOnly": True,
            "buildNetwork": "mainnet", "scenario": "auth-denied",
            "actions": [event(index, "ui", label) for index, label in enumerate(actions, start=1)],
            "terminalRoute": route,
        }
        LANE["verify_ui_receipt"](receipt, "mainnet", "auth-denied")
        for key, value in (("terminalRoute", "blocked"), ("buildNetwork", "testnet")):
            altered = {**receipt, key: value}
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                LANE["verify_ui_receipt"](altered, "mainnet", "auth-denied")
        altered = copy.deepcopy(receipt)
        altered["actions"][3], altered["actions"][4] = altered["actions"][4], altered["actions"][3]
        with self.assertRaises(RuntimeError):
            LANE["verify_ui_receipt"](altered, "mainnet", "auth-denied")

    def test_skipped_failed_extra_and_wrong_xctest_results_are_rejected(self):
        counts_value = {"failedTests": 0, "passedTests": 1, "skippedTests": 0, "expectedFailures": 0}
        device = {"deviceId": SIMULATOR, "platform": "iOS Simulator"}
        summary = {
            "result": "Passed", "totalTestCount": 1, **counts_value,
            "devicesAndConfigurations": [{**counts_value, "device": device}],
        }
        tests = {
            "devices": [device],
            "testNodes": [{
                "nodeType": "Test Case", "nodeIdentifier": LANE["TEST_ID"], "result": "Passed",
                "nodeIdentifierURL": "test://com.apple.xcode/example",
            }],
        }
        LANE["verify_test_result"](summary, tests, SIMULATOR)
        for mutate_summary, mutate_tests in (
            (lambda value: value.__setitem__("skippedTests", 1), None),
            (lambda value: value.__setitem__("passedTests", True), None),
            (None, lambda value: value["testNodes"][0].__setitem__("nodeIdentifier", "Other/test()")),
            (None, lambda value: value["testNodes"].append(copy.deepcopy(value["testNodes"][0]))),
        ):
            changed_summary, changed_tests = copy.deepcopy(summary), copy.deepcopy(tests)
            if mutate_summary:
                mutate_summary(changed_summary)
            if mutate_tests:
                mutate_tests(changed_tests)
            with self.assertRaises(RuntimeError):
                LANE["verify_test_result"](changed_summary, changed_tests, SIMULATOR)

    def test_manifest_injects_only_selected_network_and_scrubs_other_profiles(self):
        with tempfile.TemporaryDirectory(prefix="seal-adoption-manifest-") as temporary:
            root = Path(temporary)
            source = root / "base.xctestrun"
            source.write_bytes(plistlib.dumps({
                "RunnerAppUITests": {
                    "TestBundlePath": "__TESTROOT__/Debug-iphonesimulator/RunnerAppUITests.xctest",
                    "TestHostPath": "__TESTROOT__/Debug-iphonesimulator/RunnerAppUITests-Runner.app",
                    "UITargetAppPath": "__TESTROOT__/Debug-iphonesimulator/Runner.app",
                    "EnvironmentVariables": {"SEAL_SIGNING_PROFILE": "stale"},
                    "TestingEnvironmentVariables": {"SEAL_TWO_APP_NAMESPACE": "stale"},
                    "UITargetAppEnvironmentVariables": {"SEAL_ADOPTION_NETWORK": "stale"},
                    "UITargetAppCommandLineArguments": ["--stale"],
                },
                "__xctestrun_metadata__": {"FormatVersion": 1},
            }))
            original = source.read_bytes()
            destination = root / "selected.xctestrun"
            target = LANE["inject_test_manifest"](source, destination, "mainnet")
            self.assertEqual(target["EnvironmentVariables"], {"SEAL_ADOPTION_NETWORK": "mainnet"})
            self.assertEqual(target["TestingEnvironmentVariables"], {"SEAL_ADOPTION_NETWORK": "mainnet"})
            self.assertEqual(target["UITargetAppEnvironmentVariables"], {})
            self.assertEqual(target["UITargetAppCommandLineArguments"], [])
            for key in ("TestBundlePath", "TestHostPath", "UITargetAppPath"):
                self.assertTrue(target[key].startswith(str(root.absolute()) + "/"))
                self.assertNotIn("__TESTROOT__", target[key])
            self.assertEqual(source.read_bytes(), original)

    def test_source_drift_is_rejected(self):
        check = LANE["require_source_unchanged"]
        with patch.dict(check.__globals__, command=lambda _: "head"), \
                patch.dict(check.__globals__, source_identity=lambda: {"source": "changed"}):
            with self.assertRaisesRegex(RuntimeError, "Source identity changed"):
                check("head", {"source": "original"}, "test")

    def test_build_only_uses_both_networks_one_generic_cache_and_never_resolves_a_device(self):
        calls = []

        def fake_build(network, build, current, destination):
            calls.append((network, build, destination))
            return {
                "network": network,
                "appPath": Path("app"), "runnerPath": Path("runner"), "testRunPath": Path("run"),
                "baseTestRunSha256": network, "testRunSha256": network,
                "installedAppHashes": {"Info.plist": network}, "testRunnerHashes": {"runner": network},
                "testBundlePath": "bundle",
            }

        args = argparse.Namespace(build_only=True, simulator=None, output=None)
        with tempfile.TemporaryDirectory(prefix="seal-adoption-build-only-") as temporary:
            args.output = Path(temporary) / "output"
            globals_ = LANE["verify"].__globals__
            with patch.dict(globals_, command=lambda values, **_: "a" * 40), \
                    patch.dict(globals_, source_identity=lambda: {"source": "hash"}), \
                    patch.dict(globals_, require_source_unchanged=lambda *_: None), \
                    patch.dict(globals_, build_lane=fake_build), \
                    patch.dict(globals_, owned_simulator=lambda _: self.fail("build-only inspected a Simulator")):
                report = json.loads(LANE["verify"](args).read_text())
        self.assertEqual([call[0] for call in calls], ["mainnet", "testnet"])
        self.assertEqual({call[1] for call in calls}, {args.output / "build"})
        self.assertEqual({call[2] for call in calls}, {"generic/platform=iOS Simulator"})
        self.assertEqual(report["status"], "built")
        self.assertTrue(report["buildOnly"])

    def test_build_only_rejects_even_a_supplied_simulator_identifier(self):
        args = argparse.Namespace(build_only=True, simulator=SIMULATOR, output=Path("unused"))
        with self.assertRaisesRegex(RuntimeError, "does not accept"):
            LANE["verify"](args)


if __name__ == "__main__":
    unittest.main()
