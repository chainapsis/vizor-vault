import 'package:flutter/services.dart';

import 'native_service.dart';

/// Non-secret, process-local selection generation; never a wallet identifier.
/// A write captures this exact value before opening its editor. Native remains
/// authoritative, including Lock and reopen of the same slot.
final class WalletSelectionSession {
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

  static Future<String> capture() async {
    final response = await const MethodChannel('com.keplr.vizor.vault/native')
        .invokeMethod<Object?>('walletSelectionSession', const {'version': 1});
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
