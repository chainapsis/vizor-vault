#!/usr/bin/env python3
"""Reject brittle source line references in tracked Markdown."""

from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


def check(root):
    result = subprocess.run(
        ["git", "grep", "-nE", "#L[0-9]+", "--", ":(icase)*.md", ":(icase)*.markdown"],
        cwd=root, stdout=subprocess.PIPE, text=True,
    )
    if result.returncode == 1:
        return ""
    result.check_returncode()
    return result.stdout


class DocLinks(unittest.TestCase):
    def test_tracked_links(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            subprocess.run(["git", "init", "-q"], cwd=root, check=True)
            page = root / "docs" / "test.md"
            page.parent.mkdir()
            page.write_text("[Limits](spec.md#limits) [symbol](src.rs)\n")
            (root / "untracked.md").write_text("src.rs#L5")
            subprocess.run(["git", "add", "docs"], cwd=root, check=True)
            self.assertEqual(check(root), "")
            page.write_text("[symbol](src.rs#L9)\n[range]: src.rs#L12-L34\n")
            self.assertEqual(len(check(root).splitlines()), 2)


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        unittest.main(argv=sys.argv[:1])
    matches = check(Path(__file__).resolve().parents[1])
    if matches:
        sys.exit(matches + "Link to the file and name its symbol or section.")
