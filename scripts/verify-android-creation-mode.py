#!/usr/bin/env python3
"""Verify current Android create/restart/remove and public-fixture restore."""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys
import zipfile


ROOT = Path(__file__).resolve().parents[1]
ACCOUNT_EVIDENCE = runpy.run_path(str(ROOT / "scripts/account-export-evidence.py"))
PACKAGE = "com.keplr.vizor.vault.e2e"
TEST_PACKAGE = PACKAGE + ".test"
RUNNER = TEST_PACKAGE + "/com.keplr.vizor.vault.CreationModeInstrumentation"
PHASES = ("create", "relaunch", "restore")
MAIN_SOURCE = "app/android/app/src/main/kotlin/com/keplr/vizor/vault/MainActivity.kt"
E2E_SOURCE = "app/android/app/src/e2e/kotlin/com/keplr/vizor/vault/E2EMainActivity.kt"
INSTRUMENTATION_SOURCE = "app/android/app/src/nativeE2eTest/kotlin/com/keplr/vizor/vault/CreationModeInstrumentation.kt"


# Production creates the draft only after Rust completes the credential child.
# The direct-recovery fixture is compiled only for JVM tests and the E2E app.
SETUP_SOURCES = {
    str(Path(MAIN_SOURCE).with_name("AndroidSetupSession.kt")): ("SetupFlowRelay(activity, host,",),
    str(Path(MAIN_SOURCE).with_name("SetupFlowRelay.kt")): (
        "RustSetupOwnerBackend", "backend.begin(ticket,", "SetupMode.CREATE",
        "SetupCommand.BEGIN_QUIZ", "SetupCommand.CHOOSE_QUIZ", "NativeBridge.setupSave(",
    ),
    str(Path(MAIN_SOURCE).with_name("NativeOwners.kt")): (
        "NativeBridge.setupBegin(", "NativeBridge.setupAction(", "NativeBridge.setupWorkDone(",
    ),
    "crates/vizor-vault-mobile/src/viewing_api/setup_flow/mod.rs": (
        "outcome == CHILD_COMPLETED && create", "crate::vault_api::setup_draft_create()",
    ),
    "crates/vizor-vault-mobile/src/viewing_api/setup_flow/quiz.rs": (
        "crate::vault_api::setup_draft_quiz_begin()", "crate::vault_api::setup_draft_quiz_choose(",
    ),
}


def run(command, *, cwd=ROOT, timeout=180):
    result = subprocess.run(
        [str(item) for item in command], cwd=cwd, text=True,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout,
    )
    if result.returncode:
        raise RuntimeError(f"Command failed ({result.returncode}): {' '.join(map(str, command))}\n{result.stdout[-4000:]}")
    return result.stdout


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def source_identity() -> dict[str, str]:
    listing = run([
        "git", "ls-files", "-z", "-c", "-o", "--exclude-standard", "--",
        "app/android", "app/lib", "app/assets", "crates", "fixtures/native-vault",
        "app/.fvmrc", "Cargo.toml", "Cargo.lock", "rust-toolchain.toml",
        "app/pubspec.yaml", "app/pubspec.lock",
        "scripts/verify-android-creation-mode.py",
        "scripts/test-verify-android-creation-mode.py",
        "scripts/build-mobile-native.sh",
        "scripts/inspect-android-artifact.py",
        "scripts/decode-qr-raster.swift",
        "scripts/decode-qr-screenshot.swift",
        "scripts/receive-address-qr.swift",
    ])
    paths = sorted(set(listing.split("\0")) - {""})
    return {name: digest(ROOT / name) for name in paths}


def verify_sources(expected: dict[str, str], head: str) -> None:
    if run(["git", "rev-parse", "HEAD"]).strip() != head or source_identity() != expected:
        raise RuntimeError("Creation-mode source changed during acceptance")


