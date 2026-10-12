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
