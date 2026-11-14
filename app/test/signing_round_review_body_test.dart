import 'package:vault/ui/copy/model_copy.dart';

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/native_signing_round_review.dart';
import 'package:vault/data/review.dart';
import 'package:vault/ui/vault_components.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/review_details_components.dart';
import 'package:vault/ui/spend_review_details.dart';
import 'package:vault/ui/spend_review_body.dart';
import 'package:vault/ui/verified_value_flow.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/signing_round_display_fixtures.dart';

const _id = 'abababababababababababababababababababababababababababababababab';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'single-member continuation retains prior-round dependency details',
    (tester) async {
      final source = jsonDecode(
        File('test/fixtures/signing_round_owned_transparent_review.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>;
      final review = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: source['review_binding'] as String,
      );
      expect(review.members.length, 1);
      expect(review.intermediates, isNotEmpty);
      await tester.pumpWidget(_frame(review));
      await tester.ensureVisible(
        vaultControl(VaultSemanticIds.reviewLinkedTransactionDetails),
      );
      await tester.tap(
        vaultControl(VaultSemanticIds.reviewLinkedTransactionDetails),
      );
      await tester.pumpAndSettle();
      expect(find.text('From transaction 1'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is VaultAmountText &&
              w.amount == review.intermediates.single.valueZat,
        ),
        findsWidgets,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('single-member round mirrors the ordinary payment review', (
    tester,
  ) async {
    final service = RecordingSharedSpendService(canonicalRound: true);
    final review = NativeSigningRoundReview.fromNative(
      _withTransparentFunding(service.roundReview(_id)),
      expectedBinding: sharedSpendFixtureHandle,
    );
    final member = review.members.single.review.review;

    await tester.pumpWidget(_frame(review));

    expect(find.byType(SpendReviewSummary), findsOneWidget);
    expect(find.byType(VerifiedValueFlow), findsNothing);
    expect(find.text(ScreenCopy.intentTotal), findsOneWidget);
    expect(find.text('External outgoing'), findsNothing);
    expect(find.text('Network fees'), findsNothing);
    expect(find.textContaining('Transaction 1'), findsNothing);
    expect(find.text('To recipient'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ReviewSheetSummaryRow),
        matching: find.text('Network fee'),
      ),
      findsOneWidget,
    );
    expect(_chunkedValue(member.payments.single.address), findsOneWidget);
    expect(
      tester
          .getSemantics(find.byKey(const ValueKey('verified-value-source')))
          .label,
      contains(ModelCopy.account0),
    );
    expect(find.text('Transaction details'), findsNothing);
    expect(
      member.inputs.fold<int>(0, (sum, input) => sum + input.valueZat) +
          member.transparentInputs.fold<int>(
            0,
            (sum, input) => sum + input.valueZat,
          ),
      1000000,
    );
    for (final (pool, amount) in const [
      ('ironwood', 900000),
      ('transparent', 100000),
    ]) {
      final visibleFunding = find.descendant(
        of: find.byKey(ValueKey('single-send-funding-$pool-inputs')),
        matching: find.byType(VaultAmountText),
      );
      expect(visibleFunding, findsOneWidget);
      expect(tester.widget<VaultAmountText>(visibleFunding).amount, amount);
    }
    expect(
      find.byType(SpendReviewDetails),
      findsNWidgets(review.members.length),
    );
    expect(find.byKey(const ValueKey('review-input-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('review-input-2')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('review-inputs')),
        matching: find.text('Shielded address'),
      ),
      findsOneWidget,
    );
    expect(find.text('Transparent address'), findsOneWidget);
    expect(find.text('One-time address'), findsNothing);
  });

  testWidgets('batch keeps aggregate facts once and recipient intent visible', (
    tester,
  ) async {
    final service = RecordingSharedSpendService(canonicalRound: true);
    final source = service.roundReview(_id);
    final content = Map<String, dynamic>.from(source['content'] as Map);
    final originalMember = Map<String, dynamic>.from(
      (content['members'] as List).single as Map,
    );
    final memberReview = Map<String, dynamic>.from(
      originalMember['review'] as Map,
    );
    final recipientAddress =
        (memberReview['outputs'] as List)
                .map((value) => Map<String, dynamic>.from(value as Map))
                .firstWhere(
                  (output) => output['role'] == 'external_payment',
                )['address']
            as String;
    source['end_ordinal'] = 2;
    content['members'] = [
      {...originalMember, 'global_ordinal': 0},
      {...originalMember, 'global_ordinal': 1},
    ];
    content['fee_zat'] = (content['fee_zat'] as int) * 2;
    content['total_leaving_zat'] = (content['total_leaving_zat'] as int) * 2;
    content['pools'] = [
      for (final value in content['pools'] as List)
        () {
          final pool = Map<String, dynamic>.from(value as Map);
          pool['input_zat'] = (pool['input_zat'] as int) * 2;
          pool['owned_output_zat'] = (pool['owned_output_zat'] as int) * 2;
          pool['external_output_zat'] =
              (pool['external_output_zat'] as int) * 2;
          pool['net_zat'] = (int.parse(pool['net_zat'] as String) * 2)
              .toString();
          return pool;
        }(),
    ];
    source['content'] = content;
    final review = NativeSigningRoundReview.fromNative(
      source,
      expectedBinding: sharedSpendFixtureHandle,
    );

    await tester.pumpWidget(_frame(review));

    expect(find.text(ScreenCopy.intentTotal), findsOneWidget);
    expect(find.text('To recipients'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ReviewSheetSummaryRow),
        matching: find.text('Network fee'),
      ),
      findsOneWidget,
    );
    expect(find.text('Transaction 1 of 2'), findsOneWidget);
    expect(find.text('Transaction 2 of 2'), findsOneWidget);
    expect(_chunkedValue(recipientAddress), findsNWidgets(2));
    expect(
      find.descendant(
        of: find.byType(ReviewSheetSummaryRow),
        matching: find.text('Network fee'),
      ),
      findsOneWidget,
    );
    expect(find.text('Private payments'), findsNothing);
    expect(
      review.members.every(
        (member) => member.review.review.transparentInputs.isEmpty,
      ),
      isTrue,
    );
    expect(find.textContaining('Cross-pool amounts are public.'), findsNothing);
    expect(find.text('Request digest'), findsNothing);

    expect(find.text('Transaction details'), findsNothing);
    expect(
      find.byType(SpendReviewDetails),
      findsNWidgets(review.members.length),
    );
    expect(find.text('Request digest'), findsNothing);
    final toggles = find.byKey(const ValueKey('review-technical-details'));
    expect(toggles, findsNWidgets(2));
    for (final toggle in toggles.evaluate().toList()) {
      final target = find.byElementPredicate(
        (element) => identical(element, toggle),
      );
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }
    expect(find.text('Request digest'), findsNWidgets(2));
    expect(find.text('Network fee'), findsNWidgets(3));
  });

  testWidgets(
    'linked context does not promise future transactions are signed',
    (tester) async {
      final source = repeatIndependentRoundMembers(
        RecordingSharedSpendService(canonicalRound: true).roundReview(_id),
        count: 2,
      );
      source['roundCount'] = 2;
      source['final_round'] = false;
      (source['content'] as Map)['verified_intermediates'] = [
        {
          'parent_ordinal': 0,
          'pool': 'ironwood',
          'action_index': 1,
          'value_zat': 790000,
        },
      ];
      final review = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: sharedSpendFixtureHandle,
      );
      await tester.pumpWidget(_frame(review));
      expect(find.text('Linked transaction details'), findsOneWidget);
      expect(find.textContaining('signed together'), findsNothing);
      expect(find.text('Transaction 1 of 2'), findsOneWidget);
      expect(find.text('Transaction 2 of 2'), findsOneWidget);
    },
  );

  testWidgets('forty-member summary precedes all open recipient disclosures', (
    tester,
  ) async {
    final source = repeatIndependentRoundMembers(
      RecordingSharedSpendService(canonicalRound: true).roundReview(_id),
      count: 40,
    );
    final review = NativeSigningRoundReview.fromNative(
      source,
      expectedBinding: sharedSpendFixtureHandle,
    );
    await tester.pumpWidget(_frame(review));
    expect(
      find.descendant(
        of: find.byType(ReviewSheetSummaryRow),
        matching: find.text('Network fee'),
      ),
      findsOneWidget,
    );
    expect(find.text(ScreenCopy.intentTotal), findsOneWidget);
    expect(find.byType(SpendRecipientSummary), findsNWidgets(40));
    expect(find.byType(VerifiedValueFlow), findsNothing);
    final first = find.byKey(const ValueKey('round-recipient-0-0'));
    expect(
      tester
          .getTopLeft(
            find.descendant(
              of: find.byType(ReviewSheetSummaryRow),
              matching: find.text('Network fee'),
            ),
          )
          .dy,
      lessThan(tester.getTopLeft(first).dy),
    );
    for (var index = 0; index < 40; index++) {
      final card = find.byKey(ValueKey('round-recipient-$index-0'));
      expect(card, findsOneWidget);
      expect(
        find.descendant(
          of: card,
          matching: _chunkedValue(
            review.members[index].review.review.payments.single.address,
          ),
        ),
        findsOneWidget,
      );
      final recipient = tester.widget<SpendRecipientSummary>(
        find.descendant(of: card, matching: find.byType(SpendRecipientSummary)),
      );
      expect(
        recipient.output.amountZat,
        review.members[index].review.review.payments.single.amountZat,
      );
      final memberOutputs = find.descendant(
        of: find.byKey(
          ValueKey('round-member-${review.members[index].globalOrdinal}'),
        ),
        matching: find.byKey(const ValueKey('single-send-outputs')),
      );
      expect(memberOutputs, findsOneWidget);
      final paymentRow = find.descendant(
        of: memberOutputs,
        matching: find.byKey(const ValueKey('verified-value-output-detail-0')),
      );
      expect(paymentRow, findsOneWidget);
      final visibleAmount = find.descendant(
        of: paymentRow,
        matching: find.byType(VaultAmountText),
      );
      expect(visibleAmount, findsOneWidget);
      expect(
        tester.widget<VaultAmountText>(visibleAmount).amount,
        review.members[index].review.review.payments.single.amountZat,
      );
      final summary = find.descendant(
        of: card,
        matching: find.byKey(const ValueKey('verified-value-output-summary-0')),
      );
      expect(summary, findsOneWidget);
      expect(
        tester.widget<Semantics>(summary).properties.label,
        contains(formatZat(recipient.output.amountZat)),
      );
      expect(
        find.descendant(
          of: card,
          matching: find.textContaining(recipient.output.poolLabel!),
        ),
        findsOneWidget,
      );
    }
    expect(find.text('Request digest'), findsNothing);
    expect(find.text('Transaction details'), findsNothing);
    expect(
      find.byType(SpendReviewDetails),
      findsNWidgets(review.members.length),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'dependent review uses native aggregate rather than summed member inputs',
    (tester) async {
      final source = repeatIndependentRoundMembers(
        RecordingSharedSpendService(canonicalRound: true).roundReview(_id),
        count: 2,
      );
      final content = source['content'] as Map<String, dynamic>;
      final pool = (content['pools'] as List).singleWhere(
        (p) => p['pool'] == 'ironwood',
      );
      pool['input_zat'] = 1210000;
      pool['owned_output_zat'] = 790000;
      content['verified_intermediates'] = [
        {
          'parent_ordinal': 0,
          'pool': 'ironwood',
          'action_index': 1,
          'value_zat': 790000,
        },
      ];
      final review = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: sharedSpendFixtureHandle,
      );
      await tester.pumpWidget(_frame(review));
      expect(find.byType(VerifiedValueFlow), findsNothing);
      expect(find.text('Spending from'), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('review-action-amount')),
          matching: find.byWidgetPredicate(
            (widget) => widget is VaultAmountText && widget.amount == 400000,
          ),
        ),
        findsOneWidget,
      );
      expect(find.text(ScreenCopy.intentTotal), findsOneWidget);
      expect(find.byType(SpendRecipientSummary), findsNWidgets(2));
      expect(
        find.byType(SpendReviewDetails),
        findsNWidgets(review.members.length),
      );
      expect(find.text('Linked transaction details'), findsOneWidget);
      expect(find.text('Network fee'), findsNWidgets(3));
    },
  );

  testWidgets('internal-only batch keeps the fee as its external debit', (
    tester,
  ) async {
    final source = RecordingSharedSpendService(canonicalRound: true)
        .roundReview(_id);
    final content = source['content'] as Map<String, dynamic>;
    final member =
        (content['members'] as List).single['review'] as Map<String, dynamic>;
    for (final output in member['outputs'] as List) {
      output['role'] = 'owned_internal';
    }
    member['external_payment_zat'] = 0;
    member['external_debit_zat'] = member['fee_zat'];
    for (final pool in content['pools'] as List) {
      pool['owned_output_zat'] =
          (pool['owned_output_zat'] as int) +
          (pool['external_output_zat'] as int);
      pool['external_output_zat'] = 0;
      pool['net_zat'] =
          ((pool['input_zat'] as int) - (pool['owned_output_zat'] as int))
              .toString();
    }
    content['total_leaving_zat'] = content['fee_zat'];
    final review = NativeSigningRoundReview.fromNative(
      repeatIndependentRoundMembers(source, count: 2),
      expectedBinding: sharedSpendFixtureHandle,
    );
    await tester.pumpWidget(_frame(review));
    expect(review.totalLeavingZat, review.feeZat);
    expect(
      review.members.every((member) => member.review.review.payments.isEmpty),
      isTrue,
    );
    expect(find.byType(SpendRecipientSummary), findsNothing);
    expect(
      find.descendant(
        of: find.bySemanticsIdentifier(VaultSemanticIds.reviewTotalDebit),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is VaultAmountText && widget.amount == review.feeZat,
        ),
      ),
      findsOneWidget,
    );
    expect(find.text('Send'), findsNothing);
    expect(find.text('To recipients'), findsNothing);
    expect(find.byType(VerifiedValueFlow), findsNothing);
    expect(
      find.descendant(
        of: find.byType(ReviewSheetSummaryRow),
        matching: find.text('Network fee'),
      ),
      findsOneWidget,
    );
    expect(
      find.byType(SpendReviewDetails),
      findsNWidgets(review.members.length),
    );
    expect(find.bySemanticsLabel(RegExp('Change pool, ')), findsNWidgets(4));
    expect(find.text('Network fee'), findsNWidgets(3));
  });

  testWidgets(
    'canonical batch keeps member facts and unique flattened output identifiers',
    (tester) async {
      final canonical = jsonDecode(
        File(
          '../crates/vault-mobile/test-fixtures/independent-batch-native-vault/native-review.json',
        ).readAsStringSync(),
      ) as Map<String, dynamic>;
      final items = (canonical['items'] as List).cast<Map<String, dynamic>>();
      final source = RecordingSharedSpendService(canonicalRound: true)
          .roundReview(_id);
      final content = source['content'] as Map<String, dynamic>;
      final template = (content['members'] as List).single['review'];
      final members = <Map<String, dynamic>>[];
      var recipients = 0;
      var retained = 0;
      var funding = 0;
      String hexBytes(Object? value) => (value as List)
          .cast<int>()
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join();
      void applyProducerOutput(
        Map<String, dynamic> output,
        Map<String, dynamic> producer,
      ) {
        output['action_index'] = producer['action_index'];
        output['amount_zat'] = producer['amount_zat'];
        output['address'] = producer['address'];
        output['receiver_hex'] = hexBytes(producer['receiver']);
        output['memo_hex'] = hexBytes(producer['memo']);
        output['memo_kind'] = producer['memo_kind'];
      }

      for (final (index, item) in items.indexed) {
        final native = item['review'] as Map<String, dynamic>;
        final payment = native['external'] as Map<String, dynamic>;
        final change = native['change'] as Map<String, dynamic>;
        final producerInput = (native['inputs'] as List).single as Map;
        final review = jsonDecode(jsonEncode(template)) as Map<String, dynamic>;
        final amount = payment['amount_zat'] as int;
        final changeAmount = change['amount_zat'] as int;
        final inputAmount = producerInput['value_zat'] as int;
        recipients += amount;
        retained += changeAmount;
        funding += inputAmount;
        final outputs = (review['outputs'] as List)
            .cast<Map<String, dynamic>>();
        final output = outputs.singleWhere(
          (value) => value['role'] == 'external_payment',
        );
        final retainedOutput = outputs.singleWhere(
          (value) => value['role'] == 'owned_internal',
        );
        applyProducerOutput(output, payment);
        applyProducerOutput(retainedOutput, change);
        final inputs = (review['inputs'] as List).cast<Map<String, dynamic>>();
        final requiredInput = inputs.singleWhere(
          (value) => value['authorization'] == 'required',
        );
        final dummyInput = inputs.singleWhere(
          (value) => value['authorization'] == 'preauthorized_dummy',
        );
        final inputIndex = producerInput['action_index'] as int;
        requiredInput['action_index'] = inputIndex;
        requiredInput['value_zat'] = inputAmount;
        dummyInput['action_index'] = inputIndex == 0 ? 1 : 0;
        (review['required_signatures'] as List).single['action_index'] =
            inputIndex;
        review['external_payment_zat'] = amount;
        review['external_debit_zat'] = amount + 10000;
        final balance = (review['pool_balances'] as List).singleWhere(
          (p) => p['pool'] == 'ironwood',
        );
        balance['input_zat'] = inputAmount;
        balance['output_zat'] = amount + changeAmount;
        for (final key in [
          'request_id',
          'request_digest',
          'review_hash',
          'effect_hash',
          'shielded_sighash',
        ]) {
          review[key] = (index + 20).toRadixString(16).padLeft(2, '0') * 32;
        }
        members.add({
          'global_ordinal': index,
          'change_index_unusual': review['change_index_unusual'],
          'review': review,
        });
      }
      source['end_ordinal'] = members.length;
      content['members'] = members;
      content['fee_zat'] = members.length * 10000;
      content['total_leaving_zat'] = recipients + members.length * 10000;
      final pool = (content['pools'] as List).singleWhere(
        (p) => p['pool'] == 'ironwood',
      );
      pool['input_zat'] = funding;
      pool['owned_output_zat'] = retained;
      pool['external_output_zat'] = recipients;
      pool['net_zat'] = (content['total_leaving_zat'] as int).toString();
      final review = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: sharedSpendFixtureHandle,
      );
      await tester.pumpWidget(_frame(review));
      var outputOffset = 0;
      for (final (index, member) in review.members.indexed) {
        final body = find.byKey(ValueKey('round-recipient-$index-0'));
        final payment = member.review.review.payments.single;
        expect(
          find.descendant(of: body, matching: _chunkedValue(payment.address)),
          findsOneWidget,
        );
        final summary = tester.widget<Semantics>(
          find.descendant(
            of: body,
            matching: find.byKey(
              const ValueKey('verified-value-output-summary-0'),
            ),
          ),
        );
        expect(
          summary.properties.label,
          contains(formatZat(payment.amountZat)),
        );
        expect(
          find.descendant(
            of: body,
            matching: find.text(payment.memo!.displayText),
          ),
          findsOneWidget,
        );
        expect(
          payment.memo!.bytes,
          (items[index]['review'] as Map)['external']['memo'],
        );
        expect(
          find.bySemanticsIdentifier(
            VaultSemanticIds.reviewOutputSummary(outputOffset),
          ),
          findsOneWidget,
        );
        expect(
          find.bySemanticsIdentifier(
            VaultSemanticIds.reviewOutputAddress(outputOffset),
          ),
          findsOneWidget,
        );
        expect(
          find.bySemanticsIdentifier(
            VaultSemanticIds.reviewOutputPool(outputOffset),
          ),
          findsOneWidget,
        );
        outputOffset +=
            member.review.review.payments.length +
            member.review.review.internalOutputs.length;
      }
      expect(
        find.byType(SpendReviewDetails),
        findsNWidgets(review.members.length),
      );
      final technicalToggles = find.byKey(
        const ValueKey('review-technical-details'),
      );
      for (var index = 0; index < review.members.length; index++) {
        final toggle = find.descendant(
          of: technicalToggles.at(index),
          matching: find.text(ScreenCopy.hashesAndMemoBytes),
        );
        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
      }
      for (final member in review.members) {
        expect(
          find.byWidgetPredicate(
            (widget) =>
                widget is ReviewMemoBytes &&
                widget.rawHex == member.review.review.payments.single.memo!.hex,
          ),
          findsWidgets,
        );
      }
      for (var index = 0; index < review.members.length; index++) {
        final toggle = find.descendant(
          of: technicalToggles.at(index),
          matching: find.text(ScreenCopy.hashesAndMemoBytes),
        );
        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
      }
      expect(find.text('Request digest'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(ReviewSheetSummaryRow),
          matching: find.text('Network fee'),
        ),
        findsOneWidget,
      );
      expect(find.text(ScreenCopy.intentTotal), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'voting details preserve quantized authority and original facts',
    (tester) async {
      final service = RecordingSharedSpendService(canonicalRound: true);
      final review = NativeSigningRoundReview.fromNative(
        service.votingRoundReview(_id),
        expectedBinding: sharedSpendFixtureHandle,
      );

      await tester.pumpWidget(_frame(review));

      expect(find.text(ScreenCopy.votingPower), findsOneWidget);
      final headline = find.descendant(
        of: find.byKey(const ValueKey('review-action-amount')),
        matching: find.byType(VaultAmountText),
      );
      expect(tester.widget<VaultAmountText>(headline).amount, 25000000);
      expect(find.text(ScreenCopy.votingRoundLabel), findsOneWidget);
      expect(find.text('Community grants round 9'), findsOneWidget);
      expect(find.text('From your wallet app'), findsNothing);
      expect(find.text(ScreenCopy.snapshotFromWallet), findsOneWidget);
      expect(_chunkedValue(review.voting!.hotkeyAddress), findsOneWidget);
      expect(find.text('Amount before rounding'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (widget) => widget is VaultAmountText && widget.amount == 26000000,
        ),
        findsOneWidget,
      );
      expect(find.text('Snapshot height'), findsOneWidget);
      expect(find.text('3000000'), findsOneWidget);
      expect(find.text('Delegation recipient'), findsOneWidget);
      expect(find.text('Part 1 of 2'), findsOneWidget);
      expect(find.text('Part 2 of 2'), findsOneWidget);
      expect(find.textContaining('Bundle'), findsNothing);
      expect(_chunkedValue(review.voting!.hotkeyAddress), findsOneWidget);
    },
  );

  testWidgets('single voting part hides the part label', (tester) async {
    final service = RecordingSharedSpendService(canonicalRound: true);
    final review = NativeSigningRoundReview.fromNative(
      service.votingRoundReview(_id, memberCount: 1),
      expectedBinding: sharedSpendFixtureHandle,
    );

    await tester.pumpWidget(_frame(review));
    expect(find.text(ScreenCopy.votingPower), findsOneWidget);

    expect(find.textContaining('Part '), findsNothing);
    expect(_chunkedValue(review.voting!.hotkeyAddress), findsOneWidget);
  });
}

