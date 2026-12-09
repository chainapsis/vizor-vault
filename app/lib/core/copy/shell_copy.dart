import 'app_copy.dart';
import 'app_messages.dart';
import 'controller_copy.dart';
import 'controller_messages.dart';

/// Product-shell labels and templates. Preserve spacing and punctuation here.
abstract final class ShellCopy {
  static String biometricUnavailable(String name, {required bool android}) =>
      android
      ? "Biometrics aren't available on this phone right now."
      : "$name isn't available for Vizor Vault right now.";

  static const changingQRSetting = 'Changing QR setting';
  static const profileImage = 'Profile image';
  static const defaultProfileImage = 'Default';
  static const imageUnavailableTapToRetry =
      'Image unavailable. Tap for options.';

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
  static const notice = 'Notice';
  static const screenshotBlockedTitle = 'Screenshots are blocked';
  static const screenshotBlockedBody =
      'Vizor Vault hides its screen from screenshots, so the image is blank. '
      'What you were doing continues. If the screenshot shows wallet details, '
      'delete it from Photos and Recently Deleted.';
  static const back = 'Back';
  static const viewRecoveryWords = 'View secret passphrase';
  static const reviewRecoverySteps = 'Review recovery steps';
  static const changePasscode = 'Change PIN or password';
  static const walletRemoved = 'Vault removed';
  static const closeVaultAndOpenAgain = 'Close Vizor Vault and open it again.';
  static const cannotAddWallet = 'Can’t add a vault';
  static const walletCapacityReached =
      'This phone holds up to 5 vaults. Remove one first.';
  static const checkAgain = 'Check again';
  static const details = 'Details';
  static const createWallet = 'Create wallet';
  static const detailsForSupport = 'Details for support';
  static const checkThisWallet = 'Check this vault';
  static const checkThisWalletBeforeContinuing =
      'Check this vault before continuing.';
  static const checkWallet = 'Check wallet';
  static const noWalletOnThisPhone = 'No vault on this phone';
  static const createAWalletOrRestoreYourRecoveryWordsToStart =
      'Create a wallet or restore from your secret passphrase to start signing.';
  static const setUpAWallet = 'Set up a wallet';
  static const on = 'On';
  static const off = 'Off';
  static const checkManually = 'Check manually';
  static const openConnectionSettings = 'Open connection settings';
  static const cellular = 'Cellular';
  static const turnOnAirplaneModeBeforeSigning =
      'Turn on Airplane Mode before signing.';
  static const turnOffWiFiBeforeSigning = 'Turn off Wi-Fi before signing.';
  static const turnOffBluetoothBeforeSigning =
      'Turn off Bluetooth before signing.';

  static const appliesToNewQRExchanges = 'Applies to new QR exchanges.';
  static const account = 'Account';
  static const name = 'Name';
  static const loading = 'Loading…';
  static const couldnTLoadTapToRetry = 'Couldn’t load. Tap to retry.';
  static const protection = 'Protection';
  static const checkSettingAgain = 'Check setting again';
  static const closePassphraseWallet = 'Close hidden vault';
  static const openAPassphraseWallet = 'Open hidden vault';
  static const unavailable = 'Unavailable';
  static const physicallyChecked = 'Physically checked';
  static const checkedByTheApp = 'Checked by the app';
  static String supportCode(String code) => 'Code: $code';
  static String diagnostic(String phase, String reason) =>
      'Diagnostic: $phase / $reason';
}
