import 'support/setup_test_steps.dart';

import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/recovery/native/phrase_view_client.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/address_check/native/address_check_client.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';
import 'package:vizor_vault/app/app_controller.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;
import 'account_service_test.dart' show fixture;
import 'support/address_fakes.dart' show addressResult;
import 'support/custody_fakes.dart' show CustodyObservationNative;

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

  test('closed entry cannot start setup or reveal a wallet count', () async {
    final entry = Completer<VaultEntryResult>();
    rig.vault.onEntry = () => entry.future;
    final pending = rig.app.refreshInventory();
    await settle();
    expect(rig.app.canManageWallet, isFalse);
    await rig.app.addWallet();
    await restoreThroughPreparation(rig.app);
    expect(rig.recovery.calls, isEmpty);
    expect(rig.app.walletEntryState, WalletEntryState.closed);
    expect(rig.app.stage, isNot(AppStage.welcome));
    entry.complete(const VaultEntryCancelled());
    await pending;
    await rig.app.addWallet();
    expect(rig.app.walletEntryState, WalletEntryState.closed);
    expect(rig.app.accountNameAvailable, isFalse);
    expect(rig.recovery.calls, isEmpty);
  });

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
      expect(rig.app.storageProblem.kind.name, 'cleanupUncertain');
      expect(rig.vault.authenticatedInspections, 1);
      rig.vault.onLock = null;
      await rig.app.inspectStorage();
      expect(rig.vault.walletLocks, 2);
      expect(rig.vault.authenticatedInspections, 2);
      expect(rig.app.hasLockedVault, isTrue);
    },
  );

  test('pending Lock cannot be reused as admission for Add', () async {
    await rig.app.refreshInventory();
    rig.vault.onLock = () async => throw StateError('lost acknowledgement');
    await rig.app.lockWallet();
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(rig.app.walletEntryState, WalletEntryState.closed);
    expect(rig.app.canManageWallet, isFalse);
    expect(rig.vault.walletLocks, 1);

    rig.vault.onLock = null;
    await rig.app.addWallet();
    expect(rig.vault.walletLocks, 1);
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(rig.app.walletEntryState, WalletEntryState.closed);
    expect(rig.app.hasViewingContext, isFalse);
    expect(rig.recovery.calls, isEmpty);

    await rig.app.inspectStorage();
    expect(rig.vault.walletLocks, 2);
    expect(rig.app.walletEntryState, WalletEntryState.opened);
    expect(rig.app.canManageWallet, isTrue);
    await rig.app.addWallet();
    expect(rig.vault.walletLocks, 2);
    expect(rig.app.stage, AppStage.welcome);
    expect(rig.app.walletEntryState, WalletEntryState.opened);
  });

  test(
    'cancelled recovery keeps keyless Welcome without numeric entry',
    () async {
      await rig.app.refreshInventory();
      await rig.app.addWallet();
      expect(rig.vault.walletLocks, 0);
      expect(rig.app.stage, AppStage.welcome);
      expect(rig.app.walletEntryState, WalletEntryState.opened);
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      await restoreThroughPreparation(rig.app);
      expect(rig.vault.walletAdditions, 1);
      expect(rig.app.stage, AppStage.welcome);
      expect(rig.app.walletEntryState, WalletEntryState.adding);
      expect(rig.vault.authenticatedInspections, 1);
      expect(rig.app.accountNameAvailable, isFalse);
    },
  );

  test(
    'addition Welcome clears the previous wallet setup completion notice',
    () async {
      await rig.app.refreshInventory();
      rig.app.recoveryMessage = AppMessage.setupCompleted;
      rig.app.selectSection(AppSection.settings);

      await rig.app.addWallet();

      expect(rig.app.stage, AppStage.welcome);
      expect(rig.app.recoveryMessage, isNull);
      await rig.app.goBack();
      expect(rig.app.section, AppSection.settings);
      expect(rig.app.recoveryMessage, isNull);
    },
  );

  test(
    'pre-action addition Welcome Back returns directly to open Settings',
    () async {
      await rig.app.refreshInventory();
      rig.app.selectSection(AppSection.settings);
      final epoch = rig.app.walletPresentationEpoch;
      await rig.app.addWallet();
      expect(rig.vault.walletLocks, 0);
      expect(rig.app.walletEntryState, WalletEntryState.opened);
      expect(rig.app.walletPresentationEpoch, epoch);
      expect(rig.app.hasLockedVault, isTrue);
      expect(rig.app.stage, AppStage.welcome);
      rig.app.continueAdditionIntroduction();
      await rig.app.goBack();
      expect(rig.app.showingAdditionIntroduction, isFalse);
      expect(rig.app.hasViewingContext, isTrue);
      expect(rig.app.walletPresentationEpoch, epoch);
      expect(rig.vault.authenticatedInspections, 1);
      expect(rig.vault.walletLocks, 0);
      expect(rig.vault.walletAdditions, 0);
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.section, AppSection.settings);
    },
  );

  test(
    'full precheck returns to the still-open Settings without PIN entry',
    () async {
      await rig.app.refreshInventory();
      rig.app.selectSection(AppSection.settings);
      await rig.app.addWallet();
      rig.vault.capacityReachedValue = true;
      await rig.app.begin();
      expect(rig.app.stage, AppStage.walletFull);
      expect(rig.vault.walletLocks, 0);
      await rig.app.closeWalletFull();
      expect(rig.app.walletEntryState, WalletEntryState.opened);
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.section, AppSection.settings);
      expect(rig.vault.authenticatedInspections, 1);
    },
  );

  test(
    'Welcome Create transfers once and retires the old wallet route',
    () async {
      await rig.app.refreshInventory();
      await rig.app.addWallet();
      final epoch = rig.app.walletPresentationEpoch;
      await rig.app.begin();
      expect(rig.vault.walletAdditions, 1);
      expect(rig.vault.walletLocks, 0);
      expect(rig.app.walletEntryState, WalletEntryState.adding);
      expect(rig.app.walletPresentationEpoch, greaterThan(epoch));
      expect(rig.app.stage, AppStage.checklist);
      expect(rig.app.hasLockedVault, isFalse);
      expect(rig.app.accountNameAvailable, isFalse);
      expect(rig.app.recoveryPresentationCovered, isFalse);
      await rig.app.goBack();
      await rig.app.begin();
      expect(
        rig.vault.walletAdditions,
        1,
        reason: 'Prepare Back stays in the same untimed intent',
      );
    },
  );

  test('native addition retirement keeps the transfer until its actual terminal result', () async {
    await rig.app.refreshInventory();
    await rig.app.addWallet();
    final transfer = Completer<WalletAdditionResult>();
    rig.vault.onBeginAddition = () => transfer.future;
    final starting = rig.app.begin();
    await settle();
    final event = rig.walletSelections.retire(1, forAddition: true);
    expect(event.addition, isTrue);
    expect(rig.app.recoveryPresentationCovered, isTrue);
    expect(rig.vault.authenticatedInspections, 1);
    transfer.complete(WalletAdditionResult.locked);
    await starting;
    expect(rig.app.stage, AppStage.checklist);
    expect(rig.vault.authenticatedInspections, 1);
  });

  test(
    'Create and Restore repeated during transfer cannot issue a second permit',
    () async {
      await rig.app.refreshInventory();
      await rig.app.addWallet();
      final transfer = Completer<WalletAdditionResult>();
      rig.vault.onBeginAddition = () => transfer.future;
      final starting = rig.app.begin();
      await settle();
      await restoreThroughPreparation(rig.app);
      await rig.app.begin();
      expect(rig.vault.walletAdditions, 1);
      expect(rig.recovery.calls, isEmpty);
      transfer.complete(WalletAdditionResult.locked);
      await starting;
      expect(rig.app.stage, AppStage.checklist);
    },
  );

  test(
    'Back during transfer waits for cleanup and never publishes Prepare',
    () async {
      await rig.app.refreshInventory();
      await rig.app.addWallet();
      final transfer = Completer<WalletAdditionResult>();
      rig.vault.onBeginAddition = () => transfer.future;
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      final starting = rig.app.begin();
      await settle();
      await rig.app.goBack();
      transfer.complete(WalletAdditionResult.locked);
      await starting;
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.walletEntryState, WalletEntryState.closed);
      expect(rig.vault.walletLocks, 1);
      expect(rig.recovery.calls, isEmpty);
      expect(rig.app.recoveryPresentationCovered, isFalse);
    },
  );

  test(
    'native full recheck preserves the source and does not issue a lock',
    () async {
      await rig.app.refreshInventory();
      await rig.app.addWallet();
      rig.vault.onBeginAddition = () async => WalletAdditionResult.full;
      await rig.app.begin();
      expect(rig.app.stage, AppStage.walletFull);
      expect(rig.app.walletEntryState, WalletEntryState.opened);
      expect(rig.vault.walletLocks, 0);
      await rig.app.closeWalletFull();
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.section, AppSection.settings);
      expect(rig.vault.authenticatedInspections, 1);
    },
  );

  test('native lock on pre-action Welcome retires it and returns only to numeric entry', () async {
    await rig.app.refreshInventory();
    await rig.app.addWallet();
    rig.vault.onEntry = () async => const VaultEntryCancelled();
    rig.app.onLifecycle(AppLifecycleState.paused);
    rig.walletSelections.retire(1);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await settle();
    await settle();
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(rig.app.walletEntryState, WalletEntryState.closed);
    expect(rig.vault.walletAdditions, 0);
    expect(rig.app.hasLockedVault, isFalse);
  });

  test('visibility return dismisses public Welcome while retaining the native selection', () async {
    await rig.app.refreshInventory();
    await rig.app.addWallet();
    rig.app.onLifecycle(AppLifecycleState.paused);
    expect(rig.app.stage, AppStage.welcome);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await settle();
    await settle();
    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.walletEntryState, WalletEntryState.opened);
    expect(rig.vault.walletAdditions, 0);
    expect(rig.vault.walletLocks, 0);
    expect(rig.vault.authenticatedInspections, 1);
  });

  test(
    'actual background defeats a late successful addition transfer',
    () async {
      await rig.app.refreshInventory();
      await rig.app.addWallet();
      final transfer = Completer<WalletAdditionResult>();
      rig.vault.onBeginAddition = () => transfer.future;
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      final starting = rig.app.begin();
      await settle();
      rig.walletSelections.retire(1, forAddition: true);
      rig.app.onLifecycle(AppLifecycleState.paused);
      rig.walletSelections.retire(2);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      transfer.complete(WalletAdditionResult.locked);
      await starting;
      await settle();
      await settle();
      expect(rig.app.walletEntryState, WalletEntryState.closed);
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.hasLockedVault, isFalse);
      expect(rig.recovery.calls, isEmpty);
    },
  );

  test(
    'a native fault before a late addition reply cannot admit Prepare',
    () async {
      await rig.app.refreshInventory();
      await rig.app.addWallet();
      final transfer = Completer<WalletAdditionResult>();
      rig.vault.onBeginAddition = () => transfer.future;
      final starting = rig.app.begin();
      await settle();
      rig.walletSelections.fault();
      transfer.complete(WalletAdditionResult.locked);
      await starting;
      await settle();
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.canManageWallet, isFalse);
      expect(rig.app.canAttemptRecovery, isFalse);
      expect(rig.recovery.calls, isEmpty);
      expect(rig.vault.walletLocks, 0);
    },
  );

  test('Back while capacity is pending returns directly to Settings and rejects late full', () async {
    await rig.app.refreshInventory();
    await rig.app.addWallet();
    rig.app.continueAdditionIntroduction();
    final capacity = Completer<bool>();
    rig.vault.onCapacityReached = () => capacity.future;
    final starting = rig.app.begin();
    await settle();
    await rig.app.goBack();
    expect(rig.app.showingAdditionIntroduction, isFalse);
    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.section, AppSection.settings);
    capacity.complete(true);
    await starting;
    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.section, AppSection.settings);
    expect(rig.vault.walletAdditions, 0);
    expect(rig.vault.walletLocks, 0);
  });

  test(
    'late native addition retirement keeps the same prepared route',
    () async {
      await rig.app.refreshInventory();
      await rig.app.addWallet();
      await rig.app.begin();
      final epoch = rig.app.walletPresentationEpoch;
      rig.walletSelections.retire(1, forAddition: true);
      expect(rig.app.walletPresentationEpoch, epoch);
      expect(rig.app.stage, AppStage.checklist);
    },
  );

  test('inactive transfer failure cannot leave an ownerless ground cover on resume', () async {
    await rig.app.refreshInventory();
    await rig.app.addWallet();
    final transfer = Completer<WalletAdditionResult>();
    rig.vault.onBeginAddition = () => transfer.future;
    final starting = rig.app.begin();
    await settle();
    rig.app.onLifecycle(AppLifecycleState.inactive);
    transfer.completeError(const NativeFailure('vault_inactive'));
    await starting;
    expect(rig.app.recoveryPresentationCovered, isFalse);
    expect(rig.app.walletEntryState, WalletEntryState.closed);
    rig.vault.onEntry = () async => const VaultEntryCancelled();
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await settle();
    await settle();
    expect(rig.app.recoveryPresentationCovered, isFalse);
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(rig.vault.walletLocks, 1);
  });

  test('inactive native addition event retains authority after the failed transfer', () async {
    await rig.app.refreshInventory();
    await rig.app.addWallet();
    final transfer = Completer<WalletAdditionResult>();
    rig.vault.onBeginAddition = () => transfer.future;
    final starting = rig.app.begin();
    await settle();
    rig.app.onLifecycle(AppLifecycleState.inactive);
    final event = rig.walletSelections.retire(1, forAddition: true);
    transfer.completeError(const NativeFailure('vault_inactive'));
    await starting;
    expect(event.addition, isTrue);
    expect(rig.app.walletEntryState, WalletEntryState.closed);
    expect(rig.app.recoveryPresentationCovered, isFalse);
  });

  test('leaving Restore while its cancelled probe is pending revokes setup without waiting', () async {
    final native = CustodyObservationNative();
    final response = await native.probe();
    final probe = Completer<Map<String, dynamic>>();
    native.onProbe = () => probe.future;
    await rig.dispose();
    rig = RetirementRig(native: native);
    await rig.app.refreshInventory();
    await rig.app.addWallet();
    rig.vault.onEntry = () async => const VaultEntryCancelled();
    final restoring = restoreThroughPreparation(rig.app);
    await settle();
    await settle();
    expect(rig.app.stage, AppStage.protection);
    await rig.app.goBack();
    expect(rig.app.stage, AppStage.checklist);
    await rig.app.goBack();
    expect(rig.app.stage, AppStage.welcome);
    await rig.app.goBack();
    final stageAfterBack = rig.app.stage;
    probe.complete(response);
    await restoring;
    await settle();
    expect(stageAfterBack, AppStage.storageBlocked);
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(rig.app.walletEntryState, WalletEntryState.closed);
    expect(rig.recovery.calls, isEmpty);
    expect(rig.vault.walletLocks, 1);
  });

  test('full storage stops Create on Welcome before preparation', () async {
    await rig.app.refreshInventory();
    await rig.app.addWallet();
    rig.vault.capacityReachedValue = true;

    await rig.app.begin();

    expect(rig.vault.capacityReads, 1);
    expect(rig.app.stage, AppStage.walletFull);
    expect(rig.recovery.calls, isEmpty);
  });

  test('full storage stops Restore on Welcome before word entry', () async {
    await rig.app.refreshInventory();
    await rig.app.addWallet();
    rig.vault.capacityReachedValue = true;

    await restoreThroughPreparation(rig.app);

    expect(rig.vault.capacityReads, 1);
    expect(rig.app.stage, AppStage.walletFull);
    expect(rig.recovery.calls, isEmpty);
  });

  test('available capacity preserves Create and Restore entry', () async {
    await rig.app.refreshInventory();
    await rig.app.addWallet();

    await rig.app.begin();
    expect(rig.app.stage, AppStage.checklist);
    expect(rig.vault.capacityReads, 1);

    await rig.app.goBack();
    await restoreThroughPreparation(rig.app);
    expect(rig.vault.capacityReads, 2);
    expect(rig.recovery.calls, hasLength(1));
  });

  test('empty storage preserves Create entry', () async {
    rig.vault
      ..state = VaultState.empty
      ..profile = null
      ..recoveryEligible = false;
    await rig.app.refreshInventory();

    await rig.app.begin();

    expect(rig.vault.capacityReads, 1);
    expect(rig.app.stage, AppStage.checklist);
  });

  test(
    'capacity check is single-flight while the Welcome action is busy',
    () async {
      await rig.app.refreshInventory();
      await rig.app.addWallet();
      final capacity = Completer<bool>();
      rig.vault.onCapacityReached = () => capacity.future;

      final first = rig.app.begin();
      await settle();
      final second = rig.app.begin();
      expect(rig.vault.capacityReads, 1);
      capacity.complete(false);
      await Future.wait([first, second]);

      expect(rig.app.stage, AppStage.checklist);
    },
  );

  test('stale full response cannot replace a newer lifecycle route', () async {
    await rig.app.refreshInventory();
    await rig.app.addWallet();
    final capacity = Completer<bool>();
    rig.vault.onCapacityReached = () => capacity.future;

    final pending = rig.app.begin();
    await settle();
    rig.app.onLifecycle(AppLifecycleState.paused);
    capacity.complete(true);
    await pending;

    expect(rig.app.stage, isNot(AppStage.walletFull));
    expect(rig.vault.capacityReads, 1);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await settle();
    await settle();
    expect(rig.app.busy, isFalse);
  });

  test('resuming before a stale capacity result still releases busy', () async {
    await rig.app.refreshInventory();
    await rig.app.addWallet();
    final capacity = Completer<bool>();
    rig.vault.onCapacityReached = () => capacity.future;

    final pending = rig.app.begin();
    await settle();
    rig.app.onLifecycle(AppLifecycleState.paused);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await settle();
    capacity.complete(true);
    await pending;
    await settle();

    expect(rig.app.stage, isNot(AppStage.walletFull));
    expect(rig.app.busy, isFalse);
  });

  test('capacity observation failure does not admit setup', () async {
    await rig.app.refreshInventory();
    await rig.app.addWallet();
    rig.vault.onCapacityReached = () async =>
        throw const NativeFailure('vault_inventory_unavailable');

    await rig.app.begin();

    expect(rig.app.stage, AppStage.storageBlocked);
    expect(rig.vault.capacityReads, 1);
  });

  test(
    'foreground transfer failure directly revokes native addition authority',
    () async {
      await rig.app.refreshInventory();
      await rig.app.addWallet();
      rig.vault.onBeginAddition = () async =>
          throw const NativeFailure('vault_inactive');
      await rig.app.begin();
      expect(rig.vault.walletLocks, 1);
      expect(rig.app.walletEntryState, WalletEntryState.closed);
      expect(rig.app.hasWalletAdditionRoute, isFalse);
      expect(rig.recovery.calls, isEmpty);
    },
  );

  test('capacity failure after transfer revokes authority before reporting storage failure', () async {
    await rig.app.refreshInventory();
    await rig.app.addWallet();
    await rig.app.begin();
    await rig.app.goBack();
    expect(rig.app.walletEntryState, WalletEntryState.adding);
    rig.vault.onCapacityReached = () async =>
        throw const NativeFailure('vault_inventory_unavailable');
    await rig.app.begin();
    expect(rig.vault.walletLocks, 1);
    expect(rig.app.walletEntryState, WalletEntryState.closed);
    expect(rig.app.hasWalletAdditionRoute, isFalse);
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(rig.recovery.calls, isEmpty);
  });

  for (final code in ['vault_busy', 'vault_inactive']) {
    test(
      'transient capacity $code before transfer leaves Welcome retryable',
      () async {
        await rig.app.refreshInventory();
        await rig.app.addWallet();
        rig.vault.onCapacityReached = () async => throw NativeFailure(code);
        await rig.app.begin();
        expect(rig.app.stage, AppStage.welcome);
        expect(rig.app.walletEntryState, WalletEntryState.opened);
        expect(rig.vault.walletAdditions, 0);
        expect(rig.vault.walletLocks, 0);
        rig.vault.onCapacityReached = null;
        await rig.app.begin();
        expect(rig.app.stage, AppStage.checklist);
        expect(rig.vault.walletAdditions, 1);
      },
    );
  }

  test('adding Welcome Back waits for numeric entry without exposing a former wallet', () async {
    await rig.app.refreshInventory();
    await rig.app.addWallet();
    await rig.app.begin();
    await rig.app.goBack();
    final entered = Completer<VaultEntryResult>();
    rig.vault.onEntry = () => entered.future;
    final back = rig.app.goBack();
    await settle();
    expect(rig.app.walletEntryState, WalletEntryState.closed);
    expect(rig.app.stage, AppStage.loading);
    expect(rig.app.hasLockedVault, isFalse);
    expect(rig.vault.authenticatedInspections, 2);
    entered.complete(VaultEntryOpened(occupied()));
    await back;
    expect(rig.app.walletEntryState, WalletEntryState.opened);
  });

  test('Lock clears a late avatar read', () async {
    await rig.app.refreshInventory();
    final avatar = Completer<AccountAvatar?>();
    rig.avatars.onLoad = () => avatar.future;
    final reading = rig.app.refreshAccountAvatar();
    rig.vault.onEntry = () async => const VaultEntryCancelled();
    await rig.app.lockWallet();
    avatar.complete(AccountAvatar.profile15);
    await reading;
    expect(rig.app.accountAvatar, isNull);
  });

  test(
    'successful Add publishes only the new native selected-wallet proof',
    () async {
      await rig.app.refreshInventory();
      await rig.app.addWallet();
      var selectedProofReads = 0;
      rig.recovery.onLaunch = () async {
        rig.names.stored = AccountDisplayName.fromLocalInput('Added');
        rig.vault.onEntry = () async {
          selectedProofReads++;
          return VaultEntryOpened(occupied());
        };
        return RecoveryOutcome.completed;
      };
      await restoreThroughPreparation(rig.app);
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.walletEntryState, WalletEntryState.opened);
      expect(rig.app.accountDisplayName.customLabel, 'Added');
      expect(selectedProofReads, 1);
      expect(rig.app.setupCompletionSerial, 1);
      expect(rig.app.setupCompletedFirstWallet, isFalse);
    },
  );

  test('removed terminal returns to numeric entry after background when a slot remains', () async {
    await rig.app.refreshInventory();
    rig.retirement.onLaunch = (_) async => RetirementStatus.removed;
    rig.app.openRetirement();
    await rig.app.launchRetirement();
    expect(rig.app.stage, AppStage.walletRemoved);
    final entries = rig.vault.authenticatedInspections;
    final entry = Completer<VaultEntryResult>();
    rig.vault.onEntry = () => entry.future;
    rig.app.onLifecycle(AppLifecycleState.paused);
    rig.walletSelections.retire(1);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await settle();
    await settle();
    expect(rig.vault.authenticatedInspections, entries + 1);
    expect(rig.app.hasLockedVault, isFalse);
    entry.complete(const VaultEntryCancelled());
    await settle();
  });

  test(
    'capacity refusal has no old Home and Done requires a new entry',
    () async {
      await rig.app.refreshInventory();
      await rig.app.addWallet();
      rig.recovery.onLaunch = () async => RecoveryOutcome.capacityReached;
      final lock = Completer<void>();
      rig.vault.onLock = () => lock.future;
      final starting = restoreThroughPreparation(rig.app);
      await settle();
      expect(rig.vault.walletLocks, 1);
      expect(rig.app.stage, AppStage.walletFull);
      expect(rig.vault.authenticatedInspections, 1);
      expect(rig.app.hasLockedVault, isFalse);
      lock.complete();
      await starting;
      expect(rig.app.stage, AppStage.walletFull);
      expect(rig.app.hasLockedVault, isFalse);
      expect(rig.vault.authenticatedInspections, 1);
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      await rig.app.closeWalletFull();
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.vault.walletLocks, 1);
      expect(rig.vault.authenticatedInspections, 2);
    },
  );

  test('capacity refusal cannot hide failed addition cleanup', () async {
    await rig.app.refreshInventory();
    await rig.app.addWallet();
    rig.recovery.onLaunch = () async => RecoveryOutcome.capacityReached;
    rig.vault.onLock = () async => throw const NativeFailure('vault_storage');
    await restoreThroughPreparation(rig.app);
    expect(rig.vault.walletLocks, 1);
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(rig.app.hasLockedVault, isFalse);
    expect(rig.vault.authenticatedInspections, 1);
  });

  test(
    'temporary inactivity retains pending entry; actual retirement does not',
    () async {
      final entry = Completer<VaultEntryResult>();
      rig.vault.onEntry = () => entry.future;
      final pending = rig.app.refreshInventory();
      await settle();
      rig.app.onLifecycle(AppLifecycleState.inactive);
      expect(rig.vault.walletLocks, 0);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      entry.complete(VaultEntryOpened(occupied()));
      await pending;
      expect(rig.app.hasLockedVault, isTrue);
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      rig.walletSelections.retire(1);
      expect(rig.app.accountNameAvailable, isFalse);
      expect(rig.app.hasLockedVault, isFalse);
      await settle();
      await settle();
      expect(rig.vault.walletLocks, 0);
      expect(rig.app.hasLockedVault, isFalse);
    },
  );

  test(
    'foreground native retirement queues entry until a private owner settles',
    () async {
      await rig.app.refreshInventory();
      final finish = Completer<PhraseOutcome>();
      rig.phrase.onLaunch = () => finish.future;
      rig.app.openPhraseView();
      rig.app.acknowledgePhrase(true);
      final showing = rig.app.launchPhraseView();
      await settle();
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      rig.walletSelections.retire(1);
      await settle();
      expect(rig.app.hasLockedVault, isFalse);
      finish.complete(PhraseOutcome.cancelled);
      await showing;
      await settle();
      await settle();
      expect(rig.vault.walletLocks, 0);
      expect(rig.vault.authenticatedInspections, 2);
      expect(rig.app.stage, AppStage.storageBlocked);
    },
  );

  test('actual native retirement rejects a late opened result', () async {
    final entry = Completer<VaultEntryResult>();
    rig.vault.onEntry = () => entry.future;
    final pending = rig.app.refreshInventory();
    await settle();
    rig.vault.onEntry = () async => const VaultEntryCancelled();
    rig.walletSelections.retire(1);
    entry.complete(VaultEntryOpened(occupied()));
    await settle();
    await pending;
    await settle();
    expect(rig.app.hasLockedVault, isFalse);
    expect(rig.app.accountNameAvailable, isFalse);
    expect(rig.vault.walletLocks, 0);
  });

  test('explicit Lock ignores a retired request review event', () async {
    await rig.app.refreshInventory();
    await rig.app.openRequestReview();
    final id = rig.app.requests.operationId!;
    await rig.app.closeRequestReview();
    rig.vault.onEntry = () async => const VaultEntryCancelled();
    await rig.app.lockWallet();
    expect(rig.vault.walletLocks, 1);
    await rig.request.emitReview(id);
    await settle();
    expect(rig.app.requests.review, isNull);
    expect(rig.app.requests.response, isNull);
    expect(rig.request.approvals, isEmpty);
    expect(rig.app.hasLockedVault, isFalse);
  });

  test('explicit Lock erases a late address verification', () async {
    await rig.app.refreshInventory();
    rig.app.openAddressCheck();
    await rig.app.addresses.start();
    final id = rig.app.addresses.operationId!,
        handle = rig.app.addresses.scanHandle!;
    final result = Completer<AddressVerification>();
    rig.address.onVerify = (_, _) => result.future;
    rig.app.addresses.acceptCameraResult(id, handle, {
      'ok': true,
      'handle': handle,
      'status': 'addressAccepted',
    });
    await settle();
    await rig.app.closeAddressCheck();
    rig.vault.onEntry = () async => const VaultEntryCancelled();
    await rig.app.lockWallet();
    expect(rig.vault.walletLocks, 1);
    final retired = addressResult(id, handle);
    result.complete(retired);
    await settle();
    expect(rig.app.addresses.verification, isNull);
    expect(retired.isClosed, isTrue);
    expect(rig.app.hasLockedVault, isFalse);
  });

  test('explicit Lock erases late account QR modules', () async {
    await rig.app.refreshInventory();
    final result = Completer<AccountDisplay>();
    rig.account.onReveal = () => result.future;
    rig.app.openAccountReveal();
    rig.app.acknowledgeAccount(true);
    final revealing = rig.app.revealAccount();
    await settle();
    await rig.app.closeAccountReveal();
    rig.vault.onEntry = () async => const VaultEntryCancelled();
    await rig.app.lockWallet();
    expect(rig.vault.walletLocks, 1);
    final retired = AccountDisplay.fromNative(
      fixture(),
      lifetime: const UntimedQrLifetime(),
    );
    result.complete(retired);
    await revealing;
    expect(retired.isClosed, isTrue);
    expect(rig.app.accountDisplay, isNull);
    expect(rig.app.hasLockedVault, isFalse);
  });
}
