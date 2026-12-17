import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/vault_sheet.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/native_spend_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/signing/review/payment_details_screen.dart';
import 'package:vizor_vault/features/signing/review/pq_transparent_details_screen.dart';
import 'package:vizor_vault/features/signing/review/review_pool_flow.dart';
import 'package:vizor_vault/features/signing/review/review_route.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';

import 'support/design_capture.dart';
import 'support/independent_adapter_fixtures.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/signing_round_display_fixtures.dart';
import 'support/spend_review_fixtures.dart';
import 'support/vault_semantic_finders.dart';

class _AllowedCamera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

void main() {
  setUpAll(loadCaptureFonts);

  for (final back in ['header', 'footer', 'system']) {
    testWidgets(
      'PQ details keep the facts and return through $back on a hinge',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(864, 640)
          ..displayFeatures = const [
            ui.DisplayFeature(
              bounds: Rect.fromLTWH(420, 0, 24, 640),
              type: ui.DisplayFeatureType.hinge,
              state: ui.DisplayFeatureState.postureHalfOpened,
            ),
          ];
        addTearDown(tester.view.reset);
        final source = independentReviewCapture(
          'pq-review.json',
          family: 'send',
        );
        source['content']['fee_above_standard'] = true;
        source['content']['change_index_unusual'] = true;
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
          camera: _AllowedCamera(),
          waitForHiddenFrame: () async {},
        );
        addTearDown(() async {
          if (controller.hasOwner) await controller.close(terminal: true);
          controller.dispose();
          await service.dispose();
        });
        await controller.start();
        service.emitScanReady(controller.operationId!);
        await tester.pump();
        await tester.pump();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: SharedRequestScreen(
              controller: controller,
              onExit: () async {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        final frozen = controller.review;
        expect(find.text(ScreenCopy.transactionDetailsContents), findsNothing);
        final link = vaultControl(VaultSemanticIds.reviewTransactionDetails);
        await tester.ensureVisible(link);
        await tester.pumpAndSettle();
        await tester.tap(link);
        await tester.pumpAndSettle();
        expect(find.byType(PqTransparentDetailsScreen), findsOneWidget);
        final header = vaultControl(VaultSemanticIds.actionBack);
        final footer = find.text('Back to review');
        final expiry = find.text('5,000,100');
        expect(
          tester
              .widget<Section>(
                find.ancestor(of: expiry, matching: find.byType(Section)),
              )
              .footer,
          isNull,
        );
        for (final target in [
          header,
          find.text(ScreenCopy.transactionDetails),
          find.text(ScreenCopy.signingWith),
          find.text(ScreenCopy.zcashTestnet),
          find.text('Inputs · ${ScreenCopy.quantumSafeFunds}'),
          find.text('0.015 TAZ'),
          find.text(ScreenCopy.toRecipient),
          find.text('0.005 TAZ'),
          find.text(ScreenCopy.paymentToOwnAddress),
          find.text('0.0095 TAZ'),
          find.text('0.0005 TAZ'),
          find.text('Fee'),
          expiry,
          footer,
        ]) {
          final rect = tester.getRect(target);
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(420));
        }
        await tester.ensureVisible(expiry);
        await tester.pumpAndSettle();
        expect(
          tester
              .state<ScrollableState>(find.byType(Scrollable).first)
              .position
              .pixels,
          greaterThan(0),
        );
        expect(expiry.hitTestable(), findsOneWidget);
        expect(header.hitTestable(), findsOneWidget);
        expect(footer.hitTestable(), findsOneWidget);
        if (back == 'system') {
          await tester.binding.handlePopRoute();
        } else {
          await tester.tap(back == 'header' ? header : footer);
        }
        await tester.pumpAndSettle();
        expect(find.byType(PqTransparentDetailsScreen), findsNothing);
        expect(controller.review, same(frozen));
        expect(find.byType(NetworkFeeWarning), findsOneWidget);
        expect(find.byType(ChangeIndexUnusualWarning), findsOneWidget);
        expect(service.approvals, isEmpty);
      },
    );
  }

  for (final viewport in captureViewports) {
    testWidgets(
      'native warnings stay on review only through Details ${viewport.name}',
      (tester) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final boundary = GlobalKey();
        late RecordingSharedSpendService service;
        service = RecordingSharedSpendService(
          canonicalRound: true,
          roundReviewBuilder: (id) {
            final source = service.defaultRoundReview(id);
            source['content']['change_index_unusual'] = true;
            source['content']['fee_above_standard'] = true;
            source['content']['members'][0]['review']['fee_above_standard'] =
                true;
            source['content']['members'][0]['change_index_unusual'] = true;
            source['content']['members'][0]['review']['change_index_unusual'] =
                false;
            return source;
          },
        )..installChannel();
        final controller = SharedRequestController(
          service,
          waitForHiddenFrame: () async {},
          camera: _AllowedCamera(),
        );
        addTearDown(() async {
          if (controller.hasOwner) await controller.close(terminal: true);
          controller.dispose();
          await service.dispose();
        });
        await controller.start();
        service.emitScanReady(controller.operationId!);
        await tester.pump();
        await tester.pump();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: SharedRequestScreen(
                controller: controller,
                onExit: () => controller.close(terminal: true),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> shot(String state) => captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'warning-payment-$state',
          viewport: viewport,
          primaryControls: const ['Transaction details', 'Back to review'],
        );
        await shot('review-top');
        for (final (kind, copy) in [
          ('fee', ScreenCopy.feeAboveStandardWarning),
          ('change', ScreenCopy.changeIndexUnusualWarning),
        ]) {
          await tester.ensureVisible(find.text(copy));
          await tester.pumpAndSettle();
          expect(find.text(copy).hitTestable(), findsOneWidget);
          await shot('review-$kind');
        }
        final frozen = controller.review;
        await tester.ensureVisible(
          vaultControl(VaultSemanticIds.reviewTransactionDetails),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          vaultControl(VaultSemanticIds.reviewTransactionDetails),
        );
        await tester.pumpAndSettle();
        expect(find.byType(PaymentDetailsScreen), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(PaymentDetailsScreen),
            matching: find.byType(ChangeIndexUnusualWarning),
          ),
          findsNothing,
        );
        expect(find.byType(NetworkFeeWarning), findsNothing);
        for (final (kind, copy) in [
          ('fee', ScreenCopy.feeAboveStandardWarning),
          ('change', ScreenCopy.changeIndexUnusualWarning),
        ]) {
          expect(find.text(copy), findsNothing);
          final fact = find
              .descendant(
                of: find.byType(PaymentDetailsScreen),
                matching: find.text(kind == 'fee' ? 'Fee' : 'Change'),
              )
              .first;
          await tester.ensureVisible(fact);
          await tester.pumpAndSettle();
          expect(fact.hitTestable(), findsOneWidget);
          await shot('details-$kind');
        }
        expect(controller.review, same(frozen));
        expect(service.approvals, isEmpty);
        await tester.tap(find.text('Back to review'));
        await tester.pumpAndSettle();
        expect(controller.review, same(frozen));
        await tester.pumpWidget(const SizedBox.shrink());
        await controller.close(terminal: true);
      },
    );
  }

  testWidgets(
    'mixed flow has one centered accessible tag and native side amounts',
    (tester) async {
      final service = RecordingSharedSpendService(canonicalRound: true);
      addTearDown(service.dispose);
      final raw = shieldingRoundForDisplay(
        service.defaultRoundReview('ab' * 32),
      );
      final round = NativeSigningRoundReview.fromNative(
        raw,
        expectedBinding: raw['review_binding'] as String,
      );
      final review = round.members.single.review.review;
      configureCaptureViewport(tester, (
        name: '375-light',
        size: const Size(375, 812),
        textScale: 1.0,
        brightness: Brightness.light,
      ), safeArea: true);
      final shown = ValueNotifier(true);
      addTearDown(shown.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: shown,
              builder: (context, value, _) => value
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Section(
                        children: [
                          DetailRow(
                            label: 'Moves',
                            mergeSemantics: false,
                            spacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            valueContent: ReviewPoolFlow(reviews: [review]),
                          ),
                        ],
                      ),
                    )
                  : const Text('Review retired'),
            ),
          ),
        ),
      );
      final semantics = tester.ensureSemantics();
      await tester.pumpAndSettle();
      final tag = find.bySemanticsLabel('From pools, Mixed. Show pool amounts');
      expect(tester.getSize(tag).height, greaterThanOrEqualTo(44));
      expect(
        tester
            .getSemantics(tag)
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isTrue,
      );
      expect(
        tester.getCenter(find.text('Moves')).dy,
        closeTo(tester.getCenter(find.text('Mixed')).dy, .5),
      );
      await tester.tap(tag);
      await tester.pumpAndSettle();
      expect(find.byType(VaultSheetContents), findsOneWidget);
      final values = tester
          .widgetList<DetailRow>(
            find.descendant(
              of: find.byType(VaultSheetContents),
              matching: find.byType(DetailRow),
            ),
          )
          .map((row) => row.value)
          .toList();
      expect(values, unorderedEquals(['0.001 TAZ', '0.009 TAZ', '0.0099 TAZ']));
      expect(find.text('Total'), findsNothing);
      shown.value = false;
      await tester.pumpAndSettle();
      expect(find.byType(VaultSheetContents), findsNothing);
      expect(find.text('Review retired'), findsOneWidget);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    },
  );

  testWidgets('single pool sides retain names without a sheet control', (
    tester,
  ) async {
    final review = SpendReview.fromVerifiedFacts(spendReviewFields('single'));
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(body: ReviewPoolFlow(reviews: [review])),
      ),
    );
    expect(find.text('Mixed'), findsNothing);
    expect(find.text('Ironwood'), findsNWidgets(2));
    expect(find.bySemanticsLabel(RegExp('Show pool amounts')), findsNothing);
    semantics.dispose();
  });

  testWidgets('data memo and dependent schedule are plain Details facts', (
    tester,
  ) async {
    final raw = spendReviewFields('dependent');
    final output = (raw['outputs'] as List).first as Map<String, dynamic>;
    output['memo_kind'] = 'arbitrary';
    output['memo'] = [0xff, ...List<int>.filled(511, 0x42)];
    final review = SpendReview.fromVerifiedFacts(raw);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: PaymentDetailsScreen(
          review: review,
          account: 'Public vault',
          isPassphraseWallet: true,
          onBack: () {},
        ),
      ),
    );
    expect(find.text('Hidden vault'), findsNothing);
    expect(find.text(ScreenCopy.signingWith), findsOneWidget);
    expect(find.text(ScreenCopy.detailsForSupport), findsNothing);
    expect(vaultControl(VaultSemanticIds.reviewSupportDetails), findsNothing);
    expect(find.textContaining(ScreenCopy.rawMemoBytes), findsOneWidget);
    expect(find.text(ScreenCopy.scheduledAtBlock), findsOneWidget);
    expect(find.text('10,000,020'), findsOneWidget);
    expect(find.text('10,000,030'), findsOneWidget);
    expect(find.text(ScreenCopy.requestDigest), findsNothing);
    for (final output in review.outputs.where(
      (output) => output.amountZat > 0,
    )) {
      expect(
        tester
            .widgetList<AddressBlock>(find.byType(AddressBlock))
            .map((row) => row.address),
        contains(output.address),
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('opaque outputs stay explicit without a support disclosure', (
    tester,
  ) async {
    final raw = jsonDecode(
      File('../fixtures/app/vault2084_opaque_native_review.json')
          .readAsStringSync(),
    ) as Map<String, dynamic>;
    List<int> bytes(String key) {
      final hex = raw[key] as String;
      return [
        for (var i = 0; i < hex.length; i += 2)
          int.parse(hex.substring(i, i + 2), radix: 16),
      ];
    }

    final review = NativeSpendReview.decodeJson(
      jsonEncode(raw),
      identity: NativeSpendReviewIdentity(
        requestId: bytes('request_id'),
        requestDigest: bytes('request_digest'),
        accountCommitment: bytes('account_commitment'),
        reviewHash: bytes('review_hash'),
        effectHash: bytes('effect_hash'),
        shieldedSighash: bytes('shielded_sighash'),
      ),
    ).review;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: PaymentDetailsScreen(
          review: review,
          account: 'Public vault',
          onBack: () {},
        ),
      ),
    );
    expect(
      find.text(ScreenCopy.zeroValueShieldedOutput),
      findsNWidgets(review.opaqueZeroOutputs.length),
    );
    expect(
      find.text(ScreenCopy.opaqueZeroOutputDetail),
      findsNWidgets(review.opaqueZeroOutputs.length),
    );
    expect(find.text('1 · Orchard'), findsOneWidget);
    expect(find.text(ScreenCopy.detailsForSupport), findsNothing);
  });
}
