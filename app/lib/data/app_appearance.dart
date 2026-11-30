import 'package:flutter/services.dart';

enum AppAppearance { system, light, dark }

abstract interface class AppAppearanceStore {
  Future<AppAppearance> read();
  Future<void> write(AppAppearance appearance);
}

/// Non-secret, app-wide presentation preference. Native storage owns the ACK.
final class PlatformAppAppearanceStore implements AppAppearanceStore {
  static const _channel = MethodChannel('com.keplr.vizor.vault/native');

  @override
  Future<AppAppearance> read() async => _parse(
    await _channel.invokeMethod<Object?>('appAppearanceRead', const {
      'version': 1,
    }),
  );

  @override
  Future<void> write(AppAppearance appearance) async {
    final saved = _parse(
      await _channel.invokeMethod<Object?>('appAppearanceWrite', {
        'version': 1,
        'theme': appearance.name,
      }),
    );
    if (saved != appearance) throw const FormatException('Invalid theme ACK');
  }

  AppAppearance _parse(Object? value) {
    if (value is! Map ||
        value.length != 2 ||
        !value.keys.every(const {'version', 'theme'}.contains) ||
        value['version'] is! int ||
        value['version'] != 1) {
      throw const FormatException('Invalid theme reply');
    }
    return switch (value['theme']) {
      'system' => AppAppearance.system,
      'light' => AppAppearance.light,
      'dark' => AppAppearance.dark,
      _ => throw const FormatException('Invalid theme value'),
    };
  }
}
