import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/privacy_event_client.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/features/scanning/native/unified_scan_client.dart';
import 'package:vizor_vault/features/scanning/widgets/qr_camera.dart';

import 'device.dart';

typedef _Preview = ({int texture, double width, double height, bool screen});

/// Ownership stays with the native scan, including the transition from the
/// unified camera to its selected signing consumer. A widget rebuild must
/// never prompt for a second window or open a second camera.
final class DesktopScan implements UnifiedScanClient, CameraPermissionClient {
  DesktopScan(this.device, this.onConceal, this.onCancel) {
    _channel.setMethodCallHandler(_message);
  }

  static const _channel = MethodChannel('vault.simulator/camera');
  final Device device;
  final VoidCallback onConceal;
  final Future<void> Function() onCancel;
  final _events = StreamController<UnifiedScanEvent>.broadcast(sync: true);
  final _hints = StreamController<SelectedScanStateHint>.broadcast(sync: true);
  final _preview = ValueNotifier<_Preview?>(null);
  UnifiedScanSession? _session;
  UnifiedRequestSelection? selection;
  UnifiedRequestSelection? _retired;
  CameraResult? _onFailure;
  int _epoch = 0;
  bool _closed = false;
  bool _started = false;
  bool _receiving = false;
  bool _consumed = false;
  bool _complete = false;
  bool presented = false;
  int _revision = 0;
  Map<String, Object?>? _progress;
  Future<void>? _draining;

  @override
  Stream<UnifiedScanEvent> get events => _events.stream;
  @override
  Stream<SelectedScanStateHint> get selectedStateHints => _hints.stream;
  @override
  Stream<String> get privacyRevocations => const Stream.empty();

  void _check(bool ok) {
    if (_closed || device.closed || !ok) throw const NativeFailure('inactive');
  }

  // The OS prompts only after the viewfinder is mounted. The window picker
  // grants a single window, never blanket screen recording.
  @override
  Future<bool> requestPermission() =>
      _channel.invokeMethod<bool>('permission').then((v) => v == true);

  @override
  Future<UnifiedScanSession> start(
    String id, {
    required UnifiedScanPurpose purpose,
  }) async {
    _check(purpose == UnifiedScanPurpose.any && _session == null && !_started);
    _retired = null;
    _progress = null;
    _consumed = false;
    _complete = false;
    presented = false;
    _revision = 0;
    _draining = null;
    return _session = UnifiedScanSession.fromReply({
      'version': 1,
      'id': id,
      'handle': newPrivateOperationId(),
      'generation': ++_epoch,
      'phase': 'scanning',
    }, id);
  }

