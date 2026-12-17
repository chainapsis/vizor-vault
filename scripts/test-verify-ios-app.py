#!/usr/bin/env python3
"""Check the iOS project, the app's retirement evidence and current-store E2E witnesses."""
import ast
from collections import Counter
from copy import deepcopy
import json
from pathlib import Path
import re
import runpy
import unittest

M = runpy.run_path(str(Path(__file__).with_name("verify-ios-app.py")))


class RunnerProjectTests(unittest.TestCase):
    def test_xcode_object_ids_are_unique(self):
        project = Path(__file__).resolve().parents[1] / "app/ios/Runner.xcodeproj/project.pbxproj"
        # Inspect declarations before plist parsing can silently collapse duplicate keys.
        # References and TargetAttributes entries do not declare an isa.
        source = project.read_text()
        ids = re.findall(r"^\s*(\w+)\s*(?:/\*.*?\*/\s*)?=\s*\{\s*isa\s*=", source, re.MULTILINE)
        self.assertTrue(ids)
        self.assertEqual(len(ids), len(re.findall(r"\bisa\s*=", source)))
        self.assertEqual([key for key, count in Counter(ids).items() if count > 1], [])


class RecoveryHostCommandTests(unittest.TestCase):
    def test_every_recovery_host_subcommand_is_implemented(self):
        root = Path(__file__).resolve().parents[1]
        host = (root / "crates/vault-test-host/src/main.rs").read_text()
        implemented = {
            command
            for arm in re.findall(r"Some\((.*?)\)\s*=>", host, re.DOTALL)
            for command in re.findall(r'"([a-z][a-z0-9-]+)"', arm)
        }
        for name in ("verify-ios-app.py", "verify-ios-creation-mode.py"):
            script = ast.parse((root / "scripts" / name).read_text())
            commands = []
            for node in ast.walk(script):
                if not isinstance(node, ast.Call) or not isinstance(node.func, ast.Name) or \
                        node.func.id != "run" or not node.args or not isinstance(node.args[0], ast.List):
                    continue
                prefix = [argument.value if isinstance(argument, ast.Constant) else None
                          for argument in node.args[0].elts[:7]]
                if prefix[:6] == ["cargo", "run", "--locked", "-p", "vault-test-host", "--"]:
                    commands.append(prefix[6])
            self.assertGreaterEqual(len(commands), 2, name)
            for command in commands:
                with self.subTest(script=name, command=command):
                    self.assertIn(command, implemented)

    def test_usage_advertises_current_account_context_contract(self):
        root = Path(__file__).resolve().parents[1]
        host = (root / "crates/vault-test-host/src/main.rs").read_text()
        usage = re.search(r'"usage: vault-test-host <([^"\n]+)"', host).group(1)
        self.assertIn("vault-account-context-qr-fixture [destination]", usage)
        self.assertIn("verify-account-context-frames <decoded-frames.json> <account-export.cbor>", usage)


