#!/usr/bin/env python3
"""Verify the byte-exact native copy-catalog migration fixture.

This is a standalone review tool. It intentionally does not participate in the
mandatory build gates and does not execute either mobile application.
"""

from __future__ import annotations

import hashlib
import json
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[1]
MANIFEST = ROOT / "scripts/fixtures/native-copy-catalog-v1.json"
ANDROID_CATALOG = ROOT / "app/android/app/src/main/res/values/strings.xml"
IOS_CATALOG = ROOT / "app/ios/Runner/Localizable.xcstrings"
IOS_BINDINGS = ROOT / "app/ios/Runner/NativeCopy.swift"
SAFE_ARGUMENT_NAMES = {
    "count",
    "face",
    "minimum",
    "minutes",
    "next",
    "ordinal",
    "position",
    "seconds",
}
STRING_LITERAL = re.compile(r'(?<![A-Za-z0-9_])"((?:\\.|[^"\\])*)"', re.DOTALL)


class VerificationError(RuntimeError):
    pass


def fail(message: str) -> None:
    raise VerificationError(message)


def git_show(commit: str, path: str) -> str:
    result = subprocess.run(
        ["git", "show", f"{commit}:{path}"],
        cwd=ROOT,
        check=False,
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        fail(f"cannot read {path} at {commit}: {result.stderr.strip()}")
    return result.stdout


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def decoded_source_literals(source: str) -> set[str]:
    values: set[str] = set()
    for match in STRING_LITERAL.finditer(source):
        value = match.group(1)
        value = value.replace(r"\n", "\n").replace(r'\"', '"')
        value = value.replace(r"\'", "'").replace(r"\\", "\\")
        values.add(value)
    return values


def canonical_template(value: str) -> str:
    value = re.sub(r"%\d+\$(0?\d*)d", lambda match: "%" + match.group(1) + "d", value)
    value = re.sub(r"\\\([^)]*\)", "%d", value)
    value = re.sub(r"\$\{[^}]*\}", "%d", value)
    return re.sub(
        r"\$(?:face|position|ordinal|count|minimum|seconds|minutes)", "%d", value
    )


def android_catalog() -> dict[str, str]:
    values: dict[str, str] = {}
    for element in ET.parse(ANDROID_CATALOG).getroot().findall("string"):
        key = element.attrib["name"]
        value = "".join(element.itertext())
        value = value.replace(r"\n", "\n").replace(r"\'", "'").replace(r"\\", "\\")
        values[key] = value
    return values


def ios_catalog() -> dict[str, str]:
    document = json.loads(IOS_CATALOG.read_text())
    if document.get("sourceLanguage") != "en" or document.get("version") != "1.0":
        fail("iOS catalog language/version changed")
    values: dict[str, str] = {}
    for key, entry in document["strings"].items():
        if entry.get("extractionState") != "manual":
            fail(f"iOS key {key} is no longer manually owned")
        unit = entry["localizations"]["en"]["stringUnit"]
        if unit.get("state") != "translated":
            fail(f"iOS key {key} is not translated")
        values[key] = unit["value"]
    return values


def check_base_evidence(entry: dict[str, Any], base: str) -> None:
    evidence = entry["baseEvidence"]
    mode = evidence["mode"]
    if mode == "xml-resource":
        path = evidence["path"]
        source = git_show(base, path)
        root = ET.fromstring(source)
        actual = {
            node.attrib["name"]: "".join(node.itertext())
            for node in root.findall("string")
        }.get(evidence["resourceKey"])
        if actual != entry["value"]:
            fail(f"{entry['key']}: base XML resource does not match the frozen value")
        return

    literal_values: list[str] = []
    for literal_evidence in evidence["literals"]:
        path = literal_evidence["path"]
        literal = literal_evidence["value"]
        if literal not in decoded_source_literals(git_show(base, path)):
            fail(f"{entry['key']}: base literal is absent from {path}: {literal!r}")
        literal_values.append(literal)

    if mode == "literal":
        if not any(canonical_template(literal) == canonical_template(entry["value"])
                   for literal in literal_values):
            fail(f"{entry['key']}: base literal/template differs from the frozen value")
    elif mode == "composed":
        composed = literal_values[0].replace(
            evidence["placeholder"], literal_values[1]
        )
        if composed != entry["value"]:
            fail(f"{entry['key']}: composed base copy differs from the frozen value")
    elif mode == "formatted-expression":
        if evidence["renderedTemplate"] != entry["value"]:
            fail(f"{entry['key']}: formatted base template differs from the frozen value")
    else:
        fail(f"{entry['key']}: unsupported base evidence mode {mode!r}")


def check_arguments(platform: str, entry: dict[str, Any]) -> None:
    arguments = entry["publicArguments"]
    for argument in arguments:
        name = argument["name"]
        if name not in SAFE_ARGUMENT_NAMES:
            fail(f"{platform} {entry['key']}: unapproved template argument {name!r}")
        if argument["type"] not in {"Int", "int"}:
            fail(f"{platform} {entry['key']}: template argument is not a bounded integer")
        if argument["classification"] != "public presentation value":
            fail(f"{platform} {entry['key']}: template argument is not public presentation data")


def check_platform(
    platform: str,
    section: dict[str, Any],
    catalog: dict[str, str],
    base: str,
) -> None:
    entries = section["entries"]
    used_keys = section["usedKeys"]
    if sorted(entries) != used_keys:
        fail(f"{platform}: entry keys and used-key list differ")

    for key in used_keys:
        entry = entries[key]
        if entry["key"] != key:
            fail(f"{platform}: entry key mismatch for {key}")
        if catalog[key] != entry["value"]:
            fail(f"{platform} {key}: catalog bytes differ from the frozen value")
        check_arguments(platform, entry)
        check_base_evidence(entry, base)
        binding_found = False
        for source_file in entry["sourceFiles"]:
            source = (ROOT / source_file).read_text()
            binding_found = binding_found or entry["binding"] in source
        if not binding_found:
            fail(f"{platform} {key}: binding is absent from all mapped source files")


def main() -> int:
    manifest = json.loads(MANIFEST.read_text())
    if manifest.get("schemaVersion") != 1:
        fail("unsupported native-copy manifest schema")

    base = manifest["baseCommit"]
    resolved = subprocess.check_output(
        ["git", "rev-parse", f"{base}^{{commit}}"], cwd=ROOT, text=True
    ).strip()
    if resolved != base:
        fail("base commit is not a frozen full SHA")

    android = android_catalog()
    ios = ios_catalog()
    keys = manifest["sharedKeys"]
    if sorted(android) != keys or sorted(ios) != keys:
        fail("Android/iOS catalogs do not have the exact frozen shared key set")

    exceptions = manifest["platformSpecificOriginalValues"]
    for key in keys:
        if key in exceptions:
            expected = exceptions[key]
            if android[key] != expected["android"] or ios[key] != expected["ios"]:
                fail(f"{key}: intentional platform-specific copy changed")
        elif canonical_template(android[key]) != canonical_template(ios[key]):
            fail(f"{key}: platform values differ without an approved exception")

    check_platform("android", manifest["platforms"]["android"], android, base)
    check_platform("ios", manifest["platforms"]["ios"], ios, base)

    native_copy = IOS_BINDINGS.read_text()
    for key in manifest["platforms"]["ios"]["usedKeys"]:
        if f'"{key}"' not in native_copy:
            fail(f"iOS resource key {key} is absent from NativeCopy.swift")

    for path, expected in manifest["currentSourceSha256"].items():
        actual = sha256((ROOT / path).read_bytes())
        if actual != expected:
            fail(f"migrated source changed after review fixture was frozen: {path}")
    for path in manifest["removedSourcePaths"]:
        if (ROOT / path).exists():
            fail(f"retired source resource unexpectedly exists: {path}")

    print(
        "native copy catalog verified: "
        f"{len(keys)} shared keys, "
        f"{len(manifest['platforms']['android']['usedKeys'])} Android bindings, "
        f"{len(manifest['platforms']['ios']['usedKeys'])} iOS bindings"
    )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (KeyError, TypeError, ValueError, VerificationError) as error:
        print(f"native copy catalog verification failed: {error}", file=sys.stderr)
        raise SystemExit(1)
