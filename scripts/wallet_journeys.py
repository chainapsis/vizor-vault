"""Run isolated Flutter wallet journeys with exact-device and exact-case checks."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import runpy
import secrets
import subprocess
import time

HERE = Path(__file__).resolve().parent
ANDROID = runpy.run_path(str(HERE / "camera-ui-android.py"))
IOS = runpy.run_path(str(HERE / "signing-ui-ios.py"))
LOCKS = ANDROID["LOCKS"]
SETTINGS = {
    "biometric-enrollment": "testWalletJourneyBiometricEnrollment",
    "policy-readback": "testWalletJourneyPolicyReadback",
    "account-alias": "testWalletJourneyAccountAlias",
}


CREDENTIALS = {
    "passcode-change": "testWalletJourneyPasscodeChange",
    "password-change": "testWalletJourneyPasswordChange",
    "passcode-change-durable-lock": "testWalletJourneyDurableLock",
    "biometric-policy-cycle": "testWalletJourneyBiometricPolicyCycle",
    "pq-reveal": "testWalletJourneyPQ",
    "pq-reveal-testnet": "testWalletJourneyPQTestnet",
}


CORE = {
    "protected-reveal-switch": "testWalletJourneyProtectedRevealSwitch",
    "hidden-wallet": "testCanonicalSigningRoundHiddenContextLifecycle",
    "multi-wallet-lifecycle": "testWalletJourneyMultiWallet",
    "capacity": "testWalletJourneyCapacity",
}


LIFECYCLE = {
    "lifecycle-interruption": "testWalletJourneyLifecycle",
    "setup-words-exposure": "testWalletJourneySetupWordsExposure",
    "quiz-background": "testWalletJourneyQuizExposure",
    "signing-round-lifetime": "testCanonicalSigningRoundReviewBackgroundDrain",
}


def instrument(phase):
    if phase == "signing-round-lifetime":
        return ["-e", "lane", phase]
    if phase == "hidden-wallet":
        return ["-e", "lane", "signing-round", "-e", "signingRoundProfile", "hidden"]
    return ["-e", "lane", "wallet-coverage", "-e", "case", phase]


def signing_evidence(case, lines):
    lifetime = case == "signing-round-lifetime"
    key = "signingRoundLifetimeEvidence" if lifetime else "signingRoundEvidence"
    prefix = "INSTRUMENTATION_RESULT: " + key + "="
    records = [line[len(prefix):] for line in lines if line.startswith(prefix)]
    if len(records) != 1:
        return False
    evidence = json.loads(records[0])
    if lifetime:
        return (evidence["reviewBackgroundOwnerAbsent"] is True
                and evidence["responseBackgroundOwnerAbsent"] is True
                and evidence["doneRetainedResponse"] is True and bool(evidence["signedCases"]))
    return (evidence["profile"] == "hidden" and evidence["hiddenOpen"]["normalization"] == "NFKD-equivalent"
            and bool(evidence["cases"]) and evidence["hiddenBackground"]["restoredBase"] is True
            and evidence["hiddenBackground"]["ownerAbsent"] is True)


def phases(case):
    if case == "multi-wallet-lifecycle":
        return case, "multi-wallet-reopen"
    if case in ("passcode-change", "passcode-change-durable-lock"):
        return case, "passcode-change-reopen"
    if case == "password-change":
        return case, "password-change-reopen"
    return (case,)


def check_android(case, raw):
    lines = raw.splitlines()
    if ([line for line in lines if line.startswith("INSTRUMENTATION_CODE:")] != ["INSTRUMENTATION_CODE: -1"]
            or (not signing_evidence(case, lines) if case in ("hidden-wallet", "signing-round-lifetime") else
                [line for line in lines if line.startswith("INSTRUMENTATION_RESULT: coverageCase=")]
                != ["INSTRUMENTATION_RESULT: coverageCase=" + case])
            or any("INSTRUMENTATION_FAILED" in line or "shortMsg=" in line for line in lines)):
        detail = next((line for line in lines if re.fullmatch(
            r"INSTRUMENTATION_RESULT: failure=[\w /,$.]+", line)), "")
        location = re.search(r" at ([A-Za-z_$]+:[0-9]+); detail ", raw)
        if location and not detail:
            detail = location[1]
        raise RuntimeError(f"{case} did not complete exactly once. {detail}")


def android(args, cases, output):
    adb = ANDROID["find_adb"]()
    serial = args.serial
    ANDROID["require_device"](adb, serial)
    run = ANDROID["run_adb"]
    if args.avd and run(adb, serial, ["emu", "avd", "name"]).stdout.splitlines()[0] != args.avd:
        raise ValueError("Unexpected AVD")
    app, test = args.app_apk, args.test_apk
    if args.prebuilt:
        app, test = (args.prebuilt / name for name in ("app-e2e.apk", "app-e2e-androidTest.apk"))
    if not app and not test:
        ANDROID["run_build"](output)
        app, test = ANDROID["APK_APP"], ANDROID["APK_TEST"]
    if not app or not test:
        raise ValueError("Both APKs are required")
    ANDROID["install"](adb, serial, app, test, output)
    artifacts = [ANDROID["digest"](path) for path in (app, test)]
    for case in cases:
        package = ANDROID["PACKAGE"]
        if run(adb, serial, ["shell", "pm", "clear", package]).stdout.strip() != "Success":
            raise RuntimeError("Unable to clear isolated test data")
        run(adb, serial, ["shell", "pm", "grant", package, "android.permission.CAMERA"])
        for phase in phases(case):
            # A separate instrumentation process must reopen the unchanged document.
            run(adb, serial, ["shell", "am", "force-stop", package])
            result = run(adb, serial, ["shell", "am", "instrument", "-r", "-w", *instrument(phase), ANDROID["INSTRUMENTATION"]], timeout=900)
            check_android(phase, result.stdout)
        yield case, artifacts


def ios(args, cases, output):
    device = IOS["DESTINATION_RE"].fullmatch(args.destination)[1]
    manifest = args.prebuilt
    if not manifest:
        derived = output / "DerivedData"
        with (output / "build.log").open("xb") as log:
            subprocess.run(IOS["build_command"](args.destination, derived), cwd=HERE.parent,
                           stdout=log, stderr=subprocess.STDOUT, check=True)
        manifest = derived
    if manifest.is_dir():
        manifest, = (manifest / "Build/Products").glob("RunnerAppE2E_*.xctestrun")
    subprocess.run(["xcrun", "simctl", "bootstatus", device, "-b"], check=True, timeout=180)
    if "signing-round-lifetime" in cases:
        cases = {**cases, "retained-response": "testCanonicalSigningRoundRetainedResponseBackgroundDrain"}
    failures = []
    for case, leaf in cases.items():
        folder = output / case
        folder.mkdir(mode=0o700)
        selector = "RunnerAppUITests/AppFlowUITests/" + leaf
        selected = folder / "selected.xctestrun"
        digest = IOS["inject_manifest"](manifest, selected, selector, secrets.token_hex(32), secrets.token_hex(32))
        bundle = folder / "result.xcresult"
        command = IOS["test_command"](selected, args.destination, selector, bundle)
        # XCTest's action log can contain individual keyboard events. Keep only the result.
        result = subprocess.run(command, cwd=HERE.parent, stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL, timeout=1800)
        if result.returncode:
            # Review and retained-response drain are independent XCTest processes.
            # Run both and fail the entire gate if either lacks a passing result.
            failures.append(case)
            continue
        def read(kind):
            return json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results",
                                                       kind, "--path", str(bundle), "--compact"], timeout=60))
        IOS["xcresult_counts"](read("summary"), read("tests"), device, leaf)
        yield case, [digest]
    if failures:
        raise RuntimeError("Failed XCTest cases: " + ", ".join(failures))


def main(catalog, platform=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--platform", choices=("ios", "android"), default=platform, required=not platform)
    parser.add_argument("--serial")
    parser.add_argument("--avd")
    parser.add_argument("--destination")
    parser.add_argument("--prebuilt", type=Path)
    parser.add_argument("--app-apk", type=Path)
    parser.add_argument("--test-apk", type=Path)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--case", choices=catalog)
    args = parser.parse_args()
    if platform and args.platform != platform:
        parser.error("Wrong platform")
    if args.platform == "ios":
        match = IOS["DESTINATION_RE"].fullmatch(args.destination or "")
        if not match:
            parser.error("Explicit Simulator UDID required")
        device = match[1]
    else:
        if not re.fullmatch(r"emulator-[0-9]+", args.serial or ""):
            parser.error("Explicit emulator serial required")
        device = args.serial
    cases = {args.case: catalog[args.case]} if args.case else catalog
    output = (args.output or HERE.parent / "artifacts/journeys" / str(time.time_ns())).absolute()
    output.mkdir(mode=0o700, parents=True, exist_ok=False)
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=HERE, text=True).strip()
    with LOCKS["adapter_lock"](args.platform, device, "wallet-journeys"):
        driver = ios if args.platform == "ios" else android
        for case, hashes in driver(args, cases, output):
            if subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=HERE, text=True).strip() != head:
                raise RuntimeError("Source changed during the run")
            (output / (case + ".json")).write_text(json.dumps(dict(
                head=head, device=device, case=case, artifacts=hashes, passed=True)) + "\n")
            print("PASS", args.platform, case, flush=True)
