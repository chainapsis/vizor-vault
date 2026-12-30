import 'dart:math';

import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;
import 'package:flutter/widgets.dart';

import '../native/app_appearance_client.dart';
import 'app_appearance_controller.dart';
import '../../../core/l10n/vault_l10n.dart';

enum _PinShuffleFailure { read, save }

/// Installation-wide, public presentation preference. Never holds a keypad.
final class PinShuffleController extends ChangeNotifier {
  // Match the native default without treating a failed read as a saved choice.
  bool? _confirmed;
  bool? get confirmed => _confirmed;
  bool get enabled => _confirmed ?? true;

  @visibleForTesting
  set enabled(bool value) => _confirmed = value;

  // A failed read covers one prompt, including a read completed at startup.
  // The next prompt must read again without changing the saved choice.
  bool _fallbackAvailable = false;

  bool? takePromptChoice() {
    if (busy) return null;
    if (_confirmed != null) return _confirmed;
    if (!_fallbackAvailable) return null;
    _fallbackAvailable = false;
    return true;
  }

  bool _setupComplete = false;
  bool get setupComplete => _setupComplete;
  bool ready = false;
  bool busy = false;
  bool _reading = false;
  bool get reading => _reading;
  _PinShuffleFailure? _failure;

  /// Read while building, so it follows a language change.
  String? get error => switch (_failure) {
    _PinShuffleFailure.read => PinShuffleCopy.readError,
    _PinShuffleFailure.save => PinShuffleCopy.saveError,
    null => null,
  };
  bool _disposed = false;

  // In memory only. Reject a repeat of the entire last permutation.
  List<int>? _previous;
  List<int> nextDigits() {
    final random = Random.secure();
    final digits = List<int>.generate(10, (i) => i);
    do {
      digits.shuffle(random);
    } while (listEquals(digits, _previous));
    return _previous = List<int>.unmodifiable(digits);
  }

  Future<bool> _request(bool? value, {String? method}) async {
    final reply = await PlatformAppAppearanceClient.channel
        .invokeMethod<Object?>(
          method ?? (value == null ? 'pinShuffleRead' : 'pinShuffleWrite'),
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
    throw const FormatException('Invalid keypad preference');
  }

  // Completion is independent of the PIN choice, including password and restore.
  Future<void> markSetupComplete() async {
    if (_disposed || _setupComplete) return;
    _setupComplete = true;
    try {
      await _request(null, method: 'pinShuffleSetupComplete');
    } catch (_) {
      // A failed presentation marker must never undo a completed setup.
    }
  }

  Future<void> _loadSetupMarker(PublicBootstrap? bootstrap) async {
    try {
      final done =
          await (bootstrap?.flag('setupComplete') ??
              _request(null, method: 'pinShuffleSetupRead'));
      if (!_disposed && done) _setupComplete = true;
    } catch (_) {
      // Keep Settings available if first-run eligibility cannot be determined.
      _setupComplete = true;
    }
  }

  Future<bool> load({PublicBootstrap? bootstrap}) =>
      _update(null, includeSetup: true, bootstrap: bootstrap);
  Future<bool> checkAgain() => _update(null);
  Future<bool> set(bool value) => _update(value);

  Future<bool> _update(
    bool? value, {
    bool includeSetup = false,
    PublicBootstrap? bootstrap,
  }) async {
    if (busy || _disposed) return false;
    busy = true;
    _reading = value == null;
    _fallbackAvailable = false;
    notifyListeners();
    try {
      final marker = includeSetup ? _loadSetupMarker(bootstrap) : null;
      bool observed;
      try {
        try {
          observed = await (bootstrap?.flag('pinShuffle') ?? _request(value));
        } finally {
          await marker;
        }
      } catch (_) {
        if (value == null || _disposed) rethrow;
        // A lost reply can follow a successful commit. Never replay the write.
        _reading = true;
        notifyListeners();
        observed = await _request(null);
      }
      if (_disposed) return false;
      _confirmed = observed;
      _failure = value == null || value == observed
          ? null
          : _PinShuffleFailure.save;
    } catch (_) {
      // A lost write and failed readback leave the committed setting unknown.
      if (value != null) _confirmed = null;
      _fallbackAvailable = value == null && _confirmed == null;
      _failure = value == null
          ? _PinShuffleFailure.read
          : _PinShuffleFailure.save;
    } finally {
      ready = true;
      _reading = false;
      busy = false;
      if (!_disposed) notifyListeners();
    }
    return !_disposed && _failure == null;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

abstract final class PinShuffleCopy {
  static String get title => l10n.shufflePinKeypad;
  static String get scope => l10n.forAllVaultsOnThisDevice;
  static String get detail => l10n.digitsMoveBeforeEachPinEntry;
  static String get readError => l10n.couldntLoadThePinKeypadSetting;
  static String get saveError => l10n.couldntSaveThePinKeypadSetting;
}

class PinShuffleScope extends InheritedNotifier<PinShuffleController> {
  const PinShuffleScope({
    super.key,
    required PinShuffleController controller,
    required super.child,
  }) : super(notifier: controller);

  static PinShuffleController? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PinShuffleScope>()?.notifier;
}
