import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/review_memo.dart';
import 'package:vizor_vault/core/review/spend_review.dart';

import 'support/independent_native_review_fixtures.dart';

// The Rust producer tests in
// crates/vault-mobile/src/round_api/tests/review_display.rs write these files
// from the typed review model. The Dart decoder does not recompute review
// topology or arithmetic, so this test ties every presented value to Rust.
const _root = '../fixtures/review-display';
const _referencedPrefix = 'independent-native-reviews/';

String _snake(String name) => name.replaceAllMapped(
  RegExp('[A-Z]'),
  (match) => '_${match[0]!.toLowerCase()}',
);

Map<String, Object?> _output(SpendOutput output) => {
  'pool': output.pool.name,
  'action_index': output.actionIndex,
  'role': _snake(output.role.name),
  'address_kind': _snake(output.addressKind.name),
  'address': output.address,
  'amount_zat': output.amountZat,
  'memo_kind': switch (output.memo?.kind) {
    null => 'none',
    ReviewMemoKind kind => kind.name,
  },
};

Map<String, Object?> _presented(NativeSigningRoundReview review) => {
  'fee_zat': review.feeZat,
  'total_leaving_zat': review.totalLeavingZat,
  'fee_above_standard': review.feeAboveStandard,
  'change_index_unusual': review.changeIndexUnusual,
  'external_outgoing_zat': review.externalOutgoingZat,
  'payment_output_zat': review.paymentOutputZat,
  'internal_output_zat': review.internalOutputZat,
  'shielded_value_increase_zat': review.shieldedValueIncreaseZat,
  'has_external_payment': review.hasExternalPayment,
  'has_payment_recipient': review.hasPaymentRecipient,
  'all_members_shielding': review.allMembersShielding,
  'all_members_internal_move': review.allMembersInternalMove,
  'discloses_sapling_viewing': review.disclosesSaplingViewing,
  'members': [
    for (final member in review.members)
      {
        'ordinal': member.ordinal,
        'change_index_unusual': member.changeIndexUnusual,
        'fee_zat': member.review.review.feeZat,
        'fee_above_standard': member.review.review.feeAboveStandard,
        'external_payment_zat': member.review.review.externalPaymentZat,
        'external_debit_zat': member.review.review.externalDebitZat,
        'sapling_spends': member.review.review.hasSaplingSpends,
        'sapling_move': member.review.review.isShieldedSaplingMove,
        'moves_between_pools': member.review.review.movesBetweenPools,
        'orchard_to_ironwood_zat':
            member.review.review.orchardToIronwoodOutput?.amountZat,
        'recipients': [
          for (final output in member.review.review.paymentDestinations)
            if (!review.isIntermediateOutput(member.ordinal, output))
              _output(output),
        ],
        'internal_outputs': [
          for (final output in member.review.review.internalOutputs)
            _output(output),
        ],
      },
  ],
};

/// What the TEX route shows, read from Rust's typed fees and output order.
void main() {
  final files =
      Directory(_root)
          .listSync(recursive: true)
          .whereType<File>()
          .map((file) => file.path.substring(_root.length + 1))
          .toList()
        ..sort();

  test('review display corpus covers referenced and warning rounds', () {
    expect(files, isNotEmpty);
    final referenced = <String>{};
    var intermediates = 0;
    var unusualChangeIndexes = 0;
    var migrations = 0;
    for (final path in files) {
      final file = jsonDecode(File('$_root/$path').readAsStringSync()) as Map;
      final display = file['display'] as Map;
      if (display['change_index_unusual'] == true) unusualChangeIndexes++;
      if ((display['members'] as List).any(
        (member) => (member as Map)['orchard_to_ironwood_zat'] != null,
      )) {
        migrations++;
      }
      final reviewPath = file['review_path'] as String?;
      if (reviewPath != null) referenced.add(reviewPath);
      final review = file['review'] as Map?;
      if (review != null &&
          ((review['content'] as Map)['verified_intermediates'] as List)
              .isNotEmpty) {
        intermediates++;
      }
    }
    expect(referenced, {
      for (final path in independentNativeReviewPaths)
        '$_referencedPrefix$path',
    });
    expect(intermediates, greaterThan(0));
    expect(unusualChangeIndexes, greaterThan(0));
    expect(migrations, greaterThan(0));
  });

  for (final path in files) {
    test('decoded review presents the Rust review values: $path', () {
      final file = jsonDecode(
        File('$_root/$path').readAsStringSync(),
      ) as Map<String, dynamic>;
      final reviewPath = file['review_path'] as String?;
      final Map<String, dynamic> source;
      if (reviewPath != null) {
        expect(reviewPath, startsWith(_referencedPrefix));
        final fixture = independentNativeReview(
          reviewPath.substring(_referencedPrefix.length),
        );
        source = fixture.review;
      } else {
        source = file['review'] as Map<String, dynamic>;
      }
      final review = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: source['review_binding'] as String,
      );
      expect(_presented(review), file['display']);
    });
  }
}
