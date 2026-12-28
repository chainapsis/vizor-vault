import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/review_currency.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/signing/review/review_presentation.dart';

import 'support/payment_round_test_fixtures.dart';
import 'support/product_review_harness.dart';

// Transaction details name each output by the role Rust verified for it.
void main() {
  for (final (name, source, retained) in [
    ('mixed', () => currentPaymentRound('mixed.json'), ScreenCopy.change),
    (
      'owned transparent',
      () => currentPaymentRound('owned-transparent.json'),
      ScreenCopy.change,
    ),
    (
      'transparent',
      () => currentPaymentRound('plain-t-mainnet.json'),
      ScreenCopy.change,
    ),
    (
      'owned external',
      () => currentPaymentRound('owned-external.json'),
      ScreenCopy.change,
    ),
    (
      'pool move',
      () => syntheticHistoricalPaymentRound(
        'output-roles/orchard-to-ironwood-mainnet.native-review.json',
      ),
      'To this vault',
    ),
    (
      'several change outputs',
      () => productSpendRound('multiple-change'),
      ScreenCopy.change,
    ),
    ('no change', () => productSpendRound('max-no-change'), ScreenCopy.change),
    (
      'Post-quantum',
      () => productSpendRound('post-quantum'),
      ScreenCopy.change,
    ),
  ]) {
    testWidgets('details keep every output role, value and address: $name', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(390, 6000)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final (:round, controller: _, service: _) = await pumpProductReview(
        tester,
        source(),
      );
      await openProductReviewDetails(tester);
      final review = round.members.single.review.review;
      // A TEX output shows two spellings under one role and amount.
      final addresses = <DetailRow, List<String>>{};
      for (final element in find.byType(AddressBlock).evaluate()) {
        final row = element.findAncestorWidgetOfExactType<DetailRow>();
        if (row != null) {
          (addresses[row] ??= []).add((element.widget as AddressBlock).address);
        }
      }
      expect(
        [
          for (final entry in addresses.entries)
            [entry.key.label, entry.key.value, ...entry.value],
        ],
        [
          for (final output in review.outputs)
            if (output.amountZat > 0 || output.role.paysRecipient)
              [
                switch (output.role) {
                  SpendOutputRole.externalPayment =>
                    'To ${compactReviewAddress(output.address)}',
                  SpendOutputRole.claimedOwnPayment => ScreenCopy.toOwnAddress,
                  SpendOutputRole.ownedExternalPayment => 'To this vault',
                  SpendOutputRole.ownedInternal => retained,
                },
                round.network.amount(output.amountZat),
                output.address,
                if (output.addressKind == SpendAddressKind.tex)
                  't1JEqX7n7BoFB9YXmjrJdYE6iEQsDG4iECM',
              ],
        ],
      );
      expect(tester.takeException(), isNull);
    });
  }
}
