import '../../../core/native/native_client.dart';
import '../../../core/native/private_operation.dart';
import '../../../core/qr/qr_lifetime.dart';
import '../../address_check/state/address_controller.dart';
import '../../signing/state/shared_request_controller.dart';
import '../native/unified_scan_client.dart';
import 'unified_scan_controller.dart';

final class _PreparedScanSelection implements PreparedUnifiedSelection {
  const _PreparedScanSelection({
    required this.selectedHandle,
    required this._acceptsSelectedState,
    required this._selectedStateEpoch,
    required this._preserveSelectedTerminalCause,
    required this._applySelectedState,
    required this._commit,
    required this._cleanup,
  });

  @override
  final String selectedHandle;
  final bool Function() _acceptsSelectedState;
  final int Function() _selectedStateEpoch;
  final void Function(SelectedScanSnapshot state)
  _preserveSelectedTerminalCause;
  final String? Function(SelectedScanSnapshot state) _applySelectedState;
  final void Function(QrLifetime maximumLifetime) _commit;
  final Future<PrivateCloseOutcome> Function(NativeFailure? failure) _cleanup;

  @override
  bool get acceptsSelectedState => _acceptsSelectedState();

  @override
  int get selectedStateEpoch => _selectedStateEpoch();

  @override
  void preserveSelectedTerminalCause(SelectedScanSnapshot state) =>
      _preserveSelectedTerminalCause(state);

  @override
  String? applySelectedState(SelectedScanSnapshot state) =>
      _applySelectedState(state);

  @override
  void commit(QrLifetime maximumLifetime) => _commit(maximumLifetime);

  @override
  Future<PrivateCloseOutcome> cleanup({NativeFailure? failure}) =>
      _cleanup(failure);
}

/// App-owned effects captured once at the beginning of an exact close attempt.
/// These callbacks retain the original lease, navigation epoch and route; they
/// do not grant admission or replace native cleanup.
final class ScanCloseAttempt {
  const ScanCloseAttempt({
    required this.settle,
    required this.isCurrent,
    required this.failed,
    required this.closeRoute,
    required this.publish,
    required this.drain,
  });
  final void Function(PrivateCloseOutcome outcome) settle;
  final bool Function() isCurrent;
  final void Function() failed;
  final void Function() closeRoute;
  final void Function() publish;
  final Future<void> Function() drain;
}

enum ScanSettlement { none, cleanupFailed, released, contextRefused }

/// Joins existing child owners to App admission and presentation effects.
/// The scan engine still owns native delivery, deadlines and reconciliation;
/// AppController still owns lease authority, lifecycle and route publication.
final class ScanHandoffOwner {
  ScanHandoffOwner({
    required this.requests,
    required this.addresses,
    required this._acknowledgePresentation,
    required this._terminalFailure,
    required this._clearTerminalFailure,
  });

  final SharedRequestController requests;
  final AddressController addresses;
  final Future<void> Function(UnifiedScanSelection) _acknowledgePresentation;
  final UnifiedScanFailureNotice? Function() _terminalFailure;
  final void Function() _clearTerminalFailure;
  Object? _exitPresentationRoute;
  UnifiedScanFailureNotice? _failureNotice;
  UnifiedScanFailureNotice? get failureNotice => _failureNotice;

  bool suppressesAutomaticExit(Object route) => _exitPresentationRoute == route;

  void clearFailure() {
    _failureNotice = null;
    _clearTerminalFailure();
  }

  ScanSettlement observeSettlement(
    PrivateCloseOutcome outcome, {
    required bool onScanRoute,
  }) {
    if (outcome == PrivateCloseOutcome.failed) {
      clearFailure();
      return ScanSettlement.cleanupFailed;
    }
    if (outcome != PrivateCloseOutcome.released || !onScanRoute) {
      return ScanSettlement.none;
    }
    _failureNotice = _terminalFailure();
    return const {
          'cancelled',
          'inactive',
          'unavailable',
        }.contains(_failureNotice?.supportCode)
        ? ScanSettlement.contextRefused
        : ScanSettlement.released;
  }

