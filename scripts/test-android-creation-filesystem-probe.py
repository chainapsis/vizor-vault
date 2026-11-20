#!/usr/bin/env python3
"""Source checks for the excluded Android creation filesystem probe."""
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]
PROBE = ROOT / "app/android/app/src/nativeE2eTest/kotlin/com/keplr/vizor/vault/CreationFilesystemProbe.kt"
DISPATCH = ROOT / "app/android/app/src/nativeE2eTest/kotlin/com/keplr/vizor/vault/RecoveryInstrumentation.kt"


class CreationFilesystemProbeSourceTests(unittest.TestCase):
    def test_probe_uses_real_android_files_and_jni_publication(self):
        source = PROBE.read_text()
        for required in (
            'noBackupFilesDir.toPath().resolve(".e2e")',
            "FileVaultBlobs(",
            "FileVaultExpectations(",
            "FileVaultPendingCreations(",
            "::publishAndroidVaultFile",
            "NativeVaultRemovalFiles.open(directory)",
            "Os.lstat(path.toString())",
            '"NativeBridge.publishVaultFile"',
        ):
            self.assertIn(required, source)
        self.assertNotIn("Files.createLink", source)

    def test_probe_reports_bounded_claims_and_state_hashes(self):
        source = PROBE.read_text()
        for required in (
            '"vault.android-creation-filesystem-probe.v1"',
            '"controlled in-process cut and sync-fault injection"',
            '"real process death or power loss"',
            '"expectedMarkerSha256"',
            '"sha256"',
            '"network"',
            '"ownedArtifactsCleaned"',
        ):
            self.assertIn(required, source)
        for state in (
            "prepared-short-update/rolled-back",
            "prepared-marker-blocked/after",
            "prepared-unknown/preserved",
            "prepared-unsafe/after",
            "authorized-blob-mismatch/after",
            "authorized-marker-mismatch/after",
            "authorized-journal-sync-cut/reopened",
            "authorized-blob-sync-cut/published-marker-absent",
            "authorized-marker-sync-cut/native-removal-refused",
            "authorized-marker-last/converged",
        ):
            self.assertIn(state, source)

    def test_dispatch_requires_nonce_and_returns_machine_report(self):
        source = DISPATCH.read_text()
        self.assertIn('lane == "creation-filesystem"', source)
        self.assertIn('getString("creationFilesystemNonce")', source)
        self.assertIn('CreationFilesystemProbe.run(targetContext, nonce).toString()', source)
        self.assertIn('report.putString("creationFilesystemReport"', source)


if __name__ == "__main__":
    unittest.main()