def verify_source_boundary() -> None:
    e2e = (ROOT / E2E_SOURCE).read_text()
    runner = (ROOT / INSTRUMENTATION_SOURCE).read_text()
    gradle = (ROOT / "app/android/app/build.gradle.kts").read_text()
    for name, required in SETUP_SOURCES.items():
        source = (ROOT / name).read_text()
        if any(token not in source for token in required):
            raise RuntimeError(f"Production Rust setup path is incomplete in {name}")
    main = ROOT / MAIN_SOURCE
    production = main.read_text() + "\n".join(p.read_text() for p in main.parent.rglob("*.kt") if p != main)
    for forbidden in ("vaultCreationMode", "nativePublicDraftRestores", "publicMnemonicIndices",
                      "createRecoveryNative(", "DirectRecoveryNative(", "NativeBridge.vaultCreate("):
        if forbidden in production:
            raise RuntimeError("Test creation adapter escaped into the main source set")
    for token in (
        'intent.getBooleanExtra("vaultCreationMode", false)',
        "DirectRecoveryNative(resetIfOwned)",
        "return generatedWordRelay.wrap(object",
        "direct.create().also",
        "direct.restore(words).also",
        "generatedWordRelay.quizSelection(wrong)",
        "creationModeStoreCommits.incrementAndGet()",
    ):
        if token not in e2e:
            raise RuntimeError("Excluded e2e creation adapter is incomplete")
    factory = re.search(
        r"^    internal fun createRecoveryNative\(.*?^    }\n", e2e, re.MULTILINE | re.DOTALL,
    )
    if factory is None:
        raise RuntimeError("Excluded e2e creation factory is incomplete")
    if "direct.create().also" not in factory.group(0) or "return generatedWordRelay.wrap(object" not in factory.group(0):
        raise RuntimeError("Creation-mode adapter must exercise generated-draft confirmation through the native-only relay")
    creation_branch = factory.group(0).split("if (!creationMode) return direct", 1)[-1]
    if any(f"override fun {method}" in creation_branch for method in ("beginBackupQuiz", "chooseBackupQuiz")):
        raise RuntimeError("Creation-mode adapter must not override the Rust backup proof")
    compact = " ".join(gradle.split())
    fixture_dir = '.java.srcDir("src/recoveryFixtures/kotlin")'
    allowed = ('sourceSets.maybeCreate("test" + variant.replaceFirstChar { it.uppercase() }) ',
               'sourceSets.getByName("e2e")')
    if compact.count("src/recoveryFixtures/") != 2 or any(group + fixture_dir not in compact for group in allowed):
        raise RuntimeError("Recovery fixtures must be isolated to test variants and e2e")
    if 'sourceSets.getByName("androidTest").java.srcDir("src/nativeE2eTest/kotlin")' not in gradle:
        raise RuntimeError("Native e2e test source set is not isolated")
    for token in ("vaultCreationModeE2e", "CreationModeInstrumentation", "RecoveryInstrumentation"):
        if token not in gradle:
            raise RuntimeError("Dedicated creation instrumentation selection is incomplete")
    for token in (
        "vault.android-creation-mode.phase.v2", "nativeProductionCreate",
        "creationModeEvidence", "verifyRotatedAddressOwnership",
    ):
        if token not in runner:
            raise RuntimeError("Creation instrumentation evidence contract is incomplete")


def verify_apk_bytes(e2e: bytes, test: bytes, inspection: bytes) -> None:
    for token in (b"vaultCreationMode", b"nativePublicDraftRestores"):
        if token not in e2e or token in inspection:
            raise RuntimeError("Creation adapter source-set exclusion failed")
    if b"CreationModeInstrumentation" in e2e or b"CreationModeInstrumentation" in inspection:
        raise RuntimeError("Instrumentation code entered an application artifact")
    if b"CreationModeInstrumentation" not in test:
        raise RuntimeError("Dedicated instrumentation is absent from the test APK")


def unpacked_apk_bytes(path: Path) -> bytes:
    with zipfile.ZipFile(path) as archive:
        entries = archive.infolist()
        if not entries or len(entries) > 100_000 or sum(entry.file_size for entry in entries) > 1024 * 1024 * 1024:
            raise RuntimeError("APK entry bounds are invalid")
        return b"\n".join(archive.read(entry) for entry in entries if entry.file_size <= 128 * 1024 * 1024)


def verify_compiled_account(apk: Path, expected: bytes) -> None:
    name = "assets/native-vault/compiled-account-export.pb"
    with zipfile.ZipFile(apk) as archive:
        matches = [entry for entry in archive.infolist() if entry.filename == name]
        if len(matches) != 1 or not 1 <= matches[0].file_size <= 4096 or archive.read(matches[0]) != expected:
            raise RuntimeError("E2E APK does not contain the exact generated public account oracle")


