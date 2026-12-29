#!/usr/bin/env python3
"""Build a self-contained local macOS window from the pinned Vault Flutter app."""

import argparse
import json
import os
import platform
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "app"
GUI = ROOT / "crates/vizor-vault-simulator/gui"
OUTPUT = ROOT / "artifacts/vault-desktop"
NAME = "Vizor Vault Simulator"
BUNDLE_ID = "com.keplr.vizor.vault.simulator"
BUNDLE = OUTPUT / f"{NAME}.app"
# Expected (children, signatures) for the public first round of each sample.
TEST_CASES = {
    "base-ordinary-ironwood": (1, 1),
    "base-owned-sapling-ironwood": (1, 2),
    "base-external-sapling-ironwood": (1, 2),
    "voting-single": (1, 1),
    "voting-multi": (2, 2),
    "pq16": (1, 16),
}


def run(*cmd, cwd=ROOT, **kwargs):
    subprocess.run(cmd, cwd=cwd, check=True, **kwargs)


def flutter_sdk():
    version = json.loads(subprocess.check_output(
        ["fvm", "flutter", "--version", "--machine"], cwd=APP
    ))
    if version["frameworkVersion"] != json.loads((APP / ".fvmrc").read_bytes())["flutter"]:
        raise SystemExit("Install the Flutter SDK pinned by app/.fvmrc with fvm.")
    return Path(version["flutterRoot"]) / "bin"


def make_host(sdk, stage):
    host = stage / "host"
    run(sdk / "flutter", "create", "--empty", "--no-pub", "--platforms=macos",
        "--project-name", "vizor_vault", "--org", "com.keplr.vizor", host)
    for folder in ("lib", "assets", "hook", "shaders"):
        shutil.copytree(APP / folder, host / folder, dirs_exist_ok=True)
    (host / "flutter_scene_generated").mkdir()
    for file in ("pubspec.lock", "analysis_options.yaml"):
        shutil.copyfile(APP / file, host / file)
    # The same package name keeps the production asset paths and build hooks.
    # Nothing is copied back to app/ or injected into a mobile runner.
    shutil.copyfile(APP / "pubspec.yaml", host / "pubspec.yaml")
    shutil.copytree(GUI / "lib", host / "lib/desktop")
    project = host / "macos/Runner.xcodeproj/project.pbxproj"
    template = project.read_text()
    if "MACOSX_DEPLOYMENT_TARGET = 12.0;" not in template:
        raise SystemExit("Unexpected macOS host template")
    # The system window picker is available starting with macOS 14.
    project.write_text(template.replace("MACOSX_DEPLOYMENT_TARGET = 12.0;",
                                        "MACOSX_DEPLOYMENT_TARGET = 14.0;"))
    runner = host / "macos/Runner"
    # The template already compiles MainFlutterWindow.swift.
    (runner / "MainFlutterWindow.swift").write_text("\n".join(
        (GUI / name).read_text() for name in (
            "BinaryQR.swift", "VideoSource.swift", "CameraBridge.swift", "MainFlutterWindow.swift",
        )
    ))
    (runner / "Configs/AppInfo.xcconfig").write_text(
        f"PRODUCT_NAME = {NAME}\n"
        f"PRODUCT_BUNDLE_IDENTIFIER = {BUNDLE_ID}\n"
        "PRODUCT_COPYRIGHT = Vizor Vault\n"
    )
    info = runner / "Info.plist"
    settings = plistlib.loads(info.read_bytes())
    settings["FLTEnableFlutterGPU"] = True
    settings["NSCameraUsageDescription"] = "Scan a Vizor Wallet request QR with your Mac camera."
    info.write_bytes(plistlib.dumps(settings))
    icon = APP / "ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png"
    for target in (runner / "Assets.xcassets/AppIcon.appiconset").glob("app_icon_*.png"):
        size = target.stem.split("_")[-1]
        run("sips", "-z", size, size, icon, "--out", target, stdout=subprocess.DEVNULL)
    (runner / "Release.entitlements").write_bytes(plistlib.dumps({
        "com.apple.security.app-sandbox": True,
        "com.apple.security.device.camera": True,
    }))
    run(sdk / "flutter", "pub", "get", "--enforce-lockfile", cwd=host)
    return host


