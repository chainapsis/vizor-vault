#!/usr/bin/env python3
"""Publish the same expanded code samples that readers see in the HTML."""
import json
import sys
from pathlib import Path


def chapters(items):
    for item in items:
        if "Chapter" in item:
            chapter = item["Chapter"]
            if chapter["path"]:
                yield chapter
            yield from chapters(chapter["sub_items"])


def render(context):
    # mdBook puts each renderer in a sibling directory. Serve all files together.
    site = Path(context["destination"]).parent / "html"
    title = context["config"]["book"]["title"]
    index = [f"# {title}", "", "> Wallet integration with the offline Zcash signer. Pre-release.", "",
             "[Complete guide](./llms-full.txt)", "", "## Chapters", ""]
    content = [f"# {title}"]
    for chapter in chapters(context["book"]["items"]):
        path = Path(chapter["path"])
        text = chapter["content"].strip()
        if "{{#include" in text:
            raise ValueError(f"Unexpanded example in {path}")
        target = site / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text + "\n", encoding="utf-8")
        index.append(f"- [{chapter['name']}](./{path.as_posix()})")
        content.append(text)
    (site / "llms.txt").write_text("\n".join(index) + "\n", encoding="utf-8")
    (site / "llms-full.txt").write_text("\n\n".join(content) + "\n", encoding="utf-8")


if __name__ == "__main__":
    render(json.load(sys.stdin))
