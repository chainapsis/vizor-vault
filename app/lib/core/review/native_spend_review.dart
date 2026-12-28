import 'dart:convert';

import '../qr/response_limits.dart';
import 'spend_review.dart';
import 'review_projection_failure.dart';

const int _roundMemberSchemaVersion = 1;
const int _maximumReviewJsonBytes = ResponseLimits.maximumMemberJsonBytes;
final RegExp _lowerHex = RegExp(r'^[0-9a-f]+$');

/// The six public review identities within a native spend binding.
///
/// The native session handle is intentionally absent until the production
/// channel has an explicit opaque-handle contract. The complete native binding
/// also contains that handle; this identity portion is not the session owner.
final class NativeSpendReviewIdentity {
  factory NativeSpendReviewIdentity({
    required List<int> requestId,
    required List<int> requestDigest,
    required List<int> accountCommitment,
    required List<int> reviewHash,
    required List<int> effectHash,
    required List<int> shieldedSighash,
  }) {
    try {
      return NativeSpendReviewIdentity._(
        requestId: _identityBytes(requestId),
        requestDigest: _identityBytes(requestDigest),
        accountCommitment: _identityBytes(accountCommitment),
        reviewHash: _identityBytes(reviewHash),
        effectHash: _identityBytes(effectHash),
        shieldedSighash: _identityBytes(shieldedSighash),
      );
    } catch (_) {
      throw const FormatException('Invalid native spend identity');
    }
  }

  const NativeSpendReviewIdentity._({
    required this.requestId,
    required this.requestDigest,
    required this.accountCommitment,
    required this.reviewHash,
    required this.effectHash,
    required this.shieldedSighash,
  });

  final List<int> requestId;
  final List<int> requestDigest;
  final List<int> accountCommitment;
  final List<int> reviewHash;
  final List<int> effectHash;
  final List<int> shieldedSighash;
}

/// Immutable presentation adapter for the native spend review JSON.
///
/// Decoding verifies shape and agreement with [identity], then delegates all
/// normalized model and topology checks to [SpendReview.fromVerifiedFacts].
/// It does not establish native ownership or authorize signing.
final class NativeSpendReview {
  factory NativeSpendReview.decodeJson(
    String source, {
    required NativeSpendReviewIdentity identity,
  }) => NativeSpendReview._decode(
    source,
    identity: identity,
    expectedSchemaVersion: 2,
  );

  factory NativeSpendReview.decodeRoundMemberJson(
    String source, {
    required NativeSpendReviewIdentity identity,
  }) => NativeSpendReview._decode(
    source,
    identity: identity,
    expectedSchemaVersion: _roundMemberSchemaVersion,
  );

  factory NativeSpendReview._decode(
    String source, {
    required NativeSpendReviewIdentity identity,
    required int expectedSchemaVersion,
  }) {
    try {
      if (source.isEmpty || source.codeUnits.length > _maximumReviewJsonBytes) {
        throw const FormatException();
      }
      final encoded = utf8.encode(source);
      if (encoded.isEmpty || encoded.length > _maximumReviewJsonBytes) {
        throw const FormatException();
      }
      return NativeSpendReview._fromMap(
        _object(jsonDecode(source)),
        identity: identity,
        expectedSchemaVersion: expectedSchemaVersion,
      );
    } on ReviewProjectionFailure {
      rethrow;
    } catch (_) {
      throw const FormatException('Invalid native spend review');
    }
  }

  /// The enclosing native round has already bounded the member and owns its binding.
  factory NativeSpendReview.fromRoundMember(Map<String, dynamic> member) =>
      NativeSpendReview._fromMap(
        member,
        expectedSchemaVersion: _roundMemberSchemaVersion,
      );

