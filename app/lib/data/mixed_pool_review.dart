part of 'review.dart';

class MixedPoolReview implements ReviewedOperation {
  factory MixedPoolReview.fromNative(Map<String, dynamic> response) {
    try {
      const envelopeKeys = {
        'ok',
        'profile',
        'handle',
        'review',
        'reviewHash',
        'requestDigest',
        'effectHash',
      };
      final fields = _freezeJson(response['review']);
      final handle = response['handle'];
      final reviewHash = response['reviewHash'];
      final requestDigest = response['requestDigest'];
      final effectHash = response['effectHash'];
      if (response.length != envelopeKeys.length ||
          !response.keys.every(envelopeKeys.contains) ||
          response['ok'] != true ||
          response['profile'] != profileName ||
          handle is! String ||
          reviewHash is! String ||
          requestDigest is! String ||
          effectHash is! String ||
          ![handle, reviewHash, requestDigest, effectHash].every(_hex64) ||
          fields is! Map<String, dynamic>) {
        throw const FormatException('Invalid mixed-pool review envelope');
      }
      final review = MixedPoolReview._(
        handle: handle,
        reviewHash: reviewHash,
        requestDigest: requestDigest,
        effectHash: effectHash,
        fields: fields,
      );
      review._validate();
      return review;
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('Invalid mixed-pool review');
    }
  }

  MixedPoolReview._({
    required this.handle,
    required this.reviewHash,
    required this.requestDigest,
    required this.effectHash,
    required this.fields,
  });

  static const profileName = 'mixed_pool_v1';
  static const _reviewKeys = {
    'network',
    'account_commitment',
    'transaction_version',
    'consensus_branch_id',
    'effect_hash',
    'inputs',
    'external',
    'change',
    'orchard_value_balance_zat',
    'ironwood_value_balance_zat',
    'recipient_zat',
    'fee_zat',
    'total_debit_zat',
    'expiry_height',
    'orchard_action_count',
    'ironwood_action_count',
    'required_signatures',
  };
  static const _inputKeys = {
    'pool',
    'action_index',
    'value_zat',
    'nullifier',
    'randomized_key',
  };

  @override
  final String handle;
  @override
  final String reviewHash;
  final String requestDigest;
  final String effectHash;
  final Map<String, dynamic> fields;

  List<Map<String, dynamic>> get inputs => List.unmodifiable(
    (fields['inputs'] as List).cast<Map<String, dynamic>>(),
  );
  Map<String, dynamic> get external =>
      fields['external'] as Map<String, dynamic>;
  Map<String, dynamic> get change => fields['change'] as Map<String, dynamic>;
  int get recipientZat => fields['recipient_zat'] as int;
  int get feeZat => fields['fee_zat'] as int;
  int get totalDebitZat => fields['total_debit_zat'] as int;
  int get orchardInputZat =>
      inputs.singleWhere((input) => input['pool'] == 'orchard')['value_zat']
          as int;
  int get ironwoodInputZat =>
      inputs.singleWhere((input) => input['pool'] == 'ironwood')['value_zat']
          as int;
  int get selectedInputTotalZat => orchardInputZat + ironwoodInputZat;
  int get orchardValueBalanceZat => fields['orchard_value_balance_zat'] as int;
  int get ironwoodValueBalanceZat =>
      fields['ironwood_value_balance_zat'] as int;
  int get expiryHeight => fields['expiry_height'] as int;
  String get accountCommitmentHex =>
      _hex((fields['account_commitment'] as List).cast<int>());
  String get memoText => _memoText(external);
  String get memoHex => _memoHex(external);

