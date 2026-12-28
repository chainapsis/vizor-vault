#!/usr/bin/env python3
"""Link synthetic host frames through the actual native scan-to-review C ABI.

Build the library first: cargo rustc --locked -p vizor-vault-mobile --lib --crate-type cdylib
"""

if not __debug__:
    raise SystemExit("Optimized Python is forbidden for this verifier")

import ctypes
import hashlib
import importlib.util
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("mobile_abi", ROOT / "scripts/check-mobile-abi.py")
mobile_abi = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mobile_abi)


def select_public_testnet_fixture(library):
    """Use the native platform sequence with only the fixed public BIP39 fixture."""
    pointer = ctypes.POINTER(ctypes.c_uint8)
    functions = {
        "vault_network_state": ([], mobile_abi.NetworkStateResult),
        "vault_network_bind_current": ([pointer, ctypes.c_size_t], ctypes.c_uint32),
        "vault_network_switch_begin": ([ctypes.c_uint32, pointer, ctypes.c_size_t, pointer, ctypes.c_size_t], mobile_abi.NetworkSwitchResult),
        "vault_network_switch_prepare": ([mobile_abi.Token, pointer, ctypes.c_size_t], ctypes.c_uint32),
        "vault_network_switch_commit": ([mobile_abi.Token], ctypes.c_uint32),
        "vault_viewing_install_begin": ([], mobile_abi.ViewingInstallResult),
        "vault_custody_viewing_install_prepare": ([mobile_abi.Token, pointer, ctypes.c_size_t], ctypes.c_uint32),
        "vault_viewing_install_commit": ([mobile_abi.Token], ctypes.c_uint32),
        "vault_custody_restore": ([pointer, ctypes.c_size_t], mobile_abi.LeaseResult),
        "vault_custody_complete_restore": ([mobile_abi.Token], mobile_abi.FinishResult),
    }
    for name, (arguments, result) in functions.items():
        function = getattr(library, name)
        function.argtypes, function.restype = arguments, result
    cold = library.vault_network_state()
    assert (cold.status, cold.network, cold.epoch) == (0, 1, 1)
    words = (ctypes.c_uint8 * 48).from_buffer_copy(bytes(46) + b"\x00\x66")
    generation = (ctypes.c_uint8 * 32).from_buffer_copy(bytes([1]) * 32)
    payload = None
    try:
        restored = library.vault_custody_restore(words, len(words))
        assert restored.status == 0
        completed = library.vault_custody_complete_restore(restored.lease)
        try:
            assert completed.status == 0 and completed.response.data and completed.response.len == 80
            payload = (ctypes.c_uint8 * 80).from_buffer_copy(
                ctypes.string_at(completed.response.data, completed.response.len),
            )
        finally:
            library.vault_mobile_free(completed.response)
        install = library.vault_viewing_install_begin()
        assert install.status == 0
        assert library.vault_custody_viewing_install_prepare(install.install, payload, len(payload)) == 0
        assert library.vault_viewing_install_commit(install.install) == 0
        ctypes.memset(generation, 0, len(generation))
        generation, authorization = mobile_abi.authorize_public_testnet_fixture(library)
        switch = library.vault_network_switch_begin(2, generation, len(generation), authorization.bytes, 32)
        ctypes.memset(authorization.bytes, 0, 32)
        assert switch.status == 0 and switch.requires_read == 1
        assert library.vault_network_switch_commit(switch.token) == 4
        assert library.vault_network_state().network == 1
        assert library.vault_network_state().epoch == cold.epoch
        assert library.vault_network_switch_prepare(switch.token, payload, len(payload)) == 0
        ctypes.memset(payload, 0, len(payload))
        assert library.vault_network_state().network == 1
        assert library.vault_network_state().epoch == cold.epoch
        assert library.vault_network_switch_commit(switch.token) == 0
        assert library.vault_network_switch_commit(switch.token) == 6
        selected = library.vault_network_state()
        assert (selected.status, selected.network, selected.epoch) == (0, 2, cold.epoch + 1)
    finally:
        ctypes.memset(words, 0, len(words))
        ctypes.memset(generation, 0, len(generation))
        if payload is not None:
            ctypes.memset(payload, 0, len(payload))


