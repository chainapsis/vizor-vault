import 'dart:convert';

import 'review.dart' show escapeControls;

enum ReviewMemoKind { empty, text, arbitrary }

/// Immutable, presentation-only view of one native 512-byte memo.
///
/// This verifies that the supplied presentation kind agrees with the bytes.
/// It does not establish native ownership or authorize signing.
final class ReviewMemo {
  factory ReviewMemo({required List<int> bytes, required ReviewMemoKind kind}) {
    if (bytes.length != 512 || bytes.any((byte) => byte < 0 || byte > 255)) {
      throw const FormatException('Invalid review memo bytes');
    }

    final copied = List<int>.unmodifiable(bytes);
    final actualKind = _classify(copied);
    if (kind != actualKind) {
      throw const FormatException('Invalid review memo kind');
    }

    final displayText = switch (kind) {
      ReviewMemoKind.empty => 'Empty memo',
      ReviewMemoKind.text => _decodeText(copied),
      ReviewMemoKind.arbitrary => 'Binary memo',
    };
    final hex = copied
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return ReviewMemo._(
      kind: kind,
      bytes: copied,
      displayText: displayText,
      hex: hex,
    );
  }

  const ReviewMemo._({
    required this.kind,
    required List<int> bytes,
    required this.displayText,
    required this.hex,
  }) : _bytes = bytes;

  final ReviewMemoKind kind;
  final List<int> _bytes;
  final String displayText;
  final String hex;

  List<int> get bytes => _bytes;

  static ReviewMemoKind _classify(List<int> bytes) {
    if (bytes.first == 0xf6 && bytes.skip(1).every((byte) => byte == 0)) {
      return ReviewMemoKind.empty;
    }
    return bytes.first <= 0xf4 ? ReviewMemoKind.text : ReviewMemoKind.arbitrary;
  }

  static String _decodeText(List<int> bytes) {
    var end = bytes.length;
    while (end > 0 && bytes[end - 1] == 0) {
      end--;
    }
    try {
      return escapeControls(utf8.decode(bytes.sublist(0, end)));
    } on FormatException {
      throw const FormatException('Invalid review text memo encoding');
    }
  }
}
