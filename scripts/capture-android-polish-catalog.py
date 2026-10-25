#!/usr/bin/env python3
"""Collect public native catalog images from this round's disposable emulator."""
import argparse
import io
import json
from pathlib import Path
import re
import subprocess
import tarfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serial", required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--profile", action="append", choices=["light", "dark", "dense-light", "dense-dark"])
    parser.add_argument("--attempt", required=True)
    parser.add_argument("--catalog-only", action="store_true", help="reuse already collected credential observations")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    output = args.output.resolve()
    owner = json.loads((output / "work/owned-runtimes.json").read_text())["android"]
    assert owner["created_by_owner"] and owner["serial"] == args.serial
    assert re.fullmatch(r"emulator-[0-9]+", args.serial)
    adb = Path.home() / "Library/Android/sdk/platform-tools/adb"
    prefix = [str(adb), "-s", args.serial]

    def run(command, **kwargs):
        return subprocess.check_output(prefix + command, timeout=120, **kwargs)

    assert run(["shell", "getprop", "ro.kernel.qemu"], text=True).strip() == "1"
    assert run(["emu", "avd", "name"], text=True).splitlines()[0] == owner["avd"]
    assert run(["shell", "settings", "get", "global", "airplane_mode_on"], text=True).strip() == "1"
    for apk in [root / "app/build/app/outputs/apk/e2e/app-e2e.apk",
                root / "app/build/app/outputs/apk/androidTest/e2e/app-e2e-androidTest.apk"]:
        run(["install", "-r", str(apk)])
    for profile in args.profile or ["light", "dark", "dense-light", "dense-dark"]:
        dense = profile.startswith("dense")
        run(["shell", "wm", "size", "960x1704" if dense else "1125x2436"])
        run(["shell", "wm", "density", "480"])
        run(["shell", "settings", "put", "system", "font_scale", "2.0" if dense else "1.0"])
        run(["shell", "cmd", "uimode", "night", "yes" if profile.endswith("dark") else "no"])
        for lane, folder in [("polish-catalog", "polish-catalog"), ("polish-credential", "polish-credentials")]:
            if args.catalog_only and lane == "polish-credential":
                continue
            run(["shell", "pm", "clear", "com.chainapsis.seal.e2e"])
            text = run(["shell", "am", "instrument", "-r", "-w", "-e", "lane", lane,
                        "-e", "polishProfile", profile,
                        "com.chainapsis.seal.e2e.test/com.chainapsis.seal.RecoveryInstrumentation"], text=True)
            log = output / "work" / f"android-{lane}-{profile}-{args.attempt}.log"
            log.write_text(text)
            assert "INSTRUMENTATION_CODE: -1" in text, f"Inspect {log}"
            packet = run(["exec-out", "run-as", "com.chainapsis.seal.e2e", "tar", "-cf", "-", f"files/{folder}"])
            (output / "work" / f"android-{lane}-{profile}-{args.attempt}.tar").write_bytes(packet)
            with tarfile.open(fileobj=io.BytesIO(packet)) as archive:
                for member in archive.getmembers():
                    if not member.isfile():
                        continue
                    name = Path(member.name).name
                    assert re.fullmatch(r"polish-android-[a-z0-9-]+\.png|metrics-[a-z0-9-]+\.json", name)
                    if name.endswith(".json"):
                        name = f"{folder}-{name}"
                    (output / "android" / name).write_bytes(archive.extractfile(member).read())
            print(f"Captured {lane} {profile}", flush=True)


if __name__ == "__main__":
    main()
