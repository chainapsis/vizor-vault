#!/usr/bin/env python3
"""Run isolated native recovery or non-signing basic app acceptance."""

import argparse
import base64
import hashlib
import json
from pathlib import Path
import re
import runpy
import subprocess
import sys
import zipfile


ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.keplr.vizor.vault.e2e"


def run(command, *, timeout=60, cwd=ROOT):
    result = subprocess.run([str(item) for item in command], cwd=cwd, capture_output=True,
                            text=True, timeout=timeout)
    if result.returncode:
        raise RuntimeError(f"Command failed: {Path(str(command[0])).name} (exit {result.returncode})")
    return result.stdout


def source_identity():
    paths = run(["git", "ls-files", "-z", "-c", "-o", "--exclude-standard", "--",
                 "app/android", "app/lib", "app/assets", "crates", "third_party", "fixtures/native-vault",
                 "app/.fvmrc", "Cargo.toml", "Cargo.lock", "rust-toolchain.toml", "app/pubspec.yaml", "app/pubspec.lock",
                 "scripts/verify-android-recovery.py", "scripts/build-mobile-native.sh",
                 "scripts/inspect-android-artifact.py", "scripts/decode-qr-raster.swift", "scripts/receive-address-qr.swift"])
    return {name: hashlib.sha256((ROOT / name).read_bytes()).hexdigest()
            for name in sorted(set(paths.split("\0")) - {""})}


def verify_sources(source, head):
    if source_identity() != source or run(["git", "rev-parse", "HEAD"]).strip() != head:
        raise RuntimeError("Source identity changed during the Android app run")


def decode_capture_packets(raw, index, prefix="accountQr"):
    lines = re.findall(rf"^INSTRUMENTATION_STATUS: {re.escape(prefix)}{index}Part=([^\r\n]*)", raw, re.MULTILINE)
    if not 1 <= len(lines) <= 384:
        raise RuntimeError("Missing or oversized public account QR capture")
    encoded = []
    for position, line in enumerate(lines):
        match = re.fullmatch(r"([0-9]{1,3})/([0-9]{1,3}):([A-Za-z0-9+/=]{1,32768})", line)
        if match is None or int(match.group(1)) != position or int(match.group(2)) != len(lines):
            raise RuntimeError("Invalid or incomplete account capture packets")
        encoded.append(match.group(3))
    image = base64.b64decode("".join(encoded), validate=True)
    if not image.startswith(b"\x89PNG\r\n\x1a\n") or len(image) > 8 * 1024 * 1024:
        raise RuntimeError("Account capture is not bounded PNG")
    return image


def write_account_qr_captures(raw, qr_output):
    account_cbor = qr_output / "account-export.cbor"
    account_frames = json.loads((qr_output / "frames.json").read_text())["frames"]
    if not isinstance(account_frames, list) or len(account_frames) != 2 or \
            not 1 <= account_cbor.stat().st_size <= 2048:
        raise RuntimeError("Protected account-context fixture exceeds its source bounds")
    for index, frame in enumerate(account_frames, 1):
        if not isinstance(frame, str) or len(frame) > 2048 or \
                not frame.startswith(f"UR:VV-ACCOUNT/{index}-2/"):
            raise RuntimeError("Account fixture does not match the native primary frames")
    captures = set(re.findall(r"^INSTRUMENTATION_STATUS: accountQr([0-9]+)Part=", raw, re.MULTILINE))
    if captures != {"1", "2"}:
        raise RuntimeError("Missing or unexpected native account QR captures")
    for index in range(1, len(account_frames) + 1):
        (qr_output / f"frame-{index - 1:03}.png").write_bytes(decode_capture_packets(raw, index))


def verify_compiled_account_asset(apk, expected):
    historical = (ROOT / "fixtures/native-vault/account-export.cbor").read_bytes()
    if not 1 <= len(expected) <= 2048 or expected == historical:
        raise RuntimeError("Compiled account oracle is absent or still historical")
    name = "assets/native-vault/compiled-account-export.cbor"
    with zipfile.ZipFile(apk) as archive:
        matches = [entry for entry in archive.infolist() if entry.filename == name]
        if len(matches) != 1 or archive.read(matches[0]) != expected:
            raise RuntimeError("E2E APK does not contain the exact generated compiled account oracle")


