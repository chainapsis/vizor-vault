import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/recovery_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/ui/action_dock.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/product_shell.dart';
import 'package:seal/ui/seal_controller.dart';
import 'package:seal/ui/slide_to_approve.dart';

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
    for (final (scenario, label) in const [
      ('account', 'Show account QR'),
      ('phrase', 'Authenticate to view words'),
      ('address', 'Scan address'),
      ('request', 'Close request'),
      ('preparation', 'Check device protection'),
      ('protection', 'Create wallet'),
      ('removal', 'Slide to remove'),
      ('storage', 'Inspect storage again'),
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
        final signer = SealController(native);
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
            app.begin();
          case 'protection':
            app.begin();
            for (var index = 0; index < 4; index++) {
              app.setPreparationItem(index, checked: true);
            }
            app.inspectProtection();
            await app.runCapabilityProbe();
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
        if (scenario == 'request') {
          final close = find.byTooltip(label);
          expect(find.text('Scan request'), findsOneWidget);
          expect(find.text('Start scan'), findsNothing);
          expect(close.hitTestable(), findsOneWidget);
          expect(
            find.ancestor(of: close, matching: find.byType(HazeActionDock)),
            findsNothing,
          );
          final closeRect = tester.getRect(close);
          expect(closeRect.top, greaterThanOrEqualTo(24));
          expect(closeRect.bottom, lessThan(viewport.size.height * .25));
          expect(tester.takeException(), isNull);
          await app.closeRequestReview();
          return;
        }
        if ((scenario == 'account' || scenario == 'phrase') &&
            viewport.textScale == 2) {
          final warning = find.textContaining(
            scenario == 'account'
                ? 'Your wallet app gets viewing access'
                : 'Your recovery words give full access',
          );
          expect(warning, findsOneWidget);
          final body = tester.getRect(find.byType(Scrollable).first);
          final warningContext = tester.element(warning);
          final theme = Theme.of(warningContext);
          final style = scenario == 'account'
              ? theme.textTheme.bodyMedium!
              : theme.textTheme.bodyLarge!;
          final readableHeight =
              MediaQuery.textScalerOf(warningContext).scale(style.fontSize!) *
              style.height! *
              3;
          final fade = find.byKey(const ValueKey('scroll-bottom-fade'));
          final readableBody = fade.evaluate().isEmpty
              ? body
              : Rect.fromLTRB(
                  body.left,
                  body.top,
                  body.right,
                  tester.getRect(fade).top,
                );
          final visibleWarning = readableBody.intersect(
            tester.getRect(warning),
          );
          expect(
            visibleWarning.height,
            greaterThanOrEqualTo(readableHeight - 1),
            reason:
                'At least three warning lines remain visible above consent.',
          );
        }
        final primary = scenario == 'removal'
            ? find.byType(SlideToApprove)
            : find
                  .ancestor(
                    of: find.text(label),
                    matching: find.bySubtype<ButtonStyleButton>(),
                  )
                  .first;
        expect(primary.hitTestable(), findsOneWidget);
        expect(
          find.ancestor(of: primary, matching: find.byType(HazeActionDock)),
          findsOneWidget,
        );
        final before = tester.getRect(primary);
        expect(before.height, greaterThanOrEqualTo(56));
        expect(before.center.dy, greaterThan(viewport.size.height * .75));
        expect(viewport.size.height - before.bottom, greaterThanOrEqualTo(24));
        // At ordinary text the secondary dismissal follows the primary.
        final removalInDock = find.descendant(
          of: find.byType(HazeActionDock),
          matching: find.text('Keep wallet'),
        );
        final lowest =
            scenario == 'removal' && removalInDock.evaluate().isNotEmpty
            ? tester.getRect(
                find
                    .ancestor(
                      of: removalInDock.first,
                      matching: find.bySubtype<ButtonStyleButton>(),
                    )
                    .first,
              )
            : before;
        if (lowest != before) {
          expect(lowest.top, greaterThanOrEqualTo(before.bottom - 0.5));
        }
        expect(viewport.size.height - lowest.bottom, lessThanOrEqualTo(72));
        final scrollable = find.byType(Scrollable).first;
        await tester.drag(scrollable, const Offset(0, -240));
        await tester.pumpAndSettle();
        expect(tester.getRect(primary), before);
        expect(primary.hitTestable(), findsOneWidget);
        if (scenario == 'account' || scenario == 'phrase') {
          expect(tester.widget<ButtonStyleButton>(primary).onPressed, isNull);
          expect(accounts.reveals, isEmpty);
          final consent = find.byType(CheckboxListTile);
          expect(consent.hitTestable(), findsOneWidget);
          expect(
            find.ancestor(of: consent, matching: find.byType(HazeActionDock)),
            findsOneWidget,
          );
          final consentRect = tester.getRect(consent);
          expect(before.top - consentRect.bottom, closeTo(8, .1));
          expect(consentRect.top, greaterThanOrEqualTo(24));
          await tester.drag(scrollable, const Offset(0, 240));
          await tester.pumpAndSettle();
          expect(tester.getRect(consent), consentRect);
          await tester.tap(consent);
          await tester.pump();
          expect(
            tester.widget<ButtonStyleButton>(primary).onPressed,
            isNotNull,
          );
          expect(accounts.reveals, isEmpty);
          await tester.tap(consent);
          await tester.pump();
          expect(tester.widget<ButtonStyleButton>(primary).onPressed, isNull);
        }
        expect(tester.takeException(), isNull);
      });
    }
  }
}
