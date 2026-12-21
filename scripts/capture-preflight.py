#!/usr/bin/env python3
"""Fail before capture on an unsuitable, explicitly owned Simulator or AVD.

Run this at the start of future gallery drivers, after installing their public
E2E app. Always supply an explicit device, owner manifest and appearance. iOS
may install --app first; app/data containers are resolved again after every
installation, never recovered from an earlier receipt. Call ios_app_container
again when exporting results after a driver reinstalls the app.

The iOS keyboard check installs a uniquely named, temporary native probe with
one empty public text field. It records real keyboard-show notification/frame
geometry, never input values or screenshots. It does not test Vault authorization
or replace native build/signing gates. No device unlock or credential input is
performed. Fix the reported environment failure before starting a new run.
"""
from __future__ import annotations

import argparse
import hashlib
import shutil
import tempfile
import json
import math
import platform
from pathlib import Path
import plistlib
import re
import secrets
import subprocess
import sys
import time

SCRIPT = Path(__file__).resolve().parent
PACKAGE = "com.keplr.vizor.vault.e2e"
IOS_MINIMUM_VERSION = "15.0"


class PreflightError(RuntimeError):
    pass


def command(arguments, *, timeout=60):
    result = subprocess.run([str(a) for a in arguments], capture_output=True,
                            text=True, timeout=timeout, check=False)
    if result.returncode:
        # Do not echo tool diagnostics or arbitrary application data.
        operation = " ".join(str(a) for a in arguments[:3])
        raise PreflightError(f"{operation} exited {result.returncode}")
    return result.stdout.strip()


def validate_target(kind, device):
    if kind == "ios":
        if (device.upper().startswith(("26E79999", "3F1414EB"))
                or not re.fullmatch(r"[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}", device)):
            raise PreflightError("refused iOS target: use a fresh, explicitly owned Simulator UUID")
    elif kind == "android":
        if device == "emulator-5694" or not re.fullmatch(r"emulator-[0-9]+", device):
            raise PreflightError("refused Android target: physical and protected devices are forbidden")
    else:
        raise PreflightError("unsupported platform")


def owned_device(kind, device, resources, owner):
    validate_target(kind, device)  # Before any device command, including inventory checks.
    raw = Path(resources).read_bytes()
    if len(raw) > 64 * 1024:
        raise PreflightError("resource manifest exceeds 64 KiB")
    value = json.loads(raw)
    if not owner or not isinstance(value, dict) or value.get("owner") != owner:
        raise PreflightError("resource manifest belongs to another owner")
    target = value.get("ios_simulator" if kind == "ios" else "android_emulator")
    if not isinstance(target, dict) or not isinstance(target.get("name"), str) or not target["name"]:
        raise PreflightError("resource manifest omits the owned device name")
    identity = target.get("id") if kind == "ios" else f"emulator-{target.get('port')}"
    if identity != device:
        raise PreflightError("device does not match the explicit resource manifest")
    return target


def ios_app_container(device, bundle_id=PACKAGE, container="data"):
    validate_target("ios", device)
    if bundle_id != PACKAGE or container not in {"app", "data"}:
        raise PreflightError("only the isolated public E2E application may be inspected")
    # Deliberately queried on every call: reinstalling can change this path.
    try:
        path = Path(command(["xcrun", "simctl", "get_app_container", device, bundle_id, container]))
    except PreflightError as error:
        raise PreflightError(f"installed public E2E {container} container unavailable; install the E2E app before capture") from error
    if not path.is_absolute() or not path.is_dir():
        raise PreflightError("installed E2E app container is unavailable")
    return path


def validate_keyboard(value, nonce):
    if (not isinstance(value, dict) or value.get("nonce") != nonce
            or value.get("inputValuesCaptured") is not False
            or value.get("firstResponder") is not True
            or type(value.get("keyboardDidShowCount")) is not int
            or value["keyboardDidShowCount"] < 1):
        raise PreflightError("empty-field probe did not observe a real software keyboard show")
    frame = value.get("keyboardFrameInWindow")
    safe_area = value.get("safeAreaBottom")
    if (not isinstance(frame, list) or len(frame) != 4
            or any(type(v) not in (int, float) or not math.isfinite(v) for v in frame)
            or type(safe_area) not in (int, float) or not math.isfinite(safe_area) or safe_area < 0
            # Match VaultTests' existing software-keyboard floor, excluding
            # a safe-area/accessory-only strip without accepting first responder alone.
            or frame[2] <= 0 or frame[3] <= safe_area + 100
            or value.get("localKeyboard") is not True):
        raise PreflightError("software keyboard frame is absent or no larger than the safe area plus 100pt")
    return value


