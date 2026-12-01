import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/features/signing/review/review_details_components.dart';
import 'package:vizor_vault/features/signing/review/spend_review_details.dart';
import 'package:vizor_vault/features/signing/review/review_presentation.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/features/signing/review/spend_review_body.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/design_capture.dart';

SpendReview readReview(String fixture) {
  final raw =
      jsonDecode(File(fixture).readAsStringSync()) as Map<String, dynamic>;
  return NativeSigningRoundReview.fromNative(
    raw,
    expectedBinding: raw['review_binding'] as String,
  ).members.single.review.review;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);
  tearDown(() => debugDefaultTargetPlatformOverride = null);
  for (final (scenario, fixture) in [
    (
      'ordinary-change',
      '../fixtures/app/signing_round_one_time_mixed_review.json',
    ),
    ('tex', '../fixtures/app/signing_round_owned_transparent_review.json'),
    (
      'plain-transparent',
      '../fixtures/app/output-roles/plain-t-mainnet.native-review.json',
    ),
    ('self', '../fixtures/app/output-roles/self-mainnet.native-review.json'),
    (
      'move',
      '../fixtures/app/output-roles/orchard-to-ironwood-mainnet.native-review.json',
    ),
  ]) {
    for (final viewport in [
      (
        name: '375-light',
        size: const Size(375, 812),
        textScale: 1.0,
        brightness: Brightness.light,
      ),
      (
        name: '375-dark',
        size: const Size(375, 812),
        textScale: 1.0,
        brightness: Brightness.dark,
      ),
      if (scenario == 'ordinary-change' || scenario == 'move')
        (
          name: '320-200-dark',
          size: const Size(320, 568),
          textScale: 2.0,
          brightness: Brightness.dark,
        ),
    ]) {
      testWidgets('product output roles $scenario ${viewport.name}', (
        tester,
      ) async {
        final review = readReview(fixture);
        final move = review.orchardToIronwoodOutput != null;
        final approval = ScreenCopy.slideTo(
          move
              ? ScreenCopy.moveFundsVerb
              : ScreenCopy.sendAmountVerb(
                  formatReviewZecAmount(review.externalPaymentZat),
                ),
        );
        final boundary = GlobalKey();
        var approvals = 0;
        configureCaptureViewport(
          tester,
          viewport,
          safeArea: true,
          devicePixelRatio: 3,
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: Builder(
                builder: (context) => Scaffold(
                  appBar: vaultAppBar(
                    context,
                    title: Text(
                      move ? ScreenCopy.reviewMigration : 'Review send',
                    ),
                  ),
                  body: SingleChildScrollView(
                    padding: const EdgeInsets.all(24),
                    child: SpendReviewBody(
                      review: review,
                      showSigningAccount: false,
                      detailsSemanticsIdentifier:
                          VaultSemanticIds.reviewTransactionDetails,
                    ),
                  ),
                  bottomNavigationBar: ReviewApprovalDock(
                    binding: 'public-presentation-only',
                    label: approval,
                    onCompleted: () => approvals++,
                    onCancel: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> shot(String state) => captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: '$scenario-product-$state',
          viewport: viewport,
          devicePixelRatio: 3,
          primaryControls: [state == 'review' ? approval : 'Close'],
          evidence: {
            'productWidgets': true,
            'proposalImported': false,
            'fixture': fixture,
            'feeZat': review.feeZat,
            'externalDebitZat': review.externalDebitZat,
            'expiryHeight': review.expiryHeight,
            'warning': ScreenCopy.offlineChainLimit,
            'approvalLabel': approval,
            'isMove': move,
            'inputs': [
              for (final i in review.inputs)
                {
                  'pool': i.pool.name,
                  'value': i.valueZat,
                  'source': i.addressSource.name,
                },
            ],
            'outputs': [
              for (final o in [...review.payments, ...review.internalOutputs])
                {
                  'role': o.role.name,
                  'kind': o.addressKind.name,
                  'pool': o.pool.name,
                  'value': o.amountZat,
                  'address': o.address,
                  'memoHex': o.memo?.hex,
                },
            ],
          },
        );
        await shot('review');
        expect(find.byType(SpendReviewDetails), findsOneWidget);
        final rows = find.byKey(const ValueKey('single-send-outputs'));
        final group = find.byWidgetPredicate(
          (w) => w is ReviewSheetSection && w.title == ScreenCopy.outputs,
        );
        await Scrollable.ensureVisible(tester.element(group), alignment: 0.05);
        await tester.pumpAndSettle();
        final projected = tester
            .widget<SpendReviewDetails>(find.byType(SpendReviewDetails))
            .outputs;
        final original = [...review.payments, ...review.internalOutputs];
        expect(
          projected.map((o) => o.amountZat),
          original.map((o) => o.amountZat),
        );
        expect(projected.map((o) => o.address), original.map((o) => o.address));
        expect(
          projected.map((o) => o.memo?.rawHex),
          original.map((o) => o.memo?.hex),
        );
        expect(
          find.descendant(of: rows, matching: find.text('Your account')),
          findsNothing,
        );
        expect(
          find.descendant(
            of: rows,
            matching: find.text(ScreenCopy.oneTimeAddress),
          ),
          findsNothing,
        );
        expect(
          find.descendant(of: rows, matching: find.text(ScreenCopy.change)),
          move ? findsNothing : findsNWidgets(review.internalOutputs.length),
        );
        expect(
          find.descendant(
            of: rows,
            matching: find.text(ScreenCopy.backToAccountVerified('Account 0')),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: rows,
            matching: find.text(ScreenCopy.staysInAccountVerified('Account 0')),
          ),
          findsNothing,
        );
        if (review.internalOutputs.isEmpty) {
          expect(
            find.descendant(
              of: group,
              matching: find.text(ScreenCopy.backToYou),
            ),
            findsNothing,
          );
          expect(
            find.descendant(of: group, matching: find.text(ScreenCopy.change)),
            findsNothing,
          );
        }
        await shot('outputs');
        if (viewport.textScale > 1 && review.internalOutputs.isNotEmpty) {
          final label = find.descendant(
            of: rows,
            matching: find.text(
              move ? ScreenCopy.backToYou : ScreenCopy.change,
            ),
          );
          await Scrollable.ensureVisible(
            tester.element(label.first),
            alignment: 0.25,
          );
          await tester.pumpAndSettle();
          await shot('owned-output');
        }
        // This body is already the flat details content; viewing it never approves.
        await tester.pumpAndSettle();
        expect(approvals, 0);
        expect(
          tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
          approval,
        );
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      });
    }
  }
}