def build_device():
    features = subprocess.check_output([
        "cargo", "tree", "--locked", "-p", "vizor-vault-simulator", "--edges", "normal,build",
        "--prefix", "none", "--format", "{p} {f}",
    ], cwd=ROOT)
    if b"test-authorization" in features:
        raise SystemExit("The desktop simulator requires the real authorization path.")
    run("cargo", "build", "--locked", "--release", "-p", "vizor-vault-simulator")
    metadata = json.loads(subprocess.check_output([
        "cargo", "metadata", "--locked", "--no-deps", "--format-version", "1"
    ], cwd=ROOT))
    return Path(metadata["target_directory"]) / "release/vault-sim"


def offscreen_environment(stage, device):
    return {**os.environ, "VAULT_DEVICE_TEST_BINARY": str(device),
            "VAULT_QR_TEST_ARTIFACTS": str(stage)}


def verify_metal(sdk, stage, host, device):
    # This disposable target has its own identity, no camera entitlement,
    # no capture implementation and no visible window. The product is always
    # staged in a separate, fresh directory after the tests finish.
    runner = host / "macos/Runner"
    info = runner / "Info.plist"
    settings = plistlib.loads(info.read_bytes())
    settings["LSBackgroundOnly"] = True
    settings.pop("NSCameraUsageDescription")
    info.write_bytes(plistlib.dumps(settings))
    (runner / "Release.entitlements").write_bytes(plistlib.dumps({}))
    (runner / "Configs/AppInfo.xcconfig").write_text(
        "PRODUCT_NAME = VaultOffscreenTest\n"
        f"PRODUCT_BUNDLE_IDENTIFIER = {BUNDLE_ID}.offscreen\n"
    )
    nib = runner / "Base.lproj/MainMenu.xib"
    template = nib.read_text()
    if template.count('<window title=') != 1 or template.count('customClass="MainFlutterWindow"') != 1:
        raise SystemExit("Unexpected macOS test window template")
    nib.write_text(template.replace('<window title=', '<window visibleAtLaunch="NO" title=')
                   .replace('customClass="MainFlutterWindow"', 'customClass="OffscreenWindow"'))
    (runner / "MainFlutterWindow.swift").write_text("\n".join(
        (GUI / name).read_text() for name in (
            "BinaryQR.swift", "CameraBridge.swift", "MainFlutterWindow.swift",
            "test/SyntheticFrames.swift", "test/OffscreenWindow.swift",
        )
    ))
    run(sdk / "flutter", "build", "macos", "--release", "--no-pub",
        "--target", "test/offscreen.dart", cwd=host)
    app = host / "build/macos/Build/Products/Release/VaultOffscreenTest.app/Contents"
    built = plistlib.loads((app / "Info.plist").read_bytes())
    if (built.get("LSBackgroundOnly") is not True or
            built.get("CFBundleIdentifier") != f"{BUNDLE_ID}.offscreen" or
            "NSCameraUsageDescription" in built):
        raise SystemExit("Refusing to run a foreground or camera-enabled test target.")
    run(app / "MacOS/VaultOffscreenTest", env=offscreen_environment(stage, device), timeout=80)
    verify_response("base-ordinary-ironwood", stage, "metal-response")
    print("Metal rendered the home, key, camera texture, mobile review and signed QR offscreen.")


def verify_headless(sdk, stage, host, device):
    # Flutter's test binding owns all pointer events and rasterizes offscreen.
    # No desktop launch, screen capture permission or OS input is required.
    # Keep both the generated requests and optical driver out of the app.
    shutil.copytree(GUI / "test", host / "test", dirs_exist_ok=True)
    captures = stage / "captures"
    run("cargo", "run", "--locked", "-p", "vizor-vault-test-host", "--bin",
        "package_signing_round_app_e2e", "--", captures)
    reader = stage / "camera-test"
    run("swiftc", "-warnings-as-errors", GUI / "BinaryQR.swift",
        GUI / "test/SyntheticFrames.swift", GUI / "test/CameraTest.swift", "-o", reader)
    run(reader, "requests", stage, *TEST_CASES.keys())
    run(sdk / "dart", "analyze", "--fatal-infos", "lib/desktop", "test", cwd=host)
    run(sdk / "flutter", "test", "--no-pub", "--reporter", "expanded", cwd=host,
        env=offscreen_environment(stage, device))
    run(reader, "responses", stage)
    run("cargo", "run", "--locked", "-p", "vizor-vault-test-host", "--bin",
        "decode_signing_round_app_qr", "--", "account", stage / "account.json",
        stage / "account.pb", stdout=subprocess.DEVNULL)
    for case in TEST_CASES:
        verify_response(case, stage, "response" if case == "base-ordinary-ironwood" else case)


