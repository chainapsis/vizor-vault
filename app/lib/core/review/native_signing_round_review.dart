import 'dart:convert';

import '../qr/response_limits.dart';
import '../wallet/hybrid_address.dart';
import 'native_spend_review.dart';
import 'review_format.dart' show escapeMemoControls;
import 'signing_review_keys.dart';
import 'spend_review.dart';
import 'review_projection_failure.dart';

part 'round_codes.dart';
part 'shielded_round_review.dart';

const _maximumMoney = ResponseLimits.maximumMoney;
const _maximumRoundNameBytes = ResponseLimits.maximumRoundNameBytes;
const _maximumAddressBytes = ResponseLimits.maximumRoundAddressBytes;
const _maximumBallots = ResponseLimits.maximumBallots;
final _lowerHex = RegExp(r'^[0-9a-f]+$');

enum NativeSigningRoundPurpose {
  payment,
  votingDelegation,
  keySwitch,
  pqShielded,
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

/// Display amounts Rust derives from one member's verified outputs. Rust
/// rereads each against the member before native receives the review.
final class MemberReviewAmounts {
  const MemberReviewAmounts({
    required this.destinationZat,
    required this.changeZat,
    required this.unlistedChangeZat,
  });

  factory MemberReviewAmounts._decode(Object? raw) {
    final value = _object(raw);
    _keys(value, const {
      'destination_zat',
      'change_zat',
      'unlisted_change_zat',
    });
    return MemberReviewAmounts(
      destinationZat: _uint(value['destination_zat'], _maximumMoney),
      changeZat: _uint(value['change_zat'], _maximumMoney),
      unlistedChangeZat: _uint(value['unlisted_change_zat'], _maximumMoney),
    );
  }

  /// The paying outputs, or the owned destinations of a move.
  final int destinationZat;

  /// Owned internal outputs.
  final int changeZat;

