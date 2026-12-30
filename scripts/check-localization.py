#!/usr/bin/env python3
"""Check that every shipped language covers every message, offline.

Compares the ARB catalogs, the text iOS and Android draw themselves, and the
places each platform declares its languages. Also rejects display text written
straight into Dart, which no translation can reach. It cannot judge meaning or
tone: a native reader still does that.
"""
import importlib.util
import json
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
L10N = Path("app/lib/l10n")
# Shipped language: ARB file, Apple locale, Android resource folder.
LANGUAGES = {
    "en": ("app_en.arb", "en", "values"),
    "ko": ("source/app_ko.arb", "ko", "values-ko"),
    "zh": ("app_zh.arb", "zh-Hans", "values-b+zh+Hans"),
}
SCRIPTS = {"ko": r"[\uac00-\ud7a3]", "zh": r"[\u4e00-\u9fff]"}
# Names, codes and formats that read the same in every language.
SAME_TEXT = {
    "androidGooglePlay", "faceId", "labelValue", "resumedQuizAnnouncement", "touchId", "opticId", "iosAppStore", "ironwood", "orchard",
    "pin", "qrPart", "sapling", "shift", "vaultCountOfFive", "wifi",
    "native_biometric_face_id", "native_biometric_touch_id",
}
FORBIDDEN = {
    # A translation never says more about a passphrase account than English.
    "ko": [r"숨은", r"숨겨진", r"비밀 계정", r"을\(를\)", r"를\(을\)", r"이\(가\)", r"\(으\)로",
           r"은\(는\)", r"차폐", r"퀀텀 세이프", r"지갑", r"비공개 ?키", r"인출"],
    "zh": [r"隐藏账户", r"隐藏保险库", r"隐私密钥", r"您", r"数字密码", r"金库", r"签署请求", r"钱包", r"[,!?;]$"],
}
# A brace straight after a select case, like m1{Jan}, opens its text instead.
PLACEHOLDER = re.compile(r"(?<![A-Za-z0-9])\{(\w+)(?=[,}])")
LITERAL_FILES = re.compile(r"/(l10n|debug)/|\.g\.dart$|recovery_dictionary\.dart$")
# Display-shaped literals that are not copy: names, wire values and diagnostics.
LITERALS = {
    "Vizor Vault", "Vizor Wallet", "Vizor\\u00A0Wallet", "Android", "iOS", "Android StrongBox", "StrongBox",
    "ABC", "KEY", "SHACKLE", "Curve", "Hg", "Cube.001", "Cube.003", "Cube.004", "Cylinder.001", "Geist", "Geist Mono", "Young Serif", "Courier", "Roboto",
    "CupertinoSystemDisplay", "CupertinoSystemText", "MaterialSymbolsRounded", "Material Symbols Rounded",
    "Paper Shaders liquid-metal", "ZEC", "TAZ", "UA", "P2PKH", "P2SH", "TEX", "Sapling", "Sprout",
    "Face ID", "Touch ID", "Optic ID", "Fingerprint", "Biometrics", "VIZOR_DEGOOGLED",
    "CredentialToken", "RecoveryWordsPayload", "SecretPayload", "Slide to sign",
}


def load(root, path):
    return json.loads((root / path).read_text())


def names(message):
    return set(PLACEHOLDER.findall(message))


def catalog_errors(root):
    catalogs = {code: {k: v for k, v in load(root, L10N / files[0]).items() if not k.startswith("@")}
                for code, files in LANGUAGES.items()}
    raw = load(root, L10N / LANGUAGES["en"][0])
    english = catalogs["en"]
    for code, messages in catalogs.items():
        for key in sorted(english.keys() ^ messages.keys()):
            yield f"{code}: {key} is {'missing' if key in english else 'unknown'}"
        for key in sorted(english.keys() & messages.keys()):
            text = messages[key]
            declared = set(raw.get(f"@{key}", {}).get("placeholders", {}))
            if not text.strip():
                yield f"{code}: {key} is empty"
            if names(text) - declared:
                yield f"{code}: {key} uses undeclared {sorted(names(text) - declared)}"
            # `os` only selects between two names for one thing, so a language
            # with a single name leaves it out.
            if (names(english[key]) - {"count"}) - names(text):
                yield f"{code}: {key} drops {sorted(names(english[key]) - names(text))}"
            if text.count("{") != text.count("}"):
                yield f"{code}: {key} has unbalanced braces"
            yield from language_errors(code, key, text)


