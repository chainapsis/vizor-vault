import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/pool_badge.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/signing/review/tex_payment_route.dart';
import 'package:vizor_vault/features/signing/review/pq_transparent_details_screen.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';

import 'support/design_capture.dart';
import 'support/independent_adapter_fixtures.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/vault_semantic_finders.dart';

class _Camera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

Future<void> _fixtureNetwork(int network) async {
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final epoch = signerNetworkState.epoch + 1;
  messenger.setMockMethodCallHandler(channel, (call) async {
    if (call.method != 'networkState') throw MissingPluginException();
    return {'version': 1, 'network': network, 'epoch': epoch};
  });
  await verifyNativeSignerNetwork();
  messenger.setMockMethodCallHandler(channel, null);
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  testWidgets(
    'Bonsai TEX route excludes the separate own-address payment from the transfer',
    (tester) async {
      final raw = independentReviewCapture(
        'bonsai-tex.json',
        caseId: 'tex_payment',
      );
      final content = raw['content'];
      final ownAddress = 'tutest1${'q0z9x8w7y6' * 9}qp';
      content['outputs'].insert(1, {
        'kind': 'pq_transparent',
        'role': 'own_address_payment',
        'address': ownAddress,
        'amount_zat': 500000,
        'headline': false,
      });
      content['input_zat'] = content['total_leaving_zat'] = 2000000;
      final round = NativeSigningRoundReview.fromNative(
        raw,
        expectedBinding: raw['review_binding'] as String,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: PqTransparentDetailsScreen(
            review: round.pqTransparent!,
            walletName: 'Vault 1',
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Vault funds, 0.015 TAZ'), findsOneWidget);
      expect(find.text('0.02 TAZ'), findsNWidgets(2));
      expect(find.text('Payment to your own address'), findsOneWidget);
      expect(find.text('0.005 TAZ'), findsOneWidget);
      expect(
        tester.widgetList<AddressBlock>(find.byType(AddressBlock)).last.address,
        ownAddress,
      );
    },
  );

  for (final scenario in ['standalone', 'tex_payment']) {
    for (final viewport in [captureViewports[1], captureViewports[2]]) {
      testWidgets('Bonsai $scenario ${viewport.name}', (tester) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        await _fixtureNetwork(2);
        final source = independentReviewCapture(
          'bonsai-tex.json',
          caseId: scenario,
        );
        final service = RecordingSharedSpendService(
          canonicalRound: true,
          roundReviewBuilder: (id) => {
            ...source,
            'operation_id': id,
            'review_binding': sharedSpendFixtureHandle,
          },
        )..installChannel();
        final controller = SharedRequestController(
          service,
          expectedNetwork: SpendNetwork.testnet,
          camera: _Camera(),
          waitForHiddenFrame: () async {},
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await controller.close(terminal: true);
          controller.dispose();
          await service.dispose();
        });
        await controller.start();
        service.emitScanReady(controller.operationId!);
        await tester.pump();
        await tester.pump();
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: SharedRequestScreen(
                controller: controller,
                walletName: 'Vault 1',
                onExit: () async {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final frozen = controller.review;
        expect(frozen, isNotNull);
        final linked = scenario != 'standalone';
        expect(
          find.text('TEX address'),
          linked ? findsOneWidget : findsNothing,
        );
        expect(
          find.text('Combined fee'),
          linked ? findsOneWidget : findsNothing,
        );
        expect(
          find.text('Send from Quantum-Safe funds'),
          linked ? findsOneWidget : findsNothing,
        );
        expect(find.textContaining('of 2'), findsNothing);
        expect(
          find.textContaining('temporary address in this vault'),
          linked ? findsOneWidget : findsNothing,
        );
        if (linked) {
          expect(find.text('0.0144'), findsOneWidget);
          expect(find.text('0.0006 TAZ'), findsOneWidget);
          expect(find.text('Temporary address'), findsNothing);
        }
        expect(find.byType(SlideToApprove), findsOneWidget);
        if (linked) {
          // One approval, worded as any payment from Quantum-Safe funds.
          expect(
            tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
            'Slide to send 0.0144 TAZ',
          );
        }
        Future<void> shot(String state) async {
          if (const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY').isEmpty) {
            return;
          }
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: '$scenario-$state',
            viewport: viewport,
            primaryControls: state.startsWith('details')
                ? ['Back to review']
                : [
                    'Transaction details',
                    tester
                        .widget<SlideToApprove>(find.byType(SlideToApprove))
                        .label,
                  ],
          );
        }

        await shot('review');
        final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
        await tester.ensureVisible(details);
        await tester.pumpAndSettle();
        await tester.tap(details);
        await tester.pumpAndSettle();
        expect(find.text('Back to review'), findsOneWidget);
        expect(
          find.text('Temporary address'),
          linked ? findsOneWidget : findsNothing,
        );
        if (linked) {
          final route = find.byType(TexPaymentRoute);
          expect(route, findsOneWidget);
          expect(find.text('Combined fee'), findsNothing);
          expect(find.text('TEX address'), findsOneWidget);
          expect(find.text('Network fee'), findsOneWidget);
          expect(find.text('0.0006 TAZ'), findsOneWidget);
          expect(find.text('Total leaving'), findsOneWidget);
          expect(find.text('0.015 TAZ'), findsNWidgets(3));
          final signs = tester.widgetList<PoolIcon>(
            find.descendant(of: route, matching: find.byType(PoolIcon)),
          );
          expect(signs.map((icon) => icon.shielded), [false, false]);
          expect(
            tester
                .widgetList<AddressBlock>(find.byType(AddressBlock))
                .map((block) => block.address),
            [
              'tmGAaNKMwAogzVwNiFQNZeTEqAScF87GprC',
              'textest1v9skzctpv9skzctpv9skzctpv9skzctp9ftwh9',
            ],
          );
          expect(find.text('0.0005 TAZ'), findsOneWidget);
          expect(find.text('0.0001 TAZ'), findsOneWidget);
          expect(find.text('0.0145 TAZ'), findsOneWidget);
          expect(find.text('0.0144 TAZ'), findsOneWidget);
        }
        await shot('details');
        if (linked) {
          final position = tester
              .state<ScrollableState>(find.byType(Scrollable).last)
              .position;
          double previous = 0;
          for (final (label, amount) in [
            ('Vault funds', '0.015'),
            ('Transfer fee', '0.0005'),
            ('Temporary address', '0.0145'),
            ('Payment fee', '0.0001'),
            ('Recipient', '0.0144'),
          ]) {
            final target = find.text(label);
            final y = tester.getTopLeft(target).dy + position.pixels;
            expect(y, greaterThan(previous));
            previous = y;
            await tester.ensureVisible(target);
            await tester.pumpAndSettle();
            expect(
              find.bySemanticsLabel('$label, $amount TAZ'),
              findsOneWidget,
            );
          }
        }
        final scroll = tester.state<ScrollableState>(
          find.byType(Scrollable).last,
        );
        scroll.position.jumpTo(scroll.position.maxScrollExtent);
        await tester.pumpAndSettle();
        await shot('details-end');
        expect(tester.takeException(), isNull);
        expect(controller.review, same(frozen));
        expect(service.approvals, isEmpty);
      });
    }
  }
}
