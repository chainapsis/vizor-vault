import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/note.dart';
import 'package:vizor_vault/core/design/widgets/pool_badge.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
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
    postQuantum(0, 'claimed_own_payment', 200000),
    postQuantum(1, 'external_payment', 300000),
    change,
  ];
  return NativeSigningRoundReview.fromNative(
    signingRoundReviewFixture('ab' * 32, member),
    expectedBinding: sharedSpendFixtureHandle,
  );
}

void main() {
  test('claimed own payments are public without adding a recipient', () {
    final round = _round();
    final spends = [round.members.single.review.review];
    const warning =
        'Transparent addresses and amounts for this vault and 1 recipient, along with amounts moving between pools, are public.';
    expect(reviewExposure(spends), warning);
    expect(reviewExposure(spends, round: round), warning);
  });

  test('a mixed batch counts only the external public and private recipients', () {
    final source = coinRoundCapture('mixed_recipients');
    final round = NativeSigningRoundReview.fromNative(
      source,
      expectedBinding: source['review_binding'] as String,
    );
    final spends = round.members.map((member) => member.review.review);
    const warning =
        'Transparent addresses and amounts for this vault and 1 of 2 recipients, along with amounts moving between pools, are public.';
    expect(reviewExposure(spends, round: round), warning);
    expect(reviewExposure(spends), warning);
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
      // The post-quantum transparent side carries the transparent sign.
      expect(
        tester
            .widgetList<PoolBadge>(
              find.descendant(
                of: find.byType(ReviewPoolFlow),
                matching: find.byType(PoolBadge),
              ),
            )
            .where((badge) => badge.label == 'Transparent · Post-quantum')
            .map((badge) => badge.shielded),
        [false],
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

    // Never the standard transparent label, and the claim is named as ours.
    expect(find.text('to 1 recipient and your own address'), findsOneWidget);
    expect(find.text('to 2 recipients'), findsNothing);
    expect(find.text('Recipient 1'), findsOneWidget);
    expect(find.text(ScreenCopy.toOwnAddress), findsOneWidget);
    final badges = tester.widgetList<PoolBadge>(find.byType(PoolBadge));
    expect(badges.map((badge) => (badge.label, badge.shielded)), [
      ('Transparent · Post-quantum', false),
      ('Transparent · Post-quantum', false),
    ]);
    expect(find.byType(ReviewInputAddressBadge), findsNothing);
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
      // Public on chain, with the sign every transparent address carries.
      expect(card.transparent, isTrue);
      if (index == 0) {
        expect(find.text('Payment 2 of 2'), findsOneWidget);
        expect(card.kind, 'Transparent · Post-quantum');
        expect(find.byType(Note), findsNothing);
      } else {
        expect(find.text('Payment 1 of 2'), findsOneWidget);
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
