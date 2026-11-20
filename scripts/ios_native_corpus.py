"""Bounded, immutable fixture descriptors for the excluded iOS corpus lane.

These are test assertions, never signing authority. The native SDK independently
validates requests, ownership, reviews and each current response on its original.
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
CORPUS_ROOT = ROOT / "fixtures/native-producer-roundtrip"
INDEX_SHA256 = "4d985fc2cab873df7db5c55f3a274bff32a3262a636f436996d24d9548654c39"
README_SHA256 = "ed0c80df62369d7e39af83f842b213a381eef468290f750c80a8bb4f0f2b1a3f"
PRODUCER_COMMIT = "cee14604d3e6ef7855f44a277ce63f9303a1183e"
CASES = {
    "testnet": ("testnet-ordinary", "testnet-self-payment", "testnet-maximum-no-change"),
    "mainnet": ("mainnet-ordinary", "mainnet-self-payment", "mainnet-maximum-no-change"),
}
CASE_IDS = (*CASES["testnet"], *CASES["mainnet"])
FILES = {
    "account": "account-export.cbor", "compact": "compact.pczt", "original": "original.pczt",
    "proven": "signed-proven.pczt", "proven_original": "proven-original.pczt",
    "request": "request.cbor", "response": "response.cbor", "signed": "signed.pczt",
    "transaction": "final.tx",
}
REVIEW_KEYS = {
    "account_commitment", "action_counts", "consensus_branch_id", "conventional_fee_zat",
    "effect_hash", "expiry_height", "external_debit_zat", "external_payment_zat",
    "fee_overpay_zat", "fee_zat", "fee_above_standard", "inputs", "network", "outputs", "pool_balances",
    "request_digest", "request_id", "required_signatures", "resource_usage", "review_hash",
    "schema_version", "scope", "shielded_sighash", "transaction_version",
}
POOLS = {"Transparent": "transparent", "Sapling": "sapling", "Orchard": "orchard", "Ironwood": "ironwood"}
ROLES = {"ExternalPayment": "external_payment", "OwnedExternalPayment": "owned_external_payment",
         "OwnedInternal": "owned_internal"}
AUTHORIZATIONS = {"Required": "required", "PreauthorizedDummy": "preauthorized_dummy"}


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def read_file(path: Path, maximum: int = 192 * 1024) -> bytes:
    descriptor = os.open(path, os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW)
    try:
        before = os.fstat(descriptor)
        if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 or not 0 < before.st_size <= maximum:
            raise RuntimeError(f"Unsafe or unbounded corpus artifact: {path}")
        with os.fdopen(descriptor, "rb", closefd=False) as stream:
            data = stream.read(maximum + 1)
        after = os.fstat(descriptor)
    finally:
        os.close(descriptor)
    if len(data) != before.st_size or len(data) > maximum or \
            (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns) != \
            (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns):
        raise RuntimeError(f"Corpus artifact changed during collection: {path}")
    return data


def decode_json(data: bytes):
    def unique(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise RuntimeError("Duplicate JSON field in corpus descriptor")
            result[key] = value
        return result
    def nonfinite(_):
        raise RuntimeError("Non-finite JSON number in corpus descriptor")
    return json.loads(data, object_pairs_hook=unique, parse_constant=nonfinite)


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
class CorpusCase:
    identifier: str
    network: str
    directory: Path
    manifest_bytes: bytes

    @property
    def manifest(self) -> dict:
        return decode_json(self.manifest_bytes)

    @property
    def manifest_sha256(self) -> str:
        return digest(self.manifest_bytes)

    def file_record(self, field: str) -> dict:
        return self.manifest["files"][field]

    def verify_review(self, value: object) -> dict:
        if not isinstance(value, dict) or set(value) != REVIEW_KEYS or \
                type(value.get("fee_above_standard")) is not bool or \
                value.get("network") != self.network or type(value.get("schema_version")) is not int or \
                value["schema_version"] != 2 or value.get("scope") != {"kind": "single"} or \
                value.get("account_commitment") != self.manifest["base_account_commitment"]:
            raise RuntimeError("Corpus expected review has another schema, network, scope or account")
        source = self.manifest["review"]
        for field in ("transaction_version", "consensus_branch_id", "expiry_height", "fee_zat",
                      "conventional_fee_zat", "fee_overpay_zat", "external_payment_zat",
                      "external_debit_zat", "effect_hash", "review_hash", "shielded_sighash"):
            if type(value.get(field)) is not type(source[field]) or value[field] != source[field]:
                raise RuntimeError(f"Corpus expected review changed {field}")
        for field in ("request_id", "request_digest", "account_commitment", "effect_hash",
                      "review_hash", "shielded_sighash"):
            if not isinstance(value[field], str) or re.fullmatch(r"[0-9a-f]{64}", value[field]) is None:
                raise RuntimeError("Corpus expected review has an invalid binding")
        outputs = value["outputs"]
        output_keys = {"action_index", "address", "address_kind", "amount_zat", "memo_hex",
                       "memo_kind", "pool", "receiver_hex", "receiver_kind", "role"}
        if not isinstance(outputs, list) or any(not isinstance(item, dict) or set(item) != output_keys for item in outputs):
            raise RuntimeError("Corpus expected review changed output schema")
        projection = [{key: item[key] for key in ("address", "amount_zat", "pool", "role")} for item in outputs]
        expected = [{"address": item["address"], "amount_zat": item["amount_zat"],
                     "pool": POOLS[item["pool"]], "role": ROLES[item["role"]]} for item in source["outputs"]]
        if not same_json(projection, expected):
            raise RuntimeError("Corpus expected review changed ordered output facts")
        for field in ("inputs", "pool_balances", "required_signatures"):
            expected = [{**item, "pool": POOLS[item["pool"]]} for item in source[field]]
            if field == "inputs":
                expected = [{**item, "authorization": AUTHORIZATIONS[item["authorization"]]} for item in expected]
            if not same_json(value[field], expected):
                raise RuntimeError(f"Corpus expected review changed {field}")
        counts = [{"pool": POOLS[item["pool"]], "actions": item["logical_actions"]} for item in source["action_counts"]]
        if not same_json(value["action_counts"], counts):
            raise RuntimeError("Corpus expected review changed action counts")
        usage = value["resource_usage"]
        if not isinstance(usage, dict) or set(usage) != {
                "signer_pczt_bytes", "total_actions", "required_signatures", "review_cbor_bytes"} or \
                any(type(number) is not int for number in usage.values()) or \
                usage["signer_pczt_bytes"] != self.file_record("compact")["bytes"] or \
                usage["total_actions"] != sum(item["actions"] for item in counts) or \
                usage["required_signatures"] != len(source["required_signatures"]) or \
                not 0 < usage["review_cbor_bytes"] <= 64 * 1024:
            raise RuntimeError("Corpus expected review changed resource usage")
        return value


def load_corpus(root: Path = CORPUS_ROOT) -> tuple[tuple[CorpusCase, ...], dict[str, str]]:
    if root.is_symlink() or not root.is_dir() or {p.name for p in root.iterdir()} != \
            {"INDEX.json", "README.md", *CASE_IDS}:
        raise RuntimeError("Native corpus root inventory changed")
    index_bytes = read_file(root / "INDEX.json", 32 * 1024)
    readme_bytes = read_file(root / "README.md", 16 * 1024)
    if digest(index_bytes) != INDEX_SHA256 or digest(readme_bytes) != README_SHA256:
        raise RuntimeError("Native corpus INDEX or README digest changed")
    index = decode_json(index_bytes)
    if index["schema"] != "vizor.native-vault-roundtrip.index.v1" or index["proof_mode"] is not True or \
            index["source"]["commit"] != PRODUCER_COMMIT or index["source"]["working_tree_clean"] is not True or \
            tuple(row["fixture"] for row in index["fixtures"]) != CASE_IDS:
        raise RuntimeError("Native corpus indexed identity changed")
    hashes = {"INDEX.json": INDEX_SHA256, "README.md": README_SHA256}
    cases = []
    for row in index["fixtures"]:
        identifier, network = row["fixture"], row["network"]
        if network not in CASES or identifier not in CASES[network]:
            raise RuntimeError("Native corpus case was relabeled to another network")
        directory = root / identifier
        if directory.is_symlink() or not directory.is_dir() or \
                {p.name for p in directory.iterdir()} != {"manifest.json", *FILES.values()}:
            raise RuntimeError("Native corpus case inventory changed")
        record = row["manifest"]
        data = read_file(directory / "manifest.json", 16 * 1024)
        if record != {"path": "manifest.json", **commitment(data)}:
            raise RuntimeError("Native corpus manifest commitment changed")
        manifest = decode_json(data)
        if manifest["fixture"] != identifier or manifest["network"] != network or \
                manifest["schema"] != "vizor.native-vault-roundtrip.fixture.v1" or \
                manifest["native_network"] != {"mainnet": "Main", "testnet": "Test"}[network] or \
                manifest["synthetic_only"] is not True or type(manifest["account_index"]) is not int or \
                manifest["account_index"] != 0 or manifest["source"] != index["source"] or \
                manifest["public_entropy_hex"] != "00" * 32 or \
                manifest.get("account_export_derivation") != index["account_export_derivation"] or \
                set(manifest["files"]) != set(FILES):
            raise RuntimeError("Native corpus case identity changed")
        account_type = manifest.get("account_ur_type")
        namespace = account_type.removesuffix("-account") if isinstance(account_type, str) else ""
        if (not 2 <= len(namespace) <= 8
                or manifest.get("request_ur_type") != f"{namespace}-sign-request"
                or manifest.get("response_ur_type") != f"{namespace}-sign-response"):
            raise RuntimeError("Native corpus UR family identity changed")
        hashes[f"{identifier}/manifest.json"] = digest(data)
        for field, name in FILES.items():
            artifact = read_file(directory / name)
            if manifest["files"][field] != {"path": name, **commitment(artifact)}:
                raise RuntimeError(f"Native corpus artifact commitment changed: {identifier}/{name}")
            hashes[f"{identifier}/{name}"] = digest(artifact)
        cases.append(CorpusCase(identifier, network, directory, data))
    return tuple(cases), hashes


def select_cases(network: str, root: Path = CORPUS_ROOT) -> tuple[CorpusCase, ...]:
    if network not in CASES:
        raise RuntimeError("An explicit mainnet or testnet corpus build is required")
    cases, _ = load_corpus(root)
    selected = tuple(case for case in cases if case.network == network)
    if tuple(case.identifier for case in selected) != CASES[network]:
        raise RuntimeError("Native corpus selection is incomplete or reordered")
    return selected


def verify_generated_request(case: CorpusCase, directory: Path) -> dict:
    if directory.is_symlink() or not directory.is_dir() or {p.name for p in directory.iterdir()} != {
            "manifest.json", "source-manifest.json", "account-export.cbor", "request.cbor",
            "expected-review.json", "account-qr", "request-qr"}:
        raise RuntimeError("Generated native corpus request inventory changed")
    source = read_file(directory / "source-manifest.json", 16 * 1024)
    account = read_file(directory / "account-export.cbor", 1024)
    request = read_file(directory / "request.cbor")
    review_bytes = read_file(directory / "expected-review.json", 128 * 1024)
    if source != case.manifest_bytes or commitment(account) != {
            key: case.file_record("account")[key] for key in ("bytes", "sha256")} or commitment(request) != {
            key: case.file_record("request")[key] for key in ("bytes", "sha256")}:
        raise RuntimeError("Generated native corpus inputs differ from the immutable source")
    review = case.verify_review(decode_json(review_bytes))
    verify_request_metadata(case, decode_json(read_file(directory / "manifest.json", 16 * 1024)), review_bytes)
    read_frames(directory / "account-qr", "AccountExport", 256, 12,
                case.manifest["account_ur_type"])
    read_frames(directory / "request-qr", "NativeCorpusSigningRequest", 250, 128,
                case.manifest["request_ur_type"])
    return review


def verify_request_metadata(case: CorpusCase, metadata: object, review_bytes: bytes) -> None:
    expected = {
        "schema": "vizor.native-corpus-ui-fixture.v1", "case": case.identifier, "network": case.network,
        "source": {"producer_commit": PRODUCER_COMMIT, "corpus_index_sha256": INDEX_SHA256},
        "account_export": {key: case.file_record("account")[key] for key in ("bytes", "sha256")},
        "account_ur_type": case.manifest["account_ur_type"],
        "request": {key: case.file_record("request")[key] for key in ("bytes", "sha256")},
        "expected_review": commitment(review_bytes), "source_manifest": commitment(case.manifest_bytes),
        "expected_response_ur_type": case.manifest["response_ur_type"],
        "request_ur_type": case.manifest["request_ur_type"],
        "proof_or_finalization_verified": False,
    }
    if not same_json(metadata, expected):
        raise RuntimeError("Generated native corpus metadata changed")


def read_frames(directory: Path, message: str, fragment_bytes: int, maximum: int,
                ur_type: str) -> tuple[bytes, list[str]]:
    if directory.is_symlink() or not directory.is_dir():
        raise RuntimeError("Generated corpus QR directory is missing or unsafe")
    data = read_file(directory / "frames.json", 96 * 1024)
    frames = decode_frames(data, message, fragment_bytes, maximum, ur_type)
    names = {"frames.json", "index.html", *(f"frame-{index:03}.{extension}"
             for index in range(len(frames)) for extension in ("svg", "pgm"))}
    entries = list(directory.iterdir())
    if {path.name for path in entries} != names or any(path.is_symlink() or not path.is_file() for path in entries):
        raise RuntimeError("Generated corpus QR inventory changed")
    return data, frames


def decode_frames(data: bytes, message: str, fragment_bytes: int, maximum: int,
                  ur_type: str) -> list[str]:
    if not 0 < len(data) <= 96 * 1024:
        raise RuntimeError("Corpus frame document exceeds its bound")
    value = decode_json(data)
    keys = {"synthetic", "message", "maxFragmentDataBytes", "cadenceMs", "quietZoneModules", "moduleScale", "frames"}
    if not isinstance(value, dict) or set(value) != keys or value.get("synthetic") is not True or \
            value.get("message") != message or any(type(value.get(key)) is not int for key in
            ("maxFragmentDataBytes", "cadenceMs", "quietZoneModules", "moduleScale")) or \
            [value[key] for key in ("maxFragmentDataBytes", "cadenceMs", "quietZoneModules", "moduleScale")] != \
            [fragment_bytes, 250, 4, 4]:
        raise RuntimeError("Generated corpus QR framing contract changed")
    frames = value["frames"]
    if not isinstance(frames, list) or not 1 <= len(frames) <= maximum or \
            any(not isinstance(frame, str) or not frame.startswith(f"ur:{ur_type}/") or
                len(frame.encode("utf-8")) > 4096 for frame in frames) or len(set(frames)) != len(frames):
        raise RuntimeError("Generated corpus QR frames are invalid, repeated or unbounded")
    return frames


def lane_descriptor(network: str, reviews: dict[str, dict], root: Path = CORPUS_ROOT) -> bytes:
    cases = select_cases(network, root)
    if not isinstance(reviews, dict) or set(reviews) != {case.identifier for case in cases}:
        raise RuntimeError("Corpus UI descriptor has missing, extra or opposite-network cases")
    value = {
        "schema": "vault.ios-native-corpus-ui.v1", "network": network, "indexSha256": INDEX_SHA256,
        "cases": [{"profile": case.identifier, "network": network,
                   "manifestSha256": case.manifest_sha256, "review": case.verify_review(reviews[case.identifier])}
                  for case in cases],
    }
    data = json.dumps(value, ensure_ascii=False, allow_nan=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    if not 0 < len(data) <= 96 * 1024:
        raise RuntimeError("Corpus UI descriptor exceeds the bounded test input")
    return data
