#!/usr/bin/env python3
"""Collect public native catalog images from this round's disposable emulator."""
import argparse
import hashlib
import io
import json
from pathlib import Path
import re
import subprocess
import tarfile


PROFILES = ("light", "dark", "dense-light", "dense-dark")
APPEARANCES = ("system", "light", "dark")


def capture_schedule(profiles=None, appearances=None, catalog_only=False):
    """Plan existing collector invocations; no device, build or app side effects."""
    profiles = profiles or PROFILES
    if len(set(profiles)) != len(profiles) or any(profile not in PROFILES for profile in profiles):
        raise ValueError("Unknown profile")
    if appearances and (not catalog_only or len(set(appearances)) != len(appearances) or
                        any(theme not in APPEARANCES for theme in appearances)):
        raise ValueError("Appearance captures use only the existing catalog lane")
    return [(profile, appearance, lane, folder)
            for profile in profiles for appearance in (appearances or [None])
            for lane, folder in [("polish-catalog", "polish-catalog"), ("polish-credential", "polish-credentials")]
            if not catalog_only or lane == "polish-catalog"]


def verify_source_packet(root, packet_path):
    packet = json.loads(packet_path.read_text())
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip()
    tree = subprocess.check_output(["git", "rev-parse", "HEAD^{tree}"], cwd=root, text=True).strip()
    assert packet["head"] == head and packet["tree"] == tree
    assert not subprocess.check_output(["git", "status", "--porcelain"], cwd=root)
    tracked = subprocess.check_output(["git", "ls-files", "-z"], cwd=root).decode().strip("\0").split("\0")
    assert set(tracked) == set(packet["files"])
    assert all(hashlib.sha256((root / name).read_bytes()).hexdigest() == expected
               for name, expected in packet["files"].items())
    return {"head": head, "tree": tree, "count": len(tracked),
            "packetSha256": hashlib.sha256(packet_path.read_bytes()).hexdigest()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serial", required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--profile", action="append", choices=["light", "dark", "dense-light", "dense-dark"])
    parser.add_argument("--attempt", required=True)
    parser.add_argument("--catalog-only", action="store_true", help="reuse already collected credential observations")
    parser.add_argument("--appearance", action="append", choices=APPEARANCES,
                        help="existing catalog only; excludes every recovery-word bitmap")
    parser.add_argument("--source-packet", type=Path,
                        help="Root's exact clean combined source packet; required for appearance captures")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    output = args.output.resolve()
    schedule = capture_schedule(args.profile, args.appearance, args.catalog_only)
    source = None
    if args.appearance:
        assert args.source_packet is not None
        source = verify_source_packet(root, args.source_packet)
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
    if source is not None:
        apks = [root / "app/build/app/outputs/apk/e2e/app-e2e.apk",
                root / "app/build/app/outputs/apk/androidTest/e2e/app-e2e-androidTest.apk"]
        (output / "work" / f"android-appearance-source-{args.attempt}.json").write_text(json.dumps({
            "source": source, "apks": {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in apks},
            "freshBuildEvidenceRequiredSeparately": True,
        }, indent=2) + "\n")
    for profile, appearance, lane, folder in schedule:
        dense = profile.startswith("dense")
        run(["shell", "wm", "size", "960x1704" if dense else "1125x2436"])
        run(["shell", "wm", "density", "480"])
        run(["shell", "settings", "put", "system", "font_scale", "2.0" if dense else "1.0"])
        run(["shell", "cmd", "uimode", "night", "yes" if profile.endswith("dark") else "no"])
        run(["shell", "pm", "clear", "com.keplr.vizor.vault.e2e"])
        parameters = ["-e", "polishAppearance", appearance] if appearance is not None else []
        text = run(["shell", "am", "instrument", "-r", "-w", "-e", "lane", lane,
                    "-e", "polishProfile", profile, *parameters,
                    "com.keplr.vizor.vault.e2e.test/com.keplr.vizor.vault.RecoveryInstrumentation"], text=True)
        label = f"{appearance}-{profile}" if appearance else profile
        log = output / "work" / f"android-{lane}-{label}-{args.attempt}.log"
        log.write_text(text)
        assert "INSTRUMENTATION_CODE: -1" in text, f"Inspect {log}"
        packet = run(["exec-out", "run-as", "com.keplr.vizor.vault.e2e", "tar", "-cf", "-", f"files/{folder}"])
        (output / "work" / f"android-{lane}-{label}-{args.attempt}.tar").write_bytes(packet)
        with tarfile.open(fileobj=io.BytesIO(packet)) as archive:
            for member in archive.getmembers():
                if not member.isfile():
                    continue
                name = Path(member.name).name
                assert re.fullmatch(r"polish-android-[a-z0-9-]+\.png|metrics-[a-z0-9-]+\.json", name)
                if name.endswith(".json"):
                    name = f"{folder}-{name}"
                (output / "android" / name).write_bytes(archive.extractfile(member).read())
        if source is not None:
            assert verify_source_packet(root, args.source_packet) == source
        print(f"Captured {lane} {appearance or 'baseline'} {profile}", flush=True)


if __name__ == "__main__":
    main()
