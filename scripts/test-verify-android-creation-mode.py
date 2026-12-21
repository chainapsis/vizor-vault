#!/usr/bin/env python3
"""Host tests for the Android creation-mode evidence verifier."""
import base64
import copy
import io
import json
from pathlib import Path
import runpy
import tempfile
import unittest
from unittest import mock
import warnings
import zipfile


lane = runpy.run_path(str(Path(__file__).with_name("verify-android-creation-mode.py")))


def phase_value(phase):
    final, present, restores, commits, rotated = {
        "create": ("locked", True, 0, 1, False),
        "relaunch": ("empty", True, 0, 0, False),
        "restore": ("locked", True, 1, 1, True),
    }[phase]
    return {
        "schema": "vault.android-creation-mode.phase.v2",
        "phase": phase,
        "syntheticOnly": True,
        "pid": 123,
        "qrFrames": 3,
        "finalInventory": final,
        "filesPresent": present,
        "creationModeLaunch": 1,
        "nativePublicDraftRestore": restores,
        "nativeProductionCreate": 1 if phase == "create" else 0,
        "storeCommit": commits,
        "rotatedAddressOwnership": rotated,
        "backupChallengePositions": list(range(1, 25)) if phase == "create" else [],
    }


def raw_phase(phase, value=None):
    value = phase_value(phase) if value is None else value
    return "INSTRUMENTATION_RESULT: creationModeEvidence=" + json.dumps(value, separators=(",", ":")) + "\nINSTRUMENTATION_CODE: -1\n"


class PhaseEvidenceTests(unittest.TestCase):
    def test_duplicate_phase_receipts_are_ambiguous(self):
        with self.assertRaisesRegex(RuntimeError, "ambiguous"):
            lane["parse_phase"](raw_phase("create") * 2, "create")

    def test_exact_phase_contracts_pass(self):
        for phase in lane["PHASES"]:
            with self.subTest(phase=phase):
                self.assertEqual(lane["parse_phase"](raw_phase(phase), phase)["phase"], phase)

    def test_changed_missing_extra_or_failed_evidence_is_rejected(self):
        base = phase_value("create")
        mutations = []
        for key, replacement in (
            ("phase", "restore"), ("syntheticOnly", False), ("pid", 0),
            ("qrFrames", 0), ("qrFrames", 7), ("nativeProductionCreate", 0),
            ("nativePublicDraftRestore", 1), ("storeCommit", 0),
            ("filesPresent", False), ("finalInventory", "empty"),
            ("rotatedAddressOwnership", True),
        ):
            value = copy.deepcopy(base)
            value[key] = replacement
            mutations.append(raw_phase("create", value))
        missing = copy.deepcopy(base)
        missing.pop("storeCommit")
        extra = {**base, "secret": "forbidden"}
        mutations += [raw_phase("create", missing), raw_phase("create", extra), raw_phase("create").replace("-1", "0")]
        for raw in mutations:
            with self.subTest(raw=raw[-120:]), self.assertRaises((RuntimeError, ValueError)):
                lane["parse_phase"](raw, "create")

    def test_booleans_cannot_substitute_for_integer_counters(self):
        for field in (
            "pid", "qrFrames", "creationModeLaunch", "nativePublicDraftRestore",
            "nativeProductionCreate", "storeCommit",
        ):
            value = phase_value("create")
            value[field] = True
            with self.subTest(field=field), self.assertRaises(RuntimeError):
                lane["parse_phase"](raw_phase("create", value), "create")

    def test_non_booleans_cannot_substitute_for_boolean_evidence(self):
        for field in ("filesPresent", "rotatedAddressOwnership"):
            value = phase_value("create")
            value[field] = 1
            with self.subTest(field=field), self.assertRaises(RuntimeError):
                lane["parse_phase"](raw_phase("create", value), "create")

    def test_backup_positions_are_all_24_in_order(self):
        tail = list(range(2, 25))
        for positions in ([], [1, 2, 24], list(range(1, 24)), [True, *tail],
                          [1.0, *tail], [2, *tail], [25, *tail], [2, 1, *tail[1:]]):
            value = phase_value("create")
            value["backupChallengePositions"] = positions
            with self.subTest(positions=positions), self.assertRaises(RuntimeError):
                lane["parse_phase"](raw_phase("create", value), "create")
        relaunch = phase_value("relaunch")
        relaunch["backupChallengePositions"] = [1, 2, 3]
        with self.assertRaises(RuntimeError):
            lane["parse_phase"](raw_phase("relaunch", relaunch), "relaunch")


