#!/usr/bin/env python3
"""Compile the approved monochrome SVGs into Flutter Path code.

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


def read_inventory(root):
    directory = root / SOURCES
    entries = json.loads((directory / "icons.json").read_text())
    if not isinstance(entries, list) or not entries:
        raise ValueError("Expected a nonempty icon list")
    flutter = set()
    for name in entries:
        if not isinstance(name, str) or not re.fullmatch(r"[a-z][a-z0-9]*(?:_[a-z0-9]+)*", name):
            raise ValueError(f"Invalid icon declaration: {name}")
        if name in flutter:
            raise ValueError(f"Duplicate icon declaration: {name}")
        flutter.add(name)
    if any(path.is_dir() for path in directory.iterdir()):
        raise ValueError("Icon sources must be in a single directory")
    require_exact("SVG sources", flutter, {path.stem for path in directory.glob("*.svg")})
    flutter_names = {camel(name) for name in flutter}
    if len(flutter_names) != len(flutter):
        raise ValueError("Flutter glyph names collide")
    require_exact("Flutter glyph callers (unused declarations are missing)", flutter_names, flutter_callers(root))
    return flutter


def check_outputs(root, flutter):
    with tempfile.TemporaryDirectory(prefix="vault-icons-") as directory:
        generated = Path(directory)
        generate(root, flutter, output=generated)
        checked_in = root / DART
        rendered = generated / DART
        if not checked_in.is_file() or checked_in.read_bytes() != rendered.read_bytes():
            raise ValueError(f"Generated icon files differ:\n{DART}")


def generate(root, flutter, *, output):
    icons = {name: flatten(root / SOURCES / f"{name}.svg") for name in sorted(flutter)}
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
        dart.append(f"final Path _{camel(name)} = Path()")
        for command, arguments in outline.as_cmd_seq():
            if command not in commands:
                raise ValueError(f"Unexpanded path command {command}: {name}")
            dart.append(f"  ..{commands[command]}({', '.join(number(value) for value in arguments)})")
        dart[-1] += ";"
        dart.append("")
    (output / DART).parent.mkdir(parents=True, exist_ok=True)
    (output / DART).write_text("\n".join(dart))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Compare callers and generated files without changing the checkout.")
    args = parser.parse_args()
    flutter = read_inventory(ROOT)
    if args.check:
        check_outputs(ROOT, flutter)
    else:
        generate(ROOT, flutter, output=ROOT)
    print(f"Vault icon inventory: {len(flutter)} Flutter glyphs.")
