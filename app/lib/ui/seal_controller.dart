import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../data/native_service.dart';
import '../data/review.dart';

typedef FixtureLoader = Future<Map<String, String>> Function();

Future<Map<String, String>> loadSyntheticFixture() async {
  final account = await rootBundle.load('assets/synthetic/account-export.cbor');
  final request = await rootBundle.load('assets/synthetic/request.cbor');
  return {
    'account': hexBytes(
      account.buffer.asUint8List(account.offsetInBytes, account.lengthInBytes),
    ),
    'request': hexBytes(
      request.buffer.asUint8List(request.offsetInBytes, request.lengthInBytes),
    ),
  };
}

class SealController extends ChangeNotifier {
  SealController(this._native, {FixtureLoader? fixtureLoader})
    : _fixtureLoader = fixtureLoader ?? loadSyntheticFixture;
  final NativeService _native;
  final FixtureLoader _fixtureLoader;
  int _epoch = 0;
  bool _disposed = false;
  bool busy = false;
  bool covered = false;
  String? error;
  TransactionReview? review;
  Map<String, dynamic>? capabilities;
  Timer? _timeout;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> probe() async {
    if (busy || covered) return;
    final epoch = ++_epoch;
    busy = true;
    error = null;
    _notify();
    try {
      final result = await _native.probe();
      if (epoch == _epoch && !_disposed) capabilities = result;
    } catch (_) {
      if (epoch == _epoch) error = 'Native capability probe unavailable.';
    } finally {
      if (epoch == _epoch) {
        busy = false;
        _notify();
      }
    }
  }

  Future<void> loadRequest() async {
    if (busy || covered || review != null) return;
    final epoch = ++_epoch;
    busy = true;
    error = null;
    _notify();
    try {
      await _native.call({'op': 'reset'});
      final fixture = await _fixtureLoader();
      if (epoch != _epoch || _disposed) return;
      // Include native validation and bridge latency in the visible deadline.
      _timeout = Timer(const Duration(seconds: 120), () => unawaited(cancel()));
      final result = await _native.call({'op': 'open', ...fixture});
      if (epoch != _epoch || _disposed) {
        final handle = result['handle'];
        if (handle is String) {
          await _native.call({'op': 'cancel', 'handle': handle});
        }
        return;
      }
      review = TransactionReview.fromNative(result);
    } catch (_) {
      if (epoch == _epoch) {
        _timeout?.cancel();
        _timeout = null;
        error = 'Request rejected or native session unavailable.';
        await _resetNative();
      }
    } finally {
      if (epoch == _epoch) {
        busy = false;
        _notify();
      }
    }
  }

  Future<void> _resetNative() async {
    try {
      await _native.call({'op': 'reset'});
    } catch (_) {
      // The UI remains discarded; no fallback or signing path exists.
    }
  }

  Future<void> cancel({bool background = false}) async {
    ++_epoch;
    _timeout?.cancel();
    _timeout = null;
    review = null;
    error = null;
    busy = false;
    covered = background;
    _notify();
    await _resetNative();
  }

  void resume() {
    covered = false;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    ++_epoch;
    _timeout?.cancel();
    unawaited(_resetNative());
    super.dispose();
  }
}
