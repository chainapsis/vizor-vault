import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/recovery_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/seal_controller.dart';

import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late CustodyObservationNative native;
  late SealController signer;
  late MemoryVaultService vault;
  late RecordingRecoveryService recovery;
  late RecordingAccountService account;
  late RecordingPhraseService phrase;
  late RecordingSharedSpendService requests;
  late RecordingAddressService addresses;
  late RequestCamera requestCamera;
  late RequestCamera addressCamera;
  late AppController app;

  setUp(() {
    native = CustodyObservationNative();
    signer = SealController(native);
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
  });

  Future<void> prepareSetup() async {
    await app.refreshInventory();
    app.begin();
    for (var i = 0; i < 4; i++) {
      app.setPreparationItem(i, checked: true);
    }
    app.inspectProtection();
    await app.runCapabilityProbe();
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
    expect(
      app.recoveryMessage,
      'Vault setup completed. Keep your recovery backup safe.',
    );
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
          'recoveryEligible': true,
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

  for (final task in ['account', 'phrase', 'signing', 'address']) {
    test('$task consumes setup notice only after task admission', () async {
      await completeSetup();
      expect(app.connectionIntroductionPending, isTrue);

      switch (task) {
        case 'account':
          app.openAccountReveal();
          await app.revealAccount();
          expect(account.reveals, isEmpty);
          expect(app.recoveryMessage, isNotNull);
          app.acknowledgeAccount(true);
          await app.revealAccount();
          expect(account.reveals, hasLength(1));
        case 'phrase':
          app.openPhraseView();
          await app.launchPhraseView();
          expect(phrase.launches, isEmpty);
          expect(app.recoveryMessage, isNotNull);
          app.acknowledgePhrase(true);
          await app.launchPhraseView();
          expect(phrase.launches, hasLength(1));
        case 'signing':
          requestCamera.onPermission = () async => false;
          await app.openRequestReview();
          expect(requests.starts, isEmpty);
          expect(app.recoveryMessage, isNotNull);
          requestCamera.onPermission = () async => true;
          await app.requests.start();
          expect(requests.starts, hasLength(1));
        case 'address':
          app.openAddressCheck();
          addressCamera.onPermission = () async => false;
          await app.addresses.start();
          expect(addresses.starts, isEmpty);
          expect(app.recoveryMessage, isNotNull);
          addressCamera.onPermission = () async => true;
          await app.addresses.start();
          expect(addresses.starts, hasLength(1));
      }

      expect(app.recoveryMessage, isNull);
      expect(app.setupCompletionSerial, 1);
      if (task == 'phrase') await app.closePhraseView();
    });
  }

  for (final message in [
    'Vault setup cancelled.',
    'Custody cleanup could not be confirmed.',
    'The protected vault could not be observed.',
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
