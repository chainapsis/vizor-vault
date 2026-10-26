import 'dart:async';

import 'package:vault/data/qr_lifetime.dart';
import 'package:vault/data/unified_scan_service.dart';

final class RecordingUnifiedScanService implements UnifiedScanService {
  RecordingUnifiedScanService({
    this.selectionKind = 'request',
    this.requestState = 'scanning',
    this.timed = true,
  });

  final String selectionKind;
  final String requestState;
  final bool timed;
  final eventsController = StreamController<UnifiedScanEvent>.broadcast(
    sync: true,
  );
  final selectedHintsController =
      StreamController<SelectedScanStateHint>.broadcast(sync: true);
  final privacyController = StreamController<String>.broadcast(sync: true);
  final starts = <String>[];
  final selections = <String>[];
  final presentationAcknowledgements =
      <({String id, String handle, String selection})>[];
  final cancellations = <String>[];
  final cancelledHidden = <String>[];
  Object? cancelFailure;
  Object? selectedReadFailure;
  Completer<void>? selectionReceipt;
  late UnifiedScanSession session;

  Map<String, Object> _lifetime(int milliseconds) => timed
      ? {'kind': 'timed', 'remainingMs': milliseconds}
      : {'kind': 'untimed'};

  UnifiedScanSelection get selected => UnifiedScanSelection.fromReply(
    {
      'version': 1,
      'id': session.id,
      'handle': session.handle,
      'generation': session.generation,
      'selection': selectionKind,
      'session': {
        'version': 1,
        'id': session.id,
        'handle': selectionKind == 'request' ? 'ef' * 32 : 'b' * 64,
        if (selectionKind == 'request') ...{
          'phase': 'scanning',
          'lifetime': _lifetime(110000),
          'stagedFinalCandidate': false,
        } else
          'lifetime': _lifetime(110000),
      },
      if (selectionKind == 'request') 'requestState': requestState,
      if (selectionKind == 'request')
        'progress': {'uniqueFragments': 1, 'expectedFragments': 9},
    },
    session,
    session.lifetime,
  );

  @override
  Stream<UnifiedScanEvent> get events => eventsController.stream;
  @override
  Stream<SelectedScanStateHint> get selectedStateHints =>
      selectedHintsController.stream;

  @override
  Stream<String> get privacyRevocations => privacyController.stream;

  @override
  Future<UnifiedScanSession> start(String id) async {
    starts.add(id);
    return session = UnifiedScanSession.fromReply({
      'version': 1,
      'id': id,
      'handle': 'a' * 64,
      'generation': 1,
      'phase': 'scanning',
      'lifetime': _lifetime(120000),
    }, id);
  }

  void emitCandidate() {
    eventsController.add(
      UnifiedScanEvent.fromNative({
        'version': 1,
        'id': session.id,
        'handle': session.handle,
        'generation': session.generation,
        'phase': 'candidate',
        'result': {'lifetime': _lifetime(115000)},
      }),
    );
  }

  @override
  Future<UnifiedScanSelection> adopt(
    UnifiedScanSession session,
    QrLifetime maximumLifetime,
  ) async => selected;

  @override
  Future<void> acknowledgeSelection(
    UnifiedScanSession session,
    UnifiedScanSelection selection,
  ) async {
    selections.add(selection.selectedHandle);
    await selectionReceipt?.future;
  }

  @override
  Future<void> acknowledgePresentation(UnifiedScanSelection selection) async {
    presentationAcknowledgements.add(switch (selection) {
      UnifiedRequestSelection(:final session) => (
        id: session.id,
        handle: selection.selectedHandle,
        selection: 'request',
      ),
      UnifiedAddressSelection(:final session) => (
        id: session.id,
        handle: selection.selectedHandle,
        selection: 'address',
      ),
    });
  }

  @override
  Future<SelectedScanState> readSelectedState(
    UnifiedRequestSelection selection,
  ) async {
    if (selectedReadFailure case final failure?) throw failure;
    return SelectedScanState.fromReply({
      'version': 1,
      'id': selection.session.id,
      'handle': selection.selectedHandle,
      'status': 'snapshot',
      'revision': 1,
      'phase': requestState,
      'consumed': false,
      'progress': {'uniqueFragments': 1, 'expectedFragments': 9},
      'lifetime': _lifetime(100000),
    }, selection);
  }

  void emitSelectedHint([int revision = 2]) {
    selectedHintsController.add(
      SelectedScanStateHint.fromPlatform({
        'version': 1,
        'id': session.id,
        'handle': selected.selectedHandle,
        'revision': revision,
      })!,
    );
  }

  @override
  Future<SelectedScanConsumeStatus> consumeSelectedState(
    UnifiedRequestSelection selection,
    int revision,
  ) async => SelectedScanConsumeStatus.consumed;

  @override
  Future<void> cancel(UnifiedScanSession session) async {
    cancellations.add(session.id);
    if (cancelFailure case final failure?) throw failure;
  }

  @override
  Future<void> acknowledgeCancelledHidden(UnifiedScanSession session) async {
    cancelledHidden.add(session.id);
  }

  Future<void> dispose() async {
    if (selectionReceipt case final receipt? when !receipt.isCompleted) {
      receipt.complete();
    }
    await eventsController.close();
    await selectedHintsController.close();
    await privacyController.close();
  }
}
