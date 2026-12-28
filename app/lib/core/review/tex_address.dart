part of 'spend_review.dart';

/// ZIP 320 re-encodes a 20-byte P2PKH hash as Bech32m. Derive its other
/// spelling locally, before the review can be presented for approval.
String transparentAddressForTex(String address, SpendNetwork network) {
  final (hrp, prefix) = switch (network) {
    SpendNetwork.mainnet => ('tex', const [0x1c, 0xb8]),
    SpendNetwork.testnet => ('textest', const [0x1d, 0x25]),
  };
  // Exactly 32 data symbols and six checksum symbols. No padding bits.
  if (address.length != hrp.length + 1 + 32 + 6 ||
      address.codeUnits.any((unit) => unit > 0x7f)) {
    throw const FormatException();
  }
  final lower = address.toLowerCase();
  if (!lower.startsWith('${hrp}1') ||
      (address != lower && address != address.toUpperCase())) {
    throw const FormatException();
  }
  const alphabet = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';
  final words = lower
      .substring(hrp.length + 1)
      .split('')
      .map(alphabet.indexOf)
      .toList();
  if (words.contains(-1) || !_validBech32m(hrp, words)) {
    throw const FormatException();
  }

  final payload = [...prefix];
  var buffer = 0;
  var bits = 0;
  for (final word in words.take(32)) {
    buffer = (buffer << 5) | word;
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      payload.add(buffer >> bits);
      buffer &= (1 << bits) - 1;
    }
  }
  final checksum = sha256.convert(sha256.convert(payload).bytes).bytes.take(4);
  // Both network prefixes start with a nonzero byte.
  var value = BigInt.zero;
  for (final byte in payload.followedBy(checksum)) {
    value = (value << 8) | BigInt.from(byte);
  }
  const base58 = '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz';
  final radix = BigInt.from(base58.length);
  final digits = <String>[];
  while (value > BigInt.zero) {
    digits.add(base58[(value % radix).toInt()]);
    value ~/= radix;
  }
  return digits.reversed.join();
}

// BIP 350 polymod over the expanded HRP, data and supplied checksum.
bool _validBech32m(String hrp, List<int> words) {
  const generators = [
    0x3b6a57b2,
    0x26508e6d,
    0x1ea119fa,
    0x3d4233dd,
    0x2a1462b3,
  ];
  var check = 1;
  for (final word in [
    for (final unit in hrp.codeUnits) unit >> 5,
    0,
    for (final unit in hrp.codeUnits) unit & 31,
    ...words,
  ]) {
    final high = check >> 25;
    check = ((check & 0x1ffffff) << 5) ^ word;
    for (final (index, generator) in generators.indexed) {
      if ((high >> index).isOdd) check ^= generator;
    }
  }
  return check == 0x2bc830a3;
}
