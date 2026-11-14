import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';

import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';

typedef CameraResult = void Function(Map<String, dynamic> response);
typedef CameraBuilder = Widget Function(String handle, CameraResult onResult);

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
  MethodChannel? _channel;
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
      return;
    }
    // Native unified capture pauses across a transient inactive interval. Keep
    // its rendering fact, but never reveal while inactive or after background.
    if (state != AppLifecycleState.inactive) _presentationClosed = true;
    _previewCover.value = 1;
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
    final channel = MethodChannel('com.chainapsis.seal/qr-camera/$id');
    final epoch = ++_viewEpoch;
    _channel = channel;
    _firstFrameSeen = false;
    _firstFramePresented = false;
    _previewCover.value = 1;
    channel.setMethodCallHandler((call) async {
      if (!mounted) return;
      if (call.method == 'firstVideoFrame') {
        final payload = call.arguments;
        if (_presentationClosed ||
            _firstFrameSeen ||
            epoch != _viewEpoch ||
            !identical(_channel, channel) ||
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
      if (call.method != 'result') return;
      try {
        widget.onResult(decodeCameraResult(call.arguments));
      } catch (_) {
        widget.onResult({'ok': false, 'error': 'camera_result_invalid'});
      }
    });
    try {
      await channel
          .invokeMethod<void>('start')
          .timeout(const Duration(seconds: 10));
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
    WidgetsBinding.instance.removeObserver(this);
    final channel = _channel;
    if (channel != null) {
      // Stop native capture even if platform view destruction is deferred.
      channel.invokeMethod<void>('stop').catchError((Object _) {});
      channel.setMethodCallHandler(null);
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
    const viewType = 'com.chainapsis.seal/qr-camera';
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
