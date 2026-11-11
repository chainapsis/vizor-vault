import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;

VaultInventory occupied() => VaultInventory.fromNative({
  'version': 1,
  'state': 'locked',
  'profile': 'android-strongbox',
  'recoveryEligible': true,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late RetirementRig rig;
  setUp(() => rig = RetirementRig());
  tearDown(() => rig.dispose());

  test(
    'late occupied hint cannot launch entry after real background',
    () async {
      final hint = Completer<VaultInventory>();
      rig.vault.onInventory = () => hint.future;
      final pending = rig.app.refreshInventory();
      await settle();
      rig.app.onLifecycle(AppLifecycleState.paused);
      hint.complete(occupied());
      await pending;
      expect(rig.vault.authenticatedInspections, 0);
      expect(rig.app.hasLockedVault, isFalse);
      expect(rig.app.accountNameAvailable, isFalse);
    },
  );

  test(
    'occupied storage cannot publish Home until native opened proof',
    () async {
      final entry = Completer<VaultEntryResult>();
      rig.vault.onEntry = () => entry.future;
      final pending = rig.app.refreshInventory();
      await settle();
      expect(rig.vault.authenticatedInspections, 1);
      expect(rig.app.hasLockedVault, isFalse);
      expect(rig.app.accountNameAvailable, isFalse);
      entry.complete(VaultEntryOpened(occupied()));
      await pending;
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.walletEntryState, WalletEntryState.opened);
      expect(rig.app.accountDisplayName, rig.names.stored);
    },
  );

  test(
    'cancelled entry waits for deliberate retry without a prompt loop',
    () async {
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      await rig.app.refreshInventory();
      await rig.app.refreshInventory();
      expect(rig.app.hasLockedVault, isFalse);
      expect(rig.vault.authenticatedInspections, 1);
      rig.vault.onEntry = () async => VaultEntryOpened(occupied());
      await rig.app.inspectStorage();
      expect(rig.app.hasLockedVault, isTrue);
      expect(rig.vault.authenticatedInspections, 2);
    },
  );

  test(
    'unlock footer enters setup without reopening the old wallet on cancel',
    () async {
      rig.vault.onEntry = () async => const VaultEntrySetup();
      await rig.app.refreshInventory();
      expect(rig.app.stage, AppStage.welcome);
      expect(rig.app.walletEntryState, WalletEntryState.adding);
      expect(rig.app.accountNameAvailable, isFalse);
      await rig.app.beginRestore();
      expect(rig.recovery.calls, hasLength(1));
      expect(rig.app.stage, AppStage.welcome);
      expect(rig.app.walletEntryState, WalletEntryState.adding);
      expect(rig.app.hasLockedVault, isFalse);
      expect(rig.vault.authenticatedInspections, 1);
    },
  );

  test(
    'Lock clears presentation before ACK and next wallet publication',
    () async {
      await rig.app.refreshInventory();
      final lock = Completer<void>();
      final entry = Completer<VaultEntryResult>();
      rig.vault.onLock = () => lock.future;
      rig.vault.onEntry = () => entry.future;
      final pending = rig.app.lockWallet();
      await settle();
      expect(rig.app.stage, AppStage.loading);
      expect(rig.app.accountNameAvailable, isFalse);
      expect(rig.app.hasViewingContext, isFalse);
      expect(rig.app.hasLockedVault, isFalse);
      expect(rig.names.stored?.customLabel, 'Main');
      lock.complete();
      await settle();
      expect(rig.vault.authenticatedInspections, 2);
      expect(rig.app.accountNameAvailable, isFalse);
      rig.names.stored = AccountDisplayName.fromLocalInput('Second');
      entry.complete(VaultEntryOpened(occupied()));
      await pending;
      expect(rig.app.accountDisplayName.customLabel, 'Second');
    },
  );

  test(
    'unconfirmed Lock retries before entry without permanent storage fault',
    () async {
      await rig.app.refreshInventory();
      rig.vault.onLock = () async => throw StateError('lost acknowledgement');
      await rig.app.lockWallet();
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.hasLockedVault, isFalse);
      expect(rig.app.custodyFault, isNull);
      expect(rig.vault.authenticatedInspections, 1);
      rig.vault.onLock = null;
      await rig.app.inspectStorage();
      expect(rig.vault.walletLocks, 2);
      expect(rig.vault.authenticatedInspections, 2);
      expect(rig.app.hasLockedVault, isTrue);
    },
  );

  test(
    'Settings Add locks first and keeps only the setup route on cancel',
    () async {
      await rig.app.refreshInventory();
      await rig.app.addWallet();
      expect(rig.vault.walletLocks, 1);
      expect(rig.app.stage, AppStage.welcome);
      expect(rig.app.walletEntryState, WalletEntryState.adding);
      await rig.app.beginRestore();
      expect(rig.app.stage, AppStage.welcome);
      expect(rig.vault.authenticatedInspections, 1);
      expect(rig.app.accountNameAvailable, isFalse);
    },
  );

  test(
    'capacity refusal has no old Home and Done requires a new entry',
    () async {
      await rig.app.refreshInventory();
      await rig.app.addWallet();
      rig.recovery.onLaunch = () async => RecoveryOutcome.capacityReached;
      await rig.app.beginRestore();
      expect(rig.app.stage, AppStage.walletFull);
      expect(rig.app.hasLockedVault, isFalse);
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      await rig.app.closeWalletFull();
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.vault.walletLocks, 2);
      expect(rig.vault.authenticatedInspections, 2);
    },
  );

  test(
    'fullscreen PIN cover retains native ownership; actual retirement does not',
    () async {
      final entry = Completer<VaultEntryResult>();
      rig.vault.onEntry = () => entry.future;
      final pending = rig.app.refreshInventory();
      await settle();
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        rig.app.onLifecycle(state);
      }
      expect(rig.vault.walletLocks, 0);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      entry.complete(VaultEntryOpened(occupied()));
      await pending;
      expect(rig.app.hasLockedVault, isTrue);
      rig.walletSelections.retire(1);
      expect(rig.app.accountNameAvailable, isFalse);
      expect(rig.app.hasLockedVault, isFalse);
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await settle();
      await settle();
      expect(rig.vault.walletLocks, 1);
      expect(rig.app.hasLockedVault, isFalse);
    },
  );

  test('actual native retirement rejects a late opened result', () async {
    final entry = Completer<VaultEntryResult>();
    rig.vault.onEntry = () => entry.future;
    final pending = rig.app.refreshInventory();
    await settle();
    rig.walletSelections.retire(1);
    entry.complete(VaultEntryOpened(occupied()));
    await settle();
    rig.vault.onEntry = () async => const VaultEntryCancelled();
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await pending;
    await settle();
    expect(rig.app.hasLockedVault, isFalse);
    expect(rig.app.accountNameAvailable, isFalse);
    expect(rig.vault.walletLocks, 1);
  });
}
