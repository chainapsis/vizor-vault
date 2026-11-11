import '../../data/connection_state_service.dart';
import 'app_copy.dart';
import 'app_messages.dart';
import 'controller_copy.dart';
import 'controller_messages.dart';

/// Product-shell labels and templates. Preserve spacing and punctuation here.
abstract final class ShellCopy {
  static const networkTransitionPlaceholder = '—';
  static const changingQRSetting = 'Changing QR setting';
  static const profileImage = 'Profile image';
  static const defaultProfileImage = 'Default';
  static const imageUnavailableTapToRetry =
      'Image unavailable. Tap for options.';
  static const appearance = 'Appearance';
  static const theme = 'Theme';

  static const vizorVault = 'Vizor Vault';
  static String? homeNotice(ControllerMessage? scan, AppMessage? recovery) =>
      scan != null
      ? controllerMessageText(scan)
      : recovery != null
      ? AppCopy.message(recovery)
      : null;

  static const cancelRemainingRequests = 'Cancel remaining requests?';
  static const theSignedResponseAlreadyShownCannotBeCancelledYourWallet =
      'The signed response already shown cannot be cancelled. Your wallet app will need to start this operation again.';
  static const keepSigning = 'Keep signing';
  static const cancelRemainingRequestsContinuation =
      'Cancel remaining requests';
  static const settings = 'Settings';
  static const back = 'Back';
  static const openingYourWallet = 'Opening your wallet…';
  static const stayInThisAppWhileYourPhoneChecksAccess =
      'Stay in this app while your phone checks access.';
  static const viewRecoveryWords = 'View recovery words';
  static const troubleUnlocking = 'Trouble unlocking?';
  static const reviewRecoverySteps = 'Review recovery steps';
  static const unlockWallet = 'Unlock wallet';
  static const changePasscode = 'Change passcode';
  static const lockWallet = 'Lock wallet';
  static const addAnotherWallet = 'Add another wallet';
  static const removeThisWallet = 'Remove this wallet';
  static const passcodeAndDevicePasscode = 'Passcode and device passcode';
  static const walletRemoved = 'Wallet removed';
  static const closeVaultAndOpenAgain = 'Close Vizor Vault and open it again.';
  static const newWallet = 'New wallet';
  static const cannotAddWallet = 'Can’t add a wallet';
  static const walletCapacityReached =
      'This phone holds as many wallets as it can. Remove a wallet first.';
  static const checkAgain = 'Check again';
  static const prepareThisPhone = 'Prepare this phone';
  static const setAScreenLock = 'Set a screen lock';
  static const useThisPhoneSPasscodePINPatternOrPassword =
      'Use this phone’s passcode, PIN, pattern or password.';
  static const keepThisPhoneOffline = 'Keep this phone offline';
  static const details = 'Details';
  static const installCurrentOSUpdates = 'Install current OS updates';
  static const updateBeforeCreatingAVaultThenReturnThePhoneOffline =
      'Update before creating a vault, then return the phone offline.';
  static const prepareAPrivateSpace = 'Prepare a private space';
  static const recoveryWordsRequireAPrivateRoomAndADurablePaper =
      'Recovery words require a private room and a durable paper backup.';
  static const checkDeviceProtection = 'Check device protection';
  static const otherOptions = 'Other options';
  static const restoreWallet = 'Restore wallet';
  static const createWithPhysicalDice = 'Create with physical dice';
  static const useADedicatedPhoneKeepTheOSCurrentAndTurn =
      'Use a dedicated phone, keep the OS current and turn off radios in system settings. These checks cannot prove that the phone is offline or uncompromised.';
  static const checkProtectionAgain = 'Check protection again';
  static const deviceProtection = 'Device protection';
  static const deviceProtectionNotChecked = 'Device protection not checked';
  static const thisPhoneCanProtectYourWallet =
      'This phone can protect your wallet';
  static const thisPhoneCanTProtectAWalletYet =
      'This phone can’t protect a wallet yet';
  static const aSupportedScreenLockIsRequiredToProtectRecoveryWords =
      'A supported screen lock is required to protect recovery words.';
  static const yourScreenLockProtectsRecoveryWordsOnThisPhone =
      'Your screen lock protects recovery words on this phone.';
  static const setAScreenLockThenCheckAgainIfProtectionStays =
      'Set a screen lock, then check again. If protection stays unavailable, use another phone.';
  static const devicePasscode = 'Device passcode';
  static const secureChip = 'Secure chip';
  static const createWallet = 'Create wallet';
  static const scanRequest = 'Scan request';
  static const account0 = 'Account 0';
  static const account0NonBreaking = 'Account\u00a00';
  static const noWallet = 'No wallet';
  static const accessUnavailable = 'Access unavailable';
  static const detailsForSupport = 'Details for support';
  static const checkThisWallet = 'Check this wallet';
  static const checkThisWalletBeforeContinuing =
      'Check this wallet before continuing.';
  static const checkWallet = 'Check wallet';
  static const finishTheCurrentAction = 'Finish the current action';
  static const connectYourWalletApp = 'Connect your wallet app';
  static const readyToSign = 'Ready to sign';
  static const finishTheCurrentActionOnThisPhoneBeforeScanningOr =
      'Finish the current action on this phone before scanning or changing settings.';
  static const connectVizorVaultInYourWalletAppIfThisAccount =
      'Connect Vizor Vault in your wallet app. If this account is already connected, scan a request right away.';
  static const chooseToConnectVizorVaultInYourWalletAppThen =
      'Choose to connect Vizor Vault in your wallet app, then scan this phone’s account QR.';
  static const connectAWalletApp = 'Connect a wallet app';
  static const noWalletOnThisPhone = 'No wallet on this phone';
  static const createAWalletOrRestoreYourRecoveryWordsToStart =
      'Create a wallet or restore your recovery words to start signing.';
  static const setUpAWallet = 'Set up a wallet';
  static const checkAirplaneModeWiFiBluetoothCellularAndNFCIn =
      'Check Airplane Mode, Wi-Fi, Bluetooth, cellular, and NFC in Settings before signing.';
  static const on = 'On';
  static const off = 'Off';
  static const checkManually = 'Check manually';
  static const airplaneMode = 'Airplane Mode';
  static const wiFi = 'Wi-Fi';
  static const bluetooth = 'Bluetooth';
  static const uSBDebugging = 'USB debugging';
  static const cellularNFCAndUSBConnectionsAreNotFullyCheckedConfirm =
      'Cellular, NFC, and USB connections are not fully checked. Confirm them in system settings.';
  static const openConnectionSettings = 'Open connection settings';
  static const cellular = 'Cellular';
  static const setRadiosInControlCenter =
      'Set them like this in Control Center, and turn NFC off if this phone has it.';
  static const turnOnAirplaneModeBeforeSigning =
      'Turn on Airplane Mode before signing.';
  static const turnOffWiFiBeforeSigning = 'Turn off Wi-Fi before signing.';
  static const turnOffBluetoothBeforeSigning =
      'Turn off Bluetooth before signing.';
  static const turnOffUsbDebuggingBeforeSigning =
      'Turn off USB debugging before signing.';
  static String preparationStep(int step) => 'Step $step';
  static String connectionTarget(String label, String value) =>
      '$label, should be ${value.toLowerCase()}';
  static String connectionObserved(
    String label,
    String value,
    ConnectionSetting? correction,
  ) =>
      '$label, ${value.toLowerCase()}${switch (correction) {
        ConnectionSetting.on => ', turn on',
        ConnectionSetting.off => ', turn off',
        _ => '',
      }}';

  static const strongBox = 'StrongBox';
  static const trustedEnvironment = 'trusted environment';
  static const deviceOnlyKeychain = 'device-only Keychain';
  static const unverifiedProtection = 'unverified protection';
  static const closeQRScreensAutomatically = 'Close QR screens automatically';
  static const appliesToNewQRExchanges = 'Applies to new QR exchanges.';
  static const protectionDetails = 'Protection details';
  static const keepThisPhoneSOSCurrent = 'Keep this phone’s OS current.';
  static const aPassphraseWalletIsNotSavedLeavingOrLockingThe =
      'A passphrase wallet is not saved. Leaving or locking the app closes it; recovery needs both your recovery words and the exact passphrase.';
  static const account = 'Account';
  static const name = 'Name';
  static const loading = 'Loading…';
  static const couldnTLoadTapToRetry = 'Couldn’t load. Tap to retry.';
  static const network = 'Network';
  static const mainnet = 'Mainnet';
  static const testnet = 'Testnet';
  static const createOrRestoreYourWalletFirst =
      'Create or restore your wallet first.';
  static const networkSwitch = 'Network switch';
  static const protection = 'Protection';
  static const experimental = 'Experimental';
  static const oneTimeAddressVerification = 'One-time address verification';
  static const oneTimeAddressVerificationDescription =
      'When off, this phone refuses one-time address requests.';
  static const protectedBy = 'Protected by';
  static const notSetUp = 'Not set up';
  static const unlockYourPhoneToTurnAutomaticClosingOff =
      'Unlock your phone to turn automatic closing off.';
  static const useYourScreenLockToTurnAutomaticClosingOff =
      'Use your screen lock to turn automatic closing off.';
  static const checkSettingAgain = 'Check setting again';
  static const closePassphraseWallet = 'Close passphrase wallet';
  static const openAPassphraseWallet = 'Open a passphrase wallet';
  static const version = 'Version';
  static const unavailable = 'Unavailable';
  static const danger = 'Danger';
  static const removeWalletFromThisPhone = 'Remove wallet from this phone';
  static const physicallyChecked = 'Physically checked';
  static const checkedByTheApp = 'Checked by the app';
  static const everyProtectedActionUsesThisPhoneSScreenLock =
      'Every protected action uses this phone’s screen lock.';
  static String supportCode(String code) => 'Code: $code';
  static String protectionDescription(String profile) =>
      'Protected by $profile. $everyProtectedActionUsesThisPhoneSScreenLock';
  static String protectionObservation(String platform, bool physical) =>
      '$platform · ${physical ? physicallyChecked : checkedByTheApp}';
  static String autoCloseSemantics(String title, String description) =>
      '$title. $description';
  static String targetNetwork(String? label) => '$label network';
  static String vaultError(String code) => supportCode(code);
  static String diagnostic(String phase, String reason) =>
      'Diagnostic: $phase / $reason';
  static String reportedLevel(String level, bool hardwareAuthentication) =>
      "Reported level: ${level.replaceAll('_', ' ')} · hardware authentication: ${hardwareAuthentication ? 'yes' : 'no'}";
  static String capabilityDetail(String detail) => '• $detail';
}