def check_round_frame(value):
    # Exact round_abi.rs / vault_mobile.h values, not UI phase ordinals.
    assert (value.status == 4 and value.frame_state in (1, 2)) or (
        value.status == 0 and value.frame_state == 3)


# The frozen review of the stored round. `vault-test-host round-qr-fixture` writes the frames of
# that round to artifacts/qr-fixture. Frames from package_signing_round_app_e2e do not match it:
# each build folder gets a new round with a new random signature on its dummy input, and the
# review hashes cover that signature.
FROZEN_REVIEW = ROOT / "fixtures/signing-round-v1/testnet/base-ordinary-ironwood/rounds/000-review.json"


def check_review_binding(value, binding, frozen):
    assert value["review_binding"] == binding == frozen["aggregateReviewBinding"]
    assert [{"ordinal": m["ordinal"], "reviewHash": m["review"]["review_hash"]}
            for m in value["content"]["members"]] == frozen["memberReviewHashes"]


def main():
    source = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "artifacts/qr-fixture/frames.json"
    frames = json.loads(source.read_text())["frames"]
    assert 1 < len(frames) <= mobile_abi.LIMITS["requestSourceParts"]
    assert all(isinstance(frame, list) and frame[:4] == [8, 1, 16, 4]
               and len(frame) <= 1568 and all(type(b) is int and 0 <= b <= 255 for b in frame) for frame in frames)
    suffix = ".dylib" if sys.platform == "darwin" else ".so"
    library_path = ROOT / "target/debug" / ("libvizor_vault_mobile" + suffix)
    library = ctypes.CDLL(str(library_path))
    pointer = ctypes.POINTER(ctypes.c_uint8)
    library.vault_mobile_free.argtypes = [mobile_abi.Buffer]
    library.vault_mobile_free.restype = None
    functions = {
        "vault_custody_round_scan_begin": ([], mobile_abi.RoundScanResult),
        "vault_round_scan_frame": ([mobile_abi.Token, pointer, ctypes.c_size_t], mobile_abi.RoundScanResult),
        "vault_round_scan_status": ([mobile_abi.Token], mobile_abi.RoundScanStatusResult),
        "vault_round_acknowledge_hidden": ([mobile_abi.Token], mobile_abi.RoundHiddenAckResult),
        "vault_custody_round_review": ([mobile_abi.Token], mobile_abi.RoundReviewResult),
        "vault_round_cancel_intake": ([mobile_abi.Token], ctypes.c_uint32),
        "vault_round_terminal_cancel": ([mobile_abi.Token], ctypes.c_uint32),
        "vault_work_begin": ([ctypes.c_uint32], ctypes.c_uint64),
        "vault_work_end": ([ctypes.c_uint64], ctypes.c_uint32),
        "vault_lifecycle_event": ([ctypes.c_uint32, ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint64], mobile_abi.LifecycleResult),
        "vault_camera_snapshot": ([ctypes.c_uint64], mobile_abi.VaultCameraSnapshot),
        "vault_camera_reserve": ([ctypes.c_uint64, ctypes.c_int64, ctypes.c_uint64, ctypes.c_uint32], mobile_abi.LifecycleResult),
    }
    for name, (arguments, result) in functions.items():
        function = getattr(library, name); function.argtypes, function.restype = arguments, result
    FACTS = 1
    def lifecycle(event, now_ms, camera, facts=FACTS):
        return library.vault_lifecycle_event(event, now_ms, facts, camera)
    def camera_ack(camera, now_ms, facts=FACTS):
        snap = library.vault_camera_snapshot(camera)
        return lifecycle(67, now_ms, (snap.revision << 32) | camera, facts)
    def begin_scan():
        work = library.vault_work_begin(3)
        assert work != 0
        scan = library.vault_custody_round_scan_begin()
        assert scan.status == 0
        reserved = library.vault_camera_reserve(work, 7, 20, FACTS)
        assert reserved.status == 0 and reserved.reply == 0 and reserved.ticket != 0
        camera = reserved.ticket
        assert lifecycle(57, 20, camera).status == 0
        assert camera_ack(camera, 20).status == 0
        assert lifecycle(58, 21, camera).status == 0
        assert lifecycle(59, 22, camera).status == 0
        assert camera_ack(camera, 22).status == 0
        return work, scan.scan, camera
    def close_camera(camera):
        assert lifecycle(64, 30, camera).status == 0
        assert lifecycle(65, 30, camera).status == 0
        assert lifecycle(62, 30, camera).status == 0
        assert library.vault_camera_snapshot(0).ticket == 0
    def feed(scan, fragment):
        raw = bytes(fragment)
        argument = (ctypes.c_uint8 * len(raw)).from_buffer_copy(raw)
        return library.vault_round_scan_frame(scan, argument, len(argument))
    frozen = json.loads(FROZEN_REVIEW.read_text())
    select_public_testnet_fixture(library)
    cases, baseline = [], None
    active_scan = terminal = active_work = None
    try:
        for order in ("normal", "reversed", "duplicates"):
            work, scan, camera = begin_scan()
            active_work = work
            active_scan = scan

            assert library.vault_custody_round_scan_begin().status == 4
            sequence = list(reversed(frames)) if order == "reversed" else list(frames)
            if order == "duplicates": sequence.insert(1, sequence[0])
            for fragment in sequence:
                result = feed(scan, fragment)
                check_round_frame(result)

                assert 0 < result.unique_fragments <= result.expected_fragments <= mobile_abi.LIMITS["requestSourceParts"]
            assert result.status == 0 and result.frame_state == 3 and result.frame_reply == 4
            close_camera(camera)

            admitted = library.vault_round_acknowledge_hidden(scan)
            assert admitted.status == 0 and admitted.outcome == 1
            terminal = admitted.terminal_cancel

            reviewed = library.vault_custody_round_review(admitted.review)
            assert reviewed.status == 0

            try:
                value = json.loads(ctypes.string_at(reviewed.review_json.data, reviewed.review_json.len))
            finally:
                library.vault_mobile_free(reviewed.review_json)
            assert value["profile"] == "signing_request"
            check_review_binding(value, bytes(reviewed.review_binding).hex(), frozen)
            content = value["content"]
            assert content["fee_zat"] == frozen["feeZat"]
            assert content["total_leaving_zat"] == frozen["totalLeavingZat"]
            assert [m["review"]["effect_hash"] for m in content["members"]] == [m["effectHash"] for m in frozen["members"]]
            assert [m["review"]["shielded_sighash"] for m in content["members"]] == [m["shieldedSighash"] for m in frozen["members"]]
            if baseline is None: baseline = value
            else: assert value == baseline
            assert library.vault_round_terminal_cancel(admitted.terminal_cancel) == 0
            assert library.vault_work_end(work) == 0
            active_scan = terminal = active_work = None
            assert feed(scan, sequence[0]).status == 2
            cases.append(order)
        malformed_work, malformed_scan, malformed_camera = begin_scan()
        active_work = malformed_work
        active_scan = malformed_scan
        assert feed(malformed_scan, [8, 1, 16, 4, 0]).status not in (0, 4)
        assert library.vault_round_cancel_intake(malformed_scan) in (0, 2)
        close_camera(malformed_camera)
        assert library.vault_work_end(malformed_work) == 0
        active_scan = active_work = None
        assert feed(malformed_scan, frames[0]).status == 2
        cases.append("malformed-frame-exact-retirement")
    finally:
        if terminal is not None:
            assert library.vault_round_terminal_cancel(terminal) in (0, 2)
        elif active_scan is not None:
            assert library.vault_round_cancel_intake(active_scan) in (0, 2)
        if active_work is not None:
            assert library.vault_work_end(active_work) == 0
    record = {"result": "passed", "frame_count": len(frames), "cases": cases,
              "librarySha256": hashlib.sha256(library_path.read_bytes()).hexdigest(),
              "scope": "public host raster frames -> actual round C ABI -> frozen binding/member hashes and fee facts; no physical camera or signing"}
    (ROOT / "artifacts/qr-abi.json").write_text(json.dumps(record, indent=2) + "\n")
    print("QR round ABI: frozen facts/bindings, order, duplicates, retained display and exact retirement passed.")


if __name__ == "__main__":
    main()
