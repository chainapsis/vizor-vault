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
import '../../../core/native/private_operation.dart';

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

final class _SharedRequestOperation {
  bool unconfirmedAttentionIssued = false;

  _SharedRequestOperation(this.id, {this.selectedScanHandle});

  String id;
  final String? selectedScanHandle;
  final cleanupStarted = Completer<void>();
  SharedSpendScanSession? session;
  bool stagedFinalCandidate = false;
  bool scanHiddenAcknowledgementStarted = false;
  Future<SharedSpendResponse>? finishRpc;
  SharedSpendResponse? finishResult;
  String? displayId;
  Future<void>? cleanup;
  int? cleanupGeneration;
  bool awaitingNativeFailure = false;
  bool revokedWhileSigning = false;
  CustodyFault? terminalFault;
  Future<void> Function()? confirmPresentation;
  Future<void>? presentationConfirmation;
  bool presentationPending = false;
  bool get selectedPresentation => selectedScanHandle != null;
  String? completingScanHandle;
  bool canonicalRound = false;
  bool terminalCleanup = false;
  SharedRoundBinding? roundBinding;
  bool retainedOwner = false;
  SharedReviewReady? responseReview;
  ControllerMessage unconfirmedMessage =
      SharedRequestController.unconfirmedResponseMessage;
  bool? retainedResponseIsSigningRound;
  ProtectedReadReturn readReturn = ProtectedReadReturn.notAttempted;
  int selectedStateEpoch = 0;
}

sealed class _FinishOutcome {
  const _FinishOutcome();
}

final class _FinishCompleted extends _FinishOutcome {
  const _FinishCompleted(this.response);

  final SharedSpendResponse response;
}

final class _FinishFailed extends _FinishOutcome {
  const _FinishFailed(this.failure, this.stackTrace);

  final Object failure;
  final StackTrace stackTrace;
}

final class _FinishClosing extends _FinishOutcome {
  const _FinishClosing();
}

enum ResponseFailureBoundary {
  presentationLease('presentation lease'),
  responseFrame('response frame');

  const ResponseFailureBoundary(this.supportLabel);

  final String supportLabel;
}

/// Exact owner/generation snapshot for one remaining-round exit decision.
///
/// The UI must revalidate this after asynchronous confirmation. It grants no
/// cleanup authority by itself and cannot be reused for a replacement owner.
final class RemainingRoundExitFence {
  const RemainingRoundExitFence._(this.operationId, this.generation);

  final String operationId;
  final int generation;
}

final class SharedRequestAdoption {
  SharedRequestAdoption._(
    this._operation,
    this._generation,
    this._state,
    this._progress,
  );

  final _SharedRequestOperation _operation;
  final int _generation;
  UnifiedRequestState _state;
  UnifiedScanProgress _progress;
  int _revision = 0;
  SelectedScanPhase? _terminalPhase;
  String? _terminalCode;
}

final class SharedRequestAdoptionCommit {
  const SharedRequestAdoptionCommit._(this._adoption);

