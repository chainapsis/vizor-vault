import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';

import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/shared_spend_fixture_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('noncanonical custody stays blocked and never offers a foreign-wallet phrase path', () async {
    final signer = VaultController(CustodyObservationNative());
    final vault = MemoryVaultService(
      state: VaultState.corrupt,
      recoveryEligible: false,
    );
    final phrase = RecordingPhraseService();
    final app = AppController(
      signer,
      passphraseService: PassphraseFake(sessions: vault.sessions),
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
    expect(app.storageProblem.kind, VaultProblemKind.corrupt);
    expect(app.hasLockedVault, isFalse);
    expect(app.canViewRecoveryWords, isFalse);
    expect(app.canAttemptRecovery, isFalse);

    app.openPhraseView();
    expect(app.stage, AppStage.storageBlocked);
    app.acknowledgePhrase(true);
    await app.launchPhraseView();
    expect(phrase.launches, isEmpty);
    await app.closePhraseView();
    expect(app.stage, AppStage.storageBlocked);
    expect(app.canViewRecoveryWords, isFalse);
  });
}
