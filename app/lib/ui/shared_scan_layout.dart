import 'package:flutter/material.dart';

import 'action_dock.dart';
import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'scan_progress_ring.dart';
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
  final double maxSide;
  final double maxHeight;
  final bool compactHeight;
  double? get effectiveProgress => verifying ? 1 : progress;
  int? get displayPercent => effectiveProgress == null
      ? null
      : (effectiveProgress! * 100).floor().clamp(0, 100).toInt();
  String get semanticsMessage => verifying
      ? message
      : displayPercent == null
      ? message
      : ScreenCopy.receivingRequest(displayPercent!);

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
    final receivingLabelHeight = _textHeight(
      context,
      receivingLabelStyle,
      ScreenCopy.receivingRequestLabel,
      width,
    );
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
                    Text(
                      ScreenCopy.receivingRequestLabel,
                      key: const ValueKey('shared-scan-message-slot'),
                      style: receivingLabelStyle,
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
                color: Color(0xFF232828),
              ),
              camera,
              if (verifying)
                ColoredBox(
                  color: Color(0xB3000000),
                  child: Center(
                    child: SizedBox.square(
                      key: const ValueKey('shared-scan-verifying-indicator'),
                      dimension: 36,
                      child: HazeMotion.reduced(context)
                          ? const VaultIcon(
                              VaultGlyph.hourglass,
                              size: 32,
                              color: Colors.white,
                            )
                          : const CircularProgressIndicator(
                              color: Colors.white,
                              backgroundColor: Color(0x66FFFFFF),
                            ),
                    ),
                  ),
                ),
              IgnorePointer(
                child: CustomPaint(
                  painter: _ScanCorners(
                    color: mutedCorners || verifying
                        ? AppColors.lightControlOutline
                        : Colors.white,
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
