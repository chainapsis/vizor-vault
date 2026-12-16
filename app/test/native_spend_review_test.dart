import 'package:vizor_vault/core/copy/model_copy.dart';

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/native_spend_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/core/review/review_projection_failure.dart';

import 'support/independent_adapter_fixtures.dart';

// Standalone display input. Round tests use a separate Rust producer capture.
final String _fixtureSource = File('../fixtures/app/spend_v2_review.json')
    .readAsStringSync();

Map<String, dynamic> _fixture() =>
    jsonDecode(_fixtureSource) as Map<String, dynamic>;

List<int> _hex(String value) => [
  for (var index = 0; index < value.length; index += 2)
    int.parse(value.substring(index, index + 2), radix: 16),
];

NativeSpendReviewIdentity _identity(
  Map<String, dynamic> value, {
  List<int>? requestId,
}) => NativeSpendReviewIdentity(
  requestId: requestId ?? _hex(value['request_id'] as String),
  requestDigest: _hex(value['request_digest'] as String),
  accountCommitment: _hex(value['account_commitment'] as String),
  reviewHash: _hex(value['review_hash'] as String),
  effectHash: _hex(value['effect_hash'] as String),
  shieldedSighash: _hex(value['shielded_sighash'] as String),
);

Map<String, dynamic> _requiredInput(Map<String, dynamic> value) =>
    (value['inputs'] as List).cast<Map<String, dynamic>>().singleWhere(
      (input) => input['authorization'] == 'required',
    );

Map<String, dynamic> _dummyInput(Map<String, dynamic> value) =>
    (value['inputs'] as List).cast<Map<String, dynamic>>().singleWhere(
      (input) => input['authorization'] == 'preauthorized_dummy',
    );

Map<String, dynamic> _copyFixture() =>
    jsonDecode(_fixtureSource) as Map<String, dynamic>;

Map<String, dynamic> _ownedTransparentRoundMember() {
  final value = firstPaymentMember('batch-review.json');
  _requiredInput(value)['value_zat'] = 100000;
  value['outputs'] = [
    {
      'pool': 'transparent',
      'action_index': 0,
      'role': 'owned_internal',
      'address_kind': 'transparent',
      'receiver_kind': 'transparent',
      'address': 'tmTestOwnedEphemeralAddress',
      'receiver_hex': '76a914${List.filled(20, '11').join()}88ac',
      'amount_zat': 85000,
      'memo_hex': null,
      'memo_kind': 'none',
    },
  ];
  value['pool_balances'] = [
    {
      'pool': 'transparent',
      'input_zat': 0,
      'output_zat': 85000,
      'net_zat': -85000,
    },
    {'pool': 'orchard', 'input_zat': 0, 'output_zat': 0, 'net_zat': 0},
    {
      'pool': 'ironwood',
      'input_zat': 100000,
      'output_zat': 0,
      'net_zat': 100000,
    },
  ];
  value['fee_zat'] = 15000;
  value['conventional_fee_zat'] = 15000;
  value['external_payment_zat'] = 0;
  value['external_debit_zat'] = 15000;
  value['action_counts'] = [
    {'pool': 'transparent', 'actions': 1},
    {'pool': 'orchard', 'actions': 0},
    {'pool': 'ironwood', 'actions': 2},
  ];
  (value['resource_usage'] as Map<String, dynamic>)['total_actions'] = 3;
  return value;
}

Matcher get _invalidReview => throwsA(
  isA<FormatException>().having(
    (error) => error.message,
    'message',
    'Invalid native spend review',
  ),
);

