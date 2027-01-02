import '../../../core/native/generated/vault_native_status.dart';

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../scanning/native/camera_permission_client.dart';
import '../../../core/native/custody_fault.dart';
import '../../../core/native/biometric_policy_change.dart';
import '../../../core/native/native_client.dart';
import '../../../core/native/native_outcome.dart';
import '../../../core/native/native_support_diagnostic.dart';
import '../../../core/native/privacy_event_client.dart';
import '../response/shared_response_frame_source.dart';
import '../native/signing_round_client.dart';
import '../../scanning/native/unified_scan_client.dart';
import '../../../core/wallet/signer_network_client.dart';
import '../../../core/review/spend_review.dart';
import '../../../core/copy/controller_messages.dart';
import 'request_phase.dart';
import 'response_retention.dart';
import '../../../core/native/private_operation.dart';

part 'shared_request_approval.dart';
part 'shared_request_cleanup.dart';
part 'shared_request_intake.dart';
part 'shared_request_operation.dart';

final _responseFailureCodes = {
  ...VaultNativeStatus.values
      .map((status) => status.refusalName)
      .whereType<String>(),
  ...biometricPolicyChangeCodes,
  'unified_scan_unavailable',
  'invalid_selected_scan_state',
  'invalid_selected_scan_consume',
  'invalid_shared_spend_event',
  'invalid_qr_presentation_id',
  'invalid_qr_presentation_response',
  'vault_storage',
  'vault_busy',
  'vault_inactive',
  'vault_unavailable',
  'vault_custody_missing',
  'vault_custody_corrupt',
  'qr_presentation_unconfirmed',
  'response_closed',
  'invalid_qr_frame_index',
  'response_frame_busy',
  'response_frame_unavailable',
  'invalid_shared_spend_frame',
  'shared_spend_unavailable',
  'inactive',
  'busy',
  'cancelled',
  'expired',
  'denied',
  'unavailable',
  'already_exists',
  'missing',
  'corrupt',
  'custody_missing',
  'custody_corrupt',
  'storage',
  'native',
  'camera_permission',
};

/// Presents a native-owned shared spend without retaining QR frame payloads.
///
/// Native code owns the scan, authorization and response bytes. This
/// controller accepts only typed events for the exact current operation and
/// exposes the immutable review and response descriptors needed by the UI.
final class SharedRequestController extends ChangeNotifier {
  SharedRequestController(
    this._service, {
    required Future<void> Function() waitForHiddenFrame,
    CameraPermissionClient? camera,
    SpendNetwork? expectedNetwork,
  }) : _hiddenFrame = waitForHiddenFrame,
       _camera = camera ?? PlatformCameraPermissionClient(),
       _networkOverride = expectedNetwork {
    _events = _service.events.listen(_acceptEvent, onError: _acceptEventError);
  }

  static const captureMessage = ControllerMessage(
    ControllerMessageCode.requestCaptureActive,
  );
  static const approvalTimedOutMessage = ControllerMessage(
    ControllerMessageCode.approvalTimedOut,
  );
  static const expiredMessage = ControllerMessage(
    ControllerMessageCode.requestExpired,
  );
  static const cleanupMessage = ControllerMessage(
    ControllerMessageCode.sharedCleanupUnconfirmed,
  );
  static const walletAccessMessage = ControllerMessage(
    ControllerMessageCode.walletAccessFailed,
  );
  static const wrongNetworkMessage = ControllerMessage(
    ControllerMessageCode.signingNetworkUnverified,
  );
  static const requestNetworkMismatchMessage = ControllerMessage(
    ControllerMessageCode.unifiedScanNetworkMismatch,
  );
  static const invalidInputMessage = ControllerMessage(
    ControllerMessageCode.requestMalformed,
  );
  static const bindingMismatchMessage = ControllerMessage(
    ControllerMessageCode.requestAccountMismatch,
  );
  static const mixedPurposeMessage = ControllerMessage(
    ControllerMessageCode.requestMixedPurpose,
  );
  static const signingFailedMessage = ControllerMessage(
    ControllerMessageCode.requestSigningFailed,
  );
  static const postQuantumNotOwnedMessage = ControllerMessage(
    ControllerMessageCode.postQuantumNotOwned,
  );
  static const resourceLimitMessage = ControllerMessage(
    ControllerMessageCode.requestResourceLimit,
  );
  static const unreviewableMemoMessage = ControllerMessage(
    ControllerMessageCode.unreviewableMemo,
  );
  static const externalSaplingRecipientMessage = ControllerMessage(
    ControllerMessageCode.externalSaplingRecipient,
  );
  static const orchardInflowMessage = ControllerMessage(
    ControllerMessageCode.orchardInflow,
  );
  static const saplingNewFundsMessage = ControllerMessage(
    ControllerMessageCode.saplingNewFunds,
  );
  static const unsupportedAddressMessage = ControllerMessage(
    ControllerMessageCode.saplingUnsupported,
  );
  static const oneTimeAddressVerificationDisabledMessage = ControllerMessage(
    ControllerMessageCode.oneTimeAddressVerificationDisabled,
  );
  static const consensusBranchExpiryMessage = ControllerMessage(
    ControllerMessageCode.consensusBranchExpiry,
  );
  static const expiryOutOfRangeMessage = ControllerMessage(
    ControllerMessageCode.expiryOutOfRange,
  );
  static const cameraUnavailableMessage = ControllerMessage(
    ControllerMessageCode.cameraAccessRetry,
  );
  static const _nativeCameraResultCodes = {
    'camera_inactive',
    'camera_invalid_frame',
    'camera_invalid_handle',
    'camera_native',
    'camera_timeout',
    'camera_stale',
    'camera_permission',
    'camera_resource_limit',
    'camera_unavailable',
  };
  static const _wrapperCameraResultCodes = {
    'camera_start_failed',
    'camera_result_invalid',
  };
  static const unconfirmedResponseMessage = ControllerMessage(
    ControllerMessageCode.unconfirmedSigningResponse,
  );
  static const unconfirmedVotingSignatureMessage = ControllerMessage(
    ControllerMessageCode.unconfirmedVotingSignature,
  );

