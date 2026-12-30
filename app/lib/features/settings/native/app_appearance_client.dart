import 'package:flutter/services.dart';

import '../../../core/native/native_client.dart';
import '../../../core/l10n/vault_l10n.dart';

enum AppAppearance {
  system,
  light,
  dark;

  String get label => switch (this) {
    system => l10n.system,
    light => l10n.light,
    dark => l10n.dark,
  };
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

/// The five public installation preferences share a single native read.
/// Custody inspection and policy settings keep their own admission protocols.
final class PublicBootstrap {
  PublicBootstrap(Duration timeout) : _reply = _read().timeout(timeout);
  final Future<Map> _reply;

  static Future<Map> _read() async {
    final value = await PlatformAppAppearanceClient.channel
        .invokeMethod<Object?>('bootstrapPublicState', const {'version': 1});
    if (value is! Map ||
        value['version'] is! int ||
        value['version'] != 1 ||
        !value.keys.every(
          const {
            'version',
            'theme',
            'pinShuffle',
            'setupComplete',
            'vaultKeyboard',
            'language',
          }.contains,
        )) {
      throw const FormatException('Invalid public preferences');
    }
    return value;
  }

  Future<bool> flag(String name) async => (await _reply)[name] as bool;
  Future<AppLanguageChoice> language() async =>
      AppLanguageChoice.parse((await _reply)['language']) ??
      (throw const FormatException('Invalid public preferences'));
  Future<AppAppearance> theme() async =>
      AppAppearance.values.byName((await _reply)['theme'] as String);
}
