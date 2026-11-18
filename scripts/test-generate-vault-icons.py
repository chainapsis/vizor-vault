#!/usr/bin/env python3
"""Check exported SVG coordinate normalization without changing source art."""

import importlib.util
from pathlib import Path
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


if __name__ == "__main__":
    unittest.main()
