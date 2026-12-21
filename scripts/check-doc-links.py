#!/usr/bin/env python3
"""Reject brittle source line references and broken relative links in tracked Markdown."""

if not __debug__:
    raise SystemExit("Optimized Python is forbidden for this verifier")

from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

LINK_RE = re.compile(r"""\[(?:[^\[\]]|\[[^\]]*\])*\]\(\s*(<[^>]+>|[^)\s]+)(?:\s+(?:"[^"]*"|'[^']*'|\([^)]*\)))?\s*\)""")
REFERENCE_RE = re.compile(r"(?m)^(?: {0,3}>[ \t]?)* {0,3}\[[^\]\n]+\]:\s*(<[^>]+>|\S+)")


def check(root):
    root = Path(root)
    errors = []
    result = subprocess.run(
        ["git", "grep", "-nE", "#L[0-9]+", "--", ":(icase)*.md", ":(icase)*.markdown"],
        cwd=root, stdout=subprocess.PIPE, text=True,
    )
    if result.returncode not in (0, 1):
        result.check_returncode()
    if result.stdout:
        errors.append(result.stdout.rstrip("\n"))

    tracked = subprocess.run(
        ["git", "ls-files", "--", ":(icase)*.md", ":(icase)*.markdown"],
        cwd=root, stdout=subprocess.PIPE, text=True, check=True,
    ).stdout.splitlines()
    for rel in tracked:
        page = root / rel
        if not page.is_file():
            continue
        text = re.sub(r"```.*?```", "", page.read_text(encoding="utf-8"), flags=re.S)
        for raw in LINK_RE.findall(text) + REFERENCE_RE.findall(text):
            target = raw.strip("<>")
            if target.startswith(("http://", "https://", "mailto:", "#")):
                continue
            file_part = target.split("#", 1)[0]
            if not file_part:
                continue
            resolved = (page.parent / file_part).resolve()
            if not resolved.is_relative_to(root.resolve()) or not resolved.exists():
                errors.append(f"{rel}: broken relative link target {target}")
    return "\n".join(errors)


class DocLinks(unittest.TestCase):
    def test_tracked_links(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            subprocess.run(["git", "init", "-q"], cwd=root, check=True)
            page = root / "docs" / "test.md"
            page.parent.mkdir()
            (root / "docs" / "spec.md").write_text("# Limits\n")
            (root / "docs" / "src.rs").write_text("fn f() {}\n")
            page.write_text("[Limits](spec.md#limits) [symbol](src.rs)\n")
            (root / "untracked.md").write_text("src.rs#L5")
            subprocess.run(["git", "add", "docs"], cwd=root, check=True)
            self.assertEqual(check(root), "")
            page.write_text("[symbol](src.rs#L9)\n[range]: src.rs#L12-L34\n")
            self.assertEqual(len(check(root).splitlines()), 2)
            page.write_text("[ref][key]\n[key]: <missing.md> 'reference'\n[bad](oops.md 'title')\n")
            self.assertIn("missing.md", check(root))
            self.assertIn("oops.md", check(root))
            for text in ("[a [nested]](lost.md)", "[a](lost.md (title))",
                         "> [key]: lost.md", "[bad](../../)"):
                page.write_text(text)
                self.assertIn("broken relative link", check(root))
            page.write_text("[missing](does-not-exist.md)\n")
            self.assertIn("broken relative link target does-not-exist.md", check(root))


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        unittest.main(argv=sys.argv[:1])
    matches = check(Path(__file__).resolve().parents[1])
    if matches:
        sys.exit(matches + "\nLink to an existing file and name its symbol or section.")
