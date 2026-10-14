import 'dart:convert';

class TransactionReview {
  factory TransactionReview.fromNative(Map<String, dynamic> response) {
    try {
      final multiple = response['profile'] == 'multiple_recipient_v1';
      final expectedKeys = multiple
          ? const {
              'ok',
              'profile',
              'handle',
              'review',
              'reviewHash',
              'requestDigest',
              'effectHash',
            }
          : const {
              'ok',
              'handle',
              'review',
              'reviewHash',
              'requestDigest',
              'effectHash',
            };
      final handle = response['handle'];
      final reviewHash = response['reviewHash'];
      final requestDigest = response['requestDigest'];
      final effectHash = response['effectHash'];
      final fields = _freezeJson(response['review']);
      if (response.length != expectedKeys.length ||
          !response.keys.every(expectedKeys.contains) ||
          response['ok'] != true ||
          handle is! String ||
          reviewHash is! String ||
          requestDigest is! String ||
          effectHash is! String ||
          fields is! Map<String, dynamic>) {
        throw const FormatException('Invalid native review envelope');
      }
      return TransactionReview._(
        handle: handle,
        reviewHash: reviewHash,
        requestDigest: requestDigest,
        effectHash: effectHash,
        fields: fields,
        isMultipleRecipient: multiple,
      );
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('Invalid native review');
    }
  }

  TransactionReview._({
    required this.handle,
    required this.reviewHash,
    required this.requestDigest,
    required this.effectHash,
    required this.fields,
    required this.isMultipleRecipient,
  }) {
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(handle)) {
      throw const FormatException('Invalid native handle');
    }
    for (final hash in [reviewHash, requestDigest, effectHash]) {
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) {
        throw const FormatException('Invalid native binding');
      }
    }
    _validatePresentation();
  }

  static const _ordinaryKeys = {
    'network',
    'account_commitment',
    'transaction_version',
    'consensus_branch_id',
    'pool',
    'inputs',
    'external',
    'change',
    'fee_zat',
    'expiry_height',
    'action_count',
  };
  static const _multipleRecipientKeys = {
    'network',
    'account_commitment',
    'transaction_version',
    'consensus_branch_id',
    'pool',
    'inputs',
    'recipients',
    'change',
    'fee_zat',
    'recipient_total_zat',
    'total_debit_zat',
    'expiry_height',
    'action_count',
  };
  static const maximumMoney = 2100000000000000;

  void _validatePresentation() {
    final expectedKeys = isMultipleRecipient
        ? _multipleRecipientKeys
        : _ordinaryKeys;
    if (fields.length != expectedKeys.length ||
        !fields.keys.every(expectedKeys.contains) ||
        fields['network'] != 'testnet' ||
        fields['pool'] != 'ironwood' ||
        !_bytes(fields['account_commitment'], 32) ||
        !_integer(fields['transaction_version'], 6) ||
        fields['transaction_version'] != 6 ||
        !_integer(fields['consensus_branch_id'], 0xffffffff) ||
        fields['consensus_branch_id'] != 0x37a5165b ||
        !_integer(fields['expiry_height'], 0xffffffff) ||
        !_integer(fields['fee_zat'], maximumMoney)) {
      throw const FormatException('Invalid native review');
    }
    if (isMultipleRecipient) {
      _validateMultipleRecipient();
    } else {
      _validateOrdinary();
    }
  }

  void _validateOrdinary() {
    if (!_integer(fields['action_count'], 2) || fields['action_count'] != 2) {
      throw const FormatException('Invalid native review');
    }
    _validateOutput(external, maximumActionIndex: 1);
    _validateOutput(change, maximumActionIndex: 1);
    if (external['action_index'] == change['action_index'] ||
        change['memo_kind'] != 'empty') {
      throw const FormatException('Invalid native output topology');
    }
    final inputTotal = _validateInputs(maximumActionIndex: 1);
    final debit = (external['amount_zat'] as int) + feeZat;
    if (debit > maximumMoney ||
        inputTotal > maximumMoney ||
        inputTotal != debit + (change['amount_zat'] as int)) {
      throw const FormatException('Invalid native value summary');
    }
    memoText;
  }

  void _validateMultipleRecipient() {
    final rawRecipients = fields['recipients'];
    if (rawRecipients is! List ||
        rawRecipients.length < 2 ||
        rawRecipients.length > 4 ||
        !_integer(fields['action_count'], 5) ||
        fields['action_count'] != rawRecipients.length + 1 ||
        !_integer(fields['recipient_total_zat'], maximumMoney) ||
        !_integer(fields['total_debit_zat'], maximumMoney)) {
      throw const FormatException('Invalid multiple-recipient review');
    }
    final actionCount = fields['action_count'] as int;
    var computedRecipientTotal = 0;
    final outputActions = <int>{};
    for (var index = 0; index < rawRecipients.length; index++) {
      final recipient = rawRecipients[index];
      if (recipient is! Map<String, dynamic>) {
        throw const FormatException('Invalid native output');
      }
      _validateOutput(recipient, maximumActionIndex: actionCount - 1);
      if (recipient['action_index'] != index ||
          !outputActions.add(recipient['action_index'] as int)) {
        throw const FormatException('Invalid native output topology');
      }
      computedRecipientTotal += recipient['amount_zat'] as int;
      _memoText(recipient);
    }
    _validateOutput(change, maximumActionIndex: actionCount - 1);
    if (change['action_index'] != rawRecipients.length ||
        !outputActions.add(change['action_index'] as int) ||
        change['memo_kind'] != 'empty') {
      throw const FormatException('Invalid native output topology');
    }
    final inputTotal = _validateInputs(maximumActionIndex: actionCount - 1);
    final recipientTotal = fields['recipient_total_zat'] as int;
    final totalDebit = fields['total_debit_zat'] as int;
    if (computedRecipientTotal > maximumMoney ||
        computedRecipientTotal != recipientTotal ||
        totalDebit != recipientTotal + feeZat ||
        totalDebit > maximumMoney ||
        inputTotal > maximumMoney ||
        inputTotal != totalDebit + (change['amount_zat'] as int)) {
      throw const FormatException('Invalid native value summary');
    }
  }

  int _validateInputs({required int maximumActionIndex}) {
    final inputs = fields['inputs'];
    if (inputs is! List || inputs.length != 1) {
      throw const FormatException('Invalid native inputs');
    }
    var total = 0;
    for (final input in inputs) {
      if (input is! Map ||
          input.length != 4 ||
          !input.keys.every(
            const {
              'action_index',
              'value_zat',
              'nullifier',
              'randomized_key',
            }.contains,
          ) ||
          !_integer(input['action_index'], maximumActionIndex) ||
          !_integer(input['value_zat'], maximumMoney) ||
          !_bytes(input['nullifier'], 32) ||
          !_bytes(input['randomized_key'], 32)) {
        throw const FormatException('Invalid native inputs');
      }
      total += input['value_zat'] as int;
    }
    return total;
  }

  static void _validateOutput(
    Map<String, dynamic> output, {
    required int maximumActionIndex,
  }) {
    final address = output['address'];
    if (output.length != 6 ||
        !output.keys.every(
          const {
            'action_index',
            'address',
            'receiver',
            'amount_zat',
            'memo',
            'memo_kind',
          }.contains,
        ) ||
        !_integer(output['action_index'], maximumActionIndex) ||
        !_integer(output['amount_zat'], maximumMoney) ||
        !_bytes(output['receiver'], 43) ||
        !_bytes(output['memo'], 512) ||
        !const {'empty', 'text', 'arbitrary'}.contains(output['memo_kind']) ||
        address is! String ||
        address.isEmpty ||
        address.length > 512 ||
        address.codeUnits.any((codeUnit) => codeUnit < 33 || codeUnit > 126)) {
      throw const FormatException('Invalid native output');
    }
    final memo = (output['memo'] as List).cast<int>();
    final empty = memo.first == 0xf6 && memo.skip(1).every((byte) => byte == 0);
    final kind = empty
        ? 'empty'
        : memo.first <= 0xf4
        ? 'text'
        : 'arbitrary';
    if (output['memo_kind'] != kind) {
      throw const FormatException('Invalid native memo kind');
    }
  }

  static bool _integer(Object? value, int maximum) =>
      value is int && value is! double && value >= 0 && value <= maximum;
  static bool _bytes(Object? value, int length) =>
      value is List &&
      value.length == length &&
      value.every((byte) => _integer(byte, 255));

  final String handle;
  final String reviewHash;
  final String requestDigest;
  final String effectHash;
  final Map<String, dynamic> fields;
  final bool isMultipleRecipient;

  int get feeZat => fields['fee_zat'] as int;
  Map<String, dynamic> get external =>
      fields['external'] as Map<String, dynamic>;
  List<Map<String, dynamic>> get recipients => List.unmodifiable(
    (fields['recipients'] as List).cast<Map<String, dynamic>>(),
  );
  Map<String, dynamic> get change => fields['change'] as Map<String, dynamic>;
  int get recipientTotalZat => fields['recipient_total_zat'] as int;
  int get totalDebitZat => fields['total_debit_zat'] as int;
  List<int> get memo => _memo(external);
  String get memoHex => _memoHex(external);
  String get memoText => _memoText(external);
  String recipientMemoHex(int index) => _memoHex(recipients[index]);
  String recipientMemoText(int index) => _memoText(recipients[index]);
}