def verify_response(case, stage, screen):
    children, signatures = TEST_CASES[case]
    if case == "pq16":
        # The Swift reader has already decoded all 142 primary frames.
        path = stage / "pq.json"
    else:
        decoded = stage / f"{screen}-decoded.json"
        run("swift", ROOT / "scripts/decode-qr-screenshot.swift", stage / f"{screen}.png", decoded)
        path = stage / f"{screen}-frames.json"
        path.write_text(json.dumps(json.loads(decoded.read_bytes())["frames"], separators=(",", ":")))
    receipt = json.loads(subprocess.check_output([
        "cargo", "run", "--locked", "-p", "vizor-vault-test-host", "--bin",
        "verify_signing_round_app_response", "--", case, "0", path,
    ], cwd=ROOT))
    if receipt["signatureCount"] != signatures or receipt["childCount"] != children:
        raise SystemExit(f"Unexpected response for {case}")
    noun = "signature" if signatures == 1 else "signatures"
    print(f"Verified {signatures} {noun} from offscreen QR pixels for {case}.")


def build_app(sdk, stage, host, device):
    run(sdk / "flutter", "build", "macos", "--release", "--no-pub",
        "--target", "lib/desktop/main.dart", cwd=host)
    app = host / "build/macos/Build/Products/Release" / BUNDLE.name
    if any(app.rglob("assets/requests")) or any(app.rglob("*-request-frames.json")):
        raise SystemExit("Test requests must not be present in the simulator bundle.")
    helper = app / "Contents/Helpers/vault-sim"
    helper.parent.mkdir(exist_ok=True)
    shutil.copy2(device, helper)
    inherit = stage / "helper.entitlements"
    inherit.write_bytes(plistlib.dumps({
        "com.apple.security.app-sandbox": True,
        "com.apple.security.inherit": True,
    }))
    run("codesign", "--force", "--sign", "-", "--entitlements", inherit, helper)
    run("codesign", "--force", "--sign", "-", "--entitlements",
        host / "macos/Runner/Release.entitlements", app)
    run("codesign", "--verify", "--strict", "--deep", app)
    previous = stage / "previous.app"
    if BUNDLE.is_symlink():
        raise SystemExit("Refusing to replace a symlink at the simulator output path.")
    if BUNDLE.exists():
        info = BUNDLE / "Contents/Info.plist"
        if not info.is_file() or plistlib.loads(info.read_bytes()).get("CFBundleIdentifier") != BUNDLE_ID:
            raise SystemExit("Refusing to replace an unrelated app.")
        BUNDLE.rename(previous)
    try:
        app.rename(BUNDLE)
    except OSError:
        if previous.exists():
            previous.rename(BUNDLE)
        raise
    print(BUNDLE)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-only", action="store_true", help="build without opening a window")
    parser.add_argument("--test", action="store_true",
                        help="run offscreen analysis, signing and QR verification without opening a window")
    parser.add_argument("--screenshots", action="store_true",
                        help="keep only the public offscreen test screenshots in a new directory")
    args = parser.parse_args()
    if args.screenshots and not args.test:
        parser.error("--screenshots requires --test")
    if sys.platform != "darwin" or int(platform.mac_ver()[0].split(".")[0]) < 14:
        parser.error("The desktop window requires macOS 14 or later.")
    os.umask(0o077)
    OUTPUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=OUTPUT) as temp:
        stage = Path(temp)
        sdk = flutter_sdk()
        device = build_device()
        if args.test:
            host = make_host(sdk, stage)
            verify_headless(sdk, stage, host, device)
            if args.screenshots:
                verify_metal(sdk, stage, host, device)
                gallery = Path(tempfile.mkdtemp(prefix="screens-", dir=OUTPUT))
                for name in ("unlock", "home", "key", "scan", "partial", "review", "approval", "response"):
                    shutil.copyfile(stage / f"metal-{name}.png", gallery / f"{name}.png")
                for name in ("settings", "connect", "address", "pq-address", "account", "account-next",
                             "account-pq", "permission", "voting", "pq-0", "pq-141"):
                    shutil.copyfile(stage / f"{name}.png", gallery / f"{name}.png")
                print(gallery)
        if args.build_only or not args.test:
            build_app(sdk, stage, make_host(sdk, stage / "product"), device)
    if not args.build_only and not args.test:
        run("open", "-g", "-n", BUNDLE)


if __name__ == "__main__":
    main()
