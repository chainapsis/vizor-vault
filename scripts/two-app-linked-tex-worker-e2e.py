#!/usr/bin/env python3
"""Run the public linked-TEX signer app against its exact native companion worker."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import plistlib
import re
import runpy
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
BASE = runpy.run_path(str(ROOT / "scripts/two-app-mixed-pool-worker-e2e.py"))
PROFILE = "linked_tex_v1"
FIXTURE = ROOT / "crates/haze-mobile/test-fixtures/linked-tex-native-vault"
WORKER_MODULE = "wallet::sync::offline_app_fixture::linked_tex::"
WORKER_TEST = WORKER_MODULE + "run_public_linked_tex_file_exchange_worker"
SIDECAR_SCHEMA = "haze.linked-tex-worker-test-binary.v1"


def source_identity():
    result = BASE["source_identity"]()
    for name in ("scripts/two-app-linked-tex-worker-e2e.py", "scripts/test-two-app-linked-tex-worker-e2e.py"):
        result[name] = BASE["SHARED"]["digest"](ROOT / name)
    return dict(sorted(result.items()))


def load_worker(path):
    return BASE["validate_worker_artifacts"](path, worker_test=WORKER_TEST,
        sidecar_schema=SIDECAR_SCHEMA, worker_module=WORKER_MODULE, regression_name="offline-regression")


def is_hash(value):
    return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{64}", value) is not None


def fresh_deadline(value):
    if type(value) is not int or not 0 < value - int(time.time() * 1000) <= 121_000:
        raise RuntimeError("Worker control deadline is stale or outside its bounded phase")


def manifest():
    return BASE["json_object"](BASE["read_regular"](FIXTURE / "manifest.json", 96 * 1024))


def validate_signer_ready(value, namespace):
    if value != {"schema": "vizor.offline-linked-tex-signer-ready.v1", "syntheticOnly": True,
                 "namespace": namespace, "profile": PROFILE} or value["syntheticOnly"] is not True:
        raise RuntimeError("Signer readiness did not select the linked-TEX profile")


def same_json(left, right):
    return json.dumps(left, sort_keys=True, separators=(",", ":"), allow_nan=False) == \
        json.dumps(right, sort_keys=True, separators=(",", ":"), allow_nan=False)


def validate_captured_review(result, ready):
    if type(result.get("protectedReads")) is not int or result["protectedReads"] != 2 \
            or type(result.get("nativeCreations")) is not int or result["nativeCreations"] != 1:
        raise RuntimeError("Linked-TEX app did not retain separate review and approval reads")
    captures = result.get("captures")
    if not isinstance(captures, list) or len(captures) != 1 or not isinstance(captures[0], dict) \
            or set(captures[0]) != {"handle", "responses", "final"}:
        raise RuntimeError("Linked-TEX app did not capture exactly one complete native review")
    capture = captures[0]; final = capture["final"]; responses = capture["responses"]
    if not is_hash(capture["handle"]) or not isinstance(final, dict) or set(final) != {
        "ok", "handle", "profile", "review", "linkedDigest", "reviewHash",
    } or final["ok"] is not True or final["handle"] != capture["handle"] or final["profile"] != PROFILE \
            or final["linkedDigest"] != ready["bindings"]["linkedDigest"] \
            or final["reviewHash"] != ready["bindings"]["reviewHash"] \
            or not isinstance(responses, list) or not 1 <= len(responses) <= 128 \
            or not same_json(responses[-1], final):
        raise RuntimeError("Linked-TEX app review changed its exact native owner or request binding")
    review_raw = BASE["read_regular"](FIXTURE / "review.json", 16 * 1024)
    if BASE["sha256_bytes"](review_raw) != ready["artifacts"]["reviewSha256"] \
            or not same_json(final["review"], BASE["json_object"](review_raw)):
        raise RuntimeError("Linked-TEX app review differs from the complete immutable transaction pair")


def validate_capture_manifest(value, namespace, pngs):
    if not isinstance(value, dict) or set(value) != {
        "schema", "syntheticOnly", "namespace", "profile", "screenshotSha256s",
    } or value["schema"] != "seal.two-app.linked-tex-response-captures.v1" \
            or value["syntheticOnly"] is not True or value["namespace"] != namespace \
            or value["profile"] != PROFILE:
        raise RuntimeError("Wrong linked-TEX capture manifest profile or fields")
    hashes = [BASE["sha256_bytes"](png) for png in pngs]
    if value["screenshotSha256s"] != hashes or not 1 <= len(hashes) <= 6 \
            or len(set(hashes)) != len(hashes) \
            or any(not png.startswith(b"\x89PNG\r\n\x1a\n") or not 1 <= len(png) <= 8 * 1024 * 1024 for png in pngs):
        raise RuntimeError("Linked-TEX capture manifest changed the exact ordered pixels")
    return hashes


def validate_worker_request(request, ready, namespace):
    if not isinstance(request, dict) or set(request) != {"schema", "syntheticOnly", "namespace", "profile", "frames"} \
            or request["schema"] != "vizor.offline-linked-tex-request.v1" \
            or request["syntheticOnly"] is not True or request["namespace"] != namespace or request["profile"] != PROFILE:
        raise RuntimeError("Wrong linked-TEX worker request")
    if not isinstance(ready, dict) or set(ready) != {
        "schema", "syntheticOnly", "namespace", "profile", "responseDeadlineUnixMs", "accountUuid",
        "bindings", "artifacts", "economics",
    } or ready["schema"] != "vizor.offline-linked-tex-worker-ready.v1" \
            or ready["syntheticOnly"] is not True or ready["namespace"] != namespace or ready["profile"] != PROFILE:
        raise RuntimeError("Wrong linked-TEX worker readiness")
    fresh_deadline(ready["responseDeadlineUnixMs"])
    if not isinstance(ready["accountUuid"], str) or re.fullmatch(
        r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", ready["accountUuid"]
    ) is None:
        raise RuntimeError("Worker did not identify its imported native account")
    frames = request["frames"]
    if not isinstance(frames, list) or not 1 <= len(frames) <= 128 \
            or any(not isinstance(frame, str) or not 1 <= len(frame) <= 4096 for frame in frames) \
            or len(set(frames)) != len(frames):
        raise RuntimeError("Linked-TEX request frames are not bounded and unique")
    for index, frame in enumerate(frames, start=1):
        match = BASE["UR_MULTI"].fullmatch(frame)
        if len(frames) == 1:
            if BASE["UR_SINGLE"].fullmatch(frame) is None: raise RuntimeError("Wrong single request UR")
        elif match is None or (int(match[1]), int(match[2])) != (index, len(frames)):
            raise RuntimeError("Linked-TEX request frames changed their ordered primary cycle")
    source = manifest()
    binding = ready["bindings"]
    keys = {"accountCommitment", "texContextCommitment", "requestId", "fundingRequestId", "paymentRequestId",
            "linkedDigest", "reviewHash", "fundingEffectHash", "paymentEffectHash"}
    if not isinstance(binding, dict) or set(binding) != keys or not all(is_hash(v) for v in binding.values()):
        raise RuntimeError("Linked-TEX worker bindings are incomplete")
    for key, original in (("accountCommitment", "account_commitment"), ("texContextCommitment", "tex_context_commitment"),
                          ("reviewHash", "review_hash"), ("fundingEffectHash", "funding_effect_hash"),
                          ("paymentEffectHash", "payment_effect_hash")):
        if binding[key] != source["bindings"][original]: raise RuntimeError("Worker changed a public original binding")
    ids = [binding[key] for key in ("requestId", "fundingRequestId", "paymentRequestId")]
    if len(set(ids)) != 3 or any(value in source["request_ids"].values() for value in ids) \
            or binding["linkedDigest"] == source["bindings"]["linked_digest"]:
        raise RuntimeError("Worker did not create distinct fresh request identities")
    artifacts = ready["artifacts"]
    mapping = {"accountExportSha256": "account-export.cbor", "texExtensionSha256": "tex-account-extension.cbor",
               "fundingOriginalSha256": "funding-base.pczt", "paymentOriginalSha256": "payment-base.pczt",
               "reviewSha256": "review.json"}
    if not isinstance(artifacts, dict) or set(artifacts) != set(mapping) | {"requestSha256", "requestFrameCount"} \
            or not is_hash(artifacts["requestSha256"]) or type(artifacts["requestFrameCount"]) is not int \
            or artifacts["requestFrameCount"] != len(frames):
        raise RuntimeError("Worker artifacts do not bind the fresh request")
    for key, name in mapping.items():
        if artifacts[key] != source["artifacts"][name]["sha256"]:
            raise RuntimeError("Worker changed either original PCZT or account context")
    review = BASE["json_object"](BASE["read_regular"](FIXTURE / "review.json", 16 * 1024))
    economics = {"fundingInputZat": review["funding_input_zat"], "shieldedChangeZat": review["shielded_change_zat"],
        "ephemeralValueZat": review["ephemeral_value_zat"], "fundingFeeZat": review["funding_fee_zat"],
        "recipientZat": review["recipient_value_zat"], "paymentFeeZat": review["payment_fee_zat"],
        "totalDebitZat": review["total_debit_zat"], "expiryHeight": review["expiry_height"]}
    if ready["economics"] != economics or any(type(v) is not int for v in ready["economics"].values()):
        raise RuntimeError("Worker economics differ from the immutable public linked review")
    return frames


def validate_finalized_receipt(raw, namespace, ready, response_raw, response_hash, screenshot_hashes, frame_count):
    value = BASE["json_object"](raw, keys={"schema", "syntheticOnly", "namespace", "profile", "ackDeadlineUnixMs",
        "bindings", "artifacts", "economics", "response", "fundingFinal", "paymentFinal", "verification"})
    if value["schema"] != "vizor.offline-linked-tex-worker-finalized.v1" or value["syntheticOnly"] is not True \
            or value["namespace"] != namespace or value["profile"] != PROFILE \
            or not same_json(value["bindings"], ready["bindings"]) \
            or not same_json(value["artifacts"], ready["artifacts"]) \
            or not same_json(value["economics"], ready["economics"]):
        raise RuntimeError("Linked-TEX finalization changed its admitted request or originals")
    fresh_deadline(value["ackDeadlineUnixMs"])
    if value["response"] != {"sha256": response_hash, "envelopeSha256": BASE["sha256_bytes"](response_raw),
        "frameCount": frame_count, "screenshotSha256s": screenshot_hashes} \
            or type(value["response"]["frameCount"]) is not int:
        raise RuntimeError("Linked-TEX finalization changed the exact captured response")
    for field, binding in (("fundingFinal", "fundingEffectHash"), ("paymentFinal", "paymentEffectHash")):
        final = value[field]
        if not isinstance(final, dict) or set(final) != {"transactionId", "bytes", "sha256"} \
                or final["transactionId"] != ready["bindings"][binding] or not is_hash(final["sha256"]) \
                or type(final["bytes"]) is not int or not 1 <= final["bytes"] <= 64 * 1024:
            raise RuntimeError("Linked-TEX finalization omitted or replaced either transaction")
    if value["verification"] != {"pixelProvenance": "external-e2e-assertion-not-cryptographic-proof",
        "responseQrReassembled": True, "originalSignaturesVerified": True, "proofsGenerated": True,
        "transactionsExtracted": True, "dependencyMatched": True} \
            or any(type(v) is not bool for k, v in value["verification"].items() if k != "pixelProvenance"):
        raise RuntimeError("Linked-TEX finalization did not verify the complete dependent pair")
    return value


def write_test_manifest(base, namespace):
    value = plistlib.loads(base.read_bytes())
    if set(value) - {"__xctestrun_metadata__"} != {"RunnerAppUITests"}: raise RuntimeError("Unexpected native test target")
    env = value["RunnerAppUITests"].setdefault("EnvironmentVariables", {})
    env["SEAL_TWO_APP_NAMESPACE"] = namespace; env["SEAL_SIGNING_PROFILE"] = PROFILE
    path = base.with_name(f"LinkedTexTwoApp-{namespace}.xctestrun")
    with path.open("xb") as stream: plistlib.dump(value, stream)
    return path


class Run(BASE["Run"]):
    profile = PROFILE
    schema_stem = "linked-tex"
    environment_prefix = "HAZE_LINKED_TEX_APP"
    worker_test = WORKER_TEST
    source_identity = staticmethod(source_identity)
    validate_worker_artifacts = staticmethod(load_worker)
    validate_signer_ready = staticmethod(validate_signer_ready)
    validate_capture_manifest = staticmethod(validate_capture_manifest)
    validate_worker_request = staticmethod(validate_worker_request)
    validate_finalized_receipt = staticmethod(validate_finalized_receipt)
    write_two_app_test_manifest = staticmethod(write_test_manifest)

    def finish_signer(self, store, signer, platform_meta, native_response, response_hash,
                      screenshot_hashes, worker_ready):
        result = super().finish_signer(store, signer, platform_meta, native_response, response_hash,
                                      screenshot_hashes, worker_ready)
        validate_captured_review(result, worker_ready)
        self.report["completeNativeReviewVerified"] = True
        return result

    @staticmethod
    def transaction_fields(finalized):
        return {"fundingTransactionId": finalized["fundingFinal"]["transactionId"],
                "paymentTransactionId": finalized["paymentFinal"]["transactionId"]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--platform", choices=("android", "ios"), required=True)
    parser.add_argument("--resources", type=Path, default=ROOT / "artifacts/platform-test-resources.json")
    parser.add_argument("--resource-owner", default=BASE["OWNER"])
    parser.add_argument("--worker-runtime-receipt", type=Path, required=True)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args(); runner = None
    try:
        runner = Run(args); runner.run()
        print(f"Linked-TEX worker app exchange passed: {runner.output / 'receipt.json'}")
    except (OSError, RuntimeError, ValueError, KeyError, subprocess.SubprocessError) as error:
        if runner is not None:
            runner.report.update({"status": "failed", "error": str(error)}); runner.write_report()
        print(f"Linked-TEX worker app exchange failed: {error}", file=sys.stderr); sys.exit(1)
    finally:
        if runner is not None: runner.close()


if __name__ == "__main__": main()
