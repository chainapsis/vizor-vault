import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/step_progress.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/state/credential_form_state.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';

import 'support/custody_fakes.dart';
import 'support/vault_semantic_finders.dart';
import 'support/credential_operation_actor.dart';

double firstSegment(WidgetTester tester) => tester
    .widget<FractionallySizedBox>(
      find
          .descendant(
            of: find.byType(StepProgress),
            matching: find.byType(FractionallySizedBox),
          )
          .first,
    )
    .widthFactor!;

void main() {
  testWidgets(
    'setup progress continues into the credential overlay and returns',
    (tester) async {
      final native = CredentialOperationActor();
      final credentials = CredentialRouteController(
        native,
        contextFor: (_) => const CredentialContext(CredentialFlow.setupCreate),
      );
      final changes = ValueNotifier(0);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        credentials.dispose();
        changes.dispose();
        await native.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: SetupProgressScope(
            listenable: changes,
            shouldReset: () => false,
            builder: (_) => CredentialRoutePresenter(
              credentials: credentials,
              child: StepScaffold(
                progress: SetupStage.lock.at(SetupLockProgress.unlockMethod),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      List<double> foregroundSegments() => tester
          .widgetList<FractionallySizedBox>(
            find.descendant(
              of: find.byType(StepProgress).last,
              matching: find.byType(FractionallySizedBox),
            ),
          )
          .map((box) => box.widthFactor!)
          .toList();
      expect(foregroundSegments(), [1, .25, 0]);
      final pending = credentials.run(
        '1'.padLeft(64, '0'),
        CredentialFlow.setupCreate,
        () async => native.need(
          '1'.padLeft(64, '0'),
          purpose: CredentialPurpose.set,
          method: CredentialMethod.password,
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(foregroundSegments(), [
        1,
        .25,
        0,
      ], reason: 'The form starts at the already rendered Lock position');
      await tester.pump(const Duration(milliseconds: 520));
      expect(foregroundSegments(), [1, closeTo(.6, .0001), 0]);
      await credentials.perform(CredentialAction.back);
      await pending;
      await tester.pump();
      expect(foregroundSegments(), [1, .25, 0]);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('a fresh setup bar never inherits another flow’s final step', (
    tester,
  ) async {
    Future<void> mount(int step, double fraction) => tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: StepProgress(
          key: ValueKey(step),
          position: StepPosition(index: step, count: 5, fraction: fraction),
        ),
      ),
    );
    await mount(4, 1);
    await tester.pumpAndSettle();
    expect(firstSegment(tester), 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await mount(0, .5);
    expect(firstSegment(tester), 0);
    await tester.pumpAndSettle();
    expect(firstSegment(tester), .5);
  });

  for (final reduced in [false, true]) {
    testWidgets('setup cut leaves one entry reveal, reduce motion=$reduced', (
      tester,
    ) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final signer = VaultController(CustodyObservationNative());
      final app = AppController(
        signer,
        vaultService: MemoryVaultService(state: VaultState.empty),
        initialStage: AppStage.welcome,
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        app.dispose();
        signer.dispose();
        // Let an in-flight bounded public advice read finish after unmount.
        await tester.pump(const Duration(milliseconds: 1500));
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: MediaQuery(
            data: MediaQueryData.fromView(tester.view)
                .copyWith(disableAnimations: reduced),
            child: SetupProgressScope(
              listenable: app,
              shouldReset: () => app.stage == AppStage.welcome,
              builder: (_) => ProductShell(controller: app),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      List<double> opacityAbove(Finder child) => [
        for (final fade in tester.widgetList<FadeTransition>(
          find.ancestor(of: child, matching: find.byType(FadeTransition)),
        ))
          fade.opacity.value,
        for (final element
            in find
                .ancestor(of: child, matching: find.byType(Opacity))
                .evaluate())
          (element.widget as Opacity).opacity,
      ];

      Future<void> enter(String action, String title) async {
        await tester.tap(vaultControl(action));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 64));
        final heading = find.text(title);
        expect(heading, findsOneWidget);
        expect(
          opacityAbove(find.byType(StepScaffold)).where((value) => value < 1),
          isEmpty,
          reason: 'the new scaffold and controls must be opaque',
        );
        expect(
          opacityAbove(heading).where((value) => value < 1),
          hasLength(1),
          reason: 'the incoming content owns its only fade',
        );
        await tester.pumpAndSettle();
        expect(opacityAbove(heading), everyElement(1));
      }

      await enter(VaultSemanticIds.setupCreate, 'Two phones,\none wallet');
      expect(find.text('Vizor Vault'), findsNothing);
      await enter(VaultSemanticIds.setupHowContinue, 'Prepare this phone');
      expect(find.text('Two phones,\none wallet'), findsNothing);
      expect(firstSegment(tester), .5);
      await confirmPreparationChecks(tester);
      await app.inspectProtection();
      await tester.pump();
      expect(firstSegment(tester), reduced ? 1 : .5);
      await tester.pumpAndSettle();
      expect(firstSegment(tester), 1);
      await app.goBack();
      await tester.pump();
      expect(firstSegment(tester), reduced ? .5 : 1);
      await tester.pumpAndSettle();
      expect(firstSegment(tester), .5);
      await app.goBack();
      await tester.pumpAndSettle();
      expect(find.text('Two phones,\none wallet'), findsOneWidget);
      await app.goBack();
      await tester.pumpAndSettle();
      expect(find.text('Vizor Vault'), findsOneWidget);
      await tester.tap(vaultControl(VaultSemanticIds.setupCreate));
      await tester.pumpAndSettle();
      await tester.tap(vaultControl(VaultSemanticIds.setupHowContinue));
      await tester.pump();
      expect(firstSegment(tester), reduced ? .5 : 0);
    });
  }
}
