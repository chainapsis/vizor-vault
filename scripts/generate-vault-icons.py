#!/usr/bin/env python3
"""Compile the approved monochrome SVGs; used only by icon maintainers.

Install app/design/icons/requirements.txt in a development venv. Runtime clients
consume the checked-in filled paths, never this tool or an SVG parser.
"""

import argparse
from copy import deepcopy
from pathlib import Path
import json
import math
import re
import tempfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
SOURCES = Path("app/design/icons")
DART = Path("app/lib/core/design/widgets/vault_icon_paths.g.dart")
RENDERER = DART.with_name("vault_icon.dart")
SYMBOLS = Path("app/lib/core/design/theme/vault_icons.dart")
IOS_RUNNER = Path("app/ios/Runner")
IOS_ASSETS = IOS_RUNNER / "Assets.xcassets"
ANDROID_MAIN = Path("app/android/app/src/main")
ANDROID_DRAWABLES = ANDROID_MAIN / "res/drawable"
NS = "http://www.w3.org/2000/svg"
ET.register_namespace("", NS)


def paint(element):
    """Expand inherited paints, transforms, shapes and strokes with picosvg."""
    from picosvg.svg import SVG

    root = ET.Element(f"{{{NS}}}svg", {"viewBox": "0 0 24 24"})
    root.append(deepcopy(element))
    svg = SVG.fromstring(ET.tostring(root, encoding="unicode"))
    svg.topicosvg(ndigits=6, inplace=True)
    shapes = svg.shapes()
    for shape in shapes:
        if shape.opacity != 1 or shape.fill_opacity != 1 or shape.stroke != "none":
            raise ValueError("Expected opaque expanded fill geometry")
    return shapes


def combine(shapes):
    from picosvg.svg_types import SVGPath, union

    return SVGPath.from_commands(union(shapes))


def flatten(source):
    from picosvg.svg_types import SVGPath, difference, intersection

    root = ET.fromstring(source.read_bytes())
    view_box = [float(part) for part in root.get("viewBox", "").split()]
    if (len(view_box) != 4 or not all(math.isfinite(value) for value in view_box)
            or view_box[2] <= 0 or view_box[3] <= 0):
        raise ValueError(f"Unexpected icon grid: {source}")
    x, y, width, height = view_box
    if view_box != [0, 0, 24, 24]:
        # Preserve the supplied SVG's default xMidYMid meet geometry. Wallet
        # Settings exports include a 16-unit globe and a non-square brand mark.
        scale = min(24 / width, 24 / height)
        group = ET.Element(f"{{{NS}}}g", {
            "transform": (f"translate({(24 - width * scale) / 2 - x * scale},"
                          f"{(24 - height * scale) / 2 - y * scale}) scale({scale})"),
        })
        for element in list(root):
            if element.tag != f"{{{NS}}}defs":
                root.remove(element)
                group.append(element)
        root.append(group)
    masks = {node.get("id"): node for node in root.findall(f".//{{{NS}}}mask")}
    layers = []
    for element in root:
        if element.tag == f"{{{NS}}}defs":
            continue
        layer = deepcopy(element)
        mask_ref = layer.attrib.pop("mask", None)
        outline = combine(paint(layer))
        if mask_ref:
            match = re.fullmatch(r"url\(#([^)]+)\)", mask_ref)
            if not match or match[1] not in masks:
                raise ValueError(f"Unresolved mask: {source}")
            mask = masks[match[1]]
            if mask.get("maskUnits") != "userSpaceOnUse":
                raise ValueError(f"Unexpected mask coordinates: {source}")
            # These approved masks are binary white/black paints. Reconstruct
            # their ordered coverage, including the inherited black strokes.
            coverage = SVGPath()
            mask_group = ET.Element(f"{{{NS}}}g")
            mask_group.extend(deepcopy(list(mask)))
            for shape in paint(mask_group):
                color = shape.fill.lower()
                if color in ("white", "#fff", "#ffffff"):
                    coverage = combine([coverage, shape])
                elif color in ("black", "#000", "#000000"):
                    coverage = SVGPath.from_commands(difference([coverage, shape]))
                else:
                    raise ValueError(f"Nonbinary mask paint {color}: {source}")
            outline = SVGPath.from_commands(intersection([outline, coverage]))
        layers.append(outline)
    outline = combine(layers).round_floats(6)
    if not outline.d:
        raise ValueError(f"Empty icon: {source}")
    return outline


def camel(name):
    first, *rest = name.split("_")
    return first + "".join(part.title() for part in rest)


def number(value):
    return format(value, ".6f").rstrip("0").rstrip(".") or "0"


def unique_entries(pairs):
    entries = dict(pairs)
    if len(entries) != len(pairs):
        raise ValueError("Duplicate icon declaration")
    return entries


