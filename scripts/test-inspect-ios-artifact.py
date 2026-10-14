#!/usr/bin/env python3
"""Host-only policy tests for the iOS artifact inspector."""

from __future__ import annotations

import copy
import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("inspect-ios-artifact.py")
SPEC = importlib.util.spec_from_file_location("inspect_ios_artifact", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
inspector = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(inspector)


def production_info() -> dict:
    return {
        "CFBundleIdentifier": "com.chainapsis.seal",
        "CFBundleExecutable": "Runner",
        "CFBundlePackageType": "APPL",
        "CFBundleSupportedPlatforms": ["iPhoneOS"],
        "CFBundleVersion": "1",
        "CFBundleShortVersionString": "0.1.0",
        "LSSupportsOpeningDocumentsInPlace": False,
        "NSCameraUsageDescription": "Scan a QR code.",
        "NSFaceIDUsageDescription": "Unlock the vault.",
        "UIFileSharingEnabled": False,
    }


def expected_linkage() -> dict[str, set[str]]:
    return {
        image: set(dependencies)
        for image, dependencies in inspector.EXPECTED_DEPENDENCIES.items()
    }


class InfoPolicyTests(unittest.TestCase):
    def test_script_resolves_the_repository_root(self) -> None:
        expected = Path(subprocess.check_output(
            ["git", "rev-parse", "--show-toplevel"], cwd=SCRIPT.parent, text=True,
        ).strip())
        self.assertEqual(inspector.ROOT, expected)

    def test_current_production_policy_passes(self) -> None:
        result = inspector.validate_info(production_info())
        self.assertFalse(result["urlHandlers"])
        self.assertFalse(result["backgroundModes"])
        self.assertFalse(result["appTransportSecurityOverrides"])
        self.assertFalse(result["documentTypes"])

    def test_every_forbidden_surface_fails_closed(self) -> None:
        values = {
            "CFBundleDocumentTypes": [],
            "CFBundleURLTypes": [],
            "LSApplicationQueriesSchemes": [],
            "NSAppTransportSecurity": {},
            "UIBackgroundModes": [],
            "UISupportsDocumentBrowser": False,
            "UTExportedTypeDeclarations": [],
            "UTImportedTypeDeclarations": [],
        }
        self.assertEqual(set(values), inspector.FORBIDDEN_INFO_KEYS)
        for key, value in values.items():
            with self.subTest(key=key):
                info = production_info()
                info[key] = value
                with self.assertRaisesRegex(inspector.InspectionError, key):
                    inspector.validate_info(info)

    def test_file_surfaces_must_be_explicitly_disabled(self) -> None:
        for key in ("UIFileSharingEnabled", "LSSupportsOpeningDocumentsInPlace"):
            for value in (None, True):
                with self.subTest(key=key, value=value):
                    info = production_info()
                    if value is None:
                        del info[key]
                    else:
                        info[key] = value
                    with self.assertRaises(inspector.InspectionError):
                        inspector.validate_info(info)

    def test_bundle_executable_must_be_runner(self) -> None:
        for value in (None, "UnusedRunner"):
            with self.subTest(value=value):
                info = production_info()
                if value is None:
                    del info["CFBundleExecutable"]
                else:
                    info["CFBundleExecutable"] = value
                with self.assertRaisesRegex(inspector.InspectionError, "bundle executable"):
                    inspector.validate_info(info)


class CodeSignaturePolicyTests(unittest.TestCase):
    @staticmethod
    def result(*, returncode: int, stdout: str = "", stderr: str = "") -> subprocess.CompletedProcess[str]:
        return subprocess.CompletedProcess(
            args=["codesign", "-d", "--verbose=4"],
            returncode=returncode,
            stdout=stdout,
            stderr=stderr,
        )

    def test_exact_unsigned_diagnostic_without_containers_passes(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / "Runner.app"
            bundle.mkdir()
            result = self.result(returncode=1, stderr=f"{bundle}: code object is not signed at all\n")
            evidence = inspector.validate_unsigned_codesign(bundle, result)
            self.assertEqual(evidence["status"], "unsigned")
            self.assertEqual(evidence["diagnostic"], f"{bundle}: code object is not signed at all")
            self.assertIsNone(evidence["topLevelSignatureContainer"])
            self.assertEqual(evidence["provisioningProfiles"], [])
            self.assertEqual(evidence["nestedFrameworkSignatureContainers"], [])

    def test_valid_signature_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / "Runner.app"
            bundle.mkdir()
            result = self.result(
                returncode=0,
                stderr=(
                    f"Executable={bundle / 'Runner'}\n"
                    "Identifier=com.chainapsis.seal\n"
                    "Signature size=1234\n"
                ),
            )
            with self.assertRaisesRegex(inspector.InspectionError, "valid code signature"):
                inspector.validate_unsigned_codesign(bundle, result)

    def test_invalid_signed_bundle_or_tool_error_is_not_treated_as_unsigned(self) -> None:
        diagnostics = (
            "invalid or unsupported format for signature",
            "internal error in Code Signing subsystem",
            "resource envelope is obsolete",
        )
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / "Runner.app"
            bundle.mkdir()
            for diagnostic in diagnostics:
                with self.subTest(diagnostic=diagnostic):
                    result = self.result(returncode=1, stderr=f"{bundle}: {diagnostic}\n")
                    with self.assertRaisesRegex(inspector.InspectionError, "exact unsigned-artifact diagnostic"):
                        inspector.validate_unsigned_codesign(bundle, result)

    def test_unsigned_diagnostic_with_signature_metadata_is_ambiguous(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / "Runner.app"
            bundle.mkdir()
            result = self.result(
                returncode=1,
                stderr=(
                    f"{bundle}: code object is not signed at all\n"
                    "Authority=Unexpected signer\n"
                ),
            )
            with self.assertRaisesRegex(inspector.InspectionError, "exact unsigned-artifact diagnostic"):
                inspector.validate_unsigned_codesign(bundle, result)

    def test_top_level_signature_container_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / "Runner.app"
            bundle.mkdir()
            (bundle / "_CodeSignature").mkdir()
            result = self.result(returncode=1, stderr=f"{bundle}: code object is not signed at all\n")
            with self.assertRaisesRegex(inspector.InspectionError, "top-level signature container"):
                inspector.validate_unsigned_codesign(bundle, result)

    def test_provisioning_profile_anywhere_is_rejected(self) -> None:
        locations = (
            Path("embedded.mobileprovision"),
            Path("Frameworks/App.framework/embedded.mobileprovision"),
        )
        for location in locations:
            with self.subTest(location=location), tempfile.TemporaryDirectory() as temporary:
                bundle = Path(temporary) / "Runner.app"
                bundle.mkdir()
                path = bundle / location
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b"profile")
                result = self.result(returncode=1, stderr=f"{bundle}: code object is not signed at all\n")
                with self.assertRaisesRegex(inspector.InspectionError, "provisioning profiles"):
                    inspector.validate_unsigned_codesign(bundle, result)

    def test_nested_framework_signatures_are_reported_without_authenticity_claim(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / "Runner.app"
            signatures = (
                bundle / "Frameworks/App.framework/_CodeSignature",
                bundle / "Frameworks/Flutter.framework/_CodeSignature",
            )
            for path in signatures:
                path.mkdir(parents=True)
                (path / "CodeResources").write_bytes(b"inventory only")
            result = self.result(returncode=1, stderr=f"{bundle}: code object is not signed at all\n")
            evidence = inspector.validate_unsigned_codesign(bundle, result)
            self.assertEqual(
                evidence["nestedFrameworkSignatureContainers"],
                [
                    "Frameworks/App.framework/_CodeSignature",
                    "Frameworks/Flutter.framework/_CodeSignature",
                ],
            )
            self.assertIn("does not establish signature validity or authenticity", evidence["nestedSignatureLimit"])

    def test_non_framework_nested_signature_container_is_rejected(self) -> None:
        locations = (
            Path("Assets/_CodeSignature"),
            Path("Frameworks/ThirdParty.framework/_CodeSignature"),
        )
        for location in locations:
            with self.subTest(location=location), tempfile.TemporaryDirectory() as temporary:
                bundle = Path(temporary) / "Runner.app"
                (bundle / location).mkdir(parents=True)
                result = self.result(returncode=1, stderr=f"{bundle}: code object is not signed at all\n")
                with self.assertRaisesRegex(inspector.InspectionError, "Unexpected nested signature container"):
                    inspector.validate_unsigned_codesign(bundle, result)


class LinkagePolicyTests(unittest.TestCase):
    def test_exact_observed_linkage_passes_and_is_classified(self) -> None:
        result = inspector.validate_linkage(expected_linkage())
        self.assertEqual(set(result), inspector.EXPECTED_IMAGES)
        flattened = [record for records in result.values() for record in records]
        self.assertTrue(any(record["classification"] == "embedded" for record in flattened))
        self.assertTrue(any(record["classification"] == "system-framework" for record in flattened))
        self.assertTrue(any(record["classification"] == "system-library" for record in flattened))

    def test_added_system_or_third_party_dependency_fails(self) -> None:
        for dependency in (
            "/System/Library/Frameworks/Network.framework/Network",
            "@rpath/ThirdParty.framework/ThirdParty",
            "/tmp/injected.dylib",
        ):
            with self.subTest(dependency=dependency):
                observed = expected_linkage()
                observed["Runner"].add(dependency)
                with self.assertRaisesRegex(inspector.InspectionError, "added="):
                    inspector.validate_linkage(observed)

    def test_missing_dependency_fails(self) -> None:
        observed = expected_linkage()
        observed["Runner"].remove("@rpath/Flutter.framework/Flutter")
        with self.assertRaisesRegex(inspector.InspectionError, "missing="):
            inspector.validate_linkage(observed)

    def test_added_or_missing_image_fails(self) -> None:
        added = expected_linkage()
        added["Frameworks/ThirdParty.framework/ThirdParty"] = {
            "@rpath/ThirdParty.framework/ThirdParty"
        }
        missing = expected_linkage()
        del missing["Frameworks/App.framework/App"]
        for observed in (added, missing):
            with self.subTest(images=sorted(observed)):
                with self.assertRaisesRegex(inspector.InspectionError, "exact Mach-O image set"):
                    inspector.validate_linkage(observed)


class FreshReportTests(unittest.TestCase):
    def test_failed_collection_removes_stale_success_and_pending_file(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            destination = Path(temporary) / "report.json"
            destination.write_text('{"status":"pass","stale":true}\n', encoding="utf-8")
            pending = destination.with_name(destination.name + ".pending")
            pending.write_text("partial", encoding="utf-8")

            def fail() -> dict:
                raise inspector.InspectionError("rejected")

            with self.assertRaisesRegex(inspector.InspectionError, "rejected"):
                inspector.write_fresh_report(destination, fail)

            self.assertFalse(destination.exists())
            self.assertFalse(pending.exists())

    def test_success_replaces_stale_report_atomically(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            destination = Path(temporary) / "report.json"
            destination.write_text('{"status":"pass","stale":true}\n', encoding="utf-8")
            expected = {"schema": "test", "status": "pass", "inspectionId": "fresh"}

            actual = inspector.write_fresh_report(destination, lambda: copy.deepcopy(expected))

            self.assertEqual(actual, expected)
            self.assertEqual(json.loads(destination.read_text(encoding="utf-8")), expected)
            self.assertFalse(destination.with_name(destination.name + ".pending").exists())

    def test_serialization_failure_does_not_leave_success_report(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            destination = Path(temporary) / "report.json"
            destination.write_text('{"status":"pass","stale":true}\n', encoding="utf-8")
            with self.assertRaises(TypeError):
                inspector.write_fresh_report(destination, lambda: {"notJson": object()})
            self.assertFalse(destination.exists())
            self.assertFalse(destination.with_name(destination.name + ".pending").exists())


if __name__ == "__main__":
    unittest.main(verbosity=2)
