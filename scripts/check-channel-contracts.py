#!/usr/bin/env python3
"""Check Flutter MethodChannel/EventChannel names and invokeMethod routes in both native adapters.

Use explicit failures throughout. A bare assert would disappear under Python -O.
"""
from collections import Counter
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
DART = ROOT / "app/lib"
KOTLIN = ROOT / "app/android/app/src/main/kotlin/com/keplr/vizor/vault"
SWIFT = ROOT / "app/ios/Runner"
# Pin each endpoint to its owner so swapping two names cannot preserve parity.
# The per-view suffix is checked separately. The fixture channel is debug-only.
CHANNELS = {
    "native": ("native_client.dart", "MainActivity.kt", "NativeBridge.swift"),
    "camera": ("camera_permission_client.dart", "MainActivity.kt", "QRCameraRegistration.swift"),
    "qr-camera": ("qr_camera.dart", "QrCameraView.kt", "QRCameraRegistration.swift"),
    "home_presentation": ("home_presentation_client.dart", "HomePresentationEffects.kt", "HomePresentationEffects.swift"),
    "home_motion": ("home_presentation_client.dart", "HomePresentationEffects.kt", "HomePresentationEffects.swift"),
    "app_appearance": ("app_appearance_client.dart", "AppAppearanceChannel.kt", "AppThemePreferences.swift"),
    "keyboard_toolbar": ("keyboard_toolbar.dart", "KeyboardFrame.kt", "KeyboardToolbarHandler.swift"),
    "secret": ("credential_operation_contract.dart", "CredentialOperationProtocol.kt", "IOSCredentialChannel.swift"),
}
PREFIX = "com.keplr.vizor.vault/"
# Platform-specific methods. Only Android publishes a durable setup interruption receipt.
ANDROID_ONLY = {"acknowledgeSetupInterruption", "readConnectionSettings", "openConnectionSettings", "recommendedToastTimeout"}
IOS_ONLY = {"startConnectionPath", "stopConnectionPath", "prepareSecretInput", "knock", "unlock"}
# Wrappers that forward their first argument to invokeMethod or invokeMapMethod.
FORWARDERS = {
    "haptics.dart": "_playStrong",
    "home_presentation_client.dart": "_command",
    "presentation_preferences_client.dart": "_invoke",
    "address_check_client.dart": "_call _close",
    "unified_scan_client.dart": "_invoke _expectStatus",
    "app_appearance_client.dart": "_invoke",
    "auto_lock_client.dart": "_invoke",
    "recovery_client.dart": "_invoke _observe",
    "signing_round_client.dart": "_invoke _close",
    "account_avatar_client.dart": "_invoke",
    "passphrase_client.dart": "_retire",
    "retirement_client.dart": "_invoke",
    "vault_client.dart": "_observe _passcodeAction",
}
# Names selected via a field, a conditional, or a credential envelope.
INDIRECT = {
    "experimental_setting_client.dart": "oneTimeAddressVerificationRead oneTimeAddressVerificationSet",
    "pin_shuffle_controller.dart": "pinShuffleRead pinShuffleWrite pinShuffleSetupRead pinShuffleSetupComplete",
    "password_keyboard_preference.dart": "passwordKeyboardRead passwordKeyboardWrite",
    "account_client.dart": "revealReceiveAddress revealQuantumSafeAccount revealAccount",
    "signer_network_client.dart": "networkSwitch",
    "phrase_view_client.dart": "launchPhraseView",
    "signing_round_client.dart": "finishSharedSpend",
    "vault_client.dart": "vaultInspect configureVaultBiometrics configureVaultSigningSettings",
    "recovery_client.dart": "continueSetupFlow",
}
INVOKE = re.compile(r"\.\s*invoke(?:Map|List)?Method\b")
CALL = re.compile(r"\s*(?:<[^()]*>)?\s*\(")
ARG_TOKEN = re.compile(r"""'(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*"|[(),\[\]{}]""")


