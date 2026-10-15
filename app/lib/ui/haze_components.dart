import 'package:flutter/material.dart';

import 'design_tokens.dart';

AppBar hazeAppBar(
  BuildContext context, {
  required Widget title,
  Widget? leading,
  Widget? trailing,
}) {
  final viewportWidth = MediaQuery.sizeOf(context).width;
  final contentWidth = viewportWidth
      .clamp(0, HazeSizing.contentWidth)
      .toDouble();
  final contentInset = contentWidth < HazeSizing.compactWidth
      ? HazeSpacing.compactInset
      : HazeSpacing.lg;
  final contentStart = (viewportWidth - contentWidth) / 2 + contentInset;

  return AppBar(
    automaticallyImplyLeading: false,
    centerTitle: leading != null && trailing == null,
    titleSpacing: leading == null ? contentStart : null,
    title: DefaultTextStyle.merge(
      softWrap: true,
      maxLines: 2,
      overflow: TextOverflow.visible,
      child: title,
    ),
    leading: leading,
    actions: trailing != null
        ? [trailing]
        : leading != null
        ? const [SizedBox(width: kToolbarHeight)]
        : null,
    toolbarHeight:
        56 *
        (MediaQuery.textScalerOf(context).scale(18) / 18).clamp(
          1.0,
          double.infinity,
        ),
  );
}

/// Public page structure; private callers retain their own concealment owner.
class HazePage extends StatelessWidget {
  const HazePage({
    required this.child,
    this.verticalInset = HazeSpacing.md,
    super.key,
  });
  final Widget child;
  final double verticalInset;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: HazeSizing.contentWidth),
      child: LayoutBuilder(
        builder: (context, bounds) => Padding(
          padding: EdgeInsets.symmetric(
            horizontal: bounds.maxWidth < HazeSizing.compactWidth
                ? HazeSpacing.compactInset
                : HazeSpacing.lg,
            vertical: verticalInset,
          ),
          child: child,
        ),
      ),
    ),
  );
}

class HazeSurface extends StatelessWidget {
  const HazeSurface({
    required this.child,
    this.padding = const EdgeInsets.all(HazeSpacing.lg),
    super.key,
  });
  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surface,
    borderRadius: BorderRadius.circular(HazeRadii.surface),
    child: Padding(padding: padding, child: child),
  );
}

/// The selected ronin study reconstructed as a scalable monochrome mark.
class HazeRoninMark extends StatelessWidget {
  const HazeRoninMark({this.size = 40, this.color, super.key});
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _RoninPainter(
          color ?? Theme.of(context).colorScheme.onSurface,
        ),
      ),
    ),
  );
}

class _RoninPainter extends CustomPainter {
  const _RoninPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 240, size.height / 280);
    final ink = Paint()..color = color;
    canvas.drawPath(
      Path()
        ..moveTo(24, 92)
        ..cubicTo(51, 73, 83, 39, 92, 28)
        ..cubicTo(97, 23, 102, 27, 109, 27)
        ..lineTo(184, 47)
        ..lineTo(215, 49)
        ..lineTo(206, 55)
        ..lineTo(36, 94)
        ..lineTo(43, 88)
        ..close(),
      ink,
    );
    canvas.drawPath(
      Path()
        ..moveTo(99, 104)
        ..lineTo(135, 83)
        ..lineTo(131, 105)
        ..cubicTo(119, 129, 114, 130, 105, 114)
        ..close(),
      ink,
    );
    canvas.drawPath(
      Path()
        ..moveTo(144, 94)
        ..cubicTo(164, 113, 170, 149, 164, 179)
        ..lineTo(156, 173)
        ..lineTo(148, 148)
        ..cubicTo(145, 185, 156, 222, 191, 247)
        ..lineTo(202, 252)
        ..cubicTo(153, 243, 125, 206, 134, 169)
        ..cubicTo(127, 193, 148, 226, 172, 251)
        ..cubicTo(150, 253, 122, 250, 102, 242)
        ..cubicTo(67, 224, 69, 188, 84, 161)
        ..cubicTo(92, 142, 97, 124, 114, 118)
        ..close(),
      ink,
    );
    canvas.drawPath(
      Path()
        ..moveTo(162, 186)
        ..lineTo(193, 169)
        ..lineTo(203, 188)
        ..lineTo(173, 207)
        ..close(),
      ink,
    );
    canvas.drawPath(
      Path()
        ..moveTo(77, 217)
        ..lineTo(83, 231)
        ..lineTo(91, 240)
        ..lineTo(86, 237)
        ..lineTo(99, 250)
        ..lineTo(87, 243)
        ..close()
        ..moveTo(183, 243)
        ..lineTo(207, 255)
        ..lineTo(192, 252)
        ..lineTo(203, 257)
        ..lineTo(181, 249)
        ..close(),
      ink,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_RoninPainter old) => color != old.color;
}
