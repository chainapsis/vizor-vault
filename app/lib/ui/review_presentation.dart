const int _zatoshiPerZec = 100000000;

/// Formats an unsigned review amount exactly, without a denomination.
///
/// This mirrors Vizor's `formatZecAmount` presentation with zero minimum
/// fraction digits. It does not validate transaction policy or authorize use.
String formatReviewZecAmount(int zatoshi) {
  if (zatoshi < 0) {
    throw ArgumentError.value(zatoshi, 'zatoshi', 'Must be unsigned');
  }

  final whole = zatoshi ~/ _zatoshiPerZec;
  final remainder = zatoshi % _zatoshiPerZec;
  if (remainder == 0) return whole.toString();

  final fraction = remainder
      .toString()
      .padLeft(8, '0')
      .replaceFirst(RegExp(r'0+$'), '');
  return '$whole.$fraction';
}

/// Compacts a display address after trimming surrounding whitespace.
///
/// The original address remains the caller's source of truth. This helper does
/// not infer its network or address type and must not be used for validation.
String compactReviewAddress(String address) {
  final trimmed = address.trim();
  if (trimmed.length <= 18) return trimmed;
  return '${trimmed.substring(0, 7)} .... ${trimmed.substring(trimmed.length - 7)}';
}