  /// Change that is not already shown as a destination.
  final int unlistedChangeZat;
}

final class NativeSigningRoundMember {
  const NativeSigningRoundMember._({
    required this.ordinal,
    required this.reviewHashHex,
    required this.changeIndexUnusual,
    required this.coinFunding,
    required this.amounts,
    required this.review,
  });
  final int ordinal;
  final String reviewHashHex;
  final bool changeIndexUnusual;
  final CoinFunding? coinFunding;
  final MemberReviewAmounts amounts;
  final NativeSpendReview review;
}

final class NativeVotingRoundMember {
  const NativeVotingRoundMember._({
    required this.ordinal,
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
  final int ordinal;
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

final class NativeSigningRoundReview {
  factory NativeSigningRoundReview.fromNative(
    Object? value, {
    required String expectedBinding,
  }) {
    try {
      final map = _object(value);
      _keys(map, signingReviewEnvelopeKeys);
      // A member cannot exceed the encoded envelope that contains it.
      final byteCount = JsonUtf8Encoder().convert(map).length;
      if (byteCount > ResponseLimits.maximumReviewBytes ||
          _uint(map['schema_version'], 1) != 1 ||
          map['profile'] != 'signing_request') {
        throw const FormatException();
      }
      final content = _object(map['content']);
      final binding = _hex(map['review_binding'], 32);
      if (binding != expectedBinding) throw const FormatException();
      final operationId = _hex(map['operation_id'], 32);
      final requestDigest = _hex(map['request_digest'], 32);
      final network = decodeSpendNetwork(map['network']);
      final accountCommitment = _hex(map['account_commitment'], 32);
      final memberCount = _uint(
        map['member_count'],
        ResponseLimits.maximumMembers,
      );
      const maximumBytes = ResponseLimits.maximumResponseBytes;
      const maximumFrames = ResponseLimits.maximumFrames;
      final geometry = _object(map['projected_response_geometry']);
      _keys(geometry, projectedResponseGeometryKeys);
      final projectedBytes = _uint(geometry['canonical_bytes'], maximumBytes);
      final projectedFragments = _uint(
        geometry['fragment_count'],
        maximumFrames,
      );
      if (projectedBytes == 0 ||
          projectedFragments == 0 ||
          geometry['max_qr_side'] != null ||
          geometry['qr_payload_bytes'] != null) {
        throw const FormatException();
      }
      // Rust rereads member count, ordinals and every member's network and
      // account against the envelope before native receives this JSON. The
      // first member stands for the content here.
      final purpose = _roundPurpose(map['purpose']);
      final parsed = switch (purpose) {
        NativeSigningRoundPurpose.payment => _payment(
          content,
          envelopeBytes: byteCount,
        ),
        NativeSigningRoundPurpose.votingDelegation => _voting(content),
        NativeSigningRoundPurpose.keySwitch ||
        NativeSigningRoundPurpose.pqShielded when memberCount == 1 =>
          ShieldedRoundReview._decode(
            content,
            purpose,
            network,
            accountCommitment,
          ),
        _ => throw const FormatException(),
      };
      if (parsed.network != network ||
          parsed.accountCommitmentHex != accountCommitment) {
        throw const FormatException();
      }
      return NativeSigningRoundReview._(
        content: parsed,
        operationId: operationId,
        requestDigest: requestDigest,
        memberCount: memberCount,
        reviewBinding: binding,
        projectedResponseBytes: projectedBytes,
        projectedResponseFragments: projectedFragments,
      );
    } on ReviewProjectionFailure {
      rethrow;
    } catch (_) {
      throw const FormatException('Invalid native signing round review');
    }
  }

  const NativeSigningRoundReview._({
    required this.content,
    required this.operationId,
    required this.requestDigest,
    required this.memberCount,
    required this.reviewBinding,
    required this.projectedResponseBytes,
    required this.projectedResponseFragments,
  });

  final NativeSigningRoundContent content;
  final String operationId;
  final String requestDigest;
  final int memberCount;
  final String reviewBinding;
  final int projectedResponseBytes;
  final int projectedResponseFragments;
  NativeSigningRoundPurpose get purpose => switch (content) {
    ShieldedRoundReview(:final purpose) => purpose,
    _PaymentContent() => NativeSigningRoundPurpose.payment,
    NativeVotingRoundContent() => NativeSigningRoundPurpose.votingDelegation,
  };
  SpendNetwork get network => content.network;
  String get accountCommitmentHex => content.accountCommitmentHex;
  _PaymentContent get _paymentContent => content as _PaymentContent;
  NativeVotingRoundContent? get voting => content is NativeVotingRoundContent
      ? content as NativeVotingRoundContent
      : null;

  ShieldedRoundReview? get shielded => switch (content) {
    final ShieldedRoundReview review => review,
    _ => null,
  };

  bool get isPayment => purpose == NativeSigningRoundPurpose.payment;
  bool get isVoting => purpose == NativeSigningRoundPurpose.votingDelegation;
  PaymentPresentation get presentation => _paymentContent.presentation;
  int get feeZat => shielded?.feeZat ?? _paymentContent.feeZat;
  bool get feeAboveStandard => shielded == null
      ? _paymentContent.feeAboveStandard
      : shielded!.feeWarning == ShieldedFeeWarning.aboveStandard;
  bool get changeIndexUnusual => _paymentContent.changeIndexUnusual;
  int get totalLeavingZat =>
      shielded?.totalLeavingZat ?? _paymentContent.totalLeavingZat;
  List<NativeSigningRoundPool> get pools => _paymentContent.pools;
  List<NativeSigningRoundMember> get members => _paymentContent.members;
  List<NativeSigningRoundIntermediate> get intermediates =>
      _paymentContent.intermediates;
  int get externalOutgoingZat => presentation.externalOutgoingZat;

  /// Whether the verified round consumes this output as dependency funding.
  bool isIntermediateOutput(int parentOrdinal, SpendOutput output) =>
      intermediates.any(
        (link) =>
            link.parentOrdinal == parentOrdinal &&
            link.pool == output.pool &&
            link.actionIndex == output.actionIndex,
      );

  /// Whether any member contains a verified externally owned payment output,
  /// or a post-quantum payment claimed as this vault's that still counts as
  /// leaving until signing proves its key.
  ///
  /// Output role, rather than its amount, distinguishes a zero-value external
  /// payment from an internal move for presentation.
  bool get hasExternalPayment =>
      isPayment &&
      members.any(
        (member) => member.review.review.paymentDestinations.any(
          (output) =>
              (output.role == SpendOutputRole.externalPayment ||
                  output.role == SpendOutputRole.claimedOwnPayment) &&
              !isIntermediateOutput(member.ordinal, output),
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
                      !isIntermediateOutput(member.ordinal, output),
                ),
          ));

  bool get allMembersShielding =>
      isPayment && presentation.action == PaymentAction.shielding;

  bool get hasCoinFunding => isPayment && presentation.coinFunding != null;

  bool get hasQuantumSafeInputs =>
      isPayment &&
      members.any(
        (member) => member.review.review.quantumSafeInputs.isNotEmpty,
      );

  /// Canonical round responses include key 11 exactly for Sapling signatures.
  /// This uses the immutable approval-bound review's required signature set.
  bool get disclosesSaplingViewing =>
      isPayment &&
      members.any(
        (member) => member.review.review.requiredSignatures.any(
          (signature) => signature.pool == SpendSignaturePool.sapling,
        ),
      );

  /// Verified shielded value increase summed across all round members.
  int get shieldedValueIncreaseZat => members.fold(
    0,
    (sum, member) => sum + member.review.review.shieldedValueIncreaseZat,
  );

  bool get allMembersInternalMove =>
      isPayment &&
      switch (presentation.action) {
        PaymentAction.move ||
        PaymentAction.moveIn ||
        PaymentAction.moveOut ||
        PaymentAction.shielding => true,
        _ => false,
      };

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
                  isIntermediateOutput(member.ordinal, output)
                  ? memberSum
                  : memberSum + output.amountZat,
            ),
  );
}

enum PaymentAction { send, move, moveIn, moveOut, shielding, texPayment }

enum CoinFunding { quantumSafe, transparent, mixed }

CoinFunding _coinFunding(Object? value, {bool aggregate = false}) =>
    switch (value) {
      'quantum_safe' => CoinFunding.quantumSafe,
      'transparent' => CoinFunding.transparent,
      'mixed' when aggregate => CoinFunding.mixed,
      _ => throw const FormatException(),
    };

enum CoinWarning {
  payment,
  batchPayment,
  batchPaymentCrossPool,
  shieldedRecipient,
  shieldedRecipientPublicReturn,
  texPayment,
  moveIn,
  moveOut,
  shielding,
  move,
}

final class PaymentPresentation {
  const PaymentPresentation._(
    this.action,
    this.headlineZat,
    this.recipientCount,
    this.coinFunding,
    this.coinWarning,
    this.publicRecipientCount,
    this.externalOutgoingZat,
    this.unlistedChangeZat,
    this.vaultFundsZat,
  );

