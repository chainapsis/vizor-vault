#!/usr/bin/env python3
"""Select one public-fixture AX audit without retaining system captures.

This prepares an existing build's xctestrun only; it never builds, installs,
launches, runs tests, or chooses a simulator. Run test-without-building with
-collect-test-diagnostics never on a separately owned disposable simulator.
"""

import argparse
import copy
import json
from pathlib import Path
import plistlib


def prepare(document, lane):
    target_name, test_name = {
        "unit": (
            "RunnerTests",
            "RecoveryTests/testSensitiveAccessibilityFrozenWordCellPublishesItsIndividualValue",
        ),
        "ui": (
            "RunnerAppUITests",
            "AppFlowUITests/testPassphraseWalletNativeFlowAccessibilityBaseline",
        ),
    }[lane]
    result = copy.deepcopy(document)
    selected = []
    if "TestConfigurations" in result:
        for config in result["TestConfigurations"]:
            targets = config["TestTargets"]
            config["TestTargets"] = [
                target for target in targets if target.get("BlueprintName") == target_name
            ]
            selected.extend(config["TestTargets"])
        result["TestConfigurations"] = [
            config for config in result["TestConfigurations"] if config["TestTargets"]
        ]
    else:
        for name in list(result):
            if name.startswith("__"):
                continue
            target = result[name]
            if name == target_name:
                selected.append(target)
            else:
                del result[name]
    if len(selected) != 1:
        raise ValueError("Expected exactly one compiled audit target")
    target = selected[0]
    target["OnlyTestIdentifiers"] = [test_name]
    target.pop("SkipTestIdentifiers", None)
    target["SystemAttachmentLifetime"] = "keepNever"
    # The audit adds only one payload-free JSON user attachment, never an image.
    target["UserAttachmentLifetime"] = "keepAlways" if lane == "ui" else "keepNever"
    target["PreferredScreenCaptureFormat"] = "screenshot"
    for key in ("EnvironmentVariables", "TestingEnvironmentVariables"):
        target.setdefault(key, {})["VAULT_SENSITIVE_AX_AUDIT"] = "1"
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--lane", choices=("unit", "ui"), required=True)
    args = parser.parse_args()
    source, output = args.input.resolve(), args.output.resolve()
    if source == output or source.parent != output.parent:
        parser.error("Use a new filename beside the input to preserve TESTROOT paths")
    if output.exists():
        parser.error("Output already exists; refusing to overwrite it")
    document = prepare(plistlib.loads(source.read_bytes()), args.lane)
    with output.open("xb") as destination:
        plistlib.dump(document, destination)
    print(json.dumps({"prepared": str(output), "lane": args.lane, "executed": False}))


if __name__ == "__main__":
    main()
