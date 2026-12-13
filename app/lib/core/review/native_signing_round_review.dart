import 'dart:convert';

import 'native_spend_review.dart';
import 'spend_review.dart';

const _maximumRoundReviewBytes = 256 * 1024;
const _maximumResponseEnvelopeBytes = 70 * 1024;

/// Frames of a signed round response at its primary density. Native code holds
/// the same bound.
const maximumSigningRoundResponseFrames = 40;
const _maximumMembers = 64;
const _maximumMoney = 2100000000000000;
const _maximumRoundNameBytes = 384;
const _maximumAddressBytes = 128;
const _votingUnitZat = 12500000;
const _maximumPqOutputs = 16;
const _maximumBallots = _maximumMoney ~/ _votingUnitZat;
final _lowerHex = RegExp(r'^[0-9a-f]+$');

enum NativeSigningRoundPurpose { payment, votingDelegation, pqTransparent }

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

sealed class NativeSigningRoundContent {
  const NativeSigningRoundContent({
    required this.network,
    required this.accountCommitmentHex,
  });

  final SpendNetwork network;
  final String accountCommitmentHex;
}

final class NativeVotingRoundContent extends NativeSigningRoundContent {
  const NativeVotingRoundContent._({
    required super.network,
    required super.accountCommitmentHex,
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

enum PqReviewAction { send, moveIn, moveOut, shielding }

enum PqInputKind { transparent, quantumSafe }

enum PqOutputRole { recipient, claimedChange, verifiedReturn }

final class NativePqTransparentOutput {
  const NativePqTransparentOutput._({
    required this.kind,
    required this.address,
    required this.amountZat,
    required this.role,
    required this.headline,
  });
  final NativePqTransparentOutputKind kind;
  final String address;
  final int amountZat;
  final PqOutputRole role;
  final bool headline;

  bool get isQuantumSafe => kind == NativePqTransparentOutputKind.quantumSafe;
  bool get isShielded => kind == NativePqTransparentOutputKind.shielded;
}

final class NativePqTransparentContent extends NativeSigningRoundContent {
  const NativePqTransparentContent._({
    required super.network,
    required super.accountCommitmentHex,
    required this.action,
    required this.inputKind,
    required this.inputZat,
    required this.headlineZat,
    required this.recipientCount,
    required this.feeZat,
    required this.feeAboveStandard,
    required this.changeIndexUnusual,
    required this.totalLeavingZat,
    required this.keptZat,
    required this.expiryHeight,
    required this.outputs,
  });

  final PqReviewAction action;
  final PqInputKind inputKind;
  final int inputZat;
  final int headlineZat;
  final int recipientCount;
  final int feeZat;
  final bool feeAboveStandard;
  final bool changeIndexUnusual;
  final int totalLeavingZat;
  final int keptZat;
  final int expiryHeight;
  final List<NativePqTransparentOutput> outputs;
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
      final projectedFragments = _uint(
        geometry['fragment_count'],
        maximumSigningRoundResponseFrames,
      );
      if (projectedBytes == 0 ||
          projectedFragments == 0 ||
          geometry['max_qr_side'] != null ||
          geometry['qr_payload_bytes'] != null) {
        throw const FormatException();
      }
      final parsed = switch (map['purpose']) {
        'payment' => _payment(
          content,
          firstOrdinal: firstOrdinal,
          endOrdinal: endOrdinal,
        ),
        'voting_delegation' => _voting(
          content,
          firstOrdinal: firstOrdinal,
          endOrdinal: endOrdinal,
        ),
        'pq_transparent'
            when roundCount == 1 && firstOrdinal == 0 && endOrdinal == 1 =>
          _pqTransparent(content),
        _ => throw const FormatException(),
      };
      return NativeSigningRoundReview._(
        content: parsed,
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
      );
    } catch (_) {
      throw const FormatException('Invalid native signing round review');
    }
  }

  const NativeSigningRoundReview._({
    required this.content,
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
  });

  final NativeSigningRoundContent content;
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
  NativeSigningRoundPurpose get purpose => switch (content) {
    _PaymentContent() => NativeSigningRoundPurpose.payment,
    NativeVotingRoundContent() => NativeSigningRoundPurpose.votingDelegation,
    NativePqTransparentContent() => NativeSigningRoundPurpose.pqTransparent,
  };
  SpendNetwork get network => content.network;
  String get accountCommitmentHex => content.accountCommitmentHex;
  _PaymentContent get _paymentContent => content as _PaymentContent;
  NativeVotingRoundContent? get voting => content is NativeVotingRoundContent
      ? content as NativeVotingRoundContent
      : null;
  NativePqTransparentContent? get pqTransparent =>
      content is NativePqTransparentContent
      ? content as NativePqTransparentContent
      : null;

  bool get isPayment => purpose == NativeSigningRoundPurpose.payment;
  bool get isVoting => purpose == NativeSigningRoundPurpose.votingDelegation;
  int get feeZat => _paymentContent.feeZat;
  bool get feeAboveStandard => _paymentContent.feeAboveStandard;
  bool get changeIndexUnusual => _paymentContent.changeIndexUnusual;
  int get totalLeavingZat =>
      pqTransparent?.totalLeavingZat ?? _paymentContent.totalLeavingZat;
  List<NativeSigningRoundPool> get pools => _paymentContent.pools;
  List<NativeSigningRoundMember> get members => _paymentContent.members;
  List<NativeSigningRoundIntermediate> get intermediates =>
      _paymentContent.intermediates;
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

final class _PaymentContent extends NativeSigningRoundContent {
  const _PaymentContent({
    required super.network,
    required super.accountCommitmentHex,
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

_PaymentContent _payment(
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
  return _PaymentContent(
    feeZat: fee,
    feeAboveStandard: feeAboveStandard,
    changeIndexUnusual: changeIndexUnusual,
    totalLeavingZat: leaving,
    pools: List.unmodifiable(pools),
    members: List.unmodifiable(members),
    intermediates: List.unmodifiable(intermediates),
    network: network!,
    accountCommitmentHex: accountCommitment!,
  );
}

NativeVotingRoundContent _voting(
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
  return NativeVotingRoundContent._(
    roundIdHex: roundId,
    roundName: roundName,
    snapshotHeight: snapshot,
    hotkeyAddress: address,
    hotkeyReceiverHex: receiver,
    rawAmountZat: raw,
    delegatedAmountZat: delegated,
    ballotCount: ballots,
    members: List.unmodifiable(members),
    network: network!,
    accountCommitmentHex: account!,
  );
}

/// Rust admits requests and projects every amount, output role and warning.
/// Decode the closed presentation here without reclassifying the transaction.
NativePqTransparentContent _pqTransparent(Map<String, dynamic> content) {
  _keys(content, const {
    'network',
    'account_commitment',
    'expiry_height',
    'input_kind',
    'input_zat',
    'action',
    'headline_zat',
    'recipient_count',
    'fee_zat',
    'fee_above_standard',
    'change_index_unusual',
    'total_leaving_zat',
    'kept_zat',
    'outputs',
  });
  final network = _network(content['network']);
  final outputs = _list(content['outputs'], _maximumPqOutputs);
  if (network != SpendNetwork.testnet || outputs.isEmpty) {
    throw const FormatException();
  }
  return NativePqTransparentContent._(
    network: network,
    accountCommitmentHex: _hex(content['account_commitment'], 32),
    expiryHeight: _positiveUint(content['expiry_height'], 0xffffffff),
    inputKind: switch (content['input_kind']) {
      'transparent' => PqInputKind.transparent,
      'pq_transparent' => PqInputKind.quantumSafe,
      _ => throw const FormatException(),
    },
    inputZat: _positiveMoney(content['input_zat']),
    action: switch (content['action']) {
      'send' => PqReviewAction.send,
      'move_in' => PqReviewAction.moveIn,
      'move_out' => PqReviewAction.moveOut,
      'shielding' => PqReviewAction.shielding,
      _ => throw const FormatException(),
    },
    headlineZat: _positiveMoney(content['headline_zat']),
    recipientCount: _uint(content['recipient_count'], _maximumPqOutputs),
    feeZat: _uint(content['fee_zat'], _maximumMoney),
    feeAboveStandard: content['fee_above_standard'] as bool,
    changeIndexUnusual: content['change_index_unusual'] as bool,
    totalLeavingZat: _uint(content['total_leaving_zat'], _maximumMoney),
    keptZat: _uint(content['kept_zat'], _maximumMoney),
    outputs: List.unmodifiable(outputs.map(_pqOutput)),
  );
}

NativePqTransparentOutput _pqOutput(Object? value) {
  final output = _object(value);
  _keys(output, const {'kind', 'address', 'amount_zat', 'role', 'headline'});
  final address = _boundedText(output['address'], _maximumAddressBytes);
  if (address.codeUnits.any((unit) => unit < 0x21 || unit > 0x7e)) {
    throw const FormatException();
  }
  return NativePqTransparentOutput._(
    kind: switch (output['kind']) {
      'pq_transparent' => NativePqTransparentOutputKind.quantumSafe,
      'transparent' => NativePqTransparentOutputKind.transparent,
      'transparent_change' => NativePqTransparentOutputKind.transparentChange,
      'shielded' => NativePqTransparentOutputKind.shielded,
      _ => throw const FormatException(),
    },
    address: address,
    amountZat: _positiveMoney(output['amount_zat']),
    role: switch (output['role']) {
      'recipient' => PqOutputRole.recipient,
      'claimed_change' => PqOutputRole.claimedChange,
      'verified_return' => PqOutputRole.verifiedReturn,
      _ => throw const FormatException(),
    },
    headline: output['headline'] as bool,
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
