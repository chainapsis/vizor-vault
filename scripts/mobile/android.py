"""Build one signed arm64 distribution and inspect it before staging."""
import base64
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import zipfile

from staging import digest, stage

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "app"
BUNDLETOOL_SHA256 = "a099cfa1543f55593bc2ed16a70a7c67fe54b1747bb7301f37fdfd6d91028e29"


def property_value(value):
    # Properties.load(InputStream) reads Latin-1 and interprets backslash escapes.
    encoded = value.encode("utf-16-be")
    return "".join(f"\\u{encoded[i:i+2].hex()}" for i in range(0, len(encoded), 2))


def run(*args):
    subprocess.run(args, cwd=APP, check=True)


def inspect_aab(bundle, directory, store, alias, passwords, fingerprint):
    tool = Path(os.environ["BUNDLETOOL_JAR"]).resolve()
    if hashlib.sha256(tool.read_bytes()).hexdigest() != BUNDLETOOL_SHA256:
        raise ValueError("Unexpected bundletool checksum")
    run("java", Path(__file__).with_name("VerifyBundle.java").resolve(), bundle, fingerprint)
    apks = directory / "inspection.apks"
    run("java", "-jar", tool, "build-apks", f"--bundle={bundle}", f"--output={apks}",
        "--mode=universal", f"--ks={store}", f"--ks-key-alias={alias}",
        f"--ks-pass=file:{passwords[0]}", f"--key-pass=file:{passwords[1]}")
    with zipfile.ZipFile(apks) as archive:
        return Path(archive.extract("universal.apk", directory))


def build(kind):
    if kind not in ("apk", "aab"):
        raise ValueError("Expected apk or aab")
    fingerprint = os.environ["ANDROID_SIGNING_SHA256"]
    if not re.fullmatch("[a-fA-F0-9]{64}", fingerprint):
        raise ValueError("Missing or invalid signing certificate pin")
    store_b64, store_password, alias, key_password = (
        os.environ.pop("ANDROID_" + name)
        for name in ("KEYSTORE_B64", "KEYSTORE_PASSWORD", "KEY_ALIAS", "KEY_PASSWORD"))
    for value in (store_b64, store_password, alias, key_password):
        if not value or "\n" in value or "\r" in value:
            raise ValueError("Invalid Android credential")
    destination = ROOT / "artifacts/mobile-release"
    destination.mkdir(parents=True, exist_ok=True)
    output = destination / f"Vizor-Vault.{kind}"
    if output.exists():
        raise FileExistsError("Use a clean staging directory")
    with tempfile.TemporaryDirectory() as private:
        directory = Path(private)
        store = directory / "release.jks"
        store.write_bytes(base64.b64decode(store_b64, validate=True))
        values = dict(storeFile=str(store), storePassword=store_password,
                      keyAlias=alias, keyPassword=key_password)
        props = APP / "android/key.properties"
        handle = os.open(props, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        try:
            with os.fdopen(handle, "w") as stream:
                for name, value in values.items():
                    print(f"{name}={property_value(value)}", file=stream)
            direct = kind == "apk"
            run("fvm", "flutter", "build", "apk" if direct else "appbundle",
                "--release", "--no-pub", "--target-platform=android-arm64",
                "--dart-define=VIZOR_DEGOOGLED=" + str(direct).lower(),
                "--build-name=" + os.environ["RELEASE_VERSION"],
                "--build-number=" + os.environ["RELEASE_NUMBER"])
        finally:
            props.unlink()
        outputs = APP / "build/app/outputs"
        artifact = outputs / ("flutter-apk/app-release.apk" if direct else "bundle/release/app-release.aab")
        expected = digest(artifact)
        apk = artifact
        if not direct:
            passwords = [directory / "store", directory / "key"]
            for file, password in zip(passwords, (store_password, key_password)):
                file.write_text(password, encoding="utf-8")
            apk = inspect_aab(artifact, directory, store, alias, passwords, fingerprint)
        run(sys.executable, ROOT / "scripts/inspect-android-artifact.py", "--profile", "release",
            "--apk", apk, "--expected-certificate-sha256", fingerprint,
            "--expected-version-name", os.environ["RELEASE_VERSION"],
            "--expected-version-code", os.environ["RELEASE_NUMBER"])
        stage(artifact, output, expected)


if __name__ == "__main__":
    try:
        build(sys.argv[1])
    except subprocess.CalledProcessError as error:
        # The command line may contain a signing alias or certificate pin.
        sys.exit(error.returncode)
