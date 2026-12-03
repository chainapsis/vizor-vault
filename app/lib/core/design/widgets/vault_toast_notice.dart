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
    AppMessage.passphraseOpened ||
    AppMessage.passphraseClosed ||
    AppMessage.passphraseCancelled ||
    AppMessage.vaultCredentialChanged ||
    AppMessage.phraseHidden ||
    AppMessage.accountQrCancelled ||
    AppMessage.removalCancelled ||
    ControllerMessageCode.addressCheckClosed ||
    ControllerMessageCode.requestClosed ||
    ControllerMessageCode.scanStopped ||
    ControllerMessageCode.responseHidden => VaultToastNotice._(
      code!,
      VaultToastTone.neutral,
    ),
    AppMessage.appearanceSaveFailed ||
    AppMessage.vaultCredentialChangeFailed ||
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
