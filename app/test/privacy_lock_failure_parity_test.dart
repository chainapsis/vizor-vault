import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;

Future<void> _drainTurns() async {
  for (var turn = 0; turn < 8; turn++) {
    await settle();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final bumpedSelection in [false, true]) {
    for (final timeout in [false, true]) {
      for (final lateState in [
        PrivacyState.lockUnconfirmed,
        PrivacyState.locked,
      ]) {
        test(
          'failed Lock requires deliberate retry '
          '(bumped: $bumpedSelection, timeout: $timeout, late: $lateState)',
          () async {
            final rig = RetirementRig();
            final firstAck = Completer<void>();
            final retryAck = Completer<void>();
            final tailAck = Completer<void>();
            final entry = Completer<VaultEntryResult>();
            Future<void>? operation;
            addTearDown(() async {
              await rig.dispose();
              for (final ack in [firstAck, retryAck, tailAck]) {
                if (!ack.isCompleted) ack.complete();
              }
              if (!entry.isCompleted) {
                entry.complete(const VaultEntryCancelled());
              }
              await operation;
            });
            await rig.app.refreshInventory();
            final selected = rig.app.inventory!;
            rig.app.onNativePrivacyCover(
              const PrivacyCover(5, 1, PrivacyState.open),
            );
            final initialInspections = rig.vault.inspections;
            final initialEntries = rig.vault.authenticatedInspections;
            Map<String, Object?> snapshot() => {
              'stage': rig.app.stage,
              'message': rig.app.recoveryMessage,
              'cleanupBlocked':
                  rig.app.storageProblem.kind ==
                  VaultProblemKind.cleanupUncertain,
              'canManage': rig.app.canManageWallet,
              'locks': rig.vault.walletLocks,
              'inventory': rig.vault.inspections - initialInspections,
              'entries': rig.vault.authenticatedInspections - initialEntries,
              'viewing': rig.app.hasViewingContext,
            };
            rig.vault.onEntry = () => entry.future;
            rig.vault.onLock = () async {
              if (rig.vault.walletLocks == 1) {
                rig.app.onNativePrivacyCover(
                  PrivacyCover(
                    6,
                    bumpedSelection ? 2 : 1,
                    PrivacyState.lockUnconfirmed,
                  ),
                );
                await firstAck.future;
              } else if (rig.vault.walletLocks == 2) {
                rig.app.onNativePrivacyCover(
                  PrivacyCover(
                    8,
                    bumpedSelection ? 4 : 1,
                    PrivacyState.lockUnconfirmed,
                  ),
                );
                await retryAck.future;
                rig.app.onNativePrivacyCover(
                  PrivacyCover(9, bumpedSelection ? 5 : 1, PrivacyState.locked),
                );
              } else {
                await tailAck.future;
              }
            };
            operation = rig.app.lockWallet();
            await _drainTurns();
            firstAck.completeError(
              timeout
                  ? TimeoutException('synthetic timed-out Lock ACK')
                  : StateError('synthetic failed Lock ACK'),
            );
            await _drainTurns();
            final failed = snapshot();
            rig.app.onNativePrivacyCover(
              PrivacyCover(7, bumpedSelection ? 3 : 1, lateState),
            );
            await _drainTurns();
            final late = snapshot();

            final violations = <String>[];
            for (final boundary in [
              ('failed ACK', failed),
              ('late tuple', late),
            ]) {
              final (name, value) = boundary;
              void check(bool passed, String code) {
                if (!passed) violations.add('$name: $code');
              }

              check(
                value['stage'] == AppStage.storageBlocked,
                'storageBlocked',
              );
              check(
                value['message'] == AppMessage.custodyCleanupUncertain,
                'cleanup guidance',
              );
              check(value['cleanupBlocked'] == true, 'cleanup fence');
              check(value['canManage'] == false, 'management blocked');
              check(value['locks'] == 1, 'no implicit Lock retry');
              check(
                value['inventory'] == 0 && value['entries'] == 0,
                'no new inventory or entry',
              );
              check(value['viewing'] == false, 'viewing remains closed');
            }
            expect(
              violations,
              isEmpty,
              reason:
                  'A privacy publication cannot consume a failed Lock '
                  'ACK or silently retry it.',
            );

            // Observation wakeups and duplicate retirement are not user Retry.
            await rig.app.refreshInventory();
            rig.walletSelections.retire(1);
            await _drainTurns();
            expect(rig.app.stage, AppStage.storageBlocked);
            expect(rig.app.recoveryMessage, AppMessage.custodyCleanupUncertain);
            expect(rig.app.canManageWallet, isFalse);
            expect(rig.vault.walletLocks, 1);
            expect(rig.vault.inspections, initialInspections);
            expect(rig.vault.authenticatedInspections, initialEntries);
            await operation;

            // Only a new deliberate Retry may release the failed attempt.
            final retry = rig.app.inspectStorage();
            await _drainTurns();
            expect(rig.vault.walletLocks, 2);
            expect(rig.app.hasViewingContext, isFalse);
            retryAck.complete();
            await _drainTurns();
            expect(rig.vault.authenticatedInspections, initialEntries + 1);
            expect(rig.app.hasViewingContext, isFalse);
            entry.complete(VaultEntryOpened(selected));
            await retry;
            await _drainTurns();
            expect(rig.app.stage, AppStage.shell);
            expect(rig.app.hasViewingContext, isTrue);
            expect(rig.app.pendingHomeAttention, isNull);
          },
        );
      }
    }
  }
}
