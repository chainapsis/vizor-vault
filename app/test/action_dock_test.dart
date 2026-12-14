import 'dart:async';

import 'package:vizor_vault/features/home/widgets/padlock_preload.dart';

import 'package:vizor_vault/features/scanning/widgets/shared_scan_layout.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart'
    as foundation_button;

import 'support/vault_semantic_finders.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/core/design/widgets/action_dock.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart'
    as foundation;
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/recovery/native/phrase_view_client.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';
import 'support/phrase_fakes.dart';

void main() {
  setUpAll(loadCaptureFonts);
  for (final viewport in <CaptureViewport>[
    (
      name: '390',
      size: Size(390, 844),
      textScale: 1,
      brightness: Brightness.light,
    ),
    (
      name: '320-short',
      size: Size(320, 568),
      textScale: 1,
      brightness: Brightness.dark,
    ),
    (
      name: '320-short-large',
      size: Size(320, 568),
      textScale: 2,
      brightness: Brightness.light,
    ),
  ]) {
    for (final (scenario, label, compactLabel) in const [
      ('account', 'Show QR with Quantum storage', null),
      ('phrase-failure', 'Close', null),
      ('address', 'Close', null),
      ('request', 'Cancel scan', null),
      ('preparation', 'Check this phone', null),
      ('protection', 'Continue', null),
      ('removal', 'Slide to remove', 'Remove vault'),
      ('storage', 'Check again', null),
    ]) {
      testWidgets('$scenario keeps its primary reachable at ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, viewport);
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
        tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewPadding);
        final setup = scenario == 'preparation' || scenario == 'protection';
        final native = CustodyObservationNative();
        final signer = VaultController(native);
        final accounts = RecordingAccountService();
        final phrase = RecordingPhraseService()
          ..onLaunch = () =>
              Future.error(const NativeFailure('vault_unavailable'));
        final requests = RecordingSharedSpendService()..installChannel();
        addTearDown(requests.dispose);
        final app = AppController(
          signer,
          passphraseService: PassphraseFake(),
          vaultService: MemoryVaultService(
            state: scenario == 'storage'
                ? VaultState.missing
                : setup
                ? VaultState.empty
                : VaultState.locked,
            profile: setup || scenario == 'storage'
                ? null
                : RecoveryProfile.androidStrongBox.wireId,
          ),
          accountService: accounts,
          phraseService: phrase,
          sharedSpendService: requests,
          requestCameraService: RequestCamera(),
        );
        addTearDown(() {
          app.dispose();
          signer.dispose();
        });
        await app.refreshInventory();
        switch (scenario) {
          case 'account':
            app.openAccountReveal();
          case 'phrase-failure':
            app.openPhraseView();
          case 'address':
            app.openAddressCheck();
          case 'request':
            await app.openRequestReview();
          case 'preparation':
            await app.begin();
            app.continueSetupIntroduction();
          case 'protection':
            await app.begin();
            app.continueSetupIntroduction();
          case 'removal':
            app.openRetirement();
        }
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(viewport.brightness),
            home: ProductShell(controller: app),
          ),
        );
        if (scenario == 'request') {
          await tester.pump();
        } else {
          await tester.pumpAndSettle();
        }
        if (scenario == 'protection') {
          await confirmPreparationChecks(tester);
          await app.inspectProtection();
          await tester.pumpAndSettle();
        }
        final usesFoundationDock =
            setup ||
            const {
              'account',
              'removal',
              'address',
              'storage',
              'phrase-failure',
            }.contains(scenario);
        final primary = scenario == 'account'
            ? vaultControl(VaultSemanticIds.accountExportApprove)
            : scenario == 'phrase-failure'
            ? vaultControl(VaultSemanticIds.phraseClose)
            : scenario == 'removal'
            ? find.byType(SlideToApprove)
            : scenario == 'address'
            ? vaultControl(VaultSemanticIds.actionPageClose)
            : scenario == 'request'
            ? vaultControl(VaultSemanticIds.requestCancel)
            : scenario == 'storage'
            ? vaultControl(VaultSemanticIds.settingsRecheck)
            : setup
            ? vaultControl(
                scenario == 'preparation'
                    ? VaultSemanticIds.setupCheckProtection
                    : VaultSemanticIds.setupCreate,
              )
            : find
                  .ancestor(
                    of: find.text(label),
                    matching: find.bySubtype<ButtonStyleButton>(),
                  )
                  .first;
        if (scenario == 'request') {
          await tester.ensureVisible(primary);
          await tester.pump();
        }
        expect(primary.hitTestable(), findsOneWidget);
        final dock = usesFoundationDock
            ? find.byType(foundation.Dock)
            : find.byType(VaultActionDock);
        expect(
          find.ancestor(of: primary, matching: dock),
          scenario == 'request' ? findsNothing : findsOneWidget,
        );
        if (setup) {
          expect(
            find.descendant(of: primary, matching: find.text(label)),
            findsOneWidget,
          );
        }
        final before = tester.getRect(primary);
        expect(
          before.height,
          greaterThanOrEqualTo(
            scenario == 'request'
                ? 44
                : scenario == 'phrase-failure'
                ? VaultSizing.primaryAction
                : usesFoundationDock && scenario != 'removal'
                ? 50
                : 56,
          ),
        );
        if (scenario != 'request') {
          expect(
            tester.getRect(dock).center.dy,
            greaterThan(viewport.size.height * .75),
            reason:
                'The full dock includes the separate dense-layout cancel row.',
          );
          expect(
            viewport.size.height - before.bottom,
            greaterThanOrEqualTo(24),
          );
          final lowerAction = switch (scenario) {
            'account' => vaultControl(
              VaultSemanticIds.accountExportShieldedOnly,
            ),
            'storage' => vaultControl(VaultSemanticIds.recoverySteps),
            _ => find.byKey(const ValueKey('review-cancel-request')),
          };
          if (scenario == 'account') {
            // Reveal only what is needed for the whole action to be tappable.
            await Scrollable.ensureVisible(
              tester.element(lowerAction),
              alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
            );
            await tester.pumpAndSettle();
            expect(lowerAction.hitTestable(), findsOneWidget);
            expect(
              tester.getRect(lowerAction).bottom,
              lessThanOrEqualTo(viewport.size.height - 24),
            );
          }
          // Both rectangles must describe the same scroll position.
          final current = tester.getRect(primary);
          final lowerActionRect = lowerAction.evaluate().isEmpty
              ? null
              : tester.getRect(lowerAction);
          final lowest =
              lowerActionRect != null && lowerActionRect.bottom > current.bottom
              ? lowerActionRect
              : current;
          if (lowest != current) {
            expect(lowest.top, greaterThanOrEqualTo(current.bottom));
          }
          expect(viewport.size.height - lowest.bottom, lessThanOrEqualTo(72));
          if (scenario == 'account') {
            final caption = find.text('Includes your account name.');
            await tester.ensureVisible(caption);
            await tester.pumpAndSettle();
            expect(caption.hitTestable(), findsOneWidget);
            expect(lowerAction.hitTestable(), findsOneWidget);
            expect(
              tester.getRect(caption).top,
              greaterThanOrEqualTo(tester.getRect(lowerAction).bottom),
            );
            expect(
              viewport.size.height - tester.getRect(caption).bottom,
              inInclusiveRange(24, 72),
            );
            await tester.ensureVisible(primary);
            await tester.pumpAndSettle();
          }
        }
        if (scenario == 'request') {
          expect(
            before.top,
            greaterThan(
              tester
                  .getRect(
                    find.descendant(
                      of: find.byType(SharedScanViewport),
                      matching: find.text('Scan a request'),
                    ),
                  )
                  .bottom,
            ),
          );
          expect(before.right, lessThanOrEqualTo(viewport.size.width));
        } else {
          final scrollable = find.byType(Scrollable);
          if (scrollable.evaluate().isNotEmpty) {
            await tester.drag(scrollable.first, const Offset(0, -240));
          }
        }
        if (scenario == 'request') {
          await tester.pump(const Duration(milliseconds: 400));
        } else {
          await tester.pumpAndSettle();
        }
        expect(tester.getRect(primary), before);
        expect(primary.hitTestable(), findsOneWidget);
        if (scenario == 'account') {
          expect(tester.getSemantics(primary).label, label);
          expect(
            tester
                .widget<foundation_button.VaultButton>(
                  vaultControlAncestor<foundation_button.VaultButton>(
                    VaultSemanticIds.accountExportApprove,
                  ),
                )
                .onPressed,
            isNotNull,
          );
          expect(accounts.reveals, isEmpty);
        }
        if (compactLabel != null) {
          final slide = tester.widget<SlideToApprove>(primary);
          expect(slide.label, label);
          expect(slide.compactLabel, compactLabel);
          expect(find.bySemanticsLabel(label).hitTestable(), findsOneWidget);
          expect(find.text(label).hitTestable(), findsOneWidget);
        }
        if (scenario == 'phrase-failure') {
          expect(app.stage, AppStage.phraseView);
          expect(app.phraseBusy, isFalse);
          expect(find.byType(SlideToApprove), findsNothing);
          expect(vaultControl(VaultSemanticIds.phraseApprove), findsNothing);
          final close = tester.widget<foundation_button.VaultButton>(
            vaultControlAncestor<foundation_button.VaultButton>(
              VaultSemanticIds.phraseClose,
            ),
          );
          expect(close.label, label);
          expect(tester.widget<Semantics>(primary).properties.label, label);
          expect(
            find
                .descendant(of: primary, matching: find.text(label))
                .hitTestable(),
            findsOneWidget,
          );
          expect(close.kind, foundation_button.VaultButtonKind.primary);
          expect(close.onPressed, isNotNull);
          expect(phrase.launches, hasLength(1));
          expect(accounts.reveals, isEmpty);
          await tester.tap(primary);
          await tester.pumpAndSettle();
          expect(app.stage, AppStage.shell);
          expect(primary, findsNothing);
          expect(phrase.launches, hasLength(1));
          expect(phrase.cancellations, isEmpty);
        }
        expect(tester.takeException(), isNull);
        if (scenario == 'request') await app.closeRequestReview();
        await tester.pumpWidget(const SizedBox.shrink());
        PadlockPreload.debugReset();
      });
    }
    testWidgets(
      'phrase native handoff Close stays reachable at ${viewport.name}',
      (tester) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final signer = VaultController(CustodyObservationNative());
        final outcome = Completer<PhraseOutcome>();
        final phrase = RecordingPhraseService();
        phrase.onLaunch = () => outcome.future;
        phrase.onCancel = () async {
          if (!outcome.isCompleted) {
            outcome.complete(PhraseOutcome.cancelled);
          }
        };
        final app = AppController(
          signer,
          phraseService: phrase,
          passphraseService: PassphraseFake(),
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
        );
        addTearDown(() {
          app.dispose();
          signer.dispose();
        });
        await app.refreshInventory();
        app.openPhraseView();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(viewport.brightness),
            home: ProductShell(controller: app),
          ),
        );
        await tester.pumpAndSettle();
        expect(app.stage, AppStage.phraseView);
        expect(app.phraseBusy, isTrue);
        expect(phrase.launches, hasLength(1));
        expect(find.byType(SlideToApprove), findsNothing);
        expect(find.byType(foundation.Dock), findsNothing);
        expect(find.byType(VaultActionDock), findsNothing);
        final close = vaultControl(VaultSemanticIds.phraseClose);
        expect(close.hitTestable(), findsOneWidget);
        final before = tester.getRect(close);
        expect(before.height, greaterThanOrEqualTo(44));
        expect(before.top, greaterThanOrEqualTo(tester.view.padding.top));
        expect(before.right, lessThanOrEqualTo(viewport.size.width));
        await tester.pump(const Duration(seconds: 1));
        expect(tester.getRect(close), before);
        expect(phrase.launches, hasLength(1));
        await tester.tap(close);
        await tester.pumpAndSettle();
        expect(phrase.cancellations, [phrase.launches.single]);
        expect(app.stage, AppStage.shell);
        expect(app.busy, isFalse);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
