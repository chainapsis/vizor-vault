import 'dart:convert';

import 'signer_network.dart';
import 'qr_lifetime.dart';
import 'spend_review.dart';
import 'supported_consensus_branches.dart';

sealed class ReviewedOperation {
  String get handle;
  String get reviewHash;
}

ReviewedOperation reviewedOperationFromNative(Map<String, dynamic> response) =>
    response['profile'] == IndependentBatchReview.profileName
    ? IndependentBatchReview.fromNative(response)
    : TransactionReview.fromNative(response);

class TransactionReview implements ReviewedOperation {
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
              'lifetime',
            }
          : const {
              'ok',
              'handle',
              'review',
              'reviewHash',
              'requestDigest',
              'effectHash',
              'lifetime',
            };
      QrLifetime.fromNative(response['lifetime']);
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
    'fee_above_standard',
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
    'fee_above_standard',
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
        fields['network'] != kSignerNetwork ||
        fields['pool'] != 'ironwood' ||
        !_bytes(fields['account_commitment'], 32) ||
        !_integer(fields['transaction_version'], 6) ||
        fields['transaction_version'] != 6 ||
        !_supportedConsensusBranch(fields['consensus_branch_id']) ||
        !_integer(fields['expiry_height'], 0xffffffff) ||
        !_integer(fields['fee_zat'], maximumMoney) ||
        fields['fee_above_standard'] is! bool) {
      throw const FormatException('Invalid native review');
    }
    if (isMultipleRecipient) {
      _validateMultipleRecipient();
    } else {
      _validateOrdinary();
    }
  }

  void _validateOrdinary() {
    _validateOrdinaryFields(fields);
  }

  static void _validateOrdinaryFields(Map<String, dynamic> fields) {
    if (fields.length != _ordinaryKeys.length ||
        !fields.keys.every(_ordinaryKeys.contains) ||
        fields['network'] != kSignerNetwork ||
        fields['pool'] != 'ironwood' ||
        !_bytes(fields['account_commitment'], 32) ||
        !_integer(fields['transaction_version'], 6) ||
        fields['transaction_version'] != 6 ||
        !_supportedConsensusBranch(fields['consensus_branch_id']) ||
        !_integer(fields['expiry_height'], 0xffffffff) ||
        !_integer(fields['fee_zat'], maximumMoney) ||
        fields['fee_above_standard'] is! bool ||
        !_integer(fields['action_count'], 2) ||
        fields['action_count'] != 2) {
      throw const FormatException('Invalid native review');
    }
    final external = fields['external'];
    final change = fields['change'];
    if (external is! Map<String, dynamic> || change is! Map<String, dynamic>) {
      throw const FormatException('Invalid native output');
    }
    _validateOutput(external, maximumActionIndex: 1);
    _validateOutput(change, maximumActionIndex: 1);
    if (external['action_index'] == change['action_index'] ||
        change['memo_kind'] != 'empty') {
      throw const FormatException('Invalid native output topology');
    }
    final inputTotal = _validateInputs(fields, maximumActionIndex: 1);
    final fee = fields['fee_zat'] as int;
    final debit = (external['amount_zat'] as int) + fee;
    if (debit > maximumMoney ||
        inputTotal > maximumMoney ||
        inputTotal != debit + (change['amount_zat'] as int)) {
      throw const FormatException('Invalid native value summary');
    }
    _validateMemoText(external);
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
      if (!outputActions.add(recipient['action_index'] as int)) {
        throw const FormatException('Invalid native output topology');
      }
      computedRecipientTotal += recipient['amount_zat'] as int;
      _validateMemoText(recipient);
    }
    _validateOutput(change, maximumActionIndex: actionCount - 1);
    if (!outputActions.add(change['action_index'] as int) ||
        change['memo_kind'] != 'empty') {
      throw const FormatException('Invalid native output topology');
    }
    if (outputActions.length != actionCount) {
      throw const FormatException('Invalid native output topology');
    }
    final inputTotal = _validateInputs(
      fields,
      maximumActionIndex: actionCount - 1,
    );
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

  static int _validateInputs(
    Map<String, dynamic> fields, {
    required int maximumActionIndex,
  }) {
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
  static bool _supportedConsensusBranch(Object? value) =>
      _integer(value, 0xffffffff) && supportedConsensusBranches.contains(value);
  static bool _bytes(Object? value, int length) =>
      value is List &&
      value.length == length &&
      value.every((byte) => _integer(byte, 255));

  @override
  final String handle;
  @override
  final String reviewHash;
  final String requestDigest;
  final String effectHash;
  final Map<String, dynamic> fields;
  final bool isMultipleRecipient;

  int get feeZat => fields['fee_zat'] as int;
  bool get feeAboveStandard => fields['fee_above_standard'] as bool;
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
  String recipientMemoHex(int index) => _memoHex(recipients[index]);
}

