import 'package:flutter/material.dart';

import 'action_dock.dart';
import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'haze_motion.dart';
import 'vault_semantic_ids.dart';
import 'vault_icon.dart';

const _sharedScanProgressHeight = 4.0;

/// The stable camera presentation shared by neutral and selected QR scans.
///
/// Selection changes only the status copy and progress value. The camera,
/// message slot, progress track, and fixed action stay in the same geometry.
class SharedScanPresentation extends StatelessWidget {
  const SharedScanPresentation({
    super.key,
    required this.camera,
    required this.message,
    required this.onCancel,
    this.contextLabel,
    this.progress,
    this.verifying = false,
    this.trailing,
    this.cancelEnabled = true,
  });

  final Widget camera;
  final String message;
  final Future<void> Function() onCancel;
  final String? contextLabel;
  final double? progress;
  final bool verifying;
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
    this.maxSide = double.infinity,
    this.maxHeight = double.infinity,
    this.compactHeight = false,
  });

  final Widget camera;
  final String message;
  final String? contextLabel;
  final double? progress;
  final bool verifying;
  final double maxSide;
  final double maxHeight;
  final bool compactHeight;
  String get displayMessage =>
      verifying || message == ScreenCopy.allowCameraAccess
      ? message
      : ScreenCopy.receivingRequest(((progress ?? 0) * 100).floor());

  @override
  Widget build(BuildContext context) {
    final textStyle = compactHeight
        ? Theme.of(context).textTheme.bodySmall
        : Theme.of(context).textTheme.bodyMedium;
    final semanticsLabel = contextLabel == null
        ? displayMessage
        : ScreenCopy.scanSemantics(contextLabel!, displayMessage);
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
    final guidanceHeight = _textHeight(
      context,
      textStyle,
      ScreenCopy.scanKeepCameraGuidance,
      width,
    );
    final statusHeight =
        [
              ScreenCopy.receivingRequest(95),
              ScreenCopy.checkingRequest,
              ScreenCopy.allowCameraAccess,
            ]
            .map((label) => _textHeight(context, statusStyle, label, width))
            .reduce((a, b) => a > b ? a : b);
    final contextHeight = _lineHeight(context, textStyle);
    final fixedHeight = guidanceHeight + statusHeight + contextHeight + 64;
    final budget = maxHeight.isFinite
        ? (maxHeight - fixedHeight).clamp(120.0, width)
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
        const SizedBox(height: 16),
        Center(child: SizedBox(width: 160, child: _progress(context))),
        const SizedBox(height: 12),
        SizedBox(
          height: statusHeight,
          child: Text(
            displayMessage,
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
    );
  }

  Widget _cameraSurface(BuildContext context, double side) => ConstrainedBox(
    constraints: BoxConstraints(maxWidth: side),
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
            const IgnorePointer(child: CustomPaint(painter: _ScanCorners())),
            if (verifying)
              ColoredBox(
                color: Color(0xB3000000),
                child: Center(
                  child: SizedBox.square(
                    key: const ValueKey('shared-scan-verifying-indicator'),
                    dimension: 36,
                    child: HazeDelayedIndicator(
                      reducedChild: const VaultIcon(
                        VaultGlyph.hourglass,
                        size: 32,
                        color: Colors.white,
                      ),
                      child: const CircularProgressIndicator(
                        color: Colors.white,
                        backgroundColor: Color(0x66FFFFFF),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );

  Widget _progress(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(HazeRadii.progress),
    child: LinearProgressIndicator(
      key: const ValueKey('shared-scan-progress'),
      minHeight: _sharedScanProgressHeight,
      borderRadius: BorderRadius.circular(HazeRadii.progress),
      value: verifying ? 1 : (progress ?? 0).clamp(0, 1),
      color: Theme.of(context).colorScheme.primary,
      backgroundColor: context.raisedSurface,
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
  const _ScanCorners();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    const inset = 16.0;
    const length = 20.0;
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
  bool shouldRepaint(covariant _ScanCorners oldDelegate) => false;
}
