import 'dart:math' as math;
import 'dart:ui' as ui show ImageFilter;

import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:material_ui/material_ui.dart';

import '../../../core/design/widgets/vault_circular_button.dart';

import '../../../core/design/theme/app_theme.dart';
import 'qr_camera.dart';
import '../../../core/copy/controller_messages.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/widgets/balanced_title.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart' show VaultColors;
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart' as foundation;
import '../../../core/design/widgets/vault_text_action.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import 'scan_completion_motion.dart';
import 'scan_progress_bar.dart';
import 'scan_permission_page.dart';
import '../../../core/design/motion/scan_card_transition.dart';
import '../../../core/design/motion/swap.dart';
import '../../../core/design/widgets/scroll_affordance.dart';
import '../../../core/design/widgets/task_components.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/warn_mark.dart';

part 'shared_scan_viewport.dart';
part 'scan_viewfinder_motion.dart';
part 'scan_viewfinder_decoration.dart';
part 'scan_viewfinder_controls.dart';
part 'scan_permission_card.dart';

/// Supplies a live, noninteractive backdrop. Entry may retain the concealed
/// public layout of My address, never a snapshot of a private surface.
class ScanCardBackdrop extends InheritedWidget {
  const ScanCardBackdrop({
    super.key,
    required this.builder,
    required super.child,
    this.transitionKey,
    this.entryBackdrop,
    this.animateEntry = true,
  });
  final WidgetBuilder builder;
  final Widget? entryBackdrop;
  final bool animateEntry;
  final GlobalKey<ScanCardTransitionState>? transitionKey;
  @override
  bool updateShouldNotify(ScanCardBackdrop oldWidget) =>
      builder != oldWidget.builder ||
      entryBackdrop != oldWidget.entryBackdrop ||
      animateEntry != oldWidget.animateEntry;
}

bool isScanPermissionNotice(ControllerMessageCode? code) => const {
  ControllerMessageCode.cameraPermissionRequired,
  ControllerMessageCode.cameraAccessReturnAndRetry,
  ControllerMessageCode.cameraAccessRetry,
  ControllerMessageCode.applicationSettingsOpenFailed,
}.contains(code);

/// Neutral and selected scans share the same camera card. Ownership, capture
/// completion and result routing remain entirely in their existing controllers.
class SharedScanPresentation extends StatelessWidget {
  const SharedScanPresentation({
    super.key,
    required this.camera,
    required this.message,
    required this.onCancel,
    this.contextLabel,
    this.progress,
    this.fragmentCounts,
    this.verifying = false,
    this.connectionStatus,
    this.mutedCorners = false,
    this.progressStrokeWidth = 4,
    this.onProgressComplete,
    this.completionVisual,
    this.trailing,
    this.cancelEnabled = true,
    this.bottomNavigationBar,
    this._title,
    this.permissionRequired = false,
    this.permissionPending = false,
    this.requestViewfinder = false,
    this.addressViewfinder = false,
    this.viewfinderNotice = false,
    this.cameraDenied = false,
    this.permissionSupport,
    this.permissionFooter,
    this._cancelLabel,
    this.cancelIdentifier = VaultSemanticIds.requestCancel,
  });
  final Widget camera;
  final String message;
  final String? _title;
  String get title => _title ?? ScreenCopy.scanRequest;
  final Future<void> Function() onCancel;
  final String? contextLabel;
  final double? progress;
  final ({int received, int expected})? fragmentCounts;
  final bool verifying, mutedCorners, cancelEnabled, permissionRequired;
  final bool permissionPending;
  final String? connectionStatus;
  final bool requestViewfinder,
      addressViewfinder,
      viewfinderNotice,
      cameraDenied;
  final double progressStrokeWidth;
  final VoidCallback? onProgressComplete;
  final ScanCompletionVisual? completionVisual;
  final Widget? trailing, bottomNavigationBar;
  final Widget? permissionSupport, permissionFooter;
  final String cancelIdentifier;
  final String? _cancelLabel;
  String get cancelLabel => _cancelLabel ?? ScreenCopy.cancelScan;

  @override
  Widget build(BuildContext context) => VaultTaskFrame(
    backgroundColor: VaultColors.dark.canvas,
    // Prefer a compact phone width and room for the viewfinder, status and
    // Cancel. Keep the same camera and torch owner when the pane changes.
    minimum: const Size(VaultTaskMinimum.width, 320),
    child: QrCameraTorchHost(builder: _buildPresentation),
  );