def arguments(text, pattern=INVOKE):
    for invocation in pattern.finditer(text):
        call = CALL.match(text, invocation.end())
        if not call:
            raise ValueError("Unclassified channel invocation syntax")
        depth = 0
        for token in ARG_TOKEN.finditer(text, call.end()):
            if not depth and token[0] in ",)":
                yield " ".join(text[call.end():token.start()].split())
                break
            if token[0] in "([{":
                depth += 1
            elif token[0] in ")]}":
                depth -= 1
        else:
            raise ValueError("Unterminated channel invocation")


LITERAL = re.compile(r"""['"](\w+)['"]""")


def strip_comments(text, suffix):
    string = r'(?s:"{3}.*?"{3}|"(?:\\.|[^"\\])*")'
    if suffix != "swift":
        string += r"|(?s:'{3}.*?'{3}|'(?:\\.|[^'\\])*')"
    tokens = re.compile(string + r"|//[^\n]*|(?s:/\*.*?\*/)")
    return tokens.sub(lambda m: " " if m[0].startswith("/") else m[0], text)


def sources(folder, suffix):
    files = {}
    for path in folder.rglob("*." + suffix):
        text = strip_comments(path.read_text(), suffix)
        if path.name in files and (path.name in FORWARDERS or path.name in INDIRECT or INVOKE.search(text)):
            raise ValueError(f"Ambiguous source owner {path.name}")
        files[path.name] = files.get(path.name, "") + "\n" + text
    return files


# Dynamic invocations are reviewed by expression and multiplicity. Being a
# forwarding file does not authorize another dynamic endpoint.
DYNAMIC = {
    "haptics.dart": ["pattern"],
    "presentation_preferences_client.dart": ["method", "method"],
    "experimental_setting_client.dart": ["method"],
    "app_appearance_client.dart": ["method"],
    "auto_lock_client.dart": ["method"],
    "password_keyboard_preference.dart": ["value == null ? 'passwordKeyboardRead' : 'passwordKeyboardWrite'"],
    "pin_shuffle_controller.dart": ["method ?? (value == null ? 'pinShuffleRead' : 'pinShuffleWrite')"],
    "home_presentation_client.dart": ["method"],
    "signing_round_client.dart": ["method"],
    "recovery_client.dart": ["command"],
    "unified_scan_client.dart": ["method"],
    "retirement_client.dart": ["method"],
    "vault_client.dart": ["method", "method"],
    "passphrase_client.dart": ["method"],
    "account_avatar_client.dart": ["method"],
    "address_check_client.dart": ["method"],
}


def methods(dart):
    routes = {}
    for name, text in dart.items():
        names = set()
        dynamic = []
        for argument in arguments(text):
            literal = LITERAL.fullmatch(argument.strip())
            if literal:
                names.add(literal[1])
            else:
                dynamic.append(argument.strip())
        if Counter(dynamic) != Counter(DYNAMIC.get(name, [])):
            raise ValueError(f"Unclassified channel invocation in {name}")
        for wrapper in FORWARDERS.get(name, "").split():
            calls = []
            forwarded = []
            expected = {
                ("address_check_client.dart", "_call"): ["method"],
                ("unified_scan_client.dart", "_invoke"): ["method"],
                ("recovery_client.dart", "_invoke"): ["command"],
                ("signing_round_client.dart", "_invoke"): ["method"],
            }
            for arg in arguments(text, re.compile(r"\b" + wrapper + r"\b(?=\s*\()")):
                literal = LITERAL.fullmatch(arg)
                if literal:
                    calls.append(literal[1])
                elif arg not in ("String method", "String command", "String pattern"):
                    forwarded.append(arg)
            if forwarded != expected.get((name, wrapper), []):
                raise ValueError(f"Unclassified forwarder {name} {wrapper}")
            if not calls:
                raise ValueError(f"Missing calls to {name} {wrapper}")
            names.update(calls)
        for method in INDIRECT.get(name, "").split():
            if method not in LITERAL.findall(text):
                raise ValueError(f"Missing Dart method {name} {method}")
            names.add(method)
        for method in names:
            routes[method] = name
    return routes


