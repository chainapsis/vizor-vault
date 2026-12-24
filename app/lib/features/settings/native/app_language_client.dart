import '../../../core/l10n/app_language.dart';
import '../../../core/native/native_client.dart';
import 'app_appearance_client.dart';
import '../../../core/l10n/vault_l10n.dart';

abstract interface class AppLanguageClient {
  Future<AppLanguageChoice> read();
  Future<AppLanguageChoice> write(AppLanguageChoice value);
}

/// One app-wide choice. Native reads the same record for the text it draws.
final class PlatformAppLanguageClient implements AppLanguageClient {
  static const _channel = PlatformAppAppearanceClient.channel;

  @override
  Future<AppLanguageChoice> read() =>
      _invoke('appLanguageRead', const {'version': 1});

  @override
  Future<AppLanguageChoice> write(AppLanguageChoice value) =>
      _invoke('appLanguageWrite', {'version': 1, 'language': value.wire});

  Future<AppLanguageChoice> _invoke(
    String method,
    Map<String, Object> arguments,
  ) async {
    try {
      final reply = await _channel.invokeMethod<Object?>(method, arguments);
      if (reply is Map &&
          reply.length == 2 &&
          reply['version'] is int &&
          reply['version'] == 1) {
        final choice = AppLanguageChoice.parse(reply['language']);
        if (choice != null) return choice;
      }
    } catch (_) {
      throw const NativeFailure('app_language_unavailable');
    }
    throw const NativeFailure('app_language_unavailable');
  }
}
