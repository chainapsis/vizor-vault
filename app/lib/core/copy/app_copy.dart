import 'app_messages.dart';
import 'biometric_policy_copy.dart';
import '../native/biometric_policy_change.dart';

abstract final class AppCopy {
  static String? optional(AppMessage? value) =>
      value == null ? null : message(value);
  static const passphraseWallet = 'Hidden vault';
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
    AppMessage.appearanceLoadFailed =>
      'Theme could not be loaded. Choose it again.',
    AppMessage.appearanceSaveFailed => 'Theme could not be saved. Try again.',

    AppMessage.nativeCapabilityInspectionUnavailable =>
      'Native capability inspection is unavailable.',

    AppMessage.accountQrExpired =>
      'Account QR expired. Slide again to show a new QR.',
    AppMessage.setupCompleted =>
      'Vault setup completed. Keep your secret passphrase safe.',
    AppMessage.appSettingsUnavailable =>
      "Couldn't open app settings. Open this app's settings manually.",
    AppMessage.setupUnverified => 'Vault setup could not be confirmed. Keep your secret passphrase and check this vault before continuing.',
    AppMessage.establishedWalletMissing => 'The vault on this phone is no longer available. Keep your secret passphrase before choosing a recovery option.',
    AppMessage.establishedProfileChanged => 'This phone’s wallet protection has changed. Keep your secret passphrase and check this vault before continuing.',
    AppMessage.passphraseClosed => 'Hidden vault closed.',
    AppMessage.passphraseOpened => 'Hidden vault opened.',
    AppMessage.passphraseCancelled => 'Opening cancelled.',
    AppMessage.passphraseExpired =>
      'Opening expired. Enter the passphrase again to start over.',
    AppMessage.passphraseUnavailable =>
      'Hidden vaults are unavailable on this phone.',
    AppMessage.walletChangeFailed => 'The wallet could not be changed. Close and reopen the app before continuing.',
    AppMessage.vaultCredentialChanged => 'Vault unlock credential changed.',
    AppMessage.vaultCredentialChangeFailed =>
      'Couldn’t change the vault PIN or password. Try again.',
    AppMessage.vaultBiometricsChangeFailed =>
      "Couldn't change biometrics. Try again.",
    AppMessage.vaultFaceIdChangeFailed => "Couldn't change Face ID. Try again.",
    AppMessage.vaultTouchIdChangeFailed =>
      "Couldn't change Touch ID. Try again.",
    AppMessage.setupCancelled => 'Vault setup cancelled.',
    AppMessage.setupExpired =>
      'Setup time ran out. Start again in a private space.',
    AppMessage.setupCleanupUncertain => 'This setup step could not be closed safely. Close and reopen the app before trying again.',
    AppMessage.setupIncomplete =>
      'Vault setup did not finish. Check this vault before trying again.',
    AppMessage.setupInterrupted =>
      'Vault setup did not finish. Start again when you’re ready.',
    AppMessage.recoveryInterrupted => 'Vault setup stopped when Vizor Vault left the screen. Nothing was saved. Start setup again.',
    AppMessage.recoveryScreenCaptureActive => 'Your secret passphrase was hidden because screen recording or mirroring is active. Turn it off, then try again.',
    AppMessage.recoveryScreenshotDiscarded => 'Setup stopped because a screenshot was taken. Nothing was saved, so that secret passphrase won\'t be used. Delete the screenshot, then start setup again.',
    AppMessage.recoveryScreenshotExposure => 'A screenshot may contain your secret passphrase. Delete it from Photos and Recently Deleted, then review secret passphrase exposure.',
    AppMessage.phraseHidden => 'Secret passphrase hidden.',
    AppMessage.phraseCancelled => 'Secret passphrase viewing cancelled.',
    AppMessage.phraseInterrupted => 'Your secret passphrase was hidden because the screen locked or you left Vizor Vault. View it again in a private place.',
    AppMessage.phraseScreenshotExposure => 'A screenshot may contain your secret passphrase. Delete it from Photos and Recently Deleted, then review secret passphrase exposure.',
    AppMessage.custodyCleanupUncertain => 'This step could not be closed safely. Close and reopen the app before continuing.',
    AppMessage.phraseExpired =>
      'Secret passphrase viewing expired. Start again in a private space.',
    AppMessage.phraseUnavailable => 'Your secret passphrase can’t be shown from this installation. Restore using your secret passphrase.',
    AppMessage.phraseIncompleteActive => 'Secret passphrase viewing did not complete. Try again while this app is active.',
    AppMessage.phraseIncompleteStorage => 'Your secret passphrase could not be shown. Check this vault before continuing.',
    AppMessage.accountQrCancelled =>
      'Account QR was cancelled. Slide again when you are ready.',
    AppMessage.accountQrPresentationFailed =>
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
    AppMessage.remainingRequestsCancelled => 'The remaining requests were cancelled when Vizor Vault left the screen. Check your wallet app before continuing.',
    AppMessage.addressCleanup => 'Private address cleanup could not be confirmed. Close and reopen the app before continuing.',
  };
}
