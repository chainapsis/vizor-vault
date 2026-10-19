import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/data/recovery_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/seal_controller.dart';

import 'support/custody_fakes.dart';
import 'support/address_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late CustodyObservationNative native;
  late SealController signer;
  late MemoryVaultService vault;
  late RecordingRecoveryService recovery;
  late AppController app;

  setUp(() {
    native = CustodyObservationNative();
    signer = SealController(native);
    vault = MemoryVaultService();
    recovery = RecordingRecoveryService();
    app = AppController(
      signer,
      passphraseService: PassphraseFake(),
      addressService: RecordingAddressService(),
      vaultService: vault,
      recoveryService: recovery,
      accountService: RecordingAccountService(),
      sharedSpendService: RecordingSharedSpendService(),
    );
  });
  tearDown(() {
    app.dispose();
    signer.dispose();
  });
  Future<void> ready() async {
    await app.refreshInventory();
    app.stage = AppStage.protection;
    await app.runCapabilityProbe();
  }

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

  test('inspection failure cannot create an empty vault state', () async {
    vault.onInventory = () => Future.error(const NativeFailure('vault_busy'));
    await app.refreshInventory();
    expect(app.stage, AppStage.storageBlocked);
    expect(app.inventory, isNull);
    await app.launchRecovery(RecoveryMode.create);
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
        app.begin();
        app.inspectProtection();
        app.openLimitedShell();
        app.openSyntheticReview();
        app.openPhraseView();
        if (profile != null) {
          expect(app.stage, AppStage.phraseView);
          await app.closePhraseView();
        }
        app.openAccountReveal();
        await app.launchRecovery(RecoveryMode.create);
        expect(app.stage, AppStage.storageBlocked);
        expect(recovery.calls, isEmpty);
      }
      vault.state = VaultState.locked;
      vault.profile = RecoveryProfile.androidStrongBox.wireId;
      await app.refreshInventory();
      expect(app.stage, AppStage.shell);
      expect(app.hasLockedVault, isTrue);
      expect(app.recoveryMessage, isNull);
    },
  );

  test('runtime observation permits setup while physical acceptance remains pending', () async {
    await ready();
    expect(app.canAttemptRecovery, isTrue);
    expect(signer.capability!.physicalValidation, isFalse);
    await app.launchRecovery(RecoveryMode.restore);
    expect(recovery.calls.single, (
      RecoveryMode.restore,
      RecoveryProfile.androidStrongBox,
    ));
    expect(app.inventory!.state, VaultState.empty);
    expect(app.recoveryMessage, contains('cancelled'));
  });

  for (final (platform, profile, expected) in [
    (
      'android',
      RecoveryProfile.androidStrongBox.wireId,
      RecoveryProfile.androidStrongBox,
    ),
    ('ios', RecoveryProfile.iosKeychain.wireId, RecoveryProfile.iosKeychain),
  ]) {
    test(
      'restore entry probes once and directly launches safe $platform custody',
      () async {
        native.platform = platform;
        native.profile = profile;
        await app.refreshInventory();

        await app.beginRestore();

        expect(native.probeCalls, 1);
        expect(recovery.calls, [(RecoveryMode.restore, expected)]);
        expect(app.stage, AppStage.welcome);
        expect(app.recoveryMessage, isNull);
      },
    );
  }

  test('explicit TEE restore cancellation returns to Welcome after empty inspection', () async {
    native.profile = RecoveryProfile.androidTee.wireId;
    await app.refreshInventory();
    await app.beginRestore();
    app.selectRecoveryProfile(RecoveryProfile.androidTee);

    await app.launchRecovery(RecoveryMode.restore);

    expect(recovery.calls, [
      (RecoveryMode.restore, RecoveryProfile.androidTee),
    ]);
    expect(app.inventory?.state, VaultState.empty);
    expect(app.stage, AppStage.welcome);
    expect(app.recoveryMessage, isNull);
  });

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

      await app.beginRestore();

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

      await app.beginRestore();

      expect(app.stage, AppStage.storageBlocked);
      expect(app.inventory, isNull);
    },
  );

  test('manual create cancellation stays on its protection origin', () async {
    await ready();

    await app.launchRecovery(RecoveryMode.create);

    expect(app.stage, AppStage.protection);
    expect(app.recoveryMessage, contains('cancelled'));
  });

  test(
    'restore entry leaves TEE-only protection for explicit guidance',
    () async {
      native.profile = RecoveryProfile.androidTee.wireId;
      await app.refreshInventory();

      await app.beginRestore();

      expect(native.probeCalls, 1);
      expect(app.stage, AppStage.protection);
      expect(app.selectedProfile, isNull);
      expect(recovery.calls, isEmpty);
    },
  );

  test(
    'restore entry does not probe current custody from another network',
    () async {
      vault
        ..state = VaultState.networkMismatch
        ..profile = RecoveryProfile.androidStrongBox.wireId
        ..recoveryEligible = true;
      await app.refreshInventory();

      await app.beginRestore();

      expect(app.stage, AppStage.storageBlocked);
      expect(native.probeCalls, 0);
      expect(recovery.calls, isEmpty);
    },
  );

  test(
    'back invalidates a delayed restore probe before native launch',
    () async {
      final probe = Completer<Map<String, dynamic>>();
      native.onProbe = () => probe.future;
      await app.refreshInventory();

      final pending = app.beginRestore();
      await Future<void>.delayed(Duration.zero);
      expect(app.stage, AppStage.protection);
      await app.goBack();
      expect(app.stage, AppStage.welcome);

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
            'hardwareAuthentication': true,
          },
        ],
      });
      await pending;

      expect(recovery.calls, isEmpty);
      expect(app.stage, AppStage.welcome);
    },
  );

  test(
    'back invalidates restore while previous signer cleanup is pending',
    () async {
      final resetStarted = Completer<void>();
      final releaseReset = Completer<void>();
      native.onCall = (command) async {
        if (command['op'] == 'reset') {
          resetStarted.complete();
          await releaseReset.future;
        }
        return {'ok': true};
      };
      await app.refreshInventory();

      final pending = app.beginRestore();
      await resetStarted.future;
      expect(app.stage, AppStage.protection);

      await app.goBack();
      expect(app.stage, AppStage.welcome);
      releaseReset.complete();
      await pending;

      expect(recovery.calls, isEmpty);
      expect(app.stage, AppStage.welcome);
    },
  );

  test(
    'back invalidates explicit TEE restore while signer cleanup is pending',
    () async {
      native.profile = RecoveryProfile.androidTee.wireId;
      await app.refreshInventory();
      await app.beginRestore();
      expect(app.stage, AppStage.protection);
      expect(app.selectedProfile, isNull);
      app.selectRecoveryProfile(RecoveryProfile.androidTee);

      final resetStarted = Completer<void>();
      final releaseReset = Completer<void>();
      native.onCall = (command) async {
        if (command['op'] == 'reset') {
          resetStarted.complete();
          await releaseReset.future;
        }
        return {'ok': true};
      };

      final pending = app.launchRecovery(RecoveryMode.restore);
      await resetStarted.future;
      await app.goBack();
      expect(app.stage, AppStage.welcome);
      releaseReset.complete();
      await pending;

      expect(recovery.calls, isEmpty);
      expect(app.stage, AppStage.welcome);
    },
  );

  test(
    'background invalidates explicit TEE restore during signer cleanup',
    () async {
      native.profile = RecoveryProfile.androidTee.wireId;
      await app.refreshInventory();
      await app.beginRestore();
      app.selectRecoveryProfile(RecoveryProfile.androidTee);

      final resetStarted = Completer<void>();
      final releaseReset = Completer<void>();
      native.onCall = (command) async {
        if (command['op'] == 'reset') {
          resetStarted.complete();
          await releaseReset.future;
        }
        return {'ok': true};
      };

      final pending = app.launchRecovery(RecoveryMode.restore);
      await resetStarted.future;
      app.setActive(false);
      app.setActive(true);
      releaseReset.complete();
      await pending;

      expect(recovery.calls, isEmpty);
      expect(app.stage, AppStage.protection);
    },
  );

  test(
    'background invalidates a delayed restore probe before native launch',
    () async {
      final probe = Completer<Map<String, dynamic>>();
      native.onProbe = () => probe.future;
      await app.refreshInventory();

      final pending = app.beginRestore();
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
            'hardwareAuthentication': true,
          },
        ],
      });
      await pending;

      expect(recovery.calls, isEmpty);
    },
  );

  test('TEE requires an explicit separate choice and unavailable profiles cannot launch', () async {
    native.profile = 'android-tee';
    await ready();
    expect(app.selectedProfile, isNull);
    await app.launchRecovery(RecoveryMode.create);
    expect(recovery.calls, isEmpty);
    app.selectRecoveryProfile(RecoveryProfile.androidTee);
    expect(app.canAttemptRecovery, isTrue);
    native.status = 'unverified';
    await app.runCapabilityProbe();
    expect(app.selectedProfile, isNull);
    await app.launchRecovery(RecoveryMode.create);
    expect(recovery.calls, isEmpty);
  });

  test(
    'completed setup requires fresh inventory with the exact profile',
    () async {
      await ready();
      recovery.onLaunch = () async {
        vault.state = VaultState.locked;
        vault.profile = RecoveryProfile.androidStrongBox.wireId;
        return RecoveryOutcome.completed;
      };
      await app.launchRecovery(RecoveryMode.restore);
      expect(app.stage, AppStage.shell);
      expect(app.hasLockedVault, isTrue);
      expect(vault.inspections, 2);
      expect(signer.capability!.physicalValidation, isFalse);
    },
  );

  test('completed with absent or mismatched storage fails closed until exact observation', () async {
    await ready();
    recovery.onLaunch = () async => RecoveryOutcome.completed;
    await app.launchRecovery(RecoveryMode.create);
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
      await app.launchRecovery(RecoveryMode.create);
      expect(app.stage, AppStage.storageBlocked);
      expect(app.storageProblem.title, 'Vault setup is unverified');
      expect(
        app.storageProblem.description,
        isNot(contains('Storage inspection code:')),
      );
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
      expect(native.calls, [
        {'op': 'reset'},
      ]);

      vault.onInventory = null;
      vault.state = VaultState.locked;
      vault.profile = RecoveryProfile.androidStrongBox.wireId;
      await app.refreshInventory();
      expect(app.stage, AppStage.shell);
      expect(
        app.storageProblem.description,
        isNot(contains('Storage inspection code:')),
      );
    },
  );

  test(
    'launch is exclusive and stale completion after disposal does not navigate',
    () async {
      await ready();
      final completion = Completer<RecoveryOutcome>();
      recovery.onLaunch = () => completion.future;
      final first = app.launchRecovery(RecoveryMode.create);
      await Future<void>.delayed(Duration.zero);
      await app.launchRecovery(RecoveryMode.restore);
      app.begin();
      expect(app.stage, AppStage.protection);
      expect(recovery.calls.length, 1);
      app.dispose();
      app = AppController(
        signer,
        passphraseService: PassphraseFake(),
        addressService: RecordingAddressService(),
        vaultService: vault,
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
    'only a deliberate inspection authenticates after a passive iOS rejection',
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
      expect(app.storageProblem.title, 'Vault locked');
      expect(vault.authenticatedInspections, 0);
      await app.inspectStorage();
      expect(vault.authenticatedInspections, 1);
      expect(app.stage, AppStage.shell);
      expect(native.calls, isEmpty);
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
    app.onLifecycle(AppLifecycleState.paused);
    completion.complete(
      VaultInventory.fromNative({
        'version': 1,
        'state': 'locked',
        'profile': 'ios-keychain-device-passcode',
        'recoveryEligible': true,
      }),
    );
    app.onLifecycle(AppLifecycleState.resumed);
    await task;
    await Future<void>.delayed(Duration.zero);
    expect(app.stage, AppStage.storageBlocked);
    expect(app.hasLockedVault, isFalse);
    expect(vault.authenticatedInspections, 1);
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
      for (final failure in [
        'vault_busy',
        'vault_inactive',
        'vault_storage',
        'invalid_vault_inventory',
      ]) {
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
      final pending = app.launchRecovery(RecoveryMode.restore);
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
    await app.launchRecovery(RecoveryMode.restore);
    expect(app.stage, AppStage.storageBlocked);
    await app.refreshInventory();
    expect(app.stage, AppStage.storageBlocked);
    expect(app.canAttemptRecovery, isFalse);
    expect(app.recoveryMessage, contains('cleanup'));
  });

  test(
    'leaving a resumed review inspects storage after native cancellation',
    () async {
      await ready();
      app.openSyntheticReview();
      app.setActive(false);
      vault.state = VaultState.inconsistent;
      app.setActive(true);
      expect(vault.inspections, 1);
      await app.closeSyntheticReview();
      expect(vault.inspections, 2);
      expect(app.stage, AppStage.storageBlocked);
      expect(app.canAttemptRecovery, isFalse);
    },
  );

  test(
    'leaving a review while inactive waits for the resumed inventory',
    () async {
      await ready();
      app.openSyntheticReview();
      app.setActive(false);
      await app.closeSyntheticReview();
      expect(app.stage, AppStage.loading);
      expect(vault.inspections, 1);
      vault.state = VaultState.locked;
      vault.profile = RecoveryProfile.androidStrongBox.wireId;
      app.setActive(true);
      await Future<void>.delayed(Duration.zero);
      expect(app.stage, AppStage.shell);
      expect(app.hasLockedVault, isTrue);
    },
  );
}