def language_errors(code, key, text):
    if code in SCRIPTS and key not in SAME_TEXT and not re.search(SCRIPTS[code], text):
        yield f"{code}: {key} is not translated: {text!r}"
    for pattern in FORBIDDEN.get(code, ()):
        if re.search(pattern, text):
            yield f"{code}: {key} uses forbidden {pattern!r}: {text!r}"


def korean_errors(root):
    spec = importlib.util.spec_from_file_location("korean", Path(__file__).with_name("generate-korean-arb.py"))
    korean = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(korean)
    if (root / korean.OUTPUT).read_text() != korean.build((root / korean.SOURCE).read_text()):
        yield f"{korean.OUTPUT} is stale. Run python3 scripts/generate-korean-arb.py"


def native_errors(root):
    for name in ("Localizable", "InfoPlist"):
        for key, entry in load(root, f"app/ios/Runner/{name}.xcstrings")["strings"].items():
            if entry.get("shouldTranslate") is False:
                continue
            english = entry["localizations"].get("en", {}).get("stringUnit", {}).get("value", "")
            for code, (_, apple, _) in LANGUAGES.items():
                text = entry["localizations"].get(apple, {}).get("stringUnit", {}).get("value", "")
                if not text:
                    yield f"iOS {apple}: {name} {key} is missing"
                elif re.findall(r"%\S", text) != re.findall(r"%\S", english):
                    yield f"iOS {apple}: {name} {key} changes its arguments"
                else:
                    yield from (f"iOS {error}" for error in language_errors(code, key, text))
    folder = root / "app/android/app/src/main/res"
    android = {code: {node.get("name"): node for node in ET.parse(folder / files[2] / "strings.xml").getroot()}
               for code, files in LANGUAGES.items()}
    wanted = {key for key, node in android["en"].items() if node.get("translatable") != "false"}
    for code, strings in android.items():
        for key in sorted(wanted ^ {k for k, node in strings.items() if node.get("translatable") != "false"}):
            yield f"Android {code}: {key} is missing or unknown"
        for key in sorted(wanted & strings.keys()):
            yield from (f"Android {error}" for error in language_errors(code, key, strings[key].text or ""))


def declaration_errors(root):
    regions = re.search(r"knownRegions = \((.*?)\);", (root / "app/ios/Runner.xcodeproj/project.pbxproj").read_text(),
                        re.S)[1]
    declared = {part.strip().strip('"') for part in regions.split(",")} - {"", "Base"}
    if declared != {files[1] for files in LANGUAGES.values()}:
        yield f"Xcode declares {sorted(declared)}"
    folders = {path.parent.name for path in (root / "app/android/app/src/main/res").glob("values*/strings.xml")}
    if folders != {files[2] for files in LANGUAGES.values()}:
        yield f"Android declares {sorted(folders)}"
    # Play installs only the languages the phone uses, unless the bundle keeps them together.
    if not re.search(r"bundle \{\s*language \{\s*enableSplit = false\s*\}",
                     (root / "app/android/app/build.gradle.kts").read_text()):
        yield "Android app bundles split languages, so the app may offer one that is not installed"
    for path in ("app/lib/core/l10n/app_language.dart", "app/ios/Runner/AppLanguage.swift",
                 "app/android/app/src/main/kotlin/com/keplr/vizor/vault/AppLanguage.kt"):
        choices = set(re.findall(r"""['"](system|en|ko|zh-Han[st])['"]""", (root / path).read_text()))
        if path.endswith(".swift"):
            choices.add("system")  # An implicit raw value.
        if choices != {"system", "en", "ko", "zh-Hans"}:
            yield f"{path} offers {sorted(choices)}"