  PreparedUnifiedSelection prepareSelection(
    UnifiedScanSelection selection, {
    required void Function(PrivateOperationKind kind) transfer,
    required void Function() onCommitted,
  }) {
    return switch (selection) {
      UnifiedRequestSelection(
        :final session,
        :final requestState,
        :final progress,
      ) =>
        () {
          final adoption = requests.prepareUnifiedSelection(
            session,
            requestState,
            progress,
            confirmPresentation: () => _acknowledgePresentation(selection),
          );
          return _PreparedScanSelection(
            selectedHandle: session.handle,
            acceptsSelectedState: () =>
                requests.acceptsUnifiedSelectedState(adoption),
            selectedStateEpoch: () =>
                requests.unifiedSelectedStateEpoch(adoption),
            preserveSelectedTerminalCause: (state) =>
                requests.preserveUnifiedSelectedTerminalCause(adoption, state),
            applySelectedState: (state) =>
                requests.applyUnifiedSelectedState(adoption, state),
            commit: (maximumLifetime) {
              final preparedCommit = requests.prepareUnifiedSelectionCommit(
                adoption,
                maximumLifetime,
              );
              transfer(PrivateOperationKind.request);
              requests.commitUnifiedSelection(preparedCommit);
              onCommitted();
            },
            cleanup: (failure) =>
                requests.closeUnifiedSelection(adoption, failure: failure),
          );
        }(),
      UnifiedAddressSelection(:final session) => () {
        final adoption = addresses.prepareUnifiedSelection(
          session,
          confirmPresentation: () => _acknowledgePresentation(selection),
        );
        return _PreparedScanSelection(
          selectedHandle: session.handle,
          acceptsSelectedState: () => false,
          selectedStateEpoch: () => 0,
          preserveSelectedTerminalCause: (_) =>
              throw const NativeFailure('invalid_unified_scan_selection'),
          applySelectedState: (_) =>
              throw const NativeFailure('invalid_unified_scan_selection'),
          commit: (maximumLifetime) {
            final preparedCommit = addresses.prepareUnifiedSelectionCommit(
              adoption,
              maximumLifetime,
            );
            transfer(PrivateOperationKind.address);
            addresses.commitUnifiedSelection(preparedCommit);
            onCommitted();
          },
          cleanup: (_) => addresses.closePresentation(),
        );
      }(),
    };
  }

  Future<void> closeUnified({
    required Object route,
    required ScanCloseAttempt Function() beginClose,
    required Future<void> Function(Future<void> Function()) awaitExit,
    required Future<PrivateCloseOutcome> Function() closePresentation,
    Future<void> Function()? afterHidden,
  }) async {
    if (afterHidden != null) _exitPresentationRoute = route;
    try {
      final attempt = beginClose();
      final outcome = await closePresentation();
      await _finishClose(
        attempt,
        outcome,
        awaitExit: awaitExit,
        afterHidden: afterHidden,
      );
    } finally {
      if (_exitPresentationRoute == route) _exitPresentationRoute = null;
    }
  }

  Future<void> closeRequest({
    required ScanCloseAttempt Function() beginClose,
    required Future<void> Function(Future<void> Function()) awaitExit,
    Future<void> Function()? afterHidden,
  }) async {
    final attempt = beginClose();
    final outcome = await requests.closePresentation(terminal: true);
    await _finishClose(
      attempt,
      outcome,
      awaitExit: awaitExit,
      afterHidden: afterHidden,
    );
  }

  Future<void> closeAddress({
    required ScanCloseAttempt Function() beginClose,
  }) async {
    final attempt = beginClose();
    final outcome = await addresses.closePresentation();
    await _finishClose(attempt, outcome);
  }

  Future<void> _finishClose(
    ScanCloseAttempt attempt,
    PrivateCloseOutcome outcome, {
    Future<void> Function(Future<void> Function())? awaitExit,
    Future<void> Function()? afterHidden,
  }) async {
    attempt.settle(outcome);
    if (!attempt.isCurrent()) return;
    if (outcome == PrivateCloseOutcome.failed) {
      attempt.failed();
    } else {
      // Native cleanup and hidden ACK have completed before presentation.
      if (afterHidden != null) {
        await awaitExit!(afterHidden);
        if (!attempt.isCurrent()) return;
      }
      attempt.closeRoute();
    }
    attempt.publish();
    await attempt.drain();
  }
}