  final PaymentAction action;
  final int headlineZat;
  final int recipientCount;
  final CoinFunding? coinFunding;
  final CoinWarning? coinWarning;
  final int? publicRecipientCount;

  /// External outputs across the verified aggregate pools.
  final int externalOutgoingZat;

  /// Round change outside the shown destinations and verified intermediates.
  final int unlistedChangeZat;

  /// The temporary-address transfer and its fee, only for a TEX payment.
  final int? vaultFundsZat;

  factory PaymentPresentation._decode(Object? raw, {required bool coinFunded}) {
    final value = _object(raw);
    final warning = switch (value['coin_warning']) {
      'payment' => CoinWarning.payment,
      'batch_payment' => CoinWarning.batchPayment,
      'batch_payment_cross_pool' => CoinWarning.batchPaymentCrossPool,
      'shielded_recipient' => CoinWarning.shieldedRecipient,
      'shielded_recipient_public_return' =>
        CoinWarning.shieldedRecipientPublicReturn,
      'tex_payment' => CoinWarning.texPayment,
      'move_in' => CoinWarning.moveIn,
      'move_out' => CoinWarning.moveOut,
      'shielding' => CoinWarning.shielding,
      'move' => CoinWarning.move,
      null when !coinFunded => null,
      _ => throw const FormatException(),
    };
    final batch =
        warning == CoinWarning.batchPayment ||
        warning == CoinWarning.batchPaymentCrossPool;
    final tex = value['action'] == 'tex_payment';
    _keys(value, {
      'action',
      'headline_zat',
      'recipient_count',
      'external_outgoing_zat',
      'unlisted_change_zat',
      if (tex) 'vault_funds_zat',
      if (coinFunded) ...{'coin_funding', 'coin_warning'},
      if (batch) 'public_recipient_count',
    });
    final recipients = _uint(value['recipient_count'], 0xffffffff);
    return PaymentPresentation._(
      switch (value['action']) {
        'send' => PaymentAction.send,
        'move' => PaymentAction.move,
        'move_in' => PaymentAction.moveIn,
        'move_out' => PaymentAction.moveOut,
        'shielding' => PaymentAction.shielding,
        'tex_payment' => PaymentAction.texPayment,
        _ => throw const FormatException(),
      },
      _uint(value['headline_zat'], _maximumMoney),
      recipients,
      coinFunded ? _coinFunding(value['coin_funding'], aggregate: true) : null,
      warning,
      batch ? _uint(value['public_recipient_count'], recipients) : null,
      _uint(value['external_outgoing_zat'], _maximumMoney),
      _uint(value['unlisted_change_zat'], _maximumMoney),
      tex ? _uint(value['vault_funds_zat'], _maximumMoney) : null,
    );
  }
}

final class _PaymentContent extends NativeSigningRoundContent {
  final PaymentPresentation presentation;
  const _PaymentContent({
    required this.presentation,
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
  required int envelopeBytes,
}) {
  _keys(content, paymentReviewContentKeys);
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
          pool: decodeSpendPool(item['pool']),
          inputZat: _uint(item['input_zat'], _maximumMoney),
          ownedOutputZat: _uint(item['owned_output_zat'], _maximumMoney),
          externalOutputZat: _uint(item['external_output_zat'], _maximumMoney),
          netZat: _signedDecimal(item['net_zat']),
        );
      })
      .toList(growable: false);
  if (pools.isEmpty ||
      pools.map((pool) => pool.pool).toSet().length != pools.length) {
    throw const FormatException();
  }
  final rawMembers = _list(content['members'], ResponseLimits.maximumMembers);
  if (rawMembers.isEmpty) throw const FormatException();
  final members = <NativeSigningRoundMember>[];
  String? accountCommitment;
  for (var index = 0; index < rawMembers.length; index++) {
    final envelope = _object(rawMembers[index]);
    final ordinal = _uint(envelope['ordinal'], 0xffffffff);
    final terminalChangeIndexUnusual = envelope['change_index_unusual'];
    if (terminalChangeIndexUnusual is! bool) throw const FormatException();
    final member = _object(envelope['review']);
    if (envelopeBytes > ResponseLimits.maximumMemberJsonBytes &&
        JsonUtf8Encoder().convert(member).length >
            ResponseLimits.maximumMemberJsonBytes) {
      throw const FormatException();
    }
    final decoded = NativeSpendReview.fromRoundMember(member);
    final coinFunded = decoded.review.isCoinFundedV7;
    _keys(envelope, {
      'ordinal',
      'change_index_unusual',
      'amounts',
      'review',
      if (coinFunded) 'coin_funding',
    });
    final reviewHash = member['review_hash'] as String;
    accountCommitment ??= member['account_commitment'] as String;
    members.add(
      NativeSigningRoundMember._(
        ordinal: ordinal,
        reviewHashHex: reviewHash,
        changeIndexUnusual: terminalChangeIndexUnusual,
        coinFunding: coinFunded ? _coinFunding(envelope['coin_funding']) : null,
        amounts: MemberReviewAmounts._decode(envelope['amounts']),
        review: decoded,
      ),
    );
  }
  final fee = _uint(content['fee_zat'], _maximumMoney);
  final feeAboveStandard = content['fee_above_standard'];
  final changeIndexUnusual = content['change_index_unusual'];
  if (feeAboveStandard is! bool || changeIndexUnusual is! bool) {
    throw const FormatException();
  }
  final leaving = _uint(content['total_leaving_zat'], _maximumMoney);
  final intermediates = <NativeSigningRoundIntermediate>[];
  for (final value in _list(
    content['verified_intermediates'],
    ResponseLimits.maximumIntermediates,
  )) {
    final item = _object(value);
    _keys(item, const {'parent_ordinal', 'pool', 'action_index', 'value_zat'});
    final parent = _uint(item['parent_ordinal'], 0xffffffff);
    final pool = decodeSpendPool(item['pool']);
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
    presentation: PaymentPresentation._decode(
      content['presentation'],
      coinFunded: members.any((member) => member.coinFunding != null),
    ),
    feeZat: fee,
    feeAboveStandard: feeAboveStandard,
    changeIndexUnusual: changeIndexUnusual,
    totalLeavingZat: leaving,
    pools: List.unmodifiable(pools),
    members: List.unmodifiable(members),
    intermediates: List.unmodifiable(intermediates),
    network: members.first.review.review.network,
    accountCommitmentHex: accountCommitment!,
  );
}

