#!/usr/bin/env python3
"""Host-only contract tests for Android build hardening."""

from pathlib import Path
import runpy
import unittest


ROOT = Path(__file__).resolve().parents[1]
INSPECTOR = runpy.run_path(str(ROOT / "scripts/inspect-android-artifact.py"))
ASSESS_SIGNING = INSPECTOR["assess_signing"]
CAMERA_VERSIONS = runpy.run_path(str(ROOT / "scripts/check-camera-dependencies.py"))["selected_camera_versions"]


def release_output(certificate_dn, certificate_sha256):
    return "\n".join((
        "Verified using v1 scheme (JAR signing): false",
        "Verified using v2 scheme (APK Signature Scheme v2): true",
        f"Signer #1 certificate DN: {certificate_dn}",
        f"Signer #1 certificate SHA-256 digest: {certificate_sha256}",
        "Number of signers: 1",
    ))


class AndroidBuildHardeningTests(unittest.TestCase):
    def test_native_back_ownership_preserves_legacy_and_predictive_paths(self):
        source = (ROOT / "app/android/app/src/main/kotlin/com/keplr/vizor/vault/MainActivity.kt").read_text()
        self.assertIn("open class MainActivity : FlutterActivity()", source)
        legacy = source.split("override fun onBackPressed() {", 1)[1].split(
            "private object RecoveryBack", 1,
        )[0]
        routes = [
            "retirementFlow?.let { it.cancel {}; return }",
            "passphraseOverlay?.let { it.close(); return }",
            "phraseOverlay?.let { it.close(); return }",
            "if (overlay != null) overlay.close() else super.onBackPressed()",
        ]
        offsets = [legacy.index(route) for route in routes]
        self.assertEqual(offsets, sorted(offsets))
        modern = source.split("private object RecoveryBack", 1)[1].split(
            "override fun configureFlutterEngine", 1,
        )[0]
        self.assertIn("@androidx.annotation.RequiresApi(33)", modern)
        self.assertIn("registerOnBackInvokedCallback(", modern)
        self.assertIn("OnBackInvokedDispatcher.PRIORITY_OVERLAY, callback)", modern)
        self.assertIn("unregisterOnBackInvokedCallback(callback)", modern)
        for registration in (
            "if (Build.VERSION.SDK_INT >= 33) retirementBack = RecoveryBack.register(this, cancel)",
            "if (Build.VERSION.SDK_INT >= 33) recoveryBack = RecoveryBack.register(this) { overlay.close() }",
            "if (phraseOverlay === overlay && Build.VERSION.SDK_INT >= 33) phraseBack = RecoveryBack.register(this) { overlay.close() }",
        ):
            self.assertIn(registration, source)
        for owner in ("retirementBack", "recoveryBack", "phraseBack"):
            self.assertIn(f"{owner}?.close()", source)
            self.assertIn(f"{owner} = null", source)
        manifest = (ROOT / "app/android/app/src/main/AndroidManifest.xml").read_text()
        self.assertNotIn('enableOnBackInvokedCallback="false"', manifest)

    def test_strict_gradle_report_selectors_resolve_to_the_pinned_versions(self):
        report = "\n".join((
            "+--- androidx.camera:camera-core:{strictly 1.6.2} -> 1.6.2",
            "+--- androidx.camera:camera-camera2:{strictly 1.6.2} -> 1.6.2",
            "+--- androidx.camera:camera-lifecycle:{strictly 1.6.2} -> 1.6.2",
            "+--- androidx.camera:camera-view:{strictly 1.6.2} -> 1.6.2",
            "+--- io.github.zxing-cpp:android:{strictly 3.1.1} -> 3.1.1",
        ))
        selected = CAMERA_VERSIONS(report)
        self.assertEqual(len(selected), 5)
        self.assertEqual(selected["io.github.zxing-cpp:android"], "3.1.1")
        with self.assertRaisesRegex(RuntimeError, "io.github.zxing-cpp:android"):
            CAMERA_VERSIONS(report.replace("-> 3.1.1", "-> 3.1.2"))

    def test_unsigned_inspection_never_claims_release_identity(self):
        result = ASSESS_SIGNING(
            "inspection", 1, "DOES NOT VERIFY\nERROR: Missing META-INF/MANIFEST.MF"
        )
        self.assertTrue(result["valid"])
        self.assertFalse(result["verified"])
        self.assertFalse(result["productionReleaseIdentityValidated"])

    def test_ambiguous_or_invalid_inspection_signature_is_rejected(self):
        ambiguous = ASSESS_SIGNING("inspection", 1, "DOES NOT VERIFY")
        invalid = ASSESS_SIGNING(
            "inspection", 1, "DOES NOT VERIFY\nERROR: APK Signature Scheme v2 signature did not verify"
        )
        self.assertFalse(ambiguous["valid"])
        self.assertFalse(invalid["valid"])

    def test_signed_inspection_is_rejected(self):
        result = ASSESS_SIGNING("inspection", 0, release_output("CN=Any", "a" * 64))
        self.assertFalse(result["valid"])

    def test_release_requires_exact_expected_certificate(self):
        with self.assertRaisesRegex(ValueError, "exact 64-hex"):
            ASSESS_SIGNING("release", 0, release_output("CN=Publisher", "a" * 64))
        mismatch = ASSESS_SIGNING(
            "release", 0, release_output("CN=Publisher", "a" * 64), "b" * 64
        )
        self.assertFalse(mismatch["valid"])
        self.assertFalse(mismatch["productionReleaseIdentityValidated"])

    def test_debug_certificate_cannot_satisfy_release(self):
        result = ASSESS_SIGNING(
            "release", 0, release_output("CN=Android Debug,O=Android,C=US", "a" * 64), "a" * 64
        )
        self.assertFalse(result["valid"])

    def test_exact_non_debug_release_certificate_is_accepted(self):
        result = ASSESS_SIGNING(
            "release", 0, release_output("CN=Vault Release,O=Chainapsis", "a" * 64), "a" * 64
        )
        self.assertTrue(result["valid"])
        self.assertTrue(result["productionReleaseIdentityValidated"])

    def test_official_gradle_wrapper_and_distribution_are_pinned(self):
        import hashlib
        android = ROOT / "app/android"
        jar = android / "gradle/wrapper/gradle-wrapper.jar"
        self.assertEqual(
            hashlib.sha256(jar.read_bytes()).hexdigest(),
            "b3a875ddc1f044746e1b1a55f645584505f4a10438c1afea9f15e92a7c42ec13",
        )
        properties = (android / "gradle/wrapper/gradle-wrapper.properties").read_text().splitlines()
        self.assertIn(
            "distributionSha256Sum=17f277867f6914d61b1aa02efab1ba7bb439ad652ca485cd8ca6842fccec6e43",
            properties,
        )
        self.assertTrue((android / "gradlew").stat().st_mode & 0o111)

    def test_camera_and_decoder_versions_are_strict(self):
        source = (ROOT / "app/android/app/build.gradle.kts").read_text()
        for coordinate in (
            "androidx.camera:camera-core",
            "androidx.camera:camera-camera2",
            "androidx.camera:camera-lifecycle",
            "androidx.camera:camera-view",
        ):
            self.assertIn(
                f'implementation("{coordinate}") {{ version {{ strictly("1.6.2") }} }}',
                source,
            )
        self.assertIn(
            'implementation("io.github.zxing-cpp:android") { version { strictly("3.1.1") } }',
            source,
        )

    def test_every_product_build_type_uses_hardware_only_root_admission(self):
        import re
        source = (ROOT / "app/android/app/build.gradle.kts").read_text()
        block = re.search(
            r'listOf\(([^)]*)\)\.forEach \{ variant ->\s*'
            r'sourceSets.getByName\(variant\)\.java.srcDir\("src/production/kotlin"\)',
            source,
        )
        self.assertIsNotNone(block)
        variants = set(re.findall(r'"([a-z]+)"', block.group(1)))
        self.assertEqual(variants, {"debug", "profile", "release", "inspection"})
        self.assertNotIn("e2e", variants)

    def test_gradle_source_separates_all_three_identities(self):
        source = (ROOT / "app/android/app/build.gradle.kts").read_text()
        for required in (
            'create("inspection")',
            'applicationIdSuffix = ".inspection"',
            'signingConfig = null',
            'create("e2e")',
            'applicationIdSuffix = ".e2e"',
            'signingConfigs.getByName("debug")',
            'tasks.matching { it.name == "preReleaseBuild" }.configureEach',
            'dependsOn(requireProductionSigning)',
        ):
            self.assertIn(required, source)
        release_block = source.split("buildTypes {", 1)[1].split('create("inspection")', 1)[0]
        self.assertNotIn('signingConfigs.getByName("debug")', release_block)


if __name__ == "__main__":
    unittest.main()
