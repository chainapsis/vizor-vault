#!/usr/bin/env python3
"""Break one thing at a time and require the localization check to name it."""
import importlib.util
import json
from pathlib import Path
import runpy
import shutil
import tempfile
import unittest

SCRIPT = Path(__file__).with_name("check-localization.py")
SPEC = importlib.util.spec_from_file_location("localization", SCRIPT)
CHECK = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHECK)
ROOT = Path(__file__).resolve().parents[1]
INPUTS = ["app/lib", "app/ios/Runner/Localizable.xcstrings", "app/ios/Runner/InfoPlist.xcstrings",
          "app/ios/Runner/AppLanguage.swift", "app/ios/Runner.xcodeproj/project.pbxproj",
          "app/android/app/build.gradle.kts", "app/android/app/src/main/res",
          "app/android/app/src/main/kotlin/com/keplr/vizor/vault/AppLanguage.kt"]
KO, ZH, EN = (f"app/lib/l10n/{name}" for name in ("source/app_ko.arb", "app_zh.arb", "app_en.arb"))


class LocalizationCheckTest(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.root = Path(self.folder.name)
        for name in INPUTS:
            source, target = ROOT / name, self.root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copytree(source, target) if source.is_dir() else shutil.copy(source, target)

    def message(self, path, key, value):
        messages = json.loads((self.root / path).read_text())
        if value is None:
            del messages[key]
        else:
            messages[key] = value
        (self.root / path).write_text(json.dumps(messages, ensure_ascii=False))

    def replace(self, path, old, new):
        text = (self.root / path).read_text()
        self.assertIn(old, text)
        (self.root / path).write_text(text.replace(old, new, 1))

    def reports(self, expected):
        found = "\n".join(CHECK.errors(self.root))
        self.assertIn(expected, found)

    def test_the_repository_passes(self):
        self.assertEqual(list(CHECK.errors(self.root)), [])

    def test_a_missing_translation(self):
        self.message(ZH, "slideToSign", None)
        self.reports("zh: slideToSign is missing")

    def test_english_left_in_a_translation(self):
        self.message(KO, "slideToSign", "Slide to sign")
        self.reports("ko: slideToSign is not translated")

    def test_a_dropped_placeholder(self):
        self.message(ZH, "wrongNetworkRefusal", "网络不一致：{walletName}")
        self.reports("zh: wrongNetworkRefusal drops ['requestNetwork', 'walletNetwork']")

    def test_an_undeclared_placeholder(self):
        self.message(KO, "removesVault", "‘{name}’ {vault} 금고를 삭제해요.")
        self.reports("ko: removesVault uses undeclared ['vault']")

    def test_wording_that_reveals_a_passphrase_account(self):
        self.message(ZH, "thisOptionCantBeUsedIn", "隐藏账户无法使用此选项。")
        self.reports("zh: thisOptionCantBeUsedIn uses forbidden")

    def test_a_hedged_korean_particle(self):
        self.message(KO, "removesVault", "‘{name}’을(를) 삭제해요.")
        self.reports("ko: removesVault uses forbidden")

    def test_a_particle_stays_with_the_quote_or_bracket_before_it(self):
        keep_words = runpy.run_path(str(ROOT / "scripts/generate-korean-arb.py"))["keep_words"]
        for text in ("‘보기’를 누른", "“보기”를 누른", "Vault)로 이동", "‘{account}’의 주소"):
            shipped = keep_words(text)
            self.assertEqual(shipped.replace("\u200d", ""), text)
            self.assertRegex(shipped, "[’”)]\u200d[가-힣]")
        self.assertNotIn("\u200d", keep_words("’ 를"))

    def test_a_stale_korean_build(self):
        self.message(KO, "slideToSign", "밀어서 서명하기")
        self.reports("app_ko.arb is stale")

    def test_missing_native_copy(self):
        self.replace("app/android/app/src/main/res/values-ko/strings.xml", "native_biometric_cancel", "other")
        self.reports("Android ko: native_biometric_cancel is missing or unknown")
        catalog = self.root / "app/ios/Runner/Localizable.xcstrings"
        strings = json.loads(catalog.read_text())
        del strings["strings"]["native_screen_hidden_title"]["localizations"]["zh-Hans"]
        catalog.write_text(json.dumps(strings))
        self.reports("iOS zh-Hans: Localizable native_screen_hidden_title is missing")

    def test_a_language_one_platform_does_not_declare(self):
        self.replace("app/ios/Runner.xcodeproj/project.pbxproj", '				"zh-Hans",\n', "")
        self.reports("Xcode declares ['en', 'ko']")

    def test_an_app_bundle_that_splits_languages(self):
        self.replace("app/android/app/build.gradle.kts", "enableSplit = false", "enableSplit = true")
        self.reports("Android app bundles split languages")

    def test_wording_that_reads_as_a_private_key(self):
        self.message(KO, "shieldedOnly", "비공개 키만")
        self.message(ZH, "shieldedOnly", "仅隐私密钥")
        self.reports("ko: shieldedOnly uses forbidden")
        self.reports("zh: shieldedOnly uses forbidden")

    def test_a_choice_only_one_platform_offers(self):
        path = "app/android/app/src/main/kotlin/com/keplr/vizor/vault/AppLanguage.kt"
        self.replace(path, 'KOREAN("ko", AppLanguage.KOREAN)', 'KOREAN("kr", AppLanguage.KOREAN)')
        self.replace(path, 'KOREAN("ko")', 'KOREAN("kr")')
        text = (self.root / path).read_text().replace('"ko" ->', '"kr" ->')
        (self.root / path).write_text(text)
        self.reports("AppLanguage.kt offers ['en', 'system', 'zh-Hans']")

    def test_english_written_into_a_screen(self):
        self.replace("app/lib/features/setup/screens/welcome_screen.dart", "label: l10n.setUpNewVault",
                     "label: 'Set up new vault'")
        self.reports("'Set up new vault' is written into the code")


if __name__ == "__main__":
    unittest.main()
