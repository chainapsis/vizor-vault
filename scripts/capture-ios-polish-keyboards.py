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


CANVAS390_SELECTORS = (
    "RecoveryTests/testNativeStatusTitleC10PublicCatalog",
    "RecoveryTests/testN1RestoreEntryAndReviewCatalog",
    "RecoveryTests/testFidelityConfirmationTitleAndFocusedEdgeCatalog",
    "RecoveryTests/testSharedFidelityDiceAndRestoreRepresentatives",
    "RecoveryTests/testN1RecoveryEntryEndpoints",
    "RecoveryTests/testPolishRoundFourRecoveryCopyAndGridStatus",
    "RecoveryTests/testPolishRoundFourDiceStartingWordsCopy",
    "RecoveryTests/testPolishRoundFourDiceEntryCatalog",
    "RecoveryTests/testPolishRoundTwoPrivacyCoverCatalog",
    "RecoveryTests/testPolishRoundOneRecoveryKeyboardAndCover",
    "RecoveryTests/testPolishRoundOneRecoveryCatalog",
    "VaultTests/testN1PassphraseCatalog",
    "VaultTests/testPassphraseSpaceWarningCatalog",
    "VaultTests/testN1PassphraseEntryEndpoints",
    "VaultTests/testPolishRoundFiveNativeThemePresentation",
    "VaultTests/testPolishRoundFivePassphraseFailurePresentation",
    "VaultTests/testPolishRoundOneEmptyPassphraseKeyboard",
    "VaultTests/testPolishRoundTwoMaskedPassphraseKeyboard",
    "VaultTests/testPolishRoundFourPhraseCopy",
    "VaultTests/testPolishRoundOneNativePrivateSurfaces",
)
CANVAS390_FIXED_CHECKPOINTS = (
    "restore-entry", "restore-invalid", "passphrase-entry", "privacy-cover",
    "create-confirm-done",
)
CANVAS390_SEGMENTED_CHECKPOINTS = (
    "create-confirm-empty", "create-confirm-one", "create-confirm-three",
    "restore-edit-existing", "restore-entry-empty", "restore-entry-one-match",
    "restore-entry-several-matches", "restore-keep-current",
    "passphrase-entry", "passphrase-input-error", "passphrase-space-warning",
    "passphrase-masked",
)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True)
    parser.add_argument("--products", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--attempt", default="1")
    parser.add_argument("--masked-only", action="store_true")
    parser.add_argument("--canvas390", action="store_true",
                        help="collect the explicit full public native catalogue at 390 light/dark")
    args = parser.parse_args()
    if args.canvas390 and args.masked_only:
        parser.error("Canvas390 already includes the public masked-input selector")
    inventory = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "--json"], text=True))
    assert any(d["udid"] == args.device and d["state"] == "Booted"
               for devices in inventory["devices"].values() for d in devices)
    products = args.products.resolve()
    output = args.output.resolve()
    work = output / ("ios/work" if args.canvas390 else "work")
    images = output / ("ios/images" if args.canvas390 else "ios")
    work.mkdir(parents=True, exist_ok=True)
    images.mkdir(parents=True, exist_ok=True)
    source = next(products.glob("Runner_*.xctestrun"))
    manifest = plistlib.loads(source.read_bytes())
    target = manifest["RunnerTests"]
    run = uuid.uuid4().hex
    for key in ["EnvironmentVariables", "TestingEnvironmentVariables"]:
        target.setdefault(key, {})["VAULT_POLISH_CAPTURE_RUN"] = run
        if args.canvas390:
            target[key]["VAULT_NATIVE_CANVAS_390"] = "1"
    target["OnlyTestIdentifiers"] = (list(CANVAS390_SELECTORS) if args.canvas390 else
        ["VaultTests/testPolishRoundTwoMaskedPassphraseKeyboard"] if args.masked_only else
        ["RecoveryTests/testPolishRoundOneRecoveryKeyboardAndCover", "VaultTests/testPolishRoundOneEmptyPassphraseKeyboard"])
    target["SystemAttachmentLifetime"] = "keepNever"
    target["UserAttachmentLifetime"] = "keepAlways" if args.canvas390 else "keepNever"
    selected = products / ("PolishCanvas390.xctestrun" if args.canvas390 else "PolishKeyboards.xctestrun")
    selected.write_bytes(plistlib.dumps(manifest))
    allowed = {f"{state}-{theme}" for state in (["passphrase-masked"] if args.masked_only else ["restore-entry", "restore-invalid", "passphrase-entry", "privacy-cover"])
               for theme in ["light", "dark"]}
    checkpoint_info = {}
    required_fixed = set()
    if args.canvas390:
        for state in CANVAS390_FIXED_CHECKPOINTS:
            for theme in ("light", "dark"):
                name = f"{state}-{theme}"
                checkpoint_info[name] = (state, theme, None)
                required_fixed.add(name)
        for state in CANVAS390_SEGMENTED_CHECKPOINTS:
            for theme in ("light", "dark"):
                for segment in range(1, 33):
                    checkpoint_info[f"{state}-{theme}-s{segment}"] = (state, theme, segment)
        allowed = set(checkpoint_info)
    container = Path(subprocess.check_output(["xcrun", "simctl", "get_app_container", args.device,
                                            "com.keplr.vizor.vault", "data"], text=True).strip())
    checkpoints = container / "Documents/native-polish-keyboard"
    checkpoints.mkdir(parents=True, exist_ok=True)
    command = ["xcodebuild", "-xctestrun", str(selected), "-destination", f"platform=iOS Simulator,id={args.device}",
               "-jobs", "2", "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never",
               "-resultBundlePath", str(work / f"ios-keyboards-{args.attempt}.xcresult"), "test-without-building"]
    (work / "ios-keyboards-command.json").write_text(json.dumps(command, indent=2) + "\n")
    captured = set()
    expected_segments = set()
    keyboard_images = []
    with (work / f"ios-keyboards-{args.attempt}.log").open("x") as log:
        process = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT)
        started = time.monotonic()
        while process.poll() is None:
            if time.monotonic() - started > (1800 if args.canvas390 else 300):
                process.terminate()
                raise RuntimeError("Owned capture runner exceeded its budget")
            current = subprocess.run(["xcrun", "simctl", "get_app_container", args.device,
                                      "com.keplr.vizor.vault", "data"], capture_output=True, text=True)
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
                theme = name.rsplit("-", 1)[-1]
                if args.canvas390:
                    state, theme, segment = checkpoint_info[name]
                    if segment is not None:
                        pages = checkpoint.get("segments")
                        assert type(pages) is int and 1 <= segment <= pages <= 32
                        assert checkpoint.get("screen_id") == state and checkpoint.get("profile") == theme
                        expected_segments.update(f"{state}-{theme}-s{page}" for page in range(1, pages + 1))
                if name not in captured:
                    subprocess.run(["xcrun", "simctl", "ui", args.device, "appearance", theme], check=True)
                    time.sleep(0.8)
                    suffix = "" if name.startswith("privacy-cover") else "-keyboard"
                    destination = images / f"polish-ios-{name}{suffix}.png"
                    subprocess.run(["xcrun", "simctl", "io", args.device, "screenshot", "--type=png", str(destination)],
                                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                    captured.add(name)
                    if args.canvas390:
                        keyboard_images.append({"file": str(destination.relative_to(output)),
                            "screen_id": state, "state": state, "theme": theme, "platform": "ios",
                            "capture_variant": "privacy-cover" if state == "privacy-cover" else "system-keyboard",
                            "checkpoint": name})
                    (checkpoints / f"{name}-{run}.ack").write_text("captured")
            time.sleep(0.1)
        assert process.returncode == 0, "Inspect the retained capture result"
    if args.canvas390:
        assert required_fixed | expected_segments <= captured, sorted((required_fixed | expected_segments) - captured)
        # captureState emits an existing keyboard-missing attachment when the
        # current product has hidden/disabled input or the actual IME is absent.
        # Preserve those attachments; do not substitute a body image for them.
        unseen = [f"{state}-{theme}" for state in CANVAS390_SEGMENTED_CHECKPOINTS
                  for theme in ("light", "dark") if f"{state}-{theme}-s1" not in captured]
        (work / "canvas390-keyboard-observations.json").write_text(json.dumps({
            "images": keyboard_images, "requires_native_keyboard_missing_attachment": unseen,
            "selectors": list(CANVAS390_SELECTORS), "bodyAttachmentsKept": True,
            "sourceCommit": subprocess.check_output(["git", "rev-parse", "HEAD"],
                cwd=Path(__file__).resolve().parents[1], text=True).strip(),
        }, indent=2) + "\n")
    else:
        assert captured == allowed, sorted(allowed - captured)
    print(f"Captured {len(captured)} allowlisted native keyboard/cover checkpoints")


if __name__ == "__main__":
    main()
