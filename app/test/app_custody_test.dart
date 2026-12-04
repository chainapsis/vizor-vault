import 'support/setup_test_steps.dart';

import 'package:vizor_vault/core/copy/vault_copy.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart' show loadCaptureFonts;
import 'support/address_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  late CustodyObservationNative native;
  late VaultController signer;
  late MemoryVaultService vault;
  late RecordingRecoveryService recovery;
  late AppController app;
  late RecordingWalletSelectionEvents walletSelections;

  setUp(() {
    native = CustodyObservationNative();
    signer = VaultController(native);
    vault = MemoryVaultService();
    recovery = RecordingRecoveryService();
    walletSelections = RecordingWalletSelectionEvents();
    app = AppController(
      signer,
      passphraseService: PassphraseFake(),
      addressService: RecordingAddressService(),
      vaultService: vault,
      walletSelectionEvents: walletSelections,
      recoveryService: recovery,
      accountService: RecordingAccountService(),
      sharedSpendService: RecordingSharedSpendService(),
    );
  });
  tearDown(() async {
    app.dispose();
    signer.dispose();
    await walletSelections.close();
  });
  Future<void> ready() async {
    await app.refreshInventory();
    await app.begin();
    await app.inspectProtection();
  }

  test(
    'first protection action starts one assessment without another tap',
    () async {
      final observed = await CustodyObservationNative().probe();
      final probe = Completer<Map<String, dynamic>>();
      native.onProbe = () => probe.future;
      await app.refreshInventory();
      await app.begin();
      app.inspectProtection();
      await Future<void>.delayed(Duration.zero);
      try {
        expect(app.stage, AppStage.protection);
        expect(native.probeCalls, 1);
        expect(signer.busy, isTrue);
        expect(app.canAttemptRecovery, isFalse);
        app.inspectProtection();
        expect(native.probeCalls, 1);
      } finally {
        probe.complete(observed);
        await Future<void>.delayed(Duration.zero);
      }
      expect(signer.busy, isFalse);
      expect(app.selectedProfile, RecoveryProfile.androidStrongBox);
      expect(app.canAttemptRecovery, isTrue);
    },
  );

  test(
    'bootstrap routes only structurally valid empty or locked inventory',
    () async {
      await app.refreshInventory();
      expect(app.stage, AppStage.welcome);
      for (final state in [
        VaultState.missing,
        VaultState.inconsistent,
        VaultState.corrupt,
        VaultState.unavailable,
      ]) {
        vault.state = state;
        await app.refreshInventory();
        expect(app.stage, AppStage.storageBlocked);
        expect(app.canAttemptRecovery, isFalse);
      }
      vault.state = VaultState.locked;
      vault.profile = RecoveryProfile.androidStrongBox.wireId;
      await app.refreshInventory();
      expect(app.stage, AppStage.shell);
      expect(app.hasLockedVault, isTrue);
      expect(app.canAttemptRecovery, isFalse);
    },
  );

  test('transient observation cannot create an empty vault state', () async {
    vault.onInventory = () => Future.error(const NativeFailure('vault_busy'));
    await app.refreshInventory();
    expect(app.stage, AppStage.loading);
    expect(app.inventory, isNull);
    await launchRecoveryThroughLock(app, RecoveryMode.create);
    expect(recovery.calls, isEmpty);
  });

  test(
    'an established vault cannot become setup or silently change profile',
    () async {
      vault.state = VaultState.locked;
      vault.profile = RecoveryProfile.androidStrongBox.wireId;
      await app.refreshInventory();
      await app.runCapabilityProbe();
      for (final profile in [null, RecoveryProfile.androidTee.wireId]) {
        vault.state = profile == null ? VaultState.empty : VaultState.locked;
        vault.profile = profile;
        await app.refreshInventory();
        expect(app.stage, AppStage.storageBlocked);
        expect(app.hasLockedVault, isFalse);
        expect(app.canAttemptRecovery, isFalse);
        await app.begin();
        app.inspectProtection();
        app.openPhraseView();
        if (profile != null) {
          expect(app.stage, AppStage.phraseView);
          await app.closePhraseView();
        }
        app.openAccountReveal();
        await launchRecoveryThroughLock(app, RecoveryMode.create);
        expect(app.stage, AppStage.storageBlocked);
        expect(recovery.calls, isEmpty);
      }
      vault.state = VaultState.locked;
      vault.profile = RecoveryProfile.androidStrongBox.wireId;
      await app.refreshInventory();
      expect(app.stage, AppStage.shell);
      expect(app.hasLockedVault, isTrue);
      expect(AppCopy.optional(app.recoveryMessage), isNull);
    },
  );

  test('runtime observation permits setup while physical acceptance remains pending', () async {
    await ready();
    expect(app.canAttemptRecovery, isTrue);
    expect(signer.capability!.physicalValidation, isFalse);
    await launchRecoveryThroughLock(app, RecoveryMode.restore);
    expect(recovery.calls.single, (
      RecoveryMode.restore,
      RecoveryProfile.androidStrongBox,
    ));
    expect(app.inventory!.state, VaultState.empty);
    expect(AppCopy.optional(app.recoveryMessage), contains('cancelled'));
  });

  for (final (platform, profile, expected) in [
    (
      'android',
      RecoveryProfile.androidStrongBox.wireId,
      RecoveryProfile.androidStrongBox,
    ),
    (
      'android TEE',
      RecoveryProfile.androidTee.wireId,
      RecoveryProfile.androidTee,
    ),
    ('ios', RecoveryProfile.iosKeychain.wireId, RecoveryProfile.iosKeychain),
  ]) {
    test(
      'restore entry probes once and returns cancellation to safe $platform readiness',
      () async {
        native.platform = platform.startsWith('android') ? 'android' : platform;
        native.profile = profile;
        await app.refreshInventory();

        await restoreThroughPreparation(app);

        expect(native.probeCalls, 1);
        expect(recovery.calls, [(RecoveryMode.restore, expected)]);
        expect(app.stage, AppStage.protection);
        expect(AppCopy.optional(app.recoveryMessage), contains('cancelled'));
      },
    );
  }

  test(
    'Welcome restore cancellation blocks a nonempty cleanup observation',
    () async {
      recovery.onLaunch = () async {
        vault
          ..state = VaultState.locked
          ..profile = RecoveryProfile.androidStrongBox.wireId;
        return RecoveryOutcome.cancelled;
      };
      await app.refreshInventory();

      await restoreThroughPreparation(app);

      expect(app.inventory?.state, VaultState.locked);
      expect(app.stage, AppStage.storageBlocked);
    },
  );

  test(
    'Welcome restore cancellation preserves an uncertain inventory block',
    () async {
      recovery.onLaunch = () async {
        vault.onInventory = () =>
            Future.error(const NativeFailure('vault_storage'));
        return RecoveryOutcome.cancelled;
      };
      await app.refreshInventory();

      await restoreThroughPreparation(app);

      expect(app.stage, AppStage.storageBlocked);
      expect(app.inventory, isNull);
    },
  );

  test('manual create cancellation stays on its protection origin', () async {
    await ready();

    await launchRecoveryThroughLock(app, RecoveryMode.create);

    expect(app.stage, AppStage.protection);
    expect(AppCopy.optional(app.recoveryMessage), contains('cancelled'));
  });

  test('restore entry does not probe noncanonical current custody', () async {
    vault
      ..state = VaultState.corrupt
      ..profile = null
      ..recoveryEligible = false;
    await app.refreshInventory();

    await restoreThroughPreparation(app);

    expect(app.stage, AppStage.storageBlocked);
    expect(native.probeCalls, 0);
    expect(recovery.calls, isEmpty);
  });

  test(
    'back invalidates a delayed restore probe before native launch',
    () async {
      final probe = Completer<Map<String, dynamic>>();
      native.onProbe = () => probe.future;
      await app.refreshInventory();

      final pending = restoreThroughPreparation(app);
      await Future<void>.delayed(Duration.zero);
      expect(app.stage, AppStage.protection);
      await app.goBack();
      expect(app.stage, AppStage.checklist);

      probe.complete({
        'platform': 'android',
        'status': 'available',
        'physicalValidation': false,
        'details': ['Delayed observation.'],
        'profiles': [
          {
            'id': RecoveryProfile.androidStrongBox.wireId,
            'status': 'available',
            'reason': 'Delayed observation.',
            'securityLevel': 'strongbox',
          },
        ],
      });
      await pending;

      expect(recovery.calls, isEmpty);
      expect(app.stage, AppStage.checklist);
    },
  );

  test(
    'background invalidates a delayed restore probe before native launch',
    () async {
      final probe = Completer<Map<String, dynamic>>();
      native.onProbe = () => probe.future;
      await app.refreshInventory();

      final pending = restoreThroughPreparation(app);
      await Future<void>.delayed(Duration.zero);
      app.setActive(false);
      probe.complete({
        'platform': 'android',
        'status': 'available',
        'physicalValidation': false,
        'details': ['Delayed observation.'],
        'profiles': [
          {
            'id': RecoveryProfile.androidStrongBox.wireId,
            'status': 'available',
            'reason': 'Delayed observation.',
            'securityLevel': 'strongbox',
          },
        ],
      });
      await pending;

      expect(recovery.calls, isEmpty);
    },
  );

  test(
    'measured TEE is automatic for creation and unverified results block it',
    () async {
      native.profile = 'android-tee';
      await ready();
      expect(app.selectedProfile, RecoveryProfile.androidTee);
      expect(app.canAttemptRecovery, isTrue);
      await launchRecoveryThroughLock(app, RecoveryMode.create);
      expect(recovery.calls, [
        (RecoveryMode.create, RecoveryProfile.androidTee),
      ]);
      native.status = 'unverified';
      await app.runCapabilityProbe();
      expect(app.selectedProfile, isNull);
      await launchRecoveryThroughLock(app, RecoveryMode.create);
      expect(recovery.calls, hasLength(1));
    },
  );

  test(
    'completed setup requires fresh inventory with the exact profile',
    () async {
      await ready();
      recovery.onLaunch = () async {
        vault.state = VaultState.locked;
        vault.profile = RecoveryProfile.androidStrongBox.wireId;
        return RecoveryOutcome.completed;
      };
      await launchRecoveryThroughLock(app, RecoveryMode.restore);
      expect(app.stage, AppStage.shell);
      expect(app.hasLockedVault, isTrue);
      expect(vault.inspections, 2);
      expect(signer.capability!.physicalValidation, isFalse);
    },
  );

  for (final observed in [
    RecoveryProfile.androidTee,
    RecoveryProfile.androidStrongBox,
  ]) {
    test(
      'automatic TEE completion checks the recorded ${observed.name} profile',
      () async {
        native.profile = RecoveryProfile.androidTee.wireId;
        await app.refreshInventory();
        recovery.onLaunch = () async {
          vault.state = VaultState.locked;
          vault.profile = observed.wireId;
          return RecoveryOutcome.completed;
        };

        await restoreThroughPreparation(app);

        expect(recovery.calls, [
          (RecoveryMode.restore, RecoveryProfile.androidTee),
        ]);
        expect(
          app.stage,
          observed == RecoveryProfile.androidTee
              ? AppStage.shell
              : AppStage.storageBlocked,
        );
        expect(app.hasLockedVault, observed == RecoveryProfile.androidTee);
        expect(app.canAttemptRecovery, isFalse);
      },
    );
  }

  test('completed with absent or mismatched storage fails closed until exact observation', () async {
    await ready();
    recovery.onLaunch = () async => RecoveryOutcome.completed;
    await launchRecoveryThroughLock(app, RecoveryMode.create);
    expect(app.stage, AppStage.storageBlocked);
    expect(app.canAttemptRecovery, isFalse);
    vault.state = VaultState.locked;
    vault.profile = RecoveryProfile.androidTee.wireId;
    await app.refreshInventory();
    expect(app.stage, AppStage.storageBlocked);
    vault.profile = RecoveryProfile.androidStrongBox.wireId;
    await app.refreshInventory();
    expect(app.stage, AppStage.shell);
  });

  test(
    'a setup inspection code explains the failure without opening custody',
    () async {
      await ready();
      recovery.onLaunch = () async {
        vault.onInventory = () async => VaultInventory.fromNative({
          'version': 1,
          'state': 'inconsistent',
          'recoveryEligible': false,
          'inspectionCode': 'IOS-A04',
        });
        return RecoveryOutcome.completed;
      };
      await launchRecoveryThroughLock(app, RecoveryMode.create);
      expect(app.stage, AppStage.storageBlocked);
      expect(app.storageProblem.title, 'Vault setup could not be confirmed');
      expect(app.storageProblem.description, isNot(contains('Code:')));
      expect(
        app.storageProblem.inspectionCode,
        VaultInspectionCode.iosAccessibilityMismatch,
      );
      expect(app.canAttemptRecovery, isFalse);
      expect(app.hasLockedVault, isFalse);
      await app.refreshInventory();
      expect(app.stage, AppStage.storageBlocked);
      expect(vault.inspections, 3);
      expect(recovery.calls, hasLength(1));
      vault.onInventory = null;
      vault.state = VaultState.locked;
      vault.profile = RecoveryProfile.androidStrongBox.wireId;
      await app.refreshInventory();
      expect(app.stage, AppStage.shell);
      expect(app.storageProblem.description, isNot(contains('Code:')));
    },
  );

  test(
    'launch is exclusive and stale completion after disposal does not navigate',
    () async {
      await ready();
      final completion = Completer<RecoveryOutcome>();
      recovery.onLaunch = () => completion.future;
      final first = launchRecoveryThroughLock(app, RecoveryMode.create);
      await Future<void>.delayed(Duration.zero);
      await launchRecoveryThroughLock(app, RecoveryMode.restore);
      await app.begin();
      expect(app.stage, AppStage.protection);
      expect(recovery.calls.length, 1);
      app.dispose();
      app = AppController(
        signer,
        passphraseService: PassphraseFake(),
        addressService: RecordingAddressService(),
        vaultService: vault,
        walletSelectionEvents: walletSelections,
        recoveryService: recovery,
        accountService: RecordingAccountService(),
        sharedSpendService: RecordingSharedSpendService(),
      );
      completion.complete(RecoveryOutcome.completed);
      await first;
      expect(app.stage, AppStage.loading);
      expect(vault.inspections, 1);
    },
  );

  test(
    'a deliberate wallet entry retries after a keychain failure observation',
    () async {
      vault.onInventory = () async => VaultInventory.fromNative({
        'version': 1,
        'state': 'unavailable',
        'recoveryEligible': false,
        'inspectionCode': 'IOS-K03',
      });
      vault.onInspect = () async => VaultInventory.fromNative({
        'version': 1,
        'state': 'locked',
        'profile': 'ios-keychain-device-passcode',
        'recoveryEligible': true,
      });
      await app.refreshInventory();
      expect(app.stage, AppStage.storageBlocked);
      expect(app.storageProblem.title, 'Storage could not be checked');
      expect(vault.authenticatedInspections, 0);
      await app.inspectStorage();
      expect(vault.authenticatedInspections, 1);
      expect(app.stage, AppStage.shell);
      expect(recovery.calls, isEmpty);
    },
  );

  test('inspection authentication survives only temporary inactivity without duplicate queries', () async {
    vault.onInventory = () async => VaultInventory.fromNative({
      'version': 1,
      'state': 'unavailable',
      'recoveryEligible': false,
      'inspectionCode': 'IOS-K03',
    });
    final completion = Completer<VaultInventory>();
    vault.onInspect = () => completion.future;
    await app.refreshInventory();
    final task = app.inspectStorage();
    app.onLifecycle(AppLifecycleState.inactive);
    completion.complete(
      VaultInventory.fromNative({
        'version': 1,
        'state': 'locked',
        'profile': 'ios-keychain-device-passcode',
        'recoveryEligible': true,
      }),
    );
    await Future<void>.delayed(Duration.zero);
    expect(app.stage, AppStage.storageBlocked);
    app.onLifecycle(AppLifecycleState.resumed);
    await task;
    expect(app.stage, AppStage.shell);
    expect(vault.inspections, 1);
    expect(vault.authenticatedInspections, 1);
  });

  test('actual background discards a late healthy inspection and preserves blocked custody', () async {
    vault.onInventory = () async => VaultInventory.fromNative({
      'version': 1,
      'state': 'unavailable',
      'recoveryEligible': false,
      'inspectionCode': 'IOS-K03',
    });
    final completion = Completer<VaultInventory>();
    vault.onInspect = () => completion.future;
    await app.refreshInventory();
    final task = app.inspectStorage();
    walletSelections.retire(1);
    app.onLifecycle(AppLifecycleState.paused);
    completion.complete(
      VaultInventory.fromNative({
        'version': 1,
        'state': 'locked',
        'profile': 'ios-keychain-device-passcode',
        'recoveryEligible': true,
      }),
    );
    vault.onInspect = () async =>
        throw const NativeFailure('vault_unavailable');
    app.onLifecycle(AppLifecycleState.resumed);
    await task;
    await Future<void>.delayed(Duration.zero);
    expect(app.stage, AppStage.storageBlocked);
    expect(app.hasLockedVault, isFalse);
    expect(vault.authenticatedInspections, 1);
    expect(vault.walletLocks, 1);
    expect(vault.inspections, 2);
  });

  test(
    'a cancelled inspection retries authentication on the next deliberate tap',
    () async {
      vault.onInventory = () async => VaultInventory.fromNative({
        'version': 1,
        'state': 'unavailable',
        'recoveryEligible': false,
        'inspectionCode': 'IOS-K03',
      });
      var attempts = 0;
      vault.onInspect = () async => ++attempts == 1
          ? VaultInventory.fromNative({
              'version': 1,
              'state': 'unavailable',
              'recoveryEligible': false,
              'inspectionCode': 'IOS-K05',
            })
          : VaultInventory.fromNative({
              'version': 1,
              'state': 'locked',
              'profile': 'ios-keychain-device-passcode',
              'recoveryEligible': true,
            });
      await app.refreshInventory();
      await app.inspectStorage();
      expect(app.stage, AppStage.storageBlocked);
      expect(app.requiresInventoryAuthentication, isTrue);
      await app.inspectStorage();
      expect(app.stage, AppStage.shell);
      expect(vault.authenticatedInspections, 2);
      expect(vault.inspections, 1);
      expect(app.requiresInventoryAuthentication, isFalse);
    },
  );

  test(
    'a channel rejection is visible without weakening the storage gate',
    () async {
      for (final failure in ['vault_storage', 'invalid_vault_inventory']) {
        vault.onInventory = () => Future.error(NativeFailure(failure));
        await app.refreshInventory();
        expect(app.stage, AppStage.storageBlocked);
        expect(app.hasLockedVault, isFalse);
        expect(
          app.storageProblem.inspectionCode,
          VaultInspectionCode.fromFailure(failure),
        );
        expect(app.storageProblem.description, isNot(contains(failure)));
      }
      expect(vault.authenticatedInspections, 0);
    },
  );

  test(
    'completion while inactive waits for resume before reading storage',
    () async {
      await ready();
      final completion = Completer<RecoveryOutcome>();
      recovery.onLaunch = () => completion.future;
      final pending = launchRecoveryThroughLock(app, RecoveryMode.restore);
      await Future<void>.delayed(Duration.zero);
      app.setActive(false);
      completion.complete(RecoveryOutcome.cancelled);
      await Future<void>.delayed(Duration.zero);
      expect(app.recoveryBusy, isTrue);
      expect(vault.inspections, 1);
      app.setActive(true);
      await pending;
      expect(app.recoveryBusy, isFalse);
      expect(vault.inspections, 2);
    },
  );

  test('cleanup fault remains blocked even if storage looks empty', () async {
    await ready();
    recovery.onLaunch = () =>
        Future.error(const NativeFailure('vault_storage'));
    await launchRecoveryThroughLock(app, RecoveryMode.restore);
    expect(app.stage, AppStage.storageBlocked);
    await app.refreshInventory();
    expect(app.stage, AppStage.storageBlocked);
    expect(app.canAttemptRecovery, isFalse);
    expect(app.recoveryMessage, AppMessage.setupCleanupUncertain);
  });
  test('restored interruption waits for consumption and coalesces acknowledgements', () async {
    vault.setupInterrupted = true;
    await app.refreshInventory();
    expect(app.stage, AppStage.welcome);
    expect(app.recoveryMessage, AppMessage.recoveryInterrupted);
    expect(app.setupInterruptionReceipt, isNotNull);
    expect(vault.setupInterruptionAcknowledgements, 0);
    final firstReceipt = app.setupInterruptionReceipt;
    await app.refreshInventory();
    expect(app.setupInterruptionReceipt, isNot(same(firstReceipt)));
    final gate = Completer<void>();
    var attempts = 0;
    vault.onAcknowledgeSetupInterruption = () {
      attempts++;
      return gate.future;
    };
    final first = app.acknowledgeSetupInterruption();
    final duplicate = app.acknowledgeSetupInterruption();
    expect(attempts, 1);
    gate.complete();
    await Future.wait([first, duplicate]);
    expect(vault.setupInterruptionAcknowledgements, 1);
    expect(app.setupInterruptionReceipt, isNull);
    await app.refreshInventory();
    expect(app.setupInterruptionReceipt, isNull);
    expect(app.recoveryMessage, AppMessage.recoveryInterrupted);
  });

  test(
    'failed notice ACK remains available for a later fresh observation',
    () async {
      vault.setupInterrupted = true;
      await app.refreshInventory();
      vault.onAcknowledgeSetupInterruption = () =>
          Future.error(const NativeFailure('vault_inactive'));
      await app.acknowledgeSetupInterruption();
      expect(app.setupInterruptionReceipt, isNotNull);
      expect(vault.setupInterruptionAcknowledgements, 0);
      vault.onAcknowledgeSetupInterruption = null;
      await app.refreshInventory();
      await app.acknowledgeSetupInterruption();
      expect(vault.setupInterruptionAcknowledgements, 1);
      expect(app.setupInterruptionReceipt, isNull);
    },
  );

  test('leaving Welcome cannot acknowledge an undisplayed notice', () async {
    vault.setupInterrupted = true;
    await app.refreshInventory();
    await app.begin();
    await app.acknowledgeSetupInterruption();
    expect(app.setupInterruptionReceipt, isNull);
    expect(vault.setupInterruptionAcknowledgements, 0);
  });

  testWidgets(
    'Welcome renders the approved interruption notice before consuming it',
    (tester) async {
      vault.setupInterrupted = true;
      await app.refreshInventory();
      expect(vault.setupInterruptionAcknowledgements, 0);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: app),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Vault setup stopped when Vizor Vault left the screen. Nothing was saved. Start setup again.',
        ),
        findsOneWidget,
      );
      expect(vault.setupInterruptionAcknowledgements, 1);
      expect(app.setupInterruptionReceipt, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