def keyboard_probe(device, output):
    nonce = secrets.token_hex(16)
    bundle_id = "com.keplr.vizor.vault.capturepreflight.p" + nonce
    bundle = output / "KeyboardProbe.app"
    bundle.mkdir()
    sdk = command(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"])
    architecture = platform.machine()
    if architecture not in {"arm64", "x86_64"}:
        raise PreflightError("unsupported Simulator host architecture")
    source = SCRIPT / "capture-keyboard-probe.swift"
    target = f"{architecture}-apple-ios{IOS_MINIMUM_VERSION}-simulator"
    sdk_build = command(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-build-version"])
    key = hashlib.sha256(source.read_bytes() + repr((sdk, sdk_build, target)).encode()).hexdigest()
    cache = SCRIPT.parent / "artifacts/capture-preflight-cache" / key
    cache.mkdir(parents=True, exist_ok=True)
    binary = cache / "KeyboardProbe"
    if not binary.is_file():
        with tempfile.TemporaryDirectory(dir=cache) as temporary:
            compiled = Path(temporary) / "KeyboardProbe"
            command(["xcrun", "swiftc", "-parse-as-library", "-sdk", sdk,
                     "-target", target, source, "-o", compiled], timeout=180)
            compiled.replace(binary)
    shutil.copy2(binary, bundle / "KeyboardProbe")
    info = {"CFBundleIdentifier": bundle_id, "CFBundleExecutable": "KeyboardProbe",
            "CFBundleName": "Capture keyboard probe", "CFBundlePackageType": "APPL",
            "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0",
            "MinimumOSVersion": IOS_MINIMUM_VERSION, "UIDeviceFamily": [1, 2],
            "UIApplicationSceneManifest": {
                "UIApplicationSupportsMultipleScenes": False,
                "UISceneConfigurations": {"UIWindowSceneSessionRoleApplication": [{
                    "UISceneConfigurationName": "Capture keyboard probe",
                    "UISceneClassName": "UIWindowScene",
                }]},
            },
            "UILaunchScreen": {}}
    (bundle / "Info.plist").write_bytes(plistlib.dumps(info))
    command(["codesign", "--force", "--sign", "-", bundle])
    installed = False
    try:
        command(["xcrun", "simctl", "install", device, bundle], timeout=120)
        installed = True
        # This probe's container also belongs to this installation only.
        container = Path(command(["xcrun", "simctl", "get_app_container", device, bundle_id, "data"]))
        result = container / "Documents/capture-preflight.json"
        command(["xcrun", "simctl", "launch", device, bundle_id, nonce], timeout=120)
        deadline = time.monotonic() + 15
        while not result.exists():
            if time.monotonic() >= deadline:
                raise PreflightError("empty-field keyboard probe produced no result within 15 seconds")
            time.sleep(.1)
        value = json.loads(result.read_bytes())
        (output / "keyboard-observation.json").write_text(json.dumps(value, indent=2) + "\n")
        return validate_keyboard(value, nonce)
    finally:
        if installed:
            # Unique bundle ID: never uninstall or terminate the capture app.
            command(["xcrun", "simctl", "uninstall", device, bundle_id], timeout=120)


def ios_checks(device, appearance, resources, owner, output, app=None, *, skip_app_container=False):
    target = owned_device("ios", device, resources, owner)
    inventory = json.loads(command(["xcrun", "simctl", "list", "devices", "available", "--json"]))
    matches = [item for group in inventory["devices"].values() for item in group
               if item.get("udid") == device]
    if len(matches) != 1 or matches[0].get("name") != target["name"] or matches[0].get("state") != "Booted":
        raise PreflightError("owned Simulator name or boot state does not match")
    command(["xcrun", "simctl", "ui", device, "appearance", appearance])
    if command(["xcrun", "simctl", "ui", device, "appearance"]) != appearance:
        raise PreflightError("iOS appearance readback does not match the requested style")
    if app is not None:
        app = Path(app)
        info = plistlib.loads((app / "Info.plist").read_bytes())
        if info.get("CFBundleIdentifier") != PACKAGE:
            raise PreflightError("app is not the isolated public E2E bundle")
        command(["xcrun", "simctl", "install", device, app], timeout=180)
    containers = {} if skip_app_container else {kind: str(ios_app_container(device, container=kind)) for kind in ("app", "data")}
    return {"appearance": appearance, "containersAfterInstall": containers,
            "keyboard": keyboard_probe(device, output)}


def android_checks(device, appearance, resources, owner, output, adb):
    target = owned_device("android", device, resources, owner)
    base = [str(adb), "-s", device]
    names = command(base + ["emu", "avd", "name"]).splitlines()
    if not names or names[0] != target["name"]:
        raise PreflightError("AVD name does not match the explicit owner")
    if command(base + ["shell", "getprop", "ro.kernel.qemu"]) != "1":
        raise PreflightError("target is not an emulator")
    if command(base + ["shell", "getprop", "sys.boot_completed"]) != "1":
        raise PreflightError("Android boot is incomplete")
    user = command(base + ["shell", "am", "get-current-user"])
    if not re.fullmatch(r"[0-9]+", user):
        raise PreflightError("current Android user is unavailable")
    users = command(base + ["shell", "dumpsys", "activity", "users"])
    policy = command(base + ["shell", "dumpsys", "window", "policy"])
    if (not re.search(rf"User #{user}: state=RUNNING_UNLOCKED\b", users)
            or "mIsShowing=false" not in policy or "mInputRestricted=false" not in policy):
        raise PreflightError("Android OS is locked; unlock the owned AVD before capture (no credential input performed)")
    power = command(base + ["shell", "dumpsys", "power"])
    display = command(base + ["shell", "dumpsys", "display"])
    controllers = re.split(r"(?m)^\s*Display Power Controller:\s*$", display)[1:]
    primary = [section for section in controllers
               if re.search(r"(?m)^\s*mDisplayId=0\s*$", section)]
    if (not re.search(r"(?m)^\s*mWakefulness=Awake\s*$", power) or len(primary) != 1
            or not re.search(r"(?m)^\s*mScreenState=ON\s*$", primary[0])):
        raise PreflightError("Android screen is not awake and on")
    mode = "yes" if appearance == "dark" else "no"
    command(base + ["shell", "cmd", "uimode", "night", mode])
    if command(base + ["shell", "cmd", "uimode", "night"]) != f"Night mode: {mode}":
        raise PreflightError("Android appearance readback does not match the requested style")
    return {"appearance": appearance, "currentUserUnlocked": True,
            "keyguardShowing": False, "screenOn": True}


def preflight(kind, *, device, appearance, resources, owner, output, app=None, adb="adb", skip_app_container=False):
    if kind not in {"ios", "android"}:
        raise PreflightError("unsupported platform")
    if appearance not in {"light", "dark"}:
        raise PreflightError("appearance must be explicitly light or dark")
    output = Path(output)
    output.mkdir(parents=True, exist_ok=False)
    receipt = {"schema": "vault.capture-preflight.v1", "platform": kind,
               "device": device, "owner": owner, "status": "FAIL",
               "inputValuesCaptured": False, "screenshotsCaptured": False}
    try:
        receipt["checks"] = (ios_checks(device, appearance, resources, owner, output, app, skip_app_container=skip_app_container)
                             if kind == "ios" else android_checks(device, appearance, resources, owner, output, adb))
        receipt["status"] = "PASS"
        return receipt
    except (OSError, ValueError, KeyError, subprocess.SubprocessError, PreflightError) as error:
        receipt["reason"] = str(error)
        raise PreflightError(str(error)) from error
    finally:
        (output / "receipt.json").write_text(json.dumps(receipt, indent=2) + "\n")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("platform", choices=("ios", "android"))
    parser.add_argument("--device", required=True, help="Owned Simulator UUID or emulator serial; never booted/all")
    parser.add_argument("--appearance", required=True, choices=("light", "dark"))
    parser.add_argument("--resource-manifest", required=True, type=Path)
    parser.add_argument("--resource-owner", required=True)
    parser.add_argument("--output", required=True, type=Path, help="New directory; first failures are retained")
    parser.add_argument("--app", type=Path, help="iOS E2E .app to install before rediscovering containers")
    parser.add_argument("--adb", default="adb", help="Android adb executable")
    args = parser.parse_args(argv)
    try:
        value = preflight(args.platform, device=args.device, appearance=args.appearance,
                          resources=args.resource_manifest, owner=args.resource_owner,
                          output=args.output, app=args.app, adb=args.adb)
        print(f"PASS: {value['platform']} capture environment; receipt {args.output / 'receipt.json'}")
        return 0
    except (OSError, ValueError, PreflightError) as error:
        print(f"FAIL: capture preflight: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
