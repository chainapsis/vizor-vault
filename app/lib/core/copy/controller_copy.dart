import 'controller_messages.dart';
import 'biometric_policy_copy.dart';
import '../native/biometric_policy_change.dart';
import 'screen_copy.dart';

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
  ControllerMessageCode.addressCheckClosed =>
    'Address check closed. Start a new scan when you are ready.',
  ControllerMessageCode.addressCheckExpired =>
    'Address check expired. Scan it again to start a new check.',
  ControllerMessageCode.addressCleanupUnconfirmed => 'Private address cleanup could not be confirmed. Close and reopen the app before continuing.',
  ControllerMessageCode.addressScanUnreadable =>
    'The address scan could not be read safely. Start a new check.',
  ControllerMessageCode.addressNetworkOrFormatMismatch => 'This address may use a different network or unsupported format. Check the network in Vizor Wallet, then scan another receiving address.',
  ControllerMessageCode.addressCheckFailed =>
    'The address could not be checked. Retry while this app is active.',
  ControllerMessageCode.cameraPermissionRequired =>
    'Camera permission is required. Allow it in settings and retry.',
  ControllerMessageCode.cameraAccessReturnAndRetry =>
    'Camera access is unavailable. Return to this app and retry.',
  ControllerMessageCode.protectedVaultAccessFailed => 'Protected vault access failed. Review recovery steps before another protected action.',
  ControllerMessageCode.requestClosed =>
    'Request closed. Start a new scan when you are ready.',
  ControllerMessageCode.requestCaptureActive =>
    ScreenCopy.screenRecordingOrMirroringIsOn,
  ControllerMessageCode.approvalTimedOut =>
    'Approval timed out. Slide to sign again.',
  ControllerMessageCode.requestExpired =>
    'Request expired. Scan it again to start a new review.',
  ControllerMessageCode.requestCleanupUnconfirmed => 'Private request cleanup could not be confirmed. Close and reopen the app before continuing.',
  ControllerMessageCode.requestOpenFailed => 'The request could not be opened. Keep your secret passphrase and retry while active.',
  ControllerMessageCode.qrRequestRejected =>
    'QR request rejected or camera unavailable. Start a new scan.',
  ControllerMessageCode.reviewChanged =>
    'Review changed. Scan the request again.',
  ControllerMessageCode.signingStopped =>
    'Signing stopped. Scan a new request when you are ready.',
  ControllerMessageCode.signedResponseUnavailableForNewRequest => 'Signed response unavailable. Check Vizor Wallet before starting a new request.',
  ControllerMessageCode.sharedCleanupUnconfirmed =>
    'Vizor Vault could not finish closing this step. Close and reopen the app.',
  ControllerMessageCode.walletAccessFailed => 'Could not open your vault on this phone. Review recovery steps before trying again.',
  ControllerMessageCode.signingNetworkUnverified =>
    'The signing network could not be verified.',
  ControllerMessageCode.requestMalformed => "This request couldn't be read. Scan it again. If it still cannot be read, create a new request in Vizor Wallet.",
  ControllerMessageCode.requestAccountMismatch => "This request doesn't match this vault. Check that Vizor Wallet is connected to this account, then create the request again.",
  ControllerMessageCode.requestMixedPurpose =>
    ScreenCopy.requestVerificationFailed,
  ControllerMessageCode.requestSigningFailed => "This request couldn't be signed. Return to Vizor Wallet to prepare a new request.",
  ControllerMessageCode.postQuantumNotOwned =>
    'Nothing was signed. Create a new request in Vizor Wallet.',
  ControllerMessageCode.requestResourceLimit => 'This request exceeds the supported limits. Return to Vizor Wallet to prepare a new request.',
  ControllerMessageCode.unsupportedRequest =>
    "Vizor Vault can’t read this signing request. ${ScreenCopy.prepareNewRequest}",
  ControllerMessageCode.unsupportedRequestVersion => "This signing request uses a format Vizor Vault doesn’t support. Update Vizor Vault, then create a new request in Vizor Wallet.",
  ControllerMessageCode.mainnetBlockedPendingAudit =>
    ScreenCopy.mainnetBlockedPendingAuditDetail,
  ControllerMessageCode.hybridNotSupported =>
    ScreenCopy.hybridNotSupportedDetail,
  ControllerMessageCode.feeExceedsMinimum => ScreenCopy.feeExceedsMinimumDetail,
  ControllerMessageCode.unreviewableMemo =>
    ScreenCopy.unreviewableMemoRefusalDetail,
  ControllerMessageCode.externalSaplingRecipient =>
    ScreenCopy.externalSaplingRecipientRefusalDetail,
  ControllerMessageCode.orchardInflow => ScreenCopy.orchardInflowRefusalDetail,
  ControllerMessageCode.saplingNewFunds =>
    ScreenCopy.saplingNewFundsRefusalDetail,
  ControllerMessageCode.saplingUnsupported =>
    ScreenCopy.saplingNewFundsRefusalDetail,
  ControllerMessageCode.consensusBranchExpiry =>
    ScreenCopy.upgradeExpiryRefusalDetail,
  ControllerMessageCode.expiryOutOfRange =>
    ScreenCopy.expiryOutOfRangeRefusalDetail,
  ControllerMessageCode.cameraAccessRetry =>
    'Camera access is unavailable. Try scanning again.',
  ControllerMessageCode.unconfirmedSigningResponse =>
    'Check Vizor Wallet before signing this transaction again.',
  ControllerMessageCode.unconfirmedVotingSignature =>
    'Check Vizor Wallet before requesting another voting signature.',
  ControllerMessageCode.requestVerificationRetry =>
    'The request could not be verified. Try scanning again.',
  ControllerMessageCode.requestVerificationRescan =>
    'The request could not be verified. Scan it again.',
  ControllerMessageCode.signingNotApproved =>
    'Signing was not approved. Scan a new request when you are ready.',
  ControllerMessageCode.requestNotApproved =>
    'This request was not approved. Scan a new request when you are ready.',
  ControllerMessageCode.requestStopped =>
    'This request was stopped. Start a new scan when you are ready.',
  ControllerMessageCode.signedResponseUnavailable =>
    'Signed response unavailable. Check Vizor Wallet before signing again.',
  ControllerMessageCode.responseHidden => 'The response QR was closed. Check Vizor Wallet before signing this request again.',
  ControllerMessageCode.unifiedScanGuidance =>
    'Show a signing request or receiving address from Vizor Wallet.',
  ControllerMessageCode.unifiedScanSigningRequest =>
    'This is a signing request. Use Scan request on Home.',
  ControllerMessageCode.roundContinuationUnavailable => "This signing session has ended. Cancel the request in Vizor Wallet, then start again.",
  ControllerMessageCode.unifiedScanPaymentLink => "Payment links can't be checked here. Show the plain address QR in Vizor Wallet.",
  ControllerMessageCode.unifiedScanUnsupported =>
    "This QR isn't a request or address from Vizor Wallet.",
  ControllerMessageCode.unifiedScanCleanupUnconfirmed =>
    'Vizor Vault could not finish closing this scan. Close and reopen the app.',
  ControllerMessageCode.unifiedScanExpired =>
    'This scan expired. Start a new scan when you are ready.',
  ControllerMessageCode.unifiedScanNetworkMismatch =>
    ScreenCopy.wrongNetworkCause,
  ControllerMessageCode.unifiedScanFailed =>
    'The scan could not be completed. Start a new scan and try again.',
  ControllerMessageCode.cameraResourceBusy =>
    'The camera is unavailable because another scan is active.',
  ControllerMessageCode.cameraResultUnreadable =>
    'The camera result could not be read safely.',
  ControllerMessageCode.unifiedScanUnsafeFailure =>
    'The scan could not be completed safely. Try again.',
  ControllerMessageCode.addressMalformed => "Couldn't read this address. Show the full address QR in Vizor Wallet and scan it again.",
  ControllerMessageCode.addressTooLong => 'This address is too long to check. Use a shorter address from Vizor Wallet, then scan it again.',
  ControllerMessageCode.addressTooLongWrongNetwork =>
    'This address is for ${_networkText(message.network)} and is too long to check. '
        'Use a shorter receiving address from Vizor Wallet on this vault’s network.',
  ControllerMessageCode.addressTooLongUnsupportedNetwork => "This address uses a network Vault doesn't support and is too long to check. Show a shorter address for the current network in Vizor Wallet.",
  ControllerMessageCode.scannerResourceBusy => 'The scanner is unavailable because another scan is active. Close the other scan, then try again.',
  ControllerMessageCode.scanStopped => 'The scan stopped before it could finish. Start a new scan when you are ready.',
  ControllerMessageCode.scanNotApproved =>
    'The scan was not approved. Start a new scan when you are ready.',
  ControllerMessageCode.scanStorageUnavailable => 'The scan could not access secure storage. Close and reopen the app, then try again.',
  ControllerMessageCode.experimentalSettingUnchecked =>
    'This setting could not be checked. Try again.',
  ControllerMessageCode.experimentalSettingSaveFailed =>
    'This setting could not be changed. Check it again.',
  ControllerMessageCode.oneTimeAddressVerificationDisabled =>
    ScreenCopy.oneTimeOffRefusalDetail,
  ControllerMessageCode.connectionCleared => 'You can continue.',
  ControllerMessageCode.connectionClearedWithLocation =>
    'Ready to scan.\nConsider turning off Location Services.',
  ControllerMessageCode.connectionSettingsOpenFailed => 'Connection settings could not be opened. Open system settings manually and check again.',
  ControllerMessageCode.applicationSettingsOpenFailed => "App settings could not be opened. Open this app's settings manually, then retry.",
};

String _networkText(ControllerNetworkLabel? network) => switch (network) {
  ControllerNetworkLabel.mainnet => 'Mainnet',
  ControllerNetworkLabel.testnet => 'Testnet',
  _ => 'this network',
};
