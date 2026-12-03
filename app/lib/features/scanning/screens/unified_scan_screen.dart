import '../native/unified_scan_client.dart' show UnifiedScanPurpose;

import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/app_theme.dart';

import '../../../core/copy/controller_copy.dart';
import '../../../core/copy/controller_messages.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/motion/vault_motion.dart';
import '../widgets/qr_camera.dart';
import '../../signing/state/request_phase.dart';
import '../widgets/shared_scan_layout.dart';
import '../../signing/state/shared_request_controller.dart';
import '../state/unified_scan_controller.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

final class UnifiedScanScreen extends StatelessWidget {
  const UnifiedScanScreen({
    super.key,
    required this.controller,
    required this.onExit,
    this.cameraBuilder,
    this.selectedController,
    this.connectionWarningIgnored = false,
    this.cancelIdentifier = VaultSemanticIds.requestCancel,
    this.onOpenApplicationSettings,
  });

  final UnifiedScanController controller;
  final Future<void> Function() onExit;
  final CameraBuilder? cameraBuilder;
  final SharedRequestController? selectedController;
  final String cancelIdentifier;
  final bool connectionWarningIgnored;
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
      final checkingAddress = controller.purpose == UnifiedScanPurpose.address;
      final message = controller.message == null
          ? checkingAddress
                ? (transferring
                      ? ScreenCopy.checkingAddress
                      : ScreenCopy.checkReceivingAddress)
                : transferring
                ? ScreenCopy.openingRequest
                : controllerMessageText(UnifiedScanController.guidance)
          : controllerMessageText(controller.message!);
      final permissionDenied =
          controller.message?.code ==
          ControllerMessageCode.cameraPermissionRequired;
      final cameraRetry = isScanPermissionNotice(controller.message?.code);
      return SharedScanPresentation(
        permissionPending: controller.phase == UnifiedScanPhase.permission,
        permissionRequired: cameraRetry,
        cameraDenied: permissionDenied,
        requestViewfinder: !checkingAddress,
        addressViewfinder: checkingAddress,
        viewfinderNotice:
            controller.message != null &&
            controller.message != UnifiedScanController.guidance,
        title: checkingAddress
            ? ScreenCopy.checkReceiveAddress
            : ScreenCopy.scanRequest,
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
        cancelIdentifier: cancelIdentifier,
        onCancel: onExit,
        cancelEnabled: controller.phase != UnifiedScanPhase.closing,
        bottomNavigationBar: cameraRetry
            ? Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (permissionDenied && onOpenApplicationSettings != null)
                    ScanPermissionAction(
                      label: ScreenCopy.openSettings,
                      identifier: VaultSemanticIds.actionOpenSettings,
                      onPressed: () => controller.openApplicationSettings(
                        onOpenApplicationSettings!,
                      ),
                    ),
                  if (!permissionDenied || onOpenApplicationSettings == null)
                    ScanPermissionAction(
                      label: ScreenCopy.tryAgain,
                      identifier: VaultSemanticIds.actionRetry,
                      onPressed: controller.canStart ? controller.start : null,
                    ),
                ],
              )
            : null,
        connectionWarningIgnored: connectionWarningIgnored,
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
        ? 'Checking request…'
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
      requestViewfinder: true,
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
      fragmentCounts: estimate == null
          ? null
          : (
              received: selected.uniqueFragments,
              expected: selected.expectedFragments,
            ),
      verifying: verifying,
      cancelIdentifier: cancelIdentifier,
      onCancel: onExit,
      cancelEnabled: selected.phase != RequestPhase.closing,
      connectionWarningIgnored: connectionWarningIgnored,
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
