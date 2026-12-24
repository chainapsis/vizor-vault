import 'dart:async';

import 'package:flutter/foundation.dart';

import '../native/app_appearance_client.dart';
import 'app_appearance_controller.dart';
import '../../../core/l10n/vault_l10n.dart';

/// Public installation preference. An unreadable value is distinct from off.
final class VaultKeyboardPreference extends ChangeNotifier {
  bool? _enabled;
  bool get busy => _busy;
  bool _busy = false;
  bool _reading = false;
  bool get reading => _reading;
  bool? get enabled => _enabled;
  // A failed read changes the effective keyboard, never the stored preference.
  bool get useVaultKeyboard => _enabled ?? true;
  bool _hasPrompted = false;
  bool saveFailed = false;
  bool _disposed = false;

  static String get title => l10n.vaultKeyboard;
  static String get detail => l10n.passwordsPassphrasesAndRecoveryPhrases;

  void prepareForPrompt() {
    // The first prompt shares the startup read, even if it already failed.
    if (_hasPrompted && _enabled == null && !_busy) unawaited(load());
    _hasPrompted = true;
  }

  Future<bool> _exchange(bool? value) async {
    final reply = await PlatformAppAppearanceClient.channel
        .invokeMethod<Object?>(
          value == null ? 'vaultKeyboardRead' : 'vaultKeyboardWrite',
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

  Future<void> load({PublicBootstrap? bootstrap}) => _update(null, bootstrap);
  Future<void> set(bool value) => _update(value);

  Future<void> _update(bool? value, [PublicBootstrap? bootstrap]) async {
    if (_disposed || _busy) return;
    _busy = true;
    _reading = value == null;
    notifyListeners();
    try {
      try {
        _enabled = await (bootstrap?.flag('vaultKeyboard') ?? _exchange(value));
      } catch (_) {
        if (value == null || _disposed) rethrow;
        // A commit may have succeeded even if the response was lost.
        _reading = true;
        notifyListeners();
        _enabled = await _exchange(null);
      }
    } catch (_) {
      _enabled = null;
    } finally {
      saveFailed = value != null && value != _enabled;
      _reading = false;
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
