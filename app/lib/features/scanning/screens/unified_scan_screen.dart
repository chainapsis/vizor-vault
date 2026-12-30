import '../native/unified_scan_client.dart' show UnifiedScanPurpose;

import 'package:material_ui/material_ui.dart';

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
import '../../../core/design/theme/tokens.dart';
import '../../../core/l10n/vault_l10n.dart';

final class UnifiedScanScreen extends StatelessWidget {
  const UnifiedScanScreen({
    super.key,
    required this.controller,
    required this.onExit,
    this.cameraBuilder,
    this.selectedController,
    this.addressCheckScope,
    this.connectionStatus,
    this.cancelIdentifier = VaultSemanticIds.requestCancel,
    this.onOpenApplicationSettings,
  });

  final UnifiedScanController controller;
  final Future<void> Function() onExit;
  final CameraBuilder? cameraBuilder;
  final SharedRequestController? selectedController;
  final String? addressCheckScope;
  final String? connectionStatus;
  final String cancelIdentifier;
  final Future<void> Function()? onOpenApplicationSettings;

  @override
  Widget build(BuildContext context) =>
      PopScope(canPop: false, child: _buildScan(context));

  Widget _buildScan(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([controller, ?selectedController]),
    builder: (context, _) {
      final selected = selectedController;
      if (selected != null) {
        return _selectedPresentation(selected);
      }
      if (controller.covered) {
        return Scaffold(body: Center(child: Text(ScreenCopy.scanHidden)));
      }
      if (addressCheckScope case final scope?) {
        return SharedScanPresentation(
          connectionStatus: connectionStatus,
          addressViewfinder: true,
          contextLabel: scope,
          title: ScreenCopy.checkReceiveAddress,
          verifying: true,
          camera: const _IdleCamera(),
          message: ScreenCopy.checkingAddress,
          cancelIdentifier: VaultSemanticIds.actionCancel,
          onCancel: onExit,
        );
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
        connectionStatus: connectionStatus,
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
        // A request candidate may be only the first of many fragments.
        // This same camera and monotonic bar survive selection. Only the
        // selected request can confirm completion via scanReady.
        verifying: checkingAddress && transferring,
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
      );
    },
  );

  Widget _selectedPresentation(SharedRequestController selected) {
    if (selected.covered) {
      return Scaffold(body: Center(child: Text(l10n.requestHidden)));
    }
    final id = selected.operationId;
    final handle = selected.stableScanHandle;
    // A close still draining past its deadline says so, as the direct request
    // screen does; the owner stays hidden until the real cleanup reply.
    final delayed = selected.cleanupDelayed;
    final receiving = !delayed && id != null && handle != null;
    final verifying = !delayed && selected.phase == RequestPhase.verifying;
    final estimate = delayed || selected.expectedFragments == 0
        ? null
        : (selected.uniqueFragments / selected.expectedFragments);
    final message = delayed
        ? ScreenCopy.closingTakingLonger
        : verifying
        ? '${ScreenCopy.checkingRequest}…'
        : estimate == null
        ? ScreenCopy.pointCameraAtRequest
        : ScreenCopy.receivingRequest((estimate * 100).floor());
    return SharedScanPresentation(
      connectionStatus: connectionStatus,
      requestViewfinder: true,
      viewfinderNotice: delayed,
      camera: receiving
          ? _EntryCamera(
              handle: handle,
              builder: cameraBuilder,
              onResult: (result) =>
                  selected.acceptSelectedCameraResult(id, handle, result),
            )
          : const _IdleCamera(),
      message: message,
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
      cancelEnabled: !delayed && selected.phase != RequestPhase.closing,
    );
  }
}

final _entryCameraPlaceholder = ColoredBox(
  key: const ValueKey('scan-entry-camera-placeholder'),
  color: VaultColors.dark.canvas,
);

class _IdleCamera extends StatelessWidget {
  const _IdleCamera();

  @override
  Widget build(BuildContext context) =>
      VaultPageTransition.entryCompleteOf(context)
      ? ColoredBox(color: VaultColors.dark.surface)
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