  final SharedRequestAdoption _adoption;
}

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
  static const quantumStorageNotOwnedMessage = ControllerMessage(
    ControllerMessageCode.quantumStorageNotOwned,
  );
  static const resourceLimitMessage = ControllerMessage(
    ControllerMessageCode.requestResourceLimit,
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
  static const pqTransparentSigningDisabledMessage = ControllerMessage(
    ControllerMessageCode.pqTransparentSigningDisabled,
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
  bool get hasUnconfirmedResponse => _hasUnconfirmedResponse;
  Object? get unconfirmedAttentionOccurrence =>
      _hasUnconfirmedResponse ? _unconfirmedAttentionOccurrence : null;
  bool get _requiresRemainingRoundConfirmation {
    final current = _operation;
    final previous = current?.responseReview;
    if (_disposed ||
        !_active ||
        current == null ||
        current.cleanup != null ||
        !current.canonicalRound ||
        !current.retainedOwner) {
      return false;
    }
    final retainedResponse = current.retainedResponseIsSigningRound != null;
    final activePresentation = current.session != null || _review != null;
    final previousHasMore =
        previous is SharedRoundReviewReady && !previous.review.finalRound;
    return switch (phase) {
      RequestPhase.responded => previousHasMore && retainedResponse,
      RequestPhase.permission ||
      RequestPhase.authenticating => previousHasMore && retainedResponse,
      RequestPhase.scanning || RequestPhase.verifying =>
        previousHasMore && (activePresentation || retainedResponse),
      RequestPhase.idle =>
        previousHasMore && retainedResponse && message != null,
      RequestPhase.reviewing =>
        _review is SharedRoundReviewReady && activePresentation,
      RequestPhase.authorizing => _review is SharedRoundReviewReady,
      _ => false,
    };
  }

  RemainingRoundExitFence? get remainingRoundExitFence {
    final current = _operation;
    return _requiresRemainingRoundConfirmation && current != null
        ? RemainingRoundExitFence._(current.id, _generation)
        : null;
  }

  bool acceptsRemainingRoundExitFence(RemainingRoundExitFence fence) =>
      _requiresRemainingRoundConfirmation &&
      _operation?.id == fence.operationId &&
      _generation == fence.generation;

  bool get canRedisplayResponse =>
      !_disposed &&
      _active &&
      !_responseCompletedNormally &&
      phase == RequestPhase.idle &&
      _operation?.retainedOwner == true &&
      _operation?.retainedResponseIsSigningRound != null &&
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

  bool get responseHasNextRound => switch (_operation?.responseReview) {
    SharedRoundReviewReady(review: final review) =>
      phase == RequestPhase.responded && !review.finalRound,
    _ => false,
  };
  int? get visibleRoundIndex {
    final current = _operation;
    if (current == null || current.cleanup != null || !current.canonicalRound) {
      return null;
    }
    final visible = _review;
    if (visible is SharedRoundReviewReady &&
        const {
          RequestPhase.reviewing,
          RequestPhase.authorizing,
          RequestPhase.responded,
        }.contains(phase) &&
        visible.review.roundCount > 1) {
      return visible.review.roundIndex;
    }
    final previous = current.responseReview;
    final retainedRoundIsVisible =
        const {
          RequestPhase.permission,
          RequestPhase.authenticating,
          RequestPhase.scanning,
          RequestPhase.verifying,
        }.contains(phase) ||
        (phase == RequestPhase.idle && message != null);
    if (current.retainedOwner &&
        previous is SharedRoundReviewReady &&
        !previous.review.finalRound &&
        previous.review.roundCount > 1 &&
        retainedRoundIsVisible) {
      return previous.review.roundIndex + 1;
    }
    return null;
  }

  int? get visibleRoundCount {
    if (visibleRoundIndex == null) return null;
    final visible = _review;
    if (visible is SharedRoundReviewReady) return visible.review.roundCount;
    final previous = _operation?.responseReview;
    return previous is SharedRoundReviewReady
        ? previous.review.roundCount
        : null;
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
  }) {
    if (_disposed ||
        !_active ||
        _cleanupFault ||
        _custodyFault != null ||
        phase != RequestPhase.idle ||
        _operation != null ||
        session.stagedFinalCandidate) {
      throw const NativeFailure('invalid_shared_spend_session');
    }
    ++_generation;
    final current =
        _SharedRequestOperation(session.id, selectedScanHandle: session.handle)
          ..session = session
          ..presentationPending = true
          ..confirmPresentation = confirmPresentation;
    _service.prepareAdoptedSession(session);
    _operation = current;
    return SharedRequestAdoption._(current, _generation, state, progress);
  }

  SharedRequestAdoptionCommit prepareUnifiedSelectionCommit(
    SharedRequestAdoption adoption,
  ) {
    final current = adoption._operation;
    if (_disposed ||
        !_active ||
        !identical(_operation, current) ||
        current.cleanup != null ||
        phase != RequestPhase.idle) {
      throw const NativeFailure('invalid_shared_spend_session');
    }
    return SharedRequestAdoptionCommit._(adoption);
  }

  String? applyUnifiedSelectedState(
    SharedRequestAdoption adoption,
    SelectedScanSnapshot state,
  ) {
    final current = adoption._operation;
    if (_disposed ||
        !identical(_operation, current) ||
        current.cleanup != null ||
        current.session?.id != state.id ||
        current.session?.handle != state.handle ||
        state.revision < adoption._revision) {
      throw const NativeFailure('invalid_selected_scan_state');
    }
    if (state.revision == adoption._revision) {
      final terminalPhase = adoption._terminalPhase;
      if (terminalPhase != null &&
          (state.phase != terminalPhase ||
              state.code != adoption._terminalCode)) {
        throw const NativeFailure('invalid_selected_scan_state');
      }
      return adoption._terminalCode;
    }
    adoption._revision = state.revision;
    final terminal = adoption._terminalCode;
    if (terminal != null) {
      if (state.phase != adoption._terminalPhase || state.code != terminal) {
        throw const NativeFailure('invalid_selected_scan_state');
      }
      return terminal;
    }

    switch (state.phase) {
      case SelectedScanPhase.scanning:
        if (adoption._state == UnifiedRequestState.scanReady) {
          throw const NativeFailure('invalid_selected_scan_state');
        }
        _replaceAdoptionProgress(adoption, state.progress!);

        if (phase == RequestPhase.scanning) {
          _applyAdoptedProgress(adoption);
        }
      case SelectedScanPhase.scanReady:
        adoption._state = UnifiedRequestState.scanReady;
        _replaceAdoptionProgress(adoption, state.progress!);

        if (phase == RequestPhase.scanning) {
          _applyAdoptedProgress(adoption);
          phase = RequestPhase.verifying;
          _notify();
          unawaited(
            _completeScanReady(current, handle: current.session!.handle),
          );
        }
      case SelectedScanPhase.error || SelectedScanPhase.revoked:
        adoption._terminalPhase = state.phase;
        adoption._terminalCode ??= state.code!;
        _recordFailure(NativeFailure(adoption._terminalCode!));
    }
    return adoption._terminalCode;
  }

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
  ) {
    final current = adoption._operation;
    if (_disposed ||
        !identical(_operation, current) ||
        current.cleanup != null ||
        current.session?.id != state.id ||
        current.session?.handle != state.handle ||
        (state.phase != SelectedScanPhase.error &&
            state.phase != SelectedScanPhase.revoked) ||
        state.revision < adoption._revision) {
      throw const NativeFailure('invalid_selected_scan_state');
    }
    final terminal = adoption._terminalCode;
    if (terminal != null &&
        (state.phase != adoption._terminalPhase || state.code != terminal)) {
      throw const NativeFailure('invalid_selected_scan_state');
    }
    adoption._terminalPhase ??= state.phase;
    adoption._terminalCode ??= state.code!;
  }

  void _replaceAdoptionProgress(
    SharedRequestAdoption adoption,
    UnifiedScanProgress progress,
  ) {
    final current = adoption._progress;
    if (progress.uniqueFragments < current.uniqueFragments ||
        progress.expectedFragments != current.expectedFragments) {
      throw const NativeFailure('invalid_selected_scan_state');
    }
    adoption._progress = progress;
  }

  void _applyAdoptedProgress(SharedRequestAdoption adoption) {
    if (adoption._progress.uniqueFragments < uniqueFragments ||
        (expectedFragments != 0 &&
            adoption._progress.expectedFragments != expectedFragments)) {
      throw const NativeFailure('invalid_selected_scan_state');
    }
    uniqueFragments = adoption._progress.uniqueFragments;
    expectedFragments = adoption._progress.expectedFragments;
    _notify();
  }

  Future<PrivateCloseOutcome> closeUnifiedSelection(
    SharedRequestAdoption adoption, {
    NativeFailure? failure,
  }) async {
    final current = adoption._operation;
    if (!_disposed &&
        identical(_operation, current) &&
        current.cleanup != null) {
      await current.cleanup;
    } else if (!_disposed &&
        identical(_operation, current) &&
        _generation == adoption._generation) {
      final terminalCode = adoption._terminalCode;
      final visibleFailure = terminalCode == null
          ? failure
          : NativeFailure(terminalCode);
      if (visibleFailure != null) _recordVisibleFailure(visibleFailure);
      await close(
        message: visibleFailure == null
            ? null
            : _failureMessage(visibleFailure),
        terminal: true,
      );
    }
    return _settledOutcome ?? PrivateCloseOutcome.failed;
  }

  void commitUnifiedSelection(SharedRequestAdoptionCommit prepared) {
    final adoption = prepared._adoption;
    final current = adoption._operation;
    if (_disposed ||
        !_active ||
        !identical(_operation, current) ||
        current.cleanup != null ||
        phase != RequestPhase.idle) {
      throw const NativeFailure('invalid_shared_spend_session');
    }
    _settledOutcome = null;
    _supportDiagnostic = null;
    _responseFailureBoundary = null;
    _responseFailureCode = null;
    _hasUnconfirmedResponse = false;
    _unconfirmedMessage = unconfirmedResponseMessage;
    _approvalAttempt = 0;
    uniqueFragments = adoption._progress.uniqueFragments;
    expectedFragments = adoption._progress.expectedFragments;
    message = null;
    phase = adoption._state == UnifiedRequestState.scanning
        ? RequestPhase.scanning
        : RequestPhase.verifying;
    _notify();
    if (adoption._state == UnifiedRequestState.scanReady) {
      unawaited(_completeScanReady(current, handle: current.session!.handle));
    }
  }

  Future<void> acknowledgeRenderedReview(SharedReviewReady frozen) async {
    final current = _operation;
    if (current == null ||
        !current.presentationPending ||
        current.presentationConfirmation != null ||
        _disposed ||
        !_active ||
        current.cleanup != null ||
        phase != RequestPhase.reviewing ||
        !identical(_review, frozen)) {
      return;
    }
    final generation = _generation;
    try {
      await _hiddenFrame();
      if (_disposed ||
          !_active ||
          !identical(_operation, current) ||
          generation != _generation ||
          current.cleanup != null ||
          !identical(_review, frozen)) {
        return;
      }
      await _confirmSelectedPresentation(current);
      if (_disposed ||
          !_active ||
          !identical(_operation, current) ||
          generation != _generation ||
          current.cleanup != null ||
          !identical(_review, frozen)) {
        return;
      }
      _notify();
    } catch (failure) {
      if (!_disposed &&
          identical(_operation, current) &&
          current.cleanup == null) {
        await close(message: _failureMessage(failure), terminal: true);
      }
    }
  }

  Future<void> _confirmSelectedPresentation(_SharedRequestOperation current) {
    if (!current.selectedPresentation || !current.presentationPending) {
      return Future<void>.value();
    }
    final pending = current.presentationConfirmation;
    if (pending != null) return pending;
    final confirm = current.confirmPresentation;
    if (confirm == null) {
      return Future<void>.error(
        const NativeFailure('invalid_scan_presentation_receipt'),
      );
    }
    final confirmation = Future<void>.sync(confirm)
        .timeout(const Duration(seconds: 10))
        .then((_) {
          current.presentationPending = false;
          current.confirmPresentation = null;
        });
    current.presentationConfirmation = confirmation;
    return confirmation;
  }

  Future<void> start() async {
    if (!canStart) return;
    _settledOutcome = null;
    _supportDiagnostic = null;
    _responseFailureBoundary = null;
    _responseFailureCode = null;
    final generation = ++_generation;
    _hasUnconfirmedResponse = false;
    _unconfirmedMessage = unconfirmedResponseMessage;
    _approvalAttempt = 0;
    phase = RequestPhase.permission;
    message = null;
    _notify();

    try {
      final permitted = await _camera.requestPermission();
      while (!_disposed && generation == _generation && !_active) {
        await (_resume ??= Completer<void>()).future;
      }
      if (_disposed || generation != _generation) return;
      if (!permitted) {
        phase = RequestPhase.idle;
        message = const ControllerMessage(
          ControllerMessageCode.cameraPermissionRequired,
        );
        _notify();
        return;
      }
    } catch (_) {
      if (!_disposed && generation == _generation) {
        phase = RequestPhase.idle;
        message = const ControllerMessage(
          ControllerMessageCode.cameraAccessReturnAndRetry,
        );
        _notify();
      }
      return;
    }

    final current =
        _operation ?? _SharedRequestOperation(newPrivateOperationId());
    _operation = current;
    phase = RequestPhase.authenticating;
    _notify();
    try {
      final session = await _service.start(current.id);
      while (!_disposed &&
          identical(_operation, current) &&
          current.cleanup == null &&
          !_active) {
        await (_resume ??= Completer<void>()).future;
      }
      if (_disposed ||
          !identical(_operation, current) ||
          current.cleanup != null) {
        return;
      }
      if (session.id != current.id || !session.signingRound) {
        throw const NativeFailure('invalid_shared_spend_session');
      }
      if (session.stagedFinalCandidate) {
        if (!current.canonicalRound || !current.retainedOwner) {
          throw const NativeFailure('invalid_shared_spend_session');
        }
      }
      current.stagedFinalCandidate = session.stagedFinalCandidate;

      current.session = session;
      current.completingScanHandle = null;
      current.scanHiddenAcknowledgementStarted = false;
      // Progress belongs to the physical scan session, not the retained
      // logical owner. A successor scan can replay the existing response or
      // advertise a different fragment count, so it starts from zero even
      // when the owner id is unchanged.
      uniqueFragments = 0;
      expectedFragments = 0;
      phase = RequestPhase.scanning;

      _notify();
    } catch (failure) {
      if (current.cleanup != null) {
        await _lateFailure(current, failure);
        return;
      }
      if (identical(_operation, current)) {
        _recordFailure(failure);
        await close(message: _failureMessage(failure));
      }
    }
  }

  void acceptSelectedCameraResult(
    String operationId,
    String handle,
    Map<String, dynamic> result,
  ) {
    final current = _operation;
    if (_disposed ||
        phase != RequestPhase.scanning ||
        current?.cleanup != null ||
        current?.id != operationId ||
        current?.session?.handle != handle ||
        result['ok'] != false) {
      return;
    }
    final error = result['error'];
    final exactFailure =
        result.length == 2 &&
        error is String &&
        (_nativeCameraResultCodes.contains(error) ||
            _wrapperCameraResultCodes.contains(error));
    final supportCode = exactFailure
        ? switch (error) {
            'camera_start_failed' => 'camera_unavailable',
            'camera_result_invalid' => 'invalid_camera_result',
            _ => error,
          }
        : 'invalid_camera_result';
    _responseFailureCode = supportCode;
    unawaited(
      close(
        message: exactFailure && error == 'camera_resource_limit'
            ? resourceLimitMessage
            : cameraUnavailableMessage,
      ),
    );
  }

  void _acceptEvent(SharedSpendEvent event) {
    final current = _operation;
    if (_disposed || current == null || event.id != current.id) return;
    if (current.cleanup != null) return;

    if (event is SharedSpendError) {
      final signing = phase == RequestPhase.authorizing;
      _recordFailure(event.failure);
      unawaited(
        close(message: _failureMessage(event.failure, signing: signing)),
      );
      return;
    }
    if (event is SharedSpendRevoked) {
      current.revokedWhileSigning = phase == RequestPhase.authorizing;
      if (phase == RequestPhase.authenticating ||
          phase == RequestPhase.verifying ||
          phase == RequestPhase.authorizing) {
        current.awaitingNativeFailure = true;
      }
      unawaited(
        close(
          message: current.revokedWhileSigning
              ? const ControllerMessage(ControllerMessageCode.signingStopped)
              : const ControllerMessage(ControllerMessageCode.requestClosed),
        ),
      );
      return;
    }

    if (current.completingScanHandle != null &&
        (event is SharedSpendScanProgress || event is SharedSpendScanReady)) {
      if (event is SharedSpendScanReady &&
          event.handle != current.completingScanHandle) {
        unawaited(_rejectCurrentEvent());
      }
      return;
    }

    if (!_active) {
      // Native camera ownership is retained while the privacy cover is up.
      // Coalesce scan progress, and retain the first state-transition event
      // for publication after resume. A later transition supersedes progress.
      if (event is SharedSpendScanProgress) {
        if (_inactiveEvent == null ||
            _inactiveEvent is SharedSpendScanProgress) {
          _inactiveEvent = event;
        }
      } else if (_inactiveEvent == null ||
          _inactiveEvent is SharedSpendScanProgress) {
        _inactiveEvent = event;
      } else {
        unawaited(_rejectCurrentEvent());
      }
      return;
    }

    switch (event) {
      case SharedSpendScanProgress():
        _acceptProgress(current, event);
      case SharedSpendScanReady():
        unawaited(_acceptScanReady(current, event));
      case SharedSpendRevoked():
      case SharedSpendError():
        break;
    }
  }

  void _acceptEventError(Object failure, StackTrace stackTrace) {
    final current = _operation;
    if (_disposed || current == null || current.cleanup != null) return;
    final signing = phase == RequestPhase.authorizing;
    _recordFailure(failure);
    unawaited(close(message: _failureMessage(failure, signing: signing)));
  }

  void _acceptProgress(
    _SharedRequestOperation current,
    SharedSpendScanProgress event,
  ) {
    if (phase != RequestPhase.scanning ||
        current.session == null ||
        event.uniqueFragments < uniqueFragments ||
        (expectedFragments != 0 &&
            event.expectedFragments != expectedFragments)) {
      unawaited(_rejectCurrentEvent());
      return;
    }
    uniqueFragments = event.uniqueFragments;
    expectedFragments = event.expectedFragments;
    current.selectedStateEpoch++;
    // Fragment counts are progress only. Native scanReady is the sole proof
    // that the physical scanner stopped and the request is complete.
    _notify();
  }

  Future<void> _acceptScanReady(
    _SharedRequestOperation current,
    SharedSpendScanReady event,
  ) async {
    if (phase != RequestPhase.scanning ||
        current.session?.handle != event.handle) {
      await _rejectCurrentEvent();
      return;
    }
    phase = RequestPhase.verifying;

    current.selectedStateEpoch++;
    _notify();
    await _completeScanReady(current, handle: event.handle);
  }

  Future<void> _completeScanReady(
    _SharedRequestOperation current, {
    required String handle,
  }) async {
    if (current.completingScanHandle != null) return;
    current.completingScanHandle = handle;
    final generation = _generation;
    final operationId = current.id;
    try {
      await _hiddenFrame();
      while (!_disposed &&
          identical(_operation, current) &&
          current.cleanup == null &&
          !_active) {
        await (_resume ??= Completer<void>()).future;
      }
      if (_disposed ||
          !identical(_operation, current) ||
          _generation != generation ||
          current.id != operationId ||
          current.cleanup != null ||
          !_active ||
          phase != RequestPhase.verifying) {
        return;
      }
      // Both platform implementations may emit the review synchronously from
      // inside this method before its Future reply reaches Dart.
      current.scanHiddenAcknowledgementStarted = true;
      final outcome = await _service.acknowledgeRoundScanHidden(
        current.id,
        handle,
      );
      // The RPC can finish under the privacy cover. Keep this exact result
      // until resume; closing or replacement still revokes its owner.
      while (!_disposed &&
          identical(_operation, current) &&
          _generation == generation &&
          current.id == operationId &&
          current.cleanup == null &&
          phase == RequestPhase.verifying &&
          !_active) {
        await (_resume ??= Completer<void>()).future;
      }
      if (_disposed ||
          !identical(_operation, current) ||
          _generation != generation ||
          current.id != operationId ||
          current.cleanup != null ||
          !_active ||
          phase != RequestPhase.verifying) {
        return;
      }

      switch (outcome) {
        case SharedRoundReviewed(:final ready, :final replaced):
          if (replaced) {
            if (!current.stagedFinalCandidate ||
                !current.canonicalRound ||
                !current.retainedOwner ||
                current.id == ready.id) {
              throw const NativeFailure('invalid_shared_spend_event');
            }
            // A native-validated round zero replaces the prior operation.
          } else if (current.stagedFinalCandidate) {
            throw const NativeFailure('invalid_shared_spend_event');
          }
          current.stagedFinalCandidate = false;
          current.canonicalRound = true;
          current.id = ready.id;
          _acceptReview(current, ready);
        case SharedRoundReplay(:final response):
          if (current.stagedFinalCandidate) {
            if (!current.retainedOwner ||
                current.retainedResponseIsSigningRound == null ||
                current.id != response.id) {
              throw const NativeFailure('invalid_shared_spend_response');
            }
          }
          current.stagedFinalCandidate = false;
          if (current.id != response.id) {
            current.unconfirmedMessage = unconfirmedResponseMessage;
          }
          final retainedReview = current.id == response.id
              ? current.responseReview
              : null;
          current.canonicalRound = true;
          current.id = response.id;
          _publishResponse(
            current,
            response,
            generation: generation,
            operationId: response.id,
            review: retainedReview,
          );
      }
    } catch (failure) {
      if (!_disposed &&
          _generation == generation &&
          current.cleanup == null &&
          identical(_operation, current)) {
        if (failure is NativeFailure) {
          _recordVisibleFailure(failure);
        } else {
          _recordFailure(failure);
        }
        await close(message: _failureMessage(failure));
      }
    }
  }

  void _acceptReview(
    _SharedRequestOperation current,
    SharedRoundReviewReady event,
  ) {
    if (phase != RequestPhase.verifying ||
        !current.scanHiddenAcknowledgementStarted ||
        event.network != _expectedNetwork) {
      unawaited(
        close(
          message: event.network != _expectedNetwork
              ? requestNetworkMismatchMessage
              : const ControllerMessage(
                  ControllerMessageCode.requestVerificationRescan,
                ),
        ),
      );
      return;
    }
    current.responseReview = null;
    current.retainedResponseIsSigningRound = null;

    _review = event;
    current.roundBinding = event.binding;
    current.unconfirmedMessage = event.review.isVoting
        ? unconfirmedVotingSignatureMessage
        : unconfirmedResponseMessage;
    current.session = null;
    phase = RequestPhase.reviewing;
    _notify();
  }

  Future<void> _rejectCurrentEvent() => close(
    message: const ControllerMessage(
      ControllerMessageCode.requestVerificationRescan,
    ),
  );

  void _publishResponse(
    _SharedRequestOperation current,
    SharedSpendResponse pending, {
    required int generation,
    required String operationId,
    SharedReviewReady? review,
  }) {
    if (!_matchesResponseAuthority(
          current,
          pending,
          generation: generation,
          operationId: operationId,
          allowClosing: false,
        ) ||
        !_active) {
      throw const NativeFailure('invalid_shared_spend_response');
    }

    final presentedReview = review ?? _review;
    current.responseReview = presentedReview;
    current.retainedResponseIsSigningRound = pending.isSigningRound;
    current.finishResult = pending;
    current.displayId = pending.displayId;
    current.roundBinding = null;
    current.retainedOwner = true;
    current.session = null;
    _review = presentedReview;
    _response = pending;
    _responseCompletedNormally = false;
    _responseSource?.close();
    _responseSource = SharedResponseFrameSource(
      service: _service,
      response: pending,
    );
    phase = RequestPhase.responded;
    _notify();
  }

  bool _matchesResponseAuthority(
    _SharedRequestOperation current,
    SharedSpendResponse pending, {
    required int generation,
    required String operationId,
    required bool allowClosing,
  }) =>
      !_disposed &&
      identical(_operation, current) &&
      current.id == operationId &&
      pending.id == operationId &&
      (allowClosing || current.cleanup == null) &&
      (_generation == generation ||
          (allowClosing &&
              current.cleanup != null &&
              current.cleanupGeneration == generation + 1));

  Future<void> approve() async {
    final current = _operation;
    final frozen = _review;
    if (!canApprove || current == null || frozen == null) return;

    final generation = _generation;
    final operationId = current.id;
    final presentation = _approvalPresentation = Completer<void>();

    phase = RequestPhase.authorizing;
    message = null;
    // Native independently bounds authentication and signing work.
    _notify();

    try {
      current.readReturn = ProtectedReadReturn.pending;
      final raw = _service.finish(operationId, frozen.binding);
      current.finishRpc = raw;
      unawaited(
        raw.then<void>(
          (pending) {
            if (!_matchesResponseAuthority(
              current,
              pending,
              generation: generation,
              operationId: operationId,
              allowClosing: true,
            )) {
              return;
            }
            _recordProtectedReadReturn(current);
            current.finishResult = pending;
            current.displayId = pending.displayId;
            if (current.cleanup != null) _markUnconfirmedResponse(current);
          },
          onError: (Object failure, StackTrace stackTrace) {
            _recordProtectedReadReturn(current, failure: failure);
            unawaited(_lateFailure(current, failure));
          },
        ),
      );
      final outcome = await Future.any<_FinishOutcome>([
        raw.then<_FinishOutcome>(
          _FinishCompleted.new,
          onError: (Object failure, StackTrace stackTrace) =>
              _FinishFailed(failure, stackTrace),
        ),
        current.cleanupStarted.future.then<_FinishOutcome>(
          (_) => const _FinishClosing(),
        ),
      ]);
      if (outcome is _FinishClosing) return;
      if (outcome case _FinishFailed(:final failure, :final stackTrace)) {
        Error.throwWithStackTrace(failure, stackTrace);
      }
      final pending = (outcome as _FinishCompleted).response;
      if (current.cleanup != null) {
        _markUnconfirmedResponse(current);
        return;
      }
      while (!_disposed &&
          identical(_operation, current) &&
          current.cleanup == null &&
          !_active) {
        await (_resume ??= Completer<void>()).future;
      }
      if (_disposed ||
          !identical(_operation, current) ||
          current.cleanup != null) {
        _markUnconfirmedResponse(current);
        return;
      }
      if (!identical(_review, frozen) ||
          !_matchesResponseAuthority(
            current,
            pending,
            generation: generation,
            operationId: operationId,
            allowClosing: false,
          )) {
        throw const NativeFailure('invalid_shared_spend_response');
      }

      _publishResponse(
        current,
        pending,
        generation: generation,
        operationId: operationId,
      );
    } catch (failure) {
      _recordProtectedReadReturn(current, failure: failure);
      if (current.cleanup != null) {
        await _lateFailure(current, failure);
        return;
      }
      if (identical(_operation, current)) {
        final approvalCancelled =
            failure is NativeFailure && failure.code == 'cancelled';
        if (approvalCancelled &&
            identical(_review, frozen) &&
            current.cleanup == null) {
          _approvalAttempt++;
          phase = RequestPhase.reviewing;
          message = null;
          _notify();
          return;
        }
        _recordFailure(failure);
        await close(message: _failureMessage(failure, signing: true));
      }
    } finally {
      if (!presentation.isCompleted) presentation.complete();
      if (identical(_approvalPresentation, presentation)) {
        _approvalPresentation = null;
      }
    }
  }

  /// Conceals a response while this request screen retains its native owner.
  /// A verified non-final round can continue from this state. Leaving the
  /// request flow uses [finishResponsePresentation] for terminal cleanup.
  Future<void> hideResponse({bool completedNormally = false}) async {
    final current = _operation;
    final shown = _response;
    if (_disposed ||
        current == null ||
        current.cleanup != null ||
        phase != RequestPhase.responded ||
        shown == null) {
      return;
    }
    if (completedNormally) {
      _hasUnconfirmedResponse = false;
      _unconfirmedMessage = unconfirmedResponseMessage;
      _responseCompletedNormally = true;
    } else {
      _markUnconfirmedResponse(current);
    }

    _response = null;
    _review = null;
    _responseSource?.close();
    _responseSource = null;
    current.session = null;
    current.finishRpc = null;
    current.finishResult = null;
    current.displayId = null;
    phase = RequestPhase.idle;
    _notify();
    try {
      await _service.concealResponse(current.id, shown.displayId);
    } catch (failure) {
      _recordFailure(failure);
      await close(message: _failureMessage(failure));
    }
  }

  Future<void> responsePresentationUnavailable({
    required String operationId,
    required String displayId,
    required ResponseFailureBoundary boundary,
    required NativeFailure failure,
  }) {
    final current = _operation;
    final shown = _response;
    if (_disposed ||
        current == null ||
        current.cleanup != null ||
        phase != RequestPhase.responded ||
        shown == null ||
        current.id != operationId ||
        shown.id != operationId ||
        shown.displayId != displayId) {
      return Future<void>.value();
    }
    _recordFailure(failure);
    _responseFailureBoundary = boundary;
    _responseFailureCode = _boundedResponseFailureCode(failure.code);
    return close(
      message: const ControllerMessage(ControllerMessageCode.responseHidden),
    );
  }

  Future<PrivateCloseOutcome> finishResponsePresentation({
    bool completedNormally = false,
  }) async {
    await hideResponse(completedNormally: completedNormally);
    return closePresentation(terminal: true);
  }

  /// Reopens a concealed response within its exchange, before Done.
  Future<void> redisplayResponse() async {
    if (!canRedisplayResponse) return;
    final current = _operation!;
    final generation = _generation;
    final operationId = current.id;
    phase = RequestPhase.verifying;
    _notify();
    try {
      final signingRound = current.retainedResponseIsSigningRound;
      if (signingRound == null) {
        throw const NativeFailure('invalid_shared_spend_response');
      }
      final pending = await _service.redisplayResponse(
        current.id,
        signingRound: signingRound,
      );
      if (_disposed ||
          !identical(_operation, current) ||
          current.cleanup != null ||
          !_active) {
        return;
      }

      if (!_matchesResponseAuthority(
        current,
        pending,
        generation: generation,
        operationId: operationId,
        allowClosing: false,
      )) {
        throw const NativeFailure('invalid_shared_spend_response');
      }
      _publishResponse(
        current,
        pending,
        generation: generation,
        operationId: operationId,
        review: current.responseReview,
      );
    } catch (failure) {
      if (identical(_operation, current) && current.cleanup == null) {
        _recordFailure(failure);
        await close(message: _failureMessage(failure));
      }
    }
  }

  Future<void> close({ControllerMessage? message, bool terminal = false}) {
    final current = _operation;
    if (current?.cleanup case final pending?) {
      if (terminal) current!.terminalCleanup = true;
      return pending;
    }
    if (!terminal &&
        message != null &&
        current?.retainedOwner == true &&
        current?.retainedResponseIsSigningRound != null &&
        _response == null) {
      // A failed successor makes the concealed verified response the recovery
      // surface again. A plain close is user cancellation and deliberately
      // preserves the completed state instead.
      _responseCompletedNormally = false;
    }
    if (!terminal &&
        phase == RequestPhase.idle &&
        current != null &&
        current.canonicalRound &&
        current.retainedOwner &&
        current.session == null &&
        current.roundBinding == null) {
      // A failed successor stage has already retired its request while
      // preserving the accepted prefix or response. Closing that failed
      // request is presentation-only; lifecycle and context exits use the
      // explicit terminal path below to retire the logical owner.
      _settledOutcome = PrivateCloseOutcome.retainedResponse;
      return Future<void>.value();
    }
    if (phase == RequestPhase.responded ||
        _response != null ||
        current?.finishResult != null) {
      _markUnconfirmedResponse(current);
    }
    if (current != null || phase == RequestPhase.permission) ++_generation;
    _wake();
    _inactiveEvent = null;
    _review = null;
    _response = null;
    _responseSource?.close();
    _responseSource = null;
    uniqueFragments = 0;
    expectedFragments = 0;
    this.message = _hasUnconfirmedResponse
        ? unconfirmedResponseMessageForCurrent
        : message;

    if (current == null) {
      _settledOutcome = _cleanupFault || _custodyFault != null
          ? PrivateCloseOutcome.failed
          : PrivateCloseOutcome.released;
      phase = _cleanupFault || _custodyFault != null
          ? RequestPhase.blocked
          : RequestPhase.idle;
      _notify();
      return Future<void>.value();
    }

    final done = Completer<void>();
    current.terminalCleanup = terminal;
    current.cleanup = done.future;
    current.cleanupGeneration = _generation;
    current.cleanupStarted.complete();
    phase = RequestPhase.closing;
    _notify();
    unawaited(Future<void>.microtask(() => _cleanup(current, done)));
    return done.future;
  }

  Future<PrivateCloseOutcome> closePresentation({bool terminal = false}) async {
    await close(terminal: terminal);
    final outcome = _settledOutcome;
    if (outcome != null) return outcome;
    _cleanupFault = true;
    return PrivateCloseOutcome.failed;
  }

  Future<void> _cleanup(
    _SharedRequestOperation current,
    Completer<void> done,
  ) async {
    var failed = false;
    var retainOwner = false;
    var terminalAttempted = false;
    try {
      final session = current.session;
      final roundBinding = current.roundBinding;
      if (current.terminalCleanup) {
        terminalAttempted = true;
        await _service.terminate(current.id);
      } else if (session != null) {
        await _service.cancel(current.id, handle: session.handle);
        retainOwner = current.canonicalRound && current.retainedOwner;
      } else if (current.canonicalRound &&
          !current.terminalCleanup &&
          roundBinding != null) {
        retainOwner = await _service.cancelReview(current.id, roundBinding);
      } else if (current.canonicalRound) {
        await _service.terminate(current.id);
      } else {
        await _service.cancel(current.id);
      }
    } catch (_) {
      failed = true;
    }
    try {
      await _hiddenFrame();
    } catch (_) {
      failed = true;
    }

    // Native cancellation can deliberately suppress the pending finish reply.
    // The frame wait above gives an already-issued reply a chance to publish
    // its display ID, but cleanup never waits on that potentially silent RPC.
    if (current.finishRpc != null) await Future<void>.delayed(Duration.zero);
    if (current.finishResult != null) _markUnconfirmedResponse(current);

    if (current.selectedPresentation) {
      try {
        await _confirmSelectedPresentation(current);
      } catch (_) {
        failed = true;
      }
    }

    // A terminal close can arrive while a nonterminal stage or review
    // cancellation is awaiting native cleanup. Retire the exact logical owner
    // before publishing any retained-owner state.
    if (current.terminalCleanup) {
      retainOwner = false;
      if (!terminalAttempted) {
        terminalAttempted = true;
        try {
          await _service.terminate(current.id);
        } catch (_) {
          failed = true;
        }
      }
    }
    if (failed) _cleanupFault = true;
    if (identical(_operation, current)) {
      _operation = !failed && retainOwner
          ? (_SharedRequestOperation(current.id)
              ..canonicalRound = true
              ..retainedOwner = true
              ..responseReview = current.responseReview
              ..unconfirmedMessage = current.unconfirmedMessage
              ..retainedResponseIsSigningRound =
                  current.retainedResponseIsSigningRound)
          : null;
    }
    _custodyFault ??= current.terminalFault;
    phase = _cleanupFault || _custodyFault != null
        ? RequestPhase.blocked
        : RequestPhase.idle;
    if (_cleanupFault) {
      message = cleanupMessage;
    } else if (_hasUnconfirmedResponse) {
      message = unconfirmedResponseMessageForCurrent;
    } else if (_custodyFault != null) {
      message = walletAccessMessage;
    }
    _recordProtectedReadReturn(current);
    _settledOutcome = _cleanupFault || _custodyFault != null
        ? PrivateCloseOutcome.failed
        : _operation == null
        ? PrivateCloseOutcome.released
        : PrivateCloseOutcome.retainedResponse;
    _notify();
    done.complete();
  }

  void _recordProtectedReadReturn(
    _SharedRequestOperation current, {
    Object? failure,
  }) {
    if (_disposed ||
        current.readReturn != ProtectedReadReturn.pending ||
        (!identical(_operation, current) &&
            current.cleanupGeneration != _generation)) {
      return;
    }
    current.readReturn =
        failure is NativeFailure && NativeFailureInfo(failure).deferred
        ? ProtectedReadReturn.notAdmitted
        : ProtectedReadReturn.returned;
    if (current.readReturn == ProtectedReadReturn.returned) {
      ++_protectedReadSerial;
    }
  }

  void _markUnconfirmedResponse(_SharedRequestOperation? current) {
    if (!_hasUnconfirmedResponse ||
        current?.unconfirmedAttentionIssued == false) {
      _unconfirmedAttentionOccurrence = Object();
    }
    current?.unconfirmedAttentionIssued = true;
    _hasUnconfirmedResponse = true;
    _responseCompletedNormally = false;
    if (current != null) _unconfirmedMessage = current.unconfirmedMessage;
  }

  void _recordFailure(Object failure) {
    if (failure is NativeFailure) {
      if (BiometricPolicyChange.fromCode(failure.code) != null) {
        if (BiometricPolicyChange.fromCode(_responseFailureCode ?? '') ==
            null) {
          ++_biometricPolicyChangeSerial;
        }
        _responseFailureCode = failure.code;
        _supportDiagnostic = null;
        return;
      }
      _supportDiagnostic ??= failure.diagnostic;
      _responseFailureCode ??= _boundedResponseFailureCode(failure.code);
    }
    if (failure is CustodyFault) _custodyFault ??= failure;
    if (failure is NativeFailure && failure.code == 'storage') {
      _cleanupFault = true;
    }
  }

  void _recordVisibleFailure(NativeFailure failure) {
    _recordFailure(failure);
    _supportDiagnostic = failure.diagnostic;
    _responseFailureCode = _boundedResponseFailureCode(failure.code);
  }

  String _boundedResponseFailureCode(String code) =>
      _responseFailureCodes.contains(code) ? code : 'response_unavailable';

  Future<void> _lateFailure(
    _SharedRequestOperation current,
    Object failure,
  ) async {
    if (_disposed ||
        current.cleanupGeneration != _generation ||
        (failure is! CustodyFault && !current.awaitingNativeFailure)) {
      return;
    }
    if (failure is CustodyFault) current.terminalFault ??= failure;
    await current.cleanup;
    if (_disposed ||
        _operation != null ||
        current.cleanupGeneration != _generation) {
      return;
    }
    if (current.revokedWhileSigning &&
        failure is NativeFailure &&
        BiometricPolicyChange.fromCode(failure.code) != null) {
      _recordFailure(failure);
    }
    _custodyFault ??= current.terminalFault;
    if (failure is NativeFailure &&
        failure is! CustodyFault &&
        failure.code == 'storage') {
      _cleanupFault = true;
    }
    phase = _cleanupFault || _custodyFault != null
        ? RequestPhase.blocked
        : RequestPhase.idle;
    message = _cleanupFault
        ? cleanupMessage
        : _custodyFault != null
        ? walletAccessMessage
        : current.revokedWhileSigning
        ? _failureMessage(failure, signing: true)
        : const ControllerMessage(ControllerMessageCode.requestClosed);
    _notify();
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
    NativeFailure(code: 'expired') => expiredMessage,
    NativeFailure(code: 'denied') =>
      signing
          ? const ControllerMessage(ControllerMessageCode.signingNotApproved)
          : const ControllerMessage(ControllerMessageCode.requestNotApproved),
    NativeFailure(code: 'cancelled') =>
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
      quantumStorageNotOwnedMessage,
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
          VaultNativeStatus.unsupportedVersion,
        ) =>
      const ControllerMessage(ControllerMessageCode.unsupportedRequestVersion),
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
          VaultNativeStatus.pqTransparentSigningDisabled,
        ) =>
      pqTransparentSigningDisabledMessage,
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
  void acceptVerifiedWalletLock() {
    if (!canAcceptVerifiedRetirement) {
      throw const NativeFailure('vault_storage');
    }
    ++_generation;
    _hasUnconfirmedResponse = false;
    _unconfirmedMessage = unconfirmedResponseMessage;
    _responseCompletedNormally = false;
    _review = null;
    _response = null;
    _responseSource?.close();
    _responseSource = null;
    _supportDiagnostic = null;
    _responseFailureBoundary = null;
    _responseFailureCode = null;
    _inactiveEvent = null;
    uniqueFragments = 0;
    expectedFragments = 0;
    message = null;
    phase = _custodyFault == null ? RequestPhase.idle : RequestPhase.blocked;
    _notify();
  }

  void onLifecycle(
    AppLifecycleState state, {
    bool preservePermissionPrompt = false,
  }) {
    final current = _operation;
    _active = state == AppLifecycleState.resumed;
    if (_active) {
      _wake();

      final deferred = _inactiveEvent;
      _inactiveEvent = null;
      if (deferred != null) {
        scheduleMicrotask(() => _acceptEvent(deferred));
      }
      _notify();
    } else if (state == AppLifecycleState.inactive &&
        current?.presentationPending == true &&
        current!.cleanup == null) {
      // Native concealment discards the incomplete handoff association.
      // Retire this incomplete presentation before another review can begin.
      _recordVisibleFailure(const NativeFailure('inactive'));
      unawaited(
        close(
          message: const ControllerMessage(ControllerMessageCode.requestClosed),
        ),
      );
    } else if (state == AppLifecycleState.inactive) {
      // A transient system interruption keeps the exact native owner. The
      // app-level privacy cover hides its contents until resume.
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
