import 'package:flutter/services.dart';

import '../../../core/native/native_client.dart';

enum AppAppearance {
  system('System'),
  light('Light'),
  dark('Dark');

  const AppAppearance(this.label);
  final String label;
}

abstract interface class AppAppearanceClient {
  Future<AppAppearance> read();
  Future<AppAppearance> write(AppAppearance value);
}

/// Public app preferences never enter the wallet-context or credential channel.
final class PlatformAppAppearanceClient implements AppAppearanceClient {
  static const channel = MethodChannel('com.keplr.vizor.vault/app_appearance');

  @override
  Future<AppAppearance> read() =>
      _invoke('appAppearanceRead', const {'version': 1});

  @override
  Future<AppAppearance> write(AppAppearance value) =>
      _invoke('appAppearanceWrite', {'version': 1, 'theme': value.name});

  Future<AppAppearance> _invoke(
    String method,
    Map<String, Object> arguments,
  ) async {
    try {
      final reply = await channel.invokeMethod<Object?>(method, arguments);
      if (reply is Map &&
          reply.length == 2 &&
          reply['version'] is int &&
          reply['version'] == 1 &&
          reply['theme'] is String) {
        for (final mode in AppAppearance.values) {
          if (reply['theme'] == mode.name) return mode;
        }
      }
    } catch (_) {
      throw const NativeFailure('app_appearance_unavailable');
    }
    throw const NativeFailure('app_appearance_unavailable');
  }
}
