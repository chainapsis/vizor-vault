#!/usr/bin/env python3
"""Host-only linked exchange contract tests; no SDK or crypto execution."""
import copy
import json
from pathlib import Path
import plistlib
import runpy
import tempfile
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
RUNNER = runpy.run_path(str(ROOT / "scripts/two-app-linked-tex-worker-e2e.py"))
NAMESPACE = "0123456789abcdef"


def request_vector():
    source = RUNNER["manifest"]()
    review = json.loads((RUNNER["FIXTURE"] / "review.json").read_bytes())
    bindings = {key: source["bindings"][original] for key, original in (
        ("accountCommitment", "account_commitment"), ("texContextCommitment", "tex_context_commitment"),
        ("reviewHash", "review_hash"), ("fundingEffectHash", "funding_effect_hash"), ("paymentEffectHash", "payment_effect_hash"))}
    bindings.update(requestId="10" * 32, fundingRequestId="20" * 32, paymentRequestId="30" * 32, linkedDigest="a" * 64)
    mapping = {"accountExportSha256": "account-export.cbor", "texExtensionSha256": "tex-account-extension.cbor",
        "fundingOriginalSha256": "funding-base.pczt", "paymentOriginalSha256": "payment-base.pczt", "reviewSha256": "review.json"}
    artifacts = {key: source["artifacts"][name]["sha256"] for key, name in mapping.items()}
    artifacts.update(requestSha256="b" * 64, requestFrameCount=2)
    economics = {key: review[original] for key, original in (
        ("fundingInputZat", "funding_input_zat"), ("shieldedChangeZat", "shielded_change_zat"),
        ("ephemeralValueZat", "ephemeral_value_zat"), ("fundingFeeZat", "funding_fee_zat"),
        ("recipientZat", "recipient_value_zat"), ("paymentFeeZat", "payment_fee_zat"),
        ("totalDebitZat", "total_debit_zat"), ("expiryHeight", "expiry_height"))}
    request = {"schema": "vizor.offline-linked-tex-request.v1", "syntheticOnly": True,
        "namespace": NAMESPACE, "profile": "linked_tex_v1",
        "frames": ["ur:bytes/1-2/lpadamcs", "ur:bytes/2-2/oeadgdst"]}
    ready = {"schema": "vizor.offline-linked-tex-worker-ready.v1", "syntheticOnly": True,
        "namespace": NAMESPACE, "profile": "linked_tex_v1", "responseDeadlineUnixMs": int(time.time() * 1000) + 119_000,
        "accountUuid": "550e8400-e29b-41d4-a716-446655440000", "bindings": bindings, "artifacts": artifacts, "economics": economics}
    return request, ready


def finalized_vector(ready):
    return {"schema": "vizor.offline-linked-tex-worker-finalized.v1", "syntheticOnly": True,
        "namespace": NAMESPACE, "profile": "linked_tex_v1", "ackDeadlineUnixMs": int(time.time() * 1000) + 119_000,
        "bindings": copy.deepcopy(ready["bindings"]), "artifacts": copy.deepcopy(ready["artifacts"]),
        "economics": copy.deepcopy(ready["economics"]),
        "response": {"sha256": "d" * 64, "envelopeSha256": RUNNER["BASE"]["sha256_bytes"](b"public schema vector"),
            "frameCount": 2, "screenshotSha256s": ["e" * 64, "f" * 64]},
        "fundingFinal": {"transactionId": ready["bindings"]["fundingEffectHash"], "bytes": 100, "sha256": "1" * 64},
        "paymentFinal": {"transactionId": ready["bindings"]["paymentEffectHash"], "bytes": 101, "sha256": "2" * 64},
        "verification": {"pixelProvenance": "external-e2e-assertion-not-cryptographic-proof",
            "responseQrReassembled": True, "originalSignaturesVerified": True, "proofsGenerated": True,
            "transactionsExtracted": True, "dependencyMatched": True}}


