"""Immutable descriptors for the four-case native Immediate iOS app lane.

The descriptors are test assertions only. Native admission remains authoritative
for every request, review, response, and signature set exercised by the lane.
"""
from __future__ import annotations

from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import re
import stat


ROOT = Path(__file__).resolve().parents[1]
CORPUS_ROOT = ROOT / "fixtures/native-immediate-producer"
INDEX_SHA256 = "2677befce68613428646d6a9c74778da7a30e9f8a35b40e273bfd84c37c0fd0c"
CASES_SHA256 = "42d19b6a5efc75ddc6033b944021c6728ac41fe1e29d34e3766b678b9f502057"
PRODUCER_COMMIT = "cee14604d3e6ef7855f44a277ce63f9303a1183e"
CASES = {
    "mainnet": ("main-immediate-3", "main-immediate-17"),
    "testnet": ("test-immediate-3", "test-immediate-17"),
}
CASE_IDS = (*CASES["mainnet"], *CASES["testnet"])
SOURCE_FILES = ("original.pczt", "request.cbor", "response.cbor", "review.json", "transaction.bin")
CASE_RECORD_FILES = ("original.pczt", "request.cbor", "response.cbor", "transaction.bin")
REVIEW_KEYS = {
    "account_commitment", "action_counts", "consensus_branch_id", "conventional_fee_zat",
    "effect_hash", "expiry_height", "external_debit_zat", "external_payment_zat",
    "fee_overpay_zat", "fee_zat", "fee_above_standard", "inputs", "network", "outputs", "pool_balances",
    "request_digest", "request_id", "required_signatures", "resource_usage", "review_hash",
    "schema_version", "scope", "shielded_sighash", "transaction_version",
}


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def read_file(path: Path, maximum: int = 192 * 1024) -> bytes:
    descriptor = os.open(path, os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW)
    try:
        before = os.fstat(descriptor)
        if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 or not 0 < before.st_size <= maximum:
            raise RuntimeError(f"Unsafe or unbounded Immediate artifact: {path}")
        with os.fdopen(descriptor, "rb", closefd=False) as stream:
            data = stream.read(maximum + 1)
        after = os.fstat(descriptor)
    finally:
        os.close(descriptor)
    if len(data) != before.st_size or len(data) > maximum or \
            (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns) != \
            (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns):
        raise RuntimeError(f"Immediate artifact changed during collection: {path}")
    return data


