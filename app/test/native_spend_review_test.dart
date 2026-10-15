import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/native_spend_review.dart';
import 'package:seal/data/spend_review.dart';

// Exact copy of the current uncommitted native encoder candidate fixture at
// crates/seal-mobile/test-fixtures/spend-v2-review.json, SHA-256
// 03bd9a4b1153ce38922d05f36501bb71a6cdbf8a3ba8658204f2eb03152c5930.
// It checks adapter agreement with that candidate; it is not evidence that the
// validator's cryptography or native session admission has been verified.
final String _fixtureSource = File('test/fixtures/spend_v2_review.json')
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

Map<String, dynamic> _copyFixture() =>
    jsonDecode(_fixtureSource) as Map<String, dynamic>;

Matcher get _invalidReview => throwsA(
  isA<FormatException>().having(
    (error) => error.message,
    'message',
    'Invalid native spend review',
  ),
);

void main() {
  test('decodes the actual native candidate vector into the shared model', () {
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
      decoded.review.inputs.last.authorization,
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
