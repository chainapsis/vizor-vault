"""Build and inspect the exported App Store IPA, not the intermediate archive."""
import json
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


def inspect(ipa, directory, expected):
    subprocess.run(["ditto", "-x", "-k", ipa, directory], check=True)
    bundle = directory / "Payload/Runner.app"
    if list((directory / "Payload").glob("*.app")) != [bundle]:
        raise ValueError("Unexpected IPA payload")
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    if (info["CFBundleShortVersionString"], info["CFBundleVersion"]) != (
            os.environ["RELEASE_VERSION"], os.environ["RELEASE_NUMBER"]):
        raise ValueError("Unexpected exported version")
    args = [sys.executable, ROOT / "scripts/inspect-ios-artifact.py",
            "--mode", "signed", "--bundle", bundle,
            "--expected-bundle-identifier", BUNDLE,
            "--expected-team-identifier", os.environ["APPLE_TEAM_ID"],
            "--expected-distribution-class", "app-store"]
    for key in ("application-identifier", "signing-authority", "signing-certificate-sha256",
                "app-framework-identifier", "flutter-framework-identifier"):
        args.extend(["--expected-" + key, expected[key]])
    for key in ("app-entitlements", "profile-entitlements"):
        file = directory / (key + ".plist")
        file.write_bytes(plistlib.dumps(expected[key]))
        args.extend(["--expected-" + key, file])
    subprocess.run(args, check=True)


def build(profile):
    expected = json.loads(os.environ["IOS_SIGNING_EXPECTATIONS"])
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
        inspect(ipa, directory, expected)
        stage(ipa, destination, checksum)


if __name__ == "__main__":
    build(sys.argv[1])
