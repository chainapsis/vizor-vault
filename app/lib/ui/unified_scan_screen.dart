import '../data/unified_scan_service.dart' show UnifiedScanPurpose;

import 'package:material_ui/material_ui.dart';

import 'app_theme.dart';
import 'action_dock.dart';

import 'copy/controller_copy.dart';
import 'copy/controller_messages.dart';
import 'copy/screen_copy.dart';
import 'vault_motion.dart';
import 'qr_camera.dart';
import 'request_phase.dart';
import 'shared_scan_layout.dart';
import 'shared_request_controller.dart';
import 'task_components.dart';
import 'unified_scan_controller.dart';
import 'vault_semantic_ids.dart';

final class UnifiedScanScreen extends StatelessWidget {
  const UnifiedScanScreen({
    super.key,
    required this.controller,
    required this.onExit,
    this.cameraBuilder,
    this.selectedController,
    this.trailing,
    this.onOpenApplicationSettings,
  });

  final UnifiedScanController controller;
  final Future<void> Function() onExit;
  final CameraBuilder? cameraBuilder;
  final SharedRequestController? selectedController;
  final Widget? trailing;
  final Future<void> Function()? onOpenApplicationSettings;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([controller, ?selectedController]),
    builder: (context, _) {
      final selected = selectedController;
      if (selected != null) {
        return _selectedPresentation(selected);
      }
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
                : controller.purpose == UnifiedScanPurpose.address
                ? ScreenCopy.checkReceivingAddress
                : controllerMessageText(UnifiedScanController.guidance)
          : controllerMessageText(controller.message!);
      final permissionDenied =
          controller.message?.code ==
          ControllerMessageCode.cameraPermissionRequired;
      final cameraRetry =
          permissionDenied ||
          controller.message?.code ==
              ControllerMessageCode.cameraAccessReturnAndRetry ||
          controller.message?.code ==
              ControllerMessageCode.applicationSettingsOpenFailed;
      return SharedScanPresentation(
        camera: scanning
            ? _EntryCamera(
                handle: handle,
                builder: cameraBuilder,
                onResult: (result) =>
                    controller.acceptCameraResult(id, handle, result),
              )
            : const _IdleCamera(),
        verifying: transferring,
        message: message,
        trailing: trailing,
        onCancel: onExit,
        cancelEnabled: controller.phase != UnifiedScanPhase.closing,
        bottomNavigationBar: cameraRetry
            ? VaultActionDock(
                child: Column(
                  spacing: 8,
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (permissionDenied && onOpenApplicationSettings != null)
                      VaultButton(
                        label: ScreenCopy.openSettings,
                        semanticsIdentifier:
                            VaultSemanticIds.actionOpenSettings,
                        onPressed: () => controller.openApplicationSettings(
                          onOpenApplicationSettings!,
                        ),
                      ),
                    VaultButton(
                      label: ScreenCopy.tryAgain,
                      semanticsIdentifier: VaultSemanticIds.actionRetry,
                      onPressed: controller.canStart ? controller.start : null,
                    ),
                    VaultButton(
                      label: ScreenCopy.close,
                      semanticsIdentifier: VaultSemanticIds.actionClose,
                      kind: VaultButtonKind.secondary,
                      onPressed: onExit,
                    ),
                  ],
                ),
              )
            : null,
      );
    },
  );

  Widget _selectedPresentation(SharedRequestController selected) {
    if (selected.covered) {
      return const Scaffold(body: Center(child: Text('Request hidden')));
    }
    final id = selected.operationId;
    final handle = selected.stableScanHandle;
    final receiving = id != null && handle != null;
    final verifying = selected.phase == RequestPhase.verifying;
    final estimate = selected.expectedFragments == 0
        ? null
        : (selected.uniqueFragments / selected.expectedFragments).clamp(
            0.0,
            0.95,
          );
    final message = verifying
        ? 'Checking this request…'
        : estimate == null
        ? 'Point your camera at the request'
        : 'Receiving request… ${(estimate * 100).floor()}% estimated';
    final roundIndex = selected.visibleRoundIndex;
    final roundCount = selected.visibleRoundCount;
    final contextLabel =
        roundIndex != null &&
            roundCount != null &&
            roundCount > 1 &&
            roundIndex < roundCount
        ? 'Request ${roundIndex + 1} of $roundCount'
        : null;
    return SharedScanPresentation(
      camera: receiving
          ? _EntryCamera(
              handle: handle,
              builder: cameraBuilder,
              onResult: (result) =>
                  selected.acceptSelectedCameraResult(id, handle, result),
            )
          : const _IdleCamera(),
      message: message,
      contextLabel: contextLabel,
      progress: estimate,
      verifying: verifying,
      trailing: trailing,
      onCancel: onExit,
      cancelEnabled: selected.phase != RequestPhase.closing,
    );
  }
}

const _entryCameraPlaceholder = ColoredBox(
  key: ValueKey('scan-entry-camera-placeholder'),
  color: AppColors.darkGround,
);

class _IdleCamera extends StatelessWidget {
  const _IdleCamera();

  @override
  Widget build(BuildContext context) =>
      VaultPageTransition.entryCompleteOf(context)
      ? const ColoredBox(color: AppColors.darkBase)
      : _entryCameraPlaceholder;
}

/// Delay only initial view creation, never a mounted camera's consumer handoff.
class _EntryCamera extends StatefulWidget {
  const _EntryCamera({
    required this.handle,
    required this.onResult,
    this.builder,
  });

  final String handle;
  final CameraResult onResult;
  final CameraBuilder? builder;

  @override
  State<_EntryCamera> createState() => _EntryCameraState();
}

class _EntryCameraState extends State<_EntryCamera> {
  bool _entered = false;

  @override
  Widget build(BuildContext context) {
    _entered = _entered || VaultPageTransition.entryCompleteOf(context);
    return _entered
        ? QrCameraSurface(
            handle: widget.handle,
            onResult: widget.onResult,
            builder: widget.builder,
          )
        : _entryCameraPlaceholder;
  }
}
