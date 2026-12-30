part of 'shared_request_screen.dart';

String? _requestStatusMessage(SharedRequestController controller) {
  final message = controller.message;
  if (message == null) {
    return ScreenCopy.requestScanGuidance;
  }
  if (message == SharedRequestController.bindingMismatchMessage) {
    return ScreenCopy.checkRequestAccount;
  }
  if (message == SharedRequestController.invalidInputMessage) {
    return ScreenCopy.retryUnreadableRequest;
  }
  if (message == SharedRequestController.signingFailedMessage) {
    return ScreenCopy.prepareNewRequest;
  }
  if (message == SharedRequestController.wrongNetworkMessage ||
      message.code == ControllerMessageCode.unifiedScanNetworkMismatch) {
    return controllerMessageText(message);
  }
  if (message == SharedRequestController.captureMessage) {
    return controller.hasUnconfirmedResponse
        ? ScreenCopy.signedResponseUnavailable
        : null;
  }
  if (message.code == ControllerMessageCode.requestClosed) {
    return ScreenCopy.requestClosedNextStep;
  }
  if (message.code == ControllerMessageCode.requestVerificationRetry) {
    return ScreenCopy.requestVerificationRetryNextStep;
  }
  if (message.code == ControllerMessageCode.signingStopped) {
    return ScreenCopy.signingStoppedNextStep;
  }
  if (message == SharedRequestController.expiredMessage) {
    return ScreenCopy.reviewExpiredDetail;
  }
  if (message.code == ControllerMessageCode.requestNotApproved ||
      message.code == ControllerMessageCode.signingNotApproved) {
    return null;
  }
  if (message == SharedRequestController.resourceLimitMessage) {
    return ScreenCopy.prepareNewRequest;
  }
  if (message.code == ControllerMessageCode.signedResponseUnavailable) {
    return ScreenCopy.checkWalletBeforeSigning;
  }
  return controllerMessageText(message);
}

Widget? _supportDetails(SharedRequestController controller) {
  if (isBiometricPolicyChangeControllerMessage(controller.message)) return null;
  final boundary = controller.responseFailureBoundary;
  final code = controller.responseFailureCode;
  final diagnostic = controller.supportDiagnostic;
  if (boundary == null && code == null && diagnostic == null) return null;
  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (boundary != null)
        Text(ScreenCopy.responseBoundary(boundary.supportLabel)),
      if (code != null) Text(ScreenCopy.failureCode(code)),
      if (diagnostic != null) ...[
        Text(ScreenCopy.signingPhase(diagnostic.phase)),
        Text(ScreenCopy.failureReason(diagnostic.reason)),
        if (diagnostic.osStatus case final status?)
          Text(ScreenCopy.keychainStatus(status)),
        if (diagnostic.nativeStatus case final status?)
          Text(ScreenCopy.nativeStatus(status)),
        if (diagnostic.keystoreStatus case final status?)
          Text(ScreenCopy.keystoreStatus(status)),
      ],
      const VaultSupportEnvironmentDetails(),
    ],
  );
}

bool _needsNewPreparation(SharedRequestController controller) =>
    isBiometricPolicyChangeControllerMessage(controller.message) ||
    (controller.message?.code ==
            ControllerMessageCode.unifiedScanNetworkMismatch &&
        controller.hasOwner) ||
    {
      SharedRequestController.wrongNetworkMessage,
      SharedRequestController.bindingMismatchMessage,
      SharedRequestController.mixedPurposeMessage,
      SharedRequestController.signingFailedMessage,
      SharedRequestController.postQuantumNotOwnedMessage,
      SharedRequestController.resourceLimitMessage,
      SharedRequestController.unsupportedAddressMessage,
      SharedRequestController.oneTimeAddressVerificationDisabledMessage,
      SharedRequestController.consensusBranchExpiryMessage,
      const ControllerMessage(ControllerMessageCode.mainnetBlockedPendingAudit),
      const ControllerMessage(ControllerMessageCode.hybridNotSupported),
      const ControllerMessage(ControllerMessageCode.feeExceedsMinimum),
      SharedRequestController.unreviewableMemoMessage,
      SharedRequestController.expiryOutOfRangeMessage,
      const ControllerMessage(ControllerMessageCode.unsupportedRequest),
      const ControllerMessage(ControllerMessageCode.unsupportedRequestVersion),
      const ControllerMessage(
        ControllerMessageCode.roundContinuationUnavailable,
      ),
    }.contains(controller.message);

