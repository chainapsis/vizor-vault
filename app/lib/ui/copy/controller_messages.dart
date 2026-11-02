enum ControllerMessageCode {
  addressCheckClosed,
  addressCheckExpired,
  addressCleanupUnconfirmed,
  addressScanUnreadable,
  addressNetworkOrFormatMismatch,
  addressCheckFailed,
  authenticationCancelled,
  authenticationDenied,
  signingAuthenticationFailed,
  signingAuthenticationLocked,
  signingAuthenticationTimeout,
  signingAuthenticationUnavailable,
  cameraPermissionRequired,
  cameraAccessReturnAndRetry,
  protectedVaultAccessFailed,
  requestClosed,
  requestExpired,
  requestCleanupUnconfirmed,
  requestOpenFailed,
  qrRequestRejected,
  reviewChanged,
  signingStopped,
  signedResponseUnavailableForNewRequest,
  sharedCleanupUnconfirmed,
  walletAccessFailed,
  signingNetworkUnverified,
  requestResourceLimit,
  requestMalformed,
  requestAccountMismatch,
  requestSigningFailed,
  unsupportedRequest,
  unsupportedRequestVersion,
  roundContinuationUnavailable,
  saplingUnsupported,
  consensusBranchExpiry,
  cameraAccessRetry,
  unconfirmedSigningResponse,
  unconfirmedVotingSignature,
  requestVerificationRetry,
  requestVerificationRescan,
  signingNotApproved,
  requestNotApproved,
  requestStopped,
  signedResponseUnavailable,
  responseHidden,
  unifiedScanGuidance,
  unifiedScanUnsupported,
  unifiedScanPaymentLink,
  unifiedScanSigningRequest,
  unifiedScanCleanupUnconfirmed,
  unifiedScanExpired,
  unifiedScanNetworkMismatch,
  unifiedScanFailed,
  cameraResourceBusy,
  cameraResultUnreadable,
  unifiedScanUnsafeFailure,
  addressMalformed,
  addressTooLong,
  addressTooLongWrongNetwork,
  addressTooLongUnsupportedNetwork,
  scannerResourceBusy,
  scanStopped,
  scanNotApproved,
  scanStorageUnavailable,
  qrSettingUnconfirmed,
  qrSettingUnchecked,
  qrSettingUnlockRequired,
  qrSettingCheckBeforeContinuing,
  experimentalSettingUnchecked,
  experimentalSettingSaveFailed,
  oneTimeAddressVerificationDisabled,
  connectionSettingsOpenFailed,
  applicationSettingsOpenFailed,
}

enum ControllerNetworkLabel { mainnet, testnet, unknown }

final class ControllerMessage {
  const ControllerMessage(this.code) : network = null;

  const ControllerMessage.addressTooLongWrongNetwork(this.network)
    : code = ControllerMessageCode.addressTooLongWrongNetwork;

  final ControllerMessageCode code;
  final ControllerNetworkLabel? network;

  @override
  bool operator ==(Object other) =>
      other is ControllerMessage &&
      other.code == code &&
      other.network == network;

  @override
  int get hashCode => Object.hash(code, network);
}
