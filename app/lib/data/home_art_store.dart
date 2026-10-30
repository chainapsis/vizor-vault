import 'package:flutter/services.dart';

import 'home_art.dart';

/// Non-secret app-wide presentation preference, with the same lifetime as Theme.
abstract interface class HomeArtStore {
  Future<HomeArt> read();
  Future<void> write(HomeArt value);
}

final class PlatformHomeArtStore implements HomeArtStore {
  static const _channel = MethodChannel('com.chainapsis.seal/native');

  @override
  Future<HomeArt> read() async => _parse(
    await _channel.invokeMethod<Object?>('vaultHomeImageRead', const {
      'version': 1,
    }),
  );

  @override
  Future<void> write(HomeArt value) async {
    final saved = _parse(
      await _channel.invokeMethod<Object?>('vaultHomeImageWrite', {
        'version': 1,
        'homeImage': value.name,
      }),
    );
    if (saved != value) throw const FormatException('Invalid home image ACK');
  }

  HomeArt _parse(Object? value) {
    if (value is! Map ||
        value.length != 2 ||
        !value.keys.every(const {'version', 'homeImage'}.contains) ||
        value['version'] is! int ||
        value['version'] != 1) {
      throw const FormatException('Invalid home image reply');
    }
    for (final art in HomeArt.values) {
      if (value['homeImage'] == art.name) return art;
    }
    throw const FormatException('Invalid home image value');
  }
}
