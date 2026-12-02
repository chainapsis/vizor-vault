import '../../../core/review/review_format.dart' show formatZat;

/// Formats an unsigned review amount exactly, without a denomination.
///
/// This mirrors your wallet app's `formatZecAmount` presentation with zero minimum
/// fraction digits. It does not validate transaction policy or authorize use.
String formatReviewZecAmount(int zatoshi) {
  if (zatoshi < 0) {
    throw ArgumentError.value(zatoshi, 'zatoshi', 'Must be unsigned');
  }
  return formatZat(zatoshi).replaceFirst(RegExp(r' (?:ZEC|TAZ)$'), '');
}

/// Compacts a display address after trimming surrounding whitespace.
///
/// The original address remains the caller's source of truth. This helper does
/// not infer its network or address type and must not be used for validation.
String compactReviewAddress(String address) {
  final trimmed = address.trim();
  if (trimmed.length <= 18) return trimmed;
  return '${trimmed.substring(0, 7)}…${trimmed.substring(trimmed.length - 7)}';
}

/// Groups every complete display character in fours, from the first position.
/// This is cosmetic; the full original value remains the semantic source.
List<String> reviewAddressGroups(String address) {
  final value = address.trim();
  return List.unmodifiable([
    for (var index = 0; index < value.length; index += 4)
      value.substring(
        index,
        index + 4 > value.length ? value.length : index + 4,
      ),
  ]);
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
List<String> currentReviewAddressGroups(String address) {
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

/// Isolates numeric and visible-escape runs only in mixed-direction memo paint.
/// The original sanitized semantic label and immutable memo bytes stay separate.
String memoDirectionalText(String value) {
  final rtl = RegExp(
    r'[\u0590-\u08ff\ufb1d-\ufdff\ufe70-\ufefc\u{10800}-\u{10fff}\u{1e800}-\u{1eeff}]',
    unicode: true,
  );
  if (!rtl.hasMatch(value)) return value;
  final runs = RegExp(
    r'\\u[0-9a-fA-F]{4,6}|\p{Nd}+(?:[ .,:/_+%\-]\p{Nd}+)*',
    unicode: true,
  );
  return value.replaceAllMapped(runs, (match) => '\u2066${match[0]}\u2069');
}
