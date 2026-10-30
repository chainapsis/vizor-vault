import 'package:vault/ui/copy/vault_copy.dart';

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_avatar.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/account_service.dart';
import 'package:vault/data/address_service.dart';
import 'package:vault/data/custody_fault.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/data/phrase_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/retirement_service.dart';
import 'package:vault/data/shared_spend_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_problem.dart';

import 'account_name_editor_test.dart' show EditorStore;
import 'support/account_avatar_fakes.dart';
import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

Future<(Future<void>, VoidCallback)> retiredChildCleanup(
  RetirementRig rig,
  String purpose,
) async {
  late Future<void> pending;
  late VoidCallback fail;
  if (purpose == 'request') {
    final read = Completer<SharedSpendScanSession>();
    rig.request.onStart = (_) => read.future;
    pending = rig.app.openRequestReview();
    fail = () => read.completeError(const NativeFailure('storage'));
    await settle();
    rig.request.emitRevoked(rig.request.starts.single);
    await settle();
    await rig.app.closeRequestReview();
  } else {
    final read = Completer<AddressVerification>();
    rig.address.onVerify = (_, _) => read.future;
    rig.app.openAddressCheck();
    await rig.app.addresses.start();
    final id = rig.app.addresses.operationId!,
        handle = rig.app.addresses.scanHandle!;
    rig.app.addresses.acceptCameraResult(id, handle, {
      'ok': true,
      'handle': handle,
      'status': 'addressAccepted',
    });
    pending = Future<void>.value();
    fail = () => read.completeError(const NativeFailure('vault_storage'));
    await settle();
    rig.address.privacy.add(id);
    await settle();
    await rig.app.closeAddressCheck();
  }
  return (pending, fail);
}

class RetirementRig {
  RetirementRig() {
    request.installChannel();
    app = AppController(
      signer,
      passphraseService: passphrase,
      accountDisplayNameStore: names,
      accountAvatarStore: avatars,
      vaultService: vault,
      recoveryService: recovery,
      phraseService: phrase,
      accountService: account,
      retirementService: retirement,
      networkService: RemovalNetworkService(),
      sharedSpendService: request,
      requestCameraService: RequestCamera(),
      addressService: address,
      addressCameraService: RequestCamera(),
    );
  }
  final signer = VaultController(CustodyObservationNative());
  final vault = MemoryVaultService(
    state: VaultState.locked,
    profile: 'android-strongbox',
  );
  final retirement = RecordingRetirementService();
  final passphrase = PassphraseFake();
  final names = EditorStore()
    ..stored = AccountDisplayName.fromLocalInput('Main');
  final avatars = MemoryAvatarStore()..stored = AccountAvatar.profile06;
  final recovery = RecordingRecoveryService();
  final phrase = RecordingPhraseService();
  final account = RecordingAccountService();
  final request = RecordingSharedSpendService();
  final address = RecordingAddressService();
  late final AppController app;
  void empty() {
    vault.state = VaultState.empty;
    vault.profile = null;
  }

  Future<void> fault() async {
    phrase.onLaunch = () => Future.error(const CustodyFault.corrupt());
    app.openPhraseView();
    app.acknowledgePhrase(true);
    await app.launchPhraseView();
    expect(app.custodyFault?.kind, CustodyFaultKind.corrupt);
  }

  Future<void> prepare() async {
    app.begin();
    app.inspectProtection();
    await app.runCapabilityProbe();
  }

