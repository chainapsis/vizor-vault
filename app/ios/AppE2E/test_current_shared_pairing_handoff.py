import hashlib
import json
from pathlib import Path
import tempfile
import unittest

import current_shared_pairing_handoff as handoff


class CurrentSharedPairingHandoffTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name) / "run"
        self.namespace = "1" * 32
        self.run_id = "2" * 64
        handoff.prepare(
            self.root, namespace=self.namespace, run_id=self.run_id, network="mainnet",
            poc_commit="3" * 40, poc_tree="4" * 40,
            companion_commit="5" * 40, companion_tree="6" * 40,
        )

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def expected_review(self) -> dict:
        binding = {field: str(index) * 64 for index, field in enumerate((
            "requestId", "requestDigest", "accountCommitment",
            "reviewHash", "effectHash", "shieldedSighash"), start=1)}
        review = {
            "schema_version": 2, "network": "mainnet",
            "external_payment_zat": 100_000, "fee_zat": 10_000,
            "external_debit_zat": 110_000,
            "outputs": [
                {"role": "external_payment", "amount_zat": 100_000,
                 "address": "u-recipient", "pool": "ironwood"},
                {"role": "owned_internal", "amount_zat": 890_000,
                 "address": "u-change", "pool": "ironwood"},
            ],
        }
        return {
            "schema": "seal.current-shared-expected-review.v1", "network": "mainnet",
            "binding": binding, "review": review,
            "display": {"accountIndex": 0, "externalPaymentZat": 100_000,
                        "feeZat": 10_000, "externalDebitZat": 110_000,
                        "recipientAddress": "u-recipient", "recipientPool": "ironwood",
                        "ownedChangeZat": 890_000, "changeAddress": "u-change",
                        "changePool": "ironwood", "accountName": "Account 0"},
        }

    def make_ui_capture(self, pngs: list[bytes], phase: str = "response") -> tuple[Path, str]:
        ui_root = Path(self.temporary.name) / f"ui-{phase}-{len(pngs)}"
        phase_root = ui_root / "captures" / phase
        phase_root.mkdir(parents=True)
        marker = {
            "schema": "seal.current-shared-ui-runner.v1", "syntheticOnly": True,
            "namespace": self.namespace, "runId": self.run_id, "network": "mainnet",
            "pocCommit": "3" * 40, "pocTree": "4" * 40,
            "companionCommit": "5" * 40, "companionTree": "6" * 40,
        }
        (ui_root / "runner-launch.json").write_bytes(handoff._json(marker))
        ordered = []
        for index, png in enumerate(pngs):
            file = f"frame-{index + 1:03d}.png"
            (phase_root / file).write_bytes(png)
            ordered.append({"index": index, "file": file, "pngBytes": len(png),
                            "pngSha256": hashlib.sha256(png).hexdigest()})
        receipt = {
            **{key: marker[key] for key in ("namespace", "runId", "network", "pocCommit",
                                             "pocTree", "companionCommit", "companionTree")},
            "schema": "seal.current-shared-ui-capture.v1", "syntheticOnly": True,
            "phase": phase, "frameCount": len(pngs), "orderedFrames": ordered,
        }
        receipt_bytes = handoff._json(receipt)
        (phase_root / "capture.json").write_bytes(receipt_bytes)
        receipt_hash = hashlib.sha256(receipt_bytes).hexdigest()
        ready = {
            "schema": "seal.current-shared-ui-capture-ready.v1", "syntheticOnly": True,
            "namespace": self.namespace, "runId": self.run_id, "phase": phase,
            "frameCount": len(pngs), "captureSha256": receipt_hash,
        }
        (phase_root / "capture-ready.json").write_bytes(handoff._json(ready))
        return ui_root, receipt_hash

    def test_request_requires_actual_pairing_and_publishes_ready_last(self) -> None:
        pairing_hash = "7" * 64
        (self.root / "output" / "pairing-ready.json").write_text(json.dumps({
            "schema": "seal.current-shared-pairing-ready.v1",
            "namespace": self.namespace, "runId": self.run_id,
            "network": "mainnet", "pairingSha256": pairing_hash,
        }))
        repository = Path(__file__).resolve().parents[3]
        request = (repository / "fixtures/native-vault/request.cbor").read_bytes()
        frames = json.loads(
            (repository / "fixtures/native-vault/request-frames.json").read_bytes()
        )["frames"]
        self.assertEqual(len(frames), 6)
        self.assertTrue(all(frame.startswith("ur:bytes/") for frame in frames))
        handoff.publish_request(
            self.root, request=request, frames=frames, pairing_sha256=pairing_hash,
            expected_review=self.expected_review())
        ready = json.loads((self.root / "input" / "request-ready.json").read_bytes())
        published = json.loads((self.root / "input" / "handoff.json").read_bytes())
        self.assertEqual(published["pairingSha256"], pairing_hash)
        self.assertEqual(published["requestSha256"], hashlib.sha256(request).hexdigest())
        self.assertEqual(published["urType"], "bytes")
        self.assertEqual(published["expectedReview"], self.expected_review())
        self.assertEqual(ready["handoffSha256"], hashlib.sha256(
            (self.root / "input" / "handoff.json").read_bytes()).hexdigest())

    def test_ui_oracle_exists_only_after_pairing_and_request_publication(self) -> None:
        ui_root = Path(self.temporary.name) / "ui-runner"
        ui_root.mkdir()
        (ui_root / "runner-launch.json").write_text(json.dumps({
            "schema": "seal.current-shared-ui-runner.v1", "syntheticOnly": True,
            "namespace": self.namespace, "runId": self.run_id,
            "network": "mainnet", "pocCommit": "3" * 40, "pocTree": "4" * 40,
            "companionCommit": "5" * 40, "companionTree": "6" * 40,
        }))
        with self.assertRaises(FileNotFoundError):
            handoff.publish_ui_oracle(self.root, ui_root)
        pairing_hash = "7" * 64
        (self.root / "output" / "pairing-ready.json").write_text(json.dumps({
            "schema": "seal.current-shared-pairing-ready.v1",
            "namespace": self.namespace, "runId": self.run_id,
            "network": "mainnet", "pairingSha256": pairing_hash,
        }))
        repository = Path(__file__).resolve().parents[3]
        request = (repository / "fixtures/native-vault/request.cbor").read_bytes()
        frames = json.loads(
            (repository / "fixtures/native-vault/request-frames.json").read_bytes())["frames"]
        handoff.publish_request(self.root, request=request, frames=frames,
                                pairing_sha256=pairing_hash,
                                expected_review=self.expected_review())
        handoff.publish_ui_oracle(self.root, ui_root)
        self.assertEqual(set(path.name for path in ui_root.iterdir()),
                         {"runner-launch.json", "handoff.json", "request-ready.json"})
        with self.assertRaises(FileExistsError):
            handoff.publish_ui_oracle(self.root, ui_root)

    def test_load_ui_capture_requires_ready_last_and_exact_pngs(self) -> None:
        ui_root = Path(self.temporary.name) / "ui-capture"
        phase_root = ui_root / "captures" / "response"
        phase_root.mkdir(parents=True)
        marker = {
            "schema": "seal.current-shared-ui-runner.v1", "syntheticOnly": True,
            "namespace": self.namespace, "runId": self.run_id, "network": "mainnet",
            "pocCommit": "3" * 40, "pocTree": "4" * 40,
            "companionCommit": "5" * 40, "companionTree": "6" * 40,
        }
        (ui_root / "runner-launch.json").write_bytes(handoff._json(marker))
        with self.assertRaises(FileNotFoundError):
            handoff.load_ui_capture(ui_root, "response")
        pngs = [b"\x89PNG\r\n\x1a\nframe-one", b"\x89PNG\r\n\x1a\nframe-two"]
        ordered = []
        for index, png in enumerate(pngs):
            file = f"frame-{index + 1:03d}.png"
            (phase_root / file).write_bytes(png)
            ordered.append({"index": index, "file": file, "pngBytes": len(png),
                            "pngSha256": hashlib.sha256(png).hexdigest()})
        receipt = {
            **{key: marker[key] for key in ("namespace", "runId", "network", "pocCommit",
                                             "pocTree", "companionCommit", "companionTree")},
            "schema": "seal.current-shared-ui-capture.v1", "syntheticOnly": True,
            "phase": "response", "frameCount": 2, "orderedFrames": ordered,
        }
        receipt_bytes = handoff._json(receipt)
        (phase_root / "capture.json").write_bytes(receipt_bytes)
        ready = {
            "schema": "seal.current-shared-ui-capture-ready.v1", "syntheticOnly": True,
            "namespace": self.namespace, "runId": self.run_id, "phase": "response",
            "frameCount": 2, "captureSha256": hashlib.sha256(receipt_bytes).hexdigest(),
        }
        (phase_root / "capture-ready.json").write_bytes(handoff._json(ready))
        loaded = handoff.load_ui_capture(ui_root, "response")
        self.assertEqual(loaded["frames"], pngs)
        self.assertEqual(loaded["receipt"]["orderedFrames"], ordered)
        with self.assertRaises(FileNotFoundError):
            handoff.load_ui_capture(ui_root, "pairing")

    def test_publications_do_not_clobber_existing_run_files(self) -> None:
        with self.assertRaises(FileExistsError):
            handoff.prepare(
                self.root, namespace=self.namespace, run_id=self.run_id, network="mainnet",
                poc_commit="3" * 40, poc_tree="4" * 40,
                companion_commit="5" * 40, companion_tree="6" * 40,
            )

    def test_request_rejects_non_bytes_ur_type(self) -> None:
        pairing_hash = "7" * 64
        (self.root / "output" / "pairing-ready.json").write_text(json.dumps({
            "schema": "seal.current-shared-pairing-ready.v1",
            "namespace": self.namespace, "runId": self.run_id,
            "network": "mainnet", "pairingSha256": pairing_hash,
        }))
        with self.assertRaisesRegex(ValueError, "invalid current request"):
            handoff.publish_request(
                self.root, request=b"current request",
                frames=["ur:zcash-sign-request/example"],
                pairing_sha256=pairing_hash,
                expected_review=self.expected_review(),
            )

    def test_response_ack_binds_request_response_and_source(self) -> None:
        input_dir, output_dir = self.root / "input", self.root / "output"
        (input_dir / "handoff.json").write_text(json.dumps({"requestSha256": "8" * 64}))
        response_bytes = b"canonical response"
        response_hash = hashlib.sha256(response_bytes).hexdigest()
        matrices = [{"index": index, "count": 3, "size": 21,
                     "modulesSha256": str(index + 1) * 64} for index in range(3)]
        (output_dir / "response-ready.json").write_text(json.dumps({
            "schema": "seal.current-shared-response-ready.v1",
            "namespace": self.namespace, "runId": self.run_id,
            "responseSha256": response_hash, "frameCount": 3,
        }))
        (output_dir / "evidence.json").write_text(json.dumps({
            "response": {"sha256": response_hash, "frameCount": 3, "matrices": matrices}
        }))
        decoded = Path(self.temporary.name) / "decoded.cbor"
        decoded.write_bytes(response_bytes)
        pngs = [b"\x89PNG\r\n\x1a\n" + bytes([index]) for index in range(3)]
        ui_root, capture_receipt_hash = self.make_ui_capture(pngs)
        decoded_receipt = Path(self.temporary.name) / "decoded-frames.json"
        decoded_receipt.write_text(json.dumps({
            "schema": "seal.current-shared-decoded-frames.v1", "syntheticOnly": True,
            "namespace": self.namespace, "runId": self.run_id,
            "captureReceiptSha256": capture_receipt_hash,
            "decodedResponseSha256": response_hash, "frameCount": 3,
            "orderedFrames": [{"index": index,
                               "pngSha256": hashlib.sha256(pngs[index]).hexdigest(),
                               "matrixSha256": str(index + 1) * 64}
                              for index in range(3)],
        }))
        handoff.publish_response_consumed(
            self.root, decoded_response_path=decoded,
            decoded_frame_receipt_path=decoded_receipt, ui_runner_root=ui_root)
        receipt = json.loads((input_dir / "response-consumed.json").read_bytes())
        self.assertEqual(receipt["requestSha256"], "8" * 64)
        self.assertEqual(receipt["responseSha256"], response_hash)
        self.assertEqual(receipt["frameCount"], 3)
        self.assertEqual(receipt["companionCommit"], "5" * 40)
        self.assertEqual(receipt["captureReceiptSha256"], capture_receipt_hash)

    def test_response_ack_rejects_frames_that_decode_to_other_bytes(self) -> None:
        input_dir, output_dir = self.root / "input", self.root / "output"
        (input_dir / "handoff.json").write_text(json.dumps({"requestSha256": "8" * 64}))
        response_bytes = b"canonical response"
        response_hash = hashlib.sha256(response_bytes).hexdigest()
        (output_dir / "response-ready.json").write_text(json.dumps({
            "schema": "seal.current-shared-response-ready.v1",
            "namespace": self.namespace, "runId": self.run_id,
            "responseSha256": response_hash, "frameCount": 1,
        }))
        (output_dir / "evidence.json").write_text(json.dumps({
            "response": {"sha256": response_hash, "frameCount": 1,
                         "matrices": [{"index": 0, "count": 1, "size": 21,
                                       "modulesSha256": "1" * 64}]}
        }))
        decoded = Path(self.temporary.name) / "decoded.cbor"
        decoded.write_bytes(b"different response")
        pngs = [b"\x89PNG\r\n\x1a\ndifferent"]
        ui_root, capture_receipt_hash = self.make_ui_capture(pngs)
        decoded_receipt = Path(self.temporary.name) / "decoded-frames.json"
        decoded_receipt.write_text(json.dumps({
            "schema": "seal.current-shared-decoded-frames.v1", "syntheticOnly": True,
            "namespace": self.namespace, "runId": self.run_id,
            "captureReceiptSha256": capture_receipt_hash,
            "decodedResponseSha256": hashlib.sha256(b"different response").hexdigest(),
            "frameCount": 1, "orderedFrames": [
                {"index": 0, "pngSha256": hashlib.sha256(pngs[0]).hexdigest(),
                 "matrixSha256": "1" * 64}],
        }))
        with self.assertRaisesRegex(ValueError, "does not match"):
            handoff.publish_response_consumed(
                self.root, decoded_response_path=decoded,
                decoded_frame_receipt_path=decoded_receipt, ui_runner_root=ui_root)

    def test_secure_reader_rejects_symlinked_input(self) -> None:
        source = Path(self.temporary.name) / "source"
        source.write_bytes(b"value")
        linked = Path(self.temporary.name) / "linked"
        linked.symlink_to(source)
        with self.assertRaises(OSError):
            handoff._read_bounded_regular(linked, 1024)


if __name__ == "__main__":
    unittest.main()