  final SigningRoundClient _service;
  final CameraPermissionClient _camera;
  final Future<void> Function() _hiddenFrame;
  final SpendNetwork? _networkOverride;
  SpendNetwork get _expectedNetwork =>
      _networkOverride ??
      (kSignerNetwork == 'mainnet'
          ? SpendNetwork.mainnet
          : SpendNetwork.testnet);
  late final StreamSubscription<SharedSpendEvent> _events;

  _SharedRequestOperation? _operation;
  Completer<void>? _resume;
  SharedReviewReady? _review;
  SharedSpendResponse? _response;
  SharedResponseFrameSource? _responseSource;
  int _generation = 0;
  int _approvalAttempt = 0;
  Completer<void>? _approvalPresentation;
  Future<void>? get resultPresentation => _approvalPresentation?.future;
  bool _active = true;
  bool _disposed = false;
  bool _cleanupFault = false;
  bool _hasUnconfirmedResponse = false;
  Object _unconfirmedAttentionOccurrence = Object();
  ControllerMessage _unconfirmedMessage = unconfirmedResponseMessage;
  bool _responseCompletedNormally = false;
  CustodyFault? _custodyFault;
  NativeSupportDiagnostic? _supportDiagnostic;
  ResponseFailureBoundary? _responseFailureBoundary;
  String? _responseFailureCode;
  SharedSpendEvent? _inactiveEvent;

  RequestPhase phase = RequestPhase.idle;
  ControllerMessage? message;
  int uniqueFragments = 0;
  int expectedFragments = 0;

  int _protectedReadSerial = 0;
  int get protectedReadSerial => _protectedReadSerial;
  PrivateCloseOutcome? _settledOutcome;
  PrivateCloseOutcome? get settledOutcome => _settledOutcome;
  bool get hasOwner => _operation != null;
  bool get hasCleanupFault => _cleanupFault;

  /// Native reported that this close is still draining past its deadline.
  /// The owner stays blocked and hidden until the real cleanup reply.
  bool get cleanupDelayed {
    final current = _operation;
    return current != null &&
        current.cleanupDelayed &&
        (phase == RequestPhase.closing || current.concealPending);
  }

  bool get hasUnconfirmedResponse => _hasUnconfirmedResponse;
  Object? get unconfirmedAttentionOccurrence =>
      _hasUnconfirmedResponse ? _unconfirmedAttentionOccurrence : null;
  bool get hasRetainedResponse =>
      _operation?.retention is RetainedRoundResponse;

