import 'dart:convert';

import 'native_spend_review.dart';
import 'spend_review.dart';

const _maximumRoundReviewBytes = 256 * 1024;
const _maximumResponseEnvelopeBytes = 70 * 1024;
const _maximumMembers = 64;
const _maximumMoney = 2100000000000000;
const _maximumRoundNameBytes = 384;
const _maximumAddressBytes = 128;
const _votingUnitZat = 12500000;
const _maximumPqOutputs = 16;
const _maximumPqKeys = 10;
const _maximumBallots = _maximumMoney ~/ _votingUnitZat;
final _lowerHex = RegExp(r'^[0-9a-f]+$');

enum NativeSigningRoundPurpose {
  payment,
  votingDelegation,
  pqTransparent,
  pqKeys,
}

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

final class NativeSigningRoundIntermediate {
  const NativeSigningRoundIntermediate._({
    required this.parentOrdinal,
    required this.pool,
    required this.actionIndex,
    required this.valueZat,
  });
  final int parentOrdinal;
  final SpendPool pool;
  final int actionIndex;
  final int valueZat;
}

final class NativeSigningRoundMember {
  const NativeSigningRoundMember._({
    required this.globalOrdinal,
    required this.reviewHashHex,
    required this.changeIndexUnusual,
    required this.review,
  });
  final int globalOrdinal;
  final String reviewHashHex;
  final bool changeIndexUnusual;
  final NativeSpendReview review;
}

final class NativeVotingRoundMember {
  const NativeVotingRoundMember._({
    required this.globalOrdinal,
    required this.requestIdHex,
    required this.requestDigestHex,
    required this.reviewHashHex,
    required this.network,
    required this.accountCommitmentHex,
    required this.consensusBranchId,
    required this.roundIdHex,
    required this.roundName,
    required this.snapshotHeight,
    required this.rawAmountZat,
    required this.delegatedAmountZat,
    required this.ballotCount,
    required this.hotkeyAddress,
    required this.hotkeyReceiverHex,
    required this.effectHashHex,
    required this.shieldedSighashHex,
    required this.contextDigestHex,
  });
  final int globalOrdinal;
  final String requestIdHex;
  final String requestDigestHex;
  final String reviewHashHex;
  final SpendNetwork network;
  final String accountCommitmentHex;
  final int consensusBranchId;
  final String roundIdHex;
  final String roundName;
  final int snapshotHeight;
  final int rawAmountZat;
  final int delegatedAmountZat;
  final int ballotCount;
  final String hotkeyAddress;
  final String hotkeyReceiverHex;
  final String effectHashHex;
  final String shieldedSighashHex;
  final String contextDigestHex;
}

final class NativeVotingRoundContent {
  const NativeVotingRoundContent._({
    required this.roundIdHex,
    required this.roundName,
    required this.snapshotHeight,
    required this.hotkeyAddress,
    required this.hotkeyReceiverHex,
    required this.rawAmountZat,
    required this.delegatedAmountZat,
    required this.ballotCount,
    required this.members,
  });
  final String roundIdHex;
  final String roundName;
  final int snapshotHeight;
  final String hotkeyAddress;
  final String hotkeyReceiverHex;
  final int rawAmountZat;
  final int delegatedAmountZat;
  final int ballotCount;
  final List<NativeVotingRoundMember> members;
}

enum NativePqTransparentOutputKind {
  transparent,
  quantumSafe,

  /// Returns to a transparent address that native code proved ours.
  transparentChange,

  /// Becomes a shielded note that native code proved ours.
  shielded,
}

/// One output of an experimental post-quantum payment.
final class NativePqTransparentOutput {
  const NativePqTransparentOutput._({
    required this.kind,
    required this.address,
    required this.amountZat,
    required this.claimedChange,
  });
  final NativePqTransparentOutputKind kind;
  final String address;
  final int amountZat;

  /// The wallet says that this account owns the output. Review cannot prove it;
  /// signing refuses the whole request if it is false.
  final bool claimedChange;

  bool get isQuantumSafe => kind == NativePqTransparentOutputKind.quantumSafe;

  bool get isShielded => kind == NativePqTransparentOutputKind.shielded;

  /// Stays in this account: proven, or claimed as above.
  bool get isOurs =>
      claimedChange ||
      isShielded ||
      kind == NativePqTransparentOutputKind.transparentChange;
}

