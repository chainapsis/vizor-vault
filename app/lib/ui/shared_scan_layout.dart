import 'package:flutter/material.dart';

import 'action_dock.dart';
import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'scan_progress_ring.dart';
import 'scan_completion_motion.dart';
import 'vault_semantic_ids.dart';
import 'vault_icon.dart';

/// The stable camera presentation shared by neutral and selected QR scans.
///
/// Selection changes only the status copy and progress value. The camera,
/// message slot, progress perimeter, and fixed action stay in the same geometry.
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
  });

  final Widget camera;
  final String message;
  final Future<void> Function() onCancel;
  final String? contextLabel;
  final double? progress;
  final bool verifying;
  final bool mutedCorners;
  final double progressStrokeWidth;
  final VoidCallback? onProgressComplete;
  final ScanCompletionVisual? completionVisual;
  final Widget? trailing;
  final bool cancelEnabled;

  @override
  Widget build(BuildContext context) {
    final compactHeight = usesCompactConsentLayout(context);
    return Semantics(
      identifier: VaultSemanticIds.screenRequestScan,
      container: true,
      child: Scaffold(
        appBar: hazeAppBar(
          context,
          title: const Text(ScreenCopy.scanRequest),
          trailing:
              trailing ??
              HazeCloseButton(
                label: ScreenCopy.cancelScan,
                identifier: VaultSemanticIds.requestCancel,
                onPressed: cancelEnabled
                    ? () {
                        onCancel();
                      }
                    : null,
              ),
        ),
        body: SafeArea(
          child: HazePage(
            verticalInset: compactHeight ? 0 : HazeSpacing.md,
            child: LayoutBuilder(
              builder: (context, bounds) => SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: bounds.maxHeight),
                  child: Align(
                    alignment: Alignment.center,
                    child: SharedScanViewport(
                      maxSide: bounds.maxWidth,
                      maxHeight: bounds.maxHeight,
                      compactHeight: compactHeight,
                      camera: camera,
                      message: message,
                      contextLabel: contextLabel,
                      progress: progress,
                      verifying: verifying,
                      mutedCorners: mutedCorners,
                      progressStrokeWidth: progressStrokeWidth,
                      onProgressComplete: onProgressComplete,
                      completionVisual: completionVisual,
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
  });

  final Widget camera;
  final String message;
  final String? contextLabel;
  final double? progress;
  final bool verifying;
  final bool mutedCorners;
  final double progressStrokeWidth;
  final VoidCallback? onProgressComplete;
  final ScanCompletionVisual? completionVisual;
  final double maxSide;
  final double maxHeight;
  final bool compactHeight;
  double? get effectiveProgress =>
      verifying || completionVisual?.received == true ? 1 : progress;
  String get statusLabel => completionVisual?.checkVisible == true
      ? ScreenCopy.requestReceived
      : completionVisual?.verifyingOverlay == true ||
            (completionVisual == null && verifying)
      ? ScreenCopy.checkingRequest
      : ScreenCopy.receivingRequestLabel;
  int? get displayPercent => effectiveProgress == null
      ? null
      : (effectiveProgress! * 100).floor().clamp(0, 100).toInt();
  int? get announcementPercent =>
      displayPercent == null ? null : (displayPercent! ~/ 25) * 25;
  String get semanticsMessage =>
      completionVisual != null && announcementPercent != null
      ? '$statusLabel · $announcementPercent%'
      : verifying
      ? message
      : announcementPercent == null
      ? message
      : ScreenCopy.receivingRequest(announcementPercent!);

  @override
  Widget build(BuildContext context) {
    final textStyle = compactHeight
        ? Theme.of(context).textTheme.bodySmall
        : Theme.of(context).textTheme.bodyMedium;
    final semanticsLabel = contextLabel == null
        ? semanticsMessage
        : ScreenCopy.scanSemantics(contextLabel!, semanticsMessage);
    return Semantics(
      container: true,
      liveRegion: true,
      label: semanticsLabel,
      child: ExcludeSemantics(
        child: compactHeight
            ? _compactContent(context, textStyle)
            : _standardContent(context, textStyle),
      ),
    );
  }

  Widget _standardContent(BuildContext context, TextStyle? textStyle) =>
      _content(context, textStyle);
  Widget _compactContent(BuildContext context, TextStyle? textStyle) =>
      _content(context, textStyle);

  Widget _content(BuildContext context, TextStyle? textStyle) {
    final width = maxSide.isFinite ? maxSide : MediaQuery.sizeOf(context).width;
    final statusStyle = Theme.of(context).textTheme.bodyMedium
        ?.copyWith(fontWeight: FontWeight.w500);
    final receivingLabelStyle = Theme.of(context).textTheme.bodyMedium
        ?.copyWith(color: context.secondaryText);
    final percentStyle = HazeType.task.copyWith(
      fontSize: 40,
      height: 46 / 40,
      color: Theme.of(context).colorScheme.onSurface,
      fontFeatures: const [
        FontFeature.liningFigures(),
        FontFeature.tabularFigures(),
      ],
    );
    final guidanceHeight = _textHeight(
      context,
      textStyle,
      ScreenCopy.scanKeepCameraGuidance,
      width,
    );
    final statusHeight = _lineHeight(context, statusStyle) * 2;
    final percentHeight = _textHeight(context, percentStyle, '100%', width);
    final receivingLabelHeight =
        [
              ScreenCopy.receivingRequestLabel,
              if (completionVisual != null || verifying) ...[
                ScreenCopy.checkingRequest,
                ScreenCopy.requestReceived,
              ],
            ]
            .map(
              (label) =>
                  _textHeight(context, receivingLabelStyle, label, width),
            )
            .reduce((a, b) => a > b ? a : b);
    final receivingHeight = percentHeight + receivingLabelHeight + 2;
    final supportingHeight = statusHeight + guidanceHeight + 8;
    final lowerHeight = receivingHeight > supportingHeight
        ? receivingHeight
        : supportingHeight;
    final contextHeight = _lineHeight(context, textStyle);
    final fixedHeight = lowerHeight + contextHeight + 32;
    final budget = maxHeight.isFinite
        ? (maxHeight - fixedHeight).clamp(136.0, width)
        : width;
    final side = width < budget ? width : budget;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: contextHeight,
          child: Text(
            contextLabel ?? '',
            key: const ValueKey('shared-scan-context-slot'),
            textAlign: TextAlign.center,
            style: textStyle,
          ),
        ),
        const SizedBox(height: 12),
        Center(child: _cameraSurface(context, side)),
        const SizedBox(height: 20),
        SizedBox(
          height: lowerHeight,
          child: displayPercent == null
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      height: statusHeight,
                      child: Text(
                        message,
                        key: const ValueKey('shared-scan-message-slot'),
                        textAlign: TextAlign.center,
                        style: statusStyle,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      ScreenCopy.scanKeepCameraGuidance,
                      textAlign: TextAlign.center,
                      style: textStyle?.copyWith(color: context.secondaryText),
                    ),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '$displayPercent%',
                      key: const ValueKey('shared-scan-progress-percent'),
                      style: percentStyle,
                    ),
                    if (completionVisual == null)
                      Text(
                        statusLabel,
                        key: const ValueKey('shared-scan-message-slot'),
                        style: receivingLabelStyle,
                      )
                    else
                      AnimatedSwitcher(
                        key: const ValueKey('shared-scan-message-slot'),
                        duration: HazeMotion.reduced(context)
                            ? Duration.zero
                            : const Duration(milliseconds: 140),
                        child: Text(
                          statusLabel,
                          key: ValueKey(statusLabel),
                          textAlign: TextAlign.center,
                          style: receivingLabelStyle,
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _cameraSurface(BuildContext context, double side) => SizedBox.square(
    dimension: side,
    child: ScanProgressRing(
      progress: effectiveProgress ?? 0,
      strokeWidth: progressStrokeWidth,
      onProgressComplete: onProgressComplete,
      child: AspectRatio(
        key: const ValueKey('scan-viewport-square'),
        aspectRatio: 1,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(HazeRadii.cameraQr),
          child: Stack(
            key: const ValueKey('shared-scan-camera-stack'),
            fit: StackFit.expand,
            children: [
              const ColoredBox(
                key: ValueKey('shared-scan-black-backing'),
                color: AppColors.darkBase,
              ),
              camera,
              if (completionVisual case final visual?)
                ColoredBox(
                  key: const ValueKey('scan-completion-dim'),
                  color: AppColors.lightHeading.withValues(
                    alpha: .6 * visual.backdropProgress,
                  ),
                ),
              if (completionVisual?.verifyingOverlay == true ||
                  (completionVisual == null && verifying))
                ColoredBox(
                  color: completionVisual == null
                      ? AppColors.cameraBusyShade
                      : Colors.transparent,
                  child: Center(
                    child: SizedBox.square(
                      key: const ValueKey('shared-scan-verifying-indicator'),
                      dimension: completionVisual == null ? 36 : 32,
                      child: HazeMotion.reduced(context)
                          ? const VaultIcon(
                              VaultGlyph.hourglass,
                              size: 32,
                              color: Colors.white,
                            )
                          : const CircularProgressIndicator(
                              color: Colors.white,
                              backgroundColor: AppColors.cameraSpinnerTrack,
                            ),
                    ),
                  ),
                ),
              if (completionVisual?.checkVisible == true)
                Center(
                  child: Transform.scale(
                    scale: completionVisual!.checkScale,
                    child: DecoratedBox(
                      key: const ValueKey('scan-verification-check'),
                      decoration: const BoxDecoration(
                        color: Colors.white,
                        shape: BoxShape.circle,
                      ),
                      child: SizedBox.square(
                        dimension: 72,
                        child: Center(
                          child: CustomPaint(
                            key: const ValueKey(
                              'scan-verification-check-stroke',
                            ),
                            size: const Size.square(32),
                            painter: ScanSuccessCheckPainter(
                              progress: completionVisual!.checkStrokeProgress,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              IgnorePointer(
                child: Opacity(
                  key: const ValueKey('scan-completion-corners'),
                  opacity: completionVisual == null
                      ? 1
                      : 1 - completionVisual!.backdropProgress,
                  child: CustomPaint(
                    painter: _ScanCorners(
                      color:
                          completionVisual == null &&
                              (mutedCorners || verifying)
                          ? AppColors.lightControlOutline
                          : Colors.white,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  double _textHeight(
    BuildContext context,
    TextStyle? style,
    String text,
    double width,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: width);
    final height = painter.height;
    painter.dispose();
    return height;
  }

  double _lineHeight(BuildContext context, TextStyle? style) {
    final painter = TextPainter(
      text: TextSpan(text: 'Ag', style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final height = painter.height;
    painter.dispose();
    return height;
  }
}

class _ScanCorners extends CustomPainter {
  const _ScanCorners({required this.color});
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final scale = size.shortestSide / 342;
    final inset = 55 * scale;
    final length = 36 * scale;
    for (final (x, y, dx, dy) in [
      (inset, inset, 1.0, 1.0),
      (size.width - inset, inset, -1.0, 1.0),
      (inset, size.height - inset, 1.0, -1.0),
      (size.width - inset, size.height - inset, -1.0, -1.0),
    ]) {
      canvas.drawPath(
        Path()
          ..moveTo(x + dx * length, y)
          ..lineTo(x, y)
          ..lineTo(x, y + dy * length),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ScanCorners oldDelegate) =>
      color != oldDelegate.color;
}

/// Draws the verified-success check by path length, independent of its circle.
class ScanSuccessCheckPainter extends CustomPainter {
  const ScanSuccessCheckPainter({required this.progress});
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final clampedProgress = progress.clamp(0, 1);
    if (clampedProgress <= 0) return;
    final path = Path()
      ..moveTo(size.width * .16, size.height * .5)
      ..lineTo(size.width * .41, size.height * .75)
      ..lineTo(size.width * .88, size.height * .25);
    final metric = path.computeMetrics().single;
    canvas.drawPath(
      metric.extractPath(0, metric.length * clampedProgress),
      Paint()
        ..color = AppColors.lightHeading
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant ScanSuccessCheckPainter oldDelegate) =>
      progress != oldDelegate.progress;
}