  Future<void> dispose() async {
    await app.requests.close();
    await app.addresses.close();
    app.dispose();
    signer.dispose();
    await account.privacy.close();
    await address.privacy.close();
    await request.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late RetirementRig rig;
  setUp(() async {
    rig = RetirementRig();
    await rig.app.refreshInventory();
  });
  tearDown(() => rig.dispose());

  test(
    'exact receipt precedes a fresh empty read and semantic clearing',
    () async {
      await rig.fault();
      final receipt = Completer<RetirementStatus>();
      rig.retirement.onLaunch = (_) => receipt.future;
      final proof = Completer<VaultInventory>();
      rig.vault.onInventory = () => proof.future;
      final reads = rig.vault.inspections;
      rig.app.openRetirement();
      final pending = rig.app.launchRetirement();
      expect(rig.app.launchRetirement(), same(pending));
      await settle();
      expect(rig.retirement.launches, hasLength(1));
      expect(rig.vault.inspections, reads);
      receipt.complete(RetirementStatus.removed);
      await settle();
      expect(rig.vault.inspections, reads + 1);
      expect(rig.app.custodyFault, isNotNull);
      expect(rig.app.stage, AppStage.retirement);
      proof.complete(
        VaultInventory.fromNative({
          'version': 1,
          'state': 'empty',
          'recoveryEligible': false,
        }),
      );
      await pending;
      expect(rig.app.stage, AppStage.welcome);
      expect(rig.app.custodyFault, isNull);
      rig.vault.onInventory = null;
      rig.empty();
      await rig.prepare();
      expect(rig.app.canAttemptRecovery, isTrue);
    },
  );

  for (final state in [
    ...VaultState.values.where((s) => s != VaultState.empty),
    null,
  ]) {
    test(
      'removed plus ${state?.name ?? 'observation error'} preserves faults and retries the same receipt',
      () async {
        await rig.fault();
        rig.retirement.onLaunch = (_) async => RetirementStatus.removed;
        rig.vault.onInventory = () async {
          if (state == null) {
            throw const NativeFailure('vault_inventory_unavailable');
          }
          return VaultInventory.fromNative({
            'version': 1,
            'state': state.name,
            if (state == VaultState.locked) 'profile': 'android-strongbox',
            'recoveryEligible': state == VaultState.locked,
          });
        };
        rig.app.openRetirement();
        await rig.app.launchRetirement();
        expect(rig.app.stage, AppStage.retirement);
        expect(rig.app.custodyFault, isNotNull);
        expect(rig.app.canAttemptRecovery, isFalse);
        expect(rig.app.canCheckRetirement, isTrue);
        rig.vault.onInventory = null;
        rig.empty();
        await rig.app.checkRetirementAgain();
        expect(rig.app.stage, AppStage.welcome);
        expect(rig.app.custodyFault, isNull);
        expect(rig.retirement.launches, hasLength(1));
        expect(rig.retirement.cancellations, isEmpty);
      },
    );
  }

  test(
    'a lost launch reply joins the same native id before fresh-empty proof',
    () async {
      await rig.fault();
      rig.empty();
      rig.retirement.onLaunch = (_) =>
          Future.error(const NativeFailure('invalid_retirement_response'));
      rig.retirement.onCancel = (_) async => RetirementStatus.removed;
      rig.app.openRetirement();
      await rig.app.launchRetirement();
      expect(rig.retirement.cancellations, rig.retirement.launches);
      expect(rig.app.stage, AppStage.welcome);
      expect(rig.app.custodyFault, isNull);
    },
  );

  for (final status in [RetirementStatus.cancelled, RetirementStatus.absent]) {
    test(
      '$status is never deletion proof even when public storage is empty',
      () async {
        await rig.fault();
        rig.empty();
        final reads = rig.vault.inspections;
        rig.retirement.onLaunch = (_) =>
            Future.error(const NativeFailure('retirement_unconfirmed'));
        rig.retirement.onCancel = (_) async => status;
        rig.app.openRetirement();
        await rig.app.launchRetirement();
        expect(rig.vault.inspections, reads);
        expect(rig.app.custodyFault, isNotNull);
        expect(rig.app.canAttemptRecovery, isFalse);
        if (status == RetirementStatus.absent) {
          expect(rig.app.canCheckRetirement, isTrue);
          for (var check = 0; check < 2; check++) {
            await rig.app.checkRetirementAgain();
          }
          expect(
            rig.retirement.cancellations,
            List.filled(3, rig.retirement.launches.single),
          );
          rig.retirement.onCancel = (_) async => RetirementStatus.removed;
          await rig.app.checkRetirementAgain();
          expect(rig.app.stage, AppStage.welcome);
          expect(
            rig.retirement.cancellations.toSet(),
            rig.retirement.launches.toSet(),
          );
        } else {
          await rig.app.closeRetirement();
          expect(rig.app.stage, AppStage.storageBlocked);
        }
      },
    );
  }

  test('native modal lifecycle does not cancel intent and native closure preserves custody', () async {
    final launch = Completer<RetirementStatus>();
    rig.retirement.onLaunch = (_) => launch.future;
    rig.app.openRetirement();
    final pending = rig.app.launchRetirement();
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      rig.app.onLifecycle(state);
    }
    await settle();
    expect(rig.retirement.cancellations, isEmpty);
    expect(rig.app.retirementBusy, isTrue);
    expect(rig.app.stage, AppStage.retirement);
    launch.complete(RetirementStatus.cancelled);
    await pending;
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await settle();
    expect(rig.retirement.cancellations, isEmpty);
    expect(rig.app.inventory?.state, VaultState.locked);
    expect(
      AppCopy.optional(rig.app.retirementMessage),
      contains('Removal cancelled.'),
    );
    final reads = rig.vault.inspections;
    expect(rig.app.hasViewingContext, isFalse);
    await rig.app.closeRetirement();
    await settle();
    expect(rig.vault.inspections, reads + 1);
    expect(rig.vault.authenticatedInspections, 0);
    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.hasViewingContext, isTrue);
    expect(rig.app.homeAccessUnavailable, isFalse);
    expect(rig.app.accountNameAvailable, isTrue);
    expect(rig.app.accountDisplayName, rig.names.stored);
    expect(rig.app.canEditAccountAvatar, isTrue);
    expect(rig.app.accountAvatar, rig.avatars.stored);
  });

  test('native cancellation without background restores presentation without inspection', () async {
    final reads = rig.vault.inspections;
    rig.app.openRetirement();
    await rig.app.launchRetirement();
    await rig.app.closeRetirement();
    await settle();
    expect(rig.vault.inspections, reads);
    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.hasViewingContext, isTrue);
    expect(rig.app.homeAccessUnavailable, isFalse);
    expect(rig.app.accountNameAvailable, isTrue);
    expect(rig.app.accountAvatar, rig.avatars.stored);
  });

  test(
    'foreground observation stays blocked after uncertain retirement cleanup',
    () async {
      rig.retirement.onLaunch = (_) =>
          Future.error(const NativeFailure('vault_storage'));
      final reads = rig.vault.inspections;
      rig.app.openRetirement();
      await rig.app.launchRetirement();
      rig.app.onLifecycle(AppLifecycleState.paused);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await settle();

      await rig.app.closeRetirement();
      expect(rig.vault.inspections, reads);
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.accountNameAvailable, isFalse);
      expect(rig.app.canEditAccountAvatar, isFalse);
      expect(rig.app.canAttemptRecovery, isFalse);
    },
  );

  test(
    'returning before native cancellation waits to refresh the base context',
    () async {
      rig.passphrase.selected = WalletContextKind.passphrase;
      await rig.app.refreshInventory();
      final launch = Completer<RetirementStatus>();
      rig.retirement.onLaunch = (_) => launch.future;
      rig.retirement.onCancel = (_) => launch.future;
      rig.app.openRetirement();
      final pending = rig.app.launchRetirement();
      final reads = rig.vault.inspections;

      rig.app.onLifecycle(AppLifecycleState.paused);
      // Actual background ends the native hidden-wallet selection.
      rig.passphrase.selected = WalletContextKind.base;
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await settle();
      expect(rig.vault.inspections, reads);
      expect(rig.app.hasViewingContext, isFalse);
      expect(rig.app.accountAvatars.allowed, isFalse);

      launch.complete(RetirementStatus.cancelled);
      await pending;
      expect(rig.vault.inspections, reads);
      await rig.app.closeRetirement();
      await settle();
      expect(rig.vault.inspections, reads + 1);
      expect(rig.vault.authenticatedInspections, 0);
      expect(rig.app.hasPassphraseWallet, isFalse);
      expect(rig.app.homeAccessUnavailable, isFalse);
      expect(rig.app.accountNameAvailable, isTrue);
      expect(rig.app.accountDisplayName, rig.names.stored);
      expect(rig.app.accountAvatar, rig.avatars.stored);
      expect(rig.retirement.cancellations, rig.retirement.launches);
    },
  );

  for (final code in ['vault_authentication_required', 'vault_storage']) {
    test(
      'cancelled removal does not hide a foreground $code failure',
      () async {
        rig.app.openRetirement();
        await rig.app.launchRetirement();
        rig.app.onLifecycle(AppLifecycleState.paused);
        rig.app.onLifecycle(AppLifecycleState.resumed);
        await settle();
        final reads = rig.vault.inspections;
        rig.vault.onInventory = () => Future.error(NativeFailure(code));

        await rig.app.closeRetirement();
        await settle();
        expect(rig.vault.inspections, reads + 1);
        expect(rig.vault.authenticatedInspections, 0);
        expect(rig.app.stage, AppStage.storageBlocked);
        expect(rig.app.hasViewingContext, isFalse);
        expect(rig.app.accountNameAvailable, isFalse);
        expect(rig.app.canEditAccountAvatar, isFalse);
      },
    );
  }

  test(
    'cancellation cannot restore an unavailable native viewing context',
    () async {
      rig.app.openRetirement();
      await rig.app.launchRetirement();
      rig.app.onLifecycle(AppLifecycleState.paused);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await settle();
      rig.passphrase.selected = WalletContextKind.unavailable;
      final reads = rig.vault.inspections;

      await rig.app.closeRetirement();
      await settle();
      expect(rig.vault.inspections, reads + 1);
      expect(rig.app.hasViewingContext, isFalse);
      expect(rig.app.homeAccessUnavailable, isTrue);
      expect(rig.app.accountNameAvailable, isFalse);
      expect(rig.app.canEditAccountAvatar, isFalse);
    },
  );

  test('credential inactivity resumes without cancelling the pending native removal', () async {
    final launch = Completer<RetirementStatus>();
    rig.retirement.onLaunch = (_) => launch.future;
    rig.app.openRetirement();
    final pending = rig.app.launchRetirement();
    final reads = rig.vault.inspections;
    rig.app.onLifecycle(AppLifecycleState.inactive);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await settle();
    expect(rig.retirement.cancellations, isEmpty);
    expect(rig.app.retirementBusy, isTrue);
    expect(rig.vault.inspections, reads);
    rig.empty();
    launch.complete(RetirementStatus.removed);
    await pending;
    expect(rig.app.stage, AppStage.welcome);
    expect(rig.vault.inspections, reads + 1);
    expect(rig.retirement.cancellations, isEmpty);
  });

  test('background preserves native commitment and resume reconciles a missing reply before proof', () async {
    final launch = Completer<RetirementStatus>();
    rig.retirement.onLaunch = (_) => launch.future;
    rig.retirement.onCancel = (_) async => RetirementStatus.removed;
    rig.app.openRetirement();
    final pending = rig.app.launchRetirement();
    final reads = rig.vault.inspections;
    rig.app.onLifecycle(AppLifecycleState.paused);
    await settle();
    expect(rig.retirement.cancellations, isEmpty);
    expect(rig.vault.inspections, reads);
    expect(rig.app.retirementBusy, isTrue);
    rig.empty();
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await pending;
    expect(rig.retirement.cancellations, rig.retirement.launches);
    expect(rig.vault.inspections, reads + 1);
    expect(rig.app.stage, AppStage.welcome);
    launch.complete(RetirementStatus.removed);
    await settle();
    expect(rig.app.stage, AppStage.welcome);
  });

  test(
    'cleanup uncertainty arriving during fresh-empty proof is permanent',
    () async {
      final launch = Completer<RetirementStatus>();
      final proof = Completer<VaultInventory>();
      rig.retirement.onLaunch = (_) => launch.future;
      rig.retirement.onCancel = (_) async => RetirementStatus.removed;
      rig.vault.onInventory = () => proof.future;
      rig.app.openRetirement();
      final pending = rig.app.launchRetirement();
      final close = rig.app.closeRetirement();
      await settle();
      launch.completeError(const NativeFailure('vault_storage'));
      await settle();
      proof.complete(
        VaultInventory.fromNative({
          'version': 1,
          'state': 'empty',
          'recoveryEligible': false,
        }),
      );
      await Future.wait([pending, close]);
      expect(rig.app.stage, AppStage.retirement);
      expect(rig.app.storageProblem.kind, VaultProblemKind.cleanupUncertain);
      expect(rig.app.canCheckRetirement, isFalse);
      expect(rig.app.canAttemptRecovery, isFalse);
    },
  );

  test(
    'successful retirement clears an unverified setup expectation',
    () async {
      await rig.dispose();
      rig = RetirementRig();
      rig.empty();
      await rig.app.refreshInventory();
      await rig.prepare();
      rig.recovery.onLaunch = () async => RecoveryOutcome.completed;
      await rig.app.launchRecovery(RecoveryMode.create);
      expect(rig.app.stage, AppStage.storageBlocked);
      rig.retirement.onLaunch = (_) async => RetirementStatus.removed;
      rig.app.openRetirement();
      await rig.app.launchRetirement();
      expect(rig.app.stage, AppStage.welcome);
      await rig.prepare();
      expect(rig.app.canAttemptRecovery, isTrue);
    },
  );

  test('background invalidates an already pending empty proof and waits for a fresh resumed read', () async {
    await rig.fault();
    final stale = Completer<VaultInventory>();
    var proofReads = 0;
    rig.retirement.onLaunch = (_) async => RetirementStatus.removed;
    rig.vault.onInventory = () {
      proofReads++;
      return proofReads == 1
          ? stale.future
          : Future.value(
              VaultInventory.fromNative({
                'version': 1,
                'state': 'empty',
                'recoveryEligible': false,
              }),
            );
    };
    rig.app.openRetirement();
    final pending = rig.app.launchRetirement();
    await settle();
    expect(proofReads, 1);
    rig.app.onLifecycle(AppLifecycleState.paused);
    stale.complete(
      VaultInventory.fromNative({
        'version': 1,
        'state': 'empty',
        'recoveryEligible': false,
      }),
    );
    await settle();
    expect(rig.app.custodyFault, isNotNull);
    expect(proofReads, 1);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await pending;
    expect(proofReads, 2);
    expect(rig.app.stage, AppStage.welcome);
  });

  test('duplicate close joins one exact cancel before navigation', () async {
    final launch = Completer<RetirementStatus>(),
        cancel = Completer<RetirementStatus>();
    rig.retirement.onLaunch = (_) => launch.future;
    rig.retirement.onCancel = (_) => cancel.future;
    rig.app.openRetirement();
    final pending = rig.app.launchRetirement();
    final first = rig.app.closeRetirement(), second = rig.app.closeRetirement();
    await settle();
    expect(rig.retirement.cancellations, rig.retirement.launches);
    expect(rig.app.stage, AppStage.retirement);
    cancel.complete(RetirementStatus.cancelled);
    await Future.wait([pending, first, second]);
    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.hasLockedVault, isTrue);
    launch.complete(RetirementStatus.cancelled);
    await settle();
    expect(rig.app.stage, AppStage.shell);
  });

  test(
    'query cleanup failure blocks without even requesting empty inventory',
    () async {
      rig.retirement.onLaunch = (_) =>
          Future.error(const NativeFailure('retirement_unconfirmed'));
      rig.retirement.onCancel = (_) =>
          Future.error(const NativeFailure('vault_storage'));
      final reads = rig.vault.inspections;
      rig.app.openRetirement();
      await rig.app.launchRetirement();
      expect(rig.vault.inspections, reads);
      expect(rig.app.storageProblem.kind, VaultProblemKind.cleanupUncertain);
      expect(rig.app.canCheckRetirement, isFalse);
      expect(rig.app.canAttemptRecovery, isFalse);
    },
  );

  for (final purpose in ['request', 'address']) {
    test(
      '$purpose late cleanup failure blocks a pending empty proof',
      () async {
        final (oldRead, fail) = await retiredChildCleanup(rig, purpose);
        final proof = Completer<VaultInventory>();
        rig.retirement.onLaunch = (_) async => RetirementStatus.removed;
        rig.vault.onInventory = () => proof.future;
        rig.app.openRetirement();
        final pending = rig.app.launchRetirement();
        await settle();
        fail();
        await oldRead;
        await settle();
        expect(
          purpose == 'request'
              ? rig.app.requests.hasCleanupFault
              : rig.app.addresses.hasCleanupFault,
          isTrue,
        );
        proof.complete(
          VaultInventory.fromNative({
            'version': 1,
            'state': 'empty',
            'recoveryEligible': false,
          }),
        );
        await pending;
        expect(rig.app.stage, AppStage.retirement);
        expect(rig.app.canCheckRetirement, isFalse);
        expect(rig.app.storageProblem.kind, VaultProblemKind.cleanupUncertain);
      },
    );

    test(
      '$purpose late cleanup after cancelled retirement returns from guidance to storage status',
      () async {
        final (oldRead, fail) = await retiredChildCleanup(rig, purpose);
        rig.app.openRecoveryGuide();
        rig.app.openRetirement();
        final receipt = Completer<RetirementStatus>();
        rig.retirement.onLaunch = (_) => receipt.future;
        final pending = rig.app.launchRetirement();
        fail();
        await oldRead;
        await settle();
        receipt.complete(RetirementStatus.cancelled);
        await pending;
        await rig.app.closeRetirement();
        expect(rig.app.stage, AppStage.recoveryGuide);
        final reads = rig.vault.inspections;
        await rig.app.closeRecoveryGuide();
        expect(rig.app.stage, AppStage.storageBlocked);
        expect(rig.app.storageProblem.kind, VaultProblemKind.cleanupUncertain);
        expect(rig.vault.inspections, reads);
      },
    );
  }

  for (final purpose in ['account', 'phrase', 'request', 'address']) {
    for (final afterProof in [false, true]) {
      test(
        '$purpose late fault survives intent cancellation but is retired only by empty proof, afterProof=$afterProof',
        () async {
          late void Function() fail;
          late Future<void> oldRead;
          if (purpose == 'account') {
            final read = Completer<AccountDisplay>();
            rig.account.onReveal = () => read.future;
            rig.app.openAccountReveal();
            rig.app.acknowledgeAccount(true);
            oldRead = rig.app.revealAccount();
            fail = () => read.completeError(const CustodyFault.corrupt());
            await settle();
            await rig.app.closeAccountReveal();
          } else if (purpose == 'phrase') {
            final read = Completer<PhraseOutcome>();
            rig.phrase.onLaunch = () => read.future;
            rig.app.openPhraseView();
            rig.app.acknowledgePhrase(true);
            oldRead = rig.app.launchPhraseView();
            fail = () => read.completeError(const CustodyFault.corrupt());
            await settle();
            await rig.app.closePhraseView();
          } else if (purpose == 'request') {
            final read = Completer<SharedSpendScanSession>();
            rig.request.onStart = (_) => read.future;
            oldRead = rig.app.openRequestReview();
            fail = () => read.completeError(const CustodyFault.corrupt());
            await settle();
            await rig.app.closeRequestReview();
          } else {
            final read = Completer<AddressVerification>();
            rig.address.onVerify = (_, _) => read.future;
            rig.app.openAddressCheck();
            await rig.app.addresses.start();
            final id = rig.app.addresses.operationId!,
                handle = rig.app.addresses.scanHandle!;
            rig.app.addresses.acceptCameraResult(id, handle, {
              'ok': true,
              'handle': handle,
              'status': 'addressAccepted',
            });
            oldRead = Future<void>.value();
            fail = () => read.completeError(const CustodyFault.corrupt());
            await settle();
            await rig.app.closeAddressCheck();
          }
          rig.app.openRetirement();
          if (!afterProof) {
            fail();
            await oldRead;
            await settle();
            expect(rig.app.custodyFault, isNotNull);
            await rig.app.launchRetirement();
            await rig.app.closeRetirement();
            expect(rig.app.stage, AppStage.storageBlocked);
            expect(rig.app.custodyFault, isNotNull);
            rig.app.openRetirement();
          }
          rig.retirement.onLaunch = (_) async => RetirementStatus.removed;
          rig.empty();
          await rig.app.launchRetirement();
          expect(rig.app.stage, AppStage.welcome);
          if (afterProof) {
            fail();
            await oldRead;
            await settle();
          }
          expect(rig.app.custodyFault, isNull);
          expect(rig.app.stage, AppStage.welcome);
        },
      );
    }
  }
}
