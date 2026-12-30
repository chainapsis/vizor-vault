import 'app_copy.dart';
import 'app_messages.dart';
import 'controller_copy.dart';
import 'controller_messages.dart';
import '../l10n/vault_l10n.dart';
import 'biometric_policy_copy.dart';

/// Product-shell labels and templates. Preserve spacing and punctuation here.
abstract final class ShellCopy {
  static String biometricUnavailable(String name, {required bool android}) =>
      android
      ? l10n.biometricsArentAvailableOnThisPhone
      : l10n.biometricUnavailable(biometricLabel(name));

  static String get profileImage => l10n.profileImage;
  static String get imageUnavailableTapToRetry =>
      l10n.imageUnavailableTapToRetry;

  static const vizorVault = 'Vizor Vault';
  static String? homeNotice(ControllerMessage? scan, AppMessage? recovery) =>
      scan != null
      ? controllerMessageText(scan)
      : recovery != null
      ? AppCopy.message(recovery)
      : null;

  static String get settings => l10n.settings;
  static String get notice => l10n.notice;
  static String get storageFullTitle => l10n.storageFullTitle;
  static String get storageFullBody => l10n.storageFullBody;
  static String get screenshotBlockedTitle => l10n.screenshotBlockedTitle;
  static String get screenshotBlockedBody => l10n.screenshotBlockedBody;
  static String get back => l10n.back;
  static String get reviewRecoverySteps => l10n.reviewRecoverySteps;
  static String get changePasscode => l10n.changePasscode;
  static String get walletRemoved => l10n.walletRemoved;
  static String get closeVaultAndOpenAgain => l10n.closeVaultAndOpenAgain;
  static String get cannotAddWallet => l10n.cannotAddWallet;
  static String get walletCapacityReached => l10n.walletCapacityReached;
  static String get checkAgain => l10n.checkAgain;
  static String get details => l10n.details;
  static String get checkThisWallet => l10n.checkThisWallet;
  static String get checkThisWalletBeforeContinuing =>
      l10n.checkThisWalletBeforeContinuing;
  static String get checkWallet => l10n.checkWallet;
  static String get noWalletOnThisPhone => l10n.noWalletOnThisPhone;
  static String get createAWalletOrRestoreYourRecoveryWordsToStart =>
      l10n.createAWalletOrRestoreYourRecoveryWordsToStart;
  static String get setUpAWallet => l10n.setUpAWallet;
  static String get on => l10n.onState;
  static String get off => l10n.settingOff;
  static String get checkManually => l10n.checkManually;
  static String get openConnectionSettings => l10n.openConnectionSettings;
  static String get cellular => l10n.cellular;
  static String get turnOnAirplaneModeBeforeSigning =>
      l10n.turnOnAirplaneModeBeforeSigning(l10nOs);

  static String get account => l10n.accountLabel;
  static String get name => l10n.name;
  static String get loading => l10n.loading;
  static String get couldnTLoadTapToRetry => l10n.couldnTLoadTapToRetry;
  static String get protection => l10n.protection;
  static String get checkSettingAgain => l10n.checkSettingAgain;
  static String get passphraseAccount => l10n.passphraseAccount;
  static String get closePassphraseWallet => l10n.closePassphraseWallet;
  static String get unavailable => l10n.unavailable;
  static String supportCode(String code) => l10n.supportCodeValue(code);
  static String diagnostic(String phase, String reason) =>
      l10n.diagnostic(phase, reason);
}