def require_exact(label, expected, observed):
    missing = sorted(expected - observed)
    unexpected = sorted(observed - expected)
    if missing or unexpected:
        raise ValueError(f"{label}: missing {missing}, unexpected {unexpected}")


def read_code(paths):
    return "\n".join(
        re.sub(r"/\*.*?\*/|//[^\n]*|<!--.*?-->", "", path.read_text(), flags=re.S)
        for path in paths
    )


def flutter_callers(root):
    callers = read_code(
        p for p in (root / "app/lib").rglob("*.dart")
        if p not in {root / DART, root / RENDERER}
    )
    glyphs = set(re.findall(r"\bVaultGlyph\.(\w+)", callers))
    renderer = read_code([root / RENDERER])
    if re.search(r"\bVaultIcon\.headerBack\s*\(", callers):
        constructor = re.search(
            r"const VaultIcon\.headerBack\(\{[^}]*\}\)\s*:\s*glyph\s*=\s*VaultGlyph\.(\w+)",
            renderer,
        )
        if constructor is None:
            raise ValueError("Cannot resolve the header-back glyph")
        glyphs.add(constructor[1])
    symbols = set(re.findall(r"\bVaultIcons\.(\w+)", callers + "\n" + renderer))
    declarations = set(re.findall(r"\bstatic const ([a-zA-Z]\w*)\s*=", (root / SYMBOLS).read_text()))
    require_exact("Flutter symbol callers (unused declarations are missing)", declarations, symbols)
    return glyphs


def ios_callers(root):
    swift = read_code((root / IOS_RUNNER).rglob("*.swift"))
    enum = re.search(r"\benum IOSVaultIcon[^{]*\{(.*?)\bvar image:", swift, flags=re.S)
    if enum is None:
        if re.search(r"\bIOSVaultIcon\b", swift):
            raise ValueError("Cannot resolve the iOS icon enum")
        return set()
    aliases = {}
    for cases in re.findall(r"(?m)^\s*case ([^\n]+)", enum[1]):
        for case in cases.split(","):
            match = re.fullmatch(r'\s*(\w+)(?:\s*=\s*"([a-z0-9_]+)")?\s*', case)
            if match is None:
                raise ValueError(f"Cannot resolve iOS icon case: {case}")
            aliases[match[1]] = match[2] or match[1]
    calls = set(re.findall(r"\bIOSVaultIcon\.(\w+)", swift))
    require_exact("iOS icon callers (unused enum cases are missing)", set(aliases), calls)
    return {aliases[case] for case in calls}


def android_callers(root):
    main = root / ANDROID_MAIN
    source = read_code(p for p in main.rglob("*") if p.suffix in {".kt", ".java", ".xml"})
    enum_mapping = r"\bNativeVizorGlyph\.(\w+)\s*->\s*R\.drawable\.vault_icon_(\w+)"
    adapters = dict(re.findall(enum_mapping, source))
    callers = re.sub(enum_mapping, "", source)
    used_adapters = set(re.findall(r"\bNativeVizorGlyph\.(\w+)", callers))
    require_exact("Android glyph callers (unused adapters are missing)", set(adapters), used_adapters)
    direct = set(re.findall(r"(?:\bR\.drawable\.|@drawable/)vault_icon_(\w+)", callers))
    return set(adapters.values()) | direct


def read_inventory(root):
    directory = root / SOURCES
    targets = json.loads((directory / "icons.json").read_text(), object_pairs_hook=unique_entries)
    if not isinstance(targets, dict) or not targets:
        raise ValueError("Expected a nonempty icon target map")
    for name, platforms in targets.items():
        if not re.fullmatch(r"[a-z][a-z0-9]*(?:_[a-z0-9]+)*", name) or platforms not in (
            ["flutter"], ["native"], ["flutter", "native"],
        ):
            raise ValueError(f"Invalid icon declaration: {name}")
    if any(path.is_dir() for path in directory.iterdir()):
        raise ValueError("Icon sources must be in a single directory")
    require_exact("SVG sources", set(targets), {path.stem for path in directory.glob("*.svg")})
    flutter = {name for name, platforms in targets.items() if "flutter" in platforms}
    flutter_names = {camel(name) for name in flutter}
    if len(flutter_names) != len(flutter):
        raise ValueError("Flutter glyph names collide")
    require_exact("Flutter glyph callers (unused declarations are missing)", flutter_names, flutter_callers(root))
    ios = ios_callers(root)
    android = android_callers(root)
    native = {name for name, platforms in targets.items() if "native" in platforms}
    require_exact("Native icon callers (unused declarations are missing)", native, ios | android)
    return flutter, ios, android


