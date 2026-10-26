import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';

import 'copy/screen_copy.dart';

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
        QrCamera(key: ValueKey(handle), handle: handle, onResult: onResult),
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

class _QrCameraState extends State<QrCamera> {
  MethodChannel? _channel;

  void _created(int id) async {
    final channel = MethodChannel('com.chainapsis.seal/qr-camera/$id');
    _channel = channel;
    channel.setMethodCallHandler((call) async {
      if (!mounted || call.method != 'result') return;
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
    final channel = _channel;
    if (channel != null) {
      // Stop native capture even if platform view destruction is deferred.
      channel.invokeMethod<void>('stop').catchError((Object _) {});
      channel.setMethodCallHandler(null);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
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
