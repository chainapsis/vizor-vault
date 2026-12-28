"""Build and inspect the exported App Store IPA, not the intermediate archive."""
import hashlib
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile

from staging import digest, stage

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "app"
BUNDLE = "com.keplr.vizor.vault"


def distribution_authority(certificate):
    # Read the UTF-8 common name from the same DER bytes used for the pin.
    subject = subprocess.run(
        ["openssl", "x509", "-inform", "DER", "-noout", "-subject",
         "-nameopt", "sep_multiline,utf8,sname,esc_ctrl"],
        input=certificate, stdout=subprocess.PIPE, check=True,
    ).stdout.decode("utf-8")
    name, = (line.split("=", 1)[1] for line in subject.splitlines() if line.lstrip().startswith("CN="))
    if not name.startswith("Apple Distribution: "):
        raise ValueError("Expected an Apple Distribution certificate")
    return name


def signing_inputs(profile, profile_bytes):
    # Snapshot the installed profile before Flutter starts. Never select a
    # signing identity or a profile from the archive being checked.
    decoded = plistlib.loads(subprocess.run(
        ["security", "cms", "-D"], input=profile_bytes, stdout=subprocess.PIPE, check=True,
    ).stdout)
    team = os.environ["APPLE_TEAM_ID"]
    prefix, = decoded["ApplicationIdentifierPrefix"]
    certificate, = decoded["DeveloperCertificates"]
    app_id = f"{prefix}.{BUNDLE}"
    allowed = decoded["Entitlements"]
    if (not team or not prefix or decoded["Name"] != profile
            or decoded["TeamIdentifier"] != [team]
            or allowed.get("com.apple.developer.team-identifier") != team
            or allowed.get("application-identifier") != app_id
            or allowed.get("get-task-allow") is not False
            or "ProvisionedDevices" in decoded or decoded.get("ProvisionsAllDevices", False)):
        raise ValueError("Expected the selected Vault App Store distribution profile")
    return {
        "application-identifier": app_id,
        "signing-authority": distribution_authority(certificate),
        "signing-certificate-sha256": hashlib.sha256(certificate).hexdigest(),
        "app-framework-identifier": "io.flutter.flutter.app",
        "flutter-framework-identifier": "io.flutter.flutter",
        "profile-entitlements": allowed,
    }


def app_policy(app_id, actual):
    # Xcode may include the default keychain group and TestFlight flag.
    # A wildcard in the profile must never authorize another app's group.
    required = {
        "application-identifier": app_id,
        "com.apple.developer.team-identifier": os.environ["APPLE_TEAM_ID"],
        "get-task-allow": False,
    }
    optional = {"keychain-access-groups": [app_id], "beta-reports-active": True}
    expected = {**required, **{k: v for k, v in optional.items() if k in actual}}
    if plistlib.dumps(actual) != plistlib.dumps(expected):
        raise ValueError("Unexpected Vault app entitlements")
    return expected


def inspect(ipa, directory, expected, profile_bytes):
    subprocess.run(["ditto", "-x", "-k", ipa, directory], check=True)
    payload = directory / "Payload"
    bundle = payload / "Runner.app"
    if payload.is_symlink() or bundle.is_symlink() or list(payload.glob("*.app")) != [bundle]:
        raise ValueError("Unexpected IPA payload")
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    if (info["CFBundleShortVersionString"], info["CFBundleVersion"]) != (
            os.environ["RELEASE_VERSION"], os.environ["RELEASE_NUMBER"]):
        raise ValueError("Unexpected exported version")
    embedded = bundle / "embedded.mobileprovision"
    if embedded.is_symlink() or not embedded.is_file() or embedded.read_bytes() != profile_bytes:
        raise ValueError("Exported profile differs from the selected signing profile")
    actual = plistlib.loads(subprocess.run(
        ["codesign", "--display", "--xml", "--entitlements", "-", bundle],
        stdout=subprocess.PIPE, check=True,
    ).stdout)
    effective = app_policy(expected["application-identifier"], actual)
    args = [sys.executable, ROOT / "scripts/inspect-ios-artifact.py",
            "--mode", "signed", "--bundle", bundle,
            "--expected-bundle-identifier", BUNDLE,
            "--expected-team-identifier", os.environ["APPLE_TEAM_ID"],
            "--expected-distribution-class", "app-store"]
    for key in ("application-identifier", "signing-authority", "signing-certificate-sha256",
                "app-framework-identifier", "flutter-framework-identifier"):
        args.extend(["--expected-" + key, expected[key]])
    for key, values in (("app-entitlements", effective), ("profile-entitlements", expected["profile-entitlements"])):
        file = directory / (key + ".plist")
        file.write_bytes(plistlib.dumps(values))
        args.extend(["--expected-" + key, file])
    subprocess.run(args, check=True)


def build(profile, profile_path):
    profile_bytes = Path(profile_path).read_bytes()
    expected = signing_inputs(profile, profile_bytes)
    destination = ROOT / "artifacts/mobile-release/Vizor-Vault.ipa"
    export = APP / "build/ios/ipa"
    if destination.exists() or export.exists():
        raise FileExistsError("Use a fresh checkout for IPA export")
    with tempfile.TemporaryDirectory() as temp:
        directory = Path(temp)
        options = directory / "ExportOptions.plist"
        options.write_bytes(plistlib.dumps({
            "method": "app-store-connect",
            "signingStyle": "manual",
            "teamID": os.environ["APPLE_TEAM_ID"],
            "provisioningProfiles": {BUNDLE: profile},
            "manageAppVersionAndBuildNumber": False,
            "uploadSymbols": False,
        }))
        subprocess.run(["fvm", "flutter", "build", "ipa", "--release", "--no-pub",
                        "--build-name=" + os.environ["RELEASE_VERSION"],
                        "--build-number=" + os.environ["RELEASE_NUMBER"],
                        "--export-options-plist=" + str(options)], cwd=APP, check=True)
        ipa, = export.glob("*.ipa")
        checksum = digest(ipa)
        inspect(ipa, directory, expected, profile_bytes)
        stage(ipa, destination, checksum)


if __name__ == "__main__":
    profile, profile_path = sys.argv[1:]
    build(profile, profile_path)