def verify_request_captures(raw):
    match = re.search(r"^INSTRUMENTATION_RESULT: flutterReviewCaptures=([^\r\n]+)$", raw, re.MULTILINE)
    if match is None or len(match.group(1).encode()) > 256 * 1024:
        raise RuntimeError("Missing or oversized native review capture")
    captures = json.loads(match.group(1))
    return verify_native_review_captures(captures)


def verify_native_review_captures(captures):
    if not isinstance(captures, list) or len(captures) != 2:
        raise RuntimeError("Expected two complete Flutter request operations")
    expected_review = json.loads((ROOT / "fixtures/native-vault/review.json").read_text())
    manifest = json.loads((ROOT / "fixtures/native-vault/manifest.json").read_text())
    binding_keys = {"requestDigest": "request_digest", "reviewHash": "review_hash", "effectHash": "effect_hash"}
    handles = set()
    for capture in captures:
        if not isinstance(capture, dict) or set(capture) != {"handle", "responses", "final"}:
            raise RuntimeError("Unexpected native review capture shape")
        handle = capture["handle"]
        if not isinstance(handle, str) or re.fullmatch(r"[0-9a-f]{64}", handle) is None or handle in handles:
            raise RuntimeError("Invalid or reused Flutter scan handle")
        handles.add(handle)
        responses = capture["responses"]
        if not isinstance(responses, list) or not 2 <= len(responses) <= 128:
            raise RuntimeError("Invalid native frame response count")
        last_unique = 0
        expected_parts = None
        for index, response in enumerate(responses):
            if not isinstance(response, dict) or response.get("ok") is not True or response.get("handle") != handle:
                raise RuntimeError("Native frame response is not bound to its scan")
            if index + 1 == len(responses):
                if set(response) != {"ok", "handle", "review", "reviewHash", "requestDigest", "effectHash"}:
                    raise RuntimeError("Unexpected final native review fields")
                if response != capture["final"] or json.dumps(response.get("review"), sort_keys=True) != json.dumps(expected_review, sort_keys=True):
                    raise RuntimeError("Native review differs from the exact original fixture")
                for wire, key in binding_keys.items():
                    if response.get(wire) != manifest[key]:
                        raise RuntimeError("Native review binding differs from the original request")
            else:
                if set(response) != {"ok", "handle", "status", "uniqueFragments", "expectedFragments"} or response["status"] not in {"incomplete", "duplicate"}:
                    raise RuntimeError("Unexpected frame completion order or fields")
                unique, expected = response["uniqueFragments"], response["expectedFragments"]
                if type(unique) is not int or not 1 <= unique <= 256 or type(expected) is not int or not 1 <= expected <= 128:
                    raise RuntimeError("Invalid native frame progression bounds")
                if unique < last_unique or (expected_parts is not None and expected != expected_parts):
                    raise RuntimeError("Native frame progression regressed or changed source count")
                last_unique, expected_parts = unique, expected
    return captures


def verify_address_qr_input(decoded):
    original = json.loads((ROOT / "fixtures/native-vault/receive-addresses.json").read_text())
    if not isinstance(decoded, dict) or set(decoded) != {"schema", "syntheticOnly", "decoder", "cases"} or \
            decoded["schema"] != "vault.receive-qr-decoded.v1" or decoded["syntheticOnly"] is not True or \
            decoded["decoder"] != "macOS Vision QR software raster" or decoded["cases"] != original["cases"]:
        raise RuntimeError("Installed plain-address QR inputs differ from the exact public vectors")


def verify_undelivered_scan_cleanup(raw):
    acknowledgements = re.findall(r"^INSTRUMENTATION_RESULT: undeliveredScanStartCleanup=([^\r\n]+)$", raw, re.MULTILINE)
    if acknowledgements != ["true"]:
        raise RuntimeError("Missing or ambiguous exact cleanup after undelivered scan starts")


def verify_basic_authentication_events(raw):
    captures = re.findall(
        r"^INSTRUMENTATION_RESULT: flutterBasicAuthenticationEvents=([^\r\n]+)$",
        raw,
        re.MULTILINE,
    )
    reads = re.findall(
        r"^INSTRUMENTATION_RESULT: flutterBasicProtectedReads=([^\r\n]+)$",
        raw,
        re.MULTILINE,
    )
    expected_sources = [
        # RecoveryInstrumentation resets evidence after restore/network setup.
        # Receive-address checks are keyless; phrase viewing covers denial,
        # hide, Back, background and callback isolation. The separate current
        # ACCOUNT fixture reports its credential verification independently.
        "deny", "allow", "allow", "allow", "allow",
    ]
    if len(captures) != 1 or len(captures[0].encode()) > 4096 or reads != [str(len(expected_sources))]:
        raise RuntimeError("Missing exact basic-flow authentication ownership evidence")
    events = json.loads(captures[0])
    expected = []
    for sequence, source in enumerate(expected_sources, start=1):
        expected += [
            {"sequence": sequence, "event": "presented"},
            {"sequence": sequence, "event": "resolved", "source": source},
        ]
    if events != expected:
        raise RuntimeError("Basic-flow authentication evidence is reordered or substituted")
    return events


