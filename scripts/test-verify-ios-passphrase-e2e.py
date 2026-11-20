#!/usr/bin/env python3
"""Focused pure-Python checks for the iOS passphrase app verifier."""

import base64
import json
import plistlib
from pathlib import Path
import runpy
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
MODULE = runpy.run_path(str(ROOT / "scripts/verify-ios-passphrase-e2e.py"))


class IOSPassphraseVerifierTests(unittest.TestCase):
    def test_hidden_test_run_supplies_the_exact_review_to_the_test_runner(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "Products" / "RunnerAppE2E.xctestrun"
            source.parent.mkdir()
            original = {
                "__xctestrun_metadata__": {"FormatVersion": 1},
                "RunnerAppUITests": {
                    "TestHostPath": "__TESTROOT__/RunnerAppUITests-Runner.app",
                    "UITargetAppPath": "__TESTROOT__/Runner.app",
                    "EnvironmentVariables": {"KEEP_EXISTING": "value"},
                },
            }
            source.write_bytes(plistlib.dumps(original))
            destination = root / "Selected.xctestrun"
            MODULE["prepare_hidden_test_run"](source, destination)
            value = plistlib.loads(destination.read_bytes())["RunnerAppUITests"]
            self.assertEqual(value["TestHostPath"], str(source.parent.resolve() / "RunnerAppUITests-Runner.app"))
            self.assertEqual(value["UITargetAppPath"], str(source.parent.resolve() / "Runner.app"))
            self.assertEqual(value["EnvironmentVariables"]["KEEP_EXISTING"], "value")
            self.assertEqual(
                value["EnvironmentVariables"]["VAULT_PASSPHRASE_REVIEW_JSON"],
                (MODULE["HIDDEN_ROUNDTRIP"] / "native-review.json").read_text())
            self.assertEqual(plistlib.loads(source.read_bytes()), original)

    def test_hidden_test_run_rejects_an_unexpected_test_target(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "Other.xctestrun"
            source.write_bytes(plistlib.dumps({"OtherTests": {}}))
            destination = root / "Selected.xctestrun"
            with self.assertRaisesRegex(RuntimeError, "Unexpected passphrase UI test target"):
                MODULE["prepare_hidden_test_run"](source, destination)
            self.assertFalse(destination.exists())

    def companion_fixture_pins(self, revision="1" * 40):
        return {
            "producerRevision": revision,
            "pairingSha256": MODULE["EXPECTED_CBOR_SHA256"],
            "manifestSha256": MODULE["HIDDEN_INPUTS"][
                MODULE["HIDDEN_PRODUCER"] / "manifest.json"],
            "requestSha256": MODULE["HIDDEN_INPUTS"][
                MODULE["HIDDEN_PRODUCER"] / "request.cbor"],
            "originalSha256": MODULE["HIDDEN_INPUTS"][
                MODULE["HIDDEN_PRODUCER"] / "original.pczt"],
            "provenOriginalSha256": MODULE["HIDDEN_INPUTS"][
                MODULE["HIDDEN_PRODUCER"] / "proven-original.pczt"],
            "signatureCount": 2,
            "network": "testnet",
        }

    def evidence(self):
        rows = [
            ("restored", 0, [], 0, 1),
            ("mismatch", 0, [], 4, 1),
            ("denied", 1, ["deny"], 4, 1),
            ("opened", 2, ["deny", "allow"], 0, 2),
            ("account", 2, ["deny", "allow"], 0, 2),
            ("firstReview", 2, ["deny", "allow"], 0, 2),
            ("signingDenied", 3, ["deny", "allow", "deny"], 0, 2),
            ("secondReview", 3, ["deny", "allow", "deny"], 0, 2),
            ("signed", 4, ["deny", "allow", "deny", "allow"], 0, 2),
            ("closed", 4, ["deny", "allow", "deny", "allow"], 0, 1),
        ]
        rows = [(phase, count + 1, ["allow", *sources], status, kind)
                for phase, count, sources, status, kind in rows]
        return {
            "schema": "vault.ios-passphrase-app-e2e.v1",
            "syntheticCustodyOnly": True,
            "systemAuthenticationExercised": False,
            "phases": [{
                "phase": phase, "protectedReads": count,
                "authenticationPresented": count, "authenticationResolved": count,
                "authenticationSources": sources, "contextStatus": status, "contextKind": kind,
            } for phase, count, sources, status, kind in rows],
        }

    def test_build_command_pins_testnet_as_an_xcode_setting(self):
        command = MODULE["build_command"]("simulator", Path("build"))
        expected = "testnet"
        self.assertIn("VAULT_E2E_FIXTURE_NETWORK=" + expected, command)
        self.assertIn("CODE_SIGNING_ALLOWED=NO", command)
        self.assertIn("VAULT_APP_BUNDLE_IDENTIFIER=com.keplr.vizor.vault.e2e", command)

    def test_source_identity_covers_rust_dart_ios_and_verifier(self):
        paths = {str(path.relative_to(ROOT)) for path in MODULE["source_paths"]()}
        self.assertIn("app/ios/AppE2E/IOSAppE2E.swift", paths)
        self.assertIn("app/ios/RunnerAppUITests/AppFlowUITests.swift", paths)
        self.assertIn("app/lib/ui/app_controller.dart", paths)
        self.assertIn("crates/vault-mobile/src/lib.rs", paths)
        self.assertIn("scripts/verify-ios-passphrase-e2e.py", paths)
        self.assertIn("scripts/test-verify-ios-passphrase-e2e.py", paths)

    def test_packaged_hidden_fixture_requires_exact_manifest_review_and_frames(self):
        with tempfile.TemporaryDirectory() as directory:
            bundle = Path(directory)
            root = bundle / "vault-app-e2e/passphrase-hidden"
            root.mkdir(parents=True)
            sources = {
                "manifest.json": MODULE["HIDDEN_PRODUCER"] / "manifest.json",
                "request-frames.json": MODULE["HIDDEN_PRODUCER"] / "request-frames.json",
                "native-review.json": MODULE["HIDDEN_ROUNDTRIP"] / "native-review.json",
            }
            for name, source in sources.items():
                (root / name).write_bytes(source.read_bytes())
            self.assertEqual(set(MODULE["verify_packaged_hidden_fixture"](bundle)), set(sources))
            (root / "request-frames.json").write_bytes(b"changed")
            with self.assertRaisesRegex(RuntimeError, "Verification input changed"):
                MODULE["verify_packaged_hidden_fixture"](bundle)

    def test_exact_phase_evidence_is_accepted(self):
        MODULE["verify_evidence"](self.evidence())

    def test_bool_is_not_accepted_as_an_integer_counter(self):
        value = self.evidence()
        value["phases"][0]["protectedReads"] = False
        with self.assertRaisesRegex(RuntimeError, "counter mismatch"):
            MODULE["verify_evidence"](value)

    def test_pre_authentication_read_is_rejected(self):
        value = self.evidence()
        value["phases"][1]["protectedReads"] = 2
        with self.assertRaisesRegex(RuntimeError, "counter mismatch"):
            MODULE["verify_evidence"](value)

    def test_context_fallback_or_reordered_phase_is_rejected(self):
        value = self.evidence()
        value["phases"][3]["contextKind"] = 1
        with self.assertRaisesRegex(RuntimeError, "counter mismatch"):
            MODULE["verify_evidence"](value)
        value = self.evidence()
        value["phases"][2], value["phases"][3] = value["phases"][3], value["phases"][2]
        with self.assertRaisesRegex(RuntimeError, "reordered"):
            MODULE["verify_evidence"](value)

    def test_pending_status_is_required_before_selected_context_opens(self):
        value = self.evidence()
        value["phases"][1]["contextStatus"] = 0
        with self.assertRaisesRegex(RuntimeError, "counter mismatch"):
            MODULE["verify_evidence"](value)

    def test_input_replaced_after_precheck_withholds_pass_report(self):
        for name in ("expected.cbor", "expected-source.json", "host-verifier", "attachment-helper.py"):
            with self.subTest(input=name), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                dependency = root / name
                dependency.write_bytes(b"checked input")
                expected = {dependency: MODULE["sha256"](dependency)}
                MODULE["verify_file_hashes"](expected)
                dependency.write_bytes(b"replacement after precheck")
                report = root / "report.json"
                report.write_text("previous receipt")
                with self.assertRaisesRegex(RuntimeError, "Verification input changed"):
                    MODULE["publish_checked_report"](
                        report, {"status": "pass"},
                        lambda: MODULE["verify_file_hashes"](expected))
                self.assertEqual(report.read_text(), "previous receipt")
                self.assertEqual(list(root.glob(".passphrase-report-*")), [])

    def test_checked_report_is_complete_and_atomic_when_inputs_stay_fixed(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            dependency = root / "expected.cbor"
            dependency.write_bytes(b"checked input")
            expected = {dependency: MODULE["sha256"](dependency)}
            report = root / "report.json"
            MODULE["publish_checked_report"](
                report, {"status": "pass"},
                lambda: MODULE["verify_file_hashes"](expected))
            self.assertEqual(report.read_text(), '{\n  "status": "pass"\n}\n')
            self.assertEqual(list(root.glob(".passphrase-report-*")), [])

    def test_failed_atomic_replace_does_not_leave_a_pass_file(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            destination = root / "report.json"
            destination.mkdir()
            with self.assertRaises(OSError):
                MODULE["publish_checked_report"](
                    destination, {"status": "pass"}, lambda: None)
            self.assertTrue(destination.is_dir())
            self.assertEqual(list(destination.iterdir()), [])
            self.assertEqual(list(root.glob(".passphrase-report-*")), [])

    def test_observed_qr_decoder_is_bounded_by_the_reported_cycle(self):
        source = MODULE["observed_qr_decoder_source"](6)
        self.assertIn("for index in 0..<6", source)
        self.assertIn("width <= 4096, height <= 4096", source)
        self.assertIn("results.count == 1", source)
        self.assertIn('"decoded-frames.json"', source)
        self.assertNotIn('root.appendingPathComponent("frames.json")', source)

    def test_observed_qr_decoder_rejects_out_of_range_or_boolean_counts(self):
        for count in (0, 7, True):
            with self.subTest(count=count), self.assertRaises(ValueError):
                MODULE["observed_qr_decoder_source"](count)

    def test_public_receipt_requires_the_actual_bounded_frame_count(self):
        value = {
            "schema": "vault.ios-passphrase-ui.v1",
            "syntheticOnly": True,
            "systemAuthenticationExercised": False,
            "passphraseFixture": "public fixture",
            "passphraseInput": "excluded E2E adapter",
            "accountQrFrames": 4,
            "responseQrFrames": 1,
            "viewportPoints": {"width": 390, "height": 844},
            "cases": [],
        }
        self.assertEqual(
            MODULE["verify_public_receipt"](value),
            (4, 1, {"width": 390, "height": 844}))
        for count in (0, 7, False):
            value["accountQrFrames"] = count
            with self.subTest(count=count), self.assertRaisesRegex(RuntimeError, "frame count"):
                MODULE["verify_public_receipt"](value)
        value["accountQrFrames"] = 4
        for count in (0, 7, False):
            value["responseQrFrames"] = count
            with self.subTest(response_count=count), self.assertRaisesRegex(RuntimeError, "response QR"):
                MODULE["verify_public_receipt"](value)

    def test_hidden_signing_requires_two_keyless_reviews_and_one_fresh_sign_read(self):
        value = {
            "schema": "vault.ios-passphrase-signing-app-e2e.v1",
            "protectedReads": 5,
            "passphraseNativeReviews": [
                {"status": 0, "reviewJsonBytes": 2048, "bindingPresent": True},
                {"status": 0, "reviewJsonBytes": 2048, "bindingPresent": True},
            ],
            "passphraseReviewCheckpoints": [
                {
                    "authenticationPresented": 3, "authenticationResolved": 3,
                    "protectedReads": 3, "reviewNativeCalls": 1,
                    "reviewProtectedReads": 0, "reviewPacketPresent": True,
                },
                {
                    "authenticationPresented": 4, "authenticationResolved": 4,
                    "protectedReads": 4, "reviewNativeCalls": 2,
                    "reviewProtectedReads": 0, "reviewPacketPresent": True,
                },
            ],
            "passphraseAfterSign": {
                "authenticationPresented": 5, "authenticationResolved": 5,
                "protectedReads": 5, "priorAttemptProtectedReads": 4,
                "reviewProtectedReads": 0, "signProtectedReads": 1,
                "reviewNativeCalls": 2, "finishCalls": 1, "responsePresent": True,
            },
        }
        MODULE["verify_hidden_signing_evidence"](value)
        for field, replacement in (("status", 8), ("reviewJsonBytes", 0), ("bindingPresent", False)):
            with self.subTest(native_field=field):
                saved = value["passphraseNativeReviews"][0][field]
                value["passphraseNativeReviews"][0][field] = replacement
                with self.assertRaisesRegex(RuntimeError, "Hidden native review failed"):
                    MODULE["verify_hidden_signing_evidence"](value)
                value["passphraseNativeReviews"][0][field] = saved
        value["passphraseReviewCheckpoints"][1]["reviewProtectedReads"] = 1
        with self.assertRaisesRegex(RuntimeError, "accessed keys"):
            MODULE["verify_hidden_signing_evidence"](value)

    def test_hidden_signing_rejects_response_without_exact_fresh_read(self):
        value = {
            "schema": "vault.ios-passphrase-signing-app-e2e.v1",
            "protectedReads": 5,
            "passphraseReviewCheckpoints": [
                {"authenticationPresented": 3, "authenticationResolved": 3,
                 "protectedReads": 3, "reviewNativeCalls": 1,
                 "reviewProtectedReads": 0, "reviewPacketPresent": True},
                {"authenticationPresented": 4, "authenticationResolved": 4,
                 "protectedReads": 4, "reviewNativeCalls": 2,
                 "reviewProtectedReads": 0, "reviewPacketPresent": True},
            ],
            "passphraseAfterSign": {
                "authenticationPresented": 5, "authenticationResolved": 5,
                "protectedReads": 5, "priorAttemptProtectedReads": 4,
                "reviewProtectedReads": 0, "signProtectedReads": 0,
                "reviewNativeCalls": 2, "finishCalls": 1, "responsePresent": True,
            },
        }
        with self.assertRaisesRegex(RuntimeError, "one fresh protected read"):
            MODULE["verify_hidden_signing_evidence"](value)

    def test_hidden_roundtrip_receipt_binds_response_and_original_pczt(self):
        path = MODULE["HIDDEN_ROUNDTRIP"] / "receipt.json"
        value = json.loads(path.read_text())
        MODULE["verify_hidden_roundtrip_receipt"](value)
        value["producerArtifacts"]["original.pczt"] = "0" * 64
        with self.assertRaisesRegex(RuntimeError, "original PCZT"):
            MODULE["verify_hidden_roundtrip_receipt"](value)

    def test_fresh_hidden_response_is_verified_without_reference_hash_equality(self):
        artifacts = MODULE["ROOT"] / "artifacts"
        with tempfile.TemporaryDirectory(dir=artifacts) as directory:
            root = Path(directory)
            binary = root / "fake-companion-test"
            fixture = self.companion_fixture_pins()
            source_records = [
                {"path": f"rust/source-{index}.rs", "bytes": index + 1, "sha256": "33" * 32}
                for index in range(12)
            ]
            source_manifest = root / "fake-source-manifest.json"
            source_manifest.write_text(json.dumps({
                "files": {record["path"]: record["sha256"] for record in source_records},
            }))
            script = f'''#!/usr/bin/env python3
import hashlib, json, os, pathlib, sys
response = pathlib.Path(os.environ["VIZOR_HIDDEN_ORDINARY_RESPONSE"]).read_bytes()
if response == b"invalid":
    sys.exit(1)
output = pathlib.Path(os.environ["VIZOR_HIDDEN_ORDINARY_VERIFY_DIR"])
output.mkdir()
source_records = {source_records!r}
if response == b"source-mismatch":
    source_records[0]["sha256"] = "44" * 32
receipt = {{
    "schema":"vizor.hidden-passphrase-ordinary.actual-producer-verification.v1",
    "status":"pass", "producer_commit":{fixture["producerRevision"]!r},
    "fixture_manifest_sha256":{fixture["manifestSha256"]!r},
    "request_sha256":{fixture["requestSha256"]!r},
    "original_sha256":{fixture["originalSha256"]!r},
    "proven_original_sha256":{fixture["provenOriginalSha256"]!r},
    "response_sha256":("00" * 32 if response == b"malformed" else hashlib.sha256(response).hexdigest()),
    "effect_hash":"22" * 32, "txid":"22" * 32,
    "transaction_bytes":123, "signature_count":2,
    "source":{{"repository":"chainapsis/vizor-wallet-offline-companion",
              "commit":{fixture["producerRevision"]!r},
              "source_kind":"committed private Companion source",
              "files":source_records}}, "claim":"test",
}}
(output / "verification.json").write_text(json.dumps(receipt))
passed = 0 if response == b"zero-test" else 1
print(f"test result: ok. {{passed}} passed; 0 failed; 0 ignored; 0 measured; 99 filtered out")
'''
            binary.write_text(script)
            binary.chmod(0o755)
            verifier = {
                "sourceRevision": fixture["producerRevision"],
                "sourceManifest": {"path": str(source_manifest.relative_to(MODULE["ROOT"])),
                                   "sha256": MODULE["sha256"](source_manifest)},
                "binary": {"path": str(binary.relative_to(MODULE["ROOT"])), "sha256": "unused"},
                "testFilter": "module::verify_hidden_passphrase_ordinary_response",
                "fixturePins": fixture,
            }
            hashes = []
            for index, payload in enumerate((b"fresh randomized response one", b"fresh randomized response two")):
                response = root / f"response-{index}.cbor"
                response.write_bytes(payload)
                response_hash, receipt, _, execution_log, _ = MODULE["verify_fresh_hidden_response"](
                    response, root / f"verification-{index}", verifier)
                hashes.append(response_hash)
                self.assertEqual(json.loads(receipt.read_text())["response_sha256"], response_hash)
                self.assertIn("1 passed; 0 failed", execution_log.read_text())
            self.assertEqual(len(set(hashes)), 2)
            self.assertNotIn(MODULE["EXPECTED_HIDDEN_RESPONSE_SHA256"], hashes)
            invalid = root / "invalid.cbor"
            invalid.write_bytes(b"invalid")
            with self.assertRaisesRegex(RuntimeError, "Companion rejected"):
                MODULE["verify_fresh_hidden_response"](
                    invalid, root / "verification-invalid", verifier)
            for name, message in (("zero-test", "exactly one"), ("malformed", "receipt changed")):
                response = root / f"{name}.cbor"
                response.write_bytes(name.encode())
                with self.subTest(name=name), self.assertRaisesRegex(RuntimeError, message):
                    MODULE["verify_fresh_hidden_response"](
                        response, root / f"verification-{name}", verifier)
            response = root / "source-mismatch.cbor"
            response.write_bytes(b"source-mismatch")
            with self.assertRaisesRegex(RuntimeError, "values changed"):
                MODULE["verify_fresh_hidden_response"](
                    response, root / "verification-source-mismatch", verifier)

    def test_companion_verifier_loader_fences_binary_sources_and_fixture_pins(self):
        artifacts = MODULE["ROOT"] / "artifacts"
        with tempfile.TemporaryDirectory(dir=artifacts) as directory:
            root = Path(directory)
            files = {
                "binary": b"compiled test",
                "Cargo.toml": b"[package]\nname='fixture'\n",
                "Cargo.lock": b"version = 4\n",
                "vendor.json": b'{"revision":"8b9"}',
                "test.rs": b"fn verify_hidden_passphrase_ordinary_response() {}\n",
                "cargo": b"fake cargo",
                "rustc": b"fake rustc",
                "rustdoc": b"fake rustdoc",
            }
            paths = {}
            for name, content in files.items():
                paths[name] = root / name
                paths[name].write_bytes(content)
            for name in ("binary", "cargo", "rustc", "rustdoc"):
                paths[name].chmod(0o755)
            relative = lambda path: str(path.relative_to(MODULE["ROOT"]))
            revision = "1" * 40
            tree = "2" * 40
            paths["vendor.json"].write_text(json.dumps({
                "schema": "vizor.offline-validation-snapshot.v1",
                "source_repository": "chainapsis/vizor-offline-wallet-poc",
                "source_revision": MODULE["EXPECTED_VENDOR_CORE_REVISION"],
                "source_tree": MODULE["EXPECTED_VENDOR_CORE_TREE"],
                "files": {"crates/vault-core/src/lib.rs": {}},
            }))
            source_manifest = root / "source-manifest.json"
            source_manifest.write_text(json.dumps({
                "schema": "vizor.companion-test-source-manifest.v1",
                "sourceRevision": revision,
                "sourceTree": tree,
                "files": {
                    name: MODULE["sha256"](paths["test.rs"])
                    for name in (
                        "rust/Cargo.toml", "rust/Cargo.lock",
                        "rust/vendor/seal/PROVENANCE.json",
                        "rust/src/wallet/sync/send/producer_vectors/native_roundtrip.rs",
                    )
                },
            }))
            execution = root / "execution-inputs.json"
            value = {
                "schema": "vizor.hidden-passphrase-response-verifier-inputs.v1",
                "sourceRevision": revision,
                "sourceTree": tree,
                "binary": {"path": relative(paths["binary"]),
                           "sha256": MODULE["sha256"](paths["binary"])},
                "sourceManifest": {"path": relative(source_manifest),
                                   "sha256": MODULE["sha256"](source_manifest)},
                "cargo": {
                    "manifestPath": relative(paths["Cargo.toml"]),
                    "manifestSha256": MODULE["sha256"](paths["Cargo.toml"]),
                    "lockPath": relative(paths["Cargo.lock"]),
                    "lockSha256": MODULE["sha256"](paths["Cargo.lock"]),
                    "features": [],
                },
                "vendoredCore": {
                    "revision": MODULE["EXPECTED_VENDOR_CORE_REVISION"],
                    "sourceManifestPath": relative(paths["vendor.json"]),
                    "sourceManifestSha256": MODULE["sha256"](paths["vendor.json"]),
                },
                "build": {
                    "rustcVersion": "rustc 1.89.0\nbinary: rustc",
                    "command": [str(paths["cargo"].resolve()), "test", "--lib", "--no-run",
                                "--message-format=json"],
                    "sourceManifestBeforeSha256": MODULE["sha256"](source_manifest),
                    "sourceManifestAfterSha256": MODULE["sha256"](source_manifest),
                    "headBefore": revision,
                    "headAfter": revision,
                },
                "testFilter": "module::verify_hidden_passphrase_ordinary_response",
                "fixturePins": self.companion_fixture_pins(revision),
            }
            build_receipt = root / "build-receipt.json"
            receipt = {
                "schema": "vizor.companion-frozen-test-build.v1",
                "sourceRevision": revision,
                "sourceTree": tree,
                "binary": value["binary"],
                "sourceManifest": value["sourceManifest"],
                "cargoArtifact": {
                    "reason": "compiler-artifact", "features": [],
                    "executable": str(paths["binary"].resolve()),
                },
                "build": value["build"],
                "toolchain": {
                    "cargoVersion": "cargo 1.89.0", "cargoPath": str(paths["cargo"].resolve()),
                    "cargoSha256": MODULE["sha256"](paths["cargo"]),
                    "activeToolchain": "nightly-test",
                    "rustcPath": str(paths["rustc"].resolve()),
                    "rustcSha256": MODULE["sha256"](paths["rustc"]),
                    "rustdocPath": str(paths["rustdoc"].resolve()),
                    "rustdocSha256": MODULE["sha256"](paths["rustdoc"]),
                    "cargoConfigFiles": [],
                },
                "cargo": value["cargo"],
                "vendoredCore": value["vendoredCore"],
                "compilerEnvironment": {
                    "CARGO_TARGET_DIR": str((root / "target").resolve()),
                    "RUSTC": str(paths["rustc"].resolve()),
                    "RUSTDOC": str(paths["rustdoc"].resolve()),
                    "RUSTFLAGS": None, "CARGO_ENCODED_RUSTFLAGS": None,
                    "RUSTC_WRAPPER": None, "RUSTC_WORKSPACE_WRAPPER": None,
                },
                "testFilter": value["testFilter"], "features": [], "seconds": 1.0,
                "exitCode": 0, "buildJsonSha256": "3" * 64,
                "buildStderrSha256": "4" * 64, "harnessSha256": "5" * 64,
            }
            build_receipt.write_text(json.dumps(receipt))
            value["buildReceipt"] = {
                "path": relative(build_receipt), "sha256": MODULE["sha256"](build_receipt),
            }
            execution.write_text(json.dumps(value))
            expected = MODULE["sha256"](execution)
            loaded, pinned = MODULE["load_companion_verifier_inputs"](execution, expected)
            self.assertEqual(loaded, value)
            self.assertIn(source_manifest, pinned)
            for path in (paths["binary"], source_manifest, paths["Cargo.lock"], paths["vendor.json"],
                         build_receipt, paths["cargo"], paths["rustc"], paths["rustdoc"]):
                original = path.read_bytes()
                path.write_bytes(original + b"changed")
                with self.subTest(path=path.name), self.assertRaisesRegex(
                        RuntimeError, "Verification input changed"):
                    MODULE["load_companion_verifier_inputs"](execution, expected)
                path.write_bytes(original)
            receipt["binary"] = {**receipt["binary"], "sha256": "6" * 64}
            build_receipt.write_text(json.dumps(receipt))
            value["buildReceipt"]["sha256"] = MODULE["sha256"](build_receipt)
            execution.write_text(json.dumps(value))
            with self.assertRaisesRegex(RuntimeError, "build receipt changed"):
                MODULE["load_companion_verifier_inputs"](
                    execution, MODULE["sha256"](execution))
            receipt["binary"] = value["binary"]
            receipt["compilerEnvironment"]["RUSTFLAGS"] = "-C target-cpu=native"
            build_receipt.write_text(json.dumps(receipt))
            value["buildReceipt"]["sha256"] = MODULE["sha256"](build_receipt)
            execution.write_text(json.dumps(value))
            with self.assertRaisesRegex(RuntimeError, "compiler environment"):
                MODULE["load_companion_verifier_inputs"](
                    execution, MODULE["sha256"](execution))
            receipt["compilerEnvironment"]["RUSTFLAGS"] = None
            build_receipt.write_text(json.dumps(receipt))
            value["buildReceipt"]["sha256"] = MODULE["sha256"](build_receipt)
            value["fixturePins"]["requestSha256"] = "0" * 64
            execution.write_text(json.dumps(value))
            with self.assertRaisesRegex(RuntimeError, "fixture pins changed"):
                MODULE["load_companion_verifier_inputs"](
                    execution, MODULE["sha256"](execution))

    def test_native_display_requires_the_exact_two_frame_cycle(self):
        frame = {"size": 2, "modules": "0110"}
        value = {
            "ok": True,
            "kind": "account",
            "protocolVersion": 2,
            "walletStartHeight": None,
            "network": "testnet",
            "accountIndex": 0,
            "frames": [frame, frame],
        }
        self.assertEqual(MODULE["verify_native_display"](value), 2)
        value["frames"] = [frame]
        with self.assertRaisesRegex(RuntimeError, "frame count changed"):
            MODULE["verify_native_display"](value)

    def test_native_display_rejects_malformed_modules_or_metadata(self):
        frame = {"size": 2, "modules": "0110"}
        value = {
            "ok": True,
            "kind": "account",
            "protocolVersion": 2,
            "walletStartHeight": None,
            "network": "testnet",
            "accountIndex": 0,
            "frames": [frame, frame],
        }
        value["frames"][1] = {"size": 2, "modules": "0120"}
        with self.assertRaisesRegex(RuntimeError, "Invalid selected-account native display frame"):
            MODULE["verify_native_display"](value)
        value["frames"][1] = frame
        value["network"] = "mainnet"
        with self.assertRaisesRegex(RuntimeError, "metadata changed"):
            MODULE["verify_native_display"](value)


if __name__ == "__main__":
    unittest.main()
