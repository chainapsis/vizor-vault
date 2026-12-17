import 'package:vizor_vault/core/design/widgets/vault_identity.dart';
import 'package:vizor_vault/core/copy/model_copy.dart';

import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/review/spend_review.dart';

import 'support/spend_review_fixtures.dart';

import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/features/signing/review/review_route.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart';
import 'package:vizor_vault/features/signing/review/spend_review_body.dart';
import 'package:vizor_vault/features/signing/review/spend_review_details.dart';

List<int> _bytes(int value, [int length = 32]) =>
    List<int>.filled(length, value);

List<int> _emptyMemo() => [0xf6, ...List<int>.filled(511, 0)];

List<int> _textMemo(String text) {
  final encoded = utf8.encode(text);
  return [...encoded, ...List<int>.filled(512 - encoded.length, 0)];
}

Map<String, dynamic> _input({
  required String pool,
  required int index,
  required int value,
  required int marker,
  String authorization = 'required',
}) => {
  'pool': pool,
  'action_index': index,
  'value_zat': value,
  'nullifier': _bytes(marker),
  'randomized_key': _bytes(marker + 1),
  'authorization': authorization,
  'address_source': 'standard',
};

Map<String, dynamic> _output({
  required String pool,
  required int index,
  required String role,
  required int amount,
  required int marker,
  String addressKind = 'unified',
  String receiverKind = 'orchard',
  List<int>? memo,
  String memoKind = 'empty',
}) => {
  'pool': pool,
  'action_index': index,
  'role': role,
  'address_kind': addressKind,
  'receiver_kind': receiverKind,
  'address': 'u1testaddress$marker',
  'receiver': _bytes(marker, receiverKind == 'transparent' ? 25 : 43),
  'amount_zat': amount,
  'memo': memo ?? _emptyMemo(),
  'memo_kind': memoKind,
};

Map<String, dynamic> _review() => {
  'schema_version': 2,
  'request_id': _bytes(1),
  'request_digest': _bytes(2),
  'network': 'testnet',
  'account_commitment': _bytes(3),
  'transaction_version': 6,
  'consensus_branch_id': 0x37a5165b,
  'expiry_height': 3000000,
  'scope': 'single',
  'effect_hash': _bytes(4),
  'shielded_sighash': _bytes(5),
  'inputs': [
    _input(pool: 'orchard', index: 0, value: 1000, marker: 10),
    _input(
      pool: 'orchard',
      index: 1,
      value: 0,
      marker: 20,
      authorization: 'preauthorized_dummy',
    ),
    _input(pool: 'ironwood', index: 0, value: 700, marker: 30),
  ],
  'outputs': [
    _output(
      pool: 'orchard',
      index: 0,
      role: 'external_payment',
      amount: 400,
      marker: 40,
      memo: _textMemo('hello'),
      memoKind: 'text',
    ),
    _output(
      pool: 'orchard',
      index: 1,
      role: 'owned_internal',
      amount: 500,
      marker: 50,
    ),
    _output(
      pool: 'ironwood',
      index: 0,
      role: 'owned_external_payment',
      amount: 700,
      marker: 60,
    ),
  ],
  'opaque_zero_outputs': <Object>[],
  'pool_balances': [
    {'pool': 'orchard', 'input_zat': 1000, 'output_zat': 900, 'net_zat': 100},
    {'pool': 'ironwood', 'input_zat': 700, 'output_zat': 700, 'net_zat': 0},
    {'pool': 'transparent', 'input_zat': 0, 'output_zat': 0, 'net_zat': 0},
  ],
  'fee_zat': 100,
  'conventional_fee_zat': 100,
  'fee_above_standard': false,
  'change_index_unusual': false,
  'fee_overpay_zat': 0,
  'external_payment_zat': 1100,
  'external_debit_zat': 500,
  'required_signatures': [
    {'pool': 'orchard', 'action_index': 0},
    {'pool': 'ironwood', 'action_index': 0},
  ],
  'action_counts': [
    {'pool': 'transparent', 'actions': 0},
    {'pool': 'orchard', 'actions': 2},
    {'pool': 'ironwood', 'actions': 1},
  ],
  'resource_usage': {
    'signer_pczt_bytes': 64000,
    'total_actions': 3,
    'required_signatures': 2,
    'review_cbor_bytes': 2048,
  },
};

Map<String, dynamic> _dependentScope() => {
  'dependent': {
    'plan': {
      'operation_id': _bytes(90),
      'parent_effect_hashes': [_bytes(91), _bytes(92)],
      'stage_index': 4,
      'part_index': 2,
      'scheduled_height': 3000001,
      'target_height': 3000010,
      'approved_effect_hash': _bytes(4),
      'approved_sighash': _bytes(5),
      'allowed_anchor_updates': [
        {'pool': 'ironwood', 'action_index': 0, 'nullifier': _bytes(30)},
        {'pool': 'orchard', 'action_index': 0, 'nullifier': _bytes(10)},
      ],
    },
    'approval_record_digest': _bytes(93),
  },
};

