import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/custody_fault.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/wallet_session_projection_owner.dart';

import 'support/session_state_fakes.dart';

void main() {
  late WalletSessionProjectionOwner owner;
  late RecordingSessionStates states;
  var active = true;
  var disposed = false;
  CustodyFault? custodyFault;
  final inventory = VaultInventory.fromNative({
    'version': 1,
    'state': 'locked',
    'profile': 'android-strongbox',
    'recoveryEligible': true,
  });

  setUp(() {
    active = true;
    disposed = false;
    custodyFault = null;
    states = RecordingSessionStates();
    owner = WalletSessionProjectionOwner(
      () => WalletSessionProjectionInputs(
        active: active,
        disposed: disposed,
        networkVerified: true,
        retirementPending: false,
        setupCleanupFault: false,
        setupProofPending: false,
        custodyFault: custodyFault,
        requestCleanupFault: false,
        addressCleanupFault: false,
        unifiedCleanupFault: false,
        retirementDiagnostic: null,
        phraseFailure: null,
      ),
    );
    addTearDown(owner.dispose);
    addTearDown(states.close);
  });

  void opened() {
    owner.adoptSession(states.openBase());
    owner.recordInventoryObservation(inventory);
    owner.recordOpenedEntry(VaultEntryOpened(inventory));
  }

  test('session adoption publishes the canonical snapshot synchronously', () {
    final observed = <int>[];
    final subscription = owner.sessionChanges.listen((state) {
      expect(owner.session, same(state));
      observed.add(state.revision);
    });
    addTearDown(subscription.cancel);
    final base = states.openBase();
    final first = owner.adoptSession(base)!;
    expect(first.previous, isNull);
    expect(first.current, same(base));
    final fault = states.fault();
    owner.adoptSession(fault);
    expect(owner.adoptSession(base), isNull);
    expect(owner.adoptSession(fault), isNull);
    expect(owner.session, same(fault));
    expect(owner.privacyUnavailable, isTrue);
    expect(observed, [base.revision, fault.revision]);
  });

  test(
    'entry diagnostics survive a later passive failure until explicit retry',
    () {
      owner.recordObservationDiagnostics(
        entryRequested: true,
        settledFailure: const NativeFailure('vault_denied'),
        settledInventory: null,
        failureCode: VaultInspectionCode.inspectionDenied,
        failureDiagnostic: null,
      );
      owner.recordObservationDiagnostics(
        entryRequested: false,
        settledFailure: const NativeFailure('vault_inventory_unavailable'),
        settledInventory: null,
        failureCode: VaultInspectionCode.channelUnavailable,
        failureDiagnostic: null,
      );
      expect(owner.storageProblem.entryInspectionCode, 'vault_denied');
      expect(
        owner.storageProblem.inspectionCode,
        VaultInspectionCode.channelUnavailable,
      );
      expect(owner.requiresAuthentication, isTrue);
      owner.clearEntryInspectionDiagnostics();
      expect(owner.storageProblem.entryInspectionCode, isNull);
      expect(owner.storageProblem.inspectionCode, isNull);
    },
  );

  test('public matching metadata cannot clear an external custody fault', () {
    opened();
    expect(owner.hasLockedVault, isTrue);
    custodyFault = CustodyFault.fromCode('vault_custody_missing');
    expect(custodyFault, isNotNull);
    owner.recordInventoryObservation(inventory);
    owner.recordEstablishedProfile(inventory.profile);
    owner.clearEstablishedMismatch();
    expect(owner.hasLockedVault, isFalse);
    expect(owner.storageProblem.custodyFault, same(custodyFault));
  });

  for (final invalidation in [
    'context',
    'selection',
    'wallet',
    'inactive',
    'dispose',
  ]) {
    test('summary publication rejects $invalidation invalidation', () {
      opened();
      const selection = '0100000000000000';
      final stamp = owner.captureSummaryStamp(selection);
      var latest = selection;
      switch (invalidation) {
        case 'context':
          owner.adoptSession(states.openBase());
        case 'selection':
          latest = '0200000000000000';
        case 'wallet':
          owner.retireEntry();
        case 'inactive':
          active = false;
        case 'dispose':
          disposed = true;
      }
      expect(
        owner.publishSummary(
          stamp,
          session: selection,
          latestSession: latest,
          summary: (number: 2, count: 2),
        ),
        isFalse,
      );
      expect(owner.selectedWalletNumber, isNull);
      expect(owner.savedWalletCount, isNull);
    });
  }
}
