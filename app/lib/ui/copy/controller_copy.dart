import 'controller_messages.dart';
import 'screen_copy.dart';

String controllerMessageText(
  ControllerMessage message,
) => switch (message.code) {
  ControllerMessageCode.addressCheckClosed =>
    'Address check closed. Start a new scan when you are ready.',
  ControllerMessageCode.addressCheckExpired =>
    'Address check expired. Scan it again to start a new check.',
  ControllerMessageCode.addressCleanupUnconfirmed => 'Private address cleanup could not be confirmed. Close and reopen the app before continuing.',
  ControllerMessageCode.addressScanUnreadable =>
    'The address scan could not be read safely. Start a new check.',
  ControllerMessageCode.addressNetworkOrFormatMismatch => 'This address may use a different network or unsupported format. Check the selected network in both apps, then scan a receiving address again.',
  ControllerMessageCode.addressCheckFailed =>
    'The address could not be checked. Retry while this app is active.',
  ControllerMessageCode.authenticationCancelled =>
    'Authentication was cancelled. Start a new scan when you are ready.',
  ControllerMessageCode.authenticationDenied => 'Authentication was not approved. Unlock your phone and try the address check again.',
  ControllerMessageCode.signingAuthenticationFailed =>
    'Device authentication failed. Try again to approve this request.',
  ControllerMessageCode.signingAuthenticationLocked =>
    'Device authentication is locked. Unlock your phone, then try again.',
  ControllerMessageCode.signingAuthenticationTimeout =>
    'Device authentication timed out. Try again to approve this request.',
  ControllerMessageCode.signingAuthenticationUnavailable => 'Device authentication is unavailable. Check your device lock, then try again.',
  ControllerMessageCode.cameraPermissionRequired =>
    'Camera permission is required. Allow it in settings and retry.',
  ControllerMessageCode.cameraAccessReturnAndRetry =>
    'Camera access is unavailable. Return to this app and retry.',
  ControllerMessageCode.protectedVaultAccessFailed => 'Protected vault access failed. Review recovery steps before another protected action.',
  ControllerMessageCode.requestClosed =>
    'Request closed. Start a new scan when you are ready.',
  ControllerMessageCode.requestExpired =>
    'Request expired. Scan it again to start a new review.',
  ControllerMessageCode.requestCleanupUnconfirmed => 'Private request cleanup could not be confirmed. Close and reopen the app before continuing.',
  ControllerMessageCode.requestOpenFailed => 'The request could not be opened. Keep your recovery backup and retry while active.',
  ControllerMessageCode.qrRequestRejected =>
    'QR request rejected or camera unavailable. Start a new scan.',
  ControllerMessageCode.reviewChanged =>
    'Review changed. Scan the request again.',
  ControllerMessageCode.signingStopped =>
    'Signing stopped. Scan a new request when you are ready.',
  ControllerMessageCode.signedResponseUnavailableForNewRequest => 'Signed response unavailable. Check your wallet app before starting a new request.',
  ControllerMessageCode.sharedCleanupUnconfirmed =>
    'Vizor Vault could not finish closing this step. Close and reopen the app.',
  ControllerMessageCode.walletAccessFailed => 'Could not open your wallet on this phone. Review recovery steps before trying again.',
  ControllerMessageCode.signingNetworkUnverified =>
    'The signing network could not be verified.',
  ControllerMessageCode.requestMalformed => "This request couldn't be read. Scan it again. If it still cannot be read, create a new request in your wallet app.",
  ControllerMessageCode.requestAccountMismatch => "This request doesn't match this wallet. Check that your wallet app is connected to this account, then create the request again.",
  ControllerMessageCode.requestSigningFailed => "This request couldn't be signed. Return to your wallet app to prepare a new request.",
  ControllerMessageCode.requestResourceLimit => 'This request exceeds the supported limits. Return to your wallet app to prepare a new request.',
  ControllerMessageCode.unsupportedRequest => "Vizor Vault can’t read this signing request. Update Vizor Vault, then create a new request in your wallet app.",
  ControllerMessageCode.unsupportedRequestVersion => "This signing request uses a format Vizor Vault doesn’t support. Update Vizor Vault, then create a new request in your wallet app.",
  ControllerMessageCode.saplingUnsupported => 'This transaction uses Sapling, which Vizor Vault can’t sign. Use other funds, or ask the recipient for a Unified Address or transparent address.',
  ControllerMessageCode.consensusBranchExpiry => 'This transaction expires before the selected network upgrade starts. Return to your wallet app to prepare a new request.',
  ControllerMessageCode.cameraAccessRetry =>
    'Camera access is unavailable. Try scanning again.',
  ControllerMessageCode.unconfirmedSigningResponse =>
    'Check your wallet app before signing this transaction again.',
  ControllerMessageCode.unconfirmedVotingSignature =>
    'Check your wallet app before requesting another voting signature.',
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
    'Signed response unavailable. Check your wallet app before signing again.',
  ControllerMessageCode.responseHidden =>
    'The response QR was closed. Check your wallet app before signing this request again.',
  ControllerMessageCode.unifiedScanGuidance =>
    'Show a signing request or receiving address from your wallet app.',
  ControllerMessageCode.unifiedScanSigningRequest =>
    'This is a signing request. Use Scan request on Home.',
  ControllerMessageCode.roundContinuationUnavailable => "This request continues signing this phone already closed. Cancel it in your wallet app, then start again.",
  ControllerMessageCode.unifiedScanPaymentLink => "Payment links can't be checked here. Show the plain address QR in your wallet app.",
  ControllerMessageCode.unifiedScanUnsupported =>
    "This QR isn't a request or address from your wallet app.",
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
  ControllerMessageCode.addressMalformed => "Couldn't read this address. Show the full address QR in your wallet app and scan it again.",
  ControllerMessageCode.addressTooLong => 'This address is too long to check. Ask your wallet app for a shorter address, then scan it again.',
  ControllerMessageCode.addressTooLongWrongNetwork =>
    'This address is for ${_networkText(message.network)} and is too long to check. '
        'Switch to ${_networkText(message.network)} in Settings and ask your wallet app for a shorter address before scanning again.',
  ControllerMessageCode.addressTooLongUnsupportedNetwork => "This address uses a network Vault doesn't support and is too long to check. Show a shorter Mainnet or Testnet address in your wallet app.",
  ControllerMessageCode.scannerResourceBusy => 'The scanner is unavailable because another scan is active. Close the other scan, then try again.',
  ControllerMessageCode.scanStopped => 'The scan stopped before it could finish. Start a new scan when you are ready.',
  ControllerMessageCode.scanNotApproved =>
    'The scan was not approved. Start a new scan when you are ready.',
  ControllerMessageCode.scanStorageUnavailable => 'The scan could not access secure storage. Close and reopen the app, then try again.',
  ControllerMessageCode.qrSettingUnconfirmed =>
    'The setting could not be confirmed. Check it again.',
  ControllerMessageCode.qrSettingUnchecked =>
    'The setting could not be checked. Try again.',
  ControllerMessageCode.qrSettingUnlockRequired =>
    'Unlock your phone to turn automatic closing off.',
  ControllerMessageCode.qrSettingCheckBeforeContinuing =>
    'Check the setting before continuing.',
  ControllerMessageCode.experimentalSettingUnchecked =>
    'This setting could not be checked. Try again.',
  ControllerMessageCode.experimentalSettingSaveFailed =>
    'This setting could not be changed. Check it again.',
  ControllerMessageCode.oneTimeAddressVerificationDisabled =>
    'Enable one-time address verification in Settings to use this request.',
  ControllerMessageCode.connectionSettingsOpenFailed => 'Connection settings could not be opened. Open system settings manually and check again.',
  ControllerMessageCode.applicationSettingsOpenFailed => "App settings could not be opened. Open this app's settings manually, then retry.",
};

String _networkText(ControllerNetworkLabel? network) => switch (network) {
  ControllerNetworkLabel.mainnet => 'Mainnet',
  ControllerNetworkLabel.testnet => 'Testnet',
  _ => 'this network',
};
