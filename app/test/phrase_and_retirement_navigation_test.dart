import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/core/native/custody_fault.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/recovery/native/phrase_view_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;
import 'support/account_name_fakes.dart' show flushEditor;
import 'support/design_capture.dart' show loadCaptureFonts;
import 'support/vault_semantic_finders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  late RetirementRig rig;
  setUp(() async {
    rig = RetirementRig();
    await rig.app.refreshInventory();
  });
  tearDown(() => rig.dispose());

  Future<void> enterOrigin(String origin) async {
    if (origin == 'settings') {
      rig.app.selectSection(AppSection.settings);
    } else if (origin == 'storage') {
      rig.vault.state = VaultState.inconsistent;
      rig.vault.profile = null;
      await rig.app.refreshInventory();
      expect(rig.app.stage, AppStage.storageBlocked);
    }
  }

  void expectOrigin(String origin) {
    expect(
      rig.app.stage,
      origin == 'storage' ? AppStage.storageBlocked : AppStage.shell,
    );
    expect(
      rig.app.section,
      origin == 'settings' ? AppSection.settings : AppSection.home,
    );
  }

  for (final origin in ['home', 'settings', 'storage']) {
    for (final removalFirst in [true, false]) {
      for (final systemBack in [false, true]) {
        test('$origin repeated guidance/removal links exit to origin '
            'removalFirst=$removalFirst systemBack=$systemBack', () async {
          await enterOrigin(origin);
          final reads = rig.vault.inspections;
          final authentications = rig.vault.authenticatedInspections;
          if (removalFirst) {
            rig.app.openRetirement();
          } else {
            rig.app.openRecoveryGuide();
          }
          final problem = rig.app.guideProblem;
          for (var repeat = 0; repeat < 3; repeat++) {
            if (removalFirst) {
              expect(rig.app.stage, AppStage.retirement);
              rig.app.openRecoveryGuide(topic: RecoveryTopic.phraseExposure);
              expect(rig.app.stage, AppStage.recoveryGuide);
              rig.app.openRetirement();
              await settle();
              expect(rig.app.stage, AppStage.retirement);
            } else {
              expect(rig.app.stage, AppStage.recoveryGuide);
              rig.app.openRetirement();
              expect(rig.app.stage, AppStage.retirement);
              rig.app.openRecoveryGuide(topic: RecoveryTopic.phraseExposure);
              await settle();
              expect(rig.app.stage, AppStage.recoveryGuide);
              expect(rig.app.recoveryTopic, RecoveryTopic.phraseExposure);
              expect(rig.app.guideProblem, same(problem));
              expect(rig.app.guideFromStorage, origin == 'storage');
            }
          }
          if (systemBack) {
            await rig.app.goBack();
          } else if (removalFirst) {
            await rig.app.closeRetirement();
          } else {
            await rig.app.closeRecoveryGuide();
          }
          expectOrigin(origin);
          expect(rig.retirement.launches, isEmpty);
          expect(rig.phrase.launches, isEmpty);
          expect(rig.vault.inspections, reads);
          expect(rig.vault.authenticatedInspections, authentications);
        });
      }
    }
  }

  test(
    'a late custody fault wins when a cross-link unwinds to removal',
    () async {
      final read = Completer<AccountDisplay>();
      rig.account.onReveal = () => read.future;
      rig.app.openAccountReveal();
      rig.app.acknowledgeAccount(true);
      final reveal = rig.app.revealAccount();
      await settle();
      await rig.app.closeAccountReveal();
      rig.app.openRetirement();
      rig.app.openRecoveryGuide(topic: RecoveryTopic.phraseExposure);
      read.completeError(const CustodyFault.corrupt());
      await reveal;
      rig.app.openRetirement();
      await settle();
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.custodyFault?.kind, CustodyFaultKind.corrupt);
      expect(rig.app.canLaunchRetirement, isFalse);
      expect(rig.retirement.launches, isEmpty);
    },
  );

  for (final origin in ['home', 'settings']) {
    testWidgets(
      'native Done or X returns to visible $origin after observation',
      (tester) async {
        await enterOrigin(origin);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ProductShell(controller: rig.app),
          ),
        );
        await tester.pumpAndSettle();
        rig.app.openPhraseView();
        rig.app.acknowledgePhrase(true);
        final observation = Completer<VaultInventory>();
        rig.vault.onInventory = () => observation.future;
        final reads = rig.vault.inspections;
        final authentications = rig.vault.authenticatedInspections;
        final viewing = rig.app.launchPhraseView();
        // The origin is visible while its fresh observation is deliberately
        // pending; its busy indicator must not be awaited to quiescence.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(rig.app.stage, AppStage.shell);
        expect(
          vaultControl(
            origin == 'settings'
                ? VaultSemanticIds.screenSettings
                : VaultSemanticIds.screenHome,
          ),
          findsOneWidget,
        );
        expect(vaultControl(VaultSemanticIds.screenPhrase), findsNothing);
        expect(rig.vault.inspections, reads + 1);
        observation.complete(
          VaultInventory.fromNative({
            'version': 1,
            'state': 'locked',
            'profile': 'android-strongbox',
            'recoveryEligible': true,
          }),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(rig.app.inventoryBusy, isFalse);
        await flushEditor(tester);
        await viewing;
        await tester.pumpAndSettle();
        expectOrigin(origin);
        expect(
          vaultControl(
            origin == 'settings'
                ? VaultSemanticIds.screenSettings
                : VaultSemanticIds.screenHome,
          ),
          findsOneWidget,
        );
        expect(vaultControl(VaultSemanticIds.screenPhrase), findsNothing);
        expect(rig.phrase.launches, hasLength(1));
        expect(rig.phrase.cancellations, isEmpty);
        expect(rig.vault.inspections, reads + 1);
        expect(rig.vault.authenticatedInspections, authentications);
        expect(tester.takeException(), isNull);
      },
    );

    test(
      'closing before phrase presentation returns to $origin without native work',
      () async {
        await enterOrigin(origin);
        rig.app.openPhraseView();
        final reads = rig.vault.inspections;
        if (origin == 'settings') {
          await rig.app.closePhraseView();
        } else {
          await rig.app.goBack();
        }
        expectOrigin(origin);
        expect(rig.phrase.launches, isEmpty);
        expect(rig.phrase.cancellations, isEmpty);
        expect(rig.vault.inspections, reads);
      },
    );
  }

  test('normal phrase closure preserves its storage-problem origin', () async {
    // A different observed profile blocks entry while the locked record still
    // admits recovery-word viewing, as in app_custody_test.dart.
    rig.vault.profile = 'android-tee';
    await rig.app.refreshInventory();
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(rig.app.canViewRecoveryWords, isTrue);
    rig.app.openPhraseView();
    expect(rig.app.stage, AppStage.phraseView);
    rig.vault.profile = 'android-strongbox';
    final reads = rig.vault.inspections;
    rig.app.acknowledgePhrase(true);
    await rig.app.launchPhraseView();
    expectOrigin('storage');
    expect(rig.vault.inspections, reads + 1);
    expect(rig.phrase.cancellations, isEmpty);
  });

  test(
    'cancelled native viewing returns to its origin without an error',
    () async {
      rig.phrase.onLaunch = () async => PhraseOutcome.cancelled;
      rig.app.openPhraseView();
      rig.app.acknowledgePhrase(true);
      await rig.app.launchPhraseView();
      expectOrigin('home');
      expect(rig.app.phraseAcknowledged, isFalse);
      expect(rig.app.phraseMessage, isNull);
      expect(rig.phrase.cancellations, isEmpty);
    },
  );

  test(
    'denied native viewing keeps its failure on the confirmation route',
    () async {
      rig.phrase.onLaunch = () =>
          Future.error(const NativeFailure('vault_denied'));
      rig.app.openPhraseView();
      rig.app.acknowledgePhrase(true);
      await rig.app.launchPhraseView();
      expect(rig.app.stage, AppStage.phraseView);
      expect(rig.app.storageProblem.primaryPhraseCode, 'vault_denied');
      expect(rig.phrase.cancellations, isEmpty);
    },
  );

  test('normal closure cannot hide a failed post-read observation', () async {
    rig.app.openPhraseView();
    rig.app.acknowledgePhrase(true);
    rig.vault.onInventory = () =>
        Future.error(const NativeFailure('vault_inventory_unavailable'));
    final reads = rig.vault.inspections;
    await rig.app.launchPhraseView();
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(
      rig.app.storageProblem.inspectionCode,
      VaultInspectionCode.channelUnavailable,
    );
    expect(rig.vault.inspections, reads + 1);
    expect(rig.phrase.cancellations, isEmpty);
  });

  test('uncertain phrase cleanup remains blocked', () async {
    rig.phrase.onLaunch = () =>
        Future.error(const NativeFailure('invalid_phrase_result'));
    rig.phrase.onCancel = () =>
        Future.error(const NativeFailure('vault_storage'));
    rig.app.openPhraseView();
    rig.app.acknowledgePhrase(true);
    await rig.app.launchPhraseView();
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(rig.app.storageProblem.kind, VaultProblemKind.cleanupUncertain);
    expect(rig.phrase.cancellations, rig.phrase.launches);
  });
}