class IndependentBatchItemReview {
  IndependentBatchItemReview._({
    required this.index,
    required this.requestId,
    required this.requestDigest,
    required this.reviewHash,
    required this.effectHash,
    required this.fields,
  });

  final int index;
  final List<int> requestId;
  final List<int> requestDigest;
  final List<int> reviewHash;
  final List<int> effectHash;
  final Map<String, dynamic> fields;

  Map<String, dynamic> get external =>
      fields['external'] as Map<String, dynamic>;
  Map<String, dynamic> get change => fields['change'] as Map<String, dynamic>;
  List<Map<String, dynamic>> get inputs => List.unmodifiable(
    (fields['inputs'] as List).cast<Map<String, dynamic>>(),
  );
  int get feeZat => fields['fee_zat'] as int;
  bool get feeAboveStandard => fields['fee_above_standard'] as bool;
  int get recipientZat => external['amount_zat'] as int;
  int get totalDebitZat => recipientZat + feeZat;
  int get expiryHeight => fields['expiry_height'] as int;
  SpendPool get pool => switch (fields['pool']) {
    'transparent' => SpendPool.transparent,
    'sapling' => SpendPool.sapling,
    'orchard' => SpendPool.orchard,
    'ironwood' => SpendPool.ironwood,
    _ => throw const FormatException('Invalid native batch item pool'),
  };
  String get memoHex => _memoHex(external);
  String? get memoText {
    if (external['memo_kind'] != 'text') return null;
    final bytes = _memo(external).toList();
    while (bytes.isNotEmpty && bytes.last == 0) {
      bytes.removeLast();
    }
    return escapeMemoControls(utf8.decode(bytes));
  }

  String get requestIdHex => _hex(requestId);
  String get requestDigestHex => _hex(requestDigest);
  String get reviewHashHex => _hex(reviewHash);
  String get effectHashHex => _hex(effectHash);
}

class IndependentBatchReview implements ReviewedOperation {
  factory IndependentBatchReview.fromNative(Map<String, dynamic> response) {
    try {
      const envelopeKeys = {
        'ok',
        'profile',
        'handle',
        'batchDigest',
        'lifetime',
        'reviewHash',
        'review',
      };
      QrLifetime.fromNative(response['lifetime']);
      final handle = response['handle'];
      final batchDigest = response['batchDigest'];
      final reviewHash = response['reviewHash'];
      final fields = _freezeJson(response['review']);
      if (response.length != envelopeKeys.length ||
          !response.keys.every(envelopeKeys.contains) ||
          response['ok'] != true ||
          response['profile'] != profileName ||
          handle is! String ||
          batchDigest is! String ||
          reviewHash is! String ||
          fields is! Map<String, dynamic>) {
        throw const FormatException('Invalid native batch envelope');
      }
      return IndependentBatchReview._validated(
        handle: handle,
        batchDigest: batchDigest,
        reviewHash: reviewHash,
        fields: fields,
      );
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('Invalid native batch review');
    }
  }

  factory IndependentBatchReview.fromSharedNative({
    required String handle,
    required String batchDigest,
    required String reviewHash,
    required Object? review,
  }) {
    try {
      final fields = _freezeJson(jsonDecode(jsonEncode(review)));
      if (fields is! Map<String, dynamic>) {
        throw const FormatException('Invalid native batch review');
      }
      return IndependentBatchReview._validated(
        handle: handle,
        batchDigest: batchDigest,
        reviewHash: reviewHash,
        fields: fields,
      );
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('Invalid native batch review');
    }
  }

