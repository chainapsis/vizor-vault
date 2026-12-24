#!/usr/bin/env python3
"""Build app/lib/l10n/app_ko.arb from the translator-facing source/app_ko.arb.

Flutter breaks Korean between any two syllables, splitting words. The shipped
file joins the characters of each word with U+200D, which draws nothing and
only removes the break, so lines break at spaces. Translators edit the source
and never see the joiners. Vizor Wallet ships the same rule; U+2060 is avoided
because system fonts lack it and split the text into font runs.
"""
import argparse
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
SOURCE = Path("app/lib/l10n/source/app_ko.arb")
OUTPUT = Path("app/lib/l10n/app_ko.arb")
JOINER = "\u200d"


def hangul(char):
    return "\uac00" <= char <= "\ud7a3"


def word(char):
    return hangul(char) or (char.isascii() and char.isalnum())


def joined(left, right):
    if word(left) and word(right):
        return hangul(left) or hangul(right)
    # A particle follows a closing quote or bracket without a space: ‘보기’를.
    # A placeholder and the syllables written against it: {count}개, 총{count}.
    return (left in "’”)}" and hangul(right)) or (hangul(left) and right == "{")


def argument_ranges(text):
    """ICU syntax between a brace and its first case: never touch keywords."""
    skipped, index = set(), 0
    while (index := text.find("{", index)) >= 0:
        end = index + 1
        while end < len(text) and text[end] not in "{}":
            end += 1
        if text[end:end + 1] == "{" and "," in text[index:end]:
            # {count, plural, other{ : join nothing up to the case body.
            skipped.update(range(index, end + 1))
            index = end
        index += 1
    return skipped


def keep_words(text):
    text = text.replace(JOINER, "")
    skipped = argument_ranges(text)
    out = []
    for index, char in enumerate(text):
        out.append(char)
        after = index + 1
        if after < len(text) and index not in skipped and after not in skipped \
                and joined(char, text[after]):
            # A closing brace that ends an ICU case is followed by a space or
            # another case, never by a syllable, so only placeholders reach here.
            out.append(JOINER)
    return "".join(out)


def build(source):
    messages = json.loads(source)
    shipped = {key: value if key.startswith("@") else keep_words(value)
               for key, value in messages.items()}
    return json.dumps(shipped, ensure_ascii=False, indent=2) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    expected = build((ROOT / SOURCE).read_text())
    output = ROOT / OUTPUT
    if not args.check:
        output.write_text(expected)
    elif not output.exists() or output.read_text() != expected:
        sys.exit(f"{OUTPUT} is stale. Run python3 scripts/generate-korean-arb.py")


if __name__ == "__main__":
    main()