/// An experimental post-quantum payment. Native code sees an ordinary payment
/// round of one member; only this member differs.
final class NativePqTransparentContent {
  const NativePqTransparentContent._({
    required this.isMoveIn,
    required this.feeZat,
    required this.feeAboveStandard,
    required this.changeIndexUnusual,
    required this.totalLeavingZat,
    required this.expiryHeight,
    required this.outputs,
  });

  /// Spends ordinary transparent coins, and every output stays in this account.
  final bool isMoveIn;
  final int feeZat;
  final bool feeAboveStandard;
  final bool changeIndexUnusual;
  final int totalLeavingZat;
  final int expiryHeight;

  /// Every output, change included.
  final List<NativePqTransparentOutput> outputs;

  Iterable<NativePqTransparentOutput> get payments =>
      outputs.where((output) => !output.isOurs);

  /// Pays only this account.
  bool get isMove => payments.isEmpty;

  /// Spends a post-quantum coin, and some of it leaves post-quantum keys but not
  /// this account.
  bool get isMoveOut =>
      !isMoveIn &&
      outputs.any((output) => output.isOurs && !output.isQuantumSafe);

  /// Pays only this account, and all that leaves post-quantum keys is shielded.
  bool get isShielding =>
      isMove &&
      isMoveOut &&
      outputs.every((output) => output.isQuantumSafe || output.isShielded);

  /// What the request pays. When it pays nobody else, what it moves out of
  /// post-quantum keys, or to them.
  int get amountZat =>
      (isMove
              ? outputs.where((output) => output.isQuantumSafe != isMoveOut)
              : payments)
          .fold(0, (sum, output) => sum + output.amountZat);
}

