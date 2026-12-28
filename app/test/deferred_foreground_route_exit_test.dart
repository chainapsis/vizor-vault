// Reproductions from the independent review of the deferred foreground read.
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'support/custody_fakes.dart';

import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'support/passphrase_fakes.dart';

import 'package:vizor_vault/features/account/native/account_client.dart';

import 'account_service_test.dart' show fixture;
import 'account_name_app_controller_test.dart'
    show RecordingAccountDisplayNameStore;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'account cleanup reloads the name once at exit, not on a transient resume',
    () async {
      final signer = VaultController(CustodyObservationNative());
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      );
      final account = RecordingAccountService();
      final names = RecordingAccountDisplayNameStore()
        ..stored = AccountDisplayName.fromLocalInput('Custom');
      Completer<void>? hidden;
      final app = AppController(
        signer,
        vaultService: vault,
        passphraseService: PassphraseFake(sessions: vault.sessions),
        accountService: account,
        accountDisplayNameStore: names,
        waitForHiddenFrame: () => hidden?.future ?? Future<void>.value(),
      );
      addTearDown(() async {
        app.dispose();
        signer.dispose();
        await account.privacy.close();
      });
      account.onReveal = () async => AccountDisplay.fromNative(fixture());
      await app.refreshInventory();
      app.openAccountReveal();
      app.acknowledgeAccount(true);
      await app.revealAccount();
      expect(app.accountDisplay, isNotNull);
      hidden = Completer<void>();
      final before = vault.inspections;
      app.onLifecycle(AppLifecycleState.hidden);
      app.onLifecycle(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      expect(app.stage, AppStage.accountReveal);
      expect(app.accountNameAvailable, isFalse);
      expect(vault.inspections, before);
      hidden.complete();
      await app.closeAccountReveal();
      expect(app.stage, AppStage.shell);
      expect(app.signingAccountLabel, 'Custom');
      expect(vault.inspections, before + 1);
      app.onLifecycle(AppLifecycleState.inactive);
      app.onLifecycle(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      expect(vault.inspections, before + 1);
    },
  );
}