  void _validate() {
    const maximum = TransactionReview.maximumMoney;
    if (fields.length != _reviewKeys.length ||
        !fields.keys.every(_reviewKeys.contains) ||
        fields['network'] != 'testnet' ||
        fields['transaction_version'] is! int ||
        fields['transaction_version'] != 6 ||
        fields['consensus_branch_id'] is! int ||
        fields['consensus_branch_id'] != 0x37a5165b ||
        !TransactionReview._bytes(fields['account_commitment'], 32) ||
        !TransactionReview._bytes(fields['effect_hash'], 32) ||
        _hex(fields['effect_hash'] as List) != effectHash ||
        !TransactionReview._integer(fields['expiry_height'], 0xffffffff) ||
        fields['orchard_action_count'] is! int ||
        fields['orchard_action_count'] != 2 ||
        fields['ironwood_action_count'] is! int ||
        fields['ironwood_action_count'] != 2 ||
        !TransactionReview._integer(fields['recipient_zat'], maximum) ||
        !TransactionReview._integer(fields['fee_zat'], maximum) ||
        !TransactionReview._integer(fields['total_debit_zat'], maximum)) {
      throw const FormatException('Invalid mixed-pool review fields');
    }
    final rawInputs = fields['inputs'];
    if (rawInputs is! List || rawInputs.length != 2) {
      throw const FormatException('Invalid mixed-pool inputs');
    }
    final inputLocations = <String>{};
    final pools = <String>{};
    for (final input in rawInputs) {
      if (input is! Map<String, dynamic> ||
          input.length != _inputKeys.length ||
          !input.keys.every(_inputKeys.contains) ||
          !const {'orchard', 'ironwood'}.contains(input['pool']) ||
          !pools.add(input['pool'] as String) ||
          !TransactionReview._integer(input['action_index'], 1) ||
          !TransactionReview._integer(input['value_zat'], maximum) ||
          input['value_zat'] == 0 ||
          !TransactionReview._bytes(input['nullifier'], 32) ||
          !TransactionReview._bytes(input['randomized_key'], 32)) {
        throw const FormatException('Invalid mixed-pool inputs');
      }
      inputLocations.add('${input['pool']}:${input['action_index']}');
    }
    final required = fields['required_signatures'];
    final signatureLocations = <String>{};
    if (required is! List || required.length != 2) {
      throw const FormatException('Invalid mixed-pool signature locations');
    }
    for (final location in required) {
      if (location is! Map<String, dynamic> ||
          location.length != 2 ||
          !location.keys.every(const {'pool', 'action_index'}.contains) ||
          !const {'orchard', 'ironwood'}.contains(location['pool']) ||
          !TransactionReview._integer(location['action_index'], 1) ||
          !signatureLocations.add(
            '${location['pool']}:${location['action_index']}',
          )) {
        throw const FormatException('Invalid mixed-pool signature locations');
      }
    }
    if (signatureLocations.length != inputLocations.length ||
        !signatureLocations.containsAll(inputLocations)) {
      throw const FormatException('Mixed-pool signatures do not match inputs');
    }
    TransactionReview._validateOutput(external, maximumActionIndex: 1);
    TransactionReview._validateOutput(change, maximumActionIndex: 1);
    if (external['action_index'] == change['action_index'] ||
        change['memo_kind'] != 'empty' ||
        recipientZat == 0 ||
        external['amount_zat'] != recipientZat ||
        change['amount_zat'] == 0 ||
        feeZat == 0) {
      throw const FormatException('Invalid mixed-pool outputs');
    }
    _memoText(external);
    final orchardBalance = fields['orchard_value_balance_zat'];
    final ironwoodBalance = fields['ironwood_value_balance_zat'];
    if (orchardBalance is! int ||
        ironwoodBalance is! int ||
        orchardBalance.abs() > maximum ||
        ironwoodBalance.abs() > maximum ||
        orchardBalance != orchardInputZat ||
        ironwoodBalance !=
            ironwoodInputZat - recipientZat - (change['amount_zat'] as int) ||
        orchardBalance + ironwoodBalance != feeZat ||
        totalDebitZat != recipientZat + feeZat ||
        selectedInputTotalZat > maximum ||
        selectedInputTotalZat !=
            totalDebitZat + (change['amount_zat'] as int)) {
      throw const FormatException('Invalid mixed-pool value balances');
    }
  }
}