  factory NativeSpendReview._fromMap(
    Map<String, dynamic> native, {
    NativeSpendReviewIdentity? identity,
    required int expectedSchemaVersion,
  }) {
    try {
      _requireKeys(
        native,
        expectedSchemaVersion == _roundMemberSchemaVersion
            ? _roundMemberTopLevelKeys
            : _topLevelKeys,
      );
      if (native['schema_version'] != expectedSchemaVersion) {
        if (expectedSchemaVersion == _roundMemberSchemaVersion) {
          throw const ReviewProjectionFailure(
            ReviewProjectionFailureReason.memberSchema,
          );
        }
        throw const FormatException();
      }

      final requestId = _hexBytes(native['request_id'], exactBytes: 32);
      final requestDigest = _hexBytes(native['request_digest'], exactBytes: 32);
      final reviewHash = _hexBytes(native['review_hash'], exactBytes: 32);
      final accountCommitment = _hexBytes(
        native['account_commitment'],
        exactBytes: 32,
      );
      final effectHash = _hexBytes(native['effect_hash'], exactBytes: 32);
      final shieldedSighash = _hexBytes(
        native['shielded_sighash'],
        exactBytes: 32,
      );

      final scope = _object(native['scope']);
      _requireKeys(scope, const {'kind'});
      if (scope['kind'] != 'single') throw const FormatException();

      final normalized = <String, dynamic>{
        'schema_version': native['schema_version'],
        'request_id': requestId,
        'request_digest': requestDigest,
        'network': native['network'],
        'account_commitment': accountCommitment,
        'transaction_version': native['transaction_version'],
        'consensus_branch_id': native['consensus_branch_id'],
        'expiry_height': native['expiry_height'],
        'scope': 'single',
        'effect_hash': effectHash,
        'shielded_sighash': shieldedSighash,
        'inputs': _list(native['inputs']).map(_input).toList(growable: false),
        if (expectedSchemaVersion == _roundMemberSchemaVersion)
          'quantum_safe_inputs': _list(native['quantum_safe_inputs'])
              .map(_coinInput)
              .toList(growable: false),
        if (expectedSchemaVersion == _roundMemberSchemaVersion)
          'transparent_inputs': _list(native['transparent_inputs'])
              .map(_transparentInput)
              .toList(growable: false),
        'outputs': _list(native['outputs'])
            .map(_output)
            .toList(growable: false),
        'opaque_zero_outputs': _list(native['opaque_zero_outputs'])
            .map((value) => _sameFields(value, const {'pool', 'count'}))
            .toList(growable: false),
        'pool_balances': _list(native['pool_balances'])
            .map(
              (value) => _sameFields(value, const {
                'pool',
                'input_zat',
                'output_zat',
                'net_zat',
              }),
            )
            .toList(growable: false),
        'fee_zat': native['fee_zat'],
        'conventional_fee_zat': native['conventional_fee_zat'],
        'fee_overpay_zat': native['fee_overpay_zat'],
        'fee_above_standard': native['fee_above_standard'],
        'change_index_unusual': native['change_index_unusual'],
        'external_payment_zat': native['external_payment_zat'],
        'external_debit_zat': native['external_debit_zat'],
        'required_signatures': _list(native['required_signatures'])
            .map((value) => _sameFields(value, const {'pool', 'action_index'}))
            .toList(growable: false),
        'action_counts': _list(native['action_counts'])
            .map((value) => _sameFields(value, const {'pool', 'actions'}))
            .toList(growable: false),
        'resource_usage': _sameFields(native['resource_usage'], const {
          'signer_pczt_bytes',
          'total_actions',
          'required_signatures',
          'review_protobuf_bytes',
        }),
      };

      final review = SpendReview.fromVerifiedFacts(normalized);
      if (identity != null &&
          (!_sameBytes(requestId, identity.requestId) ||
              !_sameBytes(requestDigest, identity.requestDigest) ||
              !_sameBytes(accountCommitment, identity.accountCommitment) ||
              !_sameBytes(reviewHash, identity.reviewHash) ||
              !_sameBytes(effectHash, identity.effectHash) ||
              !_sameBytes(shieldedSighash, identity.shieldedSighash))) {
        throw const FormatException();
      }
      return NativeSpendReview._(
        review: review,
        reviewHash: List<int>.unmodifiable(reviewHash),
        identity:
            identity ??
            NativeSpendReviewIdentity._(
              requestId: requestId,
              requestDigest: requestDigest,
              accountCommitment: accountCommitment,
              reviewHash: reviewHash,
              effectHash: effectHash,
              shieldedSighash: shieldedSighash,
            ),
      );
    } on ReviewProjectionFailure {
      rethrow;
    } catch (_) {
      throw const FormatException('Invalid native spend review');
    }
  }

  const NativeSpendReview._({
    required this.review,
    required this.reviewHash,
    required this.identity,
  });

  final SpendReview review;
  final List<int> reviewHash;
  final NativeSpendReviewIdentity identity;

