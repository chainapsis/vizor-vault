#!/usr/bin/env python3
"""Pure host-side contract tests for the mixed-pool worker orchestrator."""
import dataclasses
import hashlib
import json
import os
from pathlib import Path
import plistlib
import runpy
import shlex
import subprocess
import tempfile
import time
import unittest
from unittest import mock


ROOT = Path(__file__).resolve().parents[1]
RUNNER = runpy.run_path(str(ROOT / "scripts/two-app-mixed-pool-worker-e2e.py"))


def digest(value: bytes) -> str:
    return hashlib.sha256(value).hexdigest()


def partial_receipt(head="1" * 40, source_hashes=None, target="/tmp/target", identity=None):
    return {
        "status": "PARTIAL",
        "liveJobs": 0,
        "commands": [
            {"name": "worker-tests", "exitCode": 0,
             "argv": ["cargo", "test", "wallet::sync::offline_app_fixture::mixed_pool::"]},
            {"name": "mixed-regression", "exitCode": 0,
             "argv": ["cargo", "test", "wallet::offline::"]},
            {"name": "root-test-clippy", "exitCode": 101,
             "argv": ["cargo", "clippy", "--tests"]},
        ],
        "head": head,
        "sourceHashes": source_hashes or {"rust/src/lib.rs": "2" * 64},
        "target": target,
        "cacheIdentity": identity or {
            "schema": "vizor.cargo-native-cache.v1",
            "helperSha256": digest((ROOT / "scripts/cargo_native_cache.py").read_bytes()),
            "identitySha256": "4" * 64,
            "inputs": {},
        },
        "focusedTestsPassed": True,
        "clippy": {"exitCode": 101, "diagnosticCount": 124,
                   "ownedLeafDiagnostics": [], "overallPass": False},
        "limitation": "Focused tests pass; full-root test Clippy fails.",
        "sourcePreserved": True,
        "headPreserved": True,
    }


