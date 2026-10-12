#!/usr/bin/env python3
"""Inspect the selected Android camera runtime dependency report."""

import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]


def main():
    path = ROOT / "artifacts/qr-android-dependencies.log"
    report = path.read_text()
    selected = {}
    coordinates = ["androidx.camera:camera-core", "androidx.camera:camera-camera2",
                   "androidx.camera:camera-lifecycle", "androidx.camera:camera-view", "com.google.zxing:core"]
    for coordinate in coordinates:
        expected = "3.5.4" if coordinate.startswith("com.google.zxing") else "1.6.2"
        matches = re.findall(re.escape(coordinate) + r":([\w.+-]+)(?: -> ([\w.+-]+))?", report)
        assert matches, coordinate
        versions = {resolved or requested for requested, resolved in matches}
        assert versions == {expected}, (coordinate, versions)
        selected[coordinate] = expected
    assert not re.search(r"mlkit|firebase|play-services-code-scanner|vision-barcode", report, re.I)
    (ROOT / "artifacts/camera-dependencies.json").write_text(json.dumps({
        "result": "passed", "selected": selected,
        "scope": "Android releaseRuntimeClasspath resolution report; no runtime network or telemetry behavior claim",
    }, indent=2) + "\n")
    print("Camera dependency graph: exact CameraX/ZXing versions; no ML Kit/Firebase/Play barcode SDK.")


if __name__ == "__main__":
    main()
