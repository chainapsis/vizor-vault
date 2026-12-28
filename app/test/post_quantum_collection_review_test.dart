import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/note.dart';
import 'package:vizor_vault/core/design/widgets/pool_badge.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/vault_icon.dart';
import 'package:vizor_vault/core/design/widgets/vault_identity.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/signing/review/payment_collection_review.dart';
import 'package:vizor_vault/features/signing/review/payment_details_screen.dart';
import 'package:vizor_vault/features/signing/review/review_details_components.dart';
import 'package:vizor_vault/features/signing/review/review_exposure.dart';
import 'package:vizor_vault/features/signing/review/review_pool_flow.dart';
import 'package:vizor_vault/features/signing/review/review_presentation.dart';
import 'package:vizor_vault/features/signing/review/round_details_screen.dart';

import 'support/independent_adapter_fixtures.dart';
import 'support/product_review_harness.dart';
import 'support/sapling_payment_display_fixtures.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/spend_review_fixtures.dart';
import 'support/vault_semantic_finders.dart';

/// A version 7 payment to another wallet's post-quantum address and to this
/// vault's own post-quantum address, routed as the product routes it. The
/// member comes from a Rust capture with its outputs replaced; display only.
NativeSigningRoundReview _round() {
  final capture = independentReviewCapture('ordinary-send-review.json');
  final envelope =
      (capture['content']['members'] as List).single as Map<String, dynamic>;
  final member = Map<String, dynamic>.from(
    envelope['review'] as Map<String, dynamic>,
  );
  final change = (member['outputs'] as List)
      .cast<Map<String, dynamic>>()
      .firstWhere((output) => output['role'] == 'owned_internal');
  Map<String, dynamic> postQuantum(int index, String role, int amount) => {
    'pool': 'transparent',
    'action_index': index,
    'role': role,
    'address_kind': 'quantum_safe',
    'receiver_kind': 'quantum_safe',
    'address': 'u1SyntheticQuantumSafePresentationAddress$index',
    'receiver_hex': '0${5 + index}' * 32,
    'amount_zat': amount,
    'memo_hex': null,
    'memo_kind': 'none',
  };
  member['pool_balances'] = [
    for (final value in member['pool_balances'] as List)
      if ((value as Map)['pool'] == 'transparent')
        {...value, 'output_zat': 500000, 'net_zat': -500000}
      else
        value,
  ];
  member['outputs'] = [
    postQuantum(0, 'external_payment', 300000),
    postQuantum(1, 'claimed_own_payment', 200000),
    change,
  ];
  return NativeSigningRoundReview.fromNative(
    signingRoundReviewFixture('ab' * 32, member),
    expectedBinding: sharedSpendFixtureHandle,
  );
}

// Display-only v7 batch. Each transparent input pays an owned transparent
// destination, so there are destinations but no external recipients.
Map<String, dynamic> _selfMoveBatch() {
  final source = coinRoundCapture('move_in_external');
  final review = source['content']['members'][0]['review'] as Map;
  final owned =
      coinRoundCapture(
            'move_out',
          )['content']['members'][0]['review']['outputs'][0]
          as Map;
  final amount = review['outputs'][0]['amount_zat'] as int;
  review['outputs'][0] = {...owned, 'amount_zat': amount};
  review['external_debit_zat'] = review['fee_zat'];
  final batch = mixedBatchForDisplay(source, source);
  // Opaque padding on the first member keeps the product on the collection
  // route. Fully proven all-owned batches use a compact summary instead.
  batch['content']['members'][0]['review']['opaque_zero_outputs'] = [
    {'pool': 'orchard', 'count': 1},
  ];
  final presentation = batch['content']['presentation'] as Map;
  presentation.addAll(<String, Object>{
    'action': 'move',
    'headline_zat': 2 * amount,
    'coin_funding': 'transparent',
    'coin_warning': 'move',
  });
  return batch;
}

