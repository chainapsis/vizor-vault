import 'app_messages.dart';

abstract final class AppCopy {
  static String? optional(AppMessage? value) =>
      value == null ? null : message(value);
  static const passphraseWallet = 'Passphrase wallet';
  static const walletUnavailable = 'Wallet unavailable';

  static String? networkName(AppNetworkTarget? target) => switch (target) {
    AppNetworkTarget.mainnet => 'Mainnet',
    AppNetworkTarget.testnet => 'Testnet',
    null => null,
  };

  static String message(AppMessage message) => switch (message) {
    AppMessage.appearanceLoadFailed =>
      'Theme could not be loaded. Choose it again.',
    AppMessage.appearanceSaveFailed => 'Theme could not be saved. Try again.',

    AppMessage.nativeCapabilityInspectionUnavailable =>
      'Native capability inspection is unavailable.',

    AppMessage.accountQrExpired =>
      'Account QR expired. Slide again to show a new QR.',
    AppMessage.setupCompleted =>
      'Vault setup completed. Keep your Seed Phrase safe.',
    AppMessage.appSettingsUnavailable =>
      "Couldn't open app settings. Open this app's settings manually.",
    AppMessage.networkBusy =>
      'Finish the current step, then switch networks again.',
    AppMessage.networkChangeFailed =>
      'The network could not be changed. Try again.',
    AppMessage.setupUnverified => 'Wallet setup could not be confirmed. Keep your Seed Phrase and check this wallet before continuing.',
    AppMessage.establishedWalletMissing => 'The wallet on this phone is no longer available. Keep your Seed Phrase before choosing a recovery option.',
    AppMessage.establishedProfileChanged => 'This phone’s wallet protection has changed. Keep your Seed Phrase and check this wallet before continuing.',
    AppMessage.passphraseClosed => 'Passphrase wallet closed.',
    AppMessage.passphraseOpened => 'Passphrase wallet opened.',
    AppMessage.passphraseCancelled => 'Opening cancelled.',
    AppMessage.passphraseExpired =>
      'Opening expired. Enter the passphrase again to start over.',
    AppMessage.passphraseUnavailable =>
      'Passphrase wallets are unavailable on this phone.',
    AppMessage.walletChangeFailed => 'The wallet could not be changed. Close and reopen the app before continuing.',
    AppMessage.setupCancelled => 'Vault setup cancelled.',
    AppMessage.setupExpired =>
      'Setup time ran out. Start again in a private space.',
    AppMessage.setupCleanupUncertain => 'This setup step could not be closed safely. Close and reopen the app before trying again.',
    AppMessage.setupIncomplete =>
      'Wallet setup did not finish. Check this wallet before trying again.',
    AppMessage.setupInterrupted =>
      'Wallet setup did not finish. Start again when you’re ready.',
    AppMessage.recoveryInterrupted => 'Wallet setup stopped when Vizor Vault left the screen. Nothing was saved. Start setup again.',
    AppMessage.recoveryScreenCaptureActive => 'Your Seed Phrase was hidden because screen recording or mirroring is active. Turn it off, then try again.',
    AppMessage.recoveryScreenshotDiscarded => 'Setup stopped because a screenshot was taken. Nothing was saved, so that Seed Phrase won\'t be used. Delete the screenshot, then start setup again.',
    AppMessage.recoveryScreenshotExposure => 'A screenshot may contain your Seed Phrase. Delete it from Photos and Recently Deleted, then review Seed Phrase exposure.',
    AppMessage.phraseHidden => 'Seed Phrase hidden.',
    AppMessage.phraseCancelled => 'Seed Phrase viewing cancelled.',
    AppMessage.phraseInterrupted => 'Your Seed Phrase was hidden because the screen locked or you left Vizor Vault. View it again in a private place.',
    AppMessage.phraseScreenshotExposure => 'A screenshot may contain your Seed Phrase. Delete it from Photos and Recently Deleted, then review Seed Phrase exposure.',
    AppMessage.custodyCleanupUncertain => 'This step could not be closed safely. Close and reopen the app before continuing.',
    AppMessage.phraseExpired =>
      'Seed Phrase viewing expired. Start again in a private space.',
    AppMessage.phraseUnavailable => 'Your Seed Phrase can’t be shown from this installation. Restore using your Seed Phrase.',
    AppMessage.phraseIncompleteActive => 'Seed Phrase viewing did not complete. Try again while this app is active.',
    AppMessage.phraseIncompleteStorage => 'Your Seed Phrase could not be shown. Check this wallet before continuing.',
    AppMessage.accountQrCancelled =>
      'Account QR was cancelled. Slide again when you are ready.',
    AppMessage.accountQrPresentationFailed =>
      'The account QR could not be displayed. Try showing it again.',
    AppMessage.accountRevealStorage => 'Account details could not be shown. Keep your Seed Phrase and check this wallet before trying again.',
    AppMessage.accountRevealActive =>
      'The account could not be revealed. Try again while this app is active.',
    AppMessage.removalCancelled =>
      'Removal cancelled. Your wallet has not been removed by this attempt.',
    AppMessage.removalUnconfirmed => 'Wallet removal could not be confirmed. Check this wallet before trying again.',
    AppMessage.removalCleanupUncertain => 'This removal step could not be closed safely. Keep your Seed Phrase and close and reopen the app before continuing.',
    AppMessage.walletRemoved =>
      'Wallet removed from this phone. Any other copies are unchanged.',
    AppMessage.notUnlocked => 'Not unlocked. You can try again.',
    AppMessage.unifiedScanCleanup => 'Vizor Vault could not finish closing this scan. Close and reopen the app.',
    AppMessage.sharedRequestCleanup => 'Vizor Vault could not finish closing this step. Close and reopen the app.',
    AppMessage.remainingRequestsCancelled => 'The remaining requests were cancelled when Vizor Vault left the screen. Check your wallet app before continuing.',
    AppMessage.addressCleanup => 'Private address cleanup could not be confirmed. Close and reopen the app before continuing.',
  };
}
