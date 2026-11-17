import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'vault_draft_asset.dart';

import 'app_theme.dart';
import 'qr_camera.dart';
import 'copy/screen_copy.dart';
import 'balanced_title.dart';
import 'design_tokens.dart';
import 'scan_completion_motion.dart';
import 'scan_progress_bar.dart';
import 'scan_card_transition.dart';
import 'vault_icon.dart';
import 'vault_semantic_ids.dart';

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
    this.verifying = false,
    this.mutedCorners = false,
    this.progressStrokeWidth = 5,
    this.onProgressComplete,
    this.completionVisual,
    this.trailing,
    this.cancelEnabled = true,
    this.bottomNavigationBar,
    this.title = ScreenCopy.draftScanRequest,
    this.permissionRequired = false,
  });
  final Widget camera;
  final String message, title;
  final Future<void> Function() onCancel;
  final String? contextLabel;
  final double? progress;
  final bool verifying, mutedCorners, cancelEnabled, permissionRequired;
  final double progressStrokeWidth;
  final VoidCallback? onProgressComplete;
  final ScanCompletionVisual? completionVisual;
  final Widget? trailing, bottomNavigationBar;

  @override
  Widget build(BuildContext context) =>
      QrCameraTorchHost(builder: _buildPresentation);

  Widget _buildPresentation(
    BuildContext context,
    QrCameraTorchController torch,
  ) {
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
          card: (context, cameraReady) => SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 40, 16, 29),
              child: LayoutBuilder(
                builder: (context, bounds) => Align(
                  alignment: Alignment.topCenter,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(32),
                      boxShadow: VaultSheetTokens.shadows,
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(32),
                      child: permissionRequired
                          ? _PermissionCard(
                              title: title,
                              message: message,
                              actions: bottomNavigationBar,
                              maxHeight: bounds.maxHeight,
                              close: _ScanCloseControl(
                                label: ScreenCopy.cancelScan,
                                identifier: VaultSemanticIds.requestCancel,
                                onPressed: cancelEnabled
                                    ? () {
                                        onCancel();
                                      }
                                    : null,
                                icon: const VaultDraftAsset('icon-cross'),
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
                              torchControl: _ScanTorchControl(
                                controller: torch,
                                enabled: cancelEnabled && !verifying,
                              ),
                              closeControl:
                                  trailing ??
                                  _ScanCloseControl(
                                    label: ScreenCopy.cancelScan,
                                    identifier: VaultSemanticIds.requestCancel,
                                    onPressed: cancelEnabled
                                        ? () {
                                            onCancel();
                                          }
                                        : null,
                                    icon: SizedBox.square(
                                      dimension: 30,
                                      child: Center(
                                        child: VaultDraftAsset('icon-cross'),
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
    this.verifying = false,
    this.mutedCorners = false,
    this.progressStrokeWidth = 5,
    this.onProgressComplete,
    this.completionVisual,
    this.maxSide = double.infinity,
    this.maxHeight = double.infinity,
    this.compactHeight = false,
    this.title = ScreenCopy.draftScanRequest,
    this.closeControl,
    this.torchControl,
    this.extraActions,
  });
  final Widget camera;
  final String message, title;
  final String? contextLabel;
  final double? progress;
  final bool verifying, mutedCorners, compactHeight;
  final double progressStrokeWidth;
  final VoidCallback? onProgressComplete;
  final ScanCompletionVisual? completionVisual;
  final double maxSide, maxHeight;
  final Widget? closeControl, torchControl, extraActions;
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
      ? ScreenCopy.checkingRequest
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

  @override
  Widget build(BuildContext context) {
    final width = maxSide.isFinite ? maxSide : MediaQuery.sizeOf(context).width;
    final height = math.min(694.0, maxHeight.isFinite ? maxHeight : 694.0);
    final titleTop = height >= 650 ? 84.0 : 24.0;
    final scaler = MediaQuery.textScalerOf(context);
    var heading = balancedTitleLayout(
      title: title,
      style: const TextStyle(
        fontFamily: VaultType.brandFamily,
        fontSize: 30,
        fontWeight: FontWeight.w400,
        height: 32 / 30,
        letterSpacing: 0,
        color: Colors.white,
      ),
      scaler: scaler,
      direction: Directionality.of(context),
      maxWidth: width - 64,
    ).style;
    // A short camera card reserves space for both the camera and a readable
    // status viewport. Only its display heading fits down to the body floor.
    if (height < 650) {
      while (_height(context, title, heading, width - 64) > 72 &&
          heading.fontSize! > 16) {
        heading = heading.copyWith(
          fontSize: math.max(16, heading.fontSize! - .25),
        );
      }
    }
    final titleHeight = _height(context, title, heading, width - 64);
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
    final window = Rect.fromLTWH((width - side) / 2, windowTop, side, side);
    final statusTop = window.bottom + 16;
    final controlsTop = height - 72;
    final statusBottom = controlsTop - 16;
    final label = effectiveProgress == null ? message : statusLabel;
    final showCameraGuidance =
        !verifying &&
        completionVisual?.verifyingOverlay != true &&
        completionVisual?.received != true;
    final statusSemantics = contextLabel == null
        ? semanticsMessage
        : ScreenCopy.scanSemantics(contextLabel!, semanticsMessage);
    return SizedBox(
      key: const ValueKey('scan-modal-card'),
      width: width,
      height: height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const ColoredBox(
            key: ValueKey('shared-scan-black-backing'),
            color: AppColors.darkBase,
          ),
          ExcludeSemantics(child: ExcludeFocus(child: camera)),
          IgnorePointer(child: CustomPaint(painter: _ScanCardShade(window))),
          if (completionVisual case final visual?)
            ColoredBox(
              key: const ValueKey('scan-completion-dim'),
              color: AppColors.lightHeading.withValues(
                alpha: .6 * visual.backdropProgress,
              ),
            ),
          if (completionVisual == null && verifying)
            const IgnorePointer(
              child: ColoredBox(color: AppColors.cameraBusyShade),
            ),
          Positioned(
            top: titleTop,
            left: 32,
            right: 32,
            child: Semantics(
              header: true,
              child: Text(title, textAlign: TextAlign.center, style: heading),
            ),
          ),
          Positioned.fromRect(
            rect: window,
            child: IgnorePointer(
              child: SizedBox.expand(
                key: const ValueKey('scan-viewport-square'),
                child: Opacity(
                  key: const ValueKey('scan-completion-corners'),
                  opacity: completionVisual == null
                      ? 1
                      : 1 - completionVisual!.backdropProgress,
                  child: CustomPaint(
                    painter: _ScanCardCorners(
                      Offset.zero & window.size,
                      color:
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
          if (completionVisual?.verifyingOverlay == true ||
              (completionVisual == null && verifying))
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
              value: showCameraGuidance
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
                        if (completionVisual == null)
                          Text(
                            label,
                            key: const ValueKey('shared-scan-message-slot'),
                            style: status,
                            textAlign: TextAlign.center,
                          )
                        else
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
                        if (effectiveProgress != null)
                          Text(
                            '$displayPercent%',
                            key: const ValueKey('shared-scan-progress-percent'),
                            style: status,
                          ),
                        if (effectiveProgress != null) ...[
                          const SizedBox(height: 16),
                          ScanProgressBar(
                            key: const ValueKey('scan-progress-follower'),
                            progress: effectiveProgress!,
                            strokeWidth: progressStrokeWidth + 1,
                            onProgressComplete: onProgressComplete,
                          ),
                        ],
                        if (showCameraGuidance) ...[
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
          if (closeControl != null)
            Positioned(
              top: controlsTop,
              right: 30,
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
                  child: closeControl!,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ScanCardShade extends CustomPainter {
  const _ScanCardShade(this.window);
  final Rect window;
  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRRect(RRect.fromRectAndRadius(window, const Radius.circular(32))),
    Paint()..color = Colors.black.withValues(alpha: .7),
  );
  @override
  bool shouldRepaint(_ScanCardShade oldDelegate) =>
      window != oldDelegate.window;
}

class _ScanCardCorners extends CustomPainter {
  const _ScanCardCorners(this.window, {required this.color});
  final Rect window;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 4
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    canvas.save();
    canvas.translate(window.center.dx, window.center.dy);
    for (var i = 0; i < 4; i++) {
      final half = window.width / 2;
      canvas.drawPath(
        Path()
          ..moveTo(-half + 56, -half)
          ..lineTo(-half + 32, -half)
          ..arcToPoint(
            Offset(-half, -half + 32),
            radius: const Radius.circular(32),
            clockwise: false,
          )
          ..lineTo(-half, -half + 56),
        p,
      );
      canvas.rotate(math.pi / 2);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ScanCardCorners oldDelegate) =>
      window != oldDelegate.window || color != oldDelegate.color;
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
              child: const VaultDraftAsset('icon-flashlight-on'),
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
    required this.icon,
  });
  final String label, identifier;
  final VoidCallback? onPressed;
  final Widget icon;
  @override
  Widget build(BuildContext context) => Semantics(
    key: ValueKey(identifier),
    identifier: identifier,
    label: label,
    button: true,
    enabled: onPressed != null,
    onTap: onPressed,
    excludeSemantics: true,
    child: IconButton(
      tooltip: label,
      onPressed: onPressed,
      icon: Opacity(opacity: onPressed == null ? .38 : 1, child: icon),
      style: IconButton.styleFrom(
        foregroundColor: Colors.white,
        padding: EdgeInsets.zero,
        minimumSize: const Size.square(44),
        maximumSize: const Size.square(44),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    ),
  );
}

class _PermissionCard extends StatelessWidget {
  const _PermissionCard({
    required this.title,
    required this.message,
    this.actions,
    required this.close,
    required this.maxHeight,
  });
  final double maxHeight;
  final String title, message;
  final Widget? actions;
  final Widget close;
  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(maxHeight: maxHeight),
    child: ColoredBox(
      color: AppColors.darkBase,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Theme(
          data: _permissionTheme(),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Semantics(
                        header: true,
                        child: VaultBalancedHeaderTitle(
                          Text(
                            title,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontFamily: VaultType.brandFamily,
                              fontSize: 30,
                              fontWeight: FontWeight.w400,
                              height: 32 / 30,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 24),
                      Semantics(
                        container: true,
                        liveRegion: true,
                        child: Text(
                          message,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontFamily: 'Geist',
                            fontSize: 16,
                            height: 25 / 16,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      if (actions != null) ...[
                        const SizedBox(height: 24),
                        actions!,
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Align(alignment: Alignment.centerRight, child: close),
            ],
          ),
        ),
      ),
    ),
  );
}

ThemeData _permissionTheme() {
  final theme = buildAppTheme(Brightness.dark);
  return theme.copyWith(
    filledButtonTheme: FilledButtonThemeData(
      style: theme.filledButtonTheme.style?.copyWith(
        minimumSize: const WidgetStatePropertyAll(Size.fromHeight(50)),
      ),
    ),
  );
}
