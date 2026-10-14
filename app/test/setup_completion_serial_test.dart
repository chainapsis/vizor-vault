import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/recovery_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/seal_controller.dart';

import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/request_fakes.dart';

void main() {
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
      addressService: RecordingAddressService(),
      vaultService: vault,
      recoveryService: recovery,
      accountService: RecordingAccountService(),
      reviewScanService: RecordingReviewScanService(),
    );
  });

  tearDown(() {
    app.dispose();
    signer.dispose();
  });

  Future<void> prepareSetup() async {
    await app.refreshInventory();
    app.stage = AppStage.protection;
    await app.runCapabilityProbe();
    expect(app.selectedProfile, RecoveryProfile.androidStrongBox);
    expect(app.canAttemptRecovery, isTrue);
  }

  test('bootstrap and limited shell do not emit completion', () async {
    vault
      ..state = VaultState.locked
      ..profile = RecoveryProfile.androidStrongBox.wireId;
    await app.refreshInventory();
    expect(app.stage, AppStage.shell);
    expect(app.setupCompletionSerial, 0);

    await app.runCapabilityProbe();
    app.openLimitedShell();
    expect(app.setupCompletionSerial, 0);
  });

  test('cancelled setup does not emit completion', () async {
    await prepareSetup();
    vault
      ..state = VaultState.locked
      ..profile = RecoveryProfile.androidStrongBox.wireId;

    await app.launchRecovery(RecoveryMode.create);
    expect(app.setupCompletionSerial, 0);
  });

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
        expect(app.setupCompletionSerial, 1);
        expect(app.stage, AppStage.shell);

        await app.refreshInventory();
        app.openLimitedShell();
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
      expect(app.setupCompletionSerial, 1);
      await app.refreshInventory();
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
        }),
      );
      await Future<void>.delayed(Duration.zero);
      expect(app.setupCompletionSerial, 0);
      expect(app.recoveryBusy, isTrue);

      vault.onInventory = null;
      vault
        ..state = VaultState.locked
        ..profile = RecoveryProfile.androidStrongBox.wireId;
      app.setActive(true);
      await launch;
      expect(app.setupCompletionSerial, 1);
      await app.refreshInventory();
      expect(app.setupCompletionSerial, 1);
    },
  );
}
