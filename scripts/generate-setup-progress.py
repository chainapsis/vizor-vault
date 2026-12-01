#!/usr/bin/env python3
"""Generate the native setup positions from the Flutter StepPosition model."""

import argparse
from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]
MODEL = ROOT / "app/lib/core/design/widgets/step_progress.dart"
BEGIN = "// BEGIN generated setup progress"
END = "// END generated setup progress"
TARGETS = {
    "kotlin": ROOT / "app/android/app/src/main/kotlin/com/keplr/vizor/vault/NativeVizorPresentation.kt",
    "swift": ROOT / "app/ios/Runner/RecoveryViewController.swift",
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    model = MODEL.read_text()
    stages = re.findall(
        r"^  (\w+)\('[^']+'\)[,;]$",
        model.split("enum SetupStage {", 1)[1].split("const SetupStage(", 1)[0],
        re.MULTILINE,
    )
    fractions = re.findall(
        r"^  static const double (\w+) = (0\.\d+|1\.0);$",
        model.split("abstract final class SetupLockProgress {", 1)[1].split("}", 1)[0],
        re.MULTILINE,
    )
    if len(fractions) != 5:
        raise SystemExit("Expected five Lock positions in the shared model.")
    segments = {
        "segmentCount": len(stages),
        "lockIndex": stages.index("lock"),
        "backupIndex": stages.index("backup"),
    }
    initializers = {
        "kotlin": ["internal object SetupProgressModel {"]
        + [f"    const val {key} = {value}" for key, value in segments.items()]
        + [f"    const val {key} = {value}f" for key, value in fractions],
        "swift": ["enum SetupProgressModel {"]
        + [f"  static let {key} = {value}" for key, value in segments.items()]
        + [f"  static let {key}: CGFloat = {value}" for key, value in fractions],
    }
    stale = []
    for language, target in TARGETS.items():
        before = target.read_text()
        start, rest = before.split(f"{BEGIN}\n", 1)
        _, tail = rest.split(END, 1)
        generated = "\n".join([BEGIN, *initializers[language], "}", END])
        after = start + generated + tail
        if before != after:
            if args.check:
                stale.append(str(target.relative_to(ROOT)))
            else:
                target.write_text(after)
    if stale:
        raise SystemExit("Stale native setup progress: " + ", ".join(stale))


if __name__ == "__main__":
    main()
