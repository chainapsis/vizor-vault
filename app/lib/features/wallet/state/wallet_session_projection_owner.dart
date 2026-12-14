import 'dart:async';

import '../../../app/storage/vault_problem.dart';
import '../../../core/native/custody_fault.dart';
import '../../../core/native/native_client.dart';
import '../../../core/native/native_outcome.dart';
import '../../../core/native/native_support_diagnostic.dart';
import '../../../core/native/retirement_diagnostic.dart';
import '../../../core/native/session_state.dart';
import '../../../core/wallet/wallet_context.dart';
import '../native/vault_client.dart';

enum WalletEntryState { closed, opened, adding }

/// Fresh coordination facts, never another native session or admission owner.
final class WalletSessionProjectionInputs {
  const WalletSessionProjectionInputs({
    required this.active,
    required this.disposed,
    required this.networkVerified,
    required this.retirementPending,
    required this.setupCleanupFault,
    required this.setupProofPending,
    required this.custodyFault,
    required this.requestCleanupFault,
    required this.addressCleanupFault,
    required this.unifiedCleanupFault,
    required this.retirementDiagnostic,
    required this.phraseFailure,
  });
  final bool active, disposed, networkVerified, retirementPending;
  final bool setupCleanupFault, setupProofPending;
  final bool requestCleanupFault, addressCleanupFault, unifiedCleanupFault;
  final CustodyFault? custodyFault;
  final RetirementDiagnostic? retirementDiagnostic;
  final NativeFailure? phraseFailure;
}

typedef WalletSummaryStamp = ({
  int epoch,
  WalletContextIdentity context,
  String? previousSession,
});

/// Received Dart facts and their publication generations. No native work,
/// credential admission, OS classification, route effects or frame timers.
final class WalletSessionProjectionOwner {
  WalletSessionProjectionOwner(this._observeCoordination);

  final WalletSessionProjectionInputs Function() _observeCoordination;
  WalletSessionProjectionInputs get _inputs => _observeCoordination();
  bool _closed = false;
  SessionState? _session;
  final _sessionChanges = StreamController<SessionState>.broadcast(sync: true);
  WalletEntryState _walletEntryState = WalletEntryState.closed;
  int _walletEntryEpoch = 0;
  int _inventoryEpoch = 0;
  int _completedInventorySerial = 0;
  VaultInventory? _inventory;
  VaultInspectionCode? _inventoryFailure;
  NativeSupportDiagnostic? _inventoryDiagnostic;
  WalletEntryInspectionFailure? _entryInspectionFailure;
  bool _inventoryContextIsEntry = false;
  bool _inventoryRequiresAuthentication = false;
  bool _inventoryBusy = false;
  String? _establishedProfile;
  bool _establishedInventoryFault = false;
  ({int number, int count})? _walletSummary;

  SessionState? get session => _session;
  int get sessionRevision => _session?.revision ?? 0;
  WalletContextIdentity get context =>
      _session?.context ?? const WalletContextIdentity.unavailable();
  WalletContextIdentity? get selectedContext =>
      context.available ? context : null;
  Stream<SessionState> get sessionChanges => _sessionChanges.stream;
  WalletEntryState get entryState => _walletEntryState;
  int get walletEpoch => _walletEntryEpoch;
  int get inventoryEpoch => _inventoryEpoch;
  int get completedObservationSerial => _completedInventorySerial;
  VaultInventory? get inventory => _inventory;
  VaultInspectionCode? get inventoryFailure => _inventoryFailure;
  NativeSupportDiagnostic? get inventoryDiagnostic => _inventoryDiagnostic;
  WalletEntryInspectionFailure? get entryInspectionFailure =>
      _entryInspectionFailure;
  bool get inventoryContextIsEntry => _inventoryContextIsEntry;
  bool get requiresAuthentication => _inventoryRequiresAuthentication;
  bool get inventoryBusy => _inventoryBusy;
  String? get establishedProfile => _establishedProfile;
  bool get establishedInventoryFault => _establishedInventoryFault;
  int? get selectedWalletNumber => _walletSummary?.number;
  int? get savedWalletCount => _walletSummary?.count;
  bool get _selectionDraining =>
      _session?.selection == SessionSelection.locking;
  bool get _sessionLockFailed => _session?.lockFailed == true;
  bool get _privacyUnavailable => _session?.storageFault == true;
  bool get selectionDraining => _selectionDraining;
  bool get sessionLockFailed => _sessionLockFailed;
  bool get privacyUnavailable => _privacyUnavailable;

  ({SessionState? previous, SessionState current})? adoptSession(
    SessionState state,
  ) {
    if (_closed || _inputs.disposed || state.revision <= sessionRevision) {
      return null;
    }
    final previous = _session;
    _session = state;
    _sessionChanges.add(state);
    return (previous: previous, current: state);
  }

  int beginObservation() {
    final epoch = ++_inventoryEpoch;
    _inventoryBusy = true;
    return epoch;
  }

