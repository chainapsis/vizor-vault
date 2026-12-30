import base64
import hashlib
import os
from pathlib import Path
import plistlib
import runpy
import tempfile
import unittest
from unittest.mock import Mock, patch

import android
import ios


artifact = runpy.run_path(str(Path(__file__).resolve().parents[1] / "inspect-android-artifact.py"))
PIN = "ab" * 32


def signer_output(label):
    return (f"Number of signers: 1\n{label} certificate DN: CN=Release\n"
            f"{label} certificate SHA-256 digest: {PIN}\n"
            f"{label} public key SHA-256 digest: {'0' * 64}\n")


class AndroidInspectionTest(unittest.TestCase):
    def test_pinned_build_tools(self):
        with tempfile.TemporaryDirectory() as sdk, patch.dict(os.environ, ANDROID_SDK_ROOT=sdk):
            for version in ("37.0.0", "36.0.0"):
                tools = Path(sdk) / "build-tools" / version
                tools.mkdir(parents=True)
                for tool in ("aapt2", "apksigner"):
                    (tools / tool).touch()
                if version == "37.0.0":
                    with self.assertRaisesRegex(RuntimeError, "36.0.0"):
                        artifact["find_build_tools"]()
            self.assertEqual(artifact["find_build_tools"]()[1], tools)

    def test_signer_formats(self):
        for label in ("Signer #1", "V2 Signer:", "V3.0 Signer:"):
            raw = signer_output(label)
            for status, text, pin, valid in (
                (0, raw, PIN.upper(), True),
                (1, raw, PIN, False),
                (0, raw.replace("CN=Release", "CN=Android Debug"), PIN, False),
                (0, raw, "0" * 64, False),
            ):
                with self.subTest(label=label, status=status, valid=valid):
                    result = artifact["assess_signing"]("release", status, text, pin)
                    self.assertEqual(result["valid"], valid)

    def test_reject_ambiguous_or_missing_signer(self):
        raw = signer_output("Signer #1")
        for malformed in (raw + raw, raw.replace("signers: 1", "signers: 2"),
                          raw.replace("Signer #1", "V3.0 Signer:", 1),
                          raw.replace("Signer #1", "Signer #2"),
                          raw.replace(PIN, "a"), raw.replace("certificate DN", "other")):
            with self.assertRaises(ValueError):
                artifact["assess_signing"]("release", 0, malformed, PIN)


class PipelineTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.props = self.root / "android/key.properties"
        self.props.parent.mkdir()
        env = {
            "ANDROID_KEYSTORE_B64": base64.b64encode(b"test").decode(),
            "ANDROID_SIGNING_SHA256": "a"*64,
            "ANDROID_KEYSTORE_PASSWORD": r" test=\test",
            "ANDROID_KEY_ALIAS": "fixture",
            "ANDROID_KEY_PASSWORD": "value",
            "RELEASE_VERSION": "0.1.0",
            "RELEASE_NUMBER": "2",
        }
        for context in (patch.dict(os.environ, env), patch.object(android, "ROOT", self.root),
                        patch.object(android, "APP", self.root)):
            context.start()
            self.addCleanup(context.stop)

    def test_changed_binary_cannot_reach_staging(self):
        source = self.root / "test.aab"
        source.write_bytes(b"approved")
        digest = android.digest(source)
        source.write_bytes(b"replaced")
        output = self.root / "staged.aab"
        with self.assertRaisesRegex(ValueError, "changed"):
            android.stage(source, output, digest)
        self.assertFalse(output.exists())

    def test_properties_preserved(self):
        self.props.write_text("existing")
        with self.assertRaises(FileExistsError):
            android.build("apk")
        self.assertEqual(self.props.read_text(), "existing")

    def test_no_stale_secrets_after_build_failure(self):
        def fail(*args):
            self.assertNotIn("ANDROID_KEYSTORE_PASSWORD", os.environ)
            self.assertEqual(self.props.stat().st_mode & 0o777, 0o600)
            self.assertIn(r"storePassword=\u0020", self.props.read_text())
            self.assertIn("--dart-define=VIZOR_DEGOOGLED=true", args)
            raise RuntimeError("stop")

        with patch.object(android, "run", fail), self.assertRaisesRegex(RuntimeError, "stop"):
            android.build("apk")
        self.assertFalse(self.props.exists())

    def test_bundletool_integrity(self):
        fake = self.root / "fake.jar"
        fake.write_bytes(b"incorrect")
        with patch.dict(os.environ, BUNDLETOOL_JAR=str(fake)), patch.object(android, "run") as run:
            with self.assertRaisesRegex(ValueError, "checksum"):
                android.inspect_aab(None, None, None, None, None, None)
            run.assert_not_called()


