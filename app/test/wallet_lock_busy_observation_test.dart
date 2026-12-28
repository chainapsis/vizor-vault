import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final platform in ['iOS', 'Android']) {
    test(
      '$platform busy joins only an explicitly observed native Lock',
      () async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        final selected = rig.app.inventory!;
        final entries = rig.vault.authenticatedInspections;
        final entry = Completer<VaultEntryResult>();
        rig.vault.onEntry = () => entry.future;
        rig.vault.lockClaimAccepted = false;
        rig.vault.onLock = () async {
          rig.walletSelections.locking();
          throw const NativeFailure('vault_busy');
        };
        final lock = rig.app.lockWallet();
        await settle();
        expect(rig.app.stage, AppStage.loading);
        expect(rig.app.hasViewingContext, isFalse);
        expect(rig.vault.authenticatedInspections, entries);
        // Cover state carries no Lock acknowledgement or context authority.
        rig.app.onNativePrivacyCover(
          const PrivacyCover(7, 3, PrivacyState.locked),
        );
        await settle();
        expect(rig.vault.authenticatedInspections, entries);
        rig.walletSelections.locked();
        await settle();
        expect(rig.vault.authenticatedInspections, entries + 1);
        expect(rig.app.hasViewingContext, isFalse);
        entry.complete(VaultEntryOpened(selected));
        await lock;
        expect(rig.app.stage, AppStage.shell);
        expect(rig.app.recoveryMessage, isNull);
        expect(rig.vault.walletLocks, 1);
      },
    );

    test(
      '$platform busy without a native fence fails without a Dart observation timer',
      () async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        final entries = rig.vault.authenticatedInspections;
        rig.vault.lockClaimAccepted = false;
        rig.vault.onLock = () async => throw const NativeFailure('vault_busy');
        await rig.app.lockWallet();
        expect(rig.app.stage, AppStage.storageBlocked);
        expect(rig.app.recoveryMessage, AppMessage.custodyCleanupUncertain);
        expect(rig.app.canManageWallet, isFalse);
        expect(rig.vault.authenticatedInspections, entries);
        // The last Rust context can remain open; a failed command cannot invent
        // its retirement. The failure presentation keeps actions disabled.
        expect(rig.app.hasViewingContext, isTrue);
        rig.app.onNativePrivacyCover(
          const PrivacyCover(6, 2, PrivacyState.lockUnconfirmed),
        );
        rig.app.onNativePrivacyCover(
          const PrivacyCover(7, 3, PrivacyState.locked),
        );
        await settle();
        expect(rig.app.stage, AppStage.storageBlocked);
        expect(rig.vault.walletLocks, 1);
        expect(rig.vault.authenticatedInspections, entries);
      },
    );

    for (final code in ['vault_busy', 'vault_inactive', 'vault_expired']) {
      test(
        '$platform native completion may precede the $code command reply',
        () async {
          final rig = RetirementRig();
          addTearDown(rig.dispose);
          await rig.app.refreshInventory();
          final selected = rig.app.inventory!;
          final entries = rig.vault.authenticatedInspections;
          rig.vault.publishLockFailure = false;
          rig.vault.lockClaimAccepted = false;
          rig.vault.onLock = () async {
            rig.walletSelections.locking();
            rig.walletSelections.locked();
            throw NativeFailure(code);
          };
          rig.vault.onEntry = () async => VaultEntryOpened(selected);
          await rig.app.lockWallet();
          expect(rig.app.stage, AppStage.shell);
          expect(rig.app.recoveryMessage, isNull);
          expect(rig.vault.authenticatedInspections, entries + 1);
          expect(rig.vault.walletLocks, 1);
        },
      );
    }
    test(
      '$platform a real native fault settles busy waiting and stays latched',
      () async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        final entries = rig.vault.authenticatedInspections;
        rig.vault.lockClaimAccepted = false;
        rig.vault.onLock = () async {
          rig.walletSelections.locking();
          throw const NativeFailure('vault_busy');
        };
        final lock = rig.app.lockWallet();
        await settle();
        rig.walletSelections.fault();
        await lock;
        rig.app.onNativePrivacyCover(
          const PrivacyCover(8, 4, PrivacyState.locked),
        );
        await settle();
        expect(rig.app.stage, AppStage.storageBlocked);
        expect(rig.app.recoveryMessage, AppMessage.custodyCleanupUncertain);
        expect(rig.app.hasViewingContext, isFalse);
        expect(rig.vault.authenticatedInspections, entries);
        expect(rig.vault.walletLocks, 1);
      },
    );

    testWidgets(
      '$platform busy Lock wait ends after 120 seconds without a terminal snapshot',
      (tester) async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        final entries = rig.vault.authenticatedInspections;
        rig.vault.lockClaimAccepted = false;
        rig.vault.onLock = () async {
          rig.walletSelections.locking();
          throw const NativeFailure('vault_busy');
        };
        final lock = rig.app.lockWallet();
        await tester.pump();
        await tester.pump(const Duration(seconds: 119));
        expect(rig.app.stage, AppStage.loading);
        expect(rig.app.hasViewingContext, isFalse);
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        expect(rig.app.stage, AppStage.storageBlocked);
        expect(rig.app.recoveryMessage, AppMessage.custodyCleanupUncertain);
        expect(rig.vault.authenticatedInspections, entries);
        expect(rig.vault.walletLocks, 1);
        await lock;
      },
    );

    test(
      '$platform a storage error cannot reuse an earlier closed publication',
      () async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        final entries = rig.vault.authenticatedInspections;
        rig.vault.onLock = () async {
          rig.walletSelections.locked();
          rig.walletSelections.fault();
          throw const NativeFailure('vault_storage');
        };
        await rig.app.lockWallet();
        expect(rig.app.stage, AppStage.storageBlocked);
        expect(rig.app.recoveryMessage, AppMessage.custodyCleanupUncertain);
        expect(rig.app.hasViewingContext, isFalse);
        expect(rig.vault.authenticatedInspections, entries);
        expect(rig.vault.walletLocks, 1);
      },
    );
  }
}
