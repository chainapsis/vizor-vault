#!/usr/bin/env python3
"""Compare public synthetic runtime account exports with independent slot/identity witnesses."""
import base64
import hashlib
from pathlib import Path
import runpy

ABI = runpy.run_path(str(Path(__file__).with_name("check-mobile-abi.py")))


def account_parts(data):
    fields, offsets = ABI["decode_account_export"](data)
    # Strip only field 21. Keep the complete shielded disclosure in the fixture digest.
    identity = data[:offsets[3][1]] + data[offsets[4][1]:] if 21 in fields else data
    return identity, fields.get(21)


def verify_named_export(actual, identity_fixture, expected_name):
    identity, name = account_parts(actual)
    expected_identity, fixture_name = account_parts(identity_fixture)
    if (fixture_name is not None or not isinstance(expected_name, str)
            or not 1 <= len(expected_name.encode("utf-8")) <= 64
            or name != expected_name or identity != expected_identity):
        raise ValueError("Runtime account identity or independently selected name differs")
    return identity


def verify_pairing_evidence(value, identity_fixtures, export_sha256):
    if not isinstance(value, dict) or set(value) != {"exportSha256", "identitySha256", "name", "exportBase64"}:
        raise ValueError("Pairing evidence fields changed")
    if not isinstance(value["exportBase64"], str) or len(value["exportBase64"]) > 5500:
        raise ValueError("Unbounded pairing evidence")
    actual = base64.b64decode(value["exportBase64"], validate=True)
    if not 1 <= len(actual) <= 4096:
        raise ValueError("Unbounded pairing export")
    actual_sha = hashlib.sha256(actual).hexdigest()
    if actual_sha != export_sha256 or value["exportSha256"] != actual_sha:
        raise ValueError("Runtime export digest differs")
    if not identity_fixtures:
        raise ValueError("Missing static identity fixtures")
    for fixture in identity_fixtures:
        identity = verify_named_export(actual, fixture, value["name"])
        if value["identitySha256"] != hashlib.sha256(identity).hexdigest():
            raise ValueError("Static identity digest differs")
