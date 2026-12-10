import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';

import '../../../core/design/theme/app_theme.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/design_tokens.dart';

typedef CameraResult = void Function(Map<String, dynamic> response);
typedef CameraBuilder = Widget Function(String handle, CameraResult onResult);

/// Ephemeral control state for one mounted native camera; never a preference.
class QrCameraTorchController extends ChangeNotifier {
  Object? _owner;
  Future<void> Function(bool)? _write;
  bool _available = false, _enabled = false, _busy = false;
  bool _disposed = false, _notificationPending = false;
  bool get available => _available;
  bool get enabled => _enabled;
  bool get busy => _busy;

  void _notify() {
    if (_disposed) return;
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_notificationPending) return;
      _notificationPending = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _notificationPending = false;
        if (!_disposed) notifyListeners();
      });
    } else {
      notifyListeners();
    }
  }

  void _attach(Object owner, Future<void> Function(bool) write) {
    if (_disposed) return;
    _owner = owner;
    _write = write;
    _available = _enabled = _busy = false;
    _notify();
  }

  void _observe(Object owner, bool available, bool enabled) {
    if (_disposed || !identical(_owner, owner)) return;
    _available = available;
    _enabled = enabled;
    _notify();
  }

  void _detach(Object owner) {
    if (!identical(_owner, owner)) return;
    _owner = null;
    _write = null;
    _available = _enabled = _busy = false;
    _notify();
  }

  Future<void> toggle() async {
    final write = _write;
    if (_disposed || !_available || _busy || write == null) return;
    final owner = _owner;
    _busy = true;
    _notify();
    try {
      await write(!_enabled);
    } catch (_) {
      // Hardware rejection does not become a QR/decode failure. Only native
      // torch-state events change the selected state.
    } finally {
      if (!_disposed && identical(_owner, owner)) {
        _busy = false;
        _notify();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _owner = null;
    _write = null;
    super.dispose();
  }
}

class QrCameraTorchHost extends StatefulWidget {
  const QrCameraTorchHost({super.key, required this.builder});
  final Widget Function(BuildContext, QrCameraTorchController) builder;
  @override
  State<QrCameraTorchHost> createState() => _QrCameraTorchHostState();
}

class _QrCameraTorchHostState extends State<QrCameraTorchHost> {
  final controller = QrCameraTorchController();
  @override
  Widget build(BuildContext context) => _QrCameraTorchScope(
    controller: controller,
    child: widget.builder(context, controller),
  );
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }
}

class _QrCameraTorchScope extends InheritedWidget {
  const _QrCameraTorchScope({required this.controller, required super.child});
  final QrCameraTorchController controller;
  @override
  bool updateShouldNotify(_QrCameraTorchScope oldWidget) =>
      controller != oldWidget.controller;
}

class QrCameraSurface extends StatelessWidget {
  const QrCameraSurface({
    super.key,
    required this.handle,
    required this.onResult,
    this.builder,
  });

  final String handle;
  final CameraResult onResult;
  final CameraBuilder? builder;

  @override
  Widget build(BuildContext context) => QrCameraPreviewSemantics(
    child:
        builder?.call(handle, onResult) ??
        QrCamera(handle: handle, onResult: onResult),
  );
}

/// Keeps the platform preview's accessibility surface free of decoded data.
class QrCameraPreviewSemantics extends StatelessWidget {
  const QrCameraPreviewSemantics({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    key: const ValueKey('qr-camera-preview-semantics'),
    container: true,
    image: true,
    label: ScreenCopy.qrCameraPreview,
    hint: ScreenCopy.qrCameraHint,
    excludeSemantics: true,
    child: child,
  );
}

Map<String, dynamic> decodeCameraResult(Object? payload) {
  if (payload is! Uint8List || payload.isEmpty || payload.length > 128 * 1024) {
    throw const FormatException('Invalid camera result');
  }
  final decoded = jsonDecode(utf8.decode(payload));
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('Invalid camera result');
  }
  return decoded;
}