void main() {
  test('owned v7 destinations without external recipients are moves', () {
    final source = _selfMoveBatch();
    final round = NativeSigningRoundReview.fromNative(
      source,
      expectedBinding: source['review_binding'] as String,
    );
    final spend = round.members.last.review.review;
    expect(spend.isCoinFundedV7, isTrue);
    expect(
      spend.paymentDestinations.single.role,
      SpendOutputRole.ownedExternalPayment,
    );
    expect(reviewExposure([spend]), ScreenCopy.transparentAmountsDetail);
  });

  testWidgets('batch self-move keeps its native warning through details', (
    tester,
  ) async {
    final review = await pumpProductReview(tester, _selfMoveBatch());
    expect(review.round.presentation.coinWarning, CoinWarning.move);
    void expectMoveWarning() {
      expect(find.text(ScreenCopy.transparentAmountsDetail), findsOneWidget);
      expect(find.text(ScreenCopy.postQuantumFundsPaymentNote), findsNothing);
    }

    expectMoveWarning();
    final second = vaultControl(VaultSemanticIds.reviewOutputSummary(1));
    await tester.ensureVisible(second);
    await tester.pumpAndSettle();
    await tester.tap(second);
    await tester.pumpAndSettle();
    expectMoveWarning();
    await openProductReviewDetails(tester);
    final details = tester.widget<PaymentDetailsScreen>(
      find.byType(PaymentDetailsScreen),
    );
    expect(details.round, same(review.round));
    expectMoveWarning();
  });

  for (final (name, funding, title) in [
    ('linked_tex', 'mixed', ScreenCopy.sendFromMixedFunds),
    ('linked_tex', 'transparent', ScreenCopy.sendFromTransparentFunds),
    ('shielding', 'transparent', ScreenCopy.reviewShielding),
  ]) {
    testWidgets('$name follows the projected $funding funding', (tester) async {
      final source = coinRoundCapture(name);
      source['content']['presentation']['coin_funding'] = funding;
      await pumpProductReview(tester, source);
      expect(find.text(title), findsOneWidget);
    });
  }

  for (final name in [
    'send',
    'move_in',
    'move_out',
    'move_in_external',
    'external_ironwood',
    'shielding',
  ]) {
    test('member disclosure agrees with native $name warning', () {
      final source = coinRoundCapture(name);
      final round = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: source['review_binding'] as String,
      );
      final spends = [round.members.single.review.review];
      expect(reviewExposure(spends), reviewExposure(spends, round: round));
    });
  }

  testWidgets(
    'single payment details retain the native coin warning and icon',
    (tester) async {
      await pumpProductReview(tester, coinRoundCapture('move_in_external'));
      await openProductReviewDetails(tester);
      expect(find.text(ScreenCopy.postQuantumFundsPaymentNote), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(ReviewPoolFlow),
          matching: find.byWidgetPredicate(
            (w) => w is VaultIcon && w.glyph == VaultGlyph.poolPostQuantum,
          ),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'batch distinguishes mixed and post-quantum rows and keeps member warnings local',
    (tester) async {
      final source = coinRoundCapture('batch_send');
      // Only the second transaction has two post-quantum recipients.
      final outputs =
          source['content']['members'][1]['review']['outputs'] as List;
      outputs[0] = {
        ...coinRoundCapture(
          'move_in_external',
        )['content']['members'][0]['review']['outputs'][0],
        'amount_zat': outputs[0]['amount_zat'],
      };
      final review = await pumpProductReview(tester, source);
      final collection = find.byType(PaymentCollectionReview);
      expect(
        ModalRoute.of(tester.element(collection))!.popDisposition,
        RoutePopDisposition.doNotPop,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(collection, findsOneWidget);
      expect(
        tester
            .widgetList<PoolBadge>(find.byType(PoolBadge))
            .map((badge) => badge.label),
        [ScreenCopy.mixed, ScreenCopy.postQuantumAddressKind],
      );
      await openProductReviewDetails(tester);
      expect(find.byType(RoundDetailsScreen), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(collection, findsOneWidget);
      final second = vaultControl(VaultSemanticIds.reviewOutputSummary(1));
      await tester.ensureVisible(second);
      await tester.pumpAndSettle();
      await tester.tap(second);
      await tester.pumpAndSettle();
      expect(find.text(ScreenCopy.postQuantumFundsPaymentNote), findsOneWidget);
      await openProductReviewDetails(tester);
      expect(find.byType(PaymentDetailsScreen), findsOneWidget);
      expect(find.text(ScreenCopy.postQuantumFundsPaymentNote), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(PaymentDetailsScreen), findsNothing);
      await tester.tap(find.text('Back to summary'));
      await tester.pumpAndSettle();
      expect(collection, findsOneWidget);
      expect(review.service.approvals, isEmpty);
    },
  );

  testWidgets('a collection names post-quantum outputs by kind and claim', (
    tester,
  ) async {
    final round = _round();
    expect(
      CollectionReviewKind.fromRound(round),
      CollectionReviewKind.payments,
    );
    final opened = <Widget>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: PaymentCollectionReview(
              round: round,
              kind: CollectionReviewKind.payments,
              openPage: (build) => opened.add(build(() {})),
              openDetails: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Never a transparent address, and the claim is named as ours.
    expect(find.text('Recipient 1'), findsOneWidget);
    expect(find.text(ScreenCopy.toOwnAddress), findsOneWidget);
    expect(
      tester
          .widgetList<ReviewInputAddressBadge>(
            find.byType(ReviewInputAddressBadge),
          )
          .map((badge) => badge.kind),
      [ReviewInputAddressKind.postQuantum, ReviewInputAddressKind.postQuantum],
    );
    expect(
      tester
          .widgetList<PoolBadge>(find.byType(PoolBadge))
          .where((badge) => badge.label == ScreenCopy.transparent),
      isEmpty,
    );
    expect(
      find.text(ScreenCopy.postQuantumOwnPaymentCheckedAtSigning),
      findsOneWidget,
    );

    // Each row opens its own page with the same labels.
    await tester.tap(find.text('Recipient 1'));
    await tester.tap(find.text(ScreenCopy.toOwnAddress));
    expect(opened, hasLength(2));
    for (final (index, page) in opened.indexed) {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(body: page),
        ),
      );
      await tester.pumpAndSettle();
      final card = tester.widget<PayeeCard>(find.byType(PayeeCard));
      expect(card.postQuantum, isTrue);
      if (index == 0) {
        expect(card.kind, ScreenCopy.postQuantumAddress);
        expect(find.byType(Note), findsNothing);
      } else {
        expect(card.kind, ScreenCopy.paymentToOwnAddress);
        expect(
          find.text(ScreenCopy.postQuantumOwnPaymentCheckedAtSigning),
          findsOneWidget,
        );
      }
    }
  });

  testWidgets('details label a claimed own post-quantum payment as ours', (
    tester,
  ) async {
    final review = spendReviewFixture('post-quantum');
    final claimed = review.outputs.singleWhere(
      (output) => output.role == SpendOutputRole.claimedOwnPayment,
    );
    final external = review.outputs.singleWhere(
      (output) => output.role == SpendOutputRole.externalPayment,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: VaultIdentityScope(
          name: 'Vault 1',
          shortId: null,
          child: PaymentDetailsScreen(
            review: review,
            account: 'Vault 1',
            onBack: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(ScreenCopy.toOwnAddress), findsOneWidget);
    expect(
      find.text('To ${compactReviewAddress(claimed.address)}'),
      findsNothing,
    );
    expect(
      find.text('To ${compactReviewAddress(external.address)}'),
      findsOneWidget,
    );
  });
}
