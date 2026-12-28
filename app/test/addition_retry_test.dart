import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;
import 'support/setup_test_steps.dart';

Future<RetirementRig> cancelledAddition() async {
  final rig = RetirementRig();
  await rig.app.refreshInventory();
  await rig.app.addWallet();
  rig.app.continueAdditionIntroduction();
  await restoreThroughPreparation(rig.app);
  expect(rig.app.stage, AppStage.welcome);
  expect(rig.app.walletEntryState, WalletEntryState.adding);
  expect(rig.vault.walletAdditions, 1);
  return rig;
}

Future<void> choose(RetirementRig rig, RecoveryMode mode) =>
    mode == RecoveryMode.create ? rig.app.begin() : rig.app.beginRestore();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final code in ['vault_busy', 'vault_expired', 'vault_cancelled']) {
    test('capacity refusal keeps Welcome available: $code', () async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      await rig.app.addWallet();
      rig.app.continueAdditionIntroduction();
      rig.vault.onCapacityReached = () async => throw NativeFailure(code);
      await rig.app.begin();
      expect(rig.app.stage, AppStage.welcome);
      expect(rig.vault.walletAdditions, 0);
    });
  }
  for (final mode in RecoveryMode.values) {
    test(
      'Back during the $mode capacity read preserves the open wallet for retry',
      () async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        rig.app.selectSection(AppSection.settings);
        final inspections = rig.vault.authenticatedInspections;
        await rig.app.addWallet();
        rig.app.continueAdditionIntroduction();
        final capacity = Completer<bool>();
        rig.vault.onCapacityReached = () => capacity.future;
        final pending = choose(rig, mode);
        expect(rig.app.preparingAdditionFromWelcome, isTrue);

        await rig.app.goBack();
        expect(rig.app.section, AppSection.settings);
        capacity.complete(false);
        await pending;
        expect(rig.app.stage, AppStage.shell);
        expect(rig.app.hasWalletAdditionRoute, isFalse);
        expect(rig.app.walletEntryState, WalletEntryState.opened);
        expect(rig.vault.walletAdditions, 0);
        expect(rig.vault.walletLocks, 0);
        expect(rig.vault.authenticatedInspections, inspections);

        rig.vault.onCapacityReached = null;
        await rig.app.addWallet();
        rig.app.continueAdditionIntroduction();
        await choose(rig, mode);
        expect(rig.app.stage, AppStage.checklist);
        expect(rig.app.setupMode, mode);
        expect(rig.vault.walletAdditions, 1);
      },
    );

    test(
      'confirmed cancellation retries $mode without existing-vault entry or Home',
      () async {
        final rig = await cancelledAddition();
        addTearDown(rig.dispose);
        rig.vault.onEntry = () =>
            throw StateError('Welcome forward must not request a credential');
        final inspections = rig.vault.authenticatedInspections;
        final stages = <AppStage>[];
        rig.app.addListener(() => stages.add(rig.app.stage));
        await choose(rig, mode);
        expect(rig.vault.authenticatedInspections, inspections);
        expect(rig.app.stage, AppStage.checklist);
        expect(rig.app.setupMode, mode);
        expect(rig.app.setupIntroductionPending, false);
        expect(rig.app.walletEntryState, WalletEntryState.adding);
        expect(rig.vault.walletAdditions, 1);
        expect(rig.app.hasViewingContext, false);
        expect(stages, isNot(contains(AppStage.shell)));
      },
    );
  }

  test(
    'successive confirmed cancellations keep only the same locked session',
    () async {
      final rig = await cancelledAddition();
      addTearDown(rig.dispose);
      final inspections = rig.vault.authenticatedInspections;
      final stages = <AppStage>[];
      rig.app.addListener(() => stages.add(rig.app.stage));
      for (var i = 0; i < 3; i++) {
        await restoreThroughPreparation(rig.app);
        expect(rig.app.stage, AppStage.welcome);
        expect(rig.app.walletEntryState, WalletEntryState.adding);
        expect(rig.app.hasViewingContext, false);
      }
      expect(rig.vault.walletAdditions, 1);
      expect(rig.vault.authenticatedInspections, inspections);
      expect(stages, isNot(contains(AppStage.shell)));
    },
  );

  test('leaving Welcome revokes setup and requires ordinary entry', () async {
    final rig = await cancelledAddition();
    addTearDown(rig.dispose);
    final entry = Completer<VaultEntryResult>();
    rig.vault.onEntry = () => entry.future;
    final locks = rig.vault.walletLocks;
    final inspections = rig.vault.authenticatedInspections;
    final leaving = rig.app.goBack();
    await settle();
    expect(rig.vault.walletLocks, locks + 1);
    expect(rig.vault.authenticatedInspections, inspections + 1);
    expect(rig.app.hasWalletAdditionRoute, false);
    expect(rig.app.hasViewingContext, false);
    entry.complete(const VaultEntryCancelled());
    await leaving;
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(rig.vault.walletAdditions, 1);
  });

  for (final interruption in ['background', 'selection']) {
    test(
      '$interruption retires Welcome retry rather than auto-forwarding after entry',
      () async {
        final rig = await cancelledAddition();
        addTearDown(rig.dispose);
        rig.vault.onEntry = () async => const VaultEntryCancelled();
        if (interruption == 'background') {
          rig.app.onLifecycle(AppLifecycleState.paused);
        }
        rig.walletSelections.retire(20);
        await settle();
        if (interruption == 'background') {
          rig.app.onLifecycle(AppLifecycleState.resumed);
        }
        await settle();
        await rig.app.begin();
        expect(rig.app.walletEntryState, isNot(WalletEntryState.adding));
        expect(rig.app.stage, isNot(AppStage.checklist));
        expect(rig.app.hasViewingContext, false);
        expect(rig.vault.walletAdditions, 1);
      },
    );
  }

  test('capacity failure after cancellation revokes before entry and never opens Home', () async {
    final rig = await cancelledAddition();
    addTearDown(rig.dispose);
    rig.vault.capacityReachedValue = true;
    rig.vault.onEntry = () async => const VaultEntryCancelled();
    final locks = rig.vault.walletLocks;
    final stages = <AppStage>[];
    rig.app.addListener(() => stages.add(rig.app.stage));
    await rig.app.begin();
    expect(rig.vault.walletLocks, locks + 1);
    expect(rig.app.walletEntryState, WalletEntryState.closed);
    expect(rig.app.hasWalletAdditionRoute, false);
    expect(rig.vault.walletAdditions, 1);
    expect(stages, isNot(contains(AppStage.shell)));
  });

  test(
    'storage failure before retry revokes and blocks without entry',
    () async {
      final rig = await cancelledAddition();
      addTearDown(rig.dispose);
      rig.vault.onCapacityReached = () async =>
          throw const NativeFailure('vault_storage');
      final locks = rig.vault.walletLocks;
      final inspections = rig.vault.authenticatedInspections;
      await rig.app.beginRestore();
      expect(rig.vault.walletLocks, locks + 1);
      expect(rig.vault.authenticatedInspections, inspections);
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.hasViewingContext, false);
      expect(rig.app.hasWalletAdditionRoute, false);
    },
  );
}