# Only adapters dispatching the native channel may supply route evidence.
# Observers, validation tables and test fixtures can repeat the same names.
NATIVE = {
    "Android": """
        MainActivity.kt AndroidScanSession.kt AndroidSetupSession.kt AndroidWalletActions.kt
        AutoLock.kt ConnectionSettings.kt VaultObservationChannel.kt WalletPresentationChannel.kt
        WalletSettingsChannel.kt AndroidWalletSecurityLogObserver.kt
    """.split(),
    "iOS": """
        NativeBridge+Purpose.swift NativeBridge+Setup.swift NativeBridge+ScanSession.swift
        SettingsGuidance.swift WalletPresentationChannel.swift WalletSettingsChannel.swift IOSWalletSecurityLogObserver.swift
    """.split(),
}


def dispatch_bodies(text, owner):
    # Keep only direct branches, excluding nested switches and callbacks.
    selector = r"switch\s+call\.method|when\s*\(\s*call\.method\s*\)"
    if owner == "WalletPresentationChannel.swift":
        selector = r"switch\s+self"
    tokens = re.compile(r'"(?:\\.|[^"\\])*"|[{}]')
    end = 0
    spans = list(direct_spans(text))
    for start in re.finditer(r"\b(?:" + selector + r")\s*\{", text):
        if start.start() < end or not any(a <= start.start() < b for a, b in spans):
            continue  # A nested dispatch is conditional on the outer route.
        depth = 1
        cursor = start.end()
        body = []
        for token in tokens.finditer(text, cursor):
            if token[0] == "{":
                if depth == 1:
                    body.append(text[cursor:token.start()])
                depth += 1
            elif token[0] == "}":
                depth -= 1
                if depth == 0:
                    body.append(text[cursor:token.start()])
                    end = token.end()
                    yield "\n".join(body)
                    break
                if depth == 1:
                    cursor = token.end()
        else:
            raise ValueError(f"Unclosed channel dispatcher in {owner}")


def dispatcher_scopes(text):
    # Only named dispatch functions and registered method closures count.
    starts = re.compile(r"\b(?:fun|func)\s+(?:handle(?:NetworkChannelCall|ExperimentalSettingCall|RoundCall|AddressCloseCall|ScanPresentationCall|UnifiedCall|WalletAction|Selection|Avatar|Permission|Purpose|SetupFlow|Scan|MethodCall)?|onMethodCall|read|route|passwordKeyboard|pinShuffle|keyboardPreference)\s*\((?:[^{};]|=\s*\{[^{}]*\})*?\)\s*[^{};\n]*\{|\.setMethodCallHandler\s*\{")
    tokens = re.compile(r'"(?:\\.|[^"\\])*"|[{}]')
    for start in starts.finditer(text):
        depth = 1
        for token in tokens.finditer(text, start.end()):
            depth += (token[0] == "{") - (token[0] == "}")
            if not depth:
                yield text[start.end():token.start()]
                break


def direct_spans(scope):
    """Keep dispatch labels, but ignore guards inside nested branches or closures."""
    tokens = re.compile(r'"(?:\\.|[^"\\])*"|[{}]')
    depth = cursor = 0
    for token in tokens.finditer(scope):
        if token[0] == "{":
            if not depth:
                yield cursor, token.start()
            depth += 1
        elif token[0] == "}":
            depth -= 1
            if not depth:
                cursor = token.end()
    yield cursor, len(scope)


