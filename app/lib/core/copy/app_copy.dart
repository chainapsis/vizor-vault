import 'app_messages.dart';
import 'biometric_policy_copy.dart';
import '../native/biometric_policy_change.dart';

abstract final class AppCopy {
  static String? optional(AppMessage? value) =>
      value == null ? null : message(value);
  static const walletUnavailable = 'Vault unavailable';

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
      'Native capability inspection is unavailable.',

    AppMessage.accountDisplayExpired =>
      'Account QR expired. Tap Show account QR to show a new QR.',
    AppMessage.accountDisplayChoiceExpired =>
      'Account QR expired. Choose a QR again.',
    AppMessage.setupCompleted =>
      'Vault setup completed. Keep your secret passphrase safe.',
    AppMessage.appSettingsUnavailable =>
      "Couldn't open app settings. Open this app's settings manually.",
    AppMessage.setupUnverified => 'Vault setup could not be confirmed. Keep your secret passphrase and check this vault before continuing.',
    AppMessage.establishedWalletMissing => 'The vault on this phone is no longer available. Keep your secret passphrase before choosing a recovery option.',
    AppMessage.establishedProfileChanged => 'This phone’s wallet protection has changed. Keep your secret passphrase and check this vault before continuing.',
    AppMessage.passphraseExpired =>
      'Opening timed out. Enter your passphrase again to start over.',
    AppMessage.closeHiddenVaultFirst =>
      "This option can't be used in the current vault.",
    AppMessage.passphraseUnavailable =>
      'Opening with a passphrase is unavailable on this phone.',
    AppMessage.walletChangeFailed => 'The wallet could not be changed. Close and reopen the app before continuing.',
    AppMessage.walletChangeBusy =>
      'The wallet could not be changed. Try again.',
    AppMessage.vaultCredentialChanged => 'Vault unlock credential changed.',
    AppMessage.vaultCredentialChangeFailed =>
      'Couldn’t change the vault PIN or password. Try again.',
    AppMessage.vaultSigningPolicyChangeFailed =>
      'Couldn’t change signing confirmation. Try again.',
    AppMessage.securityChangeExpired => 'This change timed out. Try again.',
    AppMessage.securityChangeCapture =>
      'Turn off screen recording or mirroring and try again.',
    AppMessage.securityChangeScreenshot =>
      'A screenshot interrupted this change. Try again in private.',
    AppMessage.securityChangeInvalid => 'Check your input and try again.',
    AppMessage.vaultBiometricsChangeFailed =>
      "Couldn't change biometrics. Try again.",
    AppMessage.vaultFaceIdChangeFailed => "Couldn't change Face ID. Try again.",
    AppMessage.vaultTouchIdChangeFailed =>
      "Couldn't change Touch ID. Try again.",
    AppMessage.setupExpired =>
      'Setup time ran out. Start again in a private space.',
    AppMessage.setupCleanupUncertain => 'This setup step could not be closed safely. Close and reopen the app before trying again.',
    AppMessage.setupIncomplete =>
      'Vault setup did not finish. Check this vault before trying again.',
    AppMessage.setupInterrupted =>
      'Vault setup did not finish. Start again when you’re ready.',
    AppMessage.recoveryInterrupted => 'Vault setup stopped when Vizor Vault left the screen. Nothing was saved. Start setup again.',
    AppMessage.recoveryScreenCaptureActive => 'Your secret passphrase was hidden because screen recording or mirroring is active. Turn it off, then try again.',
    AppMessage.recoveryScreenshotTaken => 'Setup stopped because a screenshot was taken. Nothing was saved. Delete the screenshot from Photos and Recently Deleted, then start setup again.',
    AppMessage.recoveryScreenshotDiscarded => 'Setup stopped because a screenshot was taken. Nothing was saved, so that secret passphrase won\'t be used. Delete the screenshot, then start setup again.',
    AppMessage.recoveryScreenshotExposure => 'A screenshot may contain your secret passphrase. Delete it from Photos and Recently Deleted, then review secret passphrase exposure.',
    AppMessage.phraseInterrupted => 'Your secret passphrase was hidden when viewing was interrupted. View it again in a private place.',
    AppMessage.phraseScreenshotExposure => 'A screenshot may contain your secret passphrase. Delete it from Photos and Recently Deleted, then review secret passphrase exposure.',
    AppMessage.phraseScreenshotTaken => 'Secret passphrase viewing stopped because a screenshot was taken. Delete the screenshot, then try again in a private place.',
    AppMessage.custodyCleanupUncertain => 'This step could not be closed safely. Close and reopen the app before continuing.',
    AppMessage.phraseExpired =>
      'Secret passphrase viewing expired. Start again in a private space.',
    AppMessage.phraseUnavailable => 'Your secret passphrase can’t be shown from this installation. Restore using your secret passphrase.',
    AppMessage.phraseIncompleteActive => 'Secret passphrase viewing did not complete. Try again while this app is active.',
    AppMessage.phraseIncompleteStorage => 'Your secret passphrase could not be shown. Check this vault before continuing.',
    AppMessage.accountDisplayFailed =>
      'The account QR could not be displayed. Try showing it again.',
    AppMessage.accountRevealStorage => 'Account details could not be shown. Keep your secret passphrase and check this vault before trying again.',
    AppMessage.accountRevealActive =>
      'The account could not be revealed. Try again while this app is active.',
    AppMessage.removalCancelled =>
      'Removal cancelled. This vault is still on this phone.',
    AppMessage.removalUnconfirmed => 'Vault removal could not be confirmed. Check this vault before trying again.',
    AppMessage.removalCleanupUncertain => 'This removal step could not be closed safely. Keep your secret passphrase and close and reopen the app before continuing.',
    AppMessage.walletRemoved =>
      'Vault removed from this phone. Any other copies are unchanged.',
    AppMessage.notUnlocked => 'Not unlocked. You can try again.',
    AppMessage.unifiedScanCleanup => 'Vizor Vault could not finish closing this scan. Close and reopen the app.',
    AppMessage.sharedRequestCleanup => 'Vizor Vault could not finish closing this step. Close and reopen the app.',
    AppMessage.remainingRequestsCancelled => 'The remaining requests were cancelled when Vizor Vault left the screen. Check Vizor Wallet before continuing.',
    AppMessage.addressCleanup => 'Private address cleanup could not be confirmed. Close and reopen the app before continuing.',
  };
}