  static const _topLevelKeys = {
    'schema_version',
    'request_id',
    'request_digest',
    'review_hash',
    'network',
    'account_commitment',
    'transaction_version',
    'consensus_branch_id',
    'expiry_height',
    'scope',
    'effect_hash',
    'shielded_sighash',
    'inputs',
    'outputs',
    'opaque_zero_outputs',
    'pool_balances',
    'fee_zat',
    'conventional_fee_zat',
    'fee_overpay_zat',
    'fee_above_standard',
    'change_index_unusual',
    'external_payment_zat',
    'external_debit_zat',
    'required_signatures',
    'action_counts',
    'resource_usage',
  };
  static const _roundMemberTopLevelKeys = {
    ..._topLevelKeys,
    'quantum_safe_inputs',
    'transparent_inputs',
  };
}

Map<String, dynamic> _input(Object? value) {
  final map = _object(value);
  _requireKeys(map, const {
    'pool',
    'action_index',
    'value_zat',
    'nullifier',
    'randomized_key',
    'authorization',
    'address_source',
  });
  return {
    'pool': map['pool'],
    'action_index': map['action_index'],
    'value_zat': map['value_zat'],
    'nullifier': _hexBytes(map['nullifier'], exactBytes: 32),
    'randomized_key': _hexBytes(map['randomized_key'], exactBytes: 32),
    'authorization': map['authorization'],
    'address_source': map['address_source'],
  };
}

Map<String, dynamic> _coinInput(Object? value) {
  final row = _object(value);
  return {
    ...row,
    for (final key in ['prevout_txid', 'commitment', 'digest'])
      key: _hexBytes(row[key], exactBytes: 32),
  };
}

Map<String, dynamic> _transparentInput(Object? value) {
  final map = _object(value);
  _requireKeys(map, const {
    'action_index',
    'prevout_txid',
    'prevout_index',
    'value_zat',
    'pubkey',
    'scope',
    'child_index',
    'sighash_type',
    'sighash',
  });
  return {
    'action_index': map['action_index'],
    'prevout_txid': _hexBytes(map['prevout_txid'], exactBytes: 32),
    'prevout_index': map['prevout_index'],
    'value_zat': map['value_zat'],
    'pubkey': _hexBytes(map['pubkey'], exactBytes: 33),
    'scope': map['scope'],
    'child_index': map['child_index'],
    'sighash_type': map['sighash_type'],
    'sighash': _hexBytes(map['sighash'], exactBytes: 32),
  };
}

Map<String, dynamic> _output(Object? value) {
  final map = _object(value);
  _requireKeys(map, const {
    'pool',
    'action_index',
    'role',
    'address_kind',
    'receiver_kind',
    'address',
    'receiver_hex',
    'amount_zat',
    'memo_hex',
    'memo_kind',
  });
  final memoHex = map['memo_hex'];
  if (memoHex != null && memoHex is! String) throw const FormatException();
  return {
    'pool': map['pool'],
    'action_index': map['action_index'],
    'role': map['role'],
    'address_kind': map['address_kind'],
    'receiver_kind': map['receiver_kind'],
    'address': map['address'],
    'receiver': _hexBytes(map['receiver_hex']),
    'amount_zat': map['amount_zat'],
    'memo': memoHex == null ? null : _hexBytes(memoHex, exactBytes: 512),
    'memo_kind': map['memo_kind'],
  };
}

Map<String, dynamic> _sameFields(Object? value, Set<String> keys) {
  final map = _object(value);
  _requireKeys(map, keys);
  return Map<String, dynamic>.from(map);
}

Map<String, dynamic> _object(Object? value) {
  if (value is! Map || value.keys.any((key) => key is! String)) {
    throw const FormatException();
  }
  return Map<String, dynamic>.from(value);
}

List<dynamic> _list(Object? value) {
  if (value is! List) throw const FormatException();
  return value;
}

void _requireKeys(Map<String, dynamic> value, Set<String> expected) {
  if (value.length != expected.length || !value.keys.every(expected.contains)) {
    throw const FormatException();
  }
}

List<int> _hexBytes(Object? value, {int? exactBytes}) {
  if (value is! String ||
      value.isEmpty ||
      value.length.isOdd ||
      !_lowerHex.hasMatch(value) ||
      (exactBytes != null && value.length != exactBytes * 2)) {
    throw const FormatException();
  }
  return List<int>.unmodifiable([
    for (var index = 0; index < value.length; index += 2)
      int.parse(value.substring(index, index + 2), radix: 16),
  ]);
}

List<int> _identityBytes(List<int> value) {
  if (value.length != 32 || value.any((byte) => byte < 0 || byte > 255)) {
    throw const FormatException();
  }
  return List<int>.unmodifiable(value);
}

bool _sameBytes(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    if (left[index] != right[index]) return false;
  }
  return true;
}