void main() {
  test('payment members reject standalone and retired schema numbers', () {
    final member = firstPaymentMember('batch-review.json');
    expect(member['schema_version'], 1);
    for (final schema in [2, 3]) {
      expect(
        () => NativeSpendReview.decodeRoundMemberJson(
          jsonEncode({...member, 'schema_version': schema}),
          identity: _identity(member),
        ),
        throwsA(
          isA<ReviewProjectionFailure>().having(
            (failure) => failure.reason,
            'reason',
            ReviewProjectionFailureReason.memberSchema,
          ),
        ),
      );
    }
  });

  for (final schema in [2, 1]) {
    NativeSpendReview decodeSource(Map<String, dynamic> native) => schema == 2
        ? NativeSpendReview.decodeJson(
            jsonEncode(native),
            identity: _identity(native),
          )
        : NativeSpendReview.decodeRoundMemberJson(
            jsonEncode(native),
            identity: _identity(native),
          );
    Map<String, dynamic> sourceFixture() =>
        schema == 2 ? _fixture() : firstPaymentMember('batch-review.json');

    test('schema-$schema retains every native-verified address source', () {
      for (final source in {
        'standard': SpendInputAddressSource.standard,
        'one_time': SpendInputAddressSource.oneTime,
        'refund': SpendInputAddressSource.refund,
      }.entries) {
        final native = sourceFixture();
        _requiredInput(native)['address_source'] = source.key;
        final decoded = decodeSource(native).review;
        expect(
          decoded.inputs
              .singleWhere(
                (input) =>
                    input.authorization == SpendInputAuthorization.required,
              )
              .addressSource,
          source.value,
        );
        expect(decoded.feeZat, native['fee_zat']);
        expect(decoded.externalPaymentZat, native['external_payment_zat']);
      }
    });
    test(
      'schema-$schema rejects missing unknown and extra address-source fields',
      () {
        for (final bad in [null, '', 'ONE_TIME', 'future', 0, true]) {
          final native = sourceFixture();
          final input = _requiredInput(native);
          if (bad == null) {
            input.remove('address_source');
          } else {
            input['address_source'] = bad;
          }
          expect(() => decodeSource(native), _invalidReview);
        }
        final nonIronwood = sourceFixture();
        _requiredInput(nonIronwood)['pool'] = 'orchard';
        _requiredInput(nonIronwood)['address_source'] = 'one_time';
        expect(() => decodeSource(nonIronwood), _invalidReview);
        final extra = sourceFixture();
        _requiredInput(extra)['user_index'] = 1;
        expect(() => decodeSource(extra), _invalidReview);
        final dummy = sourceFixture();
        _dummyInput(dummy)['address_source'] = 'one_time';
        expect(() => decodeSource(dummy), _invalidReview);
      },
    );
  }

  test('schema-1 accepts a verified owned transparent output without downgrading it', () {
    final member = _ownedTransparentRoundMember();
    final decoded = NativeSpendReview.decodeRoundMemberJson(
      jsonEncode(member),
      identity: _identity(member),
    );

    expect(decoded.review.schemaVersion, 1);
    expect(decoded.review.payments, isEmpty);
    expect(decoded.review.internalOutputs, hasLength(1));
    final output = decoded.review.internalOutputs.single;
    expect(output.pool, SpendPool.transparent);
    expect(output.role, SpendOutputRole.ownedInternal);
    expect(output.addressKind, SpendAddressKind.transparent);
    expect(output.receiverKind, SpendReceiverKind.transparent);
    expect(output.amountZat, 85000);
    expect(decoded.review.externalPaymentZat, 0);
    expect(decoded.review.externalDebitZat, 15000);
  });

  test('owned transparent output remains schema-1-only and rejects receiver or pool downgrade', () {
    final schema2 = _ownedTransparentRoundMember()
      ..['schema_version'] = 2
      ..remove('transparent_inputs');
    expect(
      () => NativeSpendReview.decodeJson(
        jsonEncode(schema2),
        identity: _identity(schema2),
      ),
      _invalidReview,
    );

    for (final mutate in <void Function(Map<String, dynamic>)>[
      (output) => output['receiver_kind'] = 'orchard',
      (output) => output['address_kind'] = 'unified',
      (output) => output['pool'] = 'sapling',
    ]) {
      final member = _ownedTransparentRoundMember();
      final output = (member['outputs'] as List).single as Map<String, dynamic>;
      mutate(output);
      expect(
        () => NativeSpendReview.decodeRoundMemberJson(
          jsonEncode(member),
          identity: _identity(member),
        ),
        _invalidReview,
      );
    }
  });

  test('decodes the standalone display fixture into the shared model', () {
    final native = _fixture();
    final identity = _identity(native);
    final decoded = NativeSpendReview.decodeJson(
      _fixtureSource,
      identity: identity,
    );

    expect(decoded.identity, same(identity));
    expect(decoded.reviewHash, _hex(native['review_hash'] as String));
    expect(decoded.review.schemaVersion, 2);
    expect(decoded.review.network, SpendNetwork.testnet);
    expect(decoded.review.scope, isA<SingleSpendScope>());
    expect(decoded.review.inputs, hasLength(2));
    expect(decoded.review.inputs.first.pool, SpendPool.ironwood);
    expect(
      decoded.review.inputs
          .singleWhere((input) => input.valueZat == 0)
          .authorization,
      SpendInputAuthorization.preauthorizedDummy,
    );
    expect(decoded.review.outputs, hasLength(2));
    expect(decoded.review.payments.single.amountZat, 200000);
    expect(decoded.review.internalOutputs.single.amountZat, 790000);
    expect(
      decoded.review.outputs.first.memo?.displayText,
      'Seal G1 synthetic external memo',
    );
    expect(decoded.review.feeZat, 10000);
    expect(decoded.review.externalDebitZat, 210000);
    expect(decoded.review.resourceUsage.signerPcztBytes, 1346);
  });

  test('identity and decoded byte fields are deep immutable copies', () {
    final native = _fixture();
    final mutableRequestId = _hex(native['request_id'] as String);
    final identity = _identity(native, requestId: mutableRequestId);
    mutableRequestId[0] = 0;

    final decoded = NativeSpendReview.decodeJson(
      _fixtureSource,
      identity: identity,
    );
    expect(identity.requestId.first, 0x51);
    expect(() => identity.requestId[0] = 0, throwsUnsupportedError);
    expect(() => identity.reviewHash[0] = 0, throwsUnsupportedError);
    expect(() => decoded.reviewHash[0] = 0, throwsUnsupportedError);
    expect(
      () => decoded.review.inputs.first.nullifier[0] = 0,
      throwsUnsupportedError,
    );
    expect(
      () => decoded.review.outputs.first.receiver[0] = 0,
      throwsUnsupportedError,
    );
    expect(
      () => decoded.review.outputs.first.memo?.bytes[0] = 0,
      throwsUnsupportedError,
    );
  });

  test('requires exact top-level, scope, and nested keys', () {
    final identity = _identity(_fixture());
    final variants = <Map<String, dynamic>>[];

    var value = _copyFixture()..['unexpected'] = false;
    variants.add(value);
    value = _copyFixture()..remove('fee_zat');
    variants.add(value);
    value = _copyFixture()..['scope'] = 'single';
    variants.add(value);
    value = _copyFixture()..['scope'] = {'kind': 'dependent'};
    variants.add(value);
    value = _copyFixture()..['scope'] = {'kind': 'single', 'unexpected': false};
    variants.add(value);
    value = _copyFixture();
    ((value['inputs'] as List).first as Map<String, dynamic>)['unexpected'] = 0;
    variants.add(value);
    value = _copyFixture();
    ((value['outputs'] as List).first as Map<String, dynamic>)['unexpected'] =
        0;
    variants.add(value);
    value = _copyFixture();
    (value['resource_usage'] as Map<String, dynamic>)['unexpected'] = 0;
    variants.add(value);
    value = _copyFixture();
    ((value['pool_balances'] as List).first
            as Map<String, dynamic>)['unexpected'] =
        0;
    variants.add(value);

    for (var index = 0; index < variants.length; index++) {
      final malformed = variants[index];
      expect(
        () => NativeSpendReview.decodeJson(
          jsonEncode(malformed),
          identity: identity,
        ),
        _invalidReview,
        reason: 'key-shape variant $index',
      );
    }
  });

  test('rejects fallback encodings, uppercase hex, and enum aliases', () {
    final identity = _identity(_fixture());
    final variants = <Map<String, dynamic>>[];

    var value = _copyFixture()..['scope'] = {'Single': <String, dynamic>{}};
    variants.add(value);
    value = _copyFixture()..['request_id'] = List<int>.filled(32, 0x51);
    variants.add(value);
    value = _copyFixture();
    value['review_hash'] = (value['review_hash'] as String).toUpperCase();
    variants.add(value);
    value = _copyFixture()..['network'] = 1;
    variants.add(value);
    value = _copyFixture();
    ((value['inputs'] as List).first as Map<String, dynamic>)['pool'] =
        'Ironwood';
    variants.add(value);
    value = _copyFixture();
    ((value['inputs'] as List).last as Map<String, dynamic>)['authorization'] =
        'preauthorizedDummy';
    variants.add(value);
    value = _copyFixture();
    final output = (value['outputs'] as List).first as Map<String, dynamic>;
    output['receiver'] = _hex(output.remove('receiver_hex') as String);
    variants.add(value);
    value = _copyFixture();
    final memoOutput = (value['outputs'] as List).first as Map<String, dynamic>;
    memoOutput['memo'] = _hex(memoOutput.remove('memo_hex') as String);
    variants.add(value);

    for (var index = 0; index < variants.length; index++) {
      final malformed = variants[index];
      expect(
        () => NativeSpendReview.decodeJson(
          jsonEncode(malformed),
          identity: identity,
        ),
        _invalidReview,
        reason: 'fallback variant $index',
      );
    }
  });

  test('requires every embedded identity to match the native identity', () {
    final identity = _identity(_fixture());
    for (final field in const [
      'request_id',
      'request_digest',
      'account_commitment',
      'review_hash',
      'effect_hash',
      'shielded_sighash',
    ]) {
      final native = _copyFixture();
      final original = native[field] as String;
      native[field] =
          '${original.startsWith('0') ? '1' : '0'}${original.substring(1)}';
      expect(
        () => NativeSpendReview.decodeJson(
          jsonEncode(native),
          identity: identity,
        ),
        _invalidReview,
        reason: field,
      );
    }
  });

  test('enforces the native UTF-8 JSON byte cap exactly', () {
    const maximum = 128 * 1024;
    final identity = _identity(_fixture());
    final atLimit = _fixtureSource.padRight(maximum, ' ');
    expect(utf8.encode(atLimit), hasLength(maximum));
    expect(
      NativeSpendReview.decodeJson(atLimit, identity: identity).review.feeZat,
      10000,
    );
    expect(
      () => NativeSpendReview.decodeJson('$atLimit ', identity: identity),
      _invalidReview,
    );
    expect(
      () => NativeSpendReview.decodeJson('', identity: identity),
      _invalidReview,
    );
  });

  test('errors never echo native review payloads', () {
    final native = _fixture();
    final address =
        ((native['outputs'] as List).first as Map)['address'] as String;
    native['review_hash'] = 'not-hex-$address';

    try {
      NativeSpendReview.decodeJson(
        jsonEncode(native),
        identity: _identity(_fixture()),
      );
      fail('Expected malformed native review');
    } on FormatException catch (error) {
      expect(error.message, 'Invalid native spend review');
      expect(error.toString(), isNot(contains(address)));
    }
  });

  test('identity rejects malformed bytes without echoing them', () {
    expect(
      () => NativeSpendReviewIdentity(
        requestId: List<int>.filled(31, 1),
        requestDigest: List<int>.filled(32, 2),
        accountCommitment: List<int>.filled(32, 3),
        reviewHash: List<int>.filled(32, 4),
        effectHash: List<int>.filled(32, 5),
        shieldedSighash: List<int>.filled(32, 6),
      ),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          'Invalid native spend identity',
        ),
      ),
    );
  });
}
