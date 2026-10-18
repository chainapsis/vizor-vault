import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/account_display_name.dart';
import 'package:seal/data/spend_review.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/haze_components.dart';
import 'package:seal/ui/review_presentation.dart';
import 'package:seal/ui/slide_to_approve.dart';
import 'package:seal/ui/spend_review_body.dart';
import 'package:seal/ui/verified_value_flow.dart';

import 'support/design_capture.dart';
import 'support/spend_review_fixtures.dart';

Widget frame(
  SpendReview review, {
  GlobalKey? boundary,
  Brightness brightness = Brightness.light,
  AccountDisplayName accountName = AccountDisplayName.defaultAccount0,
}) => MaterialApp(
  theme: buildAppTheme(brightness),
  home: Builder(
    builder: (context) => RepaintBoundary(
      key: boundary,
      child: Scaffold(
        appBar: hazeAppBar(
          context,
          title: Text(
            review.orchardToIronwoodOutput == null
                ? 'Review send'
                : 'Review migration',
          ),
        ),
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

  testWidgets('ordinary review shows the verified value flow once', (
    tester,
  ) async {
    final review = spendReviewFixture('ordinary');
    final selectedInput =
        review.inputs
            .where(
              (input) =>
                  input.authorization == SpendInputAuthorization.required,
            )
            .fold<int>(0, (sum, input) => sum + input.valueZat) +
        review.transparentInputs.fold<int>(
          0,
          (sum, input) => sum + input.valueZat,
        );
    await tester.pumpWidget(frame(review));

    expect(find.byType(VerifiedValueFlow), findsOneWidget);
    expect(find.text('From Account 0'), findsOneWidget);
    expect(find.text('Selected input'), findsOneWidget);
    expect(
      tester
          .getSemantics(find.byKey(const ValueKey('verified-value-source')))
          .label,
      contains('selected input ${formatReviewZecAmount(selectedInput)} ZEC'),
    );
    expect(find.text('Recipient output · Ironwood'), findsOneWidget);
    expect(find.text('Network fee'), findsOneWidget);
    expect(find.text('Change output · Ironwood'), findsOneWidget);
    for (final output in [...review.payments, ...review.internalOutputs]) {
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is HazeChunkedValue && widget.value == output.address,
        ),
        findsOneWidget,
      );
    }
    expect(find.textContaining('Total leaving'), findsNothing);
    expect(find.text('Signing with'), findsOneWidget);
  });

  testWidgets('owned external output remains a recipient', (tester) async {
    final review = spendReviewFixture('self');
    await tester.pumpWidget(
      frame(review, accountName: AccountDisplayName.fromLocalInput('Main')),
    );

    expect(find.text('To recipient'), findsOneWidget);
    expect(
      find.text('This address belongs to Main (Account 0)'),
      findsOneWidget,
    );
    expect(
      find.text('Back to Main (Account 0) · verified by this phone'),
      findsOneWidget,
    );
    expect(find.textContaining('Total leaving'), findsNothing);
  });

  testWidgets(
    'migration destination stays retained and fee is the only debit',
    (tester) async {
      final review = spendReviewFixture('migration-full-precision');
      expect(review.externalDebitZat, review.feeZat);
      await tester.pumpWidget(frame(review));

      expect(find.text('Migration output'), findsOneWidget);
      expect(find.text('Recipient output · Ironwood'), findsNothing);
      expect(find.text('Change output · Ironwood'), findsOneWidget);
      expect(find.text('Network fee'), findsOneWidget);
      expect(find.textContaining('Total leaving'), findsNothing);
      expect(find.textContaining('Migration complete in'), findsNothing);
    },
  );

  testWidgets('no internal output is explicit without an invented address', (
    tester,
  ) async {
    final review = spendReviewFixture('max-no-change');
    await tester.pumpWidget(frame(review));

    expect(find.text('No change returned'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('verified-value-no-change')),
      findsOneWidget,
    );
    expect(
      find.byType(HazeChunkedValue),
      findsOneWidget,
      reason: 'Only the verified recipient address is available.',
    );
  });

  testWidgets('all recipients and retained outputs stay open', (tester) async {
    final recipients = spendReviewFixture('many-recipients');
    await tester.pumpWidget(frame(recipients));
    for (final (index, output) in recipients.payments.indexed) {
      expect(
        find.descendant(
          of: find.byKey(ValueKey('verified-value-output-$index')),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is HazeChunkedValue && widget.value == output.address,
          ),
        ),
        findsOneWidget,
      );
    }
    expect(find.text('Recipient 8 of 8'), findsOneWidget);

    final changes = spendReviewFixture('multiple-change');
    await tester.pumpWidget(frame(changes));
    expect(find.text('Change retained 1 of 2'), findsOneWidget);
    expect(find.text('Change retained 2 of 2'), findsOneWidget);
    for (final (index, output) in changes.internalOutputs.indexed) {
      expect(
        find.descendant(
          of: find.byKey(
            ValueKey(
              'verified-value-output-${changes.payments.length + index}',
            ),
          ),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is HazeChunkedValue && widget.value == output.address,
          ),
        ),
        findsOneWidget,
      );
    }
  });

  testWidgets('memo text and exact bytes remain reachable', (tester) async {
    final review = spendReviewFixture('binary-memo');
    await tester.pumpWidget(frame(review));
    expect(find.text('Binary memo'), findsOneWidget);
    final inspect = find.descendant(
      of: find.byKey(const ValueKey('verified-value-output-0')),
      matching: find.text('Inspect memo bytes'),
    );
    await tester.ensureVisible(inspect);
    await tester.tap(inspect);
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is HazeChunkedValue &&
            widget.value == review.payments.single.memo!.hex,
      ),
      findsOneWidget,
    );
  });

  testWidgets('cross-pool notice and signed net details remain available', (
    tester,
  ) async {
    await tester.pumpWidget(frame(spendReviewFixture('mixed-pools')));
    expect(find.text('Cross-pool amounts are public.'), findsOneWidget);
    await _openSupport(tester);
    final funding = find.text('How this is funded');
    await tester.ensureVisible(funding);
    await tester.tap(funding);
    await tester.pumpAndSettle();
    expect(find.text('Orchard net out'), findsOneWidget);
    expect(find.text('Ironwood net in'), findsOneWidget);
    expect(
      find.text(
        'Pool net is inputs minus outputs. The sum of pool nets equals the verified network fee.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('exact hashes stay inside Details for support', (tester) async {
    final review = spendReviewFixture('ordinary');
    await tester.pumpWidget(frame(review));
    expect(find.text('Request digest'), findsNothing);
    expect(find.text('Effect hash'), findsNothing);
    await _openSupport(tester);
    expect(find.text('Request digest'), findsOneWidget);
    expect(find.text('Effect hash'), findsOneWidget);
    expect(find.text('Shielded signature hash'), findsOneWidget);
    for (final value in [
      review.requestDigest,
      review.effectHash,
      review.shieldedSighash,
    ]) {
      final hex = value
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join();
      expect(
        find.byWidgetPredicate(
          (widget) => widget is HazeChunkedValue && widget.value == hex,
        ),
        findsOneWidget,
      );
    }
  });

  testWidgets('dependent scope remains distinct from chain completion', (
    tester,
  ) async {
    await tester.pumpWidget(frame(spendReviewFixture('dependent')));
    expect(find.text('Dependent transaction'), findsOneWidget);
    expect(find.text('Stage 2 · Part 3'), findsOneWidget);
    expect(
      find.textContaining('Your wallet app coordinates the remaining steps.'),
      findsOneWidget,
    );
    await _openSupport(tester);
    expect(find.text('Scheduled at block'), findsOneWidget);
    expect(find.text('Target block'), findsOneWidget);
  });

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
  ]) {
    for (final viewport in captureViewports) {
      testWidgets('reflows $scenario at ${viewport.name}', (tester) async {
        configureCaptureViewport(tester, viewport);
        final review = spendReviewFixture(scenario);
        await tester.pumpWidget(frame(review, brightness: viewport.brightness));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.textContaining('Total leaving'), findsNothing);
        for (final (index, output) in review.payments.indexed) {
          expect(
            find.descendant(
              of: find.byKey(ValueKey('verified-value-output-$index')),
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is HazeChunkedValue &&
                    widget.value == output.address,
              ),
            ),
            findsOneWidget,
          );
        }
      });
    }
  }

  for (final viewport in captureViewports) {
    testWidgets('captures ordinary verified flow at ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport);
      final boundary = GlobalKey();
      await tester.pumpWidget(
        frame(
          spendReviewFixture('ordinary'),
          boundary: boundary,
          brightness: viewport.brightness,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Total leaving'), findsNothing);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'core-spend-verified-flow',
        viewport: viewport,
        primaryControls: ['Slide to sign', 'Cancel request'],
        evidence: const {
          'presentationOnly': true,
          'allAddressesOpen': true,
          'bodyTotalDebit': false,
        },
      );
    });
  }
}

Future<void> _openSupport(WidgetTester tester) async {
  final details = find.text('Details for support');
  await tester.ensureVisible(details);
  await tester.tap(details);
  await tester.pumpAndSettle();
}
