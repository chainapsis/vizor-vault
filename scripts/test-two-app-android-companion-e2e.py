#!/usr/bin/env python3
"""Focused host tests for the Android-companion two-app runner contract."""
from __future__ import annotations

import importlib.util
from pathlib import Path
import unittest

SCRIPT = Path(__file__).with_name("two-app-android-companion-e2e.py")
SPEC = importlib.util.spec_from_file_location("two_app_android_companion_e2e", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class AndroidCompanionContractTest(unittest.TestCase):
    namespace = "0123456789abcdef"
    emulator = "emulator-5554"

    def setUp(self):
        self.package = MODULE.companion_package(self.namespace)
        self.exchange = MODULE.android_exchange_path(self.package, self.namespace)
        self.ready = {
            "schema": "vizor.offline-ordinary-input-ready.v1",
            "syntheticOnly": True,
            "namespace": self.namespace,
            "bundle": self.package,
            "simulator": self.emulator,
            "supportDirectory": self.exchange,
            "walletDbDestination": f"{self.exchange}/wallet.db",
            "fixtureManifestDestination": f"{self.exchange}/fixture-manifest.json",
            "fixtureReadyGate": f"{self.exchange}/fixture-ready.json",
            "signerReadyGate": f"{self.exchange}/signer-ready.json",
            "requestStagedGate": f"{self.exchange}/request-staged.json",
            "responseFramesDestination": f"{self.exchange}/response-frames.json",
        }

    def test_accepts_exact_owned_android_ready_contract(self):
        self.assertEqual(
            MODULE.validate_companion_ready(
                self.ready, self.namespace, self.package, self.emulator
            ),
            self.exchange,
        )

    def test_rejects_foreign_package_and_escaped_destination(self):
        for key, value in (
            ("bundle", "com.keplr.vizor"),
            ("walletDbDestination", "/data/local/tmp/wallet.db"),
            ("namespace", "fedcba9876543210"),
        ):
            changed = dict(self.ready)
            changed[key] = value
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                MODULE.validate_companion_ready(
                    changed, self.namespace, self.package, self.emulator
                )

    def test_package_requires_fresh_bounded_namespace(self):
        for namespace in ("ABCDEF0123456789", "0123", "0" * 17, "../owned-path-test"):
            with self.subTest(namespace=namespace), self.assertRaises(RuntimeError):
                MODULE.companion_package(namespace)

    def test_receipt_requires_exact_response_and_durable_retirement(self):
        response_hash = "ab" * 32
        fixture_url = "http://127.0.0.1:43127"
        receipt = {
            "schema": "vizor.offline-ordinary-receipt.v1",
            "syntheticOnly": True,
            "namespace": self.namespace,
            "status": "broadcasted",
            "responseSha256": response_hash,
            "lightwalletdUrl": fixture_url,
            "nativeHistoryObserved": True,
            "outboxAbsentAfterAck": True,
            "transientOwnerRetired": True,
        }
        MODULE.validate_receipt(receipt, self.namespace, response_hash, fixture_url)
        for key, value in (
            ("responseSha256", "cd" * 32),
            ("status", "submitted"),
            ("nativeHistoryObserved", False),
            ("outboxAbsentAfterAck", False),
            ("transientOwnerRetired", False),
        ):
            changed = dict(receipt)
            changed[key] = value
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                MODULE.validate_receipt(
                    changed, self.namespace, response_hash, fixture_url
                )

    def test_reverse_listing_requires_one_exact_port_mapping(self):
        MODULE.validate_reverse_listing(
            ["emulator-5554 tcp:43127 tcp:43127"], 43127
        )
        for listing in (
            [],
            ["emulator-5554 tcp:43128 tcp:43128"],
            [
                "emulator-5554 tcp:43127 tcp:43127",
                "emulator-5556 tcp:43127 tcp:43127",
            ],
        ):
            with self.subTest(listing=listing), self.assertRaises(RuntimeError):
                MODULE.validate_reverse_listing(listing, 43127)


if __name__ == "__main__":
    unittest.main()
