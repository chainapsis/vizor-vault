import 'package:flutter/material.dart';

import 'action_dock.dart';
import 'app_theme.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'task_components.dart';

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
  Widget build(BuildContext context) => Scaffold(
    appBar: hazeAppBar(
      context,
      title: const Text('Scan request'),
      trailing: trailing,
    ),
    body: SafeArea(
      child: HazePage(
        child: LayoutBuilder(
          builder:
              (context, bounds) => SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: bounds.maxHeight),
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: SharedScanViewport(
                      maxSide: bounds.maxWidth,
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
    bottomNavigationBar: HazeActionDock(
      key: const ValueKey('shared-scan-action-dock'),
      child: HazeButton(
        label: 'Cancel',
        kind: HazeButtonKind.secondary,
        onPressed: cancelEnabled ? onCancel : null,
      ),
    ),
  );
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
  });

  final Widget camera;
  final String message;
  final String? contextLabel;
  final double? progress;
  final bool verifying;
  final double maxSide;

  @override
  Widget build(BuildContext context) {
    final textStyle = Theme.of(context).textTheme.bodyMedium;
    final lineHeight = _lineHeight(context, textStyle);
    final semanticsLabel =
        contextLabel == null ? message : '$contextLabel. $message';
    return Semantics(
      container: true,
      liveRegion: true,
      label: semanticsLabel,
      child: ExcludeSemantics(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              key: const ValueKey('shared-scan-context-slot'),
              constraints: BoxConstraints(minHeight: lineHeight),
              child: Text(contextLabel ?? '', style: textStyle),
            ),
            const SizedBox(height: HazeSpacing.sm),
            Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxSide),
                child: AspectRatio(
                  key: const ValueKey('scan-viewport-square'),
                  aspectRatio: 1,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(HazeRadii.surface),
                    child: Stack(
                      key: const ValueKey('shared-scan-camera-stack'),
                      fit: StackFit.expand,
                      children: [
                        const ColoredBox(
                          key: ValueKey('shared-scan-black-backing'),
                          color: Colors.black,
                        ),
                        camera,
                        const IgnorePointer(
                          child: CustomPaint(painter: _ScanCorners()),
                        ),
                        if (verifying)
                          const ColoredBox(
                            color: Color(0xB3000000),
                            child: Center(
                              child: CircularProgressIndicator(
                                color: Colors.white,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: HazeSpacing.md),
            ConstrainedBox(
              key: const ValueKey('shared-scan-message-slot'),
              constraints: BoxConstraints(minHeight: lineHeight * 4),
              child: Text(message, style: textStyle),
            ),
            const SizedBox(height: HazeSpacing.sm),
            ClipRRect(
              borderRadius: BorderRadius.circular(HazeRadii.pill),
              child: LinearProgressIndicator(
                key: const ValueKey('shared-scan-progress'),
                minHeight: 6,
                borderRadius: BorderRadius.circular(3),
                value: verifying ? 1 : (progress ?? 0).clamp(0, 1),
                color: Theme.of(context).colorScheme.primary,
                backgroundColor: context.raisedSurface,
              ),
            ),
          ],
        ),
      ),
    );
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
    final paint =
        Paint()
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
