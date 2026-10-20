import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/account_display_name.dart';
import 'package:seal/data/spend_review.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/haze_components.dart';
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

  for (final scenario in [
    'ordinary',
    'self',
    'migration-full-precision',
    'max-no-change',
    'multiple-change',
    'many-recipients',
    'binary-memo',
    'mixed-pools',
    'dependent',
  ]) {
    testWidgets('verified $scenario keeps exact facts and support reachable', (
      tester,
    ) async {
      final review = spendReviewFixture(scenario);
      await tester.pumpWidget(frame(review));
      await tester.pumpAndSettle();
      expect(find.byType(VerifiedValueFlow), findsOneWidget);
      expect(find.text('Total leaving Account 0'), findsOneWidget);
      expect(find.text('Network fee'), findsOneWidget);
      for (final payment in review.payments) {
        expect(
          find.byWidgetPredicate(
            (w) => w is HazeChunkedValue && w.value == payment.address,
          ),
          findsWidgets,
        );
      }
      expect(find.text('Request digest'), findsNothing);
      await _openSupport(tester);
      expect(find.text('Request digest'), findsOneWidget);
      expect(find.text('Effect hash'), findsOneWidget);
      expect(find.text('Shielded signature hash'), findsOneWidget);
      for (final output in review.internalOutputs) {
        expect(
          find.byWidgetPredicate(
            (w) => w is HazeChunkedValue && w.value == output.address,
          ),
          findsWidgets,
        );
      }
      for (final output in review.outputs) {
        if (output.memo case final memo?) {
          expect(
            find.byWidgetPredicate(
              (w) => w is HazeChunkedValue && w.value == memo.hex,
            ),
            findsWidgets,
          );
        }
      }
      if (review.scope is DependentSpendScope) {
        expect(find.text('Scheduled at block'), findsOneWidget);
        expect(find.text('Target block'), findsOneWidget);
        final scope = review.scope as DependentSpendScope;
        for (final parent in scope.parentEffectHashes) {
          final hex = parent
              .map((b) => b.toRadixString(16).padLeft(2, '0'))
              .join();
          expect(
            find.byWidgetPredicate(
              (w) => w is HazeChunkedValue && w.value == hex,
            ),
            findsOneWidget,
          );
        }
      }
      expect(tester.takeException(), isNull);
    });
  }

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
        configureCaptureViewport(tester, viewport, safeArea: true);
        final review = spendReviewFixture(scenario);
        await tester.pumpWidget(frame(review, brightness: viewport.brightness));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.textContaining('Total leaving'), findsOneWidget);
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
      configureCaptureViewport(tester, viewport, safeArea: true);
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
      expect(find.textContaining('Total leaving'), findsOneWidget);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'core-spend-verified-flow',
        viewport: viewport,
        primaryControls: ['Slide to sign', 'Cancel request'],
        evidence: const {
          'presentationOnly': true,
          'recipientAddressesOpen': true,
          'bodyTotalDebit': true,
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
