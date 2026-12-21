#!/usr/bin/env python3
"""Run the signed-off UI gates against already booted, explicitly owned test devices."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import re
import runpy
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts"
LOCKS = runpy.run_path(str(SCRIPTS / "device_lock.py"))
CAMERA = runpy.run_path(str(SCRIPTS / "camera-ui-android.py"))


def suites(tier):
    return ["settings-ui", "verify-credential-e2e"] + (
        ["verify-core-flows-e2e", "verify-lifecycle-e2e"] if tier == "nightly" else [])


def signing_config(output, resources, android):
    cases = json.loads((SCRIPTS / "signing-ui-cases.json").read_text())["cases"]
    rows = []
    ios_index = 0
    for case in cases:
        if case["platform"] == "ios":
            device = list(resources)[ios_index % len(resources)]
            ios_index += 1
            args = ["--destination", "platform=iOS Simulator,id=" + device,
                    *resources[device], "--derived-data", str(output / "DerivedData")]
        else:
            args = [*next(iter(resources.values())), *android]
        rows.append(dict(id=case["id"], adapterOutput=str(output / case["id"]), arguments=args))
    return dict(schema="vizor.signing-ui-run-config.v1", cases=rows)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tier", choices=["pr", "nightly"], required=True)
    parser.add_argument("--ios-sim-a", required=True)
    parser.add_argument("--ios-sim-b")
    parser.add_argument("--android-serial", required=True)
    parser.add_argument("--android-avd", required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    start = time.monotonic()
    match = re.fullmatch(r"emulator-([0-9]+)", args.android_serial)
    if not match or args.ios_sim_a == args.ios_sim_b:
        parser.error("Use one emulator and distinct Simulator IDs")
    devices = json.loads(subprocess.check_output(
        ["xcrun", "simctl", "list", "devices", "available", "--json"]))["devices"]
    output = args.output.absolute()
    output.mkdir(parents=True, mode=0o700)
    resources = {}
    for device in filter(None, (args.ios_sim_a, args.ios_sim_b)):
        sim, = [d for group in devices.values() for d in group
                if d["udid"] == device and d["state"] == "Booted"]
        manifest = output / (device + ".json")
        manifest.write_text(json.dumps(dict(owner=sim["name"], ios_simulator=dict(id=device, name=sim["name"]),
            android_emulator=dict(port=int(match[1]), name=args.android_avd))))
        resources[device] = ["--resource-manifest", str(manifest), "--resource-owner", sim["name"]]
    android = ["--serial", args.android_serial, "--avd", args.android_avd]
    config = output / "config.json"
    config.write_text(json.dumps(signing_config(output, resources, android)))
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()

    def execute(script, name, options):
        with (output / (name + ".log")).open("xb") as log:
            subprocess.run([sys.executable, str(SCRIPTS / (script + ".py")), *options,
                            "--output", str(output / name)], cwd=ROOT, stdout=log,
                           stderr=subprocess.STDOUT, check=True)
        if subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip() != head:
            raise RuntimeError("Source changed")
        print("PASS", name, flush=True)

    execute("verify-signing-ui-gate", "signing", ["run-all", "--parallel", "--config", str(config)])
    builds = output / "signing/builds"
    # Camera adapters always acquire and release their own legacy and device locks.
    apks = ["--app-apk", str(CAMERA["APK_APP"]), "--test-apk", str(CAMERA["APK_TEST"])]
    runner, = (builds / "RunnerTests/DerivedData/Build/Products").glob("Runner_*.xctestrun")
    dest = ["--destination", "platform=iOS Simulator,id=" + args.ios_sim_a]
    execute("camera-ui-android", "camera-android", [*android[:2], *apks])
    execute("camera-ui-ios", "camera-ios", [*dest, "--prebuilt", str(runner)])

    def lane(device):
        ios = device in resources
        platform = "ios" if ios else "android"
        options = (["--destination", "platform=iOS Simulator,id=" + device,
                    "--prebuilt", str(output / "DerivedData")] if ios else [*android, *apks])
        for index, suite in enumerate(suites(args.tier)):
            if ios and list(resources)[index % len(resources)] != device:
                continue
            script = suite + "-" + platform if suite == "settings-ui" else suite
            execute(script, suite + "-" + platform, ["--platform", platform, *options])
        if args.tier != "nightly" or ios and device != args.ios_sim_a:
            return
        flags = [*resources[args.ios_sim_a], "--prebuilt", str(builds / platform)]
        flags.extend([*dest, "--derived-data", str(output / "DerivedData")] if ios else android)
        # The Android last-wallet gate creates, completes the quiz and cold-opens a second creation.
        script = f"verify-{platform}-last-wallet-removal"
        execute(script, script, flags)
        if ios:
            execute(script, "created-quiz-ios", [*flags, "--created-quiz"])

    with LOCKS["parallel_bridge"](head[:9]), ThreadPoolExecutor(max_workers=3) as pool:
        list(pool.map(lane, [*resources, args.android_serial]))
    (output / "summary.json").write_text(json.dumps(dict(
        head=head, tier=args.tier, elapsedSeconds=time.monotonic() - start, passed=True)) + "\n")


if __name__ == "__main__":
    main()
