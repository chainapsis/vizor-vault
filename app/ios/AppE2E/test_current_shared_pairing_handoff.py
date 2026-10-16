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
            self.root, request=request, frames=frames, pairing_sha256=pairing_hash)
        ready = json.loads((self.root / "input" / "request-ready.json").read_bytes())
        published = json.loads((self.root / "input" / "handoff.json").read_bytes())
        self.assertEqual(published["pairingSha256"], pairing_hash)
        self.assertEqual(published["requestSha256"], hashlib.sha256(request).hexdigest())
        self.assertEqual(published["urType"], "bytes")
        self.assertEqual(ready["handoffSha256"], hashlib.sha256(
            (self.root / "input" / "handoff.json").read_bytes()).hexdigest())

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
            )

    def test_response_ack_binds_request_response_and_source(self) -> None:
        input_dir, output_dir = self.root / "input", self.root / "output"
        (input_dir / "handoff.json").write_text(json.dumps({"requestSha256": "8" * 64}))
        (output_dir / "response-ready.json").write_text(json.dumps({
            "schema": "seal.current-shared-response-ready.v1",
            "namespace": self.namespace, "runId": self.run_id,
            "responseSha256": "9" * 64, "frameCount": 3,
        }))
        handoff.publish_response_consumed(self.root, decoded_frames_sha256="9" * 64)
        receipt = json.loads((input_dir / "response-consumed.json").read_bytes())
        self.assertEqual(receipt["requestSha256"], "8" * 64)
        self.assertEqual(receipt["responseSha256"], "9" * 64)
        self.assertEqual(receipt["frameCount"], 3)
        self.assertEqual(receipt["companionCommit"], "5" * 40)

    def test_response_ack_rejects_frames_that_decode_to_other_bytes(self) -> None:
        input_dir, output_dir = self.root / "input", self.root / "output"
        (input_dir / "handoff.json").write_text(json.dumps({"requestSha256": "8" * 64}))
        (output_dir / "response-ready.json").write_text(json.dumps({
            "schema": "seal.current-shared-response-ready.v1",
            "namespace": self.namespace, "runId": self.run_id,
            "responseSha256": "9" * 64, "frameCount": 3,
        }))
        with self.assertRaisesRegex(ValueError, "does not match"):
            handoff.publish_response_consumed(self.root, decoded_frames_sha256="a" * 64)


if __name__ == "__main__":
    unittest.main()