def verify_account_disclosure_events(raw):
    captures = re.findall(
        r"^INSTRUMENTATION_RESULT: accountDisclosureAuthenticationEvents=([^\r\n]+)$",
        raw,
        re.MULTILINE,
    )
    root_loads = re.findall(
        r"^INSTRUMENTATION_RESULT: accountDisclosureProtectedReads=([^\r\n]+)$",
        raw,
        re.MULTILINE,
    )
    selected_reads = re.findall(
        r"^INSTRUMENTATION_RESULT: accountDisclosureSelectedPayloadReads=([^\r\n]+)$",
        raw,
        re.MULTILINE,
    )
    if len(captures) != 1 or len(captures[0].encode()) > 4096 or root_loads != ["5"] or selected_reads != ["0"]:
        raise RuntimeError("Missing exact ACCOUNT credential verification and read ownership evidence")
    events = json.loads(captures[0])
    expected = []
    for sequence, source in enumerate(("cancel", "passcode", "passcode"), start=1):
        expected += [
            {"sequence": sequence, "event": "presented"},
            {"sequence": sequence, "event": "resolved", "source": source},
        ]
    if not isinstance(events, list) or any(
        not isinstance(event, dict) or type(event.get("sequence")) is not int for event in events
    ) or events != expected:
        raise RuntimeError("ACCOUNT credential evidence is reordered or substituted")
    # One cancelled preparation and two fresh successful verifications open
    # the OS root envelope five times; ACCOUNT never performs a C5 secret read.
    return {"authenticationEvents": events, "rootEnvelopeLoads": 5, "selectedPayloadReads": 0}


def verify_response_chrome(raw, profile="ordinary_send_v1"):
    namespaces = {
        "ordinary_send_v1": "Ordinary",
        "multiple_recipient_v1": "MultipleRecipient",
        "independent_transaction_batch_v1": "IndependentBatch",
    }
    if profile not in namespaces:
        raise RuntimeError("Unsupported response chrome evidence profile")
    prefix = f"flutter{namespaces[profile]}Response"

    def boolean(field):
        values = re.findall(rf"^INSTRUMENTATION_RESULT: {prefix}{field}=([^\r\n]*)$", raw, re.MULTILINE)
        if len(values) != 1 or values[0] not in ("true", "false"):
            raise RuntimeError("Missing, ambiguous or malformed response chrome observation")
        return values[0] == "true"

    required = boolean("StatusContrastRequired")
    passed = boolean("StatusContrastPassed")
    if not required or not passed:
        raise RuntimeError("Response capture did not pass the required status contrast gate")
    return {
        "schema": "vault.android-response-chrome.v1",
        "profile": profile,
        "syntheticOnly": True,
        "statusContrastRequired": required,
        "statusContrastPassed": passed,
        "expectedLightStatusBars": boolean("ExpectedLightStatusBars"),
        "lightStatusBars": {phase: boolean(f"{phase[0].upper()}{phase[1:]}LightStatusBars")
                            for phase in ("beforeCapture", "duringCapture", "afterCapture")},
    }


def verify_native_retirement_cases(value):
    expected = {"schema", "syntheticOnly", "cases", "protectedReadsBefore", "protectedReadsAfter", "verifiedRemovals", "preconfirmBytesUnchanged"}
    if not isinstance(value, dict) or set(value) != expected or value["schema"] != "vault.android-native-retirement.v1" or \
            value["syntheticOnly"] is not True or value["preconfirmBytesUnchanged"] is not True or \
            value["cases"] != ["nativeCheckbox", "cancel", "preconfirmBackground", "corruptVault", "committedActivityRecreation", "terminalReplay", "staleCancel", "healthyVault"] or \
            type(value["protectedReadsBefore"]) is not int or value["protectedReadsBefore"] < 1 or \
            type(value["protectedReadsAfter"]) is not int or value["protectedReadsBefore"] != value["protectedReadsAfter"] or \
            type(value["verifiedRemovals"]) is not int or value["verifiedRemovals"] != 2:
        raise RuntimeError("Incomplete or inconsistent native retirement evidence")


