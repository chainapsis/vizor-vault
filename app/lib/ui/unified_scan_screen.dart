import 'package:flutter/material.dart';

import 'copy/controller_copy.dart';
import 'copy/screen_copy.dart';
import 'qr_camera.dart';
import 'shared_scan_layout.dart';
import 'unified_scan_controller.dart';

final class UnifiedScanScreen extends StatelessWidget {
  const UnifiedScanScreen({
    super.key,
    required this.controller,
    required this.onExit,
    this.cameraBuilder,
  });

  final UnifiedScanController controller;
  final Future<void> Function() onExit;
  final CameraBuilder? cameraBuilder;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      if (controller.covered) {
        return const Scaffold(body: Center(child: Text(ScreenCopy.scanHidden)));
      }
      final id = controller.operationId;
      final handle = controller.scanHandle;
      final scanning = id != null && handle != null;
      final transferring = const {
        UnifiedScanPhase.candidate,
        UnifiedScanPhase.adopting,
      }.contains(controller.phase);
      final message = controller.message == null
          ? transferring
                ? ScreenCopy.openingRequest
                : controllerMessageText(UnifiedScanController.guidance)
          : controllerMessageText(controller.message!);
      return SharedScanPresentation(
        camera: scanning
            ? QrCameraSurface(
                handle: handle,
                builder: cameraBuilder,
                onResult: (result) =>
                    controller.acceptCameraResult(id, handle, result),
              )
            : const ColoredBox(color: Colors.black),
        verifying: transferring,
        message: message,
        onCancel: onExit,
        cancelEnabled: controller.phase != UnifiedScanPhase.closing,
      );
    },
  );
}