class CurrentAccountEvidenceTests(unittest.TestCase):
    def test_export_is_one_bounded_base64_packet(self):
        account = b"public canonical account placeholder"
        line = "INSTRUMENTATION_STATUS: creationAccountExport=" + base64.b64encode(account).decode()
        self.assertEqual(lane["parse_account_export"](line), account)
        for raw in ("", line + "\n" + line, line.replace("=cH", "=!H"),
                    "INSTRUMENTATION_STATUS: creationAccountExport=" + base64.b64encode(bytes(4097)).decode()):
            with self.subTest(raw=raw[:60]), self.assertRaises((RuntimeError, ValueError)):
                lane["parse_account_export"](raw)

    def test_restart_and_restore_have_distinct_identity_and_exact_oracles(self):
        public = (Path(__file__).resolve().parents[1] / "fixtures/native-vault/account-export.cbor").read_bytes()
        def named(identity, name):
            raw = name.encode()
            return b"\xa6" + identity[1:] + b"\x15" + bytes([0x60 + len(raw)]) + raw
        generated = named(public, "Moonlit Envoy")
        restored = named(public, "Valiant Pioneer")
        lane["verify_phase_account"]("create", generated, public, None, "Moonlit Envoy")
        lane["verify_phase_account"]("relaunch", generated, public, generated, "Moonlit Envoy")
        lane["verify_phase_account"]("restore", restored, public, generated, "Valiant Pioneer")
        foreign = bytearray(public)
        foreign[foreign.index(bytes([4, 0x58, 0x20])) + 3] ^= 1
        for phase, account, created, name in (
            ("relaunch", restored, generated, "Valiant Pioneer"),
            ("relaunch", generated, None, "Moonlit Envoy"),
            ("restore", named(bytes(foreign), "Moonlit Envoy"), generated, "Moonlit Envoy"),
            ("restore", restored, generated, "Wrong name"),
            ("create", public, None, "Moonlit Envoy"),
            ("unknown", generated, generated, "Moonlit Envoy"),
        ):
            with self.subTest(phase=phase), self.assertRaises(RuntimeError):
                lane["verify_phase_account"](phase, account, public, created, name)

    def test_selected_name_is_one_independent_bounded_packet(self):
        raw = "INSTRUMENTATION_STATUS: creationAccountName=" + base64.b64encode(b"Moonlit Envoy").decode()
        self.assertEqual(lane["parse_account_name"](raw), "Moonlit Envoy")
        for invalid in ("", raw + "\n" + raw, raw.replace("TW9v", "!W9v"),
                        "INSTRUMENTATION_STATUS: creationAccountName=" + base64.b64encode(bytes(65)).decode()):
            with self.subTest(raw=invalid), self.assertRaises((RuntimeError, ValueError)):
                lane["parse_account_name"](invalid)


class CapturePacketTests(unittest.TestCase):
    def packets(self, payload, phase="create", frame=1):
        encoded = base64.b64encode(payload).decode()
        parts = [encoded[index:index + 32768] for index in range(0, len(encoded), 32768)]
        key = f"creation{phase.capitalize()}Qr{frame}Part"
        return [f"INSTRUMENTATION_STATUS: {key}={index}/{len(parts)}:{part}" for index, part in enumerate(parts)]

    def test_exact_bounded_png_is_reassembled(self):
        png = b"\x89PNG\r\n\x1a\n" + bytes(range(256)) * 200
        self.assertEqual(lane["decode_capture_packets"]("\n".join(self.packets(png)), "create", 1), png)

    def test_all_six_bounded_account_frames_are_accepted(self):
        png = b"\x89PNG\r\n\x1a\nfixture"
        for frame in range(1, 7):
            with self.subTest(frame=frame):
                self.assertEqual(
                    lane["decode_capture_packets"]("\n".join(self.packets(png, frame=frame)), "create", frame),
                    png,
                )
        with self.assertRaises(ValueError):
            lane["decode_capture_packets"]("", "create", 7)

    def test_missing_duplicate_reordered_wrong_or_non_png_packets_fail(self):
        png = b"\x89PNG\r\n\x1a\n" + bytes(range(256)) * 200
        packets = self.packets(png)
        cases = [[], packets[:-1], list(reversed(packets)), packets + packets[:1],
                 [line.replace("creationCreateQr1Part", "creationRestoreQr1Part") for line in packets],
                 self.packets(b"not png")]
        for changed in cases:
            with self.subTest(parts=len(changed)), self.assertRaises((RuntimeError, ValueError)):
                lane["decode_capture_packets"]("\n".join(changed), "create", 1)


