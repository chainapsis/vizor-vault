import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_window_layout.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/recovery/native/phrase_view_client.dart';
import 'package:vizor_vault/features/recovery/screens/phrase_screen.dart';
import 'package:vizor_vault/features/recovery/screens/word_display_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/credential_operation_actor.dart';
import 'support/design_capture.dart' show loadCaptureFonts;
import 'support/vault_semantic_finders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  const hinge = Rect.fromLTWH(420, 0, 24, 800);
  late CredentialOperationActor native;
  late PrivacyCoverController privacy;

  Future<void> pumpFold(WidgetTester tester, Widget child) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(864, 800)
      ..displayFeatures = const [
        ui.DisplayFeature(
          bounds: hinge,
          type: ui.DisplayFeatureType.hinge,
          state: ui.DisplayFeatureState.postureHalfOpened,
        ),
      ];
    addTearDown(tester.view.reset);
    native = CredentialOperationActor();
    privacy = PrivacyCoverController(native, clearInput: () {});
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      privacy.dispose();
      await native.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: AppPrivacyHost(
          privacy: privacy,
          lockFailure: false,
          child: child,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> uncover(WidgetTester tester) async {
    native.covers.add(const PrivacyCover(1, 1, PrivacyState.open));
    await tester.pumpAndSettle();
  }

  void expectInPane(WidgetTester tester, Finder target) {
    expect(tester.getRect(target).right, lessThanOrEqualTo(hinge.left));
    expect(
      find.ancestor(of: target, matching: find.byType(VaultTaskFrame)),
      findsOneWidget,
    );
  }

  testWidgets(
    'pending Settings keeps one pane and only Close cancels the request',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      rig.app.selectSection(AppSection.settings);
      final pending = Completer<PhraseOutcome>();
      rig.phrase.onLaunch = () => pending.future;
      rig.phrase.onCancel = () async =>
          pending.complete(PhraseOutcome.cancelled);
      await pumpFold(tester, ProductShell(controller: rig.app));
      await uncover(tester);
      final entry = vaultControl(VaultSemanticIds.phraseEntry);
      await tester.ensureVisible(entry);
      await tester.pumpAndSettle();
      final bounds = tester.getRect(entry);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(rig.app.stage, AppStage.phraseView);
      final owner = rig.phrase.launches.single;
      expectInPane(tester, entry);
      expect(tester.getRect(entry), bounds);
      await tester.tapAt(bounds.center);
      await tester.pumpAndSettle();
      expect(rig.phrase.launches, [owner]);
      expect(rig.phrase.cancellations, isEmpty);
      final close = vaultControl(VaultSemanticIds.phraseClose);
      expectInPane(tester, close);
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(rig.phrase.cancellations, [owner]);
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.section, AppSection.settings);
    },
  );

  for (final interrupted in [true, false]) {
    testWidgets(
      'folded viewing notice preserves cover and return after ${interrupted ? 'interruption' : 'failure'}',
      (tester) async {
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        rig.app.selectSection(AppSection.settings);
        rig.phrase.onLaunch = () async => throw (interrupted
            ? const NativeFailure('vault_phrase_interrupted')
            : const NativeFailure('vault_unavailable'));
        rig.app.openPhraseView();
        await pumpFold(tester, ProductShell(controller: rig.app));
        expect(rig.phrase.launches, isEmpty);
        await uncover(tester);
        expect(rig.app.stage, AppStage.phraseView);
        expect(
          tester.widget<PhraseScreen>(find.byType(PhraseScreen)).wordClient,
          isNull,
        );
        expect(rig.phrase.launches, hasLength(1));
        final title = find.text('Viewing stopped');
        final retry = vaultControl(VaultSemanticIds.phraseApprove);
        final close = vaultControl(VaultSemanticIds.phraseClose);
        for (final target in [title, close, if (interrupted) retry]) {
          expectInPane(tester, target);
        }
        expect(retry, interrupted ? findsOneWidget : findsNothing);
        expect(close.hitTestable(), findsOneWidget);

        expect(
          find.semantics.byLabel(RegExp('Viewing stopped')),
          findsOneWidget,
        );
        privacy.setForeground(false);
        await tester.pumpAndSettle();
        expect(close.hitTestable(), findsNothing);
        expect(retry.hitTestable(), findsNothing);
        expect(find.semantics.byLabel(RegExp('Viewing stopped')), findsNothing);
        privacy.setForeground(true);
        await tester.pumpAndSettle();
        expect(rig.phrase.launches, hasLength(1));
        if (interrupted) {
          await tester.tap(retry);
          await tester.pumpAndSettle();
          expect(rig.phrase.launches, hasLength(2));
          expect(title, findsOneWidget);
          await tester.tap(close);
        } else {
          await tester.binding.handlePopRoute();
        }
        await tester.pumpAndSettle();
        expect(rig.app.stage, AppStage.shell);
        expect(rig.app.section, AppSection.settings);
        expect(title, findsNothing);
        expect(native.submissions, isEmpty);
      },
    );
  }

  for (final quiz in [false, true]) {
    testWidgets(
      '${quiz ? 'quiz wait' : 'masked Settings display'} stays in one pane across privacy cover',
      (tester) async {
        var closed = 0;
        var continued = 0;
        final surfaceKey = GlobalKey();
        // Exercise the public card used after concealment and while the quiz loads.
        await pumpFold(
          tester,
          WordDisplayScreen.concealed(
            surfaceKey: surfaceKey,
            onClose: () => closed++,
            onContinue: quiz ? () => continued++ : null,
            vaultLabel: quiz ? null : 'Preview',
          ),
        );
        await uncover(tester);
        final surface = surfaceKey.currentContext!;
        final card = find.byKey(const ValueKey('setup-backup-card'));
        final action = vaultControl(
          quiz ? 'vault.wordDisplay.continue' : 'vault.wordDisplay.done',
        );
        final close = vaultControl(
          quiz ? VaultSemanticIds.actionBack : 'vault.wordDisplay.close',
        );
        void checkDisplay() {
          expect(surfaceKey.currentContext, same(surface));
          for (final target in [card, action, close]) {
            expectInPane(tester, target);
          }
          expect(find.text('******'), findsNWidgets(24));
          expect(
            find.bySemanticsIdentifier('vault.wordDisplay.position.1'),
            findsNothing,
          );
          expect(
            tester
                .getSemantics(action)
                .getSemanticsData()
                .hasAction(ui.SemanticsAction.tap),
            !quiz,
          );
        }

        checkDisplay();
        expect(
          find.semantics.byLabel(RegExp('Your secret passphrase')),
          findsOneWidget,
        );
        privacy.setForeground(false);
        await tester.pumpAndSettle();
        expect(action.hitTestable(), findsNothing);
        expect(close.hitTestable(), findsNothing);
        expect(
          find.semantics.byLabel(RegExp('Your secret passphrase')),
          findsNothing,
        );
        privacy.setForeground(true);
        await tester.pumpAndSettle();
        checkDisplay();
        expect(closed, 0);
        await tester.tapAt(tester.getCenter(action));
        await tester.pumpAndSettle();
        expect(continued, 0);
        expect(closed, quiz ? 0 : 1);
        await tester.tap(close);
        expect(closed, quiz ? 1 : 2);
        expect(native.submissions, isEmpty);
      },
    );
  }
}
