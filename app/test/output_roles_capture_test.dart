import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/native_signing_round_review.dart';
import 'package:vault/data/spend_review.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/haze_components.dart';
import 'package:vault/ui/review_details_components.dart';
import 'package:vault/ui/review_presentation.dart';
import 'package:vault/ui/slide_to_approve.dart';
import 'package:vault/ui/spend_review_body.dart';
import 'package:vault/ui/vault_semantic_ids.dart';
import 'package:vault/ui/verified_value_flow.dart';

import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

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
      'test/fixtures/signing_round_one_time_mixed_review.json',
    ),
    ('tex', 'test/fixtures/signing_round_owned_transparent_review.json'),
    (
      'plain-transparent',
      'test/fixtures/output-roles/plain-t-mainnet.native-review.json',
    ),
    ('self', 'test/fixtures/output-roles/self-mainnet.native-review.json'),
    (
      'move',
      'test/fixtures/output-roles/orchard-to-ironwood-mainnet.native-review.json',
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
                  appBar: hazeAppBar(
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
        final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
        await Scrollable.ensureVisible(tester.element(details));
        await tester.tap(details);
        await tester.pumpAndSettle();
        final rows = find.byType(VerifiedOutputDetails);
        final group = find.byWidgetPredicate(
          (w) => w is ReviewDetailsSection && w.title == ScreenCopy.outputs,
        );
        await Scrollable.ensureVisible(tester.element(group), alignment: 0.05);
        await tester.pumpAndSettle();
        final projected = tester.widget<VerifiedOutputDetails>(rows).outputs;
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
        await tester.tap(vaultControl(VaultSemanticIds.actionClose));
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