class BasicRecoveryEvidenceTests(unittest.TestCase):
    def gate(self):
        fixture = json.loads((M["ROOT"] / "fixtures/native-vault/receive-addresses.json").read_text())
        cases = {item["name"]: item["address"] for item in fixture["cases"]}
        names = ["rotated_external", "rotated_external", "internal_change", "other_account"]
        addresses = [{"handle": f"{index + 1:064x}", "name": name,
                      "address": cases[name], "stopped": True} for index, name in enumerate(names)]
        checkpoints = []
        reads = disclosures = 0
        for step, delta, failures in M["BASIC_CHECKPOINTS"]:
            if step in ("coldPending", "emptyPending", "coldFaultPending"):
                reads = disclosures = 0
            reads += delta
            if step in ("phraseDone", "phraseClosed", "phraseInterrupted"):
                disclosures += 1
            retired = step in ("removed", "emptyPending")
            restored = step in ("restored", "faultInjected", "faultPending", "fault", "guide",
                                "guideBackground", "faultBack", "faultBackground", "coldFaultPending", "coldFault")
            faulty = restored and step != "restored"
            checkpoints.append({
                "step": step, "protectedReads": reads, "readDelta": delta,
                "attemptFailures": failures,
                "rootSha256": "a" * 64,
                "documentSha256": ("d" if faulty else "c" if restored else "b" if retired else "a") * 64,
                "documentBytes": 1652, "documentInode": 3 if restored else 2 if retired else 1,
                "nativeIdle": step not in ("coldPending", "phraseWrong", "faultPending", "coldFaultPending"),
                "phraseDisclosures": disclosures, "faultOffset": 12 if faulty else None,
                "faultCoverObservations": 1 if step in ("guideBackground", "faultBack") else
                                         2 if step == "faultBackground" else 0,
            })
        return {"schema": "vault.ios-basic-recovery-gate.v1", "checkpoints": checkpoints,
                "addresses": addresses, "authenticationEvents": [],
                "processes": [{"step": step, "nativeAdditions": int(step == "initialRestore"),
                               "captures": 0, "sharedSpendEvents": 0, "sharedSpendCameraStops": 0,
                               "sharedSpendRenderEvents": 0, "authenticationEvents": 0,
                               "signedResponse": False}
                              for step in ("initialRestore", "removed", "faultBackground", "coldFault")]}

    def test_clean_final_process_cannot_erase_earlier_signing_or_creation(self):
        evidence = {"schema": "vault.ios-app-review.v1", "captures": [], "addressCaptures": [],
                    "sharedSpendEvents": [], "sharedSpendCameraStops": [], "sharedSpendRenderEvents": [],
                    "authenticationEvents": [], "nativeCreations": 1, "protectedReads": 1,
                    "corruptFixtureReads": 0, "postFaultCustody": {}, "cameraAuthorization": 3,
                    "retirementReceipts": [], "retirementEmptyObservations": []}
        M["verify_native_evidence"](evidence, self.gate())
        for index in range(4):
            self.assert_rejected(lambda gate: gate["processes"].pop(index))
            for key in ("captures", "sharedSpendEvents", "sharedSpendCameraStops",
                        "sharedSpendRenderEvents", "authenticationEvents", "nativeAdditions", "signedResponse"):
                gate = self.gate()
                gate["processes"][index][key] = True if key == "signedResponse" else 1 + gate["processes"][index][key]
                with self.subTest(index=index, key=key), self.assertRaises(RuntimeError):
                    M["verify_native_evidence"](evidence, gate)
        self.assert_rejected(lambda gate: gate["processes"][0].update(nativeAdditions=0))
        self.assert_rejected(lambda gate: gate["processes"][1].update(captures=False))
        self.assert_rejected(lambda gate: gate["processes"].reverse())

    def test_exact_current_flow_is_accepted(self):
        M["verify_basic_recovery_gate"](self.gate())

    def test_zero_slot_observations_and_occupied_entry(self):
        records = {r["step"]: (r["readDelta"], r["protectedReads"], r["attemptFailures"])
                   for r in self.gate()["checkpoints"]}
        for step, expected in {"coldPending": (0, 0, 0), "removed": (2, 13, 1),
                               "emptyPending": (4, 4, 1), "restored": (7, 11, 2),
                               "coldFaultPending": (0, 0, 2)}.items():
            self.assertEqual(records[step], expected)

    def assert_rejected(self, mutate):
        gate = self.gate()
        mutate(gate)
        with self.assertRaises(RuntimeError):
            M["verify_basic_recovery_gate"](gate)

    def test_every_missing_checkpoint_is_rejected(self):
        for index in range(len(self.gate()["checkpoints"])):
            with self.subTest(index=index):
                self.assert_rejected(lambda gate: gate["checkpoints"].pop(index))

    def test_reordered_and_extra_fields_are_rejected(self):
        self.assert_rejected(lambda gate: gate["checkpoints"].reverse())
        self.assert_rejected(lambda gate: gate.update(extra=True))
        self.assert_rejected(lambda gate: gate["checkpoints"][0].update(extra=True))

    def test_exact_read_attempt_and_disclosure_counts_are_required(self):
        for index, record in enumerate(self.gate()["checkpoints"]):
            for key in ("protectedReads", "readDelta", "attemptFailures", "phraseDisclosures",
                        "faultCoverObservations"):
                for value in (record[key] + 1, -1, True):
                    with self.subTest(index=index, key=key, value=value):
                        self.assert_rejected(lambda gate: gate["checkpoints"][index].update({key: value}))

    def test_fault_and_cold_relaunch_cannot_repair_or_replace_custody(self):
        gate = self.gate()
        first = next(i for i, item in enumerate(gate["checkpoints"]) if item["step"] == "fault")
        for index in range(first, len(gate["checkpoints"])):
            for key, value in (("documentSha256", "e" * 64), ("rootSha256", "e" * 64),
                               ("documentInode", 9), ("faultOffset", 9)):
                with self.subTest(index=index, key=key):
                    self.assert_rejected(lambda gate: gate["checkpoints"][index].update({key: value}))

    def test_legacy_alerts_and_new_private_fault_owners_are_rejected(self):
        self.assert_rejected(lambda gate: gate["authenticationEvents"].append({"event": "presented"}))
        for index, item in enumerate(self.gate()["checkpoints"]):
            if item["step"] in ("fault", "faultBack", "faultBackground", "coldFault"):
                with self.subTest(step=item["step"]):
                    self.assert_rejected(lambda gate: gate["checkpoints"][index].update(nativeIdle=False))

    def test_wrong_pin_and_cancellation_cannot_mutate_document(self):
        for step in ("phraseWrong", "phraseDone", "keep", "removeBack", "removeBackRetry", "emptyPending"):
            index = next(i for i, item in enumerate(self.gate()["checkpoints"]) if item["step"] == step)
            with self.subTest(step=step):
                self.assert_rejected(lambda gate: gate["checkpoints"][index].update(documentSha256="e" * 64))

    def test_false_flutter_classification_is_rejected(self):
        receipt = {"schema": "vault.ios-custody-fault-ui.v2", "syntheticOnly": True,
                   "fault": "corrupt", "custodyRetained": True,
                   "expectedNativeCode": "vault_custody_corrupt", "classificationSource": "flutterCorruptSurface",
                   "cases": ["protectedRead", "blocked", "noPublicRetry", "deviceFaultGuide",
                             "exposureGuide", "background", "back", "coldRelaunch"]}
        M["verify_custody_fault_cases"](receipt)
        for key, value in (("expectedNativeCode", "vault_storage"), ("classificationSource", "injected"),
                           ("cases", receipt["cases"][:-1])):
            broken = deepcopy(receipt)
            broken[key] = value
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                M["verify_custody_fault_cases"](broken)


