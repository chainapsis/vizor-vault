import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;
import 'support/credential_operation_actor.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'native retirement during explicit Lock settles once without replay',
    () async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      final entries = rig.vault.authenticatedInspections;
      final lock = Completer<void>();
      final unexpectedRetry = Completer<void>();
      final entry = Completer<VaultEntryResult>();
      rig.vault.onEntry = () => entry.future;
      rig.vault.onLock = () {
        if (rig.vault.walletLocks != 1) return unexpectedRetry.future;
        rig.walletSelections.retire(1);
        return lock.future;
      };
      final pending = rig.app.lockWallet();
      await settle();
      expect(rig.vault.walletLocks, 1);
      expect(rig.app.hasViewingContext, isFalse);
      expect(rig.app.walletEntryState, WalletEntryState.closed);
      expect(rig.vault.authenticatedInspections, entries);
      lock.complete();
      await settle();
      await settle();
      expect(
        rig.vault.walletLocks,
        1,
        reason: 'a confirmed Lock must not replay',
      );
      expect(rig.vault.authenticatedInspections, entries + 1);
      expect(rig.app.hasViewingContext, isFalse);
      entry.complete(const VaultEntryCancelled());
      await pending;
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.hasViewingContext, isFalse);
      expect(rig.app.busy, isFalse);
    },
  );

  test(
    'a lost Lock reply after retirement stays blocked until deliberate retry',
    () async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      final entries = rig.vault.authenticatedInspections;
      rig.vault.onLock = () async {
        rig.walletSelections.retire(rig.vault.walletLocks);
        throw StateError('synthetic lost Lock reply');
      };
      await rig.app.lockWallet();
      await settle();
      expect(rig.vault.walletLocks, 1);
      expect(rig.vault.authenticatedInspections, entries);
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.recoveryMessage, AppMessage.custodyCleanupUncertain);
      expect(rig.app.hasViewingContext, isFalse);
      expect(rig.app.canManageWallet, isFalse);
      rig.vault.onLock = () async {
        rig.walletSelections.retire(rig.vault.walletLocks);
      };
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      await rig.app.inspectStorage();
      expect(rig.vault.walletLocks, 2);
      expect(rig.vault.authenticatedInspections, entries + 1);
      expect(rig.app.hasViewingContext, isFalse);
      expect(rig.app.busy, isFalse);
    },
  );

  test(
    'retirement after the Lock reply still retires its entry generation',
    () async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      final network = Completer<void>();
      var verifications = 0;
      rig.vault.onVerifyNetwork = () async {
        if (++verifications == 1) await network.future;
      };
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      final pending = rig.app.lockWallet();
      await settle();
      expect(verifications, 1);
      rig.walletSelections.retire(1);
      expect(rig.app.hasViewingContext, isFalse);
      network.complete();
      await pending;
      // Lifecycle retirement does not send a second explicit Lock command.
      expect(rig.vault.walletLocks, 1);
      expect(rig.app.hasViewingContext, isFalse);
      expect(rig.app.stage, AppStage.storageBlocked);
    },
  );

  test(
    'actual background during Lock cannot publish its stale completion',
    () async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      final entries = rig.vault.authenticatedInspections;
      final lock = Completer<void>();
      rig.vault.onLock = () {
        rig.walletSelections.retire(rig.vault.walletLocks);
        return rig.vault.walletLocks == 1 ? lock.future : Future.value();
      };
      rig.vault.onEntry = () async => const VaultEntryCancelled();
      final pending = rig.app.lockWallet();
      await settle();
      rig.app.onLifecycle(AppLifecycleState.paused);
      lock.complete();
      await pending;
      expect(rig.app.hasViewingContext, isFalse);
      expect(rig.vault.authenticatedInspections, entries);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await settle();
      await settle();
      // Native lifecycle retirement settles the Lock without a Dart replay.
      expect(rig.vault.walletLocks, 1);
      expect(rig.vault.authenticatedInspections, entries + 1);
      expect(rig.app.hasViewingContext, isFalse);
      expect(rig.app.stage, AppStage.storageBlocked);
    },
  );

  testWidgets(
    'self-Lock retirement keeps the real shell hidden until fresh entry',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      final native = CredentialOperationActor();
      final privacy = PrivacyCoverController(native, clearInput: () {});
      const open = PrivacyCover(1, 1, PrivacyState.open);
      native.covers.add(open);
      await privacy.acknowledgeFrame(open);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        privacy.dispose();
        await native.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ListenableBuilder(
            listenable: rig.app,
            builder: (_, _) => AppPrivacyHost(
              privacy: privacy,
              lockFailure: rig.app.privacyLockFailure,
              preparingExplicitLock: rig.app.preparingExplicitLock,
              child: ProductShell(controller: rig.app),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(HomeScreen), findsOneWidget);
      final lock = Completer<void>();
      final entry = Completer<VaultEntryResult>();
      rig.vault.onLock = () {
        rig.walletSelections.retire(rig.vault.walletLocks);
        return lock.future;
      };
      rig.vault.onEntry = () => entry.future;
      final pending = rig.app.lockWallet();
      await tester.pump();
      expect(find.byType(HomeScreen), findsNothing);
      expect(rig.app.hasViewingContext, isFalse);
      expect(find.text("Enter a vault's PIN"), findsOneWidget);
      expect(find.byType(CredentialRouteForm), findsNothing);
      expect(
        tester.widget<VaultPinKeypad>(find.byType(VaultPinKeypad)).enabled,
        isFalse,
      );
      lock.complete();
      await tester.pump();
      await tester.pump();
      expect(rig.vault.walletLocks, 1);
      expect(find.byType(HomeScreen), findsNothing);
      expect(find.text("Enter a vault's PIN"), findsOneWidget);
      entry.complete(const VaultEntryCancelled());
      await tester.pump();
      await pending;
      await tester.pumpAndSettle();
      expect(find.byType(HomeScreen), findsNothing);
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.vault.walletLocks, 1);
      expect(tester.takeException(), isNull);
    },
  );
}
