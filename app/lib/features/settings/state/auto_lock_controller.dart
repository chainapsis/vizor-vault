import 'dart:async';

import 'package:flutter/widgets.dart';

import '../native/auto_lock_client.dart';

enum AutoLockSettingFailure { read, save }

/// Displays native readback only; it never starts a Dart lock timer.
final class AutoLockController extends ChangeNotifier {
  AutoLockController(this._client);
  final AutoLockClient _client;
  AutoLockDelay? delay;
  AutoLockSettingFailure? failure;
  bool busy = false;
  bool changing = false;
  bool _active = true;
  bool _disposed = false;
  bool _refreshOnResume = false;
  int _generation = 0;

  bool _current(int generation) =>
      !_disposed && _active && generation == _generation;

  void _finish() {
    if (_disposed) return;
    busy = changing = false;
    if (_active && _refreshOnResume) {
      _refreshOnResume = false;
      unawaited(load());
    } else {
      notifyListeners();
    }
  }

  Future<void> load() async {
    if (_disposed || !_active || busy) return;
    final generation = ++_generation;
    busy = true;
    notifyListeners();
    try {
      final observed = await _client.read();
      if (!_current(generation)) return;
      delay = observed;
      failure = null;
    } catch (_) {
      if (!_current(generation)) return;
      delay = null;
      failure = AutoLockSettingFailure.read;
    } finally {
      _finish();
    }
  }

  Future<void> set(AutoLockDelay value) async {
    if (_disposed || !_active || busy || (delay == value && failure == null)) {
      return;
    }
    final generation = ++_generation;
    busy = changing = true;
    failure = null;
    notifyListeners();
    try {
      final observed = await _client.set(value);
      if (!_current(generation)) return;
      delay = observed;
    } catch (_) {
      if (!_current(generation)) return;
      // A failed reply can follow a commit. Read once; never repeat the write.
      try {
        final observed = await _client.read();
        if (!_current(generation)) return;
        delay = observed;
      } catch (_) {
        if (!_current(generation)) return;
        delay = null;
      }
      if (_current(generation)) failure = AutoLockSettingFailure.save;
    } finally {
      _finish();
    }
  }

  void onLifecycle(AppLifecycleState state) {
    if (_disposed) return;
    _active = state == AppLifecycleState.resumed;
    if (!_active && busy) {
      ++_generation;
      delay = null;
      _refreshOnResume = true;
      notifyListeners();
    } else if (_active && _refreshOnResume && !busy) {
      _refreshOnResume = false;
      unawaited(load());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    ++_generation;
    super.dispose();
  }
}
