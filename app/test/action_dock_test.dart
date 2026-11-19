import 'package:vault/ui/shared_scan_layout.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/action_dock.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/slide_to_approve.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';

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
      ('account', "I'm ready, show my QR code", null),
      ('phrase', 'Slide to view Seed Phrase', 'View Seed Phrase'),
      ('address', 'Close', null),
      ('request', 'Cancel scan', null),
      ('preparation', 'Check my phone protection', null),
      ('protection', 'Create Wallet', null),
      ('removal', 'Slide to remove', 'Remove wallet'),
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
          case 'phrase':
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
            await app.inspectProtection();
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
        final primary = scenario == 'account'
            ? vaultControl(VaultSemanticIds.accountExportApprove)
            : const {'phrase', 'removal'}.contains(scenario)
            ? find.byType(SlideToApprove)
            : scenario == 'request'
            ? vaultControl(VaultSemanticIds.requestCancel)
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
        expect(
          find.ancestor(of: primary, matching: find.byType(VaultActionDock)),
          scenario == 'request' ? findsNothing : findsOneWidget,
        );
        final before = tester.getRect(primary);
        expect(
          before.height,
          greaterThanOrEqualTo(
            scenario == 'request'
                ? 44
                : const {
                    'account',
                    'preparation',
                    'protection',
                  }.contains(scenario)
                ? 50
                : 56,
          ),
        );
        if (scenario != 'request') {
          expect(
            tester.getRect(find.byType(VaultActionDock)).center.dy,
            greaterThan(viewport.size.height * .75),
            reason:
                'The full dock includes the separate dense-layout cancel row.',
          );
          expect(
            viewport.size.height - before.bottom,
            greaterThanOrEqualTo(24),
          );
          final cancel = find.byKey(const ValueKey('review-cancel-request'));
          final cancelRect = cancel.evaluate().isEmpty
              ? null
              : tester.getRect(cancel);
          final lowest = cancelRect != null && cancelRect.bottom > before.bottom
              ? cancelRect
              : before;
          if (lowest != before) {
            expect(lowest.top, greaterThanOrEqualTo(before.bottom));
          }
          expect(viewport.size.height - lowest.bottom, lessThanOrEqualTo(72));
        }
        if (scenario == 'request') {
          expect(
            before.top,
            greaterThan(
              tester
                  .getRect(
                    find.descendant(
                      of: find.byType(SharedScanViewport),
                      matching: find.text('Scan Request'),
                    ),
                  )
                  .bottom,
            ),
          );
          expect(before.right, lessThanOrEqualTo(viewport.size.width));
        } else {
          await tester.drag(
            find.byType(Scrollable).first,
            const Offset(0, -240),
          );
        }
        if (scenario == 'request') {
          await tester.pump(const Duration(milliseconds: 400));
        } else {
          await tester.pumpAndSettle();
        }
        expect(tester.getRect(primary), before);
        expect(primary.hitTestable(), findsOneWidget);
        if (scenario == 'account' || scenario == 'phrase') {
          expect(find.byType(CheckboxListTile), findsNothing);
          if (scenario == 'phrase') {
            expect(tester.widget<SlideToApprove>(primary).enabled, isTrue);
          } else {
            expect(
              tester
                  .widget<FilledButton>(
                    vaultControlDescendant<FilledButton>(
                      VaultSemanticIds.accountExportApprove,
                    ),
                  )
                  .onPressed,
              isNotNull,
            );
          }
          expect(accounts.reveals, isEmpty);
        }
        if (compactLabel != null) {
          final slide = tester.widget<SlideToApprove>(primary);
          expect(slide.label, label);
          expect(slide.compactLabel, compactLabel);
          expect(find.bySemanticsLabel(label).hitTestable(), findsOneWidget);
          expect(find.text(label).hitTestable(), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
        if (scenario == 'request') await app.closeRequestReview();
      });
    }
  }
}