def verify_receive_address_asset(apk: Path) -> bytes:
    name = "assets/native-vault/receive-qr-decoded.json"
    with zipfile.ZipFile(apk) as archive:
        matches = [entry for entry in archive.infolist() if entry.filename == name]
        if len(matches) != 1 or not 1 <= matches[0].file_size <= 4096:
            raise RuntimeError("E2E APK does not contain one bounded receive-address oracle")
        encoded = archive.read(matches[0])
    decoded = json.loads(encoded)
    source = json.loads((ROOT / "fixtures/native-vault/receive-addresses.json").read_text())
    if set(decoded) != {"schema", "syntheticOnly", "decoder", "cases"} or \
            decoded["schema"] != "vault.receive-qr-decoded.v1" or decoded["syntheticOnly"] is not True or \
            decoded["decoder"] != "macOS Vision QR software raster" or decoded["cases"] != source["cases"]:
        raise RuntimeError("Installed receive-address inputs differ from the independent public vectors")
    rotated = [case for case in decoded["cases"] if case.get("name") == "rotated_external"]
    if len(rotated) != 1 or not isinstance(rotated[0].get("address"), str):
        raise RuntimeError("Installed receive-address oracle lacks the rotated external case")
    return encoded


def decode_capture_packets(raw: str, phase: str, frame: int) -> bytes:
    if phase not in PHASES or frame not in range(1, 7):
        raise ValueError("Invalid capture selector")
    key = f"creation{phase.capitalize()}Qr{frame}Part"
    matches = re.findall(rf"^INSTRUMENTATION_STATUS: {key}=([^\r\n]+)$", raw, re.MULTILINE)
    if not matches or len(matches) > 384:
        raise RuntimeError("Missing or oversized creation QR packet set")
    indexed: dict[int, str] = {}
    total = None
    for match in matches:
        packet = re.fullmatch(r"([0-9]{1,3})/([0-9]{1,3}):([A-Za-z0-9+/=]{1,32768})", match)
        if packet is None:
            raise RuntimeError("Malformed creation QR packet")
        index, count, payload = int(packet[1]), int(packet[2]), packet[3]
        if count not in range(1, 385) or index != len(indexed) or index not in range(count) or index in indexed:
            raise RuntimeError("Invalid creation QR packet index")
        total = count if total is None else total
        if total != count:
            raise RuntimeError("Inconsistent creation QR packet count")
        indexed[index] = payload
    if total is None or set(indexed) != set(range(total)):
        raise RuntimeError("Incomplete creation QR packet set")
    value = base64.b64decode("".join(indexed[index] for index in range(total)), validate=True)
    if not 1 <= len(value) <= 8 * 1024 * 1024 or not value.startswith(b"\x89PNG\r\n\x1a\n"):
        raise RuntimeError("Creation QR capture is not a bounded PNG")
    return value


def parse_phase(raw: str, phase: str) -> dict:
    if not re.search(r"^INSTRUMENTATION_CODE: -1\s*$", raw, re.MULTILINE):
        failure = re.search(r"Android creation-mode acceptance failed:[^\r\n]+", raw)
        raise RuntimeError(failure.group(0) if failure else f"{phase} instrumentation failed")
    captures = re.findall(r"^INSTRUMENTATION_RESULT: creationModeEvidence=([^\r\n]{1,4096})$", raw, re.MULTILINE)
    if len(captures) != 1:
        raise RuntimeError("Missing or ambiguous creation-mode evidence")
    value = json.loads(captures[0])
    required = {
        "schema", "phase", "syntheticOnly", "pid", "qrFrames", "finalInventory",
        "filesPresent", "creationModeLaunch", "nativePublicDraftRestore",
        "nativeProductionCreate", "storeCommit", "rotatedAddressOwnership",
        "backupChallengePositions",
    }
    integer_fields = (
        "pid", "qrFrames", "creationModeLaunch", "nativePublicDraftRestore",
        "nativeProductionCreate", "storeCommit",
    )
    if set(value) != required or value["schema"] != "vault.android-creation-mode.phase.v2" or \
            value["phase"] != phase or value["syntheticOnly"] is not True or \
            any(type(value[field]) is not int for field in integer_fields) or \
            type(value["filesPresent"]) is not bool or type(value["rotatedAddressOwnership"]) is not bool or \
            value["pid"] <= 0 or value["qrFrames"] not in range(1, 7) or \
            value["creationModeLaunch"] != 1 or \
            value["nativeProductionCreate"] != (1 if phase == "create" else 0):
        raise RuntimeError("Invalid creation-mode phase evidence")
    positions = value["backupChallengePositions"]
    if phase != "create":
        if positions != []:
            raise RuntimeError("Relaunch/restore unexpectedly reports a generated backup challenge")
    elif not isinstance(positions, list) or any(type(position) is not int for position in positions) or \
            positions != list(range(1, 25)):
        raise RuntimeError("Creation lacks all 24 backup positions in order")
    expected = {
        "create": ("locked", True, 0, 1, False),
        "relaunch": ("empty", True, 0, 0, False),
        "restore": ("locked", True, 1, 1, True),
    }[phase]
    observed = (
        value["finalInventory"], value["filesPresent"],
        value["nativePublicDraftRestore"], value["storeCommit"], value["rotatedAddressOwnership"],
    )
    if observed != expected:
        raise RuntimeError("Creation-mode phase counters or final state differ")
    return value