/// A request for post-quantum public keys. It is not a payment and has no amount.
final class NativePqKeysContent {
  const NativePqKeysContent._({required this.keyCount});
  final int keyCount;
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
        'purpose',
        'operation_id',
        'manifest_digest',
        'round_index',
        'roundCount',
        'first_ordinal',
        'end_ordinal',
        'expected_prefix_digest',
        'projected_prefix_digest',
        'final_round',
        'review_binding',
        'projected_response_geometry',
        'content',
      });
      final encoded = utf8.encode(jsonEncode(map));
      if (encoded.isEmpty ||
          encoded.length > _maximumRoundReviewBytes ||
          map['schema_version'] != 2 ||
          map['profile'] != 'signing_round_v1') {
        throw const FormatException();
      }
      final content = _object(map['content']);
      final purpose = switch (map['purpose']) {
        'payment' when _isPqTransparent(content) =>
          NativeSigningRoundPurpose.pqTransparent,
        'payment' => NativeSigningRoundPurpose.payment,
        'voting_delegation' => NativeSigningRoundPurpose.votingDelegation,
        'pq_keys' => NativeSigningRoundPurpose.pqKeys,
        _ => throw const FormatException(),
      };
      final binding = _hex(map['review_binding'], 32);
      if (binding != expectedBinding) throw const FormatException();
      final operationId = _hex(map['operation_id'], 32);
      final manifestDigest = _hex(map['manifest_digest'], 32);
      final projectedPrefixDigest = _hex(map['projected_prefix_digest'], 32);
      final roundIndex = _uint(map['round_index'], 0xffffffff);
      final roundCount = _uint(map['roundCount'], 0xffffffff);
      if (roundCount == 0 || roundIndex >= roundCount) {
        throw const FormatException();
      }
      final expectedPrefixDigest = map['expected_prefix_digest'];
      if (roundIndex == 0) {
        if (expectedPrefixDigest != null) throw const FormatException();
      } else {
        _hex(expectedPrefixDigest, 32);
      }
      final firstOrdinal = _uint(map['first_ordinal'], 0xffffffff);
      final endOrdinal = _uint(map['end_ordinal'], 0xffffffff);
      if (endOrdinal < firstOrdinal || map['final_round'] is! bool) {
        throw const FormatException();
      }
      if ((map['final_round'] as bool) != (roundIndex + 1 == roundCount)) {
        throw const FormatException();
      }
      final geometry = _object(map['projected_response_geometry']);
      _keys(geometry, const {
        'canonical_bytes',
        'fragment_count',
        'max_qr_side',
        'qr_payload_bytes',
      });
      final projectedBytes = _uint(
        geometry['canonical_bytes'],
        _maximumResponseEnvelopeBytes,
      );
      final projectedFragments = _uint(geometry['fragment_count'], 32);
      if (projectedBytes == 0 ||
          projectedFragments == 0 ||
          geometry['max_qr_side'] != null ||
          geometry['qr_payload_bytes'] != null) {
        throw const FormatException();
      }
      final parsed = switch (purpose) {
        NativeSigningRoundPurpose.payment => _payment(
          content,
          firstOrdinal: firstOrdinal,
          endOrdinal: endOrdinal,
        ),
        NativeSigningRoundPurpose.votingDelegation => _voting(
          content,
          firstOrdinal: firstOrdinal,
          endOrdinal: endOrdinal,
        ),
        NativeSigningRoundPurpose.pqTransparent
            when roundCount == 1 && firstOrdinal == 0 && endOrdinal == 1 =>
          _pqTransparent(content),
        NativeSigningRoundPurpose.pqKeys
            when roundCount == 1 && firstOrdinal == 0 && endOrdinal == 1 =>
          _pqKeys(content),
        NativeSigningRoundPurpose.pqTransparent ||
        NativeSigningRoundPurpose.pqKeys => throw const FormatException(),
      };
      return NativeSigningRoundReview._(
        purpose: purpose,
        operationId: operationId,
        manifestDigest: manifestDigest,
        roundIndex: roundIndex,
        roundCount: roundCount,
        firstOrdinal: firstOrdinal,
        endOrdinal: endOrdinal,
        projectedPrefixDigest: projectedPrefixDigest,
        finalRound: map['final_round'] as bool,
        reviewBinding: binding,
        projectedResponseBytes: projectedBytes,
        projectedResponseFragments: projectedFragments,
        payment: parsed.payment,
        voting: parsed.voting,
        pqTransparent: parsed.pqTransparent,
        pqKeys: parsed.pqKeys,
        network: parsed.network,
        accountCommitmentHex: parsed.accountCommitmentHex,
      );
    } catch (_) {
      throw const FormatException('Invalid native signing round review');
    }
  }

  const NativeSigningRoundReview._({
    required this.purpose,
    required this.operationId,
    required this.manifestDigest,
    required this.roundIndex,
    required this.roundCount,
    required this.firstOrdinal,
    required this.endOrdinal,
    required this.projectedPrefixDigest,
    required this.finalRound,
    required this.reviewBinding,
    required this.projectedResponseBytes,
    required this.projectedResponseFragments,
    required _PaymentContent? payment,
    required this.voting,
    required this.pqTransparent,
    required this.pqKeys,
    required this.network,
    required this.accountCommitmentHex,
  }) : _paymentContent = payment;
  final NativeSigningRoundPurpose purpose;
  final String operationId;
  final String manifestDigest;
  final int roundIndex;
  final int roundCount;
  final int firstOrdinal;
  final int endOrdinal;
  final String projectedPrefixDigest;
  final bool finalRound;
  final String reviewBinding;
  final int projectedResponseBytes;
  final int projectedResponseFragments;
  final _PaymentContent? _paymentContent;
  final NativeVotingRoundContent? voting;
  final NativePqTransparentContent? pqTransparent;
  final NativePqKeysContent? pqKeys;
  final SpendNetwork network;
  final String accountCommitmentHex;

  bool get isPayment => purpose == NativeSigningRoundPurpose.payment;
  bool get isVoting => purpose == NativeSigningRoundPurpose.votingDelegation;
  int get feeZat => _paymentContent!.feeZat;
  bool get feeAboveStandard => _paymentContent!.feeAboveStandard;
  bool get changeIndexUnusual => _paymentContent!.changeIndexUnusual;
  int get totalLeavingZat =>
      pqTransparent?.totalLeavingZat ?? _paymentContent!.totalLeavingZat;
  List<NativeSigningRoundPool> get pools => _paymentContent!.pools;
  List<NativeSigningRoundMember> get members => _paymentContent!.members;
  List<NativeSigningRoundIntermediate> get intermediates =>
      _paymentContent!.intermediates;
  int get externalOutgoingZat =>
      pools.fold(0, (sum, pool) => sum + pool.externalOutputZat);

  /// Whether the verified round consumes this output as dependency funding.
  bool isIntermediateOutput(int parentOrdinal, SpendOutput output) =>
      intermediates.any(
        (link) =>
            link.parentOrdinal == parentOrdinal &&
            link.pool == output.pool &&
            link.actionIndex == output.actionIndex,
      );

  /// Verified payment output value, including owned external self-payments.
  int get paymentOutputZat => members.fold(0, (sum, member) {
    final review = member.review.review;
    if (intermediates.isEmpty) return sum + review.externalPaymentZat;
    return sum +
        review.paymentDestinations
            .where(
              (output) => !isIntermediateOutput(member.globalOrdinal, output),
            )
            .fold<int>(0, (memberSum, output) => memberSum + output.amountZat);
  });

  /// Whether any member contains a verified externally owned payment output.
  ///
  /// Output role, rather than its amount, distinguishes a zero-value external
  /// payment from an internal move for presentation.
  bool get hasExternalPayment =>
      isPayment &&
      members.any(
        (member) => member.review.review.paymentDestinations.any(
          (output) =>
              output.role == SpendOutputRole.externalPayment &&
              !isIntermediateOutput(member.globalOrdinal, output),
        ),
      );

  bool get hasPaymentRecipient =>
      isPayment &&
      (hasExternalPayment ||
          members.any(
            (member) =>
                member.review.review.hasSaplingSpends &&
                member.review.review.paymentDestinations.any(
                  (output) =>
                      output.pool == SpendPool.transparent &&
                      !isIntermediateOutput(member.globalOrdinal, output),
                ),
          ));

  /// Whether every member is a verified transparent-to-shielded transfer.
  bool get allMembersShielding =>
      isPayment &&
      members.isNotEmpty &&
      members.every((member) {
        final review = member.review.review;
        return !review.isShieldedSaplingMove &&
            review.transparentInputs.isNotEmpty &&
            review.paymentDestinations.isEmpty &&
            review.internalOutputs.any(
              (output) =>
                  output.pool == SpendPool.orchard ||
                  output.pool == SpendPool.ironwood,
            );
      });

  /// Canonical round responses include key 11 exactly for Sapling signatures.
  /// This uses the immutable approval-bound review's required signature set.
  bool get disclosesSaplingViewing =>
      isPayment &&
      members.any(
        (member) => member.review.review.requiredSignatures.any(
          (signature) => signature.pool == SpendPool.sapling,
        ),
      );

  /// Verified shielded value increase summed across all round members.
  int get shieldedValueIncreaseZat => members.fold(
    0,
    (sum, member) => sum + member.review.review.shieldedValueIncreaseZat,
  );

  /// Whether every member is an internal transfer with no payment output.
  bool get allMembersInternalMove =>
      isPayment &&
      members.isNotEmpty &&
      members.every((member) {
        final review = member.review.review;
        return review.isShieldedSaplingMove ||
            (review.paymentDestinations.isEmpty &&
                review.internalOutputs.isNotEmpty);
      });

  /// Verified owned internal output value summed across all round members.
  int get internalOutputZat => members.fold(
    0,
    (sum, member) =>
        sum +
        (member.review.review.isShieldedSaplingMove
                ? member.review.review.outputs.where(
                    (output) =>
                        output.role == SpendOutputRole.ownedExternalPayment ||
                        output.role == SpendOutputRole.ownedInternal,
                  )
                : member.review.review.internalOutputs)
            .fold<int>(
              0,
              (memberSum, output) =>
                  isIntermediateOutput(member.globalOrdinal, output)
                  ? memberSum
                  : memberSum + output.amountZat,
            ),
  );
}

