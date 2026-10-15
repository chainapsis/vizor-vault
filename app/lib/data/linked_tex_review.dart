part of 'review.dart';

class LinkedTexReview implements ReviewedOperation {
  factory LinkedTexReview.fromNative(Map<String, dynamic> response) {
    try {
      const keys = {
        'ok',
        'handle',
        'profile',
        'review',
        'linkedDigest',
        'reviewHash',
      };
      final handle = response['handle'];
      final linkedDigest = response['linkedDigest'];
      final reviewHash = response['reviewHash'];
      final fields = _freezeJson(response['review']);
      if (response.length != keys.length ||
          !response.keys.every(keys.contains) ||
          response['ok'] != true ||
          response['profile'] != profileName ||
          handle is! String ||
          linkedDigest is! String ||
          reviewHash is! String ||
          ![handle, linkedDigest, reviewHash].every(_hex64) ||
          fields is! Map<String, dynamic>) {
        throw const FormatException('Invalid linked TEX review envelope');
      }
      final review = LinkedTexReview._(
        handle: handle,
        linkedDigest: linkedDigest,
        reviewHash: reviewHash,
        fields: fields,
      );
      review._validate();
      return review;
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('Invalid linked TEX review');
    }
  }

  LinkedTexReview._({
    required this.handle,
    required this.linkedDigest,
    required this.reviewHash,
    required this.fields,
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
  static const _amountKeys = {
    'funding_input_zat',
    'shielded_change_zat',
    'ephemeral_value_zat',
    'funding_fee_zat',
    'recipient_value_zat',
    'payment_fee_zat',
    'total_debit_zat',
  };

  @override
  final String handle;
  @override
  final String reviewHash;
  final String linkedDigest;
  final Map<String, dynamic> fields;

  int get fundingInputZat => fields['funding_input_zat'] as int;
  int get shieldedChangeZat => fields['shielded_change_zat'] as int;
  int get ephemeralValueZat => fields['ephemeral_value_zat'] as int;
  int get fundingFeeZat => fields['funding_fee_zat'] as int;
  int get recipientValueZat => fields['recipient_value_zat'] as int;
  int get paymentFeeZat => fields['payment_fee_zat'] as int;
  int get totalDebitZat => fields['total_debit_zat'] as int;
  int get totalFeeZat => fundingFeeZat + paymentFeeZat;
  int get expiryHeight => fields['expiry_height'] as int;
  int get ephemeralIndex => fields['ephemeral_index'] as int;
  String get recipientTexAddress => fields['recipient_tex_address'] as String;
  String get accountCommitmentHex =>
      _hex((fields['account_commitment'] as List).cast<int>());

  void _validate() {
    if (fields.length != _keys.length ||
        !fields.keys.every(_keys.contains) ||
        fields['network'] != 'testnet' ||
        !TransactionReview._bytes(fields['account_commitment'], 32) ||
        !TransactionReview._bytes(fields['recipient_p2pkh_hash'], 20) ||
        !TransactionReview._integer(fields['expiry_height'], 0xffffffff) ||
        !TransactionReview._integer(fields['ephemeral_index'], 0x7fffffff) ||
        fields['ephemeral_output_index'] is! int ||
        fields['ephemeral_output_index'] != 0 ||
        !_amountKeys.every(
          (key) => TransactionReview._integer(
            fields[key],
            TransactionReview.maximumMoney,
          ),
        )) {
      throw const FormatException('Invalid linked TEX review fields');
    }
    final address = fields['recipient_tex_address'];
    if (address is! String ||
        !RegExp(r'^textest1[023456789acdefghjklmnpqrstuvwxyz]{38}$')
            .hasMatch(address)) {
      throw const FormatException('Invalid native TEX recipient presentation');
    }
    if (fundingInputZat == 0 ||
        recipientValueZat == 0 ||
        fundingInputZat !=
            shieldedChangeZat + ephemeralValueZat + fundingFeeZat ||
        ephemeralValueZat != recipientValueZat + paymentFeeZat ||
        totalDebitZat != recipientValueZat + totalFeeZat ||
        fundingInputZat - shieldedChangeZat != totalDebitZat) {
      throw const FormatException('Invalid linked TEX value balance');
    }
  }

  static bool _hex64(String value) => RegExp(r'^[0-9a-f]{64}$').hasMatch(value);
  static String _hex(List<int> value) =>
      value.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
}
