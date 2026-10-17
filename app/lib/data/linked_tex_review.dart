import 'dart:collection';

import 'spend_review.dart';

const _maximumMoney = 2100000000000000;
const _maximumUint32 = 0xffffffff;

/// Immutable, native-validated presentation for one linked TEX payment.
///
/// Native code remains responsible for validating the two PCZTs and binding
/// these fields to the linked digest and review hash. Dart accepts only the
/// exact presentation shape needed to render that frozen decision.
final class LinkedTexReview {
  factory LinkedTexReview.fromNative(Object? value) {
    try {
      final source = _exactMap(value, _keys);
      final network = switch (source['network']) {
        'testnet' => SpendNetwork.testnet,
        'mainnet' => SpendNetwork.mainnet,
        _ => throw const FormatException(),
      };
      final accountCommitment = _bytes(source['account_commitment'], 32);
      final recipientHash = _bytes(source['recipient_p2pkh_hash'], 20);
      final expiryHeight = _uint(source['expiry_height'], _maximumUint32);
      final fundingInputZat = _uint(source['funding_input_zat'], _maximumMoney);
      final shieldedChangeZat = _uint(
        source['shielded_change_zat'],
        _maximumMoney,
      );
      final ephemeralValueZat = _uint(
        source['ephemeral_value_zat'],
        _maximumMoney,
      );
      final fundingFeeZat = _uint(source['funding_fee_zat'], _maximumMoney);
      final recipientValueZat = _uint(
        source['recipient_value_zat'],
        _maximumMoney,
      );
      final paymentFeeZat = _uint(source['payment_fee_zat'], _maximumMoney);
      final totalDebitZat = _uint(source['total_debit_zat'], _maximumMoney);
      final ephemeralIndex = _uint(source['ephemeral_index'], 0x7fffffff);
      final ephemeralOutputIndex = _uint(
        source['ephemeral_output_index'],
        _maximumUint32,
      );
      final recipientTexAddress = source['recipient_tex_address'];
      if (recipientTexAddress is! String ||
          !RegExp(
            network == SpendNetwork.mainnet
                ? r'^tex1[023456789acdefghjklmnpqrstuvwxyz]{38}$'
                : r'^textest1[023456789acdefghjklmnpqrstuvwxyz]{38}$',
          ).hasMatch(recipientTexAddress) ||
          fundingInputZat == 0 ||
          recipientValueZat == 0 ||
          ephemeralOutputIndex != 0 ||
          fundingInputZat !=
              shieldedChangeZat + ephemeralValueZat + fundingFeeZat ||
          ephemeralValueZat != recipientValueZat + paymentFeeZat ||
          totalDebitZat != recipientValueZat + fundingFeeZat + paymentFeeZat ||
          fundingInputZat - shieldedChangeZat != totalDebitZat) {
        throw const FormatException();
      }
      return LinkedTexReview._(
        network: network,
        accountCommitment: accountCommitment,
        expiryHeight: expiryHeight,
        fundingInputZat: fundingInputZat,
        shieldedChangeZat: shieldedChangeZat,
        ephemeralValueZat: ephemeralValueZat,
        fundingFeeZat: fundingFeeZat,
        recipientValueZat: recipientValueZat,
        paymentFeeZat: paymentFeeZat,
        totalDebitZat: totalDebitZat,
        ephemeralIndex: ephemeralIndex,
        ephemeralOutputIndex: ephemeralOutputIndex,
        recipientP2pkhHash: recipientHash,
        recipientTexAddress: recipientTexAddress,
      );
    } catch (_) {
      throw const FormatException('Invalid linked TEX review');
    }
  }

  const LinkedTexReview._({
    required this.network,
    required this.accountCommitment,
    required this.expiryHeight,
    required this.fundingInputZat,
    required this.shieldedChangeZat,
    required this.ephemeralValueZat,
    required this.fundingFeeZat,
    required this.recipientValueZat,
    required this.paymentFeeZat,
    required this.totalDebitZat,
    required this.ephemeralIndex,
    required this.ephemeralOutputIndex,
    required this.recipientP2pkhHash,
    required this.recipientTexAddress,
  });

  static const profileName = 'linked_tex_v1';
  static const _keys = {
    'network',
    'account_commitment',
    'expiry_height',
    'funding_input_zat',
    'shielded_change_zat',
    'ephemeral_value_zat',
    'funding_fee_zat',
    'recipient_value_zat',
    'payment_fee_zat',
    'total_debit_zat',
    'ephemeral_index',
    'ephemeral_output_index',
    'recipient_p2pkh_hash',
    'recipient_tex_address',
  };

  final SpendNetwork network;
  final List<int> accountCommitment;
  final int expiryHeight;
  final int fundingInputZat;
  final int shieldedChangeZat;
  final int ephemeralValueZat;
  final int fundingFeeZat;
  final int recipientValueZat;
  final int paymentFeeZat;
  final int totalDebitZat;
  final int ephemeralIndex;
  final int ephemeralOutputIndex;
  final List<int> recipientP2pkhHash;
  final String recipientTexAddress;

  int get totalFeeZat => fundingFeeZat + paymentFeeZat;
  String get accountCommitmentHex => _hex(accountCommitment);
}

Map<String, dynamic> _exactMap(Object? value, Set<String> keys) {
  if (value is! Map ||
      value.length != keys.length ||
      value.keys.any((key) => key is! String || !keys.contains(key))) {
    throw const FormatException();
  }
  return Map<String, dynamic>.from(value);
}

List<int> _bytes(Object? value, int length) {
  if (value is! List ||
      value.length != length ||
      value.any((byte) => byte is! int || byte < 0 || byte > 255)) {
    throw const FormatException();
  }
  return UnmodifiableListView<int>(List<int>.from(value));
}

int _uint(Object? value, int maximum) {
  if (value is! int || value < 0 || value > maximum) {
    throw const FormatException();
  }
  return value;
}

String _hex(List<int> value) =>
    value.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
