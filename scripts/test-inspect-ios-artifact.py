#!/usr/bin/env python3
"""Host-only policy tests for the iOS artifact inspector."""

from __future__ import annotations

import copy
import datetime as dt
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("inspect-ios-artifact.py")
SPEC = importlib.util.spec_from_file_location("inspect_ios_artifact", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
inspector = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(inspector)


def production_info() -> dict:
    return {
        "CFBundleIdentifier": "com.keplr.vizor.vault",
        "CFBundleExecutable": "Runner",
        "CFBundlePackageType": "APPL",
        "CFBundleSupportedPlatforms": ["iPhoneOS"],
        "CFBundleVersion": "1",
        "CFBundleShortVersionString": "0.1.0",
        "LSSupportsOpeningDocumentsInPlace": False,
        "NSCameraUsageDescription": "Scan a QR code.",
        "UIFileSharingEnabled": False,
    }


def expected_linkage() -> dict[str, set[str]]:
    return {
        image: set(dependencies)
        for image, dependencies in inspector.EXPECTED_DEPENDENCIES.items()
    }


def signed_fixture(
    bundle: Path,
    *,
    distribution_class: str = "ad-hoc",
) -> tuple[
    inspector.SignedExpectations,
    subprocess.CompletedProcess[str],
    subprocess.CompletedProcess[str],
    dict,
    dict,
    list[bytes],
    dict[str, inspector.CodeSignatureEvidence],
    dt.datetime,
]:
    team = "TEAM123456"
    application_identifier = f"{team}.com.keplr.vizor.vault"
    leaf = b"synthetic public leaf certificate"
    app_entitlements = {
        "application-identifier": application_identifier,
        "com.apple.developer.team-identifier": team,
        "get-task-allow": distribution_class == "development",
        "keychain-access-groups": [application_identifier],
    }
    profile_entitlements = {
        "application-identifier": f"{team}.*",
        "com.apple.developer.team-identifier": team,
        "get-task-allow": distribution_class == "development",
        "keychain-access-groups": [f"{team}.*"],
    }
    expectations = inspector.SignedExpectations(
        bundle_identifier="com.keplr.vizor.vault",
        team_identifier=team,
        application_identifier=application_identifier,
        signing_authority="Apple Distribution: Example (TEAM123456)",
        signing_certificate_sha256=inspector.sha256_bytes(leaf),
        app_entitlements=copy.deepcopy(app_entitlements),
        profile_entitlements=copy.deepcopy(profile_entitlements),
        distribution_class=distribution_class,
        framework_identifiers={
            "App.framework": "io.flutter.flutter.app",
            "Flutter.framework": "io.flutter.flutter",
        },
    )
    for relative in (
        "_CodeSignature",
        "Frameworks/App.framework/_CodeSignature",
        "Frameworks/Flutter.framework/_CodeSignature",
    ):
        (bundle / relative).mkdir(parents=True)
    (bundle / "embedded.mobileprovision").write_bytes(b"synthetic profile envelope")
    now = dt.datetime(2026, 10, 15, tzinfo=dt.timezone.utc)
    profile = {
        "Name": "Synthetic physical acceptance profile",
        "UUID": "00000000-0000-0000-0000-000000000001",
        "TeamIdentifier": [team],
        "ApplicationIdentifierPrefix": [team],
        "DeveloperCertificates": [leaf],
        "CreationDate": now - dt.timedelta(days=1),
        "ExpirationDate": now + dt.timedelta(days=30),
        "Entitlements": copy.deepcopy(profile_entitlements),
    }
    if distribution_class in {"development", "ad-hoc"}:
        profile["ProvisionedDevices"] = ["00000000-0000000000000000"]
    elif distribution_class == "enterprise":
        profile["ProvisionsAllDevices"] = True
    verify = subprocess.CompletedProcess(
        args=["codesign", "--verify"], returncode=0, stdout="", stderr=f"{bundle}: valid on disk\n",
    )
    display = subprocess.CompletedProcess(
        args=["codesign", "--display"], returncode=0, stdout="",
        stderr=(
            "Identifier=com.keplr.vizor.vault\n"
            "Authority=Apple Distribution: Example (TEAM123456)\n"
            "Authority=Apple Worldwide Developer Relations Certification Authority\n"
            "TeamIdentifier=TEAM123456\n"
        ),
    )
    framework_signatures = {}
    for name, identifier in expectations.framework_identifiers.items():
        framework_signatures[name] = inspector.CodeSignatureEvidence(
            verify_result=subprocess.CompletedProcess(
                args=["codesign", "--verify"], returncode=0, stdout="", stderr=f"{name}: valid on disk\n",
            ),
            display_result=subprocess.CompletedProcess(
                args=["codesign", "--display"], returncode=0, stdout="",
                stderr=(
                    f"Identifier={identifier}\n"
                    "Authority=Apple Distribution: Example (TEAM123456)\n"
                    "Authority=Apple Worldwide Developer Relations Certification Authority\n"
                    "TeamIdentifier=TEAM123456\n"
                ),
            ),
            certificates=[leaf],
        )
    return expectations, verify, display, app_entitlements, profile, [leaf], framework_signatures, now


def completed_like(
    source: subprocess.CompletedProcess[str],
    *,
    returncode: int | None = None,
    stdout: str | None = None,
    stderr: str | None = None,
) -> subprocess.CompletedProcess[str]:
    return subprocess.CompletedProcess(
        args=source.args,
        returncode=source.returncode if returncode is None else returncode,
        stdout=source.stdout if stdout is None else stdout,
        stderr=source.stderr if stderr is None else stderr,
    )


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

    def test_face_id_purpose_key_is_rejected_for_passcode_only_custody(self) -> None:
        info = production_info()
        info["NSFaceIDUsageDescription"] = "Unlock the vault."
        with self.assertRaisesRegex(inspector.InspectionError, "NSFaceIDUsageDescription"):
            inspector.validate_info(info)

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
                    "Identifier=com.keplr.vizor.vault\n"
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


class CodeSignatureCollectionTests(unittest.TestCase):
    @unittest.skipUnless(
        sys.platform == "darwin" and shutil.which("codesign"),
        "Real certificate extraction requires the macOS codesign tool.",
    )
    def test_extracts_real_host_certificate_chain_into_the_selected_directory(self) -> None:
        image = Path(shutil.which("codesign"))
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            evidence = inspector._collect_codesign_evidence(image, directory, "host")
            self.assertEqual(evidence.verify_result.returncode, 0)
            self.assertEqual(evidence.display_result.returncode, 0)
            self.assertGreater(len(evidence.certificates), 0)
            paths = [
                directory / f"host-certificate{index}"
                for index in range(len(evidence.certificates))
            ]
            self.assertEqual(set(directory.iterdir()), set(paths))
            self.assertEqual(evidence.certificates, [path.read_bytes() for path in paths])

    @unittest.skipUnless(
        sys.platform == "darwin" and shutil.which("codesign"),
        "Real entitlement extraction requires the macOS codesign tool.",
    )
    def test_extracts_real_host_entitlements_as_a_plist_dictionary(self) -> None:
        image = Path(shutil.which("codesign"))
        with tempfile.TemporaryDirectory() as temporary:
            entitlements = inspector._collect_signed_entitlements(image, Path(temporary))
            self.assertIsInstance(entitlements, dict)
            self.assertTrue(entitlements)


class SignedCodeSignaturePolicyTests(unittest.TestCase):
    def test_pinned_ad_hoc_signature_and_profile_pass(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / "Runner.app"
            bundle.mkdir()
            expectations, verify, display, app, profile, certificates, frameworks, now = signed_fixture(bundle)

            evidence = inspector.validate_signed_codesign(
                bundle, verify, display, app, profile, certificates, frameworks, expectations, now=now,
            )

            self.assertEqual(evidence["status"], "signed")
            self.assertEqual(evidence["identifier"], "com.keplr.vizor.vault")
            self.assertEqual(evidence["teamIdentifier"], "TEAM123456")
            self.assertEqual(evidence["profile"]["distributionClass"], "ad-hoc")
            self.assertEqual(evidence["leafCertificateSha256"], expectations.signing_certificate_sha256)
            self.assertEqual(
                {name: value["identifier"] for name, value in evidence["nestedImages"].items()},
                expectations.framework_identifiers,
            )
            self.assertIn("does not establish the official distribution source", evidence["trustLimit"])

    def test_each_known_distribution_class_is_derived_from_profile_shape(self) -> None:
        for distribution_class in ("development", "ad-hoc", "app-store", "enterprise"):
            with self.subTest(distribution_class=distribution_class), tempfile.TemporaryDirectory() as temporary:
                bundle = Path(temporary) / "Runner.app"
                bundle.mkdir()
                expectations, verify, display, app, profile, certificates, frameworks, now = signed_fixture(
                    bundle, distribution_class=distribution_class,
                )
                evidence = inspector.validate_signed_codesign(
                    bundle, verify, display, app, profile, certificates, frameworks, expectations, now=now,
                )
                self.assertEqual(evidence["profile"]["distributionClass"], distribution_class)

    def test_signature_integrity_and_identity_pins_fail_closed(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / "Runner.app"
            bundle.mkdir()
            expectations, verify, display, app, profile, certificates, frameworks, now = signed_fixture(bundle)
            cases = (
                (
                    "verification",
                    completed_like(verify, returncode=1), display, certificates, expectations,
                    "strict code-signature verification",
                ),
                (
                    "identifier",
                    verify,
                    completed_like(display, stderr=display.stderr.replace(
                        "Identifier=com.keplr.vizor.vault", "Identifier=com.example.other",
                    )),
                    certificates,
                    expectations,
                    "identifier does not match",
                ),
                (
                    "team",
                    verify,
                    completed_like(display, stderr=display.stderr.replace(
                        "TeamIdentifier=TEAM123456", "TeamIdentifier=OTHERTEAM",
                    )),
                    certificates,
                    expectations,
                    "Team ID does not match",
                ),
                (
                    "authority",
                    verify,
                    completed_like(display, stderr=display.stderr.replace(
                        "Apple Distribution: Example (TEAM123456)", "Apple Development: Other",
                    )),
                    certificates,
                    expectations,
                    "authority does not match",
                ),
                (
                    "certificate",
                    verify,
                    display,
                    [b"different certificate"],
                    expectations,
                    "certificate SHA-256 does not match",
                ),
            )
            for _, selected_verify, selected_display, selected_certificates, selected_expectations, message in cases:
                with self.subTest(message=message), self.assertRaisesRegex(inspector.InspectionError, message):
                    inspector.validate_signed_codesign(
                        bundle, selected_verify, selected_display, app, profile,
                        selected_certificates, frameworks, selected_expectations, now=now,
                    )

    def test_effective_and_profile_entitlements_are_exact_and_authorized(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / "Runner.app"
            bundle.mkdir()
            expectations, verify, display, app, profile, certificates, frameworks, now = signed_fixture(bundle)

            changed_app = copy.deepcopy(app)
            changed_app["unexpected-capability"] = True
            with self.assertRaisesRegex(inspector.InspectionError, "Effective app entitlements"):
                inspector.validate_signed_codesign(
                    bundle, verify, display, changed_app, profile, certificates, frameworks, expectations, now=now,
                )

            changed_profile = copy.deepcopy(profile)
            changed_profile["Entitlements"]["keychain-access-groups"] = ["TEAM123456.com.example.other"]
            changed_expectations = expectations._replace(
                profile_entitlements=copy.deepcopy(changed_profile["Entitlements"]),
            )
            with self.assertRaisesRegex(inspector.InspectionError, "does not authorize"):
                inspector.validate_signed_codesign(
                    bundle, verify, display, app, changed_profile, certificates,
                    frameworks, changed_expectations, now=now,
                )

    def test_each_framework_signature_is_pinned_independently(self) -> None:
        for name in sorted(inspector.EXPECTED_FRAMEWORKS):
            with self.subTest(name=name), tempfile.TemporaryDirectory() as temporary:
                bundle = Path(temporary) / "Runner.app"
                bundle.mkdir()
                expectations, verify, display, app, profile, certificates, frameworks, now = signed_fixture(bundle)
                changed = dict(frameworks)
                selected = changed[name]
                changed[name] = selected._replace(certificates=[b"different framework signer"])
                with self.assertRaisesRegex(
                    inspector.InspectionError,
                    rf"{name} leaf signing certificate SHA-256 does not match",
                ):
                    inspector.validate_signed_codesign(
                        bundle, verify, display, app, profile, certificates,
                        changed, expectations, now=now,
                    )

    def test_profile_certificate_distribution_and_validity_are_enforced(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / "Runner.app"
            bundle.mkdir()
            expectations, verify, display, app, profile, certificates, frameworks, now = signed_fixture(bundle)

            wrong_certificate = copy.deepcopy(profile)
            wrong_certificate["DeveloperCertificates"] = [b"other"]
            with self.assertRaisesRegex(inspector.InspectionError, "absent from the provisioning profile"):
                inspector.validate_signed_codesign(
                    bundle, verify, display, app, wrong_certificate, certificates,
                    frameworks, expectations, now=now,
                )

            with self.assertRaisesRegex(inspector.InspectionError, "distribution class"):
                inspector.validate_signed_codesign(
                    bundle, verify, display, app, profile, certificates,
                    frameworks, expectations._replace(distribution_class="app-store"), now=now,
                )

            expired = copy.deepcopy(profile)
            expired["ExpirationDate"] = now
            with self.assertRaisesRegex(inspector.InspectionError, "not currently valid"):
                inspector.validate_signed_codesign(
                    bundle, verify, display, app, expired, certificates, frameworks, expectations, now=now,
                )

    def test_unexpected_signature_container_or_profile_location_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / "Runner.app"
            bundle.mkdir()
            expectations, verify, display, app, profile, certificates, frameworks, now = signed_fixture(bundle)
            (bundle / "Unexpected.framework/_CodeSignature").mkdir(parents=True)
            with self.assertRaisesRegex(inspector.InspectionError, "signature container set"):
                inspector.validate_signed_codesign(
                    bundle, verify, display, app, profile, certificates, frameworks, expectations, now=now,
                )

        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / "Runner.app"
            bundle.mkdir()
            expectations, verify, display, app, profile, certificates, frameworks, now = signed_fixture(bundle)
            nested = bundle / "Frameworks/App.framework/embedded.mobileprovision"
            nested.write_bytes(b"unexpected")
            with self.assertRaisesRegex(inspector.InspectionError, "exactly one root"):
                inspector.validate_signed_codesign(
                    bundle, verify, display, app, profile, certificates, frameworks, expectations, now=now,
                )

    def test_malformed_public_expectations_are_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / "Runner.app"
            bundle.mkdir()
            expectations, *_ = signed_fixture(bundle)
            cases = (
                expectations._replace(bundle_identifier="com.example.other"),
                expectations._replace(team_identifier=""),
                expectations._replace(application_identifier="com.keplr.vizor.vault"),
                expectations._replace(signing_authority=""),
                expectations._replace(signing_certificate_sha256="00"),
                expectations._replace(app_entitlements={}),
                expectations._replace(profile_entitlements={}),
                expectations._replace(framework_identifiers={}),
            )
            for candidate in cases:
                with self.subTest(candidate=candidate), self.assertRaises(inspector.InspectionError):
                    candidate.validate()


class SignedCliPolicyTests(unittest.TestCase):
    def test_signed_mode_requires_every_public_expectation(self) -> None:
        result = subprocess.run(
            ["python3", str(SCRIPT), "--mode", "signed"],
            cwd=inspector.ROOT,
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn("signed mode requires", result.stderr)
        self.assertIn("--expected-profile-entitlements", result.stderr)

    def test_unsigned_mode_rejects_silently_ignored_signed_expectations(self) -> None:
        result = subprocess.run(
            [
                "python3", str(SCRIPT),
                "--expected-bundle-identifier", "com.keplr.vizor.vault",
            ],
            cwd=inspector.ROOT,
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn("require --mode signed", result.stderr)


class StableSnapshotPolicyTests(unittest.TestCase):
    def test_snapshot_matches_unchanged_input(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            bundle = root / "Input.app"
            snapshot = root / "Snapshot.app"
            bundle.mkdir()
            (bundle / "Runner").write_bytes(b"stable artifact")

            before, after_copy, copied = inspector.create_stable_bundle_snapshot(bundle, snapshot)

            self.assertEqual(before["treeSha256"], after_copy["treeSha256"])
            self.assertEqual(before["treeSha256"], copied["treeSha256"])
            self.assertEqual(copied["path"], str(snapshot))

    def test_input_mutation_during_copy_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            bundle = root / "Input.app"
            snapshot = root / "Snapshot.app"
            bundle.mkdir()
            runner = bundle / "Runner"
            runner.write_bytes(b"before")

            def copy_then_mutate(source, destination, **options):
                result = inspector.shutil.copytree(source, destination, **options)
                runner.write_bytes(b"after")
                return result

            with self.assertRaisesRegex(inspector.InspectionError, "changed while"):
                inspector.create_stable_bundle_snapshot(bundle, snapshot, copy_tree=copy_then_mutate)

    def test_non_file_non_directory_entry_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / "Input.app"
            bundle.mkdir()
            (bundle / "Runner").write_bytes(b"stable artifact")
            os.mkfifo(bundle / "unexpected-pipe")
            with self.assertRaisesRegex(inspector.InspectionError, "unsupported filesystem entry"):
                inspector.bundle_identity(bundle)

    def test_empty_directory_creation_removal_and_mode_changes_fail_closed(self) -> None:
        def create(directory: Path) -> None:
            (directory / "Unexpected").mkdir()

        def remove(directory: Path) -> None:
            (directory / "Empty").rmdir()

        def change_mode(directory: Path) -> None:
            (directory / "Empty").chmod(0o755)

        for name, prepare, mutate in (
            ("create", False, create),
            ("remove", True, remove),
            ("chmod", True, change_mode),
        ):
            with self.subTest(name=name), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                bundle = root / "Input.app"
                snapshot = root / "Snapshot.app"
                bundle.mkdir()
                (bundle / "Runner").write_bytes(b"stable artifact")
                if prepare:
                    empty = bundle / "Empty"
                    empty.mkdir()
                    empty.chmod(0o700)

                def copy_then_mutate(source, destination, **options):
                    result = inspector.shutil.copytree(source, destination, **options)
                    mutate(bundle)
                    return result

                with self.assertRaisesRegex(inspector.InspectionError, "changed while"):
                    inspector.create_stable_bundle_snapshot(bundle, snapshot, copy_tree=copy_then_mutate)


class LinkagePolicyTests(unittest.TestCase):
    def test_current_runner_framework_set_matches_native_preview_artifact(self) -> None:
        runner = inspector.EXPECTED_DEPENDENCIES["Runner"]
        direct_frameworks = {
            dependency
            for dependency in runner
            if dependency.startswith("/System/Library/Frameworks/")
        }
        self.assertEqual(
            direct_frameworks,
            {
                "/System/Library/Frameworks/AVFoundation.framework/AVFoundation",
                "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation",
                "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
                "/System/Library/Frameworks/CoreText.framework/CoreText",
                "/System/Library/Frameworks/CryptoKit.framework/CryptoKit",
                "/System/Library/Frameworks/Foundation.framework/Foundation",
                "/System/Library/Frameworks/LocalAuthentication.framework/LocalAuthentication",
                "/System/Library/Frameworks/QuartzCore.framework/QuartzCore",
                "/System/Library/Frameworks/Security.framework/Security",
                "/System/Library/Frameworks/UIKit.framework/UIKit",
            },
        )
        self.assertTrue({
            "/usr/lib/swift/libswiftCoreImage.dylib",
            "/usr/lib/swift/libswiftMetal.dylib",
        }.issubset(runner))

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
        for dependency in (
            "@rpath/Flutter.framework/Flutter",
            "/System/Library/Frameworks/CryptoKit.framework/CryptoKit",
        ):
            with self.subTest(dependency=dependency):
                observed = expected_linkage()
                observed["Runner"].remove(dependency)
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
            root = Path(temporary)
            bundle = root / "Runner.app"
            bundle.mkdir()
            destination = root / "report.json"
            destination.write_text('{"status":"pass","stale":true}\n', encoding="utf-8")
            pending = destination.with_name(destination.name + ".pending")
            pending.write_text("partial", encoding="utf-8")

            def fail() -> dict:
                raise inspector.InspectionError("rejected")

            with self.assertRaisesRegex(inspector.InspectionError, "rejected"):
                inspector.write_fresh_report(destination, bundle, fail)

            self.assertFalse(destination.exists())
            self.assertFalse(pending.exists())

    def test_success_replaces_stale_report_atomically(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            bundle = root / "Runner.app"
            bundle.mkdir()
            destination = root / "report.json"
            destination.write_text('{"status":"pass","stale":true}\n', encoding="utf-8")
            expected = {"schema": "test", "status": "pass", "inspectionId": "fresh"}

            actual = inspector.write_fresh_report(destination, bundle, lambda: copy.deepcopy(expected))

            self.assertEqual(actual, expected)
            self.assertEqual(json.loads(destination.read_text(encoding="utf-8")), expected)
            self.assertFalse(destination.with_name(destination.name + ".pending").exists())

    def test_serialization_failure_does_not_leave_success_report(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            bundle = root / "Runner.app"
            bundle.mkdir()
            destination = root / "report.json"
            destination.write_text('{"status":"pass","stale":true}\n', encoding="utf-8")
            with self.assertRaises(TypeError):
                inspector.write_fresh_report(destination, bundle, lambda: {"notJson": object()})
            self.assertFalse(destination.exists())
            self.assertFalse(destination.with_name(destination.name + ".pending").exists())

    def test_unsafe_report_paths_do_not_touch_source_or_call_collector(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source_parent = root / "source"
            bundle = source_parent / "Runner.app"
            bundle.mkdir(parents=True)
            sentinel = bundle / "source-sentinel"
            sentinel.write_text("preserve", encoding="utf-8")
            alias = root / "bundle-alias"
            alias.symlink_to(bundle, target_is_directory=True)
            outside = root / "outside-report.json"
            outside.write_text("preserve outside", encoding="utf-8")
            pending = outside.with_name(outside.name + ".pending")
            pending.symlink_to(sentinel)
            called = []

            def collector() -> dict:
                called.append(True)
                return {"status": "pass"}

            for destination in (
                sentinel,
                bundle,
                source_parent,
                Path(bundle.anchor),
                alias / "report.json",
                outside,
            ):
                with self.subTest(destination=destination), self.assertRaisesRegex(
                    inspector.InspectionError,
                    "overlaps the source bundle",
                ):
                    inspector.write_fresh_report(destination, bundle, collector)

            self.assertEqual(called, [])
            self.assertEqual(sentinel.read_text(encoding="utf-8"), "preserve")
            self.assertEqual(outside.read_text(encoding="utf-8"), "preserve outside")
            self.assertTrue(pending.is_symlink())

    def test_cli_rejects_bundle_descendant_report_before_collection(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / "Runner.app"
            bundle.mkdir()
            sentinel = bundle / "source-sentinel"
            sentinel.write_text("preserve", encoding="utf-8")
            result = subprocess.run(
                ["python3", str(SCRIPT), "--bundle", str(bundle), "--report", str(sentinel)],
                cwd=inspector.ROOT,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 1)
            self.assertIn("overlaps the source bundle", result.stderr)
            self.assertEqual(sentinel.read_text(encoding="utf-8"), "preserve")
            self.assertFalse((bundle / "source-sentinel.pending").exists())

    def test_two_bundle_leaf_aliases_to_external_files_fail_before_collection(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            bundle = root / "Runner.app"
            bundle.mkdir()
            (bundle / "Runner").write_bytes(b"public artifact bytes")
            outside_report = root / "outside.json"
            outside_pending = root / "outside.pending"
            outside_report.write_text("preserve report", encoding="utf-8")
            outside_pending.write_text("preserve pending", encoding="utf-8")
            destination = bundle / "inspection.json"
            pending = bundle / "inspection.json.pending"
            destination.symlink_to(outside_report)
            pending.symlink_to(outside_pending)
            called = []

            def collector() -> dict:
                called.append(True)
                return {"status": "pass"}

            with self.assertRaisesRegex(inspector.InspectionError, "overlaps the source bundle"):
                inspector.write_fresh_report(destination, bundle, collector)

            self.assertEqual(called, [])
            self.assertTrue(destination.is_symlink())
            self.assertTrue(pending.is_symlink())
            self.assertEqual(outside_report.read_text(encoding="utf-8"), "preserve report")
            self.assertEqual(outside_pending.read_text(encoding="utf-8"), "preserve pending")


if __name__ == "__main__":
    unittest.main(verbosity=2)
