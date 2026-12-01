#!/usr/bin/env python3
"""Validate public test-fixture selection; never selects an app or ABI network."""
import argparse
import json
import re
import os
import sys


def fixture_network(value: str, *, require_explicit: bool = False) -> str:
    if value == "" and not require_explicit:
        return "testnet"
    if value not in {"mainnet", "testnet"}:
        raise ValueError("Select one public fixture network: mainnet or testnet")
    return value


def verify_runtime_network_entry(raw: str, expected_fixture: str) -> dict:
    fixture_network(expected_fixture, require_explicit=True)
    matches = re.findall(r"^INSTRUMENTATION_RESULT: runtimeNetworkEntry=([^\r\n]{1,1024})$", raw, re.MULTILINE)
    if len(matches) != 1:
        raise RuntimeError("Missing or ambiguous actual Settings network entry")
    value = json.loads(matches[0])
    expected = {"coldNetwork": "mainnet", "fixtureNetwork": expected_fixture,
                "observedRuntimeNetwork": expected_fixture,
                "selectedThroughSettings": expected_fixture != "mainnet"}
    if not isinstance(value, dict) or value != expected or \
            type(value.get("selectedThroughSettings")) is not bool:
        raise RuntimeError("Public fixture and observed runtime network do not match")
    return value


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--require-explicit", action="store_true")
    args = parser.parse_args()
    try:
        print(fixture_network(os.environ.get("VAULT_E2E_FIXTURE_NETWORK", ""),
                              require_explicit=args.require_explicit))
    except ValueError as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
