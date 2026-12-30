// ignore_for_file: deprecated_member_use
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_ko.dart';
import 'app_localizations_zh.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('ko'),
    Locale('zh'),
  ];

  /// No description provided for @walletUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Vault unavailable'**
  String get walletUnavailable;

  /// No description provided for @nativeCapabilityInspectionIsUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Native capability inspection is unavailable.'**
  String get nativeCapabilityInspectionIsUnavailable;

  /// No description provided for @thisAddressTimedOutCloseAnd.
  ///
  /// In en, this message translates to:
  /// **'This address timed out. Close and open My address again.'**
  String get thisAddressTimedOutCloseAnd;

  /// No description provided for @connectionQrExpiredChooseAQr.
  ///
  /// In en, this message translates to:
  /// **'Account QR expired. Choose a QR again.'**
  String get connectionQrExpiredChooseAQr;

  /// No description provided for @vaultSetupCompletedKeepYourSecret.
  ///
  /// In en, this message translates to:
  /// **'Vault setup completed. Keep your secret passphrase safe.'**
  String get vaultSetupCompletedKeepYourSecret;

  /// No description provided for @couldntOpenAppSettingsOpenThis.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t open app settings. Open this app\'s settings manually.'**
  String get couldntOpenAppSettingsOpenThis;

  /// No description provided for @vaultSetupCouldNotBeConfirmed.
  ///
  /// In en, this message translates to:
  /// **'Vault setup could not be confirmed. Keep your secret passphrase and check this vault before continuing.'**
  String get vaultSetupCouldNotBeConfirmed;

  /// No description provided for @theVaultOnThisPhoneIs.
  ///
  /// In en, this message translates to:
  /// **'The vault on this phone is no longer available. Keep your secret passphrase before choosing a recovery option.'**
  String get theVaultOnThisPhoneIs;

  /// No description provided for @thisPhonesWalletProtectionHasChanged.
  ///
  /// In en, this message translates to:
  /// **'This phone’s wallet protection has changed. Keep your secret passphrase and check this vault before continuing.'**
  String get thisPhonesWalletProtectionHasChanged;

  /// No description provided for @openingTimedOutEnterYourPassphrase.
  ///
  /// In en, this message translates to:
  /// **'Opening timed out. Enter your passphrase again to start over.'**
  String get openingTimedOutEnterYourPassphrase;

  /// No description provided for @thisOptionCantBeUsedIn.
  ///
  /// In en, this message translates to:
  /// **'This option can\'t be used in the current vault.'**
  String get thisOptionCantBeUsedIn;

  /// No description provided for @openingWithAPassphraseIsUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Opening with a passphrase is unavailable on this phone.'**
  String get openingWithAPassphraseIsUnavailable;

  /// No description provided for @theWalletCouldNotBeChanged.
  ///
  /// In en, this message translates to:
  /// **'The wallet could not be changed. Close and reopen the app before continuing.'**
  String get theWalletCouldNotBeChanged;

  /// No description provided for @theWalletCouldNotBeChangedTryAgain.
  ///
  /// In en, this message translates to:
  /// **'The wallet could not be changed. Try again.'**
  String get theWalletCouldNotBeChangedTryAgain;

  /// No description provided for @vaultUnlockCredentialChanged.
  ///
  /// In en, this message translates to:
  /// **'Vault unlock credential changed.'**
  String get vaultUnlockCredentialChanged;

  /// No description provided for @couldntChangeTheVaultPinOr.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t change the vault PIN or password. Try again.'**
  String get couldntChangeTheVaultPinOr;

  /// No description provided for @couldntChangeSigningConfirmationTryAgain.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t change signing confirmation. Try again.'**
  String get couldntChangeSigningConfirmationTryAgain;

  /// No description provided for @thisChangeTimedOutTryAgain.
  ///
  /// In en, this message translates to:
  /// **'This change timed out. Try again.'**
  String get thisChangeTimedOutTryAgain;

  /// No description provided for @turnOffScreenRecordingOrMirroring.
  ///
  /// In en, this message translates to:
  /// **'Turn off screen recording or mirroring and try again.'**
  String get turnOffScreenRecordingOrMirroring;

  /// No description provided for @aScreenshotInterruptedThisChangeTry.
  ///
  /// In en, this message translates to:
  /// **'A screenshot interrupted this change. Try again in private.'**
  String get aScreenshotInterruptedThisChangeTry;

  /// No description provided for @checkYourInputAndTryAgain.
  ///
  /// In en, this message translates to:
  /// **'Check your input and try again.'**
  String get checkYourInputAndTryAgain;

  /// No description provided for @couldntChangeBiometricsTryAgain.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t change biometrics. Try again.'**
  String get couldntChangeBiometricsTryAgain;

  /// No description provided for @couldntChangeFaceIdTryAgain.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t change Face ID. Try again.'**
  String get couldntChangeFaceIdTryAgain;

  /// No description provided for @couldntChangeTouchIdTryAgain.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t change Touch ID. Try again.'**
  String get couldntChangeTouchIdTryAgain;

  /// No description provided for @setupTimeRanOutStartAgain.
  ///
  /// In en, this message translates to:
  /// **'Setup time ran out. Start again in a private space.'**
  String get setupTimeRanOutStartAgain;

  /// No description provided for @thisSetupStepCouldNotBe.
  ///
  /// In en, this message translates to:
  /// **'This setup step could not be closed safely. Close and reopen the app before trying again.'**
  String get thisSetupStepCouldNotBe;

  /// No description provided for @vaultSetupDidNotFinishCheck.
  ///
  /// In en, this message translates to:
  /// **'Vault setup did not finish. Check this vault before trying again.'**
  String get vaultSetupDidNotFinishCheck;

  /// No description provided for @vaultSetupDidNotFinishStart.
  ///
  /// In en, this message translates to:
  /// **'Vault setup did not finish. Start again when you’re ready.'**
  String get vaultSetupDidNotFinishStart;

  /// No description provided for @vaultSetupStoppedWhenVizorVault.
  ///
  /// In en, this message translates to:
  /// **'Vault setup stopped when Vizor Vault left the screen. Nothing was saved. Start setup again.'**
  String get vaultSetupStoppedWhenVizorVault;

  /// No description provided for @yourSecretPassphraseWasHiddenBecause.
  ///
  /// In en, this message translates to:
  /// **'Your secret passphrase was hidden because screen recording or mirroring is active. Turn it off, then try again.'**
  String get yourSecretPassphraseWasHiddenBecause;

  /// No description provided for @setupStoppedBecauseAScreenshotWas.
  ///
  /// In en, this message translates to:
  /// **'Setup stopped because a screenshot was taken. Nothing was saved. Delete the screenshot from Photos and Recently Deleted, then start setup again.'**
  String get setupStoppedBecauseAScreenshotWas;

  /// No description provided for @setupStoppedBecauseAScreenshotWasTakenNothingWas.
  ///
  /// In en, this message translates to:
  /// **'Setup stopped because a screenshot was taken. Nothing was saved, so that secret passphrase won\'t be used. Delete the screenshot, then start setup again.'**
  String get setupStoppedBecauseAScreenshotWasTakenNothingWas;

  /// No description provided for @aScreenshotMayContainYourSecret.
  ///
  /// In en, this message translates to:
  /// **'A screenshot may contain your secret passphrase. Delete it from Photos and Recently Deleted, then review secret passphrase exposure.'**
  String get aScreenshotMayContainYourSecret;

  /// No description provided for @thisStepCouldNotBeClosed.
  ///
  /// In en, this message translates to:
  /// **'This step could not be closed safely. Close and reopen the app before continuing.'**
  String get thisStepCouldNotBeClosed;

  /// No description provided for @theAccountQrCouldNotBe.
  ///
  /// In en, this message translates to:
  /// **'The account QR could not be displayed. Try showing it again.'**
  String get theAccountQrCouldNotBe;

  /// No description provided for @accountDetailsCouldNotBeShown.
  ///
  /// In en, this message translates to:
  /// **'Account details could not be shown. Keep your secret passphrase and check this vault before trying again.'**
  String get accountDetailsCouldNotBeShown;

  /// No description provided for @theAccountCouldNotBeRevealed.
  ///
  /// In en, this message translates to:
  /// **'The account could not be revealed. Try again while this app is active.'**
  String get theAccountCouldNotBeRevealed;

  /// No description provided for @removalCancelledThisVaultIsStill.
  ///
  /// In en, this message translates to:
  /// **'Removal cancelled. This vault is still on this phone.'**
  String get removalCancelledThisVaultIsStill;

  /// No description provided for @vaultRemovalCouldNotBeConfirmed.
  ///
  /// In en, this message translates to:
  /// **'Vault removal could not be confirmed. Check this vault before trying again.'**
  String get vaultRemovalCouldNotBeConfirmed;

  /// No description provided for @thisRemovalStepCouldNotBe.
  ///
  /// In en, this message translates to:
  /// **'This removal step could not be closed safely. Keep your secret passphrase and close and reopen the app before continuing.'**
  String get thisRemovalStepCouldNotBe;

  /// No description provided for @vaultRemovedFromThisPhoneAny.
  ///
  /// In en, this message translates to:
  /// **'Vault removed from this phone. Any other copies are unchanged.'**
  String get vaultRemovedFromThisPhoneAny;

  /// No description provided for @notUnlockedYouCanTryAgain.
  ///
  /// In en, this message translates to:
  /// **'Not unlocked. You can try again.'**
  String get notUnlockedYouCanTryAgain;

  /// No description provided for @vizorVaultCouldNotFinishClosing.
  ///
  /// In en, this message translates to:
  /// **'Vizor Vault could not finish closing this scan. Close and reopen the app.'**
  String get vizorVaultCouldNotFinishClosing;

  /// No description provided for @vizorVaultCouldNotFinishClosingThisStepClose.
  ///
  /// In en, this message translates to:
  /// **'Vizor Vault could not finish closing this step. Close and reopen the app.'**
  String get vizorVaultCouldNotFinishClosingThisStepClose;

  /// No description provided for @theRemainingRequestsWereCancelledWhen.
  ///
  /// In en, this message translates to:
  /// **'The remaining requests were cancelled when Vizor Vault left the screen. Check Vizor Wallet before continuing.'**
  String get theRemainingRequestsWereCancelledWhen;

  /// No description provided for @privateAddressCleanupCouldNotBe.
  ///
  /// In en, this message translates to:
  /// **'Private address cleanup could not be confirmed. Close and reopen the app before continuing.'**
  String get privateAddressCleanupCouldNotBe;

  /// No description provided for @addressCheckClosedStartANew.
  ///
  /// In en, this message translates to:
  /// **'Address check closed. Start a new scan when you are ready.'**
  String get addressCheckClosedStartANew;

  /// No description provided for @addressCheckExpiredScanItAgain.
  ///
  /// In en, this message translates to:
  /// **'Address check expired. Scan it again to start a new check.'**
  String get addressCheckExpiredScanItAgain;

  /// No description provided for @theAddressScanCouldNotBe.
  ///
  /// In en, this message translates to:
  /// **'The address scan could not be read safely. Start a new check.'**
  String get theAddressScanCouldNotBe;

  /// No description provided for @thisAddressMayUseADifferent.
  ///
  /// In en, this message translates to:
  /// **'This address may use a different network or unsupported format. Check the network in Vizor Wallet, then scan another receiving address.'**
  String get thisAddressMayUseADifferent;

  /// No description provided for @theAddressCouldNotBeChecked.
  ///
  /// In en, this message translates to:
  /// **'The address could not be checked. Retry while this app is active.'**
  String get theAddressCouldNotBeChecked;

  /// No description provided for @cameraPermissionIsRequiredAllowIt.
  ///
  /// In en, this message translates to:
  /// **'Camera permission is required. Allow it in settings and retry.'**
  String get cameraPermissionIsRequiredAllowIt;

  /// No description provided for @cameraAccessIsUnavailableReturnTo.
  ///
  /// In en, this message translates to:
  /// **'Camera access is unavailable. Return to this app and retry.'**
  String get cameraAccessIsUnavailableReturnTo;

  /// No description provided for @protectedVaultAccessFailedReviewRecovery.
  ///
  /// In en, this message translates to:
  /// **'Protected vault access failed. Review recovery steps before another protected action.'**
  String get protectedVaultAccessFailedReviewRecovery;

  /// No description provided for @requestClosedStartANewScan.
  ///
  /// In en, this message translates to:
  /// **'Request closed. Start a new scan when you are ready.'**
  String get requestClosedStartANewScan;

  /// No description provided for @approvalTimedOutSlideToSign.
  ///
  /// In en, this message translates to:
  /// **'Approval timed out. Slide to sign again.'**
  String get approvalTimedOutSlideToSign;

  /// No description provided for @requestExpiredScanItAgainTo.
  ///
  /// In en, this message translates to:
  /// **'Request expired. Scan it again to start a new review.'**
  String get requestExpiredScanItAgainTo;

  /// No description provided for @privateRequestCleanupCouldNotBe.
  ///
  /// In en, this message translates to:
  /// **'Private request cleanup could not be confirmed. Close and reopen the app before continuing.'**
  String get privateRequestCleanupCouldNotBe;

  /// No description provided for @theRequestCouldNotBeOpened.
  ///
  /// In en, this message translates to:
  /// **'The request could not be opened. Keep your secret passphrase and retry while active.'**
  String get theRequestCouldNotBeOpened;

  /// No description provided for @qrRequestRejectedOrCameraUnavailable.
  ///
  /// In en, this message translates to:
  /// **'QR request rejected or camera unavailable. Start a new scan.'**
  String get qrRequestRejectedOrCameraUnavailable;

  /// No description provided for @reviewChangedScanTheRequestAgain.
  ///
  /// In en, this message translates to:
  /// **'Review changed. Scan the request again.'**
  String get reviewChangedScanTheRequestAgain;

  /// No description provided for @signingStoppedScanANewRequest.
  ///
  /// In en, this message translates to:
  /// **'Signing stopped. Scan a new request when you are ready.'**
  String get signingStoppedScanANewRequest;

  /// No description provided for @signedResponseUnavailableCheckVizorWallet.
  ///
  /// In en, this message translates to:
  /// **'Signed response unavailable. Check Vizor Wallet before starting a new request.'**
  String get signedResponseUnavailableCheckVizorWallet;

  /// No description provided for @couldNotOpenYourVaultOn.
  ///
  /// In en, this message translates to:
  /// **'Could not open your vault on this phone. Review recovery steps before trying again.'**
  String get couldNotOpenYourVaultOn;

  /// No description provided for @theSigningNetworkCouldNotBe.
  ///
  /// In en, this message translates to:
  /// **'The signing network could not be verified.'**
  String get theSigningNetworkCouldNotBe;

  /// No description provided for @thisRequestCouldntBeReadScan.
  ///
  /// In en, this message translates to:
  /// **'This request couldn\'t be read. Scan it again. If it still cannot be read, create a new request in Vizor Wallet.'**
  String get thisRequestCouldntBeReadScan;

  /// No description provided for @thisRequestDoesntMatchThisVault.
  ///
  /// In en, this message translates to:
  /// **'This request doesn\'t match this vault. Check that Vizor Wallet is connected to this account, then create the request again.'**
  String get thisRequestDoesntMatchThisVault;

  /// No description provided for @thisRequestCouldntBeSignedReturn.
  ///
  /// In en, this message translates to:
  /// **'This request couldn\'t be signed. Return to Vizor Wallet to prepare a new request.'**
  String get thisRequestCouldntBeSignedReturn;

  /// No description provided for @nothingWasSignedCreateANew.
  ///
  /// In en, this message translates to:
  /// **'Nothing was signed. Create a new request in Vizor Wallet.'**
  String get nothingWasSignedCreateANew;

  /// No description provided for @thisRequestExceedsTheSupportedLimits.
  ///
  /// In en, this message translates to:
  /// **'This request exceeds the supported limits. Return to Vizor Wallet to prepare a new request.'**
  String get thisRequestExceedsTheSupportedLimits;

  /// No description provided for @thisSigningRequestUsesAFormat.
  ///
  /// In en, this message translates to:
  /// **'This signing request uses a format Vizor Vault doesn’t support. Update Vizor Vault, then create a new request in Vizor Wallet.'**
  String get thisSigningRequestUsesAFormat;

  /// No description provided for @cameraAccessIsUnavailableTryScanning.
  ///
  /// In en, this message translates to:
  /// **'Camera access is unavailable. Try scanning again.'**
  String get cameraAccessIsUnavailableTryScanning;

  /// No description provided for @checkVizorWalletBeforeSigningThis.
  ///
  /// In en, this message translates to:
  /// **'Check Vizor Wallet before signing this transaction again.'**
  String get checkVizorWalletBeforeSigningThis;

  /// No description provided for @checkVizorWalletBeforeRequestingAnother.
  ///
  /// In en, this message translates to:
  /// **'Check Vizor Wallet before requesting another voting signature.'**
  String get checkVizorWalletBeforeRequestingAnother;

  /// No description provided for @theRequestCouldNotBeVerified.
  ///
  /// In en, this message translates to:
  /// **'The request could not be verified. Try scanning again.'**
  String get theRequestCouldNotBeVerified;

  /// No description provided for @theRequestCouldNotBeVerifiedScanItAgain.
  ///
  /// In en, this message translates to:
  /// **'The request could not be verified. Scan it again.'**
  String get theRequestCouldNotBeVerifiedScanItAgain;

  /// No description provided for @signingWasNotApprovedScanA.
  ///
  /// In en, this message translates to:
  /// **'Signing was not approved. Scan a new request when you are ready.'**
  String get signingWasNotApprovedScanA;

  /// No description provided for @thisRequestWasNotApprovedScan.
  ///
  /// In en, this message translates to:
  /// **'This request was not approved. Scan a new request when you are ready.'**
  String get thisRequestWasNotApprovedScan;

  /// No description provided for @thisRequestWasStoppedStartA.
  ///
  /// In en, this message translates to:
  /// **'This request was stopped. Start a new scan when you are ready.'**
  String get thisRequestWasStoppedStartA;

  /// No description provided for @signedResponseUnavailableCheckVizorWalletBeforeSigningAgain.
  ///
  /// In en, this message translates to:
  /// **'Signed response unavailable. Check Vizor Wallet before signing again.'**
  String get signedResponseUnavailableCheckVizorWalletBeforeSigningAgain;

  /// No description provided for @theResponseQrWasClosedCheck.
  ///
  /// In en, this message translates to:
  /// **'The response QR was closed. Check Vizor Wallet before signing this request again.'**
  String get theResponseQrWasClosedCheck;

  /// No description provided for @showASigningRequestOrReceiving.
  ///
  /// In en, this message translates to:
  /// **'Show a signing request or receiving address from Vizor Wallet.'**
  String get showASigningRequestOrReceiving;

  /// No description provided for @thisIsASigningRequestUse.
  ///
  /// In en, this message translates to:
  /// **'This is a signing request. Use Scan request on Home.'**
  String get thisIsASigningRequestUse;

  /// No description provided for @thisSigningSessionHasEndedCancel.
  ///
  /// In en, this message translates to:
  /// **'This signing session has ended. Cancel the request in Vizor Wallet, then start again.'**
  String get thisSigningSessionHasEndedCancel;

  /// No description provided for @paymentLinksCantBeCheckedHere.
  ///
  /// In en, this message translates to:
  /// **'Payment links can\'t be checked here. Show the plain address QR in Vizor Wallet.'**
  String get paymentLinksCantBeCheckedHere;

  /// No description provided for @thisQrIsntARequestOr.
  ///
  /// In en, this message translates to:
  /// **'This QR isn\'t a request or address from Vizor Wallet.'**
  String get thisQrIsntARequestOr;

  /// No description provided for @thisScanExpiredStartANew.
  ///
  /// In en, this message translates to:
  /// **'This scan expired. Start a new scan when you are ready.'**
  String get thisScanExpiredStartANew;

  /// No description provided for @theScanCouldNotBeCompleted.
  ///
  /// In en, this message translates to:
  /// **'The scan could not be completed. Start a new scan and try again.'**
  String get theScanCouldNotBeCompleted;

  /// No description provided for @theCameraIsUnavailableBecauseAnother.
  ///
  /// In en, this message translates to:
  /// **'The camera is unavailable because another scan is active.'**
  String get theCameraIsUnavailableBecauseAnother;

  /// No description provided for @theCameraResultCouldNotBe.
  ///
  /// In en, this message translates to:
  /// **'The camera result could not be read safely.'**
  String get theCameraResultCouldNotBe;

  /// No description provided for @theScanCouldNotBeCompletedSafelyTryAgain.
  ///
  /// In en, this message translates to:
  /// **'The scan could not be completed safely. Try again.'**
  String get theScanCouldNotBeCompletedSafelyTryAgain;

  /// No description provided for @couldntReadThisAddressShowThe.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t read this address. Show the full address QR in Vizor Wallet and scan it again.'**
  String get couldntReadThisAddressShowThe;

  /// No description provided for @thisAddressIsTooLongTo.
  ///
  /// In en, this message translates to:
  /// **'This address is too long to check. Use a shorter address from Vizor Wallet, then scan it again.'**
  String get thisAddressIsTooLongTo;

  /// No description provided for @thisAddressUsesANetworkVault.
  ///
  /// In en, this message translates to:
  /// **'This address uses a network Vault doesn\'t support and is too long to check. Show a shorter address for the current network in Vizor Wallet.'**
  String get thisAddressUsesANetworkVault;

  /// No description provided for @theScannerIsUnavailableBecauseAnother.
  ///
  /// In en, this message translates to:
  /// **'The scanner is unavailable because another scan is active. Close the other scan, then try again.'**
  String get theScannerIsUnavailableBecauseAnother;

  /// No description provided for @theScanStoppedBeforeItCould.
  ///
  /// In en, this message translates to:
  /// **'The scan stopped before it could finish. Start a new scan when you are ready.'**
  String get theScanStoppedBeforeItCould;

  /// No description provided for @theScanWasNotApprovedStart.
  ///
  /// In en, this message translates to:
  /// **'The scan was not approved. Start a new scan when you are ready.'**
  String get theScanWasNotApprovedStart;

  /// No description provided for @theScanCouldNotAccessSecure.
  ///
  /// In en, this message translates to:
  /// **'The scan could not access secure storage. Close and reopen the app, then try again.'**
  String get theScanCouldNotAccessSecure;

  /// No description provided for @thisSettingCouldNotBeChecked.
  ///
  /// In en, this message translates to:
  /// **'This setting could not be checked. Try again.'**
  String get thisSettingCouldNotBeChecked;

  /// No description provided for @thisSettingCouldNotBeChanged.
  ///
  /// In en, this message translates to:
  /// **'This setting could not be changed. Check it again.'**
  String get thisSettingCouldNotBeChanged;

  /// No description provided for @turnOnOneTimeAddressSigning.
  ///
  /// In en, this message translates to:
  /// **'Turn on One-time address signing in Settings › Experimental to use this request.'**
  String get turnOnOneTimeAddressSigning;

  /// No description provided for @youCanContinue.
  ///
  /// In en, this message translates to:
  /// **'You can continue.'**
  String get youCanContinue;

  /// No description provided for @readyToScanConsiderTurningOff.
  ///
  /// In en, this message translates to:
  /// **'Ready to scan.\nConsider turning off Location Services.'**
  String get readyToScanConsiderTurningOff;

  /// No description provided for @connectionSettingsCouldNotBeOpened.
  ///
  /// In en, this message translates to:
  /// **'Connection settings could not be opened. Open system settings manually and check again.'**
  String get connectionSettingsCouldNotBeOpened;

  /// No description provided for @appSettingsCouldNotBeOpened.
  ///
  /// In en, this message translates to:
  /// **'App settings could not be opened. Open this app\'s settings manually, then retry.'**
  String get appSettingsCouldNotBeOpened;

  /// No description provided for @mainnet.
  ///
  /// In en, this message translates to:
  /// **'Mainnet'**
  String get mainnet;

  /// No description provided for @testnet.
  ///
  /// In en, this message translates to:
  /// **'Testnet'**
  String get testnet;

  /// No description provided for @thisNetwork.
  ///
  /// In en, this message translates to:
  /// **'this network'**
  String get thisNetwork;

  /// No description provided for @passcodeScreenCaptureActive.
  ///
  /// In en, this message translates to:
  /// **'The PIN or password screen didn’t open because screen recording or mirroring is active. Turn it off, then try again.'**
  String get passcodeScreenCaptureActive;

  /// No description provided for @passcodeScreenshotTaken.
  ///
  /// In en, this message translates to:
  /// **'The PIN or password screen closed because a screenshot was taken. Delete the screenshot, then try again.'**
  String get passcodeScreenshotTaken;

  /// No description provided for @account0.
  ///
  /// In en, this message translates to:
  /// **'Account 0'**
  String get account0;

  /// No description provided for @androidTrustedEnvironment.
  ///
  /// In en, this message translates to:
  /// **'Android trusted environment'**
  String get androidTrustedEnvironment;

  /// No description provided for @iosDeviceOnlyKeychain.
  ///
  /// In en, this message translates to:
  /// **'iOS device-only Keychain'**
  String get iosDeviceOnlyKeychain;

  /// No description provided for @unknownProtectionProfile.
  ///
  /// In en, this message translates to:
  /// **'Unknown protection profile'**
  String get unknownProtectionProfile;

  /// No description provided for @available.
  ///
  /// In en, this message translates to:
  /// **'Available'**
  String get available;

  /// No description provided for @unavailable.
  ///
  /// In en, this message translates to:
  /// **'Unavailable'**
  String get unavailable;

  /// No description provided for @unverified.
  ///
  /// In en, this message translates to:
  /// **'Unverified'**
  String get unverified;

  /// No description provided for @invalidObservation.
  ///
  /// In en, this message translates to:
  /// **'Invalid observation'**
  String get invalidObservation;

  /// No description provided for @unknownPlatform.
  ///
  /// In en, this message translates to:
  /// **'Unknown platform'**
  String get unknownPlatform;

  /// No description provided for @theNativeCapabilityObservationWasMissing.
  ///
  /// In en, this message translates to:
  /// **'The native capability observation was missing or invalid.'**
  String get theNativeCapabilityObservationWasMissing;

  /// No description provided for @noWiFiCellularOrWired.
  ///
  /// In en, this message translates to:
  /// **'No Wi-Fi, cellular or wired connection detected.'**
  String get noWiFiCellularOrWired;

  /// No description provided for @wiFiConnectionDetected.
  ///
  /// In en, this message translates to:
  /// **'Wi-Fi connection detected.'**
  String get wiFiConnectionDetected;

  /// No description provided for @cellularConnectionDetected.
  ///
  /// In en, this message translates to:
  /// **'Cellular connection detected.'**
  String get cellularConnectionDetected;

  /// No description provided for @wiredConnectionDetected.
  ///
  /// In en, this message translates to:
  /// **'Wired connection detected.'**
  String get wiredConnectionDetected;

  /// No description provided for @networkConnectionDetected.
  ///
  /// In en, this message translates to:
  /// **'Network connection detected.'**
  String get networkConnectionDetected;

  /// No description provided for @airplaneModeIsOff.
  ///
  /// In en, this message translates to:
  /// **'Airplane Mode is off.'**
  String airplaneModeIsOff(String os);

  /// No description provided for @wiFiIsOn.
  ///
  /// In en, this message translates to:
  /// **'Wi-Fi is on.'**
  String get wiFiIsOn;

  /// No description provided for @bluetoothIsOn.
  ///
  /// In en, this message translates to:
  /// **'Bluetooth is on.'**
  String get bluetoothIsOn;

  /// No description provided for @locationServicesIsOn.
  ///
  /// In en, this message translates to:
  /// **'Location Services is on.'**
  String get locationServicesIsOn;

  /// No description provided for @usbDebuggingIsOn.
  ///
  /// In en, this message translates to:
  /// **'USB debugging is on.'**
  String get usbDebuggingIsOn;

  /// No description provided for @someConnectionSettingsCouldNotBe.
  ///
  /// In en, this message translates to:
  /// **'Some connection settings could not be checked.'**
  String get someConnectionSettingsCouldNotBe;

  /// No description provided for @trustedEnvironment.
  ///
  /// In en, this message translates to:
  /// **'Trusted environment'**
  String get trustedEnvironment;

  /// No description provided for @deviceOnlyKeychain.
  ///
  /// In en, this message translates to:
  /// **'Device-only Keychain'**
  String get deviceOnlyKeychain;

  /// No description provided for @emptyMemo.
  ///
  /// In en, this message translates to:
  /// **'Empty memo'**
  String get emptyMemo;

  /// No description provided for @binaryMemo.
  ///
  /// In en, this message translates to:
  /// **'Binary memo'**
  String get binaryMemo;

  /// No description provided for @zcashMainnet.
  ///
  /// In en, this message translates to:
  /// **'Zcash mainnet'**
  String get zcashMainnet;

  /// No description provided for @zcashTestnet.
  ///
  /// In en, this message translates to:
  /// **'Zcash testnet'**
  String get zcashTestnet;

  /// No description provided for @signingNetworkMismatch.
  ///
  /// In en, this message translates to:
  /// **'Signing network mismatch'**
  String get signingNetworkMismatch;

  /// No description provided for @unlockTimedOut.
  ///
  /// In en, this message translates to:
  /// **'Unlock timed out'**
  String get unlockTimedOut;

  /// No description provided for @storageCouldNotBeChecked.
  ///
  /// In en, this message translates to:
  /// **'Storage could not be checked'**
  String get storageCouldNotBeChecked;

  /// No description provided for @protectedStorageIsMissing.
  ///
  /// In en, this message translates to:
  /// **'Protected storage is missing'**
  String get protectedStorageIsMissing;

  /// No description provided for @yourWalletDataDidntPassIts.
  ///
  /// In en, this message translates to:
  /// **'Your wallet data didn\'t pass its check'**
  String get yourWalletDataDidntPassIts;

  /// No description provided for @walletDataFromAPreviousInstallation.
  ///
  /// In en, this message translates to:
  /// **'Wallet data from a previous installation remains'**
  String get walletDataFromAPreviousInstallation;

  /// No description provided for @walletRecordsDoNotMatch.
  ///
  /// In en, this message translates to:
  /// **'Wallet records do not match'**
  String get walletRecordsDoNotMatch;

  /// No description provided for @walletProtectionChanged.
  ///
  /// In en, this message translates to:
  /// **'Wallet protection changed'**
  String get walletProtectionChanged;

  /// No description provided for @vaultSetupUnconfirmedTitle.
  ///
  /// In en, this message translates to:
  /// **'Vault setup could not be confirmed'**
  String get vaultSetupUnconfirmedTitle;

  /// No description provided for @thisStepCouldNotBeClosedSafely.
  ///
  /// In en, this message translates to:
  /// **'This step could not be closed safely'**
  String get thisStepCouldNotBeClosedSafely;

  /// No description provided for @theSelectedNetworkCouldNotBe.
  ///
  /// In en, this message translates to:
  /// **'The selected network could not be verified. Close and reopen the app.'**
  String get theSelectedNetworkCouldNotBe;

  /// No description provided for @enterYourPinOrPasswordAgain.
  ///
  /// In en, this message translates to:
  /// **'Enter your PIN or password again to unlock this vault.'**
  String get enterYourPinOrPasswordAgain;

  /// No description provided for @closeThisAppCompletelyThenReopen.
  ///
  /// In en, this message translates to:
  /// **'Close this app completely, then reopen it to check your wallet.'**
  String get closeThisAppCompletelyThenReopen;

  /// No description provided for @unlockWasCancelledTryAgainTo.
  ///
  /// In en, this message translates to:
  /// **'Unlock was cancelled. Try again to open a vault.'**
  String get unlockWasCancelledTryAgainTo;

  /// No description provided for @returnToThisAppAndCheck.
  ///
  /// In en, this message translates to:
  /// **'Return to this app and check wallet access again.'**
  String get returnToThisAppAndCheck;

  /// No description provided for @vizorVaultCouldntVerifyYourWallet.
  ///
  /// In en, this message translates to:
  /// **'Vizor Vault couldn’t verify your wallet data. Keep the app installed.'**
  String get vizorVaultCouldntVerifyYourWallet;

  /// No description provided for @yourWalletDataCouldNotBe.
  ///
  /// In en, this message translates to:
  /// **'Your wallet data could not be found. Keep your secret passphrase and review recovery steps before making changes.'**
  String get yourWalletDataCouldNotBe;

  /// No description provided for @keepYourSecretPassphraseBeforeContinuing.
  ///
  /// In en, this message translates to:
  /// **'Keep your secret passphrase before continuing.'**
  String get keepYourSecretPassphraseBeforeContinuing;

  /// No description provided for @thisPhoneStillHasWalletData.
  ///
  /// In en, this message translates to:
  /// **'This phone still has wallet data from a previous installation. If you have your secret passphrase, remove the wallet from this phone and start again.'**
  String get thisPhoneStillHasWalletData;

  /// No description provided for @yourWalletDataDidntPassItsCheckKeepYour.
  ///
  /// In en, this message translates to:
  /// **'Your wallet data didn’t pass its check. Keep your secret passphrase before continuing.'**
  String get yourWalletDataDidntPassItsCheckKeepYour;

  /// No description provided for @thisPhonesProtectionChangedKeepYour.
  ///
  /// In en, this message translates to:
  /// **'This phone’s protection changed. Keep your secret passphrase and review recovery steps before using this vault.'**
  String get thisPhonesProtectionChangedKeepYour;

  /// No description provided for @theAppCouldNotConfirmYour.
  ///
  /// In en, this message translates to:
  /// **'The app could not confirm your wallet after setup. Keep your secret passphrase and check again.'**
  String get theAppCouldNotConfirmYour;

  /// No description provided for @closeAndReopenThisAppBefore.
  ///
  /// In en, this message translates to:
  /// **'Close and reopen this app before another protected action. If this keeps happening, review recovery on another offline phone.'**
  String get closeAndReopenThisAppBefore;

  /// No description provided for @showFullscreen.
  ///
  /// In en, this message translates to:
  /// **'Show full screen'**
  String get showFullscreen;

  /// No description provided for @scanNotWorking.
  ///
  /// In en, this message translates to:
  /// **'Scan not working?'**
  String get scanNotWorking;

  /// No description provided for @offlineSignerForVizorWallet.
  ///
  /// In en, this message translates to:
  /// **'Offline transaction signer for Vizor Wallet'**
  String get offlineSignerForVizorWallet;

  /// No description provided for @showMyAddress.
  ///
  /// In en, this message translates to:
  /// **'Show my address'**
  String get showMyAddress;

  /// No description provided for @myAddress.
  ///
  /// In en, this message translates to:
  /// **'My address'**
  String get myAddress;

  /// No description provided for @addressQr.
  ///
  /// In en, this message translates to:
  /// **'Address QR'**
  String get addressQr;

  /// No description provided for @rotateAddress.
  ///
  /// In en, this message translates to:
  /// **'Rotate address'**
  String get rotateAddress;

  /// No description provided for @checkAnAddress.
  ///
  /// In en, this message translates to:
  /// **'Check an address'**
  String get checkAnAddress;

  /// No description provided for @shieldedAddressKind.
  ///
  /// In en, this message translates to:
  /// **'Shielded'**
  String get shieldedAddressKind;

  /// No description provided for @postQuantumAddressKind.
  ///
  /// In en, this message translates to:
  /// **'Post-quantum'**
  String get postQuantumAddressKind;

  /// No description provided for @postQuantumKeys.
  ///
  /// In en, this message translates to:
  /// **'Shielded + post-quantum keys'**
  String get postQuantumKeys;

  /// No description provided for @postQuantumPublic.
  ///
  /// In en, this message translates to:
  /// **'Post-quantum payments are public on chain.'**
  String get postQuantumPublic;

  /// No description provided for @showQr.
  ///
  /// In en, this message translates to:
  /// **'Show QR'**
  String get showQr;

  /// No description provided for @shieldedOnly.
  ///
  /// In en, this message translates to:
  /// **'Shielded only'**
  String get shieldedOnly;

  /// No description provided for @addKeysLater.
  ///
  /// In en, this message translates to:
  /// **'You can add post-quantum keys later.'**
  String get addKeysLater;

  /// No description provided for @chooseAccountQr.
  ///
  /// In en, this message translates to:
  /// **'Choose what to include in the QR. Tap Show QR, then confirm.'**
  String get chooseAccountQr;

  /// No description provided for @carriesPostQuantumKeys.
  ///
  /// In en, this message translates to:
  /// **'Post-quantum keys'**
  String get carriesPostQuantumKeys;

  /// No description provided for @networkLabel.
  ///
  /// In en, this message translates to:
  /// **'Network'**
  String get networkLabel;

  /// No description provided for @verificationSetting.
  ///
  /// In en, this message translates to:
  /// **'One-time address signing'**
  String get verificationSetting;

  /// No description provided for @postQuantumAddress.
  ///
  /// In en, this message translates to:
  /// **'Post-quantum address'**
  String get postQuantumAddress;

  /// No description provided for @moveToPostQuantumFunds.
  ///
  /// In en, this message translates to:
  /// **'Move to post-quantum funds'**
  String get moveToPostQuantumFunds;

  /// No description provided for @withdrawFromPostQuantumFunds.
  ///
  /// In en, this message translates to:
  /// **'Withdraw from post-quantum funds'**
  String get withdrawFromPostQuantumFunds;

  /// No description provided for @sendFromPostQuantumFunds.
  ///
  /// In en, this message translates to:
  /// **'Send from post-quantum funds'**
  String get sendFromPostQuantumFunds;

  /// No description provided for @sendFromTransparentFunds.
  ///
  /// In en, this message translates to:
  /// **'Send from transparent funds'**
  String get sendFromTransparentFunds;

  /// No description provided for @sendFromMixedFunds.
  ///
  /// In en, this message translates to:
  /// **'Send from mixed funds'**
  String get sendFromMixedFunds;

  /// No description provided for @withdrawFromMixedFunds.
  ///
  /// In en, this message translates to:
  /// **'Withdraw from mixed funds'**
  String get withdrawFromMixedFunds;

  /// No description provided for @mixed.
  ///
  /// In en, this message translates to:
  /// **'Mixed'**
  String get mixed;

  /// No description provided for @paymentToOwnAddress.
  ///
  /// In en, this message translates to:
  /// **'Payment to your own address'**
  String get paymentToOwnAddress;

  /// No description provided for @toOwnAddress.
  ///
  /// In en, this message translates to:
  /// **'To your own address'**
  String get toOwnAddress;

  /// No description provided for @postQuantumOwnPaymentCheckedAtSigning.
  ///
  /// In en, this message translates to:
  /// **'Vault checks that payments to your own post-quantum addresses use your keys when you sign.'**
  String get postQuantumOwnPaymentCheckedAtSigning;

  /// No description provided for @postQuantumAddressNotOwnedTitle.
  ///
  /// In en, this message translates to:
  /// **'Post-quantum address doesn\'t match'**
  String get postQuantumAddressNotOwnedTitle;

  /// No description provided for @postQuantumFundsMoveInNote.
  ///
  /// In en, this message translates to:
  /// **'Post-quantum funds are public. Moving them out costs a higher fee.'**
  String get postQuantumFundsMoveInNote;

  /// No description provided for @postQuantumFundsShieldNote.
  ///
  /// In en, this message translates to:
  /// **'This move is public. Once shielded, your funds stay private.'**
  String get postQuantumFundsShieldNote;

  /// No description provided for @postQuantumFundsMoveOutNote.
  ///
  /// In en, this message translates to:
  /// **'This move is public, and so is your transparent balance.'**
  String get postQuantumFundsMoveOutNote;

  /// No description provided for @postQuantumFundsPaymentNote.
  ///
  /// In en, this message translates to:
  /// **'Your recipient and amount are public.'**
  String get postQuantumFundsPaymentNote;

  /// No description provided for @shieldedYours.
  ///
  /// In en, this message translates to:
  /// **'Shielded · yours'**
  String get shieldedYours;

  /// No description provided for @transparentYours.
  ///
  /// In en, this message translates to:
  /// **'Transparent · yours'**
  String get transparentYours;

  /// No description provided for @settingOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get settingOff;

  /// No description provided for @openControlCenterAdvice.
  ///
  /// In en, this message translates to:
  /// **'Open Control Center and turn on Airplane Mode.'**
  String get openControlCenterAdvice;

  /// No description provided for @bluetooth.
  ///
  /// In en, this message translates to:
  /// **'Bluetooth'**
  String get bluetooth;

  /// No description provided for @wifi.
  ///
  /// In en, this message translates to:
  /// **'Wi-Fi'**
  String get wifi;

  /// No description provided for @airplaneMode.
  ///
  /// In en, this message translates to:
  /// **'Airplane Mode'**
  String airplaneMode(String os);

  /// No description provided for @homeTurnOnAirplaneMode.
  ///
  /// In en, this message translates to:
  /// **'Turn on Airplane Mode'**
  String homeTurnOnAirplaneMode(String os);

  /// No description provided for @homeTurnOffLocationServices.
  ///
  /// In en, this message translates to:
  /// **'Turn off Location Services'**
  String get homeTurnOffLocationServices;

  /// No description provided for @homeCheckingConnection.
  ///
  /// In en, this message translates to:
  /// **'Checking…'**
  String get homeCheckingConnection;

  /// No description provided for @networkConnection.
  ///
  /// In en, this message translates to:
  /// **'Network connection'**
  String get networkConnection;

  /// No description provided for @connectedToNetwork.
  ///
  /// In en, this message translates to:
  /// **'Connected to a network'**
  String get connectedToNetwork;

  /// No description provided for @online.
  ///
  /// In en, this message translates to:
  /// **'Online'**
  String get online;

  /// No description provided for @ignored.
  ///
  /// In en, this message translates to:
  /// **'Ignored'**
  String get ignored;

  /// No description provided for @locationSettingsAdvice.
  ///
  /// In en, this message translates to:
  /// **'Location Services is in Settings › Privacy & Security.'**
  String get locationSettingsAdvice;

  /// No description provided for @ignoreAndProceed.
  ///
  /// In en, this message translates to:
  /// **'Ignore until Vizor Vault closes'**
  String get ignoreAndProceed;

  /// No description provided for @locationServices.
  ///
  /// In en, this message translates to:
  /// **'Location Services'**
  String get locationServices;

  /// No description provided for @checkAgain.
  ///
  /// In en, this message translates to:
  /// **'Check again'**
  String get checkAgain;

  /// No description provided for @vaultQrCode.
  ///
  /// In en, this message translates to:
  /// **'Scan with Vizor Wallet'**
  String get vaultQrCode;

  /// No description provided for @walletLabel.
  ///
  /// In en, this message translates to:
  /// **'Vault'**
  String get walletLabel;

  /// No description provided for @connectionQrAccessCaution.
  ///
  /// In en, this message translates to:
  /// **'Anyone who scans this can see this vault\'s activity.'**
  String get connectionQrAccessCaution;

  /// No description provided for @walletNameVisibility.
  ///
  /// In en, this message translates to:
  /// **'Shown on this phone and in the account QR you show Vizor Wallet.'**
  String get walletNameVisibility;

  /// No description provided for @later.
  ///
  /// In en, this message translates to:
  /// **'Later'**
  String get later;

  /// No description provided for @vizorShowsAndSends.
  ///
  /// In en, this message translates to:
  /// **'Vizor Wallet shows and sends'**
  String get vizorShowsAndSends;

  /// No description provided for @thisPhoneHoldsKeys.
  ///
  /// In en, this message translates to:
  /// **'Vizor Vault holds the keys'**
  String get thisPhoneHoldsKeys;

  /// No description provided for @linkedByQrOnly.
  ///
  /// In en, this message translates to:
  /// **'Linked by QR codes only'**
  String get linkedByQrOnly;

  /// No description provided for @turnOffWifi.
  ///
  /// In en, this message translates to:
  /// **'Turn off Wi-Fi'**
  String get turnOffWifi;

  /// No description provided for @turnOffBluetooth.
  ///
  /// In en, this message translates to:
  /// **'Turn off Bluetooth'**
  String get turnOffBluetooth;

  /// No description provided for @retryWalletPasscode.
  ///
  /// In en, this message translates to:
  /// **'Unlock vault'**
  String get retryWalletPasscode;

  /// No description provided for @enterWalletPasscode.
  ///
  /// In en, this message translates to:
  /// **'Enter this vault’s PIN or password'**
  String get enterWalletPasscode;

  /// No description provided for @offlineUpdate.
  ///
  /// In en, this message translates to:
  /// **'Update Vizor Vault'**
  String get offlineUpdate;

  /// No description provided for @iosAppStore.
  ///
  /// In en, this message translates to:
  /// **'iOS · App Store'**
  String get iosAppStore;

  /// No description provided for @thisPhoneGoesOnlineOnlyFor.
  ///
  /// In en, this message translates to:
  /// **'This phone goes online only for the update.'**
  String get thisPhoneGoesOnlineOnlyFor;

  /// No description provided for @checkYourBackup.
  ///
  /// In en, this message translates to:
  /// **'Check your backup'**
  String get checkYourBackup;

  /// No description provided for @makeSureYour24WordSecret.
  ///
  /// In en, this message translates to:
  /// **'Make sure your 24-word secret passphrase backup is safe.'**
  String get makeSureYour24WordSecret;

  /// No description provided for @updateFromTheAppStore.
  ///
  /// In en, this message translates to:
  /// **'Update from the App Store'**
  String get updateFromTheAppStore;

  /// No description provided for @connectForAMomentAndUpdate.
  ///
  /// In en, this message translates to:
  /// **'Connect for a moment and update Vizor Vault.'**
  String get connectForAMomentAndUpdate;

  /// No description provided for @goOfflineAgain.
  ///
  /// In en, this message translates to:
  /// **'Go offline again'**
  String get goOfflineAgain;

  /// No description provided for @turnAirplaneModeBackOnTurn.
  ///
  /// In en, this message translates to:
  /// **'Turn Airplane Mode back on. Turn Wi-Fi, Bluetooth and Location Services off before signing.'**
  String turnAirplaneModeBackOnTurn(String os);

  /// No description provided for @thisVersionCannotCheckThisRequest.
  ///
  /// In en, this message translates to:
  /// **'This version cannot check this request format. Check the App Store for a newer version.'**
  String get thisVersionCannotCheckThisRequest;

  /// No description provided for @androidGooglePlay.
  ///
  /// In en, this message translates to:
  /// **'Android · Google Play'**
  String get androidGooglePlay;

  /// No description provided for @updateFromGooglePlay.
  ///
  /// In en, this message translates to:
  /// **'Update from Google Play'**
  String get updateFromGooglePlay;

  /// No description provided for @thisVersionCannotCheckThisRequestFormatCheckGoogle.
  ///
  /// In en, this message translates to:
  /// **'This version cannot check this request format. Check Google Play for a newer version.'**
  String get thisVersionCannotCheckThisRequestFormatCheckGoogle;

  /// No description provided for @androidOfflineApk.
  ///
  /// In en, this message translates to:
  /// **'Android · Offline APK'**
  String get androidOfflineApk;

  /// No description provided for @thisPhoneStaysOfflineTheWhole.
  ///
  /// In en, this message translates to:
  /// **'This phone stays offline the whole time.'**
  String get thisPhoneStaysOfflineTheWhole;

  /// No description provided for @downloadOnAnotherDevice.
  ///
  /// In en, this message translates to:
  /// **'Download on another device'**
  String get downloadOnAnotherDevice;

  /// No description provided for @getTheNewVizorVaultApk.
  ///
  /// In en, this message translates to:
  /// **'Get the new Vizor Vault APK from the official release.'**
  String get getTheNewVizorVaultApk;

  /// No description provided for @copyTheApk.
  ///
  /// In en, this message translates to:
  /// **'Copy the APK'**
  String get copyTheApk;

  /// No description provided for @putItOnAUsbDrive.
  ///
  /// In en, this message translates to:
  /// **'Put it on a USB drive or microSD card.'**
  String get putItOnAUsbDrive;

  /// No description provided for @installItOnThisPhone.
  ///
  /// In en, this message translates to:
  /// **'Install it on this phone'**
  String get installItOnThisPhone;

  /// No description provided for @installTheApkWhileThisPhone.
  ///
  /// In en, this message translates to:
  /// **'Install the APK while this phone is offline.'**
  String get installTheApkWhileThisPhone;

  /// No description provided for @thisVersionCannotCheckThisRequestFormatInstallThe.
  ///
  /// In en, this message translates to:
  /// **'This version cannot check this request format. Install the new APK from the official release.'**
  String get thisVersionCannotCheckThisRequestFormatInstallThe;

  /// No description provided for @delegationRecipientLabel.
  ///
  /// In en, this message translates to:
  /// **'Delegation recipient'**
  String get delegationRecipientLabel;

  /// No description provided for @accountLabel.
  ///
  /// In en, this message translates to:
  /// **'Account'**
  String get accountLabel;

  /// No description provided for @youSend.
  ///
  /// In en, this message translates to:
  /// **'You send'**
  String get youSend;

  /// No description provided for @youShield.
  ///
  /// In en, this message translates to:
  /// **'You shield'**
  String get youShield;

  /// No description provided for @youMove.
  ///
  /// In en, this message translates to:
  /// **'You move'**
  String get youMove;

  /// No description provided for @youDelegate.
  ///
  /// In en, this message translates to:
  /// **'You delegate'**
  String get youDelegate;

  /// No description provided for @scanKeepCameraGuidance.
  ///
  /// In en, this message translates to:
  /// **'Keep the camera on Vizor Wallet\'s QR until it finishes.'**
  String get scanKeepCameraGuidance;

  /// No description provided for @wrongNetworkCause.
  ///
  /// In en, this message translates to:
  /// **'This request uses a different network. Use the same network as this vault in Vizor Wallet, then scan again.'**
  String get wrongNetworkCause;

  /// No description provided for @scanResponse.
  ///
  /// In en, this message translates to:
  /// **'Show to Vizor Wallet'**
  String get scanResponse;

  /// No description provided for @saplingResponseWarning.
  ///
  /// In en, this message translates to:
  /// **'Scan only with your Vizor Wallet. Anyone who scans this can see this vault\'s Sapling activity.'**
  String get saplingResponseWarning;

  /// No description provided for @responseInstruction.
  ///
  /// In en, this message translates to:
  /// **'Screen stays awake. Scan this with Vizor Wallet to finish this request.'**
  String get responseInstruction;

  /// No description provided for @intentNone.
  ///
  /// In en, this message translates to:
  /// **'None'**
  String get intentNone;

  /// No description provided for @privateIntent.
  ///
  /// In en, this message translates to:
  /// **'Your recipient and amount stay private.'**
  String get privateIntent;

  /// No description provided for @verifiedThisAccount.
  ///
  /// In en, this message translates to:
  /// **'Verified as this account'**
  String get verifiedThisAccount;

  /// No description provided for @votingRoundLabel.
  ///
  /// In en, this message translates to:
  /// **'Voting round'**
  String get votingRoundLabel;

  /// No description provided for @memoDataDetails.
  ///
  /// In en, this message translates to:
  /// **'Data · see transaction details'**
  String get memoDataDetails;

  /// No description provided for @saplingAddress.
  ///
  /// In en, this message translates to:
  /// **'Sapling address'**
  String get saplingAddress;

  /// No description provided for @replaceUnavailableProfileMetadata.
  ///
  /// In en, this message translates to:
  /// **'Your profile image could not be loaded. Choose a new image and save, or close and try again later.'**
  String get replaceUnavailableProfileMetadata;

  /// No description provided for @profileImageReadFailed.
  ///
  /// In en, this message translates to:
  /// **'Your profile image could not be loaded. Try again, or close this sheet to continue.'**
  String get profileImageReadFailed;

  /// No description provided for @accountNameTitle.
  ///
  /// In en, this message translates to:
  /// **'Account name'**
  String get accountNameTitle;

  /// No description provided for @profileImage.
  ///
  /// In en, this message translates to:
  /// **'Profile image'**
  String get profileImage;

  /// No description provided for @profileImageSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Profile image could not be saved. Try again.'**
  String get profileImageSaveFailed;

  /// No description provided for @back.
  ///
  /// In en, this message translates to:
  /// **'Back'**
  String get back;

  /// No description provided for @cancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get cancel;

  /// No description provided for @close.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get close;

  /// No description provided for @continueAction.
  ///
  /// In en, this message translates to:
  /// **'Continue'**
  String get continueAction;

  /// No description provided for @details.
  ///
  /// In en, this message translates to:
  /// **'Details'**
  String get details;

  /// No description provided for @wordsExposed.
  ///
  /// In en, this message translates to:
  /// **'Words exposed'**
  String get wordsExposed;

  /// No description provided for @removeThisVault.
  ///
  /// In en, this message translates to:
  /// **'Remove this vault'**
  String get removeThisVault;

  /// No description provided for @detailsForSupport.
  ///
  /// In en, this message translates to:
  /// **'Details for support'**
  String get detailsForSupport;

  /// No description provided for @settings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settings;

  /// No description provided for @experimentalFeatureIsOff.
  ///
  /// In en, this message translates to:
  /// **'Experimental feature is off'**
  String get experimentalFeatureIsOff;

  /// No description provided for @connectionQr.
  ///
  /// In en, this message translates to:
  /// **'Account QR'**
  String get connectionQr;

  /// No description provided for @addressHidden.
  ///
  /// In en, this message translates to:
  /// **'Address hidden'**
  String get addressHidden;

  /// No description provided for @checkReceiveAddress.
  ///
  /// In en, this message translates to:
  /// **'Check receive address'**
  String get checkReceiveAddress;

  /// No description provided for @closeAddressCheck.
  ///
  /// In en, this message translates to:
  /// **'Close address check'**
  String get closeAddressCheck;

  /// No description provided for @checkingAddress.
  ///
  /// In en, this message translates to:
  /// **'Checking address…'**
  String get checkingAddress;

  /// No description provided for @verifyingReceiveAddress.
  ///
  /// In en, this message translates to:
  /// **'Checking this address…'**
  String get verifyingReceiveAddress;

  /// No description provided for @addressCheckUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Address check unavailable'**
  String get addressCheckUnavailable;

  /// No description provided for @scanAddressAgain.
  ///
  /// In en, this message translates to:
  /// **'Return home and scan the address again.'**
  String get scanAddressAgain;

  /// No description provided for @scanReceiveAddressInVizor.
  ///
  /// In en, this message translates to:
  /// **'Scan an address'**
  String get scanReceiveAddressInVizor;

  /// No description provided for @addressQrOnly.
  ///
  /// In en, this message translates to:
  /// **'Open Receive in Vizor Wallet.'**
  String get addressQrOnly;

  /// No description provided for @addressResultType.
  ///
  /// In en, this message translates to:
  /// **'Type'**
  String get addressResultType;

  /// No description provided for @changeAddress.
  ///
  /// In en, this message translates to:
  /// **'This is a change address'**
  String get changeAddress;

  /// No description provided for @checkReceivingAddress.
  ///
  /// In en, this message translates to:
  /// **'Check this receiving address'**
  String get checkReceivingAddress;

  /// No description provided for @addressNotFromVault.
  ///
  /// In en, this message translates to:
  /// **'Not an address from this Vizor Vault'**
  String get addressNotFromVault;

  /// No description provided for @doNotReceiveAtForeignAddress.
  ///
  /// In en, this message translates to:
  /// **'Don\'t use it to receive into this wallet.'**
  String get doNotReceiveAtForeignAddress;

  /// No description provided for @addressNotConfirmed.
  ///
  /// In en, this message translates to:
  /// **'Address not confirmed'**
  String get addressNotConfirmed;

  /// No description provided for @addressPartlyChecked.
  ///
  /// In en, this message translates to:
  /// **'Address only partly checked'**
  String get addressPartlyChecked;

  /// No description provided for @addressDoesNotFullyMatch.
  ///
  /// In en, this message translates to:
  /// **'Address doesn\'t fully match'**
  String get addressDoesNotFullyMatch;

  /// No description provided for @addressTypeUnsupported.
  ///
  /// In en, this message translates to:
  /// **'Address type not supported'**
  String get addressTypeUnsupported;

  /// No description provided for @differentNetwork.
  ///
  /// In en, this message translates to:
  /// **'Different network'**
  String get differentNetwork;

  /// No description provided for @networkUnsupported.
  ///
  /// In en, this message translates to:
  /// **'Network not supported'**
  String get networkUnsupported;

  /// No description provided for @addressOwnedMixedBody.
  ///
  /// In en, this message translates to:
  /// **'It includes a change address. Show a receiving address from Vizor Wallet instead.'**
  String get addressOwnedMixedBody;

  /// No description provided for @useReceivingAddressInstead.
  ///
  /// In en, this message translates to:
  /// **'Show a receiving address from Vizor Wallet instead.'**
  String get useReceivingAddressInstead;

  /// No description provided for @addressInconclusiveWithUnsupportedBody.
  ///
  /// In en, this message translates to:
  /// **'This phone couldn\'t confirm the public option and can\'t check every other option. Check the account and full address in Vizor Wallet before using it.'**
  String get addressInconclusiveWithUnsupportedBody;

  /// No description provided for @addressInconclusiveBody.
  ///
  /// In en, this message translates to:
  /// **'This phone couldn\'t confirm the public option. Check the account in Vizor Wallet, or use a shielded receiving address.'**
  String get addressInconclusiveBody;

  /// No description provided for @addressPartialBody.
  ///
  /// In en, this message translates to:
  /// **'This phone can\'t check every receiving option. Confirm the full address and account in Vizor Wallet before using it.'**
  String get addressPartialBody;

  /// No description provided for @addressUnsupportedBody.
  ///
  /// In en, this message translates to:
  /// **'This phone can\'t check this address. Use a supported receiving address from Vizor Wallet.'**
  String get addressUnsupportedBody;

  /// No description provided for @addressRegtestBody.
  ///
  /// In en, this message translates to:
  /// **'This address is for Regtest, which Vault can\'t check. Show an address for the current network in Vizor Wallet.'**
  String get addressRegtestBody;

  /// No description provided for @wrongAddressNetworkBody.
  ///
  /// In en, this message translates to:
  /// **'This address uses a different network. Use a receiving address for this vault’s network.'**
  String get wrongAddressNetworkBody;

  /// No description provided for @matchesThisAccount.
  ///
  /// In en, this message translates to:
  /// **'Matches this account'**
  String get matchesThisAccount;

  /// No description provided for @changeAddressComponent.
  ///
  /// In en, this message translates to:
  /// **'Change address'**
  String get changeAddressComponent;

  /// No description provided for @notConfirmed.
  ///
  /// In en, this message translates to:
  /// **'Not confirmed'**
  String get notConfirmed;

  /// No description provided for @notChecked.
  ///
  /// In en, this message translates to:
  /// **'Not checked'**
  String get notChecked;

  /// No description provided for @otherOptionsNotChecked.
  ///
  /// In en, this message translates to:
  /// **'Other options — Not checked'**
  String get otherOptionsNotChecked;

  /// No description provided for @unifiedAddress.
  ///
  /// In en, this message translates to:
  /// **'Unified address'**
  String get unifiedAddress;

  /// No description provided for @shieldedAddress.
  ///
  /// In en, this message translates to:
  /// **'Shielded address'**
  String get shieldedAddress;

  /// No description provided for @noTransparentMemo.
  ///
  /// In en, this message translates to:
  /// **'None (transparent)'**
  String get noTransparentMemo;

  /// No description provided for @checkedAddress.
  ///
  /// In en, this message translates to:
  /// **'Checked address'**
  String get checkedAddress;

  /// No description provided for @screenRecordingOrMirroringIsOn.
  ///
  /// In en, this message translates to:
  /// **'Screen recording or mirroring is on'**
  String get screenRecordingOrMirroringIsOn;

  /// No description provided for @screenshotTaken.
  ///
  /// In en, this message translates to:
  /// **'Screenshot taken'**
  String get screenshotTaken;

  /// No description provided for @addressCannotBeShown.
  ///
  /// In en, this message translates to:
  /// **'Address can’t be shown'**
  String get addressCannotBeShown;

  /// No description provided for @recoveryWords.
  ///
  /// In en, this message translates to:
  /// **'Secret passphrase'**
  String get recoveryWords;

  /// No description provided for @viewingStopped.
  ///
  /// In en, this message translates to:
  /// **'Viewing stopped'**
  String get viewingStopped;

  /// No description provided for @securityLogCouldNotBeLoaded.
  ///
  /// In en, this message translates to:
  /// **'Security log couldn’t be loaded'**
  String get securityLogCouldNotBeLoaded;

  /// No description provided for @retryWhileAppActive.
  ///
  /// In en, this message translates to:
  /// **'Try again while this app is active.'**
  String get retryWhileAppActive;

  /// No description provided for @recovery.
  ///
  /// In en, this message translates to:
  /// **'Recovery'**
  String get recovery;

  /// No description provided for @reopenBeforeProtectedAction.
  ///
  /// In en, this message translates to:
  /// **'Close and reopen this app before another protected action.'**
  String get reopenBeforeProtectedAction;

  /// No description provided for @retryCloseCheck.
  ///
  /// In en, this message translates to:
  /// **'Try again. If it still fails,\nclose and reopen the app.'**
  String get retryCloseCheck;

  /// No description provided for @checkingAgain.
  ///
  /// In en, this message translates to:
  /// **'Checking again'**
  String get checkingAgain;

  /// No description provided for @waitBeforeContinuing.
  ///
  /// In en, this message translates to:
  /// **'Please wait before continuing.'**
  String get waitBeforeContinuing;

  /// No description provided for @reopenApp.
  ///
  /// In en, this message translates to:
  /// **'Close and reopen the app'**
  String get reopenApp;

  /// No description provided for @closeCheckStillFailed.
  ///
  /// In en, this message translates to:
  /// **'The check still couldn’t finish safely.\nReopen Vizor Vault before continuing.'**
  String get closeCheckStillFailed;

  /// No description provided for @restoredWordsRemainExposed.
  ///
  /// In en, this message translates to:
  /// **'Do not reuse exposed recovery words.'**
  String get restoredWordsRemainExposed;

  /// No description provided for @keepUntilRestoredVerified.
  ///
  /// In en, this message translates to:
  /// **'Recover access on another offline phone.'**
  String get keepUntilRestoredVerified;

  /// No description provided for @keepRecoveryWordsOffline.
  ///
  /// In en, this message translates to:
  /// **'Keep recovery words offline'**
  String get keepRecoveryWordsOffline;

  /// No description provided for @reviewPhoneProblem.
  ///
  /// In en, this message translates to:
  /// **'Phone problem'**
  String get reviewPhoneProblem;

  /// No description provided for @recoveryWordsMayBeExposed.
  ///
  /// In en, this message translates to:
  /// **'Secret passphrase may be exposed'**
  String get recoveryWordsMayBeExposed;

  /// No description provided for @danger.
  ///
  /// In en, this message translates to:
  /// **'Danger'**
  String get danger;

  /// No description provided for @removeWalletFromPhone.
  ///
  /// In en, this message translates to:
  /// **'Remove vault from this phone'**
  String get removeWalletFromPhone;

  /// No description provided for @backToWalletCheck.
  ///
  /// In en, this message translates to:
  /// **'Back to wallet check'**
  String get backToWalletCheck;

  /// No description provided for @freshWalletStep.
  ///
  /// In en, this message translates to:
  /// **'Create a new wallet'**
  String get freshWalletStep;

  /// No description provided for @freshWalletStepDetail.
  ///
  /// In en, this message translates to:
  /// **'Generate new words offline.'**
  String get freshWalletStepDetail;

  /// No description provided for @connectFreshAccountStep.
  ///
  /// In en, this message translates to:
  /// **'Connect to Vizor Wallet'**
  String get connectFreshAccountStep;

  /// No description provided for @connectFreshAccountStepDetail.
  ///
  /// In en, this message translates to:
  /// **'Scan the new QR and check the address on the offline phone.'**
  String get connectFreshAccountStepDetail;

  /// No description provided for @moveFundsStep.
  ///
  /// In en, this message translates to:
  /// **'Move your funds'**
  String get moveFundsStep;

  /// No description provided for @moveFundsStepDetail.
  ///
  /// In en, this message translates to:
  /// **'Send to the new address and approve with the old wallet.'**
  String get moveFundsStepDetail;

  /// No description provided for @retireOldSignerStep.
  ///
  /// In en, this message translates to:
  /// **'Confirm the transfer'**
  String get retireOldSignerStep;

  /// No description provided for @retireOldSignerStepDetail.
  ///
  /// In en, this message translates to:
  /// **'Remove the old wallet only after the funds arrive.'**
  String get retireOldSignerStepDetail;

  /// No description provided for @keepRecoveryBackupStep.
  ///
  /// In en, this message translates to:
  /// **'Keep this phone intact'**
  String get keepRecoveryBackupStep;

  /// No description provided for @keepRecoveryBackupStepDetail.
  ///
  /// In en, this message translates to:
  /// **'Don’t erase app data or reinstall Vizor Vault.'**
  String get keepRecoveryBackupStepDetail;

  /// No description provided for @restoreOfflineStep.
  ///
  /// In en, this message translates to:
  /// **'Restore on another phone'**
  String get restoreOfflineStep;

  /// No description provided for @restoreOfflineStepDetail.
  ///
  /// In en, this message translates to:
  /// **'Use your recovery words offline.'**
  String get restoreOfflineStepDetail;

  /// No description provided for @verifyRecoveryStep.
  ///
  /// In en, this message translates to:
  /// **'Verify the restored wallet'**
  String get verifyRecoveryStep;

  /// No description provided for @verifyRecoveryStepDetail.
  ///
  /// In en, this message translates to:
  /// **'Match the account and address before retiring this phone.'**
  String get verifyRecoveryStepDetail;

  /// No description provided for @removingWallet.
  ///
  /// In en, this message translates to:
  /// **'Removing vault…'**
  String get removingWallet;

  /// No description provided for @checkWalletRemoval.
  ///
  /// In en, this message translates to:
  /// **'Check vault removal'**
  String get checkWalletRemoval;

  /// No description provided for @removeThisWallet.
  ///
  /// In en, this message translates to:
  /// **'Remove this vault?'**
  String get removeThisWallet;

  /// No description provided for @removeWallet.
  ///
  /// In en, this message translates to:
  /// **'Remove vault'**
  String get removeWallet;

  /// No description provided for @confirmRecoveryWordsFirst.
  ///
  /// In en, this message translates to:
  /// **'Make sure you have your secret passphrase first.'**
  String get confirmRecoveryWordsFirst;

  /// No description provided for @exposedWordsMoveFunds.
  ///
  /// In en, this message translates to:
  /// **'Words may be exposed? Move your funds first'**
  String get exposedWordsMoveFunds;

  /// No description provided for @removalNeedsAttention.
  ///
  /// In en, this message translates to:
  /// **'Removal needs attention'**
  String get removalNeedsAttention;

  /// No description provided for @checkRemovalAgain.
  ///
  /// In en, this message translates to:
  /// **'Check removal again'**
  String get checkRemovalAgain;

  /// No description provided for @slideToRemove.
  ///
  /// In en, this message translates to:
  /// **'Slide to remove'**
  String get slideToRemove;

  /// No description provided for @keepWallet.
  ///
  /// In en, this message translates to:
  /// **'Keep vault'**
  String get keepWallet;

  /// No description provided for @scanRequest.
  ///
  /// In en, this message translates to:
  /// **'Scan request'**
  String get scanRequest;

  /// No description provided for @enlargeQr.
  ///
  /// In en, this message translates to:
  /// **'Show QR full screen'**
  String get enlargeQr;

  /// No description provided for @closeFullscreenQr.
  ///
  /// In en, this message translates to:
  /// **'Close full-screen QR'**
  String get closeFullscreenQr;

  /// No description provided for @preparingQr.
  ///
  /// In en, this message translates to:
  /// **'Preparing QR…'**
  String get preparingQr;

  /// No description provided for @pause.
  ///
  /// In en, this message translates to:
  /// **'Pause'**
  String get pause;

  /// No description provided for @play.
  ///
  /// In en, this message translates to:
  /// **'Play'**
  String get play;

  /// No description provided for @pauseQr.
  ///
  /// In en, this message translates to:
  /// **'Pause QR'**
  String get pauseQr;

  /// No description provided for @playQr.
  ///
  /// In en, this message translates to:
  /// **'Play QR'**
  String get playQr;

  /// No description provided for @next.
  ///
  /// In en, this message translates to:
  /// **'Next'**
  String get next;

  /// No description provided for @nextFrame.
  ///
  /// In en, this message translates to:
  /// **'Next frame'**
  String get nextFrame;

  /// No description provided for @flashlight.
  ///
  /// In en, this message translates to:
  /// **'Flashlight'**
  String get flashlight;

  /// No description provided for @scanFlashlightHint.
  ///
  /// In en, this message translates to:
  /// **'Tap for light'**
  String get scanFlashlightHint;

  /// No description provided for @scanFlashlightHintOn.
  ///
  /// In en, this message translates to:
  /// **'Tap to turn off'**
  String get scanFlashlightHintOn;

  /// No description provided for @qrCameraPreview.
  ///
  /// In en, this message translates to:
  /// **'QR scanner camera preview'**
  String get qrCameraPreview;

  /// No description provided for @qrCameraHint.
  ///
  /// In en, this message translates to:
  /// **'Keep the full QR code inside the camera frame.'**
  String get qrCameraHint;

  /// No description provided for @cameraRequiresMobile.
  ///
  /// In en, this message translates to:
  /// **'Camera requires Android or iOS.'**
  String get cameraRequiresMobile;

  /// No description provided for @scanHidden.
  ///
  /// In en, this message translates to:
  /// **'Scan hidden'**
  String get scanHidden;

  /// No description provided for @openingRequest.
  ///
  /// In en, this message translates to:
  /// **'Opening this request…'**
  String get openingRequest;

  /// No description provided for @walletReady.
  ///
  /// In en, this message translates to:
  /// **'Wallet ready'**
  String get walletReady;

  /// No description provided for @slideToSign.
  ///
  /// In en, this message translates to:
  /// **'Slide to sign'**
  String get slideToSign;

  /// No description provided for @cancelRequest.
  ///
  /// In en, this message translates to:
  /// **'Cancel request'**
  String get cancelRequest;

  /// No description provided for @slideApprovalHint.
  ///
  /// In en, this message translates to:
  /// **'Drag the arrow to the end. Assistive technology can activate directly.'**
  String get slideApprovalHint;

  /// No description provided for @expiresAtBlock.
  ///
  /// In en, this message translates to:
  /// **'Expires at block'**
  String get expiresAtBlock;

  /// No description provided for @expiry.
  ///
  /// In en, this message translates to:
  /// **'Expiry'**
  String get expiry;

  /// No description provided for @noExpiry.
  ///
  /// In en, this message translates to:
  /// **'No expiry'**
  String get noExpiry;

  /// No description provided for @ironwood.
  ///
  /// In en, this message translates to:
  /// **'Ironwood'**
  String get ironwood;

  /// No description provided for @transparent.
  ///
  /// In en, this message translates to:
  /// **'Transparent'**
  String get transparent;

  /// No description provided for @sapling.
  ///
  /// In en, this message translates to:
  /// **'Sapling'**
  String get sapling;

  /// No description provided for @orchard.
  ///
  /// In en, this message translates to:
  /// **'Orchard'**
  String get orchard;

  /// No description provided for @signingWith.
  ///
  /// In en, this message translates to:
  /// **'Signing with'**
  String get signingWith;

  /// No description provided for @shield.
  ///
  /// In en, this message translates to:
  /// **'Shield'**
  String get shield;

  /// No description provided for @send.
  ///
  /// In en, this message translates to:
  /// **'Send'**
  String get send;

  /// No description provided for @shieldingTransaction.
  ///
  /// In en, this message translates to:
  /// **'Shielding transaction'**
  String get shieldingTransaction;

  /// No description provided for @shieldedOutput.
  ///
  /// In en, this message translates to:
  /// **'Shielded output'**
  String get shieldedOutput;

  /// No description provided for @move.
  ///
  /// In en, this message translates to:
  /// **'Move'**
  String get move;

  /// No description provided for @staysInWallet.
  ///
  /// In en, this message translates to:
  /// **'Stays in your wallet'**
  String get staysInWallet;

  /// No description provided for @movedWithinWallet.
  ///
  /// In en, this message translates to:
  /// **'Moved within your wallet'**
  String get movedWithinWallet;

  /// No description provided for @shieldedRecipient.
  ///
  /// In en, this message translates to:
  /// **'Shielded recipient'**
  String get shieldedRecipient;

  /// No description provided for @transparentAmountsDetail.
  ///
  /// In en, this message translates to:
  /// **'Transparent addresses and their amounts are public on the blockchain.'**
  String get transparentAmountsDetail;

  /// No description provided for @shieldedRecipientPublicSourceDetail.
  ///
  /// In en, this message translates to:
  /// **'The recipient is shielded. The source address and amount are public.'**
  String get shieldedRecipientPublicSourceDetail;

  /// No description provided for @shieldedRecipientPublicOwnOutputDetail.
  ///
  /// In en, this message translates to:
  /// **'The recipient is shielded. The source and your own output addresses and amounts are public.'**
  String get shieldedRecipientPublicOwnOutputDetail;

  /// No description provided for @recipient.
  ///
  /// In en, this message translates to:
  /// **'Recipient'**
  String get recipient;

  /// No description provided for @texAddress.
  ///
  /// In en, this message translates to:
  /// **'TEX address'**
  String get texAddress;

  /// No description provided for @sameRecipient.
  ///
  /// In en, this message translates to:
  /// **'Same recipient in transparent format'**
  String get sameRecipient;

  /// No description provided for @texPaymentNote.
  ///
  /// In en, this message translates to:
  /// **'Funds pass through a temporary address in this vault on the way. Your recipient and amount are public.'**
  String get texPaymentNote;

  /// No description provided for @temporaryAddress.
  ///
  /// In en, this message translates to:
  /// **'Temporary address'**
  String get temporaryAddress;

  /// No description provided for @paymentRoute.
  ///
  /// In en, this message translates to:
  /// **'Payment route'**
  String get paymentRoute;

  /// No description provided for @combinedFee.
  ///
  /// In en, this message translates to:
  /// **'Combined fee'**
  String get combinedFee;

  /// No description provided for @texFundingFee.
  ///
  /// In en, this message translates to:
  /// **'Transfer fee'**
  String get texFundingFee;

  /// No description provided for @texPaymentFee.
  ///
  /// In en, this message translates to:
  /// **'Payment fee'**
  String get texPaymentFee;

  /// No description provided for @shieldedPayment.
  ///
  /// In en, this message translates to:
  /// **'Shielded payment'**
  String get shieldedPayment;

  /// No description provided for @toRecipient.
  ///
  /// In en, this message translates to:
  /// **'To recipient'**
  String get toRecipient;

  /// No description provided for @networkFee.
  ///
  /// In en, this message translates to:
  /// **'Network fee'**
  String get networkFee;

  /// No description provided for @feeAboveStandardWarning.
  ///
  /// In en, this message translates to:
  /// **'Higher than the usual network fee'**
  String get feeAboveStandardWarning;

  /// No description provided for @changeIndexUnusualWarning.
  ///
  /// In en, this message translates to:
  /// **'Change returns to an address a wallet restore may not find.'**
  String get changeIndexUnusualWarning;

  /// No description provided for @backToYou.
  ///
  /// In en, this message translates to:
  /// **'Back to you'**
  String get backToYou;

  /// No description provided for @transactionDetails.
  ///
  /// In en, this message translates to:
  /// **'Transaction details'**
  String get transactionDetails;

  /// No description provided for @transactionDetailsContents.
  ///
  /// In en, this message translates to:
  /// **'Pools, inputs, outputs, expiry'**
  String get transactionDetailsContents;

  /// No description provided for @rawMemoBytes.
  ///
  /// In en, this message translates to:
  /// **'Raw memo bytes'**
  String get rawMemoBytes;

  /// No description provided for @amount.
  ///
  /// In en, this message translates to:
  /// **'Amount'**
  String get amount;

  /// No description provided for @linkedSequence.
  ///
  /// In en, this message translates to:
  /// **'This request is part of a linked transaction sequence.'**
  String get linkedSequence;

  /// No description provided for @toRecipients.
  ///
  /// In en, this message translates to:
  /// **'To recipients'**
  String get toRecipients;

  /// No description provided for @scheduledAtBlock.
  ///
  /// In en, this message translates to:
  /// **'Scheduled at block'**
  String get scheduledAtBlock;

  /// No description provided for @targetBlock.
  ///
  /// In en, this message translates to:
  /// **'Target block'**
  String get targetBlock;

  /// No description provided for @offlineChainLimit.
  ///
  /// In en, this message translates to:
  /// **'This offline signer cannot check the current chain height or whether inputs remain unspent.'**
  String get offlineChainLimit;

  /// No description provided for @requestDigest.
  ///
  /// In en, this message translates to:
  /// **'Request digest'**
  String get requestDigest;

  /// No description provided for @effectHash.
  ///
  /// In en, this message translates to:
  /// **'Effect hash'**
  String get effectHash;

  /// No description provided for @delegateAction.
  ///
  /// In en, this message translates to:
  /// **'Delegate'**
  String get delegateAction;

  /// No description provided for @votingAuthority.
  ///
  /// In en, this message translates to:
  /// **'Voting authority'**
  String get votingAuthority;

  /// No description provided for @noFundsSent.
  ///
  /// In en, this message translates to:
  /// **'No funds are sent'**
  String get noFundsSent;

  /// No description provided for @round.
  ///
  /// In en, this message translates to:
  /// **'Round'**
  String get round;

  /// No description provided for @delegationDetails.
  ///
  /// In en, this message translates to:
  /// **'Delegation details'**
  String get delegationDetails;

  /// No description provided for @amountBeforeRounding.
  ///
  /// In en, this message translates to:
  /// **'Amount before rounding'**
  String get amountBeforeRounding;

  /// No description provided for @snapshotHeight.
  ///
  /// In en, this message translates to:
  /// **'Snapshot height'**
  String get snapshotHeight;

  /// No description provided for @snapshotFromWallet.
  ///
  /// In en, this message translates to:
  /// **'Round name and snapshot are from Vizor Wallet.'**
  String get snapshotFromWallet;

  /// No description provided for @scheduleDetail.
  ///
  /// In en, this message translates to:
  /// **'The schedule is separate from the time available to review. Returning the response does not broadcast or complete the operation.'**
  String get scheduleDetail;

  /// No description provided for @oneTimeAddress.
  ///
  /// In en, this message translates to:
  /// **'One-time address'**
  String get oneTimeAddress;

  /// No description provided for @transparentAddress.
  ///
  /// In en, this message translates to:
  /// **'Transparent address'**
  String get transparentAddress;

  /// No description provided for @funding.
  ///
  /// In en, this message translates to:
  /// **'Funding'**
  String get funding;

  /// No description provided for @inputs.
  ///
  /// In en, this message translates to:
  /// **'Inputs'**
  String get inputs;

  /// No description provided for @outputs.
  ///
  /// In en, this message translates to:
  /// **'Outputs'**
  String get outputs;

  /// No description provided for @net.
  ///
  /// In en, this message translates to:
  /// **'Net'**
  String get net;

  /// No description provided for @keep.
  ///
  /// In en, this message translates to:
  /// **'Keep'**
  String get keep;

  /// No description provided for @checkingRequest.
  ///
  /// In en, this message translates to:
  /// **'Checking request'**
  String get checkingRequest;

  /// No description provided for @allowCameraAccess.
  ///
  /// In en, this message translates to:
  /// **'Allow camera access to scan.'**
  String get allowCameraAccess;

  /// No description provided for @pointCameraAtRequest.
  ///
  /// In en, this message translates to:
  /// **'Point your camera at the request'**
  String get pointCameraAtRequest;

  /// No description provided for @receivingRequestLabel.
  ///
  /// In en, this message translates to:
  /// **'Receiving request'**
  String get receivingRequestLabel;

  /// No description provided for @openVaultSettings.
  ///
  /// In en, this message translates to:
  /// **'Open Vault settings'**
  String get openVaultSettings;

  /// No description provided for @openSettings.
  ///
  /// In en, this message translates to:
  /// **'Open Settings'**
  String get openSettings;

  /// No description provided for @scanNewRequest.
  ///
  /// In en, this message translates to:
  /// **'Scan new request'**
  String get scanNewRequest;

  /// No description provided for @tryAgain.
  ///
  /// In en, this message translates to:
  /// **'Try again'**
  String get tryAgain;

  /// No description provided for @closeRequest.
  ///
  /// In en, this message translates to:
  /// **'Close request'**
  String get closeRequest;

  /// No description provided for @requestHidden.
  ///
  /// In en, this message translates to:
  /// **'Request hidden'**
  String get requestHidden;

  /// No description provided for @closingTakingLonger.
  ///
  /// In en, this message translates to:
  /// **'Closing is taking longer than expected. If this screen does not change, close and reopen the app.'**
  String get closingTakingLonger;

  /// No description provided for @thisAccount.
  ///
  /// In en, this message translates to:
  /// **'This account'**
  String get thisAccount;

  /// No description provided for @delegateVotingPower.
  ///
  /// In en, this message translates to:
  /// **'Delegate voting power'**
  String get delegateVotingPower;

  /// No description provided for @reviewShielding.
  ///
  /// In en, this message translates to:
  /// **'Review shielding'**
  String get reviewShielding;

  /// No description provided for @reviewTransactions.
  ///
  /// In en, this message translates to:
  /// **'Review transactions'**
  String get reviewTransactions;

  /// No description provided for @reviewTransfer.
  ///
  /// In en, this message translates to:
  /// **'Review transfer'**
  String get reviewTransfer;

  /// No description provided for @reviewInternalMove.
  ///
  /// In en, this message translates to:
  /// **'Review internal move'**
  String get reviewInternalMove;

  /// No description provided for @reviewPayment.
  ///
  /// In en, this message translates to:
  /// **'Review payment'**
  String get reviewPayment;

  /// No description provided for @reviewMigration.
  ///
  /// In en, this message translates to:
  /// **'Review migration'**
  String get reviewMigration;

  /// No description provided for @signedResponseQr.
  ///
  /// In en, this message translates to:
  /// **'Signed response QR'**
  String get signedResponseQr;

  /// No description provided for @signed.
  ///
  /// In en, this message translates to:
  /// **'Signed'**
  String get signed;

  /// No description provided for @signingRequest.
  ///
  /// In en, this message translates to:
  /// **'Signing request'**
  String get signingRequest;

  /// No description provided for @votingPower.
  ///
  /// In en, this message translates to:
  /// **'Voting power'**
  String get votingPower;

  /// No description provided for @toLabel.
  ///
  /// In en, this message translates to:
  /// **'To'**
  String get toLabel;

  /// No description provided for @done.
  ///
  /// In en, this message translates to:
  /// **'Done'**
  String get done;

  /// No description provided for @cancelScan.
  ///
  /// In en, this message translates to:
  /// **'Cancel scan'**
  String get cancelScan;

  /// No description provided for @requestScanGuidance.
  ///
  /// In en, this message translates to:
  /// **'Show the request QR in Vizor Wallet, then scan it here.'**
  String get requestScanGuidance;

  /// No description provided for @retryUnreadableRequest.
  ///
  /// In en, this message translates to:
  /// **'Scan the request again. If it still cannot be read, create a new request in Vizor Wallet.'**
  String get retryUnreadableRequest;

  /// No description provided for @requestMalformed.
  ///
  /// In en, this message translates to:
  /// **'Request couldn\'t be read'**
  String get requestMalformed;

  /// No description provided for @requestAccountMismatch.
  ///
  /// In en, this message translates to:
  /// **'Request doesn\'t match this vault'**
  String get requestAccountMismatch;

  /// No description provided for @requestSigningFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t sign this request'**
  String get requestSigningFailed;

  /// No description provided for @checkRequestAccount.
  ///
  /// In en, this message translates to:
  /// **'Check that Vizor Wallet is connected to this account, then create the request again.'**
  String get checkRequestAccount;

  /// No description provided for @prepareNewRequest.
  ///
  /// In en, this message translates to:
  /// **'Return to Vizor Wallet to prepare a new request.'**
  String get prepareNewRequest;

  /// No description provided for @checkWalletBeforeSigning.
  ///
  /// In en, this message translates to:
  /// **'Check Vizor Wallet before signing again.'**
  String get checkWalletBeforeSigning;

  /// No description provided for @paymentCannotBeSigned.
  ///
  /// In en, this message translates to:
  /// **'This payment can\'t be signed here'**
  String get paymentCannotBeSigned;

  /// No description provided for @scanARequest.
  ///
  /// In en, this message translates to:
  /// **'Scan a request'**
  String get scanARequest;

  /// No description provided for @signedResponseUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Signed response unavailable'**
  String get signedResponseUnavailable;

  /// No description provided for @reviewExpired.
  ///
  /// In en, this message translates to:
  /// **'Review expired'**
  String get reviewExpired;

  /// No description provided for @reviewExpiredDetail.
  ///
  /// In en, this message translates to:
  /// **'Scan the request again to start a new review.'**
  String get reviewExpiredDetail;

  /// No description provided for @wrongNetwork.
  ///
  /// In en, this message translates to:
  /// **'Wrong network'**
  String get wrongNetwork;

  /// No description provided for @cameraAccessNeeded.
  ///
  /// In en, this message translates to:
  /// **'Camera access needed'**
  String get cameraAccessNeeded;

  /// No description provided for @allowCameraToScan.
  ///
  /// In en, this message translates to:
  /// **'Allow the camera to scan'**
  String get allowCameraToScan;

  /// No description provided for @cameraSettingsGuidance.
  ///
  /// In en, this message translates to:
  /// **'Vault only reads QR codes from Vizor Wallet. Turn on Camera for Vizor Vault in Settings.'**
  String get cameraSettingsGuidance;

  /// No description provided for @backToHomeAfterScan.
  ///
  /// In en, this message translates to:
  /// **'Back to home'**
  String get backToHomeAfterScan;

  /// No description provided for @restartVault.
  ///
  /// In en, this message translates to:
  /// **'Restart Vizor Vault'**
  String get restartVault;

  /// No description provided for @walletAccessUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Wallet access unavailable'**
  String get walletAccessUnavailable;

  /// No description provided for @requestExceedsLimits.
  ///
  /// In en, this message translates to:
  /// **'Request exceeds supported limits'**
  String get requestExceedsLimits;

  /// No description provided for @expiryTooEarly.
  ///
  /// In en, this message translates to:
  /// **'Expiry height is too early'**
  String get expiryTooEarly;

  /// No description provided for @expiryOutOfRange.
  ///
  /// In en, this message translates to:
  /// **'Expiry height is out of range'**
  String get expiryOutOfRange;

  /// No description provided for @requestVerificationFailed.
  ///
  /// In en, this message translates to:
  /// **'Couldn\'t verify this request'**
  String get requestVerificationFailed;

  /// No description provided for @requestNotApproved.
  ///
  /// In en, this message translates to:
  /// **'Request not approved'**
  String get requestNotApproved;

  /// No description provided for @signingNotApproved.
  ///
  /// In en, this message translates to:
  /// **'Signing not approved'**
  String get signingNotApproved;

  /// No description provided for @signingStopped.
  ///
  /// In en, this message translates to:
  /// **'Signing stopped'**
  String get signingStopped;

  /// No description provided for @requestCancelled.
  ///
  /// In en, this message translates to:
  /// **'Request cancelled'**
  String get requestCancelled;

  /// No description provided for @requestClosed.
  ///
  /// In en, this message translates to:
  /// **'Request closed'**
  String get requestClosed;

  /// No description provided for @requestUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Request unavailable'**
  String get requestUnavailable;

  /// No description provided for @nothingWasSigned.
  ///
  /// In en, this message translates to:
  /// **'Nothing was signed.'**
  String get nothingWasSigned;

  /// No description provided for @thisRequestWasNotSigned.
  ///
  /// In en, this message translates to:
  /// **'This request wasn\'t signed.'**
  String get thisRequestWasNotSigned;

  /// No description provided for @otherWalletRefusal.
  ///
  /// In en, this message translates to:
  /// **'This vault can\'t sign this request.'**
  String get otherWalletRefusal;

  /// No description provided for @otherWalletRefusalDetail.
  ///
  /// In en, this message translates to:
  /// **'Check the account in Vizor Wallet.'**
  String get otherWalletRefusalDetail;

  /// No description provided for @lockVault.
  ///
  /// In en, this message translates to:
  /// **'Lock Vizor Vault'**
  String get lockVault;

  /// No description provided for @refusalOpenSettings.
  ///
  /// In en, this message translates to:
  /// **'Open settings'**
  String get refusalOpenSettings;

  /// No description provided for @howToUpdate.
  ///
  /// In en, this message translates to:
  /// **'How to update'**
  String get howToUpdate;

  /// No description provided for @updateRequestRefusal.
  ///
  /// In en, this message translates to:
  /// **'Check for a Vizor Vault update'**
  String get updateRequestRefusal;

  /// No description provided for @oneTimeOffRefusal.
  ///
  /// In en, this message translates to:
  /// **'One-time addresses are off'**
  String get oneTimeOffRefusal;

  /// No description provided for @oneTimeOffRefusalDetail.
  ///
  /// In en, this message translates to:
  /// **'Turn them on in Settings › Experimental, then scan again.'**
  String get oneTimeOffRefusalDetail;

  /// No description provided for @unreadableQrRefusal.
  ///
  /// In en, this message translates to:
  /// **'Vault can’t read this QR'**
  String get unreadableQrRefusal;

  /// No description provided for @unreadableQrRefusalDetail.
  ///
  /// In en, this message translates to:
  /// **'Part of the code was damaged or missed. On Vizor Wallet, show the request again, then scan it from the start.'**
  String get unreadableQrRefusalDetail;

  /// No description provided for @unreviewableMemoRefusal.
  ///
  /// In en, this message translates to:
  /// **'Vault can’t review a hidden memo'**
  String get unreviewableMemoRefusal;

  /// No description provided for @unreviewableMemoRefusalDetail.
  ///
  /// In en, this message translates to:
  /// **'Vault won’t sign a request with a hidden memo. Return to Vizor Wallet to prepare a new request.'**
  String get unreviewableMemoRefusalDetail;

  /// No description provided for @requestSizeRefusal.
  ///
  /// In en, this message translates to:
  /// **'This request is too large to sign at once'**
  String get requestSizeRefusal;

  /// No description provided for @requestSizeRefusalDetail.
  ///
  /// In en, this message translates to:
  /// **'In Vizor Wallet, send a smaller amount or split it into separate requests.'**
  String get requestSizeRefusalDetail;

  /// No description provided for @externalSaplingRecipientRefusal.
  ///
  /// In en, this message translates to:
  /// **'Vault can\'t send Sapling funds to a Sapling address'**
  String get externalSaplingRecipientRefusal;

  /// No description provided for @externalSaplingRecipientRefusalDetail.
  ///
  /// In en, this message translates to:
  /// **'Sapling funds can go to an Ironwood or transparent address, or stay in this vault.'**
  String get externalSaplingRecipientRefusalDetail;

  /// No description provided for @orchardInflowRefusal.
  ///
  /// In en, this message translates to:
  /// **'This request would add funds to Orchard'**
  String get orchardInflowRefusal;

  /// No description provided for @orchardInflowRefusalDetail.
  ///
  /// In en, this message translates to:
  /// **'Since the network upgrade, funds can\'t move into Orchard. Start a new request on Vizor Wallet.'**
  String get orchardInflowRefusalDetail;

  /// No description provided for @saplingNewFundsRefusal.
  ///
  /// In en, this message translates to:
  /// **'Vault doesn\'t add new Sapling funds'**
  String get saplingNewFundsRefusal;

  /// No description provided for @saplingNewFundsRefusalDetail.
  ///
  /// In en, this message translates to:
  /// **'This request would put funds into the older Sapling pool. Start a new request on Vizor Wallet.'**
  String get saplingNewFundsRefusalDetail;

  /// No description provided for @upgradeExpiryRefusal.
  ///
  /// In en, this message translates to:
  /// **'This request expires too early'**
  String get upgradeExpiryRefusal;

  /// No description provided for @unsupportedRequestRefusal.
  ///
  /// In en, this message translates to:
  /// **'This request isn\'t supported'**
  String get unsupportedRequestRefusal;

  /// No description provided for @roundContinuationRefusal.
  ///
  /// In en, this message translates to:
  /// **'Signing can\'t continue here'**
  String get roundContinuationRefusal;

  /// No description provided for @expiryOutOfRangeRefusal.
  ///
  /// In en, this message translates to:
  /// **'This request has no valid expiry height'**
  String get expiryOutOfRangeRefusal;

  /// No description provided for @expiryOutOfRangeRefusalDetail.
  ///
  /// In en, this message translates to:
  /// **'Its expiry height is missing or higher than the network accepts. Start a new request on Vizor Wallet.'**
  String get expiryOutOfRangeRefusalDetail;

  /// No description provided for @scanAgain.
  ///
  /// In en, this message translates to:
  /// **'Scan again'**
  String get scanAgain;

  /// No description provided for @verifyingRequestAnnouncement.
  ///
  /// In en, this message translates to:
  /// **'Verifying the request before review.'**
  String get verifyingRequestAnnouncement;

  /// No description provided for @reviewReadyAnnouncement.
  ///
  /// In en, this message translates to:
  /// **'Request ready for review. Check the request details before signing.'**
  String get reviewReadyAnnouncement;

  /// No description provided for @signedResponseAnnouncement.
  ///
  /// In en, this message translates to:
  /// **'Signed response ready. Scan it with Vizor Wallet.'**
  String get signedResponseAnnouncement;

  /// No description provided for @fee.
  ///
  /// In en, this message translates to:
  /// **'Fee'**
  String get fee;

  /// No description provided for @change.
  ///
  /// In en, this message translates to:
  /// **'Change'**
  String get change;

  /// No description provided for @zeroValueShieldedOutput.
  ///
  /// In en, this message translates to:
  /// **'Zero-value shielded output'**
  String get zeroValueShieldedOutput;

  /// No description provided for @opaqueZeroOutputDetail.
  ///
  /// In en, this message translates to:
  /// **'This phone could not read its address and memo.'**
  String get opaqueZeroOutputDetail;

  /// No description provided for @memo.
  ///
  /// In en, this message translates to:
  /// **'Memo'**
  String get memo;

  /// No description provided for @requestClosedNextStep.
  ///
  /// In en, this message translates to:
  /// **'Start a new scan when you are ready.'**
  String get requestClosedNextStep;

  /// No description provided for @requestVerificationRetryNextStep.
  ///
  /// In en, this message translates to:
  /// **'Try scanning again.'**
  String get requestVerificationRetryNextStep;

  /// No description provided for @signingStoppedNextStep.
  ///
  /// In en, this message translates to:
  /// **'Scan a new request when you are ready.'**
  String get signingStoppedNextStep;

  /// No description provided for @walletAccessCheckLimit.
  ///
  /// In en, this message translates to:
  /// **'Checking wallet access does not show your secret passphrase or sign a transaction.'**
  String get walletAccessCheckLimit;

  /// No description provided for @biometricsArentAvailableOnThisPhone.
  ///
  /// In en, this message translates to:
  /// **'Biometrics aren\'t available on this phone right now.'**
  String get biometricsArentAvailableOnThisPhone;

  /// No description provided for @imageUnavailableTapToRetry.
  ///
  /// In en, this message translates to:
  /// **'Image unavailable. Tap for options.'**
  String get imageUnavailableTapToRetry;

  /// No description provided for @notice.
  ///
  /// In en, this message translates to:
  /// **'Notice'**
  String get notice;

  /// No description provided for @storageFullTitle.
  ///
  /// In en, this message translates to:
  /// **'Device storage is full'**
  String get storageFullTitle;

  /// No description provided for @storageFullBody.
  ///
  /// In en, this message translates to:
  /// **'Don’t delete or reinstall the app, or clear its data.\n\nFree up space on this device, then reopen Vizor Vault and check what was saved before trying again.'**
  String get storageFullBody;

  /// No description provided for @screenshotBlockedTitle.
  ///
  /// In en, this message translates to:
  /// **'Screenshots are blocked'**
  String get screenshotBlockedTitle;

  /// No description provided for @screenshotBlockedBody.
  ///
  /// In en, this message translates to:
  /// **'Vizor Vault hides this screen from screenshots.'**
  String get screenshotBlockedBody;

  /// No description provided for @reviewRecoverySteps.
  ///
  /// In en, this message translates to:
  /// **'Review recovery steps'**
  String get reviewRecoverySteps;

  /// No description provided for @changePasscode.
  ///
  /// In en, this message translates to:
  /// **'Change PIN or password'**
  String get changePasscode;

  /// No description provided for @walletRemoved.
  ///
  /// In en, this message translates to:
  /// **'Vault removed'**
  String get walletRemoved;

  /// No description provided for @closeVaultAndOpenAgain.
  ///
  /// In en, this message translates to:
  /// **'Close Vizor Vault and open it again.'**
  String get closeVaultAndOpenAgain;

  /// No description provided for @cannotAddWallet.
  ///
  /// In en, this message translates to:
  /// **'Can’t add a vault'**
  String get cannotAddWallet;

  /// No description provided for @walletCapacityReached.
  ///
  /// In en, this message translates to:
  /// **'This phone holds up to 5 vaults. Remove one first.'**
  String get walletCapacityReached;

  /// No description provided for @checkThisWallet.
  ///
  /// In en, this message translates to:
  /// **'Check this vault'**
  String get checkThisWallet;

  /// No description provided for @checkThisWalletBeforeContinuing.
  ///
  /// In en, this message translates to:
  /// **'Check this vault before continuing.'**
  String get checkThisWalletBeforeContinuing;

  /// No description provided for @checkWallet.
  ///
  /// In en, this message translates to:
  /// **'Check wallet'**
  String get checkWallet;

  /// No description provided for @noWalletOnThisPhone.
  ///
  /// In en, this message translates to:
  /// **'No vault on this phone'**
  String get noWalletOnThisPhone;

  /// No description provided for @createAWalletOrRestoreYourRecoveryWordsToStart.
  ///
  /// In en, this message translates to:
  /// **'Create a wallet or restore from your secret passphrase to start signing.'**
  String get createAWalletOrRestoreYourRecoveryWordsToStart;

  /// No description provided for @setUpAWallet.
  ///
  /// In en, this message translates to:
  /// **'Set up a wallet'**
  String get setUpAWallet;

  /// No description provided for @onState.
  ///
  /// In en, this message translates to:
  /// **'On'**
  String get onState;

  /// No description provided for @checkManually.
  ///
  /// In en, this message translates to:
  /// **'Check manually'**
  String get checkManually;

  /// No description provided for @openConnectionSettings.
  ///
  /// In en, this message translates to:
  /// **'Open connection settings'**
  String get openConnectionSettings;

  /// No description provided for @cellular.
  ///
  /// In en, this message translates to:
  /// **'Cellular'**
  String get cellular;

  /// No description provided for @turnOnAirplaneModeBeforeSigning.
  ///
  /// In en, this message translates to:
  /// **'Turn on Airplane Mode before signing.'**
  String turnOnAirplaneModeBeforeSigning(String os);

  /// No description provided for @name.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get name;

  /// No description provided for @loading.
  ///
  /// In en, this message translates to:
  /// **'Loading…'**
  String get loading;

  /// No description provided for @couldnTLoadTapToRetry.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t load. Tap to retry.'**
  String get couldnTLoadTapToRetry;

  /// No description provided for @protection.
  ///
  /// In en, this message translates to:
  /// **'Protection'**
  String get protection;

  /// No description provided for @checkSettingAgain.
  ///
  /// In en, this message translates to:
  /// **'Check setting again'**
  String get checkSettingAgain;

  /// No description provided for @passphraseAccount.
  ///
  /// In en, this message translates to:
  /// **'Passphrase account'**
  String get passphraseAccount;

  /// No description provided for @closePassphraseWallet.
  ///
  /// In en, this message translates to:
  /// **'Unlock passphrase account'**
  String get closePassphraseWallet;

  /// No description provided for @discardWhatYouEntered.
  ///
  /// In en, this message translates to:
  /// **'Discard what you entered?'**
  String get discardWhatYouEntered;

  /// No description provided for @discardThisSetup.
  ///
  /// In en, this message translates to:
  /// **'Discard this setup?'**
  String get discardThisSetup;

  /// No description provided for @keepGoing.
  ///
  /// In en, this message translates to:
  /// **'Keep going'**
  String get keepGoing;

  /// No description provided for @youllNeedToEnterYourWords.
  ///
  /// In en, this message translates to:
  /// **'You\'ll need to enter your words again. Your written backup is still good.'**
  String get youllNeedToEnterYourWords;

  /// No description provided for @the24WordsYouWereShown.
  ///
  /// In en, this message translates to:
  /// **'The 24 words you were shown won\'t open a vault. You\'ll get new ones next time.'**
  String get the24WordsYouWereShown;

  /// No description provided for @discard.
  ///
  /// In en, this message translates to:
  /// **'Discard'**
  String get discard;

  /// No description provided for @discardSetup.
  ///
  /// In en, this message translates to:
  /// **'Discard setup'**
  String get discardSetup;

  /// No description provided for @supportCode.
  ///
  /// In en, this message translates to:
  /// **'Support code'**
  String get supportCode;

  /// No description provided for @appVersion.
  ///
  /// In en, this message translates to:
  /// **'App version'**
  String get appVersion;

  /// No description provided for @releaseToConfirm.
  ///
  /// In en, this message translates to:
  /// **'Release to confirm'**
  String get releaseToConfirm;

  /// No description provided for @prepare.
  ///
  /// In en, this message translates to:
  /// **'Prepare'**
  String get prepare;

  /// No description provided for @lock.
  ///
  /// In en, this message translates to:
  /// **'Lock'**
  String get lock;

  /// No description provided for @backUp.
  ///
  /// In en, this message translates to:
  /// **'Back up'**
  String get backUp;

  /// No description provided for @previousFrame.
  ///
  /// In en, this message translates to:
  /// **'Previous frame'**
  String get previousFrame;

  /// No description provided for @vizorWallet2ndPhone.
  ///
  /// In en, this message translates to:
  /// **'Vizor Wallet · 2nd phone'**
  String get vizorWallet2ndPhone;

  /// No description provided for @goToImportAccountConnectVizor.
  ///
  /// In en, this message translates to:
  /// **'Go to Import account › Connect Vizor Vault.'**
  String get goToImportAccountConnectVizor;

  /// No description provided for @vizorVaultThisPhone.
  ///
  /// In en, this message translates to:
  /// **'Vizor Vault · This phone'**
  String get vizorVaultThisPhone;

  /// No description provided for @scanTheQr.
  ///
  /// In en, this message translates to:
  /// **'Scan the QR.'**
  String get scanTheQr;

  /// No description provided for @vizorWalletWillSeeThisVaults.
  ///
  /// In en, this message translates to:
  /// **'Vizor Wallet will see this vault\'s balance, activity and messages. It can\'t spend without Vizor Vault.'**
  String get vizorWalletWillSeeThisVaults;

  /// No description provided for @connectVizorWallet.
  ///
  /// In en, this message translates to:
  /// **'Connect Vizor Wallet'**
  String get connectVizorWallet;

  /// No description provided for @preparingAddress.
  ///
  /// In en, this message translates to:
  /// **'Preparing address…'**
  String get preparingAddress;

  /// No description provided for @networkStillDetected.
  ///
  /// In en, this message translates to:
  /// **'Network still detected.'**
  String get networkStillDetected;

  /// No description provided for @thisPhoneIsConnectedToA.
  ///
  /// In en, this message translates to:
  /// **'This phone is connected to a network'**
  String get thisPhoneIsConnectedToA;

  /// No description provided for @noNetworkDetected.
  ///
  /// In en, this message translates to:
  /// **'No network detected.'**
  String get noNetworkDetected;

  /// No description provided for @checkSettingsManually.
  ///
  /// In en, this message translates to:
  /// **'Check settings manually'**
  String get checkSettingsManually;

  /// No description provided for @thisPhoneIsntFullyOffline.
  ///
  /// In en, this message translates to:
  /// **'This phone isn\'t fully offline'**
  String get thisPhoneIsntFullyOffline;

  /// No description provided for @thisPhoneIsStillNotOffline.
  ///
  /// In en, this message translates to:
  /// **'This phone is still not offline.'**
  String get thisPhoneIsStillNotOffline;

  /// No description provided for @vaultCouldntVerifyThisPhonesNetwork.
  ///
  /// In en, this message translates to:
  /// **'Vault couldn’t verify this phone’s network connection.'**
  String get vaultCouldntVerifyThisPhonesNetwork;

  /// No description provided for @controlCenter.
  ///
  /// In en, this message translates to:
  /// **'Control Center'**
  String get controlCenter;

  /// No description provided for @turnOnAirplaneMode.
  ///
  /// In en, this message translates to:
  /// **'Turn on Airplane Mode.'**
  String get turnOnAirplaneMode;

  /// No description provided for @turnOffWiFiAndBluetooth.
  ///
  /// In en, this message translates to:
  /// **'Turn off Wi-Fi and Bluetooth.'**
  String get turnOffWiFiAndBluetooth;

  /// No description provided for @locationServicesIsOff.
  ///
  /// In en, this message translates to:
  /// **'Location Services is off.'**
  String get locationServicesIsOff;

  /// No description provided for @locationServicesIsOnForExtra.
  ///
  /// In en, this message translates to:
  /// **'Location Services is on. For extra privacy, turn it off in Settings › Privacy & Security.'**
  String get locationServicesIsOnForExtra;

  /// No description provided for @forExtraPrivacyTurnOffLocation.
  ///
  /// In en, this message translates to:
  /// **'For extra privacy, turn off Location Services in Settings › Privacy & Security.'**
  String get forExtraPrivacyTurnOffLocation;

  /// No description provided for @setAPhonePasscode.
  ///
  /// In en, this message translates to:
  /// **'Set a phone passcode'**
  String setAPhonePasscode(String os);

  /// No description provided for @phonePasscode.
  ///
  /// In en, this message translates to:
  /// **'Phone passcode'**
  String phonePasscode(String os);

  /// No description provided for @checkNetworkConnection.
  ///
  /// In en, this message translates to:
  /// **'Check network connection'**
  String get checkNetworkConnection;

  /// No description provided for @updateTheSystem.
  ///
  /// In en, this message translates to:
  /// **'Update the system'**
  String get updateTheSystem;

  /// No description provided for @havePenAndPaper.
  ///
  /// In en, this message translates to:
  /// **'Have pen and paper'**
  String get havePenAndPaper;

  /// No description provided for @vizorVaultChecks.
  ///
  /// In en, this message translates to:
  /// **'Vizor Vault checks'**
  String get vizorVaultChecks;

  /// No description provided for @youConfirm.
  ///
  /// In en, this message translates to:
  /// **'You confirm'**
  String get youConfirm;

  /// No description provided for @detected.
  ///
  /// In en, this message translates to:
  /// **'Detected'**
  String get detected;

  /// No description provided for @notDetected.
  ///
  /// In en, this message translates to:
  /// **'Not detected'**
  String get notDetected;

  /// No description provided for @slideUpToUnlockVizorVault.
  ///
  /// In en, this message translates to:
  /// **'Slide up\nto unlock Vizor Vault'**
  String get slideUpToUnlockVizorVault;

  /// No description provided for @slideUpToUnlockUnbroken.
  ///
  /// In en, this message translates to:
  /// **'Slide up\nto unlock Vizor Vault'**
  String get slideUpToUnlockUnbroken;

  /// No description provided for @unlockVizorVault.
  ///
  /// In en, this message translates to:
  /// **'Unlock Vizor Vault'**
  String get unlockVizorVault;

  /// No description provided for @theLockCouldNotBeDrawn.
  ///
  /// In en, this message translates to:
  /// **'The lock could not be drawn.'**
  String get theLockCouldNotBeDrawn;

  /// No description provided for @preparingScanner.
  ///
  /// In en, this message translates to:
  /// **'Preparing scanner…'**
  String get preparingScanner;

  /// No description provided for @selectWord.
  ///
  /// In en, this message translates to:
  /// **'Select word'**
  String get selectWord;

  /// No description provided for @findItOnYourPaperAfter.
  ///
  /// In en, this message translates to:
  /// **'Find it on your paper.\nAfter 3 wrong picks, the check restarts.'**
  String get findItOnYourPaperAfter;

  /// No description provided for @yourSecretPassphraseIsShownAgain.
  ///
  /// In en, this message translates to:
  /// **'Your secret passphrase is shown again.'**
  String get yourSecretPassphraseIsShownAgain;

  /// No description provided for @vizorVaultCanNeverShowThese.
  ///
  /// In en, this message translates to:
  /// **'Vizor Vault can never show these words again after setup.'**
  String get vizorVaultCanNeverShowThese;

  /// No description provided for @yourRecoveryWords.
  ///
  /// In en, this message translates to:
  /// **'Your recovery words'**
  String get yourRecoveryWords;

  /// No description provided for @showWords.
  ///
  /// In en, this message translates to:
  /// **'Show words'**
  String get showWords;

  /// No description provided for @iWroteThemDown.
  ///
  /// In en, this message translates to:
  /// **'I wrote them down'**
  String get iWroteThemDown;

  /// No description provided for @accessibilityReadsWordPositionsOnlyNever.
  ///
  /// In en, this message translates to:
  /// **'Accessibility reads word positions only, never the words.'**
  String get accessibilityReadsWordPositionsOnlyNever;

  /// No description provided for @writeAll24WordsOnPaper.
  ///
  /// In en, this message translates to:
  /// **'Write all 24 words on paper, in order.'**
  String get writeAll24WordsOnPaper;

  /// No description provided for @system.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get system;

  /// No description provided for @light.
  ///
  /// In en, this message translates to:
  /// **'Light'**
  String get light;

  /// No description provided for @dark.
  ///
  /// In en, this message translates to:
  /// **'Dark'**
  String get dark;

  /// No description provided for @vaultCreated.
  ///
  /// In en, this message translates to:
  /// **'Vault created'**
  String get vaultCreated;

  /// No description provided for @vaultRestored.
  ///
  /// In en, this message translates to:
  /// **'Vault restored'**
  String get vaultRestored;

  /// No description provided for @signedRequest.
  ///
  /// In en, this message translates to:
  /// **'Signed request'**
  String get signedRequest;

  /// No description provided for @networkDetected.
  ///
  /// In en, this message translates to:
  /// **'Network detected'**
  String get networkDetected;

  /// No description provided for @onlineWarningIgnored.
  ///
  /// In en, this message translates to:
  /// **'Online warning ignored'**
  String get onlineWarningIgnored;

  /// No description provided for @securitySettingsChanged.
  ///
  /// In en, this message translates to:
  /// **'Security settings changed'**
  String get securitySettingsChanged;

  /// No description provided for @recoveryPhraseViewed.
  ///
  /// In en, this message translates to:
  /// **'Recovery phrase viewed'**
  String get recoveryPhraseViewed;

  /// No description provided for @wrongPinOrPasswordEntered.
  ///
  /// In en, this message translates to:
  /// **'Wrong PIN or password entered'**
  String get wrongPinOrPasswordEntered;

  /// No description provided for @immediately.
  ///
  /// In en, this message translates to:
  /// **'Immediately'**
  String get immediately;

  /// No description provided for @after30Seconds.
  ///
  /// In en, this message translates to:
  /// **'After 30 seconds'**
  String get after30Seconds;

  /// No description provided for @after1Minute.
  ///
  /// In en, this message translates to:
  /// **'After 1 minute'**
  String get after1Minute;

  /// No description provided for @autoLock.
  ///
  /// In en, this message translates to:
  /// **'Auto-lock'**
  String get autoLock;

  /// No description provided for @chooseWhenThisVaultLocksAfter.
  ///
  /// In en, this message translates to:
  /// **'Choose when this vault locks after you leave the app.'**
  String get chooseWhenThisVaultLocksAfter;

  /// No description provided for @selected.
  ///
  /// In en, this message translates to:
  /// **'Selected'**
  String get selected;

  /// No description provided for @lockingThisPhoneAlwaysLocksVizor.
  ///
  /// In en, this message translates to:
  /// **'Locking this phone always locks Vizor Vault immediately. Secret input clears as soon as you leave the app.'**
  String get lockingThisPhoneAlwaysLocksVizor;

  /// No description provided for @couldntReadAutoLockCheckThe.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t read Auto-lock. Check the setting again.'**
  String get couldntReadAutoLockCheckThe;

  /// No description provided for @couldntConfirmTheChangeCheckThe.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t confirm the change. Check the setting again.'**
  String get couldntConfirmTheChangeCheckThe;

  /// No description provided for @thisPhoneIsNotOffline.
  ///
  /// In en, this message translates to:
  /// **'This phone is not offline'**
  String get thisPhoneIsNotOffline;

  /// No description provided for @notConnected.
  ///
  /// In en, this message translates to:
  /// **'Not connected'**
  String get notConnected;

  /// No description provided for @connectionSettingsChecked.
  ///
  /// In en, this message translates to:
  /// **'Connection settings checked'**
  String get connectionSettingsChecked;

  /// No description provided for @checkThisPhone.
  ///
  /// In en, this message translates to:
  /// **'Check this phone'**
  String get checkThisPhone;

  /// No description provided for @checkTheItemsBelowOnThis.
  ///
  /// In en, this message translates to:
  /// **'Check the items below on this phone.'**
  String get checkTheItemsBelowOnThis;

  /// No description provided for @securityLog.
  ///
  /// In en, this message translates to:
  /// **'Security log'**
  String get securityLog;

  /// No description provided for @localEventsOnlyNoAmountsOr.
  ///
  /// In en, this message translates to:
  /// **'Local events only. No amounts or addresses stored.'**
  String get localEventsOnlyNoAmountsOr;

  /// No description provided for @loadingEvents.
  ///
  /// In en, this message translates to:
  /// **'Loading events…'**
  String get loadingEvents;

  /// No description provided for @noEventsYet.
  ///
  /// In en, this message translates to:
  /// **'No events yet.'**
  String get noEventsYet;

  /// No description provided for @recentEventsForThisVault.
  ///
  /// In en, this message translates to:
  /// **'Recent events for this vault.'**
  String get recentEventsForThisVault;

  /// No description provided for @today.
  ///
  /// In en, this message translates to:
  /// **'Today'**
  String get today;

  /// No description provided for @yesterday.
  ///
  /// In en, this message translates to:
  /// **'Yesterday'**
  String get yesterday;

  /// No description provided for @checkingSetting.
  ///
  /// In en, this message translates to:
  /// **'Checking setting…'**
  String get checkingSetting;

  /// No description provided for @couldntConfirmUsingVaultForNow.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t confirm. Using Vault for now.'**
  String get couldntConfirmUsingVaultForNow;

  /// No description provided for @couldntTurnOffTheVaultKeyboard.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t turn off the Vault keyboard.'**
  String get couldntTurnOffTheVaultKeyboard;

  /// No description provided for @couldntTurnOnTheVaultKeyboard.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t turn on the Vault keyboard.'**
  String get couldntTurnOnTheVaultKeyboard;

  /// No description provided for @addAnotherVault.
  ///
  /// In en, this message translates to:
  /// **'Add another vault'**
  String get addAnotherVault;

  /// No description provided for @security.
  ///
  /// In en, this message translates to:
  /// **'Security'**
  String get security;

  /// No description provided for @unlockMethod.
  ///
  /// In en, this message translates to:
  /// **'Unlock method'**
  String get unlockMethod;

  /// No description provided for @askBeforeSigning.
  ///
  /// In en, this message translates to:
  /// **'Ask before signing'**
  String get askBeforeSigning;

  /// No description provided for @offlineCheck.
  ///
  /// In en, this message translates to:
  /// **'Offline check'**
  String get offlineCheck;

  /// No description provided for @offline.
  ///
  /// In en, this message translates to:
  /// **'Offline'**
  String get offline;

  /// No description provided for @checkSetting.
  ///
  /// In en, this message translates to:
  /// **'Check setting'**
  String get checkSetting;

  /// No description provided for @display.
  ///
  /// In en, this message translates to:
  /// **'Display'**
  String get display;

  /// No description provided for @theme.
  ///
  /// In en, this message translates to:
  /// **'Theme'**
  String get theme;

  /// No description provided for @experimental.
  ///
  /// In en, this message translates to:
  /// **'Experimental'**
  String get experimental;

  /// No description provided for @theNetworkCouldNotBeChanged.
  ///
  /// In en, this message translates to:
  /// **'The network could not be changed. Try again.'**
  String get theNetworkCouldNotBeChanged;

  /// No description provided for @about.
  ///
  /// In en, this message translates to:
  /// **'About'**
  String get about;

  /// No description provided for @aboutAndUpdateGuide.
  ///
  /// In en, this message translates to:
  /// **'About & update guide'**
  String get aboutAndUpdateGuide;

  /// No description provided for @privacyPolicy.
  ///
  /// In en, this message translates to:
  /// **'Privacy Policy'**
  String get privacyPolicy;

  /// No description provided for @scanWithAnotherDeviceToRead.
  ///
  /// In en, this message translates to:
  /// **'Scan with another device to read the privacy policy.'**
  String get scanWithAnotherDeviceToRead;

  /// No description provided for @privacyPolicyQrCode.
  ///
  /// In en, this message translates to:
  /// **'Privacy policy QR code'**
  String get privacyPolicyQrCode;

  /// No description provided for @notAvailableInThisVault.
  ///
  /// In en, this message translates to:
  /// **'Not available in this vault'**
  String get notAvailableInThisVault;

  /// No description provided for @thisPassphraseAccountWillLockYou.
  ///
  /// In en, this message translates to:
  /// **'This passphrase account will lock. You can unlock it again anytime.'**
  String get thisPassphraseAccountWillLockYou;

  /// No description provided for @returnAction.
  ///
  /// In en, this message translates to:
  /// **'Return'**
  String get returnAction;

  /// No description provided for @appliesToThisAppOnThis.
  ///
  /// In en, this message translates to:
  /// **'Applies to this app on this device.'**
  String get appliesToThisAppOnThis;

  /// No description provided for @onThisDevice.
  ///
  /// In en, this message translates to:
  /// **'On this device'**
  String get onThisDevice;

  /// No description provided for @couldntConfirmShufflingForNow.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t confirm. Shuffling for now.'**
  String get couldntConfirmShufflingForNow;

  /// No description provided for @couldntTurnOffPinShuffle.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t turn off PIN shuffle.'**
  String get couldntTurnOffPinShuffle;

  /// No description provided for @couldntTurnOnPinShuffle.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t turn on PIN shuffle.'**
  String get couldntTurnOnPinShuffle;

  /// No description provided for @shuffleDigitsForEachPinEntry.
  ///
  /// In en, this message translates to:
  /// **'Shuffle digits for each PIN entry in all vaults.'**
  String get shuffleDigitsForEachPinEntry;

  /// No description provided for @thisVault.
  ///
  /// In en, this message translates to:
  /// **'This vault'**
  String get thisVault;

  /// No description provided for @changePassword.
  ///
  /// In en, this message translates to:
  /// **'Change password'**
  String get changePassword;

  /// No description provided for @changePin.
  ///
  /// In en, this message translates to:
  /// **'Change PIN'**
  String get changePin;

  /// No description provided for @extraSecurity.
  ///
  /// In en, this message translates to:
  /// **'Extra security'**
  String get extraSecurity;

  /// No description provided for @anExtraCheckAfterYourPin.
  ///
  /// In en, this message translates to:
  /// **'An extra check after your PIN or password.'**
  String get anExtraCheckAfterYourPin;

  /// No description provided for @vizorVaultAsksForThisEvery.
  ///
  /// In en, this message translates to:
  /// **'Vizor Vault asks for this every time it signs.'**
  String get vizorVaultAsksForThisEvery;

  /// No description provided for @bothChecksEveryTime.
  ///
  /// In en, this message translates to:
  /// **'Both checks, every time.'**
  String get bothChecksEveryTime;

  /// No description provided for @turnOnInUnlockMethod.
  ///
  /// In en, this message translates to:
  /// **'Turn on in Unlock method'**
  String get turnOnInUnlockMethod;

  /// No description provided for @theSameCheckProtectsYourAccount.
  ///
  /// In en, this message translates to:
  /// **'The same check protects your account QR.'**
  String get theSameCheckProtectsYourAccount;

  /// No description provided for @save.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get save;

  /// No description provided for @shufflePinKeypad.
  ///
  /// In en, this message translates to:
  /// **'Shuffle PIN keypad'**
  String get shufflePinKeypad;

  /// No description provided for @forAllVaultsOnThisDevice.
  ///
  /// In en, this message translates to:
  /// **'For all vaults on this device.'**
  String get forAllVaultsOnThisDevice;

  /// No description provided for @digitsMoveBeforeEachPinEntry.
  ///
  /// In en, this message translates to:
  /// **'Digits move before each PIN entry. Applies to all vaults on this device.'**
  String get digitsMoveBeforeEachPinEntry;

  /// No description provided for @couldntLoadThePinKeypadSetting.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t load the PIN keypad setting.'**
  String get couldntLoadThePinKeypadSetting;

  /// No description provided for @couldntSaveThePinKeypadSetting.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t save the PIN keypad setting. Try again.'**
  String get couldntSaveThePinKeypadSetting;

  /// No description provided for @vaultKeyboard.
  ///
  /// In en, this message translates to:
  /// **'Vault keyboard'**
  String get vaultKeyboard;

  /// No description provided for @passwordsPassphrasesAndRecoveryPhrases.
  ///
  /// In en, this message translates to:
  /// **'Passwords, passphrases, and recovery phrases'**
  String get passwordsPassphrasesAndRecoveryPhrases;

  /// No description provided for @addMoreVaults.
  ///
  /// In en, this message translates to:
  /// **'Add more vaults'**
  String get addMoreVaults;

  /// No description provided for @connectUpTo5Vaults.
  ///
  /// In en, this message translates to:
  /// **'Connect up to 5 vaults'**
  String get connectUpTo5Vaults;

  /// No description provided for @eachVaultCanConnectToA.
  ///
  /// In en, this message translates to:
  /// **'Each vault can connect to a Vizor Wallet of its own.'**
  String get eachVaultCanConnectToA;

  /// No description provided for @aUniquePinOrPassword.
  ///
  /// In en, this message translates to:
  /// **'A unique PIN or password'**
  String get aUniquePinOrPassword;

  /// No description provided for @enterAVaultsPinOrPassword.
  ///
  /// In en, this message translates to:
  /// **'Enter a vault’s PIN or password to open that vault.'**
  String get enterAVaultsPinOrPassword;

  /// No description provided for @twoPhonesOneWallet.
  ///
  /// In en, this message translates to:
  /// **'Two phones,\none wallet'**
  String get twoPhonesOneWallet;

  /// No description provided for @onYour2ndPhoneVizorWallet.
  ///
  /// In en, this message translates to:
  /// **'On your 2nd phone, Vizor Wallet sees your balance and sends transactions.'**
  String get onYour2ndPhoneVizorWallet;

  /// No description provided for @onThisPhoneVizorVaultKeeps.
  ///
  /// In en, this message translates to:
  /// **'On this phone, Vizor Vault keeps your secret passphrase and signs. Vizor Wallet can\'t spend without it.'**
  String get onThisPhoneVizorVaultKeeps;

  /// No description provided for @thisPhoneStaysOfflineNothingPasses.
  ///
  /// In en, this message translates to:
  /// **'This phone stays offline. Nothing passes between the two except QR codes.'**
  String get thisPhoneStaysOfflineNothingPasses;

  /// No description provided for @continueEnteringYourSecretPassphrase.
  ///
  /// In en, this message translates to:
  /// **'Continue entering your secret passphrase.'**
  String get continueEnteringYourSecretPassphrase;

  /// No description provided for @chooseAMatchingWordOrKeep.
  ///
  /// In en, this message translates to:
  /// **'Choose a matching word or keep typing.'**
  String get chooseAMatchingWordOrKeep;

  /// No description provided for @word24AcceptedAll24Words.
  ///
  /// In en, this message translates to:
  /// **'Word 24 accepted. All 24 words entered.'**
  String get word24AcceptedAll24Words;

  /// No description provided for @theseWordsDontFormAValid.
  ///
  /// In en, this message translates to:
  /// **'These words don\'t form a valid secret passphrase.'**
  String get theseWordsDontFormAValid;

  /// No description provided for @theseWordsDontWork.
  ///
  /// In en, this message translates to:
  /// **'These words don\'t work'**
  String get theseWordsDontWork;

  /// No description provided for @aWordMayBeWrongOr.
  ///
  /// In en, this message translates to:
  /// **'A word may be wrong or out of order. Enter all 24 again.'**
  String get aWordMayBeWrongOr;

  /// No description provided for @startOver.
  ///
  /// In en, this message translates to:
  /// **'Start over'**
  String get startOver;

  /// No description provided for @enterYourSecretPassphrase.
  ///
  /// In en, this message translates to:
  /// **'Enter your secret passphrase'**
  String get enterYourSecretPassphrase;

  /// No description provided for @enterYour24WordsInOrder.
  ///
  /// In en, this message translates to:
  /// **'Enter your 24 words in order.'**
  String get enterYour24WordsInOrder;

  /// No description provided for @recoveryWordInput.
  ///
  /// In en, this message translates to:
  /// **'Recovery word input'**
  String get recoveryWordInput;

  /// No description provided for @all24WordsEntered.
  ///
  /// In en, this message translates to:
  /// **'All 24 words entered.'**
  String get all24WordsEntered;

  /// No description provided for @viewEnteredWords.
  ///
  /// In en, this message translates to:
  /// **'View entered words'**
  String get viewEnteredWords;

  /// No description provided for @viewEntered.
  ///
  /// In en, this message translates to:
  /// **'View entered'**
  String get viewEntered;

  /// No description provided for @previousWord.
  ///
  /// In en, this message translates to:
  /// **'Previous word'**
  String get previousWord;

  /// No description provided for @checkYourPaper.
  ///
  /// In en, this message translates to:
  /// **'Check your paper'**
  String get checkYourPaper;

  /// No description provided for @threeChoicesWereWrongVizorVault.
  ///
  /// In en, this message translates to:
  /// **'Three choices were wrong. Vizor Vault shows your 24 words again and restarts from word 1.'**
  String get threeChoicesWereWrongVizorVault;

  /// No description provided for @showMyWords.
  ///
  /// In en, this message translates to:
  /// **'Show my words'**
  String get showMyWords;

  /// No description provided for @backupConfirmed.
  ///
  /// In en, this message translates to:
  /// **'Backup confirmed'**
  String get backupConfirmed;

  /// No description provided for @protectYourVaultOnThisDevice.
  ///
  /// In en, this message translates to:
  /// **'Protect your vault on this device to finish setup. Keep your written backup somewhere safe.'**
  String get protectYourVaultOnThisDevice;

  /// No description provided for @howDoYouWantToUnlock.
  ///
  /// In en, this message translates to:
  /// **'How do you want to unlock Vizor Vault?'**
  String get howDoYouWantToUnlock;

  /// No description provided for @sixDigitPin.
  ///
  /// In en, this message translates to:
  /// **'6-digit PIN'**
  String get sixDigitPin;

  /// No description provided for @fastToEnter1PinPer.
  ///
  /// In en, this message translates to:
  /// **'Fast to enter · 1 PIN per vault'**
  String get fastToEnter1PinPer;

  /// No description provided for @password.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get password;

  /// No description provided for @lettersNumbersAndSymbols.
  ///
  /// In en, this message translates to:
  /// **'Letters, numbers and symbols.'**
  String get lettersNumbersAndSymbols;

  /// No description provided for @setUpAStrongFingerprintOr.
  ///
  /// In en, this message translates to:
  /// **'Set up a strong fingerprint or face on this phone first.'**
  String get setUpAStrongFingerprintOr;

  /// No description provided for @biometricsAreTemporarilyLocked.
  ///
  /// In en, this message translates to:
  /// **'Biometrics are temporarily locked.'**
  String get biometricsAreTemporarilyLocked;

  /// No description provided for @couldntLoadThePinKeypadSettingTryAgain.
  ///
  /// In en, this message translates to:
  /// **'Couldn’t load the PIN keypad setting. Try again'**
  String get couldntLoadThePinKeypadSettingTryAgain;

  /// No description provided for @youCanTurnThisOnLater.
  ///
  /// In en, this message translates to:
  /// **'You can turn this on later in Settings › Unlock method.'**
  String get youCanTurnThisOnLater;

  /// No description provided for @prepareThisPhone.
  ///
  /// In en, this message translates to:
  /// **'Prepare this phone'**
  String get prepareThisPhone;

  /// No description provided for @vizorVaultKeepsYourKeysOn.
  ///
  /// In en, this message translates to:
  /// **'Vizor Vault keeps your keys on a phone that stays offline.'**
  String get vizorVaultKeepsYourKeysOn;

  /// No description provided for @screenshotsAreOffInVizorVault.
  ///
  /// In en, this message translates to:
  /// **'Screenshots are off in Vizor Vault.'**
  String get screenshotsAreOffInVizorVault;

  /// No description provided for @checkingThisPhone.
  ///
  /// In en, this message translates to:
  /// **'Checking this phone…'**
  String get checkingThisPhone;

  /// No description provided for @protectionCouldNotBeConfirmed.
  ///
  /// In en, this message translates to:
  /// **'Protection could not be confirmed'**
  String get protectionCouldNotBeConfirmed;

  /// No description provided for @turnOffActiveConnectionsFirst.
  ///
  /// In en, this message translates to:
  /// **'Turn off active connections first'**
  String get turnOffActiveConnectionsFirst;

  /// No description provided for @thisPhoneIsReadyForVizor.
  ///
  /// In en, this message translates to:
  /// **'This phone is ready for Vizor Vault'**
  String get thisPhoneIsReadyForVizor;

  /// No description provided for @setAPasscodeInSettingsBefore.
  ///
  /// In en, this message translates to:
  /// **'Set a passcode in Settings before this phone holds your keys.'**
  String setAPasscodeInSettingsBefore(String os);

  /// No description provided for @swipeDownFromTheTopRight.
  ///
  /// In en, this message translates to:
  /// **'Swipe down from the top-right corner to turn on Airplane mode and turn off Bluetooth. Location Services is in Settings › Privacy & Security.'**
  String get swipeDownFromTheTopRight;

  /// No description provided for @swipeDownFromTheTopOf.
  ///
  /// In en, this message translates to:
  /// **'Swipe down from the top of the screen to turn on Airplane mode and turn off Bluetooth and Location.'**
  String get swipeDownFromTheTopOf;

  /// No description provided for @continueAnyway.
  ///
  /// In en, this message translates to:
  /// **'Continue anyway'**
  String get continueAnyway;

  /// No description provided for @setupNeedsAttention.
  ///
  /// In en, this message translates to:
  /// **'Setup needs attention'**
  String get setupNeedsAttention;

  /// No description provided for @setUpNewVault.
  ///
  /// In en, this message translates to:
  /// **'Set up new vault'**
  String get setUpNewVault;

  /// No description provided for @restoreFromSecretPassphrase.
  ///
  /// In en, this message translates to:
  /// **'Restore from secret passphrase'**
  String get restoreFromSecretPassphrase;

  /// No description provided for @setupIsStillClosingIfThis.
  ///
  /// In en, this message translates to:
  /// **'Setup is still closing. If this stays, close and reopen the app.'**
  String get setupIsStillClosingIfThis;

  /// No description provided for @closeEnteredWords.
  ///
  /// In en, this message translates to:
  /// **'Close entered words'**
  String get closeEnteredWords;

  /// No description provided for @enteredWords.
  ///
  /// In en, this message translates to:
  /// **'Entered words'**
  String get enteredWords;

  /// No description provided for @saveVault.
  ///
  /// In en, this message translates to:
  /// **'Save vault'**
  String get saveVault;

  /// No description provided for @protectingYourVault.
  ///
  /// In en, this message translates to:
  /// **'Protecting your vault'**
  String get protectingYourVault;

  /// No description provided for @saving.
  ///
  /// In en, this message translates to:
  /// **'Saving…'**
  String get saving;

  /// No description provided for @restoring.
  ///
  /// In en, this message translates to:
  /// **'Restoring…'**
  String get restoring;

  /// No description provided for @airplaneModeFact.
  ///
  /// In en, this message translates to:
  /// **'Airplane mode'**
  String airplaneModeFact(String os);

  /// No description provided for @active.
  ///
  /// In en, this message translates to:
  /// **'Active'**
  String get active;

  /// No description provided for @airplaneOff.
  ///
  /// In en, this message translates to:
  /// **'Airplane off'**
  String airplaneOff(String os);

  /// No description provided for @disconnectFromAllNetworks.
  ///
  /// In en, this message translates to:
  /// **'Disconnect from all networks'**
  String get disconnectFromAllNetworks;

  /// No description provided for @networkAndBluetooth.
  ///
  /// In en, this message translates to:
  /// **'Network & Bluetooth'**
  String get networkAndBluetooth;

  /// No description provided for @turnOffLocationServicesAndBluetooth.
  ///
  /// In en, this message translates to:
  /// **'Turn off Location Services & Bluetooth'**
  String get turnOffLocationServicesAndBluetooth;

  /// No description provided for @youConfirmed.
  ///
  /// In en, this message translates to:
  /// **'You confirmed'**
  String get youConfirmed;

  /// No description provided for @turnOnAirplaneModeTask.
  ///
  /// In en, this message translates to:
  /// **'Turn on Airplane mode'**
  String turnOnAirplaneModeTask(String os);

  /// No description provided for @phonePasscodeIsSet.
  ///
  /// In en, this message translates to:
  /// **'Phone passcode is set'**
  String phonePasscodeIsSet(String os);

  /// No description provided for @networkConnectionChecked.
  ///
  /// In en, this message translates to:
  /// **'Network connection checked'**
  String get networkConnectionChecked;

  /// No description provided for @airplaneModeIsOn.
  ///
  /// In en, this message translates to:
  /// **'Airplane mode is on'**
  String airplaneModeIsOn(String os);

  /// No description provided for @wiFiIsOff.
  ///
  /// In en, this message translates to:
  /// **'Wi-Fi is off'**
  String get wiFiIsOff;

  /// No description provided for @bluetoothIsOff.
  ///
  /// In en, this message translates to:
  /// **'Bluetooth is off'**
  String get bluetoothIsOff;

  /// No description provided for @locationServicesOffFact.
  ///
  /// In en, this message translates to:
  /// **'Location Services is off'**
  String get locationServicesOffFact;

  /// No description provided for @systemIsUpToDate.
  ///
  /// In en, this message translates to:
  /// **'System is up to date'**
  String get systemIsUpToDate;

  /// No description provided for @penAndPaperAreReady.
  ///
  /// In en, this message translates to:
  /// **'Pen and paper are ready'**
  String get penAndPaperAreReady;

  /// No description provided for @toThisVault.
  ///
  /// In en, this message translates to:
  /// **'To this vault'**
  String get toThisVault;

  /// No description provided for @toOtherRecipients.
  ///
  /// In en, this message translates to:
  /// **'To other recipients'**
  String get toOtherRecipients;

  /// No description provided for @totalFees.
  ///
  /// In en, this message translates to:
  /// **'Total fees'**
  String get totalFees;

  /// No description provided for @txFee.
  ///
  /// In en, this message translates to:
  /// **'Tx fee'**
  String get txFee;

  /// No description provided for @totalLeaving.
  ///
  /// In en, this message translates to:
  /// **'Total leaving'**
  String get totalLeaving;

  /// No description provided for @sentSeparatelyOneCanSucceedWhile.
  ///
  /// In en, this message translates to:
  /// **'Sent separately. One can succeed while the other fails.'**
  String get sentSeparatelyOneCanSucceedWhile;

  /// No description provided for @backToSummary.
  ///
  /// In en, this message translates to:
  /// **'Back to summary'**
  String get backToSummary;

  /// No description provided for @pools.
  ///
  /// In en, this message translates to:
  /// **'Pools'**
  String get pools;

  /// No description provided for @staysShielded.
  ///
  /// In en, this message translates to:
  /// **'Stays shielded'**
  String get staysShielded;

  /// No description provided for @shielding.
  ///
  /// In en, this message translates to:
  /// **'Shielding'**
  String get shielding;

  /// No description provided for @shieldedValueIncrease.
  ///
  /// In en, this message translates to:
  /// **'Shielded value increase'**
  String get shieldedValueIncrease;

  /// No description provided for @backToReview.
  ///
  /// In en, this message translates to:
  /// **'Back to review'**
  String get backToReview;

  /// No description provided for @toALaterTransaction.
  ///
  /// In en, this message translates to:
  /// **'To a later transaction'**
  String get toALaterTransaction;

  /// No description provided for @stageAndPart.
  ///
  /// In en, this message translates to:
  /// **'Stage and part'**
  String get stageAndPart;

  /// No description provided for @refundAddress.
  ///
  /// In en, this message translates to:
  /// **'Refund address'**
  String get refundAddress;

  /// No description provided for @fromLabel.
  ///
  /// In en, this message translates to:
  /// **'From'**
  String get fromLabel;

  /// No description provided for @spentFromAnEarlierTransaction.
  ///
  /// In en, this message translates to:
  /// **'Spent from an earlier transaction'**
  String get spentFromAnEarlierTransaction;

  /// No description provided for @moves.
  ///
  /// In en, this message translates to:
  /// **'Moves'**
  String get moves;

  /// No description provided for @staysIn.
  ///
  /// In en, this message translates to:
  /// **'Stays in'**
  String get staysIn;

  /// No description provided for @signVote.
  ///
  /// In en, this message translates to:
  /// **'Sign vote'**
  String get signVote;

  /// No description provided for @shieldFunds.
  ///
  /// In en, this message translates to:
  /// **'Shield funds'**
  String get shieldFunds;

  /// No description provided for @moveToIronwood.
  ///
  /// In en, this message translates to:
  /// **'Move to Ironwood'**
  String get moveToIronwood;

  /// No description provided for @moveSaplingFunds.
  ///
  /// In en, this message translates to:
  /// **'Move Sapling funds'**
  String get moveSaplingFunds;

  /// No description provided for @votingKeyFromVizorWallet.
  ///
  /// In en, this message translates to:
  /// **'Voting key from Vizor Wallet'**
  String get votingKeyFromVizorWallet;

  /// No description provided for @vaultFunds.
  ///
  /// In en, this message translates to:
  /// **'Vault funds'**
  String get vaultFunds;

  /// No description provided for @transparentYoursStacked.
  ///
  /// In en, this message translates to:
  /// **'Transparent\n(yours)'**
  String get transparentYoursStacked;

  /// No description provided for @migration.
  ///
  /// In en, this message translates to:
  /// **'Migration'**
  String get migration;

  /// No description provided for @passphrase.
  ///
  /// In en, this message translates to:
  /// **'Passphrase'**
  String get passphrase;

  /// No description provided for @confirmPassphrase.
  ///
  /// In en, this message translates to:
  /// **'Confirm passphrase'**
  String get confirmPassphrase;

  /// No description provided for @thisPassphraseIsTooLongEnter.
  ///
  /// In en, this message translates to:
  /// **'This passphrase is too long. Enter a shorter one.'**
  String get thisPassphraseIsTooLongEnter;

  /// No description provided for @theEntriesDoNotMatchEnter.
  ///
  /// In en, this message translates to:
  /// **'The entries do not match. Enter the passphrase again.'**
  String get theEntriesDoNotMatchEnter;

  /// No description provided for @thisPassphraseCannotBeUsedEnter.
  ///
  /// In en, this message translates to:
  /// **'This passphrase cannot be used. Enter it again.'**
  String get thisPassphraseCannotBeUsedEnter;

  /// No description provided for @notSavedOnThisPhoneSpaces.
  ///
  /// In en, this message translates to:
  /// **'Not saved on this phone. Spaces and letter case matter—a typo opens a different empty account.'**
  String get notSavedOnThisPhoneSpaces;

  /// No description provided for @leavingTheAppOrOpeningSystem.
  ///
  /// In en, this message translates to:
  /// **'Leaving the app or opening system controls locks this account and returns you to your main account. Auto-lock applies, capped at 15 seconds.'**
  String get leavingTheAppOrOpeningSystem;

  /// No description provided for @thePassphraseHasASpaceAt.
  ///
  /// In en, this message translates to:
  /// **'The passphrase has a space at the start or end, or two spaces in a row. Spaces are part of the passphrase.'**
  String get thePassphraseHasASpaceAt;

  /// No description provided for @unlocking.
  ///
  /// In en, this message translates to:
  /// **'Unlocking…'**
  String get unlocking;

  /// No description provided for @unlock.
  ///
  /// In en, this message translates to:
  /// **'Unlock'**
  String get unlock;

  /// No description provided for @enterAVaultsPin.
  ///
  /// In en, this message translates to:
  /// **'Enter a vault\'s PIN'**
  String get enterAVaultsPin;

  /// No description provided for @useAPassword.
  ///
  /// In en, this message translates to:
  /// **'Use a password'**
  String get useAPassword;

  /// No description provided for @thisNameIsTooLongTry.
  ///
  /// In en, this message translates to:
  /// **'This name is too long. Try a shorter name.'**
  String get thisNameIsTooLongTry;

  /// No description provided for @chooseADifferentVaultName.
  ///
  /// In en, this message translates to:
  /// **'Choose a different vault name.'**
  String get chooseADifferentVaultName;

  /// No description provided for @nameOrPictureCouldNotBe.
  ///
  /// In en, this message translates to:
  /// **'Name or picture could not be saved.'**
  String get nameOrPictureCouldNotBe;

  /// No description provided for @nameAndPicture.
  ///
  /// In en, this message translates to:
  /// **'Name and picture'**
  String get nameAndPicture;

  /// No description provided for @vaultName.
  ///
  /// In en, this message translates to:
  /// **'Vault name'**
  String get vaultName;

  /// No description provided for @picture.
  ///
  /// In en, this message translates to:
  /// **'Picture'**
  String get picture;

  /// No description provided for @toSign.
  ///
  /// In en, this message translates to:
  /// **'To sign'**
  String get toSign;

  /// No description provided for @setAPassword.
  ///
  /// In en, this message translates to:
  /// **'Set a password'**
  String get setAPassword;

  /// No description provided for @setAPin.
  ///
  /// In en, this message translates to:
  /// **'Set a PIN'**
  String get setAPin;

  /// No description provided for @confirmPassword.
  ///
  /// In en, this message translates to:
  /// **'Confirm password'**
  String get confirmPassword;

  /// No description provided for @confirmPin.
  ///
  /// In en, this message translates to:
  /// **'Confirm PIN'**
  String get confirmPin;

  /// No description provided for @enter6DigitsForThisVault.
  ///
  /// In en, this message translates to:
  /// **'Enter 6 digits for this vault.'**
  String get enter6DigitsForThisVault;

  /// No description provided for @enterTheSame6DigitsAgain.
  ///
  /// In en, this message translates to:
  /// **'Enter the same 6 digits again.'**
  String get enterTheSame6DigitsAgain;

  /// No description provided for @enterTheSamePasswordAgain.
  ///
  /// In en, this message translates to:
  /// **'Enter the same password again.'**
  String get enterTheSamePasswordAgain;

  /// No description provided for @toChangeThisVaultsUnlockMethod.
  ///
  /// In en, this message translates to:
  /// **'To change this vault\'s unlock method.'**
  String get toChangeThisVaultsUnlockMethod;

  /// No description provided for @toChangeHowThisVaultUnlocks.
  ///
  /// In en, this message translates to:
  /// **'To change how this vault unlocks.'**
  String get toChangeHowThisVaultUnlocks;

  /// No description provided for @enterAVaultsPassword.
  ///
  /// In en, this message translates to:
  /// **'Enter a vault\'s password'**
  String get enterAVaultsPassword;

  /// No description provided for @authenticationWasCancelledTryAgain.
  ///
  /// In en, this message translates to:
  /// **'Authentication was cancelled. Try again.'**
  String get authenticationWasCancelledTryAgain;

  /// No description provided for @faceIdIsUnavailableCheckAccess.
  ///
  /// In en, this message translates to:
  /// **'Face ID is unavailable. Check access for Vizor Vault in Settings, then try again.'**
  String get faceIdIsUnavailableCheckAccess;

  /// No description provided for @touchIdIsUnavailableCheckAccess.
  ///
  /// In en, this message translates to:
  /// **'Touch ID is unavailable. Check access for Vizor Vault in Settings, then try again.'**
  String get touchIdIsUnavailableCheckAccess;

  /// No description provided for @biometricsAreUnavailableCheckAccessFor.
  ///
  /// In en, this message translates to:
  /// **'Biometrics are unavailable. Check access for Vizor Vault in Settings, then try again.'**
  String get biometricsAreUnavailableCheckAccessFor;

  /// No description provided for @biometricsAreLockedForNowUnlock.
  ///
  /// In en, this message translates to:
  /// **'Biometrics are locked for now. Unlock your device with its passcode, then try again.'**
  String biometricsAreLockedForNowUnlock(String os);

  /// No description provided for @thatPasswordDidntOpenAVault.
  ///
  /// In en, this message translates to:
  /// **'That password didn’t open a vault.'**
  String get thatPasswordDidntOpenAVault;

  /// No description provided for @thatPinDidntOpenAVault.
  ///
  /// In en, this message translates to:
  /// **'That PIN didn’t open a vault.'**
  String get thatPinDidntOpenAVault;

  /// No description provided for @passwordsDidntMatchTryAgain.
  ///
  /// In en, this message translates to:
  /// **'Passwords didn’t match. Try again.'**
  String get passwordsDidntMatchTryAgain;

  /// No description provided for @pinsDidntMatchTryAgain.
  ///
  /// In en, this message translates to:
  /// **'PINs didn’t match. Try again.'**
  String get pinsDidntMatchTryAgain;

  /// No description provided for @anotherVaultUsesThisPasswordChoose.
  ///
  /// In en, this message translates to:
  /// **'Another vault uses this password. Choose a different password.'**
  String get anotherVaultUsesThisPasswordChoose;

  /// No description provided for @anotherVaultUsesThisPinChoose.
  ///
  /// In en, this message translates to:
  /// **'Another vault uses this PIN. Choose a different PIN.'**
  String get anotherVaultUsesThisPinChoose;

  /// No description provided for @toSignTheVote.
  ///
  /// In en, this message translates to:
  /// **'To sign the vote'**
  String get toSignTheVote;

  /// No description provided for @toSignThisRequest.
  ///
  /// In en, this message translates to:
  /// **'To sign this request'**
  String get toSignThisRequest;

  /// No description provided for @useA6DigitPin.
  ///
  /// In en, this message translates to:
  /// **'Use a 6-digit PIN'**
  String get useA6DigitPin;

  /// No description provided for @passwordLengthRule.
  ///
  /// In en, this message translates to:
  /// **'8–64 characters'**
  String get passwordLengthRule;

  /// No description provided for @englishLettersNumbersAndSymbols.
  ///
  /// In en, this message translates to:
  /// **'English letters, numbers and symbols'**
  String get englishLettersNumbersAndSymbols;

  /// No description provided for @bothEntriesMatch.
  ///
  /// In en, this message translates to:
  /// **'Both entries match'**
  String get bothEntriesMatch;

  /// No description provided for @enterItAgain.
  ///
  /// In en, this message translates to:
  /// **'Enter it again'**
  String get enterItAgain;

  /// No description provided for @pinKeypadDigitsShuffled.
  ///
  /// In en, this message translates to:
  /// **'PIN keypad, digits shuffled.'**
  String get pinKeypadDigitsShuffled;

  /// No description provided for @keypadShuffleIsUnavailableUsingThe.
  ///
  /// In en, this message translates to:
  /// **'Keypad shuffle is unavailable. Using the standard layout.'**
  String get keypadShuffleIsUnavailableUsingThe;

  /// No description provided for @delete.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get delete;

  /// No description provided for @useSystemKeyboardForThisEntry.
  ///
  /// In en, this message translates to:
  /// **'Use system keyboard for this entry. Clears the current word.'**
  String get useSystemKeyboardForThisEntry;

  /// No description provided for @useSystemKeyboardForThisEntryClearsWhatYou.
  ///
  /// In en, this message translates to:
  /// **'Use system keyboard for this entry. Clears what you typed.'**
  String get useSystemKeyboardForThisEntryClearsWhatYou;

  /// No description provided for @systemKeyboard.
  ///
  /// In en, this message translates to:
  /// **'System keyboard'**
  String get systemKeyboard;

  /// No description provided for @systemKeyboardShort.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get systemKeyboardShort;

  /// No description provided for @hideKeyboard.
  ///
  /// In en, this message translates to:
  /// **'Hide keyboard'**
  String get hideKeyboard;

  /// No description provided for @space.
  ///
  /// In en, this message translates to:
  /// **'Space'**
  String get space;

  /// No description provided for @exclamationMark.
  ///
  /// In en, this message translates to:
  /// **'Exclamation mark'**
  String get exclamationMark;

  /// No description provided for @doubleQuote.
  ///
  /// In en, this message translates to:
  /// **'Double quote'**
  String get doubleQuote;

  /// No description provided for @numberSign.
  ///
  /// In en, this message translates to:
  /// **'Number sign'**
  String get numberSign;

  /// No description provided for @dollarSign.
  ///
  /// In en, this message translates to:
  /// **'Dollar sign'**
  String get dollarSign;

  /// No description provided for @percent.
  ///
  /// In en, this message translates to:
  /// **'Percent'**
  String get percent;

  /// No description provided for @ampersand.
  ///
  /// In en, this message translates to:
  /// **'Ampersand'**
  String get ampersand;

  /// No description provided for @apostrophe.
  ///
  /// In en, this message translates to:
  /// **'Apostrophe'**
  String get apostrophe;

  /// No description provided for @leftParenthesis.
  ///
  /// In en, this message translates to:
  /// **'Left parenthesis'**
  String get leftParenthesis;

  /// No description provided for @rightParenthesis.
  ///
  /// In en, this message translates to:
  /// **'Right parenthesis'**
  String get rightParenthesis;

  /// No description provided for @asterisk.
  ///
  /// In en, this message translates to:
  /// **'Asterisk'**
  String get asterisk;

  /// No description provided for @plus.
  ///
  /// In en, this message translates to:
  /// **'Plus'**
  String get plus;

  /// No description provided for @comma.
  ///
  /// In en, this message translates to:
  /// **'Comma'**
  String get comma;

  /// No description provided for @hyphen.
  ///
  /// In en, this message translates to:
  /// **'Hyphen'**
  String get hyphen;

  /// No description provided for @period.
  ///
  /// In en, this message translates to:
  /// **'Period'**
  String get period;

  /// No description provided for @slash.
  ///
  /// In en, this message translates to:
  /// **'Slash'**
  String get slash;

  /// No description provided for @colon.
  ///
  /// In en, this message translates to:
  /// **'Colon'**
  String get colon;

  /// No description provided for @semicolon.
  ///
  /// In en, this message translates to:
  /// **'Semicolon'**
  String get semicolon;

  /// No description provided for @lessThan.
  ///
  /// In en, this message translates to:
  /// **'Less than'**
  String get lessThan;

  /// No description provided for @equals.
  ///
  /// In en, this message translates to:
  /// **'Equals'**
  String get equals;

  /// No description provided for @greaterThan.
  ///
  /// In en, this message translates to:
  /// **'Greater than'**
  String get greaterThan;

  /// No description provided for @questionMark.
  ///
  /// In en, this message translates to:
  /// **'Question mark'**
  String get questionMark;

  /// No description provided for @atSign.
  ///
  /// In en, this message translates to:
  /// **'At sign'**
  String get atSign;

  /// No description provided for @leftBracket.
  ///
  /// In en, this message translates to:
  /// **'Left bracket'**
  String get leftBracket;

  /// No description provided for @backslash.
  ///
  /// In en, this message translates to:
  /// **'Backslash'**
  String get backslash;

  /// No description provided for @rightBracket.
  ///
  /// In en, this message translates to:
  /// **'Right bracket'**
  String get rightBracket;

  /// No description provided for @caret.
  ///
  /// In en, this message translates to:
  /// **'Caret'**
  String get caret;

  /// No description provided for @underscore.
  ///
  /// In en, this message translates to:
  /// **'Underscore'**
  String get underscore;

  /// No description provided for @backtick.
  ///
  /// In en, this message translates to:
  /// **'Backtick'**
  String get backtick;

  /// No description provided for @leftBrace.
  ///
  /// In en, this message translates to:
  /// **'Left brace'**
  String get leftBrace;

  /// No description provided for @verticalBar.
  ///
  /// In en, this message translates to:
  /// **'Vertical bar'**
  String get verticalBar;

  /// No description provided for @rightBrace.
  ///
  /// In en, this message translates to:
  /// **'Right brace'**
  String get rightBrace;

  /// No description provided for @tilde.
  ///
  /// In en, this message translates to:
  /// **'Tilde'**
  String get tilde;

  /// No description provided for @aZOnlyBip39.
  ///
  /// In en, this message translates to:
  /// **'a–z only · BIP-39'**
  String get aZOnlyBip39;

  /// No description provided for @shift.
  ///
  /// In en, this message translates to:
  /// **'Shift'**
  String get shift;

  /// No description provided for @returnToLetters.
  ///
  /// In en, this message translates to:
  /// **'Return to letters'**
  String get returnToLetters;

  /// No description provided for @letters.
  ///
  /// In en, this message translates to:
  /// **'Letters'**
  String get letters;

  /// No description provided for @numbersAndSymbols.
  ///
  /// In en, this message translates to:
  /// **'Numbers and symbols'**
  String get numbersAndSymbols;

  /// No description provided for @moreSymbols.
  ///
  /// In en, this message translates to:
  /// **'More symbols'**
  String get moreSymbols;

  /// No description provided for @biometricPolicyChanged.
  ///
  /// In en, this message translates to:
  /// **'{name} changed on this phone. You can turn it on again in Settings › Unlock method.'**
  String biometricPolicyChanged(String name);

  /// No description provided for @unsupportedSigningRequest.
  ///
  /// In en, this message translates to:
  /// **'Vizor Vault can’t read this signing request. Return to Vizor Wallet to prepare a new request.'**
  String get unsupportedSigningRequest;

  /// No description provided for @addressTooLongWrongNetwork.
  ///
  /// In en, this message translates to:
  /// **'This address is for {network} and is too long to check. Use a shorter receiving address from Vizor Wallet on this vault’s network.'**
  String addressTooLongWrongNetwork(String network);

  /// No description provided for @profileAvatar.
  ///
  /// In en, this message translates to:
  /// **'Profile {id}'**
  String profileAvatar(String id);

  /// No description provided for @shieldedReceiveWallet.
  ///
  /// In en, this message translates to:
  /// **'{name} · shielded'**
  String shieldedReceiveWallet(String name);

  /// No description provided for @postQuantumReceiveWallet.
  ///
  /// In en, this message translates to:
  /// **'{name} · transparent'**
  String postQuantumReceiveWallet(String name);

  /// No description provided for @approvingAction.
  ///
  /// In en, this message translates to:
  /// **'Approving {action}: {amount}'**
  String approvingAction(String action, String amount);

  /// No description provided for @approvingPayment.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Approving {amount} to the address above} other{Approving {amount} to {count} recipients}}'**
  String approvingPayment(int count, String amount);

  /// No description provided for @approvingTransactions.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, other{Approving {count} transactions}}'**
  String approvingTransactions(int count);

  /// No description provided for @votingPowerVerb.
  ///
  /// In en, this message translates to:
  /// **'voting power'**
  String get votingPowerVerb;

  /// No description provided for @shieldVerb.
  ///
  /// In en, this message translates to:
  /// **'shield'**
  String get shieldVerb;

  /// No description provided for @moveFundsVerb.
  ///
  /// In en, this message translates to:
  /// **'move funds'**
  String get moveFundsVerb;

  /// No description provided for @sendAmountVerb.
  ///
  /// In en, this message translates to:
  /// **'send {amount}'**
  String sendAmountVerb(String amount);

  /// No description provided for @protectAmountVerb.
  ///
  /// In en, this message translates to:
  /// **'protect {amount}'**
  String protectAmountVerb(String amount);

  /// No description provided for @moveAmountVerb.
  ///
  /// In en, this message translates to:
  /// **'move {amount}'**
  String moveAmountVerb(String amount);

  /// No description provided for @delegateAmountVerb.
  ///
  /// In en, this message translates to:
  /// **'delegate {amount}'**
  String delegateAmountVerb(String amount);

  /// No description provided for @slideTo.
  ///
  /// In en, this message translates to:
  /// **'Slide to {action}'**
  String slideTo(String action);

  /// No description provided for @crossPoolDisclosure.
  ///
  /// In en, this message translates to:
  /// **'Amounts moving between pools are public.'**
  String get crossPoolDisclosure;

  /// No description provided for @transparentDisclosure.
  ///
  /// In en, this message translates to:
  /// **'{moves, select, yes{{count, plural, =0{Transparent addresses and amounts, along with amounts moving between pools, are public.} =1{Transparent addresses and amounts for this vault and 1 recipient, along with amounts moving between pools, are public.} other{Transparent addresses and amounts for this vault and {count} recipients, along with amounts moving between pools, are public.}}} other{{count, plural, =0{Transparent addresses and amounts are public.} =1{Transparent addresses and amounts for this vault and 1 recipient are public.} other{Transparent addresses and amounts for this vault and {count} recipients are public.}}}}'**
  String transparentDisclosure(int count, String moves);

  /// No description provided for @recipientDisclosure.
  ///
  /// In en, this message translates to:
  /// **'{moves, select, yes{{count, plural, =1{{scope, select, some{The address and amount for 1 recipient, along with amounts moving between pools, are public.} other{The recipient’s address and amount, along with amounts moving between pools, are public.}}} other{The addresses and amounts for {count} recipients, along with amounts moving between pools, are public.}}} other{{count, plural, =1{{scope, select, some{The address and amount for 1 recipient are public.} other{The recipient’s address and amount are public.}}} other{The addresses and amounts for {count} recipients are public.}}}}'**
  String recipientDisclosure(int count, String scope, String moves);

  /// No description provided for @onlineIgnored.
  ///
  /// In en, this message translates to:
  /// **'Online · Ignored'**
  String get onlineIgnored;

  /// No description provided for @intentTo.
  ///
  /// In en, this message translates to:
  /// **'To · {type}'**
  String intentTo(String type);

  /// No description provided for @intentMemo.
  ///
  /// In en, this message translates to:
  /// **'Memo {index}'**
  String intentMemo(int index);

  /// No description provided for @toRecipientCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, other{To {count} recipients}}'**
  String toRecipientCount(int count);

  /// No description provided for @accountNumber.
  ///
  /// In en, this message translates to:
  /// **'Account {number}'**
  String accountNumber(String number);

  /// No description provided for @addressShieldedOwnershipUnconfirmedBody.
  ///
  /// In en, this message translates to:
  /// **'This phone couldn\'t confirm that this shielded address belongs to {account}. This check doesn\'t verify one-time addresses. If you expected an address from {account}, check the account selected in Vizor Wallet.'**
  String addressShieldedOwnershipUnconfirmedBody(String account);

  /// No description provided for @addressMixedMismatchBody.
  ///
  /// In en, this message translates to:
  /// **'Part of this address isn\'t from {account}. Check the account in Vizor Wallet before using it.'**
  String addressMixedMismatchBody(String account);

  /// No description provided for @shieldedOption.
  ///
  /// In en, this message translates to:
  /// **'Shielded option — {state}'**
  String shieldedOption(String state);

  /// No description provided for @publicOption.
  ///
  /// In en, this message translates to:
  /// **'Public option — {state}'**
  String publicOption(String state);

  /// No description provided for @removeWalletDescription.
  ///
  /// In en, this message translates to:
  /// **'This removes {name} from this phone. Keep its secret passphrase to restore it.'**
  String removeWalletDescription(String name);

  /// No description provided for @qrFrameSemantics.
  ///
  /// In en, this message translates to:
  /// **'{label} frame {index} of {count}. Scan with Vizor Wallet.'**
  String qrFrameSemantics(String label, int index, int count);

  /// No description provided for @qrPart.
  ///
  /// In en, this message translates to:
  /// **'Part {index} of {count}'**
  String qrPart(int index, int count);

  /// No description provided for @batchNoExpiry.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 transaction has no expiry} other{{count} transactions have no expiry}}'**
  String batchNoExpiry(int count);

  /// No description provided for @recipientsCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, other{{count} recipients}}'**
  String recipientsCount(int count);

  /// No description provided for @transactionCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, other{{count} transactions}}'**
  String transactionCount(int count);

  /// No description provided for @fullAddress.
  ///
  /// In en, this message translates to:
  /// **'Full address, {address}'**
  String fullAddress(String address);

  /// No description provided for @addressBelongsTo.
  ///
  /// In en, this message translates to:
  /// **'This address belongs to {account}'**
  String addressBelongsTo(String account);

  /// No description provided for @fromTransaction.
  ///
  /// In en, this message translates to:
  /// **'From transaction {index}'**
  String fromTransaction(int index);

  /// No description provided for @outputOrdinal.
  ///
  /// In en, this message translates to:
  /// **'Output {index}'**
  String outputOrdinal(int index);

  /// No description provided for @inputOrdinal.
  ///
  /// In en, this message translates to:
  /// **'Input {index}'**
  String inputOrdinal(int index);

  /// No description provided for @delegationRecipientSemantics.
  ///
  /// In en, this message translates to:
  /// **'Delegation recipient, {address}'**
  String delegationRecipientSemantics(String address);

  /// No description provided for @stageAndPartValue.
  ///
  /// In en, this message translates to:
  /// **'Stage {stage} · Part {part}'**
  String stageAndPartValue(int stage, int part);

  /// No description provided for @receivingRequest.
  ///
  /// In en, this message translates to:
  /// **'Receiving request · {percent}%'**
  String receivingRequest(int percent);

  /// No description provided for @responseBoundary.
  ///
  /// In en, this message translates to:
  /// **'Response boundary: {value}'**
  String responseBoundary(String value);

  /// No description provided for @signingPhase.
  ///
  /// In en, this message translates to:
  /// **'Signing phase: {value}'**
  String signingPhase(String value);

  /// No description provided for @failureReason.
  ///
  /// In en, this message translates to:
  /// **'Failure reason: {value}'**
  String failureReason(String value);

  /// No description provided for @keychainStatus.
  ///
  /// In en, this message translates to:
  /// **'Keychain OSStatus: {value}'**
  String keychainStatus(int value);

  /// No description provided for @nativeStatus.
  ///
  /// In en, this message translates to:
  /// **'Native status: {value}'**
  String nativeStatus(int value);

  /// No description provided for @keystoreStatus.
  ///
  /// In en, this message translates to:
  /// **'Keystore status: {value}'**
  String keystoreStatus(int value);

  /// No description provided for @wrongNetworkRefusal.
  ///
  /// In en, this message translates to:
  /// **'This request is for Zcash {requestNetwork}. {walletName} is on Zcash {walletNetwork}.'**
  String wrongNetworkRefusal(
    String requestNetwork,
    String walletName,
    String walletNetwork,
  );

  /// No description provided for @wrongNetworkRefusalThisVault.
  ///
  /// In en, this message translates to:
  /// **'This request is for Zcash {requestNetwork}. This vault is on Zcash {walletNetwork}.'**
  String wrongNetworkRefusalThisVault(
    String requestNetwork,
    String walletNetwork,
  );

  /// No description provided for @mainnetWord.
  ///
  /// In en, this message translates to:
  /// **'mainnet'**
  String get mainnetWord;

  /// No description provided for @testnetWord.
  ///
  /// In en, this message translates to:
  /// **'testnet'**
  String get testnetWord;

  /// No description provided for @upgradeExpiryRefusalDetail.
  ///
  /// In en, this message translates to:
  /// **'This request expires before the required Zcash network upgrade starts. Return to Vizor Wallet to prepare a new request.'**
  String get upgradeExpiryRefusalDetail;

  /// No description provided for @transactionOf.
  ///
  /// In en, this message translates to:
  /// **'Transaction {index} of {count}'**
  String transactionOf(int index, int count);

  /// No description provided for @vaultInspectionDiagnostic.
  ///
  /// In en, this message translates to:
  /// **'Vault inspection diagnostic: {phase} / {reason}'**
  String vaultInspectionDiagnostic(String phase, String reason);

  /// No description provided for @storageInspectionDiagnostic.
  ///
  /// In en, this message translates to:
  /// **'Storage inspection diagnostic: {phase} / {reason}'**
  String storageInspectionDiagnostic(String phase, String reason);

  /// No description provided for @supportCodeValue.
  ///
  /// In en, this message translates to:
  /// **'Code: {value}'**
  String supportCodeValue(String value);

  /// No description provided for @supportVersion.
  ///
  /// In en, this message translates to:
  /// **'Version: {value}'**
  String supportVersion(String value);

  /// No description provided for @supportNetwork.
  ///
  /// In en, this message translates to:
  /// **'Network: {value}'**
  String supportNetwork(String value);

  /// No description provided for @removalPhase.
  ///
  /// In en, this message translates to:
  /// **'Removal phase: {value}'**
  String removalPhase(String value);

  /// No description provided for @biometricUnavailable.
  ///
  /// In en, this message translates to:
  /// **'{name} isn\'t available for Vizor Vault right now.'**
  String biometricUnavailable(String name);

  /// No description provided for @diagnostic.
  ///
  /// In en, this message translates to:
  /// **'Diagnostic: {phase} / {reason}'**
  String diagnostic(String phase, String reason);

  /// No description provided for @revealField.
  ///
  /// In en, this message translates to:
  /// **'Show {label}'**
  String revealField(String label);

  /// No description provided for @concealField.
  ///
  /// In en, this message translates to:
  /// **'Hide {label}'**
  String concealField(String label);

  /// No description provided for @wordPlaceholder.
  ///
  /// In en, this message translates to:
  /// **'word {index}'**
  String wordPlaceholder(int index);

  /// No description provided for @stepOf.
  ///
  /// In en, this message translates to:
  /// **'Step {index} of {count}'**
  String stepOf(int index, int count);

  /// No description provided for @stepOfNamed.
  ///
  /// In en, this message translates to:
  /// **'Step {index} of {count}: {label}'**
  String stepOfNamed(int index, int count, String label);

  /// No description provided for @stepOfThree.
  ///
  /// In en, this message translates to:
  /// **'Step {index} of 3.'**
  String stepOfThree(int index);

  /// No description provided for @stepNumber.
  ///
  /// In en, this message translates to:
  /// **'Step {index}'**
  String stepNumber(int index);

  /// No description provided for @vaultIdSpoken.
  ///
  /// In en, this message translates to:
  /// **'Vault ID {id}'**
  String vaultIdSpoken(String id);

  /// No description provided for @opensSettings.
  ///
  /// In en, this message translates to:
  /// **'{label}, {value}, opens settings'**
  String opensSettings(String label, String value);

  /// No description provided for @labelValue.
  ///
  /// In en, this message translates to:
  /// **'{label}, {value}'**
  String labelValue(String label, String value);

  /// No description provided for @quizTries.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{{shown} wrong pick left} other{{shown} wrong picks left}}'**
  String quizTries(int count, String shown);

  /// No description provided for @selectWordNumber.
  ///
  /// In en, this message translates to:
  /// **'Select word {number}'**
  String selectWordNumber(String number);

  /// No description provided for @resumedQuizAnnouncement.
  ///
  /// In en, this message translates to:
  /// **'{heading}. {tries}.'**
  String resumedQuizAnnouncement(String heading, String tries);

  /// No description provided for @optionNumber.
  ///
  /// In en, this message translates to:
  /// **'Option {index}'**
  String optionNumber(int index);

  /// No description provided for @labelUnavailable.
  ///
  /// In en, this message translates to:
  /// **'{label}, unavailable'**
  String labelUnavailable(String label);

  /// No description provided for @wordNumber.
  ///
  /// In en, this message translates to:
  /// **'Word {index}'**
  String wordNumber(int index);

  /// No description provided for @wordOf24.
  ///
  /// In en, this message translates to:
  /// **'Word {index} of 24'**
  String wordOf24(int index);

  /// No description provided for @wordAccepted.
  ///
  /// In en, this message translates to:
  /// **'Word {index} accepted.'**
  String wordAccepted(int index);

  /// No description provided for @wordSuggestion.
  ///
  /// In en, this message translates to:
  /// **'Word suggestion {index}'**
  String wordSuggestion(int index);

  /// No description provided for @recoveryWordNumber.
  ///
  /// In en, this message translates to:
  /// **'Recovery word {index}'**
  String recoveryWordNumber(int index);

  /// No description provided for @wordsEntered.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, other{{count} of 24 words entered}}'**
  String wordsEntered(int count);

  /// No description provided for @repeatedTimes.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, other{ · {count} times}}'**
  String repeatedTimes(int count);

  /// No description provided for @repeatedTimesCapped.
  ///
  /// In en, this message translates to:
  /// **' · 255+ times'**
  String get repeatedTimesCapped;

  /// No description provided for @logDate.
  ///
  /// In en, this message translates to:
  /// **'{month, select, m1{Jan} m2{Feb} m3{Mar} m4{Apr} m5{May} m6{Jun} m7{Jul} m8{Aug} m9{Sep} m10{Oct} m11{Nov} other{Dec}} {day}'**
  String logDate(String month, int day);

  /// No description provided for @vaultCountOfFive.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, other{{count} of 5}}'**
  String vaultCountOfFive(int count);

  /// No description provided for @fiveOfFiveVaults.
  ///
  /// In en, this message translates to:
  /// **'5 of 5 vaults'**
  String get fiveOfFiveVaults;

  /// No description provided for @returnToVault.
  ///
  /// In en, this message translates to:
  /// **'Return to {name}?'**
  String returnToVault(String name);

  /// No description provided for @returnToBaseVault.
  ///
  /// In en, this message translates to:
  /// **'Return to Vault?'**
  String get returnToBaseVault;

  /// No description provided for @signingDefaultDetail.
  ///
  /// In en, this message translates to:
  /// **'Default. Works without {name}.'**
  String signingDefaultDetail(String name);

  /// No description provided for @pinThenBiometric.
  ///
  /// In en, this message translates to:
  /// **'PIN, then {name}'**
  String pinThenBiometric(String name);

  /// No description provided for @passwordThenBiometric.
  ///
  /// In en, this message translates to:
  /// **'Password, then {name}'**
  String passwordThenBiometric(String name);

  /// No description provided for @biometricOffForVault.
  ///
  /// In en, this message translates to:
  /// **'{name} is off for this vault.'**
  String biometricOffForVault(String name);

  /// No description provided for @wrongPinDelaysOnly.
  ///
  /// In en, this message translates to:
  /// **'Wrong PIN adds wait time only. Vizor Vault never erases itself.'**
  String get wrongPinDelaysOnly;

  /// No description provided for @wrongPasswordDelaysOnly.
  ///
  /// In en, this message translates to:
  /// **'Wrong password adds wait time only. Vizor Vault never erases itself.'**
  String get wrongPasswordDelaysOnly;

  /// No description provided for @biometricNotSetUp.
  ///
  /// In en, this message translates to:
  /// **'{name} isn\'t set up on this device.'**
  String biometricNotSetUp(String name);

  /// No description provided for @biometricLocked.
  ///
  /// In en, this message translates to:
  /// **'{name} is temporarily locked.'**
  String biometricLocked(String name);

  /// No description provided for @useBiometricAfterCredential.
  ///
  /// In en, this message translates to:
  /// **'Use {name} after the PIN or password'**
  String useBiometricAfterCredential(String name);

  /// No description provided for @reviewTransactionCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, other{Review {count} transactions}}'**
  String reviewTransactionCount(int count);

  /// No description provided for @ownedOutputs.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, other{{count} owned outputs}}'**
  String ownedOutputs(int count);

  /// No description provided for @transactionToThisVault.
  ///
  /// In en, this message translates to:
  /// **'Transaction {index} · To this vault'**
  String transactionToThisVault(int index);

  /// No description provided for @transactionNumber.
  ///
  /// In en, this message translates to:
  /// **'Transaction {index}'**
  String transactionNumber(int index);

  /// No description provided for @feeDestinationOwned.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, other{Fee {fee} · {destination} · {count} to this vault}}'**
  String feeDestinationOwned(String fee, String destination, int count);

  /// No description provided for @feeDestination.
  ///
  /// In en, this message translates to:
  /// **'Fee {fee} · {destination}'**
  String feeDestination(String fee, String destination);

  /// No description provided for @recipientNumber.
  ///
  /// In en, this message translates to:
  /// **'Recipient {index}'**
  String recipientNumber(int index);

  /// No description provided for @recipientOf.
  ///
  /// In en, this message translates to:
  /// **'Recipient {index} of {count}'**
  String recipientOf(int index, int count);

  /// No description provided for @paymentOf.
  ///
  /// In en, this message translates to:
  /// **'Payment {index} of {count}'**
  String paymentOf(int index, int count);

  /// No description provided for @inSeparateTransactions.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, other{in {count} separate transactions}}'**
  String inSeparateTransactions(int count);

  /// No description provided for @toRecipientsCaption.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, other{to {count} recipients}}'**
  String toRecipientsCaption(int count);

  /// No description provided for @paymentCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, other{{count} payments}}'**
  String paymentCount(int count);

  /// No description provided for @inputsFrom.
  ///
  /// In en, this message translates to:
  /// **'Inputs · {source}'**
  String inputsFrom(String source);

  /// No description provided for @noteCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{{count} note · {pool}} other{{count} notes · {pool}}}'**
  String noteCount(int count, String pool);

  /// No description provided for @toAddress.
  ///
  /// In en, this message translates to:
  /// **'To {address}'**
  String toAddress(String address);

  /// No description provided for @poolsSemantics.
  ///
  /// In en, this message translates to:
  /// **'{direction} pools, {label}. Show pool amounts'**
  String poolsSemantics(String direction, String label);

  /// No description provided for @transferFundsPayment.
  ///
  /// In en, this message translates to:
  /// **'Transfer output {index} funds the payment.'**
  String transferFundsPayment(int index);

  /// No description provided for @notesInOneTransaction.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 note in one transaction} other{{count} notes in one transaction}}'**
  String notesInOneTransaction(int count);

  /// No description provided for @fromVault.
  ///
  /// In en, this message translates to:
  /// **'From {name}'**
  String fromVault(String name);

  /// No description provided for @transparentYoursAddress.
  ///
  /// In en, this message translates to:
  /// **'Transparent, yours, {address}'**
  String transparentYoursAddress(String address);

  /// No description provided for @flowFromTo.
  ///
  /// In en, this message translates to:
  /// **'{from} to {to}'**
  String flowFromTo(String from, String to);

  /// No description provided for @pictureNumber.
  ///
  /// In en, this message translates to:
  /// **'Picture {index}'**
  String pictureNumber(int index);

  /// No description provided for @enterCurrentPin.
  ///
  /// In en, this message translates to:
  /// **'Enter your current PIN'**
  String get enterCurrentPin;

  /// No description provided for @enterCurrentPassword.
  ///
  /// In en, this message translates to:
  /// **'Enter your current password'**
  String get enterCurrentPassword;

  /// No description provided for @enterThisVaultsPin.
  ///
  /// In en, this message translates to:
  /// **'Enter this vault’s PIN'**
  String get enterThisVaultsPin;

  /// No description provided for @enterThisVaultsPassword.
  ///
  /// In en, this message translates to:
  /// **'Enter this vault’s password'**
  String get enterThisVaultsPassword;

  /// No description provided for @enterYourPin.
  ///
  /// In en, this message translates to:
  /// **'Enter your PIN'**
  String get enterYourPin;

  /// No description provided for @enterYourPassword.
  ///
  /// In en, this message translates to:
  /// **'Enter your password'**
  String get enterYourPassword;

  /// No description provided for @removesVault.
  ///
  /// In en, this message translates to:
  /// **'This removes {name} from this phone.'**
  String removesVault(String name);

  /// No description provided for @removesThisVault.
  ///
  /// In en, this message translates to:
  /// **'This removes this vault from this phone.'**
  String get removesThisVault;

  /// No description provided for @showAccountQrFor.
  ///
  /// In en, this message translates to:
  /// **'To show the account QR for {name}.'**
  String showAccountQrFor(String name);

  /// No description provided for @showAccountQrForThisVault.
  ///
  /// In en, this message translates to:
  /// **'To show the account QR for this vault.'**
  String get showAccountQrForThisVault;

  /// No description provided for @turnOnTestnetFor.
  ///
  /// In en, this message translates to:
  /// **'To turn on Testnet for {name}.'**
  String turnOnTestnetFor(String name);

  /// No description provided for @turnOnTestnetForThisVault.
  ///
  /// In en, this message translates to:
  /// **'To turn on Testnet for this vault.'**
  String get turnOnTestnetForThisVault;

  /// No description provided for @tryAgainIn.
  ///
  /// In en, this message translates to:
  /// **'Try again in {time}'**
  String tryAgainIn(String time);

  /// No description provided for @toSignAmount.
  ///
  /// In en, this message translates to:
  /// **'To sign {amount}'**
  String toSignAmount(String amount);

  /// No description provided for @ruleMet.
  ///
  /// In en, this message translates to:
  /// **'{rule}, met'**
  String ruleMet(String rule);

  /// No description provided for @ruleNotMet.
  ///
  /// In en, this message translates to:
  /// **'{rule}, not met'**
  String ruleNotMet(String rule);

  /// No description provided for @digitsEntered.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, other{{count} of 6 digits entered}}'**
  String digitsEntered(int count);

  /// No description provided for @capitalLetter.
  ///
  /// In en, this message translates to:
  /// **'Capital {letter}'**
  String capitalLetter(String letter);

  /// No description provided for @lowercaseLetter.
  ///
  /// In en, this message translates to:
  /// **'Lowercase {letter}'**
  String lowercaseLetter(String letter);

  /// No description provided for @fingerprint.
  ///
  /// In en, this message translates to:
  /// **'Fingerprint'**
  String get fingerprint;

  /// No description provided for @biometrics.
  ///
  /// In en, this message translates to:
  /// **'Biometrics'**
  String get biometrics;

  /// No description provided for @faceId.
  ///
  /// In en, this message translates to:
  /// **'Face ID'**
  String get faceId;

  /// No description provided for @touchId.
  ///
  /// In en, this message translates to:
  /// **'Touch ID'**
  String get touchId;

  /// No description provided for @opticId.
  ///
  /// In en, this message translates to:
  /// **'Optic ID'**
  String get opticId;

  /// No description provided for @pin.
  ///
  /// In en, this message translates to:
  /// **'PIN'**
  String get pin;

  /// No description provided for @language.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get language;

  /// No description provided for @languageSystem.
  ///
  /// In en, this message translates to:
  /// **'Device language'**
  String get languageSystem;

  /// No description provided for @languageScope.
  ///
  /// In en, this message translates to:
  /// **'Applies to all vaults on this device.'**
  String get languageScope;

  /// No description provided for @languageOpenPicker.
  ///
  /// In en, this message translates to:
  /// **'Change language'**
  String get languageOpenPicker;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'ko', 'zh'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'ko':
      return AppLocalizationsKo();
    case 'zh':
      return AppLocalizationsZh();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
