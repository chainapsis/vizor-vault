import 'package:flutter/material.dart';

import 'action_dock.dart';
import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'task_components.dart';
import 'vault_semantic_ids.dart';

const _sharedScanGeometryMessage = ScreenCopy.sharedScanGuidance;
const _sharedScanProgressHeight = 6.0;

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
          title: compactHeight
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(ScreenCopy.scanRequest),
                    ExcludeSemantics(
                      child: SizedBox(
                        key: const ValueKey('shared-scan-context-slot'),
                        width: double.infinity,
                        child: Text(
                          contextLabel ?? ' ',
                          maxLines: 1,
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                      ),
                    ),
                  ],
                )
              : const Text(ScreenCopy.scanRequest),
          trailing: trailing,
        ),
        body: SafeArea(
          child: HazePage(
            verticalInset: compactHeight ? 0 : HazeSpacing.md,
            child: LayoutBuilder(
              builder: (context, bounds) => SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: bounds.maxHeight),
                  child: Align(
                    alignment: Alignment.bottomCenter,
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
        bottomNavigationBar: HazeActionDock(
          key: const ValueKey('shared-scan-action-dock'),
          child: HazeButton(
            label: ScreenCopy.cancel,
            kind: HazeButtonKind.secondary,
            onPressed: cancelEnabled ? onCancel : null,
            semanticsIdentifier: VaultSemanticIds.requestCancel,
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

  @override
  Widget build(BuildContext context) {
    final textStyle = compactHeight
        ? Theme.of(context).textTheme.bodySmall
        : Theme.of(context).textTheme.bodyMedium;
    final semanticsLabel = contextLabel == null
        ? message
        : ScreenCopy.scanSemantics(contextLabel!, message);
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

  Widget _standardContent(BuildContext context, TextStyle? textStyle) {
    final lineHeight = _lineHeight(context, textStyle);
    final width = maxSide.isFinite ? maxSide : MediaQuery.sizeOf(context).width;
    final messageHeight = _reservedMessageHeight(
      context,
      textStyle,
      width,
      minimumHeight: lineHeight * 4,
    );
    final fixedHeight =
        lineHeight +
        HazeSpacing.sm +
        HazeSpacing.md +
        messageHeight +
        HazeSpacing.sm +
        _sharedScanProgressHeight;
    final heightBudget = maxHeight.isFinite
        ? (maxHeight - fixedHeight).clamp(0.0, double.infinity)
        : width;
    final cameraSide = width < heightBudget ? width : heightBudget;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          key: const ValueKey('shared-scan-context-slot'),
          constraints: BoxConstraints(minHeight: lineHeight),
          child: Text(contextLabel ?? '', style: textStyle),
        ),
        const SizedBox(height: HazeSpacing.sm),
        Center(child: _cameraSurface(context, cameraSide)),
        const SizedBox(height: HazeSpacing.md),
        ConstrainedBox(
          key: const ValueKey('shared-scan-message-slot'),
          constraints: BoxConstraints(minHeight: messageHeight),
          child: Text(message, style: textStyle),
        ),
        const SizedBox(height: HazeSpacing.sm),
        _progress(context),
      ],
    );
  }

  Widget _compactContent(BuildContext context, TextStyle? textStyle) {
    final width = maxSide.isFinite ? maxSide : MediaQuery.sizeOf(context).width;
    final messageHeight = _reservedMessageHeight(context, textStyle, width);
    final fixedHeight =
        HazeSpacing.xs +
        messageHeight +
        HazeSpacing.xs +
        _sharedScanProgressHeight;
    final heightBudget = maxHeight.isFinite
        ? (maxHeight - fixedHeight).clamp(0.0, double.infinity)
        : width;
    final cameraSide = width < heightBudget ? width : heightBudget;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(child: _cameraSurface(context, cameraSide)),
        const SizedBox(height: HazeSpacing.xs),
        ConstrainedBox(
          key: const ValueKey('shared-scan-message-slot'),
          constraints: BoxConstraints(minHeight: messageHeight),
          child: Text(message, style: textStyle),
        ),
        const SizedBox(height: HazeSpacing.xs),
        _progress(context),
      ],
    );
  }

  Widget _cameraSurface(BuildContext context, double side) => ConstrainedBox(
    constraints: BoxConstraints(maxWidth: side),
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
            const IgnorePointer(child: CustomPaint(painter: _ScanCorners())),
            if (verifying)
              ColoredBox(
                color: Color(0xB3000000),
                child: Center(
                  child: SizedBox.square(
                    key: const ValueKey('shared-scan-verifying-indicator'),
                    dimension: 36,
                    child: MediaQuery.disableAnimationsOf(context)
                        ? const Icon(
                            Icons.hourglass_top_rounded,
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

  double _reservedMessageHeight(
    BuildContext context,
    TextStyle? style,
    double width, {
    double minimumHeight = 0,
  }) => [
    minimumHeight,
    _textHeight(context, style, message, width),
    _textHeight(context, style, _sharedScanGeometryMessage, width),
  ].reduce((left, right) => left > right ? left : right);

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