def handlers(text, owner):
    original = text
    text = "\n".join(dispatcher_scopes(text))
    direct = "\n".join(text[a:b] for a, b in direct_spans(text))
    if owner in {"AppAppearanceChannel.kt", "AppThemePreferences.swift"}:
        # Both platforms delegate keyboard preferences under the appearance exclusion.
        for group in re.finditer(r'(?:if|guard)\s+[^{}]*"appAppearanceRead"[^{}]*"appAppearanceWrite"[^{}]*\{([^{}]+)', text):
            direct += "\n" + group[1]
    names = set(re.findall(r'\bcall\.method\s*[!=]=\s*"(\w+)"', direct))
    for group in re.findall(r'\bcall\.method\s+!?in\s+setOf\(([^)]*)\)', direct):
        names.update(LITERAL.findall(group))
    for body in dispatch_bodies(text, owner):
        pattern = r'(?m)^\s*("[\w.]+"(?:\s*,\s*"[\w.]+")*)\s*->' if owner.endswith(".kt") else (
            r'(?m)^\s*case\s+("[\w.]+"(?:\s*,\s*"[\w.]+")*)\s*:'
        )
        for label in re.findall(pattern, body):
            names.update(LITERAL.findall(label))
        if owner == "WalletPresentationChannel.swift":
            for group in re.findall(r'\bcase\s+(\.\w+(?:\s*,\s*\.\w+)*)\s*:', body):
                names.update(re.findall(r'\.(\w+)', group))
        for key, value in re.findall(r'const val (\w+) = "(\w+)"', original):
            if re.search(r'\b' + key + r'\s*->', body):
                names.add(value)
    return names


SPECIAL = {
    "camera": ("camera_permission_client.dart", "AndroidCameraSession.kt", "QRCameraRegistration.swift"),
    "qr-camera": ("qr_camera.dart", "QrCameraView.kt", "QRCameraView.swift"),
    "home_presentation": ("home_presentation_client.dart haptics.dart", "HomePresentationEffects.kt", "HomePresentationEffects.swift"),
    "app_appearance": ("app_appearance_client.dart pin_shuffle_controller.dart password_keyboard_preference.dart",
                       "AppAppearanceChannel.kt", "AppThemePreferences.swift"),
    "keyboard_toolbar": ("keyboard_toolbar.dart secret_text_field.dart", "KeyboardFrame.kt", "KeyboardToolbarHandler.swift"),
}


