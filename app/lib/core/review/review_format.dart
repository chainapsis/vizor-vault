import '../wallet/signer_network_client.dart';

/// Human-readable review height; native facts and technical bytes stay unchanged.
String formatBlockHeight(int height) => height.toString().replaceAllMapped(
  RegExp(r'\B(?=(\d{3})+(?!\d))'),
  (_) => ',',
);

String formatZat(int amount, {String? denomination}) =>
    '${formatZatNumber(amount)} ${denomination ?? reviewAmountUnit}';

String formatZatNumber(int amount) {
  if (amount < 0) throw const FormatException('Negative amount');
  final whole = amount ~/ 100000000;
  final remainder = amount % 100000000;
  if (remainder == 0) return '$whole';
  final fraction = remainder
      .toString()
      .padLeft(8, '0')
      .replaceFirst(RegExp(r'0+$'), '');
  return '$whole.$fraction';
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