def decode_json(data: bytes):
    def unique(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise RuntimeError("Duplicate JSON field in Immediate descriptor")
            result[key] = value
        return result
    return json.loads(data, object_pairs_hook=unique,
                      parse_constant=lambda _: (_ for _ in ()).throw(RuntimeError("Non-finite JSON number")))


def same_json(left, right) -> bool:
    if type(left) is not type(right):
        return False
    if isinstance(left, dict):
        return set(left) == set(right) and all(same_json(left[key], right[key]) for key in left)
    if isinstance(left, list):
        return len(left) == len(right) and all(same_json(a, b) for a, b in zip(left, right))
    return left == right


def commitment(data: bytes) -> dict:
    return {"bytes": len(data), "sha256": digest(data)}


@dataclass(frozen=True)
class ImmediateCase:
    identifier: str
    network: str
    directory: Path
    record: dict

    @property
    def input_count(self) -> int:
        return self.record["input_count"]

    @property
    def fee_zat(self) -> int:
        return self.record["fee_zat"]

    @property
    def migrated_zat(self) -> int:
        return self.record["migrated_zat"]

    def file_record(self, name: str) -> dict:
        return next(item for item in self.record["files"] if item["path"] == name)

    def verify_review(self, value: object) -> dict:
        if not isinstance(value, dict) or set(value) != REVIEW_KEYS or \
                type(value.get("fee_above_standard")) is not bool or \
                value.get("schema_version") != 2 or value.get("network") != self.network or \
                value.get("scope") != {"kind": "single"} or value.get("transaction_version") != 6:
            raise RuntimeError("Immediate review has another schema, network, scope, or transaction version")
        if value.get("external_payment_zat") != 0 or value.get("external_debit_zat") != self.fee_zat or \
                value.get("fee_zat") != self.fee_zat:
            raise RuntimeError("Immediate review does not expose a fee-only external debit")
        bindings = ("request_id", "request_digest", "account_commitment", "effect_hash",
                    "review_hash", "shielded_sighash")
        if any(not isinstance(value.get(field), str) or re.fullmatch(r"[0-9a-f]{64}", value[field]) is None
               for field in bindings) or value["effect_hash"] != self.record["txid"] or \
                value["shielded_sighash"] != self.record["txid"]:
            raise RuntimeError("Immediate review bindings changed")
        outputs = value.get("outputs")
        if not isinstance(outputs, list) or len(outputs) != 1 or set(outputs[0]) != {
                "action_index", "address", "address_kind", "amount_zat", "memo_hex", "memo_kind",
                "pool", "receiver_hex", "receiver_kind", "role"}:
            raise RuntimeError("Immediate review output schema changed")
        output = outputs[0]
        if output["amount_zat"] != self.migrated_zat or output["pool"] != "ironwood" or \
                output["role"] != "owned_internal" or output["memo_kind"] != "empty" or \
                not isinstance(output["address"], str) or not output["address"]:
            raise RuntimeError("Immediate review owned Ironwood target changed")
        inputs = value.get("inputs")
        required = [item for item in inputs if isinstance(item, dict) and item.get("authorization") == "required"] \
            if isinstance(inputs, list) else []
        dummy = [item for item in inputs if isinstance(item, dict) and item.get("authorization") == "preauthorized_dummy"] \
            if isinstance(inputs, list) else []
        if len(required) != self.input_count or any(item.get("pool") != "orchard" or item.get("value_zat") != 100_000
                                                    for item in required) or \
                len(dummy) != 1 or dummy[0].get("pool") != "ironwood" or dummy[0].get("value_zat") != 0:
            raise RuntimeError("Immediate review input set changed")
        signatures = value.get("required_signatures")
        expected_signatures = [{"action_index": index, "pool": "orchard"} for index in range(self.input_count)]
        if not same_json(signatures, expected_signatures):
            raise RuntimeError("Immediate review signature set changed")
        return value


def load_corpus(root: Path = CORPUS_ROOT) -> tuple[tuple[ImmediateCase, ...], dict[str, str]]:
    if root.is_symlink() or not root.is_dir() or {path.name for path in root.iterdir()} != {
            "INDEX.json", "README.md", "cases.json", *CASE_IDS}:
        raise RuntimeError("Immediate corpus root inventory changed")
    index_bytes = read_file(root / "INDEX.json", 16 * 1024)
    cases_bytes = read_file(root / "cases.json", 16 * 1024)
    if digest(index_bytes) != INDEX_SHA256 or digest(cases_bytes) != CASES_SHA256:
        raise RuntimeError("Immediate corpus immutable index changed")
    index = decode_json(index_bytes)
    cases_value = decode_json(cases_bytes)
    if index.get("source_commit") != PRODUCER_COMMIT or index.get("working_tree_clean") is not True or \
            index.get("files", [])[0] != {"path": "cases.json", **commitment(cases_bytes)} or \
            set(cases_value) != {"cases", "networks", "proofs", "source"}:
        raise RuntimeError("Immediate corpus provenance changed")
    records = cases_value["cases"]
    if not isinstance(records, list) or [record.get("case") for record in records] != list(CASE_IDS):
        raise RuntimeError("Immediate corpus cases changed or reordered")
    indexed = {item["path"]: item for item in index["files"]}
    hashes = {"INDEX.json": INDEX_SHA256, "cases.json": CASES_SHA256,
              "README.md": digest(read_file(root / "README.md", 16 * 1024))}
    result = []
    for record in records:
        identifier = record["case"]
        network = "mainnet" if identifier.startswith("main-") else "testnet"
        expected_count = 3 if identifier.endswith("-3") else 17
        if identifier not in CASES[network] or record.get("input_count") != expected_count or \
                record.get("fee_zat") != (20_000 if expected_count == 3 else 90_000) or \
                record.get("migrated_zat") != (280_000 if expected_count == 3 else 1_610_000):
            raise RuntimeError("Immediate case facts changed")
        directory = root / identifier
        if directory.is_symlink() or not directory.is_dir() or \
                {path.name for path in directory.iterdir()} != set(SOURCE_FILES):
            raise RuntimeError("Immediate case inventory changed")
        if not isinstance(record.get("files"), list) or \
                {item.get("path") for item in record["files"]} != set(CASE_RECORD_FILES):
            raise RuntimeError("Immediate case file records changed")
        records_by_name = {item["path"]: item for item in record["files"]}
        for name in SOURCE_FILES:
            data = read_file(directory / name)
            expected = {"path": name, **commitment(data)}
            if (name in records_by_name and records_by_name[name] != expected) or \
                    indexed.get(f"{identifier}/{name}") != {
                    "path": f"{identifier}/{name}", **commitment(data)}:
                raise RuntimeError("Immediate indexed artifact changed")
            hashes[f"{identifier}/{name}"] = digest(data)
        result.append(ImmediateCase(identifier, network, directory, record))
    return tuple(result), hashes


def select_cases(network: str, root: Path = CORPUS_ROOT) -> tuple[ImmediateCase, ...]:
    if network not in CASES:
        raise RuntimeError("An explicit mainnet or testnet Immediate build is required")
    cases, _ = load_corpus(root)
    selected = tuple(case for case in cases if case.network == network)
    if tuple(case.identifier for case in selected) != CASES[network]:
        raise RuntimeError("Immediate corpus selection changed")
    return selected


def decode_frames(data: bytes, message: str, frame_count: int, ur_type: str) -> list[str]:
    value = decode_json(data)
    if not isinstance(value, dict) or set(value) != {
            "synthetic", "message", "maxFragmentDataBytes", "cadenceMs", "quietZoneModules", "moduleScale", "frames"} or \
            value.get("synthetic") is not True or value.get("message") != message or \
            [value.get(key) for key in ("maxFragmentDataBytes", "cadenceMs", "quietZoneModules", "moduleScale")] != \
            ([200, 200, 4, 4] if message == "ImmediateSigningRequest" else
             [256, 250, 4, 4] if message == "ImmediateAccountExport" else [400, 250, 4, 4]):
        raise RuntimeError("Immediate QR framing contract changed")
    frames = value.get("frames")
    if not isinstance(frames, list) or len(frames) != frame_count or len(set(frames)) != frame_count or \
            any(not isinstance(frame, str) or not frame.startswith(f"ur:{ur_type}/") or len(frame.encode()) > 4096
                for frame in frames):
        raise RuntimeError("Immediate QR frames changed or are unbounded")
    return frames


def verify_generated_request(case: ImmediateCase, directory: Path) -> tuple[dict, bytes]:
    expected_names = {"manifest.json", "source-index.json", "cases.json", "account-export.cbor",
                      "request.cbor", "expected-review.json", "account-qr", "request-qr"}
    if directory.is_symlink() or not directory.is_dir() or {path.name for path in directory.iterdir()} != expected_names:
        raise RuntimeError("Generated Immediate request inventory changed")
    index = read_file(directory / "source-index.json", 16 * 1024)
    cases = read_file(directory / "cases.json", 16 * 1024)
    account = read_file(directory / "account-export.cbor", 1024)
    request = read_file(directory / "request.cbor")
    review_bytes = read_file(directory / "expected-review.json", 128 * 1024)
    metadata_bytes = read_file(directory / "manifest.json", 16 * 1024)
    if digest(index) != INDEX_SHA256 or digest(cases) != CASES_SHA256 or \
            commitment(request) != {key: case.file_record("request.cbor")[key] for key in ("bytes", "sha256")}:
        raise RuntimeError("Generated Immediate request differs from its immutable source")
    review = case.verify_review(decode_json(review_bytes))
    metadata = decode_json(metadata_bytes)
    transport = metadata.get("request_transport") if isinstance(metadata, dict) else None
    if metadata.get("schema") != "vizor.native-immediate-ui-fixture.v1" or \
            metadata.get("synthetic_only") is not True or metadata.get("case") != case.identifier or \
            metadata.get("network") != case.network or metadata.get("source") != {
                "producer_commit": PRODUCER_COMMIT, "corpus_index_sha256": INDEX_SHA256} or \
            metadata.get("account_export") != commitment(account) or \
            not isinstance(metadata.get("account_ur_type"), str) or \
            not isinstance(metadata.get("request_ur_type"), str) or \
            not isinstance(metadata.get("expected_response_ur_type"), str) or \
            metadata.get("request") != commitment(request) or \
            metadata.get("expected_review") != commitment(review_bytes) or metadata.get("source_index") != commitment(index) or \
            metadata.get("cases") != commitment(cases) or metadata.get("target_amount_zat") != case.migrated_zat or \
            metadata.get("external_payment_zat") != 0 or metadata.get("external_debit_zat") != case.fee_zat or \
            metadata.get("fee_zat") != case.fee_zat or metadata.get("owned_internal_address") != review["outputs"][0]["address"] or \
            metadata.get("input_count") != case.input_count or metadata.get("required_signature_count") != case.input_count or \
            transport != {"fragment_data_bytes": 200, "primary_frame_interval_ms": 200,
                          "primary_frame_count": 22 if case.input_count == 3 else 104,
                          "scope": "companion_primary_cycle_configuration", "camera_measurement": False}:
        raise RuntimeError("Generated Immediate request metadata changed")
    namespace = metadata["account_ur_type"].removesuffix("-account")
    if (not 2 <= len(namespace) <= 8
            or metadata["request_ur_type"] != f"{namespace}-sign-request"
            or metadata["expected_response_ur_type"] != f"{namespace}-sign-response"):
        raise RuntimeError("Generated Immediate UR family identity changed")
    decode_frames(read_file(directory / "account-qr/frames.json", 96 * 1024),
                  "ImmediateAccountExport", 1, metadata["account_ur_type"])
    decode_frames(read_file(directory / "request-qr/frames.json", 96 * 1024),
                  "ImmediateSigningRequest", 22 if case.input_count == 3 else 104,
                  metadata["request_ur_type"])
    return review, metadata_bytes


def lane_descriptor(network: str, reviews: dict[str, dict], manifests: dict[str, bytes]) -> bytes:
    cases = select_cases(network)
    if set(reviews) != {case.identifier for case in cases} or set(manifests) != set(reviews):
        raise RuntimeError("Immediate UI descriptor cases are incomplete")
    value = {"schema": "vault.ios-native-immediate-ui.v1", "network": network,
             "indexSha256": INDEX_SHA256,
             "cases": [{"profile": case.identifier, "network": network,
                        "manifestSha256": digest(manifests[case.identifier]),
                        "review": case.verify_review(reviews[case.identifier])} for case in cases]}
    data = json.dumps(value, ensure_ascii=False, allow_nan=False, sort_keys=True,
                      separators=(",", ":")).encode()
    if not 0 < len(data) <= 96 * 1024:
        raise RuntimeError("Immediate UI descriptor exceeds the bounded test input")
    return data
