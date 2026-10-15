import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  AppController buildApp(
    SealController signer,
    MemoryVaultService vault,
    RecordingPhraseService phrase,
    RecordingAdoptionService adoption,
  ) => AppController(
    signer,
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
        profile: 'ios-keychain-user-presence',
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
      profile: 'ios-keychain-user-presence',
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

  testWidgets(
    'storage route explains independent backup and native adoption actions',
    (tester) async {
      final signer = SealController(CustodyObservationNative());
      final vault = MemoryVaultService(
        state: VaultState.adoptionRequired,
        profile: 'ios-keychain-user-presence',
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
