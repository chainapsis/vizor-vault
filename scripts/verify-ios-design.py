#!/usr/bin/env python3
"""Collect one source-bound native design observation on the task-owned Simulator.

Execution and collection passes leave normal-speed video and visual acceptance
pending. Recovery uses only explicit, fixture-guarded user attachments; automatic
video is disabled and automatic screenshots are discarded even on failure.
"""

import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
OWNER = "01a12dcd-51a3-7272-ae10-76b0e3f9cfe6"
CASES = {
    "interruption": "MotionProbeUITests/testScheduledNativeInterruption()",
    "reduced-motion": "MotionProbeUITests/testNativeOSReducedMotion()",
    "persisted-entry": "AppFlowUITests/testPublicPersistedEntryDesign()",
    "recovery": "AppFlowUITests/testPublicRecoveryDesign()",
    "restore-motion": "MotionProbeUITests/testRestoreSystemReduceMotion()",
}
SCRUB = ("SEAL_TWO_APP_NAMESPACE", "SEAL_SIGNING_PROFILE", "SEAL_MOTION_OS_SETTING",
         "SEAL_MOTION_RESTORE_ONLY", "SEAL_MOTION_RUN_ID")


def run(args, timeout=60):
    value = subprocess.run([str(x) for x in args], cwd=ROOT, capture_output=True,
                           text=True, timeout=timeout)
    if value.returncode:
        raise RuntimeError(f"{Path(str(args[0])).name} failed: {value.returncode}")
    return value.stdout.strip()


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def tree(path):
    paths = sorted(path.rglob("*"))
    if path.is_symlink() or any(p.is_symlink() for p in paths):
        raise RuntimeError("Identity cannot follow symlinks")
    return {str(p.relative_to(path)): sha(p) for p in paths if p.is_file()}


def source_identity():
    names = run(["git", "ls-files", "-z"]).split("\0")
    return {name: sha(ROOT / name) for name in names if name}


def policy(case):
    return {
        "PreferredScreenCaptureFormat": "video" if case == "persisted-entry" else "screenshot",
        "SystemAttachmentLifetime": "keepAlways" if case == "persisted-entry" else "keepNever",
        "UserAttachmentLifetime": "keepAlways",
    }


def inject_manifest(original, destination, case, revision, operation, restore_original=None):
    value = plistlib.loads(original.read_bytes())
    if [k for k in value if not k.startswith("__")] != ["RunnerAppUITests"]:
        raise RuntimeError("Unexpected test targets")
    target = value["RunnerAppUITests"]
    for key in ("EnvironmentVariables", "TestingEnvironmentVariables"):
        env = dict(target.get(key, {}))
        for name in SCRUB:
            env.pop(name, None)
        env["SEAL_EXPECTED_SOURCE_REVISION"] = revision
        env["SEAL_MOTION_RUN_ID"] = operation
        if case in ("interruption", "reduced-motion"):
            env["SEAL_MOTION_OS_SETTING"] = "on" if case == "reduced-motion" else "off"
        elif case == "restore-motion":
            if restore_original not in ("on", "off"):
                raise RuntimeError("Cleanup needs the recorded original setting")
            env["SEAL_MOTION_OS_SETTING"] = restore_original
            env["SEAL_MOTION_RESTORE_ONLY"] = "1"
        target[key] = env
    app_env = dict(target.get("UITargetAppEnvironmentVariables", {}))
    for name in SCRUB:
        app_env.pop(name, None)
    target["UITargetAppEnvironmentVariables"] = app_env
    target["UITargetAppCommandLineArguments"] = []
    target["OnlyTestIdentifiers"] = [CASES[case].removesuffix("()")]
    target.update(policy(case))
    if destination.exists() or original.parent != destination.parent:
        raise RuntimeError("Injected manifest must be new and beside its original")
    destination.write_bytes(plistlib.dumps(value, sort_keys=True))
    effective = plistlib.loads(destination.read_bytes())["RunnerAppUITests"]
    require_policy(effective, case)
    return effective


def require_policy(target, case):
    if any(target.get(k) != v for k, v in policy(case).items()):
        raise RuntimeError("Effective capture policy differs from the selected case")


