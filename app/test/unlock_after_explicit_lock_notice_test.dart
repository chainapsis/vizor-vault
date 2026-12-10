import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final pendingPrivacy in [false, true]) {
    test('successful explicit lock and entry has no cleanup notice '
        '(pending privacy: $pendingPrivacy)', () async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      final selectedInventory = rig.app.inventory!;
      rig.app.onNativePrivacyCover(const PrivacyCover(5, 1, PrivacyState.open));
      expect(rig.app.pendingHomeAttention, isNull);

      final opened = Completer<VaultEntryResult>();
      rig.vault.onEntry = () => opened.future;
      rig.vault.onLock = () async {
        if (pendingPrivacy) {
          // Actual Simulator sequence: Lock publishes pending before its ACK.
          rig.app.onNativePrivacyCover(
            const PrivacyCover(6, 1, PrivacyState.lockUnconfirmed),
          );
          expect(rig.app.stage, AppStage.loading);
          expect(rig.app.recoveryMessage, isNull);
          expect(rig.app.hasViewingContext, isFalse);
        }
        rig.app.onNativePrivacyCover(
          const PrivacyCover(7, 1, PrivacyState.locked),
        );
      };

      final lock = rig.app.lockWallet();
      await settle();
      expect(rig.vault.walletLocks, 1);
      expect(rig.app.hasViewingContext, isFalse);
      // A wrong candidate stays within this same native entry operation.
      // No terminal inventory is delivered until the valid candidate opens.
      opened.complete(VaultEntryOpened(selectedInventory));
      await lock;
      await settle();

      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.hasViewingContext, isTrue);
      expect(
        rig.app.pendingHomeAttention,
        isNull,
        reason:
            'A successful Lock ACK and fresh entry must not report '
            'that custody cleanup failed.',
      );
    });
  }

  for (final lockedSelection in [2, 3]) {
    test(
      'confirmed background Lock resumes entry (selection: $lockedSelection)',
      () async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        final selectedInventory = rig.app.inventory!;
        rig.app.onNativePrivacyCover(
          const PrivacyCover(5, 1, PrivacyState.open),
        );
        final opened = Completer<VaultEntryResult>();
        rig.vault.onEntry = () => opened.future;
        rig.walletSelections.locking();
        rig.app.onNativePrivacyCover(
          const PrivacyCover(6, 2, PrivacyState.lockUnconfirmed),
        );
        await settle();
        expect(rig.app.stage, AppStage.loading);
        expect(rig.app.hasViewingContext, isFalse);
        expect(rig.app.recoveryMessage, isNull);
        expect(rig.vault.authenticatedInspections, 1);
        rig.app.onNativePrivacyCover(
          const PrivacyCover(7, 1, PrivacyState.locked),
        );
        await settle();
        expect(
          rig.vault.authenticatedInspections,
          1,
          reason: 'A stale selection cannot release the current pending fence.',
        );
        rig.walletSelections.locked();
        rig.app.onNativePrivacyCover(
          PrivacyCover(8, lockedSelection, PrivacyState.locked),
        );
        await settle();
        expect(rig.vault.authenticatedInspections, 2);
        expect(rig.app.hasViewingContext, isFalse);
        opened.complete(VaultEntryOpened(selectedInventory));
        await settle();
        expect(rig.app.stage, AppStage.shell);
        expect(rig.app.hasViewingContext, isTrue);
        expect(rig.app.pendingHomeAttention, isNull);
      },
    );
  }

  test(
    'unavailable remains blocked after a later locked privacy tuple',
    () async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      rig.app.onNativePrivacyCover(const PrivacyCover(5, 1, PrivacyState.open));
      rig.app.onNativePrivacyCover(
        const PrivacyCover(6, 1, PrivacyState.lockUnconfirmed),
      );
      rig.walletSelections.fault();
      rig.app.onNativePrivacyCover(
        const PrivacyCover(7, 1, PrivacyState.unavailable),
      );
      rig.app.onNativePrivacyCover(
        const PrivacyCover(8, 1, PrivacyState.locked),
      );
      await settle();
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.recoveryMessage, isNotNull);
      expect(rig.vault.authenticatedInspections, 1);
    },
  );

  test(
    'lost Lock ACK is not retried by a later locked privacy tuple',
    () async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      rig.app.onNativePrivacyCover(const PrivacyCover(5, 1, PrivacyState.open));
      rig.vault.onLock = () async {
        rig.app.onNativePrivacyCover(
          const PrivacyCover(6, 1, PrivacyState.lockUnconfirmed),
        );
        throw StateError('synthetic lost Lock reply');
      };
      await rig.app.lockWallet();
      rig.app.onNativePrivacyCover(
        const PrivacyCover(7, 1, PrivacyState.locked),
      );
      await settle();
      expect(rig.vault.walletLocks, 1);
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.recoveryMessage, isNotNull);
      expect(rig.app.hasViewingContext, isFalse);
      expect(rig.vault.authenticatedInspections, 1);
    },
  );
}
