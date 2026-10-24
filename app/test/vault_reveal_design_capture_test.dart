import 'package:vault/data/qr_lifetime.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_service.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/account_screen.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/phrase_screen.dart';
import 'package:vault/ui/reveal_consent.dart';
import 'package:vault/ui/qr_frame_player.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/slide_to_approve.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/haze_components.dart';

import 'account_service_test.dart' show fixture;
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';

class _Presentation implements QrPresentationService {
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

  for (final viewport in captureViewports) {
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
        if (scene.endsWith('consent')) {
          final heading = find.text(
            scene == 'phrase-consent'
                ? 'View in private'
                : 'Share viewing access',
          );
          final scopes = find.byType(HazeScopeLine);
          expect(
            tester.getRect(heading).bottom,
            lessThan(tester.getRect(scopes).top),
          );
          final consent = tester.widget<RevealConsent>(
            find.byType(RevealConsent),
          );
          expect(
            tester.getRect(scopes).bottom,
            lessThan(tester.getRect(find.text(consent.description)).top),
          );
          expect(
            tester.getRect(find.text(consent.description)).bottom,
            lessThan(tester.getRect(find.text(consent.warning)).top),
          );
          expect(
            tester.getRect(find.text(consent.warning)).bottom,
            lessThan(tester.getRect(find.text('Details')).top),
          );
          final usable = tester.getRect(find.byType(HazeShortStatusLayout));
          final content = tester.getRect(
            find.byKey(const ValueKey('reveal-consent-content')),
          );
          if (viewport.textScale == 1) {
            expect(content.center.dy, closeTo(usable.center.dy, 0.1));
          } else {
            final scroll = tester.state<ScrollableState>(
              find.byType(Scrollable),
            );
            expect(scroll.position.maxScrollExtent, greaterThan(0));
          }
          expect(find.byType(ReviewApprovalDock).hitTestable(), findsOneWidget);
        }
        if (scene == 'account-display' || scene == 'account-preparing') {
          expect(find.byTooltip('Close account QR'), findsNothing);
          expect(find.text('Hide account QR'), findsOneWidget);
          final plate = tester.getRect(
            find.byKey(const ValueKey('qr-plate-square')),
          );
          final scroll = tester.getRect(find.byType(Scrollable).first);
          expect(plate.top, greaterThanOrEqualTo(scroll.top));
          expect(plate.bottom, lessThanOrEqualTo(scroll.bottom));
        }
        if (viewport.textScale == 1) {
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
              'Slide to view words'
            else if (scene == 'account-consent')
              'Slide to show QR'
            else
              'Hide account QR',
          ],
          evidence: const {
            'scope': 'production widgets; public synthetic account and presentation lease',
            'safeAreaTop': 47,
            'safeAreaBottom': 34,
          },
        );
        if (scene == 'account-display') {
          final next = find.byKey(const ValueKey('qr-frame-next'));
          if (next.hitTestable().evaluate().isEmpty) {
            await tester.ensureVisible(next);
            await tester.pump();
          }
          await tester.tap(find.byKey(const ValueKey('qr-frame-next')));
          await tester.pumpAndSettle();
          expect(find.text('Part 2 of 2'), findsOneWidget);
          final plate = find.byKey(const ValueKey('qr-plate-square'));
          final rect = tester.getRect(plate);
          final viewportRect = tester.getRect(find.byType(Scrollable).first);
          if (rect.top < viewportRect.top ||
              rect.bottom > viewportRect.bottom) {
            await tester.ensureVisible(plate);
            await tester.pump();
          }
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'reveal-account-display-part-2',
            viewport: viewport,
            primaryControls: ['Hide account QR'],
            evidence: const {
              'scope': 'production QR widget; second public fixture frame',
            },
          );
        }
        if (viewport.textScale == 2 && scene.endsWith('consent')) {
          final dock = tester.getRect(find.byType(ReviewApprovalDock));
          final warning = scene == 'phrase-consent'
              ? 'Never share these words or record your screen.'
              : 'Anyone who copies this QR keeps the same viewing access.';
          await tester.scrollUntilVisible(find.text(warning), 200);
          await tester.pumpAndSettle();
          expect(find.text(warning).hitTestable(), findsOneWidget);
          expect(tester.getRect(find.byType(ReviewApprovalDock)), dock);
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'reveal-$scene-guidance',
            viewport: viewport,
            primaryControls: [
              scene == 'phrase-consent'
                  ? 'Slide to view words'
                  : 'Slide to show QR',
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
