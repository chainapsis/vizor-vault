import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/spend_review.dart';

void main() {
  // ZIP 320 reference example and the same 20-byte hash (0x04 repeated)
  // encoded on both networks. Compare the entire Base58Check string.
  const main = 'tex1qszqgpqyqszqgpqyqszqgpqyqszqgpqyqjdl25';
  const testnet = 'textest1qszqgpqyqszqgpqyqszqgpqyqszqgpqyeujf00';
  for (final (network, tex, expected) in const [
    (
      SpendNetwork.mainnet,
      'tex1s2rt77ggv6q989lr49rkgzmh5slsksa9khdgte',
      't1VmmGiyjVNeCjxDZzg7vZmd99WyzVby9yC',
    ),
    (SpendNetwork.mainnet, main, 't1JEqX7n7BoFB9YXmjrJdYE6iEQsDG4iECM'),
    (SpendNetwork.testnet, testnet, 'tmA5aqxGWaTkgHnjDQacNPtmTqPx2jiuwSo'),
  ]) {
    test('TEX converts the full P2PKH address for $tex', () {
      expect(transparentAddressForTex(tex, network), expected);
      expect(transparentAddressForTex(tex.toUpperCase(), network), expected);
    });
  }

  test(
    'TEX rejects mismatched networks, invalid data and non-Bech32m checksums',
    () {
      expect(
        () => transparentAddressForTex(main, SpendNetwork.testnet),
        throwsFormatException,
      );
      for (final invalid in [
        testnet,
        main.substring(0, main.length - 1),
        main.replaceFirst('tex', 'Tex'),
        main.replaceFirst('q', 'i'),
        main.replaceFirst('q', 'p'),
        main.replaceFirst('qjdl25', '4wan0k'), // Valid Bech32, not Bech32m.
      ]) {
        expect(
          () => transparentAddressForTex(invalid, SpendNetwork.mainnet),
          throwsFormatException,
        );
      }
    },
  );
}
