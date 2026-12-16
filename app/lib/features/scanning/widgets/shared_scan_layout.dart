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

/// Supplies a live, noninteractive Home behind the scan card, never a snapshot
/// or an outgoing copy of a private route/platform camera.
class ScanCardBackdrop extends InheritedWidget {
  const ScanCardBackdrop({
    super.key,
    required this.builder,
    required super.child,
    this.transitionKey,
  });
  final WidgetBuilder builder;
  final GlobalKey<ScanCardTransitionState>? transitionKey;
  @override
  bool updateShouldNotify(ScanCardBackdrop oldWidget) =>
      builder != oldWidget.builder;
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
    this.connectionOnline = false,
    this.mutedCorners = false,
    this.progressStrokeWidth = 4,
    this.onProgressComplete,
    this.completionVisual,
    this.trailing,
    this.cancelEnabled = true,
    this.bottomNavigationBar,
    this.title = ScreenCopy.scanRequest,
    this.permissionRequired = false,
    this.permissionPending = false,
    this.requestViewfinder = false,
    this.addressViewfinder = false,
    this.viewfinderNotice = false,
    this.cameraDenied = false,
    this.permissionSupport,
    this.permissionFooter,
    this.cancelLabel = ScreenCopy.cancelScan,
    this.cancelIdentifier = VaultSemanticIds.requestCancel,
  });
  final Widget camera;
  final String message, title;
  final Future<void> Function() onCancel;
  final String? contextLabel;
  final double? progress;
  final ({int received, int expected})? fragmentCounts;
  final bool verifying, mutedCorners, cancelEnabled, permissionRequired;
  final bool permissionPending;
  final bool connectionOnline;
  final bool requestViewfinder,
      addressViewfinder,
      viewfinderNotice,
      cameraDenied;
  final double progressStrokeWidth;
  final VoidCallback? onProgressComplete;
  final ScanCompletionVisual? completionVisual;
  final Widget? trailing, bottomNavigationBar;
  final Widget? permissionSupport, permissionFooter;
  final String cancelLabel, cancelIdentifier;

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
                      connectionOnline: connectionOnline,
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
                                    connectionOnline: connectionOnline,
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

class SharedScanViewport extends StatelessWidget {
  const SharedScanViewport({
    super.key,
    required this.camera,
    required this.message,
    this.contextLabel,
    this.progress,
    this.fragmentCounts,
    this.verifying = false,
    this.mutedCorners = false,
    this.progressStrokeWidth = 4,
    this.onProgressComplete,
    this.completionVisual,
    this.maxSide = double.infinity,
    this.maxHeight = double.infinity,
    this.compactHeight = false,
    this.title = ScreenCopy.scanRequest,
    this.closeControl,
    this.torch,
    this.torchEnabled = false,
    this.extraActions,
    this.fullScreen = false,
    this.addressViewfinder = false,
    this.viewfinderNotice = false,
    this.connectionOnline = false,
  });
  final Widget camera;
  final String message, title;
  final String? contextLabel;
  final double? progress;
  final ({int received, int expected})? fragmentCounts;
  final bool verifying, mutedCorners, compactHeight;
  final double progressStrokeWidth;
  final VoidCallback? onProgressComplete;
  final ScanCompletionVisual? completionVisual;
  final double maxSide, maxHeight;
  final Widget? closeControl, extraActions;

  /// The fullscreen viewfinder's only flashlight entry point.
  final QrCameraTorchController? torch;
  final bool torchEnabled;
  final bool fullScreen, addressViewfinder, viewfinderNotice;
  final bool connectionOnline;
  double? get effectiveProgress =>
      verifying || completionVisual?.received == true ? 1 : progress;

  int? get displayPercent => effectiveProgress == null
      ? null
      : (effectiveProgress! * 100).floor().clamp(0, 100);
  int? get announcementPercent =>
      displayPercent == null ? null : (displayPercent! ~/ 25) * 25;
  String get statusLabel =>
      completionVisual?.verifyingOverlay == true ||
          (completionVisual == null && verifying)
      ? (addressViewfinder
            ? ScreenCopy.checkingAddress
            : ScreenCopy.checkingRequest)
      : ScreenCopy.receivingRequestLabel;
  String get semanticsMessage =>
      completionVisual != null && announcementPercent != null
      ? '$statusLabel · $announcementPercent%'
      : verifying
      ? message
      : announcementPercent == null
      ? message
      : ScreenCopy.receivingRequest(announcementPercent!);