def verify_result(summary, tests, simulator, case):
    counts = {"passedTests": 1, "failedTests": 0, "skippedTests": 0, "expectedFailures": 0}
    if summary.get("result") != "Passed" or type(summary.get("totalTestCount")) is not int or summary["totalTestCount"] != 1:
        raise RuntimeError("Exactly one selected test must pass")
    configs = summary.get("devicesAndConfigurations", [])
    devices = tests.get("devices", [])
    if len(configs) != 1 or len(devices) != 1:
        raise RuntimeError("Exactly one Simulator configuration is required")
    for record in (summary, configs[0]):
        if any(type(record.get(k)) is not int or record[k] != v for k, v in counts.items()):
            raise RuntimeError("Missing, failed, skipped or unexpected test counts")
    for device in (configs[0].get("device", {}), devices[0]):
        if device.get("deviceId") != simulator or device.get("platform") != "iOS Simulator":
            raise RuntimeError("Result belongs to another device or platform")
    found = []
    def visit(nodes):
        for node in nodes:
            if node.get("nodeType") == "Test Case":
                found.append(node)
            visit(node.get("children", []))
    visit(tests.get("testNodes", []))
    if len(found) != 1 or found[0].get("nodeIdentifier") != CASES[case] or found[0].get("result") != "Passed":
        raise RuntimeError("The passing case is not the selected observation")


