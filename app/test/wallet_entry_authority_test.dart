import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;

import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('terminal adoption publishes the exact session and rejects selection replacement', () async {
    final r = RetirementRig();
    addTearDown(r.dispose);
    await r.app.refreshInventory();
    WalletSelectionController.observe('0100000000000000');
    final current = r.app.credentialContext(CredentialFlow.unlock);
    expect(
      current.accept!(
        const CredentialResult(
          CredentialOutcome.completed,
          '0200000000000000',
          false,
          null,
        ),
      ),
      isTrue,
    );
    expect(WalletSelectionController.latest, '0200000000000000');
    final stale = r.app.credentialContext(CredentialFlow.unlock);
    WalletSelectionController.observe('0300000000000000');
    expect(
      stale.accept!(
        const CredentialResult(
          CredentialOutcome.completed,
          '0400000000000000',
          false,
          null,
        ),
      ),
      isFalse,
    );
    expect(WalletSelectionController.latest, '0300000000000000');
    WalletSelectionController.observe(null);
  });

  test(
    'a caller without its private owner cannot adopt a completed result',
    () async {
      final r = RetirementRig();
      addTearDown(r.dispose);
      await r.app.refreshInventory();
      final selection = WalletSelectionController.latest;
      final context = r.app.credentialContext(CredentialFlow.account);
      expect(
        context.accept!(
          const CredentialResult(
            CredentialOutcome.completed,
            null,
            false,
            null,
          ),
        ),
        isFalse,
      );
      expect(WalletSelectionController.latest, selection);
      WalletSelectionController.observe(null);
    },
  );
  test('background grace restores Home only after native context readback without a new credential', () async {
    final r = RetirementRig();
    addTearDown(r.dispose);
    await r.app.refreshInventory();
    expect(r.app.stage, AppStage.shell);
    final entries = r.vault.authenticatedInspections;
    r.app.onLifecycle(AppLifecycleState.inactive);
    r.app.onLifecycle(AppLifecycleState.paused);
    expect(r.app.hasViewingContext, isFalse);
    final context = Completer<WalletContextKind>();
    r.passphrase.onContext = () => context.future;
    r.app.onLifecycle(AppLifecycleState.resumed);
    await settle();
    expect(r.app.hasViewingContext, isFalse);
    expect(r.vault.authenticatedInspections, entries);
    context.complete(WalletContextKind.base);
    await settle();
    expect(r.app.stage, AppStage.shell);
    expect(r.app.hasViewingContext, isTrue);
    expect(r.vault.authenticatedInspections, entries);
  });

  test('native retirement during background grace still requires fresh credential entry', () async {
    final r = RetirementRig();
    addTearDown(r.dispose);
    await r.app.refreshInventory();
    final entries = r.vault.authenticatedInspections;
    r.app.onLifecycle(AppLifecycleState.paused);
    r.walletSelections.retire(1);
    r.app.onLifecycle(AppLifecycleState.resumed);
    await settle();
    expect(r.vault.authenticatedInspections, entries + 1);
  });

  test(
    'unconfirmed grace readback uses confirmed Lock instead of cached Home',
    () async {
      final r = RetirementRig();
      addTearDown(r.dispose);
      await r.app.refreshInventory();
      final entries = r.vault.authenticatedInspections;
      r.app.onLifecycle(AppLifecycleState.paused);
      r.passphrase.selected = WalletContextKind.unavailable;
      r.vault.onEntry = () async {
        r.passphrase.selected = WalletContextKind.base;
        return VaultEntryOpened(await r.vault.inventory());
      };
      r.app.onLifecycle(AppLifecycleState.resumed);
      await settle();
      await settle();
      expect(r.vault.walletLocks, 1);
      expect(r.vault.authenticatedInspections, entries + 1);
      expect(r.app.hasViewingContext, isTrue);
    },
  );

  test(
    'late grace readback cannot restore a native-retired selection',
    () async {
      final r = RetirementRig();
      addTearDown(r.dispose);
      await r.app.refreshInventory();
      r.app.onLifecycle(AppLifecycleState.paused);
      final context = Completer<WalletContextKind>();
      r.passphrase.onContext = () => context.future;
      r.app.onLifecycle(AppLifecycleState.resumed);
      await settle();
      final newEntry = Completer<VaultEntryResult>();
      r.vault.onEntry = () => newEntry.future;
      r.walletSelections.retire(1);
      context.complete(WalletContextKind.base);
      await settle();
      expect(r.app.hasViewingContext, isFalse);
      expect(r.vault.walletLocks, 1);
      r.passphrase.onContext = null;
      newEntry.complete(VaultEntryOpened(await r.vault.inventory()));
      await settle();
      expect(r.app.hasViewingContext, isTrue);
    },
  );
}
