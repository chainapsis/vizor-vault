import 'package:material_ui/material_ui.dart';

import '../theme/design_tokens.dart';
import '../theme/theme.dart';
import '../theme/tokens.dart';
import 'pressable.dart';

/// Public keyboard UI state only; it never receives an editor or input value.
class KeyboardDismissScope extends InheritedWidget {
  const KeyboardDismissScope({
    super.key,
    required this.progress,
    required this.enabled,
    required this.onDismiss,
    required super.child,
  });

  final double progress;
  final bool enabled;
  final VoidCallback onDismiss;

  static KeyboardDismissScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<KeyboardDismissScope>();

  @override
  bool updateShouldNotify(KeyboardDismissScope oldWidget) =>
      progress != oldWidget.progress || enabled != oldWidget.enabled;
}

/// Shares one layout value between the last action and its dismiss control.
/// Owns horizontal padding so the whole control remains inside hit-test bounds.
/// Keeps 11pt trailing / 16pt keyboard clearance without changing row height.
class VaultKeyboardDismissDock extends StatelessWidget {
  const VaultKeyboardDismissDock({
    super.key,
    required this.child,
    this.centerAction = false,
    this.horizontalPadding = 24,
  });

  final Widget child;
  final bool centerAction;
  final double horizontalPadding;

  @override
  Widget build(BuildContext context) {
    final scope = KeyboardDismissScope.maybeOf(context);
    final progress = scope?.progress ?? 0;
    final enabled = scope?.enabled ?? false;
    final reservation = 64 * progress;
    final overhang = (horizontalPadding - 11).clamp(0.0, horizontalPadding);
    return Padding(
      padding: EdgeInsetsDirectional.only(
        start: horizontalPadding,
        end: horizontalPadding - overhang * progress,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (centerAction) SizedBox(width: reservation),
          Expanded(child: child),
          SizedBox(width: (16 + overhang) * progress),
          Padding(
            padding: EdgeInsets.only(bottom: progress > 0 ? 4 : 0),
            child: SizedBox(
              width: 48 * progress,
              height: progress > 0 ? 48 : 0,
              child: progress == 0
                  ? null
                  : ClipRect(
                      child: OverflowBox(
                        alignment: AlignmentDirectional.centerEnd,
                        minWidth: 48,
                        maxWidth: 48,
                        child: Transform.scale(
                          scale: progress,
                          alignment: AlignmentDirectional.centerEnd.resolve(
                            Directionality.of(context),
                          ),
                          child: Opacity(
                            opacity: progress,
                            child: ExcludeSemantics(
                              excluding: !enabled,
                              child: IgnorePointer(
                                ignoring: !enabled,
                                child: ExcludeFocus(
                                  child: _KeyboardDismissButton(
                                    onPressed: enabled
                                        ? scope!.onDismiss
                                        : null,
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
        ],
      ),
    );
  }
}

class _KeyboardDismissButton extends StatelessWidget {
  const _KeyboardDismissButton({required this.onPressed});
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Pressable(
      identifier: 'vault.keyboard.dismiss',
      semanticLabel: 'Done',
      scale: .92,
      onPressed: onPressed,
      builder: (context, pressed) => Container(
        width: 48,
        height: 48,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: pressed ? colors.surfaceSunken : colors.surface,
          shape: BoxShape.circle,
          border: Border.all(
            color: colors.ink.withValues(alpha: .32),
            width: .5,
          ),
          boxShadow: VaultShadows.raised(colors),
        ),
        child: const CustomPaint(
          size: Size.square(24),
          painter: _KeyboardDismissCheckPainter(),
        ),
      ),
    );
  }
}

/// Retains the tall, round-ended system check's ink bounds in Flutter.
class _KeyboardDismissCheckPainter extends CustomPainter {
  const _KeyboardDismissCheckPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(2.75, 13.1)
      ..lineTo(9.25, 20.5)
      ..lineTo(21.15, 2.9);
    canvas.drawPath(
      path,
      Paint()
        ..color = const Color(0xff0088ff)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.7
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_KeyboardDismissCheckPainter oldDelegate) => false;
}