final class _PaymentContent {
  const _PaymentContent({
    required this.feeZat,
    required this.feeAboveStandard,
    required this.changeIndexUnusual,
    required this.totalLeavingZat,
    required this.pools,
    required this.members,
    required this.intermediates,
  });
  final int feeZat;
  final bool feeAboveStandard;
  final bool changeIndexUnusual;
  final int totalLeavingZat;
  final List<NativeSigningRoundPool> pools;
  final List<NativeSigningRoundMember> members;
  final List<NativeSigningRoundIntermediate> intermediates;
}

final class _ParsedContent {
  const _ParsedContent({
    this.payment,
    this.voting,
    this.pqTransparent,
    this.pqKeys,
    required this.network,
    required this.accountCommitmentHex,
  });
  final _PaymentContent? payment;
  final NativeVotingRoundContent? voting;
  final NativePqTransparentContent? pqTransparent;
  final NativePqKeysContent? pqKeys;
  final SpendNetwork network;
  final String accountCommitmentHex;
}

_ParsedContent _payment(
  Map<String, dynamic> content, {
  required int firstOrdinal,
  required int endOrdinal,
}) {
  _keys(content, const {
    'fee_zat',
    'fee_above_standard',
    'change_index_unusual',
    'total_leaving_zat',
    'pools',
    'verified_intermediates',
    'members',
  });
  final pools = _list(content['pools'], 4)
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
          externalOutputZat: _uint(item['external_output_zat'], _maximumMoney),
          netZat: _signedDecimal(item['net_zat']),
        );
      })
      .toList(growable: false);
  if (pools.map((pool) => pool.pool).toSet().length != pools.length ||
      pools.any((pool) => pool.inputZat - pool.ownedOutputZat != pool.netZat)) {
    throw const FormatException();
  }
  final rawMembers = _list(content['members'], _maximumMembers);
  if (rawMembers.isEmpty || endOrdinal - firstOrdinal != rawMembers.length) {
    throw const FormatException();
  }
  final members = <NativeSigningRoundMember>[];
  SpendNetwork? network;
  String? accountCommitment;
  var memberFee = 0;
  for (var index = 0; index < rawMembers.length; index++) {
    final envelope = _object(rawMembers[index]);
    _keys(envelope, const {'global_ordinal', 'change_index_unusual', 'review'});
    final ordinal = _uint(envelope['global_ordinal'], 0xffffffff);
    if (ordinal != firstOrdinal + index) throw const FormatException();
    final terminalChangeIndexUnusual = envelope['change_index_unusual'];
    if (terminalChangeIndexUnusual is! bool) throw const FormatException();
    final member = _object(envelope['review']);
    final reviewHash = _hex(member['review_hash'], 32);
    final decoded = NativeSpendReview.decodeRoundMemberJson(
      jsonEncode(member),
      identity: NativeSpendReviewIdentity(
        requestId: _hexBytes(member['request_id'], 32),
        requestDigest: _hexBytes(member['request_digest'], 32),
        accountCommitment: _hexBytes(member['account_commitment'], 32),
        reviewHash: _hexBytes(reviewHash, 32),
        effectHash: _hexBytes(member['effect_hash'], 32),
        shieldedSighash: _hexBytes(member['shielded_sighash'], 32),
      ),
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
        changeIndexUnusual: terminalChangeIndexUnusual,
        review: decoded,
      ),
    );
  }
  final fee = _uint(content['fee_zat'], _maximumMoney);
  final expectedPools = <SpendPool>{
    SpendPool.transparent,
    SpendPool.orchard,
    SpendPool.ironwood,
    if (members.any(
      (member) => member.review.review.actionCounts.any(
        (count) => count.pool == SpendPool.sapling,
      ),
    ))
      SpendPool.sapling,
  };
  if (pools.length != expectedPools.length ||
      !pools.map((pool) => pool.pool).toSet().containsAll(expectedPools)) {
    throw const FormatException();
  }
  final feeAboveStandard = content['fee_above_standard'];
  if (feeAboveStandard is! bool ||
      members.any((member) => member.review.review.feeAboveStandard) !=
          feeAboveStandard) {
    throw const FormatException();
  }
  final changeIndexUnusual = content['change_index_unusual'];
  if (changeIndexUnusual is! bool ||
      members.any((member) => member.changeIndexUnusual) !=
          changeIndexUnusual) {
    throw const FormatException();
  }
  final leaving = _uint(content['total_leaving_zat'], _maximumMoney);
  final external = pools.fold<int>(
    0,
    (sum, pool) => sum + pool.externalOutputZat,
  );
  if (memberFee != fee ||
      external + fee != leaving ||
      pools.fold<int>(0, (sum, pool) => sum + pool.netZat) != leaving) {
    throw const FormatException();
  }
  final intermediates = <NativeSigningRoundIntermediate>[];
  for (final value in _list(content['verified_intermediates'], 64)) {
    final item = _object(value);
    _keys(item, const {'parent_ordinal', 'pool', 'action_index', 'value_zat'});
    final parent = _uint(item['parent_ordinal'], 0xffffffff);
    final pool = _pool(item['pool']);
    final action = _uint(item['action_index'], 0xffffffff);
    final valueZat = _uint(item['value_zat'], _maximumMoney);
    if (valueZat == 0) {
      throw const FormatException();
    }
    intermediates.add(
      NativeSigningRoundIntermediate._(
        parentOrdinal: parent,
        pool: pool,
        actionIndex: action,
        valueZat: valueZat,
      ),
    );
  }
  return _ParsedContent(
    payment: _PaymentContent(
      feeZat: fee,
      feeAboveStandard: feeAboveStandard,
      changeIndexUnusual: changeIndexUnusual,
      totalLeavingZat: leaving,
      pools: List.unmodifiable(pools),
      members: List.unmodifiable(members),
      intermediates: List.unmodifiable(intermediates),
    ),
    network: network!,
    accountCommitmentHex: accountCommitment!,
  );
}

