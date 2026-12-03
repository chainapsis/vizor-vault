import 'support/vault_semantic_finders.dart';

import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/account/screens/account_screen.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/recovery/screens/phrase_screen.dart';
import 'package:vizor_vault/core/design/widgets/reveal_consent.dart';
import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';

import 'account_service_test.dart' show fixture;
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';

class _Presentation implements QrPresentationClient {
  Completer<void>? pending;
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {
    await pending?.future;
  }

  @override
  Future<void> end(String id) async {}
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  final viewports = const bool.fromEnvironment('VAULT_CAPTURE_393')
      ? remainingScreenViewports.where((viewport) => viewport.size.width == 393)
      : captureViewports;
  for (final viewport in viewports) {
    for (final scene in [
      'account-consent',
      'account-preparing',
      'account-display',
      'phrase-consent',
    ]) {
      testWidgets('reveal $scene ${viewport.name}', (tester) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
        tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewPadding);
        final signer = VaultController(CustodyObservationNative());
        final account = RecordingAccountService();
        account.onReveal = () async => AccountDisplay.fromNative(
          fixture(),
          lifetime: const TimedQrLifetime(Duration(seconds: 120)),
        );
        final presentation = _Presentation();
        if (scene == 'account-preparing') {
          presentation.pending = Completer<void>();
        }
        final app = AppController(
          signer,
          passphraseService: PassphraseFake(),
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          ),
          accountService: account,
        );
        await app.refreshInventory();
        if (scene == 'phrase-consent') {
          app.openPhraseView();
        } else {
          app.openAccountReveal();
          if (scene != 'account-consent') {
            app.acknowledgeAccount(true);
            await app.revealAccount();
          }
        }
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: ListenableBuilder(
                listenable: app,
                builder: (_, _) => scene == 'phrase-consent'
                    ? PhraseScreen(
                        controller: app,
                        accountName: app.accountDisplayName,
                      )
                    : AccountScreen(
                        controller: app,
                        presentationService: presentation,
                      ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(CheckboxListTile), findsNothing);
        if (scene == 'account-consent') {
          expect(find.text('Connect Vizor Wallet'), findsOneWidget);
          expect(
            find.text(
              "Vizor Wallet will see this vault's balance, activity and messages. It can't spend without Vizor Vault.",
            ),
            findsOneWidget,
          );
          expect(find.text('Show account QR').hitTestable(), findsOneWidget);
          expect(find.byType(SlideToApprove), findsNothing);
          expect(
            app.accountDisplay,
            isNull,
            reason: 'Viewing data is not requested before acknowledgement',
          );
        }
        if (scene == 'phrase-consent') {
          final consent = tester.widget<RevealConsent>(
            find.byType(RevealConsent),
          );
          final warning = find.text(consent.warning);
          expect(warning, findsOneWidget);
          final heading = find.text(ScreenCopy.recoveryWords);
          expect(heading, findsOneWidget);
          expect(
            tester.getRect(heading).bottom,
            lessThan(tester.getRect(warning).top),
          );
          expect(
            tester.getRect(warning).bottom,
            lessThan(tester.getRect(find.text(ScreenCopy.details)).top),
          );
          final usable = tester.getRect(find.byType(VaultShortStatusLayout));
          final content = tester.getRect(
            find.byKey(const ValueKey('reveal-consent-content')),
          );
          if (viewport.textScale == 1) {
            expect(content.center.dy, closeTo(usable.center.dy, .1));
          } else {
            expect(
              tester
                  .state<ScrollableState>(find.byType(Scrollable))
                  .position
                  .maxScrollExtent,
              greaterThan(0),
            );
          }
          expect(find.byType(ReviewApprovalDock).hitTestable(), findsOneWidget);
        }
        if (scene == 'account-display' || scene == 'account-preparing') {
          expect(
            vaultControl(VaultSemanticIds.accountExportHide).hitTestable(),
            findsOneWidget,
          );
          expect(find.text('Hide account QR'), findsNothing);
          expect(find.text(ScreenCopy.done).hitTestable(), findsOneWidget);
          final plate = tester.getRect(
            find.byKey(const ValueKey('qr-plate-square')),
          );
          final scroll = tester.getRect(find.byType(Scrollable).first);
          expect(plate.top, greaterThanOrEqualTo(scroll.top));
          expect(plate.bottom, lessThanOrEqualTo(scroll.bottom));
        }
        if (viewport.textScale == 1 && scene == 'phrase-consent') {
          for (final element in find.byType(Scrollable).evaluate()) {
            final state = (element as StatefulElement).state as ScrollableState;
            expect(
              state.position.maxScrollExtent,
              lessThanOrEqualTo(1),
              reason: '$scene fits without scrolling',
            );
          }
        }
        if (scene == 'account-preparing') {
          expect(find.text('Preparing QR…'), findsOneWidget);
          expect(
            find.byWidgetPredicate(
              (widget) =>
                  widget is CustomPaint && widget.painter is QrMatrixPainter,
            ),
            findsNothing,
          );
        }
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'reveal-$scene',
          viewport: viewport,
          primaryControls: [
            if (scene == 'phrase-consent')
              'Slide to view secret passphrase'
            else if (scene == 'account-consent')
              'Show account QR'
            else
              ScreenCopy.done,
          ],
          evidence: const {
            'scope': 'production widgets; public synthetic account and presentation lease',
            'safeAreaTop': 47,
            'safeAreaBottom': 34,
          },
        );
        if (viewport.textScale == 2 && scene.endsWith('consent')) {
          final dockFinder = scene == 'phrase-consent'
              ? find.byType(ReviewApprovalDock)
              : vaultControl(VaultSemanticIds.accountExportApprove);
          final dock = tester.getRect(dockFinder);
          final warning = scene == 'phrase-consent'
              ? tester.widget<RevealConsent>(find.byType(RevealConsent)).warning
              : "Vizor Wallet will see this vault's balance, activity and messages. It can't spend without Vizor Vault.";
          await tester.ensureVisible(find.text(warning));
          await tester.pumpAndSettle();
          expect(find.text(warning).hitTestable(), findsOneWidget);
          expect(tester.getRect(dockFinder), dock);
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'reveal-$scene-guidance',
            viewport: viewport,
            primaryControls: [
              scene == 'phrase-consent'
                  ? 'Slide to view secret passphrase'
                  : ScreenCopy.readyShowMyQr,
            ],
          );
        }
        if (presentation.pending case final pending?) pending.complete();
        if (scene == 'phrase-consent') {
          await app.closePhraseView();
        } else {
          await app.closeAccountReveal();
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        app.dispose();
        signer.dispose();
        await account.privacy.close();
      });
    }
  }
}
