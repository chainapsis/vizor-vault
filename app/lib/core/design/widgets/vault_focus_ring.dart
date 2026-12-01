import 'package:material_ui/material_ui.dart';

import '../theme/design_tokens.dart';

/// Paints the shared two-point keyboard ring outside a descendant control.
class VaultFocusRing extends StatefulWidget {
  const VaultFocusRing({
    super.key,
    required this.child,
    this.enabled = true,
    this.shape = const StadiumBorder(),
    this.color,
  });

  final Widget child;
  final bool enabled;
  final OutlinedBorder shape;
  final Color? color;

  static const paintKey = ValueKey('vault-focus-ring-paint');

  static bool focusedOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_VaultFocusScope>()?.focused ??
      false;

  @override
  State<VaultFocusRing> createState() => _VaultFocusRingState();
}

class _VaultFocusRingState extends State<VaultFocusRing> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    includeSemantics: false,
    onFocusChange: (focused) => setState(() => _focused = focused),
    child: Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          left: -2,
          top: -2,
          right: -2,
          bottom: -2,
          child: IgnorePointer(
            child: AnimatedOpacity(
              opacity: widget.enabled && _focused ? 1 : 0,
              duration: VaultMotion.feedback,
              child: DecoratedBox(
                key: VaultFocusRing.paintKey,
                decoration: ShapeDecoration(
                  shape: widget.shape.copyWith(
                    side: BorderSide(
                      color:
                          widget.color ??
                          Theme.of(context).colorScheme.onSurface,
                      width: 2,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        _VaultFocusScope(focused: _focused, child: widget.child),
      ],
    ),
  );
}

class _VaultFocusScope extends InheritedWidget {
  const _VaultFocusScope({required this.focused, required super.child});

  final bool focused;

  @override
  bool updateShouldNotify(_VaultFocusScope oldWidget) =>
      focused != oldWidget.focused;
}