  bool get canRedisplayResponse =>
      !_disposed &&
      _active &&
      !_responseCompletedNormally &&
      !cleanupDelayed &&
      phase == RequestPhase.idle &&
      hasRetainedResponse &&
      _operation?.cleanup == null;
  ControllerMessage get unconfirmedResponseMessageForCurrent =>
      _unconfirmedMessage;
  CustodyFault? get custodyFault => _custodyFault;
  NativeSupportDiagnostic? get supportDiagnostic => _supportDiagnostic;
  int _biometricPolicyChangeSerial = 0;
  int get biometricPolicyChangeSerial => _biometricPolicyChangeSerial;
  ResponseFailureBoundary? get responseFailureBoundary =>
      _responseFailureBoundary;
  String? get responseFailureCode => _responseFailureCode;
  bool get covered => !_active;
  bool get busy =>
      !_active ||
      const {
        RequestPhase.permission,
        RequestPhase.authenticating,
        RequestPhase.verifying,
        RequestPhase.authorizing,
        RequestPhase.closing,
      }.contains(phase);
  bool get canStart =>
      !_disposed &&
      !isBiometricPolicyChangeControllerMessage(message) &&
      _active &&
      !_cleanupFault &&
      _custodyFault == null &&
      !cleanupDelayed &&
      phase == RequestPhase.idle &&
      (_operation == null ||
          (_operation!.cleanup == null &&
              _operation!.session == null &&
              _review == null &&
              _response == null));
  bool get canApprove =>
      !_disposed &&
      _active &&
      !_cleanupFault &&
      _custodyFault == null &&
      _operation?.presentationPending != true &&
      phase == RequestPhase.reviewing &&
      _review != null &&
      hasOwner;
  bool get presentationPending => _operation?.presentationPending == true;
  int get approvalAttempt => _approvalAttempt;

  /// Both rescanning and retrying approval invalidate earlier credentials.
  ({int generation, int attempt})? get pendingApproval =>
      phase == RequestPhase.authorizing
      ? (generation: _generation, attempt: _approvalAttempt)
      : null;

