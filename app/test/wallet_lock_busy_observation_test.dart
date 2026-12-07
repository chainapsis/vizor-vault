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

  for (final android in [false, true]) {
    final platform = android ? 'Android' : 'iOS';
    final pending = PrivacyCover(
      6,
      android ? 2 : 1,
      PrivacyState.lockUnconfirmed,
    );
    final locked = PrivacyCover(7, android ? 3 : 1, PrivacyState.locked);

    test(
      '$platform busy Lock waits for native locked before fresh entry',
      () async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        final inventory = rig.app.inventory!;
        final entries = rig.vault.authenticatedInspections;
        rig.app.onNativePrivacyCover(
          const PrivacyCover(5, 1, PrivacyState.open),
        );
        final entry = Completer<VaultEntryResult>();
        rig.vault.onEntry = () => entry.future;
        rig.vault.onLock = () async {
          rig.app.onNativePrivacyCover(pending);
          throw const NativeFailure('vault_busy');
        };

        final lock = rig.app.lockWallet();
        await settle();
        expect(rig.app.stage, AppStage.loading);
        expect(rig.app.recoveryMessage, isNull);
        expect(rig.app.hasViewingContext, isFalse);
        expect(rig.vault.authenticatedInspections, entries);

        rig.app.onNativePrivacyCover(locked);
        await settle();
        expect(rig.vault.walletLocks, 1);
        expect(rig.vault.authenticatedInspections, entries + 1);
        expect(rig.app.hasViewingContext, isFalse);
        entry.complete(VaultEntryOpened(inventory));
        await lock;
        expect(rig.app.stage, AppStage.shell);
        expect(rig.app.recoveryMessage, isNull);
        expect(rig.app.hasViewingContext, isTrue);
      },
    );

    test(
      '$platform busy Lock preserves a real native cleanup failure',
      () async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        final entries = rig.vault.authenticatedInspections;
        rig.app.onNativePrivacyCover(
          const PrivacyCover(5, 1, PrivacyState.open),
        );
        rig.vault.onLock = () async {
          rig.app.onNativePrivacyCover(pending);
          throw const NativeFailure('vault_busy');
        };

        final lock = rig.app.lockWallet();
        await settle();
        expect(rig.app.stage, AppStage.loading);
        rig.app.onNativePrivacyCover(
          PrivacyCover(7, android ? 3 : 1, PrivacyState.unavailable),
        );
        await lock;
        rig.app.onNativePrivacyCover(
          PrivacyCover(8, android ? 4 : 1, PrivacyState.locked),
        );
        await settle();
        expect(rig.app.stage, AppStage.storageBlocked);
        expect(rig.app.recoveryMessage, AppMessage.custodyCleanupUncertain);
        expect(rig.app.hasViewingContext, isFalse);
        expect(rig.vault.walletLocks, 1);
        expect(rig.vault.authenticatedInspections, entries);
      },
    );

    test('$platform native locked may arrive before the busy reply', () async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      final inventory = rig.app.inventory!;
      final entries = rig.vault.authenticatedInspections;
      rig.app.onNativePrivacyCover(const PrivacyCover(5, 1, PrivacyState.open));
      rig.vault.onEntry = () async => VaultEntryOpened(inventory);
      rig.vault.onLock = () async {
        rig.app.onNativePrivacyCover(pending);
        rig.app.onNativePrivacyCover(locked);
        throw const NativeFailure('vault_busy');
      };

      await rig.app.lockWallet();
      expect(rig.vault.walletLocks, 1);
      expect(rig.vault.authenticatedInspections, entries + 1);
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.recoveryMessage, isNull);
    });

    testWidgets(
      '$platform busy without observed draining reaches Retry within five seconds',
      (tester) async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        final entries = rig.vault.authenticatedInspections;
        rig.app.onNativePrivacyCover(
          const PrivacyCover(5, 1, PrivacyState.open),
        );
        rig.vault.onLock = () async => throw const NativeFailure('vault_busy');

        final lock = rig.app.lockWallet();
        await tester.pump();
        expect(rig.app.stage, AppStage.loading);
        expect(rig.app.recoveryMessage, isNull);
        expect(rig.app.hasViewingContext, isFalse);
        expect(rig.vault.authenticatedInspections, entries);
        await tester.pump(const Duration(seconds: 4));
        expect(rig.app.stage, AppStage.loading);
        await tester.pump(const Duration(seconds: 1));
        await lock;
        expect(rig.app.stage, AppStage.storageBlocked);
        expect(rig.app.recoveryMessage, AppMessage.custodyCleanupUncertain);
        expect(rig.vault.authenticatedInspections, entries);
        expect(rig.vault.walletLocks, 1);
        expect(rig.app.hasViewingContext, isFalse);
        rig.app.onNativePrivacyCover(pending);
        rig.app.onNativePrivacyCover(locked);
        await tester.pump();
        expect(rig.app.stage, AppStage.storageBlocked);
        expect(rig.vault.authenticatedInspections, entries);
      },
    );

    testWidgets(
      '$platform late pending publication adopts the bounded native drain',
      (tester) async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        final inventory = rig.app.inventory!;
        final entries = rig.vault.authenticatedInspections;
        rig.app.onNativePrivacyCover(
          const PrivacyCover(5, 1, PrivacyState.open),
        );
        rig.vault.onEntry = () async => VaultEntryOpened(inventory);
        rig.vault.onLock = () async => throw const NativeFailure('vault_busy');

        final lock = rig.app.lockWallet();
        await tester.pump();
        await tester.pump(const Duration(seconds: 4));
        rig.app.onNativePrivacyCover(pending);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(rig.app.stage, AppStage.loading);
        expect(rig.vault.authenticatedInspections, entries);
        await tester.pump(const Duration(seconds: 114));
        expect(rig.app.stage, AppStage.loading);
        expect(rig.app.hasViewingContext, isFalse);
        rig.app.onNativePrivacyCover(locked);
        await tester.pump();
        await lock;
        expect(rig.app.stage, AppStage.shell);
        expect(rig.app.recoveryMessage, isNull);
        expect(rig.vault.authenticatedInspections, entries + 1);
        expect(rig.vault.walletLocks, 1);
      },
    );

    for (final late in [false, true]) {
      testWidgets(
        '$platform pending without settlement keeps the original drain limit (late: $late)',
        (tester) async {
          final rig = RetirementRig();
          addTearDown(rig.dispose);
          await rig.app.refreshInventory();
          final entries = rig.vault.authenticatedInspections;
          rig.app.onNativePrivacyCover(
            const PrivacyCover(5, 1, PrivacyState.open),
          );
          rig.vault.onLock = () async {
            if (!late) rig.app.onNativePrivacyCover(pending);
            throw const NativeFailure('vault_busy');
          };

          final lock = rig.app.lockWallet();
          await tester.pump();
          if (late) {
            await tester.pump(const Duration(seconds: 4));
            rig.app.onNativePrivacyCover(pending);
            await tester.pump();
          }
          await tester.pump(Duration(seconds: late ? 115 : 119));
          expect(rig.app.stage, AppStage.loading);
          expect(rig.app.hasViewingContext, isFalse);
          await tester.pump(const Duration(seconds: 1));
          await lock;
          expect(rig.app.stage, AppStage.storageBlocked);
          expect(rig.app.recoveryMessage, AppMessage.custodyCleanupUncertain);
          expect(rig.vault.authenticatedInspections, entries);
          expect(rig.vault.walletLocks, 1);
        },
      );
    }

    test(
      '$platform storage failure is not erased by an earlier locked publication',
      () async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        final entries = rig.vault.authenticatedInspections;
        rig.app.onNativePrivacyCover(
          const PrivacyCover(5, 1, PrivacyState.open),
        );
        rig.vault.onLock = () async {
          rig.app.onNativePrivacyCover(pending);
          rig.app.onNativePrivacyCover(locked);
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
