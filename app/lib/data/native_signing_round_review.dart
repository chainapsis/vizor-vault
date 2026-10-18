import 'dart:convert';

import 'native_spend_review.dart';
import 'spend_review.dart';

const _maximumRoundReviewBytes = 256 * 1024;
const _maximumMembers = 64;
const _maximumMoney = 2100000000000000;
final _lowerHex = RegExp(r'^[0-9a-f]+$');

final class NativeSigningRoundPool {
  const NativeSigningRoundPool._({
    required this.pool,
    required this.inputZat,
    required this.ownedOutputZat,
    required this.externalOutputZat,
    required this.netZat,
  });

  final SpendPool pool;
  final int inputZat;
  final int ownedOutputZat;
  final int externalOutputZat;
  final int netZat;
}

final class NativeSigningRoundMember {
  const NativeSigningRoundMember._({
    required this.globalOrdinal,
    required this.reviewHashHex,
    required this.review,
  });

  final int globalOrdinal;
  final String reviewHashHex;
  final NativeSpendReview review;
}

final class NativeSigningRoundReview {
  factory NativeSigningRoundReview.fromNative(
    Object? value, {
    required String expectedBinding,
  }) {
    try {
      final map = _object(value);
      _keys(map, const {
        'schema_version',
        'profile',
        'operation_id',
        'manifest_digest',
        'round_index',
        'first_ordinal',
        'end_ordinal',
        'expected_prefix_digest',
        'projected_prefix_digest',
        'final_round',
        'review_binding',
        'fee_zat',
        'total_leaving_zat',
        'projected_response_geometry',
        'pools',
        'verified_intermediates',
        'members',
      });
      final encoded = utf8.encode(jsonEncode(map));
      if (encoded.isEmpty || encoded.length > _maximumRoundReviewBytes) {
        throw const FormatException();
      }
      if (map['schema_version'] != 1 || map['profile'] != 'signing_round_v1') {
        throw const FormatException();
      }
      final binding = _hex(map['review_binding'], 32);
      if (binding != expectedBinding) throw const FormatException();
      final operationId = _hex(map['operation_id'], 32);
      final manifestDigest = _hex(map['manifest_digest'], 32);
      final projectedPrefixDigest = _hex(map['projected_prefix_digest'], 32);
      final expectedPrefix = map['expected_prefix_digest'];
      if (expectedPrefix != null) _hex(expectedPrefix, 32);
      final roundIndex = _uint(map['round_index'], 0xffffffff);
      final firstOrdinal = _uint(map['first_ordinal'], 0xffffffff);
      final endOrdinal = _uint(map['end_ordinal'], 0xffffffff);
      final finalRound = map['final_round'];
      if (finalRound is! bool) throw const FormatException();

      final geometry = _object(map['projected_response_geometry']);
      _keys(geometry, const {
        'canonical_bytes',
        'fragment_count',
        'max_qr_side',
        'qr_payload_bytes',
      });
      final projectedBytes = _uint(
        geometry['canonical_bytes'],
        _maximumRoundReviewBytes,
      );
      final projectedFragments = _uint(geometry['fragment_count'], 12);
      if (projectedBytes == 0 ||
          projectedFragments == 0 ||
          geometry['max_qr_side'] != null ||
          geometry['qr_payload_bytes'] != null) {
        throw const FormatException();
      }

      final pools = _list(map['pools'], 3)
          .map((value) {
            final item = _object(value);
            _keys(item, const {
              'pool',
              'input_zat',
              'owned_output_zat',
              'external_output_zat',
              'net_zat',
            });
            return NativeSigningRoundPool._(
              pool: _pool(item['pool']),
              inputZat: _uint(item['input_zat'], _maximumMoney),
              ownedOutputZat: _uint(item['owned_output_zat'], _maximumMoney),
              externalOutputZat: _uint(
                item['external_output_zat'],
                _maximumMoney,
              ),
              netZat: _signedDecimal(item['net_zat']),
            );
          })
          .toList(growable: false);
      if (pools.map((pool) => pool.pool).toSet().length != pools.length ||
          pools.any(
            (pool) => pool.inputZat - pool.ownedOutputZat != pool.netZat,
          )) {
        throw const FormatException();
      }

      final rawMembers = _list(map['members'], _maximumMembers);
      if (rawMembers.isEmpty ||
          endOrdinal - firstOrdinal != rawMembers.length) {
        throw const FormatException();
      }
      final members = <NativeSigningRoundMember>[];
      SpendNetwork? network;
      String? accountCommitment;
      var memberFee = 0;
      for (var index = 0; index < rawMembers.length; index++) {
        final envelope = _object(rawMembers[index]);
        _keys(envelope, const {'global_ordinal', 'review'});
        final ordinal = _uint(envelope['global_ordinal'], 0xffffffff);
        if (ordinal != firstOrdinal + index) throw const FormatException();
        final member = _object(envelope['review']);
        final reviewHash = _hex(member['review_hash'], 32);
        final identity = NativeSpendReviewIdentity(
          requestId: _hexBytes(member['request_id'], 32),
          requestDigest: _hexBytes(member['request_digest'], 32),
          accountCommitment: _hexBytes(member['account_commitment'], 32),
          reviewHash: _hexBytes(reviewHash, 32),
          effectHash: _hexBytes(member['effect_hash'], 32),
          shieldedSighash: _hexBytes(member['shielded_sighash'], 32),
        );
        final decoded = NativeSpendReview.decodeRoundMemberJson(
          jsonEncode(member),
          identity: identity,
        );
        network ??= decoded.review.network;
        accountCommitment ??= member['account_commitment'] as String;
        if (decoded.review.network != network ||
            member['account_commitment'] != accountCommitment) {
          throw const FormatException();
        }
        memberFee += decoded.review.feeZat;
        if (memberFee > _maximumMoney) throw const FormatException();
        members.add(
          NativeSigningRoundMember._(
            globalOrdinal: ordinal,
            reviewHashHex: reviewHash,
            review: decoded,
          ),
        );
      }

      final fee = _uint(map['fee_zat'], _maximumMoney);
      final totalLeaving = _uint(map['total_leaving_zat'], _maximumMoney);
      final external = pools.fold<int>(
        0,
        (sum, pool) => sum + pool.externalOutputZat,
      );
      if (memberFee != fee || external + fee != totalLeaving) {
        throw const FormatException();
      }
      final signedNet = pools.fold<int>(0, (sum, pool) => sum + pool.netZat);
      if (signedNet != totalLeaving) throw const FormatException();

      final intermediates = _list(map['verified_intermediates'], 64);
      for (final value in intermediates) {
        final item = _object(value);
        _keys(item, const {
          'parent_ordinal',
          'pool',
          'action_index',
          'value_zat',
        });
        _uint(item['parent_ordinal'], 0xffffffff);
        _pool(item['pool']);
        _uint(item['action_index'], 0xffffffff);
        if (_uint(item['value_zat'], _maximumMoney) == 0) {
          throw const FormatException();
        }
      }
      return NativeSigningRoundReview._(
        operationId: operationId,
        manifestDigest: manifestDigest,
        roundIndex: roundIndex,
        firstOrdinal: firstOrdinal,
        endOrdinal: endOrdinal,
        projectedPrefixDigest: projectedPrefixDigest,
        finalRound: finalRound,
        reviewBinding: binding,
        feeZat: fee,
        totalLeavingZat: totalLeaving,
        projectedResponseBytes: projectedBytes,
        projectedResponseFragments: projectedFragments,
        pools: List.unmodifiable(pools),
        members: List.unmodifiable(members),
        network: network!,
        accountCommitmentHex: accountCommitment!,
      );
    } catch (_) {
      throw const FormatException('Invalid native signing round review');
    }
  }