def parse_account_export(raw: str) -> bytes:
    values = re.findall(r"^INSTRUMENTATION_STATUS: creationAccountExport=([A-Za-z0-9+/=]{1,5500})$", raw, re.MULTILINE)
    if len(values) != 1:
        raise RuntimeError("Expected one bounded native account export")
    value = base64.b64decode(values[0], validate=True)
    if not 1 <= len(value) <= 4096:
        raise RuntimeError("Native account export exceeds the test bound")
    return value


def parse_account_name(raw: str) -> str:
    values = re.findall(r"^INSTRUMENTATION_STATUS: creationAccountName=(.+)$", raw, re.MULTILINE)
    if len(values) != 1 or len(values[0]) > 88:
        raise RuntimeError("Expected one bounded independently selected name")
    name = base64.b64decode(values[0], validate=True).decode("utf-8")
    if not 1 <= len(name.encode("utf-8")) <= 64:
        raise RuntimeError("Selected name exceeds the account wire bound")
    return name


def verify_phase_account(phase: str, account: bytes, public_oracle: bytes,
                         created: bytes | None, expected_name: str) -> None:
    if phase not in PHASES:
        raise RuntimeError("Unknown creation phase")
    if phase == "relaunch" and (created is None or account != created):
        raise RuntimeError("Restarted account differs from the created account")
    try:
        identity, _ = ACCOUNT_EVIDENCE["account_parts"](account)
        ACCOUNT_EVIDENCE["verify_named_export"](
            account, public_oracle if phase == "restore" else identity, expected_name,
        )
    except (AssertionError, ValueError, UnicodeError) as error:
        raise RuntimeError("Account identity or independently selected name differs") from error


def find_build_tools():
    sdk = Path(run(["bash", "-lc", "printf %s \"${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}\""]).strip())
    adb = sdk / "platform-tools/adb"
    candidates = sorted((sdk / "build-tools").glob("*/aapt"))
    if not adb.is_file() or not candidates:
        raise RuntimeError("Android SDK tools are unavailable")
    return adb, candidates[-1]


def assert_package(aapt: Path, apk: Path, expected: str) -> None:
    badging = run([aapt, "dump", "badging", apk])
    if re.search(rf"^package: name='{re.escape(expected)}'", badging, re.MULTILINE) is None:
        raise RuntimeError(f"Unexpected APK package for {apk.name}")


def verify_creation_instrumentation_manifest(manifest: str) -> None:
    runners = re.findall(r'^\s*A: android:name[^=]*="([^"]+)"', manifest, re.MULTILINE)
    if runners != ["com.keplr.vizor.vault.CreationModeInstrumentation"]:
        raise RuntimeError("Test APK does not select only the creation-mode instrumentation")


def assert_creation_instrumentation_manifest(aapt: Path, apk: Path) -> None:
    verify_creation_instrumentation_manifest(run([aapt, "dump", "xmltree", apk, "AndroidManifest.xml"]))