def check_outputs(root, flutter, ios, android):
    with tempfile.TemporaryDirectory(prefix="vault-icons-") as directory:
        generated = Path(directory)
        generate(root, flutter, ios, android, output=generated)
        differing = []
        for path in sorted(generated.rglob("*")):
            if not path.is_file():
                continue
            relative = path.relative_to(generated)
            checked_in = root / relative
            if not checked_in.is_file() or checked_in.read_bytes() != path.read_bytes():
                differing.append(str(relative))
        if differing:
            raise ValueError("Generated icon files differ:\n" + "\n".join(differing))
    check_output_inventory(root, ios, android)


def check_output_inventory(root, ios, android):
    existing_ios = {
        p.name for p in (root / IOS_ASSETS).glob("VaultIcon_*")
    }
    require_exact("Generated iOS icon sets", {f"VaultIcon_{name}.imageset" for name in ios}, existing_ios)
    for name in ios:
        asset = root / IOS_ASSETS / f"VaultIcon_{name}.imageset"
        require_exact(
            f"Generated files for {asset.name}",
            {"icon.svg", "Contents.json"},
            {path.name for path in asset.iterdir() if path.is_file()},
        )
    existing_android = {p.name for p in (root / ANDROID_DRAWABLES).glob("vault_icon_*")}
    require_exact("Generated Android drawables", {f"vault_icon_{name}.xml" for name in android}, existing_android)


def generate(root, flutter, ios, android, *, output):
    icons = {name: flatten(root / SOURCES / f"{name}.svg") for name in sorted(flutter | ios | android)}
    dart = [
        "// Generated by scripts/generate-vault-icons.py. Do not edit.",
        "// Approved SVG geometry, including its original stroke-width exceptions.",
        "import 'dart:ui';", "", "enum VaultGlyph {",
        *(f"  {camel(name)}," for name in sorted(flutter)), "}", "",
        "/// Shared immutable fill paths. Callers must not modify the result.",
        "Path vaultIconPath(VaultGlyph glyph) => switch (glyph) {",
        *(f"  VaultGlyph.{camel(name)} => _{camel(name)}," for name in sorted(flutter)),
        "};", "",
    ]
    commands = {"M": "moveTo", "L": "lineTo", "Q": "quadraticBezierTo", "C": "cubicTo", "Z": "close"}
    for name, outline in icons.items():
        if name in ios:
            write_ios_template(output, name, outline)
        if name in android:
            write_android_template(output, name, outline)
        if name not in flutter:
            continue
        dart.append(f"final Path _{camel(name)} = Path()")
        for command, arguments in outline.as_cmd_seq():
            if command not in commands:
                raise ValueError(f"Unexpanded path command {command}: {name}")
            dart.append(f"  ..{commands[command]}({', '.join(number(value) for value in arguments)})")
        dart[-1] += ";"
        dart.append("")
    (output / DART).parent.mkdir(parents=True, exist_ok=True)
    (output / DART).write_text("\n".join(dart))


def write_ios_template(root, name, outline):
    asset = root / IOS_ASSETS / f"VaultIcon_{name}.imageset"
    asset.mkdir(parents=True, exist_ok=True)
    svg = ET.Element(f"{{{NS}}}svg", {"viewBox": "0 0 24 24", "width": "24", "height": "24"})
    ET.SubElement(svg, f"{{{NS}}}path", {"fill": "currentColor", "d": outline.d})
    (asset / "icon.svg").write_text(ET.tostring(svg, encoding="unicode") + "\n")
    (asset / "Contents.json").write_text(json.dumps({
        "images": [{"filename": "icon.svg", "idiom": "universal"}],
        "info": {"author": "xcode", "version": 1},
        "properties": {"preserves-vector-representation": True, "template-rendering-intent": "template"},
    }, indent=2) + "\n")


def write_android_template(root, name, outline):
    # VectorDrawable is a tintable template. The UI supplies its existing
    # state color; Android's required base fill is opaque black.
    drawable = root / ANDROID_DRAWABLES / f"vault_icon_{name}.xml"
    drawable.parent.mkdir(parents=True, exist_ok=True)
    drawable.write_text(
        '<vector xmlns:android="http://schemas.android.com/apk/res/android"\n'
        '    android:width="24dp" android:height="24dp"\n'
        '    android:viewportWidth="24" android:viewportHeight="24">\n'
        f'    <path android:fillColor="#FF000000" android:pathData="{outline.d}" />\n'
        '</vector>\n'
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Compare callers and generated files without changing the checkout.")
    args = parser.parse_args()
    flutter, ios, android = read_inventory(ROOT)
    if args.check:
        check_outputs(ROOT, flutter, ios, android)
    else:
        generate(ROOT, flutter, ios, android, output=ROOT)
        check_output_inventory(ROOT, ios, android)
    print(f"Vault icon inventory: {len(flutter)} Flutter glyphs, {len(ios)} iOS templates, {len(android)} Android drawables.")
