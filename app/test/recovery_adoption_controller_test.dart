import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/data/phrase_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/product_shell.dart';
import 'package:seal/ui/seal_controller.dart';
import 'package:seal/ui/vault_problem.dart';

import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  AppController buildApp(
    SealController signer,
    MemoryVaultService vault,
    RecordingPhraseService phrase,
    RecordingAdoptionService adoption,
  ) => AppController(
    signer,
    passphraseService: PassphraseFake(),
    vaultService: vault,
    phraseService: phrase,
    adoptionService: adoption,
    accountService: RecordingAccountService(),
    addressService: RecordingAddressService(),
    sharedSpendService: RecordingSharedSpendService(),
  );

  test(
    'exact foreign custody permits phrase access and returns to storage block',
    () async {
      final signer = SealController(CustodyObservationNative());
      final vault = MemoryVaultService(
        state: VaultState.networkMismatch,
        profile: 'android-strongbox',
        recoveryEligible: true,
      );
      final phrase = RecordingPhraseService();
      final app = buildApp(
        signer,
        vault,
        phrase,
        RecordingAdoptionService(isSupported: false),
      );
      addTearDown(app.dispose);
      addTearDown(signer.dispose);

      await app.refreshInventory();
      expect(app.stage, AppStage.storageBlocked);
      expect(app.storageProblem.kind, VaultProblemKind.storedNetworkMismatch);
      expect(app.hasLockedVault, isFalse);
      expect(app.canViewRecoveryWords, isTrue);
      expect(app.canAttemptRecovery, isFalse);

      app.openPhraseView();
      expect(app.stage, AppStage.phraseView);
      app.acknowledgePhrase(true);
      await app.launchPhraseView();
      expect(phrase.launches, hasLength(1));
      await app.closePhraseView();
      expect(app.stage, AppStage.storageBlocked);
      expect(app.canViewRecoveryWords, isTrue);
    },
  );

  test(
    'iOS adoption uses native operation then refreshes selected custody',
    () async {
      final signer = SealController(CustodyObservationNative());
      final vault = MemoryVaultService(
        state: VaultState.adoptionRequired,
        profile: 'ios-keychain-device-passcode',
        recoveryEligible: true,
      );
      final phrase = RecordingPhraseService();
      final adoption = RecordingAdoptionService();
      adoption.onLaunch = (_) async {
        vault.state = VaultState.locked;
      };
      final app = buildApp(signer, vault, phrase, adoption);
      addTearDown(app.dispose);
      addTearDown(signer.dispose);

      await app.refreshInventory();
      expect(app.stage, AppStage.storageBlocked);
      expect(app.storageProblem.kind, VaultProblemKind.adoptionRequired);
      expect(app.canAdoptVaultNetwork, isTrue);
      expect(app.canViewRecoveryWords, isTrue);
      await app.adoptVaultNetwork();
      expect(adoption.launches.single, matches(RegExp(r'^[a-f0-9]{64}$')));
      expect(app.inventory?.state, VaultState.locked);
      expect(app.stage, AppStage.shell);
      expect(app.adoptionMessage, 'Vault update completed.');
    },
  );

  test('incomplete adoption stays backup-blocked and Android never launches adoption', () async {
    final signer = SealController(CustodyObservationNative());
    final vault = MemoryVaultService(
      state: VaultState.adoptionIncomplete,
      profile: 'ios-keychain-device-passcode',
      recoveryEligible: false,
    );
    final adoption = RecordingAdoptionService(isSupported: false);
    final app = buildApp(
      signer,
      vault,
      RecordingPhraseService()..onLaunch = () async => PhraseOutcome.closed,
      adoption,
    );
    addTearDown(app.dispose);
    addTearDown(signer.dispose);

    await app.refreshInventory();
    expect(app.storageProblem.kind, VaultProblemKind.adoptionIncomplete);
    expect(app.canViewRecoveryWords, isFalse);
    expect(app.canAdoptVaultNetwork, isFalse);
    await app.adoptVaultNetwork();
    expect(adoption.launches, isEmpty);
  });

  for (final (failure, finalState, message) in [
    (
      'vault_cancelled',
      VaultState.adoptionRequired,
      'Vault update cancelled. Your stored vault was not changed.',
    ),
    (
      'vault_denied',
      VaultState.adoptionRequired,
      'Device authentication was denied. Your stored vault was not changed.',
    ),
    (null, VaultState.locked, 'Vault update completed.'),
  ]) {
    test('adoption $failure waits for foreground custody inspection', () async {
      final signer = SealController(CustodyObservationNative());
      final vault = MemoryVaultService(
        state: VaultState.adoptionRequired,
        profile: 'ios-keychain-device-passcode',
        recoveryEligible: true,
      );
      final completed = Completer<void>();
      final adoption = RecordingAdoptionService()
        ..onLaunch = (_) => completed.future;
      final app = buildApp(signer, vault, RecordingPhraseService(), adoption);
      addTearDown(app.dispose);
      addTearDown(signer.dispose);
      await app.refreshInventory();

      final attempt = app.adoptVaultNetwork();
      app.onLifecycle(AppLifecycleState.paused);
      vault.state = finalState;
      vault.recoveryEligible = finalState != VaultState.adoptionIncomplete;
      if (failure == null) {
        completed.complete();
      } else {
        completed.completeError(NativeFailure(failure));
      }
      await Future<void>.delayed(Duration.zero);
      expect(app.adoptionMessage, message);
      expect(app.adoptionBusy, isTrue);
      expect(app.inventoryBusy, isFalse);
      expect(vault.inspections, 1);
      expect(app.canAdoptVaultNetwork, isFalse);
      expect(app.hasLockedVault, isFalse);

      app.onLifecycle(AppLifecycleState.resumed);
      await attempt;
      expect(vault.inspections, 2);
      expect(vault.authenticatedInspections, 0);
      expect(app.adoptionBusy, isFalse);
      expect(app.inventoryBusy, isFalse);
      expect(app.inventory?.state, finalState);
      expect(
        app.stage,
        finalState == VaultState.locked
            ? AppStage.shell
            : AppStage.storageBlocked,
      );
      expect(app.hasLockedVault, finalState == VaultState.locked);
      expect(app.canAdoptVaultNetwork, finalState != VaultState.locked);
    });
  }

  test('uncertain adoption requires restart across inventory refresh and lifecycle', () async {
    final signer = SealController(CustodyObservationNative());
    final vault = MemoryVaultService(
      state: VaultState.adoptionRequired,
      profile: 'ios-keychain-device-passcode',
      recoveryEligible: true,
    );
    final adoption = RecordingAdoptionService()
      ..onLaunch = (_) async {
        vault.state = VaultState.adoptionIncomplete;
        vault.recoveryEligible = false;
        throw const NativeFailure('vault_adoption_uncertain');
      };
    final app = buildApp(signer, vault, RecordingPhraseService(), adoption);
    addTearDown(app.dispose);
    addTearDown(signer.dispose);

    await app.refreshInventory();
    await app.adoptVaultNetwork();
    expect(
      app.adoptionMessage,
      'The vault update could not be confirmed. Close and reopen the app before continuing.',
    );
    expect(app.inventory?.state, VaultState.adoptionIncomplete);
    expect(app.storageProblem.kind, VaultProblemKind.cleanupUncertain);
    expect(app.canAdoptVaultNetwork, isFalse);
    expect(app.canViewRecoveryWords, isFalse);
    expect(app.hasLockedVault, isFalse);
    expect(app.canAttemptRecovery, isFalse);
    app.openAccountReveal();
    expect(app.stage, AppStage.storageBlocked);

    await app.refreshInventory();
    app.onLifecycle(AppLifecycleState.paused);
    app.onLifecycle(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    await app.refreshInventory();
    expect(app.storageProblem.kind, VaultProblemKind.cleanupUncertain);
    expect(app.canAdoptVaultNetwork, isFalse);
    expect(app.hasLockedVault, isFalse);

    await app.adoptVaultNetwork();
    expect(adoption.launches, hasLength(1));
  });

  test('incomplete adoption remains retryable and can finish safely', () async {
    final signer = SealController(CustodyObservationNative());
    final vault = MemoryVaultService(
      state: VaultState.adoptionIncomplete,
      profile: 'ios-keychain-device-passcode',
      recoveryEligible: false,
    );
    final adoption = RecordingAdoptionService();
    var attempts = 0;
    adoption.onLaunch = (_) async {
      attempts++;
      if (attempts == 1) {
        throw const NativeFailure('vault_adoption_incomplete');
      }
      vault.state = VaultState.locked;
      vault.recoveryEligible = true;
    };
    final app = buildApp(signer, vault, RecordingPhraseService(), adoption);
    addTearDown(app.dispose);
    addTearDown(signer.dispose);

    await app.refreshInventory();
    expect(app.canAdoptVaultNetwork, isTrue);
    await app.adoptVaultNetwork();
    expect(app.storageProblem.kind, VaultProblemKind.adoptionIncomplete);
    expect(app.canAdoptVaultNetwork, isTrue);
    expect(
      app.adoptionMessage,
      'The vault update needs to be checked again before signing.',
    );

    await app.adoptVaultNetwork();
    expect(adoption.launches, hasLength(2));
    expect(app.inventory?.state, VaultState.locked);
    expect(app.stage, AppStage.shell);
    expect(app.adoptionMessage, 'Vault update completed.');
  });

  test(
    'adoption ignores an inventory reply invalidated by background',
    () async {
      final signer = SealController(CustodyObservationNative());
      final vault = MemoryVaultService(
        state: VaultState.adoptionRequired,
        profile: 'ios-keychain-device-passcode',
        recoveryEligible: true,
      );
      final adoption = RecordingAdoptionService();
      final app = buildApp(signer, vault, RecordingPhraseService(), adoption);
      addTearDown(app.dispose);
      addTearDown(signer.dispose);
      await app.refreshInventory();

      final oldInspection = Completer<VaultInventory>();
      final inspectionStarted = Completer<void>();
      vault.onInventory = () {
        inspectionStarted.complete();
        return oldInspection.future;
      };
      final attempt = app.adoptVaultNetwork();
      await inspectionStarted.future;
      app.onLifecycle(AppLifecycleState.paused);
      vault.onInventory = null;
      vault.state = VaultState.adoptionIncomplete;
      vault.recoveryEligible = false;
      oldInspection.complete(
        VaultInventory.fromNative({
          'version': 1,
          'state': 'locked',
          'profile': 'ios-keychain-device-passcode',
          'recoveryEligible': true,
        }),
      );
      await Future<void>.delayed(Duration.zero);
      expect(app.hasLockedVault, isFalse);
      expect(app.adoptionBusy, isTrue);
      expect(app.inventoryBusy, isFalse);

      app.onLifecycle(AppLifecycleState.resumed);
      await attempt;
      expect(vault.inspections, 3);
      expect(app.inventory?.state, VaultState.adoptionIncomplete);
      expect(app.stage, AppStage.storageBlocked);
      expect(app.storageProblem.kind, VaultProblemKind.adoptionIncomplete);
      expect(app.hasLockedVault, isFalse);
      expect(app.adoptionBusy, isFalse);
      expect(app.inventoryBusy, isFalse);
    },
  );

  test(
    'disposing a background adoption wait does not inspect custody',
    () async {
      final signer = SealController(CustodyObservationNative());
      final vault = MemoryVaultService(
        state: VaultState.adoptionRequired,
        profile: 'ios-keychain-device-passcode',
        recoveryEligible: true,
      );
      final completed = Completer<void>();
      final adoption = RecordingAdoptionService()
        ..onLaunch = (_) => completed.future;
      final app = buildApp(signer, vault, RecordingPhraseService(), adoption);
      addTearDown(signer.dispose);
      await app.refreshInventory();

      final attempt = app.adoptVaultNetwork();
      app.onLifecycle(AppLifecycleState.paused);
      completed.completeError(const NativeFailure('vault_cancelled'));
      await Future<void>.delayed(Duration.zero);
      expect(app.adoptionBusy, isTrue);
      expect(vault.inspections, 1);

      app.dispose();
      await attempt;
      expect(vault.inspections, 1);
      expect(vault.authenticatedInspections, 0);
      expect(adoption.cancellations, adoption.launches);
    },
  );

  testWidgets(
    'storage route explains independent backup and native adoption actions',
    (tester) async {
      final signer = SealController(CustodyObservationNative());
      final vault = MemoryVaultService(
        state: VaultState.adoptionRequired,
        profile: 'ios-keychain-device-passcode',
        recoveryEligible: true,
      );
      final app = buildApp(
        signer,
        vault,
        RecordingPhraseService(),
        RecordingAdoptionService(),
      );
      addTearDown(app.dispose);
      addTearDown(signer.dispose);
      await app.refreshInventory();

      await tester.pumpWidget(MaterialApp(home: ProductShell(controller: app)));
      await tester.pumpAndSettle();
      expect(find.text('Vault update available'), findsOneWidget);
      expect(find.text('View recovery words'), findsOneWidget);
      expect(find.text('Update vault for Mainnet'), findsOneWidget);
      expect(
        find.textContaining('recovery words can be viewed without updating'),
        findsOneWidget,
      );
    },
  );
}
