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
R5_MANIFEST = ROOT / "scripts/fixtures/native-copy-catalog-r5.json"
ANDROID_CATALOG = ROOT / "app/android/app/src/main/res/values/strings.xml"
IOS_CATALOG = ROOT / "app/ios/Runner/Localizable.xcstrings"
IOS_BINDINGS = ROOT / "app/ios/Runner/NativeCopy.swift"
APPROVED_RETIRED_BINDINGS = {
    "android": (
        "native_phrase_expiry",
        "native_recovery_time_remaining",
    ),
    "ios": (
        "native_phrase_expiry",
        "native_recovery_time_remaining",
    ),
}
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
    binding_commit: str | None = None,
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
            source = (git_show(binding_commit, source_file) if binding_commit
                      else (ROOT / source_file).read_text())
            binding_found = binding_found or re.search(
                re.escape(entry["binding"]) + r"(?![A-Za-z0-9_])", source
            ) is not None
        if not binding_found:
            fail(f"{platform} {key}: binding is absent from all mapped source files")


def main() -> int:
    manifest = json.loads(MANIFEST.read_text())
    r5 = json.loads(R5_MANIFEST.read_text())
    if r5.get("schemaVersion") != 1:
        fail("unsupported R5 copy supplement schema")
    if sha256(MANIFEST.read_bytes()) != r5["priorManifestSha256"]:
        fail("original native-copy manifest changed")
    prior = r5["priorSnapshotCommit"]
    r5_base = r5["sourceEvidenceCommit"]
    for commit in (prior, r5_base):
        resolved = subprocess.check_output(
            ["git", "rev-parse", f"{commit}^{{commit}}"], cwd=ROOT, text=True
        ).strip()
        if resolved != commit:
            fail("copy supplement must use frozen full source SHAs")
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
    added_keys = r5["sharedKeys"]
    if added_keys != sorted(set(added_keys)) or set(added_keys) & set(manifest["sharedKeys"]):
        fail("R5 shared keys must be unique additions")
    keys = sorted(set(manifest["sharedKeys"]) | set(added_keys))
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

    catalogs = {"android": android, "ios": ios}
    retired_by_platform = r5["retiredBindings"]
    if set(retired_by_platform) != set(catalogs):
        fail("retired bindings must declare every platform exactly once")
    supplement_entries = set().union(
        *(set(section["entries"]) for section in r5["platforms"].values())
    )
    if not set(added_keys) <= supplement_entries:
        fail("every R5 shared key requires frozen source evidence")
    for platform, catalog in catalogs.items():
        original = manifest["platforms"][platform]
        supplemental = r5["platforms"][platform]
        # Preserve every original value/base oracle and its actual old binding.
        check_platform(platform, original, catalog, base, binding_commit=prior)
        check_platform(platform, supplemental, catalog, r5_base)
        superseded = r5["supersededBindings"][platform]
        for old_key, replacement in superseded.items():
            if old_key not in original["entries"] or replacement not in supplemental["entries"]:
                fail(f"{platform}: invalid explicitly superseded binding")
        retired = retired_by_platform[platform]
        if not isinstance(retired, list) or retired != sorted(set(retired)):
            fail(f"{platform}: retired bindings must be a sorted duplicate-free list")
        for key in retired:
            if key not in original["entries"]:
                if key in supplemental["entries"]:
                    fail(f"{platform} {key}: supplemental-only binding cannot be retired")
                fail(f"{platform} {key}: retired binding is not an original entry")
            if key in superseded:
                fail(f"{platform} {key}: binding cannot be both superseded and retired")
            entry = original["entries"][key]
            pattern = re.escape(entry["binding"]) + r"(?![A-Za-z0-9_])"
            if any(re.search(pattern, (ROOT / path).read_text())
                   for path in entry["sourceFiles"]):
                fail(f"{platform} {key}: retired binding is still present")
        approved_retired = list(APPROVED_RETIRED_BINDINGS[platform])
        if retired != approved_retired:
            fail(
                f"{platform}: unapproved retirement set; "
                f"expected {approved_retired!r}, got {retired!r}"
            )
        # Unchanged bindings still have to exist in the integrated source.
        # A longer identifier is not evidence of the old binding's survival.
        for key, entry in original["entries"].items():
            if key in superseded or key in retired:
                continue
            pattern = re.escape(entry["binding"]) + r"(?![A-Za-z0-9_])"
            if not any(re.search(pattern, (ROOT / path).read_text())
                       for path in entry["sourceFiles"]):
                fail(f"{platform} {key}: original active binding is absent")

    native_copy = IOS_BINDINGS.read_text()
    for key in set(manifest["platforms"]["ios"]["usedKeys"]) | set(r5["platforms"]["ios"]["usedKeys"]):
        if f'"{key}"' not in native_copy:
            fail(f"iOS resource key {key} is absent from NativeCopy.swift")

    if set(r5["currentSourceSha256"]) != set(manifest["currentSourceSha256"]):
        fail("R5 current source inventory must retain every frozen path")
    for path, expected in manifest["currentSourceSha256"].items():
        snapshot = subprocess.check_output(["git", "show", f"{prior}:{path}"], cwd=ROOT)
        if sha256(snapshot) != expected:
            fail(f"original source snapshot differs from the frozen manifest: {path}")
    for path, expected in r5["currentSourceSha256"].items():
        actual = sha256((ROOT / path).read_bytes())
        if actual != expected:
            fail(f"migrated source changed after review fixture was frozen: {path}")
    for path in manifest["removedSourcePaths"]:
        if (ROOT / path).exists():
            fail(f"retired source resource unexpectedly exists: {path}")

    print(
        "native copy catalog verified: "
        f"{len(keys)} shared keys, "
        f"{len(manifest['platforms']['android']['usedKeys']) - len(r5['supersededBindings']['android']) - len(retired_by_platform['android']) + len(r5['platforms']['android']['usedKeys'])} Android active bindings, "
        f"{len(manifest['platforms']['ios']['usedKeys']) - len(r5['supersededBindings']['ios']) - len(retired_by_platform['ios']) + len(r5['platforms']['ios']['usedKeys'])} iOS active bindings; "
        "original 111-key byte oracles preserved"
    )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (KeyError, TypeError, ValueError, VerificationError) as error:
        print(f"native copy catalog verification failed: {error}", file=sys.stderr)
        raise SystemExit(1)