({VaultGlyph icon, String title}) _requestStatusPresentation(
  SharedRequestController controller, {
  required bool refusal,
}) {
  final message = controller.message;
  if (refusal) {
    return (icon: VaultGlyph.blocked, title: ScreenCopy.paymentCannotBeSigned);
  }
  if (message == null) {
    return (icon: VaultGlyph.qrScan, title: ScreenCopy.scanARequest);
  }

  if (message == SharedRequestController.captureMessage) {
    return (
      icon: VaultGlyph.shieldAlert,
      title: controllerMessageText(message),
    );
  }
  if (controller.hasUnconfirmedResponse) {
    return (icon: VaultGlyph.qr, title: ScreenCopy.signedResponseUnavailable);
  }
  if (message == SharedRequestController.expiredMessage) {
    return (icon: VaultGlyph.timerOff, title: ScreenCopy.reviewExpired);
  }
  if (message == SharedRequestController.wrongNetworkMessage) {
    return (
      icon: VaultGlyph.shieldAlert,
      title: ScreenCopy.requestVerificationFailed,
    );
  }
  if (message.code == ControllerMessageCode.unifiedScanNetworkMismatch) {
    return (icon: VaultGlyph.shieldAlert, title: ScreenCopy.wrongNetwork);
  }
  if (message ==
      SharedRequestController.oneTimeAddressVerificationDisabledMessage) {
    return (icon: VaultGlyph.flask, title: ScreenCopy.oneTimeOffRefusal);
  }
  if (message == SharedRequestController.cleanupMessage) {
    return (icon: VaultGlyph.retry, title: ScreenCopy.restartVault);
  }
  if (message == SharedRequestController.walletAccessMessage) {
    return (icon: VaultGlyph.wallet, title: ScreenCopy.walletAccessUnavailable);
  }
  if (message == SharedRequestController.invalidInputMessage) {
    return (icon: VaultGlyph.qr, title: ScreenCopy.requestMalformed);
  }
  if (message == SharedRequestController.bindingMismatchMessage) {
    return (icon: VaultGlyph.wallet, title: ScreenCopy.requestAccountMismatch);
  }
  if (message == SharedRequestController.signingFailedMessage) {
    return (icon: VaultGlyph.warning, title: ScreenCopy.requestSigningFailed);
  }
  if (message == SharedRequestController.postQuantumNotOwnedMessage) {
    return (
      icon: VaultGlyph.poolPostQuantum,
      title: ScreenCopy.postQuantumAddressNotOwnedTitle,
    );
  }
  if (message == SharedRequestController.resourceLimitMessage) {
    return (icon: VaultGlyph.warning, title: ScreenCopy.requestExceedsLimits);
  }
  if (message == SharedRequestController.consensusBranchExpiryMessage) {
    return (icon: VaultGlyph.timerOff, title: ScreenCopy.expiryTooEarly);
  }
  if (message == SharedRequestController.expiryOutOfRangeMessage) {
    return (icon: VaultGlyph.timerOff, title: ScreenCopy.expiryOutOfRange);
  }
  if (message.code == ControllerMessageCode.requestVerificationRetry) {
    return (
      icon: VaultGlyph.shieldAlert,
      title: ScreenCopy.requestVerificationFailed,
    );
  }
  if (message.code == ControllerMessageCode.signedResponseUnavailable) {
    return (icon: VaultGlyph.qr, title: ScreenCopy.signedResponseUnavailable);
  }
  if (message.code == ControllerMessageCode.requestNotApproved) {
    return (icon: VaultGlyph.lock, title: ScreenCopy.requestNotApproved);
  }
  if (message.code == ControllerMessageCode.signingNotApproved) {
    return (icon: VaultGlyph.lock, title: ScreenCopy.signingNotApproved);
  }
  if (message.code == ControllerMessageCode.signingStopped) {
    return (icon: VaultGlyph.stopCircle, title: ScreenCopy.signingStopped);
  }
  if (message.code == ControllerMessageCode.requestStopped) {
    return (icon: VaultGlyph.close, title: ScreenCopy.requestCancelled);
  }
  if (message.code == ControllerMessageCode.requestClosed) {
    return (icon: VaultGlyph.close, title: ScreenCopy.requestClosed);
  }
  if ({
    ControllerMessageCode.unsupportedRequest,
    ControllerMessageCode.unsupportedRequestVersion,
    ControllerMessageCode.mainnetBlockedPendingAudit,
    ControllerMessageCode.hybridNotSupported,
    ControllerMessageCode.feeExceedsMinimum,
    ControllerMessageCode.unreviewableMemo,
    ControllerMessageCode.roundContinuationUnavailable,
  }.contains(message.code)) {
    // After an approval attempt the refusal page is skipped; keep its heading.
    // These titles do not depend on the platform.
    return (
      icon: VaultGlyph.blocked,
      title: requestRefusalPresentation(message, ios: false)!.title,
    );
  }
  return (icon: VaultGlyph.info, title: ScreenCopy.requestUnavailable);
}

bool _requestStatusShowsSupport(SharedRequestController controller) {
  if (controller.hasUnconfirmedResponse) return true;
  return {
    ControllerMessageCode.requestSigningFailed,
    ControllerMessageCode.sharedCleanupUnconfirmed,
    ControllerMessageCode.requestCleanupUnconfirmed,
    ControllerMessageCode.walletAccessFailed,
    ControllerMessageCode.signingNetworkUnverified,
    ControllerMessageCode.unifiedScanNetworkMismatch,
    ControllerMessageCode.qrRequestRejected,
    ControllerMessageCode.requestVerificationRetry,
    ControllerMessageCode.signedResponseUnavailable,
    ControllerMessageCode.unconfirmedSigningResponse,
    ControllerMessageCode.unconfirmedVotingSignature,
  }.contains(controller.message?.code);
}