class RetirementEvidenceTests(unittest.TestCase):
    def receipt(self):
        return {
            "schema": "vault.ios-retirement-app.v2", "syntheticOnly": True,
            "cases": ["flutterConsent", "keepBeforeApproval", "credentialBack",
                      "credentialBackRetry", "healthyVault", "freshEmptyAfterRemoval",
                      "freshRestore", "corruptDocumentPreserved"],
        }

    def test_current_flutter_consent_and_credential_cancellation_are_accepted(self):
        M["verify_retirement_cases"](self.receipt())

    def test_corrupt_forced_removal_and_old_checkboxes_are_rejected(self):
        for replacement in ("corruptVault", "nativeCheckbox", "noProtectedReadDuringRemoval"):
            receipt = self.receipt()
            receipt["cases"][-1] = replacement
            with self.subTest(replacement=replacement), self.assertRaises(RuntimeError):
                M["verify_retirement_cases"](receipt)

    def test_missing_or_substituted_live_cases_are_rejected(self):
        for index in range(len(self.receipt()["cases"])):
            for replacement in (None, "preconfirmBackground"):
                receipt = self.receipt()
                if replacement is None:
                    del receipt["cases"][index]
                else:
                    receipt["cases"][index] = replacement
                with self.subTest(index=index, replacement=replacement), self.assertRaises(RuntimeError):
                    M["verify_retirement_cases"](receipt)


class SharedSpendEventOwnerRoutingTests(unittest.TestCase):
    """Every iOS E2E lane that consumes shared-spend events must be fed by the bridge."""

    def setUp(self):
        root = Path(__file__).resolve().parents[1]
        self.e2e = (root / "app/ios/AppE2E/IOSAppE2E.swift").read_text()
        self.fault = (root / "app/ios/AppE2E/IOSSigningFaultE2E.swift").read_text()
        self.bridge = (root / "app/ios/Runner/NativeBridge+ScanSession.swift").read_text()

    def _body(self, source, signature):
        start = source.index(signature)
        return source[start:source.index("\n  }\n", start)]

    def test_bridge_gates_event_recording_on_every_consumer_not_one_lane(self):
        handler = self._body(self.bridge, "private func handleSigningRoundEvent")
        self.assertIn("IOSAppE2E.recordSharedSpendEvent(event)", handler)
        self.assertIn("if IOSAppE2E.recordsSharedSpendEvents {", handler)
        self.assertNotIn("isSourcePartBoundaryEnabled", handler)

    def test_predicate_and_dispatcher_cover_each_event_owner(self):
        contexts = re.findall(
            r"private final class (\w+Context) \{(?:(?!\n  private final class ).)*?"
            r"func recordEvent\(_ event: \[String: Any\]\)", self.e2e, re.DOTALL)
        self.assertEqual(sorted(contexts),
                         ["ByteBoundaryContext", "IntakeBudgetContext", "SourcePartBoundaryContext"])
        owners = [name for name, kind in re.findall(
            r"private static let (\w+) = (\w+)\(\)", self.e2e) if kind in contexts]
        self.assertEqual(sorted(owners), ["byteBoundary", "intakeBudget", "sourcePartBoundary"])
        predicate = self._body(self.e2e, "static var recordsSharedSpendEvents")
        dispatcher = self._body(self.e2e, "static func recordSharedSpendEvent")
        for owner in owners:
            with self.subTest(owner=owner):
                self.assertIn(f"{owner} != nil", predicate)
                self.assertIn(f"if let {owner} {{\n      {owner}.recordEvent(event)", dispatcher)
        self.assertIn("IOSSigningFaultE2E.isEnabled", predicate)
        self.assertIn("IOSSigningFaultE2E.observeSharedSpendEvent(event)", dispatcher)

    def test_each_owner_launch_argument_selects_its_event_owner(self):
        arguments = set(re.findall(r'argument = "(--vault-ios-[a-z-]+-e2e)"', self.e2e + self.fault))
        for argument in ("--vault-ios-source-parts-e2e", "--vault-ios-intake-budget-e2e",
                         "--vault-ios-byte-boundaries-e2e", "--vault-ios-signing-fault-e2e"):
            self.assertIn(argument, arguments)
        # A lane argument that is not an event owner must stay out of the predicate.
        self.assertNotIn("intakeFault", self._body(self.e2e, "static var recordsSharedSpendEvents"))


if __name__ == "__main__":
    unittest.main()