  factory IndependentBatchReview._validated({
    required String handle,
    required String batchDigest,
    required String reviewHash,
    required Map<String, dynamic> fields,
  }) => IndependentBatchReview._(
    handle: handle,
    batchDigest: batchDigest,
    reviewHash: reviewHash,
    fields: fields,
  );

  IndependentBatchReview._({
    required this.handle,
    required this.batchDigest,
    required this.reviewHash,
    required this.fields,
  }) {
    if (!_hex64(handle) || !_hex64(batchDigest) || !_hex64(reviewHash)) {
      throw const FormatException('Invalid native batch binding');
    }
    _validatePresentation();
  }

  static const profileName = 'independent_transaction_batch_v1';
  static const _reviewKeys = {
    'network',
    'account_commitment',
    'batch_id',
    'batch_digest',
    'items',
    'total_recipient_zat',
    'total_fee_zat',
    'fee_above_standard',
    'total_debit_zat',
  };
  static const _itemKeys = {
    'index',
    'request_id',
    'request_digest',
    'review_hash',
    'effect_hash',
    'review',
  };

  @override
  final String handle;
  final String batchDigest;
  @override
  final String reviewHash;
  final Map<String, dynamic> fields;
  late final List<IndependentBatchItemReview> items;

  int get totalRecipientZat => fields['total_recipient_zat'] as int;
  int get totalFeeZat => fields['total_fee_zat'] as int;
  bool get feeAboveStandard => fields['fee_above_standard'] as bool;
  int get totalDebitZat => fields['total_debit_zat'] as int;
  SpendNetwork get network => switch (fields['network']) {
    'mainnet' => SpendNetwork.mainnet,
    'testnet' => SpendNetwork.testnet,
    _ => throw const FormatException('Invalid native batch network'),
  };
  String get batchIdHex => _hex((fields['batch_id'] as List).cast<int>());
  String get accountCommitmentHex =>
      _hex((fields['account_commitment'] as List).cast<int>());

