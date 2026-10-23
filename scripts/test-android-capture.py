#!/usr/bin/env python3
"""Reject incomplete or substituted instrumentation capture packets."""
import base64
import copy
import json
from pathlib import Path
import runpy
import tempfile
import unittest
import warnings
import zipfile

lane = runpy.run_path(str(Path(__file__).with_name("verify-android-recovery.py")))
decode = lane["decode_capture_packets"]
verify_compiled_account_asset = lane["verify_compiled_account_asset"]


def packet_lines(payload):
    encoded = base64.b64encode(payload).decode()
    parts = [encoded[i:i + 32768] for i in range(0, len(encoded), 32768)]
    return [f"INSTRUMENTATION_STATUS: accountQr1Part={i}/{len(parts)}:{part}" for i, part in enumerate(parts)]


class CapturePacketsTest(unittest.TestCase):
    def setUp(self):
        self.payload = b"\x89PNG\r\n\x1a\n" + bytes(range(256)) * 160
        self.lines = packet_lines(self.payload)

    def test_exact_ordered_capture_is_recovered(self):
        self.assertEqual(decode("\n".join(self.lines), 1), self.payload)

    def test_response_capture_has_a_distinct_packet_namespace(self):
        response = [line.replace("accountQr1Part", "signedResponseQr1Part") for line in self.lines]
        combined = "\n".join(self.lines + response)
        self.assertEqual(decode(combined, 1, "signedResponseQr"), self.payload)
        with self.assertRaises(RuntimeError):
            decode("\n".join(self.lines), 1, "signedResponseQr")

    def test_missing_reordered_duplicate_and_wrong_frame_packets_fail(self):
        for lines in [[], self.lines[:-1], list(reversed(self.lines)), self.lines + self.lines[:1],
                      [line.replace("accountQr1Part", "accountQr2Part") for line in self.lines]]:
            with self.subTest(lines=len(lines)), self.assertRaises((RuntimeError, ValueError)):
                decode("\n".join(lines), 1)

    def test_malformed_count_base64_and_oversized_packet_fail(self):
        for lines in [[line.replace("/2:", "/3:") for line in self.lines],
                      ["INSTRUMENTATION_STATUS: accountQr1Part=0/1:A"],
                      ["INSTRUMENTATION_STATUS: accountQr1Part=0/1:" + "A" * 32769],
                      [self.lines[0]] * 385]:
            with self.subTest(lines=len(lines)), self.assertRaises((RuntimeError, ValueError)):
                decode("\n".join(lines), 1)

    def test_non_png_capture_fails(self):
        with self.assertRaises(RuntimeError):
            decode("\n".join(packet_lines(b"untrusted capture")), 1)

    def test_changed_source_or_head_cannot_publish_passing_evidence(self):
        source = lane["source_identity"]()
        head = lane["run"](["git", "rev-parse", "HEAD"]).strip()
        lane["verify_sources"](source, head)
        changed = {**source, "app/lib/ui/shared_request_screen.dart": "0" * 64}
        for snapshot, revision in ((changed, head), (source, "0" * 40)):
            with self.subTest(revision=revision), self.assertRaises(RuntimeError):
                lane["verify_sources"](snapshot, revision)


class CompiledAccountAssetTest(unittest.TestCase):
    def test_exact_single_generated_asset_is_accepted(self):
        with tempfile.TemporaryDirectory() as directory:
            apk = Path(directory) / "app.apk"
            with zipfile.ZipFile(apk, "w") as archive:
                archive.writestr(
                    "assets/native-vault/compiled-account-export.cbor",
                    b"compiled-kind-one",
                )
            verify_compiled_account_asset(apk, b"compiled-kind-one")

    def test_missing_duplicate_substituted_or_historical_asset_fails(self):
        historical = (Path(__file__).resolve().parents[1] /
                      "fixtures/native-vault/account-export.cbor").read_bytes()
        with tempfile.TemporaryDirectory() as directory:
            for name, entries, expected in (
                ("missing", [], b"compiled-kind-one"),
                ("substituted", [b"other"], b"compiled-kind-one"),
                ("historical", [historical], historical),
                ("duplicate", [b"compiled-kind-one", b"compiled-kind-one"], b"compiled-kind-one"),
            ):
                apk = Path(directory) / f"{name}.apk"
                with warnings.catch_warnings():
                    warnings.simplefilter("ignore", UserWarning)
                    with zipfile.ZipFile(apk, "w") as archive:
                        for payload in entries:
                            archive.writestr(
                                "assets/native-vault/compiled-account-export.cbor",
                                payload,
                            )
                with self.subTest(name=name), self.assertRaises(RuntimeError):
                    verify_compiled_account_asset(apk, expected)


