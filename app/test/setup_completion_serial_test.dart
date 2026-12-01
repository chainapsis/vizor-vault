import 'support/setup_test_steps.dart';

import 'package:vizor_vault/core/copy/vault_copy.dart';

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';

import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late CustodyObservationNative native;
  late VaultController signer;
  late MemoryVaultService vault;
  late RecordingRecoveryService recovery;
  late RecordingAccountService account;
  late RecordingPhraseService phrase;
  late RecordingSharedSpendService requests;
  late RecordingAddressService addresses;
  late RequestCamera requestCamera;
  late RequestCamera addressCamera;
  late AppController app;
  late RecordingWalletSelectionEvents walletSelections;

  setUp(() {
    walletSelections = RecordingWalletSelectionEvents();
    native = CustodyObservationNative();
    signer = VaultController(native);
    vault = MemoryVaultService();
    recovery = RecordingRecoveryService();
    account = RecordingAccountService();
    phrase = RecordingPhraseService();
    requests = RecordingSharedSpendService()..installChannel();
    addresses = RecordingAddressService();
    requestCamera = RequestCamera();
    addressCamera = RequestCamera();
    app = AppController(
      signer,
      passphraseService: PassphraseFake(),
      addressService: addresses,
      addressCameraService: addressCamera,
      vaultService: vault,
      walletSelectionEvents: walletSelections,
      recoveryService: recovery,
      accountService: account,
      phraseService: phrase,
      sharedSpendService: requests,
      requestCameraService: requestCamera,
    );
  });

  tearDown(() async {
    await app.requests.close();
    app.dispose();
    signer.dispose();
    await requests.dispose();
    await walletSelections.close();
  });

  Future<void> prepareSetup() async {
    await app.refreshInventory();
    await app.begin();
    app.continueSetupIntroduction();
    await app.inspectProtection();
    expect(app.selectedProfile, RecoveryProfile.androidStrongBox);
    expect(app.canAttemptRecovery, isTrue);
  }

  Future<void> completeSetup() async {
    await prepareSetup();
    recovery.onLaunch = () async {
      vault
        ..state = VaultState.locked
        ..profile = RecoveryProfile.androidStrongBox.wireId;
      return RecoveryOutcome.completed;
    };
    await app.launchRecovery(RecoveryMode.create);
    expect(app.setupReadyPending, isTrue);
    expect(app.recoveryMessage, isNull);
    app.openCompletedVault();
    if (app.setupConnectActive) await app.deferSetupConnection();
  }

  for (final (mode, expectedMessage) in [
    (RecoveryMode.create, AppMessage.recoveryScreenshotDiscarded),
    (RecoveryMode.restore, AppMessage.recoveryScreenshotExposure),
  ]) {
    test('${mode.name} screenshot uses its exact setup outcome', () async {
      recovery.onLaunch = () async =>
          throw const NativeFailure('vault_recovery_screenshot_exposure');
      if (mode == RecoveryMode.restore) {
        await app.refreshInventory();
        await restoreThroughPreparation(app);
      } else {
        await prepareSetup();
        await app.launchRecovery(mode);
      }
      final origin = mode == RecoveryMode.restore
          ? AppStage.welcome
          : AppStage.protection;
      expect(app.stage, origin);
      expect(recovery.calls.single.$1, mode);
      expect(app.recoveryMessage, expectedMessage);
      expect(app.setupCompletionSerial, 0);
      if (mode == RecoveryMode.restore) {
        expect(
          AppCopy.message(app.recoveryMessage!),
          isNot(contains('new words')),
        );
        await app.reviewRecoveryWordExposure();
        expect(app.stage, AppStage.recoveryGuide);
        expect(app.recoveryTopic, RecoveryTopic.phraseExposure);
        await app.closeRecoveryGuide();
        expect(app.stage, origin);
      } else {
        expect(
          AppCopy.message(app.recoveryMessage!),
          'Setup stopped because a screenshot was taken. Nothing was saved, so that secret passphrase won\'t be used. Delete the screenshot, then start setup again.',
        );
        final topicBefore = app.recoveryTopic;
        await app.reviewRecoveryWordExposure();
        expect(app.stage, origin);
        expect(app.recoveryTopic, topicBefore);
        expect(app.recoveryTopic, isNot(RecoveryTopic.phraseExposure));
      }
      expect(app.setupCompletionSerial, 0);
    });
  }

  for (final mode in RecoveryMode.values) {
    test(
      '${mode.name} storage uncertainty overrides screenshot-mode copy',
      () async {
        recovery.onLaunch = () async =>
            throw const NativeFailure('vault_storage');
        if (mode == RecoveryMode.restore) {
          await app.refreshInventory();
          await restoreThroughPreparation(app);
        } else {
          await prepareSetup();
          await app.launchRecovery(mode);
        }

        expect(recovery.calls.single.$1, mode);
        expect(app.stage, AppStage.storageBlocked);
        expect(app.recoveryMessage, AppMessage.setupCleanupUncertain);
        expect(app.canAttemptRecovery, isFalse);
      },
    );
  }

  test(
    'phrase screenshot links exposure guidance after exact phrase close',
    () async {
      vault
        ..state = VaultState.locked
        ..profile = RecoveryProfile.androidStrongBox.wireId;
      await app.refreshInventory();
      phrase.onLaunch = () async =>
          throw const NativeFailure('vault_recovery_screenshot_exposure');
      app.openPhraseView();
      app.acknowledgePhrase(true);
      await app.launchPhraseView();
      expect(app.phraseMessage, AppMessage.phraseScreenshotExposure);
      await app.reviewRecoveryWordExposure();
      expect(app.stage, AppStage.recoveryGuide);
      expect(app.recoveryTopic, RecoveryTopic.phraseExposure);
      await app.closeRecoveryGuide();
      expect(app.stage, AppStage.shell);
    },
  );

  test('ordinary empty setup cannot open a recovery guide', () async {
    await prepareSetup();
    expect(app.canOpenRecoveryGuide, isFalse);
    app.openRecoveryGuide(topic: RecoveryTopic.phraseExposure);
    expect(app.stage, AppStage.protection);
  });

  for (final (code, message) in [
    ('vault_recovery_interrupted', AppMessage.recoveryInterrupted),
    ('vault_screen_capture_active', AppMessage.recoveryScreenCaptureActive),
  ]) {
    test(
      'Welcome restore preserves the factual presentation reason $code',
      () async {
        await app.refreshInventory();
        recovery.onLaunch = () async => throw NativeFailure(code);
        await restoreThroughPreparation(app);
        expect(app.stage, AppStage.welcome);
        expect(app.recoveryMessage, message);
        expect(app.setupCompletionSerial, 0);
        expect(AppCopy.message(message), isNot(contains('Restore using')));
      },
    );
  }

  test(
    'starting create clears a previous restore presentation failure',
    () async {
      await app.refreshInventory();
      recovery.onLaunch = () async =>
          throw const NativeFailure('vault_recovery_interrupted');
      await restoreThroughPreparation(app);
      expect(app.stage, AppStage.welcome);
      expect(app.recoveryMessage, AppMessage.recoveryInterrupted);

      await app.begin();

      expect(app.stage, AppStage.checklist);
      expect(app.recoveryMessage, isNull);
    },
  );

  test('backup exhaustion close returns silently to Welcome', () async {
    await prepareSetup();
    recovery.onLaunch = () async =>
        RecoveryOutcome.cancelledAfterBackupExhaustion;

    await app.launchRecovery(RecoveryMode.create);

    expect(app.stage, AppStage.welcome);
    expect(app.recoveryMessage, isNull);
    expect(app.inventory?.state, VaultState.empty);
  });

  test('ordinary create cancellation stays on device protection', () async {
    await prepareSetup();
    recovery.onLaunch = () async => RecoveryOutcome.cancelled;

    await app.launchRecovery(RecoveryMode.create);

    expect(app.stage, AppStage.protection);
    expect(app.recoveryMessage, AppMessage.setupCancelled);
  });

  for (final outcome in [
    RecoveryOutcome.cancelled,
    RecoveryOutcome.cancelledAfterBackupExhaustion,
  ]) {
    test(
      'native host concealment preserves the exact unsaved $outcome result',
      () async {
        await prepareSetup();
        final closed = Completer<RecoveryOutcome>();
        recovery.onLaunch = () => closed.future;
        final launch = app.launchRecovery(RecoveryMode.create);
        while (recovery.calls.isEmpty) {
          await Future<void>.delayed(Duration.zero);
        }
        app.onLifecycle(AppLifecycleState.inactive);
        app.onLifecycle(AppLifecycleState.hidden);
        app.onLifecycle(AppLifecycleState.resumed);
        closed.complete(outcome);
        await launch;

        expect(app.inventory?.state, VaultState.empty);
        expect(app.setupCompletionSerial, 0);
        expect(
          app.stage,
          outcome == RecoveryOutcome.cancelled
              ? AppStage.protection
              : AppStage.welcome,
        );
        expect(
          app.recoveryMessage,
          outcome == RecoveryOutcome.cancelled
              ? AppMessage.setupCancelled
              : null,
        );
      },
    );
  }

  test('retired credentials still cannot publish setup completion', () async {
    await prepareSetup();
    final closed = Completer<RecoveryOutcome>();
    recovery.onLaunch = () => closed.future;
    final launch = app.launchRecovery(RecoveryMode.create);
    while (recovery.calls.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    app.onLifecycle(AppLifecycleState.inactive);
    walletSelections.retire(1);
    app.onLifecycle(AppLifecycleState.hidden);
    app.onLifecycle(AppLifecycleState.resumed);
    vault
      ..state = VaultState.locked
      ..profile = RecoveryProfile.androidStrongBox.wireId;
    closed.complete(RecoveryOutcome.completed);
    await launch;

    expect(app.setupCompletionSerial, 0);
    expect(app.recoveryMessage, isNot(AppMessage.setupCompleted));
  });

  test('unsaved exhaustion still requires fresh empty inventory', () async {
    await prepareSetup();
    recovery.onLaunch = () async {
      app.onLifecycle(AppLifecycleState.inactive);
      app.onLifecycle(AppLifecycleState.hidden);
      app.onLifecycle(AppLifecycleState.resumed);
      vault
        ..state = VaultState.locked
        ..profile = RecoveryProfile.androidStrongBox.wireId;
      return RecoveryOutcome.cancelledAfterBackupExhaustion;
    };
    await app.launchRecovery(RecoveryMode.create);

    expect(app.stage, AppStage.storageBlocked);
    expect(app.setupCompletionSerial, 0);
    expect(app.inventory?.state, VaultState.locked);
  });

  test('create interruption returns to Welcome after resumed fresh empty inventory', () async {
    await prepareSetup();
    final interrupted = Completer<RecoveryOutcome>();
    recovery.onLaunch = () => interrupted.future;

    final launch = app.launchRecovery(RecoveryMode.create);
    while (recovery.calls.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    app.onLifecycle(AppLifecycleState.inactive);
    app.onLifecycle(AppLifecycleState.hidden);
    app.onLifecycle(AppLifecycleState.paused);
    interrupted.completeError(
      const NativeFailure('vault_recovery_interrupted'),
    );
    await Future<void>.delayed(Duration.zero);
    expect(app.recoveryBusy, isTrue);

    app.onLifecycle(AppLifecycleState.resumed);
    await launch;

    expect(app.stage, AppStage.welcome);
    expect(app.recoveryMessage, AppMessage.recoveryInterrupted);
    expect(app.selectedProfile, isNull);
    expect(app.inventory?.state, VaultState.empty);
    expect(app.setupCompletionSerial, 0);
  });

  for (final (name, configureInventory, expectedStage)
      in <(String, void Function(MemoryVaultService), AppStage)>[
        (
          'deferred inventory',
          (vault) =>
              vault.onInventory = () async =>
                  throw const NativeFailure('vault_busy'),
          AppStage.protection,
        ),
        (
          'storage fault',
          (vault) =>
              vault.onInventory = () async =>
                  throw const NativeFailure('vault_storage'),
          AppStage.storageBlocked,
        ),
        (
          'locked inventory',
          (vault) => vault
            ..state = VaultState.locked
            ..profile = RecoveryProfile.androidStrongBox.wireId,
          AppStage.shell,
        ),
      ]) {
    test('create interruption keeps the safe route for $name', () async {
      await prepareSetup();
      configureInventory(vault);
      recovery.onLaunch = () async =>
          throw const NativeFailure('vault_recovery_interrupted');

      await app.launchRecovery(RecoveryMode.create);

      expect(app.stage, expectedStage);
      expect(app.stage, isNot(AppStage.welcome));
      expect(app.recoveryMessage, AppMessage.recoveryInterrupted);
      expect(app.selectedProfile, RecoveryProfile.androidStrongBox);
      expect(app.setupCompletionSerial, 0);
    });
  }

  test('setup completion notice is dismissible without clearing connection guidance', () async {
    await completeSetup();
    expect(app.connectionIntroductionPending, isTrue);

    app.dismissRecoveryMessage();

    expect(app.recoveryMessage, isNull);
    expect(app.connectionIntroductionPending, isTrue);
  });

  test('bootstrap and later inventory checks do not emit completion', () async {
    vault
      ..state = VaultState.locked
      ..profile = RecoveryProfile.androidStrongBox.wireId;
    await app.refreshInventory();
    expect(app.stage, AppStage.shell);
    expect(app.setupCompletionSerial, 0);

    await app.refreshInventory();
    expect(app.setupCompletionSerial, 0);
  });

  test(
    'native inactive setup uses the approved generic interruption notice',
    () async {
      await prepareSetup();
      recovery.onLaunch = () async =>
          throw const NativeFailure('vault_inactive');
      await app.launchRecovery(RecoveryMode.create);
      expect(app.recoveryMessage, AppMessage.setupInterrupted);
      expect(app.setupCompletionSerial, 0);
    },
  );

  test('cancelled setup does not emit completion', () async {
    await prepareSetup();
    vault
      ..state = VaultState.locked
      ..profile = RecoveryProfile.androidStrongBox.wireId;

    await app.launchRecovery(RecoveryMode.create);
    expect(app.setupCompletionSerial, 0);
  });

  test(
    'checking protection restores the preferred profile after reset',
    () async {
      await app.refreshInventory();
      await app.begin();
      await app.runCapabilityProbe();
      app.selectedProfile = null;

      await app.inspectProtection();

      expect(app.stage, AppStage.protection);
      expect(app.selectedProfile, RecoveryProfile.androidStrongBox);
      expect(app.canAttemptRecovery, isTrue);
    },
  );

  for (final mode in RecoveryMode.values) {
    test(
      '${mode.name} emits once after an exact fresh locked observation',
      () async {
        await prepareSetup();
        recovery.onLaunch = () async {
          vault
            ..state = VaultState.locked
            ..profile = RecoveryProfile.androidStrongBox.wireId;
          return RecoveryOutcome.completed;
        };

        await app.launchRecovery(mode);
        expect(app.setupReadyPending, isTrue);
        expect(app.setupCompletionSerial, 0);
        app.openCompletedVault();
        if (app.setupConnectActive) await app.deferSetupConnection();
        expect(app.setupCompletionSerial, 1);
        expect(app.stage, AppStage.shell);

        await app.refreshInventory();
        expect(app.setupCompletionSerial, 1);
      },
    );
  }

  test(
    'mismatched locked inventory cannot emit before the exact profile',
    () async {
      await prepareSetup();
      recovery.onLaunch = () async {
        vault
          ..state = VaultState.locked
          ..profile = RecoveryProfile.androidTee.wireId;
        return RecoveryOutcome.completed;
      };

      await app.launchRecovery(RecoveryMode.restore);
      expect(app.setupCompletionSerial, 0);
      expect(app.stage, AppStage.storageBlocked);
      await app.refreshInventory();
      expect(app.setupCompletionSerial, 0);

      vault.profile = RecoveryProfile.androidStrongBox.wireId;
      await app.refreshInventory();
      if (app.setupReadyPending) app.openCompletedVault();
      if (app.setupConnectActive) await app.deferSetupConnection();
      expect(app.setupCompletionSerial, 1);
      await app.refreshInventory();
      if (app.setupReadyPending) app.openCompletedVault();
      if (app.setupConnectActive) await app.deferSetupConnection();
      expect(app.setupCompletionSerial, 1);
    },
  );

  test(
    'late matching observation while inactive cannot emit completion',
    () async {
      await prepareSetup();
      final delayedInventory = Completer<VaultInventory>();
      recovery.onLaunch = () async => RecoveryOutcome.completed;
      vault.onInventory = () => delayedInventory.future;

      final launch = app.launchRecovery(RecoveryMode.create);
      while (vault.inspections < 2) {
        await Future<void>.delayed(Duration.zero);
      }
      app.setActive(false);
      delayedInventory.complete(
        VaultInventory.fromNative({
          'version': 1,
          'state': 'locked',
          'profile': RecoveryProfile.androidStrongBox.wireId,
          'recoveryEligible': true,
        }),
      );
      await Future<void>.delayed(Duration.zero);
      expect(app.setupCompletionSerial, 0);
      expect(app.inventoryBusy, isFalse);
      expect(app.canAttemptRecovery, isFalse);

      vault.onInventory = null;
      vault
        ..state = VaultState.locked
        ..profile = RecoveryProfile.androidStrongBox.wireId;
      app.setActive(true);
      await launch;
      expect(app.setupReadyPending, isTrue);
      app.openCompletedVault();
      if (app.setupConnectActive) await app.deferSetupConnection();
      expect(app.setupCompletionSerial, 1);
      await app.refreshInventory();
      if (app.setupReadyPending) app.openCompletedVault();
      if (app.setupConnectActive) await app.deferSetupConnection();
      expect(app.setupCompletionSerial, 1);
    },
  );

  for (final task in ['account', 'phrase', 'signing', 'address']) {
    test('$task keeps the introduction until a QR is shown', () async {
      await completeSetup();
      expect(app.connectionIntroductionPending, isTrue);

      switch (task) {
        case 'account':
          app.openAccountReveal();
          await app.revealAccount();
          expect(account.reveals, isEmpty);
          expect(app.connectionIntroductionPending, isTrue);
          expect(app.recoveryMessage, isNull);
          app.acknowledgeAccount(true);
          await app.revealAccount();
          expect(account.reveals, hasLength(1));
        case 'phrase':
          app.openPhraseView();
          await app.launchPhraseView();
          expect(phrase.launches, isEmpty);
          expect(app.connectionIntroductionPending, isTrue);
          expect(app.recoveryMessage, isNull);
          app.acknowledgePhrase(true);
          await app.launchPhraseView();
          expect(phrase.launches, hasLength(1));
        case 'signing':
          requestCamera.onPermission = () async => false;
          await app.openRequestReview();
          expect(requests.starts, isEmpty);
          expect(app.connectionIntroductionPending, isTrue);
          expect(app.recoveryMessage, isNull);
          requestCamera.onPermission = () async => true;
          await app.requests.start();
          expect(requests.starts, hasLength(1));
        case 'address':
          app.openAddressCheck();
          addressCamera.onPermission = () async => false;
          await app.addresses.start();
          expect(addresses.starts, isEmpty);
          expect(app.connectionIntroductionPending, isTrue);
          expect(app.recoveryMessage, isNull);
          addressCamera.onPermission = () async => true;
          await app.addresses.start();
          expect(addresses.starts, hasLength(1));
      }

      expect(app.connectionIntroductionPending, isTrue);
      expect(app.recoveryMessage, isNull);
      expect(app.setupCompletionSerial, 1);
      if (task == 'phrase') await app.closePhraseView();
    });
  }

  for (final message in [
    AppMessage.setupCancelled,
    AppMessage.custodyCleanupUncertain,
    AppMessage.setupUnverified,
  ]) {
    test('admitted work preserves non-success status: $message', () async {
      vault
        ..state = VaultState.locked
        ..profile = RecoveryProfile.androidStrongBox.wireId;
      await app.refreshInventory();
      app.recoveryMessage = message;

      await app.openRequestReview();

      expect(requests.starts, hasLength(1));
      expect(app.recoveryMessage, message);
      expect(app.setupCompletionSerial, 0);
    });
  }
}
