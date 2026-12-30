import '../native/biometric_policy_change.dart';

enum ControllerMessageCode {
  biometricPolicyChangedFaceId,
  biometricPolicyChangedTouchId,
  biometricPolicyChangedOpticId,
  biometricPolicyChangedFingerprint,
  biometricPolicyChangedBiometrics,
  addressCheckClosed,
  addressCheckExpired,
  addressCleanupUnconfirmed,
  addressScanUnreadable,
  addressNetworkOrFormatMismatch,
  addressCheckFailed,
  cameraPermissionRequired,
  cameraAccessReturnAndRetry,
  protectedVaultAccessFailed,
  requestClosed,
  requestCaptureActive,
  approvalTimedOut,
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
  requestMixedPurpose,
  requestSigningFailed,
  postQuantumNotOwned,
  unsupportedRequest,
  unsupportedRequestVersion,
  roundContinuationUnavailable,
  saplingUnsupported,
  mainnetBlockedPendingAudit,
  hybridNotSupported,
  feeExceedsMinimum,
  unreviewableMemo,
  externalSaplingRecipient,
  orchardInflow,
  saplingNewFunds,
  consensusBranchExpiry,
  expiryOutOfRange,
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
  experimentalSettingUnchecked,
  experimentalSettingSaveFailed,
  oneTimeAddressVerificationDisabled,
  connectionCleared,
  connectionClearedWithLocation,
  connectionSettingsOpenFailed,
  applicationSettingsOpenFailed,
}

enum ControllerNetworkLabel { mainnet, testnet, unknown }

final class ControllerMessage {
  factory ControllerMessage.biometricPolicyChanged(
    BiometricPolicyChange change,
  ) => ControllerMessage(switch (change) {
    BiometricPolicyChange.faceId =>
      ControllerMessageCode.biometricPolicyChangedFaceId,
    BiometricPolicyChange.touchId =>
      ControllerMessageCode.biometricPolicyChangedTouchId,
    BiometricPolicyChange.opticId =>
      ControllerMessageCode.biometricPolicyChangedOpticId,
    BiometricPolicyChange.fingerprint =>
      ControllerMessageCode.biometricPolicyChangedFingerprint,
    BiometricPolicyChange.biometrics =>
      ControllerMessageCode.biometricPolicyChangedBiometrics,
  });
  const ControllerMessage(this.code) : network = null;

  const ControllerMessage.requestNetworkMismatch(this.network)
    : code = ControllerMessageCode.unifiedScanNetworkMismatch;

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

bool isBiometricPolicyChangeControllerMessage(ControllerMessage? message) =>
    const {
      ControllerMessageCode.biometricPolicyChangedFaceId,
      ControllerMessageCode.biometricPolicyChangedTouchId,
      ControllerMessageCode.biometricPolicyChangedOpticId,
      ControllerMessageCode.biometricPolicyChangedFingerprint,
      ControllerMessageCode.biometricPolicyChangedBiometrics,
    }.contains(message?.code);
