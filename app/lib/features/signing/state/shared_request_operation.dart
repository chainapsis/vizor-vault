part of 'shared_request_controller.dart';

final class _SharedRequestOperation {
  bool unconfirmedAttentionIssued = false;

  _SharedRequestOperation(this.id, {this.selectedScanHandle});

  String id;
  final String? selectedScanHandle;
  final cleanupStarted = Completer<void>();
  SharedSpendScanSession? session;
  bool replacementCandidate = false;
  bool scanHiddenAcknowledgementStarted = false;
  Future<SharedSpendResponse>? finishRpc;
  SharedSpendResponse? finishResult;
  String? displayId;
  Future<void>? cleanup;
  int? cleanupGeneration;
  bool cleanupDelayed = false;
  bool concealPending = false;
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
  bool preserveConcealedResponse = false;
  SharedRoundBinding? roundBinding;
  ResponseRetention retention = const NoRetention();
  ControllerMessage unconfirmedMessage =
      SharedRequestController.unconfirmedResponseMessage;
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
