import 'dart:convert';

class TransactionReview {
  TransactionReview.fromNative(Map<String, dynamic> response)
    : handle = response['handle'] as String,
      reviewHash = response['reviewHash'] as String,
      requestDigest = response['requestDigest'] as String,
      effectHash = response['effectHash'] as String,
      fields = _freezeJson(response['review']) as Map<String, dynamic> {
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(handle)) {
      throw const FormatException('Invalid native handle');
    }
    for (final hash in [reviewHash, requestDigest, effectHash]) {
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) {
        throw const FormatException('Invalid native binding');
      }
    }
    if (memo.length != 512 || memo.any((byte) => byte < 0 || byte > 255)) {
      throw const FormatException('Invalid native memo');
    }
    _validatePresentation();
  }

  void _validatePresentation() {
    const maximumMoney = 2100000000000000;
    bool integer(Object? value, int maximum) =>
        value is int && value >= 0 && value <= maximum;
    bool bytes(Object? value, int length) =>
        value is List &&
        value.length == length &&
        value.every((byte) => integer(byte, 255));
    const keys = {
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
    if (fields.length != keys.length ||
        !fields.keys.every(keys.contains) ||
        fields['network'] != 'testnet' ||
        fields['pool'] != 'ironwood' ||
        !bytes(fields['account_commitment'], 32) ||
        fields['transaction_version'] is! int ||
        fields['transaction_version'] != 6 ||
        fields['consensus_branch_id'] is! int ||
        fields['consensus_branch_id'] != 0x37a5165b ||
        !integer(fields['expiry_height'], 0xffffffff) ||
        !integer(fields['fee_zat'], maximumMoney) ||
        fields['action_count'] is! int ||
        fields['action_count'] != 2) {
      throw const FormatException('Invalid native review');
    }
    for (final output in [external, change]) {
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
          !integer(output['action_index'], 1) ||
          !integer(output['amount_zat'], maximumMoney) ||
          !bytes(output['receiver'], 43) ||
          !bytes(output['memo'], 512) ||
          !const {'empty', 'text', 'arbitrary'}.contains(output['memo_kind']) ||
          address is! String ||
          address.isEmpty ||
          address.length > 512 ||
          address.codeUnits.any((c) => c < 33 || c > 126)) {
        throw const FormatException('Invalid native output');
      }
      final memo = (output['memo'] as List).cast<int>();
      final empty = memo.first == 0xf6 && memo.skip(1).every((b) => b == 0);
      final kind = empty
          ? 'empty'
          : memo.first <= 0xf4
          ? 'text'
          : 'arbitrary';
      if (output['memo_kind'] != kind) {
        throw const FormatException('Invalid native memo kind');
      }
    }
    if (external['action_index'] == change['action_index'] ||
        change['memo_kind'] != 'empty') {
      throw const FormatException('Invalid native output topology');
    }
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
          !integer(input['action_index'], 1) ||
          !integer(input['value_zat'], maximumMoney) ||
          !bytes(input['nullifier'], 32) ||
          !bytes(input['randomized_key'], 32)) {
        throw const FormatException('Invalid native input');
      }
      total += input['value_zat'] as int;
    }
    final debit = (external['amount_zat'] as int) + (fields['fee_zat'] as int);
    if (debit > maximumMoney ||
        total > maximumMoney ||
        total != debit + (change['amount_zat'] as int)) {
      throw const FormatException('Invalid native value summary');
    }
    // Reject malformed text before a widget tries to render the memo.
    memoText;
  }

  final String handle;
  final String reviewHash;
  final String requestDigest;
  final String effectHash;
  final Map<String, dynamic> fields;

  Map<String, dynamic> get external =>
      fields['external'] as Map<String, dynamic>;
  Map<String, dynamic> get change => fields['change'] as Map<String, dynamic>;
  List<int> get memo =>
      List<int>.unmodifiable((external['memo'] as List<dynamic>).cast<int>());
  String get memoHex =>
      memo.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  String get memoText {
    if (external['memo_kind'] == 'empty') return 'Empty memo';
    if (external['memo_kind'] != 'text') return 'Binary memo';
    final bytes = memo.toList();
    while (bytes.isNotEmpty && bytes.last == 0) {
      bytes.removeLast();
    }
    return escapeControls(utf8.decode(bytes));
  }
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