class ArtifactBoundaryTests(unittest.TestCase):
    def test_expected_source_boundary_is_present(self):
        lane["verify_source_boundary"]()

    def test_creation_factory_requires_real_confirmation_and_native_only_relay(self):
        original_root = lane["verify_source_boundary"].__globals__["ROOT"]
        with tempfile.TemporaryDirectory() as directory:
            fixture_root = Path(directory)
            paths = [lane["MAIN_SOURCE"], lane["E2E_SOURCE"], lane["INSTRUMENTATION_SOURCE"], *lane["SETUP_SOURCES"],
                     "app/android/app/build.gradle.kts"]
            for name in paths:
                destination = fixture_root / name
                destination.parent.mkdir(parents=True, exist_ok=True)
                destination.write_text((original_root / name).read_text())
            with mock.patch.dict(lane["verify_source_boundary"].__globals__, ROOT=fixture_root):
                lane["verify_source_boundary"]()
                for name, tokens in lane["SETUP_SOURCES"].items():
                    target = fixture_root / name
                    original = target.read_text()
                    for token in tokens:
                        with self.subTest(source=name, missing=token), self.assertRaises(RuntimeError):
                            target.write_text(original.replace(token, ""))
                            lane["verify_source_boundary"]()
                    target.write_text(original)
                main = fixture_root / lane["MAIN_SOURCE"]
                original = main.read_text()
                with self.assertRaises(RuntimeError):
                    main.write_text(original + "\nfun createRecoveryNative() {}")
                    lane["verify_source_boundary"]()
                main.write_text(original)
            adapter = fixture_root / lane["E2E_SOURCE"]
            source = adapter.read_text()
            # Removing the native-only relay or replacing generated creation by
            # restore must fail instead of faking a generated backup proof.
            for changed in (
                source.replace("direct.create().also", "direct.restore(ByteArray(48)).also"),
                source.replace("return generatedWordRelay.wrap(object", "return object"),
            ):
                adapter.write_text(changed)
                with mock.patch.dict(lane["verify_source_boundary"].__globals__, ROOT=fixture_root):
                    with self.assertRaises(RuntimeError):
                        lane["verify_source_boundary"]()

    def test_test_symbols_are_confined_to_excluded_artifacts(self):
        lane["verify_apk_bytes"](
            b"vaultCreationMode nativePublicDraftRestores",
            b"CreationModeInstrumentation",
            b"production shaped bytes",
        )
        for values in (
            (b"vaultCreationMode nativePublicDraftRestores", b"missing", b"production shaped bytes"),
            (b"vaultCreationMode nativePublicDraftRestores", b"CreationModeInstrumentation", b"vaultCreationMode"),
            (b"CreationModeInstrumentation vaultCreationMode nativePublicDraftRestores", b"CreationModeInstrumentation", b"production"),
        ):
            with self.subTest(values=values), self.assertRaises(RuntimeError):
                lane["verify_apk_bytes"](*values)

    def test_manifest_selects_only_creation_mode_runner(self):
        creation = '''
    E: instrumentation (line=9)
      A: android:name(0x01010003)="com.keplr.vizor.vault.CreationModeInstrumentation" (Raw: "com.keplr.vizor.vault.CreationModeInstrumentation")
'''
        lane["verify_creation_instrumentation_manifest"](creation)
        for changed in (
            creation.replace("CreationModeInstrumentation", "RecoveryInstrumentation"),
            creation + creation,
            "",
        ):
            with self.subTest(changed=changed), self.assertRaises(RuntimeError):
                lane["verify_creation_instrumentation_manifest"](changed)

    def test_compiled_account_asset_must_match_exactly_once(self):
        expected = b"public compiled account"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            good = root / "good.apk"
            with zipfile.ZipFile(good, "w") as archive:
                archive.writestr("assets/native-vault/compiled-account-export.cbor", expected)
            lane["verify_compiled_account"](good, expected)
            for name, entries in (
                ("missing", []), ("changed", [b"changed"]), ("duplicate", [expected, expected]),
            ):
                apk = root / f"{name}.apk"
                with warnings.catch_warnings():
                    warnings.simplefilter("ignore", UserWarning)
                    with zipfile.ZipFile(apk, "w") as archive:
                        for entry in entries:
                            archive.writestr("assets/native-vault/compiled-account-export.cbor", entry)
                with self.subTest(name=name), self.assertRaises(RuntimeError):
                    lane["verify_compiled_account"](apk, expected)

    def test_receive_address_asset_must_match_public_vectors(self):
        root = Path(__file__).resolve().parents[1]
        source = json.loads((root / "fixtures/native-vault/receive-addresses.json").read_text())
        expected = {
            "schema": "vault.receive-qr-decoded.v1",
            "syntheticOnly": True,
            "decoder": "macOS Vision QR software raster",
            "cases": source["cases"],
        }
        with tempfile.TemporaryDirectory() as directory:
            apk = Path(directory) / "fixture.apk"
            with zipfile.ZipFile(apk, "w") as archive:
                archive.writestr("assets/native-vault/receive-qr-decoded.json", json.dumps(expected))
            self.assertTrue(lane["verify_receive_address_asset"](apk))
            expected["cases"] = expected["cases"][1:]
            with zipfile.ZipFile(apk, "w") as archive:
                archive.writestr("assets/native-vault/receive-qr-decoded.json", json.dumps(expected))
            with self.assertRaises(RuntimeError):
                lane["verify_receive_address_asset"](apk)

    def test_apk_entries_are_scanned_after_zip_decompression(self):
        with tempfile.TemporaryDirectory() as directory:
            apk = Path(directory) / "fixture.apk"
            with zipfile.ZipFile(apk, "w", compression=zipfile.ZIP_DEFLATED) as archive:
                archive.writestr("classes.dex", b"prefix CreationModeInstrumentation suffix")
            self.assertIn(b"CreationModeInstrumentation", lane["unpacked_apk_bytes"](apk))


if __name__ == "__main__":
    unittest.main()
