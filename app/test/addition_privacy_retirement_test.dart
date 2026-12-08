import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/setup/screens/how_it_works_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;

Future<void> turns() async {
  for (var i = 0; i < 12; i++) {
    await settle();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final android in [false, true]) {
    for (final order in ['privacy-first', 'retirement-first']) {
      for (final outcome in ['success', 'failure', 'cancel']) {
        test(
          'addition result survives privacy retirement: pending=$android order=$order outcome=$outcome',
          () async {
            final rig = RetirementRig();
            final transfer = Completer<WalletAdditionResult>();
            addTearDown(() async {
              if (!transfer.isCompleted) {
                transfer.completeError(const NativeFailure('vault_inactive'));
              }
              await rig.dispose();
            });
            await rig.app.refreshInventory();
            rig.app.onNativePrivacyCover(
              const PrivacyCover(5, 1, PrivacyState.open),
            );
            await rig.app.addWallet();
            rig.vault.onBeginAddition = () => transfer.future;
            rig.vault.onEntry = () async => const VaultEntryCancelled();
            final running = rig.app.begin();
            await turns();
            void privacy() => rig.app.onNativePrivacyCover(
              PrivacyCover(
                6,
                2,
                android ? PrivacyState.lockUnconfirmed : PrivacyState.open,
              ),
            );
            void retired() => rig.walletSelections.retire(1, forAddition: true);
            if (order == 'privacy-first') {
              privacy();
              retired();
            } else {
              retired();
              privacy();
            }
            await turns();
            expect(rig.app.stage, AppStage.welcome);
            expect(rig.app.recoveryPresentationCovered, isTrue);
            expect(rig.vault.authenticatedInspections, 1);
            if (outcome == 'cancel') {
              await rig.app.goBack();
            }
            if (android) {
              rig.app.onNativePrivacyCover(
                const PrivacyCover(7, 3, PrivacyState.locked),
              );
            }
            if (outcome == 'failure') {
              transfer.completeError(const NativeFailure('vault_inactive'));
            } else {
              transfer.complete(WalletAdditionResult.locked);
            }
            await running;
            await turns();
            expect(rig.vault.walletAdditions, 1);
            expect(rig.app.hasViewingContext, isFalse);
            expect(rig.recovery.calls, isEmpty);
            if (outcome == 'success') {
              expect(
                rig.app.stage,
                AppStage.checklist,
                reason: 'Privacy publication must preserve the accepted transfer route.',
              );
              expect(rig.app.walletEntryState, WalletEntryState.adding);
              expect(rig.vault.walletLocks, 0);
            } else {
              expect(
                rig.app.stage,
                AppStage.storageBlocked,
                reason: 'Failed/cancelled transfer cannot publish Prepare or reopen a wallet.',
              );
              expect(rig.app.walletEntryState, WalletEntryState.closed);
              expect(rig.app.recoveryPresentationCovered, isFalse);
              expect(rig.vault.walletLocks, 1);
              if (outcome == 'failure') {
                expect(
                  rig.app.recoveryMessage,
                  AppMessage.custodyCleanupUncertain,
                );
              }
            }
          },
        );
      }
    }
  }

  test('late addition privacy keeps preparation until a genuine selection retirement', () async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    rig.app.onNativePrivacyCover(const PrivacyCover(5, 1, PrivacyState.open));
    await rig.app.addWallet();
    await rig.app.begin();
    rig.app.onNativePrivacyCover(
      const PrivacyCover(6, 2, PrivacyState.lockUnconfirmed),
    );
    rig.walletSelections.retire(1, forAddition: true);
    rig.app.onNativePrivacyCover(const PrivacyCover(7, 3, PrivacyState.locked));
    await turns();
    expect(rig.app.stage, AppStage.checklist);
    expect(rig.app.walletEntryState, WalletEntryState.adding);
    expect(rig.vault.walletLocks, 0);
    rig.vault.onEntry = () async => const VaultEntryCancelled();
    rig.walletSelections.retire(2);
    await turns();
    expect(rig.app.walletEntryState, WalletEntryState.closed);
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(rig.recovery.calls, isEmpty);
  });

  test('failed addition cleanup requires deliberate retry after late Lock and foreground', () async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    final selected = rig.app.inventory!;
    rig.app.onNativePrivacyCover(const PrivacyCover(5, 1, PrivacyState.open));
    await rig.app.addWallet();
    rig.vault.onBeginAddition = () async {
      rig.app.onNativePrivacyCover(
        const PrivacyCover(6, 2, PrivacyState.lockUnconfirmed),
      );
      rig.walletSelections.retire(1, forAddition: true);
      throw const NativeFailure('vault_storage');
    };
    rig.vault.onLock = () async =>
        throw const NativeFailure('wallet_lock_unconfirmed');
    rig.vault.onEntry = () async => const VaultEntryCancelled();
    await rig.app.begin();
    await turns();
    expect(rig.app.privacyLockFailure, isTrue);
    rig.app.onNativePrivacyCover(const PrivacyCover(7, 3, PrivacyState.locked));
    await turns();
    rig.walletSelections.retire(2);
    rig.app.onLifecycle(AppLifecycleState.paused);
    rig.app.onNativePrivacyCover(const PrivacyCover(8, 4, PrivacyState.locked));
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await rig.app.refreshInventory();
    await turns();
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(rig.app.recoveryMessage, AppMessage.custodyCleanupUncertain);
    expect(rig.vault.walletLocks, 1);
    expect(rig.vault.authenticatedInspections, 1);
    expect(rig.app.hasViewingContext, isFalse);
    final entered = Completer<VaultEntryResult>();
    rig.vault.onLock = null;
    rig.vault.onEntry = () => entered.future;
    final retry = rig.app.inspectStorage();
    await turns();
    expect(rig.vault.walletLocks, 2);
    expect(rig.vault.authenticatedInspections, 2);
    expect(rig.app.hasViewingContext, isFalse);
    entered.complete(VaultEntryOpened(selected));
    await retry;
    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.recoveryMessage, isNull);
    expect(rig.app.privacyLockFailure, isFalse);
  });

  testWidgets(
    'product route shows preparation after a successful Android addition transfer',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      rig.app.onNativePrivacyCover(const PrivacyCover(5, 1, PrivacyState.open));
      await rig.app.addWallet();
      final transfer = Completer<WalletAdditionResult>();
      rig.vault.onBeginAddition = () => transfer.future;
      final running = rig.app.begin();
      for (var i = 0; i < 12; i++) {
        await tester.pump();
      }
      rig.app.onNativePrivacyCover(
        const PrivacyCover(6, 2, PrivacyState.lockUnconfirmed),
      );
      rig.walletSelections.retire(1, forAddition: true);
      rig.app.onNativePrivacyCover(
        const PrivacyCover(7, 3, PrivacyState.locked),
      );
      transfer.complete(WalletAdditionResult.locked);
      await running;
      for (var i = 0; i < 12; i++) {
        await tester.pump();
      }
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 160));
      }
      expect(find.byType(StorageScreen), findsNothing);
      expect(find.byType(HowItWorksScreen), findsNothing);
      expect(rig.app.setupIntroductionPending, isFalse);
      expect(rig.app.recoveryPresentationCovered, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(rig.app.stage, AppStage.checklist);
    },
  );
}
