#!/usr/bin/env python3
"""Check Flutter MethodChannel/EventChannel names and invokeMethod routes in both native adapters.

Use explicit failures throughout. A bare assert would disappear under Python -O.
"""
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
INVOKE = re.compile(r"\.invoke(?:Map|List)?Method(?:<[^()]*>)?\(\s*([^,\n)]*)")
LITERAL = re.compile(r"""['"](\w+)['"]""")


def sources(folder, suffix):
    files = {}
    for path in folder.rglob("*." + suffix):
        text = re.sub(r"//[^\n]*|/\*.*?\*/", "", path.read_text(), flags=re.S)
        if path.name in files and (path.name in FORWARDERS or path.name in INDIRECT or INVOKE.search(text)):
            raise ValueError(f"Ambiguous source owner {path.name}")
        files[path.name] = files.get(path.name, "") + "\n" + text
    return files


def methods(dart):
    routes = {}
    for name, text in dart.items():
        names = set()
        for argument in INVOKE.findall(text):
            literal = LITERAL.fullmatch(argument.strip())
            if literal:
                names.add(literal[1])
            elif name not in FORWARDERS and name not in INDIRECT:
                raise ValueError(f"Unclassified channel invocation in {name}")
        for wrapper in FORWARDERS.get(name, "").split():
            calls = re.findall(r"\b" + wrapper + r"""\s*\(\s*['"](\w+)['"]""", text)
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


def handlers(text):
    # Kotlin when labels, Swift case labels, and explicit method guards.
    labels = re.findall(r'(?m)^\s*(?:case\s+)?("[\w.]+"(?:\s*,\s*"[\w.]+")*)\s*(?:->|:)', text)
    names = set(re.findall(r'\bmethod\s*[!=]=\s*"(\w+)"', text))
    for label in labels:
        names.update(LITERAL.findall(label))
    for group in re.findall(r'\bcase\s+(\.\w+(?:\s*,\s*\.\w+)*)\s*:', text):
        names.update(re.findall(r'\.(\w+)', group))
    for group in re.findall(r'\bmethod\s+!?in\s+setOf\(([^)]*)\)', text):
        names.update(LITERAL.findall(group))
    for key, value in re.findall(r'const val (\w+) = "(\w+)"', text):
        if re.search(r'\b' + key + r'\s*->', text):
            names.add(value)
    return names


# Route small channels to their own handlers. The native channel delegates to
# feature-specific files, so inspect the remaining native adapters together.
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
        special_files = {owners[index] for owners in SPECIAL.values()}
        native = "\n".join(text for name, text in files.items() if name not in special_files)
        supported = {"native": handlers(native)}
        for channel, owners in SPECIAL.items():
            supported[channel] = handlers(files[owners[index]])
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
