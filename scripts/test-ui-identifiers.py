#!/usr/bin/env python3
"""Host checks for the cross-platform control identifier contract.

These checks do not establish native accessibility/runtime acceptance. The
existing signing UI and platform gates must still exercise the actual nodes.
"""

from pathlib import Path
import re
import unittest
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parents[1]
ANDROID = ROOT / "app/android/app/src"


def source(path):
    return (ROOT / path).read_text()


def enum_body(text, name):
    start = text.index("enum class " + name)
    opening = text.index("{", start)
    depth = 1
    for index in range(opening + 1, len(text)):
        depth += (text[index] == "{") - (text[index] == "}")
        if depth == 0:
            return text[opening + 1:index]
    raise AssertionError("unterminated enum " + name)


def untyped_ios_tap_calls(text):
    """Find app helper calls while leaving native XCTest member taps alone."""
    violations = []
    for match in re.finditer(r"\b(?:self\s*\.\s*)?tap\s*\(", text):
        # A receiver's member call is not this class's bare/self helper.
        if text[:match.start()].rstrip().endswith("."):
            continue
        if not re.match(r"\s*identifier\s*:", text[match.end():]):
            violations.append(text.count("\n", 0, match.start()) + 1)
    return violations


class UiIdentifierContractTests(unittest.TestCase):
    def test_flutter_roles_are_closed_unique_and_have_no_private_values(self):
        text = source("app/lib/ui/vault_semantic_ids.dart")
        roles = re.findall(r"static const (\w+)\s*=\s*'([^']+)';", text)
        values = [value for _, value in roles]
        self.assertTrue({"vault.screen.home", "vault.review.approve", "vault.response.done",
                         "vault.action.scan_request", "vault.qr.next_frame"}.issubset(values))
        self.assertEqual(len(values), len(set(values)))
        for value in values:
            self.assertRegex(value, r"^vault\.[a-z0-9_]+(?:\.[a-z0-9_]+)+$")
        self.assertNotRegex(text, r"(?i)(hash|slug|replaceall)\(")

    def test_real_android_flutter_roles_exist_in_the_production_contract(self):
        dart = source("app/lib/ui/vault_semantic_ids.dart")
        production = set(re.findall(r"static const \w+\s*=\s*'([^']+)';", dart))
        kotlin = (ANDROID / "nativeE2eTest/kotlin/com/chainapsis/seal/FlutterSemanticIdentifiers.kt").read_text()
        for name in ("FlutterControlId", "FlutterScreenId"):
            values = re.findall(r'"(vault\.[a-z0-9_.]+)"', enum_body(kotlin, name))
            self.assertTrue(values)
            with self.subTest(enum=name):
                self.assertFalse(set(values) - production)

    def test_native_android_identifier_references_have_declared_resources(self):
        ids = ET.parse(ANDROID / "main/res/values/ids.xml").getroot()
        declared = {item.attrib["name"] for item in ids if item.attrib.get("type") == "id"}
        self.assertTrue(declared)
        self.assertEqual(len(declared), len(list(ids)))
        self.assertTrue(all(not name.startswith("vault_test_") for name in declared))
        test_ids = ET.parse(ANDROID / "e2e/res/values/ids.xml").getroot()
        test_declared = {
            item.attrib["name"] for item in test_ids if item.attrib.get("type") == "id"
        }
        self.assertEqual(len(test_declared), len(list(test_ids)))
        self.assertTrue(all(name.startswith("vault_test_") for name in test_declared))
        self.assertFalse(declared & test_declared)
        references = set()
        for directory in ("main", "e2e", "nativeE2eTest"):
            for path in (ANDROID / directory).rglob("*.kt"):
                references.update(re.findall(r"R\.id\.((?:vault_native|vault_test)_\w+)", path.read_text()))
        self.assertTrue(references)
        self.assertFalse(references - declared - test_declared)
        main = "\n".join(path.read_text() for path in (ANDROID / "main").rglob("*.kt"))
        self.assertNotRegex(main, r"R\.id\.vault_test_")

    def test_app_owned_control_actions_do_not_regain_text_fallbacks(self):
        ios = source("app/ios/RunnerAppUITests/AppFlowUITests.swift")
        self.assertIn('private func tap(identifier: String)', ios)
        self.assertIn('NSPredicate(format: "identifier == %@", identifier)', ios)
        self.assertNotIn('private func tap(_ label: String)', ios)
        self.assertNotIn('tapLegacyFixtureAction', ios)
        self.assertEqual(untyped_ios_tap_calls(ios), [],
                         'App helper actions require tap(identifier:), including dynamic/self calls')
        action = ios.split('private func tap(identifier: String)', 1)[1].split(
            '\n  private func', 1)[0]
        self.assertIn('uniqueAction(identifier: identifier)', action)
        self.assertNotIn('element(label)', action)
        self.assertNotRegex(action, r'(?i)(slug|hash|replacingOccurrences)\(')
        for name in ('CreationModeInstrumentation.kt', 'RecoveryInstrumentation.kt'):
            android = (ANDROID / 'nativeE2eTest/kotlin/com/chainapsis/seal' / name).read_text()
            with self.subTest(android=name):
                self.assertIn('private fun clickFlutter(id: FlutterControlRole)', android)
                self.assertNotRegex(android, r'\bclickFlutter\(\s*"')
                self.assertNotRegex(android, r'private fun clickFlutter\(labels?: String')
                self.assertIn('node.viewIdResourceName == id.value', android)
                self.assertTrue('root.packageName' in android, name)


    def test_untyped_ios_action_mutations_are_rejected(self):
        ios = source("app/ios/RunnerAppUITests/AppFlowUITests.swift")
        anchor = r'      let summaryIdentifier = "vault.review.output.\(index).summary"'
        self.assertEqual(ios.count(anchor), 1)
        self.assertEqual(untyped_ios_tap_calls(ios), [])
        for call in (
            'tap("Recipient 2")',
            'tap(summary)',
            'tap(prefix + summary)',
            'tap(\n        summary\n      )',
            'self.tap(summary)',
            'self . tap (summary)',
            'self.tap(\n        summary\n      )',
        ):
            with self.subTest(call=call):
                mutated = ios.replace(anchor, anchor + "\n      " + call, 1)
                self.assertEqual(len(untyped_ios_tap_calls(mutated)), 1)

    def test_typed_ids_and_native_fixture_member_taps_remain_allowed(self):
        for call in (
            'tap(identifier: summaryIdentifier)',
            'self.tap(identifier: "vault.action.close")',
            'tap(\n identifier : role\n)',
            'native.tap()',
            'native . tap ()',
            'app.buttons["Allow"].tap()',
            'app.alerts["vault.test.auth.dialog"].buttons["Cancel"].tap()',
            'self.app.buttons["Allow"].tap()',
        ):
            with self.subTest(call=call):
                self.assertEqual(untyped_ios_tap_calls(call), [])


if __name__ == "__main__":
    unittest.main()
