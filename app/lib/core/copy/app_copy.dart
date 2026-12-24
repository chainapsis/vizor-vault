import 'app_messages.dart';
import 'biometric_policy_copy.dart';
import '../native/biometric_policy_change.dart';
import '../l10n/vault_l10n.dart';

abstract final class AppCopy {
  static String? optional(AppMessage? value) =>
      value == null ? null : message(value);
  static String get walletUnavailable => l10n.walletUnavailable;

  static String message(AppMessage message) => switch (message) {
    AppMessage.biometricPolicyChangedFaceId => biometricPolicyChangeText(
      BiometricPolicyChange.faceId,
    ),
    AppMessage.biometricPolicyChangedTouchId => biometricPolicyChangeText(
      BiometricPolicyChange.touchId,
    ),
    AppMessage.biometricPolicyChangedOpticId => biometricPolicyChangeText(
      BiometricPolicyChange.opticId,
    ),
    AppMessage.biometricPolicyChangedFingerprint => biometricPolicyChangeText(
      BiometricPolicyChange.fingerprint,
    ),
    AppMessage.biometricPolicyChangedBiometrics => biometricPolicyChangeText(
      BiometricPolicyChange.biometrics,
    ),
    AppMessage.nativeCapabilityInspectionUnavailable =>
      l10n.nativeCapabilityInspectionIsUnavailable,

    AppMessage.accountDisplayExpired => l10n.thisAddressTimedOutCloseAnd,
    AppMessage.accountDisplayChoiceExpired => l10n.connectionQrExpiredChooseAQr,
    AppMessage.setupCompleted => l10n.vaultSetupCompletedKeepYourSecret,
    AppMessage.appSettingsUnavailable => l10n.couldntOpenAppSettingsOpenThis,
    AppMessage.setupUnverified => l10n.vaultSetupCouldNotBeConfirmed,
    AppMessage.establishedWalletMissing => l10n.theVaultOnThisPhoneIs,
    AppMessage.establishedProfileChanged =>
      l10n.thisPhonesWalletProtectionHasChanged,
    AppMessage.passphraseExpired => l10n.openingTimedOutEnterYourPassphrase,
    AppMessage.closeHiddenVaultFirst => l10n.thisOptionCantBeUsedIn,
    AppMessage.passphraseUnavailable =>
      l10n.openingWithAPassphraseIsUnavailable,
    AppMessage.walletChangeFailed => l10n.theWalletCouldNotBeChanged,
    AppMessage.walletChangeBusy => l10n.theWalletCouldNotBeChangedTryAgain,
    AppMessage.vaultCredentialChanged => l10n.vaultUnlockCredentialChanged,
    AppMessage.vaultCredentialChangeFailed => l10n.couldntChangeTheVaultPinOr,
    AppMessage.vaultSigningPolicyChangeFailed =>
      l10n.couldntChangeSigningConfirmationTryAgain,
    AppMessage.securityChangeExpired => l10n.thisChangeTimedOutTryAgain,
    AppMessage.securityChangeCapture => l10n.turnOffScreenRecordingOrMirroring,
    AppMessage.securityChangeScreenshot =>
      l10n.aScreenshotInterruptedThisChangeTry,
    AppMessage.securityChangeInvalid => l10n.checkYourInputAndTryAgain,
    AppMessage.vaultBiometricsChangeFailed =>
      l10n.couldntChangeBiometricsTryAgain,
    AppMessage.vaultFaceIdChangeFailed => l10n.couldntChangeFaceIdTryAgain,
    AppMessage.vaultTouchIdChangeFailed => l10n.couldntChangeTouchIdTryAgain,
    AppMessage.setupExpired => l10n.setupTimeRanOutStartAgain,
    AppMessage.setupCleanupUncertain => l10n.thisSetupStepCouldNotBe,
    AppMessage.setupIncomplete => l10n.vaultSetupDidNotFinishCheck,
    AppMessage.setupInterrupted => l10n.vaultSetupDidNotFinishStart,
    AppMessage.recoveryInterrupted => l10n.vaultSetupStoppedWhenVizorVault,
    AppMessage.recoveryScreenCaptureActive =>
      l10n.yourSecretPassphraseWasHiddenBecause,
    AppMessage.recoveryScreenshotTaken =>
      l10n.setupStoppedBecauseAScreenshotWas,
    AppMessage.recoveryScreenshotDiscarded =>
      l10n.setupStoppedBecauseAScreenshotWasTakenNothingWas,
    AppMessage.recoveryScreenshotExposure =>
      l10n.aScreenshotMayContainYourSecret,
    AppMessage.custodyCleanupUncertain => l10n.thisStepCouldNotBeClosed,
    AppMessage.accountDisplayFailed => l10n.theAccountQrCouldNotBe,
    AppMessage.accountRevealStorage => l10n.accountDetailsCouldNotBeShown,
    AppMessage.accountRevealActive => l10n.theAccountCouldNotBeRevealed,
    AppMessage.removalCancelled => l10n.removalCancelledThisVaultIsStill,
    AppMessage.removalUnconfirmed => l10n.vaultRemovalCouldNotBeConfirmed,
    AppMessage.removalCleanupUncertain => l10n.thisRemovalStepCouldNotBe,
    AppMessage.walletRemoved => l10n.vaultRemovedFromThisPhoneAny,
    AppMessage.notUnlocked => l10n.notUnlockedYouCanTryAgain,
    AppMessage.unifiedScanCleanup => l10n.vizorVaultCouldNotFinishClosing,
    AppMessage.sharedRequestCleanup =>
      l10n.vizorVaultCouldNotFinishClosingThisStepClose,
    AppMessage.remainingRequestsCancelled =>
      l10n.theRemainingRequestsWereCancelledWhen,
    AppMessage.addressCleanup => l10n.privateAddressCleanupCouldNotBe,
  };
}
