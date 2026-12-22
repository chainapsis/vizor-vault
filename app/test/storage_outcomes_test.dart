import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/vault_window_layout.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/custody_fakes.dart';
import 'support/design_capture.dart' show loadCaptureFonts;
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
  group('split recovery guide', () {
    setUpAll(loadCaptureFonts);
    for (final storage in [true, false]) {
      testWidgets(
        'scrolls to the last step and returns to ${storage ? 'storage' : 'Home'}',
        (tester) async {
          tester.view
            ..devicePixelRatio = 1
            ..physicalSize = const Size(864, 800)
            ..displayFeatures = const [
              ui.DisplayFeature(
                bounds: Rect.fromLTWH(420, 0, 24, 800),
                type: ui.DisplayFeatureType.hinge,
                state: ui.DisplayFeatureState.postureHalfOpened,
              ),
            ];
          addTearDown(tester.view.reset);
          final AppController app;
          if (storage) {
            final signer = VaultController(CustodyObservationNative());
            app = _StoragePresentation(
              signer,
              recoveryEligible: false,
              inspectable: true,
            );
            addTearDown(() {
              app.dispose();
              signer.dispose();
            });
          } else {
            final rig = RetirementRig();
            addTearDown(rig.dispose);
            await rig.app.refreshInventory();
            app = rig.app;
            app.recoveryMessage = AppMessage.recoveryScreenshotExposure;
          }
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              home: ProductShell(controller: app),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            storage
                ? vaultControl(VaultSemanticIds.recoverySteps)
                : find.text('Secret passphrase may be exposed'),
          );
          await tester.pumpAndSettle();
          expect(app.stage, AppStage.recoveryGuide);
          expect(find.byType(VaultTaskFrame), findsOneWidget);
          tester.view.physicalSize = const Size(864, 460);
          tester.platformDispatcher.textScaleFactorTestValue = 2;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await tester.pumpAndSettle();
          final last = find.text(
            storage
                ? ScreenCopy.verifyRecoveryStep
                : ScreenCopy.retireOldSignerStep,
          );
          final back = vaultControl(VaultSemanticIds.actionBack);
          final dock = vaultControl(VaultSemanticIds.setupBackToCheck);
          expect(dock, storage ? findsOneWidget : findsNothing);
          expect(last.hitTestable(), findsNothing);
          await tester.scrollUntilVisible(last, 160);
          await tester.pumpAndSettle();
          for (final target in [back, last, if (storage) dock]) {
            expect(target.hitTestable(), findsOneWidget);
            final rect = tester.getRect(target);
            expect(rect.left, greaterThanOrEqualTo(0));
            expect(rect.right, lessThanOrEqualTo(420));
          }
          if (storage) {
            await tester.tap(dock);
          } else {
            await tester.binding.handlePopRoute();
          }
          await tester.pumpAndSettle();
          expect(app.stage, storage ? AppStage.storageBlocked : AppStage.shell);
          if (!storage) expect(app.section, AppSection.home);
        },
      );
    }
  });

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

  for (final code in [
    'vault_expired',
    'vault_cancelled',
    'vault_inactive',
    'vault_screen_capture_active',
    'vault_screenshot_taken',
  ]) {
    testWidgets('transient entry $code offers retry without recovery', (
      tester,
    ) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(375, 812);
      addTearDown(tester.view.reset);
      final signer = VaultController(CustodyObservationNative());
      final controller = _StoragePresentation(
        signer,
        recoveryEligible: false,
        inspectable: true,
        problem: VaultProblem.observation(
          VaultProblemKind.unavailable,
          entryInspectionCode: code,
          entryInspectionDiagnostic: code == 'vault_inactive'
              ? NativeSupportDiagnostic.fromNative({
                  'version': 1,
                  'phase': 'inventory',
                  'reason': 'inactive',
                })
              : null,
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
      expect(find.text('Review recovery steps'), findsNothing);
      expect(find.text('Details for support'), findsNothing);
      expect(
        find
            .text(
              ['vault_expired', 'vault_cancelled'].contains(code)
                  ? 'Enter wallet passcode'
                  : 'Check again',
            )
            .hitTestable(),
        findsOneWidget,
      );
    });
  }
  for (final explained in [false, true]) {
    testWidgets(
      'inline support needs an unclear cause and typed facts: explained=$explained',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(360, 780);
        addTearDown(tester.view.reset);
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
          expect(find.byType(BottomSheet), findsNothing);
          expect(find.text('Review recovery steps'), findsOneWidget);
          await tester.tap(find.text('Details for support'));
          await tester.pumpAndSettle();
          expect(controller.stage, AppStage.storageBlocked);
        }
      },
    );
  }
}