class BasicAuthenticationEvidenceTest(unittest.TestCase):
    sources = [
        # Pairing and address verification are keyless. Only the phrase lane
        # authenticates after the basic-flow evidence reset: denial, hide,
        # Back, background and callback isolation.
        "deny", "allow", "allow", "allow", "allow",
    ]

    def raw(self, sources=None, protected_reads=None):
        sources = self.sources if sources is None else sources
        events = []
        for sequence, source in enumerate(sources, start=1):
            events += [
                {"sequence": sequence, "event": "presented"},
                {"sequence": sequence, "event": "resolved", "source": source},
            ]
        protected_reads = len(sources) if protected_reads is None else protected_reads
        return (
            "INSTRUMENTATION_RESULT: flutterBasicAuthenticationEvents="
            + json.dumps(events, separators=(",", ":"))
            + f"\nINSTRUMENTATION_RESULT: flutterBasicProtectedReads={protected_reads}"
        )

    def test_exact_basic_authentication_ownership_is_accepted(self):
        self.assertEqual(len(lane["verify_basic_authentication_events"](self.raw())), 10)

    def test_missing_extra_reordered_substituted_or_duplicate_evidence_fails(self):
        valid = self.raw()
        reordered = self.sources.copy()
        reordered[0], reordered[1] = reordered[1], reordered[0]
        for changed in (
            self.raw(self.sources[:2] + self.sources[3:]),
            self.raw(self.sources[:3] + ["allow"] + self.sources[3:]),
            self.raw(["deny", "allow", "allow"] + self.sources),
            self.raw(["deny", "allow", "allow", "deny", "allow", "allow", "allow"] + self.sources),
            self.raw(reordered),
            valid.replace('"source":"deny"', '"source":"allow"', 1),
            valid.replace('"sequence":2', '"sequence":1', 1),
            self.raw(protected_reads=4),
            valid.splitlines()[0],
            valid + "\n" + valid.splitlines()[0],
        ):
            with self.subTest(changed=changed[-80:]), self.assertRaises(RuntimeError):
                lane["verify_basic_authentication_events"](changed)


class RequestEvidenceTest(unittest.TestCase):
    def setUp(self):
        root = Path(__file__).resolve().parents[1]
        review = json.loads((root / "fixtures/native-vault/review.json").read_text())
        manifest = json.loads((root / "fixtures/native-vault/manifest.json").read_text())
        self.captures = []
        for index in (1, 2):
            handle = f"{index:064x}"
            final = {"ok": True, "handle": handle, "review": copy.deepcopy(review),
                     "requestDigest": manifest["request_digest"], "reviewHash": manifest["review_hash"],
                     "effectHash": manifest["effect_hash"]}
            self.captures.append({"handle": handle, "responses": [
                {"ok": True, "handle": handle, "status": "incomplete", "uniqueFragments": 1, "expectedFragments": 2}, final], "final": final})

    def verify(self, captures):
        return lane["verify_request_captures"](
            "INSTRUMENTATION_RESULT: flutterReviewCaptures=" + json.dumps(captures))

    def test_exact_bound_reviews_and_fresh_replacement_are_accepted(self):
        self.assertEqual(self.verify(self.captures), self.captures)

    def test_stale_substituted_partial_or_relabelled_evidence_fails(self):
        def reused(c): c[1] = copy.deepcopy(c[0])
        def wrong_source(c): c[0]["responses"][0]["handle"] = "0" * 64
        def bad_binding(c): c[0]["final"]["reviewHash"] = "0" * 64
        def wrong_amount(c): c[0]["final"]["review"]["fee_zat"] += 1
        def wrong_type(c): c[0]["final"]["review"]["action_count"] = 2.0
        def partial(c): c[0]["responses"].pop()
        def missing(c): c.pop()
        def premature(c): c[0]["responses"][0]["review"] = c[0]["final"]["review"]
        def wrong_progress_type(c): c[0]["responses"][0]["uniqueFragments"] = True
        def missing_count(c): c[0]["responses"][0].pop("expectedFragments")
        def changed_count(c):
            progress = copy.deepcopy(c[0]["responses"][0])
            progress["expectedFragments"] = 3
            c[0]["responses"].insert(1, progress)
        def regressed(c):
            c[0]["responses"][0]["uniqueFragments"] = 2
            progress = copy.deepcopy(c[0]["responses"][0])
            progress["uniqueFragments"] = 1
            c[0]["responses"].insert(1, progress)
        def extra_final(c): c[0]["final"]["untrusted"] = True
        for mutate in (reused, wrong_source, bad_binding, wrong_amount, wrong_type, partial, missing, premature,
                       wrong_progress_type, missing_count, changed_count, regressed, extra_final):
            captures = copy.deepcopy(self.captures)
            mutate(captures)
            with self.subTest(mutation=mutate.__name__), self.assertRaises(RuntimeError):
                self.verify(captures)

    def test_missing_and_oversized_native_review_packets_fail(self):
        for raw in ("", "INSTRUMENTATION_RESULT: flutterReviewCaptures=" + "x" * (256 * 1024 + 1)):
            with self.assertRaises(RuntimeError):
                lane["verify_request_captures"](raw)