  int invalidateObservation() => ++_inventoryEpoch;
  void finishObservationBusy() => _inventoryBusy = false;
  void markObservationCompleted() => ++_completedInventorySerial;
  void clearEntryInspectionDiagnostics() {
    _entryInspectionFailure = null;
    _inventoryFailure = null;
    _inventoryDiagnostic = null;
  }

  void clearEntryInspectionFailure() => _entryInspectionFailure = null;
  void clearInventoryDiagnostic() => _inventoryDiagnostic = null;
  void recordEntryInspectionFailure(NativeFailure failure) {
    _entryInspectionFailure = WalletEntryInspectionFailure.fromNative(failure);
  }

  void recordOpenedEntry(VaultEntryOpened result) {
    _walletEntryState = WalletEntryState.opened;
  }

  void recordEntryClosed() => _walletEntryState = WalletEntryState.closed;
  void recordAddition() => _walletEntryState = WalletEntryState.adding;
  void retireEntry() {
    _walletEntryState = WalletEntryState.closed;
    ++_walletEntryEpoch;
  }

  void requireAuthentication() => _inventoryRequiresAuthentication = true;
  void clearAuthenticationRequirement() =>
      _inventoryRequiresAuthentication = false;
  void recordInventoryObservation(VaultInventory? inventory) {
    if (!_closed) _inventory = inventory;
  }

  void clearInventory() => _inventory = null;
  void recordEstablishedProfile(String? profile) =>
      _establishedProfile = profile;
  void recordEstablishedMismatch() => _establishedInventoryFault = true;
  void clearEstablishedMismatch() => _establishedInventoryFault = false;
  void clearEstablishedObservation() {
    _establishedProfile = null;
    _establishedInventoryFault = false;
  }

  void discardSummary() => _walletSummary = null;

  void recordObservationDiagnostics({
    required bool entryRequested,
    required NativeFailure? settledFailure,
    required VaultInventory? settledInventory,
    required VaultInspectionCode? failureCode,
    required NativeSupportDiagnostic? failureDiagnostic,
  }) {
    final protectedFailure = settledFailure is CustodyFault;
    if (entryRequested) {
      _inventoryContextIsEntry = true;
      _inventoryFailure = null;
      _inventoryDiagnostic = null;
      if (settledFailure != null) {
        _entryInspectionFailure = WalletEntryInspectionFailure.fromNative(
          settledFailure,
        );
      } else if (settledInventory?.inspectionCode != null &&
          settledInventory?.state != VaultState.locked) {
        _entryInspectionFailure = WalletEntryInspectionFailure.fromObservation(
          settledInventory!,
        );
      }
    } else if (protectedFailure && _entryInspectionFailure == null) {
      _inventoryContextIsEntry = true;
      _inventoryFailure = null;
      _inventoryDiagnostic = null;
      _entryInspectionFailure = WalletEntryInspectionFailure.fromNative(
        settledFailure,
      );
    } else {
      _inventoryContextIsEntry = false;
      _inventoryFailure = failureCode;
      _inventoryDiagnostic = failureDiagnostic;
    }
    if (const {
          VaultInspectionCode.inspectionCancelled,
          VaultInspectionCode.inspectionDenied,
          VaultInspectionCode.inspectionExpired,
        }.contains(failureCode) ||
        settledInventory?.inspectionCode ==
            VaultInspectionCode.iosInteractionRequired) {
      _inventoryRequiresAuthentication = true;
    } else if (settledInventory != null &&
        settledInventory.state != VaultState.unavailable) {
      _inventoryRequiresAuthentication = false;
    }
  }

  WalletSummaryStamp captureSummaryStamp(String? previousSession) => (
    epoch: _walletEntryEpoch,
    context: context,
    previousSession: previousSession,
  );
  bool publishSummary(
    WalletSummaryStamp stamp, {
    required String session,
    required String? latestSession,
    required ({int number, int count}) summary,
  }) {
    if (!_closed &&
        !_inputs.disposed &&
        _inputs.active &&
        hasLockedVault &&
        stamp.epoch == _walletEntryEpoch &&
        stamp.context == context &&
        session == latestSession &&
        (_walletSummary != summary || stamp.previousSession != session)) {
      _walletSummary = summary;
      return true;
    }
    return false;
  }

