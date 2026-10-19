import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/seal_controller.dart';
import 'package:seal/ui/vault_problem.dart';

import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/shared_spend_fixture_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'current foreign-network custody permits phrase access and stays blocked',
    () async {
      final signer = SealController(CustodyObservationNative());
      final vault = MemoryVaultService(
        state: VaultState.networkMismatch,
        profile: 'android-strongbox',
        recoveryEligible: true,
      );
      final phrase = RecordingPhraseService();
      final app = AppController(
        signer,
        passphraseService: PassphraseFake(),
        vaultService: vault,
        phraseService: phrase,
        accountService: RecordingAccountService(),
        addressService: RecordingAddressService(),
        sharedSpendService: RecordingSharedSpendService(),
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
}
