import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;

Future<void> _turns() async {
  for (var turn = 0; turn < 12; turn++) {
    await settle();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final bumpedSelection in [false, true]) {
    for (final latePending in [false, true]) {
      test('unavailable requires deliberate retry '
          '(bumped: $bumpedSelection, late pending: $latePending)', () async {
        final rig = RetirementRig();
        final ack = Completer<void>();
        final entry = Completer<VaultEntryResult>();
        Future<void>? retry, refresh;
        addTearDown(() async {
          await rig.dispose();
          if (!ack.isCompleted) ack.complete();
          if (!entry.isCompleted) entry.complete(const VaultEntryCancelled());
          await retry;
          await refresh;
        });
        await rig.app.refreshInventory();
        final selected = rig.app.inventory!;
        rig.app.onNativePrivacyCover(
          const PrivacyCover(5, 1, PrivacyState.open),
        );
        final reads = rig.vault.inspections;
        final entries = rig.vault.authenticatedInspections;
        rig.vault.onEntry = () => entry.future;
        rig.vault.onLock = () => ack.future;

        rig.app.onNativePrivacyCover(
          PrivacyCover(6, bumpedSelection ? 2 : 1, PrivacyState.unavailable),
        );
        await _turns();
        if (latePending) {
          rig.app.onNativePrivacyCover(
            PrivacyCover(
              7,
              bumpedSelection ? 3 : 1,
              PrivacyState.lockUnconfirmed,
            ),
          );
        }
        rig.app.onNativePrivacyCover(
          PrivacyCover(8, bumpedSelection ? 4 : 1, PrivacyState.locked),
        );
        await _turns();
        Map<String, Object?> blocked() => {
          'stage': rig.app.stage,
          'message': rig.app.recoveryMessage,
          'problem': rig.app.storageProblem.kind,
          'canManage': rig.app.canManageWallet,
          'locks': rig.vault.walletLocks,
          'reads': rig.vault.inspections - reads,
          'entries': rig.vault.authenticatedInspections - entries,
        };
        final expected = {
          'stage': AppStage.storageBlocked,
          'message': AppMessage.custodyCleanupUncertain,
          'problem': VaultProblemKind.cleanupUncertain,
          'canManage': false,
          'locks': 0,
          'reads': 0,
          'entries': 0,
        };
        expect(
          blocked(),
          expected,
          reason: 'late state is not recovery consent',
        );
        rig.walletSelections.retire(1);
        refresh = rig.app.refreshInventory();
        await _turns();
        expect(blocked(), expected, reason: 'read wakeup cannot retry cleanup');

        rig.app.onLifecycle(AppLifecycleState.paused);
        rig.app.onNativePrivacyCover(
          PrivacyCover(10, bumpedSelection ? 6 : 1, PrivacyState.locked),
        );
        rig.app.onLifecycle(AppLifecycleState.resumed);
        await _turns();
        expect(
          blocked(),
          expected,
          reason: 'foreground is not deliberate Retry',
        );
        expect(rig.app.hasViewingContext, isFalse);

        retry = rig.app.inspectStorage();
        await _turns();
        expect(rig.vault.walletLocks, 1);
        expect(rig.vault.inspections, reads);
        expect(rig.app.hasViewingContext, isFalse);
        ack.complete();
        await _turns();
        expect(rig.vault.authenticatedInspections, entries + 1);
        expect(rig.app.hasViewingContext, isFalse);
        entry.complete(VaultEntryOpened(selected));
        await retry;
        await _turns();
        expect(rig.app.stage, AppStage.shell);
        expect(rig.app.canManageWallet, isTrue);
        expect(rig.app.recoveryMessage, isNull);
      });
    }
  }

  for (final bumpedCompletion in [false, true]) {
    for (final failExtraLock in [false, true]) {
      test(
        'native Auto-lock completion needs no duplicate Dart Lock '
        '(bumped: $bumpedCompletion, injected busy: $failExtraLock)',
        () async {
          final rig = RetirementRig();
          final entry = Completer<VaultEntryResult>();
          addTearDown(() async {
            await rig.dispose();
            if (!entry.isCompleted) entry.complete(const VaultEntryCancelled());
            await _turns();
          });
          await rig.app.refreshInventory();
          final selected = rig.app.inventory!;
          rig.app.onNativePrivacyCover(
            const PrivacyCover(5, 1, PrivacyState.open),
          );
          final reads = rig.vault.inspections;
          final entries = rig.vault.authenticatedInspections;
          rig.vault.onEntry = () => entry.future;
          rig.vault.onLock = () async {
            if (failExtraLock) throw const NativeFailure('vault_busy');
          };
          rig.app.onLifecycle(AppLifecycleState.paused);
          rig.app.onNativePrivacyCover(
            const PrivacyCover(6, 2, PrivacyState.lockUnconfirmed),
          );
          rig.walletSelections.retire(1);
          rig.app.onNativePrivacyCover(
            PrivacyCover(7, bumpedCompletion ? 3 : 2, PrivacyState.locked),
          );
          await _turns();
          expect(rig.app.hasViewingContext, isFalse);
          expect(rig.app.canManageWallet, isFalse);
          expect(rig.vault.inspections, reads);
          expect(rig.vault.authenticatedInspections, entries);

          rig.app.onLifecycle(AppLifecycleState.resumed);
          await _turns();
          expect(
            {
              'stage': rig.app.stage,
              'viewing': rig.app.hasViewingContext,
              'locks': rig.vault.walletLocks,
              'reads': rig.vault.inspections - reads,
              'entries': rig.vault.authenticatedInspections - entries,
              'message': rig.app.recoveryMessage,
            },
            {
              'stage': AppStage.loading,
              'viewing': false,
              'locks': 0,
              'reads': 1,
              'entries': 1,
              'message': null,
            },
            reason:
                'native L settles Lock but cannot replace fresh entry proof',
          );
          entry.complete(VaultEntryOpened(selected));
          await _turns();
          expect(rig.app.stage, AppStage.shell);
          expect(rig.app.canManageWallet, isTrue);
          expect(rig.app.recoveryMessage, isNull);
        },
      );
    }
  }
}