Map<String, dynamic> _reviewWithOpaqueZero() {
  final value = _review();
  final outputs = value['outputs'] as List;
  outputs.removeAt(1);
  final orchardBalance = (value['pool_balances'] as List).first as Map;
  orchardBalance['output_zat'] = 400;
  orchardBalance['net_zat'] = 600;
  value['fee_zat'] = 600;
  value['conventional_fee_zat'] = 600;
  value['external_debit_zat'] = 1000;
  value['opaque_zero_outputs'] = [
    {'pool': 'orchard', 'count': 1},
  ];
  return value;
}

Map<String, dynamic> _shieldingReview() {
  final value = _review();
  value['schema_version'] = 1;
  value['transparent_inputs'] = [
    {
      'action_index': 0,
      'prevout_txid': _bytes(70),
      'prevout_index': 0,
      'value_zat': 100000,
      'pubkey': _bytes(71, 33),
      'scope': 'external',
      'child_index': 0,
      'sighash_type': 1,
      'sighash': _bytes(72),
    },
  ];
  value['inputs'] = [
    _input(
      pool: 'ironwood',
      index: 0,
      value: 0,
      marker: 73,
      authorization: 'preauthorized_dummy',
    ),
  ];
  value['outputs'] = [
    _output(
      pool: 'ironwood',
      index: 0,
      role: 'owned_internal',
      amount: 99000,
      marker: 74,
    ),
  ];
  value['pool_balances'] = [
    {
      'pool': 'transparent',
      'input_zat': 100000,
      'output_zat': 0,
      'net_zat': 100000,
    },
    {'pool': 'orchard', 'input_zat': 0, 'output_zat': 0, 'net_zat': 0},
    {
      'pool': 'ironwood',
      'input_zat': 0,
      'output_zat': 99000,
      'net_zat': -99000,
    },
  ];
  value['fee_zat'] = 1000;
  value['conventional_fee_zat'] = 1000;
  value['external_payment_zat'] = 0;
  value['external_debit_zat'] = 1000;
  value['required_signatures'] = [
    {'pool': 'transparent', 'action_index': 0},
  ];
  value['action_counts'] = [
    {'pool': 'transparent', 'actions': 1},
    {'pool': 'orchard', 'actions': 0},
    {'pool': 'ironwood', 'actions': 1},
  ];
  value['resource_usage'] = {
    'signer_pczt_bytes': 2048,
    'total_actions': 2,
    'required_signatures': 1,
    'review_cbor_bytes': 1024,
  };
  return value;
}

Map<String, dynamic> _copy(Map<String, dynamic> value) =>
    jsonDecode(jsonEncode(value)) as Map<String, dynamic>;

Matcher get _invalidReview => throwsA(
  isA<FormatException>().having(
    (error) => error.message,
    'message',
    'Invalid spend review',
  ),
);

