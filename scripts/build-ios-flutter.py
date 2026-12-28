"""Prepare private iOS asset inputs before Flutter assembles and signs App.framework."""

import json
import os
from pathlib import Path
import subprocess
from urllib.parse import unquote, urlparse


def write_changed(path, text):
    if not path.exists() or path.read_text() != text:
        path.write_text(text)


def prepare(app, stage):
    # Keep the hook cache and generated tree local to this Xcode configuration.
    # Android and host builds can generate other shader targets concurrently.
    tool = stage / ".dart_tool"
    tool.mkdir(parents=True, exist_ok=True)
    for name in ("assets", "ios", "lib", "shaders", "pubspec.yaml", "pubspec.lock",
                 ".dart_tool/package_graph.json"):
        link = stage / name
        if not link.is_symlink():
            link.symlink_to(app / name)

    hook = stage / "hook"
    hook.mkdir(exist_ok=True)
    write_changed(hook / "build.dart", (app / "hook/build.dart").read_text())
    (stage / "flutter_scene_generated").mkdir(exist_ok=True)

    # Flutter automatically includes dependency assets. Omit the unused sample
    # from a private package declaration without changing the shared pub cache.
    config = json.loads((app / ".dart_tool/package_config.json").read_text())
    scene = next(p for p in config["packages"] if p["name"] == "flutter_scene")
    source = Path(unquote(urlparse(scene["rootUri"]).path))
    package = tool / "flutter_scene"
    package.mkdir(exist_ok=True)
    spec = (source / "pubspec.yaml").read_text()
    sample = "    - assets/royal_esplanade.png\n"
    if spec.count(sample) != 1:
        raise ValueError("Unexpected flutter_scene sample asset declaration")
    subprocess.run([
        "rsync", "-a", "--delete", "--exclude=/pubspec.yaml",
        "--exclude=/flutter_scene_generated/", "--exclude=/build/",
        "--exclude=/.dart_tool/", "--exclude=/assets/royal_esplanade.png",
        f"{source}/", f"{package}/",
    ], check=True)
    write_changed(package / "pubspec.yaml", spec.replace(sample, ""))
    scene["rootUri"] = package.as_uri()
    write_changed(tool / "package_config.json", json.dumps(config))


if __name__ == "__main__":
    project = Path(os.environ["FLUTTER_APPLICATION_PATH"])
    stage = Path(os.environ["TARGET_TEMP_DIR"]) / "vault_flutter"
    prepare(project, stage)
    os.environ["FLUTTER_APPLICATION_PATH"] = str(stage)
    sdk = Path(os.environ["FLUTTER_ROOT"])
    tools = sdk / "packages/flutter_tools"
    subprocess.run(["/bin/sh", tools / "bin/xcode_backend.sh", "build"], check=True)

    # Flutter already signed this framework. Only read it from here on.
    framework = Path(os.environ["BUILT_PRODUCTS_DIR"]) / "App.framework"
    subprocess.run([
        sdk / "bin/cache/dart-sdk/bin/dart",
        f"--packages={tools}/.dart_tool/package_config.json",
        Path(__file__).with_name("verify-ios-scene-assets.dart"),
        framework / "flutter_assets",
    ], check=True)
    subprocess.run(["codesign", "--verify", "--strict", "--verbose=4", framework], check=True)