class LinkedExchangeTests(unittest.TestCase):
    def test_request_binds_the_two_originals_and_fresh_profile(self):
        request, ready = request_vector()
        self.assertEqual(RUNNER["validate_worker_request"](request, ready, NAMESPACE), request["frames"])
        mutations = [
            lambda q, r: q.update(profile="mixed_pool_v1"),
            lambda q, r: q.update(frames=q["frames"][::-1]),
            lambda q, r: q.update(frames=[q["frames"][0], q["frames"][0]]),
            lambda q, r: r["bindings"].pop("paymentRequestId"),
            lambda q, r: r["bindings"].update(paymentRequestId=r["bindings"]["fundingRequestId"]),
            lambda q, r: r["bindings"].update(requestId=RUNNER["manifest"]()["request_ids"]["linked"]),
            lambda q, r: r["artifacts"].update(paymentOriginalSha256="0" * 64),
            lambda q, r: r["artifacts"].update(requestFrameCount=2.0),
            lambda q, r: r["economics"].update(paymentFeeZat=0),
            lambda q, r: r["economics"].update(shieldedChangeZat=False),
            lambda q, r: r.update(responseDeadlineUnixMs=True),
            lambda q, r: r.update(responseDeadlineUnixMs=0),
            lambda q, r: r.update(responseDeadlineUnixMs=int(time.time() * 1000) + 1_000_000),
        ]
        for mutate in mutations:
            q, r = copy.deepcopy(request), copy.deepcopy(ready); mutate(q, r)
            with self.assertRaises(RuntimeError): RUNNER["validate_worker_request"](q, r, NAMESPACE)

    def test_finalization_requires_both_original_ids_complete_proof_and_exact_pixels(self):
        _, ready = request_vector(); final = finalized_vector(ready)
        def validate(value):
            return RUNNER["validate_finalized_receipt"](json.dumps(value).encode(), NAMESPACE, ready,
                b"public schema vector", "d" * 64, ["e" * 64, "f" * 64], 2)
        self.assertEqual(validate(final), final)
        for mutate in [
            lambda r: r.pop("paymentFinal"),
            lambda r: r["paymentFinal"].update(transactionId=r["fundingFinal"]["transactionId"]),
            lambda r: r["fundingFinal"].update(bytes=False),
            lambda r: r["response"].update(screenshotSha256s=["f" * 64, "e" * 64]),
            lambda r: r["response"].update(frameCount=2.0),
            lambda r: r["verification"].update(proofsGenerated=1),
            lambda r: r["verification"].update(dependencyMatched=False),
            lambda r: r.update(ackDeadlineUnixMs=0),
            lambda r: r["artifacts"].update(fundingOriginalSha256="0" * 64),
            lambda r: r["artifacts"].update(requestFrameCount=2.0),
            lambda r: r["economics"].update(shieldedChangeZat=False),
            lambda r: r["economics"].update(recipientZat=float(r["economics"]["recipientZat"])),
        ]:
            changed = copy.deepcopy(final); mutate(changed)
            with self.assertRaises(RuntimeError): validate(changed)
        fields = RUNNER["Run"].transaction_fields(final)
        self.assertEqual(set(fields), {"fundingTransactionId", "paymentTransactionId"})
        self.assertNotIn("transactionId", fields)

    def test_completed_app_review_matches_every_native_field_and_fresh_request_binding(self):
        _, ready = request_vector()
        review = json.loads((RUNNER["FIXTURE"] / "review.json").read_bytes())
        final = {"ok": True, "handle": "9" * 64, "profile": "linked_tex_v1", "review": review,
            "linkedDigest": ready["bindings"]["linkedDigest"], "reviewHash": ready["bindings"]["reviewHash"]}
        result = {"protectedReads": 2, "nativeCreations": 1,
            "captures": [{"handle": final["handle"], "responses": [final], "final": final}]}
        RUNNER["validate_captured_review"](result, ready)
        for key, value in review.items():
            changed = copy.deepcopy(result)
            replacement = value + 1 if type(value) is int else (
                [value[0] ^ 1, *value[1:]] if isinstance(value, list) else value + "-changed")
            changed["captures"][0]["final"]["review"][key] = replacement
            with self.subTest(field=key), self.assertRaises(RuntimeError):
                RUNNER["validate_captured_review"](changed, ready)
        for mutate in [
            lambda r: r.update(protectedReads=1),
            lambda r: r.update(protectedReads=2.0),
            lambda r: r.update(nativeCreations=True),
            lambda r: r["captures"].append(copy.deepcopy(r["captures"][0])),
            lambda r: r["captures"][0].update(handle="8" * 64),
            lambda r: r["captures"][0].update(responses=[]),
            lambda r: r["captures"][0]["final"].update(linkedDigest="7" * 64),
            lambda r: r["captures"][0]["final"].update(profile="mixed_pool_v1"),
            lambda r: r["captures"][0]["final"]["review"].update(shielded_change_zat=False),
        ]:
            changed = copy.deepcopy(result); mutate(changed)
            with self.assertRaises(RuntimeError): RUNNER["validate_captured_review"](changed, ready)
        runner = object.__new__(RUNNER["Run"]); runner.report = {}
        with mock.patch.object(RUNNER["BASE"]["Run"], "finish_signer", return_value=result):
            self.assertEqual(runner.finish_signer(None, None, {}, b"response", "d" * 64, [], ready), result)
        self.assertIs(runner.report["completeNativeReviewVerified"], True)

    def test_capture_manifest_is_profile_specific_and_matches_the_ordered_png_cycle(self):
        pngs = [b"\x89PNG\r\n\x1a\npublic schema one", b"\x89PNG\r\n\x1a\npublic schema two"]
        hashes = [RUNNER["BASE"]["sha256_bytes"](p) for p in pngs]
        value = {"schema": "seal.two-app.linked-tex-response-captures.v1", "syntheticOnly": True,
            "namespace": NAMESPACE, "profile": "linked_tex_v1", "screenshotSha256s": hashes}
        self.assertEqual(RUNNER["validate_capture_manifest"](value, NAMESPACE, pngs), hashes)
        for altered in [pngs[::-1], [pngs[0], pngs[0]], [b"invalid PNG", pngs[1]]]:
            with self.assertRaises(RuntimeError): RUNNER["validate_capture_manifest"](value, NAMESPACE, altered)
        with self.assertRaises(RuntimeError):
            RUNNER["validate_capture_manifest"]({**value, "profile": "mixed_pool_v1"}, NAMESPACE, pngs)

    def test_worker_loader_selects_only_the_linked_compiled_test_and_sidecar(self):
        callback = mock.Mock(return_value={"selected": True})
        with mock.patch.dict(RUNNER["BASE"], {"validate_worker_artifacts": callback}):
            self.assertEqual(RUNNER["load_worker"](Path("receipt.json")), {"selected": True})
        self.assertEqual(callback.call_args.kwargs, {"worker_test": RUNNER["WORKER_TEST"],
            "sidecar_schema": "haze.linked-tex-worker-test-binary.v1", "worker_module": RUNNER["WORKER_MODULE"],
            "regression_name": "offline-regression"})
        runner = object.__new__(RUNNER["Run"])
        self.assertEqual(runner.schema("worker-ack"), "vizor.offline-linked-tex-worker-ack.v1")
        self.assertEqual(runner.profile, "linked_tex_v1")
        self.assertEqual(runner.environment_prefix, "HAZE_LINKED_TEX_APP")

    def test_ios_manifest_preserves_the_product_root_and_has_no_ordinary_fallback(self):
        with tempfile.TemporaryDirectory(prefix="haze-linked-xctestrun-") as temporary:
            source = Path(temporary) / "RunnerAppE2E.xctestrun"
            source.write_bytes(plistlib.dumps({"RunnerAppUITests": {
                "TestBundlePath": "__TESTROOT__/Debug-iphonesimulator/RunnerAppUITests.xctest"},
                "__xctestrun_metadata__": {"FormatVersion": 1}}))
            before = source.read_bytes(); output = RUNNER["write_test_manifest"](source, NAMESPACE)
            self.assertEqual(output.parent, source.parent)
            target = plistlib.loads(output.read_bytes())["RunnerAppUITests"]
            self.assertEqual(target["EnvironmentVariables"], {"SEAL_TWO_APP_NAMESPACE": NAMESPACE,
                "SEAL_SIGNING_PROFILE": "linked_tex_v1"})
            self.assertEqual(source.read_bytes(), before)
            with self.assertRaises(FileExistsError): RUNNER["write_test_manifest"](source, NAMESPACE)

    def test_ios_container_pins_only_after_linked_profile_readiness(self):
        ready = {"schema": "vizor.offline-linked-tex-signer-ready.v1", "syntheticOnly": True,
            "namespace": NAMESPACE, "profile": "linked_tex_v1"}
        store_class = RUNNER["BASE"]["IOSStore"]
        globals_ = store_class.read.__globals__
        for mutation in ({"profile": "mixed_pool_v1"}, {"syntheticOnly": 1}, {"namespace": "f" * 16}):
            store = store_class("owned-simulator", NAMESPACE, ready_validator=RUNNER["validate_signer_ready"])
            with mock.patch.dict(globals_, {"command": mock.Mock(return_value="/owned-data"),
                    "read_regular": mock.Mock(return_value=json.dumps({**ready, **mutation}).encode())}):
                with self.assertRaises(RuntimeError): store.read("signer-ready.json", 4096)
            self.assertIsNone(store.container)
        store = store_class("owned-simulator", NAMESPACE, ready_validator=RUNNER["validate_signer_ready"])
        with mock.patch.dict(globals_, {"command": mock.Mock(return_value="/owned-data"),
                "read_regular": mock.Mock(return_value=json.dumps(ready).encode())}):
            store.read("signer-ready.json", 4096)
        self.assertEqual(store.container, Path("/owned-data"))
        with mock.patch.dict(globals_, {"command": mock.Mock(return_value="/replacement-data")}):
            with self.assertRaises(RuntimeError): store.read("native-response.cbor", 1536)


if __name__ == "__main__": unittest.main()
