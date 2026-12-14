import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';

import 'support/custody_fakes.dart';
import 'support/vault_semantic_finders.dart';

// Fix only the public presentation classification; actual guide routing and
// phrase eligibility remain owned by AppController.
class _StoragePresentation extends AppController {
  _StoragePresentation(
    super.signer, {
    required bool recoveryEligible,
    required this.inspectable,
    this.problem,
  }) : observedInventory = VaultInventory.fromNative({
         'version': 1,
         'state': recoveryEligible ? 'locked' : 'unavailable',
         if (recoveryEligible) 'profile': 'android-strongbox',
         'recoveryEligible': recoveryEligible,
       }),
       super(initialStage: AppStage.storageBlocked);

  final VaultInventory observedInventory;
  @override
  VaultInventory get inventory => observedInventory;

  final bool inspectable;
  final VaultProblem? problem;

  @override
  VaultProblem get storageProblem =>
      problem ??
      (inspectable
          ? const VaultProblem.observation(VaultProblemKind.unavailable)
          : const VaultProblem.cleanup());
}

void main() {
  for (final recoveryEligible in [false, true]) {
    for (final canInspect in [false, true]) {
      testWidgets(
        'storage omits phrase action and preserves guide ownership: recovery=$recoveryEligible inspect=$canInspect',
        (tester) async {
          final signer = VaultController(CustodyObservationNative());
          final controller = _StoragePresentation(
            signer,
            recoveryEligible: recoveryEligible,
            inspectable: canInspect,
          );
          addTearDown(() {
            controller.dispose();
            signer.dispose();
          });
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              home: StorageScreen(controller: controller),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('View secret passphrase'), findsNothing);
          expect(
            find.text('Check again'),
            canInspect ? findsOneWidget : findsNothing,
          );
          expect(find.text('Review recovery steps'), findsOneWidget);
          expect(
            find.text('Details for support'),
            findsNothing,
            reason: 'No diagnostic content may be invented.',
          );
          expect(vaultControl(VaultSemanticIds.actionClose), findsNothing);
          final problem = controller.storageProblem;
          await tester.tap(find.text('Review recovery steps'));
          await tester.pumpAndSettle();
          expect(controller.stage, AppStage.recoveryGuide);
          expect(controller.guideFromStorage, isTrue);
          expect(controller.guideProblem, same(problem));
          await controller.closeRecoveryGuide();
          expect(controller.stage, AppStage.storageBlocked);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('restart opens the same gated recovery guide without retry', (
    tester,
  ) async {
    final signer = VaultController(CustodyObservationNative());
    final controller = _StoragePresentation(
      signer,
      recoveryEligible: false,
      inspectable: true,
      problem: const VaultProblem.observation(
        VaultProblemKind.unavailable,
        entryInspectionCode: 'vault_storage',
      ),
    );
    addTearDown(() {
      controller.dispose();
      signer.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: StorageScreen(controller: controller),
      ),
    );
    await tester.pumpAndSettle();
    expect(controller.storageProblem.requiresRestart, isTrue);
    expect(find.text('Check again'), findsNothing);
    expect(find.text('Review recovery steps'), findsOneWidget);
    expect(controller.canOpenRecoveryGuide, isTrue);
    await tester.tap(find.text('Review recovery steps'));
    await tester.pumpAndSettle();
    expect(controller.stage, AppStage.recoveryGuide);
    expect(controller.guideProblem!.requiresRestart, isTrue);
    await controller.closeRecoveryGuide();
    expect(controller.stage, AppStage.storageBlocked);
  });

  for (final explained in [false, true]) {
    testWidgets(
      'support sheet needs an unclear cause and typed facts: explained=$explained',
      (tester) async {
        final signer = VaultController(CustodyObservationNative());
        final controller = _StoragePresentation(
          signer,
          recoveryEligible: false,
          inspectable: true,
          problem: VaultProblem.observation(
            VaultProblemKind.unavailable,
            entryInspectionCode: explained
                ? 'vault_screen_capture_active'
                : null,
            inventoryDiagnostic: NativeSupportDiagnostic.fromNative({
              'version': 1,
              'phase': 'inventory',
              'reason': 'unavailable',
            }),
          ),
        );
        addTearDown(() {
          controller.dispose();
          signer.dispose();
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: StorageScreen(controller: controller),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('Details for support'),
          explained ? findsNothing : findsOneWidget,
        );
        expect(vaultControl(VaultSemanticIds.actionClose), findsNothing);
        if (!explained) {
          await tester.tap(find.text('Details for support'));
          await tester.pumpAndSettle();
          expect(
            find.text('Storage inspection diagnostic: inventory / unavailable'),
            findsOneWidget,
          );
          expect(vaultControl(VaultSemanticIds.actionClose), findsOneWidget);
          await tester.tap(vaultControl(VaultSemanticIds.actionClose));
          await tester.pumpAndSettle();
          expect(controller.stage, AppStage.storageBlocked);
        }
      },
    );
  }
}