class QrCamera extends StatefulWidget {
  const QrCamera({super.key, required this.handle, required this.onResult});
  final String handle;
  final CameraResult onResult;

  @override
  State<QrCamera> createState() => _QrCameraState();
}

class _QrCameraState extends State<QrCamera>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  _QrCameraClient? _client;
  QrCameraTorchController? _torch;
  Object? _torchOwner;
  // Native torch fact received since the view last became inactive.
  ({bool available, bool enabled})? _nativeTorch;
  late final AnimationController _previewCover;
  int _viewEpoch = 0;
  bool _firstFrameSeen = false;
  bool _firstFramePresented = false;
  bool _presentationClosed = false;

  @override
  void initState() {
    super.initState();
    _previewCover = AnimationController(
      vsync: this,
      value: 1,
      duration: VaultMotion.feedback,
    );
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_firstFrameSeen &&
        !_presentationClosed &&
        _foreground &&
        VaultMotion.reduced(context)) {
      _previewCover.value = 0;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _revealFirstFrame();
      _restoreTorch();
      return;
    }
    final owner = _torchOwner;
    if (owner != null) _torch?._observe(owner, false, false);
    // Both platforms turn the torch off on inactivity. Forget the old fact so
    // resume shows only state native reports after this point.
    _nativeTorch = null;
    // Native unified capture pauses across a transient inactive interval. Keep
    // its rendering fact, but never reveal while inactive or after background.
    if (state != AppLifecycleState.inactive) _presentationClosed = true;
    _previewCover.value = 1;
  }

  /// Native republishes the torch after transient inactivity, possibly before
  /// Flutter resumes. Show that fact, never one from before the interval.
  void _restoreTorch() {
    final owner = _torchOwner, torch = _nativeTorch;
    if (owner == null || torch == null || _presentationClosed) return;
    _torch?._observe(owner, torch.available, torch.enabled);
  }

  bool get _foreground =>
      WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  void _revealFirstFrame() {
    if (!_firstFrameSeen || _presentationClosed || !_foreground) return;
    if (_firstFramePresented || VaultMotion.reduced(context)) {
      _previewCover.value = 0;
    } else {
      _previewCover.reverse();
    }
    _firstFramePresented = true;
  }

  void _created(int id) async {
    if (!mounted || _presentationClosed) return;
    final client = _QrCameraClient(id);
    final epoch = ++_viewEpoch;
    _client = client;
    final priorOwner = _torchOwner;
    if (priorOwner != null) _torch?._detach(priorOwner);
    final torch = context
        .getInheritedWidgetOfExactType<_QrCameraTorchScope>()
        ?.controller;
    final torchOwner = Object();
    _torch = torch;
    _torchOwner = torchOwner;
    _nativeTorch = null;
    torch?._attach(torchOwner, (enabled) async {
      if (!mounted ||
          _presentationClosed ||
          !_foreground ||
          epoch != _viewEpoch ||
          !identical(_client, client)) {
        return;
      }
      await client.setTorch(enabled);
    });
    _firstFrameSeen = false;
    _firstFramePresented = false;
    _previewCover.value = 1;
    client.listen((call) async {
      if (!mounted) return;
      if (call.method == 'firstVideoFrame') {
        final payload = call.arguments;
        if (_presentationClosed ||
            _firstFrameSeen ||
            epoch != _viewEpoch ||
            !identical(_client, client) ||
            payload is! Map ||
            payload.length != 2 ||
            payload['version'] is! int ||
            payload['version'] != 1 ||
            payload['viewId'] is! int ||
            payload['viewId'] != id) {
          return;
        }
        _firstFrameSeen = true;
        _revealFirstFrame();
        return;
      }
      if (call.method == 'torchState') {
        final value = call.arguments;
        if (_presentationClosed ||
            epoch != _viewEpoch ||
            !identical(_client, client) ||
            value is! Map ||
            value.length != 4 ||
            value['version'] is! int ||
            value['version'] != 1 ||
            value['viewId'] is! int ||
            value['viewId'] != id ||
            value['available'] is! bool ||
            value['enabled'] is! bool ||
            value['available'] == false && value['enabled'] == true) {
          return;
        }
        _nativeTorch = (
          available: value['available'] == true,
          enabled: value['enabled'] == true,
        );
        torch?._observe(
          torchOwner,
          _foreground && value['available'] == true,
          _foreground && value['enabled'] == true,
        );
        return;
      }
      if (call.method != 'result') return;
      try {
        widget.onResult(decodeCameraResult(call.arguments));
      } catch (_) {
        widget.onResult({'ok': false, 'error': 'camera_result_invalid'});
      }
    });
    try {
      await client.start();
    } catch (_) {
      if (mounted) {
        widget.onResult({'ok': false, 'error': 'camera_start_failed'});
      }
    }
  }

  @override
  void dispose() {
    _presentationClosed = true;
    _viewEpoch++;
    final owner = _torchOwner;
    if (owner != null) _torch?._detach(owner);
    _torch = null;
    _torchOwner = null;
    WidgetsBinding.instance.removeObserver(this);
    final client = _client;
    if (client != null) {
      // Stop native capture even if platform view destruction is deferred.
      client.stop().catchError((Object _) {});
      client.listen(null);
    }
    _previewCover.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS) {
      return _platformView(context);
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        _platformView(context),
        IgnorePointer(
          child: ExcludeSemantics(
            child: FadeTransition(
              key: const ValueKey('qr-camera-first-frame-cover'),
              opacity: _previewCover,
              child: const ColoredBox(color: AppColors.darkBase),
            ),
          ),
        ),
      ],
    );
  }

  Widget _platformView(BuildContext context) {
    const viewType = 'com.keplr.vizor.vault/qr-camera';
    final parameters = {'handle': widget.handle};
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        // The native inert handoff image uses the same Activity coordinate
        // space as this preview. A virtual-display root cannot establish it.
        return PlatformViewLink(
          viewType: viewType,
          surfaceFactory: (context, controller) => AndroidViewSurface(
            controller: controller as AndroidViewController,
            gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
            hitTestBehavior: PlatformViewHitTestBehavior.opaque,
          ),
          onCreatePlatformView: (parametersForView) {
            return PlatformViewsService.initExpensiveAndroidView(
                id: parametersForView.id,
                viewType: viewType,
                layoutDirection: Directionality.of(context),
                creationParams: parameters,
                creationParamsCodec: const StandardMessageCodec(),
                onFocus: () => parametersForView.onFocusChanged(true),
              )
              ..addOnPlatformViewCreatedListener(
                parametersForView.onPlatformViewCreated,
              )
              ..addOnPlatformViewCreatedListener(_created)
              ..create();
          },
        );
      case TargetPlatform.iOS:
        return UiKitView(
          viewType: viewType,
          creationParams: parameters,
          creationParamsCodec: const StandardMessageCodec(),
          onPlatformViewCreated: _created,
        );
      default:
        return const Center(child: Text(ScreenCopy.cameraRequiresMobile));
    }
  }
}

final class _QrCameraClient {
  _QrCameraClient(int id)
    : _channel = MethodChannel('com.keplr.vizor.vault/qr-camera/$id');

  final MethodChannel _channel;

  void listen(Future<dynamic> Function(MethodCall)? handler) =>
      _channel.setMethodCallHandler(handler);

  Future<void> start() =>
      _channel.invokeMethod<void>('start').timeout(const Duration(seconds: 10));

  Future<void> setTorch(bool enabled) => _channel
      .invokeMethod<void>('setTorch', enabled)
      .timeout(const Duration(seconds: 10));

  Future<void> stop() => _channel.invokeMethod<void>('stop');
}
