import 'package:vault/data/account_avatar.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/ui/copy/app_messages.dart';

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/phrase_service.dart';
import 'package:vault/data/retirement_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/data/account_service.dart';
import 'package:vault/data/address_service.dart';
import 'package:vault/data/qr_lifetime.dart';
import 'package:vault/ui/app_controller.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;
import 'account_service_test.dart' show fixture;
import 'support/address_fakes.dart' show addressResult;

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
    await rig.app.beginRestore();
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
    expect(rig.vault.walletLocks, 3);
    expect(rig.app.stage, AppStage.welcome);
    expect(rig.app.walletEntryState, WalletEntryState.adding);
  });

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

    await rig.app.beginRestore();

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
    await rig.app.beginRestore();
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

  test('capacity check is single-flight while the Welcome action is busy', () async {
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
  });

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

  test('adding Welcome Back waits for numeric entry without exposing a former wallet', () async {
    await rig.app.refreshInventory();
    await rig.app.addWallet();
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

  test('Lock clears old network diagnostics and late avatar read', () async {
    await rig.app.refreshInventory();
    rig.app.networkMessage = AppMessage.custodyCleanupUncertain;
    rig.app.networkFailure = const NativeFailure('vault_storage');
    rig.app.networkTargetLabel = AppNetworkTarget.testnet;
    final avatar = Completer<AccountAvatar?>();
    rig.avatars.onLoad = () => avatar.future;
    final reading = rig.app.refreshAccountAvatar();
    rig.vault.onEntry = () async => const VaultEntryCancelled();
    await rig.app.lockWallet();
    avatar.complete(AccountAvatar.profile15);
    await reading;
    expect(rig.app.accountAvatar, isNull);
    expect(rig.app.networkMessage, isNull);
    expect(rig.app.networkFailure, isNull);
    expect(rig.app.networkTargetLabel, isNull);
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
      await rig.app.beginRestore();
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.walletEntryState, WalletEntryState.opened);
      expect(rig.app.accountDisplayName.customLabel, 'Added');
      expect(selectedProofReads, 1);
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
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      rig.walletSelections.retire(1);
      expect(rig.app.accountNameAvailable, isFalse);
      expect(rig.app.hasLockedVault, isFalse);
      await settle();
      await settle();
      expect(rig.vault.walletLocks, 1);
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
      expect(rig.vault.walletLocks, 1);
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
    expect(rig.vault.walletLocks, 1);
  });

  test('explicit Lock ignores a retired request review event', () async {
    await rig.app.refreshInventory();
    await rig.app.openRequestReview();
    final id = rig.app.requests.operationId!;
    await rig.app.closeRequestReview();
    rig.vault.onEntry = () async => const VaultEntryCancelled();
    await rig.app.lockWallet();
    expect(rig.vault.walletLocks, 1);
    rig.request.emitReview(id);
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
