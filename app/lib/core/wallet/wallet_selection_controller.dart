import '../native/native_client.dart';

/// Non-secret, process-local selection generation; never a wallet identifier.
/// A write captures this exact value before opening its editor. Native remains
/// authoritative, including Lock and reopen of the same slot.
final class WalletSelectionController {
  static String? _latest;
  static final _pattern = RegExp(r'^[0-9a-f]{16}$');
  static String? get latest => _latest;
  static String parse(Object? value) {
    if (value is! String || value.length != 16 || !_pattern.hasMatch(value)) {
      throw const NativeFailure('vault_inactive');
    }
    return value;
  }

  static void observe(Object? value) {
    if (value == null) return;
    final next = parse(value);
    BigInt number(String hex) => BigInt.parse(
      List.generate(8, (i) => hex.substring((7 - i) * 2, (8 - i) * 2)).join(),
      radix: 16,
    );
    if (_latest == null || number(next) >= number(_latest!)) _latest = next;
  }

  static Future<({int number, int count})> readSummary(String session) async {
    final response = await _WalletSelectionClient.readSummary(parse(session));
    if (response == null ||
        response.length != 3 ||
        response['version'] is! int ||
        response['version'] != 2) {
      throw const NativeFailure('invalid_wallet_summary');
    }
    final number = response['number'];
    final count = response['count'];
    if (number is! int ||
        count is! int ||
        number < 1 ||
        number > 5 ||
        count < 1 ||
        count > 5) {
      throw const NativeFailure('invalid_wallet_summary');
    }
    return (number: number, count: count);
  }

  static Future<String> capture() async {
    final response = await _WalletSelectionClient.capture();
    if (response is! Map ||
        response.length != 2 ||
        response['version'] is! int ||
        response['version'] != 1) {
      throw const NativeFailure('vault_inactive');
    }
    final value = parse(response['session']);
    observe(value);
    return value;
  }
}

final class _WalletSelectionClient {
  static Future<Map<String, Object?>?> readSummary(String session) =>
      PlatformCapabilityClient.channel.invokeMapMethod<String, Object?>(
        'selectedWalletSummary',
        {'version': 2, 'session': session},
      );

  static Future<Object?> capture() => PlatformCapabilityClient.channel
      .invokeMethod<Object?>('walletSelectionSession', const {'version': 1});
}
