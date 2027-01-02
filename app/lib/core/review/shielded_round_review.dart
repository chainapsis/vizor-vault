part of 'native_signing_round_review.dart';

enum ShieldedFeeWarning { aboveStandard, belowStandard }

/// Rebuilt HWKS facts for one transaction. There is no PCZT member list.
final class ShieldedRoundReview extends NativeSigningRoundContent {
  const ShieldedRoundReview._({
    required super.network,
    required super.accountCommitmentHex,
    required this.purpose,
    required this.hybridEncrypted,
    required this.requestFingerprint,
    required this.sighash,
    required this.account,
    required this.expiryHeight,
    required this.joinSplits,
    required this.fundedNotes,
    required this.inputZat,
    required this.feeZat,
    required this.feeWarning,
    required this.totalLeavingZat,
    required this.returnedZat,
    required this.recipients,
    required this.orchardSpends,
    required this.orchardReleasedZat,
    required this.splitAmountsZat,
    required this.ruleMinFeeZat,
  });

  final NativeSigningRoundPurpose purpose;
  final bool hybridEncrypted;
  final String requestFingerprint, sighash;
  final int account, expiryHeight, joinSplits, fundedNotes;
  final int inputZat, feeZat, totalLeavingZat, returnedZat;
  final ShieldedFeeWarning? feeWarning;
  final List<ShieldedRecipient> recipients;
  final int? orchardSpends;
  final int orchardReleasedZat;
  final List<int> splitAmountsZat;
  final int ruleMinFeeZat;

  bool get keySwitch => purpose == NativeSigningRoundPurpose.keySwitch;
  bool get selfUpgrade => keySwitch && recipients.isEmpty;
  int get headlineZat => selfUpgrade ? returnedZat : totalLeavingZat - feeZat;

  factory ShieldedRoundReview._decode(
    Map<String, dynamic> content,
    NativeSigningRoundPurpose purpose,
    SpendNetwork network,
    String commitment,
  ) {
    final switching = purpose == NativeSigningRoundPurpose.keySwitch;
    final hybrid = content.containsKey('hybrid_encrypted');
    if (hybrid && (switching || content['hybrid_encrypted'] != true)) {
      throw const FormatException();
    }
    final splits = _positiveUint(content['joinsplits'], switching ? 2 : 3);
    final splitPayment = !switching && splits > 1;
    _keys(content, {
      if (hybrid) 'hybrid_encrypted',
      'request_fingerprint',
      'sighash',
      'account',
      'expiry_height',
      'joinsplits',
      'input_zat',
      'funded_notes',
      'rule_min_fee_zat',
      'fee_zat',
      'fee_warning',
      'total_leaving_zat',
      'response_size_is_upper_bound',
      if (switching) ...{
        'self_upgrade_only',
        'moved_to_new_keys_zat',
        'external_outputs',
        'orchard_spends',
        'orchard_released_zat',
      } else ...{
        'total_inputs',
        'payment',
        'change_zat',
        if (splitPayment) 'split_amounts_zat',
      },
    });
    final orchard = switching
        ? _uint(content['orchard_spends'], 3 - splits)
        : null;
    final maxFundedNotes = orchard == null
        ? _positiveUint(content['total_inputs'], splits * 5)
        : (splits + orchard) * 10;
    final recipients = switching
        ? _list(
            content['external_outputs'],
            splits * 2,
          ).map(ShieldedRecipient._decode).toList()
        : [
            ShieldedRecipient._decode(
              content['payment'],
              hybridNetwork: hybrid ? network : null,
            ),
          ];
    final input = _positiveMoney(content['input_zat']);
    final leaving = _uint(content['total_leaving_zat'], _maximumMoney);
    final fee = _positiveMoney(content['fee_zat']);
    final returned = switching
        ? _uint(content['moved_to_new_keys_zat'], _maximumMoney)
        : _uint(content['change_zat'], _maximumMoney);
    final released = switching
        ? _uint(content['orchard_released_zat'], orchard == 0 ? 0 : input)
        : 0;
    final splitAmounts = splitPayment
        ? _list(
            content['split_amounts_zat'],
            splits,
          ).map(_positiveMoney).toList()
        : const <int>[];
    if (splitPayment &&
        (splitAmounts.length != splits ||
            splitAmounts.fold<int>(0, (sum, value) => sum + value) !=
                recipients.single.amountZat)) {
      throw const FormatException();
    }
    // Never show a self-only confirmation if any recipient or debit disagrees.
    if (content['response_size_is_upper_bound'] != switching ||
        (switching && content['self_upgrade_only'] != recipients.isEmpty) ||
        (switching && recipients.isEmpty && returned == 0) ||
        input != leaving + returned ||
        leaving !=
            recipients.fold<int>(
              fee,
              (sum, recipient) => sum + recipient.amountZat,
            )) {
      throw const FormatException();
    }
    return ShieldedRoundReview._(
      network: network,
      accountCommitmentHex: commitment,
      purpose: purpose,
      hybridEncrypted: hybrid,
      requestFingerprint: _hex(content['request_fingerprint'], 32),
      sighash: _hex(content['sighash'], 32),
      account: _uint(content['account'], 0xffffffff),
      expiryHeight: _positiveUint(content['expiry_height'], 499999999),
      joinSplits: splits,
      fundedNotes: _positiveUint(content['funded_notes'], maxFundedNotes),
      inputZat: input,
      feeZat: fee,
      feeWarning: switch (content['fee_warning']) {
        'above_standard' => ShieldedFeeWarning.aboveStandard,
        'below_standard' => ShieldedFeeWarning.belowStandard,
        null => null,
        _ => throw const FormatException(),
      },
      totalLeavingZat: leaving,
      returnedZat: returned,
      recipients: List.unmodifiable(recipients),
      orchardSpends: orchard,
      orchardReleasedZat: released,
      splitAmountsZat: List.unmodifiable(splitAmounts),
      ruleMinFeeZat: _uint(content['rule_min_fee_zat'], _maximumMoney),
    );
  }
}

final class ShieldedRecipient {
  const ShieldedRecipient._(this.address, this.amountZat, this.memo);
  final String address;
  final int amountZat;
  final String? memo;

  factory ShieldedRecipient._decode(
    Object? raw, {
    SpendNetwork? hybridNetwork,
  }) {
    final value = _object(raw);
    _keys(value, const {'address', 'amount_zat', 'memo'});
    final memo = value['memo'];
    final address = value['address'];
    if (hybridNetwork != null &&
        (address is! String || !isHybridAddress(address, hybridNetwork.name))) {
      throw const FormatException();
    }
    return ShieldedRecipient._(
      hybridNetwork != null
          ? address as String
          : _boundedText(address, ResponseLimits.maximumReviewAddressBytes),
      _positiveMoney(value['amount_zat']),
      memo == null ? null : escapeMemoControls(_boundedText(memo, 512)),
    );
  }
}