_ParsedContent _voting(
  Map<String, dynamic> content, {
  required int firstOrdinal,
  required int endOrdinal,
}) {
  _keys(content, const {
    'round_id',
    'round_name',
    'snapshot_height',
    'hotkey_address',
    'hotkey_receiver',
    'raw_amount_zat',
    'delegated_amount_zat',
    'ballot_count',
    'members',
  });
  final roundId = _hex(content['round_id'], 32);
  final roundName = _roundName(content['round_name']);
  final snapshot = _uint(content['snapshot_height'], 0xffffffff);
  final address = _boundedText(content['hotkey_address'], _maximumAddressBytes);
  final receiver = _hex(content['hotkey_receiver'], 43);
  final raw = _positiveMoney(content['raw_amount_zat']);
  final delegated = _positiveMoney(content['delegated_amount_zat']);
  final ballots = _positiveUint(content['ballot_count'], _maximumBallots);
  if (delegated != ballots * _votingUnitZat || raw < delegated) {
    throw const FormatException();
  }
  final rawMembers = _list(content['members'], _maximumMembers);
  if (rawMembers.isEmpty || endOrdinal - firstOrdinal != rawMembers.length) {
    throw const FormatException();
  }
  final members = <NativeVotingRoundMember>[];
  SpendNetwork? network;
  String? account;
  int? consensusBranchId;
  var rawSum = 0, delegatedSum = 0, ballotSum = 0;
  for (var index = 0; index < rawMembers.length; index++) {
    final envelope = _object(rawMembers[index]);
    _keys(envelope, const {'global_ordinal', 'review'});
    final ordinal = _uint(envelope['global_ordinal'], 0xffffffff);
    if (ordinal != firstOrdinal + index) throw const FormatException();
    final member = _object(envelope['review']);
    _keys(member, const {
      'schema_version',
      'request_id',
      'request_digest',
      'review_hash',
      'network',
      'account_commitment',
      'consensus_branch_id',
      'round_id',
      'round_name',
      'snapshot_height',
      'raw_amount_zat',
      'delegated_amount_zat',
      'ballot_count',
      'hotkey_address',
      'hotkey_receiver',
      'effect_hash',
      'shielded_sighash',
      'context_digest',
      'required_signatures',
    });
    if (member['schema_version'] != 2) throw const FormatException();
    final memberNetwork = _network(member['network']);
    final memberAccount = _hex(member['account_commitment'], 32);
    final memberConsensusBranchId = _uint(
      member['consensus_branch_id'],
      0xffffffff,
    );
    network ??= memberNetwork;
    account ??= memberAccount;
    consensusBranchId ??= memberConsensusBranchId;
    final memberRaw = _positiveMoney(member['raw_amount_zat']);
    final memberDelegated = _positiveMoney(member['delegated_amount_zat']);
    final memberBallots = _positiveUint(
      member['ballot_count'],
      _maximumBallots,
    );
    _quantized(memberRaw, memberDelegated, memberBallots);
    final signatures = _list(member['required_signatures'], 1);
    if (signatures.length != 1) throw const FormatException();
    final signature = _object(signatures.single);
    _keys(signature, const {'pool', 'action_index'});
    if (signature['pool'] != 'ironwood' || signature['action_index'] != 0) {
      throw const FormatException();
    }
    final memberRound = _hex(member['round_id'], 32);
    final memberName = _roundName(member['round_name']);
    final memberSnapshot = _uint(member['snapshot_height'], 0xffffffff);
    final memberAddress = _boundedText(
      member['hotkey_address'],
      _maximumAddressBytes,
    );
    final memberReceiver = _hex(member['hotkey_receiver'], 43);
    if (memberNetwork != network ||
        memberAccount != account ||
        memberConsensusBranchId != consensusBranchId ||
        memberRound != roundId ||
        memberName != roundName ||
        memberSnapshot != snapshot ||
        memberAddress != address ||
        memberReceiver != receiver) {
      throw const FormatException();
    }
    rawSum += memberRaw;
    delegatedSum += memberDelegated;
    ballotSum += memberBallots;
    if (rawSum > _maximumMoney ||
        delegatedSum > _maximumMoney ||
        ballotSum > _maximumMoney) {
      throw const FormatException();
    }
    members.add(
      NativeVotingRoundMember._(
        globalOrdinal: ordinal,
        requestIdHex: _hex(member['request_id'], 32),
        requestDigestHex: _hex(member['request_digest'], 32),
        reviewHashHex: _hex(member['review_hash'], 32),
        network: memberNetwork,
        accountCommitmentHex: memberAccount,
        consensusBranchId: memberConsensusBranchId,
        roundIdHex: memberRound,
        roundName: memberName,
        snapshotHeight: memberSnapshot,
        rawAmountZat: memberRaw,
        delegatedAmountZat: memberDelegated,
        ballotCount: memberBallots,
        hotkeyAddress: memberAddress,
        hotkeyReceiverHex: memberReceiver,
        effectHashHex: _hex(member['effect_hash'], 32),
        shieldedSighashHex: _hex(member['shielded_sighash'], 32),
        contextDigestHex: _hex(member['context_digest'], 32),
      ),
    );
  }
  if (rawSum != raw || delegatedSum != delegated || ballotSum != ballots) {
    throw const FormatException();
  }
  return _ParsedContent(
    voting: NativeVotingRoundContent._(
      roundIdHex: roundId,
      roundName: roundName,
      snapshotHeight: snapshot,
      hotkeyAddress: address,
      hotkeyReceiverHex: receiver,
      rawAmountZat: raw,
      delegatedAmountZat: delegated,
      ballotCount: ballots,
      members: List.unmodifiable(members),
    ),
    network: network!,
    accountCommitmentHex: account!,
  );
}