class ResponseChromeEvidenceTest(unittest.TestCase):
    def raw(self, namespace="Ordinary", expected=True, observed=True):
        fields = {
            "StatusContrastRequired": True, "StatusContrastPassed": True,
            "ExpectedLightStatusBars": expected,
            **{f"{phase}LightStatusBars": observed
               for phase in ("BeforeCapture", "DuringCapture", "AfterCapture")},
        }
        return "\n".join(f"INSTRUMENTATION_RESULT: flutter{namespace}Response{field}={str(value).lower()}"
                         for field, value in fields.items())

    def test_all_fixed_profiles_retain_separate_contrast_evidence(self):
        for namespace, profile in (("Ordinary", "ordinary_send_v1"),
                                   ("MultipleRecipient", "multiple_recipient_v1"),
                                   ("IndependentBatch", "independent_transaction_batch_v1")):
            for light in (True, False):
                with self.subTest(profile=profile, light=light):
                    evidence = lane["verify_response_chrome"](self.raw(namespace, light, light), profile)
                    self.assertEqual(evidence["profile"], profile)
                    self.assertIs(evidence["statusContrastPassed"], True)
                    self.assertIs(evidence["expectedLightStatusBars"], light)
                    self.assertEqual(evidence["lightStatusBars"], {
                        phase: light for phase in ("beforeCapture", "duringCapture", "afterCapture")})

    def test_controller_mismatch_is_retained_as_observation(self):
        evidence = lane["verify_response_chrome"](self.raw(observed=False))
        self.assertIs(evidence["expectedLightStatusBars"], True)
        self.assertEqual(set(evidence["lightStatusBars"].values()), {False})

    def test_missing_false_malformed_or_duplicate_contrast_cannot_pass(self):
        raw = self.raw()
        for field in ("StatusContrastRequired", "StatusContrastPassed"):
            key = f"INSTRUMENTATION_RESULT: flutterOrdinaryResponse{field}="
            for replacement in ("false", "True", "1", "true extra", ""):
                with self.subTest(field=field, value=replacement), self.assertRaises(RuntimeError):
                    lane["verify_response_chrome"](raw.replace(key + "true", key + replacement))
            with self.subTest(field=field, duplicate=True), self.assertRaises(RuntimeError):
                lane["verify_response_chrome"](raw + "\n" + key + "true")
        with self.assertRaises(RuntimeError):
            lane["verify_response_chrome"]("")

    def test_missing_or_ambiguous_appearance_observation_fails(self):
        lines = self.raw().splitlines()
        for index in range(2, len(lines)):
            with self.subTest(index=index, missing=True), self.assertRaises(RuntimeError):
                lane["verify_response_chrome"]("\n".join(lines[:index] + lines[index + 1:]))
            with self.subTest(index=index, duplicate=True), self.assertRaises(RuntimeError):
                lane["verify_response_chrome"]("\n".join(lines + [lines[index]]))

    def test_other_profile_cannot_substitute_for_ordinary(self):
        with self.assertRaises(RuntimeError):
            lane["verify_response_chrome"](self.raw("MultipleRecipient"))
        with self.assertRaises(RuntimeError):
            lane["verify_response_chrome"](self.raw(), "unsupported")

    def test_combined_profile_observations_do_not_overwrite_each_other(self):
        raw = self.raw() + "\n" + self.raw("MultipleRecipient", False, False)
        ordinary = lane["verify_response_chrome"](raw)
        recipient = lane["verify_response_chrome"](raw, "multiple_recipient_v1")
        self.assertIs(ordinary["lightStatusBars"]["afterCapture"], True)
        self.assertIs(recipient["lightStatusBars"]["afterCapture"], False)


if __name__ == "__main__":
    unittest.main()
