#!/usr/bin/env python3
"""Exercise the linked TEX path through the real host-built mobile C ABI."""

import argparse
import ctypes
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import sys


ROOT = Path(__file__).resolve().parents[1]
ABI_PATH = ROOT / "scripts/check-mobile-abi.py"
ABI_SPEC = importlib.util.spec_from_file_location("haze_mobile_abi", ABI_PATH)
if ABI_SPEC is None or ABI_SPEC.loader is None:
    raise RuntimeError(f"could not load ABI definitions from {ABI_PATH}")
ABI = importlib.util.module_from_spec(ABI_SPEC)
ABI_SPEC.loader.exec_module(ABI)

Buffer = ABI.Buffer
Token = ABI.Token
Binding = ABI.Binding
LeaseResult = ABI.LeaseResult
ScanResult = ABI.ScanResult
FinishResult = ABI.FinishResult
DisplayResult = ABI.DisplayResult
CAP = ABI.CAP

ZERO_TOKEN = bytes(32)
RESPONSE_CAP = 1536
DISPLAY_CAP = 96 * 1024


class BatchBinding(ctypes.Structure):
    _fields_ = [
        ("handle", Token),
        ("batch_digest", ctypes.c_uint8 * 32),
        ("review_hash", ctypes.c_uint8 * 32),
    ]


class LinkedTexBinding(ctypes.Structure):
    _fields_ = [
        ("handle", Token),
        ("linked_digest", ctypes.c_uint8 * 32),
        ("review_hash", ctypes.c_uint8 * 32),
    ]


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def snapshot(paths):
    def label(path):
        try:
            return str(path.relative_to(ROOT))
        except ValueError:
            return str(path)

    return {
        label(path): {
            "bytes": path.stat().st_size,
            "sha256": sha256(path),
        }
        for path in sorted(paths)
    }


def clear(value):
    if isinstance(value, bytearray):
        value[:] = bytes(len(value))


def parse_args():
    suffix = ".dylib" if sys.platform == "darwin" else ".so"
    parser = argparse.ArgumentParser(
        description="Check linked TEX native-vault signing through the host C ABI."
    )
    parser.add_argument(
        "--output",
        type=Path,
        required=True,
        help="Fresh directory for actual-response.cbor, display.json, and receipt.json.",
    )
    parser.add_argument(
        "--library",
        type=Path,
        default=ROOT / "target/debug" / f"libhaze_mobile{suffix}",
    )
    parser.add_argument(
        "--fixtures",
        type=Path,
        default=ROOT / "crates/haze-mobile/test-fixtures/linked-tex-native-vault",
    )
    args = parser.parse_args()
    args.library = args.library.expanduser().resolve(strict=True)
    args.fixtures = args.fixtures.expanduser().resolve(strict=True)
    args.output = args.output.expanduser().resolve()
    if not args.fixtures.is_dir():
        parser.error(f"fixtures is not a directory: {args.fixtures}")
    if args.output.exists():
        parser.error(f"output must be a fresh directory: {args.output}")
    if args.output.is_relative_to(args.fixtures):
        parser.error("output must be outside the source fixtures directory")
    return args


