import '../native/biometric_policy_change.dart';

/// Presentation codes only; no authentication, custody or route authority.
enum AppMessage {
  nativeCapabilityInspectionUnavailable,

  accountDisplayExpired,
  accountDisplayChoiceExpired,
  setupCompleted,
  appSettingsUnavailable,
  setupUnverified,
  establishedWalletMissing,
  establishedProfileChanged,
  passphraseExpired,
  passphraseUnavailable,
  closeHiddenVaultFirst,
  walletChangeFailed,
  walletChangeBusy,
  vaultCredentialChanged,
  vaultCredentialChangeFailed,
  vaultSigningPolicyChangeFailed,
  securityChangeExpired,
  securityChangeCapture,
  securityChangeScreenshot,
  securityChangeInvalid,
  vaultBiometricsChangeFailed,
  vaultFaceIdChangeFailed,
  vaultTouchIdChangeFailed,
  setupExpired,
  setupCleanupUncertain,
  setupIncomplete,
  setupInterrupted,
  recoveryInterrupted,
  recoveryScreenCaptureActive,
  recoveryScreenshotTaken,
  recoveryScreenshotDiscarded,
  recoveryScreenshotExposure,
  phraseInterrupted,
  phraseScreenshotExposure,
  phraseScreenshotTaken,
  custodyCleanupUncertain,
  phraseExpired,
  phraseUnavailable,
  phraseIncompleteActive,
  phraseIncompleteStorage,
  accountDisplayFailed,
  accountRevealStorage,
  accountRevealActive,
  biometricPolicyChangedFaceId,
  biometricPolicyChangedTouchId,
  biometricPolicyChangedOpticId,
  biometricPolicyChangedFingerprint,
  biometricPolicyChangedBiometrics,
  removalCancelled,
  removalUnconfirmed,
  removalCleanupUncertain,
  walletRemoved,
  notUnlocked,
  unifiedScanCleanup,
  sharedRequestCleanup,
  remainingRequestsCancelled,
  addressCleanup,
}

AppMessage biometricChangeFailedAppMessage(String? name) => switch (name) {
  'Face ID' => AppMessage.vaultFaceIdChangeFailed,
  'Touch ID' => AppMessage.vaultTouchIdChangeFailed,
  _ => AppMessage.vaultBiometricsChangeFailed,
};

AppMessage biometricPolicyChangeAppMessage(BiometricPolicyChange change) =>
    switch (change) {
      BiometricPolicyChange.faceId => AppMessage.biometricPolicyChangedFaceId,
      BiometricPolicyChange.touchId => AppMessage.biometricPolicyChangedTouchId,
      BiometricPolicyChange.opticId => AppMessage.biometricPolicyChangedOpticId,
      BiometricPolicyChange.fingerprint =>
        AppMessage.biometricPolicyChangedFingerprint,
      BiometricPolicyChange.biometrics =>
        AppMessage.biometricPolicyChangedBiometrics,
    };

bool isBiometricPolicyChangeAppMessage(AppMessage? message) => const {
  AppMessage.biometricPolicyChangedFaceId,
  AppMessage.biometricPolicyChangedTouchId,
  AppMessage.biometricPolicyChangedOpticId,
  AppMessage.biometricPolicyChangedFingerprint,
  AppMessage.biometricPolicyChangedBiometrics,
}.contains(message);
