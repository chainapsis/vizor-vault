#!/usr/bin/env python3
"""Inspect the selected Android camera runtime dependency report."""

import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]


def selected_camera_versions(report):
    selected = {}
    coordinates = ["androidx.camera:camera-core", "androidx.camera:camera-camera2",
                   "androidx.camera:camera-lifecycle", "androidx.camera:camera-view", "io.github.zxing-cpp:android"]
    for coordinate in coordinates:
        expected = "3.1.1" if coordinate.startswith("io.github.zxing-cpp") else "1.6.2"
        matches = re.findall(
            re.escape(coordinate) + r":(?:\{strictly ([\w.+-]+)\}|([\w.+-]+))(?: -> ([\w.+-]+))?",
            report,
        )
        if not matches:
            raise RuntimeError(f"Missing selected dependency: {coordinate}")
        versions = {resolved or strict or requested for strict, requested, resolved in matches}
        if versions != {expected}:
            raise RuntimeError(f"Unexpected selected dependency: {coordinate}: {sorted(versions)}")
        selected[coordinate] = expected
    if re.search(r"mlkit|firebase|play-services-code-scanner|vision-barcode", report, re.I):
        raise RuntimeError("Unexpected remote barcode SDK in selected dependency graph")
    return selected


def main():
    path = ROOT / "artifacts/qr-android-dependencies.log"
    selected = selected_camera_versions(path.read_text())
    (ROOT / "artifacts/camera-dependencies.json").write_text(json.dumps({
        "result": "passed", "selected": selected,
        "scope": "Android inspectionRuntimeClasspath resolution report; no runtime network or telemetry behavior claim",
    }, indent=2) + "\n")
    print("Camera dependency graph: exact CameraX/ZXing versions; no ML Kit/Firebase/Play barcode SDK.")


if __name__ == "__main__":
    main()
