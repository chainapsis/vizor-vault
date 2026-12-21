import 'dart:async';

import 'package:flutter/widgets.dart';

import '../native/connection_state_client.dart';
import '../../../core/copy/controller_messages.dart';

/// Foreground connection observations used by public advice and Home admission.
final class ConnectionStateController extends ChangeNotifier {
  ConnectionStateController(this.service)
    : _observation = ConnectionObservation.unknown(service.support);

  final ConnectionStateClient service;
  ConnectionObservation _observation;
  ConnectionObservation get observation => _observation;
  bool get hasObservation => _hasObservation;
  bool _hasObservation = false;
  ControllerMessage? get settingsFailure => _settingsFailure;
  ControllerMessage? _settingsFailure;
  int _generation = 0;
  bool _foreground = false;
  bool _disposed = false;
  bool _openingSettings = false;
  static int _nextPathGeneration = 0;
  StreamSubscription<ConnectionObservation>? _pathUpdates;
  Completer<void>? _firstPathUpdate;
  Timer? _firstPathTimer;

  void _stopPath() {
    _firstPathTimer?.cancel();
    _firstPathTimer = null;
    _firstPathUpdate?.complete();
    _firstPathUpdate = null;
    final updates = _pathUpdates;
    _pathUpdates = null;
    if (updates != null) unawaited(updates.cancel());
  }

  Future<void> _watchPath(int generation) {
    _stopPath();
    final first = Completer<void>();
    _firstPathUpdate = first;
    _firstPathTimer = Timer(const Duration(milliseconds: 1500), () {
      if (_disposed ||
          !_foreground ||
          generation != _generation ||
          !identical(_firstPathUpdate, first)) {
        return;
      }
      _firstPathTimer = null;
      _firstPathUpdate = null;
      _observation = const ConnectionObservation.unknown(
        ConnectionSupport.iosPath,
      );
      _hasObservation = true;
      first.complete();
      notifyListeners();
    });
    _pathUpdates = service.watchPath(++_nextPathGeneration).listen((result) {
      if (_disposed || !_foreground || generation != _generation) return;
      _observation = result;
      _hasObservation = true;
      if (identical(_firstPathUpdate, first)) {
        _firstPathTimer?.cancel();
        _firstPathTimer = null;
        _firstPathUpdate = null;
        first.complete();
      }
      notifyListeners();
    });
    return first.future;
  }

  void onLifecycle(AppLifecycleState state) {
    if (_disposed) return;
    final resumed = state == AppLifecycleState.resumed;
    if (service.support == ConnectionSupport.iosPath &&
        _foreground == resumed) {
      return;
    }
    _foreground = resumed;
    final generation = ++_generation;
    if (service.support == ConnectionSupport.iosPath) {
      if (_foreground) {
        unawaited(_watchPath(generation));
      } else {
        _stopPath();
        _observation = const ConnectionObservation.unknown(
          ConnectionSupport.iosPath,
        );
        _hasObservation = false;
        notifyListeners();
      }
    } else if (service.support == ConnectionSupport.observed) {
      if (_foreground) {
        unawaited(_read(generation));
      } else if (_hasObservation) {
        _observation = const ConnectionObservation.unknown(
          ConnectionSupport.observed,
        );
        _hasObservation = false;
        notifyListeners();
      }
    }
  }

  Future<void> _read(int generation) async {
    ConnectionObservation result;
    try {
      result = await service.read().timeout(const Duration(milliseconds: 1500));
      if (result.support != service.support) {
        result = ConnectionObservation.unknown(service.support);
      }
    } catch (_) {
      result = ConnectionObservation.unknown(service.support);
    }
    if (_disposed || !_foreground || generation != _generation) return;
    _observation = result;
    _hasObservation = true;
    _settingsFailure = null;
    notifyListeners();
  }

  Future<void> refresh() async {
    if (!_disposed &&
        _foreground &&
        service.support == ConnectionSupport.iosPath) {
      await _watchPath(++_generation);
      return;
    }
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
    _stopPath();
    ++_generation;
    super.dispose();
  }
}
