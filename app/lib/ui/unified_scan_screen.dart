import 'package:flutter/material.dart';

import 'action_dock.dart';
import 'haze_components.dart';
import 'qr_camera.dart';
import 'task_components.dart';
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
        return const Scaffold(body: Center(child: Text('Scan hidden')));
      }
      final id = controller.operationId;
      final handle = controller.scanHandle;
      final scanning = id != null && handle != null;
      final transferring = const {
        UnifiedScanPhase.candidate,
        UnifiedScanPhase.adopting,
      }.contains(controller.phase);
      final message =
          controller.message ??
          (transferring
              ? 'Opening this request…'
              : UnifiedScanController.guidance);
      return Scaffold(
        appBar: hazeAppBar(context, title: const Text('Scan request')),
        body: SafeArea(
          child: HazePage(
            child: LayoutBuilder(
              builder:
                  (context, bounds) => Center(
                    child: SingleChildScrollView(
                      child: HazeScanViewport(
                        maxSide: bounds.maxWidth,
                        camera:
                            scanning
                                ? QrCameraSurface(
                                  handle: handle,
                                  builder: cameraBuilder,
                                  onResult:
                                      (result) => controller.acceptCameraResult(
                                        id,
                                        handle,
                                        result,
                                      ),
                                )
                                : const ColoredBox(color: Colors.black),
                        verifying: transferring,
                        message: message,
                      ),
                    ),
                  ),
            ),
          ),
        ),
        bottomNavigationBar: HazeActionDock(
          key: const ValueKey('unified-scan-action-dock'),
          child: HazeButton(
            label: 'Cancel',
            kind: HazeButtonKind.secondary,
            onPressed:
                controller.phase == UnifiedScanPhase.closing ? null : onExit,
          ),
        ),
      );
    },
  );
}