def check(dart, kotlin, swift):
    for channel, owners in CHANNELS.items():
        for files, owner in zip((dart, kotlin, swift), owners):
            literal = re.escape(PREFIX + channel)
            if not re.search(r"""['"]""" + literal + r"""['"]""", files[owner]):
                raise ValueError(f"Missing channel {channel} in {owner}")
    for files, owner, constants in (
        (kotlin, "MainActivity.kt", {"CHANNEL_NAME": "native", "CAMERA_CHANNEL_NAME": "camera",
                                    "CAMERA_VIEW_TYPE": "qr-camera"}),
        (swift, "QRCameraRegistration.swift", {"permissionChannelName": "camera", "viewType": "qr-camera"}),
        (kotlin, "HomePresentationEffects.kt", {"METHOD_CHANNEL": "home_presentation", "MOTION_CHANNEL": "home_motion"}),
        (swift, "HomePresentationEffects.swift", {"methodChannelName": "home_presentation", "motionChannelName": "home_motion"}),
    ):
        for symbol, channel in constants.items():
            values = re.findall(r'\b(?:val|let)\s+' + symbol + r'\s*=\s*"([^"]+)"', files[owner])
            if values != [PREFIX + channel]:
                raise ValueError(f"Wrong binding for {symbol} in {owner}")
    main = re.sub(r"\s+", "", kotlin["MainActivity.kt"])
    for registration in (
        "MethodChannel(CredentialWorkMessenger(flutterEngine.dartExecutor.binaryMessenger,registry::transportFailed),CHANNEL_NAME).also{accountChannel=it}.setMethodCallHandler",
        "MethodChannel(flutterEngine.dartExecutor.binaryMessenger,CAMERA_CHANNEL_NAME).setMethodCallHandler(scanSession::handlePermission)",
        "registerViewFactory(CAMERA_VIEW_TYPE,createQrCameraViewFactory(",
    ):
        if main.count(registration) != 1:
            raise ValueError("Wrong Android dispatcher registration")
    for files in (dart, kotlin, swift):
        declared = set(re.findall(re.escape(PREFIX) + r"([\w-]+)", "\n".join(files.values())))
        unexpected = declared - CHANNELS.keys() - {"fixture-network"}
        if unexpected:
            raise ValueError(f"Unclassified channels: {sorted(unexpected)}")
    for files, owner, binding in (
        (dart, "secret_channel_exchange.dart", "messenger.send(credentialChannelName,"),
        (kotlin, "CredentialOperationChannel.kt", "setMessageHandler(CredentialOperationProtocol.channel)"),
        (swift, "IOSCredentialChannel.swift", "setMessageHandlerOnChannel(Self.name,"),
        (kotlin, "HomePresentationEffects.kt", "MethodChannel(messenger, METHOD_CHANNEL)"),
        (kotlin, "HomePresentationEffects.kt", "EventChannel(messenger, MOTION_CHANNEL)"),
        (swift, "HomePresentationEffects.swift", "FlutterMethodChannel(name: methodChannelName,"),
        (swift, "HomePresentationEffects.swift", "FlutterEventChannel(name: motionChannelName,"),
        (kotlin, "MainActivity.kt", ", CAMERA_CHANNEL_NAME)"),
        (swift, "QRCameraRegistration.swift", "name: Self.permissionChannelName,"),
        (kotlin, "KeyboardFrame.kt", "MethodChannel(messenger, CHANNEL)"),
        (dart, "qr_camera.dart", PREFIX + "qr-camera/$id'"),
        (kotlin, "QrCameraView.kt", '"$VIEW_CHANNEL_PREFIX/$viewId"'),
        (swift, "QRCameraView.swift", PREFIX + r'qr-camera/\(lease.viewId)"'),
        (kotlin, "MainActivity.kt", PREFIX + 'qr-camera"'),
        (kotlin, "MainActivity.kt", ", CHANNEL_NAME)"),
        (swift, "NativeBridge.swift", "name: Self.channelName,"),
        (dart, "haptics.dart", PREFIX + "home_presentation'"),
        (dart, "secret_text_field.dart", PREFIX + "keyboard_toolbar'"),
    ):
        if re.sub(r"\s+", "", binding) not in re.sub(r"\s+", "", files[owner]):
            raise ValueError(f"Missing channel binding in {owner}: {binding}")
    for channel, (owner, _, _) in CHANNELS.items():
        if channel == "secret":
            continue
        kind = "EventChannel" if channel == "home_motion" else "MethodChannel"
        pattern = kind + r"""\(\s*['"]""" + re.escape(PREFIX + channel) + r"""(?:/\$id)?['"]"""
        if not re.search(pattern, dart[owner]):
            raise ValueError(f"Missing {kind} for {channel} in {owner}")
    routes = methods(dart)
    for index, (files, excluded, platform) in enumerate(
        ((kotlin, IOS_ONLY, "Android"), (swift, ANDROID_ONLY, "iOS")), start=1
    ):
        supported = {"native": set().union(*(handlers(files[name], name) for name in NATIVE[platform]))}
        for channel, owners in SPECIAL.items():
            name = owners[index]
            supported[channel] = handlers(files[name], name)
        for method, owner in sorted(routes.items()):
            channel = next((key for key, group in SPECIAL.items() if owner in group[0].split()), "native")
            if method not in excluded and method not in supported[channel]:
                raise ValueError(f"{platform} missing handler for {channel}/{method} from {owner}")
    print(f"Verified {len(CHANNELS)} channel names and {len(routes)} method routes")


if __name__ == "__main__":
    try:
        check(sources(DART, "dart"), sources(KOTLIN, "kt"), sources(SWIFT, "swift"))
    except (OSError, KeyError, ValueError) as error:
        sys.exit(str(error))