/// Only a post-quantum member names its kind, and only its parser accepts one.
bool _isPqTransparent(Map<String, dynamic> content) {
  final members = content['members'];
  if (members is! List || members.length != 1) return false;
  final envelope = members.single;
  final member = envelope is Map ? envelope['review'] : null;
  return member is Map &&
      (member['kind'] == 'pq_transparent' || member['kind'] == 'pq_move_in');
}

_ParsedContent _pqTransparent(Map<String, dynamic> content) {
  _keys(content, const {
    'fee_zat',
    'fee_above_standard',
    'change_index_unusual',
    'total_leaving_zat',
    'pools',
    'verified_intermediates',
    'members',
  });
  final envelope = _object(_list(content['members'], 1).single);
  _keys(envelope, const {'global_ordinal', 'change_index_unusual', 'review'});
  final member = _object(envelope['review']);
  _keys(member, const {
    'schema_version',
    'kind',
    'network',
    'account_commitment',
    'expiry_height',
    'input_zat',
    'fee_zat',
    'fee_above_standard',
    'change_index_unusual',
    'inputs',
    'opaque_zero_outputs',
    'outputs',
  });
  final isMoveIn = member['kind'] == 'pq_move_in';
  final outputs = <NativePqTransparentOutput>[];
  for (final value in _list(member['outputs'], _maximumPqOutputs)) {
    final output = _object(value);
    _keys(output, const {'kind', 'address', 'amount_zat', 'claimed_change'});
    final address = _boundedText(output['address'], _maximumAddressBytes);
    final claimed = output['claimed_change'];
    if (address.codeUnits.any((unit) => unit < 0x21 || unit > 0x7e) ||
        claimed is! bool) {
      throw const FormatException();
    }
    // Only a post-quantum output can carry the claim that signing enforces. Native
    // code proved every other output of ours. A move-in pays nobody else.
    final kind = switch (output['kind']) {
      'pq_transparent' when claimed || !isMoveIn =>
        NativePqTransparentOutputKind.quantumSafe,
      'transparent' when !claimed && !isMoveIn =>
        NativePqTransparentOutputKind.transparent,
      'transparent_change' when !claimed =>
        NativePqTransparentOutputKind.transparentChange,
      'shielded' when !claimed && !isMoveIn =>
        NativePqTransparentOutputKind.shielded,
      _ => throw const FormatException(),
    };
    outputs.add(
      NativePqTransparentOutput._(
        kind: kind,
        address: address,
        amountZat: _positiveMoney(output['amount_zat']),
        claimedChange: claimed,
      ),
    );
  }
  final fee = _uint(content['fee_zat'], _maximumMoney);
  final feeAboveStandard = content['fee_above_standard'];
  final changeIndexUnusual = content['change_index_unusual'];
  final expiry = _positiveUint(member['expiry_height'], 0xffffffff);
  final input = _positiveMoney(member['input_zat']);
  final leaving = _uint(content['total_leaving_zat'], _maximumMoney);
  final pool = _object(_list(content['pools'], 1).single);
  _keys(pool, const {
    'pool',
    'input_zat',
    'owned_output_zat',
    'external_output_zat',
    'net_zat',
  });
  int sum(bool ours) => outputs
      .where((output) => output.isOurs == ours)
      .fold(0, (total, output) => total + output.amountZat);
  if (member['schema_version'] != 3 ||
      _network(member['network']) != SpendNetwork.testnet ||
      envelope['global_ordinal'] != 0 ||
      changeIndexUnusual is! bool ||
      envelope['change_index_unusual'] != changeIndexUnusual ||
      member['change_index_unusual'] != changeIndexUnusual ||
      (changeIndexUnusual && isMoveIn) ||
      _list(content['verified_intermediates'], 0).isNotEmpty ||
      _list(member['inputs'], 0).isNotEmpty ||
      _list(member['opaque_zero_outputs'], 0).isNotEmpty ||
      outputs.isEmpty ||
      (isMoveIn && !outputs.any((output) => output.isQuantumSafe)) ||
      feeAboveStandard is! bool ||
      member['fee_above_standard'] != feeAboveStandard ||
      member['fee_zat'] != fee ||
      sum(false) + fee != leaving ||
      sum(true) + leaving != input ||
      _pool(pool['pool']) != SpendPool.transparent ||
      pool['input_zat'] != input ||
      pool['owned_output_zat'] != sum(true) ||
      pool['external_output_zat'] != sum(false) ||
      _signedDecimal(pool['net_zat']) != leaving) {
    throw const FormatException();
  }
  return _ParsedContent(
    pqTransparent: NativePqTransparentContent._(
      isMoveIn: isMoveIn,
      feeZat: fee,
      feeAboveStandard: feeAboveStandard,
      changeIndexUnusual: changeIndexUnusual,
      totalLeavingZat: leaving,
      expiryHeight: expiry,
      outputs: List.unmodifiable(outputs),
    ),
    network: SpendNetwork.testnet,
    accountCommitmentHex: _hex(member['account_commitment'], 32),
  );
}

