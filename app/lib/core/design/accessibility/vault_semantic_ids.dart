/// Stable, non-secret identifiers for app-owned semantic controls and screens.
///
/// Call sites choose a closed role explicitly. Display copy, wallet data, and
/// protocol values must never be used to derive an identifier.
abstract final class VaultSemanticIds {
  static const toast = 'vault.toast';
  static const screenWelcome = 'vault.screen.welcome';
  static const screenHome = 'vault.screen.home';
  static const screenOfflineUpdate = 'vault.screen.offline_update';
  static const settingsOfflineUpdate = 'vault.settings.offline_update';
  static const offlineUpdateDone = 'vault.offline_update.done';
  static const screenSettings = 'vault.screen.settings';
  static const screenReview = 'vault.screen.review';
  static const screenResponse = 'vault.screen.response';
  static const screenAccountQr = 'vault.screen.account_qr';
  static const screenAddressScan = 'vault.screen.address_scan';
  static const screenRetirement = 'vault.screen.retirement';
  static const screenRecovery = 'vault.screen.recovery';
  static const scanFlashlight = 'vault.scan.flashlight';
  static const screenRequestScan = 'vault.screen.request_scan';
  static const scanViewfinderHeading = 'vault.scan.viewfinder_heading';
  static const screenAccountExport = 'vault.screen.account_export';
  static const screenPhrase = 'vault.screen.phrase';
  static const screenWalletEntryWaiting = 'vault.screen.wallet_entry_waiting';
  static const screenWalletLockFailure = 'vault.screen.wallet_lock_failure';
  static const walletFailureRetry = 'vault.wallet.failure_retry';
  static const screenCredential = 'vault.screen.credential';
  static const credentialPasswordPrimary = 'vault.credential.password.primary';
  static const credentialPasswordConfirmation =
      'vault.credential.password.confirmation';
  static const credentialSubmit = 'vault.credential.submit';
  static const credentialPinDelete = 'vault.credential.pin.delete';
  static const credentialPinKeys = [
    'vault.credential.pin.key.0',
    'vault.credential.pin.key.1',
    'vault.credential.pin.key.2',
    'vault.credential.pin.key.3',
    'vault.credential.pin.key.4',
    'vault.credential.pin.key.5',
    'vault.credential.pin.key.6',
    'vault.credential.pin.key.7',
    'vault.credential.pin.key.8',
    'vault.credential.pin.key.9',
  ];

  static const screenSetupLock = 'vault.screen.setup_lock';
  static const setupPinShuffle = 'vault.setup.lock.pin_shuffle';
  static const settingsInputPin = 'vault.settings.input.pin';
  static const settingsInputPassword = 'vault.settings.input.password';
  static const settingsPinShuffle = 'vault.settings.pin_shuffle';
  static const setupLockMethodPin = 'vault.setup.lock.method.pin';
  static const setupLockMethodPassword = 'vault.setup.lock.method.password';
  static const setupLockBiometricsSwitch = 'vault.setup.lock.biometrics.switch';
  static const setupLockContinue = 'vault.setup.lock.continue';
  static const screenSetupBackupIntroduction =
      'vault.screen.setup_backup_introduction';
  static const screenSetupBackupExhausted =
      'vault.screen.setup_backup_exhausted';
  static const screenSetupBackupConfirmed =
      'vault.screen.setup_backup_confirmed';
  static const setupBackupRevealWords = 'vault.setup.backup.reveal_words';
  static const setupBackupShowWordsAgain =
      'vault.setup.backup.show_words_again';
  static const setupBackupSave = 'vault.setup.backup.save';
  static const setupCommitBusy = 'vault.setup.commit.busy';

