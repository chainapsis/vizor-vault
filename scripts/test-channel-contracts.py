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

    def test_handler_rename_with_unrelated_literal_left(self):
        self.mutated(2, "NativeBridge+Purpose.swift", 'case "probeCapabilities":',
                     'case "other":\n      let unused = "probeCapabilities"')
        self.mutated(1, "VaultObservationChannel.kt", '"probeCapabilities" ->', '"other" ->')


if __name__ == "__main__":
    unittest.main()