  void _validatePresentation() {
    final rawItems = fields['items'];
    if (fields.length != _reviewKeys.length ||
        !fields.keys.every(_reviewKeys.contains) ||
        fields['network'] != kSignerNetwork ||
        fields['fee_above_standard'] is! bool ||
        !TransactionReview._bytes(fields['account_commitment'], 32) ||
        !TransactionReview._bytes(fields['batch_id'], 32) ||
        !TransactionReview._bytes(fields['batch_digest'], 32) ||
        _hex((fields['batch_digest'] as List).cast<int>()) != batchDigest ||
        rawItems is! List ||
        rawItems.length < 2 ||
        rawItems.length > 4 ||
        !TransactionReview._integer(
          fields['total_recipient_zat'],
          TransactionReview.maximumMoney,
        ) ||
        !TransactionReview._integer(
          fields['total_fee_zat'],
          TransactionReview.maximumMoney,
        ) ||
        !TransactionReview._integer(
          fields['total_debit_zat'],
          TransactionReview.maximumMoney,
        )) {
      throw const FormatException('Invalid native batch review');
    }

    final parentAccount = (fields['account_commitment'] as List).cast<int>();
    final seenRequestIds = <String>{};
    final seenRequestDigests = <String>{};
    final seenReviewHashes = <String>{};
    final seenEffectHashes = <String>{};
    final seenNullifiers = <String>{};
    final parsed = <IndependentBatchItemReview>[];
    var recipientTotal = 0;
    var feeTotal = 0;
    var debitTotal = 0;
    for (var index = 0; index < rawItems.length; index++) {
      final raw = rawItems[index];
      if (raw is! Map<String, dynamic> ||
          raw.length != _itemKeys.length ||
          !raw.keys.every(_itemKeys.contains) ||
          raw['index'] != index ||
          !TransactionReview._bytes(raw['request_id'], 32) ||
          !TransactionReview._bytes(raw['request_digest'], 32) ||
          !TransactionReview._bytes(raw['review_hash'], 32) ||
          !TransactionReview._bytes(raw['effect_hash'], 32) ||
          raw['review'] is! Map<String, dynamic>) {
        throw const FormatException('Invalid native batch item');
      }
      final ordinary = raw['review'] as Map<String, dynamic>;
      TransactionReview._validateOrdinaryFields(ordinary);
      if (!(ordinary['account_commitment'] as List).indexed.every(
            (entry) => parentAccount[entry.$1] == entry.$2,
          ) ||
          ordinary['network'] != fields['network']) {
        throw const FormatException('Invalid native batch account');
      }
      final requestId = (raw['request_id'] as List).cast<int>();
      final requestDigest = (raw['request_digest'] as List).cast<int>();
      final itemReviewHash = (raw['review_hash'] as List).cast<int>();
      final effectHash = (raw['effect_hash'] as List).cast<int>();
      if (!seenRequestIds.add(_hex(requestId)) ||
          !seenRequestDigests.add(_hex(requestDigest)) ||
          !seenReviewHashes.add(_hex(itemReviewHash)) ||
          !seenEffectHashes.add(_hex(effectHash))) {
        throw const FormatException('Duplicate native batch binding');
      }
      for (final input in ordinary['inputs'] as List) {
        if (!seenNullifiers.add(
          _hex((input as Map)['nullifier'] as List<dynamic>),
        )) {
          throw const FormatException('Conflicting native batch input');
        }
      }
      final item = IndependentBatchItemReview._(
        index: index,
        requestId: List<int>.unmodifiable(requestId),
        requestDigest: List<int>.unmodifiable(requestDigest),
        reviewHash: List<int>.unmodifiable(itemReviewHash),
        effectHash: List<int>.unmodifiable(effectHash),
        fields: ordinary,
      );
      recipientTotal += item.recipientZat;
      feeTotal += item.feeZat;
      debitTotal += item.totalDebitZat;
      if (recipientTotal > TransactionReview.maximumMoney ||
          feeTotal > TransactionReview.maximumMoney ||
          debitTotal > TransactionReview.maximumMoney) {
        throw const FormatException('Invalid native batch value summary');
      }
      parsed.add(item);
    }
    if (parsed.any((item) => item.feeAboveStandard) != feeAboveStandard ||
        recipientTotal != totalRecipientZat ||
        feeTotal != totalFeeZat ||
        debitTotal != totalDebitZat ||
        totalDebitZat != totalRecipientZat + totalFeeZat) {
      throw const FormatException('Invalid native batch value summary');
    }
    items = List.unmodifiable(parsed);
  }
}

List<int> _memo(Map<String, dynamic> output) =>
    List<int>.unmodifiable((output['memo'] as List<dynamic>).cast<int>());
String _memoHex(Map<String, dynamic> output) =>
    _memo(output).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
void _validateMemoText(Map<String, dynamic> output) {
  if (output['memo_kind'] != 'text') return;
  final bytes = _memo(output).toList();
  while (bytes.isNotEmpty && bytes.last == 0) {
    bytes.removeLast();
  }
  escapeMemoControls(utf8.decode(bytes));
}

bool _hex64(String value) => RegExp(r'^[0-9a-f]{64}$').hasMatch(value);
String _hex(Iterable<dynamic> bytes) =>
    bytes.map((byte) => (byte as int).toRadixString(16).padLeft(2, '0')).join();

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
  final whole = amount ~/ 100000000;
  final remainder = amount % 100000000;
  final unit = reviewAmountUnit;
  if (remainder == 0) return '$whole $unit';
  final fraction = remainder
      .toString()
      .padLeft(8, '0')
      .replaceFirst(RegExp(r'0+$'), '');
  return '$whole.$fraction $unit';
}

String get reviewAmountUnit => kSignerNetwork == 'testnet' ? 'TAZ' : 'ZEC';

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

/// Escapes memo-only invisible formatting without changing local name policy.
String escapeMemoControls(String text) =>
    escapeControls(text).runes.map((rune) {
      final invisible =
          rune == 0x00ad ||
          (rune >= 0x200b && rune <= 0x200d) ||
          rune == 0x2060 ||
          rune == 0xfeff ||
          (rune >= 0xe0000 && rune <= 0xe007f);
      return invisible
          ? '\\u${rune.toRadixString(16).padLeft(4, '0')}'
          : String.fromCharCode(rune);
    }).join();
