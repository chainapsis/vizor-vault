import 'package:flutter/foundation.dart';

import '../native/app_appearance_client.dart';
import 'app_appearance_controller.dart';

/// Public installation preference. An unreadable value is distinct from off.
final class PasswordKeyboardPreference extends ChangeNotifier {
  bool? _enabled;
  bool get busy => _busy;
  bool _busy = false;
  bool? get enabled => _enabled;
  bool saveFailed = false;
  bool _disposed = false;

  static const title = 'Vault keyboard for passwords';
  static const detail =
      'Use the built-in keyboard instead of the system keyboard for all vaults.';
  static const unavailable = 'Couldn’t load the password keyboard setting.';

  Future<bool> _exchange(bool? value) async {
    final reply = await PlatformAppAppearanceClient.channel
        .invokeMethod<Object?>(
          value == null ? 'passwordKeyboardRead' : 'passwordKeyboardWrite',
          {'version': 1, 'enabled': ?value},
        )
        .timeout(AppAppearanceController.requestTimeout);
    if (reply is Map &&
        reply.length == 2 &&
        reply['version'] is int &&
        reply['version'] == 1 &&
        reply['enabled'] is bool) {
      return reply['enabled'] as bool;
    }
    throw const FormatException('Invalid keyboard preference');
  }

  Future<void> load() => _update(null);
  Future<void> set(bool value) => _update(value);

  Future<void> _update(bool? value) async {
    if (_disposed || _busy) return;
    _busy = true;
    notifyListeners();
    try {
      try {
        _enabled = await _exchange(value);
      } catch (_) {
        if (value == null || _disposed) rethrow;
        // A commit may have succeeded even if the response was lost.
        _enabled = await _exchange(null);
      }
    } catch (_) {
      _enabled = null;
    } finally {
      saveFailed = value != null && value != _enabled;
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
