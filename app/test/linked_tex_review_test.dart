import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/account_display_name.dart';
import 'package:seal/data/linked_tex_review.dart';
import 'package:seal/data/spend_review.dart';
import 'package:seal/ui/linked_tex_review_body.dart';

import 'support/linked_tex_fixtures.dart';

void main() {
  test('freezes one balanced funding and payment review', () {
    final source = linkedTexReviewFields();
    final review = LinkedTexReview.fromNative(source);

    expect(review.network, SpendNetwork.testnet);
    expect(review.fundingInputZat, 100000);
    expect(review.shieldedChangeZat, 0);
    expect(review.ephemeralValueZat, 85000);
    expect(review.recipientValueZat, 75000);
    expect(review.fundingFeeZat, 15000);
    expect(review.paymentFeeZat, 10000);
    expect(review.totalFeeZat, 25000);
    expect(review.totalDebitZat, 100000);
    expect(review.accountCommitment, hasLength(32));

    source['payment_fee_zat'] = 1;
    expect(review.paymentFeeZat, 10000);
    expect(() => review.accountCommitment[0] = 0, throwsUnsupportedError);
    expect(() => review.recipientP2pkhHash[0] = 0, throwsUnsupportedError);
  });

  test('rejects malformed, foreign-network and unbalanced reviews', () {
    for (final mutate in <void Function(Map<String, dynamic>)>[
      (value) => value['network'] = 'mainnet',
      (value) => value['extra'] = false,
      (value) => value.remove('recipient_tex_address'),
      (value) => value['recipient_tex_address'] = 'tex1invalid',
      (value) => value['account_commitment'] = List<int>.filled(31, 0),
      (value) => value['recipient_p2pkh_hash'] = List<int>.filled(20, 256),
      (value) => value['expiry_height'] = 1.0,
      (value) => value['ephemeral_output_index'] = 1,
      (value) => value['funding_input_zat'] = 100001,
      (value) => value['ephemeral_value_zat'] = 85001,
      (value) => value['recipient_value_zat'] = 75001,
      (value) => value['payment_fee_zat'] = -1,
      (value) => value['total_debit_zat'] = 99999,
    ]) {
      final source = linkedTexReviewFields();
      mutate(source);
      expect(() => LinkedTexReview.fromNative(source), throwsFormatException);
    }
  });

  test('accepts nonzero verified change while preserving both balances', () {
    final source = linkedTexReviewFields()
      ..addAll({
        'funding_input_zat': 120000,
        'shielded_change_zat': 10000,
        'ephemeral_value_zat': 90000,
        'funding_fee_zat': 20000,
        'recipient_value_zat': 75000,
        'payment_fee_zat': 15000,
        'total_debit_zat': 110000,
      });
    final review = LinkedTexReview.fromNative(source);

    expect(review.shieldedChangeZat, 10000);
    expect(review.totalFeeZat, 35000);
    expect(review.totalDebitZat, 110000);
  });

  testWidgets('keeps the send summary above inspectable support details', (
    tester,
  ) async {
    final source = linkedTexReviewFields()
      ..addAll({
        'funding_input_zat': 120000,
        'shielded_change_zat': 10000,
        'ephemeral_value_zat': 90000,
        'funding_fee_zat': 20000,
        'recipient_value_zat': 75000,
        'payment_fee_zat': 15000,
        'total_debit_zat': 110000,
      });
    final accountName = AccountDisplayName.fromLocalInput('Main vault');
    final review = LinkedTexReview.fromNative(source);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: LinkedTexReviewBody(
              review: review,
              accountName: accountName,
            ),
          ),
        ),
      ),
    );

    expect(
      find.text('Back to Main vault (Account 0) · verified by this phone'),
      findsOneWidget,
    );
    expect(find.text('Total leaving Main vault (Account 0)'), findsOneWidget);
    expect(find.text('Tx fee'), findsOneWidget);
    expect(find.text('Funding fee'), findsNothing);
    expect(find.text('Payment fee'), findsNothing);
    expect(find.text('Details for support'), findsOneWidget);
    final fullAddress = find.byWidgetPredicate(
      (widget) =>
          widget is Semantics &&
          widget.properties.label == review.recipientTexAddress,
    );
    expect(fullAddress, findsOneWidget);
    await tester.tap(find.text('Full address'));
    await tester.pumpAndSettle();
    expect(fullAddress, findsNothing);
    await tester.tap(find.text('Full address'));
    await tester.pumpAndSettle();
    expect(fullAddress, findsOneWidget);
    final fee = find.byWidgetPredicate(
      (widget) =>
          widget is Semantics && widget.properties.label == '0.00035 ZEC',
    );
    expect(fee, findsOneWidget);

    await tester.ensureVisible(find.text('Details for support'));
    await tester.tap(find.text('Details for support'));
    await tester.pumpAndSettle();
    expect(find.text('Two linked transactions'), findsOneWidget);
    expect(find.text('Funding fee'), findsOneWidget);
    expect(find.text('Payment fee'), findsOneWidget);
    expect(find.text('Selected Ironwood input'), findsOneWidget);
    expect(find.text('Temporary input'), findsOneWidget);
    expect(find.text('Temporary output'), findsOneWidget);
    expect(find.text('Total leaving Main vault (Account 0)'), findsOneWidget);
    expect(fee, findsOneWidget);
  });
}