  bool get hasLockedVault =>
      _walletEntryState == WalletEntryState.opened &&
      !_selectionDraining &&
      _inputs.networkVerified &&
      !_inputs.retirementPending &&
      !_inputs.setupCleanupFault &&
      _inputs.custodyFault == null &&
      !_inputs.requestCleanupFault &&
      !_inputs.addressCleanupFault &&
      !_inputs.unifiedCleanupFault &&
      !_inputs.setupProofPending &&
      _inventory?.state == VaultState.locked &&
      (_establishedProfile == null ||
          _inventory?.profile == _establishedProfile);
  VaultProblem get storageProblem {
    final entryInspection = _entryInspectionFailure;
    final currentInspectionCode = _inventoryContextIsEntry
        ? null
        : _inventoryFailure ?? _inventory?.inspectionCode;
    final classificationCode =
        currentInspectionCode ?? entryInspection?.classificationCode;
    final primaryPhraseCode = _phraseSupportCode(_inputs.phraseFailure?.code);
    final primaryPhraseDiagnostic = _inputs.phraseFailure?.diagnostic;
    if (_selectionDraining ||
        _privacyUnavailable ||
        _sessionLockFailed ||
        _inputs.setupCleanupFault ||
        _inputs.requestCleanupFault ||
        _inputs.addressCleanupFault) {
      return VaultProblem.cleanup(
        custodyFault: _inputs.custodyFault,
        retirementDiagnostic: _inputs.retirementDiagnostic,
        inspectionCode: currentInspectionCode,
        entryInspectionCode: entryInspection?.supportCode,
        entryInspectionDiagnostic: entryInspection?.diagnostic,
        primaryPhraseCode: primaryPhraseCode,
        primaryPhraseDiagnostic: primaryPhraseDiagnostic,
        inventoryDiagnostic: _inventoryDiagnostic,
      );
    }
    if (_inputs.custodyFault case final fault?) {
      return VaultProblem.custody(
        fault.kind,
        custodyFault: fault,
        inspectionCode: currentInspectionCode,
        entryInspectionCode: entryInspection?.supportCode,
        entryInspectionDiagnostic: entryInspection?.diagnostic,
        primaryPhraseCode: primaryPhraseCode,
        primaryPhraseDiagnostic: primaryPhraseDiagnostic,
        inventoryDiagnostic: _inventoryDiagnostic,
      );
    }
    if (classificationCode == VaultInspectionCode.networkMismatch) {
      return VaultProblem.observation(
        VaultProblemKind.networkMismatch,
        inspectionCode: currentInspectionCode,
        entryInspectionCode: entryInspection?.supportCode,
        entryInspectionDiagnostic: entryInspection?.diagnostic,
        primaryPhraseCode: primaryPhraseCode,
        primaryPhraseDiagnostic: primaryPhraseDiagnostic,
        inventoryDiagnostic: _inventoryDiagnostic,
      );
    }
    if (_inputs.setupProofPending) {
      return VaultProblem.observation(
        VaultProblemKind.setupUnverified,
        inspectionCode: currentInspectionCode,
        entryInspectionCode: entryInspection?.supportCode,
        entryInspectionDiagnostic: entryInspection?.diagnostic,
        primaryPhraseCode: primaryPhraseCode,
        primaryPhraseDiagnostic: primaryPhraseDiagnostic,
        inventoryDiagnostic: _inventoryDiagnostic,
      );
    }
    return VaultProblem.observation(
      switch (_inventory?.state) {
        VaultState.empty when _establishedProfile != null =>
          VaultProblemKind.missing,
        VaultState.locked
            when _establishedProfile != null &&
                _inventory?.profile != _establishedProfile =>
          VaultProblemKind.profileChanged,
        VaultState.missing => VaultProblemKind.missing,
        VaultState.corrupt => VaultProblemKind.corrupt,
        VaultState.inconsistent => VaultProblemKind.inconsistent,
        _ => VaultProblemKind.unavailable,
      },
      inspectionCode: currentInspectionCode,
      entryInspectionCode: entryInspection?.supportCode,
      entryInspectionDiagnostic: entryInspection?.diagnostic,
      primaryPhraseCode: primaryPhraseCode,
      primaryPhraseDiagnostic: primaryPhraseDiagnostic,
      inventoryDiagnostic: _inventoryDiagnostic,
    );
  }

  static String? _phraseSupportCode(String? code) {
    if (code == null) return null;
    return NativeFailureInfo(NativeFailure(code)).terminal ||
            const {
              'phrase_not_supported',
              'invalid_phrase_result',
              'invalid_phrase_id',
            }.contains(code)
        ? code
        : 'phrase_unavailable';
  }

  void dispose() {
    _closed = true;
    unawaited(_sessionChanges.close());
  }
}

final class WalletEntryInspectionFailure {
  const WalletEntryInspectionFailure(
    this.supportCode,
    this.classificationCode,
    this.diagnostic,
  );

  factory WalletEntryInspectionFailure.fromNative(NativeFailure failure) =>
      WalletEntryInspectionFailure(
        _supportCode(failure.code),
        failure is CustodyFault
            ? null
            : VaultInspectionCode.fromFailure(failure.code),
        failure.diagnostic,
      );

  factory WalletEntryInspectionFailure.fromObservation(
    VaultInventory inventory,
  ) {
    final code = inventory.inspectionCode!;
    return WalletEntryInspectionFailure(code.wireId, code, null);
  }

  static String _supportCode(String code) =>
      NativeFailureInfo(NativeFailure(code)).terminal ||
          code == 'vault_cancelled' ||
          code == 'vault_inventory_unavailable' ||
          code == 'vault_screen_capture_active' ||
          code == 'vault_screenshot_taken'
      ? code
      : 'vault_inventory_unavailable';

  final String supportCode;
  final VaultInspectionCode? classificationCode;
  final NativeSupportDiagnostic? diagnostic;
}