  static const setupCreate = 'vault.setup.create';
  static const setupRestore = 'vault.setup.restore';
  static const setupHowContinue = 'vault.setup.how_continue';
  static const setupConfirmAirplane = 'vault.setup.confirm_airplane';
  static const setupConfirmUpdate = 'vault.setup.confirm_update';
  static const setupConfirmPaper = 'vault.setup.confirm_paper';
  static const setupConfirmOffline = 'vault.setup.confirm_offline';
  static const setupConfirmPhonePasscode = 'vault.setup.confirm_phone_passcode';
  static const setupConfirmWifi = 'vault.setup.confirm_wifi';
  static const setupConfirmBluetooth = 'vault.setup.confirm_bluetooth';
  static const setupConfirmLocation = 'vault.setup.confirm_location';
  static const setupCheckProtection = 'vault.setup.check_protection';
  static const setupOtherOptions = 'vault.setup.other_options';
  static const setupBackToCheck = 'vault.setup.back_to_check';

  static const settingsEntry = 'vault.settings.entry';
  static const settingsName = 'vault.settings.name';
  static const settingsTestnet = 'vault.settings.testnet';
  static const settingsNameInput = 'vault.settings.name.input';
  static const settingsProfileImage = 'vault.settings.profile_image';
  static const settingsProtection = 'vault.settings.protection';
  static const settingsProtectionDetails = 'vault.settings.protection_details';
  static const settingsProtectionRecheck =
      'vault.settings.protection_details.recheck';
  static const settingsProtectionOpenSettings =
      'vault.settings.protection_details.open_settings';
  static const settingsSecurityLog = 'vault.settings.security_log';
  static const screenSecurityLog = 'vault.screen.security_log';
  static const settingsUnlockMethod = 'vault.settings.unlock_method';
  static const settingsSigning = 'vault.settings.signing';
  static const settingsSigningCredential = 'vault.settings.signing.credential';
  static const settingsSigningBiometrics = 'vault.settings.signing.biometrics';
  static const settingsSigningUnlockMethod =
      'vault.settings.signing.unlock_method';
  static const settingsSigningSave = 'vault.settings.signing.save';
  static const settingsSigningRetry = 'vault.settings.signing.retry';
  static const settingsChangePasscode = 'vault.settings.change_passcode';
  static const settingsBiometrics = 'vault.settings.biometrics';
  static const settingsLockWallet = 'vault.settings.lock_wallet';
  static const settingsAddWallet = 'vault.settings.add_wallet';
  static const settingsNameSave = 'vault.settings.name.save';
  static const settingsTheme = 'vault.settings.theme';
  static const settingsPasswordKeyboard = 'vault.settings.password_keyboard';
  static const passwordKeyboard = 'vault.credential.keyboard';
  static const settingsAutoLock = 'vault.settings.auto_lock';
  static const settingsOneTimeAddressVerification =
      'vault.settings.one_time_address_verification';
  static const settingsRecheck = 'vault.settings.recheck';
  static const connectionSettingsOpen = 'vault.connection_settings.open';

  static const homeConnectionNotice = 'vault.home.connection_notice';
  static const homeWalletName = 'vault.home.wallet_name';
  static const homeConnectionWarning = 'vault.home.connection_warning';
  static const homeIgnoreConnectionWarning =
      'vault.home.ignore_connection_warning';
  static const homeCheckReceiveAddress = 'vault.home.check_receive_address';
  static const homeShowMyAddress = 'vault.home.show_my_address';
  static const screenReceiveAddress = 'vault.screen.receive_address';
  static const receiveAddressRotate = 'vault.receive_address.rotate';
  static const receiveAddressShielded = 'vault.receive.address.kind.shielded';
  static const receiveAddressQuantumSafe =
      'vault.receive.address.kind.quantum_safe';
  static const receiveAddressQr = 'vault.receive_address.qr';
  static const receiveAddressQuantumSafeSeal =
      'vault.receive_address.quantum_safe_seal';
  static const receiveAddressValue = 'vault.receive_address.value';
  static const homeConnectWallet = 'vault.home.connect_wallet';
  static const homeUnlock = 'vault.home.unlock';
  static const settingsConnectWallet = 'vault.settings.connect_wallet';
  static const homeDismissIntroduction = 'vault.home.dismiss_introduction';
  static const actionScanRequest = 'vault.action.scan_request';
  static const actionScanNextRequest = 'vault.action.scan_next_request';
  static const actionScanNewRequest = 'vault.action.scan_new_request';
  static const actionRetry = 'vault.action.retry';
  static const actionBack = 'vault.action.back';
  static const actionCancel = 'vault.action.cancel';
  static const actionClose = 'vault.action.close';
  static const actionPageClose = 'vault.action.page_close';
  static const actionCloseRequest = 'vault.action.close_request';
  static const actionOpenSettings = 'vault.action.open_settings';
  static const actionContinue = 'vault.action.continue';