  Widget camera(String handle, CameraResult onResult) {
    final owner = _session;
    if (owner == null ||
        (owner.handle != handle && selection?.selectedHandle != handle)) {
      return const SizedBox.shrink();
    }
    _onFailure = onResult;
    if (!_started && !_complete && _draining == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (identical(owner, _session) &&
            !_started &&
            !_closed &&
            _draining == null) {
          unawaited(_start(owner));
        }
      });
    }
    return ValueListenableBuilder<_Preview?>(
      valueListenable: _preview,
      builder: (_, frame, _) => ColoredBox(
        color: Colors.black,
        child: frame == null
            ? const SizedBox.expand()
            : ClipRect(
                child: FittedBox(
                  fit: frame.screen ? BoxFit.contain : BoxFit.cover,
                  child: SizedBox(
                    width: frame.width,
                    height: frame.height,
                    child: Texture(textureId: frame.texture),
                  ),
                ),
              ),
      ),
    );
  }

  Future<void> _start(UnifiedScanSession owner) async {
    _started = true;
    try {
      final ok = await _channel.invokeMethod<bool>('start', owner.id);
      if (ok != true && identical(owner, _session)) {
        _started = false;
        _fail();
      }
    } catch (_) {
      if (identical(owner, _session)) _fail();
    }
  }

  void _fail() {
    if (!_closed) {
      _onFailure?.call({'ok': false, 'error': 'camera_start_failed'});
    }
  }

  Future<void> _message(MethodCall call) async {
    final args = call.arguments;
    final bytes = args is Map ? args['bytes'] : null;
    try {
      if (_closed) return;
      if (call.method == 'conceal') return onConceal();
      final current = _session;
      if (!_started ||
          _complete ||
          _draining != null ||
          current == null ||
          (args is Map ? args['id'] : args) != current.id) {
        return;
      }
      switch (call.method) {
        case 'preview':
          if (args is! Map ||
              args['texture'] is! int ||
              args['texture'] == 0 ||
              args['width'] is! int ||
              args['height'] is! int ||
              args['screen'] is! bool ||
              args['width'] < 1 ||
              args['height'] < 1 ||
              args['width'] > 8192 ||
              args['height'] > 8192) {
            return _fail();
          }
          _preview.value = (
            texture: args['texture'],
            width: (args['width'] as int).toDouble(),
            height: (args['height'] as int).toDouble(),
            screen: args['screen'],
          );
        case 'clear':
          _preview.value = null;
        case 'cancelled':
          await onCancel();
        case 'failed':
          _fail();
        case 'frame':
          if (bytes is! Uint8List ||
              bytes.isEmpty ||
              bytes.length > maxFrameBytes) {
            return _fail();
          }
          if (_receiving) return;
          _receiving = true;
          try {
            await _accept(current, bytes);
          } finally {
            _receiving = false;
          }
      }
    } catch (_) {
      if (!_closed && !device.closed) _fail();
    } finally {
      if (bytes is Uint8List) bytes.fillRange(0, bytes.length, 0);
    }
  }

  Map<String, Object> _identity(UnifiedScanSession current) => {
    'version': 1,
    'id': current.id,
    'handle': current.handle,
    'generation': current.generation,
  };

  Future<void> _accept(UnifiedScanSession current, Uint8List frame) async {
    final reply = await device.feed(frame);
    if (_closed || !identical(current, _session) || _draining != null) return;
    final selected = selection;
    if (reply['event'] == 'unsupported') {
      if (selected == null) {
        _events.add(
          UnifiedScanEvent.fromNative({
            ..._identity(current),
            'phase': 'unsupported',
            'result': {'code': 'unsupported_qr', 'detectedNetwork': null},
          }),
        );
      }
      return;
    }
    if (reply['event'] == 'scan_ready') {
      // A concurrent snapshot must never see scanReady with an earlier
      // revision, or while either capture source can still deliver pixels.
      await _stop();
      if (_closed || !identical(current, _session)) return;
      _complete = true;
    }
    final progress = {
      'uniqueFragments': reply['unique'],
      'expectedFragments': reply['expected'],
    };
    UnifiedScanProgress.fromNative(progress);
    final first = _progress == null;
    _progress = progress;
    _revision++;
    if (first) {
      _events.add(
        UnifiedScanEvent.fromNative({
          ..._identity(current),
          'phase': 'candidate',
          'result': const {},
        }),
      );
    } else if (selected != null) {
      _hints.add(
        SelectedScanStateHint.fromPlatform({
          'version': 1,
          'id': current.id,
          'handle': selected.selectedHandle,
          'revision': _revision,
        })!,
      );
    }
  }

  Future<void> _stop() => _draining ??= _stopCapture();

  Future<void> _stopCapture() async {
    _preview.value = null;
    if (!_started) return;
    _started = false;
    final id = _session!.id;
    try {
      final stopped = await _channel
          .invokeMethod<bool>('stop', id)
          .timeout(const Duration(seconds: 5));
      if (stopped != true) throw const NativeFailure('inactive');
    } catch (_) {
      if (!_closed) onConceal();
      rethrow;
    }
  }

  @override
  Future<UnifiedRequestSelection> adopt(UnifiedScanSession session) async {
    _check(
      identical(_session, session) && selection == null && _progress != null,
    );
    return selection =
        UnifiedScanSelection.fromReply({
              ..._identity(session),
              'selection': 'request',
              'session': {
                'version': 1,
                'id': session.id,
                'handle': newPrivateOperationId(),
                'phase': 'scanning',
                'replacementCandidate': false,
                'signingRound': true,
              },
              'requestState': _complete ? 'scanReady' : 'scanning',
              'progress': _progress,
            }, session)
            as UnifiedRequestSelection;
  }

  @override
  Future<void> acknowledgeSelection(
    UnifiedScanSession session,
    UnifiedScanSelection selected,
  ) async {
    _check(identical(_session, session) && identical(selected, selection));
  }

  @override
  Future<SelectedScanState> readSelectedState(
    UnifiedRequestSelection selected,
  ) async {
    _check(identical(selection, selected));
    return SelectedScanState.fromReply({
      'version': 1,
      'id': selected.session.id,
      'handle': selected.selectedHandle,
      'status': 'snapshot',
      'revision': _revision,
      'consumed': _consumed,
      'phase': _complete ? 'scanReady' : 'scanning',
      'progress': _progress,
    }, selected);
  }

  @override
  Future<SelectedScanConsumeStatus> consumeSelectedState(
    UnifiedRequestSelection selected,
    int revision,
  ) async {
    _check(identical(selection, selected) && _complete);
    if (revision != _revision) return SelectedScanConsumeStatus.changed;
    _consumed = true;
    return SelectedScanConsumeStatus.consumed;
  }

  Future<Reply> review(String id, String handle) async {
    _check(
      _complete &&
          _consumed &&
          !_started &&
          selection?.session.id == id &&
          selection?.selectedHandle == handle,
    );
    await _stop();
    return device.hidden();
  }

  @override
  Future<void> acknowledgePresentation(UnifiedScanSelection selected) async {
    // On cancellation the mobile controller acknowledges a hidden frame
    // after cleanup instead of painting a review. Only the exact retired
    // selection may settle that receipt. It must never arm approval.
    if (identical(selected, _retired)) {
      _retired = null;
      return;
    }
    _check(identical(selected, selection) && _complete && _consumed);
    presented = true;
  }

  @override
  Future<void> cancel(UnifiedScanSession session) async {
    if (identical(session, _session)) await release(session.id, discard: true);
  }

  @override
  Future<void> acknowledgeCancelledHidden(UnifiedScanSession session) async {
    _check(!identical(_session, session));
  }

  Future<void> release(String id, {bool discard = false}) async {
    if (_session?.id != id) return;
    final pending = _stop();
    final retired = presented ? null : selection;
    _session = null;
    selection = null;
    _onFailure = null;
    presented = false;
    await pending;
    if (discard && !device.closed) await device.discardScan();
    if (_session == null && !_closed) _retired = retired;
  }

  void dispose() {
    _closed = true;
    _channel.setMethodCallHandler(null);
    if (_started) unawaited(_stop().catchError((Object _) {}));
    _session = null;
    _preview.dispose();
    unawaited(_events.close());
    unawaited(_hints.close());
  }
}