  String? get operationId => _operation?.id;
  bool get awaitingReview =>
      phase == RequestPhase.verifying && _operation?.session != null;
  String? get scanHandle =>
      phase == RequestPhase.scanning ? _operation?.session?.handle : null;
  String? get stableScanHandle =>
      const {RequestPhase.scanning, RequestPhase.verifying}.contains(phase)
      ? _operation?.session?.handle
      : null;
  bool get showsUnifiedScanPresentation =>
      stableScanHandle != null &&
      const {RequestPhase.scanning, RequestPhase.verifying}.contains(phase);
  SharedReviewReady? get review => _review;
  SharedSpendResponse? get response => _response;
  SharedResponseFrameSource? get responseSource => _responseSource;
  void advanceResponseQrDensity() {
    final next = _responseSource?.advanceDensity();
    if (next == null) return;
    _responseSource = next;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _wake() {
    _resume?.complete();
    _resume = null;
  }

  SharedRequestAdoption prepareUnifiedSelection(
    SharedSpendScanSession session,
    UnifiedRequestState state,
    UnifiedScanProgress progress, {
    required Future<void> Function() confirmPresentation,
  }) => _prepareUnifiedSelection(
    session,
    state,
    progress,
    confirmPresentation: confirmPresentation,
  );

  SharedRequestAdoptionCommit prepareUnifiedSelectionCommit(
    SharedRequestAdoption adoption,
  ) => _prepareUnifiedSelectionCommit(adoption);

  String? applyUnifiedSelectedState(
    SharedRequestAdoption adoption,
    SelectedScanSnapshot state,
  ) => _applyUnifiedSelectedState(adoption, state);

  bool acceptsUnifiedSelectedState(SharedRequestAdoption adoption) =>
      !_disposed &&
      identical(_operation, adoption._operation) &&
      adoption._operation.cleanup == null &&
      phase == RequestPhase.scanning;

  int unifiedSelectedStateEpoch(SharedRequestAdoption adoption) =>
      adoption._operation.selectedStateEpoch;

  void preserveUnifiedSelectedTerminalCause(
    SharedRequestAdoption adoption,
    SelectedScanSnapshot state,
  ) => _preserveUnifiedSelectedTerminalCause(adoption, state);

  Future<PrivateCloseOutcome> closeUnifiedSelection(
    SharedRequestAdoption adoption, {
    NativeFailure? failure,
  }) => _closeUnifiedSelection(adoption, failure: failure);

  void commitUnifiedSelection(SharedRequestAdoptionCommit prepared) =>
      _commitUnifiedSelection(prepared);

  Future<void> acknowledgeRenderedReview(SharedReviewReady frozen) =>
      _acknowledgeRenderedReview(frozen);

  Future<void> start() => _start();

  void acceptSelectedCameraResult(
    String operationId,
    String handle,
    Map<String, dynamic> result,
  ) => _acceptSelectedCameraResult(operationId, handle, result);

  Future<void> approve() => _approve();

  /// Conceals a response while this request screen retains its native owner.
  /// Another independent request may be scanned from this state. Leaving the
  /// request flow uses [finishResponsePresentation] for terminal cleanup.
  Future<void> hideResponse({bool completedNormally = false}) =>
      _hideResponse(completedNormally: completedNormally);

  Future<void> responsePresentationUnavailable({
    required String operationId,
    required String displayId,
    required ResponseFailureBoundary boundary,
    required NativeFailure failure,
  }) => _responsePresentationUnavailable(
    operationId: operationId,
    displayId: displayId,
    boundary: boundary,
    failure: failure,
  );

  Future<PrivateCloseOutcome> finishResponsePresentation({
    bool completedNormally = false,
  }) async {
    await hideResponse(completedNormally: completedNormally);
    return closePresentation(terminal: true);
  }

  /// Reopens a concealed response within its exchange, before Done.
  Future<void> redisplayResponse() => _redisplayResponse();

  Future<void> close({ControllerMessage? message, bool terminal = false}) =>
      _close(message: message, terminal: terminal);

  Future<PrivateCloseOutcome> closePresentation({bool terminal = false}) async {
    await close(terminal: terminal);
    final outcome = _settledOutcome;
    if (outcome != null) return outcome;
    _cleanupFault = true;
    return PrivateCloseOutcome.failed;
  }

  bool _matchesRequestRefusal(Object failure, VaultNativeStatus status) =>
      failure is NativeFailure &&
      (failure.nativeStatus == status ||
          failure.nativeStatus == null && failure.code == status.refusalName);

  ControllerMessage _failureMessage(
    Object failure, {
    bool signing = false,
  }) => switch (failure) {
    NativeFailure(:final code)
        when BiometricPolicyChange.fromCode(code) != null =>
      ControllerMessage.biometricPolicyChanged(
        BiometricPolicyChange.fromCode(code)!,
      ),
    NativeFailure()
        when NativeFailureInfo(failure).kind == NativeFailureKind.expired =>
      expiredMessage,
    NativeFailure()
        when NativeFailureInfo(failure).kind == NativeFailureKind.denied =>
      signing
          ? const ControllerMessage(ControllerMessageCode.signingNotApproved)
          : const ControllerMessage(ControllerMessageCode.requestNotApproved),
    NativeFailure()
        when NativeFailureInfo(failure).kind == NativeFailureKind.cancelled =>
      signing
          ? const ControllerMessage(ControllerMessageCode.signingStopped)
          : const ControllerMessage(ControllerMessageCode.requestStopped),
    NativeFailure(code: 'camera_permission') => const ControllerMessage(
      ControllerMessageCode.cameraPermissionRequired,
    ),
    NativeFailure()
        when _matchesRequestRefusal(failure, VaultNativeStatus.invalidInput) =>
      invalidInputMessage,
    NativeFailure()
        when _matchesRequestRefusal(
          failure,
          VaultNativeStatus.bindingMismatch,
        ) =>
      bindingMismatchMessage,
    NativeFailure()
        when _matchesRequestRefusal(failure, VaultNativeStatus.mixedPurpose) &&
            (!signing) =>
      mixedPurposeMessage,
    NativeFailure()
        when _matchesRequestRefusal(failure, VaultNativeStatus.signingFailed) =>
      signingFailedMessage,
    NativeFailure()
        when _matchesRequestRefusal(
          failure,
          VaultNativeStatus.pqTransparentNotOwned,
        ) =>
      postQuantumNotOwnedMessage,
    NativeFailure()
        when _matchesRequestRefusal(
              failure,
              VaultNativeStatus.networkMismatch,
            ) &&
            (!signing &&
                (phase == RequestPhase.scanning ||
                    phase == RequestPhase.verifying)) =>
      requestNetworkMismatchMessage,
    NativeFailure()
        when _matchesRequestRefusal(
          failure,
          VaultNativeStatus.networkMismatch,
        ) =>
      wrongNetworkMessage,
    NativeFailure()
        when _matchesRequestRefusal(failure, VaultNativeStatus.resourceLimit) &&
            (!signing) =>
      resourceLimitMessage,
    NativeFailure()
        when _matchesRequestRefusal(
          failure,
          VaultNativeStatus.unsupportedRequest,
        ) =>
      const ControllerMessage(ControllerMessageCode.unsupportedRequest),
    NativeFailure()
        when _matchesRequestRefusal(
          failure,
          VaultNativeStatus.hybridNotSupported,
        ) =>
      const ControllerMessage(ControllerMessageCode.hybridNotSupported),
    NativeFailure()
        when _matchesRequestRefusal(
          failure,
          VaultNativeStatus.unsupportedVersion,
        ) =>
      const ControllerMessage(ControllerMessageCode.unsupportedRequestVersion),
    NativeFailure()
        when _matchesRequestRefusal(
          failure,
          VaultNativeStatus.unreviewableMemo,
        ) =>
      unreviewableMemoMessage,
    NativeFailure()
        when _matchesRequestRefusal(
              failure,
              VaultNativeStatus.externalSaplingRecipient,
            ) &&
            (!signing) =>
      externalSaplingRecipientMessage,
    NativeFailure()
        when _matchesRequestRefusal(failure, VaultNativeStatus.orchardInflow) &&
            (!signing) =>
      orchardInflowMessage,
    NativeFailure()
        when _matchesRequestRefusal(
              failure,
              VaultNativeStatus.saplingNewFunds,
            ) &&
            (!signing) =>
      saplingNewFundsMessage,
    NativeFailure()
        when _matchesRequestRefusal(
              failure,
              VaultNativeStatus.unsupportedSapling,
            ) &&
            (!signing) =>
      unsupportedAddressMessage,
    NativeFailure()
        when _matchesRequestRefusal(
          failure,
          VaultNativeStatus.oneTimeAddressVerificationDisabled,
        ) =>
      oneTimeAddressVerificationDisabledMessage,
    NativeFailure()
        when _matchesRequestRefusal(
              failure,
              VaultNativeStatus.consensusBranchExpiry,
            ) &&
            (!signing) =>
      consensusBranchExpiryMessage,
    NativeFailure()
        when _matchesRequestRefusal(
              failure,
              VaultNativeStatus.expiryOutOfRange,
            ) &&
            (!signing) =>
      expiryOutOfRangeMessage,
    NativeFailure()
        when _matchesRequestRefusal(
          failure,
          VaultNativeStatus.roundContinuationUnavailable,
        ) =>
      const ControllerMessage(
        ControllerMessageCode.roundContinuationUnavailable,
      ),
    CustodyFault() => walletAccessMessage,
    _ =>
      signing
          ? signingFailedMessage
          : const ControllerMessage(
              ControllerMessageCode.requestVerificationRetry,
            ),
  };

  void invalidateRetiredFailures() {
    if (!hasOwner && !busy) ++_generation;
  }

  bool get canAcceptVerifiedRetirement =>
      !_disposed &&
      _active &&
      !hasOwner &&
      !busy &&
      !_cleanupFault &&
      const {RequestPhase.idle, RequestPhase.blocked}.contains(phase);

  void acceptVerifiedVaultRetirement() {
    if (!canAcceptVerifiedRetirement) {
      throw const NativeFailure('vault_storage');
    }
    _custodyFault = null;
    acceptVerifiedWalletLock();
  }

  /// Discards presentation from the former wallet only after exact terminal
  /// cleanup and a native full-selection Lock acknowledgement.
  void acceptVerifiedWalletLock() => _acceptVerifiedWalletLock();

  // Native owns the grace deadline and revokes the exact operation on Lock.
  // Keep only settled presentation state behind the privacy cover.
  bool get canRetainDisplay {
    final review = _review;
    if (review is! SharedRoundReviewReady || !hasOwner || presentationPending) {
      return false;
    }
    return phase == RequestPhase.reviewing ||
        (phase == RequestPhase.responded &&
            _responseSource?.isClosed == false &&
            !review.review.disclosesSaplingViewing);
  }

  void onLifecycle(
    AppLifecycleState state, {
    bool preservePermissionPrompt = false,
  }) {
    _active = state == AppLifecycleState.resumed;
    if (_active) {
      _responseSource?.resume();
      _wake();

      final deferred = _inactiveEvent;
      _inactiveEvent = null;
      if (deferred != null) {
        scheduleMicrotask(() => _acceptEvent(deferred));
      }
      _notify();
    } else if (state == AppLifecycleState.inactive ||
        (state != AppLifecycleState.detached && canRetainDisplay)) {
      _responseSource?.cover();
      _notify();
    } else if (preservePermissionPrompt &&
        phase == RequestPhase.permission &&
        state != AppLifecycleState.detached) {
      _notify();
    } else if (!hasOwner &&
        (phase == RequestPhase.idle || phase == RequestPhase.blocked)) {
      _notify();
    } else {
      unawaited(close(terminal: true));
    }
  }

  @override
  void dispose() {
    final presentation = _approvalPresentation;
    if (presentation != null && !presentation.isCompleted) {
      presentation.complete();
    }
    _disposed = true;

    unawaited(_events.cancel());
    unawaited(close(terminal: true));
    super.dispose();
  }
}
