import 'package:flutter/foundation.dart';

import '../native/experimental_setting_client.dart';
import '../../../core/copy/controller_messages.dart';

/// Presentation state only. Native code owns disclosure and request admission.
final class ExperimentalSettingController extends ChangeNotifier {
  ExperimentalSettingController(this._service);

  final ExperimentalSettingClient _service;
  ExperimentalPreference? _preference;
  ControllerMessage? message;
  bool _needsRepair = false;
  bool _busy = false;
  bool _changing = false;
  bool _disposed = false;
  int _generation = 0;

  bool get enabled => _preference?.enabled ?? false;
  bool get available => _preference != null;
  bool get needsRepair => _needsRepair;
  bool get busy => _busy;
  bool get changing => _changing;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> load() async {
    if (_disposed || _busy) return;
    final generation = ++_generation;
    _needsRepair = false;
    _busy = true;
    _notify();
    try {
      final observed = await _service.read();
      if (_disposed || generation != _generation) return;
      _preference = observed;
      message = null;
    } catch (error) {
      if (_disposed || generation != _generation) return;
      _preference = null;
      _needsRepair = error is ExperimentalSettingNeedsRepair;
      message = const ControllerMessage(
        ControllerMessageCode.experimentalSettingUnchecked,
      );
    } finally {
      if (!_disposed && generation == _generation) {
        _busy = false;
        _notify();
      }
    }
  }

  Future<void> set(bool value) async {
    final current = _preference;
    if (_disposed || _busy || (current != null && current.enabled == value)) {
      return;
    }
    final generation = ++_generation;
    _needsRepair = false;
    _busy = true;
    _changing = true;
    message = null;
    _notify();
    try {
      final observed = await _service.set(enabled: value);
      if (_disposed || generation != _generation) return;
      _preference = observed;
    } catch (_) {
      if (_disposed || generation != _generation) return;
      // A transport failure may follow a native commit. Read once so Dart
      // never advertises an assumed value or retries the mutation.
      try {
        final observed = await _service.read();
        if (_disposed || generation != _generation) return;
        _preference = observed;
      } catch (error) {
        if (_disposed || generation != _generation) return;
        _preference = null;
        _needsRepair = error is ExperimentalSettingNeedsRepair;
      }
      if (!_disposed && generation == _generation) {
        message = const ControllerMessage(
          ControllerMessageCode.experimentalSettingSaveFailed,
        );
      }
    } finally {
      if (!_disposed && generation == _generation) {
        _changing = false;
        _busy = false;
        _notify();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    ++_generation;
    super.dispose();
  }
}