  static const accountExportApprove = 'vault.account_export.approve';
  static const accountExportQuantumSafe = 'vault.account_export.quantum_safe';
  static const accountExportShieldedOnly = 'vault.account_export.shielded_only';
  static const accountExportHide = 'vault.account_export.hide';
  static const accountExportHowToConnect =
      'vault.account_export.how_to_connect';

  static const reviewApprove = 'vault.review.approve';
  static const reviewDetails = 'vault.review.details';
  static const reviewTransactionDetails = 'vault.review.transaction_details';
  static const reviewDelegationDetails = 'vault.review.delegation_details';
  static const reviewTechnicalBindings = 'vault.review.technical_bindings';
  static const reviewMemoExpand = 'vault.review.memo.expand';
  static const reviewSupportDetails = 'vault.review.support_details';
  static const reviewLinkedTransactionDetails =
      'vault.review.linked_transaction_details';
  static const reviewFundingDetails = 'vault.review.funding_details';

  static const requestCancel = 'vault.request.cancel';
  static const responseDone = 'vault.response.done';
  static const responseHideHome = 'vault.response.hide_home';

  static String qrAccountFrame(int position) =>
      'vault.qr.account.frame.$position';
  static String qrResponseFrame(int position) =>
      'vault.qr.response.frame.$position';
  static const qrPause = 'vault.qr.pause';
  static const qrPlay = 'vault.qr.play';
  static const qrNextFrame = 'vault.qr.next_frame';
  static const qrPreviousFrame = 'vault.qr.previous_frame';

  static const passphraseEntry = 'vault.passphrase.entry';
  static const passphraseClose = 'vault.passphrase.close';
  static const phraseEntry = 'vault.phrase.entry';
  static const phraseApprove = 'vault.phrase.approve';
  static const phraseClose = 'vault.phrase.close';

  static const retirementEntry = 'vault.retirement.entry';
  static const retirementKeep = 'vault.retirement.keep';
  static const retirementApprove = 'vault.retirement.approve';
  static const retirementRecheck = 'vault.retirement.recheck';
  static const recoverySteps = 'vault.recovery.steps';
  static const recoveryExposure = 'vault.recovery.exposure';
  static const recoveryDetails = 'vault.recovery.details';
  static const setupProtectionDetails = 'vault.setup.protection_details';

  static const reviewSource = 'vault.review.source';
  static const reviewTotalDebit = 'vault.review.total_debit';

  static String reviewOutputAddress(int index) =>
      _reviewOutput(index, 'address');
  static String reviewOutputSummary(int index) =>
      _reviewOutput(index, 'summary');
  static String reviewOutputPool(int index) => _reviewOutput(index, 'pool');
  static String reviewOutputMemoExpand(int index) =>
      _reviewOutput(index, 'memo_expand');

  static String settingsProfileImageOption(String id) => switch (id) {
    '01' ||
    '02' ||
    '03' ||
    '04' ||
    '05' ||
    '06' ||
    '07' ||
    '08' ||
    '09' ||
    '10' ||
    '11' ||
    '12' ||
    '13' ||
    '14' ||
    '15' => 'vault.settings.profile_image.option.$id',
    _ => throw ArgumentError.value(id, 'id', 'unknown profile image id'),
  };

  static String _reviewOutput(int index, String role) {
    assert(index >= 0, 'review output index must be non-negative');
    return 'vault.review.output.$index.$role';
  }
}