  Widget _buildPresentation(
    BuildContext context,
    QrCameraTorchController torch,
  ) {
    if ((requestViewfinder || addressViewfinder) &&
        (permissionPending || permissionRequired || cameraDenied)) {
      return Semantics(
        identifier: VaultSemanticIds.screenRequestScan,
        container: true,
        child: ScanPermissionPage(
          title: title,
          message: permissionPending ? ScreenCopy.allowCameraAccess : message,
          denied: cameraDenied,
          closeLabel: ScreenCopy.close,
          closeIdentifier: cancelIdentifier,
          onClose: cancelEnabled ? () => onCancel() : null,
          action: permissionPending ? null : bottomNavigationBar,
        ),
      );
    }
    final backdrop = context
        .dependOnInheritedWidgetOfExactType<ScanCardBackdrop>();
    return Semantics(
      identifier: VaultSemanticIds.screenRequestScan,
      container: true,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: ScanCardTransition(
          key: backdrop?.transitionKey,
          animate: backdrop?.transitionKey != null,
          entryBackdrop: backdrop?.entryBackdrop,
          animateEntry: backdrop?.animateEntry ?? true,
          backdrop: backdrop != null
              ? ExcludeSemantics(
                  child: ExcludeFocus(
                    child: IgnorePointer(child: backdrop.builder(context)),
                  ),
                )
              : ColoredBox(color: Theme.of(context).scaffoldBackgroundColor),
          card: (context, cameraReady) => cameraDenied
              ? StepScaffold(
                  close: cancelEnabled,
                  closeIdentifier: VaultSemanticIds.actionClose,
                  onClose: onCancel,
                  showBack: cancelEnabled,
                  handlesSystemBack: false,
                  centered: true,
                  hero: const Padding(
                    padding: EdgeInsets.only(top: 56),
                    child: ResultBadge(tone: ResultTone.warn),
                  ),
                  title: ScreenCopy.allowCameraToScan,
                  titleMaxWidth: 320,
                  subtitle: requestViewfinder
                      ? ScreenCopy.cameraSettingsGuidance
                      : message,
                  content: const [],
                  actions: [
                    VaultSupportActions(
                      details: permissionSupport,
                      actions: [
                        ?bottomNavigationBar,
                        VaultTextAction(
                          label: ScreenCopy.backToHomeAfterScan,
                          identifier: cancelIdentifier,
                          onPressed: cancelEnabled ? onCancel : null,
                        ),
                      ],
                    ),
                  ],
                )
              : (requestViewfinder || addressViewfinder) && !permissionRequired
              ? AnnotatedRegion<SystemUiOverlayStyle>(
                  value: SystemUiOverlayStyle.light,
                  child: LayoutBuilder(
                    builder: (context, bounds) => SharedScanViewport(
                      connectionStatus: connectionStatus,
                      fullScreen: true,
                      torch: torch,
                      torchEnabled: cancelEnabled && !verifying,
                      addressViewfinder: addressViewfinder,
                      viewfinderNotice: viewfinderNotice,
                      maxSide: bounds.maxWidth,
                      maxHeight: bounds.maxHeight,
                      camera: cameraReady
                          ? camera
                          : const ColoredBox(
                              key: ValueKey('scan-entry-camera-placeholder'),
                              color: Colors.black,
                            ),
                      message: message,
                      contextLabel: contextLabel,
                      progress: progress,
                      fragmentCounts: fragmentCounts,
                      verifying: verifying,
                      mutedCorners: mutedCorners,
                      progressStrokeWidth: progressStrokeWidth,
                      onProgressComplete: onProgressComplete,
                      completionVisual: completionVisual,
                      title: addressViewfinder
                          ? (contextLabel != null
                                ? title
                                : ScreenCopy.scanReceiveAddressInVizor)
                          : ScreenCopy.scanARequest,
                      extraActions: bottomNavigationBar,
                      closeControl:
                          trailing ??
                          _ScanCloseControl(
                            label: cancelLabel,
                            identifier: cancelIdentifier,
                            onPressed: cancelEnabled ? onCancel : null,
                            showCancelPill: true,
                          ),
                    ),
                  ),
                )
              : SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 40, 16, 29),
                    child: LayoutBuilder(
                      builder: (context, bounds) => Align(
                        alignment: Alignment.topCenter,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(32),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(32),
                            child: permissionRequired
                                ? _PermissionCard(
                                    title: title,
                                    message: message,
                                    actions: bottomNavigationBar,
                                    maxHeight: bounds.maxHeight,
                                    support: permissionSupport,
                                    footer: permissionFooter,
                                    close:
                                        trailing ??
                                        _ScanCloseControl(
                                          label: cancelLabel,
                                          identifier: cancelIdentifier,
                                          foreground: Theme.of(context)
                                              .colorScheme
                                              .onSurface,
                                          onPressed: cancelEnabled
                                              ? onCancel
                                              : null,
                                          icon: const VaultIcon(
                                            VaultGlyph.close,
                                            size: 20,
                                          ),
                                        ),
                                  )
                                : SharedScanViewport(
                                    connectionStatus: connectionStatus,
                                    maxSide: bounds.maxWidth,
                                    maxHeight: bounds.maxHeight,
                                    camera: cameraReady
                                        ? camera
                                        : ColoredBox(
                                            key: const ValueKey(
                                              'scan-entry-camera-placeholder',
                                            ),
                                            color: VaultColors.dark.canvas,
                                          ),
                                    message: message,
                                    contextLabel: contextLabel,
                                    progress: progress,
                                    verifying: verifying,
                                    mutedCorners: mutedCorners,
                                    progressStrokeWidth: progressStrokeWidth,
                                    onProgressComplete: onProgressComplete,
                                    completionVisual: completionVisual,
                                    title: title,
                                    extraActions: bottomNavigationBar,
                                    closeControl:
                                        trailing ??
                                        _ScanCloseControl(
                                          label: ScreenCopy.cancelScan,
                                          identifier:
                                              VaultSemanticIds.requestCancel,
                                          onPressed: cancelEnabled
                                              ? () {
                                                  onCancel();
                                                }
                                              : null,
                                          showCancelPill: true,
                                        ),
                                  ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}
