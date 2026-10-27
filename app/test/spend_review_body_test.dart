import 'package:vault/ui/copy/model_copy.dart';

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/spend_review.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/data/review.dart';
import 'package:vault/ui/haze_components.dart';
import 'package:vault/ui/slide_to_approve.dart';
import 'package:vault/ui/spend_review_body.dart';
import 'package:vault/ui/verified_value_flow.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/design_capture.dart';
import 'support/spend_review_fixtures.dart';
import 'support/vault_semantic_finders.dart';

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
          child: SpendReviewBody(
            review: review,
            accountName: accountName,
            detailsSemanticsIdentifier:
                VaultSemanticIds.reviewTransactionDetails,
          ),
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
    'empty-memo',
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
      expect(find.byType(EditableText), findsNothing);
      if (scenario == 'empty-memo') {
        expect(find.text('Empty memo'), findsOneWidget);
      }
      expect(find.text('Total leaving Account\u00a00'), findsOneWidget);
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
              (w) => w is ReviewMemoBytes && w.rawHex == memo.hex,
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

  testWidgets('canonical recipients keep their exact amount address and memo', (
    tester,
  ) async {
    // Preserve public canonical samples on the live renderer. These adapted
    // presentation facts do not claim native PCZT admission.
    final canonical = jsonDecode(
      File(
        '../crates/vault-mobile/test-fixtures/multiple-recipient-native-vault/review.json',
      ).readAsStringSync(),
    ) as Map<String, dynamic>;
    final recipients = (canonical['recipients'] as List)
        .cast<Map<String, dynamic>>();
    final fields = spendReviewFields('many-recipients');
    final outputs = (fields['outputs'] as List).cast<Map<String, dynamic>>();
    for (final (index, recipient) in recipients.indexed) {
      outputs[index]
        ..['address'] = recipient['address']
        ..['amount_zat'] = recipient['amount_zat']
        ..['memo'] = recipient['memo']
        ..['memo_kind'] = recipient['memo_kind'];
    }
    final amount = outputs
        .where((o) => o['role'] == 'external_payment')
        .fold<int>(0, (sum, o) => sum + (o['amount_zat'] as int));
    final owned =
        outputs.singleWhere((o) => o['role'] == 'owned_internal')['amount_zat']
            as int;
    final fee = fields['fee_zat'] as int;
    (fields['inputs'] as List).first['value_zat'] = amount + owned + fee;
    fields['external_payment_zat'] = amount;
    fields['external_debit_zat'] = amount + fee;
    final balance = (fields['pool_balances'] as List).singleWhere(
      (p) => p['pool'] == 'ironwood',
    ) as Map;
    balance['input_zat'] = amount + owned + fee;
    balance['output_zat'] = amount + owned;
    final review = SpendReview.fromVerifiedFacts(fields);
    await tester.pumpWidget(frame(review));
    await tester.pumpAndSettle();
    for (final (index, recipient) in recipients.indexed) {
      final card = find.byKey(ValueKey('verified-value-output-$index'));
      final summary = tester.widget<Semantics>(
        find.byKey(ValueKey('verified-value-output-summary-$index')),
      );
      expect(
        summary.properties.label,
        contains(formatZat(recipient['amount_zat'] as int)),
      );
      expect(
        find.descendant(
          of: card,
          matching: find.byWidgetPredicate(
            (w) => w is HazeChunkedValue && w.value == recipient['address'],
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: card,
          matching: find.text(review.payments[index].memo!.displayText),
        ),
        findsOneWidget,
      );
      expect(review.payments[index].memo!.bytes, recipient['memo']);
    }
    await _openSupport(tester);
    for (final (index, _) in recipients.indexed) {
      final bytes = tester.widget<ReviewMemoBytes>(
        find.byKey(ValueKey('verified-value-output-memo-bytes-$index')),
      );
      expect(bytes.rawHex, review.payments[index].memo!.hex);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('no-change payment keeps exact fee and debit without an address', (
    tester,
  ) async {
    // Current verified facts omit zero-valued outputs. Preserve the no-change
    // presentation on that supported shape rather than inventing a zero output.
    final review = spendReviewFixture('max-no-change');
    await tester.pumpWidget(frame(review));
    await tester.pumpAndSettle();
    expect(review.internalOutputs, isEmpty);
    expect(
      find.byKey(const ValueKey('verified-value-no-change')),
      findsNothing,
    );
    expect(review.externalDebitZat, review.externalPaymentZat + review.feeZat);
    await _openSupport(tester);
    expect(
      find.byWidgetPredicate(
        (w) => w is HazeAmountText && w.amount == review.feeZat,
      ),
      findsWidgets,
    );
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is HazeChunkedValue && w.value == review.payments.single.address,
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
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
  for (final scenario in ['self', 'migration-full-precision']) {
    for (final viewport in captureViewports) {
      testWidgets('captures existing $scenario route at ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          frame(
            spendReviewFixture(scenario),
            boundary: boundary,
            brightness: viewport.brightness,
          ),
        );
        await tester.pumpAndSettle();
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'core-spend-$scenario',
          viewport: viewport,
          primaryControls: ['Slide to sign', 'Cancel request'],
          evidence: const {
            'presentationOnly': true,
            'existingSingleTransactionPath': true,
          },
        );
      });
    }
  }
}

Future<void> _openSupport(WidgetTester tester) async {
  final details = vaultControl(VaultSemanticIds.reviewTransactionDetails);
  await tester.ensureVisible(details);
  await tester.tap(details);
  await tester.pumpAndSettle();
}