def verify_flutter_retirement_cases(value):
    expected = {"schema", "syntheticOnly", "cases", "verifiedRemovals", "freshEmptyInventories", "protectedReadsDuringRemoval", "preconfirmBytesUnchanged"}
    if not isinstance(value, dict) or set(value) != expected or value["schema"] != "vault.android-retirement-app.v1" or \
            value["syntheticOnly"] is not True or value["preconfirmBytesUnchanged"] is not True or \
            value["cases"] != ["cancelledHealthy", "corruptVault", "freshEmptyAfterRemoval", "freshRestore", "healthyVault", "nativeConfirmation", "noProtectedReadDuringRemoval"] or \
            type(value["verifiedRemovals"]) is not int or value["verifiedRemovals"] != 2 or \
            type(value["freshEmptyInventories"]) is not int or value["freshEmptyInventories"] != 2 or \
            type(value["protectedReadsDuringRemoval"]) is not int or value["protectedReadsDuringRemoval"] != 0:
        raise RuntimeError("Incomplete or inconsistent Flutter retirement evidence")


def verify_native_address_captures(captures):
    names = ["rotated_external", "rotated_external", "internal_change", "other_account"]
    cases = {item["name"]: item for item in json.loads((ROOT / "fixtures/native-vault/receive-addresses.json").read_text())["cases"]}
    if not isinstance(captures, list) or len(captures) != len(names):
        raise RuntimeError("Expected repeated external and all three receive-address ownership app flows")
    handles = set()
    for capture, name in zip(captures, names):
        if not isinstance(capture, dict) or set(capture) != {"handle", "name", "address", "stopped"} or \
                capture["name"] != name or capture["address"] != cases[name]["address"] or capture["stopped"] is not True:
            raise RuntimeError("Address capture does not match the native stopped-camera operation")
        handle = capture["handle"]
        if not isinstance(handle, str) or re.fullmatch(r"[0-9a-f]{64}", handle) is None or \
                handle == "0" * 64 or handle in handles:
            raise RuntimeError("Invalid or reused native receive-address handle")
        handles.add(handle)
    return captures


def verify_custody_fault_cases(cases):
    if not isinstance(cases, dict) or set(cases) != {"schema", "syntheticOnly", "fault", "custodyRetained", "cases"}:
        raise RuntimeError("Invalid custody-fault UI evidence")
    if cases["schema"] != "vault.custody-fault-ui.v1" or cases["syntheticOnly"] is not True or cases["custodyRetained"] is not True:
        raise RuntimeError("Missing synthetic scope or custody preservation")
    if cases["fault"] != "corrupt" or cases["cases"] != ["protectedRead", "blocked", "noPublicRetry", "deviceFaultGuide", "exposureGuide", "background", "back"]:
        raise RuntimeError("Missing or reordered custody-fault UI cases")