def require_os_observation(configured, restored, case, revision):
    enabled = case == "reduced-motion"
    for row, phase in ((configured, "configured"), (restored, "restored")):
        if row.get("schema") != "haze.system-reduce-motion.v1" or row.get("sourceRevision") != revision or row.get("phase") != phase:
            raise RuntimeError("OS observation is not bound to this execution")
        for key in ("nativeBefore", "nativeAfter", "requested", "original"):
            if type(row.get(key)) is not bool:
                raise RuntimeError("OS readback must be an observed boolean")
        if row.get("switchLabel") != "Reduce Motion":
            raise RuntimeError("The observed Settings switch is not Reduce Motion")
    if configured["nativeAfter"] != enabled or configured["requested"] != enabled:
        raise RuntimeError("Actual OS setting does not match the selected observation")
    if configured["nativeBefore"] != configured["original"] or restored["original"] != configured["original"] or restored["requested"] != configured["original"] or restored["nativeAfter"] != configured["original"]:
        raise RuntimeError("Original OS setting was not restored")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--case", choices=CASES, required=True)
    parser.add_argument("--simulator", required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--appearance", choices=("light", "dark"), default="light")
    parser.add_argument("--content-size", choices=("large", "accessibility-medium"), default="large")
    parser.add_argument("--restore-original", choices=("on", "off"), help="recorded OS state; cleanup case only")
    args = parser.parse_args()
    resources = json.loads((ROOT / "artifacts/platform-test-resources.json").read_text())
    if resources.get("owner") != OWNER or resources.get("ios_simulator", {}).get("id") != args.simulator:
        raise RuntimeError("Refusing a Simulator outside this task's owned resource")
    devices = json.loads(run(["xcrun", "simctl", "list", "devices", "available", "--json"]))["devices"]
    matches = [d for group in devices.values() for d in group if d["udid"] == args.simulator]
    if len(matches) != 1 or matches[0]["state"] != "Booted":
        raise RuntimeError("The owned Simulator must already be booted")
    if run(["git", "status", "--porcelain"]):
        raise RuntimeError("Source must be clean before native execution")
    head = run(["git", "rev-parse", "HEAD"])
    source = source_identity()
    output = args.output.resolve()
    output.relative_to(ROOT / "artifacts")
    output.mkdir(parents=True, exist_ok=False)
    if (args.case == "restore-motion") != (args.restore_original is not None):
        raise RuntimeError("Original-setting input belongs only to the cleanup case")
    probe = args.case in ("interruption", "reduced-motion", "restore-motion")
    package = "com.chainapsis.seal.motionprobe" if probe else "com.chainapsis.seal.e2e"
    build = ROOT / "artifacts/native-design-builds" / ("probe" if probe else "app")
    result = output / "NativeDesign.xcresult"
    before = {key: run(["xcrun", "simctl", "ui", args.simulator, key]) for key in ("appearance", "content_size")}
    receipt = {"schema": "haze.native-design-execution.v1", "status": "running", "head": head,
               "case": args.case, "simulator": args.simulator, "sourceHashes": source,
               "before": before, "capturePolicy": policy(args.case), "syntheticOnly": True,
               "normalSpeedReviewed": False, "visualAcceptance": "pending"}
    def save():
        (output / "receipt.json").write_text(json.dumps(receipt, indent=2, sort_keys=True) + "\n")
    def unchanged():
        if source_identity() != source or run(["git", "rev-parse", "HEAD"]) != head:
            raise RuntimeError("Source changed during native execution")
    runner_identifier = None
    def motion_journal():
        if not probe or runner_identifier is None:
            return None
        found = subprocess.run(["xcrun", "simctl", "get_app_container", args.simulator, runner_identifier, "data"],
                               capture_output=True, text=True, timeout=30)
        if found.returncode:
            return None
        path = Path(found.stdout.strip()) / "Documents/haze-motion-os-journal.json"
        if not path.exists():
            return None
        if path.is_symlink() or not 0 < path.stat().st_size < 4096:
            raise RuntimeError("Unsafe OS restoration journal")
        value = json.loads(path.read_text())
        if value.get("schema") != "haze.system-motion-journal.v1" or type(value.get("original")) is not bool or value.get("phase") not in ("pending", "restored"):
            raise RuntimeError("Invalid OS restoration journal")
        return value
    def recover_motion(value, label):
        (output / (label + "-journal.json")).write_text(json.dumps(value, indent=2) + "\n")
        subprocess.run([sys.executable, __file__, "--case", "restore-motion", "--simulator", args.simulator,
                        "--restore-original", "on" if value["original"] else "off",
                        "--output", str(output / label)], cwd=ROOT, check=True, timeout=900)
        after = motion_journal()
        if after is None or after["phase"] != "restored" or after["original"] != value["original"]:
            raise RuntimeError("External OS cleanup was not observed")
    save()
    try:
        for key, requested in (("appearance", args.appearance), ("content_size", args.content_size)):
            run(["xcrun", "simctl", "ui", args.simulator, key, requested])
            observed = run(["xcrun", "simctl", "ui", args.simulator, key])
            if observed != requested:
                raise RuntimeError("Actual Simulator UI readback differs from requested settings")
        receipt["during"] = {key: run(["xcrun", "simctl", "ui", args.simulator, key]) for key in before}
        command = ["xcodebuild", "-workspace", "app/ios/Runner.xcworkspace", "-scheme", "RunnerAppE2E",
                   "-configuration", "Debug", "-sdk", "iphonesimulator", "-destination", f"platform=iOS Simulator,id={args.simulator}",
                   "-derivedDataPath", str(build), "CODE_SIGNING_ALLOWED=NO", f"SEAL_APP_BUNDLE_IDENTIFIER={package}",
                   "SEAL_APP_TEST_CONDITIONS=" + ("" if probe else "SEAL_APP_E2E"), "-parallel-testing-enabled", "NO"]
        if probe:
            define = base64.b64encode(f"SEAL_CAPTURE_SOURCE_REVISION={head}".encode()).decode()
            command += ["FLUTTER_TARGET=lib/probes/motion_probe.dart", f"DART_DEFINES={define}"]
        with (output / "build.log").open("w") as log:
            subprocess.run(command + ["build-for-testing"], cwd=ROOT, stdout=log,
                           stderr=subprocess.STDOUT, check=True, timeout=600)
        unchanged()
        runner = build / "Build/Products/Debug-iphonesimulator/RunnerAppUITests-Runner.app"
        runner_identifier = plistlib.loads((runner / "Info.plist").read_bytes())["CFBundleIdentifier"]
        pending = motion_journal()
        if pending is not None and pending["phase"] == "pending" and args.case != "restore-motion":
            recover_motion(pending, "prior-os-cleanup")
        originals = [p for p in (build / "Build/Products").glob("RunnerAppE2E_*.xctestrun") if "-design-" not in p.name]
        if len(originals) != 1:
            raise RuntimeError("Expected exactly one original test manifest")
        original = originals[0]
        injected = original.with_name(original.stem + "-design-" + output.name + ".xctestrun")
        effective = inject_manifest(original, injected, args.case, head, output.name, args.restore_original)
        (output / "effective-capture-policy.json").write_text(json.dumps({k: effective[k] for k in policy(args.case)}, indent=2) + "\n")
        manifests = {str(p): sha(p) for p in (original, injected)}
        app = build / "Build/Products/Debug-iphonesimulator/Runner.app"
        if plistlib.loads((app / "Info.plist").read_bytes()).get("CFBundleIdentifier") != package:
            raise RuntimeError("Built app is outside the selected isolated bundle")
        app_hashes, runner_hashes = tree(app), tree(runner)
        if not app_hashes or not runner_hashes or (probe and any("seal-app-e2e" in name for name in app_hashes)):
            raise RuntimeError("Missing artifacts or unexpected app fixtures in inert probe")
        installed = subprocess.run(["xcrun", "simctl", "get_app_container", args.simulator, package, "app"], capture_output=True, timeout=30)
        if installed.returncode == 0:
            run(["xcrun", "simctl", "uninstall", args.simulator, package])
        run(["xcrun", "simctl", "install", args.simulator, app])
        installed_path = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, package, "app"]))
        if tree(installed_path) != app_hashes:
            raise RuntimeError("Installed app differs from the selected build")
        require_policy(plistlib.loads(injected.read_bytes())["RunnerAppUITests"], args.case)
        env = dict(os.environ)
        for key in (*SCRUB, "SEAL_EXPECTED_SOURCE_REVISION"):
            env.pop(key, None)
        with (output / "test.log").open("w") as log:
            subprocess.run(["xcodebuild", "test-without-building", "-xctestrun", str(injected),
                            "-destination", f"platform=iOS Simulator,id={args.simulator}", "-parallel-testing-enabled", "NO",
                            "-only-testing:RunnerAppUITests/" + CASES[args.case].removesuffix("()"),
                            "-collect-test-diagnostics", "never", "-resultBundlePath", str(result)],
                           cwd=ROOT, env=env, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=900)
        summary = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result]))
        tests = json.loads(run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", result]))
        verify_result(summary, tests, args.simulator, args.case)
        for name, value in (("summary.json", summary), ("tests.json", tests)):
            (output / name).write_text(json.dumps(value, indent=2) + "\n")
        exported = output / "attachments"
        run(["xcrun", "xcresulttool", "export", "attachments", "--path", result,
             "--test-id", CASES[args.case], "--output-path", exported], timeout=180)
        groups = json.loads((exported / "manifest.json").read_text())
        if len(groups) != 1 or groups[0].get("testIdentifier") != CASES[args.case]:
            raise RuntimeError("Attachment export belongs to another test")
        attachments = groups[0].get("attachments", [])
        files = {}
        for row in attachments:
            name = row["exportedFileName"]
            if Path(name).name != name or row.get("deviceId") != args.simulator or row.get("isAssociatedWithFailure") is not False:
                raise RuntimeError("Attachment metadata is unsafe or not owned by this passing case")
            path = exported / name
            if path.is_symlink() or not 0 < path.stat().st_size <= 1024 * 1024 * 1024:
                raise RuntimeError("Attachment is missing, unbounded or a symlink")
            files[name] = sha(path)
        videos = [row for row in attachments if Path(row["exportedFileName"]).suffix.lower() in (".mp4", ".mov")]
        if (args.case == "persisted-entry" and not videos) or (args.case != "persisted-entry" and videos):
            raise RuntimeError("Actual video attachments contradict the selected capture policy")
        def json_attachment(name):
            pattern = re.compile(re.escape(Path(name).stem) + r"_0_[0-9A-Fa-f-]{36}" + re.escape(Path(name).suffix))
            rows = [row for row in attachments if pattern.fullmatch(row["suggestedHumanReadableName"])]
            if len(rows) != 1:
                raise RuntimeError("Missing or duplicated selected JSON attachment")
            return json.loads((exported / rows[0]["exportedFileName"]).read_text())
        if args.case == "restore-motion":
            observed = json_attachment("motion-os-restored.json")
            if observed.get("sourceRevision") != head or type(observed.get("nativeAfter")) is not bool or observed["nativeAfter"] != (args.restore_original == "on"):
                raise RuntimeError("Cleanup lacks the actual native OS readback")
        elif probe:
            require_os_observation(json_attachment("motion-os-configured.json"), json_attachment("motion-os-restored.json"), args.case, head)
        else:
            name = "haze-public-persisted-entry.json" if args.case == "persisted-entry" else "haze-public-recovery-design.json"
            observed = json_attachment(name)
            if observed.get("sourceRevision") != head or observed.get("syntheticOnly") is not True or observed.get("nativeGenerationInvoked") is not False:
                raise RuntimeError("App observation is not the source-bound public fixture")
        unchanged()
        installed_path = Path(run(["xcrun", "simctl", "get_app_container", args.simulator, package, "app"]))
        if tree(app) != app_hashes or tree(installed_path) != app_hashes or tree(runner) != runner_hashes or any(sha(Path(p)) != digest for p, digest in manifests.items()):
            raise RuntimeError("App, runner or manifest identity changed during execution")
        receipt.update(status="pass", appHashes=app_hashes, runnerHashes=runner_hashes,
                       manifestHashes=manifests, resultHashes=tree(result), attachmentHashes=files,
                       actualVideoCount=len(videos), xcresult=str(result.relative_to(ROOT)))
    except Exception as error:
        receipt.update(status="fail", error=f"{type(error).__name__}: {error}")
        raise
    finally:
        restore_errors = []
        try:
            pending = motion_journal()
            if pending is not None and pending["phase"] == "pending" and args.case != "restore-motion":
                recover_motion(pending, "failed-test-os-cleanup")
        except Exception as error:
            restore_errors.append(f"reduce_motion: {type(error).__name__}")
        for key, raw in before.items():
            try:
                run(["xcrun", "simctl", "ui", args.simulator, key, raw])
                if run(["xcrun", "simctl", "ui", args.simulator, key]) != raw:
                    raise RuntimeError("Restored UI readback differs from the original")
            except Exception as error:
                restore_errors.append(f"{key}: {type(error).__name__}")
        receipt["uiRestorationErrors"] = restore_errors
        if restore_errors:
            receipt["status"] = "fail"
        save()
    if receipt["status"] != "pass":
        raise RuntimeError("Native observation did not finish with its original environment restored")
    print(f"PASS: {args.case}, exact native execution and collection; visual acceptance pending")


if __name__ == "__main__":
    main()