def configure(library):
    library.haze_mobile_call.argtypes = [ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
    library.haze_mobile_call.restype = Buffer
    library.haze_mobile_free.argtypes = [Buffer]
    library.haze_mobile_free.restype = None

    library.haze_native_begin.argtypes = [Binding]
    library.haze_native_begin.restype = LeaseResult
    library.haze_native_begin_independent_batch.argtypes = [BatchBinding]
    library.haze_native_begin_independent_batch.restype = LeaseResult
    library.haze_native_begin_linked_tex.argtypes = [LinkedTexBinding]
    library.haze_native_begin_linked_tex.restype = LeaseResult
    library.haze_native_status.argtypes = [Token]
    library.haze_native_status.restype = ctypes.c_uint32
    library.haze_native_cancel_handle.argtypes = [Token]
    library.haze_native_cancel_handle.restype = ctypes.c_uint32
    library.haze_native_abort.argtypes = [Token, ctypes.c_uint32]
    library.haze_native_abort.restype = ctypes.c_uint32
    library.haze_native_finish.argtypes = [
        Token,
        ctypes.POINTER(ctypes.c_uint8),
        ctypes.c_size_t,
    ]
    library.haze_native_finish.restype = FinishResult
    library.haze_native_render_response.argtypes = [
        Token,
        ctypes.POINTER(ctypes.c_uint8),
        ctypes.c_size_t,
    ]
    library.haze_native_render_response.restype = DisplayResult

    library.haze_vault_restore.argtypes = [
        ctypes.POINTER(ctypes.c_uint8),
        ctypes.c_size_t,
    ]
    library.haze_vault_restore.restype = LeaseResult
    for name in ("haze_vault_words", "haze_vault_challenge"):
        function = getattr(library, name)
        function.argtypes = [Token]
        function.restype = FinishResult
    library.haze_vault_confirm.argtypes = [
        Token,
        ctypes.POINTER(ctypes.c_uint8),
        ctypes.c_size_t,
    ]
    library.haze_vault_confirm.restype = FinishResult
    for name in ("haze_vault_export", "haze_vault_export_tex_extension"):
        function = getattr(library, name)
        function.argtypes = [ctypes.POINTER(ctypes.c_uint8), ctypes.c_size_t]
        function.restype = FinishResult
    library.haze_vault_begin_linked_tex_review_scan.argtypes = [
        ctypes.POINTER(ctypes.c_uint8),
        ctypes.c_size_t,
    ]
    library.haze_vault_begin_linked_tex_review_scan.restype = ScanResult


def main():
    args = parse_args()
    required = {
        name: args.fixtures / name
        for name in (
            "request-frames.json",
            "request.cbor",
            "tex-account-extension.cbor",
            "review.json",
            "response.cbor",
        )
    }
    advanced_account = ROOT / "fixtures/native-vault-advanced-account/account-export-advanced.cbor"
    for path in (*required.values(), advanced_account):
        if not path.is_file():
            raise FileNotFoundError(path)
    source_paths = list(args.fixtures.rglob("*")) + [advanced_account]
    source_paths = [path for path in source_paths if path.is_file()]
    source_before = snapshot(source_paths)
    library_before = sha256(args.library)
    args.output.mkdir(parents=True, exist_ok=False)

    library = ctypes.CDLL(str(args.library))
    configure(library)
    assert ctypes.sizeof(BatchBinding) == 96
    assert ctypes.sizeof(LinkedTexBinding) == 96
    assert LinkedTexBinding.handle.offset == 0
    assert LinkedTexBinding.linked_digest.offset == 32
    assert LinkedTexBinding.review_hash.offset == 64
    assert ctypes.sizeof(ScanResult) == 36
    assert ctypes.sizeof(DisplayResult) == ctypes.sizeof(FinishResult)
    assert DisplayResult.display.offset == FinishResult.response.offset

    frames_document = json.loads(required["request-frames.json"].read_text())
    frames = frames_document["frames"]
    assert 1 < len(frames) <= 128
    assert all(isinstance(frame, str) and len(frame.encode()) <= 4096 for frame in frames)
    expected_review = json.loads(required["review.json"].read_text())
    expected_account = advanced_account.read_bytes()
    expected_extension = required["tex-account-extension.cbor"].read_bytes()
    request = required["request.cbor"].read_bytes()

    payload = bytearray()
    words = bytearray()
    word_indices = bytearray()
    positions = bytearray()
    answers = bytearray()
    response = bytearray()
    display = bytearray()

    def take(result, member="response", cap=CAP):
        buffer = getattr(result, member)
        try:
            if result.status == 0:
                assert buffer.data and 0 < buffer.len <= cap
                view = (ctypes.c_uint8 * buffer.len).from_address(
                    ctypes.addressof(buffer.data.contents)
                )
                return result.status, bytearray(view)
            assert not buffer.data and buffer.len == 0
            return result.status, bytearray()
        finally:
            library.haze_mobile_free(buffer)

    def borrowed(function, data, *prefix, length=None, null=False):
        actual_length = len(data) if length is None else length
        allocation = max(len(data), actual_length, 1)
        source = (ctypes.c_uint8 * allocation)()
        if data:
            if isinstance(data, bytearray):
                borrowed_view = (ctypes.c_uint8 * len(data)).from_buffer(data)
                ctypes.memmove(source, borrowed_view, len(data))
            else:
                ctypes.memmove(source, data, len(data))
        try:
            return function(*prefix, None if null else source, actual_length)
        finally:
            ctypes.memset(source, 0, ctypes.sizeof(source))

    def call(command):
        encoded = json.dumps(command, separators=(",", ":")).encode()
        assert len(encoded) <= CAP
        source = (ctypes.c_uint8 * len(encoded)).from_buffer_copy(encoded)
        result = library.haze_mobile_call(source, len(encoded))
        try:
            assert result.data and 0 < result.len <= CAP
            return json.loads(ctypes.string_at(result.data, result.len))
        finally:
            library.haze_mobile_free(result)
            ctypes.memset(source, 0, ctypes.sizeof(source))

    def binding_from(review):
        array = ctypes.c_uint8 * 32
        return LinkedTexBinding(
            Token(array.from_buffer_copy(bytes.fromhex(review["handle"]))),
            array.from_buffer_copy(bytes.fromhex(review["linkedDigest"])),
            array.from_buffer_copy(bytes.fromhex(review["reviewHash"])),
        )

    def begin_review():
        begun = borrowed(library.haze_vault_begin_linked_tex_review_scan, payload)
        assert begun.status == 0 and bytes(begun.handle.bytes) != ZERO_TOKEN
        handle = bytes(begun.handle.bytes).hex()
        result = None
        for index, fragment in enumerate(frames):
            result = call({"op": "scanframe", "handle": handle, "fragment": fragment})
            assert result["ok"] is True and result["handle"] == handle
            if "review" in result:
                assert index == len(frames) - 1
        assert result is not None
        assert set(result) == {
            "ok", "handle", "profile", "review", "linkedDigest", "reviewHash"
        }
        assert result["profile"] == "linked_tex_v1"
        assert result["review"] == expected_review
        assert re.fullmatch("[0-9a-f]{64}", result["linkedDigest"])
        assert re.fullmatch("[0-9a-f]{64}", result["reviewHash"])
        assert call({"op": "review", "handle": handle}) == result
        return result

    def start_operation():
        reviewed = begin_review()
        binding = binding_from(reviewed)
        begun = library.haze_native_begin_linked_tex(binding)
        assert begun.status == 0 and bytes(begun.lease.bytes) != ZERO_TOKEN
        return binding, begun.lease

    def finish(lease, data, length=None, null=False):
        result = borrowed(
            library.haze_native_finish,
            data,
            lease,
            length=length,
            null=null,
        )
        return take(result, cap=RESPONSE_CAP)

    def render(lease, data, length=None, null=False):
        result = borrowed(
            library.haze_native_render_response,
            data,
            lease,
            length=length,
            null=null,
        )
        return take(result, member="display", cap=DISPLAY_CAP)

    assert call({"op": "reset"}) == {"ok": True}
    try:
        # Recover only through the public 24-word entropy-zero phrase indices.
        word_indices = bytearray(48)
        word_indices[-1] = 102
        restored = borrowed(library.haze_vault_restore, word_indices)
        assert restored.status == 0 and bytes(restored.lease.bytes) != ZERO_TOKEN
        draft = restored.lease
        status, words = take(library.haze_vault_words(draft))
        assert status == 0 and words == word_indices
        status, positions = take(library.haze_vault_challenge(draft))
        assert status == 0 and len(positions) == 3 and len(set(positions)) == 3
        assert all(position < 24 for position in positions)
        answers = bytearray()
        for position in positions:
            answers.extend(words[position * 2:position * 2 + 2])
        status, payload = take(borrowed(library.haze_vault_confirm, answers, draft))
        assert status == 0 and len(payload) == 80
        assert take(borrowed(library.haze_vault_confirm, answers, draft))[0] == 6
        clear(answers)
        clear(positions)
        clear(word_indices)
        clear(words)

        status, account = take(borrowed(library.haze_vault_export, payload))
        assert status == 0 and bytes(account) == expected_account
        status, extension = take(
            borrowed(library.haze_vault_export_tex_extension, payload)
        )
        assert status == 0 and bytes(extension) == expected_extension
        clear(account)
        clear(extension)

        # Protected entry points reject null, wrong-size, and corrupt payloads.
        for function in (
            library.haze_vault_export_tex_extension,
            library.haze_vault_begin_linked_tex_review_scan,
        ):
            for length in (0, 32, 64, 79, 81):
                rejected = borrowed(function, payload, length=length)
                if isinstance(rejected, FinishResult):
                    assert take(rejected) == (1, bytearray())
                else:
                    assert rejected.status == 1 and bytes(rejected.handle.bytes) == ZERO_TOKEN
            rejected = function(None, 80)
            if isinstance(rejected, FinishResult):
                assert take(rejected) == (1, bytearray())
            else:
                assert rejected.status == 1 and bytes(rejected.handle.bytes) == ZERO_TOKEN
        corrupted = bytearray(payload)
        corrupted[0] ^= 1
        assert take(borrowed(library.haze_vault_export_tex_extension, corrupted)) == (
            1, bytearray()
        )
        rejected = borrowed(library.haze_vault_begin_linked_tex_review_scan, corrupted)
        assert rejected.status == 1 and bytes(rejected.handle.bytes) == ZERO_TOKEN
        clear(corrupted)

        # The linked message is unreachable through the ordinary JSON-open route.
        ordinary_open = call({
            "op": "open",
            "account": expected_account.hex(),
            "request": request.hex(),
        })
        assert ordinary_open["ok"] is False
        assert call({"op": "reset"}) == {"ok": True}

        # Ordinary and independent-batch authorization cannot adopt linked state.
        reviewed = begin_review()
        linked = binding_from(reviewed)
        array = ctypes.c_uint8 * 32
        ordinary = Binding(
            linked.handle,
            array.from_buffer_copy(bytes(linked.linked_digest)),
            array.from_buffer_copy(bytes(linked.review_hash)),
            array(),
        )
        rejected = library.haze_native_begin(ordinary)
        assert rejected.status == 3 and bytes(rejected.lease.bytes) == ZERO_TOKEN
        reviewed = begin_review()
        linked = binding_from(reviewed)
        batch = BatchBinding(linked.handle, linked.linked_digest, linked.review_hash)
        rejected = library.haze_native_begin_independent_batch(batch)
        assert rejected.status == 3 and bytes(rejected.lease.bytes) == ZERO_TOKEN

        # Every linked binding byte is authoritative and a failed begin is terminal.
        for field in ("linked_digest", "review_hash"):
            reviewed = begin_review()
            linked = binding_from(reviewed)
            getattr(linked, field)[0] ^= 1
            rejected = library.haze_native_begin_linked_tex(linked)
            assert rejected.status == 3 and bytes(rejected.lease.bytes) == ZERO_TOKEN
        reviewed = begin_review()
        linked = binding_from(reviewed)
        linked.handle.bytes[0] ^= 1
        rejected = library.haze_native_begin_linked_tex(linked)
        assert rejected.status == 2 and bytes(rejected.lease.bytes) == ZERO_TOKEN
        assert library.haze_native_cancel_handle(binding_from(reviewed).handle) == 0

        # Invalid protected input never publishes a partial or reusable response.
        for length, null in ((0, False), (32, False), (79, False), (81, False),
                             (80, True)):
            _, lease = start_operation()
            status, partial = finish(lease, payload, length=length, null=null)
            assert status == 1 and not partial
            assert library.haze_native_status(lease) == 6
            clear(partial)
        _, lease = start_operation()
        bad_payload = bytearray(payload)
        bad_payload[0] ^= 1
        status, partial = finish(lease, bad_payload)
        assert status == 8 and not partial
        assert finish(lease, payload) == (6, bytearray())
        clear(partial)
        clear(bad_payload)

        # An aborted stale lease cannot consume the replacement operation.
        _, stale_lease = start_operation()
        assert library.haze_native_abort(stale_lease, 1) == 0
        final_binding, final_lease = start_operation()
        assert finish(stale_lease, payload) == (6, bytearray())
        assert library.haze_native_abort(stale_lease, 1) == 6
        assert library.haze_native_status(final_lease) == 0

        status, response = finish(final_lease, payload)
        assert status == 0 and 0 < len(response) <= RESPONSE_CAP
        assert finish(final_lease, payload) == (6, bytearray())
        wrong_lease = Token.from_buffer_copy(final_lease)
        wrong_lease.bytes[0] ^= 1
        assert render(final_lease, bytearray(), length=0, null=True) == (
            1, bytearray()
        )
        assert render(final_lease, response, null=True) == (1, bytearray())
        oversized = bytearray(RESPONSE_CAP + 1)
        assert render(final_lease, oversized) == (10, bytearray())
        clear(oversized)
        assert render(wrong_lease, response) == (6, bytearray())
        substituted = bytearray(response)
        substituted[0] ^= 1
        assert render(final_lease, substituted) == (3, bytearray())
        clear(substituted)

        status, display = render(final_lease, response)
        assert status == 0 and 0 < len(display) <= DISPLAY_CAP
        rendered = json.loads(display)
        assert set(rendered) == {
            "ok", "kind", "protocolVersion", "profile", "requestId",
            "accountCommitment", "texContextCommitment", "linkedDigest",
            "reviewHash", "frames",
        }
        assert rendered["ok"] is True
        assert rendered["kind"] == "linkedTexResponse"
        assert rendered["protocolVersion"] == 1
        assert rendered["profile"] == "linked_tex_v1"
        assert rendered["linkedDigest"] == bytes(final_binding.linked_digest).hex()
        assert rendered["reviewHash"] == bytes(final_binding.review_hash).hex()
        assert isinstance(rendered["frames"], list) and rendered["frames"]
        assert len(rendered["frames"]) <= 6
        for frame in rendered["frames"]:
            assert set(frame) == {"size", "modules"}
            assert 1 <= frame["size"] <= 117
            assert len(frame["modules"]) == frame["size"] * frame["size"]
            assert set(frame["modules"]) <= {"0", "1"}
        assert render(final_lease, response) == (6, bytearray())

        response_path = args.output / "actual-response.cbor"
        display_path = args.output / "display.json"
        response_path.write_bytes(response)
        display_path.write_bytes(display)

        source_after = snapshot(source_paths)
        library_after = sha256(args.library)
        assert source_after == source_before, "source fixtures changed during the check"
        assert library_after == library_before, "loaded library changed during the check"
        receipt = {
            "schema": "haze-mobile-linked-tex-host-abi-receipt-v1",
            "result": "passed",
            "scope": (
                "actual host C ABI with public synthetic entropy-zero vault material; "
                "no OS authentication, app execution, camera, physical device, or physical acceptance claim"
            ),
            "synthetic_only": True,
            "profile": "linked_tex_v1",
            "library": {
                "path": str(args.library),
                "sha256_before": library_before,
                "sha256_after": library_after,
            },
            "source_fixtures_before": source_before,
            "source_fixtures_after": source_after,
            "outputs": {
                "actual-response.cbor": {
                    "bytes": response_path.stat().st_size,
                    "sha256": sha256(response_path),
                },
                "display.json": {
                    "bytes": display_path.stat().st_size,
                    "sha256": sha256(display_path),
                },
            },
            "checks": [
                "24-word-index recovery and one-use protected confirmation",
                "exact capability-7 ordinary account export and TEX extension",
                "exact frozen linked review and 96-byte linked binding",
                "ordinary JSON and native profile crossover rejection",
                "null, length, corruption, binding, response-hash, and lease rejection",
                "no partial or repeated response publication",
                "stale aborted lease preserves its replacement operation",
                "one-use bounded linked response QR-matrix display",
                "library and source fixture immutability",
            ],
        }
        (args.output / "receipt.json").write_text(
            json.dumps(receipt, indent=2, sort_keys=True) + "\n"
        )
    finally:
        try:
            assert call({"op": "reset"}) == {"ok": True}
        finally:
            clear(payload)
            clear(words)
            clear(word_indices)
            clear(positions)
            clear(answers)
            clear(response)
            clear(display)

    print(f"Linked TEX host C ABI passed: {args.output / 'receipt.json'}")


if __name__ == "__main__":
    main()
