import 'copy/app_messages.dart';

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';

import '../data/capability.dart';
import '../data/camera_service.dart';
import '../data/native_service.dart';
import '../data/qr_lifetime.dart';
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

class VaultController extends ChangeNotifier {
  VaultController(
    this._native, {
    FixtureLoader? fixtureLoader,
    CameraService? cameraService,
  }) : _fixtureLoader = fixtureLoader ?? loadSyntheticFixture,
       _camera = cameraService ?? PlatformCameraService();
  final NativeService _native;
  final FixtureLoader _fixtureLoader;
  final CameraService _camera;
  String? scanHandle;
  int uniqueFragments = 0;
  int expectedFragments = 0;
  int _epoch = 0;
  bool _disposed = false;
  bool busy = false;
  bool covered = false;
  AppMessage? error;
  TransactionReview? review;
  CapabilityAssessment? capability;
  Timer? _timeout;
  bool _awaitingPermission = false;
  Completer<void>? _permissionResume;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> probe() async {
    if (busy || covered || scanHandle != null) return;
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
        error = AppMessage.previewNativeCapabilityInspectionIsUnavailable;
      }
    } finally {
      if (epoch == _epoch) {
        _awaitingPermission = false;
        busy = false;
        _notify();
      }
    }
  }

  Future<void> loadRequest() async {
    if (busy || covered || review != null || scanHandle != null) return;
    final epoch = ++_epoch;
    busy = true;
    error = null;
    _notify();
    try {
      await _native.call({'op': 'reset'});
      final fixture = await _fixtureLoader();
      if (epoch != _epoch || _disposed) return;
      final result = await _native.call({'op': 'open', ...fixture});
      if (epoch != _epoch || _disposed) {
        final handle = result['handle'];
        if (handle is String) {
          await _native.call({'op': 'cancel', 'handle': handle});
        }
        return;
      }
      final completed = TransactionReview.fromNative(result);
      _captureLifetime(result['lifetime'], completed.handle);
      review = completed;
    } catch (_) {
      if (epoch == _epoch) {
        _timeout?.cancel();
        _timeout = null;
        error = AppMessage.previewRequestRejectedOrNativeSessionUnavailable;
        await _resetNative();
      }
    } finally {
      if (epoch == _epoch) {
        _awaitingPermission = false;
        busy = false;
        _notify();
      }
    }
  }

  Future<void> startScan() async {
    if (busy || covered || review != null || scanHandle != null) return;
    final epoch = ++_epoch;
    busy = true;
    error = null;
    uniqueFragments = 0;
    expectedFragments = 0;
    _notify();
    try {
      _awaitingPermission = true;
      final permitted = await _camera.requestPermission();
      if (epoch != _epoch || _disposed) return;
      if (covered) {
        await (_permissionResume ??= Completer<void>()).future;
      }
      if (epoch != _epoch || _disposed) return;
      _awaitingPermission = false;
      if (!permitted) {
        error = AppMessage.previewCameraPermissionIsRequiredAllowItIn;
        return;
      }
      await _native.call({'op': 'reset'});
      final fixture = await _fixtureLoader();
      if (epoch != _epoch || _disposed) return;
      final result = await _native.call({
        'op': 'scanbegin',
        'account': fixture['account'],
      });
      final handle = result['handle'];
      if (epoch != _epoch || _disposed) {
        if (handle is String) {
          await _native.call({'op': 'cancel', 'handle': handle});
        }
        return;
      }
      if (result['status'] != 'scanning' ||
          handle is! String ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(handle)) {
        throw const NativeFailure('invalid_scan_session');
      }
      _captureLifetime(result['lifetime'], handle);
      scanHandle = handle;
    } catch (_) {
      if (epoch == _epoch) {
        _timeout?.cancel();
        _timeout = null;
        error = AppMessage.previewCameraOrNativeScanSessionUnavailableRetry;
        await _resetNative();
      }
    } finally {
      if (epoch == _epoch) {
        _awaitingPermission = false;
        busy = false;
        _notify();
      }
    }
  }

  void _captureLifetime(Object? value, String handle) {
    _timeout?.cancel();
    _timeout = null;
    if (QrLifetime.fromNative(value) case TimedQrLifetime(:final remaining)) {
      final epoch = _epoch;
      _timeout = Timer(remaining, () {
        if (epoch == _epoch && !_disposed) {
          unawaited(_discard(exactHandle: handle));
        }
      });
    }
  }

  void acceptCameraResult(String sourceHandle, Map<String, dynamic> result) {
    if (_disposed || covered || scanHandle != sourceHandle) return;
    try {
      if (result['ok'] != true || result['handle'] != sourceHandle) {
        throw const NativeFailure('camera_scan_failed');
      }
      if (result.containsKey('review')) {
        final completed = TransactionReview.fromNative(result);
        if (completed.handle != sourceHandle) {
          throw const NativeFailure('invalid_scan_session');
        }
        review = completed;
        scanHandle = null;
      } else {
        final status = result['status'];
        final unique = result['uniqueFragments'];
        final expected = result['expectedFragments'];
        if ((status != 'incomplete' && status != 'duplicate') ||
            unique is! int ||
            unique < 0 ||
            unique > 256 ||
            expected is! int ||
            expected < 1 ||
            expected > 128) {
          throw const NativeFailure('invalid_scan_progress');
        }
        uniqueFragments = unique;
        expectedFragments = expected;
      }
      _notify();
    } catch (_) {
      unawaited(_discardFailedScan(sourceHandle));
    }
  }

  Future<void> _discardFailedScan(String handle) async {
    if (scanHandle != handle || _disposed) return;
    final failedEpoch = _epoch + 1;
    await cancel();
    if (_epoch == failedEpoch &&
        !_disposed &&
        scanHandle == null &&
        review == null &&
        !covered) {
      error = AppMessage.previewQRRequestRejectedOrCameraUnavailableStart;
      _notify();
    }
  }

  Future<void> _resetNative() async {
    try {
      await _native.call({'op': 'reset'});
    } catch (_) {
      // The UI remains discarded; no fallback or signing path exists.
    }
  }

  Future<void> cancel({bool background = false}) =>
      _discard(background: background);

  Future<void> _discard({bool background = false, String? exactHandle}) async {
    ++_epoch;
    _awaitingPermission = false;
    _permissionResume?.complete();
    _permissionResume = null;
    _timeout?.cancel();
    _timeout = null;
    review = null;
    scanHandle = null;
    uniqueFragments = 0;
    expectedFragments = 0;
    error = null;
    busy = false;
    covered = background;
    _notify();
    if (exactHandle == null) {
      await _resetNative();
    } else {
      try {
        await _native.call({'op': 'cancel', 'handle': exactHandle});
      } catch (_) {
        // The synthetic route is discarded even if exact cleanup cannot reply.
      }
    }
  }

  void onLifecycle(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      resume();
    } else if (state == AppLifecycleState.inactive && _awaitingPermission) {
      // No native session exists during the permission prompt. Actual background
      // states still invalidate this intent rather than resuming it later.
      covered = true;
      _notify();
    } else {
      unawaited(cancel(background: true));
    }
  }

  void resume() {
    covered = false;
    _permissionResume?.complete();
    _permissionResume = null;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    ++_epoch;
    _awaitingPermission = false;
    _permissionResume?.complete();
    _permissionResume = null;
    _timeout?.cancel();
    unawaited(_resetNative());
    super.dispose();
  }
}
