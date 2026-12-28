#!/usr/bin/env python3
"""Build and execute one exact Android signing UI semantic case."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import stat
import subprocess
import sys
import time
import zipfile


ROOT = Path(__file__).resolve().parents[1]
ACCOUNT_EVIDENCE = runpy.run_path(str(ROOT / "scripts/account-export-evidence.py"))
LIMITS = json.loads((ROOT / "fixtures/mobile/response-limits.json").read_text())["platform"]
CAPTURE_PREFLIGHT = runpy.run_path(str(ROOT / "scripts/capture-preflight.py"))
PACKAGE = "com.keplr.vizor.vault.e2e"
TEST_PACKAGE = PACKAGE + ".test"
TEST_ID = TEST_PACKAGE + "/com.keplr.vizor.vault.RecoveryInstrumentation"
HEX = set("0123456789abcdef")
SIGNING_SYNTHETIC_ONLY = [
    "vault custody", "public fixture passcode", "decoded camera frames",
    "logical camera lifecycle events",
]
SYNTHETIC_LOGICAL_CLOSE_ORDER = [
    "fixtureConcealed", "fixtureEndpointRetired", "fixtureUnbound",
    "fixtureCameraClosedEvent", "fixtureChannelRetired", "fixtureCaptureUseClosed",
    "fixtureHiddenAck", "fixtureHostReleased",
]
SYNTHETIC_COMMON_FIELDS = {
    "cameraAuthorized", "evidenceScope", "origin", "neutralFragments",
    "physicalToken", "physicalGeneration", "physicalViewId", "sourceHandle",
    "viewCount", "bindCount", "startCount", "replacementViewAttempted",
}
SYNTHETIC_CLOSE_FIELDS = {
    "closedCount", "syntheticPumpWasRunning", "syntheticCoordinatorStopResult",
    "captureCloseRequested", "syntheticLogicalClosureOrder", "appWorkDrained",
    "hiddenAdoptionObserved", "presentationAckExact", "presentationReleased",
    "hostReleasedAfterAck",
}

GATE = runpy.run_path(str(ROOT / "scripts/verify-signing-ui-gate.py"))
source_identity = GATE["source_identity"]
canonical = GATE["canonical"]

CASES = {
    "android-ordinary-completion": {
        "flow": "ordinary",
        "invocations": ("ordinary",),
        "completion": "Done then locked Home",
    },
    "android-pq16-completion": {
        "flow": "pq16",
        "invocations": ("pq16",),
        "completion": "Done then locked Home",
    },
    "android-batch-completion": {
        "flow": "batch",
        "invocations": ("independent",),
        "completion": "Done then locked Home after each request",
    },
    "android-voting-completion": {
        "flow": "voting",
        "invocations": ("voting-single", "voting-multi"),
        "completion": "Done then locked Home",
    },
}
PROFILES = {
    "ordinary": None,
    "pq16": "pq16",
    "independent": "independent",
    "voting-single": "voting-single",
    "voting-multi": "voting-multi",
}
EXPECTED_ROUNDS = {
    "pq16": (("pq16", 0),),
    "ordinary": (
        ("base-ordinary-ironwood", 0),
        ("base-owned-transparent-two-round", 0),
        ("base-owned-transparent-two-round", 1),
        ("base-owned-sapling-ironwood", 0),
        ("base-external-sapling-ironwood", 0),
    ),
    "independent": (
        ("base-owned-transparent-two-round", 0),
        ("base-owned-transparent-two-round", 1),
    ),
    "voting-single": (("voting-single", 0),),
    "voting-multi": (("voting-multi", 0),),
}
EXPECTED_FIXTURE_CASES = {
    "base-owned-sapling-ironwood": 1,
    "base-external-sapling-ironwood": 1,
    "base-ordinary-ironwood": 1,
    "base-owned-transparent-two-round": 2,
    "nfkd-hidden-owned-transparent-two-round": 2,
    "voting-single": 1,
    "voting-multi": 1,
    "pq16": 1,
}


class AdapterError(RuntimeError):
    pass


def digest(path: Path) -> str:
    value = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(block)
    return value.hexdigest()


def sha_bytes(value: bytes) -> str:
    return hashlib.sha256(value).hexdigest()


def require_sha(value: object, label: str) -> str:
    if not isinstance(value, str) or len(value) != 64 or set(value) - HEX:
        raise AdapterError(f"invalid {label}")
    return value


def bounded_regular(path: Path, maximum: int, label: str) -> None:
    info = path.lstat()
    if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1
            or not 0 < info.st_size <= maximum or path.is_symlink()):
        raise AdapterError(f"invalid {label}: {path}")


def bounded_json(path: Path, maximum: int = 96 * 1024) -> dict:
    bounded_regular(path, maximum, "bounded JSON")
    try:
        value = json.loads(path.read_bytes())
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise AdapterError(f"invalid JSON: {path}") from error
    if not isinstance(value, dict):
        raise AdapterError(f"expected JSON object: {path}")
    return value


def atomic_json(path: Path, value: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(path.suffix + ".pending")
    temporary.write_bytes(canonical(value))
    temporary.replace(path)


def command(arguments: list[object], *, cwd: Path = ROOT, timeout: int = 60) -> str:
    result = subprocess.run(
        [str(item) for item in arguments], cwd=cwd, capture_output=True, text=True,
        timeout=timeout,
    )
    if result.returncode:
        raise AdapterError(f"{Path(str(arguments[0])).name} failed with exit {result.returncode}")
    return result.stdout.strip()


def find_android_tools() -> tuple[Path, Path]:
    inspection = runpy.run_path(str(ROOT / "scripts/inspect-android-artifact.py"))
    try:
        sdk, _, aapt, _ = inspection["find_build_tools"]()
    except RuntimeError as error:
        raise AdapterError(str(error)) from error
    adb = sdk / "platform-tools/adb"
    if not adb.is_file() or not aapt.is_file():
        raise AdapterError("Android SDK adb and aapt2 are required")
    return adb, aapt


def load_resources(path: Path, expected_owner: str, serial: str,
                   avd: str) -> tuple[dict, str]:
    CAPTURE_PREFLIGHT["validate_target"]("android", serial)
    # Reject a physical-looking serial before any adb command can be constructed.
    if re.fullmatch(r"emulator-[0-9]+", serial) is None:
        raise AdapterError("This lane refuses physical devices")
    resources = bounded_json(path)
    if not expected_owner or resources.get("owner") != expected_owner:
        raise AdapterError("Platform test resources belong to another task")
    android = resources.get("android_emulator")
    if not isinstance(android, dict) or type(android.get("port")) is not int \
            or not isinstance(android.get("name"), str):
        raise AdapterError("Platform test resources omit the owned Android emulator")
    if serial != f"emulator-{android['port']}" or avd != android["name"]:
        raise AdapterError("CLI target does not match the task-owned Android emulator")
    return resources, digest(path)


def validate_owned_emulator(adb: Path, serial: str, avd: str) -> tuple[list[object], dict]:
    target: list[object] = [adb, "-s", serial]
    names = command(target + ["emu", "avd", "name"]).splitlines()
    if not names or names[0].strip() != avd:
        raise AdapterError("Emulator AVD does not match the explicitly selected owner")
    if command(target + ["shell", "getprop", "ro.kernel.qemu"]) != "1":
        raise AdapterError("Target is not an Android emulator")
    if command(target + ["shell", "settings", "get", "global", "airplane_mode_on"]) != "1":
        raise AdapterError("Owned Android emulator must already be in airplane mode")
    boot_id = command(target + ["shell", "cat", "/proc/sys/kernel/random/boot_id"])
    if re.fullmatch(r"[0-9a-f-]{36}", boot_id) is None:
        raise AdapterError("Android emulator boot identity is invalid")
    return target, {
        "serial": serial,
        "avd": avd,
        "bootId": boot_id,
        "model": command(target + ["shell", "getprop", "ro.product.model"]),
        "api": command(target + ["shell", "getprop", "ro.build.version.sdk"]),
        "airplaneMode": True,
    }


def gradle_wrapper() -> Path:
    wrapper = ROOT / "app/android/gradlew"
    properties = ROOT / "app/android/gradle/wrapper/gradle-wrapper.properties"
    jar = ROOT / "app/android/gradle/wrapper/gradle-wrapper.jar"
    for path in (wrapper, properties, jar):
        if not path.is_file() or path.is_symlink():
            raise AdapterError("Gradle wrapper is incomplete")
    values = properties.read_text().splitlines()
    if "distributionUrl=https\\://services.gradle.org/distributions/gradle-9.3.1-all.zip" not in values \
            or "distributionSha256Sum=17f277867f6914d61b1aa02efab1ba7bb439ad652ca485cd8ca6842fccec6e43" not in values:
        raise AdapterError("Gradle distribution pin changed")
    return wrapper


def run_build(output: Path) -> tuple[dict, Path, Path]:
    build_log = output / "build.log"
    tasks = (":app:assembleE2e", ":app:assembleE2eAndroidTest")
    build_command = [
        str(gradle_wrapper()), "--console=plain", "-PvaultNativeE2e=true", *tasks,
    ]
    started = time.time_ns()
    with build_log.open("xb") as stream:
        result = subprocess.run(
            build_command, cwd=ROOT / "app/android", stdout=stream,
            stderr=subprocess.STDOUT, timeout=900,
        )
    finished = time.time_ns()
    if result.returncode:
        raise AdapterError(f"Android signing UI build exited {result.returncode}")
    task_lines = set(build_log.read_text(errors="replace").splitlines())
    for task in tasks:
        if not any(f"> Task {task}{status}" in task_lines for status in ("", " UP-TO-DATE", " FROM-CACHE")):
            raise AdapterError(f"Android signing UI build omitted or skipped {task}")
    app, test = built_apks()
    return ({
        "command": build_command,
        "exitCode": result.returncode,
        "startedNs": started,
        "finishedNs": finished,
        "logSha256": digest(build_log),
    }, app, test)


def built_apks() -> tuple[Path, Path]:
    app = ROOT / "app/build/app/outputs/apk/e2e/app-e2e.apk"
    test = ROOT / "app/build/app/outputs/apk/androidTest/e2e/app-e2e-androidTest.apk"
    bounded_regular(app, 512 * 1024 * 1024, "E2E app APK")
    bounded_regular(test, 512 * 1024 * 1024, "E2E test APK")
    return app, test


TARGET = ROOT / (os.environ.get("CARGO_TARGET_DIR") or "target")
VERIFIER = TARGET / "debug/verify_signing_round_app_response"


def prepare_build(output: Path, identity: dict) -> tuple[dict, Path, Path]:
    build, app, test = run_build(output)
    command(["cargo", "build", "--locked", "--offline", "-p", "vizor-vault-test-host",
             "--bin", VERIFIER.name, "--target-dir", TARGET], timeout=1800)
    build["verifierSha256"] = digest(VERIFIER)
    if source_identity() != identity:
        raise AdapterError("source identity changed during Android signing UI build")
    build.update(appSha256=digest(app), testArtifactSha256=digest(test))
    atomic_json(output / "build-receipt.json", {"source": identity, "build": build})
    return build, app, test


def load_prebuilt(output: Path, identity: dict) -> tuple[dict, Path, Path]:
    receipt = bounded_json(output / "build-receipt.json")
    build = receipt["build"]
    app, test = built_apks()
    if (receipt.get("source") != identity or build["exitCode"] != 0
            or build["verifierSha256"] != digest(VERIFIER)
            or build["appSha256"] != digest(app) or build["testArtifactSha256"] != digest(test)):
        raise AdapterError("Android preflight build does not match source or APKs")
    return build, app, test


def verify_apk_package(aapt: Path, apk: Path, expected: str) -> None:
    badging = command([aapt, "dump", "badging", apk], timeout=120)
    if re.search(rf"^package: name='{re.escape(expected)}'", badging, re.MULTILINE) is None:
        raise AdapterError(f"APK is outside isolated package {expected}")


def pull_error_context(stderr: bytes) -> str:
    # adb may quote device identifiers and local or remote paths. Emit fixed labels only.
    if not stderr:
        return "no stderr"
    message = stderr.lower()
    for pattern, label in (
        (b"no such file or directory", "missing file"),
        (b"permission denied", "permission denied"),
        (b"device offline", "device offline"),
        (b"no space left on device", "no space"),
    ):
        if pattern in message:
            return label
    return "unclassified"


def adb_failure_context(stdout: str, stderr: str) -> str:
    # Prefer the package manager's structured INSTALL_* refusal over adb's
    # generic wrapper line so callers can see the actual install failure.
    combined = "\n".join(part for part in (stderr, stdout) if part)
    for pattern in (r"Failure \[[^\]\r\n]{1,300}\]", r"\bINSTALL_[A-Z0-9_]+\b"):
        match = re.search(pattern, combined, re.IGNORECASE)
        if match:
            return match.group(0)
    for line in reversed(combined.splitlines()):
        line = line.strip()
        if line:
            return line[:200]
    return "no adb error text"


def package_paths(target: list[object], package: str) -> list[str]:
    result = subprocess.run(
        [str(item) for item in target + ["shell", "pm", "path", package]],
        cwd=ROOT, capture_output=True, text=True, timeout=60,
    )
    stdout = (result.stdout or "").strip()
    stderr = (result.stderr or "").strip()
    if result.returncode == 0 and not stderr:
        return stdout.splitlines() if stdout else []
    if result.returncode == 1 and not stdout and not stderr:
        return []
    raise AdapterError(
        f"failed to inspect {package} package path "
        f"(adb pm path exit {result.returncode}, {adb_failure_context(stdout, stderr)})"
    )


def wait_for_package_manager(target: list[object], *, attempts: int = 120) -> None:
    for attempt in range(attempts):
        try:
            paths = package_paths(target, "android")
        except AdapterError:
            paths = []
        if any(line.startswith("package:") for line in paths):
            return
        if attempt + 1 < attempts:
            time.sleep(1)
    raise AdapterError("Android package manager did not answer pm path before the first case")


def install_e2e_package(target: list[object], package: str, apk: Path) -> None:
    result = subprocess.run(
        [str(item) for item in target + ["install", "-r", apk]],
        cwd=ROOT, capture_output=True, text=True, timeout=180,
    )
    if result.returncode:
        raise AdapterError(
            f"failed to install {package} "
            f"(adb install exit {result.returncode}, {adb_failure_context(result.stdout, result.stderr)})"
        )


def remove_existing_e2e_package(target: list[object], package: str) -> bool:
    if not package_paths(target, package):
        return False
    result = subprocess.run(
        [str(item) for item in target + ["uninstall", package]],
        cwd=ROOT, capture_output=True, text=True, timeout=180,
    )
    if result.returncode or (result.stdout or "").strip() != "Success":
        raise AdapterError(
            f"failed to remove existing E2E package {package} "
            f"(adb uninstall exit {result.returncode}, {adb_failure_context(result.stdout, result.stderr)})"
        )
    if package_paths(target, package):
        raise AdapterError(f"existing E2E package {package} remains installed after removal")
    return True


def installed_apk(target: list[object], package: str, destination: Path,
                  expected_sha: str) -> dict:
    paths = package_paths(target, package)
    if len(paths) != 1 or re.fullmatch(
            r"package:/data/app/[A-Za-z0-9_./=+~\-]+/base\.apk", paths[0]) is None:
        raise AdapterError(f"{package} does not have one bounded installed base APK")
    remote = paths[0].removeprefix("package:")
    result = subprocess.run(
        [str(item) for item in target + ["shell", "sha256sum", remote]],
        cwd=ROOT, capture_output=True, timeout=180)
    if result.returncode:
        raise AdapterError(f"failed to hash installed artifact for {package} "
                           f"(adb sha256sum exit {result.returncode}, {pull_error_context(result.stderr)})")
    if result.stdout.split() != [expected_sha.encode(), remote.encode()] or result.stderr:
        raise AdapterError(f"installed APK differs from selected artifact for {package}")
    return {"package": package, "remotePath": remote, "sha256": expected_sha}


def matches_installation(target, selected):
    for apk, package in selected:
        if not package_paths(target, package):
            return False
        try:
            installed_apk(target, package, None, digest(apk))
        except AdapterError as error:
            if "differs from selected artifact" in str(error):
                return False
            raise
    return True


def install_build(target: list[object], aapt: Path, app: Path, test: Path,
                  output: Path) -> tuple[dict, dict]:
    selected = ((app, PACKAGE, "installed-app.apk"),
                (test, TEST_PACKAGE, "installed-test.apk"))
    for apk, package, name in selected:
        verify_apk_package(aapt, apk, package)
    reuse = matches_installation(target, [(apk, package) for apk, package, _ in selected])
    if reuse:
        for package in (TEST_PACKAGE, PACKAGE):
            if command(target + ["shell", "pm", "clear", package]) != "Success":
                raise AdapterError("failed to clear matching E2E installation")
    else:
        for package in (TEST_PACKAGE, PACKAGE):
            remove_existing_e2e_package(target, package)
    records = []
    for apk, package, name in selected:
        sha = digest(apk)
        if not reuse:
            install_e2e_package(target, package, apk)
        records.append(installed_apk(target, package, output / name, sha))
    return ({"appSha256": records[0]["sha256"],
             "testArtifactSha256": records[1]["sha256"]},
            {"artifacts": records})


def instrumentation_command(target: list[object], invocation: str) -> list[object]:
    value = target + [
        "shell", "am", "instrument", "-r", "-w",
        "-e", "lane", "signing-round",
        "-e", "fixtureNetwork", "testnet",
    ]
    profile = PROFILES[invocation]
    if profile is not None:
        value += ["-e", "signingRoundProfile", profile]
        if profile in {"independent", "pq16", "voting-single", "voting-multi"}:
            value += ["-e", "preseededWallet", "true"]
    return value + [TEST_ID]


def parse_instrumentation(raw: str) -> dict:
    codes = re.findall(r"^INSTRUMENTATION_CODE:\s*(-?[0-9]+)\s*$", raw, re.MULTILINE)
    if codes != ["-1"] or "INSTRUMENTATION_FAILED" in raw:
        raise AdapterError("Android instrumentation did not finish exactly once with code -1")
    prefix = "INSTRUMENTATION_RESULT: signingRoundEvidence="
    matches = [line[len(prefix):] for line in raw.splitlines() if line.startswith(prefix)]
    if len(matches) != 1 or not 0 < len(matches[0].encode()) <= 4 * 1024 * 1024:
        raise AdapterError("Android instrumentation omitted unique bounded signing-round evidence")
    try:
        value = json.loads(matches[0])
    except json.JSONDecodeError as error:
        raise AdapterError("Android signing-round evidence is invalid JSON") from error
    if not isinstance(value, dict):
        raise AdapterError("Android signing-round evidence is not an object")
    return value


def apk_fixture(app_apk: Path, case: str, round_index: int, suffix: str) -> bytes:
    name = f"assets/signing-round-v1/{case}/rounds/{round_index:03d}-{suffix}"
    with zipfile.ZipFile(app_apk) as archive:
        matches = [item for item in archive.infolist() if item.filename == name]
        if len(matches) != 1 or not 0 < matches[0].file_size <= 4 * 1024 * 1024:
            raise AdapterError(f"installed app APK omitted exact signing-round asset {name}")
        return archive.read(matches[0])


def apk_fixture_index(app_apk: Path) -> dict[str, dict]:
    prefix = "assets/signing-round-v1/"
    with zipfile.ZipFile(app_apk) as archive:
        entries = [item for item in archive.infolist() if item.filename.startswith(prefix)]
        if len({item.filename for item in entries}) != len(entries):
            raise AdapterError("installed signing-round fixture contains duplicate APK entries")
        index_entries = [item for item in entries if item.filename == prefix + "index.json"]
        if len(index_entries) != 1 or not 0 < index_entries[0].file_size <= 1024 * 1024:
            raise AdapterError("installed app APK omitted the shared signing-round fixture manifest")
        try:
            index = json.loads(archive.read(index_entries[0]))
        except (UnicodeDecodeError, json.JSONDecodeError) as error:
            raise AdapterError("shared signing-round fixture manifest is invalid JSON") from error
        if (not isinstance(index, dict)
                or set(index) != {"schema", "network", "cases", "files", "kinds"}
                or index["schema"] != "vault.signing-round-app-e2e-fixtures.v1"
                or index["network"] != "testnet"):
            raise AdapterError("shared signing-round fixture manifest identity changed")
        kinds = index["kinds"]
        if (kinds != {"account": 1, "roundRequest": 4, "roundResponse": 5}
                or any(type(kind) is not int for kind in kinds.values())):
            raise AdapterError("Invalid QR message kinds")
        cases = index["cases"]
        if (not isinstance(cases, list)
                or any(not isinstance(item, dict) or set(item) != {"case", "roundCount"}
                       for item in cases)
                or {item["case"]: item["roundCount"] for item in cases}
                   != EXPECTED_FIXTURE_CASES
                or len(cases) != len(EXPECTED_FIXTURE_CASES)):
            raise AdapterError("shared signing-round fixture case inventory changed")
        files = index["files"]
        if not isinstance(files, list):
            raise AdapterError("shared signing-round fixture file inventory is invalid")
        committed: dict[str, dict] = {}
        for entry in files:
            if (not isinstance(entry, dict) or set(entry) != {"path", "bytes", "sha256"}
                    or not isinstance(entry["path"], str)
                    or Path(entry["path"]).is_absolute() or ".." in Path(entry["path"]).parts
                    or type(entry["bytes"]) is not int
                    or not 0 < entry["bytes"] <= 4 * 1024 * 1024):
                raise AdapterError("shared signing-round fixture commitment is invalid")
            require_sha(entry["sha256"], "fixture commitment digest")
            if entry["path"] in committed:
                raise AdapterError("shared signing-round fixture commitment is duplicated")
            committed[entry["path"]] = entry
        actual_paths = {item.filename.removeprefix(prefix) for item in entries
                        if item.filename != prefix + "index.json" and not item.is_dir()}
        if set(committed) != actual_paths:
            raise AdapterError("installed fixture files differ from the shared manifest")
        for relative, entry in committed.items():
            matches = [item for item in entries if item.filename == prefix + relative]
            if len(matches) != 1 or matches[0].file_size != entry["bytes"]:
                raise AdapterError("installed fixture size differs from the shared manifest")
            data = archive.read(prefix + relative)
            if len(data) != entry["bytes"] or sha_bytes(data) != entry["sha256"]:
                raise AdapterError("installed fixture differs from the shared manifest")
    for case in EXPECTED_FIXTURE_CASES:
        if f"{case}/account-pairing.pb" in committed:
            raise AdapterError("obsolete account-pairing fixture remains in the shared manifest")
        if f"{case}/account-export.pb" not in committed:
            raise AdapterError("semantic account export is absent from the shared manifest")
    return {"files": committed, "kinds": kinds}


def validate_pixel_evidence(value: object, frames: list[list[int]]) -> list[dict]:
    fields = {
        "frameCount", "framePolicy", "pixelDecode", "matchesNativeMatrixFragments",
        "captureAttempts", "frames",
    }
    if not isinstance(value, dict) or set(value) != fields:
        raise AdapterError("Android displayed-response evidence shape changed")
    records = value["frames"]
    if (type(value["frameCount"]) is not int or value["frameCount"] != len(frames)
            or value["framePolicy"] != f"1..{LIMITS['maximumFrames']}"
            or value["pixelDecode"] != "ZXing QR detector from displayed response screenshot crop"
            or value["matchesNativeMatrixFragments"] is not True
            or not isinstance(value["captureAttempts"], list)
            or not isinstance(records, list) or len(records) != len(frames)):
        raise AdapterError("Android displayed-response evidence is incomplete")
    record_fields = {
        "expectedOrdinal", "observedOrdinalBefore", "observedOrdinalAfter", "total",
        "attempt", "decoded", "decodeError", "expectedSha256", "observedSha256",
        "pngSha256", "sandboxPath", "ordinalStable", "matchesExpected",
    }
    for index, (record, frame) in enumerate(zip(records, frames), 1):
        expected = {"expectedOrdinal": index, "observedOrdinalBefore": index,
                    "observedOrdinalAfter": index, "total": len(frames)}
        if (not isinstance(record, dict) or set(record) != record_fields
                or any(type(record.get(key)) is not int or record[key] != item
                       for key, item in expected.items())
                or type(record["attempt"]) is not int or not 1 <= record["attempt"] <= 30
                or record["decoded"] != frame or record["decodeError"] is not None
                or record["expectedSha256"] != sha_bytes(bytes(frame))
                or record["observedSha256"] != sha_bytes(bytes(frame))
                or record["ordinalStable"] is not True or record["matchesExpected"] is not True):
            raise AdapterError("Android displayed-response frame is not exact")
        require_sha(record["pngSha256"], "response PNG digest")
        if not isinstance(record["sandboxPath"], str) or not 1 <= len(record["sandboxPath"]) <= 4096:
            raise AdapterError("Android response PNG path is invalid")
    return records


def validate_round(value: object, expected: tuple[str, int], app_apk: Path,
                   kinds: dict[str, int]) -> dict:
    fields = {
        "case", "round", "requestFrameCount", "requestSha256",
        "acceptedFixtureResponseSha256", "protectedReadDelta", "authenticationEventDelta",
        "selectedPayloadReadDelta", "selectedPasscodePromptDelta",
        "syntheticOsAuthenticationPromptDelta",
        "responseMatrices", "decodedResponseFrames", "displayedResponseFrames",
    }
    case, round_index = expected
    if not isinstance(value, dict) or set(value) != fields:
        raise AdapterError("Android signing-round case evidence shape changed")
    request = apk_fixture(app_apk, case, round_index, "request.pb")
    response = apk_fixture(app_apk, case, round_index, "response.pb")
    try:
        frame_manifest = json.loads(
            apk_fixture(app_apk, case, round_index, "request-frames.json"))
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise AdapterError("installed app APK request-frame fixture is invalid") from error
    if (not isinstance(frame_manifest, dict)
            or set(frame_manifest) != {"schema", "message", "kind", "fragmentDataBytes", "frames"}
            or frame_manifest["schema"] != "vault.signing-round-app-e2e-frames.v1"
            or frame_manifest["message"] != "SigningRoundRequest"
            or frame_manifest["kind"] != kinds["roundRequest"]
            or type(frame_manifest["fragmentDataBytes"]) is not int
            or not 1 <= frame_manifest["fragmentDataBytes"] <= 1536
            or not isinstance(frame_manifest["frames"], list)
            or not frame_manifest["frames"]
            or any(not isinstance(frame, list) or len(frame) > 1568
                   or frame[:4] != [8, 1, 16, 4]
                   or any(type(b) is not int or not 0 <= b <= 255 for b in frame) for frame in frame_manifest["frames"])):
        raise AdapterError("installed app APK request-frame fixture changed")
    request_count = len(frame_manifest["frames"])
    if case == "pq16" and request_count != 18:
        raise AdapterError("expected 18 PQ16 request frames")
    if (value["case"] != case or type(value["round"]) is not int or value["round"] != round_index
            or type(value["requestFrameCount"]) is not int
            or value["requestFrameCount"] != request_count
            or value["requestSha256"] != sha_bytes(request)
            or value["acceptedFixtureResponseSha256"] != sha_bytes(response)
            or type(value["protectedReadDelta"]) is not int or value["protectedReadDelta"] < 0
            or type(value["selectedPayloadReadDelta"]) is not int
            or value["selectedPayloadReadDelta"] != 1
            or type(value["selectedPasscodePromptDelta"]) is not int
            or value["selectedPasscodePromptDelta"] != 1
            or type(value["syntheticOsAuthenticationPromptDelta"]) is not int
            or value["syntheticOsAuthenticationPromptDelta"] != 0
            or value["authenticationEventDelta"] != 2
            or type(value["authenticationEventDelta"]) is not int):
        raise AdapterError("Android signing-round case changed its exact fixture or authorization facts")
    decoded = value["decodedResponseFrames"]
    if (not isinstance(decoded, list) or not (len(decoded) == 142 if case == "pq16" else 1 <= len(decoded) <= LIMITS["maximumFrames"])
            or any(not isinstance(frame, list) or len(frame) > 1568
                   or frame[:4] != [8, 1, 16, 5]
                   or any(type(b) is not int or not 0 <= b <= 255 for b in frame) for frame in decoded)):
        raise AdapterError("Android decoded response frames are invalid")
    matrices = value["responseMatrices"]
    matrix_frames = matrices.get("frames") if isinstance(matrices, dict) else None
    if (not isinstance(matrices, dict) or set(matrices) != {"version", "frames"}
            or matrices["version"] != 1 or type(matrices["version"]) is not int
            or not isinstance(matrix_frames, list) or len(matrix_frames) != len(decoded)):
        raise AdapterError("Android native response matrices are incomplete")
    for index, frame in enumerate(matrix_frames):
        if (not isinstance(frame, dict) or set(frame) != {"index", "count", "size", "modules"}
                or frame["index"] != index or type(frame["index"]) is not int
                or frame["count"] != len(decoded) or type(frame["count"]) is not int
                or type(frame["size"]) is not int or not 21 <= frame["size"] <= LIMITS["maximumSide"]
                or not isinstance(frame["modules"], str)
                or len(frame["modules"]) != frame["size"] * frame["size"]
                or set(frame["modules"]) - {"0", "1"}):
            raise AdapterError("Android native response matrix shape changed")
    validate_pixel_evidence(value["displayedResponseFrames"], decoded)
    return value


def _exact_int(value: object, *, minimum: int = 0) -> bool:
    return type(value) is int and value >= minimum


def _capture_handle(value: object) -> bool:
    return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{64}", value) is not None


def _validate_synthetic_common(record: object, expected_fields: set[str]) -> dict:
    if not isinstance(record, dict) or set(record) != expected_fields:
        raise AdapterError("Android synthetic logical-capture evidence shape changed")
    if (record["cameraAuthorized"] is not True
            or record["evidenceScope"] != "synthetic_logical_capture"
            or record["origin"] != "unified"
            or not _exact_int(record["neutralFragments"], minimum=1)
            or record["neutralFragments"] != 1
            or not _exact_int(record["physicalToken"], minimum=1)
            or not _exact_int(record["physicalGeneration"])
            or not _exact_int(record["physicalViewId"])
            or not _capture_handle(record["sourceHandle"])
            or any(not _exact_int(record[key], minimum=1) or record[key] != 1
                   for key in ("viewCount", "bindCount", "startCount"))
            or record["replacementViewAttempted"] is not False):
        raise AdapterError("Android synthetic logical-capture origin is invalid")
    return record


def _validate_synthetic_close(record: dict, *, hidden: bool) -> None:
    if (not _exact_int(record["closedCount"], minimum=1)
            or record["closedCount"] != 1
            or record["syntheticPumpWasRunning"] is not True
            or record["syntheticCoordinatorStopResult"] != "CLOSED"
            or record["captureCloseRequested"] is not True
            or record["syntheticLogicalClosureOrder"] != SYNTHETIC_LOGICAL_CLOSE_ORDER
            or record["appWorkDrained"] is not True
            or record["hiddenAdoptionObserved"] is not hidden
            or record["presentationAckExact"] is not True
            or record["presentationReleased"] is not True
            or record["hostReleasedAfterAck"] is not True):
        raise AdapterError("Android synthetic logical capture did not close, drain and release exactly")


def validate_synthetic_request_handoff(record: object, frame_count: int) -> None:
    fields = SYNTHETIC_COMMON_FIELDS | SYNTHETIC_CLOSE_FIELDS | {
        "selection", "consumerEpoch", "samePhysicalAdmission", "immutableOrigin",
        "selectedHandle", "selectedPurpose", "selectedToken", "selectedViewId",
        "selectedGeneration", "selectedTailFirstOrdinal", "selectedTailCount",
        "selectedPlatformResultCount", "firstFragmentReinjected", "selectedMailboxRead",
        "selectedMailboxRevision", "selectedMailboxPhase", "selectedMailboxConsumed",
    }
    value = _validate_synthetic_common(record, fields)
    _validate_synthetic_close(value, hidden=True)
    if (not _exact_int(frame_count, minimum=2)
            or value["selection"] != "request"
            or not _exact_int(value["consumerEpoch"], minimum=1)
            or value["consumerEpoch"] != 2
            or value["samePhysicalAdmission"] is not True
            or value["immutableOrigin"] is not True
            or not _capture_handle(value["selectedHandle"])
            or value["selectedHandle"] == value["sourceHandle"]
            or value["selectedPurpose"] != "REQUEST_REVIEW"
            or value["selectedToken"] != value["physicalToken"]
            or type(value["selectedToken"]) is not int
            or value["selectedViewId"] != value["physicalViewId"]
            or type(value["selectedViewId"]) is not int
            or value["selectedGeneration"] != value["physicalGeneration"]
            or type(value["selectedGeneration"]) is not int
            or not _exact_int(value["selectedTailFirstOrdinal"], minimum=1)
            or value["selectedTailFirstOrdinal"] != 2
            or not _exact_int(value["selectedTailCount"])
            or value["selectedTailCount"] != frame_count - 1
            or not _exact_int(value["selectedPlatformResultCount"])
            or value["selectedPlatformResultCount"] != 0
            or value["firstFragmentReinjected"] is not False
            or value["selectedMailboxRead"] is not True
            or not _exact_int(value["selectedMailboxRevision"], minimum=1)
            or value["selectedMailboxRevision"] != frame_count
            or value["selectedMailboxPhase"] != "scanReady"
            or value["selectedMailboxConsumed"] is not True):
        raise AdapterError("Android request handoff changed identity, epoch, mailbox or fragment order")


def validate_synthetic_address_handoff(record: object) -> None:
    fields = SYNTHETIC_COMMON_FIELDS | SYNTHETIC_CLOSE_FIELDS | {
        "selection", "firstFragmentReinjected", "samePhysicalAdmission", "selectedHandle",
        "selectedPurpose", "selectedToken", "selectedViewId", "selectedGeneration",
    }
    value = _validate_synthetic_common(record, fields)
    _validate_synthetic_close(value, hidden=True)
    if (value["selection"] != "address"
            or value["firstFragmentReinjected"] is not False
            or value["samePhysicalAdmission"] is not True
            or not _capture_handle(value["selectedHandle"])
            or value["selectedHandle"] == value["sourceHandle"]
            or value["selectedPurpose"] != "RECEIVE_ADDRESS"
            or value["selectedToken"] != value["physicalToken"]
            or type(value["selectedToken"]) is not int
            or value["selectedViewId"] != value["physicalViewId"]
            or type(value["selectedViewId"]) is not int
            or value["selectedGeneration"] != value["physicalGeneration"]
            or type(value["selectedGeneration"]) is not int):
        raise AdapterError("Android address handoff changed the selected capture identity")


def validate_synthetic_unknown_handoff(record: object) -> None:
    fields = SYNTHETIC_COMMON_FIELDS | SYNTHETIC_CLOSE_FIELDS | {
        "unsupportedObserved", "retiredWithoutSelection",
    }
    value = _validate_synthetic_common(record, fields)
    _validate_synthetic_close(value, hidden=False)
    if (value["unsupportedObserved"] is not True
            or value["retiredWithoutSelection"] is not True):
        raise AdapterError("Android unsupported capture did not retire without selection")


def validate_synthetic_capture_snapshot(value: object, records: list[dict]) -> None:
    fields = {
        "schema", "physicalCameraEvidence", "activeCapture", "captureCount",
        "allReleased", "syntheticCaptureResourcesReleased", "records",
    }
    if (not isinstance(value, dict) or set(value) != fields
            or value["schema"] != "vizor.sm25.synthetic-logical-capture.v2"
            or value["physicalCameraEvidence"] is not False
            or value["activeCapture"] is not False
            or not _exact_int(value["captureCount"])
            or value["captureCount"] != len(records)
            or value["allReleased"] is not True
            or value["syntheticCaptureResourcesReleased"] is not True
            or value["records"] != records):
        raise AdapterError("Android synthetic capture runtime snapshot is not exact")


def validate_unified_handoffs(value: object, invocation: str,
                              request_counts: list[int]) -> list[dict]:
    # Ordinary also opens the second request first and cancels it before approval.
    counts = [request_counts[0], request_counts[2], *request_counts[1:]] if invocation == "ordinary" else request_counts
    if not isinstance(value, list) or len(value) != len(counts):
        raise AdapterError("missing exact neutral handoffs")
    for record, count in zip(value, counts):
        validate_synthetic_request_handoff(record, count)
    for key in ("sourceHandle", "selectedHandle"):
        if len({record[key] for record in value}) != len(counts):
            raise AdapterError("independent scans reused a handle")
    return value


def validate_second_request_cancellation(value: object, invocation: str) -> None:
    if invocation != "ordinary":
        if value is not None:
            raise AdapterError(
                "Android non-ordinary signing-round evidence reported a second-request cancellation"
            )
        return
    if not isinstance(value, dict) or set(value) != {
        "selectedPayloadReadsBefore", "selectedPayloadReadsAfter",
        "selectedPayloadReadDelta", "backActionReturned", "ownerPhaseAfterBack",
        "selectedPayloadReadsAfterBack", "selectedPayloadReadsAfterCancel",
        "requestOwnersAfterCancel",
    }:
        raise AdapterError("Android second-request cancellation observation shape changed")
    before = value["selectedPayloadReadsBefore"]
    after = value["selectedPayloadReadsAfter"]
    delta = value["selectedPayloadReadDelta"]
    after_back = value["selectedPayloadReadsAfterBack"]
    after_cancel = value["selectedPayloadReadsAfterCancel"]
    owners = value["requestOwnersAfterCancel"]
    if (type(before) is not int or before != 1
            or type(after) is not int or after != 1
            or type(delta) is not int or delta != 0
            or value["backActionReturned"] is not True
            or value["ownerPhaseAfterBack"] != "REVIEW"
            or type(after_back) is not int or after_back != before
            or type(after_cancel) is not int or after_cancel != before
            or type(owners) is not int or owners != 0):
        raise AdapterError(
            "Android second request must stay in review on Back, retire on explicit "
            "cancellation and retain exactly one prior selected-payload read"
        )


def validate_evidence(value: dict, invocation: str, app_apk: Path,
                      expected_app_sha: str) -> list[dict]:
    bounded_regular(app_apk, 512 * 1024 * 1024, "installed fixture app APK")
    require_sha(expected_app_sha, "selected app artifact digest")
    if digest(app_apk) != expected_app_sha:
        raise AdapterError("fixture authority differs from selected installed app artifact")
    fixture_contract = apk_fixture_index(app_apk)
    fields = {
        "schema", "syntheticOnly", "network", "profile", "preseededWallet",
        "hiddenOpen", "hiddenPairing", "hiddenBackground", "pairingSha256", "pairing", "cases",
        "secondRequestCancellation", "syntheticLogicalHandoffs", "finalNative",
    }
    profile = PROFILES[invocation] or "all"
    if (set(value) != fields or value.get("schema") != "vault.android-signing-round-app-e2e.v2"
            or value.get("syntheticOnly") != SIGNING_SYNTHETIC_ONLY
            or value.get("preseededWallet") is not (invocation != "ordinary")
            or value.get("network") != "testnet" or value.get("profile") != profile
            or any(value.get(key) is not None
                   for key in ("hiddenOpen", "hiddenPairing", "hiddenBackground"))):
        raise AdapterError("Android signing-round aggregate evidence changed")
    validate_second_request_cancellation(value.get("secondRequestCancellation"), invocation)
    # This is a synthetic transport witness tied to the selected APK, not
    # protocol identity or authority to sign/adopt an operation.
    require_sha(value.get("pairingSha256"), "captured account export digest")
    with zipfile.ZipFile(app_apk) as apk:
        identity_fixtures = [apk.read(f"assets/signing-round-v1/{case}/account-export.pb")
                             for case, _ in EXPECTED_ROUNDS[invocation]]
    try:
        ACCOUNT_EVIDENCE["verify_pairing_evidence"](
            value.get("pairing"), identity_fixtures, value["pairingSha256"],
        )
    except (AssertionError, ValueError, KeyError) as error:
        raise AdapterError("captured account identity/name evidence differs") from error
    cases = value.get("cases")
    expected = EXPECTED_ROUNDS[invocation]
    if not isinstance(cases, list) or len(cases) != len(expected):
        raise AdapterError("Android signing-round invocation omitted or added a case")
    rounds = [validate_round(item, expected_item, app_apk, fixture_contract["kinds"])
              for item, expected_item in zip(cases, expected)]
    handoffs = validate_unified_handoffs(
        value.get("syntheticLogicalHandoffs"), invocation,
        [round_value["requestFrameCount"] for round_value in rounds],
    )
    final = value.get("finalNative")
    if (not isinstance(final, dict)
            or set(final) != {"ownerPresent", "passivePresent", "addressOwnerPresent", "capture", "selectedOwnerCount"}
            or final.get("ownerPresent") is not False or final.get("passivePresent") is not False
            or final.get("addressOwnerPresent") is not False
            or type(final.get("selectedOwnerCount")) is not int
            or final["selectedOwnerCount"] != 0):
        raise AdapterError("selected or unified/passive owner remains after Done")
    validate_synthetic_capture_snapshot(final["capture"], handoffs)
    if digest(app_apk) != expected_app_sha:
        raise AdapterError("fixture app artifact changed during validation")
    return rounds


def capture_pngs(target: list[object], rounds: list[dict], output: Path) -> list[dict]:
    captured = []
    for round_value in rounds:
        for record in round_value["displayedResponseFrames"]["frames"]:
            remote = record["sandboxPath"]
            allowed = f"/data/user/0/{PACKAGE}/files/"
            if not remote.startswith(allowed) or "/../" in remote or "\n" in remote:
                raise AdapterError("Response PNG is outside the isolated app files directory")
            name = (f"{round_value['case']}-{round_value['round']}-"
                    f"frame-{record['expectedOrdinal']}.png")
            local = output / name
            with local.open("xb") as stream:
                result = subprocess.run(
                    [str(item) for item in target + ["exec-out", "run-as", PACKAGE, "cat", remote]],
                    cwd=ROOT, stdout=stream, stderr=subprocess.PIPE, timeout=60,
                )
            if result.returncode:
                raise AdapterError("Failed to retain displayed response PNG")
            bounded_regular(local, 8 * 1024 * 1024, "displayed response PNG")
            if not local.read_bytes().startswith(b"\x89PNG\r\n\x1a\n") \
                    or digest(local) != record["pngSha256"]:
                raise AdapterError("Retained response PNG differs from instrumentation evidence")
            captured.append({"file": name, "sha256": record["pngSha256"]})
    return captured


def verify_original_pczt(rounds: list[dict], output: Path) -> tuple[list[dict], str]:
    receipts = []
    for item in rounds:
        stem = f"{item['case']}-{item['round']}"
        frames = output / f"{stem}-decoded-frames.json"
        frames.write_bytes(canonical(item["decodedResponseFrames"]))
        stdout = output / f"{stem}-original-pczt.json"
        stderr = output / f"{stem}-original-pczt.stderr"
        command_line = [
            str(VERIFIER),
            item["case"], str(item["round"]), str(frames),
        ]
        with stdout.open("xb") as out, stderr.open("xb") as err:
            result = subprocess.run(command_line, cwd=ROOT, stdout=out, stderr=err, timeout=300)
        if result.returncode:
            raise AdapterError("Independent original-PCZT verifier failed")
        receipt = bounded_json(stdout, 64 * 1024)
        expected_signatures = {
            "base-owned-sapling-ironwood": 2, "base-external-sapling-ironwood": 2, "pq16": 16,
        }.get(item["case"])
        if (set(receipt) != {"case", "roundIndex", "responseSha256", "childCount", "signatureCount"}
                or receipt["case"] != item["case"]
                or receipt["roundIndex"] != item["round"]
                or type(receipt["roundIndex"]) is not int
                or type(receipt["childCount"]) is not int or receipt["childCount"] <= 0
                or (expected_signatures is not None and receipt["childCount"] != 1)
                or receipt["signatureCount"] != (expected_signatures or receipt["childCount"])
                or (item["case"] == "pq16" and receipt["responseSha256"] != item["acceptedFixtureResponseSha256"])
                or type(receipt["signatureCount"]) is not int):
            raise AdapterError("Independent original-PCZT verifier receipt changed")
        require_sha(receipt["responseSha256"], "verified response digest")
        receipts.append(receipt)
    return receipts, sha_bytes(canonical(receipts))


def run_instrumentation(target: list[object], invocation: str, output: Path,
                        case_id: str, flow: str, completion: str,
                        identity: dict, build: dict, app_apk: Path) -> tuple[dict, dict]:
    clear = command(target + ["shell", "pm", "clear", PACKAGE])
    if clear != "Success":
        raise AdapterError("Failed to clear isolated E2E app state")
    command_line = instrumentation_command(target, invocation)
    started = time.time_ns()
    result = subprocess.run(
        [str(item) for item in command_line], cwd=ROOT, capture_output=True,
        text=True, timeout=900,
    )
    finished = time.time_ns()
    raw_path = output / "instrumentation.txt"
    raw_path.write_text("STDOUT\n" + result.stdout + "\nSTDERR\n" + result.stderr)
    if result.returncode:
        raise AdapterError(f"Android instrumentation exited {result.returncode}")
    evidence = parse_instrumentation(result.stdout)
    if invocation == "pq16":
        # Full QR matrices exceed the instrumentation Binder transaction limit.
        if set(evidence) != {"pq16Sha256"}:
            raise AdapterError("missing PQ16 evidence commitment")
        require_sha(evidence["pq16Sha256"], "PQ16 evidence")
        local = output / "pq16-evidence.json"
        with local.open("xb") as stream:
            subprocess.run([str(item) for item in target + [
                "exec-out", "run-as", PACKAGE, "cat", "files/pq16-evidence.json",
            ]], cwd=ROOT, stdout=stream, timeout=60, check=True)
        bounded_regular(local, 16 * 1024 * 1024, "PQ16 evidence")
        if digest(local) != evidence["pq16Sha256"]:
            raise AdapterError("PQ16 evidence commitment mismatch")
        evidence = bounded_json(local, 16 * 1024 * 1024)
    rounds = validate_evidence(evidence, invocation, app_apk, build["appSha256"])
    pngs = capture_pngs(target, rounds, output)
    pczt_receipts, pczt_sha = verify_original_pczt(rounds, output)
    evidence_sha = sha_bytes(canonical({
        "instrumentation": evidence,
        "displayedPngs": pngs,
        "originalPczt": pczt_receipts,
    }))
    normalized = {
        "schema": "vizor.signing-ui-result.v1",
        "caseId": case_id,
        "invocationId": invocation,
        "platform": "android",
        "flow": flow,
        "testId": TEST_ID,
        "source": identity,
        "build": {"source": identity, **build},
        "execution": {
            "phase": "ui-test", "selectedTestId": TEST_ID, "result": "Passed",
            "counts": {"total": 1, "executed": 1, "passed": 1, "failed": 0,
                       "skipped": 0, "notRun": 0, "expectedFailures": 0},
        },
        "completion": {"preseededWallet": evidence["preseededWallet"], "observed": True, "label": completion,
                       "evidenceSha256": evidence_sha},
        "originalPczt": {
            "required": True, "verified": True,
            "verifier": "verify_signing_round_app_response (all emitted cases)",
            "receiptSha256": pczt_sha,
        },
    }
    atomic_json(output / "result.json", normalized)
    record = {
        "id": invocation,
        "command": [str(item) for item in command_line],
        "exitCode": result.returncode,
        "startedNs": started,
        "finishedNs": finished,
        "rawSha256": digest(raw_path),
        "resultPath": f"{invocation}/result.json",
        "resultSha256": digest(output / "result.json"),
    }
    return normalized, record


def check_installed_unchanged(target: list[object], records: list[dict], output: Path) -> None:
    for record in records:
        installed_apk(
            target, record["package"],
            output / f"post-{record['package'].replace('.', '-')}.apk",
            record["sha256"],
        )


def run_case(args: argparse.Namespace) -> Path:
    definition = CASES.get(args.case_id)
    if definition is None:
        raise AdapterError("unsupported Android signing UI semantic case")
    output = args.output.absolute()
    if output.exists() or output.is_symlink():
        raise AdapterError("output must be a fresh path")
    resources, resource_sha = load_resources(
        args.resource_manifest, args.resource_owner, args.serial, args.avd)
    identity = source_identity()
    if identity["dirty"]:
        raise AdapterError("Android signing UI adapter requires clean exact source")
    if args.build_only:
        output.mkdir(parents=True)
        prepare_build(output, identity)
        return output / "build-receipt.json"
    adb, aapt = find_android_tools()
    target, device = validate_owned_emulator(adb, args.serial, args.avd)
    wait_for_package_manager(target)
    output.mkdir(parents=True)
    if not args.prebuilt:
        CAPTURE_PREFLIGHT["preflight"](
            "android", device=args.serial, appearance="light",
            resources=args.resource_manifest, owner=args.resource_owner,
            output=output / "capture-preflight", adb=adb)
    build_record, app, test = (load_prebuilt(args.prebuilt, identity) if args.prebuilt
                               else prepare_build(output, identity))
    build, installation = install_build(target, aapt, app, test, output)
    if any(build[key] != build_record[key] for key in build):
        raise AdapterError("installed APKs differ from the Android preflight build")
    invocation_records = []
    for invocation in definition["invocations"]:
        invocation_output = output / invocation
        invocation_output.mkdir()
        # A long build or installation can outlive the screen timeout.
        # Recheck immediately before each native capture invocation.
        CAPTURE_PREFLIGHT["preflight"](
            "android", device=args.serial, appearance="light",
            resources=args.resource_manifest, owner=args.resource_owner,
            output=invocation_output / "capture-preflight", adb=adb)
        _, record = run_instrumentation(
            target, invocation, invocation_output, args.case_id,
            definition["flow"], definition["completion"], identity, build, app,
        )
        invocation_records.append(record)
        if source_identity() != identity:
            raise AdapterError("source identity changed during Android signing UI execution")
    if digest(VERIFIER) != build_record["verifierSha256"]:
        raise AdapterError("original-PCZT verifier changed")
    check_installed_unchanged(target, installation["artifacts"], output)
    if command(target + ["shell", "cat", "/proc/sys/kernel/random/boot_id"]) != device["bootId"]:
        raise AdapterError("Owned Android emulator restarted during the gate")
    if digest(args.resource_manifest) != resource_sha or source_identity() != identity:
        raise AdapterError("resource manifest or source identity changed during the gate")
    receipt = {
        "schema": "vizor.signing-ui-adapter-receipt.v1",
        "caseId": args.case_id,
        "platform": "android",
        "source": identity,
        "resourceManifestSha256": resource_sha,
        "resourceOwner": resources["owner"],
        "device": device,
        "build": {**build_record, **build},
        "installation": installation,
        "invocations": invocation_records,
        "status": "Passed",
    }
    path = output / "adapter-receipt.json"
    atomic_json(path, receipt)
    return path


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--case-id", required=True, choices=tuple(CASES))
    parser.add_argument("--resource-manifest", type=Path, required=True)
    parser.add_argument("--resource-owner", required=True)
    parser.add_argument("--serial", required=True)
    parser.add_argument("--avd", required=True)
    parser.add_argument("--output", type=Path, required=True)
    phase = parser.add_mutually_exclusive_group()
    phase.add_argument("--build-only", action="store_true")
    phase.add_argument("--prebuilt", type=Path)
    args = parser.parse_args()
    try:
        if args.build_only:
            receipt = run_case(args)
        else:
            lock = runpy.run_path(str(ROOT / "scripts/device_lock.py"))["adapter_lock"]
            with lock("android", args.serial, "signing-android"):
                receipt = run_case(args)
        print(f"PASS: Android signing UI case receipt {receipt}")
        return 0
    except (AdapterError, CAPTURE_PREFLIGHT["PreflightError"], OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(f"Android signing UI case failed: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
