#!/usr/bin/env python3
"""Check SVG normalization and the icon inventory guard."""

import importlib.util
import json
from pathlib import Path
import shutil
import tempfile
import unittest

spec = importlib.util.spec_from_file_location(
    "icons", Path(__file__).with_name("generate-vault-icons.py")
)
icons = importlib.util.module_from_spec(spec)
spec.loader.exec_module(icons)


class ExportCoordinatesTest(unittest.TestCase):
    def outline(self, view_box, path):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "export.svg"
            source.write_text(
                f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{view_box}">'
                f'<path fill="#E1E1E1" d="{path}"/></svg>'
            )
            return icons.flatten(source).bounding_box()

    def test_existing_24_unit_art_stays_unscaled(self):
        box = self.outline("0 0 24 24", "M2 4H22V20H2Z")
        self.assertEqual((box.x, box.y, box.w, box.h), (2, 4, 20, 16))

    def test_16_unit_export_scales_to_same_display_square(self):
        box = self.outline("0 0 16 16", "M2 2H14V14H2Z")
        self.assertEqual((box.x, box.y, box.w, box.h), (3, 3, 18, 18))

    def test_non_square_export_keeps_aspect_and_centres(self):
        box = self.outline("0 0 12 16", "M0 0H12V16H0Z")
        self.assertEqual((box.x, box.y, box.w, box.h), (3, 0, 18, 24))

    def test_offset_view_box_keeps_the_same_display_geometry(self):
        box = self.outline("4 8 12 16", "M4 8H16V24H4Z")
        self.assertEqual((box.x, box.y, box.w, box.h), (3, 0, 18, 24))

    def test_invalid_grids_fail(self):
        for view_box in ["", "0 0 0 24", "0 0 -1 24", "0 0 nan 24"]:
            with self.subTest(view_box=view_box), self.assertRaises(ValueError):
                self.outline(view_box, "M0 0H10V10H0Z")


class InventoryGuardTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        for path in (icons.SOURCES, Path("app/lib"), icons.IOS_RUNNER, icons.ANDROID_MAIN):
            shutil.copytree(icons.ROOT / path, self.root / path)

    def check_inventory(self):
        icons.check_outputs(self.root, *icons.read_inventory(self.root))

    def test_current_inventory_passes(self):
        self.check_inventory()

    def test_rejects_content_edits_with_unchanged_filenames(self):
        if not icons.ios_callers(self.root):
            (self.root / icons.IOS_RUNNER / "IconFixture.swift").write_text(
                'enum IOSVaultIcon: String {\n case close\n var image: UIImage { fatalError() }\n}\n'
                'let image = IOSVaultIcon.close.image\n'
            )
        if not icons.android_callers(self.root):
            (self.root / icons.ANDROID_MAIN / "IconFixture.kt").write_text(
                "val icon = R.drawable.vault_icon_close\n"
            )
        manifest = self.root / icons.SOURCES / "icons.json"
        targets = json.loads(manifest.read_text())
        if "native" not in targets["close"]:
            targets["close"].append("native")
        manifest.write_text(json.dumps(targets))
        icons.generate(self.root, *icons.read_inventory(self.root), output=self.root)
        ios_outputs = list((self.root / icons.IOS_ASSETS).glob("VaultIcon_*.imageset"))
        android_outputs = list((self.root / icons.ANDROID_DRAWABLES).glob("vault_icon_*.xml"))
        self.assertTrue(ios_outputs, "The mutation test must check an iOS template")
        self.assertTrue(android_outputs, "The mutation test must check an Android drawable")
        paths = [self.root / icons.DART]
        for ios in ios_outputs:
            paths.extend([ios / "icon.svg", ios / "Contents.json"])
        paths.extend(android_outputs)
        for path in paths:
            path.write_bytes(path.read_bytes() + b"\n")
        with self.assertRaisesRegex(ValueError, "Generated icon files differ") as error:
            self.check_inventory()
        for path in paths:
            self.assertIn(str(path.relative_to(self.root)), str(error.exception))
            self.assertTrue(path.read_bytes().endswith(b"\n\n"))

    def test_rejects_changed_svg_without_regenerating_outputs(self):
        source = self.root / icons.SOURCES / "flashlight.svg"
        source.write_text(
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
            '<path fill="#E1E1E1" d="M2 2H22V22H2Z"/></svg>'
        )
        with self.assertRaisesRegex(ValueError, "vault_icon_paths.g.dart"):
            self.check_inventory()

    def test_rejects_an_unused_flutter_declaration(self):
        source = self.root / icons.SOURCES / "flashlight.svg"
        shutil.copyfile(source, source.with_name("unused.svg"))
        targets = source.with_name("icons.json")
        declaration = json.loads(targets.read_text())
        declaration["unused"] = ["flutter"]
        targets.write_text(json.dumps(declaration))
        with self.assertRaisesRegex(ValueError, r"Flutter glyph callers.*missing .*unused"):
            self.check_inventory()

    def test_rejects_an_undeclared_caller(self):
        (self.root / "app/lib/extra_icon.dart").write_text(
            "const icon = VaultIcon(VaultGlyph.undeclared);\n"
        )
        with self.assertRaisesRegex(ValueError, r"Flutter glyph callers.*unexpected .*undeclared"):
            self.check_inventory()

    def test_rejects_a_stale_native_output(self):
        (self.root / icons.ANDROID_DRAWABLES / "vault_icon_unused.xml").touch()
        with self.assertRaisesRegex(ValueError, r"Generated Android drawables.*unexpected .*unused"):
            self.check_inventory()


class IOSCallerGuardTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.runner = self.root / icons.IOS_RUNNER
        self.runner.mkdir(parents=True)

    def test_no_enum_or_callers_requires_no_templates(self):
        self.assertEqual(icons.ios_callers(self.root), set())
        icons.check_output_inventory(self.root, set(), set())
        stale = self.root / icons.IOS_ASSETS / "VaultIcon_close.imageset"
        stale.mkdir(parents=True)
        with self.assertRaisesRegex(ValueError, "Generated iOS icon sets.*unexpected"):
            icons.check_output_inventory(self.root, set(), set())

    def test_missing_or_malformed_enum_rejects_references(self):
        for source in [
            "let image = IOSVaultIcon.close.image",
            "let icon: IOSVaultIcon",
            "enum IOSVaultIcon { case close }",
        ]:
            with self.subTest(source=source):
                (self.runner / "Icon.swift").write_text(source)
                with self.assertRaisesRegex(ValueError, "Cannot resolve the iOS icon enum"):
                    icons.ios_callers(self.root)

    def test_enum_still_requires_exact_callers(self):
        source = 'enum IOSVaultIcon: String {\n case close\n var image: UIImage { fatalError() }\n}\n'
        path = self.runner / "Icon.swift"
        path.write_text(source)
        with self.assertRaisesRegex(ValueError, "iOS icon callers.*missing .*close"):
            icons.ios_callers(self.root)
        path.write_text(source + "let image = IOSVaultIcon.close.image\n")
        self.assertEqual(icons.ios_callers(self.root), {"close"})


if __name__ == "__main__":
    unittest.main()