List<int> _memo(Map<String, dynamic> output) =>
    List<int>.unmodifiable((output['memo'] as List<dynamic>).cast<int>());
String _memoHex(Map<String, dynamic> output) =>
    _memo(output).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
String _memoText(Map<String, dynamic> output) {
  if (output['memo_kind'] == 'empty') return 'Empty memo';
  if (output['memo_kind'] != 'text') return 'Binary memo';
  final bytes = _memo(output).toList();
  while (bytes.isNotEmpty && bytes.last == 0) {
    bytes.removeLast();
  }
  return escapeControls(utf8.decode(bytes));
}

Object? _freezeJson(Object? value) {
  if (value is Map<String, dynamic>) {
    return Map<String, dynamic>.unmodifiable(
      value.map((key, item) => MapEntry(key, _freezeJson(item))),
    );
  }
  if (value is List) {
    return List<dynamic>.unmodifiable(value.map(_freezeJson));
  }
  return value;
}

String formatZat(int amount) {
  if (amount < 0) throw const FormatException('Negative amount');
  return '${amount ~/ 100000000}.${(amount % 100000000).toString().padLeft(8, '0')} ZEC';
}

String escapeControls(String text) => text.runes.map((rune) {
  final hidden =
      rune < 0x20 ||
      (rune >= 0x7f && rune <= 0x9f) ||
      rune == 0x061c ||
      rune == 0x200e ||
      rune == 0x200f ||
      (rune >= 0x2028 && rune <= 0x202e) ||
      (rune >= 0x2066 && rune <= 0x2069);
  return hidden
      ? '\\u${rune.toRadixString(16).padLeft(4, '0')}'
      : String.fromCharCode(rune);
}).join();