  const NativeSigningRoundReview._({
    required this.operationId,
    required this.manifestDigest,
    required this.roundIndex,
    required this.firstOrdinal,
    required this.endOrdinal,
    required this.projectedPrefixDigest,
    required this.finalRound,
    required this.reviewBinding,
    required this.feeZat,
    required this.totalLeavingZat,
    required this.projectedResponseBytes,
    required this.projectedResponseFragments,
    required this.pools,
    required this.members,
    required this.network,
    required this.accountCommitmentHex,
  });

  final String operationId;
  final String manifestDigest;
  final int roundIndex;
  final int firstOrdinal;
  final int endOrdinal;
  final String projectedPrefixDigest;
  final bool finalRound;
  final String reviewBinding;
  final int feeZat;
  final int totalLeavingZat;
  final int projectedResponseBytes;
  final int projectedResponseFragments;
  final List<NativeSigningRoundPool> pools;
  final List<NativeSigningRoundMember> members;
  final SpendNetwork network;
  final String accountCommitmentHex;

  int get externalOutgoingZat =>
      pools.fold(0, (sum, pool) => sum + pool.externalOutputZat);
}

Map<String, dynamic> _object(Object? value) {
  if (value is! Map || value.keys.any((key) => key is! String)) {
    throw const FormatException();
  }
  return Map<String, dynamic>.from(value);
}

void _keys(Map<String, dynamic> value, Set<String> expected) {
  if (value.length != expected.length || !value.keys.every(expected.contains)) {
    throw const FormatException();
  }
}

List<dynamic> _list(Object? value, int maximum) {
  if (value is! List || value.length > maximum) throw const FormatException();
  return value;
}

int _uint(Object? value, int maximum) {
  if (value is! int || value < 0 || value > maximum) {
    throw const FormatException();
  }
  return value;
}

String _hex(Object? value, int bytes) {
  if (value is! String ||
      value.length != bytes * 2 ||
      !_lowerHex.hasMatch(value)) {
    throw const FormatException();
  }
  return value;
}

List<int> _hexBytes(Object? value, int bytes) {
  final source = _hex(value, bytes);
  return List.unmodifiable([
    for (var index = 0; index < source.length; index += 2)
      int.parse(source.substring(index, index + 2), radix: 16),
  ]);
}

int _signedDecimal(Object? value) {
  if (value is! String || !RegExp(r'^-?(0|[1-9][0-9]*)$').hasMatch(value)) {
    throw const FormatException();
  }
  final parsed = int.parse(value);
  if (parsed.abs() > _maximumMoney) throw const FormatException();
  return parsed;
}

SpendPool _pool(Object? value) => switch (value) {
  'transparent' => SpendPool.transparent,
  'orchard' => SpendPool.orchard,
  'ironwood' => SpendPool.ironwood,
  _ => throw const FormatException(),
};