NativeVotingRoundContent _voting(Map<String, dynamic> content) {
  _keys(content, votingReviewContentKeys);
  final roundId = _hex(content['round_id'], 32);
  final roundName = _roundName(content['round_name']);
  final snapshot = _uint(content['snapshot_height'], 0xffffffff);
  final address = _boundedText(content['hotkey_address'], _maximumAddressBytes);
  final receiver = _hex(content['hotkey_receiver'], 43);
  final raw = _positiveMoney(content['raw_amount_zat']);
  final delegated = _positiveMoney(content['delegated_amount_zat']);
  final ballots = _positiveUint(content['ballot_count'], _maximumBallots);
  final rawMembers = _list(content['members'], ResponseLimits.maximumMembers);
  if (rawMembers.isEmpty) throw const FormatException();
  // Rust rereads every member against the aggregate round facts.
  final members = <NativeVotingRoundMember>[];
  for (var index = 0; index < rawMembers.length; index++) {
    final envelope = _object(rawMembers[index]);
    _keys(envelope, const {'ordinal', 'review'});
    final ordinal = _uint(envelope['ordinal'], 0xffffffff);
    final member = _object(envelope['review']);
    _keys(member, votingMemberReviewKeys);
    if (_uint(member['schema_version'], 1) != 1) throw const FormatException();
    final memberNetwork = decodeSpendNetwork(member['network']);
    final memberAccount = _hex(member['account_commitment'], 32);
    final memberConsensusBranchId = _uint(
      member['consensus_branch_id'],
      0xffffffff,
    );
    final memberRaw = _positiveMoney(member['raw_amount_zat']);
    final memberDelegated = _positiveMoney(member['delegated_amount_zat']);
    final memberBallots = _positiveUint(
      member['ballot_count'],
      _maximumBallots,
    );
    final memberRound = _hex(member['round_id'], 32);
    final memberName = _roundName(member['round_name']);
    final memberSnapshot = _uint(member['snapshot_height'], 0xffffffff);
    final memberAddress = _boundedText(
      member['hotkey_address'],
      _maximumAddressBytes,
    );
    final memberReceiver = _hex(member['hotkey_receiver'], 43);
    members.add(
      NativeVotingRoundMember._(
        ordinal: ordinal,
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
    network: members.first.network,
    accountCommitmentHex: members.first.accountCommitmentHex,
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

String _boundedText(Object? value, int maximumBytes) {
  if (value is! String ||
      value.isEmpty ||
      utf8.encode(value).length > maximumBytes) {
    throw const FormatException();
  }
  return value;
}

// Rust admits only NFC titles without invisible or non-text scalars and
// rereads the projected title; Dart bounds its size.
String _roundName(Object? value) => _boundedText(value, _maximumRoundNameBytes);

int _signedDecimal(Object? value) {
  if (value is! String || !RegExp(r'^-?(0|[1-9][0-9]*)$').hasMatch(value)) {
    throw const FormatException();
  }
  final parsed = int.parse(value);
  if (parsed.abs() > _maximumMoney) throw const FormatException();
  return parsed;
}