def installed_copy(target, package: str, apk: Path, destination: Path) -> dict:
    expected_hash = digest(apk)
    paths = run(target + ["shell", "pm", "path", package]).splitlines()
    if len(paths) != 1 or re.fullmatch(r"package:/data/app/[A-Za-z0-9_./=+~\-]+/base\.apk", paths[0]) is None:
        raise RuntimeError("Installed package does not have one bounded base APK")
    remote = paths[0].removeprefix("package:")
    run(target + ["pull", remote, destination])
    if digest(destination) != expected_hash:
        raise RuntimeError("Installed APK differs from selected build")
    return {"package": package, "sha256": expected_hash, "remotePath": remote, "evidenceSha256": digest(destination)}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serial", required=True, help="task-owned emulator-NNNN serial")
    parser.add_argument("--avd", required=True, help="expected task-owned AVD name")
    args = parser.parse_args()
    if re.fullmatch(r"emulator-[0-9]+", args.serial) is None:
        raise RuntimeError("This lane refuses physical devices")

    verify_source_boundary()
    source = source_identity()
    head = run(["git", "rev-parse", "HEAD"]).strip()
    output = ROOT / "artifacts/android-creation-mode"
    output.mkdir(parents=True, exist_ok=True)
    for name in ("report.json", "installed-app.apk", "installed-test.apk", "inspection-app.apk"):
        (output / name).unlink(missing_ok=True)
    for name in ("public-oracle", "pairing-context-oracle", *(f"{phase}-account-qr" for phase in PHASES)):
        shutil.rmtree(output / name, ignore_errors=True)

    with (output / "build.log").open("w") as log:
        completed = subprocess.run(
            [
                "./gradlew", "-PvaultNativeE2e=true", "-PvaultCreationModeE2e=true",
                "assembleE2e", "assembleE2eAndroidTest", "assembleInspection",
            ],
            cwd=ROOT / "app/android", stdout=log, stderr=subprocess.STDOUT, timeout=600,
        )
    if completed.returncode:
        raise RuntimeError("Android creation-mode build failed; inspect the bounded build log")
    verify_sources(source, head)

    e2e_apk = ROOT / "app/build/app/outputs/apk/e2e/app-e2e.apk"
    test_apk = ROOT / "app/build/app/outputs/apk/androidTest/e2e/app-e2e-androidTest.apk"
    inspection_apk = ROOT / "app/build/app/outputs/apk/inspection/app-inspection-unsigned.apk"
    if not all(path.is_file() for path in (e2e_apk, test_apk, inspection_apk)):
        raise RuntimeError("Expected e2e, test and production-shaped inspection APKs are missing")
    verify_apk_bytes(
        unpacked_apk_bytes(e2e_apk),
        unpacked_apk_bytes(test_apk),
        unpacked_apk_bytes(inspection_apk),
    )
    shutil.copyfile(inspection_apk, output / "inspection-app.apk")

    adb, aapt = find_build_tools()
    assert_package(aapt, e2e_apk, PACKAGE)
    assert_package(aapt, test_apk, TEST_PACKAGE)
    assert_package(aapt, inspection_apk, "com.keplr.vizor.vault.inspection")
    assert_creation_instrumentation_manifest(aapt, test_apk)
    target = [adb, "-s", args.serial]
    avd = run(target + ["emu", "avd", "name"]).splitlines()
    if not avd or avd[0].strip() != args.avd or run(target + ["shell", "getprop", "ro.kernel.qemu"]).strip() != "1":
        raise RuntimeError("Target is not the explicitly selected emulator")
    if run(target + ["shell", "settings", "get", "global", "airplane_mode_on"]).strip() != "1":
        raise RuntimeError("Prepare the owned emulator in airplane mode")

    oracle = output / "public-oracle"
    oracle.mkdir(parents=True, exist_ok=True)
    run(["cargo", "run", "--locked", "-p", "vizor-vault-test-host", "--", "vault-compiled-account-fixture", oracle])
    compiled_account = (oracle / "compiled-account-export.pb").read_bytes()
    verify_compiled_account(e2e_apk, compiled_account)
    receive_address_asset = verify_receive_address_asset(e2e_apk)

    for package in (TEST_PACKAGE, PACKAGE):
        subprocess.run(target + ["uninstall", package], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    run(target + ["install", e2e_apk])
    run(target + ["install", test_apk])
    run(target + ["shell", "pm", "grant", PACKAGE, "android.permission.CAMERA"])
    registrations = run(target + ["shell", "pm", "list", "instrumentation", PACKAGE]).splitlines()
    expected_registration = f"instrumentation:{RUNNER} (target={PACKAGE})"
    if registrations != [expected_registration]:
        raise RuntimeError("Installed test package did not register exactly the creation-mode runner")
    installed = [
        installed_copy(target, PACKAGE, e2e_apk, output / "installed-app.apk"),
        installed_copy(target, TEST_PACKAGE, test_apk, output / "installed-test.apk"),
    ]

    evidence = []
    pids = []
    for phase in PHASES:
        if phase != "create":
            run(target + ["shell", "am", "force-stop", PACKAGE])
        raw = run(
            target + ["shell", "am", "instrument", "-r", "-w", "-e", "phase", phase, RUNNER],
            timeout=180,
        )
        (output / f"{phase}-instrumentation.txt").write_text(raw)
        parsed = parse_phase(raw, phase)
        expected_frame_count = parsed["qrFrames"]
        account = parse_account_export(raw)
        verify_phase_account(phase, account, compiled_account,
                             created_account if phase != "create" else None, parse_account_name(raw))
        if phase == "create":
            created_account = account
        pids.append(parsed["pid"])
        qr = output / f"{phase}-account-qr"
        qr.mkdir(parents=True, exist_ok=True)
        account_path = qr / "account-export.pb"
        account_path.write_bytes(account)
        decoded_frames = []
        for frame in range(1, expected_frame_count + 1):
            (qr / f"frame-{frame - 1:03}.png").write_bytes(decode_capture_packets(raw, phase, frame))
            decoded_path = qr / f"decoded-{frame:03}.json"
            run(["swift", ROOT / "scripts/decode-qr-screenshot.swift", qr / f"frame-{frame - 1:03}.png", decoded_path])
            decoded = json.loads(decoded_path.read_text())
            if decoded.get("synthetic") is not True or len(decoded.get("frames", [])) != 1:
                raise RuntimeError("Expected one independently decoded QR per displayed frame")
            decoded_frames.extend(decoded["frames"])
        (qr / "decoded-frames.json").write_text(json.dumps({"frames": decoded_frames}))
        run([
            "cargo", "run", "--locked", "-p", "vizor-vault-test-host", "--",
            "verify-account-export-frames", qr / "decoded-frames.json", account_path,
        ])
        evidence.append(parsed)
    if len(set(pids)) != len(PHASES):
        raise RuntimeError("Create, relaunch and restore did not use distinct app processes")

    for item in installed:
        paths = run(target + ["shell", "pm", "path", item["package"]]).splitlines()
        remote_hash = run(target + ["shell", "sha256sum", item["remotePath"]]).split()
        if paths != ["package:" + item["remotePath"]] or not remote_hash or remote_hash[0] != item["sha256"]:
            raise RuntimeError("Installed APK identity changed during acceptance")
    verify_sources(source, head)

    report = {
        "schema": "vault.android-creation-mode-acceptance.v1",
        "status": "pass",
        "head": head,
        "sourceHashes": source,
        "freshBuild": True,
        "emulator": {"serial": args.serial, "avd": args.avd, "airplaneMode": True},
        "apks": installed,
        "inspectionApk": {
            "path": str((output / "inspection-app.apk").relative_to(ROOT)),
            "sha256": digest(output / "inspection-app.apk"),
        },
        "compiledAccountSha256": hashlib.sha256(compiled_account).hexdigest(),
        "receiveAddressOracleSha256": hashlib.sha256(receive_address_asset).hexdigest(),
        "createdAccountSha256": hashlib.sha256(created_account).hexdigest(),
        "phases": evidence,
        "verified": [
            "actual Flutter create preparation and launch",
            "one native-generated 24-word grid; words never exported or captured",
            "actual native random-position challenge and confirmation",
            "actual native vault commit through set/confirm wallet PIN and synthetic root-key storage",
            "fresh-process locked restart and exact isolated wallet removal",
            "actual Flutter restore and second native vault commit",
            "restored vault native verification of the rotated external receiving address",
            "every displayed QR frame decoded by macOS Vision, validated as canonical and matched to the native export",
            "created and restarted account bytes identical; restored account equals the independent public host oracle",
            "e2e adapter and instrumentation excluded from the production-shaped inspection APK",
        ],
        "notEstablished": [
            "real Android Keystore hardware policy or physical OS authentication",
            "physical-device custody, camera exchange, distribution or device air gap",
        ],
        "syntheticCustodyOnly": True,
    }
    (output / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print("Android creation-mode create/restart/remove/restore acceptance passed; public synthetic custody only.")
    print(f"Evidence: {output / 'report.json'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError, zipfile.BadZipFile) as error:
        print(f"Android creation-mode acceptance failed: {error}", file=sys.stderr)
        sys.exit(1)
