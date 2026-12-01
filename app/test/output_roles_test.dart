import 'package:vizor_vault/features/signing/review/spend_review_details.dart';

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/features/signing/review/review_details_components.dart';
import 'package:vizor_vault/features/signing/review/spend_review_body.dart';
import 'package:vizor_vault/features/signing/review/verified_value_flow.dart';

import 'support/spend_review_fixtures.dart';

void main() {
  Future<void> details(WidgetTester tester, SpendReview review) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: SpendReviewBody(review: review, showSigningAccount: false),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SpendReviewDetails), findsOneWidget);
  }

  Finder outputs() => find.byKey(const ValueKey('single-send-outputs'));
  Finder outputText(String label) =>
      find.descendant(of: outputs(), matching: find.text(label));

  for (final (fixture, expectedKind) in [
    ('signing_round_one_time_mixed_review', ReviewInputAddressKind.shielded),
    ('signing_round_owned_transparent_review', ReviewInputAddressKind.tex),
    (
      'output-roles/plain-t-mainnet.native-review',
      ReviewInputAddressKind.transparent,
    ),
    (
      'output-roles/self-mainnet.native-review',
      ReviewInputAddressKind.shielded,
    ),
    ('output-roles/orchard-to-ironwood-mainnet.native-review', null),
  ]) {
    testWidgets(
      'native $fixture preserves facts and exposes only recipient type',
      (tester) async {
        final raw = jsonDecode(
          File('../fixtures/app/$fixture.json').readAsStringSync(),
        ) as Map<String, dynamic>;
        final review = NativeSigningRoundReview.fromNative(
          raw,
          expectedBinding: raw['review_binding'] as String,
        ).members.single.review.review;
        await details(tester, review);
        final projected = tester
            .widget<SpendReviewDetails>(find.byType(SpendReviewDetails))
            .outputs;
        final original = [...review.payments, ...review.internalOutputs];
        expect(projected.length, original.length);
        for (var i = 0; i < original.length; i++) {
          expect(projected[i].role, original[i].role);
          expect(projected[i].addressKind, original[i].addressKind);
          expect(projected[i].amountZat, original[i].amountZat);
          expect(projected[i].address, original[i].address);
          expect(projected[i].memo?.rawHex, original[i].memo?.hex);
        }
        final badges = tester.widgetList<ReviewInputAddressBadge>(
          find.descendant(
            of: outputs(),
            matching: find.byType(ReviewInputAddressBadge),
          ),
        );
        final move = review.orchardToIronwoodOutput != null;
        expect(
          badges.map((b) => b.kind),
          expectedKind == null ? isEmpty : [expectedKind],
        );
        expect(outputText(ScreenCopy.oneTimeAddress), findsNothing);
        expect(outputText('Your account'), findsNothing);
        expect(
          outputText('Recipient 1'),
          review.payments.isEmpty ? findsNothing : findsOneWidget,
        );
        expect(
          outputText(ScreenCopy.change),
          move ? findsNothing : findsNWidgets(review.internalOutputs.length),
        );
        expect(
          outputText(ScreenCopy.backToYou),
          move ? findsOneWidget : findsNothing,
        );
        expect(
          outputText(ScreenCopy.backToAccountVerified('Account 0')),
          findsNothing,
        );
        if (review.payments.any(
          (o) => o.role == SpendOutputRole.ownedExternalPayment,
        )) {
          expect(
            outputText(ScreenCopy.addressBelongsTo('Account 0')),
            findsOneWidget,
          );
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  // Existing public presentation fixtures exercise role rendering, not native
  // ownership validation. Captures use separately sourced native review DTOs.
  for (final scenario in [
    'ordinary',
    'multiple-change',
    'self',
    'migration-full-precision',
  ]) {
    testWidgets(
      'output roles keep $scenario rows, values and ownership distinctions',
      (tester) async {
        final review = spendReviewFixture(scenario);
        await details(tester, review);
        final projected = tester
            .widget<SpendReviewDetails>(find.byType(SpendReviewDetails))
            .outputs;
        expect(
          projected.map((o) => o.amountZat),
          [
            ...review.payments,
            ...review.internalOutputs,
          ].map((o) => o.amountZat),
        );
        expect(projected.length, review.outputs.length);
        if (scenario == 'migration-full-precision') {
          expect(review.orchardToIronwoodOutput, isNotNull);
          expect(projected.single.isMoveTarget, isTrue);
          expect(outputText(ScreenCopy.backToYou), findsOneWidget);
          expect(outputText(ScreenCopy.change), findsNothing);
          expect(
            outputText(ScreenCopy.staysInAccountVerified('Account 0')),
            findsNothing,
          );
          final semantics = tester.ensureSemantics();
          expect(
            find.descendant(
              of: outputs(),
              matching: find.bySemanticsLabel('Change pool, Ironwood'),
            ),
            findsNothing,
          );
          semantics.dispose();
        } else {
          expect(projected.every((o) => !o.isMoveTarget), isTrue);
          expect(
            outputText(ScreenCopy.change),
            findsNWidgets(review.internalOutputs.length),
          );
          expect(outputText(ScreenCopy.backToYou), findsNothing);
        }
        if (scenario == 'self') {
          expect(
            review.payments.single.role,
            SpendOutputRole.ownedExternalPayment,
          );
          expect(
            outputText(ScreenCopy.addressBelongsTo('Account 0')),
            findsOneWidget,
          );
          expect(
            outputText('Recipient 1'),
            review.payments.isEmpty ? findsNothing : findsOneWidget,
          );
        }
        expect(
          outputText(ScreenCopy.backToAccountVerified('Account 0')),
          findsNothing,
        );
        expect(outputText('Your account'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('ordinary with no internal output has no invented change row', (
    tester,
  ) async {
    final review = spendReviewFixture('max-no-change');
    expect(review.internalOutputs, isEmpty);
    await details(tester, review);
    final group = find.byWidgetPredicate(
      (w) => w is ReviewSheetSection && w.title == ScreenCopy.outputs,
    );
    expect(
      find.descendant(of: group, matching: find.text(ScreenCopy.backToYou)),
      findsNothing,
    );
    expect(
      find.descendant(of: group, matching: find.text(ScreenCopy.change)),
      findsNothing,
    );
    expect(
      tester
          .widget<SpendReviewDetails>(find.byType(SpendReviewDetails))
          .outputs
          .single
          .amountZat,
      review.payments.single.amountZat,
    );
    expect(find.text(ScreenCopy.networkFee), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an explicitly supplied zero-value change output is retained', (
    tester,
  ) async {
    // Presentation-only zero output; not a claim of native PCZT admission.
    const zero = VerifiedValueOutput(
      ownership: VerifiedOutputOwnership.retained,
      role: SpendOutputRole.ownedInternal,
      addressKind: SpendAddressKind.unified,
      amountZat: 0,
      poolLabel: 'Ironwood',
      address: 'public-presentation-only-owned-address',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: VerifiedOutputDetails(outputs: [zero])),
      ),
    );
    expect(find.text(ScreenCopy.change), findsOneWidget);
    expect(
      tester.widget<VaultAmountText>(find.byType(VaultAmountText)).amount,
      0,
    );
    expect(
      find.byWidgetPredicate(
        (w) => w is VaultChunkedValue && w.value == zero.address,
      ),
      findsOneWidget,
    );
    expect(
      tester
          .widget<VerifiedOutputDetails>(find.byType(VerifiedOutputDetails))
          .outputs,
      [zero],
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'aggregate-only output never acquires a type badge or change role',
    (tester) async {
      const output = VerifiedValueOutput(
        ownership: VerifiedOutputOwnership.retained,
        amountZat: 90000,
        poolLabel: 'Ironwood',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: VerifiedOutputDetails(outputs: [output])),
        ),
      );
      expect(find.text(ScreenCopy.backToYou), findsOneWidget);
      expect(find.text(ScreenCopy.change), findsNothing);
      expect(find.byType(ReviewInputAddressBadge), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
