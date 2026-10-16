import copy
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
            profile="ordinary",
            poc_commit="3" * 40, poc_tree="4" * 40,
            companion_commit="5" * 40, companion_tree="6" * 40,
        )

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def expected_review(self, profile: str = "ordinary") -> dict:
        binding = {field: str(index) * 64 for index, field in enumerate((
            "requestId", "requestDigest", "accountCommitment",
            "reviewHash", "effectHash", "shieldedSighash"), start=1)}
        outputs = {
            "ordinary": [
                {"role": "external_payment", "amount_zat": 100_000,
                 "address": "u-recipient", "pool": "ironwood"},
                {"role": "owned_internal", "amount_zat": 890_000,
                 "address": "u-change", "pool": "ironwood"},
            ],
            "ordinary-four-change": [
                {"role": "owned_internal", "amount_zat": 24_991_250,
                 "address": "u-change-a", "pool": "ironwood",
                 "receiver_kind": "orchard", "memo_kind": "empty"},
                {"role": "external_payment", "amount_zat": 10_000,
                 "address": "u-recipient", "pool": "ironwood",
                 "receiver_kind": "orchard", "memo_kind": "empty"},
                {"role": "owned_internal", "amount_zat": 24_991_250,
                 "address": "u-change-b", "pool": "ironwood",
                 "receiver_kind": "orchard", "memo_kind": "empty"},
                {"role": "owned_internal", "amount_zat": 24_991_250,
                 "address": "u-change-c", "pool": "ironwood",
                 "receiver_kind": "orchard", "memo_kind": "empty"},
                {"role": "owned_internal", "amount_zat": 24_991_250,
                 "address": "u-change-d", "pool": "ironwood",
                 "receiver_kind": "orchard", "memo_kind": "empty"},
            ],
            "ordinary-public-sapling": [
                {"role": "external_payment", "amount_zat": 150_000,
                 "address": "zs1wk4kmarkpajswsk8yklxm6urqxaq5yf47rt32j49ae5em27tezykde4ra88vl8vmdzhuzckpsdc",
                 "pool": "sapling", "address_kind": "sapling",
                 "receiver_kind": "sapling", "memo_kind": "empty"},
                {"role": "owned_internal", "amount_zat": 837_655,
                 "address": "u-public-sapling-change", "pool": "ironwood",
                 "address_kind": "unified", "receiver_kind": "orchard",
                 "memo_kind": "empty"},
            ],
            "self": [
                {"role": "owned_external_payment", "amount_zat": 100_000,
                 "address": "u-self", "pool": "ironwood"},
                {"role": "owned_internal", "amount_zat": 890_000,
                 "address": "u-change", "pool": "ironwood"},
            ],
            "maximum": [
                {"role": "external_payment", "amount_zat": 990_000,
                 "address": "u-recipient", "pool": "ironwood"},
            ],
            "immediate": [
                {"role": "owned_internal", "amount_zat": 990_000,
                 "address": "u-migration", "pool": "ironwood"},
            ],
        }[profile]
        fee = 25_000 if profile == "ordinary-four-change" else (
            12_345 if profile == "ordinary-public-sapling" else 10_000)
        external_payment = 0 if profile == "immediate" else sum(
            item["amount_zat"] for item in outputs if item["role"] != "owned_internal")
        external_debit = fee if profile in {"self", "immediate"} else external_payment + fee
        review = {
            "schema_version": 2, "network": "mainnet",
            "external_payment_zat": external_payment, "fee_zat": fee,
            "external_debit_zat": external_debit, "outputs": outputs,
        }
        if profile == "immediate":
            review["inputs"] = [{"authorization": "required", "pool": "orchard",
                                  "value_zat": 1_000_000}]
        elif profile == "ordinary-four-change":
            review.update({
                "transaction_version": 6,
                "scope": {"kind": "single"},
                "conventional_fee_zat": 25_000,
                "fee_overpay_zat": 0,
                "inputs": [
                    {"authorization": "preauthorized_dummy", "pool": "ironwood",
                     "action_index": 7, "value_zat": 0},
                    {"authorization": "required", "pool": "ironwood",
                     "action_index": 2, "value_zat": 100_000_000},
                    {"authorization": "required", "pool": "ironwood",
                     "action_index": 11, "value_zat": 0},
                ],
                "required_signatures": [
                    {"pool": "ironwood", "action_index": 11},
                    {"pool": "ironwood", "action_index": 2},
                ],
            })
        elif profile == "ordinary-public-sapling":
            review.update({
                "transaction_version": 6,
                "inputs": [
                    {"authorization": "preauthorized_dummy", "pool": "ironwood",
                     "action_index": 7, "value_zat": 0},
                    {"authorization": "required", "pool": "ironwood",
                     "action_index": 2, "value_zat": 1_000_000},
                    {"authorization": "required", "pool": "ironwood",
                     "action_index": 11, "value_zat": 0},
                ],
                "required_signatures": [
                    {"pool": "ironwood", "action_index": 11},
                    {"pool": "ironwood", "action_index": 2},
                ],
            })
        payments = [{"outputIndex": index, "role": item["role"],
                     "amountZat": item["amount_zat"], "address": item["address"],
                     "pool": item["pool"]}
                    for index, item in enumerate(outputs) if item["role"] != "owned_internal"]
        owned = [{"outputIndex": index, "role": item["role"],
                  "amountZat": item["amount_zat"], "address": item["address"],
                  "pool": item["pool"]}
                 for index, item in enumerate(outputs) if item["role"] == "owned_internal"]
        return {
            "schema": "seal.current-core-expected-review.v1", "case": profile,
            "network": "mainnet",
            "binding": binding, "review": review,
            "display": {"accountIndex": 0, "accountName": "Account 0",
                        "intent": "immediate_migration" if profile == "immediate" else "payment",
                        "amountZat": owned[0]["amountZat"] if profile == "immediate"
                        else sum(item["amountZat"] for item in payments),
                        "externalPaymentZat": external_payment, "feeZat": fee,
                        "externalDebitZat": external_debit, "payments": payments,
                        "ownedOutputs": owned},
        }

    def make_ui_capture(self, pngs: list[bytes], phase: str = "response") -> tuple[Path, str]:
        ui_root = Path(self.temporary.name) / f"ui-{phase}-{len(pngs)}"
        phase_root = ui_root / "captures" / phase
        phase_root.mkdir(parents=True)
        marker = {
            "schema": "seal.current-shared-ui-runner.v1", "syntheticOnly": True,
            "namespace": self.namespace, "runId": self.run_id, "network": "mainnet",
            "profile": "ordinary",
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
            **{key: marker[key] for key in ("namespace", "runId", "network", "profile", "pocCommit",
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
            "network": "mainnet", "profile": "ordinary", "pairingSha256": pairing_hash,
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
            "network": "mainnet", "profile": "ordinary",
            "pocCommit": "3" * 40, "pocTree": "4" * 40,
            "companionCommit": "5" * 40, "companionTree": "6" * 40,
        }))
        with self.assertRaises(FileNotFoundError):
            handoff.publish_ui_oracle(self.root, ui_root)
        pairing_hash = "7" * 64
        (self.root / "output" / "pairing-ready.json").write_text(json.dumps({
            "schema": "seal.current-shared-pairing-ready.v1",
            "namespace": self.namespace, "runId": self.run_id,
            "network": "mainnet", "profile": "ordinary", "pairingSha256": pairing_hash,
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
            "profile": "ordinary",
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
            **{key: marker[key] for key in ("namespace", "runId", "network", "profile", "pocCommit",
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
                profile="ordinary",
                poc_commit="3" * 40, poc_tree="4" * 40,
                companion_commit="5" * 40, companion_tree="6" * 40,
            )

    def test_request_rejects_non_bytes_ur_type(self) -> None:
        pairing_hash = "7" * 64
        (self.root / "output" / "pairing-ready.json").write_text(json.dumps({
            "schema": "seal.current-shared-pairing-ready.v1",
            "namespace": self.namespace, "runId": self.run_id,
            "network": "mainnet", "profile": "ordinary", "pairingSha256": pairing_hash,
        }))
        with self.assertRaisesRegex(ValueError, "invalid current request"):
            handoff.publish_request(
                self.root, request=b"current request",
                frames=["ur:zcash-sign-request/example"],
                pairing_sha256=pairing_hash,
                expected_review=self.expected_review(),
            )

    def test_expected_review_accepts_all_core_profiles_and_rejects_cross_case_data(self) -> None:
        for profile in ("ordinary", "ordinary-four-change", "ordinary-public-sapling",
                        "self", "maximum", "immediate"):
            with self.subTest(profile=profile):
                handoff._validate_expected_review(
                    self.expected_review(profile), "mainnet", profile)
        zero_change = self.expected_review("ordinary")
        zero_change["review"]["outputs"] = zero_change["review"]["outputs"][:1]
        zero_change["display"]["ownedOutputs"] = []
        handoff._validate_expected_review(zero_change, "mainnet", "ordinary")
        multiple_change = self.expected_review("ordinary")
        first_change = multiple_change["review"]["outputs"][1]
        first_change["amount_zat"] = 400_000
        second_change = {**first_change, "amount_zat": 490_000, "address": "u-change-2"}
        multiple_change["review"]["outputs"].append(second_change)
        multiple_change["display"]["ownedOutputs"] = [
            {"outputIndex": index, "role": item["role"],
             "amountZat": item["amount_zat"], "address": item["address"],
             "pool": item["pool"]}
            for index, item in enumerate(multiple_change["review"]["outputs"])
            if item["role"] == "owned_internal"
        ]
        handoff._validate_expected_review(multiple_change, "mainnet", "ordinary")
        changed = self.expected_review("self")
        changed["case"] = "ordinary"
        with self.assertRaisesRegex(ValueError, "invalid expected review"):
            handoff._validate_expected_review(changed, "mainnet", "self")
        changed = self.expected_review("maximum")
        del changed["display"]["ownedOutputs"]
        with self.assertRaises(ValueError):
            handoff._validate_expected_review(changed, "mainnet", "maximum")
        changed = self.expected_review("ordinary")
        changed["display"]["payments"][0]["outputIndex"] = False
        with self.assertRaises(ValueError):
            handoff._validate_expected_review(changed, "mainnet", "ordinary")

    def test_ordinary_four_change_rejects_shape_drift(self) -> None:
        original = self.expected_review("ordinary-four-change")
        handoff._validate_expected_review(original, "mainnet", "ordinary-four-change")

        mutations = {
            "count": lambda value: (
                value["review"]["outputs"].pop(),
                value["display"]["ownedOutputs"].pop(),
            ),
            "value": lambda value: (
                value["review"]["outputs"][0].__setitem__("amount_zat", 24_991_249),
                value["display"]["ownedOutputs"][0].__setitem__("amountZat", 24_991_249),
            ),
            "pool": lambda value: (
                value["review"]["outputs"][0].__setitem__("pool", "orchard"),
                value["display"]["ownedOutputs"][0].__setitem__("pool", "orchard"),
            ),
            "receiver": lambda value: value["review"]["outputs"][1].__setitem__(
                "receiver_kind", "sapling"),
            "role": lambda value: value["review"]["outputs"][0].__setitem__(
                "role", "owned_external_payment"),
            "fee": lambda value: (
                value["review"].__setitem__("fee_zat", 25_001),
                value["display"].__setitem__("feeZat", 25_001),
            ),
            "debit": lambda value: (
                value["review"].__setitem__("external_debit_zat", 35_001),
                value["display"].__setitem__("externalDebitZat", 35_001),
            ),
            "profile": lambda value: value.__setitem__("case", "ordinary"),
        }
        for label, mutate in mutations.items():
            with self.subTest(label=label):
                changed = copy.deepcopy(original)
                mutate(changed)
                with self.assertRaises(ValueError):
                    handoff._validate_expected_review(
                        changed, "mainnet", "ordinary-four-change")

        promoted_dummy = copy.deepcopy(original)
        promoted_dummy["review"]["required_signatures"].append(
            {"pool": "ironwood", "action_index": 7})
        with self.assertRaisesRegex(ValueError, "required signature set"):
            handoff._validate_expected_review(
                promoted_dummy, "mainnet", "ordinary-four-change")

    def test_ordinary_public_sapling_binds_projection_types_and_full_required_set(self) -> None:
        original = self.expected_review("ordinary-public-sapling")
        handoff._validate_expected_review(
            original, "mainnet", "ordinary-public-sapling")

        mutations = {
            "host-only-display-address": lambda value: value["display"]["payments"][0]
                .__setitem__("address", "zs1hostsummarymustnotreplaceoracleprojection"),
            "owned-external-payment": lambda value: (
                value["review"]["outputs"][0].__setitem__(
                    "role", "owned_external_payment"),
                value["display"]["payments"][0].__setitem__(
                    "role", "owned_external_payment"),
            ),
            "payment-pool": lambda value: (
                value["review"]["outputs"][0].__setitem__("pool", "ironwood"),
                value["display"]["payments"][0].__setitem__("pool", "ironwood"),
            ),
            "payment-address-kind": lambda value: value["review"]["outputs"][0]
                .__setitem__("address_kind", "unified"),
            "payment-receiver-kind": lambda value: value["review"]["outputs"][0]
                .__setitem__("receiver_kind", "orchard"),
            "internal-sapling-change": lambda value: (
                value["review"]["outputs"][1].__setitem__("pool", "sapling"),
                value["display"]["ownedOutputs"][0].__setitem__("pool", "sapling"),
            ),
            "zero-valued-change": lambda value: (
                value["review"]["outputs"][1].__setitem__("amount_zat", 0),
                value["display"]["ownedOutputs"][0].__setitem__("amountZat", 0),
            ),
            "boolean-fee": lambda value: (
                value["review"].__setitem__("fee_zat", True),
                value["display"].__setitem__("feeZat", True),
            ),
            "boolean-version": lambda value: value["review"].__setitem__(
                "transaction_version", True),
            "missing-zero-required-signature": lambda value: value["review"]
                ["required_signatures"].pop(0),
            "seventh-binding-field": lambda value: value["binding"].__setitem__(
                "contextHash", "7" * 64),
        }
        for label, mutate in mutations.items():
            with self.subTest(label=label):
                changed = copy.deepcopy(original)
                mutate(changed)
                with self.assertRaises(ValueError):
                    handoff._validate_expected_review(
                        changed, "mainnet", "ordinary-public-sapling")

    def test_each_core_profile_is_bound_from_launch_through_request_handoff(self) -> None:
        repository = Path(__file__).resolve().parents[3]
        request = (repository / "fixtures/native-vault/request.cbor").read_bytes()
        frames = json.loads(
            (repository / "fixtures/native-vault/request-frames.json").read_bytes())["frames"]
        for index, profile in enumerate((
                "ordinary", "ordinary-four-change", "ordinary-public-sapling",
                "self", "maximum", "immediate")):
            with self.subTest(profile=profile):
                root = Path(self.temporary.name) / f"profile-{profile}"
                namespace = f"{index + 7:x}" * 32
                handoff.prepare(
                    root, namespace=namespace, run_id=self.run_id, network="mainnet",
                    profile=profile, poc_commit="3" * 40, poc_tree="4" * 40,
                    companion_commit="5" * 40, companion_tree="6" * 40)
                pairing_hash = f"{index + 7:x}" * 64
                (root / "output/pairing-ready.json").write_text(json.dumps({
                    "schema": "seal.current-shared-pairing-ready.v1",
                    "namespace": namespace, "runId": self.run_id, "network": "mainnet",
                    "profile": profile, "pairingSha256": pairing_hash,
                }))
                handoff.publish_request(
                    root, request=request, frames=frames, pairing_sha256=pairing_hash,
                    expected_review=self.expected_review(profile))
                published = json.loads((root / "input/handoff.json").read_bytes())
                self.assertEqual(published["profile"], profile)
                self.assertEqual(published["expectedReview"]["case"], profile)

    def make_response_receipt(self) -> tuple[Path, Path, str, dict]:
        input_dir, output_dir = self.root / "input", self.root / "output"
        (input_dir / "handoff.json").write_text(json.dumps({"requestSha256": "8" * 64}))
        response_hash = hashlib.sha256(b"canonical response").hexdigest()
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
        pngs = [b"\x89PNG\r\n\x1a\n" + bytes([index]) for index in range(3)]
        ui_root, capture_receipt_hash = self.make_ui_capture(pngs)
        launch = json.loads((input_dir / "launch.json").read_bytes())
        operation_id = "01234567-89ab-cdef-0123-456789abcdef"
        receipt = {
            **launch, "schema": "vizor.current-shared-native-response-received.v1",
            "operationId": operation_id, "requestSha256": "8" * 64,
            "responseSha256": response_hash, "responseDigestSource": "root-pixel-sdk",
            "captureReceiptSha256": capture_receipt_hash, "frameCount": 3,
            "orderedFrames": [{"index": index,
                               "pngSha256": hashlib.sha256(pngs[index]).hexdigest(),
                               "matrixSha256": str(index + 1) * 64}
                              for index in range(3)],
            "nativeStatus": "received", "uniqueFragments": 0, "expectedFragments": 0,
            "responseCalls": 3, "checkpointCallsAtReceipt": 0,
            "scannerRetired": True, "receiptReminderObserved": True,
        }
        native = Path(self.temporary.name) / "native-response-received.json"
        native.write_text(json.dumps(receipt))
        return ui_root, native, operation_id, receipt

    def test_response_ack_binds_production_receipt_source_and_external_pixel_witness(self) -> None:
        ui_root, native, operation_id, original = self.make_response_receipt()
        handoff.publish_response_consumed(
            self.root, native_receipt_path=native,
            expected_operation_id=operation_id, ui_runner_root=ui_root)
        input_dir = self.root / "input"
        receipt = json.loads((input_dir / "response-consumed.json").read_bytes())
        self.assertEqual(receipt["schema"], "seal.current-shared-response-consumed.v2")
        self.assertEqual(receipt["requestSha256"], "8" * 64)
        self.assertEqual(receipt["responseSha256"], original["responseSha256"])
        self.assertEqual(receipt["nativeReceiptSha256"], hashlib.sha256(native.read_bytes()).hexdigest())
        self.assertEqual(receipt["operationId"], operation_id)
        self.assertEqual(receipt["frameCount"], 3)
        self.assertEqual(receipt["companionCommit"], "5" * 40)
        self.assertEqual(receipt["captureReceiptSha256"], original["captureReceiptSha256"])
        self.assertFalse((input_dir / "decoded-response.cbor").exists())
        self.assertFalse((input_dir / "decoded-frames.json").exists())
        with self.assertRaises(FileExistsError):
            handoff.publish_response_consumed(
                self.root, native_receipt_path=native,
                expected_operation_id=operation_id, ui_runner_root=ui_root)

    def test_response_ack_rejects_substituted_owner_source_progress_or_pixel_witness(self) -> None:
        ui_root, native, operation_id, original = self.make_response_receipt()
        mutations = [
            {"operationId": "11234567-89ab-cdef-0123-456789abcdef"},
            {"companionCommit": "7" * 40}, {"network": "testnet"},
            {"requestSha256": "9" * 64}, {"responseSha256": "9" * 64},
            {"responseDigestSource": "native"}, {"nativeStatus": "pending"},
            {"uniqueFragments": True}, {"expectedFragments": 1},
            {"checkpointCallsAtReceipt": 1}, {"responseCalls": False},
            {"scannerRetired": False}, {"receiptReminderObserved": False},
            {"captureReceiptSha256": "9" * 64}, {"frameCount": True},
            {"beforeProof": True},
        ]
        changed = json.loads(json.dumps(original["orderedFrames"]))
        changed[1]["matrixSha256"] = "9" * 64
        mutations.append({"orderedFrames": changed})
        changed = json.loads(json.dumps(original["orderedFrames"]))
        changed[1]["pngSha256"] = "9" * 64
        mutations.append({"orderedFrames": changed})
        for mutation in mutations:
            with self.subTest(mutation=mutation):
                native.write_text(json.dumps({**original, **mutation}))
                with self.assertRaises(ValueError):
                    handoff.publish_response_consumed(
                        self.root, native_receipt_path=native,
                        expected_operation_id=operation_id, ui_runner_root=ui_root)
                self.assertFalse((self.root / "input/response-consumed.json").exists())
                self.assertFalse((self.root / "input/native-response-received.json").exists())

    def test_secure_reader_rejects_symlinked_input(self) -> None:
        source = Path(self.temporary.name) / "source"
        source.write_bytes(b"value")
        linked = Path(self.temporary.name) / "linked"
        linked.symlink_to(source)
        with self.assertRaises(OSError):
            handoff._read_bounded_regular(linked, 1024)


if __name__ == "__main__":
    unittest.main()
