import 'dart:convert';
import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/pool_badge.dart';
import 'package:vizor_vault/core/design/widgets/review_currency.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/vault_icon.dart';
import 'package:vizor_vault/core/design/widgets/vault_sheet.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/native_spend_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/signing/review/payment_details_screen.dart';
import 'package:vizor_vault/features/signing/review/review_details_components.dart';
import 'package:vizor_vault/features/signing/review/review_inline_warnings.dart';
import 'package:vizor_vault/features/signing/review/review_pool_flow.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';

import 'support/design_capture.dart';
import 'support/independent_adapter_fixtures.dart';
import 'support/independent_native_review_fixtures.dart';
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

  testWidgets('a pool control is a 48pt target that keeps its row height', (
    tester,
  ) async {
    final service = RecordingSharedSpendService(canonicalRound: true);
    addTearDown(service.dispose);
    final raw = shieldingRoundForDisplay(service.defaultRoundReview('ab' * 32));
    final mixed = NativeSigningRoundReview.fromNative(
      raw,
      expectedBinding: raw['review_binding'] as String,
    ).members.single.review.review;
    expect(ReviewPoolFlow.rowPadding([mixed]), isNotNull);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: DetailRow(
              label: 'Moves',
              mergeSemantics: false,
              verticalPadding: ReviewPoolFlow.rowPadding([mixed]),
              valueContent: ReviewPoolFlow(reviews: [mixed]),
            ),
          ),
        ),
      ),
    );
    final control = find.ancestor(
      of: find.text('Mixed').first,
      matching: find.byType(VaultRowPress),
    );
    expect(tester.getSize(control).height, 48);
    // 44pt of control and 13pt above and below it before the target grew.
    expect(tester.getSize(find.byType(DetailRow)).height, 44 + 2 * 13);
  });

  testWidgets('an ephemeral transparent input uses the transparent pool sign', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: const Scaffold(
          body: ReviewInputAddressBadge(
            kind: ReviewInputAddressKind.transparent,
          ),
        ),
      ),
    );
    expect(
      tester.widget<VaultIcon>(find.byType(VaultIcon)).glyph,
      VaultGlyph.poolTransparent,
    );
  });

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

  group('ReviewPoolFlow post-quantum output labels', () {
    NativeSigningRoundReview decodeCoinRound(Map<String, dynamic> raw) =>
        NativeSigningRoundReview.fromNative(
          raw,
          expectedBinding: raw['review_binding'] as String,
        );

    List<String> pillLabels(WidgetTester tester) => tester
        .widgetList<PoolBadge>(
          find.descendant(
            of: find.byType(ReviewPoolFlow),
            matching: find.byType(PoolBadge),
          ),
        )
        .map((badge) => badge.label!)
        .toList();

    SpendReview shieldedToPostQuantumReview(String sourcePool) {
      final raw = spendReviewFields('post-quantum-external');
      raw['inputs'] = [
        {
          'pool': sourcePool,
          'action_index': 0,
          'value_zat': 1000000,
          'nullifier': List<int>.filled(32, 11),
          'randomized_key': List<int>.filled(32, 21),
          'authorization': 'required',
          'address_source': 'standard',
        },
      ];
      final qsOutput = Map<String, dynamic>.from(
        (raw['outputs'] as List).first as Map<String, dynamic>,
      )..['amount_zat'] = 990000;
      raw['outputs'] = [qsOutput];
      raw['pool_balances'] = [
        for (final pool in ['orchard', 'ironwood', 'transparent'])
          {
            'pool': pool,
            'input_zat': pool == sourcePool ? 1000000 : 0,
            'output_zat': pool == 'transparent' ? 990000 : 0,
            'net_zat': pool == sourcePool
                ? 1000000
                : pool == 'transparent'
                ? -990000
                : 0,
          },
      ];
      raw['action_counts'] = [
        for (final pool in ['orchard', 'ironwood', 'transparent'])
          {
            'pool': pool,
            'actions': pool == sourcePool || pool == 'transparent' ? 1 : 0,
          },
      ];
      raw['required_signatures'] = [
        {'pool': sourcePool, 'action_index': 0},
      ];
      return SpendReview.fromVerifiedFacts(raw);
    }

    testWidgets(
      'Post-quantum to post-quantum shows post-quantum on both pill and Pools sheet',
      (tester) async {
        final rawSingle = coinRoundCapture('send');
        final member =
            (rawSingle['content']['members'] as List).single['review']
                as Map<String, dynamic>;
        member['outputs'] = (member['outputs'] as List)
            .where(
              (output) => (output as Map)['receiver_kind'] == 'quantum_safe',
            )
            .toList();
        final singleRound = decodeCoinRound(rawSingle);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: ReviewPoolFlow(
                reviews: [singleRound.members.single.review.review],
                round: singleRound,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(pillLabels(tester), [
          ScreenCopy.postQuantumAddressKind,
          ScreenCopy.postQuantumAddressKind,
        ]);

        // In a cross-pool batch where member 1 is post-quantum -> post-quantum
        // and member 2 is post-quantum -> Ironwood, opening the Pools sheet
        // displays post-quantum on both From and To for member 1.
        final rawBatch = coinRoundCapture('send_and_shield');
        final batchMember0 =
            (rawBatch['content']['members'] as List).first['review']
                as Map<String, dynamic>;
        batchMember0['outputs'] = (batchMember0['outputs'] as List)
            .where(
              (output) => (output as Map)['receiver_kind'] == 'quantum_safe',
            )
            .toList();
        final batchRound = decodeCoinRound(rawBatch);
        final semantics = tester.ensureSemantics();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: ReviewPoolFlow(
                reviews: [
                  for (final item in batchRound.members) item.review.review,
                ],
                round: batchRound,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(pillLabels(tester), [
          ScreenCopy.postQuantumAddressKind,
          ScreenCopy.mixed,
        ]);
        await tester.tap(
          find.bySemanticsLabel('To pools, Mixed. Show pool amounts'),
        );
        await tester.pumpAndSettle();
        final sheetRows = tester
            .widgetList<DetailRow>(
              find.descendant(
                of: find.byType(VaultSheetContents),
                matching: find.byType(DetailRow),
              ),
            )
            .map((row) => row.label)
            .toList();
        expect(sheetRows, [
          'Transaction 1 of 2 · Transparent · Post-quantum',
          'Transaction 2 of 2 · Transparent · Post-quantum',
          'Transaction 1 of 2 · Transparent · Post-quantum',
          'Transaction 2 of 2 · Ironwood',
        ]);
        semantics.dispose();
      },
    );

    testWidgets(
      'post-quantum to mixed post-quantum and classic Transparent or TEX shows post-quantum to Mixed',
      (tester) async {
        for (final capture in ['send', 'linked_tex']) {
          final round = decodeCoinRound(coinRoundCapture(capture));
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              home: Scaffold(
                body: ReviewPoolFlow(
                  key: ValueKey(capture),
                  reviews: [
                    for (final member in round.members) member.review.review,
                  ],
                  round: round,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(pillLabels(tester), [
            ScreenCopy.postQuantumAddressKind,
            ScreenCopy.mixed,
          ], reason: capture);
        }
      },
    );

    testWidgets(
      'post-quantum to classic Transparent still shows post-quantum to Transparent',
      (tester) async {
        final round = decodeCoinRound(coinRoundCapture('move_out'));
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: ReviewPoolFlow(
                reviews: [round.members.single.review.review],
                round: round,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(pillLabels(tester), [
          ScreenCopy.postQuantumAddressKind,
          ScreenCopy.transparent,
        ]);
      },
    );

    for (final (sourcePool, sourceLabel) in [
      ('ironwood', ScreenCopy.ironwood),
      ('orchard', ScreenCopy.orchard),
    ]) {
      testWidgets(
        'Shielded $sourceLabel to post-quantum shows $sourceLabel to post-quantum',
        (tester) async {
          final review = shieldedToPostQuantumReview(sourcePool);
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              home: Scaffold(body: ReviewPoolFlow(reviews: [review])),
            ),
          );
          await tester.pumpAndSettle();
          expect(pillLabels(tester), [
            sourceLabel,
            ScreenCopy.postQuantumAddressKind,
          ]);
        },
      );
    }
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

  testWidgets(
    'mixed producer details show exact refund and one-time input rows',
    (tester) async {
      final capture = independentNativeReview('mixed.json');
      addTearDown(capture.verifyUnchanged);
      final round = NativeSigningRoundReview.fromNative(
        capture.review,
        expectedBinding: capture.binding,
      );
      final review = round.members.single.review.review;
      expect(review.inputs, hasLength(3));
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: PaymentDetailsScreen(
            review: review,
            account: 'Vault 1',
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      final aggregate = find.widgetWithText(DetailRow, '3 notes · Ironwood');
      expect(aggregate, findsOneWidget);
      expect(
        tester.widget<DetailRow>(aggregate).value,
        review.network.amount(330000),
      );
      final refund = find.widgetWithText(DetailRow, 'Input 1 · Ironwood');
      expect(refund, findsOneWidget);
      expect(
        tester.widget<DetailRow>(refund).value,
        review.network.amount(120000),
      );
      expect(
        find.descendant(of: refund, matching: find.text('Refund address')),
        findsOneWidget,
      );
      final oneTime = find.widgetWithText(DetailRow, 'Input 2 · Ironwood');
      expect(oneTime, findsOneWidget);
      expect(
        tester.widget<DetailRow>(oneTime).value,
        review.network.amount(100000),
      );
      final badge = find.descendant(
        of: oneTime,
        matching: find.byType(ReviewInputAddressBadge),
      );
      expect(badge, findsOneWidget);
      expect(
        tester.widget<ReviewInputAddressBadge>(badge).kind,
        ReviewInputAddressKind.oneTime,
      );
      expect(find.text('Input 3 · Ironwood'), findsNothing);
      expect(find.text('Standard address'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  const inputViewports =
      <({String name, Size size, double textScale, Brightness brightness})>[
        (
          name: '390-light',
          size: Size(390, 844),
          textScale: 1.0,
          brightness: Brightness.light,
        ),
        (
          name: '320-200-light',
          size: Size(320, 740),
          textScale: 2.0,
          brightness: Brightness.light,
        ),
      ];
  for (final viewport in inputViewports) {
    for (final sources in const [
      ['one_time', 'one_time'],
      ['refund', 'refund'],
      ['one_time', 'refund'],
      ['standard', 'one_time'],
    ]) {
      final names = sources.join('/');
      testWidgets(
        'details keep exact input source rows for $names at ${viewport.name}',
        (tester) async {
          configureCaptureViewport(tester, (
            name: viewport.name,
            size: viewport.size,
            textScale: viewport.textScale,
            brightness: viewport.brightness,
          ), safeArea: true);
          final fields = spendReviewFields('multiple-inputs');
          final inputs = (fields['inputs'] as List)
              .cast<Map<String, dynamic>>();
          for (var index = 0; index < sources.length; index++) {
            inputs[index]['address_source'] = sources[index];
          }
          final review = SpendReview.fromVerifiedFacts(fields);
          expect(review.inputs.map((input) => input.valueZat), [
            300000,
            700000,
          ]);
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(viewport.brightness),
              home: PaymentDetailsScreen(
                review: review,
                account: 'Vault 1',
                onBack: () {},
              ),
            ),
          );
          await tester.pumpAndSettle();
          final aggregate = find.widgetWithText(
            DetailRow,
            '2 notes · Ironwood',
          );
          expect(aggregate, findsOneWidget);
          expect(
            tester.widget<DetailRow>(aggregate).value,
            review.network.amount(1000000),
          );
          for (final (index, source) in sources.indexed) {
            final row = find.widgetWithText(
              DetailRow,
              'Input ${index + 1} · Ironwood',
            );
            if (source == 'standard') {
              expect(row, findsNothing);
              continue;
            }
            expect(row, findsOneWidget);
            await Scrollable.ensureVisible(tester.element(row), alignment: .5);
            await tester.pumpAndSettle();
            expect(
              tester.widget<DetailRow>(row).value,
              review.network.amount(index == 0 ? 300000 : 700000),
            );
            if (source == 'refund') {
              expect(
                find.descendant(of: row, matching: find.text('Refund address')),
                findsOneWidget,
              );
              expect(
                find.descendant(
                  of: row,
                  matching: find.byType(ReviewInputAddressBadge),
                ),
                findsNothing,
              );
            } else {
              final badge = find.descendant(
                of: row,
                matching: find.byType(ReviewInputAddressBadge),
              );
              expect(badge, findsOneWidget);
              expect(
                tester.widget<ReviewInputAddressBadge>(badge).kind,
                ReviewInputAddressKind.oneTime,
              );
            }
          }
          expect(find.text('Input 3 · Ironwood'), findsNothing);
          expect(find.text('Standard address'), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final viewport in inputViewports) {
    testWidgets(
      'full pool tags stay on one line and inside bounds at ${viewport.name}',
      (tester) async {
        configureCaptureViewport(tester, (
          name: viewport.name,
          size: viewport.size,
          textScale: viewport.textScale,
          brightness: viewport.brightness,
        ), safeArea: true);
        final review = SpendReview.fromVerifiedFacts(
          spendReviewFields('migration-orchard'),
        );
        expect(
          review.poolBalances
              .where((balance) => balance.inputZat > 0)
              .map((balance) => balance.pool),
          [SpendPool.orchard],
        );
        expect(
          review.poolBalances
              .where((balance) => balance.outputZat > 0)
              .map((balance) => balance.pool),
          [SpendPool.ironwood],
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(viewport.brightness),
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(20),
                child: SizedBox(
                  width: double.infinity,
                  child: ReviewPoolFlow(reviews: [review]),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Orchard'), findsOneWidget);
        expect(find.text('Ironwood'), findsOneWidget);
        expect(find.text('Mixed'), findsNothing);
        for (final pool in ['Orchard', 'Ironwood']) {
          final text = find.text(pool);
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(of: text, matching: find.byType(RichText)),
          );
          final boxes = paragraph.getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: pool.length),
          );
          expect(boxes, hasLength(1), reason: '$pool must stay on one line');
          expect(paragraph.didExceedMaxLines, isFalse);
          final rect = tester.getRect(text);
          expect(rect.left, greaterThanOrEqualTo(20 - .5));
          expect(rect.right, lessThanOrEqualTo(viewport.size.width - 20 + .5));
        }
        expect(
          tester
              .stateList<ScrollableState>(find.byType(Scrollable))
              .where((state) => state.position.axis == Axis.horizontal),
          isEmpty,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
}