class MixedPoolWorkerOrchestratorTests(unittest.TestCase):
    def test_ios_store_pins_readiness_after_xctest_target_reinstallation(self):
        namespace = "0123456789abcdef"
        store = RUNNER["IOSStore"]("owned-simulator", namespace)
        ready = json.dumps({"schema": "vizor.offline-mixed-pool-signer-ready.v1",
                            "syntheticOnly": True, "namespace": namespace,
                            "profile": "mixed_pool_v1"}).encode()
        globals_ = RUNNER["IOSStore"].read.__globals__
        with mock.patch.dict(globals_, {"command": mock.Mock(side_effect=["/old-data", "/new-data"]),
                                       "read_regular": mock.Mock(side_effect=[FileNotFoundError(), ready])}):
            with self.assertRaises(FileNotFoundError):
                store.read("signer-ready.json", 4096)
            self.assertIsNone(store.container)
            self.assertEqual(store.read("signer-ready.json", 4096), ready)
            self.assertEqual(store.container, Path("/new-data"))
        with mock.patch.dict(globals_, {"command": mock.Mock(return_value="/unexpected-replacement")}):
            with self.assertRaisesRegex(RuntimeError, "container changed"):
                store.read("native-response.cbor", 1536)

    def test_ios_store_rejects_wrong_readiness_before_pinning(self):
        store = RUNNER["IOSStore"]("owned-simulator", "0123456789abcdef")
        ready = json.dumps({"schema": "vizor.offline-mixed-pool-signer-ready.v1",
                            "syntheticOnly": True, "namespace": "fedcba9876543210",
                            "profile": "mixed_pool_v1"}).encode()
        globals_ = RUNNER["IOSStore"].read.__globals__
        with mock.patch.dict(globals_, {"command": mock.Mock(return_value="/owned-data"),
                                       "read_regular": mock.Mock(return_value=ready)}):
            with self.assertRaises(RuntimeError):
                store.read("signer-ready.json", 4096)
            self.assertIsNone(store.container)

    def test_android_reads_preserve_remote_failure_and_binary_output(self):
        store = RUNNER["AndroidStore"](Path("/synthetic/adb"), "emulator-5580", "0123456789abcdef")
        with mock.patch.object(subprocess, "run", return_value=subprocess.CompletedProcess(
                [], 1, b"", b"cat: no such file")) as read:
            with self.assertRaises(FileNotFoundError):
                store.read("signer-ready.json", 4096)
            self.assertEqual(read.call_args.args[0][3:5], ["shell", "-T"])
        value = b"\x00\xff\n\r\x00"
        with mock.patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], 0, value, b"")):
            self.assertEqual(store.read("native-response.cbor", 1536), value)

    def test_android_publication_quotes_the_complete_run_as_script(self):
        store = RUNNER["AndroidStore"](Path("/synthetic/adb"), "emulator-5580", "0123456789abcdef")
        value = b"public synthetic request"
        with mock.patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], 0, b"", b"")) as create, \
                mock.patch.object(store, "read", return_value=value):
            store.create("request.json", value)
        argv = create.call_args.args[0]
        self.assertEqual(argv[3:5], ["shell", "-T"])
        remote = shlex.split(" ".join(argv[5:]))
        self.assertEqual(remote[:4], ["run-as", RUNNER["PACKAGE"], "sh", "-c"])
        self.assertIn("cat >> ", remote[4])
        self.assertIn("mv -n ", remote[4])
        self.assertLess(remote[4].index("cat >> "), remote[4].index("mv -n "))
        self.assertEqual(len(remote), 5)
        self.assertEqual(create.call_args.kwargs["input"], value)

    def test_android_publication_hides_partial_input_and_preserves_existing_destination(self):
        with tempfile.TemporaryDirectory(prefix="haze-android-publication-") as temporary:
            root = Path(temporary)
            store = RUNNER["AndroidStore"](Path("/synthetic/adb"), "emulator-5600", "0123456789abcdef")
            directory = root / store.relative
            directory.mkdir(parents=True)
            destination = directory / "request.json"
            value = b"public synthetic request"

            def local_shell(argv, *, input, **kwargs):
                remote = shlex.split(" ".join(argv[5:]))
                script = remote[4]
                # Stop the writer after its first chunk. A consumer must still
                # see no request until the complete input has been published.
                process = subprocess.Popen(["sh", "-c", script], cwd=root,
                                           stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                           stderr=subprocess.PIPE)
                if destination.exists():
                    stdout, stderr = process.communicate(input)
                    return subprocess.CompletedProcess(argv, process.returncode, stdout, stderr)
                try:
                    process.stdin.write(input[:5]); process.stdin.flush()
                    deadline = time.monotonic() + 3
                    while not any(p.stat().st_size >= 5 for p in directory.iterdir()):
                        if process.poll() is not None or time.monotonic() >= deadline:
                            self.fail("Writer did not expose its private staging file")
                        time.sleep(0.01)
                    self.assertFalse(destination.exists(), "Consumer can observe a partial request")
                    process.stdin.write(input[5:]); process.stdin.close()
                    process.stdin = None
                    stdout, stderr = process.communicate(timeout=3)
                    return subprocess.CompletedProcess(argv, process.returncode, stdout, stderr)
                finally:
                    if process.poll() is None:
                        process.kill(); process.wait()

            with mock.patch.object(subprocess, "run", side_effect=local_shell), \
                    mock.patch.object(store, "read", side_effect=lambda name, maximum: (directory / name).read_bytes()):
                store.create("request.json", value)
                self.assertEqual(destination.read_bytes(), value)
                with self.assertRaises(RuntimeError):
                    store.create("request.json", b"replacement")
            self.assertEqual(destination.read_bytes(), value)
            self.assertEqual(list(directory.iterdir()), [destination])

    def test_fixture_oracle_mutation_changes_the_source_identity(self):
        with tempfile.TemporaryDirectory(prefix="haze-mixed-fixture-identity-") as temporary:
            root = Path(temporary)
            fixture = root / "fixtures/native-vault-mixed-pool/manifest.json"
            fixture.parent.mkdir(parents=True)
            fixture.write_text('{"transactionId":"before"}')
            for family in ("native-vault", "native-vault-advanced-account"):
                (root / "fixtures" / family).mkdir()
            for name in (
                "scripts/two-app-mixed-pool-worker-e2e.py",
                "scripts/test-two-app-mixed-pool-worker-e2e.py",
            ):
                path = root / name
                path.parent.mkdir(exist_ok=True)
                path.write_text("# source\n")
            function = RUNNER["source_identity"]
            shared = {"source_identity": lambda: {}, "digest": lambda path: digest(path.read_bytes())}
            with mock.patch.dict(function.__globals__, {"ROOT": root, "SHARED": shared}):
                before = function()
                fixture.write_text('{"transactionId":"after"}')
                after = function()
            key = "fixtures/native-vault-mixed-pool/manifest.json"
            self.assertIn(key, before)
            self.assertNotEqual(before[key], after[key])

    def test_signed_response_wait_does_not_require_observing_native_response(self):
        class Store:
            def read(self, name, maximum):
                if (name, maximum) != ("result.json", 512 * 1024):
                    raise AssertionError("unexpected read")
                return json.dumps({"state": "signed_response"}).encode()

        value = RUNNER["wait_result_state"](Store(), "signed_response", [], 0.1)
        self.assertEqual(value["state"], "signed_response")

    def test_result_state_wait_retries_atomic_replacement_and_preserves_rejection(self):
        store = mock.Mock()
        store.read.side_effect = [
            RuntimeError("File changed while reading"),
            b'{"state":"signed_response"}',
        ]
        value = RUNNER["wait_result_state"](store, "signed_response", [], 0.2)
        self.assertEqual(value["state"], "signed_response")
        self.assertEqual(store.read.call_count, 2)
        store.read.side_effect = None
        store.read.return_value = b'{"state":"handoff_rejected","failure":"invalid_handoff"}'
        with self.assertRaisesRegex(RuntimeError, "Signer rejected exchange: invalid_handoff"):
            RUNNER["wait_result_state"](store, "signed_response", [], 0.2)

    def test_partial_runtime_receipt_is_narrowly_accepted(self):
        receipt = partial_receipt()
        RUNNER["validate_runtime_receipt"](receipt)
        receipt["clippy"]["ownedLeafDiagnostics"] = [{"message": "owned warning"}]
        with self.assertRaisesRegex(RuntimeError, "owned-leaf"):
            RUNNER["validate_runtime_receipt"](receipt)
        receipt = partial_receipt()
        receipt["focusedTestsPassed"] = False
        with self.assertRaisesRegex(RuntimeError, "did not preserve"):
            RUNNER["validate_runtime_receipt"](receipt)

    def test_paired_sidecar_binds_exact_current_source_head_receipt_and_binary(self):
        with tempfile.TemporaryDirectory(prefix="haze-worker-contract-") as temporary:
            root = Path(temporary).resolve()
            companion = root / "companion"
            source = companion / "rust/src/lib.rs"
            source.parent.mkdir(parents=True)
            source.write_text("pub fn tested() {}\n")
            subprocess.run(["git", "init", "-q"], cwd=companion, check=True)
            subprocess.run(["git", "add", "rust/src/lib.rs"], cwd=companion, check=True)
            subprocess.run([
                "git", "-c", "user.name=Contract Test", "-c", "user.email=test@example.invalid",
                "commit", "-qm", "test source",
            ], cwd=companion, check=True)
            head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=companion, text=True).strip()
            source_hashes = {"rust/src/lib.rs": digest(source.read_bytes())}
            target = root / "target"
            target.mkdir()
            binary = target / "rust_lib_zcash_wallet-test"
            binary.write_bytes(b"#!/bin/sh\nexit 0\n")
            binary.chmod(0o700)
            inputs = {
                "checkout": str(companion),
                "rustc_path": "/tool/rustc",
                "cargo_path": "/tool/cargo",
                "source_sha256": "1" * 64,
                "cargo_lock_sha256": "2" * 64,
                "rustc_sha256": "3" * 64,
                "rustc_version_sha256": "4" * 64,
                "cargo_sha256": "5" * 64,
                "cargo_version_sha256": "6" * 64,
                "cargo_configuration_sha256": "7" * 64,
                "compiler_override_tools_sha256": "8" * 64,
                "compiler_environment_sha256": "9" * 64,
            }
            identity = RUNNER["cargo_native_cache"].CacheIdentity(**inputs)
            cache = {
                "schema": "vizor.cargo-native-cache.v1",
                "helperSha256": digest((ROOT / "scripts/cargo_native_cache.py").read_bytes()),
                "identitySha256": identity.identity_sha256,
                "inputs": dataclasses.asdict(identity),
            }
            receipt_dir = root / "runtime"
            receipt_dir.mkdir()
            receipt_path = receipt_dir / "receipt.json"
            receipt = partial_receipt(head, source_hashes, str(target), cache)
            receipt_raw = json.dumps(receipt, sort_keys=True).encode()
            receipt_path.write_bytes(receipt_raw)
            sidecar = {
                "schema": RUNNER["SIDE_CAR_SCHEMA"],
                "syntheticOnly": True,
                "runtimeReceiptPath": str(receipt_path),
                "runtimeReceiptSha256": digest(receipt_raw),
                "companionRoot": str(companion),
                "companionHead": head,
                "companionSourceHashes": source_hashes,
                "targetDirectory": str(target),
                "binaryPath": str(binary),
                "binarySha256": digest(binary.read_bytes()),
                "binaryBytes": binary.stat().st_size,
                "testName": RUNNER["WORKER_TEST"],
            }
            sidecar_path = receipt_dir / "worker-test-binary.json"
            sidecar_path.write_text(json.dumps(sidecar))

            selected = RUNNER["validate_worker_artifacts"](receipt_path)
            self.assertEqual(selected["binary"], binary)
            self.assertEqual(selected["receiptSha256"], digest(receipt_raw))
            sidecar["receiptSha256"] = digest(receipt_raw)
            sidecar_path.write_text(json.dumps(sidecar))
            with self.assertRaisesRegex(RuntimeError, "unexpected fields"):
                RUNNER["validate_worker_artifacts"](receipt_path)
            del sidecar["receiptSha256"]
            sidecar["binarySha256"] = "0" * 64
            sidecar_path.write_text(json.dumps(sidecar))
            with self.assertRaisesRegex(RuntimeError, "binary differs"):
                RUNNER["validate_worker_artifacts"](receipt_path)

    def test_response_capture_hashes_and_frame_positions_are_exact(self):
        namespace = "0123456789abcdef"
        pngs = [b"\x89PNG\r\n\x1a\nfirst", b"\x89PNG\r\n\x1a\nsecond"]
        hashes = [digest(value) for value in pngs]
        manifest = {
            "schema": "seal.two-app.mixed-pool-response-captures.v1",
            "syntheticOnly": True,
            "namespace": namespace,
            "profile": "mixed_pool_v1",
            "screenshotSha256s": hashes,
        }
        self.assertEqual(
            RUNNER["validate_capture_manifest"](manifest, namespace, pngs), hashes,
        )
        RUNNER["validate_ur_cycle"]([
            "ur:bytes/1-2/lpadamcs", "ur:bytes/2-2/oeadgdst",
        ])
        with self.assertRaisesRegex(RuntimeError, "ordered"):
            RUNNER["validate_ur_cycle"]([
                "ur:bytes/2-2/oeadgdst", "ur:bytes/1-2/lpadamcs",
            ])
        manifest["screenshotSha256s"] = list(reversed(hashes))
        with self.assertRaisesRegex(RuntimeError, "exact ordered"):
            RUNNER["validate_capture_manifest"](manifest, namespace, pngs)

    def test_finalized_receipt_binds_raw_response_pixels_and_fixture_transaction(self):
        namespace = "0123456789abcdef"
        fixture = json.loads((ROOT / "fixtures/native-vault-mixed-pool/manifest.json").read_text())
        ready_artifacts = {
            "sourceAccountExportSha256": fixture["artifacts"]["account-export.cbor"]["sha256"],
            "advancedAccountExportSha256": "a" * 64,
            "originalPcztSha256": fixture["artifacts"]["base.pczt"]["sha256"],
            "reviewSha256": fixture["artifacts"]["review.json"]["sha256"],
            "requestSha256": fixture["artifacts"]["request.cbor"]["sha256"],
            "requestFrameCount": 13,
        }
        ready = {
            "bindings": {"requestId": "b" * 64},
            "economics": {"feeZat": 20_000},
            "artifacts": ready_artifacts,
        }
        response_raw = b'{"exact":"response"}\n'
        response_hash = "c" * 64
        screenshot_hashes = ["d" * 64]
        final = fixture["artifacts"]["final.tx"]
        artifacts = {key: ready_artifacts[key] for key in (
            "sourceAccountExportSha256", "advancedAccountExportSha256", "originalPcztSha256",
            "reviewSha256", "requestSha256",
        )}
        artifacts.update({
            "responseSha256": response_hash,
            "responseEnvelopeSha256": digest(response_raw),
            "responseScreenshotSha256s": screenshot_hashes,
            "responseFrameCount": 1,
            "finalTransactionSha256": "f" * 64,
            "finalTransactionBytes": final["bytes"],
            "transactionId": fixture["bindings"]["final_txid"],
        })
        value = {
            "schema": "vizor.offline-mixed-pool-worker-finalized.v1",
            "syntheticOnly": True,
            "namespace": namespace,
            "profile": "mixed_pool_v1",
            "ackDeadlineUnixMs": 1,
            "bindings": ready["bindings"],
            "artifacts": artifacts,
            "economics": ready["economics"],
            "verification": {
                "pixelProvenance": "external-e2e-assertion-not-cryptographic-proof",
                "responseQrReassembled": True,
                "originalSignaturesVerified": True,
                "proofsGenerated": True,
                "transactionExtracted": True,
            },
        }
        raw = json.dumps(value).encode()
        validated = RUNNER["validate_finalized_receipt"](
            raw, namespace, ready, response_raw, response_hash, screenshot_hashes, 1,
        )
        self.assertEqual(validated["artifacts"]["transactionId"], fixture["bindings"]["final_txid"])
        self.assertNotEqual(validated["artifacts"]["finalTransactionSha256"], final["sha256"])
        value["artifacts"]["finalTransactionSha256"] = "not-a-transaction-hash"
        with self.assertRaisesRegex(RuntimeError, "exact response"):
            RUNNER["validate_finalized_receipt"](
                json.dumps(value).encode(), namespace, ready, response_raw,
                response_hash, screenshot_hashes, 1,
            )
        value["artifacts"]["finalTransactionSha256"] = "f" * 64
        value["artifacts"]["responseEnvelopeSha256"] = "e" * 64
        with self.assertRaisesRegex(RuntimeError, "exact response"):
            RUNNER["validate_finalized_receipt"](
                json.dumps(value).encode(), namespace, ready, response_raw,
                response_hash, screenshot_hashes, 1,
            )

    def test_ios_manifest_propagates_dynamic_namespace_and_profile(self):
        with tempfile.TemporaryDirectory(prefix="haze-mixed-xctestrun-") as temporary:
            source = Path(temporary) / "RunnerAppE2E.xctestrun"
            source.write_bytes(plistlib.dumps({
                "RunnerAppUITests": {"EnvironmentVariables": {"OTHER": "preserved"}},
                "__xctestrun_metadata__": {"FormatVersion": 1},
            }))
            selected = RUNNER["write_two_app_test_manifest"](source, "0123456789abcdef")
            environment = plistlib.loads(selected.read_bytes())["RunnerAppUITests"]["EnvironmentVariables"]
            self.assertEqual(environment, {
                "OTHER": "preserved",
                "SEAL_TWO_APP_NAMESPACE": "0123456789abcdef",
                "SEAL_SIGNING_PROFILE": "mixed_pool_v1",
            })

    def test_ios_platform_evidence_is_compact_and_json_serializable(self):
        with tempfile.TemporaryDirectory(prefix="haze-ios-evidence-") as temporary:
            root = Path(temporary)
            test_run = root / "Runner.xctestrun"
            test_run.write_bytes(b"manifest")
            evidence = RUNNER["public_platform_evidence"]("ios", {
                "simulator": "simulator-id",
                "result": root / "Signer.xcresult",
                "app": root / "Runner.app",
                "runner": root / "RunnerAppUITests-Runner.app",
                "testRun": test_run,
                "expectedApp": {"Runner": "a" * 64},
                "expectedRunner": {"PlugIns/Test.xctest": "b" * 64},
            })
            json.dumps(evidence)
            self.assertEqual(evidence["app"]["fileCount"], 1)
            self.assertNotIn("expectedApp", evidence)

    def test_create_once_refuses_replacement(self):
        with tempfile.TemporaryDirectory(prefix="haze-create-once-") as temporary:
            path = Path(temporary) / "artifact.json"
            RUNNER["create_once"](path, b"first")
            with self.assertRaises(FileExistsError):
                RUNNER["create_once"](path, b"second")
            self.assertEqual(path.read_bytes(), b"first")


if __name__ == "__main__":
    unittest.main()
