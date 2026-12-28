"""Mutation tests for the production channel contract, including python -O."""
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
import runpy
import unittest

contract = runpy.run_path(str(Path(__file__).with_name("check-channel-contracts.py")))


class ChannelContracts(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.sources = [contract["sources"](contract[platform], extension)
                       for platform, extension in (("DART", "dart"), ("KOTLIN", "kt"), ("SWIFT", "swift"))]

    def mutated(self, index, owner, before, after):
        files = [group.copy() for group in self.sources]
        self.assertIn(before, files[index][owner])
        files[index][owner] = files[index][owner].replace(before, after)
        with self.assertRaises(ValueError):
            contract["check"](*files)

    def test_forwarder_requires_whole_literal(self):
        self.mutated(0, "auto_lock_client.dart", "'autoLockRead'", "'autoLockRead' + suffix")

    def test_dead_handler_functions(self):
        for body in ('when (call.method) {\n"probeCapabilities" -> Unit\n}',
                     'if (call.method == "probeCapabilities") return'):
            files = [group.copy() for group in self.sources]
            name = "VaultObservationChannel.kt"
            files[1][name] = files[1][name].replace('"probeCapabilities" ->', '"other" ->') + (
                '\nfun unused(call: MethodCall) { ' + body + ' }')
            with self.assertRaises(ValueError):
                contract["check"](*files)

    def test_nested_condition_cannot_supply_a_top_level_dispatch(self):
        for label in ('switch call.method {\ncase "unused": break\n}',
                      'if call.method == "unused" { return }'):
            source = 'func handle(_ call: FlutterMethodCall) { if false { ' + label + ' } }'
            self.assertNotIn("unused", contract["handlers"](source, "NativeBridge.swift"))

    def test_channel_registration_swap(self):
        files = [group.copy() for group in self.sources]
        files[1]["MainActivity.kt"] = files[1]["MainActivity.kt"].replace(
            ", CAMERA_CHANNEL_NAME)", ", TEMP)").replace(", CHANNEL_NAME)", ", CAMERA_CHANNEL_NAME)").replace(
            ", TEMP)", ", CHANNEL_NAME)")
        with self.assertRaises(ValueError):
            contract["check"](*files)

    def test_comment_marker_inside_string(self):
        text = 'const link = "https://example.org"; ch.invokeMethod("extra"); // end'
        self.assertEqual(list(contract["arguments"](contract["strip_comments"](text, "dart"))), ['"extra"'])

    def test_current_sources(self):
        with redirect_stdout(StringIO()) as summary:
            contract["check"](*self.sources)
        self.assertRegex(summary.getvalue(), r"^Verified [1-9]\d* channel names and [1-9]\d* method routes$")

    def test_one_sided_channel_rename(self):
        for index, owner in enumerate(contract["CHANNELS"]["native"]):
            with self.subTest(owner=owner):
                self.mutated(index, owner, "/native", "/renamed")

    def test_dynamic_camera_suffix(self):
        self.mutated(1, "QrCameraView.kt", "/$viewId", "/$other")

    def test_event_channel_type(self):
        self.mutated(0, "home_presentation_client.dart", "EventChannel(", "MethodChannel(")

    def test_dart_method_rename(self):
        self.mutated(0, "native_client.dart", "'probeCapabilities'", "'probeOther'")

    def test_incidental_labels_are_not_dispatch(self):
        self.mutated(2, "NativeBridge+Purpose.swift", 'case "probeCapabilities":',
                     'case "other":\n      switch unrelated {\n      case "probeCapabilities": break\n      }')
        self.mutated(1, "VaultObservationChannel.kt", '"probeCapabilities" ->',
                     '"other" -> when (unrelated) {\n "probeCapabilities" -> Unit\n }')

    def test_forwarders_and_indirect_calls_cannot_hide_extra_invocations(self):
        for owner in ("auto_lock_client.dart", "experimental_setting_client.dart"):
            for argument in ("other", "method"):
                with self.subTest(owner=owner, argument=argument):
                    files = [group.copy() for group in self.sources]
                    files[0][owner] += f"\nchannel.invokeMethod({argument});"
                    with self.assertRaisesRegex(ValueError, "Unclassified channel invocation"):
                        contract["check"](*files)

    def test_multiline_method_is_not_a_literal_prefix(self):
        self.mutated(0, "auto_lock_client.dart", "(method, arguments)", "(method\n + 'Changed', arguments)")
        for suffix in ("+ other", "?? method", ".toString()"):
            self.mutated(0, "native_client.dart", "'probeCapabilities'", "'probeCapabilities'\n " + suffix)

    def test_conditional_same_selector_cannot_supply_a_route(self):
        self.mutated(2, "NativeBridge+Purpose.swift", 'case "probeCapabilities":',
                     'case "other":\n if false { switch call.method {\n case "probeCapabilities": break\n } }')
        self.mutated(1, "VaultObservationChannel.kt", '"probeCapabilities" ->',
                     '"other" -> if (false) { when (call.method) {\n "probeCapabilities" -> Unit\n } }')

    def test_same_owner_swaps(self):
        for index, owner, first, second in (
                (1, "MainActivity.kt", "native", "camera"),
                (2, "QRCameraRegistration.swift", "camera", "qr-camera"),
                (1, "HomePresentationEffects.kt", "home_motion", "home_presentation"),
                (2, "HomePresentationEffects.swift", "home_motion", "home_presentation")):
            files = [group.copy() for group in self.sources]
            a, b = (contract["PREFIX"] + key + '"' for key in (first, second))
            files[index][owner] = files[index][owner].replace(a, "@swap").replace(b, a).replace("@swap", b)
            with self.assertRaisesRegex(ValueError, "Wrong binding"):
                contract["check"](*files)

    def test_handler_rename_with_unrelated_literal_left(self):
        self.mutated(2, "NativeBridge+Purpose.swift", 'case "probeCapabilities":',
                     'case "other":\n      let unused = "probeCapabilities"')
        self.mutated(1, "VaultObservationChannel.kt", '"probeCapabilities" ->', '"other" ->')

    def test_secret_envelope_routes_and_handlers_are_enforced(self):
        for owner, method in (
            ("passphrase_client.dart", "passphraseAccount.begin"),
            ("passphrase_client.dart", "passphraseAccount.submit"),
            ("passphrase_client.dart", "passphraseAccount.await"),
            ("passphrase_client.dart", "passphraseAccount.cancel"),
            ("recovery_input_client.dart", "recoveryInput.begin"),
            ("recovery_input_client.dart", "recoveryInput.submit"),
            ("recovery_input_client.dart", "recoveryInput.cancel"),
        ):
            with self.subTest(dart=owner, method=method):
                self.mutated(0, owner, f"'{method}'", f"'{method}Renamed'")
        for method in (
            "passphraseAccount.begin",
            "passphraseAccount.submit",
            "passphraseAccount.await",
            "passphraseAccount.cancel",
            "recoveryInput.begin",
            "recoveryInput.submit",
            "recoveryInput.cancel",
        ):
            with self.subTest(android=method):
                self.mutated(1, "AndroidWordChannels.kt", f'"{method}"', f'"{method}Renamed"')
            with self.subTest(ios=method):
                self.mutated(2, "NativeBridge+Setup.swift", f'"{method}"', f'"{method}Renamed"')

    def test_unclassified_secret_encode_method_call_is_rejected(self):
        for owner in ("passphrase_client.dart", "recovery_input_client.dart"):
            for argument in ("other", "method"):
                with self.subTest(owner=owner, argument=argument):
                    files = [group.copy() for group in self.sources]
                    files[0][owner] += f"\n_codec.encodeMethodCall(MethodCall({argument}, const {{}}));"
                    with self.assertRaisesRegex(ValueError, "Unclassified secret channel invocation"):
                        contract["check"](*files)


if __name__ == "__main__":
    unittest.main()
