// Reproductions from the independent re-review of the deferred foreground
// read after the umbrella merge.
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';
import 'package:vizor_vault/features/recovery/native/phrase_view_client.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final selectionRetired in [false, true]) {
    test(
      'refused removal drains one foreground read at exit, selectionRetired=$selectionRetired',
      () async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        rig.retirement.onLaunch = (_) =>
            Future.error(const NativeFailure('vault_busy'));
        rig.retirement.onCancel = (_) =>
            Future.error(const NativeFailure('vault_busy'));
        rig.app.openRetirement();
        await rig.app.launchRetirement();
        expect(rig.app.canCheckRetirement, isTrue);
        final before = rig.vault.inspections;
        final receipt = Completer<RetirementStatus>();
        rig.retirement.onCancel = (_) => receipt.future;
        rig.app.onLifecycle(AppLifecycleState.hidden);
        if (selectionRetired) rig.walletSelections.retire(1);
        rig.app.onLifecycle(AppLifecycleState.resumed);
        await settle();
        expect(rig.vault.inspections, before);
        receipt.complete(RetirementStatus.absent);
        await settle();
        await rig.app.closeRetirement();
        expect(rig.app.stage, AppStage.shell);
        expect(rig.app.canCheckRetirement, isFalse);
        expect(rig.app.accountNameAvailable, isTrue);
        expect(rig.vault.inspections, before + 1);
        rig.app.onLifecycle(AppLifecycleState.inactive);
        rig.app.onLifecycle(AppLifecycleState.resumed);
        await settle();
        expect(rig.vault.inspections, before + 1);
      },
    );
  }

  test(
    'a later storage recheck settles the blocked-origin foreground read',
    () async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      rig.vault.profile = 'android-tee';
      await rig.app.refreshInventory();
      expect(rig.app.stage, AppStage.storageBlocked);
      rig.app.openPhraseView();
      rig.vault.profile = 'android-strongbox';
      rig.app.acknowledgePhrase(true);
      final reply = Completer<PhraseOutcome>();
      final cleanup = Completer<void>();
      rig.phrase.onLaunch = () => reply.future;
      rig.phrase.onCancel = () => cleanup.future;
      final viewing = rig.app.launchPhraseView();
      await settle();
      rig.app.onLifecycle(AppLifecycleState.hidden);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await settle();
      cleanup.complete();
      await rig.app.closePhraseView();
      reply.complete(PhraseOutcome.closed);
      await viewing;
      expect(rig.app.stage, AppStage.storageBlocked);
      await rig.app.inspectStorage();
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.accountNameAvailable, isTrue);
      final afterRecovery = rig.vault.inspections;
      rig.app.openAccountReveal();
      expect(rig.app.stage, AppStage.accountReveal);
      await rig.app.closeAccountReveal();
      expect(rig.app.stage, AppStage.shell);
      expect(rig.vault.inspections, afterRecovery);
    },
  );
}
