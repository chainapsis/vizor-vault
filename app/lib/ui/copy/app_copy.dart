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

    AppMessage.previewNativeCapabilityInspectionIsUnavailable =>
      'Native capability inspection is unavailable.',
    AppMessage.previewRequestRejectedOrNativeSessionUnavailable =>
      'Request rejected or native session unavailable.',
    AppMessage.previewCameraPermissionIsRequiredAllowItIn =>
      'Camera permission is required. Allow it in settings and retry.',
    AppMessage.previewCameraOrNativeScanSessionUnavailableRetry =>
      'Camera or native scan session unavailable. Retry while active.',
    AppMessage.previewQRRequestRejectedOrCameraUnavailableStart =>
      'QR request rejected or camera unavailable. Start a new scan.',

    AppMessage.accountQrExpired =>
      'Account QR expired. Slide again to show a new QR.',
    AppMessage.setupCompleted =>
      'Vault setup completed. Keep your recovery backup safe.',
    AppMessage.appSettingsUnavailable =>
      "Couldn't open app settings. Open this app's settings manually.",
    AppMessage.networkBusy =>
      'Finish the current step, then switch networks again.',
    AppMessage.networkChangeFailed =>
      'The network could not be changed. Try again.',
    AppMessage.setupUnverified => 'Vault setup could not be verified. Keep your recovery backup. Inspect storage again before continuing.',
    AppMessage.establishedWalletMissing => 'This app previously observed a protected vault. Its storage is now absent. Keep your recovery backup before taking any recovery steps.',
    AppMessage.establishedProfileChanged => 'The vault protection profile has changed. Keep your recovery backup and inspect this device before continuing.',
    AppMessage.passphraseClosed => 'Passphrase wallet closed.',
    AppMessage.passphraseOpened => 'Passphrase wallet opened.',
    AppMessage.passphraseCancelled => 'Opening cancelled.',
    AppMessage.passphraseAuthenticationCancelled => 'Device authentication was cancelled. The passphrase wallet was not opened.',
    AppMessage.passphraseExpired =>
      'Opening expired. Enter the passphrase again to start over.',
    AppMessage.passphraseUnavailable =>
      'Passphrase wallets are unavailable on this phone.',
    AppMessage.walletChangeFailed => 'The wallet could not be changed. Close and reopen the app before continuing.',
    AppMessage.setupCancelled => 'Vault setup cancelled.',
    AppMessage.setupExpired =>
      'Setup time ran out. Start again in a private space.',
    AppMessage.setupDenied =>
      'Device authentication was denied. Your vault was not confirmed.',
    AppMessage.setupCleanupUncertain => 'Storage cleanup could not be confirmed. Close and reopen the app before another setup attempt.',
    AppMessage.setupIncomplete =>
      'Vault setup did not complete. Inspect storage before trying again.',
    AppMessage.phraseHidden => 'Recovery words hidden.',
    AppMessage.phraseCancelled => 'Recovery word viewing cancelled.',
    AppMessage.custodyCleanupUncertain => 'Custody cleanup could not be confirmed. Close and reopen the app before continuing.',
    AppMessage.phraseDenied =>
      'Device authentication was denied. Your recovery words were not shown.',
    AppMessage.phraseExpired =>
      'Recovery word viewing expired. Start again in a private space.',
    AppMessage.phraseUnavailable =>
      'Recovery word viewing is unavailable on this device.',
    AppMessage.phraseIncompleteActive => 'Recovery word viewing did not complete. Try again while this app is active.',
    AppMessage.phraseIncompleteStorage => 'Recovery word viewing did not complete. Inspect storage before continuing.',
    AppMessage.accountQrCancelled =>
      'Account QR was cancelled. Slide again when you are ready.',
    AppMessage.accountRevealStorage => 'The account could not be revealed. Keep your recovery backup and inspect this device before retrying.',
    AppMessage.accountRevealActive =>
      'The account could not be revealed. Try again while this app is active.',
    AppMessage.removalCancelled =>
      'Removal cancelled. Your wallet has not been removed by this attempt.',
    AppMessage.removalUnconfirmed => 'Removal could not be confirmed. Keep your recovery backup. Check this attempt again before continuing.',
    AppMessage.removalCleanupUncertain => 'Custody cleanup could not be confirmed. Keep your recovery backup and close and reopen the app before continuing.',
    AppMessage.walletRemoved =>
      'Wallet removed from this phone. Any other copies are unchanged.',
    AppMessage.notUnlocked => 'Not unlocked. You can try again.',
    AppMessage.unifiedScanCleanup => 'Vizor Vault could not finish closing this scan. Close and reopen the app.',
    AppMessage.sharedRequestCleanup => 'Vizor Vault could not finish closing this step. Close and reopen the app.',
    AppMessage.addressCleanup => 'Private address cleanup could not be confirmed. Close and reopen the app before continuing.',
  };
}