void main() {
  test(
    'a version 7 payment carries Quantum-Safe outputs, and only it does',
    () {
      final review = spendReviewFixture('quantum-safe');
      expect(review.transactionVersion, 7);
      final quantumSafe = review.outputs
          .where(
            (output) => output.receiverKind == SpendReceiverKind.quantumSafe,
          )
          .toList();
      expect(quantumSafe.map((output) => output.role), [
        SpendOutputRole.externalPayment,
        SpendOutputRole.claimedOwnPayment,
      ]);
      expect(
        quantumSafe.every(
          (output) =>
              output.pool == SpendPool.transparent &&
              output.addressKind == SpendAddressKind.quantumSafe &&
              output.receiver.length == 32,
        ),
        isTrue,
      );
      // A claimed own key is unproven at review, so it counts as leaving.
      expect(review.externalDebitZat, 300000 + 200000 + 10000);

      final version6 = spendReviewFields('quantum-safe')
        ..['transaction_version'] = 6;
      expect(
        () => SpendReview.fromVerifiedFacts(version6),
        throwsFormatException,
      );
      final undercounted = spendReviewFields('quantum-safe')
        ..['external_debit_zat'] = 300000 + 10000;
      expect(
        () => SpendReview.fromVerifiedFacts(undercounted),
        throwsFormatException,
      );
      final shieldedClaim = spendReviewFields('quantum-safe');
      ((shieldedClaim['outputs'] as List)[2] as Map)['role'] =
          'claimed_own_payment';
      expect(
        () => SpendReview.fromVerifiedFacts(shieldedClaim),
        throwsFormatException,
      );
      final wrongReceiver = spendReviewFields('quantum-safe');
      ((wrongReceiver['outputs'] as List)[0] as Map)['receiver'] =
          List<int>.filled(25, 1);
      expect(
        () => SpendReview.fromVerifiedFacts(wrongReceiver),
        throwsFormatException,
      );
    },
  );

  test('Orchard cannot gain value from Ironwood even without Sapling', () {
    final value = _review();
    (value['outputs'] as List)[1]['amount_zat'] = 700;
    (value['outputs'] as List)[2]['amount_zat'] = 500;
    (value['pool_balances'] as List)[0]['output_zat'] = 1100;
    (value['pool_balances'] as List)[0]['net_zat'] = -100;
    (value['pool_balances'] as List)[1]['output_zat'] = 500;
    (value['pool_balances'] as List)[1]['net_zat'] = 200;
    value['external_payment_zat'] = 900;
    expect(() => SpendReview.fromVerifiedFacts(value), throwsFormatException);
  });
  test(
    'strict spend and payment member facts reject unknown consensus branches',
    () {
      for (final schema in [2, 1]) {
        final baseline = _review();
        if (schema == 1) {
          baseline['schema_version'] = 1;
          baseline['transparent_inputs'] = <Object>[];
        }
        expect(
          SpendReview.fromVerifiedFacts(baseline).consensusBranchId,
          0x37a5165b,
        );
        final nu7 = _copy(baseline)..['consensus_branch_id'] = 0x77190ad9;
        expect(
          SpendReview.fromVerifiedFacts(nu7).consensusBranchId,
          0x77190ad9,
        );
        for (final branch in [
          null,
          0,
          -1,
          0x5437f330,
          0x01020304,
          0xffffffff,
          0x77190ad9.toDouble(),
          true,
        ]) {
          final invalid = _copy(baseline)..['consensus_branch_id'] = branch;
          expect(() => SpendReview.fromVerifiedFacts(invalid), _invalidReview);
        }
      }
    },
  );

  test('normalized inputs require a known address source without fallback', () {
    for (final bad in [null, '', 'oneTime', 1]) {
      final value = _review();
      final input = (value['inputs'] as List).first as Map<String, dynamic>;
      if (bad == null) {
        input.remove('address_source');
      } else {
        input['address_source'] = bad;
      }
      expect(() => SpendReview.fromVerifiedFacts(value), _invalidReview);
    }
    final unsupportedPool = _review();
    (unsupportedPool['inputs'] as List).first['address_source'] = 'one_time';
    expect(
      () => SpendReview.fromVerifiedFacts(unsupportedPool),
      _invalidReview,
    );
    final value = _review();
    (value['inputs'] as List).last['address_source'] = 'refund';
    expect(
      SpendReview.fromVerifiedFacts(value).inputs.last.addressSource,
      SpendInputAddressSource.refund,
    );
  });

  test('parses and freezes normalized verified facts', () {
    final json = _review();
    final review = SpendReview.fromVerifiedFacts(json);

    expect(review.schemaVersion, 2);
    expect(review.network, SpendNetwork.testnet);
    expect(review.transactionVersion, 6);
    expect(review.scope, isA<SingleSpendScope>());
    expect(review.inputs, hasLength(3));
    expect(review.outputs, hasLength(3));
    expect(review.payments, hasLength(2));
    expect(review.internalOutputs, hasLength(1));
    expect(review.actionCounts.map((count) => count.pool), [
      SpendPool.transparent,
      SpendPool.orchard,
      SpendPool.ironwood,
    ]);
    expect(review.feeZat, 100);
    expect(review.conventionalFeeZat, 100);
    expect(review.feeOverpayZat, 0);
    expect(review.changeIndexUnusual, isFalse);
    expect(review.resourceUsage.reviewCborBytes, 2048);
    expect(review.externalPaymentZat, 1100);
    expect(review.externalDebitZat, 500);
    expect(review.outputs.first.memo?.displayText, 'hello');
    expect(review.outputs.last.pool, SpendPool.ironwood);
    expect(review.outputs.last.receiverKind, SpendReceiverKind.orchard);
    expect(review.outputs.last.addressKind, SpendAddressKind.unified);

    (json['request_id'] as List)[0] = 99;
    ((json['inputs'] as List).first as Map<String, dynamic>)['value_zat'] = 1;
    expect(review.requestId.first, 1);
    expect(review.inputs.first.valueZat, 1000);
    expect(() => review.requestId[0] = 0, throwsUnsupportedError);
    expect(
      () => review.inputs.add(review.inputs.first),
      throwsUnsupportedError,
    );
    expect(() => review.outputs.first.receiver[0] = 0, throwsUnsupportedError);
    expect(
      () => review.outputs.first.memo?.bytes[0] = 0,
      throwsUnsupportedError,
    );
  });

  test(
    'verified recipient order preserves output facts and escaped memo bytes',
    () {
      final facts = _review();
      final outputs = facts['outputs'] as List;
      outputs[0]['memo'] = _textMemo('Second\u202erecipient');
      final review = SpendReview.fromVerifiedFacts(facts);
      expect(review.payments.map((output) => output.amountZat), [400, 700]);
      expect(review.payments.first.memo!.displayText, r'Second\u202erecipient');
      expect(review.payments.first.memo!.hex, hasLength(1024));
      expect(() => review.payments.removeLast(), throwsUnsupportedError);
    },
  );

  test('shielded increase excludes shielded inputs and clamps decreases', () {
    expect(
      SpendReview.fromVerifiedFacts(_shieldingReview())
          .shieldedValueIncreaseZat,
      99000,
    );
    expect(
      SpendReview.fromVerifiedFacts(_review()).shieldedValueIncreaseZat,
      0,
    );
  });

  test('requires a native boolean for unusual change index', () {
    final unusual = _review()..['change_index_unusual'] = true;
    expect(SpendReview.fromVerifiedFacts(unusual).changeIndexUnusual, isTrue);
    for (final bad in [null, 0, 1, 'false', <Object>[]]) {
      final invalid = _review()..['change_index_unusual'] = bad;
      expect(() => SpendReview.fromVerifiedFacts(invalid), _invalidReview);
    }
    final missing = _review()..remove('change_index_unusual');
    expect(() => SpendReview.fromVerifiedFacts(missing), _invalidReview);
  });

  test('requires canonical typed opaque zero-output facts', () {
    final parsed = SpendReview.fromVerifiedFacts(_reviewWithOpaqueZero());
    expect(parsed.opaqueZeroOutputs, hasLength(1));
    expect(parsed.opaqueZeroOutputs.single.pool, SpendPool.orchard);
    expect(parsed.opaqueZeroOutputs.single.count, 1);

    final missing = _review()..remove('opaque_zero_outputs');
    expect(() => SpendReview.fromVerifiedFacts(missing), _invalidReview);
    for (final bad in [null, false, <String, Object>{}, 'orchard']) {
      final invalid = _review()..['opaque_zero_outputs'] = bad;
      expect(() => SpendReview.fromVerifiedFacts(invalid), _invalidReview);
    }
    for (final entry in [
      {'pool': 'transparent', 'count': 1},
      {'pool': 'orchard', 'count': 0},
      {'pool': 'orchard', 'count': -1},
      {'pool': 'orchard', 'count': 1, 'address': 'invented'},
    ]) {
      final invalid = _review()..['opaque_zero_outputs'] = [entry];
      expect(() => SpendReview.fromVerifiedFacts(invalid), _invalidReview);
    }
    final duplicate = _review()
      ..['opaque_zero_outputs'] = [
        {'pool': 'orchard', 'count': 1},
        {'pool': 'orchard', 'count': 1},
      ];
    expect(() => SpendReview.fromVerifiedFacts(duplicate), _invalidReview);
    final reversed = _review()
      ..['opaque_zero_outputs'] = [
        {'pool': 'ironwood', 'count': 1},
        {'pool': 'orchard', 'count': 1},
      ];
    expect(() => SpendReview.fromVerifiedFacts(reversed), _invalidReview);
  });

  testWidgets('shows one bounded opaque zero-output block per pool fact', (
    tester,
  ) async {
    final review = SpendReview.fromVerifiedFacts(_reviewWithOpaqueZero());
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(child: SpendReviewBody(review: review)),
        ),
      ),
    );
    await tester.pump();

    expect(find.text(ScreenCopy.zeroValueShieldedOutput), findsOneWidget);
    expect(find.text(ScreenCopy.opaqueZeroOutputDetail), findsOneWidget);
    expect(find.text('1 · Orchard'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('opaque-zero-output-orchard')),
      findsOneWidget,
    );
    expect(find.textContaining('No memo'), findsNothing);
  });

  testWidgets(
    'details retain values without the native unusual-change warning',
    (tester) async {
      final review = SpendReview.fromVerifiedFacts(
        _review()..['change_index_unusual'] = true,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(child: SpendReviewBody(review: review)),
          ),
        ),
      );
      await tester.pump();

      expect(review.changeIndexUnusual, isTrue);
      expect(find.byType(ChangeIndexUnusualWarning), findsNothing);
      expect(find.text(ScreenCopy.changeIndexUnusualWarning), findsNothing);
      expect(
        find.byKey(const ValueKey('review-legend-swatch-Back to you')),
        findsOneWidget,
      );
    },
  );

  testWidgets('details suppress the native candidate warning', (tester) async {
    final review = SpendReview.fromVerifiedFacts(
      _review()..['change_index_unusual'] = true,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(child: SpendReviewBody(review: review)),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(ChangeIndexUnusualWarning), findsNothing);
  });

  testWidgets(
    'member details retain the total and omit change-index warnings',
    (tester) async {
      final value = _review()..['change_index_unusual'] = true;
      ((value['outputs'] as List)[2] as Map)['role'] = 'owned_internal';
      value['external_payment_zat'] = 400;
      value['external_debit_zat'] = 500;
      final review = SpendReview.fromVerifiedFacts(value);
      final outputs = verifiedSpendOutputs(
        review,
        AccountDisplayName.defaultAccount0,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  SpendRetainedSummary(outputs: outputs),
                  SpendReviewDetails(review: review, outputs: outputs),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(ChangeIndexUnusualWarning), findsNothing);
      expect(find.text(ScreenCopy.change), findsNWidgets(2));
      for (final index in [1, 2]) {
        expect(
          find.descendant(
            of: find.byKey(ValueKey('verified-value-output-detail-$index')),
            matching: find.byType(ChangeIndexUnusualWarning),
          ),
          findsNothing,
        );
      }
    },
  );

  testWidgets('zero external output stays in the first review and details', (
    tester,
  ) async {
    final value = _review();
    final zero = (value['outputs'] as List).first as Map<String, dynamic>;
    zero['amount_zat'] = 0;
    final orchardBalance = (value['pool_balances'] as List).first as Map;
    orchardBalance['output_zat'] = 500;
    orchardBalance['net_zat'] = 500;
    value['fee_zat'] = 500;
    value['conventional_fee_zat'] = 500;
    value['external_payment_zat'] = 700;
    value['external_debit_zat'] = 500;
    final review = SpendReview.fromVerifiedFacts(value);
    final outputs = verifiedSpendOutputs(
      review,
      AccountDisplayName.defaultAccount0,
    );

    expect(review.payments, hasLength(2));
    final zeroPayment = review.payments.singleWhere(
      (output) => output.amountZat == 0,
    );
    final positivePayment = review.payments.singleWhere(
      (output) => output.amountZat == 700,
    );
    expect(zeroPayment.role, SpendOutputRole.externalPayment);
    expect(zeroPayment.memo?.displayText, 'hello');
    expect(
      review.outputs.where((output) => output.amountZat == 0),
      hasLength(1),
    );
    expect(outputs.where((output) => output.amountZat == 0), hasLength(1));
    expect(review.orchardToIronwoodOutput, isNull);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: VaultIdentityScope(
              name: 'Vault 1',
              shortId: null,
              child: SigningIntentReview(
                amountZat: review.externalPaymentZat,
                action: ScreenCopy.youSend,
                accountName: AccountDisplayName.defaultAccount0,
                review: review,
                detailsContent: const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is VaultChunkedValue && widget.value == zeroPayment.address,
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is VaultChunkedValue &&
            widget.value == positivePayment.address,
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('verified-recipient-card-0')),
        matching: find.byWidgetPredicate(
          (widget) => widget is VaultAmountText && widget.amount == 0,
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('verified-recipient-card-0')),
        matching: find.text('hello'),
      ),
      findsOneWidget,
    );
    expect(find.text(ScreenCopy.staysInWallet), findsNothing);
    expect(find.text(ScreenCopy.movedWithinWallet), findsNothing);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is CurrentReviewActionAmount && widget.amountZat == 700,
      ),
      findsOneWidget,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: SpendReviewDetails(
              review: review,
              outputs: outputs,
              singleSendAccountLabel:
                  AccountDisplayName.defaultAccount0.signingLabel,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(SpendRecipientSummary), findsOneWidget);
    expect(
      find.byKey(const ValueKey('zero-value-output-memo-0')),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is VaultChunkedValue && widget.value == zero['address'],
      ),
      findsOneWidget,
    );
  });

  test('keeps self payment in Amount but out of external debit', () {
    final review = SpendReview.fromVerifiedFacts(_review());

    expect(review.payments.map((output) => output.role), [
      SpendOutputRole.externalPayment,
      SpendOutputRole.ownedExternalPayment,
    ]);
    expect(review.externalPaymentZat, 400 + 700);
    expect(review.externalDebitZat, 400 + review.feeZat);
    expect(review.internalOutputs.single.amountZat, 500);
  });

  test('keeps TEX outputs unavailable to schema-2 reviews', () {
    final baseline = _review();
    final payment = (baseline['outputs'] as List).first as Map<String, dynamic>;
    payment
      ..['pool'] = 'transparent'
      ..['address_kind'] = 'transparent'
      ..['receiver_kind'] = 'transparent'
      ..['address'] = 'tmTestExternalTransparentAddress'
      ..['receiver'] = _bytes(40, 25)
      ..['memo'] = null
      ..['memo_kind'] = 'none';
    final orchardBalance =
        (baseline['pool_balances'] as List).first as Map<String, dynamic>;
    orchardBalance
      ..['output_zat'] = 500
      ..['net_zat'] = 500;
    final transparentBalance =
        (baseline['pool_balances'] as List).last as Map<String, dynamic>;
    transparentBalance
      ..['output_zat'] = 400
      ..['net_zat'] = -400;
    ((baseline['action_counts'] as List).first
            as Map<String, dynamic>)['actions'] =
        1;
    (baseline['resource_usage'] as Map<String, dynamic>)['total_actions'] = 4;

    final parsed = SpendReview.fromVerifiedFacts(baseline);
    expect(parsed.payments.first.pool, SpendPool.transparent);
    expect(parsed.payments.first.addressKind, SpendAddressKind.transparent);

    final tex = _copy(baseline);
    final texPayment = (tex['outputs'] as List).first as Map<String, dynamic>;
    texPayment['address'] = 'textest1qszqgpqyqszqgpqyqszqgpqyqszqgpqyeujf00';
    expect(
      SpendReview.fromVerifiedFacts(tex).payments.first.addressKind,
      SpendAddressKind.transparent,
    );
    texPayment['address_kind'] = 'tex';

    expect(() => SpendReview.fromVerifiedFacts(tex), _invalidReview);
  });

  test('rejects Sapling facts even when they are empty', () {
    final withBalance = _review();
    (withBalance['pool_balances'] as List).add({
      'pool': 'sapling',
      'input_zat': 0,
      'output_zat': 0,
      'net_zat': 0,
    });
    expect(() => SpendReview.fromVerifiedFacts(withBalance), _invalidReview);

    final withActions = _review();
    (withActions['action_counts'] as List).add({
      'pool': 'sapling',
      'actions': 0,
    });
    expect(() => SpendReview.fromVerifiedFacts(withActions), _invalidReview);
  });

  test('preserves complete zero facts outside monetary output projections', () {
    final noChange = _review();
    (noChange['outputs'] as List).removeAt(1);
    final orchardBalance = (noChange['pool_balances'] as List).first as Map;
    orchardBalance['output_zat'] = 400;
    orchardBalance['net_zat'] = 600;
    noChange['fee_zat'] = 600;
    noChange['conventional_fee_zat'] = 600;
    noChange['external_debit_zat'] = 1000;
    expect(SpendReview.fromVerifiedFacts(noChange).internalOutputs, isEmpty);

    final verifiedZero = _review();
    ((verifiedZero['outputs'] as List)[1] as Map)['amount_zat'] = 0;
    final zeroOrchardBalance =
        (verifiedZero['pool_balances'] as List).first as Map;
    zeroOrchardBalance['output_zat'] = 400;
    zeroOrchardBalance['net_zat'] = 600;
    verifiedZero['fee_zat'] = 600;
    verifiedZero['conventional_fee_zat'] = 600;
    verifiedZero['external_debit_zat'] = 1000;
    final parsedZero = SpendReview.fromVerifiedFacts(verifiedZero);
    expect(parsedZero.internalOutputs, isEmpty);
    final completeZero = parsedZero.outputs.singleWhere(
      (output) => output.amountZat == 0,
    );
    expect(completeZero.role, SpendOutputRole.ownedInternal);
    expect(completeZero.address, isNotEmpty);
    expect(completeZero.memo, isNotNull);
    expect(
      verifiedSpendOutputs(
        parsedZero,
        AccountDisplayName.defaultAccount0,
      ).where((output) => output.amountZat == 0),
      hasLength(1),
    );

    final multiple = _review();
    ((multiple['outputs'] as List)[2] as Map)['role'] = 'owned_internal';
    multiple['external_payment_zat'] = 400;
    multiple['external_debit_zat'] = 500;
    final parsed = SpendReview.fromVerifiedFacts(multiple);
    expect(parsed.internalOutputs, hasLength(2));
    expect(parsed.internalOutputs.map((output) => output.pool), [
      SpendPool.orchard,
      SpendPool.ironwood,
    ]);

    final saplingOutput = _review();
    (saplingOutput['outputs'] as List).add(
      _output(
        pool: 'sapling',
        index: 0,
        role: 'external_payment',
        amount: 50,
        marker: 61,
        addressKind: 'sapling',
        receiverKind: 'sapling',
      ),
    );
    expect(() => SpendReview.fromVerifiedFacts(saplingOutput), _invalidReview);
  });

  test(
    'required unsigned zero spends stay required while dummy spends do not',
    () {
      final json = _review();
      final zero = (json['inputs'] as List)[1] as Map<String, dynamic>;
      zero['authorization'] = 'required';
      (json['required_signatures'] as List).insert(1, {
        'pool': 'orchard',
        'action_index': 1,
      });
      (json['resource_usage'] as Map)['required_signatures'] = 3;

      final review = SpendReview.fromVerifiedFacts(json);
      expect(review.inputs[1].valueZat, 0);
      expect(review.inputs[1].authorization, SpendInputAuthorization.required);
      expect(review.requiredSignatures, hasLength(3));

      final invalid = _review();
      ((invalid['inputs'] as List)[1] as Map)['value_zat'] = 1;
      expect(() => SpendReview.fromVerifiedFacts(invalid), _invalidReview);
    },
  );

  test(
    'accepts the real 17-input shape without recipient-count assumptions',
    () {
      final json = _review();
      final inputs = <Map<String, dynamic>>[
        for (var index = 0; index < 17; index++)
          _input(
            pool: 'orchard',
            index: index,
            value: index == 0 ? 1700 : 0,
            marker: 70 + index,
            authorization: index == 0 ? 'required' : 'preauthorized_dummy',
          ),
      ];
      json['inputs'] = inputs;
      json['action_counts'] = [
        {'pool': 'transparent', 'actions': 0},
        {'pool': 'orchard', 'actions': 17},
        {'pool': 'ironwood', 'actions': 0},
      ];
      json['outputs'] = [
        _output(
          pool: 'orchard',
          index: 0,
          role: 'external_payment',
          amount: 1600,
          marker: 100,
        ),
      ];
      json['pool_balances'] = [
        {
          'pool': 'orchard',
          'input_zat': 1700,
          'output_zat': 1600,
          'net_zat': 100,
        },
        {'pool': 'ironwood', 'input_zat': 0, 'output_zat': 0, 'net_zat': 0},
        {'pool': 'transparent', 'input_zat': 0, 'output_zat': 0, 'net_zat': 0},
      ];
      json['external_payment_zat'] = 1600;
      json['external_debit_zat'] = 1700;
      json['required_signatures'] = [
        {'pool': 'orchard', 'action_index': 0},
      ];
      json['resource_usage'] = {
        'signer_pczt_bytes': 65536,
        'total_actions': 17,
        'required_signatures': 1,
        'review_cbor_bytes': 8192,
      };

      final review = SpendReview.fromVerifiedFacts(json);
      expect(review.inputs, hasLength(17));
      expect(review.payments, hasLength(1));
      expect(review.internalOutputs, isEmpty);
    },
  );

  test(
    'preserves dependent authority and requires its exact verified bindings',
    () {
      final json = _review();
      json['scope'] = _dependentScope();

      final scope =
          SpendReview.fromVerifiedFacts(json).scope as DependentSpendScope;
      expect(scope.operationId, _bytes(90));
      expect(scope.parentEffectHashes, [_bytes(91), _bytes(92)]);
      expect(scope.stageIndex, 4);
      expect(scope.partIndex, 2);
      expect(scope.scheduledHeight, 3000001);
      expect(scope.targetHeight, 3000010);
      expect(scope.allowedAnchorUpdates, hasLength(2));
      expect(scope.approvalRecordDigest, _bytes(93));
      expect(
        () => scope.parentEffectHashes.add(_bytes(93)),
        throwsUnsupportedError,
      );
      expect(
        () => scope.allowedAnchorUpdates.first.nullifier[0] = 0,
        throwsUnsupportedError,
      );
      expect(() => scope.approvalRecordDigest[0] = 0, throwsUnsupportedError);

      for (final mutate in <void Function(Map<String, dynamic>)>[
        (approved) => approved['approval_record_digest'] = _bytes(0),
        (approved) => (approved['plan'] as Map)['operation_id'] = _bytes(0),
        (approved) => (approved['plan'] as Map)['parent_effect_hashes'] = [],
        (approved) =>
            (approved['plan'] as Map)['approved_effect_hash'] = _bytes(99),
        (approved) =>
            (approved['plan'] as Map)['approved_sighash'] = _bytes(99),
        (approved) => (approved['plan'] as Map)['allowed_anchor_updates'] = [],
        (approved) =>
            ((((approved['plan'] as Map)['allowed_anchor_updates'] as List)
                    .first)
                as Map)['nullifier'] = _bytes(
              99,
            ),
      ]) {
        final invalid = _copy(json);
        final approved = ((invalid['scope'] as Map)['dependent'] as Map)
            .cast<String, dynamic>();
        mutate(approved);
        expect(() => SpendReview.fromVerifiedFacts(invalid), _invalidReview);
      }
    },
  );

  test('V5 facts reject Ironwood and dependent scope independently', () {
    final withIronwood = _review()..['transaction_version'] = 5;
    expect(() => SpendReview.fromVerifiedFacts(withIronwood), _invalidReview);

    final orchardOnly = _review()..['transaction_version'] = 5;
    (orchardOnly['inputs'] as List).removeLast();
    (orchardOnly['outputs'] as List).removeLast();
    (orchardOnly['pool_balances'] as List)[1] = {
      'pool': 'ironwood',
      'input_zat': 0,
      'output_zat': 0,
      'net_zat': 0,
    };
    ((orchardOnly['action_counts'] as List).last as Map)['actions'] = 0;
    (orchardOnly['required_signatures'] as List).removeLast();
    final resource = orchardOnly['resource_usage'] as Map;
    resource['total_actions'] = 2;
    resource['required_signatures'] = 1;
    orchardOnly['external_payment_zat'] = 400;
    expect(SpendReview.fromVerifiedFacts(orchardOnly).transactionVersion, 5);

    orchardOnly['scope'] = _dependentScope();
    final plan =
        ((orchardOnly['scope'] as Map)['dependent'] as Map)['plan'] as Map;
    (plan['allowed_anchor_updates'] as List).removeAt(0);
    expect(() => SpendReview.fromVerifiedFacts(orchardOnly), _invalidReview);
  });

  test('rejects unknown normalized enums numeric tags and extra fields', () {
    for (final mutate in <void Function(Map<String, dynamic>)>[
      (value) => value['schema_version'] = 3,
      (value) => value['network'] = 0,
      (value) => value['network'] = 'regtest',
      (value) => ((value['inputs'] as List).first as Map)['pool'] = 2,
      (value) => ((value['inputs'] as List).first as Map)['pool'] = 'future',
      (value) => ((value['outputs'] as List).first as Map)['role'] = 0,
      (value) => ((value['outputs'] as List).first as Map)['memo_kind'] = 'new',
      (value) => value['unknown'] = true,
      (value) => ((value['resource_usage'] as Map)['unknown'] = 1),
    ]) {
      final invalid = _review();
      mutate(invalid);
      expect(() => SpendReview.fromVerifiedFacts(invalid), _invalidReview);
    }
  });

  test(
    'rejects malformed bytes values totals signatures and resource bounds',
    () {
      const secret = 'secret-payload-must-not-echo';
      for (final mutate in <void Function(Map<String, dynamic>)>[
        (value) => value['request_id'] = _bytes(1, 31),
        (value) => (value['request_digest'] as List)[0] = 256,
        (value) => value['fee_zat'] = -1,
        (value) => value['fee_zat'] = 1.0,
        (value) => value['fee_zat'] = 2100000000000001,
        (value) => value['conventional_fee_zat'] = -1,
        (value) => value['fee_overpay_zat'] = 1.0,
        (value) => value['external_payment_zat'] = 1099,
        (value) => value['external_debit_zat'] = 499,
        (value) =>
            ((value['pool_balances'] as List).first as Map)['net_zat'] = 0,
        (value) =>
            ((value['required_signatures'] as List).first
                    as Map)['action_index'] =
                1,
        (value) => (value['required_signatures'] as List).removeLast(),
        (value) =>
            ((value['inputs'] as List)[1] as Map)['nullifier'] = _bytes(10),
        (value) =>
            ((value['action_counts'] as List).first as Map)['actions'] = 65,
        (value) => (value['action_counts'] as List)[2] = {
          'pool': 'orchard',
          'actions': 1,
        },
        (value) =>
            (value['resource_usage'] as Map)['signer_pczt_bytes'] = 65537,
        (value) => (value['resource_usage'] as Map)['review_cbor_bytes'] = 0,
        (value) =>
            (value['resource_usage'] as Map)['review_cbor_bytes'] = 65537,
        (value) => (value['resource_usage'] as Map)['total_actions'] = 2,
        (value) => (value['resource_usage'] as Map)['required_signatures'] = 1,
        (value) => (value['outputs'] as List).add({
          ...Map<String, dynamic>.from((value['outputs'] as List).first as Map),
          'amount_zat': 0,
        }),
        (value) =>
            ((value['outputs'] as List).first as Map)['address'] = '$secret\n',
      ]) {
        final invalid = _review();
        mutate(invalid);
        try {
          SpendReview.fromVerifiedFacts(invalid);
          fail('accepted malformed review');
        } on FormatException catch (error) {
          expect(error.message, 'Invalid spend review');
          expect(error.toString(), isNot(contains(secret)));
        }
      }
    },
  );

  test(
    'transparent outputs require null memo while shielded memos stay exact',
    () {
      final json = _review();
      (json['outputs'] as List).add({
        'pool': 'transparent',
        'action_index': 0,
        'role': 'external_payment',
        'address_kind': 'transparent',
        'receiver_kind': 'transparent',
        'address': 'tmTestAddress',
        'receiver': _bytes(100, 25),
        'amount_zat': 50,
        'memo': null,
        'memo_kind': 'none',
      });
      ((json['outputs'] as List)[1] as Map)['amount_zat'] = 450;
      final orchard = (json['pool_balances'] as List).first as Map;
      orchard['output_zat'] = 850;
      orchard['net_zat'] = 150;
      final transparentBalance = (json['pool_balances'] as List)[2] as Map;
      transparentBalance['output_zat'] = 50;
      transparentBalance['net_zat'] = -50;
      ((json['action_counts'] as List).first as Map)['actions'] = 1;
      (json['resource_usage'] as Map)['total_actions'] = 4;
      json['external_payment_zat'] = 1150;
      json['external_debit_zat'] = 550;
      final parsed = SpendReview.fromVerifiedFacts(json);
      expect(parsed.outputs.last.memo, isNull);

      final invalidTransparentRole = _copy(json);
      ((invalidTransparentRole['outputs'] as List).last as Map)['role'] =
          'owned_internal';
      expect(
        () => SpendReview.fromVerifiedFacts(invalidTransparentRole),
        _invalidReview,
      );

      final invalidZeroOutput = _copy(json);
      ((invalidZeroOutput['outputs'] as List).last as Map)['amount_zat'] = 0;
      expect(
        () => SpendReview.fromVerifiedFacts(invalidZeroOutput),
        _invalidReview,
      );

      final invalidTransparent = _copy(json);
      final transparent =
          (invalidTransparent['outputs'] as List).last as Map<String, dynamic>;
      transparent['memo'] = _emptyMemo();
      transparent['memo_kind'] = 'empty';
      expect(
        () => SpendReview.fromVerifiedFacts(invalidTransparent),
        _invalidReview,
      );

      final invalidShielded = _review();
      final shielded =
          (invalidShielded['outputs'] as List).first as Map<String, dynamic>;
      shielded['memo'] = null;
      shielded['memo_kind'] = 'none';
      expect(
        () => SpendReview.fromVerifiedFacts(invalidShielded),
        _invalidReview,
      );
    },
  );
}
