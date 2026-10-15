import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/recovery_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/product_shell.dart';
import 'package:seal/ui/qr_frame_player.dart';
import 'package:seal/ui/seal_controller.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/request_fakes.dart';

void main() {
  setUpAll(loadCaptureFonts);
  for (final viewport in captureViewports) {
    testWidgets(
      'discarded signed handoff returns Home with warning at ${viewport.name}',
      (tester) async {
        configureCaptureViewport(tester, viewport);
        final signer = SealController(CustodyObservationNative());
        final service = RecordingReviewScanService();
        final app = AppController(
          signer,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
          reviewScanService: service,
          requestCameraService: RequestCamera(),
        );
        addTearDown(() async {
          await app.requests.close();
          app.dispose();
          signer.dispose();
          await service.privacy.close();
        });
        await app.refreshInventory();
        app.openRequestReview();
        await app.requests.start();
        final id = app.requests.operationId!;
        final handle = app.requests.scanHandle!;
        app.requests.acceptCameraResult(
          id,
          handle,
          requestReviewFixture(handle),
        );
        await app.requests.approve();
        final boundary = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(viewport.brightness),
            home: RepaintBoundary(
              key: boundary,
              child: ProductShell(controller: app),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(QrFramePlayer), findsOneWidget);

        await tester.tap(find.byTooltip('Hide signed response'));
        await tester.pumpAndSettle();
        expect(app.stage, AppStage.shell);
        expect(find.byType(QrFramePlayer), findsNothing);
        expect(app.requests.review, isNull);
        expect(app.requests.response, isNull);
        expect(find.text('Signed response hidden'), findsOneWidget);
        expect(service.cancellations, [id]);
        expect(service.acknowledgements, [id]);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'unconfirmed-handoff-home',
          viewport: viewport,
          primaryControls: ['Scan request'],
          evidence: const {
            'fixture': 'public synthetic custody and response',
            'route': 'signed QR -> Hide signed response -> Home',
            'privateResponseRetained': false,
          },
        );
        await tester.scrollUntilVisible(
          find.text('Scan request').hitTestable(),
          120,
        );
        await tester.tap(find.text('Scan request'));
        await tester.pumpAndSettle();
        expect(find.text('Signed response hidden'), findsOneWidget);
        expect(app.requests.hasUnconfirmedResponse, isTrue);
        await tester.tap(find.text('Start scan'));
        await tester.pumpAndSettle();
        expect(app.requests.hasUnconfirmedResponse, isFalse);
        expect(service.starts, hasLength(2));
        await app.requests.close();
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      },
    );
  }
}