def literals(source):
    """Dart string literals with their line, skipping comments."""
    index, line = 0, 1
    while index < len(source):
        if source.startswith("//", index):
            end = source.find("\n", index)
            index = len(source) if end < 0 else end
            continue
        char = source[index]
        if char == "\n":
            line += 1
        if char not in "'\"":
            index += 1
            continue
        raw = index > 0 and source[index - 1] == "r" and not source[index - 2:index - 1].isalnum()
        quote = source[index:index + 3] if source[index:index + 3] in ("'''", '"""') else char
        end, depth = index + len(quote), 0
        while end < len(source):
            if depth == 0 and not raw and source[end] == "\\":
                end += 2
                continue
            if not raw and source.startswith("${", end):
                depth += 1
                end += 2
                continue
            if depth:
                depth += (source[end] == "{") - (source[end] == "}")
            elif source.startswith(quote, end):
                break
            end += 1
        yield index, line, source[index + len(quote):end]
        line += source.count("\n", index, end)
        index = end + len(quote)


NOT_SHOWN = re.compile(
    r"(ValueKey(<\w+>)?\(|identifier:|MethodChannel\(|debugLabel:|fontFamily:|RegExp\(|assert\([^;]*|"
    r"(State|Argument|Unsupported)Error\(|FormatException\(|FlutterError\(|debugPrint\(|fromEnvironment\()\s*$")


def inline_errors(root, files=None):
    for path in files or sorted((root / "app/lib").rglob("*.dart")):
        name = path.relative_to(root).as_posix()
        if LITERAL_FILES.search(name):
            continue
        source = path.read_text()
        lines = source.split("\n")
        for start, line, body in literals(source):
            if lines[line - 1].lstrip().startswith(("import", "export", "part ")):
                continue
            words = re.sub(r"\$\{[^}]*\}|\$\w+|\\u[0-9A-Fa-f]{4}|\\n", " ", body).strip()
            shown = re.search(r"[A-Za-z]{2,}\s+[A-Za-z]{2,}", words) or re.match(r"[A-Z][a-z]{2,}", words)
            if not shown or body in LITERALS or NOT_SHOWN.search(source[max(0, start - 80):start]):
                continue
            if (name, body) in DIAGNOSTIC:
                continue
            yield f"{name}:{line}: {body!r} is written into the code. Move it to {L10N}/app_en.arb"


# Text for a developer, an error object or a native wire field; never shown.
DIAGNOSTIC = {
    ("app/lib/core/design/widgets/ascii_field.dart", "one sprite for every character the picture can ask for"),
    ("app/lib/core/design/widgets/vault_identity.dart",
     "VaultIdentityScope.of() requires a VaultIdentityScope ancestor."),
    ("app/lib/core/design/accessibility/vault_semantic_ids.dart", "unknown profile image id"),
    ("app/lib/core/design/accessibility/vault_semantic_ids.dart", "review output index must be non-negative"),
    ("app/lib/core/native/credential_operation_contract.dart", "CredentialFailure(${code.name})"),
    ("app/lib/core/review/review_projection_failure.dart", "Invalid native review projection"),
    ("app/lib/features/home/screens/home_content.dart", "Home padlock could not be drawn: $error"),
    ("app/lib/features/recovery/state/quiz_display_controller.dart", "quiz advance"),
    ("app/lib/features/signing/review/review_presentation.dart", "Must be unsigned"),
    ("app/lib/features/signing/review/signing_intent_review.dart", "A member review presents its Rust member amounts."),
    ("app/lib/features/signing/state/shared_request_controller.dart", "presentation lease"),
    ("app/lib/features/signing/state/shared_request_controller.dart", "response frame"),
    ("app/lib/features/wallet/state/account_display_name_controller.dart", "Account display name is too long"),
    ("app/lib/features/wallet/state/account_display_name_controller.dart", "Invalid account display name"),
}


def errors(root):
    for check in (catalog_errors, korean_errors, native_errors, declaration_errors, inline_errors):
        yield from check(root)


def main():
    found = list(errors(ROOT))
    if found:
        sys.exit("\n".join(found))
    count = sum(not key.startswith("@") for key in load(ROOT, L10N / "app_en.arb"))
    print(f"Verified {count} messages in {len(LANGUAGES)} languages, native copy and locale declarations")


if __name__ == "__main__":
    main()
