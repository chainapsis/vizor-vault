import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/core/native/privacy_event_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/features/setup/screens/how_it_works_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/vault_semantic_finders.dart';

import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';

void main() {
  testWidgets(
    'Lock disposes even a non-dismissible dialog above a pushed page',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );
      await tester.pumpAndSettle();
      final root = tester.element(find.byType(HomeScreen));
      unawaited(
        Navigator.of(root).push(
          MaterialPageRoute<void>(
            builder: (context) => Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () {
                    unawaited(
                      showDialog<void>(
                        context: context,
                        useRootNavigator: false,
                        builder: (_) => const PopScope(
                          canPop: false,
                          child: AlertDialog(
                            content: Text('Old wallet dialog'),
                          ),
                        ),
                      ),
                    );
                  },
                  child: const Text('Open dialog'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open dialog'));
      await tester.pumpAndSettle();
      expect(find.text('Old wallet dialog'), findsOneWidget);
      final lock = Completer<void>();
      rig.vault.onLock = () => lock.future;
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      final pending = rig.app.lockWallet();
      await tester.pump();
      expect(find.text('Old wallet dialog'), findsNothing);
      expect(find.text('Open dialog'), findsNothing);
      lock.complete();
      await pending;
      await tester.pumpAndSettle();
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'addition cover discards the former route and ACKs the introduction first frame $brightness',
      (tester) async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        rig.app.selectSection(AppSection.settings);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: ProductShell(controller: rig.app),
          ),
        );
        await tester.pumpAndSettle();
        await rig.app.addWallet();
        await tester.pumpAndSettle();
        expect(rig.app.walletEntryState, WalletEntryState.opened);
        final reply = Completer<WalletAdditionResult>();
        late WalletSelectionRetirement retired;
        rig.vault.onBeginAddition = () {
          retired = rig.walletSelections.retire(1, forAddition: true);
          return reply.future;
        };
        final starting = rig.app.begin();
        for (var index = 0; index < 4; index++) {
          await tester.pump();
        }
        expect(rig.vault.walletAdditions, 1);
        expect(find.byType(HomeScreen), findsNothing);
        expect(find.byType(SettingsScreen), findsNothing);
        expect(find.byType(HowItWorksScreen), findsNothing);
        expect(rig.app.recoveryPresentationCovered, isTrue);
        var rendered = false;
        unawaited(retired.rendered.then((value) => rendered = value));
        await tester.pump();
        expect(rendered, isFalse);
        reply.complete(WalletAdditionResult.locked);
        await tester.pump();
        await starting;
        await tester.pump();
        expect(find.byType(HowItWorksScreen), findsOneWidget);
        expect(find.byType(HomeScreen), findsNothing);
        expect(await retired.rendered, isTrue);
        expect(rig.vault.authenticatedInspections, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Android system Back from untouched addition Welcome requires fresh entry',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      rig.app.selectSection(AppSection.settings);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );
      await tester.pumpAndSettle();
      await rig.app.addWallet();
      await tester.pumpAndSettle();
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.hasLockedVault, isFalse);
      expect(rig.vault.authenticatedInspections, 2);
      expect(rig.vault.walletLocks, 1);
      expect(rig.vault.walletAdditions, 0);
    },
  );

  for (final protection in [false, true]) {
    testWidgets(
      'Android system Back leaves every prepared addition stage without retaining setup $protection',
      (tester) async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        await rig.app.addWallet();
        await rig.app.begin();
        rig.vault.onEntry = () async => const VaultEntryCancelled();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ProductShell(controller: rig.app),
          ),
        );
        await tester.pumpAndSettle();
        expect(rig.app.stage, AppStage.checklist);
        expect(rig.app.setupIntroductionPending, isTrue);
        expect(find.byType(HowItWorksScreen), findsOneWidget);
        expect(find.text('Add more vaults'), findsOneWidget);
        if (protection) {
          await tester.tap(vaultControl(VaultSemanticIds.setupHowContinue));
          await tester.pumpAndSettle();
          expect(rig.app.setupIntroductionPending, isFalse);
          await checkPhoneThroughPreparation(tester);
          expect(rig.app.stage, AppStage.protection);
          expect(rig.app.setupMode, RecoveryMode.create);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(rig.app.stage, AppStage.checklist);
          expect(rig.app.setupIntroductionPending, isFalse);
          expect(
            vaultControl(VaultSemanticIds.setupCheckProtection),
            findsOneWidget,
          );
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(rig.app.stage, AppStage.checklist);
          expect(rig.app.setupIntroductionPending, isTrue);
          expect(find.byType(HowItWorksScreen), findsOneWidget);
          expect(find.text('Add more vaults'), findsOneWidget);
        }
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(rig.app.stage, AppStage.welcome);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(rig.app.stage, AppStage.storageBlocked);
        expect(rig.app.walletEntryState, WalletEntryState.closed);
        expect(rig.vault.walletAdditions, 1);
        expect(rig.vault.walletLocks, 1);
        expect(rig.recovery.calls, isEmpty);
      },
    );
  }

  testWidgets(
    'retirement ACK waits for the new closed-wallet frame, even with reduced motion',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: ProductShell(controller: rig.app),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final oldEpoch = rig.app.walletPresentationEpoch;
      final lock = Completer<void>();
      rig.vault.onLock = () => lock.future;
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      final retirement = rig.walletSelections.retire(1);
      var acknowledged = false;
      unawaited(retirement.rendered.then((value) => acknowledged = value));
      rig.app.acknowledgeRetiredWalletFrame(oldEpoch);
      await tester.idle();
      expect(acknowledged, isFalse);
      await tester.pump();
      expect(find.byType(HomeScreen), findsNothing);
      expect(await retirement.rendered, isTrue);
      lock.complete();
      await tester.pumpAndSettle();
    },
  );
}
