import 'controller_messages.dart';
import 'biometric_policy_copy.dart';
import '../native/biometric_policy_change.dart';
import 'screen_copy.dart';
import '../l10n/vault_l10n.dart';

String controllerMessageText(
  ControllerMessage message,
) => switch (message.code) {
  ControllerMessageCode.biometricPolicyChangedFaceId =>
    biometricPolicyChangeText(BiometricPolicyChange.faceId),
  ControllerMessageCode.biometricPolicyChangedTouchId =>
    biometricPolicyChangeText(BiometricPolicyChange.touchId),
  ControllerMessageCode.biometricPolicyChangedOpticId =>
    biometricPolicyChangeText(BiometricPolicyChange.opticId),
  ControllerMessageCode.biometricPolicyChangedFingerprint =>
    biometricPolicyChangeText(BiometricPolicyChange.fingerprint),
  ControllerMessageCode.biometricPolicyChangedBiometrics =>
    biometricPolicyChangeText(BiometricPolicyChange.biometrics),
  ControllerMessageCode.addressCheckClosed => l10n.addressCheckClosedStartANew,
  ControllerMessageCode.addressCheckExpired =>
    l10n.addressCheckExpiredScanItAgain,
  ControllerMessageCode.addressCleanupUnconfirmed =>
    l10n.privateAddressCleanupCouldNotBe,
  ControllerMessageCode.addressScanUnreadable => l10n.theAddressScanCouldNotBe,
  ControllerMessageCode.addressNetworkOrFormatMismatch =>
    l10n.thisAddressMayUseADifferent,
  ControllerMessageCode.addressCheckFailed => l10n.theAddressCouldNotBeChecked,
  ControllerMessageCode.cameraPermissionRequired =>
    l10n.cameraPermissionIsRequiredAllowIt,
  ControllerMessageCode.cameraAccessReturnAndRetry =>
    l10n.cameraAccessIsUnavailableReturnTo,
  ControllerMessageCode.protectedVaultAccessFailed =>
    l10n.protectedVaultAccessFailedReviewRecovery,
  ControllerMessageCode.requestClosed => l10n.requestClosedStartANewScan,
  ControllerMessageCode.requestCaptureActive =>
    ScreenCopy.screenRecordingOrMirroringIsOn,
  ControllerMessageCode.approvalTimedOut => l10n.approvalTimedOutSlideToSign,
  ControllerMessageCode.requestExpired => l10n.requestExpiredScanItAgainTo,
  ControllerMessageCode.requestCleanupUnconfirmed =>
    l10n.privateRequestCleanupCouldNotBe,
  ControllerMessageCode.requestOpenFailed => l10n.theRequestCouldNotBeOpened,
  ControllerMessageCode.qrRequestRejected =>
    l10n.qrRequestRejectedOrCameraUnavailable,
  ControllerMessageCode.reviewChanged => l10n.reviewChangedScanTheRequestAgain,
  ControllerMessageCode.signingStopped => l10n.signingStoppedScanANewRequest,
  ControllerMessageCode.signedResponseUnavailableForNewRequest =>
    l10n.signedResponseUnavailableCheckVizorWallet,
  ControllerMessageCode.sharedCleanupUnconfirmed =>
    l10n.vizorVaultCouldNotFinishClosingThisStepClose,
  ControllerMessageCode.walletAccessFailed => l10n.couldNotOpenYourVaultOn,
  ControllerMessageCode.signingNetworkUnverified =>
    l10n.theSigningNetworkCouldNotBe,
  ControllerMessageCode.requestMalformed => l10n.thisRequestCouldntBeReadScan,
  ControllerMessageCode.requestAccountMismatch =>
    l10n.thisRequestDoesntMatchThisVault,
  ControllerMessageCode.requestMixedPurpose =>
    ScreenCopy.requestVerificationFailed,
  ControllerMessageCode.requestSigningFailed =>
    l10n.thisRequestCouldntBeSignedReturn,
  ControllerMessageCode.postQuantumNotOwned => l10n.nothingWasSignedCreateANew,
  ControllerMessageCode.requestResourceLimit =>
    l10n.thisRequestExceedsTheSupportedLimits,
  ControllerMessageCode.unsupportedRequest => l10n.unsupportedSigningRequest,
  ControllerMessageCode.unsupportedRequestVersion =>
    l10n.thisSigningRequestUsesAFormat,
  ControllerMessageCode.externalSaplingRecipient =>
    ScreenCopy.externalSaplingRecipientRefusalDetail,
  ControllerMessageCode.orchardInflow => ScreenCopy.orchardInflowRefusalDetail,
  ControllerMessageCode.saplingNewFunds =>
    ScreenCopy.saplingNewFundsRefusalDetail,
  ControllerMessageCode.saplingUnsupported =>
    ScreenCopy.saplingNewFundsRefusalDetail,
  ControllerMessageCode.consensusBranchExpiry =>
    ScreenCopy.upgradeExpiryRefusalDetail,
  ControllerMessageCode.multipleExternalRecipients =>
    ScreenCopy.multipleExternalRecipientsDetail,
  ControllerMessageCode.expiryOutOfRange =>
    ScreenCopy.expiryOutOfRangeRefusalDetail,
  ControllerMessageCode.cameraAccessRetry =>
    l10n.cameraAccessIsUnavailableTryScanning,
  ControllerMessageCode.unconfirmedSigningResponse =>
    l10n.checkVizorWalletBeforeSigningThis,
  ControllerMessageCode.unconfirmedVotingSignature =>
    l10n.checkVizorWalletBeforeRequestingAnother,
  ControllerMessageCode.requestVerificationRetry =>
    l10n.theRequestCouldNotBeVerified,
  ControllerMessageCode.requestVerificationRescan =>
    l10n.theRequestCouldNotBeVerifiedScanItAgain,
  ControllerMessageCode.signingNotApproved => l10n.signingWasNotApprovedScanA,
  ControllerMessageCode.requestNotApproved =>
    l10n.thisRequestWasNotApprovedScan,
  ControllerMessageCode.requestStopped => l10n.thisRequestWasStoppedStartA,
  ControllerMessageCode.signedResponseUnavailable =>
    l10n.signedResponseUnavailableCheckVizorWalletBeforeSigningAgain,
  ControllerMessageCode.responseHidden => l10n.theResponseQrWasClosedCheck,
  ControllerMessageCode.unifiedScanGuidance =>
    l10n.showASigningRequestOrReceiving,
  ControllerMessageCode.unifiedScanSigningRequest =>
    l10n.thisIsASigningRequestUse,
  ControllerMessageCode.roundContinuationUnavailable =>
    l10n.thisSigningSessionHasEndedCancel,
  ControllerMessageCode.unifiedScanPaymentLink =>
    l10n.paymentLinksCantBeCheckedHere,
  ControllerMessageCode.unifiedScanUnsupported => l10n.thisQrIsntARequestOr,
  ControllerMessageCode.unifiedScanCleanupUnconfirmed =>
    l10n.vizorVaultCouldNotFinishClosing,
  ControllerMessageCode.unifiedScanExpired => l10n.thisScanExpiredStartANew,
  ControllerMessageCode.unifiedScanNetworkMismatch =>
    ScreenCopy.wrongNetworkCause,
  ControllerMessageCode.unifiedScanFailed => l10n.theScanCouldNotBeCompleted,
  ControllerMessageCode.cameraResourceBusy =>
    l10n.theCameraIsUnavailableBecauseAnother,
  ControllerMessageCode.cameraResultUnreadable =>
    l10n.theCameraResultCouldNotBe,
  ControllerMessageCode.unifiedScanUnsafeFailure =>
    l10n.theScanCouldNotBeCompletedSafelyTryAgain,
  ControllerMessageCode.addressMalformed => l10n.couldntReadThisAddressShowThe,
  ControllerMessageCode.addressTooLong => l10n.thisAddressIsTooLongTo,
  ControllerMessageCode.addressTooLongWrongNetwork =>
    l10n.addressTooLongWrongNetwork(_networkText(message.network)),
  ControllerMessageCode.addressTooLongUnsupportedNetwork =>
    l10n.thisAddressUsesANetworkVault,
  ControllerMessageCode.scannerResourceBusy =>
    l10n.theScannerIsUnavailableBecauseAnother,
  ControllerMessageCode.scanStopped => l10n.theScanStoppedBeforeItCould,
  ControllerMessageCode.scanNotApproved => l10n.theScanWasNotApprovedStart,
  ControllerMessageCode.scanStorageUnavailable =>
    l10n.theScanCouldNotAccessSecure,
  ControllerMessageCode.experimentalSettingUnchecked =>
    l10n.thisSettingCouldNotBeChecked,
  ControllerMessageCode.experimentalSettingSaveFailed =>
    l10n.thisSettingCouldNotBeChanged,
  ControllerMessageCode.oneTimeAddressVerificationDisabled =>
    l10n.turnOnOneTimeAddressSigning,
  ControllerMessageCode.connectionCleared => l10n.youCanContinue,
  ControllerMessageCode.connectionClearedWithLocation =>
    l10n.readyToScanConsiderTurningOff,
  ControllerMessageCode.connectionSettingsOpenFailed =>
    l10n.connectionSettingsCouldNotBeOpened,
  ControllerMessageCode.applicationSettingsOpenFailed =>
    l10n.appSettingsCouldNotBeOpened,
};

String _networkText(ControllerNetworkLabel? network) => switch (network) {
  ControllerNetworkLabel.mainnet => l10n.mainnet,
  ControllerNetworkLabel.testnet => l10n.testnet,
  _ => l10n.thisNetwork,
};
