import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';

/// Only the public ordinal moves. The input client and secret owner stay put
/// in the element tree, and retirement never waits for animation settlement.
class RecoveryWordStack extends StatefulWidget {
  const RecoveryWordStack({
    super.key,
    required this.position,
    required this.focus,
    required this.error,
    required this.child,
  });
  final int position;
  final FocusNode focus;
  final bool error;
  final Widget child;

  @override
  State<RecoveryWordStack> createState() => _RecoveryWordStackState();
}

class _RecoveryWordStackState extends State<RecoveryWordStack>
    with SingleTickerProviderStateMixin {
  late final _position = AnimationController.unbounded(
    vsync: this,
    value: widget.position.toDouble(),
  );

  @override
  void didUpdateWidget(RecoveryWordStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.position != widget.position) {
      // A review-sheet jump still moves one adjacent card, rather than
      // scrolling through every intervening ordinal.
      if ((oldWidget.position - widget.position).abs() > 1) {
        _position.value =
            widget.position +
            (oldWidget.position < widget.position ? -1.0 : 1.0);
      }
      _settle();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (VaultMotion.reduced(context)) {
      _position.value = widget.position.toDouble();
    }
  }

  void _settle() {
    if (VaultMotion.reduced(context)) {
      _position.value = widget.position.toDouble();
      return;
    }
    final target = widget.position;
    _position
        .animateWith(
          SpringSimulation(
            VaultMotion.spring(damping: 1, response: .5),
            _position.value,
            target.toDouble(),
            _position.velocity,
            tolerance: const Tolerance(distance: .001, velocity: .01),
          ),
        )
        .then((_) {
          if (mounted && widget.position == target) {
            _position.value = target.toDouble();
          }
        });
  }

  @override
  void dispose() {
    _position.dispose();
    super.dispose();
  }

  Widget _shift(double delta, Widget child) => Transform.translate(
    offset: Offset(0, (delta < 0 ? 28 : 15) * delta),
    child: Transform.scale(
      scale: delta < 0 ? 1 + .04 * delta : 1 - .05 * delta,
      child: child,
    ),
  );

  Widget _plate(BuildContext context, double delta) => _shift(
    delta,
    DecoratedBox(
      decoration: ShapeDecoration(
        color:
            Color.lerp(
              context.colors.surface,
              context.colors.surfacePressed,
              (delta / 2).clamp(0.0, 1.0),
            )!.withValues(
              alpha: (delta < 0 ? 1 + delta / .45 : 3 - delta).clamp(0.0, 1.0),
            ),
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(20),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([_position, widget.focus]),
    child: widget.child,
    builder: (context, child) {
      final colors = context.colors;
      final delta = widget.position - _position.value;
      return Padding(
        padding: const EdgeInsets.only(bottom: 30),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            for (var depth = 3; depth >= 0; depth--)
              if (_position.value.floor() + depth >= 1 &&
                  _position.value.floor() + depth <= 24)
                Positioned.fill(
                  child: _plate(
                    context,
                    _position.value.floor() + depth - _position.value,
                  ),
                ),
            _shift(
              delta,
              Opacity(
                opacity: (1 - delta.abs() / .45).clamp(0.0, 1.0),
                child: child!,
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    shape: RoundedSuperellipseBorder(
                      borderRadius: BorderRadius.circular(20),
                      side: BorderSide(
                        width: 3,
                        color: widget.error
                            ? colors.danger
                            : widget.focus.hasFocus
                            ? colors.ink
                            : colors.inkTertiary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}
