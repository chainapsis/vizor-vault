import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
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
import 'package:vizor_vault/features/signing/review/review_presentation.dart';

import 'support/independent_adapter_fixtures.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/spend_review_fixtures.dart';

/// A version 7 payment to another wallet's Quantum-Safe address and to this
/// vault's own Quantum-Safe address, routed as the product routes it. The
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
  Map<String, dynamic> quantumSafe(int index, String role, int amount) => {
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
    quantumSafe(0, 'external_payment', 300000),
    quantumSafe(1, 'claimed_own_payment', 200000),
    change,
  ];
  return NativeSigningRoundReview.fromNative(
    signingRoundReviewFixture('ab' * 32, member),
    expectedBinding: sharedSpendFixtureHandle,
  );
}

void main() {
  testWidgets('a collection names Quantum-Safe outputs by kind and claim', (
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
      [ReviewInputAddressKind.quantumSafe, ReviewInputAddressKind.quantumSafe],
    );
    expect(
      tester
          .widgetList<PoolBadge>(find.byType(PoolBadge))
          .where((badge) => badge.label == ScreenCopy.transparent),
      isEmpty,
    );
    expect(
      find.text(ScreenCopy.quantumSafeOwnPaymentCheckedAtSigning),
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
      expect(card.quantumSafe, isTrue);
      if (index == 0) {
        expect(card.kind, ScreenCopy.quantumSafeAddress);
        expect(find.byType(Note), findsNothing);
      } else {
        expect(card.kind, ScreenCopy.paymentToOwnAddress);
        expect(
          find.text(ScreenCopy.quantumSafeOwnPaymentCheckedAtSigning),
          findsOneWidget,
        );
      }
    }
  });

  testWidgets('details label a claimed own Quantum-Safe payment as ours', (
    tester,
  ) async {
    final review = spendReviewFixture('quantum-safe');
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
