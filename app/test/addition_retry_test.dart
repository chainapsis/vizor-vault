import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'multi_wallet_controller_test.dart' show occupied;
import 'retirement_controller_test.dart' show RetirementRig, settle;
import 'support/setup_test_steps.dart';

Future<RetirementRig> cancelledAddition() async {
  final rig = RetirementRig();
  await rig.app.refreshInventory();
  await rig.app.addWallet();
  rig.app.continueAdditionIntroduction();
  await restoreThroughPreparation(rig.app);
  expect(rig.app.stage, AppStage.welcome);
  expect(rig.app.walletEntryState, WalletEntryState.closed);
  expect(rig.vault.walletAdditions, 1);
  return rig;
}

Future<void> choose(RetirementRig rig, RecoveryMode mode) =>
    mode == RecoveryMode.create ? rig.app.begin() : rig.app.beginRestore();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final mode in RecoveryMode.values) {
    test(
      'cancelled addition resumes $mode after fresh entry without Home',
      () async {
        final rig = await cancelledAddition();
        addTearDown(rig.dispose);
        final entry = Completer<VaultEntryResult>();
        rig.vault.onEntry = () => entry.future;
        final inspections = rig.vault.authenticatedInspections;
        final stages = <AppStage>[];
        rig.app.addListener(() => stages.add(rig.app.stage));
        expect(
          rig.app.credentialContext(CredentialFlow.unlock).forVaultAddition,
          isFalse,
        );
        final pending = choose(rig, mode);
        await settle();
        expect(
          rig.app.credentialContext(CredentialFlow.unlock).forVaultAddition,
          isTrue,
        );
        expect(rig.vault.authenticatedInspections, inspections + 1);
        expect(rig.app.stage, AppStage.loading);
        expect(rig.app.hasViewingContext, false);
        expect(rig.vault.walletAdditions, 1);
        await rig.app.begin();
        await rig.app.beginRestore();
        expect(rig.vault.authenticatedInspections, inspections + 1);
        entry.complete(VaultEntryOpened(occupied()));
        await pending;
        expect(rig.app.stage, AppStage.checklist);
        expect(rig.app.setupMode, mode);
        expect(rig.app.setupIntroductionPending, false);
        expect(rig.app.walletEntryState, WalletEntryState.adding);
        expect(rig.vault.walletAdditions, 2);
        expect(rig.vault.additionPublicFrames, [false, true]);
        expect(rig.app.hasViewingContext, false);
        expect(stages, isNot(contains(AppStage.shell)));
        expect(
          rig.app.credentialContext(CredentialFlow.unlock).forVaultAddition,
          isFalse,
        );
      },
    );
  }

  test('cancelled fresh entry consumes the chosen action', () async {
    final rig = await cancelledAddition();
    addTearDown(rig.dispose);
    rig.vault.onEntry = () async => const VaultEntryCancelled();
    await rig.app.beginRestore();
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(rig.vault.walletAdditions, 1);
    rig.vault.onEntry = null;
    await rig.app.inspectStorage();
    expect(rig.app.stage, AppStage.shell);
    expect(
      rig.vault.walletAdditions,
      1,
      reason: 'An ordinary later unlock must not replay a cancelled action',
    );
  });

  for (final failure in ['context', 'vault_busy']) {
    test(
      '$failure consumes the chosen action before an ordinary retry',
      () async {
        final rig = await cancelledAddition();
        addTearDown(rig.dispose);
        if (failure == 'context') {
          rig.passphrase.selected = WalletContextKind.unavailable;
        } else {
          rig.vault.onEntry = () async =>
              throw const NativeFailure('vault_busy');
        }
        await rig.app.begin();
        expect(rig.vault.walletAdditions, 1);
        rig.passphrase.selected = WalletContextKind.base;
        rig.vault.onEntry = null;
        await rig.app.inspectStorage();
        expect(rig.vault.walletAdditions, 1);
        expect(rig.app.stage, AppStage.shell);
      },
    );
  }

  for (final interruption in ['background', 'selection']) {
    test(
      '$interruption defeats a late entry for the chosen setup action',
      () async {
        final rig = await cancelledAddition();
        addTearDown(rig.dispose);
        final entry = Completer<VaultEntryResult>();
        rig.vault.onEntry = () => entry.future;
        final pending = rig.app.begin();
        await settle();
        if (interruption == 'background') {
          rig.app.onLifecycle(AppLifecycleState.paused);
          // A native-owned credential can pause the Flutter host without a
          // real departure. Native selection retirement proves background.
          rig.walletSelections.retire(20);
          await settle();
        } else {
          rig.walletSelections.retire(20);
          await settle();
        }
        rig.vault.onEntry = () async => const VaultEntryCancelled();
        entry.complete(VaultEntryOpened(occupied()));
        if (interruption == 'background') {
          rig.app.onLifecycle(AppLifecycleState.resumed);
        }
        await pending;
        await settle();
        expect(rig.vault.walletAdditions, 1);
        expect(rig.app.stage, isNot(AppStage.checklist));
        expect(rig.app.hasViewingContext, false);
      },
    );
  }

  test(
    'full storage after fresh entry never transfers or publishes Home',
    () async {
      final rig = await cancelledAddition();
      addTearDown(rig.dispose);
      rig.vault.capacityReachedValue = true;
      final stages = <AppStage>[];
      rig.app.addListener(() => stages.add(rig.app.stage));
      await rig.app.begin();
      expect(rig.app.stage, AppStage.walletFull);
      expect(rig.vault.walletAdditions, 1);
      expect(stages, isNot(contains(AppStage.shell)));
      await rig.app.closeWalletFull();
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.section, AppSection.settings);
      expect(rig.app.hasViewingContext, true);
    },
  );

  test(
    'a failed new transfer revokes authority without publishing Home',
    () async {
      final rig = await cancelledAddition();
      addTearDown(rig.dispose);
      rig.vault.onBeginAddition = () async =>
          throw const NativeFailure('vault_inactive');
      final locks = rig.vault.walletLocks;
      final stages = <AppStage>[];
      rig.app.addListener(() => stages.add(rig.app.stage));
      await rig.app.beginRestore();
      expect(rig.vault.walletAdditions, 2);
      expect(
        rig.vault.walletLocks,
        locks + 2,
        reason: 'Fresh entry locks once, and failed transfer revokes once',
      );
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.hasViewingContext, false);
      expect(rig.app.hasWalletAdditionRoute, false);
      expect(stages, isNot(contains(AppStage.shell)));
    },
  );

  test(
    'failed transfer cleanup remains fenced after its first refusal',
    () async {
      final rig = await cancelledAddition();
      addTearDown(rig.dispose);
      var locks = 0;
      rig.vault.onLock = () async {
        if (++locks == 2) throw const NativeFailure('vault_storage');
      };
      rig.vault.onBeginAddition = () async =>
          throw const NativeFailure('vault_inactive');
      await rig.app.beginRestore();
      expect(locks, 2, reason: 'Do not retry a refused cleanup in finally');
      expect(rig.app.privacyLockFailure, true);
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.hasViewingContext, false);
      await rig.app.refreshInventory();
      expect(locks, 2, reason: 'An observation cannot retry failed cleanup');
      expect(rig.app.privacyLockFailure, true);
    },
  );
}