_ParsedContent _pqKeys(Map<String, dynamic> content) {
  _keys(content, const {'members'});
  final envelope = _object(_list(content['members'], 1).single);
  _keys(envelope, const {'global_ordinal', 'review'});
  final member = _object(envelope['review']);
  _keys(member, const {'network', 'account_commitment', 'key_count'});
  if (envelope['global_ordinal'] != 0 ||
      _network(member['network']) != SpendNetwork.testnet) {
    throw const FormatException();
  }
  return _ParsedContent(
    pqKeys: NativePqKeysContent._(
      keyCount: _positiveUint(member['key_count'], _maximumPqKeys),
    ),
    network: SpendNetwork.testnet,
    accountCommitmentHex: _hex(member['account_commitment'], 32),
  );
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

int _positiveUint(Object? value, int maximum) {
  final parsed = _uint(value, maximum);
  if (parsed == 0) throw const FormatException();
  return parsed;
}

int _positiveMoney(Object? value) => _positiveUint(value, _maximumMoney);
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
    for (var i = 0; i < source.length; i += 2)
      int.parse(source.substring(i, i + 2), radix: 16),
  ]);
}

String _boundedText(Object? value, int maximumBytes) {
  if (value is! String ||
      value.isEmpty ||
      utf8.encode(value).length > maximumBytes) {
    throw const FormatException();
  }
  return value;
}

String _roundName(Object? value) {
  final name = _boundedText(value, _maximumRoundNameBytes);
  if (name.runes.any(
    (rune) =>
        rune == 0 ||
        rune == 0x0a ||
        rune == 0x0b ||
        rune == 0x0c ||
        rune == 0x0d ||
        rune == 0x85 ||
        rune == 0x61c ||
        rune == 0x200e ||
        rune == 0x200f ||
        rune == 0x2028 ||
        rune == 0x2029 ||
        (rune >= 0x202a && rune <= 0x202e) ||
        (rune >= 0x2066 && rune <= 0x2069),
  )) {
    throw const FormatException();
  }
  return name;
}

void _quantized(int raw, int delegated, int ballots) {
  if (delegated != ballots * _votingUnitZat ||
      raw < delegated ||
      raw - delegated >= _votingUnitZat) {
    throw const FormatException();
  }
}

SpendNetwork _network(Object? value) => switch (value) {
  'mainnet' => SpendNetwork.mainnet,
  'testnet' => SpendNetwork.testnet,
  _ => throw const FormatException(),
};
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
  'sapling' => SpendPool.sapling,
  'orchard' => SpendPool.orchard,
  'ironwood' => SpendPool.ironwood,
  _ => throw const FormatException(),
};
