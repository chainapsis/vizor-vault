import 'dart:async';

import 'package:flutter/widgets.dart';

import '../data/connection_state_service.dart';
import 'copy/controller_messages.dart';

/// Advisory settings only; never enters inventory, custody or signing state.
final class ConnectionStateController extends ChangeNotifier {
  ConnectionStateController(this.service)
    : _observation = ConnectionObservation.unknown(service.support);

  final ConnectionStateService service;
  ConnectionObservation _observation;
  ConnectionObservation get observation => _observation;
  ControllerMessage? get settingsFailure => _settingsFailure;
  ControllerMessage? _settingsFailure;
  int _generation = 0;
  bool _foreground = false;
  bool _disposed = false;
  bool _openingSettings = false;

  void onLifecycle(AppLifecycleState state) {
    if (_disposed) return;
    _foreground = state == AppLifecycleState.resumed;
    final generation = ++_generation;
    if (_foreground && service.support == ConnectionSupport.observed) {
      unawaited(_read(generation));
    }
  }

  Future<void> _read(int generation) async {
    ConnectionObservation result;
    try {
      result = await service.read();
      if (result.support != service.support) {
        result = ConnectionObservation.unknown(service.support);
      }
    } catch (_) {
      result = ConnectionObservation.unknown(service.support);
    }
    if (_disposed || !_foreground || generation != _generation) return;
    _observation = result;
    _settingsFailure = null;
    notifyListeners();
  }

  Future<void> refresh() async {
    if (_disposed ||
        !_foreground ||
        service.support != ConnectionSupport.observed) {
      return;
    }
    await _read(++_generation);
  }

  Future<void> openSettings({
    ConnectionSettingsTarget target = ConnectionSettingsTarget.connections,
  }) async {
    if (_disposed ||
        !_foreground ||
        _openingSettings ||
        service.support != ConnectionSupport.observed) {
      return;
    }
    _openingSettings = true;
    _settingsFailure = null;
    final generation = _generation;
    try {
      await service.openSettings(target: target);
    } catch (_) {
      if (!_disposed && _foreground && generation == _generation) {
        _settingsFailure = const ControllerMessage(
          ControllerMessageCode.connectionSettingsOpenFailed,
        );
      }
    } finally {
      _openingSettings = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    ++_generation;
    super.dispose();
  }
}
