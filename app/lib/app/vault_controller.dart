import '../core/copy/app_messages.dart';

import 'package:flutter/widgets.dart';

import '../core/native/capability.dart';
import '../core/native/native_client.dart';

class VaultController extends ChangeNotifier {
  VaultController(this._native);
  final CapabilityClient _native;
  int _epoch = 0;
  bool _disposed = false;
  bool busy = false;
  AppMessage? error;
  CapabilityAssessment? capability;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> probe() async {
    if (busy) return;
    final epoch = ++_epoch;
    busy = true;
    error = null;
    _notify();
    try {
      final result = await _native.probe();
      if (epoch == _epoch && !_disposed) {
        capability = CapabilityAssessment.fromNative(result);
      }
    } catch (_) {
      if (epoch == _epoch) {
        capability = CapabilityAssessment.unavailable();
        error = AppMessage.nativeCapabilityInspectionUnavailable;
      }
    } finally {
      if (epoch == _epoch) {
        busy = false;
        _notify();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    ++_epoch;
    super.dispose();
  }
}