def verify_vault_removal_cases(cases):
    if not isinstance(cases, dict) or set(cases) != {"schema", "syntheticOnly", "trace", "cases"} or \
            cases["schema"] != "vault.android-vault-removal-files.v1" or cases["syntheticOnly"] is not True:
        raise RuntimeError("Invalid native file-removal evidence")
    if cases["trace"] != ["files-open", "ciphertext-delete", "key-delete", "key-absence", "ciphertext-absence", "marker-delete", "files-absence", "key-absence", "files-close"] or \
            cases["cases"] != ["complete", "partial", "unsafeTemporary", "malformedMarker", "noDirectoryCreation", "staleOwner", "neighborPreserved"]:
        raise RuntimeError("Missing native file-removal ordering or failure cases")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serial", required=True, help="task-owned emulator-NNNN serial")
    parser.add_argument("--avd", required=True, help="expected task-owned AVD name")
    parser.add_argument("--skip-build", action="store_true")
    parser.add_argument("--app-flow", action="store_true", help="drive actual Flutter setup and native recovery through app controls")
    args = parser.parse_args()
    if re.fullmatch(r"emulator-[0-9]+", args.serial) is None:
        raise RuntimeError("This lane refuses physical devices")

    inspection = runpy.run_path(str(ROOT / "scripts/inspect-android-artifact.py"))
    sdk, _, aapt, _ = inspection["find_build_tools"]()
    adb = sdk / "platform-tools/adb"
    target = [adb, "-s", args.serial]
    name = run(target + ["emu", "avd", "name"]).splitlines()
    if not name or name[0].strip() != args.avd:
        raise RuntimeError("Emulator AVD does not match the explicitly selected owner")
    if run(target + ["shell", "getprop", "ro.kernel.qemu"]).strip() != "1":
        raise RuntimeError("Target is not an Android emulator")
    if run(target + ["shell", "settings", "get", "global", "airplane_mode_on"]).strip() != "1":
        raise RuntimeError("Prepare this test emulator in airplane mode before running")

    output = ROOT / ("artifacts/android-app-recovery" if args.app_flow else "artifacts/android-recovery")
    output.mkdir(parents=True, exist_ok=True)
    for name in ("report.json", "request-review.json", "request-frames.json", "response.cbor", "app-signed-response.cbor", "verification.json", "instrumentation.txt", "installed-app.apk", "installed-test.apk", "native-retirement-cases.json", "flutter-retirement-cases.json", "retirement-confirm.png"):
        (output / name).unlink(missing_ok=True)
    source = source_identity()
    head = run(["git", "rev-parse", "HEAD"]).strip()
    if not args.skip_build:
        with (output / "build.log").open("w") as log:
            subprocess.run(["./gradlew", "-PvaultNativeE2e=true", "assembleE2e", "assembleE2eAndroidTest"],
                           cwd=ROOT / "app/android", stdout=log, stderr=subprocess.STDOUT,
                           check=True, timeout=600)
    verify_sources(source, head)
    apks = [ROOT / "app/build/app/outputs/apk/e2e/app-e2e.apk",
            ROOT / "app/build/app/outputs/apk/androidTest/e2e/app-e2e-androidTest.apk"]
    compiled_oracle = output / "compiled-account-oracle"
    compiled_oracle.mkdir(parents=True, exist_ok=True)
    compiled_account = compiled_oracle / "compiled-account-export.cbor"
    compiled_account.unlink(missing_ok=True)
    run(["cargo", "run", "--locked", "-p", "vault-test-host", "--",
         "vault-compiled-account-fixture", compiled_oracle], timeout=180)
    expected_compiled_account = compiled_account.read_bytes()
    verify_compiled_account_asset(apks[0], expected_compiled_account)
    installed = []
    for apk, expected, filename in zip(apks, (PACKAGE, PACKAGE + ".test"), ("installed-app.apk", "installed-test.apk")):
        badging = run([aapt, "dump", "badging", apk])
        if not re.search(rf"^package: name='{re.escape(expected)}'", badging, re.MULTILINE):
            raise RuntimeError("APK package is outside the isolated test lane")
        original_hash = hashlib.sha256(apk.read_bytes()).hexdigest()
        run(target + ["install", "-r", apk])
        paths = run(target + ["shell", "pm", "path", expected]).splitlines()
        if len(paths) != 1 or re.fullmatch(r"package:/data/app/[A-Za-z0-9_./=+~\-]+/base\.apk", paths[0]) is None:
            raise RuntimeError("Installed package does not have one bounded base APK")
        remote_path = paths[0].removeprefix("package:")
        evidence = output / filename
        run(target + ["pull", remote_path, evidence])
        if hashlib.sha256(evidence.read_bytes()).hexdigest() != original_hash:
            raise RuntimeError("Installed APK differs from the build selected for this run")
        installed.append({"package": expected, "remotePath": remote_path, "path": str(evidence.relative_to(ROOT)),
                          "sha256": original_hash})
    if args.app_flow:
        run(target + ["shell", "pm", "grant", PACKAGE, "android.permission.CAMERA"])

    raw = run(target + ["shell", "am", "instrument", "-r", "-w", "-e", "lane", "app" if args.app_flow else "component",
                       PACKAGE + ".test/com.keplr.vizor.vault.RecoveryInstrumentation"], timeout=180)
    (output / "instrumentation.txt").write_text(raw)
    for item in installed:
        paths = run(target + ["shell", "pm", "path", item["package"]]).splitlines()
        digest = run(target + ["shell", "sha256sum", item["remotePath"]]).split()
        if paths != ["package:" + item["remotePath"]] or not digest or digest[0] != item["sha256"] or hashlib.sha256((ROOT / item["path"]).read_bytes()).hexdigest() != item["sha256"]:
            raise RuntimeError("Installed APK identity changed during the run")
    if not re.search(r"^INSTRUMENTATION_CODE: -1\s*$", raw, re.MULTILINE):
        failure = re.search(r"Native recovery component failed:[^\n]+", raw)
        raise RuntimeError(failure.group(0) if failure else "Native recovery instrumentation failed")
    if not re.search(r"^INSTRUMENTATION_RESULT: nativeReviewScanTransfer=true\s*$", raw, re.MULTILINE):
        raise RuntimeError("No successful protected native scan transfer acknowledgement")
    removal = re.search(r"^INSTRUMENTATION_RESULT: vaultRemovalCases=([^\r\n]{1,8192})\s*$", raw, re.MULTILINE)
    if removal is None:
        raise RuntimeError("Missing native vault file-removal acknowledgement")
    removal_cases = json.loads(removal.group(1))
    verify_vault_removal_cases(removal_cases)
    (output / "vault-removal-cases.json").write_text(json.dumps(removal_cases, indent=2) + "\n")
    response = re.search(r"^INSTRUMENTATION_RESULT: responseHex=([0-9a-f]{2,262144})\s*$", raw, re.MULTILINE)
    if response is None or len(response.group(1)) % 2:
        raise RuntimeError("No bounded fresh native signing response")
    response_path = output / "response.cbor"
    response_path.write_bytes(bytes.fromhex(response.group(1)))
    for field, filename in (("restorePng", "restore.png"), ("confirmPng", "confirm.png")):
        match = re.search(rf"^INSTRUMENTATION_RESULT: {field}=([A-Za-z0-9+/=]+)\s*$", raw, re.MULTILINE)
        if match is None or len(match.group(1)) > 16 * 1024 * 1024:
            raise RuntimeError("Missing or oversized public-fixture UI capture")
        image = base64.b64decode(match.group(1), validate=True)
        if not image.startswith(b"\x89PNG\r\n\x1a\n"):
            raise RuntimeError("Native capture is not PNG")
        (output / filename).write_bytes(image)
    verification = run(["cargo", "run", "--locked", "-p", "vault-test-host", "--",
                        "verify-vault-response", response_path], timeout=180)
    (output / "verification.json").write_text(verification)
    report = {
        "schema": "vault.android-app-recovery.v1" if args.app_flow else "vault.android-native-recovery-component.v1",
        "status": "pass",
        "head": head, "sourceHashes": source, "freshBuild": not args.skip_build,
        "emulator": {"serial": args.serial, "avd": args.avd,
                     "sdk": run(target + ["shell", "getprop", "ro.build.version.sdk"]).strip(),
                     "airplaneMode": True},
        "apks": installed,
        "compiledAccountSha256": hashlib.sha256(expected_compiled_account).hexdigest(),
        "vaultRemovalCases": str((output / "vault-removal-cases.json").relative_to(ROOT)),
        "verified": ["atomic no-replace publication", "existing and symlink target preservation", "invalid publication rejection", "native draft ownership isolation", "read-only vault header and unsafe file rejection", "native word controls", "modal touch isolation", "confirmed BIP39 restore",
                     "encrypted native vault", "explicit account export", "one-use JNI signing",
                     "protected native scan handle-only adoption and transfer without reset",
                     "stale exact JNI cancellation preserves the replacement scan",
                     "delivered response erasure", "cleanup-fault presentation gate",
                     "held-directory native file retirement, marker-last ordering and strict absence",
                     "interrupted ciphertext temporaries, unsafe-file refusal and neighbor preservation",
                     "stale exact file-owner tokens preserve replacement reservations",
                     "independent original-PCZT signature verification"],
        "notEstablished": ["real Keystore or OS authentication", "whole Flutter app E2E",
                           "camera QR exchange", "physical custody or offline distribution",
                           "runtime network isolation or device air gap"],
        "syntheticCustodyOnly": True,
    }
    if args.app_flow:
        verify_undelivered_scan_cleanup(raw)
        verify_basic_authentication_events(raw)
        report["accountDisclosure"] = verify_account_disclosure_events(raw)
        retirement_capture = re.search(r"^INSTRUMENTATION_RESULT: nativeRetirementCases=([^\r\n]{1,2048})$", raw, re.MULTILINE)
        if retirement_capture is None:
            raise RuntimeError("Missing native retirement lifecycle evidence")
        retirement_cases = json.loads(retirement_capture[1])
        verify_native_retirement_cases(retirement_cases)
        (output / "native-retirement-cases.json").write_text(json.dumps(retirement_cases, indent=2) + "\n")
        retirement_pixels = re.search(r"^INSTRUMENTATION_RESULT: retirementConfirmPng=([A-Za-z0-9+/=]+)$", raw, re.MULTILINE)
        if retirement_pixels is None or len(retirement_pixels[1]) > 16 * 1024 * 1024:
            raise RuntimeError("Missing native retirement confirmation render")
        retirement_png = base64.b64decode(retirement_pixels[1], validate=True)
        if not retirement_png.startswith(b"\x89PNG\r\n\x1a\n"):
            raise RuntimeError("Native retirement confirmation render is not PNG")
        (output / "retirement-confirm.png").write_bytes(retirement_png)
        report["nativeRetirementCases"] = retirement_cases
        report["verified"] += ["native retirement component: final checkbox/cancel, unchanged preconfirm custody, Activity recreation after commit, no protected key read, exact replay and healthy/corrupt fixture absence"]
        flutter_retirement = re.findall(r"^INSTRUMENTATION_RESULT: flutterRetirementCases=([^\r\n]{1,2048})$", raw, re.MULTILINE)
        if len(flutter_retirement) != 1:
            raise RuntimeError("Missing or ambiguous complete Flutter retirement flow")
        flutter_retirement_cases = json.loads(flutter_retirement[0])
        verify_flutter_retirement_cases(flutter_retirement_cases)
        (output / "flutter-retirement-cases.json").write_text(json.dumps(flutter_retirement_cases, indent=2) + "\n")
        report["flutterRetirementCases"] = flutter_retirement_cases
        report["verified"] += ["actual Flutter native retirement: healthy cancellation, corrupt protected fault, exact removed receipt plus fresh empty inventory, fresh restoration and healthy removal without protected retrieval"]
        report["undeliveredScanStartCleanup"] = True
        report["verified"] += ["undelivered review/address start replies retire exact native handles and release process exclusion"]
        if not re.search(r"^INSTRUMENTATION_RESULT: flutterRecoveryFlow=true\s*$", raw, re.MULTILINE):
            raise RuntimeError("No successful actual Flutter recovery flow acknowledgement")
        if not re.search(r"^INSTRUMENTATION_RESULT: flutterAccountFlow=true\s*$", raw, re.MULTILINE):
            raise RuntimeError("No successful actual Flutter account reveal flow acknowledgement")
        for legacy in ("flutterReviewFlow", "flutterSigningFlow", "flutterSignedResponseHex", "flutterReviewCaptures"):
            if re.search(rf"^INSTRUMENTATION_RESULT: {legacy}=", raw, re.MULTILINE):
                raise RuntimeError("Basic Android app evidence unexpectedly includes a legacy signing case")
        if not re.search(r"^INSTRUMENTATION_RESULT: flutterAddressFlow=true\s*$", raw, re.MULTILINE):
            raise RuntimeError("No successful actual Flutter receive-address ownership flow acknowledgement")
        if not re.search(r"^INSTRUMENTATION_RESULT: flutterPhraseFlow=true\s*$", raw, re.MULTILINE):
            raise RuntimeError("No successful actual Flutter/native phrase-viewing flow acknowledgement")
        phrase_capture = re.search(r"^INSTRUMENTATION_RESULT: flutterPhraseCases=([^\r\n]+)$", raw, re.MULTILINE)
        expected_phrase = {"syntheticOnly": True, "cases": ["denied", "allWords", "back", "background", "callbackIsolation"],
                           "wordCounts": [24], "callbackOrder": ["launch", "first", "second"]}
        if phrase_capture is None or len(phrase_capture[1]) > 1024 or json.loads(phrase_capture[1]) != expected_phrase:
            raise RuntimeError("Incomplete or expanded native phrase-viewing evidence")
        (output / "phrase-cases.json").write_text(json.dumps(expected_phrase, indent=2) + "\n")
        (output / "phrase-view.png").write_bytes(decode_capture_packets(raw, 1, "phraseView"))
        fault_capture = re.search(r"^INSTRUMENTATION_RESULT: flutterCustodyFaultCases=([^\r\n]+)$", raw, re.MULTILINE)
        if fault_capture is None or len(fault_capture[1]) > 2048:
            raise RuntimeError("Missing or oversized custody-fault UI evidence")
        fault_cases = json.loads(fault_capture[1])
        verify_custody_fault_cases(fault_cases)
        (output / "custody-fault-cases.json").write_text(json.dumps(fault_cases, indent=2) + "\n")
        address_capture = re.search(r"^INSTRUMENTATION_RESULT: flutterAddressCaptures=([^\r\n]+)$", raw, re.MULTILINE)
        if address_capture is None or len(address_capture[1]) > 4096:
            raise RuntimeError("Missing or oversized native receive-address capture")
        address_captures = verify_native_address_captures(json.loads(address_capture[1]))
        (output / "address-captures.json").write_text(json.dumps(address_captures, indent=2) + "\n")
        for index in (1, 2, 3):
            (output / f"address-result-{index}.png").write_bytes(decode_capture_packets(raw, index, "addressResult"))
        with zipfile.ZipFile(ROOT / installed[0]["path"]) as archive:
            address_input = archive.getinfo("assets/native-vault/receive-qr-decoded.json")
            if not 1 <= address_input.file_size <= 4096:
                raise RuntimeError("Installed address QR inputs exceed their fixed vector bounds")
            decoded_addresses = archive.read(address_input)
            verify_address_qr_input(json.loads(decoded_addresses))
            (output / "receive-qr-decoded.json").write_bytes(decoded_addresses)
        qr_output = output / "account-context-qr"
        run(["cargo", "run", "--locked", "-p", "vault-test-host", "--", "vault-account-context-qr-fixture", qr_output], timeout=180)
        account_cbor = qr_output / "account-export.cbor"
        write_account_qr_captures(raw, qr_output)
        run(["swift", ROOT / "scripts/decode-qr-raster.swift", qr_output], timeout=180)
        run(["cargo", "run", "--locked", "-p", "vault-test-host", "--", "verify-account-context-frames",
             qr_output / "decoded-frames.json", account_cbor], timeout=180)
        report["verified"].remove("modal touch isolation")
        report["verified"] += ["Flutter bootstrap and preparation", "Flutter exact-profile launch channel", "native creation cancellation returned to Flutter", "native restoration completion returned to locked Flutter Home", "fresh post-recovery inventory", "explicit viewing-key warning and acknowledgement", "denied account reveal", "actual Android Flutter QR pixels decoded to the canonical protected account export", "fresh native credential verification for each ACCOUNT reveal with no C5 secret read; hide releases its exact display before a second reveal",
                               "no request review, signing operation or signing response in the basic app lane"]
        report["verified"] += ["plain-address inputs generated as QR pixels and independently decoded by macOS Vision",
                               "native address scan purpose and stop acknowledgement before keyless viewing-context verification",
                               "actual Flutter repeated external, internal-change and not-owned operations with no authentication or protected read",
                               "full canonical address and fixed profile shown before hidden ACK and locked Home"]
        report["addressCaptures"] = str((output / "address-captures.json").relative_to(ROOT))
        report["phraseCaptures"] = str((output / "phrase-cases.json").relative_to(ROOT))
        report["custodyFaultCases"] = str((output / "custody-fault-cases.json").relative_to(ROOT))
        report["verified"] += ["authenticated test-fixture ciphertext tag corruption blocks protected actions without erasing custody",
                               "typed storage fault has no public retry; distinct device-fault and phrase-exposure guidance survives background and Back"]
        report["verified"] += ["explicit phrase warning and acknowledgement before synthetic native authentication",
                               "actual direct JNI phrase retrieval and six native words on each of four pages",
                               "native hide/back and actual emulator Home/background/return cleanup before Flutter completion",
                               "throwing launch/waiter callbacks cannot strand another native closure acknowledgement"]
        report["cameraInput"] = "pre-granted harness permission; excluded view injects Vision-decoded plain addresses"
        report["notEstablished"] = ["real Keystore or OS authentication", "OS camera permission prompt", "CameraX acquisition or ZXing pixel decoding", "physical screen-to-camera QR exchange", "physical custody or offline distribution", "runtime network isolation or device air gap", "private Vizor integration", "iOS native retirement UI/channel"]
    verify_sources(source, head)
    (output / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print("Android basic Flutter recovery, account, address, phrase and retirement flow passed; synthetic custody only." if args.app_flow else "Android native recovery component passed; synthetic custody only.")
    print(f"Evidence: {output / 'report.json'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
        print(f"Android native recovery component failed: {error}", file=sys.stderr)
        sys.exit(1)
