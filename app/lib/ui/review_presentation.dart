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

const _reviewAddressPrefixes = [
  'zregtestsapling1',
  'ztestsapling1',
  'texregtest1',
  'uregtest1',
  'textest1',
  'utest1',
  'tex1',
  'zs1',
  'u1',
];

/// Groups complete display characters in fours after a known address HRP.
///
/// Transparent Base58 prefixes remain in the first group. This is cosmetic;
/// it neither validates an address nor infers a selected output pool.
List<String> reviewAddressGroups(String address) {
  final value = address.trim();
  final lower = value.toLowerCase();
  final prefix = _reviewAddressPrefixes.where(lower.startsWith).firstOrNull;
  final offset = prefix?.length ?? 0;
  return List.unmodifiable([
    if (offset != 0) value.substring(0, offset),
    for (var index = offset; index < value.length; index += 4)
      value.substring(
        index,
        index + 4 > value.length ? value.length : index + 4,
      ),
  ]);
}
