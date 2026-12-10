import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_entry_public_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;
import 'support/credential_operation_actor.dart';

Future<void> _turns() async {
  for (var turn = 0; turn < 12; turn++) {
    await settle();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'initial unavailable paints waiting with private semantics hidden',
    (tester) async {
      final rig = RetirementRig();
      final native = CredentialOperationActor();
      final privacy = PrivacyCoverController(native, clearInput: () {});
      addTearDown(() async {
        privacy.dispose();
        await native.dispose();
        await rig.dispose();
      });
      final semantics = tester.ensureSemantics();
      native.onReady = (_) async => const PrivacyUnsafe();
      const initial = PrivacyCover(4, 1, PrivacyState.unavailable);
      native.covers.add(initial);
      rig.app.onNativePrivacyCover(initial);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ListenableBuilder(
            listenable: rig.app,
            builder: (context, _) => AppPrivacyHost(
              privacy: privacy,
              lockFailure: rig.app.privacyLockFailure,
              child: const Scaffold(body: Text('Private route')),
            ),
          ),
        ),
      );
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
      expect(
        tester
            .widget<WalletEntryPublicScreen>(
              find.byType(WalletEntryPublicScreen),
            )
            .state,
        WalletEntryPublicState.waiting,
      );
      expect(find.bySemanticsLabel('Private route'), findsNothing);
      expect(privacy.covered, isTrue);
      rig.walletSelections.fault();
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
      expect(
        tester
            .widget<WalletEntryPublicScreen>(
              find.byType(WalletEntryPublicScreen),
            )
            .state,
        WalletEntryPublicState.lockFailure,
      );
      expect(find.text(ScreenCopy.retryCloseCheck), findsOneWidget);
      expect(find.bySemanticsLabel('Private route'), findsNothing);
      expect(privacy.covered, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      semantics.dispose();
    },
  );
  test('cold inventory completion under persistent U stays blocked', () async {
    final rig = RetirementRig()..empty();
    final read = Completer<VaultInventory>();
    final empty = await rig.vault.inventory();
    Future<void>? pending;
    addTearDown(() async {
      await rig.dispose();
      if (!read.isCompleted) read.complete(empty);
      await pending;
    });
    rig.vault.onInventory = () => read.future;
    pending = rig.app.refreshInventory();
    await _turns();
    rig.app.onNativePrivacyCover(
      const PrivacyCover(4, 1, PrivacyState.unavailable),
    );
    // A real Rust fault is separate from the initial unavailable cover.
    rig.walletSelections.fault();
    expect(rig.app.stage, AppStage.storageBlocked);
    read.complete(empty);
    await pending;
    await _turns();
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(rig.app.recoveryMessage, AppMessage.custodyCleanupUncertain);
    expect(rig.app.privacyLockFailure, isTrue);
    expect(rig.app.hasViewingContext, isFalse);
    expect(rig.vault.walletLocks, 0);
  });
  for (final android in [false, true]) {
    for (final occupied in [false, true]) {
      test(
        'cold privacy ${android ? 'android U P L' : 'ios L'} '
        '${occupied ? 'occupied' : 'empty'} requires verified entry',
        () async {
          final rig = RetirementRig();
          final entry = Completer<VaultEntryResult>();
          addTearDown(() async {
            await rig.dispose();
            if (!entry.isCompleted) entry.complete(const VaultEntryCancelled());
            await _turns();
          });
          if (!occupied) rig.empty();
          final selected = await rig.vault.inventory();
          final reads = rig.vault.inspections;
          rig.vault.onEntry = () => entry.future;
          if (android) {
            rig.app.onNativePrivacyCover(
              const PrivacyCover(4, 1, PrivacyState.unavailable),
            );
            expect(rig.app.stage, AppStage.loading);
            expect(
              rig.app.recoveryMessage,
              isNull,
              reason: 'initial producer default is not a cleanup failure',
            );
            rig.app.onNativePrivacyCover(
              const PrivacyCover(5, 2, PrivacyState.lockUnconfirmed),
            );
          }
          rig.app.onNativePrivacyCover(
            PrivacyCover(6, android ? 3 : 1, PrivacyState.locked),
          );
          unawaited(rig.app.refreshInventory());
          await _turns();
          expect(rig.vault.walletLocks, 0);
          expect(rig.app.recoveryMessage, isNull);
          if (occupied) {
            expect(rig.app.stage, AppStage.loading);
            expect(rig.app.hasViewingContext, isFalse);
            expect(rig.vault.authenticatedInspections, 1);
            entry.complete(VaultEntryOpened(selected));
            await _turns();
            expect(rig.app.stage, AppStage.shell);
            expect(rig.app.hasViewingContext, isTrue);
          } else {
            expect(rig.app.stage, AppStage.welcome);
            expect(rig.vault.authenticatedInspections, 0);
          }
          expect(rig.vault.inspections, greaterThan(reads));
          expect(rig.app.recoveryMessage, isNull);
        },
      );
    }

    test(
      'cold ${android ? 'android' : 'ios'} failed native Lock snapshot cannot reach Welcome',
      () async {
        final rig = RetirementRig()..empty();
        addTearDown(rig.dispose);
        rig.walletSelections.locking(failed: true);
        rig.app.onNativePrivacyCover(
          const PrivacyCover(4, 1, PrivacyState.unavailable),
        );
        await rig.app.refreshInventory();
        await _turns();
        expect(rig.vault.walletLocks, 0);
        expect(rig.vault.inspections, 0);
        expect(rig.vault.authenticatedInspections, 0);
        expect(rig.app.stage, AppStage.storageBlocked);
        expect(rig.app.recoveryMessage, AppMessage.custodyCleanupUncertain);
        expect(rig.app.canManageWallet, isFalse);
        expect(rig.app.hasViewingContext, isFalse);
        rig.app.onNativePrivacyCover(
          PrivacyCover(5, android ? 2 : 1, PrivacyState.locked),
        );
        await _turns();
        expect(rig.app.stage, AppStage.storageBlocked);
        expect(rig.app.recoveryMessage, AppMessage.custodyCleanupUncertain);
        expect(rig.vault.walletLocks, 0);
      },
    );
  }

  test('cold native completion preceding its privacy publication needs no Dart Lock', () async {
    final rig = RetirementRig()..empty();
    addTearDown(rig.dispose);
    rig.walletSelections.locked();
    await rig.app.refreshInventory();
    await _turns();
    expect(rig.app.stage, AppStage.welcome);
    expect(rig.app.recoveryMessage, isNull);
    expect(rig.vault.walletLocks, 0);
    rig.app.onNativePrivacyCover(
      const PrivacyCover(7, 2, PrivacyState.unavailable),
    );
    expect(rig.app.privacyLockFailure, isFalse);
    rig.walletSelections.fault();
    await _turns();
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(rig.app.privacyLockFailure, isTrue);
    expect(rig.app.recoveryMessage, AppMessage.custodyCleanupUncertain);
  });
}
