import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/account_display_name.dart';
import 'package:seal/data/spend_review.dart';
import 'package:seal/ui/action_dock.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/haze_components.dart';
import 'package:seal/ui/slide_to_approve.dart';
import 'package:seal/ui/spend_review_body.dart';

import 'support/design_capture.dart';
import 'support/spend_review_fixtures.dart';

Widget frame(
  SpendReview review, {
  GlobalKey? boundary,
  AccountDisplayName accountName = AccountDisplayName.defaultAccount0,
}) => MaterialApp(
  theme: buildAppTheme(Brightness.light),
  darkTheme: buildAppTheme(Brightness.dark),
  home: Builder(
    builder: (context) => RepaintBoundary(
      key: boundary,
      child: Scaffold(
        appBar: hazeAppBar(context, title: const Text('Review send')),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: SpendReviewBody(review: review, accountName: accountName),
        ),
        bottomNavigationBar: ReviewApprovalDock(
          binding: 'presentation-only',
          onCompleted: () {},
          onCancel: () {},
        ),
      ),
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);

  testWidgets('review keeps diagnostic identities out of product copy', (
    tester,
  ) async {
    final review = spendReviewFixture('ordinary');
    await tester.pumpWidget(frame(review));
    for (final label in [
      'Technical bindings',
      'Transaction version',
      'Consensus branch',
      'Request digest',
      'Review hash',
      'Effect hash',
      'Shielded sighash',
    ]) {
      expect(find.text(label), findsNothing);
    }
    String hex(List<int> bytes) =>
        bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
    final visibleValues = tester
        .widgetList<HazeChunkedValue>(find.byType(HazeChunkedValue))
        .map((widget) => widget.value);
    for (final identity in [
      review.requestDigest,
      review.effectHash,
      review.shieldedSighash,
    ]) {
      expect(visibleValues, isNot(contains(hex(identity))));
    }
  });

  testWidgets('local alias supplements the fixed signing account only', (
    tester,
  ) async {
    final review = spendReviewFixture('self');
    final commitment = List<int>.from(review.accountCommitment);
    await tester.pumpWidget(
      frame(review, accountName: AccountDisplayName.fromLocalInput('Main')),
    );
    expect(find.text('Main (Account 0) · Zcash testnet'), findsOneWidget);
    expect(find.text('Total leaving Account 0'), findsOneWidget);
    expect(find.text('This address belongs to Account 0'), findsOneWidget);
    expect(review.accountCommitment, commitment);
  });

  testWidgets('funding count excludes native preauthorized padding', (
    tester,
  ) async {
    await tester.pumpWidget(frame(spendReviewFixture('ordinary')));
    await tester.ensureVisible(find.text('How this is funded'));
    await tester.tap(find.text('How this is funded'));
    await tester.pumpAndSettle();
    expect(find.text('1 input'), findsOneWidget);
    expect(find.text('2 inputs'), findsNothing);
  });

  testWidgets('transparent output has no message and shows its public pool', (
    tester,
  ) async {
    await tester.pumpWidget(frame(spendReviewFixture('transparent-output')));
    expect(find.text('Transparent address'), findsOneWidget);
    expect(find.text('Output pool · Transparent'), findsOneWidget);
    expect(
      find.text('This output is public on the blockchain.'),
      findsOneWidget,
    );
    expect(find.text('Message'), findsNothing);
  });

  testWidgets('Sapling address kind uses the validated fallback label', (
    tester,
  ) async {
    await tester.pumpWidget(frame(spendReviewFixture('sapling-output')));
    expect(find.text('Shielded address'), findsOneWidget);
    expect(find.text('Output pool · Sapling'), findsOneWidget);
  });

  for (final scenario in ['empty-memo', 'binary-memo']) {
    testWidgets('$scenario preserves full raw memo inspection', (tester) async {
      final review = spendReviewFixture(scenario);
      await tester.pumpWidget(frame(review));
      expect(
        find.text(scenario == 'empty-memo' ? 'None' : 'Binary memo'),
        findsOneWidget,
      );
      final inspect = find.text('Inspect memo bytes').first;
      await tester.ensureVisible(inspect);
      await tester.tap(inspect);
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is HazeChunkedValue &&
              widget.value == review.payments.first.memo!.hex,
        ),
        findsOneWidget,
      );
    });
  }

  testWidgets(
    'self payment retains received amount but only fee leaves account',
    (tester) async {
      final review = spendReviewFixture('self');
      await tester.pumpWidget(frame(review));
      expect(review.externalPaymentZat, 200000);
      expect(review.externalDebitZat, 10000);
      expect(find.text('This address belongs to Account 0'), findsOneWidget);
      expect(find.text('Total leaving Account 0'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Max without positive internal outputs has no invented change address',
    (tester) async {
      await tester.pumpWidget(frame(spendReviewFixture('max-no-change')));
      expect(find.text('No change returned'), findsOneWidget);
      expect(
        find.text('Back to Account 0 · verified by this phone'),
        findsNothing,
      );
      expect(
        find
            .byType(HazeChunkedValue)
            .evaluate()
            .where(
              (element) => (element.widget as HazeChunkedValue).value
                  .startsWith('utest'),
            )
            .length,
        1,
      );
    },
  );

  testWidgets(
    'multiple internal outputs retain distinct amounts and full addresses',
    (tester) async {
      await tester.pumpWidget(frame(spendReviewFixture('multiple-change')));
      expect(find.text('Internal output 1 of 2'), findsOneWidget);
      expect(find.text('Internal output 2 of 2'), findsOneWidget);
      expect(
        find.text('Back to Account 0 · verified by this phone'),
        findsNWidgets(2),
      );
      expect(find.text('Total leaving Account 0'), findsOneWidget);
    },
  );

  testWidgets(
    'all recipient addresses are in open cards without an exposure gate',
    (tester) async {
      final review = spendReviewFixture('many-recipients');
      await tester.pumpWidget(frame(review));
      expect(find.text('Recipient 8 of 8'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('spend-payment-7')));
      await tester.pump();
      for (var index = 0; index < 8; index++) {
        final card = find.byKey(ValueKey('spend-payment-$index'));
        expect(
          find.descendant(of: card, matching: find.byType(HazeChunkedValue)),
          findsOneWidget,
        );
      }
      final dock = find.byType(HazeActionDock);
      expect(
        find.descendant(
          of: dock,
          matching: find.text('Total leaving Account 0'),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'dependent scope is distinct from independent batch and chain completion',
    (tester) async {
      await tester.pumpWidget(frame(spendReviewFixture('dependent')));
      expect(find.text('Dependent transaction'), findsOneWidget);
      expect(find.text('Stage 2 · Part 3'), findsOneWidget);
      expect(
        find.textContaining('Your wallet app coordinates the remaining steps.'),
        findsOneWidget,
      );
      expect(find.textContaining('independent'), findsNothing);
      expect(find.text('No payment leaves this account.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final viewport in captureViewports) {
    for (final scenario in [
      'ordinary',
      'self',
      'max-no-change',
      'multiple-inputs',
      'multiple-change',
      'mixed-pools',
      'pool-movement',
      'dependent',
      'tiny-amount',
      'full-precision',
      'large-amount',
      'transparent-output',
      'sapling-output',
    ]) {
      testWidgets('core spend $scenario ${viewport.name}', (tester) async {
        configureCaptureViewport(tester, viewport);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          frame(spendReviewFixture(scenario), boundary: boundary),
        );
        await tester.pumpAndSettle();
        for (final element
            in find
                .byWidgetPredicate(
                  (widget) => widget is Text && widget.softWrap == false,
                )
                .evaluate()) {
          final paragraph = element.findRenderObject()! as RenderParagraph;
          expect(
            paragraph.getMaxIntrinsicWidth(double.infinity),
            lessThanOrEqualTo(paragraph.size.width + 0.5),
            reason: 'Every atomic amount segment must paint completely at the selected text scale.',
          );
        }
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'core-spend-$scenario',
          viewport: viewport,
          primaryControls: ['Slide to sign', 'Cancel request'],
          evidence: {
            'presentationOnly': true,
            'nativeAdmissionEstablished': false,
            'numericDock': false,
          },
        );
      });
    }
  }
}
