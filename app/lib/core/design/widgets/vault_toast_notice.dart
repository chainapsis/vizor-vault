import '../../copy/app_copy.dart';
import '../../copy/app_messages.dart';
import '../../copy/controller_copy.dart';
import '../../copy/controller_messages.dart';

enum VaultToastTone { neutral, error }

/// A transient outcome whose copy comes only from the approved message catalog.
final class VaultToastNotice {
  const VaultToastNotice._(this.code, this.tone);

  final Enum code;
  final VaultToastTone tone;

  String get text => switch (code) {
    AppMessage value => AppCopy.message(value),
    ControllerMessageCode value => controllerMessageText(
      ControllerMessage(value),
    ),
    _ => throw StateError('Unsupported toast code'),
  };

  static VaultToastNotice? fromCode(Enum? code) => switch (code) {
    AppMessage.closeHiddenVaultFirst ||
    AppMessage.vaultCredentialChanged ||
    ControllerMessageCode.connectionCleared ||
    ControllerMessageCode.connectionClearedWithLocation ||
    ControllerMessageCode.addressCheckClosed ||
    ControllerMessageCode.requestClosed ||
    ControllerMessageCode.scanStopped ||
    ControllerMessageCode.responseHidden => VaultToastNotice._(
      code!,
      VaultToastTone.neutral,
    ),
    AppMessage.vaultCredentialChangeFailed ||
    AppMessage.vaultSigningPolicyChangeFailed ||
    AppMessage.securityChangeExpired ||
    AppMessage.securityChangeCapture ||
    AppMessage.securityChangeScreenshot ||
    AppMessage.securityChangeInvalid ||
    AppMessage.vaultBiometricsChangeFailed ||
    AppMessage.vaultFaceIdChangeFailed ||
    AppMessage.vaultTouchIdChangeFailed ||
    ControllerMessageCode.experimentalSettingSaveFailed ||
    ControllerMessageCode.connectionSettingsOpenFailed ||
    ControllerMessageCode.applicationSettingsOpenFailed => VaultToastNotice._(
      code!,
      VaultToastTone.error,
    ),
    _ => null,
  };
}

bool isVaultToastCode(Enum? code) => VaultToastNotice.fromCode(code) != null;
