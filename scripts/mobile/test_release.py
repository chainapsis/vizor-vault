import base64
import os
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch

import android
import ios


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

    def test_signed_ipa_inspection_uses_external_expectations(self):
        bundle = self.root / "Payload/Runner.app"
        bundle.mkdir(parents=True)
        info = bundle / "Info.plist"
        info.write_bytes(plistlib.dumps(dict(CFBundleShortVersionString="0.1.0", CFBundleVersion="2")))
        expected = {key: "fixture" for key in ("application-identifier", "signing-authority",
                    "app-framework-identifier", "flutter-framework-identifier")}
        expected.update({"signing-certificate-sha256": "a"*64, "app-entitlements": {"test": True},
                         "profile-entitlements": {"test": True}})
        with patch.dict(os.environ, APPLE_TEAM_ID="TEST"), patch.object(ios.subprocess, "run") as run:
            ios.inspect("test.ipa", self.root, expected)
            args = run.call_args.args[0]
            self.assertIn("signed", args)
            self.assertIn("app-store", args)
            self.assertIn("a"*64, args)
            self.assertIn(bundle, args)
            info.write_bytes(plistlib.dumps(dict(CFBundleShortVersionString="0.1.0", CFBundleVersion="3")))
            with self.assertRaisesRegex(ValueError, "version"):
                ios.inspect("test.ipa", self.root, expected)


if __name__ == "__main__":
    unittest.main()