Widget _frame(NativeSigningRoundReview review) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: SigningRoundReviewBody(
        review: review,
        detailsSemanticsIdentifier: review.voting == null
            ? VaultSemanticIds.reviewTransactionDetails
            : VaultSemanticIds.reviewDelegationDetails,
      ),
    ),
  ),
);

Finder _chunkedValue(String value) => find.byWidgetPredicate(
  (widget) => widget is VaultChunkedValue && widget.value == value,
);

Map<String, dynamic> _withTransparentFunding(Map<String, dynamic> source) {
  final content = Map<String, dynamic>.from(source['content'] as Map);
  final member = Map<String, dynamic>.from(
    (content['members'] as List).single as Map,
  );
  final review = Map<String, dynamic>.from(member['review'] as Map);
  final inputs = (review['inputs'] as List)
      .map((value) => Map<String, dynamic>.from(value as Map))
      .toList();
  inputs.singleWhere(
    (input) => input['authorization'] == 'required',
  )['value_zat'] = 900000;
  review['inputs'] = inputs;
  review['transparent_inputs'] = [
    {
      'action_index': 0,
      'prevout_txid': '01' * 32,
      'prevout_index': 0,
      'value_zat': 100000,
      'pubkey': '02' * 33,
      'scope': 'external',
      'child_index': 0,
      'sighash_type': 1,
      'sighash': '03' * 32,
    },
  ];
  review['pool_balances'] = [
    for (final value in review['pool_balances'] as List)
      () {
        final balance = Map<String, dynamic>.from(value as Map);
        if (balance['pool'] == 'transparent') {
          balance['input_zat'] = 100000;
          balance['net_zat'] = 100000;
        } else if (balance['pool'] == 'ironwood') {
          balance['input_zat'] = 900000;
          balance['net_zat'] = -90000;
        }
        return balance;
      }(),
  ];
  review['required_signatures'] = [
    ...(review['required_signatures'] as List),
    {'pool': 'transparent', 'action_index': 0},
  ];
  review['action_counts'] = [
    for (final value in review['action_counts'] as List)
      () {
        final count = Map<String, dynamic>.from(value as Map);
        if (count['pool'] == 'transparent') count['actions'] = 1;
        return count;
      }(),
  ];
  final resources = Map<String, dynamic>.from(review['resource_usage'] as Map);
  resources['total_actions'] = (resources['total_actions'] as int) + 1;
  resources['required_signatures'] =
      (resources['required_signatures'] as int) + 1;
  review['resource_usage'] = resources;
  member['review'] = review;
  content['members'] = [member];
  content['pools'] = [
    for (final value in content['pools'] as List)
      () {
        final pool = Map<String, dynamic>.from(value as Map);
        if (pool['pool'] == 'transparent') {
          pool['input_zat'] = 100000;
          pool['net_zat'] = '100000';
        } else if (pool['pool'] == 'ironwood') {
          pool['input_zat'] = 900000;
          pool['net_zat'] = '110000';
        }
        return pool;
      }(),
  ];
  source['content'] = content;
  return source;
}
