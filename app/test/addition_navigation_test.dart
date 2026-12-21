import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/setup/screens/how_it_works_screen.dart';
import 'package:vizor_vault/features/setup/screens/welcome_screen.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/vault_semantic_finders.dart';
import 'support/setup_test_steps.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      'add-vault explanation returns to Settings before any lock: $platform',
      (tester) async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        final inspections = rig.vault.authenticatedInspections;
        rig.app.selectSection(AppSection.settings);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light, platform: platform),
            home: ProductShell(controller: rig.app),
          ),
        );
        await tester.pumpAndSettle();
        final add = vaultControl(VaultSemanticIds.settingsAddWallet);
        await Scrollable.ensureVisible(tester.element(add), alignment: .5);
        await tester.pumpAndSettle();
        await tester.tap(add);
        await tester.pumpAndSettle();
        expect(find.byType(HowItWorksScreen), findsOneWidget);
        expect(find.text('Add more vaults'), findsOneWidget);
        expect(find.byType(WelcomeScreen), findsNothing);
        expect(rig.vault.walletAdditions, 0);
        await tester.tap(vaultControl(VaultSemanticIds.actionBack));
        await tester.pumpAndSettle();
        expect(find.text('Settings'), findsOneWidget);
        expect(rig.app.section, AppSection.settings);
        expect(rig.vault.walletLocks, 0);
        expect(rig.vault.authenticatedInspections, inspections);

        for (final back in [
          'button',
          'system',
          if (platform == TargetPlatform.iOS) 'edge',
        ]) {
          await rig.app.addWallet();
          expect(rig.app.offersPinShuffle, isFalse);
          await tester.pumpAndSettle();
          await tester.tap(vaultControl(VaultSemanticIds.setupHowContinue));
          await tester.pumpAndSettle();
          expect(find.byType(WelcomeScreen), findsOneWidget);
          switch (back) {
            case 'button':
              await tester.tap(vaultControl(VaultSemanticIds.actionBack));
            case 'system':
              await tester.binding.handlePopRoute();
            case 'edge':
              await tester.dragFrom(const Offset(1, 350), const Offset(500, 0));
          }
          await tester.pumpAndSettle();
          expect(find.byType(HowItWorksScreen), findsNothing, reason: back);
          expect(find.byType(WelcomeScreen), findsNothing, reason: back);
          expect(rig.app.stage, AppStage.shell);
          expect(rig.app.hasViewingContext, isTrue);
          expect(rig.app.section, AppSection.settings);
          expect(rig.vault.walletLocks, 0);
          expect(rig.vault.authenticatedInspections, inspections);
        }
      },
    );
  }

  test('pre-claim preparation Back keeps only the locked addition session on Welcome', () async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    final inspections = rig.vault.authenticatedInspections;
    await rig.app.addWallet();
    rig.app.continueAdditionIntroduction();
    await rig.app.begin();
    expect(rig.app.setupIntroductionPending, isFalse);
    expect(rig.app.walletEntryState, WalletEntryState.adding);
    expect(rig.vault.walletAdditions, 1);
    await rig.app.goBack();
    expect(rig.app.stage, AppStage.welcome);
    expect(rig.app.showingAdditionIntroduction, isFalse);
    expect(rig.app.walletEntryState, WalletEntryState.adding);
    expect(rig.app.hasViewingContext, isFalse);
    expect(rig.vault.authenticatedInspections, inspections);
  });

  for (final action in ['create', 'import', 'back']) {
    test(
      'acknowledged addition cancel waits on Welcome until explicit $action',
      () async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        final inspections = rig.vault.authenticatedInspections;
        await rig.app.addWallet();
        rig.app.continueAdditionIntroduction();
        await restoreThroughPreparation(rig.app);
        expect(rig.app.stage, AppStage.welcome);
        expect(rig.app.walletEntryState, WalletEntryState.adding);
        expect(rig.app.showingAdditionIntroduction, isFalse);
        expect(rig.app.hasViewingContext, isFalse);
        expect(rig.vault.authenticatedInspections, inspections);
        expect(rig.vault.walletAdditions, 1);

        rig.vault.onEntry = () async => const VaultEntryCancelled();
        switch (action) {
          case 'create':
            await rig.app.begin();
          case 'import':
            await rig.app.beginRestore();
          case 'back':
            await rig.app.goBack();
        }
        expect(
          rig.vault.authenticatedInspections,
          inspections + (action == 'back' ? 1 : 0),
        );
        expect(rig.vault.walletAdditions, 1);
        expect(rig.app.hasViewingContext, isFalse);
        expect(rig.app.stage, isNot(AppStage.welcome));
      },
    );
  }

  test(
    'uncertain native addition cleanup cannot publish revoked Welcome',
    () async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      await rig.app.addWallet();
      rig.app.continueAdditionIntroduction();
      final locks = rig.vault.walletLocks;
      final inspections = rig.vault.authenticatedInspections;
      rig.recovery.onLaunch = () =>
          Future.error(const NativeFailure('vault_storage'));
      await restoreThroughPreparation(rig.app);
      expect(
        rig.vault.walletLocks,
        locks + 1,
        reason: 'A failed restore revokes addition even without a fault event',
      );
      expect(rig.vault.authenticatedInspections, inspections);
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.hasViewingContext, isFalse);
    },
  );
}
