part of 'home_connection_warning.dart';

enum _Guide {
  airplane(ScreenCopy.airplaneMode, ScreenCopy.openControlCenter),
  wifi(ScreenCopy.wifi, ScreenCopy.openWifiSettings),
  bluetooth(ScreenCopy.bluetooth, ScreenCopy.openBluetoothSettings),
  location(ScreenCopy.locationServices, ScreenCopy.openLocationSettings);

  const _Guide(this.label, this.tip);
  final String label;
  final String tip;

  String get target =>
      this == airplane ? ScreenCopy.shouldBeOn : ScreenCopy.shouldBeOff;
}

/// Opening a tip never acknowledges a setting or affects the recheck.
class _ConnectionGuides extends StatefulWidget {
  const _ConnectionGuides({required this.includeLocation});

  final bool includeLocation;

  @override
  State<_ConnectionGuides> createState() => _ConnectionGuidesState();
}

class _ConnectionGuidesState extends State<_ConnectionGuides> {
  _Guide? _open;

  @override
  Widget build(BuildContext context) => GroupCard(
    dividerIndent: _connectionLabelInset,
    children: [
      for (final guide in _Guide.values)
        if (guide != _Guide.location || widget.includeLocation)
          _GuideRow(
            guide: guide,
            expanded: _open == guide,
            onPressed: () =>
                setState(() => _open = _open == guide ? null : guide),
          ),
    ],
  );
}

class _GuideRow extends StatelessWidget {
  const _GuideRow({
    required this.guide,
    required this.expanded,
    required this.onPressed,
  });

  final _Guide guide;
  final bool expanded;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final secondary = context.type.callout.copyWith(color: colors.inkSecondary);
    final largeText = MediaQuery.textScalerOf(context).scale(16) > 24;
    final duration = VaultMotion.reduced(context)
        ? Duration.zero
        : VaultMotion.quick;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Pressable(
          scale: 1,
          expanded: expanded,
          semanticLabel: '${guide.label}, ${guide.target}',
          onPressed: onPressed,
          builder: (context, pressed) => ColoredBox(
            color: pressed ? colors.surfaceSunken : Colors.transparent,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 16, 10),
              child: Row(
                children: [
                  Expanded(
                    child: OverflowBar(
                      alignment: MainAxisAlignment.spaceBetween,
                      spacing: 8,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _icon(colors.ink),
                            const SizedBox(width: StatusRow.compactIconGap),
                            Flexible(
                              child: Text(
                                guide.label,
                                style: context.type.body.copyWith(
                                  color: colors.ink,
                                ),
                              ),
                            ),
                          ],
                        ),
                        Text(guide.target, style: secondary),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  AnimatedRotation(
                    turns: expanded ? -.25 : .25,
                    duration: duration,
                    curve: VaultMotion.easeOut,
                    child: Icon(
                      VaultIcons.chevronRight,
                      size: 18,
                      color: colors.inkSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        TweenAnimationBuilder<double>(
          tween: Tween(end: expanded ? 1 : 0),
          duration: duration,
          curve: VaultMotion.easeOut,
          onEnd: () {
            if (!expanded) return;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (context.mounted) {
                Scrollable.ensureVisible(
                  context,
                  alignmentPolicy:
                      ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
                  duration: duration,
                  curve: VaultMotion.easeOut,
                );
              }
            });
          },
          builder: (context, reveal, tip) => reveal == 0
              ? const SizedBox.shrink()
              : ClipRect(
                  child: Align(
                    alignment: Alignment.topLeft,
                    heightFactor: reveal,
                    child: tip,
                  ),
                ),
          child: Padding(
            padding: EdgeInsets.only(
              left: largeText ? 12 : _connectionLabelInset,
              right: largeText ? 12 : 16,
              bottom: 12,
            ),
            child: Text(guide.tip, style: secondary),
          ),
        ),
      ],
    );
  }

  Widget _icon(Color ink) => SizedBox(
    width: 22,
    height: 26,
    child: Center(
      child: switch (guide) {
        _Guide.airplane => Icon(VaultIcons.airplane, size: 22, color: ink),
        _Guide.wifi => Icon(VaultIcons.wifi, size: 22, color: ink),
        _Guide.bluetooth || _Guide.location => CustomPaint(
          size: const Size.square(22),
          painter: _GuideIcon(guide, ink),
        ),
      },
    ),
  );
}

// These two symbols are absent from the bundled Material Symbols subset.
class _GuideIcon extends CustomPainter {
  const _GuideIcon(this.guide, this.color);
  final _Guide guide;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 240, size.height / 240);
    final paint = Paint()..color = color;
    if (guide == _Guide.bluetooth) {
      canvas.drawPath(
        Path()
          ..moveTo(68, 72)
          ..lineTo(172, 168)
          ..lineTo(120, 216)
          ..lineTo(120, 24)
          ..lineTo(172, 72)
          ..lineTo(68, 168),
        paint
          ..style = PaintingStyle.stroke
          ..strokeWidth = 22
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    } else {
      canvas.drawPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..moveTo(120, 218)
          ..cubicTo(95, 192, 49, 146, 49, 98)
          ..cubicTo(49, 4, 191, 4, 191, 98)
          ..cubicTo(191, 146, 145, 192, 120, 218)
          ..addOval(Rect.fromCircle(center: const Offset(120, 98), radius: 24)),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_GuideIcon oldDelegate) =>
      guide != oldDelegate.guide || color != oldDelegate.color;
}