  double _height(
    BuildContext context,
    String text,
    TextStyle style,
    double width,
  ) {
    final p = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: width);
    final h = p.height;
    p.dispose();
    return h;
  }

  Size _size(BuildContext context, String text, TextStyle style) {
    final p = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final size = p.size;
    p.dispose();
    return size;
  }

  @override
  Widget build(BuildContext context) {
    final width = maxSide.isFinite ? maxSide : MediaQuery.sizeOf(context).width;
    final availableHeight = maxHeight.isFinite
        ? maxHeight
        : MediaQuery.sizeOf(context).height;
    final height = fullScreen
        ? availableHeight
        : math.min(694.0, availableHeight);
    final insets = fullScreen
        ? MediaQuery.viewPaddingOf(context)
        : EdgeInsets.zero;
    final warningStyle = context.type.callout.copyWith(
      color: Colors.white,
      fontWeight: FontWeight.w500,
    );
    final warningHeight = connectionOnline
        ? 24 +
              _height(
                context,
                ScreenCopy.connectedToNetwork,
                warningStyle,
                math.max(1, width - 106),
              )
        : 0.0;
    final titleTop = math.max(height >= 650 ? 84.0 : 24.0, 24 + warningHeight);
    final scaler = MediaQuery.textScalerOf(context);
    final headingInset = fullScreen ? 24.0 : 32.0;
    final headingWidth = width - 2 * headingInset;
    var heading = balancedTitleLayout(
      title: title,
      style: context.type.title2.copyWith(color: Colors.white),
      scaler: scaler,
      direction: Directionality.of(context),
      maxWidth: headingWidth,
    ).style;
    // A short camera card reserves space for both the camera and a readable
    // status viewport. Only its display heading fits down to the body floor.
    if (height < 650) {
      while (_height(context, title, heading, headingWidth) > 72 &&
          heading.fontSize! > 16) {
        heading = heading.copyWith(
          fontSize: math.max(16, heading.fontSize! - .25),
        );
      }
    }
    final titleHeight = _height(context, title, heading, headingWidth);
    const status = TextStyle(
      fontFamily: 'Geist',
      fontSize: 16,
      fontWeight: FontWeight.w600,
      height: 22 / 16,
      letterSpacing: 0,
      color: Colors.white,
    );
    final statusBudget = math.min(
      height * .29,
      math.max(88.0, scaler.scale(22) * 3),
    );
    final safetyStyle = context.type.callout.copyWith(color: Colors.white70);
    final viewfinderStatusStyle = safetyStyle.copyWith(
      fontWeight: FontWeight.w500,
    );
    // Only the address scan keeps a caption above Cancel; the request scan
    // gives that space to its status area.
    final safety = fullScreen && addressViewfinder && contextLabel == null
        ? ScreenCopy.addressQrOnly
        : null;
    final safetyHeight = safety == null
        ? 0.0
        : _height(context, safety, safetyStyle, width - 48);
    final controlHeight = fullScreen
        ? math.max(54.0, scaler.scale(22) + 24)
        : 52.0;
    final controlsTop = fullScreen
        ? height - insets.bottom - 18 - controlHeight
        : height - 72;
    final statusBottom =
        controlsTop - 16 - (safety == null ? 0 : safetyHeight + 16);
    final fullScreenMinTop = insets.top + 12 + warningHeight;
    // Reserve the request round label up front. Once an address is selected,
    // its wallet and network can wrap above the checking status.
    final labelBudget = !addressViewfinder
        ? scaler.scale(22) + 8
        : contextLabel == null
        ? 0.0
        : _height(context, contextLabel!, status, width - 48) + 8;
    final viewfinderStatusBudget = scaler.scale(22) + 22 + labelBudget;
    final fullScreenSide = math.min(
      math.min(width * .65, 300.0),
      math.max(
        80.0,
        statusBottom - fullScreenMinTop - viewfinderStatusBudget - 28,
      ),
    );
    final side = math.min(
      math.min(256.0, width - 64),
      math.max(
        100.0,
        height - titleTop - titleHeight - 16 - 16 - statusBudget - 88,
      ),
    );
    final minimumWindowTop = titleTop + titleHeight + 16;
    final latestWindowTop = height - 72 - 16 - statusBudget - 16 - side;
    final windowTop = math.max(
      minimumWindowTop,
      math.min((height - side) / 2 - 10, latestWindowTop),
    );
    final viewfinderSize = fullScreen ? fullScreenSide : side;
    final viewfinderTop = fullScreen
        ? math.max(
            fullScreenMinTop,
            math.min(
              (height - fullScreenSide) / 2,
              statusBottom - viewfinderStatusBudget - 28 - fullScreenSide,
            ),
          )
        : windowTop;
    final window = Rect.fromLTWH(
      (width - viewfinderSize) / 2,
      viewfinderTop,
      viewfinderSize,
      viewfinderSize,
    );
    final statusTop = window.bottom + (fullScreen ? 28 : 16);
    final torchHint = fullScreen ? torch : null;
    final hintStyle = context.type.callout.copyWith(
      color: Colors.white70,
      fontWeight: FontWeight.w500,
      shadows: _ScanTorchHint.shadows,
    );
    // The label stays on one line inside the frame and clear of the centered
    // title; otherwise, and while a request is being read, only the glyph shows.
    final hintLabel = torchHint == null
        ? Size.zero
        : [
            _size(context, ScreenCopy.scanFlashlightHint, hintStyle),
            _size(context, ScreenCopy.scanFlashlightHintOn, hintStyle),
          ].reduce(
            (a, b) =>
                Size(math.max(a.width, b.width), math.max(a.height, b.height)),
          );
    final hintRowHeight = math.max(
      VaultSizing.iconTarget,
      math.max(_ScanTorchHint.glyphSize, hintLabel.height),
    );
    final hintLabelFits =
        _ScanTorchHint.glyphSize + VaultSpacing.xs + hintLabel.width <=
            window.width - 2 * VaultSpacing.lg &&
        window.bottom - _ScanTorchHint.bottomInset - hintRowHeight >=
            window.center.dy + titleHeight / 2;
    final hintCompact =
        !hintLabelFits || effectiveProgress != null || contextLabel != null;
    final label = effectiveProgress == null ? message : statusLabel;
    final showCameraGuidance =
        !verifying &&
        completionVisual?.verifyingOverlay != true &&
        completionVisual?.received != true;
    final statusSemantics = contextLabel == null
        ? semanticsMessage
        : ScreenCopy.scanSemantics(contextLabel!, semanticsMessage);
    return _RequestViewfinderMotion(
      enabled: fullScreen,
      reading:
          progress != null ||
          verifying ||
          completionVisual?.received == true ||
          completionVisual?.verifyingOverlay == true,
      builder: (motion) => SizedBox(
        key: const ValueKey('scan-modal-card'),
        width: width,
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(
              key: const ValueKey('shared-scan-black-backing'),
              color: fullScreen ? Colors.black : VaultColors.dark.surface,
            ),
            ExcludeSemantics(child: ExcludeFocus(child: camera)),
            if (!fullScreen)
              IgnorePointer(
                child: CustomPaint(painter: _ScanCardShade(window)),
              ),
            if (completionVisual case final visual?)
              ColoredBox(
                key: const ValueKey('scan-completion-dim'),
                color: (fullScreen ? Colors.black : VaultColors.light.ink)
                    .withValues(alpha: .6 * visual.backdropProgress),
              ),
            if (completionVisual == null && verifying)
              const IgnorePointer(
                child: ColoredBox(color: VaultColors.cameraVerifyingScrim),
              ),
            if (connectionOnline)
              Positioned(
                top: insets.top + 12,
                left: 24,
                right: 24,
                child: _ViewfinderConnectionNote(style: warningStyle),
              ),
            Positioned(
              top: fullScreen ? window.center.dy - titleHeight / 2 : titleTop,
              left: headingInset,
              right: headingInset,
              child: motion.prompt(
                Semantics(
                  identifier: VaultSemanticIds.scanViewfinderHeading,
                  label: title,
                  excludeSemantics: true,
                  header: true,
                  child: Text(
                    title,
                    textAlign: TextAlign.center,
                    style: heading,
                  ),
                ),
              ),
            ),
            Positioned.fromRect(
              rect: window,
              child: IgnorePointer(
                child: SizedBox.expand(
                  key: const ValueKey('scan-viewport-square'),
                  child: motion.brackets(
                    Opacity(
                      key: const ValueKey('scan-completion-corners'),
                      opacity: fullScreen || completionVisual == null
                          ? 1
                          : 1 - completionVisual!.backdropProgress,
                      child: _ScanCorners(
                        window: Offset.zero & window.size,
                        torch: torchHint,
                        color:
                            !fullScreen &&
                                completionVisual == null &&
                                (mutedCorners || verifying)
                            ? VaultColors.light.inkTertiary
                            : Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (torchHint != null)
              Positioned.fromRect(
                rect: window,
                child: _ScanTorchHint(
                  controller: torchHint,
                  enabled: torchEnabled,
                  compact: hintCompact,
                  style: hintStyle,
                  reveal: motion.prompt,
                ),
              ),
            Positioned(
              top: statusTop,
              left: 24,
              right: 24,
              height: math.max(1.0, statusBottom - statusTop),
              child: Semantics(
                container: true,
                liveRegion: true,
                label: statusSemantics,
                value: showCameraGuidance && !addressViewfinder
                    ? ScreenCopy.scanKeepCameraGuidance
                    : null,
                child: ExcludeSemantics(
                  child: ClipRect(
                    child: SingleChildScrollView(
                      key: const ValueKey('scan-status-scroll'),
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Column(
                        children: [
                          if (contextLabel != null) ...[
                            Text(
                              contextLabel!,
                              key: const ValueKey('shared-scan-context-slot'),
                              style: status,
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 8),
                          ],
                          if (fullScreen && effectiveProgress != null) ...[
                            ScanProgressBar(
                              key: const ValueKey('scan-progress-follower'),
                              progress: effectiveProgress!,
                              width: window.width,
                              strokeWidth: progressStrokeWidth,
                              onProgressComplete: onProgressComplete,
                            ),
                            const SizedBox(height: 14),
                            if (statusLabel == ScreenCopy.checkingRequest ||
                                statusLabel == ScreenCopy.checkingAddress)
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(
                                      addressViewfinder
                                          ? ScreenCopy.checkingAddress
                                          : '${ScreenCopy.checkingRequest}…',
                                      style: viewfinderStatusStyle,
                                      textAlign: TextAlign.center,
                                    ),
                                  ),
                                ],
                              )
                            else if (fragmentCounts case final count?
                                when count.received < count.expected)
                              Text(
                                '${count.received} of ${count.expected} parts',
                                style: viewfinderStatusStyle,
                                textAlign: TextAlign.center,
                              )
                            else
                              Text(
                                label,
                                style: viewfinderStatusStyle,
                                textAlign: TextAlign.center,
                              ),
                          ] else if (fullScreen && viewfinderNotice)
                            Text(
                              message,
                              style: viewfinderStatusStyle,
                              textAlign: TextAlign.center,
                            )
                          else if (!fullScreen && completionVisual == null)
                            Text(
                              label,
                              key: const ValueKey('shared-scan-message-slot'),
                              style: status,
                              textAlign: TextAlign.center,
                            )
                          else if (!fullScreen)
                            AnimatedSwitcher(
                              key: const ValueKey('shared-scan-message-slot'),
                              duration: VaultMotion.reduced(context)
                                  ? Duration.zero
                                  : const Duration(milliseconds: 140),
                              child: Text(
                                label,
                                key: ValueKey(label),
                                style: status,
                                textAlign: TextAlign.center,
                              ),
                            ),
                          if (!fullScreen && effectiveProgress != null)
                            Text(
                              '$displayPercent%',
                              key: const ValueKey(
                                'shared-scan-progress-percent',
                              ),
                              style: status,
                            ),
                          if (!fullScreen && effectiveProgress != null) ...[
                            const SizedBox(height: 16),
                            ScanProgressBar(
                              key: const ValueKey('scan-progress-follower'),
                              progress: effectiveProgress!,
                              strokeWidth: progressStrokeWidth,
                              onProgressComplete: onProgressComplete,
                            ),
                          ],
                          if (showCameraGuidance && !fullScreen) ...[
                            const SizedBox(height: 12),
                            const Text(
                              ScreenCopy.scanKeepCameraGuidance,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontFamily: 'Geist',
                                fontSize: 16,
                                height: 22 / 16,
                                fontWeight: FontWeight.w500,
                                color: Colors.white,
                              ),
                            ),
                          ],
                          ?extraActions,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (safety != null)
              Positioned(
                top: controlsTop - safetyHeight - 16,
                left: 24,
                right: 24,
                child: motion.footer(
                  Text(safety, textAlign: TextAlign.center, style: safetyStyle),
                ),
              ),
            if (closeControl != null)
              Positioned(
                top: controlsTop,
                left: window.left,
                right: width - window.right,
                child: motion.footer(
                  Center(
                    child: IconTheme(
                      data: const IconThemeData(color: Colors.white),
                      child: Theme(
                        data: Theme.of(context).copyWith(
                          iconButtonTheme: IconButtonThemeData(
                            style: IconButton.styleFrom(
                              foregroundColor: Colors.white,
                            ),
                          ),
                        ),
                        child: SizedBox(
                          width: window.width,
                          child: closeControl!,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Public viewfinder decoration only. Real scan progress drives reading;
/// this clock never admits capture, advances verification or closes an owner.
class _RequestViewfinderMotion extends StatefulWidget {
  const _RequestViewfinderMotion({
    required this.enabled,
    required this.reading,
    required this.builder,
  });

  final bool enabled, reading;
  final Widget Function(_RequestViewfinderMotionState motion) builder;

  @override
  State<_RequestViewfinderMotion> createState() =>
      _RequestViewfinderMotionState();
}

class _RequestViewfinderMotionState extends State<_RequestViewfinderMotion>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static const _entranceDuration = Duration(milliseconds: 800);
  static const _brackets = Interval(.1, .72, curve: VaultMotion.easeOut);
  late final _entry = AnimationController(
    vsync: this,
    duration: _entranceDuration,
    animationBehavior: AnimationBehavior.preserve,
    value: widget.enabled ? 0 : 1,
  )..addStatusListener(_entryStatus);
  late final _breathe = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
    animationBehavior: AnimationBehavior.preserve,
  );
  late final _lock = AnimationController(
    vsync: this,
    duration: VaultMotion.base,
    animationBehavior: AnimationBehavior.preserve,
  );
  bool _active = true, _ticking = true, _still = false, _breathing = false;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _active = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = VaultMotion.reduced(context);
    _ticking = TickerMode.valuesOf(context).enabled;
    _sync();
  }

  @override
  void didUpdateWidget(covariant _RequestViewfinderMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.enabled != oldWidget.enabled ||
        widget.reading != oldWidget.reading) {
      _sync();
    }
  }

  void _stop() {
    _entry.stop();
    _breathe.stop();
    _lock.stop();
    _breathing = false;
  }

  void _sync() {
    if (!widget.enabled) {
      _stop();
      _entry.value = 1;
      return;
    }
    if (!_active || !_ticking) {
      _stop();
      return;
    }
    if (!_entry.isCompleted && !_entry.isAnimating) _entry.forward();
    if (_still) {
      _breathe.stop();
      _breathe.value = 0;
      _lock.stop();
      _lock.value = widget.reading ? 1 : 0;
      _breathing = false;
    } else if (widget.reading) {
      if (_breathing) {
        _breathe.stop();
        _breathing = false;
      }
      if (_breathe.value > 0 && !_breathe.isAnimating) {
        _breathe.animateBack(
          0,
          duration: VaultMotion.base,
          curve: VaultMotion.easeOut,
        );
      }
      if (!_lock.isCompleted && !_lock.isAnimating) _lock.forward();
    } else {
      _lock.stop();
      _lock.value = 0;
      if (_entry.isCompleted && !_breathing) {
        _breathing = true;
        _breathe.repeat(reverse: true);
      }
    }
  }

  void _entryStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    _sync();
  }

  @override
  void didChangeAccessibilityFeatures() {
    if (!mounted) return;
    setState(() {
      _still = VaultMotion.reduced(context);
      _sync();
    });
  }

  Widget brackets(Widget child) => !widget.enabled
      ? child
      : RepaintBoundary(
          child: AnimatedBuilder(
            animation: Listenable.merge([_entry, _breathe, _lock]),
            child: child,
            builder: (context, child) {
              final entry = _brackets.transform(_entry.value);
              final settle = _still ? 1.0 : 1 + .15 * (1 - entry);
              final pulse = _still
                  ? 1.0
                  : 1 + .02 * Curves.easeInOut.transform(_breathe.value);
              final closeIn = _still
                  ? 1.0
                  : 1 - .05 * VaultMotion.easeOut.transform(_lock.value);
              return Opacity(
                key: const ValueKey('scan-viewfinder-bracket-opacity'),
                opacity: entry,
                child: Transform.scale(
                  key: const ValueKey('scan-viewfinder-bracket-scale'),
                  scale: settle * pulse * closeIn,
                  child: child,
                ),
              );
            },
          ),
        );

  Widget prompt(Widget child) => _fade(child, delay: 260, length: 380, rise: 6);

  Widget footer(Widget child) =>
      _fade(child, delay: 320, length: 400, rise: 12);

  Widget _fade(
    Widget child, {
    required int delay,
    required int length,
    required double rise,
  }) => !widget.enabled
      ? child
      : AnimatedBuilder(
          animation: _entry,
          child: child,
          builder: (context, child) {
            final progress = Interval(
              delay / 800,
              (delay + length) / 800,
              curve: VaultMotion.easeOut,
            ).transform(_entry.value);
            return Opacity(
              opacity: progress,
              alwaysIncludeSemantics: true,
              child: Transform.translate(
                offset: Offset(0, _still ? 0 : rise * (1 - progress)),
                child: child,
              ),
            );
          },
        );

  @override
  Widget build(BuildContext context) => widget.builder(this);

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _entry.dispose();
    _breathe.dispose();
    _lock.dispose();
    super.dispose();
  }
}

class _ViewfinderConnectionNote extends StatelessWidget {
  const _ViewfinderConnectionNote({required this.style});
  final TextStyle style;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Container(
      key: const ValueKey('scan-connection-warning'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: ShapeDecoration(
        color: Colors.white.withValues(alpha: .14),
        shape: const RoundedSuperellipseBorder(
          borderRadius: BorderRadius.all(Radius.circular(18)),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const ExcludeSemantics(
            child: SizedBox.square(
              dimension: 20,
              child: Center(
                child: WarnMark(size: 17, colors: VaultColors.dark),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(child: Text(ScreenCopy.connectedToNetwork, style: style)),
        ],
      ),
    ),
  );
}

class _ScanCardShade extends CustomPainter {
  const _ScanCardShade(this.window);
  final Rect window;
  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRRect(
        RRect.fromRectAndRadius(window, Radius.circular(window.width * .18)),
      ),
    Paint()..color = Colors.black.withValues(alpha: .7),
  );
  @override
  bool shouldRepaint(_ScanCardShade oldDelegate) =>
      window != oldDelegate.window;
}

/// Viewfinder brackets. A lit flashlight adds a soft glow around them.
class _ScanCorners extends StatelessWidget {
  const _ScanCorners({
    required this.window,
    required this.color,
    required this.torch,
  });
  final Rect window;
  final Color color;
  final QrCameraTorchController? torch;

  @override
  Widget build(BuildContext context) {
    final torch = this.torch;
    if (torch == null) {
      return CustomPaint(painter: _ScanCardCorners(window, color: color));
    }
    return ListenableBuilder(
      listenable: torch,
      builder: (context, _) => TweenAnimationBuilder<double>(
        tween: Tween(end: torch.available && torch.enabled ? 1 : 0),
        duration: VaultMotion.reduced(context)
            ? Duration.zero
            : VaultMotion.quick,
        curve: VaultMotion.easeOut,
        builder: (context, glow, _) => CustomPaint(
          key: const ValueKey('scan-torch-bracket-glow'),
          painter: _ScanCardCorners(window, color: color, glow: glow),
        ),
      ),
    );
  }
}

class _ScanCardCorners extends CustomPainter {
  const _ScanCardCorners(this.window, {required this.color, this.glow = 0});
  final Rect window;
  final Color color;

  /// Flashlight glow strength from 0 (off) to 1 (lit).
  final double glow;
  static const _stroke = 4.0;
  @override
  void paint(Canvas canvas, Size size) {
    if (glow > 0) {
      _corners(
        canvas,
        Paint()
          ..color = Colors.white.withValues(alpha: .3 * glow)
          ..strokeWidth = 6
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      );
    }
    _corners(
      canvas,
      Paint()
        ..color = color
        ..strokeWidth = _stroke
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round,
    );
  }

  void _corners(Canvas canvas, Paint p) {
    canvas.save();
    canvas.translate(window.center.dx, window.center.dy);
    for (var i = 0; i < 4; i++) {
      final half = window.width / 2 - _stroke / 2;
      final radius = window.width * .18;
      final arm = window.width * .31;
      canvas.drawPath(
        Path()
          ..moveTo(-half + arm, -half)
          ..lineTo(-half + radius, -half)
          ..arcToPoint(
            Offset(-half, -half + radius),
            radius: Radius.circular(radius),
            clockwise: false,
          )
          ..lineTo(-half, -half + arm),
        p,
      );
      canvas.rotate(math.pi / 2);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ScanCardCorners oldDelegate) =>
      window != oldDelegate.window ||
      color != oldDelegate.color ||
      glow != oldDelegate.glow;
}

/// Flashlight hint inside the fullscreen viewfinder, shown only once native
/// state confirms a torch. The hint row is the one accessible Flashlight
/// toggle; the rest of the frame is a larger, semantics-free tap target.
class _ScanTorchHint extends StatelessWidget {
  const _ScanTorchHint({
    required this.controller,
    required this.enabled,
    required this.compact,
    required this.style,
    required this.reveal,
  });
  final QrCameraTorchController controller;
  final bool enabled, compact;
  final TextStyle style;
  final Widget Function(Widget) reveal;

  static const glyphSize = 24.0;

  /// The bracket stroke plus a small gap above the frame's bottom edge.
  static const bottomInset = 4 + VaultSpacing.xs;

  /// Keeps the bare hint legible over bright camera content.
  static const shadows = [
    Shadow(color: Color(0x8C000000), offset: Offset(0, 1), blurRadius: 6),
  ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      if (!controller.available) return const SizedBox.shrink();
      final action = enabled && !controller.busy ? controller.toggle : null;
      final on = controller.enabled;
      final glyph = on
          ? const DecoratedBox(
              decoration: ShapeDecoration(
                color: Colors.white,
                shape: CircleBorder(),
                shadows: [
                  BoxShadow(
                    color: Color(0x59000000),
                    offset: Offset(0, 1),
                    blurRadius: 6,
                  ),
                ],
              ),
              child: SizedBox.square(
                dimension: glyphSize,
                child: Center(
                  child: VaultIcon(
                    VaultGlyph.flashlight,
                    size: 20,
                    color: Colors.black,
                  ),
                ),
              ),
            )
          : Stack(
              alignment: Alignment.center,
              children: [
                Transform.translate(
                  offset: shadows.single.offset,
                  child: ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(sigmaX: 2.5, sigmaY: 2.5),
                    child: VaultIcon(
                      VaultGlyph.flashlight,
                      size: glyphSize,
                      color: shadows.single.color,
                    ),
                  ),
                ),
                VaultIcon(
                  VaultGlyph.flashlight,
                  size: glyphSize,
                  color: Colors.white.withValues(alpha: .85),
                ),
              ],
            );
      return Stack(
        fit: StackFit.expand,
        children: [
          ExcludeSemantics(
            child: GestureDetector(
              key: const ValueKey('scan-torch-frame-tap'),
              behavior: HitTestBehavior.opaque,
              onTap: action,
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.only(bottom: bottomInset),
              child: reveal(
                Semantics(
                  key: const ValueKey(VaultSemanticIds.scanFlashlight),
                  identifier: VaultSemanticIds.scanFlashlight,
                  label: ScreenCopy.flashlight,
                  button: true,
                  toggled: on,
                  enabled: action != null,
                  onTap: action,
                  excludeSemantics: true,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: action,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: VaultSizing.iconTarget,
                        minHeight: VaultSizing.iconTarget,
                      ),
                      child: Opacity(
                        opacity: enabled ? 1 : .38,
                        child: Swap(
                          duration: VaultMotion.reduced(context)
                              ? Duration.zero
                              : VaultMotion.quick,
                          child: Row(
                            key: ValueKey(('scan-torch-hint', on, compact)),
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              glyph,
                              if (!compact) ...[
                                const SizedBox(width: VaultSpacing.xs),
                                Text(
                                  on
                                      ? ScreenCopy.scanFlashlightHintOn
                                      : ScreenCopy.scanFlashlightHint,
                                  key: const ValueKey('scan-torch-hint-label'),
                                  maxLines: 1,
                                  softWrap: false,
                                  style: style,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}

class _ScanCloseControl extends StatelessWidget {
  const _ScanCloseControl({
    required this.label,
    required this.identifier,
    required this.onPressed,
    this.icon = const VaultIcon(VaultGlyph.close, size: 20),
    this.showCancelPill = false,
    this.foreground = Colors.white,
  });
  final String label, identifier;
  final VoidCallback? onPressed;
  final Widget icon;
  final Color foreground;
  final bool showCancelPill;
  @override
  Widget build(BuildContext context) => Semantics(
    key: ValueKey(identifier),
    identifier: identifier,
    label: label,
    button: true,
    enabled: onPressed != null,
    onTap: onPressed,
    excludeSemantics: true,
    child: showCancelPill
        ? Theme(
            data: buildAppTheme(
              Brightness.dark,
              platform: Theme.of(context).platform,
            ),
            child: foundation.VaultButton(
              label: ScreenCopy.cancel,
              onPressed: onPressed,
            ),
          )
        : IconButton(
            onPressed: onPressed,
            icon: VaultCircularButton(
              targetSize: 44,
              child: Opacity(opacity: onPressed == null ? .38 : 1, child: icon),
            ),
            style: IconButton.styleFrom(
              foregroundColor: foreground,
              padding: EdgeInsets.zero,
              minimumSize: const Size.square(44),
              maximumSize: const Size.square(44),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
  );
}

/// Keeps the existing action identifier when the permission card replaces a page.
class ScanPermissionAction extends StatelessWidget {
  const ScanPermissionAction({
    super.key,
    required this.label,
    required this.identifier,
    required this.onPressed,
  });

  final String label;
  final String identifier;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => foundation.VaultButton(
    identifier: identifier,
    label: label,
    onPressed: onPressed,
  );
}

class _PermissionCard extends StatelessWidget {
  const _PermissionCard({
    required this.title,
    required this.message,
    required this.close,
    required this.maxHeight,
    this.actions,
    this.support,
    this.footer,
  });

  final double maxHeight;
  final String title, message;
  final Widget close;
  final Widget? actions, support, footer;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surface,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LayoutBuilder(
                builder: (context, bounds) {
                  final style = DefaultTextStyle.of(context).style.merge(
                    context.type.headline.copyWith(color: colors.onSurface),
                  );
                  final heading = Semantics(
                    header: true,
                    child: Text(
                      title,
                      textAlign: TextAlign.center,
                      style: style,
                    ),
                  );
                  final fit = balancedTitleLayout(
                    title: title,
                    style: style,
                    scaler: MediaQuery.textScalerOf(context),
                    direction: Directionality.of(context),
                    maxWidth: bounds.maxWidth - 88,
                    locale: Localizations.maybeLocaleOf(context),
                    bold: MediaQuery.boldTextOf(context),
                  );
                  if (fit.style.fontSize != style.fontSize) {
                    return Column(
                      children: [
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: close,
                        ),
                        heading,
                      ],
                    );
                  }
                  return Row(
                    children: [
                      const SizedBox(width: 44),
                      Expanded(child: heading),
                      close,
                    ],
                  );
                },
              ),
              Flexible(
                child: ScrollAffordance(
                  expand: false,
                  fadeColor: colors.surface,
                  builder: (scroll) => SingleChildScrollView(
                    controller: scroll,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 276),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const ResultBadge(tone: ResultTone.warn),
                            const SizedBox(height: 24),
                            Text(
                              ScreenCopy.cameraAccessNeeded,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 24,
                                height: 32 / 24,
                                fontWeight: FontWeight.w600,
                                color: colors.onSurface,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Semantics(
                              liveRegion: true,
                              child: Text(
                                message,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 16,
                                  height: 24 / 16,
                                  color: context.secondaryText,
                                ),
                              ),
                            ),
                            if (actions != null || support != null) ...[
                              const SizedBox(height: 16),
                              VaultSupportActions(
                                details: support,
                                actions: [?actions],
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 50),
                child: footer,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