class VaultSigningTest(unittest.TestCase):
    def setUp(self):
        env = patch.dict(os.environ, APPLE_TEAM_ID="TEAM", RELEASE_VERSION="0.1.0", RELEASE_NUMBER="2")
        env.start()
        self.addCleanup(env.stop)
        self.app_id = "PREFIX." + ios.BUNDLE
        self.app = {"application-identifier": self.app_id, "get-task-allow": False,
                    "com.apple.developer.team-identifier": "TEAM"}
        self.profile = {
            "Name": "Vault App Store",
            "TeamIdentifier": ["TEAM"],
            "ApplicationIdentifierPrefix": ["PREFIX"],
            "DeveloperCertificates": [b"approved"],
            "Entitlements": {**self.app, "keychain-access-groups": ["PREFIX.*"],
                             "beta-reports-active": True},
        }
        self.authority = "Apple Distribution: 예시 (TEAM)"

    def inputs(self, **changes):
        with patch.object(ios.subprocess, "run") as run:
            run.side_effect = [Mock(stdout=plistlib.dumps({**self.profile, **changes})),
                               Mock(stdout=f"subject=\n    CN={self.authority}\n".encode())]
            result = ios.signing_inputs("Vault App Store", b"installed")
            self.assertEqual(run.call_args_list[0].kwargs["input"], b"installed")
            self.assertEqual(run.call_args_list[1].kwargs["input"], b"approved")
            return result

    def test_development_certificate_is_rejected(self):
        self.authority = "Apple Development: Example (TEAM)"
        with self.assertRaisesRegex(ValueError, "Apple Distribution"):
            self.inputs()

    def test_refuse_wrong_or_ambiguous_profile(self):
        for changes in (dict(Name="Other"), dict(TeamIdentifier=["OTHER"]),
                        dict(ApplicationIdentifierPrefix=["OTHER"]), dict(DeveloperCertificates=[]),
                        dict(DeveloperCertificates=[b"one", b"two"]), dict(ProvisionedDevices=["test"]),
                        dict(ProvisionsAllDevices=True),
                        dict(Entitlements={**self.app, "get-task-allow": True})):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                self.inputs(**changes)

    def test_vault_policy_limits_profile_wildcards(self):
        for extra in ({}, {"beta-reports-active": True}, {"keychain-access-groups": [self.app_id]}):
            actual = {**self.app, **extra}
            self.assertEqual(ios.app_policy(self.app_id, actual), actual)
        for extra in ({"keychain-access-groups": ["PREFIX.other"]}, {"get-task-allow": True},
                      {"get-task-allow": 0}, {"aps-environment": "production"},
                      {"application-identifier": "PREFIX.other"}, {"beta-reports-active": False}):
            with self.subTest(extra=extra), self.assertRaises(ValueError):
                ios.app_policy(self.app_id, {**self.app, **extra})

    def test_signed_ipa_inspection_uses_installed_profile(self):
        expected = self.inputs()
        with tempfile.TemporaryDirectory() as directory, patch.object(ios.subprocess, "run") as run:
            root = Path(directory)
            bundle = root / "Payload/Runner.app"
            bundle.mkdir(parents=True)
            info = bundle / "Info.plist"
            info.write_bytes(plistlib.dumps(dict(CFBundleShortVersionString="0.1.0", CFBundleVersion="2")))
            embedded = bundle / "embedded.mobileprovision"
            embedded.write_bytes(b"installed")
            run.return_value.stdout = plistlib.dumps(self.app)
            ios.inspect("test.ipa", root, expected, b"installed")
            args = run.call_args.args[0]
            for value in ("signed", "app-store", self.authority, self.app_id, "io.flutter.flutter.app",
                          "io.flutter.flutter", hashlib.sha256(b"approved").hexdigest(), bundle):
                self.assertIn(value, args)
            for key, data in (("app", self.app), ("profile", self.profile["Entitlements"])):
                self.assertEqual(plistlib.loads((root / (key + "-entitlements.plist")).read_bytes()), data)
            embedded.rename(root / "other")
            embedded.symlink_to(root / "other")
            with self.assertRaisesRegex(ValueError, "Exported profile"):
                ios.inspect("test.ipa", root, expected, b"installed")
            embedded.unlink()
            embedded.write_bytes(b"changed")
            with self.assertRaisesRegex(ValueError, "Exported profile"):
                ios.inspect("test.ipa", root, expected, b"installed")
            info.write_bytes(plistlib.dumps(dict(CFBundleShortVersionString="0.1.0", CFBundleVersion="3")))
            with self.assertRaisesRegex(ValueError, "version"):
                ios.inspect("test.ipa", root, expected, b"installed")


if __name__ == "__main__":
    unittest.main()
