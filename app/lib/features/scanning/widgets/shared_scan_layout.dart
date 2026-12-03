import 'dart:math' as math;

import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/app_theme.dart';
import 'qr_camera.dart';
import '../../../core/copy/controller_messages.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/widgets/balanced_title.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/edge_fade.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart' as foundation;
import 'scan_completion_motion.dart';
import 'scan_progress_bar.dart';
import 'scan_permission_page.dart';
import '../../../core/design/motion/scan_card_transition.dart';
import '../../../core/design/widgets/scroll_affordance.dart';
import '../../../core/design/widgets/task_components.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/widgets/vault_components.dart'
    show VaultCautionCard;
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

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
    this.mutedCorners = false,
    this.progressStrokeWidth = 4,
    this.onProgressComplete,
    this.completionVisual,
    this.trailing,
    this.cancelEnabled = true,
    this.bottomNavigationBar,
    this.connectionWarningIgnored = false,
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
  final bool requestViewfinder,
      addressViewfinder,
      viewfinderNotice,
      cameraDenied;
  final bool connectionWarningIgnored;
  final double progressStrokeWidth;
  final VoidCallback? onProgressComplete;
  final ScanCompletionVisual? completionVisual;
  final Widget? trailing, bottomNavigationBar;
  final Widget? permissionSupport, permissionFooter;
  final String cancelLabel, cancelIdentifier;

  @override
  Widget build(BuildContext context) =>
      QrCameraTorchHost(builder: _buildPresentation);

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
                  content: [
                    if (permissionSupport case final support?)
                      VaultDetailsRow(
                        label: ScreenCopy.detailsForSupport,
                        semanticsIdentifier:
                            VaultSemanticIds.reviewSupportDetails,
                        child: support,
                      ),
                  ],
                  actions: [
                    ?bottomNavigationBar,
                    foundation.VaultButton.plain(
                      label: ScreenCopy.backToHomeAfterScan,
                      identifier: cancelIdentifier,
                      onPressed: cancelEnabled ? onCancel : null,
                    ),
                  ],
                )
              : (requestViewfinder || addressViewfinder) && !permissionRequired
              ? AnnotatedRegion<SystemUiOverlayStyle>(
                  value: SystemUiOverlayStyle.light,
                  child: LayoutBuilder(
                    builder: (context, bounds) => SharedScanViewport(
                      fullScreen: true,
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
                          ? ScreenCopy.scanReceiveAddressInVizor
                          : ScreenCopy.scanARequest,
                      extraActions: bottomNavigationBar,
                      connectionWarningIgnored: connectionWarningIgnored,
                      closeControl:
                          trailing ??
                          _ScanCloseControl(
                            label: cancelLabel,
                            identifier: cancelIdentifier,
                            onPressed: cancelEnabled ? onCancel : null,
                            showCancelPill: !addressViewfinder,
                            roundSurface: addressViewfinder,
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
                                    maxSide: bounds.maxWidth,
                                    maxHeight: bounds.maxHeight,
                                    camera: cameraReady
                                        ? camera
                                        : const ColoredBox(
                                            key: ValueKey(
                                              'scan-entry-camera-placeholder',
                                            ),
                                            color: AppColors.darkGround,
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
                                    connectionWarningIgnored:
                                        connectionWarningIgnored,
                                    torchControl: _ScanTorchControl(
                                      controller: torch,
                                      enabled: cancelEnabled && !verifying,
                                    ),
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
    this.torchControl,
    this.extraActions,
    this.connectionWarningIgnored = false,
    this.fullScreen = false,
    this.addressViewfinder = false,
    this.viewfinderNotice = false,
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
  final Widget? closeControl, torchControl, extraActions;
  final bool connectionWarningIgnored,
      fullScreen,
      addressViewfinder,
      viewfinderNotice;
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

  Widget _buildAddressViewport(BuildContext context) {
    final width = maxSide.isFinite ? maxSide : MediaQuery.sizeOf(context).width;
    final height = maxHeight.isFinite
        ? maxHeight
        : MediaQuery.sizeOf(context).height;
    final type = context.type;
    final heading = type.title2.copyWith(color: Colors.white);
    final status = type.headline.copyWith(color: Colors.white);
    final safety = type.callout.copyWith(
      color: Colors.white.withValues(alpha: .6),
    );
    return _RequestViewfinderMotion(
      enabled: true,
      address: true,
      reading: effectiveProgress != null || completionVisual?.received == true,
      builder: (motion) => SizedBox(
        key: const ValueKey('scan-modal-card'),
        width: width,
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(
              key: ValueKey('shared-scan-black-backing'),
              color: Colors.black,
            ),
            // The camera stays fixed while only the source chrome scrolls.
            ExcludeSemantics(child: ExcludeFocus(child: camera)),
            SafeArea(
              child: Column(
                children: [
                  SizedBox(
                    height: 52,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: closeControl,
                      ),
                    ),
                  ),
                  if (connectionWarningIgnored)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 4, 24, 12),
                      child: _ViewfinderConnectionNote(
                        style: type.callout.copyWith(color: Colors.white),
                      ),
                    ),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, room) {
                        final side = math.min(
                          math.min(width * .68, 300.0),
                          room.maxHeight * .55,
                        );
                        return EdgeFade.whenScrollable(
                          child: SingleChildScrollView(
                            key: const ValueKey('address-viewfinder-scroll'),
                            padding: const EdgeInsets.symmetric(horizontal: 24),
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                minHeight: room.maxHeight,
                              ),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Semantics(
                                    identifier:
                                        VaultSemanticIds.scanViewfinderHeading,
                                    header: true,
                                    child: BalancedText(
                                      title,
                                      textAlign: TextAlign.center,
                                      style: heading,
                                    ),
                                  ),
                                  const SizedBox(height: 28),
                                  SizedBox.square(
                                    key: const ValueKey('scan-viewport-square'),
                                    dimension: side,
                                    child: Stack(
                                      alignment: Alignment.center,
                                      children: [
                                        Positioned.fill(
                                          child: IgnorePointer(
                                            child: motion.brackets(
                                              CustomPaint(
                                                key: const ValueKey(
                                                  'scan-completion-corners',
                                                ),
                                                painter: _ScanCardCorners(
                                                  Rect.fromLTWH(
                                                    0,
                                                    0,
                                                    side,
                                                    side,
                                                  ),
                                                  color: Colors.white,
                                                  address: true,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                        Padding(
                                          padding: EdgeInsets.all(
                                            math.min(
                                              side * .16,
                                              math.max(
                                                12.0,
                                                side * .16 -
                                                    (MediaQuery.textScalerOf(
                                                          context,
                                                        ).scale(17) -
                                                        17),
                                              ),
                                            ),
                                          ),
                                          child: Semantics(
                                            container: true,
                                            liveRegion: true,
                                            label: contextLabel == null
                                                ? semanticsMessage
                                                : ScreenCopy.scanSemantics(
                                                    contextLabel!,
                                                    semanticsMessage,
                                                  ),
                                            child: ExcludeSemantics(
                                              child: SingleChildScrollView(
                                                key: const ValueKey(
                                                  'scan-status-scroll',
                                                ),
                                                child: Column(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    if (contextLabel !=
                                                        null) ...[
                                                      Text(
                                                        contextLabel!,
                                                        textAlign:
                                                            TextAlign.center,
                                                        style: safety,
                                                      ),
                                                      const SizedBox(
                                                        height: 12,
                                                      ),
                                                    ],
                                                    if (verifying ||
                                                        completionVisual
                                                                ?.verifyingOverlay ==
                                                            true) ...[
                                                      SizedBox.square(
                                                        key: const ValueKey(
                                                          'shared-scan-verifying-indicator',
                                                        ),
                                                        dimension: 28,
                                                        child:
                                                            VaultMotion.reduced(
                                                              context,
                                                            )
                                                            ? const VaultIcon(
                                                                VaultGlyph
                                                                    .hourglass,
                                                                size: 28,
                                                                color: Colors
                                                                    .white,
                                                              )
                                                            : const CircularProgressIndicator(
                                                                strokeWidth:
                                                                    2.4,
                                                                color: Colors
                                                                    .white,
                                                              ),
                                                      ),
                                                      const SizedBox(
                                                        height: 14,
                                                      ),
                                                      BalancedText(
                                                        ScreenCopy
                                                            .checkingAddress,
                                                        textAlign:
                                                            TextAlign.center,
                                                        style: status,
                                                      ),
                                                    ] else if (viewfinderNotice)
                                                      BalancedText(
                                                        message,
                                                        textAlign:
                                                            TextAlign.center,
                                                        style: status,
                                                      )
                                                    else if (fragmentCounts
                                                        case final count?)
                                                      Text(
                                                        '${count.received} of ${count.expected} parts',
                                                        textAlign:
                                                            TextAlign.center,
                                                        style: status,
                                                      ),
                                                    if (effectiveProgress !=
                                                        null) ...[
                                                      const SizedBox(
                                                        height: 12,
                                                      ),
                                                      ScanProgressBar(
                                                        key: const ValueKey(
                                                          'scan-progress-follower',
                                                        ),
                                                        progress:
                                                            effectiveProgress!,
                                                        strokeWidth:
                                                            progressStrokeWidth,
                                                        onProgressComplete:
                                                            onProgressComplete,
                                                      ),
                                                    ],
                                                    ?extraActions,
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 28),
                                  BalancedText(
                                    ScreenCopy.addressQrOnly,
                                    textAlign: TextAlign.center,
                                    style: safety,
                                  ),
                                  const SizedBox(height: 24),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (fullScreen && addressViewfinder) return _buildAddressViewport(context);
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
    final baseTitleTop = height >= 650 ? 84.0 : 24.0;
    final warningStyle = fullScreen
        ? context.type.callout.copyWith(
            color: Colors.white,
            fontWeight: FontWeight.w500,
          )
        : Theme.of(context).textTheme.bodyMedium!.copyWith(
            fontSize: 16,
            height: 21 / 16,
            fontWeight: FontWeight.w500,
          );
    final warningHeight = connectionWarningIgnored
        ? (fullScreen ? 24 : 28) +
              _height(
                context,
                ScreenCopy.offlineWarningIgnored,
                warningStyle,
                width - (fullScreen ? 106 : 112),
              )
        : 0.0;
    final titleTop = connectionWarningIgnored
        ? math.max(baseTitleTop, 24 + warningHeight)
        : baseTitleTop;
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
    final safetyStyle = context.type.callout.copyWith(
      color: addressViewfinder
          ? Colors.white.withValues(alpha: .6)
          : Colors.white70,
    );
    final viewfinderStatusStyle = safetyStyle.copyWith(
      fontWeight: FontWeight.w500,
    );
    final safety = addressViewfinder
        ? ScreenCopy.addressQrOnly
        : ScreenCopy.scanSigningSafety;
    final safetyHeight = fullScreen
        ? _height(context, safety, safetyStyle, width - 48)
        : 0.0;
    final controlHeight = fullScreen
        ? math.max(54.0, scaler.scale(22) + 24)
        : 52.0;
    final controlsTop = fullScreen
        ? height - insets.bottom - 18 - controlHeight
        : height - 72;
    final statusBottom =
        controlsTop - 16 - (fullScreen ? safetyHeight + 16 : 0);
    final addressHeadingHeight = addressViewfinder ? titleHeight + 74 : 0.0;
    final fullScreenMinTop =
        insets.top + 12 + warningHeight + addressHeadingHeight;
    final viewfinderStatusBudget = scaler.scale(22) + 22;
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
      address: addressViewfinder,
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
              color: fullScreen ? Colors.black : AppColors.darkBase,
            ),
            ExcludeSemantics(child: ExcludeFocus(child: camera)),
            if (!fullScreen)
              IgnorePointer(
                child: CustomPaint(painter: _ScanCardShade(window)),
              ),
            if (completionVisual case final visual?)
              ColoredBox(
                key: const ValueKey('scan-completion-dim'),
                color: (fullScreen ? Colors.black : AppColors.lightHeading)
                    .withValues(alpha: .6 * visual.backdropProgress),
              ),
            if (completionVisual == null && verifying)
              const IgnorePointer(
                child: ColoredBox(color: AppColors.cameraBusyShade),
              ),
            if (connectionWarningIgnored)
              Positioned(
                top: insets.top + 12,
                left: 24,
                right: 24,
                child: fullScreen
                    ? _ViewfinderConnectionNote(style: warningStyle)
                    : const VaultCautionCard(
                        key: ValueKey('scan-connection-warning'),
                        text: ScreenCopy.offlineWarningIgnored,
                      ),
              ),
            Positioned(
              top: addressViewfinder
                  ? window.top - titleHeight - 28
                  : fullScreen
                  ? window.center.dy - titleHeight / 2
                  : titleTop,
              left: headingInset,
              right: headingInset,
              child: motion.prompt(
                Semantics(
                  identifier: VaultSemanticIds.scanViewfinderHeading,
                  label: title,
                  excludeSemantics: true,
                  header: true,
                  child: addressViewfinder
                      ? BalancedText(
                          title,
                          textAlign: TextAlign.center,
                          style: heading,
                        )
                      : Text(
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
                      child: CustomPaint(
                        painter: _ScanCardCorners(
                          Offset.zero & window.size,
                          color:
                              !fullScreen &&
                                  completionVisual == null &&
                                  (mutedCorners || verifying)
                              ? AppColors.lightControlOutline
                              : Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (!fullScreen &&
                (completionVisual?.verifyingOverlay == true ||
                    (completionVisual == null && verifying)))
              Positioned.fromRect(
                rect: window,
                child: Center(
                  child: SizedBox.square(
                    key: const ValueKey('shared-scan-verifying-indicator'),
                    dimension: completionVisual == null ? 36 : 32,
                    child: VaultMotion.reduced(context)
                        ? const VaultIcon(
                            VaultGlyph.hourglass,
                            size: 32,
                            color: Colors.white,
                          )
                        : const CircularProgressIndicator(
                            color: Colors.white,
                            backgroundColor: Color(0x66FFFFFF),
                            strokeWidth: 2,
                          ),
                  ),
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
                                  SizedBox.square(
                                    key: const ValueKey(
                                      'shared-scan-verifying-indicator',
                                    ),
                                    dimension: 16,
                                    child: VaultMotion.reduced(context)
                                        ? const VaultIcon(
                                            VaultGlyph.hourglass,
                                            size: 16,
                                            color: Colors.white70,
                                          )
                                        : const CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white70,
                                          ),
                                  ),
                                  const SizedBox(width: 10),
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
            if (torchControl != null)
              Positioned(top: controlsTop - 2, left: 28, child: torchControl!),
            if (fullScreen)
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
                top: addressViewfinder ? insets.top + 2 : controlsTop,
                left: addressViewfinder
                    ? 10
                    : fullScreen
                    ? window.left
                    : width < 340
                    ? 76
                    : 90,
                right: addressViewfinder
                    ? null
                    : fullScreen
                    ? width - window.right
                    : width < 340
                    ? 76
                    : 90,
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
                        child: fullScreen && !addressViewfinder
                            ? SizedBox(
                                width: window.width,
                                child: closeControl!,
                              )
                            : closeControl!,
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
    required this.address,
    required this.builder,
  });

  final bool enabled, reading, address;
  final Widget Function(_RequestViewfinderMotionState motion) builder;

  @override
  State<_RequestViewfinderMotion> createState() =>
      _RequestViewfinderMotionState();
}

class _RequestViewfinderMotionState extends State<_RequestViewfinderMotion>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  Duration get _entranceDuration =>
      Duration(milliseconds: widget.address ? 360 : 800);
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
    if (widget.address != oldWidget.address) {
      _entry.duration = _entranceDuration;
    }
    if (widget.enabled != oldWidget.enabled ||
        widget.address != oldWidget.address ||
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
          duration: widget.address ? VaultMotion.quick : VaultMotion.base,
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
              final entry = widget.address
                  ? VaultMotion.easeOut.transform(_entry.value)
                  : _brackets.transform(_entry.value);
              final arrivalScale = widget.address ? .08 : .15;
              final settle = _still ? 1.0 : 1 + arrivalScale * (1 - entry);
              final pulse = _still
                  ? 1.0
                  : 1 + .02 * Curves.easeInOut.transform(_breathe.value);
              final closeIn = _still
                  ? 1.0
                  : 1 -
                        (widget.address ? .06 : .05) *
                            VaultMotion.easeOut.transform(_lock.value);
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

  Widget prompt(Widget child) =>
      widget.address ? child : _fade(child, delay: 260, length: 380, rise: 6);

  Widget footer(Widget child) =>
      widget.address ? child : _fade(child, delay: 320, length: 400, rise: 12);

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
          Icon(VaultIcons.warnFill, size: 20, color: VaultColors.dark.warn),
          const SizedBox(width: 10),
          Expanded(child: Text(ScreenCopy.offlineWarningIgnored, style: style)),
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

class _ScanCardCorners extends CustomPainter {
  const _ScanCardCorners(
    this.window, {
    required this.color,
    this.address = false,
  });
  final Rect window;
  final Color color;
  final bool address;
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 4
      ..style = PaintingStyle.stroke
      ..strokeCap = address ? StrokeCap.butt : StrokeCap.round;
    canvas.save();
    canvas.translate(window.center.dx, window.center.dy);
    for (var i = 0; i < 4; i++) {
      final half = window.width / 2 - p.strokeWidth / 2;
      final inset = address ? p.strokeWidth / 2 : 0.0;
      final radius = window.width * .18 - inset;
      final arm = window.width * .31 - inset;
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
      address != oldDelegate.address;
}

class _ScanTorchControl extends StatelessWidget {
  const _ScanTorchControl({required this.controller, required this.enabled});
  final QrCameraTorchController controller;
  final bool enabled;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      if (!controller.available) return const SizedBox.shrink();
      final action = enabled && !controller.busy ? controller.toggle : null;
      return Semantics(
        key: const ValueKey(VaultSemanticIds.scanFlashlight),
        identifier: VaultSemanticIds.scanFlashlight,
        label: ScreenCopy.flashlight,
        button: true,
        toggled: controller.enabled,
        enabled: action != null,
        onTap: action,
        excludeSemantics: true,
        child: Material(
          type: MaterialType.transparency,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: IconButton(
            onPressed: action,
            icon: Opacity(
              opacity: action == null ? .38 : 1,
              child: const VaultIcon(
                VaultGlyph.flashlight,
                size: 30,
                color: Colors.white,
              ),
            ),
            style: IconButton.styleFrom(
              foregroundColor: Colors.white,
              padding: EdgeInsets.zero,
              minimumSize: const Size.square(48),
              maximumSize: const Size.square(48),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
        ),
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
    this.roundSurface = false,
    this.foreground = Colors.white,
  });
  final String label, identifier;
  final VoidCallback? onPressed;
  final Widget icon;
  final Color foreground;
  final bool showCancelPill, roundSurface;
  @override
  Widget build(BuildContext context) => Semantics(
    key: ValueKey(identifier),
    identifier: identifier,
    label: label,
    button: true,
    enabled: onPressed != null,
    onTap: onPressed,
    excludeSemantics: true,
    child: roundSurface
        ? Pressable(
            onPressed: onPressed,
            scale: .92,
            builder: (context, pressed) => SizedBox.square(
              dimension: 48,
              child: Center(
                child: AnimatedContainer(
                  duration: VaultMotion.reduced(context)
                      ? Duration.zero
                      : VaultMotion.press,
                  curve: VaultMotion.easeOut,
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white.withValues(alpha: pressed ? .26 : .16),
                  ),
                  child: IconTheme(
                    data: IconThemeData(color: foreground),
                    child: Opacity(
                      opacity: onPressed == null ? .38 : 1,
                      child: icon,
                    ),
                  ),
                ),
              ),
            ),
          )
        : showCancelPill
        ? Tooltip(
            message: label,
            excludeFromSemantics: true,
            child: TextButton(
              onPressed: onPressed,
              style: TextButton.styleFrom(
                minimumSize: const Size(96, 52),
                backgroundColor: Colors.white,
                foregroundColor: Colors.black,
                disabledBackgroundColor: Colors.white24,
                disabledForegroundColor: Colors.white,
                shape: const StadiumBorder(),
                textStyle: context.type.headline,
              ),
              child: const Text(ScreenCopy.cancel),
            ),
          )
        : IconButton(
            tooltip: label,
            onPressed: onPressed,
            icon: Opacity(opacity: onPressed == null ? .38 : 1, child: icon),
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
                            if (actions case final actions?) ...[
                              const SizedBox(height: 16),
                              actions,
                            ],
                            if (support case final support?)
                              VaultIdentifiedSemantics(
                                identifier:
                                    VaultSemanticIds.reviewSupportDetails,
                                child: TextButton(
                                  style: TextButton.styleFrom(
                                    foregroundColor: context.secondaryText,
                                    textStyle: VaultType.action,
                                  ),
                                  onPressed: () => showVaultDetailsSheet<void>(
                                    context,
                                    title: ScreenCopy.detailsForSupport,
                                    child: support,
                                  ),
                                  child: const Text(
                                    ScreenCopy.detailsForSupport,
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              ),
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
