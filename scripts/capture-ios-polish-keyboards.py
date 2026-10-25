#!/usr/bin/env python3
"""Capture only allowlisted public-fixture checkpoints on an owned Simulator.

Use RunnerTests products built with the test-only Swift condition
VAULT_NATIVE_POLISH_CAPTURE. The normal test build excludes these checkpoints.
"""
import argparse
import json
from pathlib import Path
import plistlib
import subprocess
import time
import uuid


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True)
    parser.add_argument("--products", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--attempt", default="1")
    parser.add_argument("--masked-only", action="store_true")
    args = parser.parse_args()
    inventory = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "--json"], text=True))
    assert any(d["udid"] == args.device and d["state"] == "Booted"
               for devices in inventory["devices"].values() for d in devices)
    products = args.products.resolve()
    output = args.output.resolve()
    source = next(products.glob("Runner_*.xctestrun"))
    manifest = plistlib.loads(source.read_bytes())
    target = manifest["RunnerTests"]
    run = uuid.uuid4().hex
    for key in ["EnvironmentVariables", "TestingEnvironmentVariables"]:
        target.setdefault(key, {})["VAULT_POLISH_CAPTURE_RUN"] = run
    target["OnlyTestIdentifiers"] = (["VaultTests/testPolishRoundTwoMaskedPassphraseKeyboard"] if args.masked_only else
        ["RecoveryTests/testPolishRoundOneRecoveryKeyboardAndCover", "VaultTests/testPolishRoundOneEmptyPassphraseKeyboard"])
    target["SystemAttachmentLifetime"] = "keepNever"
    target["UserAttachmentLifetime"] = "keepNever"
    selected = products / "PolishKeyboards.xctestrun"
    selected.write_bytes(plistlib.dumps(manifest))
    allowed = {f"{state}-{theme}" for state in (["passphrase-masked"] if args.masked_only else ["restore-entry", "restore-invalid", "passphrase-entry", "privacy-cover"])
               for theme in ["light", "dark"]}
    container = Path(subprocess.check_output(["xcrun", "simctl", "get_app_container", args.device,
                                            "com.chainapsis.seal", "data"], text=True).strip())
    checkpoints = container / "Documents/native-polish-keyboard"
    checkpoints.mkdir(parents=True, exist_ok=True)
    command = ["xcodebuild", "-xctestrun", str(selected), "-destination", f"platform=iOS Simulator,id={args.device}",
               "-jobs", "2", "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never",
               "-resultBundlePath", str(output / f"work/ios-keyboards-{args.attempt}.xcresult"), "test-without-building"]
    (output / "work/ios-keyboards-command.json").write_text(json.dumps(command, indent=2) + "\n")
    captured = set()
    with (output / f"work/ios-keyboards-{args.attempt}.log").open("x") as log:
        process = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT)
        started = time.monotonic()
        while process.poll() is None:
            if time.monotonic() - started > 300:
                process.terminate()
                raise RuntimeError("Owned capture runner exceeded its budget")
            current = subprocess.run(["xcrun", "simctl", "get_app_container", args.device,
                                      "com.chainapsis.seal", "data"], capture_output=True, text=True)
            if current.returncode == 0:
                checkpoints = Path(current.stdout.strip()) / "Documents/native-polish-keyboard"
            packet = checkpoints / "checkpoint.json"
            if packet.exists():
                checkpoint = json.loads(packet.read_text())
                if checkpoint.get("run") != run:
                    time.sleep(0.1)
                    continue
                name = checkpoint["name"]
                assert name in allowed
                if name not in captured:
                    subprocess.run(["xcrun", "simctl", "ui", args.device, "appearance", name.rsplit("-", 1)[-1]], check=True)
                    time.sleep(0.8)
                    suffix = "" if name.startswith("privacy-cover") else "-keyboard"
                    destination = output / "ios" / f"polish-ios-{name}{suffix}.png"
                    subprocess.run(["xcrun", "simctl", "io", args.device, "screenshot", "--type=png", str(destination)],
                                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                    captured.add(name)
                    (checkpoints / f"{name}-{run}.ack").write_text("captured")
            time.sleep(0.1)
        assert process.returncode == 0, "Inspect the retained capture result"
    assert captured == allowed, sorted(allowed - captured)
    print(f"Captured {len(captured)} allowlisted native keyboard/cover checkpoints")


if __name__ == "__main__":
    main()
